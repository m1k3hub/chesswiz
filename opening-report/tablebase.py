"""tablebase — Phase 3 Syzygy Endgame Tablebase Probe & Unified Opening Explorer API.

Mounted by ``runtime_adapter.py`` via ``app.include_router(tablebase.router)``
and wired via:

    tablebase.attach_tablebase_services(
        eco_lookup_fn=...,
        explorer_fetch_fn=...,
        tcl_probe_fn=...,
    )

Design & grounding:
- 100% deterministic chess rules, Fathom Syzygy tablebase probing, Lichess
  Tablebase / Opening Explorer HTTP normalization, and ``eco.bin`` lookup
  (no LLM or Jev calls).
- ``GET /api/tablebase?fen=...`` strictly validates FEN, fast-paths positions
  with ``pieceCount > 7`` (zero bridge/network IPC), enforces per-IP rate
  limiting (60/min), caches results in a bounded LRU cache (2048 entries, 1h
  TTL keyed by 4-field FEN), tries native ``tkchesswiz`` Fathom when configured,
  and falls back to ``https://tablebase.lichess.ovh/standard`` with a 4s timeout
  and 256 KiB response size cap.
- Every move's ``category``, ``dtz``, and ``dtm`` in ``GET /api/tablebase`` is
  normalized to the **mover's perspective** (a winning move for the side to
  move has ``category="win"`` and positive ``dtz``/``dtm``; a losing move has
  ``category="loss"`` and negative ``dtz``/``dtm``), matching both local Fathom
  and Lichess Tablebase seamlessly.
- ``GET /api/analysis/explorer?fen=...&moves=...&source=masters|lichess``
  combines ``eco.bin`` opening classification, piece-count / tablebase
  eligibility detection, and Masters/Lichess opening move & top-game stats.
"""

from __future__ import annotations

import inspect
import json
import logging
import os
import re
import sys
import threading
import time
from collections import OrderedDict, defaultdict
from typing import Any, Callable
from urllib.parse import quote, urlencode

from fastapi import APIRouter, HTTPException, Request

try:
    import httpx2 as httpx
except ImportError:  # pragma: no cover - fallback if httpx installed instead of httpx2
    import httpx  # type: ignore[no-redef]

import play_rules

try:
    import eco_lookup as _eco_lookup_mod
except ImportError:  # pragma: no cover
    _eco_lookup_mod = None  # type: ignore[assignment]

__all__ = [
    "LICHESS_TB_URL",
    "MAX_TABLEBASE_PIECES",
    "TABLEBASE_CACHE_MAX_ENTRIES",
    "TABLEBASE_CACHE_TTL_S",
    "TABLEBASE_MAX_RESPONSE_BYTES",
    "TABLEBASE_RATE_LIMIT_PER_MIN",
    "TABLEBASE_RATE_WINDOW_S",
    "TABLEBASE_TIMEOUT_S",
    "attach_tablebase_services",
    "clear_rate_limits",
    "clear_tablebase_cache",
    "count_pieces",
    "reset_tablebase_services",
    "reset_tablebase_state",
    "router",
    "validate_fen",
]

logger = logging.getLogger("chesswiz.tablebase")

router = APIRouter(tags=["tablebase"])

# ---------------------------------------------------------------------------
# Configuration constants
# ---------------------------------------------------------------------------

LICHESS_TB_URL = "https://tablebase.lichess.ovh/standard"
MAX_TABLEBASE_PIECES = 7
MAX_FEN_LENGTH = 4096
TABLEBASE_CACHE_MAX_ENTRIES = 2048
TABLEBASE_CACHE_TTL_S = 3600.0
TABLEBASE_TIMEOUT_S = 4.0
TABLEBASE_MAX_RESPONSE_BYTES = 256 * 1024
TABLEBASE_RATE_LIMIT_PER_MIN = int(os.environ.get("SCIDB_TABLEBASE_RATE_LIMIT", "60") or "60")
TABLEBASE_RATE_WINDOW_S = 60.0
_MAX_RATE_BUCKET_IPS = 4096

_HTTP_HEADERS = {
    "User-Agent": "chesswiz-tablebase/1.0 (+https://play.chesswizapp.com)",
    "Accept": "application/json",
}

_VALID_EXPLORER_SOURCES = frozenset({"masters", "lichess"})
_PIECE_CHARS = frozenset("pnbrqkPNBRQK")
_EP_RE = re.compile(r"^([a-h][36]|-)$")
_CONTROL_RE = re.compile(r"[\x00-\x1f\x7f]")
_UCI_MOVE_RE = re.compile(r"^([a-h][1-8])([a-h][1-8])([qrbnQRBN])?$")
_SAN_MOVE_RE = re.compile(
    r"^(?P<piece>[KQRBN])?"
    r"(?P<from_file>[a-h])?"
    r"(?P<from_rank>[1-8])?"
    r"x?"
    r"(?P<to>[a-h][1-8])"
    r"(?:=?(?P<promo>[QRBNqrbn]))?$"
)
_MOVE_NUM_RE = re.compile(r"^\d+\.+$")
_RESULT_TOKENS = frozenset({"1-0", "0-1", "1/2-1/2", "*"})

