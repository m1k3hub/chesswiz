"""eco_lookup — Fast in-memory ECO opening classifier backed by Chesswiz's ``eco.bin``.

Parses Scidb/Chesswiz's binary ECO table (``src/data/eco.bin`` or
``$SCIDB_ECO_PATH``, format version 90 — see ``src/db/db_eco_table.cpp``) once
per process (~130 ms) into a position-keyed lookup table (~22.6k positions,
~19.3k ECO codes) supporting transpositions automatically, then classifies any
game's move sequence in sub-millisecond time with zero subprocess calls.

Public API:
    lookup_eco(sans: Sequence[str] | str, eco_path: str | None = None) -> tuple[str, str]
        Accepts SAN moves (``["e4", "c5", "Nf3"]``), UCI moves
        (``["e2e4", "c7c5", "g1f3"]``), or a PGN/comma-separated move string,
        and returns ``(eco_code, opening_name)`` such as
        ``("B90", "Sicilian Defence: Najdorf Variation")``, or ``("", "")``
        when no opening matches or the ECO file is unavailable.
"""

from __future__ import annotations

import os
import re
import struct
import threading
from dataclasses import dataclass
from typing import Sequence

import play_rules

__all__ = [
    "EcoIndex",
    "clear_cache",
    "default_eco_path",
    "load_eco_index",
    "lookup_eco",
    "lookup_eco_uci",
]

_ECO_MAGIC = b"eco.bin\x00"
_ECO_VERSION = 90
_SUB_CODE_BITS = 11
# src/db/db_common.h: opening::Max_Line_Length = 41
_MAX_ECO_PLY = 45

_PROMO_DECODE = {
    0: None,
    2: "q",
    3: "r",
    4: "b",
    5: "n",
}

_START_BOARD_64: tuple[str, ...] = (
    "R", "N", "B", "Q", "K", "B", "N", "R",
    "P", "P", "P", "P", "P", "P", "P", "P",
    "", "", "", "", "", "", "", "",
    "", "", "", "", "", "", "", "",
    "", "", "", "", "", "", "", "",
    "", "", "", "", "", "", "", "",
    "p", "p", "p", "p", "p", "p", "p", "p",
    "r", "n", "b", "q", "k", "b", "n", "r",
)

_UCI_RE = re.compile(r"^([a-h][1-8])([a-h][1-8])([qrbnQRBN])?$")
_SAN_RE = re.compile(
    r"^(?P<piece>[KQRBN])?"
    r"(?P<from_file>[a-h])?"
    r"(?P<from_rank>[1-8])?"
    r"x?"
    r"(?P<to>[a-h][1-8])"
    r"(?:=?(?P<promo>[QRBNqrbn]))?$"
)
_MOVE_NUM_RE = re.compile(r"^\d+\.+$")
_RESULT_TOKENS = frozenset({"1-0", "0-1", "1/2-1/2", "*"})

_CACHE_LOCK = threading.Lock()
_INDEX_CACHE: dict[str, "EcoIndex | None"] = {}


def _eco_short_code(raw_code: int) -> str:
    """Decode Scidb 24-bit Eco::Code into 3-char ECO string (e.g. 'B90')."""
    if raw_code <= 0:
        return ""
    short = (raw_code - 1) >> _SUB_CODE_BITS
    letter_idx = short // 100
    num = short % 100
    if letter_idx < 0 or letter_idx > 4:
        return ""
    return f"{chr(65 + letter_idx)}{num:02d}"


def _format_opening_name(parts: Sequence[str]) -> str:
    """Format Scidb EcoTable::Opening parts into a clean human-readable name.

    In ``eco.bin``, ``part[0]`` is the short family label (e.g. ``"Spanish"``),
    ``part[1]`` is the canonical opening name (e.g. ``"Spanish Opening (Ruy López)"``),
    and ``part[2:]`` are the variation/subvariation names.
    """
    if not parts:
        return ""
    if len(parts) == 1:
        return parts[0].strip()
    base = parts[1].strip() or parts[0].strip()
    variations = [p.strip() for p in parts[2:] if p and p.strip()]
    if not variations:
        return base
    return f"{base}: {', '.join(variations)}"