_POSITION_CATEGORY_MAP: dict[str, str] = {
    "win": "win",
    "maybe-win": "win",
    "cursed-win": "cursed-win",
    "draw": "draw",
    "blessed-loss": "blessed-loss",
    "maybe-loss": "loss",
    "loss": "loss",
    "unknown": "unknown",
}

# Both Lichess Tablebase and Fathom (::scidb::tb::probe) emit each candidate
# move's raw category from the opponent's post-move perspective. Invert to the
# mover's perspective so a winning move has category="win".
_INVERT_TO_MOVER_CATEGORY: dict[str, str] = {
    "loss": "win",
    "maybe-loss": "win",
    "blessed-loss": "cursed-win",
    "draw": "draw",
    "cursed-win": "blessed-loss",
    "maybe-win": "loss",
    "win": "loss",
    "unknown": "unknown",
}

_MOVER_CATEGORY_RANK: dict[str, int] = {
    "win": 0,
    "cursed-win": 1,
    "draw": 2,
    "blessed-loss": 3,
    "loss": 4,
    "unknown": 5,
}

# ---------------------------------------------------------------------------
# Service wiring, bounded LRU cache, and per-IP rate limiter
# ---------------------------------------------------------------------------

_eco_lookup_fn: Callable[..., Any] | None = None
_explorer_fetch_fn: Callable[..., Any] | None = None
_tcl_probe_fn: Callable[[str], Any] | None = None

_cache_lock = threading.Lock()
_tb_cache: OrderedDict[str, tuple[float, dict[str, Any]]] = OrderedDict()

_rate_lock = threading.Lock()
_tb_rate_buckets: dict[str, list[float]] = defaultdict(list)


def attach_tablebase_services(
    eco_lookup_fn: Callable[..., Any] | None = None,
    explorer_fetch_fn: Callable[..., Any] | None = None,
    tcl_probe_fn: Callable[[str], Any] | None = None,
) -> None:
    """Attach runtime hooks used by the tablebase and analysis explorer routes."""
    global _eco_lookup_fn, _explorer_fetch_fn, _tcl_probe_fn
    _eco_lookup_fn = eco_lookup_fn
    _explorer_fetch_fn = explorer_fetch_fn
    _tcl_probe_fn = tcl_probe_fn


def reset_tablebase_services() -> None:
    """Clear all attached service hooks (primarily for tests)."""
    attach_tablebase_services(
        eco_lookup_fn=None,
        explorer_fetch_fn=None,
        tcl_probe_fn=None,
    )


def clear_tablebase_cache() -> None:
    """Clear the bounded tablebase LRU cache."""
    with _cache_lock:
        _tb_cache.clear()


def clear_rate_limits() -> None:
    """Clear in-process per-IP tablebase rate limit buckets."""
    with _rate_lock:
        _tb_rate_buckets.clear()
    try:
        ra = sys.modules.get("runtime_adapter")
        if ra is not None:
            ra_buckets = getattr(ra, "_rate_buckets", None)
            if isinstance(ra_buckets, dict):
                ra_buckets.pop("/api/tablebase", None)
            store = getattr(ra, "store", None)
            store_buckets = getattr(store, "_rate_buckets", None)
            if isinstance(store_buckets, dict):
                store_buckets.pop("/api/tablebase", None)
    except Exception:
        pass


def reset_tablebase_state() -> None:
    """Reset cache, rate buckets, and attached services (test helper)."""
    clear_tablebase_cache()
    clear_rate_limits()
    reset_tablebase_services()


def _cache_get(key: str) -> dict[str, Any] | None:
    now = time.monotonic()
    with _cache_lock:
        entry = _tb_cache.get(key)
        if entry is None:
            return None
        expires_at, payload = entry
        if now >= expires_at:
            _tb_cache.pop(key, None)
            return None
        _tb_cache.move_to_end(key)
        return _clone_tb_payload(payload)


def _cache_set(key: str, payload: dict[str, Any], ttl: float = TABLEBASE_CACHE_TTL_S) -> None:
    expires_at = time.monotonic() + ttl
    snapshot = _clone_tb_payload(payload)
    with _cache_lock:
        _tb_cache[key] = (expires_at, snapshot)
        _tb_cache.move_to_end(key)
        while len(_tb_cache) > TABLEBASE_CACHE_MAX_ENTRIES:
            _tb_cache.popitem(last=False)


def _clone_tb_payload(payload: dict[str, Any]) -> dict[str, Any]:
    out = dict(payload)
    moves = payload.get("moves")
    if isinstance(moves, list):
        out["moves"] = [dict(m) for m in moves]
    return out


def _client_ip_from_request(request: Request) -> str:
    try:
        ra = sys.modules.get("runtime_adapter")
        if ra is not None and hasattr(ra, "_client_ip"):
            return str(ra._client_ip(request))
    except Exception:
        pass
    return request.client.host if request.client else "unknown"


async def _check_tb_rate_limit(client_ip: str) -> bool:
    """Per-IP sliding-window rate limiter (default 60 requests / 60s)."""
    limit = max(1, int(TABLEBASE_RATE_LIMIT_PER_MIN))
    window = TABLEBASE_RATE_WINDOW_S
    try:
        ra = sys.modules.get("runtime_adapter")
        if ra is not None and hasattr(ra, "store") and hasattr(ra.store, "check_rate_limit"):
            return bool(await ra.store.check_rate_limit(client_ip, "/api/tablebase", limit, window))
    except Exception:
        pass

    now = time.monotonic()
    cutoff = now - window
    with _rate_lock:
        if len(_tb_rate_buckets) > _MAX_RATE_BUCKET_IPS:
            stale = [ip for ip, stamps in _tb_rate_buckets.items() if not stamps or stamps[-1] <= cutoff]
            for ip in stale:
                _tb_rate_buckets.pop(ip, None)
        bucket = _tb_rate_buckets[client_ip]
        bucket[:] = [ts for ts in bucket if ts > cutoff]
        if len(bucket) >= limit:
            return False
        bucket.append(now)
        return True


# ---------------------------------------------------------------------------
# Strict FEN validation & chess move helpers
# ---------------------------------------------------------------------------

def count_pieces(fen: str) -> int:
    """Count total pieces (including kings) in a FEN string's board field."""
    board = fen.strip().split(" ", 1)[0] if fen else ""
    return sum(1 for ch in board if ch in _PIECE_CHARS)


def validate_fen(fen: str) -> tuple[str, str, int]:
    """Strictly validate a 4-, 5-, or 6-field FEN string.

    Returns ``(normalized_6field_fen, cache_key_4field, piece_count)`` or raises
    ``ValueError`` with a human-readable diagnostic.
    """
    if not isinstance(fen, str):
        raise ValueError("FEN must be a string")
    raw = fen.strip()
    if not raw:
        raise ValueError("FEN is required")
    if len(raw) > MAX_FEN_LENGTH or _CONTROL_RE.search(raw):
        raise ValueError("FEN contains invalid characters or exceeds maximum length")

    parts = raw.split()
    if len(parts) < 4 or len(parts) > 6:
        raise ValueError("FEN must contain between 4 and 6 whitespace-separated fields")

    placement = parts[0]
    turn = parts[1]
    castling = parts[2]
    ep = parts[3]
    halfmove = parts[4] if len(parts) >= 5 else "0"
    fullmove = parts[5] if len(parts) >= 6 else "1"

    ranks = placement.split("/")
    if len(ranks) != 8:
        raise ValueError("FEN piece placement must have exactly 8 ranks")

    white_kings = 0
    black_kings = 0
    piece_count = 0

    for rank_idx, rank in enumerate(ranks):
        if not rank:
            raise ValueError("FEN contains an empty rank")
        squares = 0
        prev_digit = False
        for ch in rank:
            if ch in "12345678":
                if prev_digit:
                    raise ValueError("FEN rank contains consecutive empty-square digits")
                squares += int(ch)
                prev_digit = True
            elif ch in _PIECE_CHARS:
                if ch in ("P", "p") and rank_idx in (0, 7):
                    raise ValueError("FEN cannot contain pawns on the 1st or 8th rank")
                if ch == "K":
                    white_kings += 1
                elif ch == "k":
                    black_kings += 1
                squares += 1
                piece_count += 1
                prev_digit = False
            else:
                raise ValueError(f"FEN contains invalid piece character: {ch!r}")
        if squares != 8:
            raise ValueError("Each FEN rank must describe exactly 8 squares")

    if white_kings != 1 or black_kings != 1:
        raise ValueError("FEN must contain exactly one white king and one black king")
    if piece_count > 32:
        raise ValueError("FEN exceeds 32 pieces")

    if turn not in ("w", "b"):
        raise ValueError("FEN side to move must be 'w' or 'b'")

    if castling != "-":
        if len(castling) > 4 or any(c not in "KQkq" for c in castling) or len(set(castling)) != len(castling):
            raise ValueError("FEN castling rights must be '-' or unique letters from KQkq")

    if not _EP_RE.match(ep):
        raise ValueError("FEN en passant square must be '-' or a valid rank 3/6 square")

    if not halfmove.isdigit():
        raise ValueError("FEN halfmove clock must be a non-negative integer")
    if not fullmove.isdigit() or int(fullmove) < 1:
        raise ValueError("FEN fullmove number must be a positive integer")

    normalized = f"{placement} {turn} {castling} {ep} {halfmove} {fullmove}"
    cache_key = f"{placement} {turn} {castling} {ep}"
    return normalized, cache_key, piece_count