@dataclass(frozen=True)
class EcoIndex:
    """In-memory position-to-ECO lookup table parsed from ``eco.bin``."""

    path: str
    # (64-element piece tuple, side 'w'|'b', castling bitmask K=1,Q=2,k=4,q=8) -> raw Eco code
    positions: dict[tuple[tuple[str, ...], str, int], int]
    # raw Eco code -> (short_code, formatted_opening_name)
    entries: dict[int, tuple[str, str]]
    # root raw Eco code ("Start position"), excluded from real opening matches
    root_code: int = 1


def default_eco_path() -> str | None:
    """Locate ``eco.bin`` from env var, repo tree, or standard install paths."""
    env_path = os.environ.get("SCIDB_ECO_PATH", "").strip()
    if env_path and os.path.isfile(env_path):
        return env_path

    here = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(here)
    candidates = (
        os.path.join(repo_root, "src", "data", "eco.bin"),
        os.path.join(here, "data", "eco.bin"),
        "/opt/chesswiz/share/chesswiz/data/eco.bin",
        "/usr/local/share/chesswiz/data/eco.bin",
        "/usr/share/chesswiz/data/eco.bin",
    )
    for candidate in candidates:
        if os.path.isfile(candidate):
            return candidate
    return None


def _parse_eco_bin(path: str) -> EcoIndex:
    """Parse Scidb binary ECO file (version 90) into an ``EcoIndex``."""
    with open(path, "rb") as fh:
        data = fh.read()

    if len(data) < 34 or data[:8] != _ECO_MAGIC:
        raise ValueError(f"invalid eco.bin header in {path!r}")

    version, _n_codes, _n_nodes, _n_moves, _n_branches, n_strings, _n_chars = struct.unpack(
        ">H6I", data[8:34]
    )
    if version != _ECO_VERSION:
        raise ValueError(f"unsupported eco.bin version {version} (expected {_ECO_VERSION})")

    pos = 34
    strings: list[str] = []
    for _ in range(n_strings):
        length = data[pos]
        pos += 1
        # eco.bin stores opening strings in ISO-8859-1 (converted via latin1ToUtf8 in C++).
        strings.append(data[pos : pos + length].decode("latin-1"))
        pos += length

    board = list(_START_BOARD_64)
    turn = "w"
    castling = 0b1111  # K=1, Q=2, k=4, q=8

    entries: dict[int, tuple[str, str]] = {}
    # node dict holds {"eco": int} so transposition links share the same target node
    node_map: dict[tuple[tuple[str, ...], str, int], list[int]] = {}

    def do_move(raw_move: int):
        nonlocal turn, castling
        frm = raw_move & 0x3F
        to = (raw_move >> 6) & 0x3F
        promo_idx = (raw_move >> 12) & 0x7

        piece = board[frm]
        captured = board[to]
        prev_castling = castling
        prev_turn = turn

        ep_cap_sq = -1
        ep_cap_piece = ""
        rook_from = -1
        rook_to = -1
        king_to = to

        # Handle both standard king-destination (e1->g1/c1) and Scidb king-to-rook (e1->h1/a1) encoding.
        if piece == "K" and frm == 4 and to in (6, 7):
            king_to, rook_from, rook_to = 6, 7, 5
        elif piece == "K" and frm == 4 and to in (2, 0):
            king_to, rook_from, rook_to = 2, 0, 3
        elif piece == "k" and frm == 60 and to in (62, 63):
            king_to, rook_from, rook_to = 62, 63, 61
        elif piece == "k" and frm == 60 and to in (58, 56):
            king_to, rook_from, rook_to = 58, 56, 59

        if rook_from != -1:
            rook_piece = board[rook_from]
            board[frm] = ""
            board[rook_from] = ""
            board[king_to] = piece
            board[rook_to] = rook_piece
        else:
            board[frm] = ""
            if piece in ("P", "p") and (frm & 7) != (to & 7) and not captured:
                ep_cap_sq = to - 8 if piece == "P" else to + 8
                ep_cap_piece = board[ep_cap_sq]
                board[ep_cap_sq] = ""
            if promo_idx:
                promo_char = _PROMO_DECODE.get(promo_idx)
                if promo_char:
                    board[to] = promo_char.upper() if piece == "P" else promo_char
                else:
                    board[to] = piece
            else:
                board[to] = piece

        if frm == 4 or piece == "K":
            castling &= ~0b0011
        if frm == 60 or piece == "k":
            castling &= ~0b1100
        if frm == 7 or to == 7:
            castling &= ~0b0001
        if frm == 0 or to == 0:
            castling &= ~0b0010
        if frm == 63 or to == 63:
            castling &= ~0b0100
        if frm == 56 or to == 56:
            castling &= ~0b1000
        turn = "b" if turn == "w" else "w"
        return (frm, to, piece, captured, prev_castling, prev_turn, ep_cap_sq, ep_cap_piece, rook_from, rook_to, king_to)

    def undo_move(undo) -> None:
        nonlocal turn, castling
        frm, to, piece, captured, prev_castling, prev_turn, ep_cap_sq, ep_cap_piece, rook_from, rook_to, king_to = undo
        turn = prev_turn
        castling = prev_castling
        if rook_from != -1:
            rook_piece = board[rook_to]
            board[king_to] = ""
            board[rook_to] = ""
            board[frm] = piece
            board[rook_from] = rook_piece
        else:
            board[frm] = piece
            board[to] = captured
            if ep_cap_sq != -1:
                board[ep_cap_sq] = ep_cap_piece

    def read_node(node_box: list[int]) -> None:
        nonlocal pos
        eco = (data[pos] << 16) | (data[pos + 1] << 8) | data[pos + 2]
        pos += 3
        if eco not in entries:
            _line_len = data[pos]
            num_levels = data[pos + 1]
            pos += 2
            parts = []
            for _ in range(num_levels):
                ref = (data[pos] << 8) | data[pos + 1]
                pos += 2
                parts.append(strings[ref])
            entries[eco] = (_eco_short_code(eco), _format_opening_name(parts))

        if node_box[0] == eco:
            return
        node_box[0] = eco

        num_branches = data[pos] & 0x7F
        pos += 1
        for _ in range(num_branches):
            raw_move = (data[pos] << 8) | data[pos + 1]
            pos += 2
            undo = do_move(raw_move)
            key = (tuple(board), turn, castling)
            child = node_map.get(key)
            if child is None:
                child = [0]
                node_map[key] = child
            weight_byte = data[pos]
            pos += 1
            is_transposition = bool(weight_byte >> 7)
            if not is_transposition:
                read_node(child)
            undo_move(undo)

    root_box = [0]
    node_map[(tuple(board), turn, castling)] = root_box
    read_node(root_box)

    positions: dict[tuple[tuple[str, ...], str, int], int] = {
        k: box[0] for k, box in node_map.items() if box[0] > 0
    }
    return EcoIndex(path=path, positions=positions, entries=entries, root_code=root_box[0] or 1)