def _parse_move_tokens(moves: str) -> list[str]:
    """Split comma/whitespace separated SAN or UCI move text into clean move tokens."""
    if not moves or not moves.strip():
        return []
    raw_tokens = moves.replace(",", " ").split()
    tokens: list[str] = []
    for tok in raw_tokens:
        tok = tok.strip()
        if not tok or _MOVE_NUM_RE.match(tok) or tok in _RESULT_TOKENS:
            continue
        if "." in tok and tok[0].isdigit():
            tok = tok.rsplit(".", 1)[-1].strip()
            if not tok:
                continue
        tokens.append(tok)
    return tokens


def _move_to_uci(mv: play_rules.Move) -> str:
    return play_rules.sq(*mv.from_sq) + play_rules.sq(*mv.to_sq) + (mv.promo or "")


def _apply_move_token(pos: play_rules.Position, token: str) -> tuple[play_rules.Position, str] | None:
    """Apply a single SAN or UCI move token to *pos*, returning ``(new_pos, uci)``."""
    uci_match = _UCI_MOVE_RE.match(token)
    if uci_match:
        ff, fr = play_rules.parse_square(uci_match.group(1))
        tf, tr = play_rules.parse_square(uci_match.group(2))
        promo = uci_match.group(3).lower() if uci_match.group(3) else None
        for mv in play_rules.legal_moves(pos):
            if mv.from_sq == (ff, fr) and mv.to_sq == (tf, tr):
                if (promo is None and mv.promo is None) or (promo is not None and mv.promo == promo):
                    return play_rules._make_move(pos, mv), _move_to_uci(mv)
        return None

    clean = token.rstrip("+#!?")
    if clean.endswith("e.p."):
        clean = clean[:-4].strip()
    if clean in ("O-O", "0-0"):
        for mv in play_rules.legal_moves(pos):
            if mv.is_castle == "K":
                return play_rules._make_move(pos, mv), _move_to_uci(mv)
        return None
    if clean in ("O-O-O", "0-0-0"):
        for mv in play_rules.legal_moves(pos):
            if mv.is_castle == "Q":
                return play_rules._make_move(pos, mv), _move_to_uci(mv)
        return None

    san_match = _SAN_MOVE_RE.match(clean)
    if not san_match:
        return None

    piece_letter = san_match.group("piece") or "P"
    from_file_str = san_match.group("from_file")
    from_rank_str = san_match.group("from_rank")
    to_sq = play_rules.parse_square(san_match.group("to"))
    promo_str = san_match.group("promo")
    promo = promo_str.lower() if promo_str else None
    from_file = play_rules.FILES.index(from_file_str) if from_file_str else None
    from_rank = (int(from_rank_str) - 1) if from_rank_str else None

    for mv in play_rules.legal_moves(pos):
        if mv.to_sq != to_sq:
            continue
        p = pos.board.get(mv.from_sq)
        if not p or p.upper() != piece_letter:
            continue
        if from_file is not None and mv.from_sq[0] != from_file:
            continue
        if from_rank is not None and mv.from_sq[1] != from_rank:
            continue
        if promo is None and mv.promo is not None:
            continue
        if promo is not None and mv.promo != promo:
            continue
        return play_rules._make_move(pos, mv), _move_to_uci(mv)
    return None


def _replay_moves(start_fen: str, tokens: list[str]) -> tuple[play_rules.Position, list[str]] | None:
    """Replay *tokens* from *start_fen*, returning ``(final_pos, uci_list)`` or None."""
    try:
        pos = play_rules.parse_fen(start_fen)
    except Exception:
        return None
    ucis: list[str] = []
    for tok in tokens:
        step = _apply_move_token(pos, tok)
        if step is None:
            return None
        pos, uci = step
        ucis.append(uci)
    return pos, ucis


def _same_board_and_turn(fen_a: str, fen_b: str) -> bool:
    parts_a = fen_a.strip().split()
    parts_b = fen_b.strip().split()
    return len(parts_a) >= 2 and len(parts_b) >= 2 and parts_a[0] == parts_b[0] and parts_a[1] == parts_b[1]


def _is_zeroing_uci(pos: play_rules.Position, uci: str) -> bool:
    """Return True if *uci* resets the 50-move clock (pawn move or capture)."""
    if len(uci) < 4:
        return False
    try:
        from_sq = play_rules.parse_square(uci[:2])
        to_sq = play_rules.parse_square(uci[2:4])
    except Exception:
        return False
    piece = pos.board.get(from_sq, "")
    if piece.lower() == "p":
        return True
    return to_sq in pos.board


async def _maybe_await(value: Any) -> Any:
    if inspect.isawaitable(value):
        return await value
    return value


def _to_optional_int(value: Any) -> int | None:
    if value is None or isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, str):
        s = value.strip()
        if s and (s.isdigit() or (s.startswith("-") and s[1:].isdigit())):
            return int(s)
    return None


def _negate_optional_int(value: int | None) -> int | None:
    if value is None:
        return None
    return 0 if value == 0 else -value


def _orient_unsigned_dtz(dtz: int | None, category: str) -> int | None:
    """Apply mover-perspective sign to Fathom's unsigned DTZ."""
    if dtz is None:
        return None
    mag = abs(dtz)
    if mag == 0 or category == "draw":
        return 0
    if category in ("win", "cursed-win"):
        return mag
    if category in ("loss", "blessed-loss"):
        return -mag
    return mag


def _move_sort_key(move: dict[str, Any]) -> tuple[int, int, int, int, str]:
    """Sort normalized mover-perspective moves best-first.

    - Winning / cursed-win moves: shortest win first (smallest abs distance).
    - Drawing moves: zeroing/non-zeroing tie-break.
    - Losing / blessed-loss moves: longest resistance first (largest abs distance).
    """
    cat = str(move.get("category") or "unknown")
    rank = _MOVER_CATEGORY_RANK.get(cat, 5)
    dtm = move.get("dtm")
    dtz = move.get("dtz")
    dist = abs(dtm) if isinstance(dtm, int) else (abs(dtz) if isinstance(dtz, int) else None)
    if rank <= 1:
        # Shortest win first; known distance precedes unknown.
        dist_missing = 0 if dist is not None else 1
        dist_key = dist if dist is not None else 0
        zeroing_key = 0 if move.get("zeroing") else 1
    elif rank >= 3:
        # Longest defense first; unknown sorts after known.
        dist_missing = 0 if dist is not None else 1
        dist_key = -(dist if dist is not None else 0)
        zeroing_key = 0
    else:
        dist_missing = 0
        dist_key = 0
        zeroing_key = 0
    return (rank, dist_missing, dist_key, zeroing_key, str(move.get("uci") or ""))


# ---------------------------------------------------------------------------
# Tablebase normalization (local Fathom & Lichess TB -> unified mover-POV schema)
# ---------------------------------------------------------------------------

def _normalize_tablebase_response(
    raw: dict[str, Any],
    *,
    fen: str,
    piece_count: int,
    source: str,
) -> dict[str, Any]:
    """Normalize local Fathom or Lichess TB raw output into the Phase 3 contract.

    Both top-level and per-move ``category`` / ``dtz`` / ``dtm`` values are
    expressed from the **side-to-move's (mover's)** perspective.
    """
    pos = play_rules.parse_fen(fen)
    is_local = source == "syzygy_local"

    raw_cat = str(raw.get("category") or "unknown").strip().lower()
    category = _POSITION_CATEGORY_MAP.get(raw_cat, "unknown")

    checkmate = bool(raw.get("checkmate", False))
    stalemate = bool(raw.get("stalemate", False))
    if "insufficient_material" in raw:
        insufficient = bool(raw.get("insufficient_material"))
    elif "insufficientMaterial" in raw:
        insufficient = bool(raw.get("insufficientMaterial"))
    else:
        insufficient = play_rules._insufficient_material(pos)

    raw_dtz = _to_optional_int(raw.get("dtz"))
    raw_dtm = _to_optional_int(raw.get("dtm"))
    if is_local:
        dtz = _orient_unsigned_dtz(raw_dtz, category)
        dtm = None
    else:
        dtz = raw_dtz
        dtm = raw_dtm

    normalized_moves: list[dict[str, Any]] = []
    raw_moves = raw.get("moves")
    if isinstance(raw_moves, list):
        for item in raw_moves:
            if not isinstance(item, dict):
                continue
            uci = str(item.get("uci") or "").strip()
            if not uci:
                continue
            raw_mcat = str(item.get("category") or "unknown").strip().lower()
            mover_cat = _INVERT_TO_MOVER_CATEGORY.get(raw_mcat, "unknown")

            raw_mdtz = _to_optional_int(item.get("dtz"))
            raw_mdtm = _to_optional_int(item.get("dtm"))
            if is_local:
                mover_dtz = _orient_unsigned_dtz(raw_mdtz, mover_cat)
                mover_dtm = None
            else:
                mover_dtz = _negate_optional_int(raw_mdtz)
                mover_dtm = _negate_optional_int(raw_mdtm)

            san = str(item.get("san") or "").strip()
            if not san:
                mr = play_rules.make_move(fen, uci)
                san = mr.san if (mr.legal and mr.san) else uci

            if "zeroing" in item:
                zeroing = bool(item["zeroing"])
            else:
                zeroing = _is_zeroing_uci(pos, uci)

            normalized_moves.append({
                "uci": uci,
                "san": san,
                "category": mover_cat,
                "dtz": mover_dtz,
                "dtm": mover_dtm,
                "zeroing": zeroing,
            })

    normalized_moves.sort(key=_move_sort_key)

    return {
        "available": True,
        "source": source,
        "fen": fen,
        "pieceCount": piece_count,
        "category": category,
        "dtz": dtz,
        "dtm": dtm,
        "checkmate": checkmate,
        "stalemate": stalemate,
        "insufficientMaterial": insufficient,
        "moves": normalized_moves,
    }