def load_eco_index(eco_path: str | None = None) -> EcoIndex | None:
    """Return the cached ``EcoIndex`` for *eco_path* (or default ``eco.bin``)."""
    resolved = eco_path if eco_path is not None else default_eco_path()
    if not resolved or not os.path.isfile(resolved):
        return None
    cache_key = os.path.realpath(resolved)
    with _CACHE_LOCK:
        if cache_key in _INDEX_CACHE:
            return _INDEX_CACHE[cache_key]
    try:
        index = _parse_eco_bin(cache_key)
    except Exception:
        index = None
    with _CACHE_LOCK:
        _INDEX_CACHE[cache_key] = index
    return index


def clear_cache() -> None:
    """Clear the cached ECO table (used in tests)."""
    with _CACHE_LOCK:
        _INDEX_CACHE.clear()


def _normalize_tokens(moves: Sequence[str] | str) -> list[str]:
    """Normalize SAN/UCI move sequences or movetext strings into clean move tokens."""
    if isinstance(moves, str):
        raw = moves.strip()
        if not raw:
            return []
        raw_tokens = raw.replace(",", " ").split()
    else:
        raw_tokens = [str(m).strip() for m in moves if m is not None]

    tokens: list[str] = []
    for tok in raw_tokens:
        if not tok:
            continue
        if _MOVE_NUM_RE.match(tok) or tok in _RESULT_TOKENS:
            continue
        # Strip inline move number prefix like "1.e4" or "12...Nf6"
        if "." in tok and tok[0].isdigit():
            tok = tok.rsplit(".", 1)[-1].strip()
            if not tok:
                continue
        tokens.append(tok)
    return tokens