async def _fetch_lichess_tablebase(fen: str) -> dict[str, Any] | None:
    """Query ``tablebase.lichess.ovh`` with strict 4s timeout and 256 KiB size cap."""
    encoded_fen = quote(fen.replace(" ", "_"), safe="/_-")
    url = f"{LICHESS_TB_URL}?fen={encoded_fen}"

    try:
        async with httpx.AsyncClient(
            timeout=TABLEBASE_TIMEOUT_S,
            headers=_HTTP_HEADERS,
            follow_redirects=False,
        ) as client:
            if hasattr(client, "stream"):
                async with client.stream("GET", url) as resp:
                    if resp.status_code != 200:
                        logger.warning("Lichess tablebase HTTP %s for %s", resp.status_code, fen)
                        return None
                    cl_header = resp.headers.get("content-length") if hasattr(resp, "headers") else None
                    if cl_header and cl_header.isdigit() and int(cl_header) > TABLEBASE_MAX_RESPONSE_BYTES:
                        logger.warning("Lichess tablebase Content-Length %s exceeds cap", cl_header)
                        return None
                    buf = bytearray()
                    async for chunk in resp.aiter_bytes():
                        buf.extend(chunk)
                        if len(buf) > TABLEBASE_MAX_RESPONSE_BYTES:
                            logger.warning("Lichess tablebase body exceeded %d byte cap", TABLEBASE_MAX_RESPONSE_BYTES)
                            return None
                    data = json.loads(buf.decode("utf-8"))
            else:
                resp = await client.get(url)
                if resp.status_code != 200:
                    return None
                content = getattr(resp, "content", None)
                if isinstance(content, (bytes, bytearray)) and len(content) > TABLEBASE_MAX_RESPONSE_BYTES:
                    return None
                data = resp.json()
    except (httpx.HTTPError, ValueError, OSError, UnicodeDecodeError) as exc:
        logger.warning("Lichess tablebase lookup failed: %s", exc)
        return None
    except Exception as exc:
        logger.warning("Unexpected tablebase upstream error: %s", exc)
        return None

    return data if isinstance(data, dict) else None


# ---------------------------------------------------------------------------
# ECO & Explorer normalization helpers
# ---------------------------------------------------------------------------

def _parse_eco_result(res: Any) -> tuple[str, str]:
    if isinstance(res, (tuple, list)) and len(res) >= 2:
        return (str(res[0] or ""), str(res[1] or ""))
    if isinstance(res, dict):
        code = str(res.get("eco") or res.get("code") or "")
        name = str(res.get("name") or res.get("opening") or "")
        return (code, name)
    return ("", "")


def _lookup_eco_by_fen_position(fen: str) -> tuple[str, str]:
    """Direct position lookup against ``eco.bin`` when no move list was provided."""
    if _eco_lookup_mod is None or _same_board_and_turn(fen, play_rules.START_FEN):
        return ("", "")
    try:
        index = _eco_lookup_mod.load_eco_index()
        if index is None:
            return ("", "")
        pos = play_rules.parse_fen(fen)
        raw_code = index.positions.get(_eco_lookup_mod._position_key(pos))
        if raw_code and raw_code != index.root_code:
            entry = index.entries.get(raw_code)
            if entry:
                return (str(entry[0] or ""), str(entry[1] or ""))
    except Exception:
        pass
    return ("", "")


async def _resolve_eco(
    tokens: list[str],
    play_ucis: list[str],
    effective_fen: str,
) -> tuple[str, str]:
    """Classify opening via attached ``eco_lookup_fn`` or local ``eco.bin``."""
    fn = _eco_lookup_fn
    is_default_eco = (
        fn is None
        or (_eco_lookup_mod is not None and fn is getattr(_eco_lookup_mod, "lookup_eco", None))
        or getattr(fn, "__name__", "") == "_lookup_eco"
    )

    if tokens:
        query_arg = ",".join(play_ucis) if play_ucis else " ".join(tokens)
        if fn is not None:
            try:
                code, name = _parse_eco_result(await _maybe_await(fn(query_arg)))
                if code or name:
                    return (code, name)
            except Exception as exc:
                logger.warning("eco_lookup_fn failed: %s", exc)
        elif _eco_lookup_mod is not None:
            try:
                code, name = _eco_lookup_mod.lookup_eco(query_arg)
                if code or name:
                    return (code, name)
            except Exception as exc:
                logger.warning("eco_lookup.lookup_eco failed: %s", exc)

    if is_default_eco:
        return _lookup_eco_by_fen_position(effective_fen)
    return ("", "")


async def _call_explorer_fetch(source: str, query_string: str) -> dict[str, Any] | None:
    fn = _explorer_fetch_fn
    if fn is None:
        return None
    try:
        result = await _maybe_await(fn(source, query_string=query_string))
    except TypeError:
        try:
            result = await _maybe_await(fn(source, query_string))
        except Exception as exc:
            logger.warning("explorer_fetch_fn failed: %s", exc)
            return None
    except Exception as exc:
        logger.warning("explorer_fetch_fn failed: %s", exc)
        return None
    return result if isinstance(result, dict) else None


def _player_label(val: Any) -> str:
    if isinstance(val, dict):
        return str(val.get("name") or "")
    return str(val or "")


def _normalize_explorer_response(
    raw: dict[str, Any] | None,
    *,
    fen: str,
    source: str,
    eco: str,
    opening: str,
    piece_count: int,
) -> dict[str, Any]:
    data = raw if isinstance(raw, dict) else {}

    # Local eco.bin takes priority; fall back to upstream opening field if unmatched.
    final_eco = eco
    final_opening = opening
    if not final_eco and isinstance(data.get("opening"), dict):
        upstream_opening = data["opening"]
        final_eco = str(upstream_opening.get("eco") or "")
        final_opening = str(upstream_opening.get("name") or "")

    moves_out: list[dict[str, Any]] = []
    raw_moves = data.get("moves")
    if isinstance(raw_moves, list):
        for item in raw_moves:
            if not isinstance(item, dict):
                continue
            uci = str(item.get("uci") or "").strip()
            san = str(item.get("san") or "").strip()
            if not uci and not san:
                continue
            entry: dict[str, Any] = {
                "uci": uci,
                "san": san or uci,
                "white": int(item.get("white") or 0),
                "draws": int(item.get("draws") or 0),
                "black": int(item.get("black") or 0),
            }
            avg_rating = _to_optional_int(item.get("averageRating") if "averageRating" in item else item.get("avgRating"))
            if avg_rating is not None:
                entry["averageRating"] = avg_rating
            moves_out.append(entry)

    white_total = _to_optional_int(data.get("white"))
    draws_total = _to_optional_int(data.get("draws"))
    black_total = _to_optional_int(data.get("black"))
    if white_total is None:
        white_total = sum(m["white"] for m in moves_out)
    if draws_total is None:
        draws_total = sum(m["draws"] for m in moves_out)
    if black_total is None:
        black_total = sum(m["black"] for m in moves_out)

    top_games_out: list[dict[str, Any]] = []
    raw_games = data.get("topGames")
    if not isinstance(raw_games, list) or not raw_games:
        raw_games = data.get("recentGames")
    if isinstance(raw_games, list):
        for game in raw_games:
            if not isinstance(game, dict):
                continue
            g_out: dict[str, Any] = {
                "white": _player_label(game.get("white")),
                "black": _player_label(game.get("black")),
            }
            gid = str(game.get("id") or "").strip()
            if gid:
                g_out["id"] = gid
            winner = game.get("winner")
            if isinstance(winner, str) and winner.strip():
                g_out["winner"] = winner.strip()
            year = _to_optional_int(game.get("year"))
            if year is not None:
                g_out["year"] = year
            top_games_out.append(g_out)

    return {
        "fen": fen,
        "source": source,
        "eco": final_eco,
        "opening": final_opening,
        "pieceCount": piece_count,
        "tablebaseEligible": piece_count <= MAX_TABLEBASE_PIECES,
        "white": white_total,
        "draws": draws_total,
        "black": black_total,
        "moves": moves_out,
        "topGames": top_games_out,
    }


# ---------------------------------------------------------------------------
# FastAPI routes
# ---------------------------------------------------------------------------