def _position_key(pos: play_rules.Position) -> tuple[tuple[str, ...], str, int]:
    """Convert a ``play_rules.Position`` into the ``EcoIndex.positions`` key."""
    board = tuple(pos.board.get((sq_idx & 7, sq_idx >> 3), "") for sq_idx in range(64))
    castling_mask = (
        (1 if "K" in pos.castling else 0)
        | (2 if "Q" in pos.castling else 0)
        | (4 if "k" in pos.castling else 0)
        | (8 if "q" in pos.castling else 0)
    )
    return (board, pos.turn, castling_mask)


def _apply_move_token(pos: play_rules.Position, token: str) -> play_rules.Position | None:
    """Apply a single SAN or UCI move token to *pos*, returning the new Position or None."""
    # Check UCI first (4-5 lowercase coords like "e2e4" or "e7e8q"; unambiguous with SAN).
    uci_match = _UCI_RE.match(token)
    if uci_match:
        ff, fr = play_rules.parse_square(uci_match.group(1))
        tf, tr = play_rules.parse_square(uci_match.group(2))
        promo = uci_match.group(3).lower() if uci_match.group(3) else None
        for mv in play_rules.legal_moves(pos):
            if mv.from_sq == (ff, fr) and mv.to_sq == (tf, tr):
                if promo is None and mv.promo is None:
                    return play_rules._make_move(pos, mv)
                if promo is not None and mv.promo == promo:
                    return play_rules._make_move(pos, mv)
        return None

    # Normalize SAN token: strip check/mate/NAG symbols and trailing e.p.
    clean = token.rstrip("+#!?")
    if clean.endswith("e.p."):
        clean = clean[:-4].strip()
    if clean in ("O-O", "0-0"):
        for mv in play_rules.legal_moves(pos):
            if mv.is_castle == "K":
                return play_rules._make_move(pos, mv)
        return None
    if clean in ("O-O-O", "0-0-0"):
        for mv in play_rules.legal_moves(pos):
            if mv.is_castle == "Q":
                return play_rules._make_move(pos, mv)
        return None

    san_match = _SAN_RE.match(clean)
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
        return play_rules._make_move(pos, mv)

    return None


def lookup_eco(sans: Sequence[str] | str, eco_path: str | None = None) -> tuple[str, str]:
    """Classify a move sequence into ``(eco_code, opening_name)`` using ``eco.bin``.

    Accepts SAN lists (e.g. ``["e4", "e5", "Nf3", "Nc6", "Bb5"]``), UCI lists
    (e.g. ``["e2e4", "e7e5", "g1f3", "b8c6", "f1b5"]``), or whitespace/comma
    separated strings. Returns the deepest matching ECO code and opening name
    (with transposition support), or ``("", "")`` if empty/unmatched/unavailable.
    """
    tokens = _normalize_tokens(sans)
    if not tokens:
        return ("", "")

    index = load_eco_index(eco_path)
    if index is None:
        return ("", "")

    pos = play_rules.parse_fen(play_rules.START_FEN)
    best_code = ""
    best_name = ""

    for token in tokens[:_MAX_ECO_PLY]:
        next_pos = _apply_move_token(pos, token)
        if next_pos is None:
            break
        pos = next_pos
        eco_raw = index.positions.get(_position_key(pos))
        if eco_raw and eco_raw != index.root_code:
            entry = index.entries.get(eco_raw)
            if entry:
                best_code, best_name = entry

    return (best_code, best_name)


def lookup_eco_uci(ucis: Sequence[str] | str, eco_path: str | None = None) -> tuple[str, str]:
    """Alias for ``lookup_eco`` accepting UCI move lists or comma-separated play strings."""
    return lookup_eco(ucis, eco_path=eco_path)