@router.get("/api/tablebase")
async def get_tablebase(request: Request, fen: str = "") -> dict[str, Any]:
    """Probe Syzygy endgame tablebase (native Fathom -> Lichess TB fallback)."""
    try:
        normalized_fen, cache_key, piece_count = validate_fen(fen)
    except ValueError as exc:
        raise HTTPException(
            status_code=400,
            detail={"error": "invalid_fen", "message": str(exc)},
        ) from exc

    # Fast-path >7 pieces with zero bridge IPC and zero network calls.
    if piece_count > MAX_TABLEBASE_PIECES:
        return {
            "available": False,
            "reason": "too_many_pieces",
            "pieceCount": piece_count,
            "fen": normalized_fen,
            "moves": [],
        }

    client_ip = _client_ip_from_request(request)
    if not await _check_tb_rate_limit(client_ip):
        raise HTTPException(
            status_code=429,
            detail={"error": "rate_limit_exceeded", "message": "Tablebase rate limit exceeded"},
        )

    cached = _cache_get(cache_key)
    if cached is not None:
        cached["fen"] = normalized_fen
        return cached

    # 1. Try native tkchesswiz Fathom probe when attached.
    if _tcl_probe_fn is not None:
        try:
            local_res = await _maybe_await(_tcl_probe_fn(normalized_fen))
        except Exception as exc:
            logger.warning("Local Syzygy probe failed: %s", exc)
            local_res = None
        if isinstance(local_res, dict) and local_res.get("available"):
            payload = _normalize_tablebase_response(
                local_res,
                fen=normalized_fen,
                piece_count=piece_count,
                source="syzygy_local",
            )
            _cache_set(cache_key, payload)
            return payload

    # 2. Fallback to Lichess Tablebase HTTP API.
    remote_res = await _fetch_lichess_tablebase(normalized_fen)
    if remote_res is not None:
        payload = _normalize_tablebase_response(
            remote_res,
            fen=normalized_fen,
            piece_count=piece_count,
            source="lichess_tb",
        )
        _cache_set(cache_key, payload)
        return payload

    return {
        "available": False,
        "reason": "upstream_unavailable",
        "pieceCount": piece_count,
        "fen": normalized_fen,
        "moves": [],
    }


@router.get("/api/analysis/explorer")
async def get_analysis_explorer(
    fen: str = "",
    moves: str = "",
    source: str = "masters",
) -> dict[str, Any]:
    """Unified opening explorer: local ``eco.bin`` + Masters/Lichess stats + TB eligibility."""
    src = source.strip().lower() if isinstance(source, str) else ""
    if src not in _VALID_EXPLORER_SOURCES:
        raise HTTPException(
            status_code=400,
            detail={"error": "invalid_source", "message": "source must be 'masters' or 'lichess'"},
        )

    explicit_fen = bool(fen and fen.strip())
    raw_fen = fen.strip() if explicit_fen else play_rules.START_FEN
    try:
        normalized_fen, _cache_key, _piece_count = validate_fen(raw_fen)
    except ValueError as exc:
        raise HTTPException(
            status_code=400,
            detail={"error": "invalid_fen", "message": str(exc)},
        ) from exc

    tokens = _parse_move_tokens(moves)
    effective_fen = normalized_fen
    play_ucis: list[str] = []

    if tokens:
        from_start = _replay_moves(play_rules.START_FEN, tokens)
        if not explicit_fen or _same_board_and_turn(normalized_fen, play_rules.START_FEN):
            if from_start is not None:
                effective_fen = play_rules.to_fen(from_start[0])
                play_ucis = from_start[1]
        else:
            if from_start is not None and _same_board_and_turn(play_rules.to_fen(from_start[0]), normalized_fen):
                # Moves describe the game history from START_FEN reaching normalized_fen.
                effective_fen = normalized_fen
                play_ucis = from_start[1]
            else:
                from_custom = _replay_moves(normalized_fen, tokens)
                if from_custom is not None:
                    effective_fen = play_rules.to_fen(from_custom[0])
                    play_ucis = from_custom[1]

    piece_count = count_pieces(effective_fen)
    eco_code, opening_name = await _resolve_eco(tokens, play_ucis, effective_fen)

    params: dict[str, Any] = {
        "fen": effective_fen,
        "moves": 12,
        "topGames": 4,
    }
    if src == "lichess":
        params["speeds"] = "blitz,rapid,classical"
    query_string = urlencode(params)

    explorer_raw = await _call_explorer_fetch(src, query_string)
    return _normalize_explorer_response(
        explorer_raw,
        fen=effective_fen,
        source=src,
        eco=eco_code,
        opening=opening_name,
        piece_count=piece_count,
    )
