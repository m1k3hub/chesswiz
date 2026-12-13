"""community — Phase 4 Collaborative Multi-Chapter Studies, Teams/Clubs,
Simuls, and Live PGN Broadcasts backend (FastAPI router + SQLAlchemy service).

Mounted by ``runtime_adapter.py`` via ``app.include_router(community.router)``
and wired during lifespan startup via::

    community.attach_community_services(
        play_service=...,
        account_service=...,
        session_factory=...,
    )

Everything here is deterministic code: PGN parsing, SAN resolution
(``play_rules``), visibility/ownership checks, team membership, simul
pairing and clocks. No LLM/Jev calls are made by this module.

Shared helpers (account resolution, CSRF, DB session plumbing) are reused by
``moderation.py``.
"""

from __future__ import annotations

import asyncio
import json
import logging
import re
import sys
import threading
import time
import uuid
from typing import Any, Callable

from fastapi import APIRouter, Header, HTTPException, Request, Response
from pydantic import BaseModel
from sqlalchemy import create_engine, delete, func, or_, select
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

import accounts
import config
import play_rules
from db.models import (
    Base,
    IcsBroadcast,
    IcsModReport,
    IcsSimul,
    IcsSimulApplicant,
    IcsStudy,
    IcsStudyChapter,
    IcsTeam,
    IcsTeamMember,
)

__all__ = [
    "VALID_VARIANTS",
    "attach_community_services",
    "build_study_pgn",
    "parse_pgn_games",
    "parse_pgn_to_nodes",
    "reset_community_services",
    "router",
    "sanitize_nodes",
]

log = logging.getLogger("chesswiz.community")

router = APIRouter(tags=["community"])

START_FEN = play_rules.START_FEN

VALID_VARIANTS = frozenset({
    "standard",
    "chess960",
    "threeCheck",
    "kingOfTheHill",
    "crazyhouse",
    "antichess",
    "losers",
})
STUDY_VISIBILITIES = frozenset({"public", "unlisted", "private"})
ORIENTATIONS = frozenset({"white", "black"})
SIMUL_STATUSES = frozenset({"open", "started", "finished"})
BROADCAST_STATUSES = frozenset({"live", "finished"})

TEAM_SLUG_RE = re.compile(r"^[a-z0-9-]{3,32}$")
_SQUARE_RE = re.compile(r"^[a-h][1-8]$")
_UCI_RE = re.compile(r"^(?:[a-h][1-8][a-h][1-8][qrbn]?|[PNBRQ]@[a-h][1-8])$")
_SAN_TOKEN_RE = re.compile(r"^(?:O-O(?:-O)?|0-0(?:-0)?|[KQRBNP]?[a-h]?[1-8]?x?[a-h][1-8](?:=?[QRBNqrbn])?|[PNBRQ]@[a-h][1-8]|--)[+#]?$")
_FEN_CHARS_RE = re.compile(r"^[0-9a-zA-Z/ \-\[\]~+]{8,120}$")
_CONTROL_CHARS_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")
_ALL_CONTROL_RE = re.compile(r"[\x00-\x1f\x7f]")
_SAFE_FILENAME_RE = re.compile(r"[^A-Za-z0-9_-]+")

MAX_STUDY_PAYLOAD_BYTES = 256 * 1024
MAX_BROADCAST_PGN_BYTES = 512 * 1024
MAX_CHAPTERS_PER_STUDY = 64
MAX_STUDIES_PER_OWNER = 200
MAX_TEAMS_LED_PER_USER = 10
MAX_OPEN_SIMULS_PER_HOST = 3
MAX_SIMUL_APPLICANTS = 100
MAX_SIMUL_ACCEPTED = 40
MAX_BROADCASTS_PER_OWNER = 50
MAX_NODES_PER_CHAPTER = 1500
MAX_VARIATION_DEPTH = 6
MAX_BROADCAST_GAMES = 256
MAX_RESOLVED_PLIES = 600
MAX_LIST_LIMIT = 100

NAG_GLYPHS: dict[str, int] = {"!": 1, "?": 2, "!!": 3, "??": 4, "!?": 5, "?!": 6}
SHAPE_BRUSHES = frozenset({
    "green",
    "red",
    "blue",
    "yellow",
    "paleBlue",
    "paleGreen",
    "paleRed",
    "paleYellow",
    "paleGrey",
})
_SHAPE_BRUSH_CANONICAL = {b.lower(): b for b in SHAPE_BRUSHES}
_SHAPE_COLOR_CODES = {"G": "green", "R": "red", "B": "blue", "Y": "yellow"}
_SHAPE_BRUSH_CODES = {
    "green": "G",
    "red": "R",
    "blue": "B",
    "yellow": "Y",
    "paleGreen": "G",
    "paleRed": "R",
    "paleBlue": "B",
    "paleYellow": "Y",
    "paleGrey": "Y",
}


# ---------------------------------------------------------------------------
# Attached services & DB plumbing
# ---------------------------------------------------------------------------

COMMUNITY_TABLES = [
    IcsStudy.__table__,
    IcsStudyChapter.__table__,
    IcsTeam.__table__,
    IcsTeamMember.__table__,
    IcsSimul.__table__,
    IcsSimulApplicant.__table__,
    IcsBroadcast.__table__,
    IcsModReport.__table__,
]


class _Services:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.play_service: Any = None
        self.account_service: Any = None
        self.session_factory: Any = None
        self.engine: Any = None
        self.owns_engine = False


_svc = _Services()


def _engine_of(session_factory: Any) -> Any:
    kw = getattr(session_factory, "kw", None)
    if isinstance(kw, dict) and kw.get("bind") is not None:
        return kw["bind"]
    return None


def _ensure_tables(engine: Any) -> None:
    if engine is None:
        return
    if config.is_production():
        return  # Alembic (0008_phase4_ics) owns the production schema.
    Base.metadata.create_all(engine, tables=COMMUNITY_TABLES)


def _bind_session_factory(
    *,
    play_service: Any = None,
    account_service: Any = None,
    session_factory: Any = None,
) -> None:
    """Choose the shared DB session factory (explicit > play store > accounts > in-memory)."""
    target_sf = session_factory
    if target_sf is None and play_service is not None:
        store = getattr(play_service, "store", None)
        if store is not None and getattr(store, "enabled", False):
            target_sf = getattr(store, "session_factory", None)
    if target_sf is None and account_service is not None:
        target_sf = getattr(account_service, "_session_factory", None)
    if target_sf is None and _svc.session_factory is not None:
        return
    if _svc.owns_engine and _svc.engine is not None and target_sf is not None:
        try:
            _svc.engine.dispose()
        except Exception:
            pass
        _svc.owns_engine = False
    if target_sf is None:
        engine = create_engine(
            "sqlite://",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        target_sf = sessionmaker(engine, expire_on_commit=False)
        _svc.engine = engine
        _svc.owns_engine = True
    else:
        _svc.engine = _engine_of(target_sf)
    _svc.session_factory = target_sf
    _ensure_tables(_svc.engine)


def attach_community_services(
    *,
    play_service: Any = None,
    account_service: Any = None,
    session_factory: Any = None,
) -> None:
    """Attach runtime services used by studies/teams/simuls/broadcasts."""
    with _svc.lock:
        if play_service is not None:
            _svc.play_service = play_service
        if account_service is not None:
            _svc.account_service = account_service
        _bind_session_factory(
            play_service=play_service,
            account_service=account_service,
            session_factory=session_factory,
        )


def reset_community_services() -> None:
    """Detach all services (tests)."""
    with _svc.lock:
        if _svc.owns_engine and _svc.engine is not None:
            try:
                _svc.engine.dispose()
            except Exception:
                pass
        _svc.play_service = None
        _svc.account_service = None
        _svc.session_factory = None
        _svc.engine = None
        _svc.owns_engine = False


def get_session_factory() -> Any:
    """Return the bound session factory, lazily creating an in-memory fallback."""
    if _svc.session_factory is None:
        with _svc.lock:
            if _svc.session_factory is None:
                _bind_session_factory(
                    play_service=_svc.play_service,
                    account_service=_svc.account_service or accounts.account_service,
                )
    return _svc.session_factory


def get_play_service() -> Any:
    return _svc.play_service


def get_account_service() -> Any:
    return _svc.account_service or accounts.account_service


def emit_event(event: dict[str, Any]) -> None:
    """Best-effort WS fan-out through ``play_service.emit_external_event``."""
    ps = _svc.play_service
    emitter = getattr(ps, "emit_external_event", None) if ps is not None else None
    if not callable(emitter):
        return
    try:
        emitter(event)
    except Exception:
        log.warning("emit_external_event failed for %s", event.get("type"), exc_info=True)


# ---------------------------------------------------------------------------
# Generic helpers
# ---------------------------------------------------------------------------


def now_ms() -> int:
    return int(time.time() * 1000)


def new_id(prefix: str) -> str:
    return f"{prefix}-{uuid.uuid4().hex[:12]}"


def api_error(status: int, code: str, message: str) -> HTTPException:
    return HTTPException(status_code=status, detail={"code": code, "message": message})


def clean_text(raw: Any, *, max_len: int, multiline: bool = False) -> str:
    text = "" if raw is None else str(raw)
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    text = (_CONTROL_CHARS_RE if multiline else _ALL_CONTROL_RE).sub("" if multiline else " ", text)
    return text.strip()[:max_len]


def require_name(raw: Any, *, field: str, min_len: int, max_len: int) -> str:
    text = clean_text(raw, max_len=max_len + 1)
    if len(text) < min_len or len(text) > max_len:
        raise api_error(400, f"invalid_{field}", f"{field} must be {min_len}-{max_len} characters")
    return text


def clamp_limit(limit: Any, default: int = 50) -> int:
    try:
        val = int(limit)
    except (TypeError, ValueError):
        val = default
    return max(1, min(val, MAX_LIST_LIMIT))


def safe_filename_stem(raw: str, fallback: str = "study") -> str:
    cleaned = _SAFE_FILENAME_RE.sub("-", (raw or "").strip()).strip("-_")[:48]
    return cleaned or fallback


def _json_loads(raw: Any, default: Any) -> Any:
    if raw is None or raw == "":
        return default
    try:
        val = json.loads(str(raw))
    except (TypeError, ValueError):
        return default
    return val if isinstance(val, type(default)) else default


def _json_dumps(value: Any) -> str:
    return json.dumps(value, separators=(",", ":"), ensure_ascii=False)


def _int(value: Any, default: int = 0) -> int:
    if value is None:
        return default
    if hasattr(value, "timestamp"):
        try:
            return int(value.timestamp() * 1000)
        except Exception:
            return default
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


async def run_db(fn: Callable[..., Any], *args: Any, **kwargs: Any) -> Any:
    return await asyncio.to_thread(fn, *args, **kwargs)


def validate_fen(raw: Any) -> str:
    """Validate a standard FEN (6 fields, one king per side, parseable)."""
    fen = clean_text(raw, max_len=128)
    if not fen or not _FEN_CHARS_RE.match(fen):
        raise api_error(400, "invalid_fen", "Invalid FEN")
    try:
        import play_service as _ps_mod  # noqa: WPS433

        fen = _ps_mod._validate_start_fen(fen, "standard")
        play_rules.parse_fen(fen)
    except Exception as exc:
        raise api_error(400, "invalid_fen", "Invalid FEN") from exc
    return fen


# ---------------------------------------------------------------------------
# Account resolution & CSRF (shared with moderation.py)
# ---------------------------------------------------------------------------


def _username_of(obj: dict[str, Any], fallback: str) -> str:
    val = obj.get("username") or obj.get("preferred_username") or obj.get("name") or fallback
    return str(val)[:64]


def _lookup_account_title(user_id: str) -> str | None:
    acct = get_account_service()
    getter = getattr(acct, "get_user_by_id", None) if acct is not None else None
    if not callable(getter):
        return None
    try:
        row = getter(user_id)
    except Exception:
        return None
    if isinstance(row, dict) and row.get("title"):
        return str(row["title"])
    return None


def _get_session_tuple(raw_token: str) -> tuple[dict[str, Any], str | None] | None:
    acct = get_account_service()
    getter = getattr(acct, "get_session", None) if acct is not None else None
    if not callable(getter):
        return None
    try:
        resolved = getter(raw_token)
    except Exception:
        log.debug("account session lookup failed", exc_info=True)
        return None
    if resolved is None:
        return None
    if isinstance(resolved, tuple) and resolved:
        user = resolved[0]
        csrf = resolved[1] if len(resolved) > 1 and isinstance(resolved[1], str) else None
    else:
        user, csrf = resolved, None
    if not isinstance(user, dict) or not user.get("id"):
        return None
    return user, csrf


async def resolve_account(
    request: Request,
    authorization: str | None,
    *,
    require_csrf: bool = False,
) -> dict[str, Any] | None:
    """Resolve the authenticated NON-guest account as
    ``{"id", "username", "title", "authKind"}`` or ``None``.

    ``title`` is only taken from trusted first-party account records (never
    from a self-asserted Bearer token claim).
    Cookie-authenticated mutations enforce double-submit CSRF + Origin when
    the runtime middleware has not already done so.
    """
    state_user = getattr(request.state, "user", None)
    if isinstance(state_user, dict) and not state_user.get("isGuest"):
        uid = str(state_user.get("id") or state_user.get("sub") or "")
        if uid:
            is_account = state_user.get("authKind") == "account"
            title = state_user.get("title") if is_account else None
            if not title:
                title = await run_db(_lookup_account_title, uid)
            return {
                "id": uid,
                "username": _username_of(state_user, uid),
                "title": title,
                "authKind": "account" if is_account else "oidc",
            }

    if authorization:
        ra = sys.modules.get("runtime_adapter")
        auth_bearer = getattr(ra, "_authenticate_bearer", None) if ra is not None else None
        if callable(auth_bearer):
            try:
                payload = await auth_bearer(authorization)
            except Exception:
                payload = None
            if isinstance(payload, dict) and not payload.get("isGuest"):
                uid = str(payload.get("sub") or payload.get("id") or "")
                if uid:
                    return {
                        "id": uid,
                        "username": _username_of(payload, uid),
                        "title": await run_db(_lookup_account_title, uid),
                        "authKind": "oidc",
                    }

    raw_session = (request.cookies.get(accounts.SESSION_COOKIE_NAME) or "").strip()
    if raw_session:
        resolved = await run_db(_get_session_tuple, raw_session)
        if resolved is not None:
            user, csrf = resolved
            if require_csrf and request.method.upper() not in ("GET", "HEAD", "OPTIONS"):
                if not csrf or not accounts.verify_csrf(request, csrf):
                    raise api_error(403, "csrf_failed", "Invalid or missing CSRF token")
            uid = str(user["id"])
            return {
                "id": uid,
                "username": _username_of(user, uid),
                "title": user.get("title") or None,
                "authKind": "account",
            }
    return None


async def require_account(request: Request, authorization: str | None) -> dict[str, Any]:
    user = await resolve_account(request, authorization, require_csrf=True)
    if user is None:
        raise api_error(401, "auth_required", "Sign in with an account to do this")
    return user


# ---------------------------------------------------------------------------
# PGN parsing, SAN resolution, node sanitisation, PGN export
# ---------------------------------------------------------------------------

_PGN_TOKEN_RE = re.compile(
    r"""
    (?P<comment>\{[^}]*\}?)
  | (?P<linecomment>;[^\n]*)
  | (?P<open>\()
  | (?P<close>\))
  | (?P<nag>\$\d{1,3})
  | (?P<result>1-0|0-1|1/2-1/2|\*)
  | (?P<movenum>\d+\s*\.(?:\s*\.)*)
  | (?P<san>(?:O-O-O|O-O|0-0-0|0-0|[KQRBNP]?[a-h]?[1-8]?x?[a-h][1-8](?:=?[QRBNqrbn])?|[PNBRQ]@[a-h][1-8]|--)[+#]?)
    (?P<glyph>[!?]{1,2})?
  | (?P<ws>\s+)
  | (?P<other>\S)
    """,
    re.VERBOSE,
)
_HEADER_RE = re.compile(r'^\s*\[\s*([A-Za-z0-9_]{1,32})\s+"((?:[^"\\]|\\.)*)"\s*\]\s*$')
_SAN_PARSE_RE = re.compile(
    r"^(?P<piece>[KQRBN])?(?P<ff>[a-h])?(?P<fr>[1-8])?x?(?P<to>[a-h][1-8])(?:=?(?P<promo>[QRBNqrbn]))?$"
)
_CAL_RE = re.compile(r"\[%cal\s+([^\]]*)\]")
_CSL_RE = re.compile(r"\[%csl\s+([^\]]*)\]")
_OTHER_CMD_RE = re.compile(r"\[%[a-zA-Z]+[^\]]*\]")


def normalize_pgn_text(raw: str) -> str:
    return raw.replace("\r\n", "\n").replace("\r", "\n").replace("\x00", "").lstrip("\ufeff")


def split_pgn_games(text: str) -> list[str]:
    """Split multi-game PGN text into individual game chunks."""
    games: list[str] = []
    current: list[str] = []
    in_moves = False
    for line in normalize_pgn_text(text).split("\n"):
        stripped = line.strip()
        is_header = bool(stripped.startswith("[") and _HEADER_RE.match(stripped))
        if is_header and in_moves and current:
            games.append("\n".join(current).strip())
            current = []
            in_moves = False
        if stripped and not is_header:
            in_moves = True
        current.append(line)
    if current and "\n".join(current).strip():
        games.append("\n".join(current).strip())
    return [g for g in games if g]


def _split_headers(game_text: str) -> tuple[dict[str, str], str]:
    headers: dict[str, str] = {}
    body_lines: list[str] = []
    in_headers = True
    for line in game_text.split("\n"):
        if in_headers:
            m = _HEADER_RE.match(line)
            if m:
                key = m.group(1)
                if len(headers) < 64:
                    headers[key] = m.group(2).replace('\\"', '"').replace("\\\\", "\\")[:256]
                continue
            if not line.strip():
                continue
            in_headers = False
        body_lines.append(line)
    return headers, "\n".join(body_lines)


def _resolve_san(pos: play_rules.Position, san: str) -> play_rules.Move | None:
    """Resolve a SAN token to a legal Move in *pos* (standard chess) or None."""
    token = san.rstrip("+#!?")
    if token in ("O-O", "0-0", "O-O-O", "0-0-0"):
        side = "Q" if token in ("O-O-O", "0-0-0") else "K"
        for mv in play_rules.legal_moves(pos):
            if mv.is_castle == side:
                return mv
        return None
    m = _SAN_PARSE_RE.match(token.replace("P", "", 1) if token.startswith("P") else token)
    if not m:
        return None
    piece = (m.group("piece") or "P").lower()
    to_sq = play_rules.parse_square(m.group("to"))
    ff = m.group("ff")
    fr = m.group("fr")
    promo = (m.group("promo") or "").lower() or None
    color_is_white = pos.turn == "w"
    candidates = []
    for mv in play_rules._pseudo_moves(pos):  # noqa: SLF001 - deterministic rules helper
        if mv.to_sq != to_sq or mv.is_castle:
            continue
        p = pos.board.get(mv.from_sq)
        if p is None or p.lower() != piece or p.isupper() != color_is_white:
            continue
        if ff is not None and play_rules.FILES[mv.from_sq[0]] != ff:
            continue
        if fr is not None and str(mv.from_sq[1] + 1) != fr:
            continue
        if piece == "p" and (mv.promo or None) != (promo if mv.promo else None):
            if mv.promo is not None and promo is None and mv.promo != "q":
                continue
            if mv.promo is not None and promo is not None and mv.promo != promo:
                continue
        candidates.append(mv)
    legal = [
        mv for mv in candidates
        if not play_rules._in_check(play_rules._make_move(pos, mv), pos.turn)  # noqa: SLF001
    ]
    if not legal:
        return None
    return legal[0]


def _uci_of(move: play_rules.Move) -> str:
    uci = play_rules.sq(*move.from_sq) + play_rules.sq(*move.to_sq)
    if move.promo:
        uci += move.promo
    return uci


def _ply_from_fen(fen: str | None) -> int:
    """Ply number (1-based) of the move to be played from *fen*."""
    if not fen:
        return 1
    parts = fen.split()
    try:
        full = max(1, int(parts[5]))
    except (IndexError, ValueError):
        full = 1
    turn = parts[1] if len(parts) > 1 else "w"
    return (full - 1) * 2 + (2 if turn == "b" else 1)


def _parse_shapes(comment: str) -> tuple[str, list[dict[str, str]]]:
    shapes: list[dict[str, str]] = []
    for m in _CSL_RE.finditer(comment):
        for item in m.group(1).split(","):
            item = item.strip()
            if len(item) == 3 and item[0] in _SHAPE_COLOR_CODES and _SQUARE_RE.match(item[1:]):
                shapes.append({"brush": _SHAPE_COLOR_CODES[item[0]], "orig": item[1:]})
    for m in _CAL_RE.finditer(comment):
        for item in m.group(1).split(","):
            item = item.strip()
            if (
                len(item) == 5
                and item[0] in _SHAPE_COLOR_CODES
                and _SQUARE_RE.match(item[1:3])
                and _SQUARE_RE.match(item[3:5])
            ):
                shapes.append({"brush": _SHAPE_COLOR_CODES[item[0]], "orig": item[1:3], "dest": item[3:5]})
    text = _OTHER_CMD_RE.sub("", _CAL_RE.sub("", _CSL_RE.sub("", comment)))
    return " ".join(text.split()), shapes[:64]


def parse_pgn_to_nodes(
    movetext: str,
    initial_fen: str = START_FEN,
    *,
    max_nodes: int = MAX_NODES_PER_CHAPTER,
    resolve: bool = True,
) -> tuple[list[dict[str, Any]], str | None]:
    """Parse PGN movetext into the study node tree.

    Returns ``(mainline_nodes, result_token)``. Each node is
    ``{id, ply, san, uci, fen, comment, nags, shapes, variations}``. Moves that
    cannot be resolved with standard rules keep their SAN with ``uci=""`` and
    ``fen=None`` (and so do the following moves of that line).
    """
    counter = [0]
    result: str | None = None
    try:
        start_pos: play_rules.Position | None = play_rules.parse_fen(initial_fen) if resolve else None
    except Exception:
        start_pos = None

    def new_line(start_fen_val: str | None, pos: play_rules.Position | None) -> dict[str, Any]:
        return {"nodes": [], "start_fen": start_fen_val, "start_pos": pos, "pending_comment": ""}

    root = new_line(initial_fen, start_pos)
    line = root
    # Per-node pre-move state: id(node) -> (fen_before, pos_before)
    pre_state: dict[int, tuple[str | None, play_rules.Position | None]] = {}
    post_pos: dict[int, play_rules.Position | None] = {}
    stack: list[dict[str, Any]] = []

    def current_tail() -> tuple[str | None, play_rules.Position | None]:
        if line["nodes"]:
            last = line["nodes"][-1]
            return last.get("fen"), post_pos.get(id(last))
        return line["start_fen"], line["start_pos"]

    for m in _PGN_TOKEN_RE.finditer(movetext):
        kind = m.lastgroup
        if kind == "glyph":
            kind = "san"
        if kind in ("ws", "movenum", "other", None):
            continue
        if kind in ("comment", "linecomment"):
            raw = m.group(0)
            body = raw[1:-1] if raw.startswith("{") and raw.endswith("}") else raw[1:]
            text, shapes = _parse_shapes(clean_text(body, max_len=4000, multiline=True))
            if line["nodes"]:
                node = line["nodes"][-1]
                node["comment"] = (node["comment"] + " " + text).strip()[:2000] if text else node["comment"]
                node["shapes"].extend(shapes)
                del node["shapes"][64:]
            else:
                line["pending_comment"] = (line["pending_comment"] + " " + text).strip()[:2000]
            continue
        if kind == "nag":
            if line["nodes"]:
                val = int(m.group(0)[1:])
                nags = line["nodes"][-1]["nags"]
                if 0 < val <= 255 and val not in nags and len(nags) < 8:
                    nags.append(val)
            continue
        if kind == "result":
            if not stack:
                result = m.group(0)
            continue
        if kind == "open":
            if not line["nodes"] or len(stack) >= MAX_VARIATION_DEPTH:
                # Variation without a preceding move: skip until matching close.
                stack.append({"line": line, "dummy": True})
                line = new_line(None, None)
                continue
            anchor = line["nodes"][-1]
            fen_before, pos_before = pre_state.get(id(anchor), (None, None))
            var_line = new_line(fen_before, pos_before)
            anchor["variations"].append(var_line["nodes"])
            stack.append({"line": line, "dummy": False})
            line = var_line
            continue
        if kind == "close":
            if stack:
                frame = stack.pop()
                line = frame["line"]
            continue
        # SAN move
        if counter[0] >= max_nodes:
            break
        san_raw = m.group("san")
        glyph = m.group("glyph")
        if san_raw == "--":
            continue
        fen_before, pos_before = current_tail()
        uci = ""
        fen_after: str | None = None
        pos_after: play_rules.Position | None = None
        san_out = san_raw.replace("0-0-0", "O-O-O").replace("0-0", "O-O")
        if pos_before is not None and counter[0] < MAX_RESOLVED_PLIES * 4:
            mv = _resolve_san(pos_before, san_raw)
            if mv is not None:
                pos_after = play_rules._make_move(pos_before, mv)  # noqa: SLF001
                fen_after = play_rules.to_fen(pos_after)
                uci = _uci_of(mv)
        counter[0] += 1
        if line["nodes"]:
            ply = int(line["nodes"][-1]["ply"]) + 1
        elif fen_before:
            ply = _ply_from_fen(fen_before)
        else:
            ply = 1
        node: dict[str, Any] = {
            "id": f"n{counter[0]}",
            "ply": ply,
            "san": san_out[:16],
            "uci": uci,
            "fen": fen_after,
            "comment": line["pending_comment"],
            "nags": [NAG_GLYPHS[glyph]] if glyph in NAG_GLYPHS else [],
            "shapes": [],
            "variations": [],
        }
        line["pending_comment"] = ""
        pre_state[id(node)] = (fen_before, pos_before)
        post_pos[id(node)] = pos_after
        line["nodes"].append(node)

    return root["nodes"], result


def _parse_nag(raw: Any) -> int | None:
    if isinstance(raw, bool):
        return None
    if isinstance(raw, int):
        return raw if 0 < raw <= 255 else None
    if isinstance(raw, str):
        s = raw.strip()
        if s in NAG_GLYPHS:
            return NAG_GLYPHS[s]
        if s.startswith("$"):
            s = s[1:]
        if s.isdigit():
            val = int(s)
            return val if 0 < val <= 255 else None
    return None


def sanitize_nodes(raw: Any) -> list[dict[str, Any]]:
    """Validate & normalise a client-supplied node tree (mainline array).

    Raises ``HTTPException(400/413)`` on malformed or oversized payloads.
    """
    if raw is None:
        return []
    if isinstance(raw, dict) and isinstance(raw.get("moves"), list):
        raw = raw["moves"]
    if not isinstance(raw, list):
        raise api_error(400, "invalid_nodes", "nodes must be an array of moves")
    count = [0]

    def walk(items: Any, depth: int, parent_ply: int | None) -> list[dict[str, Any]]:
        if depth > MAX_VARIATION_DEPTH:
            raise api_error(400, "invalid_nodes", "Variation nesting is too deep")
        if not isinstance(items, list):
            raise api_error(400, "invalid_nodes", "Each line must be an array of moves")
        out: list[dict[str, Any]] = []
        prev_ply = parent_ply
        for item in items:
            if not isinstance(item, dict):
                raise api_error(400, "invalid_nodes", "Each move must be an object")
            count[0] += 1
            if count[0] > MAX_NODES_PER_CHAPTER:
                raise api_error(413, "nodes_too_large", "Too many moves in chapter")
            san = clean_text(item.get("san"), max_len=16)
            if not san or not _SAN_TOKEN_RE.match(san.rstrip("!?")):
                raise api_error(400, "invalid_nodes", "Invalid SAN in move tree")
            san = san.rstrip("!?")
            uci = clean_text(item.get("uci"), max_len=8)
            if uci and not _UCI_RE.match(uci):
                raise api_error(400, "invalid_nodes", "Invalid UCI in move tree")
            fen_raw = item.get("fen")
            fen: str | None = None
            if fen_raw:
                fen = clean_text(fen_raw, max_len=120)
                if not _FEN_CHARS_RE.match(fen):
                    raise api_error(400, "invalid_nodes", "Invalid FEN in move tree")
            try:
                ply = int(item.get("ply")) if item.get("ply") is not None else None
            except (TypeError, ValueError):
                ply = None
            if ply is None or ply < 1 or ply > 2000:
                ply = (prev_ply + 1) if prev_ply is not None else 1
            nags: list[int] = []
            raw_nags = item.get("nags") or []
            if not isinstance(raw_nags, list):
                raw_nags = [raw_nags]
            for n in raw_nags[:16]:
                val = _parse_nag(n)
                if val is not None and val not in nags and len(nags) < 8:
                    nags.append(val)
            shapes: list[dict[str, str]] = []
            raw_shapes = item.get("shapes") or []
            if isinstance(raw_shapes, list):
                for sh in raw_shapes[:64]:
                    if not isinstance(sh, dict):
                        continue
                    orig = str(sh.get("orig") or "").strip().lower()
                    dest_raw = sh.get("dest")
                    brush_raw = str(sh.get("brush") or "green").strip()
                    brush = _SHAPE_BRUSH_CANONICAL.get(brush_raw.lower())
                    if not _SQUARE_RE.match(orig) or brush is None:
                        continue
                    shape: dict[str, str] = {"brush": brush, "orig": orig}
                    if dest_raw is not None and str(dest_raw).strip() != "":
                        dest = str(dest_raw).strip().lower()
                        if not _SQUARE_RE.match(dest):
                            continue
                        if dest != orig:
                            shape["dest"] = dest
                    shapes.append(shape)
            node_id = clean_text(item.get("id"), max_len=32) or f"n{count[0]}"
            variations: list[list[dict[str, Any]]] = []
            raw_vars = item.get("variations") or []
            if not isinstance(raw_vars, list):
                raise api_error(400, "invalid_nodes", "variations must be an array of lines")
            for var in raw_vars[:16]:
                sub = walk(var, depth + 1, (ply - 1) if ply > 1 else None)
                if sub:
                    variations.append(sub)
            out.append({
                "id": node_id,
                "ply": ply,
                "san": san,
                "uci": uci,
                "fen": fen,
                "comment": clean_text(item.get("comment"), max_len=2000, multiline=True),
                "nags": nags,
                "shapes": shapes,
                "variations": variations,
            })
            prev_ply = ply
        return out

    nodes = walk(raw, 0, None)
    if len(_json_dumps(nodes).encode("utf-8")) > MAX_STUDY_PAYLOAD_BYTES:
        raise api_error(413, "nodes_too_large", "Chapter move tree exceeds 256 KiB")
    return nodes


def _pgn_header_value(value: Any) -> str:
    text = _ALL_CONTROL_RE.sub(" ", str(value if value is not None else ""))
    return text.replace("\\", "\\\\").replace('"', '\\"')[:200]


def _comment_text(comment: str, shapes: list[dict[str, str]]) -> str:
    parts: list[str] = []
    csl: list[str] = []
    cal: list[str] = []
    for s in shapes:
        if not isinstance(s, dict):
            continue
        orig = str(s.get("orig") or "").strip().lower()
        dest = str(s.get("dest") or "").strip().lower()
        if not _SQUARE_RE.match(orig):
            continue
        code = _SHAPE_BRUSH_CODES.get(str(s.get("brush") or "green"), "G")
        if dest and dest != orig and _SQUARE_RE.match(dest):
            cal.append(f"{code}{orig}{dest}")
        else:
            csl.append(f"{code}{orig}")
    if csl:
        parts.append(f"[%csl {','.join(csl)}]")
    if cal:
        parts.append(f"[%cal {','.join(cal)}]")
    if comment:
        parts.append(comment.replace("}", ")").replace("{", "("))
    return " ".join(parts)


def nodes_to_movetext(nodes: list[dict[str, Any]]) -> str:
    out: list[str] = []

    def emit_line(line: list[dict[str, Any]]) -> None:
        need_number = True
        for node in line:
            if not isinstance(node, dict):
                continue
            san = str(node.get("san") or "").strip()
            if not san:
                continue
            ply = int(node.get("ply") or 1)
            move_no = (ply + 1) // 2
            white_to_move = ply % 2 == 1
            if white_to_move:
                out.append(f"{move_no}.")
            elif need_number:
                out.append(f"{move_no}...")
            out.append(san)
            for nag in node.get("nags") or []:
                out.append(f"${int(nag)}")
            comment = _comment_text(str(node.get("comment") or ""), list(node.get("shapes") or []))
            need_number = False
            if comment:
                out.append("{" + comment + "}")
                need_number = True
            for var in node.get("variations") or []:
                if not isinstance(var, list) or not var:
                    continue
                out.append("(")
                emit_line(var)
                out.append(")")
                need_number = True

    emit_line(nodes)
    return " ".join(out)


def build_study_pgn(study: dict[str, Any], chapters: list[dict[str, Any]]) -> str:
    chunks: list[str] = []
    for ch in chapters:
        headers = [
            ("Event", f"{study['name']}: {ch['name']}"),
            ("Site", f"https://play.chesswizapp.com/studies/{study['id']}"),
            ("Date", "????.??.??"),
            ("Round", str(int(ch.get("orderIndex", 0)) + 1)),
            ("White", "?"),
            ("Black", "?"),
            ("Result", "*"),
            ("Annotator", study.get("ownerUsername") or "?"),
            ("StudyName", study["name"]),
            ("ChapterName", ch["name"]),
            ("Orientation", ch.get("orientation") or "white"),
        ]
        initial_fen = ch.get("initialFen") or START_FEN
        if initial_fen != START_FEN:
            headers.append(("SetUp", "1"))
            headers.append(("FEN", initial_fen))
        lines = [f'[{k} "{_pgn_header_value(v)}"]' for k, v in headers]
        nodes = ch.get("nodes") or []
        if nodes:
            movetext = nodes_to_movetext(nodes)
        elif ch.get("pgn"):
            _, body = _split_headers(normalize_pgn_text(str(ch["pgn"])))
            movetext = re.sub(r"\s*(1-0|0-1|1/2-1/2|\*)\s*$", "", body.strip())
        else:
            movetext = ""
        movetext = (movetext + " *").strip()
        chunks.append("\n".join(lines) + "\n\n" + movetext)
    return ("\n\n".join(chunks) + "\n") if chunks else ""


def _flatten_mainline(nodes: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return [n for n in nodes]


def parse_pgn_games(text: str, *, max_games: int = MAX_BROADCAST_GAMES) -> list[dict[str, Any]]:
    """Parse multi-game PGN into broadcast game summaries."""
    games: list[dict[str, Any]] = []
    for idx, chunk in enumerate(split_pgn_games(text)[:max_games]):
        headers, body = _split_headers(chunk)
        initial_fen = START_FEN
        raw_fen = headers.get("FEN")
        if raw_fen:
            try:
                initial_fen = validate_fen(raw_fen)
            except HTTPException:
                initial_fen = START_FEN
        nodes, result_token = parse_pgn_to_nodes(body, initial_fen, max_nodes=MAX_RESOLVED_PLIES * 4)
        mainline = _flatten_mainline(nodes)
        sans = [n["san"] for n in mainline]
        ucis: list[str] = []
        final_fen = initial_fen
        for n in mainline:
            if not n.get("uci") or not n.get("fen"):
                break
            ucis.append(n["uci"])
            final_fen = n["fen"]
        result = headers.get("Result") or result_token or "*"
        if result not in ("1-0", "0-1", "1/2-1/2", "*"):
            result = "*"
        games.append({
            "index": idx,
            "white": headers.get("White", "?")[:100],
            "black": headers.get("Black", "?")[:100],
            "whiteElo": headers.get("WhiteElo", "")[:8],
            "blackElo": headers.get("BlackElo", "")[:8],
            "result": result,
            "eco": headers.get("ECO", "")[:8],
            "event": headers.get("Event", "")[:120],
            "round": headers.get("Round", "")[:16],
            "date": headers.get("Date", "")[:16],
            "initialFen": initial_fen,
            "fen": final_fen,
            "moves": sans,
            "uci": ucis,
            "pgn": chunk[:64 * 1024],
        })
    return games


# ---------------------------------------------------------------------------
# Studies
# ---------------------------------------------------------------------------


class CreateStudyBody(BaseModel):
    name: str
    description: str | None = None
    visibility: str | None = "public"


class CreateChapterBody(BaseModel):
    name: str | None = None
    initialFen: str | None = None
    orientation: str | None = None
    pgn: str | None = None


class PatchChapterBody(BaseModel):
    name: str | None = None
    orientation: str | None = None
    pgn: str | None = None
    nodes: Any = None


def _study_summary(row: Any, viewer_id: str | None, chapter_count: int) -> dict[str, Any]:
    return {
        "id": str(row.id),
        "name": str(row.name),
        "description": str(row.description or ""),
        "ownerId": str(row.owner_id),
        "ownerUsername": str(row.owner_username or ""),
        "visibility": str(row.visibility or "public"),
        "createdAt": _int(row.created_at),
        "updatedAt": _int(row.updated_at),
        "chapterCount": int(chapter_count),
        "isOwner": bool(viewer_id and viewer_id == str(row.owner_id)),
    }


def _chapter_view(row: Any) -> dict[str, Any]:
    return {
        "id": str(row.id),
        "studyId": str(row.study_id),
        "orderIndex": int(row.order_index or 0),
        "name": str(row.name),
        "initialFen": str(row.initial_fen or START_FEN),
        "orientation": str(row.orientation or "white"),
        "pgn": str(row.pgn or ""),
        "nodes": _json_loads(row.nodes_json, []),
        "updatedAt": _int(row.updated_at),
    }


def _load_study_detail(session: Any, study_id: str, viewer_id: str | None) -> dict[str, Any]:
    row = session.get(IcsStudy, study_id)
    if row is None:
        raise api_error(404, "study_not_found", "Study not found")
    if str(row.visibility) == "private" and viewer_id != str(row.owner_id):
        raise api_error(403, "study_private", "This study is private")
    chapters = session.execute(
        select(IcsStudyChapter)
        .where(IcsStudyChapter.study_id == study_id)
        .order_by(IcsStudyChapter.order_index.asc(), IcsStudyChapter.id.asc())
    ).scalars().all()
    chapter_views = [_chapter_view(c) for c in chapters]
    study = _study_summary(row, viewer_id, len(chapter_views))
    study["chapters"] = chapter_views
    return {"study": study, "chapters": chapter_views}


def _require_owned_study(session: Any, study_id: str, user_id: str) -> Any:
    row = session.get(IcsStudy, study_id)
    if row is None:
        raise api_error(404, "study_not_found", "Study not found")
    if str(row.owner_id) != user_id:
        if str(row.visibility) == "private":
            raise api_error(403, "study_private", "This study is private")
        raise api_error(403, "not_study_owner", "Only the study owner can do this")
    return row


@router.get("/api/studies")
async def list_studies(
    request: Request,
    q: str = "",
    owner: str = "",
    limit: int = 50,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    viewer = await resolve_account(request, authorization)
    viewer_id = viewer["id"] if viewer else None
    query = clean_text(q, max_len=64)
    owner_q = clean_text(owner, max_len=64).lower()
    cap = clamp_limit(limit)

    def _run() -> list[dict[str, Any]]:
        with get_session_factory()() as session:
            vis_cond = IcsStudy.visibility == "public"
            if viewer_id:
                vis_cond = or_(vis_cond, IcsStudy.owner_id == viewer_id)
            conds = [vis_cond]
            if query:
                conds.append(func.lower(IcsStudy.name).contains(query.lower(), autoescape=True))
            if owner_q:
                conds.append(func.lower(IcsStudy.owner_username) == owner_q)
            rows = session.execute(
                select(IcsStudy).where(*conds).order_by(IcsStudy.updated_at.desc(), IcsStudy.id.asc()).limit(cap)
            ).scalars().all()
            ids = [str(r.id) for r in rows]
            counts: dict[str, int] = {}
            if ids:
                for sid, cnt in session.execute(
                    select(IcsStudyChapter.study_id, func.count())
                    .where(IcsStudyChapter.study_id.in_(ids))
                    .group_by(IcsStudyChapter.study_id)
                ).all():
                    counts[str(sid)] = int(cnt)
            return [_study_summary(r, viewer_id, counts.get(str(r.id), 0)) for r in rows]

    return {"studies": await run_db(_run)}


@router.post("/api/studies")
async def create_study(
    body: CreateStudyBody,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)
    name = require_name(body.name, field="name", min_len=1, max_len=100)
    description = clean_text(body.description, max_len=1000, multiline=True)
    visibility = (body.visibility or "public").strip().lower()
    if visibility not in STUDY_VISIBILITIES:
        raise api_error(400, "invalid_visibility", "visibility must be public, unlisted, or private")

    def _run() -> dict[str, Any]:
        sf = get_session_factory()
        now = now_ms()
        study_id = new_id("study")
        with sf.begin() as session:
            owned = int(session.execute(
                select(func.count()).select_from(IcsStudy).where(IcsStudy.owner_id == user["id"])
            ).scalar_one())
            if owned >= MAX_STUDIES_PER_OWNER:
                raise api_error(400, "too_many_studies", f"You can own at most {MAX_STUDIES_PER_OWNER} studies")
            session.add(IcsStudy(
                id=study_id,
                name=name,
                description=description,
                owner_id=user["id"],
                owner_username=user["username"],
                visibility=visibility,
                created_at=now,
                updated_at=now,
            ))
            session.flush()
            session.add(IcsStudyChapter(
                id=new_id("chap"),
                study_id=study_id,
                order_index=0,
                name="Chapter 1",
                initial_fen=START_FEN,
                orientation="white",
                pgn="",
                nodes_json="[]",
                updated_at=now,
            ))
        with sf() as session:
            return _load_study_detail(session, study_id, user["id"])

    return await run_db(_run)


@router.get("/api/studies/{study_id}")
async def get_study(
    study_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    viewer = await resolve_account(request, authorization)
    viewer_id = viewer["id"] if viewer else None

    def _run() -> dict[str, Any]:
        with get_session_factory()() as session:
            return _load_study_detail(session, study_id[:64], viewer_id)

    return await run_db(_run)


@router.delete("/api/studies/{study_id}")
async def delete_study(
    study_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)

    def _run() -> None:
        with get_session_factory().begin() as session:
            row = _require_owned_study(session, study_id[:64], user["id"])
            session.execute(delete(IcsStudyChapter).where(IcsStudyChapter.study_id == row.id))
            session.delete(row)

    await run_db(_run)
    emit_event({"type": "study.deleted", "studyId": study_id[:64]})
    return {"ok": True}


@router.post("/api/studies/{study_id}/chapters")
async def add_chapter(
    study_id: str,
    body: CreateChapterBody,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)
    orientation = (body.orientation or "white").strip().lower()
    if orientation not in ORIENTATIONS:
        raise api_error(400, "invalid_orientation", "orientation must be white or black")
    pgn = normalize_pgn_text(body.pgn or "")
    if len(pgn.encode("utf-8")) > MAX_STUDY_PAYLOAD_BYTES:
        raise api_error(413, "pgn_too_large", "Chapter PGN exceeds 256 KiB")
    initial_fen = validate_fen(body.initialFen) if body.initialFen and body.initialFen.strip() else None

    nodes: list[dict[str, Any]] = []
    stored_pgn = ""
    if pgn.strip():
        games = split_pgn_games(pgn)
        first = games[0] if games else ""
        headers, movetext = _split_headers(first)
        if initial_fen is None and headers.get("FEN"):
            initial_fen = validate_fen(headers["FEN"])
        nodes, _ = await run_db(parse_pgn_to_nodes, movetext, initial_fen or START_FEN)
        stored_pgn = first[:MAX_STUDY_PAYLOAD_BYTES]
    initial_fen = initial_fen or START_FEN

    def _run() -> dict[str, Any]:
        sf = get_session_factory()
        now = now_ms()
        chapter_id = new_id("chap")
        with sf.begin() as session:
            study = _require_owned_study(session, study_id[:64], user["id"])
            existing = session.execute(
                select(func.count(), func.max(IcsStudyChapter.order_index))
                .where(IcsStudyChapter.study_id == study.id)
            ).one()
            count = int(existing[0] or 0)
            if count >= MAX_CHAPTERS_PER_STUDY:
                raise api_error(400, "too_many_chapters", f"A study can have at most {MAX_CHAPTERS_PER_STUDY} chapters")
            next_index = (int(existing[1]) + 1) if existing[1] is not None else 0
            name = clean_text(body.name, max_len=100) or f"Chapter {count + 1}"
            session.add(IcsStudyChapter(
                id=chapter_id,
                study_id=study.id,
                order_index=next_index,
                name=name,
                initial_fen=initial_fen,
                orientation=orientation,
                pgn=stored_pgn,
                nodes_json=_json_dumps(nodes),
                updated_at=now,
            ))
            study.updated_at = now
        with sf() as session:
            detail = _load_study_detail(session, study_id[:64], user["id"])
        detail["chapter"] = next(c for c in detail["chapters"] if c["id"] == chapter_id)
        return detail

    detail = await run_db(_run)
    emit_event({
        "type": "study.chapter.updated",
        "studyId": detail["study"]["id"],
        "chapterId": detail["chapter"]["id"],
        "updatedAt": detail["chapter"]["updatedAt"],
    })
    return detail


@router.patch("/api/studies/{study_id}/chapters/{chapter_id}")
async def patch_chapter(
    study_id: str,
    chapter_id: str,
    body: PatchChapterBody,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)
    content_length = request.headers.get("content-length")
    if content_length and content_length.isdigit() and int(content_length) > MAX_STUDY_PAYLOAD_BYTES * 2:
        raise api_error(413, "payload_too_large", "Chapter update exceeds 256 KiB")
    updates: dict[str, Any] = {}
    if body.name is not None:
        updates["name"] = require_name(body.name, field="name", min_len=1, max_len=100)
    if body.orientation is not None:
        orientation = body.orientation.strip().lower()
        if orientation not in ORIENTATIONS:
            raise api_error(400, "invalid_orientation", "orientation must be white or black")
        updates["orientation"] = orientation
    if body.pgn is not None:
        pgn = normalize_pgn_text(body.pgn)
        if len(pgn.encode("utf-8")) > MAX_STUDY_PAYLOAD_BYTES:
            raise api_error(413, "pgn_too_large", "Chapter PGN exceeds 256 KiB")
        updates["pgn"] = pgn.strip()
    if body.nodes is not None:
        sanitized_nodes = sanitize_nodes(body.nodes)
        updates["nodes_json"] = _json_dumps(sanitized_nodes)
        if "pgn" not in updates:
            updates["pgn"] = nodes_to_movetext(sanitized_nodes)
    if not updates:
        raise api_error(400, "empty_update", "Nothing to update")

    def _run() -> dict[str, Any]:
        sf = get_session_factory()
        now = now_ms()
        with sf.begin() as session:
            study = _require_owned_study(session, study_id[:64], user["id"])
            chapter = session.get(IcsStudyChapter, chapter_id[:64])
            if chapter is None or str(chapter.study_id) != str(study.id):
                raise api_error(404, "chapter_not_found", "Chapter not found")
            if "pgn" in updates and "nodes_json" not in updates and updates["pgn"]:
                headers, movetext = _split_headers(split_pgn_games(updates["pgn"])[0] if split_pgn_games(updates["pgn"]) else "")
                nodes, _ = parse_pgn_to_nodes(movetext, str(chapter.initial_fen or START_FEN))
                updates["nodes_json"] = _json_dumps(nodes)
            total = len(updates.get("pgn", chapter.pgn or "").encode("utf-8")) + len(
                updates.get("nodes_json", chapter.nodes_json or "").encode("utf-8")
            )
            if total > MAX_STUDY_PAYLOAD_BYTES * 2:
                raise api_error(413, "payload_too_large", "Chapter content exceeds the size limit")
            for key, val in updates.items():
                setattr(chapter, key, val)
            chapter.updated_at = now
            study.updated_at = now
        with sf() as session:
            detail = _load_study_detail(session, study_id[:64], user["id"])
        detail["chapter"] = next(c for c in detail["chapters"] if c["id"] == chapter_id[:64])
        return detail

    detail = await run_db(_run)
    emit_event({
        "type": "study.chapter.updated",
        "studyId": detail["study"]["id"],
        "chapterId": detail["chapter"]["id"],
        "updatedAt": detail["chapter"]["updatedAt"],
        "chapter": detail["chapter"] if detail["study"]["visibility"] != "private" else None,
    })
    return detail


@router.get("/api/studies/{study_id}/pgn")
async def export_study_pgn(
    study_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> Response:
    viewer = await resolve_account(request, authorization)
    viewer_id = viewer["id"] if viewer else None

    def _run() -> tuple[str, str]:
        with get_session_factory()() as session:
            detail = _load_study_detail(session, study_id[:64], viewer_id)
        return safe_filename_stem(detail["study"]["name"]), build_study_pgn(detail["study"], detail["chapters"])

    stem, body = await run_db(_run)
    return Response(
        content=body,
        media_type="text/plain; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="{stem}.pgn"'},
    )


# ---------------------------------------------------------------------------
# Teams / Clubs
# ---------------------------------------------------------------------------


class CreateTeamBody(BaseModel):
    name: str
    slug: str | None = None
    description: str | None = None


def _slugify(name: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")
    return re.sub(r"-{2,}", "-", slug)[:32].strip("-")


def _team_view(row: Any) -> dict[str, Any]:
    return {
        "id": str(row.id),
        "slug": str(row.slug),
        "name": str(row.name),
        "description": str(row.description or ""),
        "leaderId": str(row.leader_id),
        "leaderUsername": str(row.leader_username or ""),
        "memberCount": int(row.member_count or 0),
        "createdAt": _int(row.created_at),
    }


def _load_team_detail(session: Any, slug: str, viewer_id: str | None) -> dict[str, Any]:
    team = session.execute(select(IcsTeam).where(IcsTeam.slug == slug)).scalar_one_or_none()
    if team is None:
        raise api_error(404, "team_not_found", "Team not found")
    members = session.execute(
        select(IcsTeamMember)
        .where(IcsTeamMember.team_id == team.id)
        .order_by(IcsTeamMember.joined_at.asc(), IcsTeamMember.user_id.asc())
        .limit(500)
    ).scalars().all()
    member_views = [
        {
            "userId": str(m.user_id),
            "username": str(m.username or ""),
            "role": str(m.role or "member"),
            "joinedAt": _int(m.joined_at),
        }
        for m in members
    ]
    member_views.sort(key=lambda m: (0 if m["role"] == "leader" else 1, m["joinedAt"]))
    my_role = None
    if viewer_id:
        mine = session.get(IcsTeamMember, (team.id, viewer_id))
        if mine is not None:
            my_role = str(mine.role or "member")
    return {
        "team": _team_view(team),
        "members": member_views,
        "isMember": my_role is not None,
        "myRole": my_role,
    }


def _recount_members(session: Any, team: Any) -> None:
    team.member_count = int(session.execute(
        select(func.count()).select_from(IcsTeamMember).where(IcsTeamMember.team_id == team.id)
    ).scalar_one())


def _normalize_slug_param(slug: str) -> str:
    val = (slug or "").strip().lower()
    if not TEAM_SLUG_RE.match(val):
        raise api_error(404, "team_not_found", "Team not found")
    return val


@router.get("/api/teams")
async def list_teams(q: str = "", limit: int = 50) -> dict[str, Any]:
    query = clean_text(q, max_len=64).lower()
    cap = clamp_limit(limit)

    def _run() -> list[dict[str, Any]]:
        with get_session_factory()() as session:
            stmt = select(IcsTeam)
            if query:
                stmt = stmt.where(or_(
                    func.lower(IcsTeam.name).contains(query, autoescape=True),
                    IcsTeam.slug.contains(query, autoescape=True),
                ))
            rows = session.execute(
                stmt.order_by(IcsTeam.member_count.desc(), IcsTeam.created_at.desc()).limit(cap)
            ).scalars().all()
            return [_team_view(r) for r in rows]

    return {"teams": await run_db(_run)}


@router.post("/api/teams")
async def create_team(
    body: CreateTeamBody,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)
    name = require_name(body.name, field="name", min_len=3, max_len=64)
    raw_slug = body.slug.strip() if body.slug is not None and body.slug.strip() != "" else _slugify(name)
    if not TEAM_SLUG_RE.match(raw_slug):
        raise api_error(400, "invalid_slug", "slug must be 3-32 characters of a-z, 0-9, or '-'")
    description = clean_text(body.description, max_len=1000, multiline=True)

    def _run() -> dict[str, Any]:
        sf = get_session_factory()
        now = now_ms()
        team_id = new_id("team")
        with sf.begin() as session:
            if session.execute(select(IcsTeam.id).where(IcsTeam.slug == raw_slug)).first() is not None:
                raise api_error(409, "slug_taken", "That team URL is already taken")
            led = int(session.execute(
                select(func.count()).select_from(IcsTeam).where(IcsTeam.leader_id == user["id"])
            ).scalar_one())
            if led >= MAX_TEAMS_LED_PER_USER:
                raise api_error(400, "too_many_teams", f"You can lead at most {MAX_TEAMS_LED_PER_USER} teams")
            session.add(IcsTeam(
                id=team_id,
                slug=raw_slug,
                name=name,
                description=description,
                leader_id=user["id"],
                leader_username=user["username"],
                member_count=1,
                created_at=now,
            ))
            session.flush()
            session.add(IcsTeamMember(
                team_id=team_id,
                user_id=user["id"],
                username=user["username"],
                role="leader",
                joined_at=now,
            ))
        with sf() as session:
            return _load_team_detail(session, raw_slug, user["id"])

    try:
        return await run_db(_run)
    except HTTPException:
        raise
    except Exception as exc:  # unique-constraint race on slug
        if "unique" in str(exc).lower() or "integrity" in type(exc).__name__.lower():
            raise api_error(409, "slug_taken", "That team URL is already taken") from exc
        raise


@router.get("/api/teams/{slug}")
async def get_team(
    slug: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    clean_slug = _normalize_slug_param(slug)
    viewer = await resolve_account(request, authorization)
    viewer_id = viewer["id"] if viewer else None

    def _run() -> dict[str, Any]:
        with get_session_factory()() as session:
            return _load_team_detail(session, clean_slug, viewer_id)

    return await run_db(_run)


@router.post("/api/teams/{slug}/join")
async def join_team(
    slug: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)
    clean_slug = _normalize_slug_param(slug)

    def _run() -> dict[str, Any]:
        sf = get_session_factory()
        with sf.begin() as session:
            team = session.execute(select(IcsTeam).where(IcsTeam.slug == clean_slug)).scalar_one_or_none()
            if team is None:
                raise api_error(404, "team_not_found", "Team not found")
            if session.get(IcsTeamMember, (team.id, user["id"])) is None:
                session.add(IcsTeamMember(
                    team_id=team.id,
                    user_id=user["id"],
                    username=user["username"],
                    role="member",
                    joined_at=now_ms(),
                ))
                session.flush()
                _recount_members(session, team)
        with sf() as session:
            return _load_team_detail(session, clean_slug, user["id"])

    return await run_db(_run)


@router.post("/api/teams/{slug}/leave")
async def leave_team(
    slug: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)
    clean_slug = _normalize_slug_param(slug)

    def _run() -> dict[str, Any]:
        sf = get_session_factory()
        with sf.begin() as session:
            team = session.execute(select(IcsTeam).where(IcsTeam.slug == clean_slug)).scalar_one_or_none()
            if team is None:
                raise api_error(404, "team_not_found", "Team not found")
            membership = session.get(IcsTeamMember, (team.id, user["id"]))
            if membership is not None:
                if str(membership.role) == "leader":
                    other_leaders = session.execute(
                        select(IcsTeamMember)
                        .where(
                            IcsTeamMember.team_id == team.id,
                            IcsTeamMember.user_id != user["id"],
                            IcsTeamMember.role == "leader",
                        )
                        .order_by(IcsTeamMember.joined_at.asc())
                    ).scalars().first()
                    successor = other_leaders or session.execute(
                        select(IcsTeamMember)
                        .where(IcsTeamMember.team_id == team.id, IcsTeamMember.user_id != user["id"])
                        .order_by(IcsTeamMember.joined_at.asc(), IcsTeamMember.user_id.asc())
                    ).scalars().first()
                    if successor is None:
                        raise api_error(
                            400,
                            "last_leader",
                            "You are the last member and leader of this team; it cannot be left without a leader",
                        )
                    successor.role = "leader"
                    if str(team.leader_id) == user["id"]:
                        team.leader_id = successor.user_id
                        team.leader_username = successor.username
                session.delete(membership)
                session.flush()
                _recount_members(session, team)
        with sf() as session:
            return _load_team_detail(session, clean_slug, user["id"])

    return await run_db(_run)


# ---------------------------------------------------------------------------
# Simuls
# ---------------------------------------------------------------------------


class CreateSimulBody(BaseModel):
    name: str
    variant: str | None = "standard"
    timeControl: dict[str, Any] | None = None
    clockExtraMinutes: int | None = 0


def _normalize_simul_tc(raw: Any) -> dict[str, Any]:
    tc = raw if isinstance(raw, dict) else {}
    try:
        base = int(tc.get("baseSeconds", 600))
        inc = int(tc.get("incrementSeconds", 0))
    except (TypeError, ValueError) as exc:
        raise api_error(400, "invalid_time_control", "Invalid timeControl") from exc
    if isinstance(tc.get("baseSeconds"), bool) or isinstance(tc.get("incrementSeconds"), bool):
        raise api_error(400, "invalid_time_control", "Invalid timeControl")
    if not 60 <= base <= 10800 or not 0 <= inc <= 180:
        raise api_error(
            400,
            "invalid_time_control",
            "baseSeconds must be 60-10800 and incrementSeconds 0-180 for simuls",
        )
    import play_service as _ps_mod  # noqa: WPS433

    kind = _ps_mod._infer_tc_kind(base, inc)
    return {"kind": kind, "baseSeconds": base, "incrementSeconds": inc}


def _simul_view(row: Any, applicants: list[Any]) -> dict[str, Any]:
    tc = _json_loads(row.time_control_json, {})
    return {
        "id": str(row.id),
        "name": str(row.name),
        "hostId": str(row.host_id),
        "hostUsername": str(row.host_username or ""),
        "variant": str(row.variant or "standard"),
        "timeControl": tc,
        "clockExtraMinutes": int(row.clock_extra_minutes or 0),
        "status": str(row.status or "open"),
        "createdAt": _int(row.created_at),
        "applicantCount": len(applicants),
        "acceptedCount": sum(1 for a in applicants if str(a.status) == "accepted"),
    }


def _applicant_view(row: Any) -> dict[str, Any]:
    return {
        "userId": str(row.user_id),
        "username": str(row.username or ""),
        "rating": int(row.rating) if row.rating is not None else None,
        "status": str(row.status or "pending"),
        "matchId": str(row.match_id) if row.match_id else None,
        "createdAt": _int(row.created_at),
    }


def _load_simul_detail(session: Any, simul_id: str, viewer_id: str | None) -> dict[str, Any]:
    row = session.get(IcsSimul, simul_id)
    if row is None:
        raise api_error(404, "simul_not_found", "Simul not found")
    applicants = session.execute(
        select(IcsSimulApplicant)
        .where(IcsSimulApplicant.simul_id == simul_id)
        .order_by(IcsSimulApplicant.created_at.asc(), IcsSimulApplicant.user_id.asc())
    ).scalars().all()
    my_status = None
    if viewer_id:
        for a in applicants:
            if str(a.user_id) == viewer_id:
                my_status = str(a.status)
    return {
        "simul": _simul_view(row, list(applicants)),
        "applicants": [_applicant_view(a) for a in applicants],
        "isHost": bool(viewer_id and viewer_id == str(row.host_id)),
        "myStatus": my_status,
    }


def _maybe_finish_simul(session: Any, row: Any) -> None:
    """Lazily mark a started simul finished once all its matches are over."""
    if str(row.status) != "started":
        return
    ps = _svc.play_service
    getter = getattr(ps, "get_match", None) if ps is not None else None
    if not callable(getter):
        return
    match_ids = [
        str(a.match_id)
        for a in session.execute(
            select(IcsSimulApplicant).where(
                IcsSimulApplicant.simul_id == row.id,
                IcsSimulApplicant.match_id.is_not(None),
            )
        ).scalars().all()
    ]
    if not match_ids:
        return
    for mid in match_ids:
        try:
            match = getter(mid)
        except Exception:
            return
        if isinstance(match, dict) and match.get("status") == "playing":
            return
    row.status = "finished"


def _rating_for(user_id: str, variant: str, tc: dict[str, Any]) -> int:
    acct = get_account_service()
    getter = getattr(acct, "get_perf_rating_value", None) if acct is not None else None
    if not callable(getter):
        return 1500
    try:
        import rating as _rating  # noqa: WPS433

        perf = _rating.perf_for_match(variant, tc)
        return int(getter(user_id, perf))
    except Exception:
        return 1500


@router.get("/api/simuls")
async def list_simuls(status: str = "", limit: int = 50) -> dict[str, Any]:
    status_q = (status or "").strip().lower()
    if status_q in ("", "all"):
        status_q = ""
    elif status_q == "created":
        status_q = "open"
    elif status_q not in SIMUL_STATUSES:
        raise api_error(400, "invalid_status", "status must be open, started, finished, or all")
    cap = clamp_limit(limit)

    def _run() -> list[dict[str, Any]]:
        with get_session_factory().begin() as session:
            stmt = select(IcsSimul)
            if status_q:
                stmt = stmt.where(IcsSimul.status == status_q)
            rows = session.execute(stmt.order_by(IcsSimul.created_at.desc()).limit(cap)).scalars().all()
            out = []
            for r in rows:
                _maybe_finish_simul(session, r)
                apps = session.execute(
                    select(IcsSimulApplicant).where(IcsSimulApplicant.simul_id == r.id)
                ).scalars().all()
                out.append(_simul_view(r, list(apps)))
            if status_q:
                out = [s for s in out if s["status"] == status_q]
            return out

    return {"simuls": await run_db(_run)}


@router.post("/api/simuls")
async def create_simul(
    body: CreateSimulBody,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)
    name = require_name(body.name, field="name", min_len=3, max_len=80)
    variant = (body.variant or "standard").strip()
    if variant not in VALID_VARIANTS:
        raise api_error(400, "invalid_variant", "Unsupported variant")
    tc = _normalize_simul_tc(body.timeControl or {"baseSeconds": 600, "incrementSeconds": 0})
    extra = body.clockExtraMinutes if body.clockExtraMinutes is not None else 0
    if isinstance(extra, bool) or not 0 <= int(extra) <= 60:
        raise api_error(400, "invalid_clock_extra", "clockExtraMinutes must be 0-60")

    def _run() -> dict[str, Any]:
        sf = get_session_factory()
        simul_id = new_id("simul")
        with sf.begin() as session:
            open_count = int(session.execute(
                select(func.count()).select_from(IcsSimul).where(
                    IcsSimul.host_id == user["id"], IcsSimul.status == "open"
                )
            ).scalar_one())
            if open_count >= MAX_OPEN_SIMULS_PER_HOST:
                raise api_error(400, "too_many_simuls", f"You can host at most {MAX_OPEN_SIMULS_PER_HOST} open simuls")
            session.add(IcsSimul(
                id=simul_id,
                name=name,
                host_id=user["id"],
                host_username=user["username"],
                variant=variant,
                time_control_json=_json_dumps(tc),
                clock_extra_minutes=int(extra),
                status="open",
                created_at=now_ms(),
            ))
        with sf() as session:
            return _load_simul_detail(session, simul_id, user["id"])

    return await run_db(_run)


@router.get("/api/simuls/{simul_id}")
async def get_simul(
    simul_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    viewer = await resolve_account(request, authorization)
    viewer_id = viewer["id"] if viewer else None

    def _run() -> dict[str, Any]:
        sf = get_session_factory()
        with sf.begin() as session:
            row = session.get(IcsSimul, simul_id[:64])
            if row is not None:
                _maybe_finish_simul(session, row)
        with sf() as session:
            return _load_simul_detail(session, simul_id[:64], viewer_id)

    return await run_db(_run)


@router.post("/api/simuls/{simul_id}/join")
async def join_simul(
    simul_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)

    def _run() -> dict[str, Any]:
        sf = get_session_factory()
        with sf.begin() as session:
            row = session.get(IcsSimul, simul_id[:64])
            if row is None:
                raise api_error(404, "simul_not_found", "Simul not found")
            if str(row.host_id) == user["id"]:
                raise api_error(400, "own_simul", "You cannot join your own simul")
            if str(row.status) != "open":
                raise api_error(400, "simul_not_open", "This simul is no longer accepting players")
            existing = session.get(IcsSimulApplicant, (row.id, user["id"]))
            if existing is None:
                count = int(session.execute(
                    select(func.count()).select_from(IcsSimulApplicant).where(IcsSimulApplicant.simul_id == row.id)
                ).scalar_one())
                if count >= MAX_SIMUL_APPLICANTS:
                    raise api_error(400, "simul_full", "This simul has too many applicants")
                tc = _json_loads(row.time_control_json, {})
                session.add(IcsSimulApplicant(
                    simul_id=row.id,
                    user_id=user["id"],
                    username=user["username"],
                    rating=_rating_for(user["id"], str(row.variant), tc),
                    status="pending",
                    match_id=None,
                    created_at=now_ms(),
                ))
        with sf() as session:
            return _load_simul_detail(session, simul_id[:64], user["id"])

    detail = await run_db(_run)
    emit_event({"type": "simul.updated", "simulId": detail["simul"]["id"], "hostId": detail["simul"]["hostId"]})
    return detail


def _set_applicant_status(simul_id: str, applicant_id: str, user: dict[str, Any], status: str) -> dict[str, Any]:
    sf = get_session_factory()
    with sf.begin() as session:
        row = session.get(IcsSimul, simul_id[:64])
        if row is None:
            raise api_error(404, "simul_not_found", "Simul not found")
        if str(row.host_id) != user["id"]:
            raise api_error(403, "not_simul_host", "Only the simul host can do this")
        if str(row.status) != "open":
            raise api_error(400, "simul_not_open", "This simul has already started")
        applicant = session.get(IcsSimulApplicant, (row.id, applicant_id[:128]))
        if applicant is None:
            raise api_error(404, "applicant_not_found", "Applicant not found")
        if status == "accepted" and str(applicant.status) != "accepted":
            accepted = int(session.execute(
                select(func.count()).select_from(IcsSimulApplicant).where(
                    IcsSimulApplicant.simul_id == row.id, IcsSimulApplicant.status == "accepted"
                )
            ).scalar_one())
            if accepted >= MAX_SIMUL_ACCEPTED:
                raise api_error(400, "simul_full", f"A simul can have at most {MAX_SIMUL_ACCEPTED} boards")
        applicant.status = status
    with sf() as session:
        return _load_simul_detail(session, simul_id[:64], user["id"])


@router.post("/api/simuls/{simul_id}/accept/{user_id}")
async def accept_simul_applicant(
    simul_id: str,
    user_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)
    detail = await run_db(_set_applicant_status, simul_id, user_id, user, "accepted")
    emit_event({"type": "simul.updated", "simulId": detail["simul"]["id"], "hostId": detail["simul"]["hostId"]})
    return detail


@router.post("/api/simuls/{simul_id}/reject/{user_id}")
async def reject_simul_applicant(
    simul_id: str,
    user_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)
    detail = await run_db(_set_applicant_status, simul_id, user_id, user, "rejected")
    emit_event({"type": "simul.updated", "simulId": detail["simul"]["id"], "hostId": detail["simul"]["hostId"]})
    return detail


async def _simul_start_fen(variant: str) -> str:
    if variant in ("standard", "kingOfTheHill"):
        return START_FEN
    try:
        import native_play  # noqa: WPS433

        if variant == "chess960":
            return await native_play.chess960_start()
        starter = getattr(native_play, "variant_start", None)
        if callable(starter):
            res = await starter(variant)
            fen = res.get("fen") if isinstance(res, dict) else res
            if isinstance(fen, str) and fen.strip():
                return fen.strip()
    except Exception as exc:
        log.warning("native start position unavailable for %s: %s", variant, exc)
    raise api_error(503, "variant_unavailable", f"Native rules for {variant} are temporarily unavailable")


def _player_payload(user_id: str, username: str, rating_val: int | None) -> dict[str, Any]:
    return {
        "id": user_id,
        "username": username,
        "name": username,
        "displayName": username,
        "rating": int(rating_val) if rating_val is not None else 1500,
        "isGuest": False,
    }


def create_play_match(
    *,
    white: dict[str, Any],
    black: dict[str, Any],
    variant: str,
    time_control: dict[str, Any],
    start_fen: str,
    white_clock_ms: int,
    black_clock_ms: int,
    meta: dict[str, Any],
) -> dict[str, Any]:
    """Create a real PlayMatch through ``play_service`` with asymmetric clocks.

    Prefers a public ``play_service.create_direct_match(...)`` when available;
    otherwise builds the record with ``play_service``'s own record builder and
    write-through commit so persistence/restart/WS semantics are identical to
    seek- or challenge-created matches. Emits ``match.paired``.
    """
    ps = _svc.play_service
    if ps is None:
        raise api_error(503, "play_unavailable", "Live play service is not available")
    custom_creator = getattr(ps, "create_custom_match", None)
    if callable(custom_creator):
        base_ms = int(time_control.get("baseSeconds", 600)) * 1000
        return custom_creator(
            white,
            black,
            variant=variant,
            time_control=time_control,
            rated=False,
            start_fen=start_fen,
            white_extra_ms=max(0, int(white_clock_ms) - base_ms),
            black_extra_ms=max(0, int(black_clock_ms) - base_ms),
            emit_type="match.paired",
        )
    creator = getattr(ps, "create_direct_match", None)
    if callable(creator):
        return creator(
            white=white,
            black=black,
            variant=variant,
            time_control=time_control,
            rated=False,
            start_fen=start_fen,
            white_clock_ms=white_clock_ms,
            black_clock_ms=black_clock_ms,
            meta=meta,
        )
    import play_service as _ps_mod  # noqa: WPS433

    match, rec = _ps_mod._build_match_record(
        variant=variant,
        time_control=time_control,
        rated=False,
        white=white,
        black=black,
        start_fen=start_fen,
    )
    match["clocks"] = {"whiteMs": int(white_clock_ms), "blackMs": int(black_clock_ms)}
    match.update(meta)
    with ps._lock:  # noqa: SLF001 - same write-through path as PlayService.accept_challenge
        ps._records[match["id"]] = rec  # noqa: SLF001
        ps._commit(matches={match["id"]: rec})  # noqa: SLF001
        match_copy = dict(match)
    try:
        import metrics  # noqa: WPS433

        metrics.play_match_started()
    except Exception:
        pass
    ps._emit({"type": "match.paired", "match": match_copy})  # noqa: SLF001
    return match_copy


@router.post("/api/simuls/{simul_id}/start")
async def start_simul(
    simul_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)
    if _svc.play_service is None:
        raise api_error(503, "play_unavailable", "Live play service is not available")

    def _claim() -> tuple[dict[str, Any], list[dict[str, Any]]]:
        with get_session_factory().begin() as session:
            row = session.get(IcsSimul, simul_id[:64])
            if row is None:
                raise api_error(404, "simul_not_found", "Simul not found")
            if str(row.host_id) != user["id"]:
                raise api_error(403, "not_simul_host", "Only the simul host can start it")
            if str(row.status) != "open":
                raise api_error(400, "simul_not_open", "This simul has already started")
            accepted = session.execute(
                select(IcsSimulApplicant)
                .where(IcsSimulApplicant.simul_id == row.id, IcsSimulApplicant.status == "accepted")
                .order_by(IcsSimulApplicant.created_at.asc())
            ).scalars().all()
            if not accepted:
                raise api_error(400, "no_accepted_players", "Accept at least one player before starting")
            row.status = "started"  # claim atomically so a double-click cannot start twice
            simul = {
                "id": str(row.id),
                "hostId": str(row.host_id),
                "hostUsername": str(row.host_username or user["username"]),
                "variant": str(row.variant or "standard"),
                "tc": _json_loads(row.time_control_json, {}),
                "extra": int(row.clock_extra_minutes or 0),
            }
            players = [
                {"userId": str(a.user_id), "username": str(a.username or ""), "rating": a.rating}
                for a in accepted
            ]
            return simul, players

    simul, players = await run_db(_claim)
    try:
        start_fen = await _simul_start_fen(simul["variant"])
    except HTTPException:
        await run_db(_set_simul_status, simul["id"], "open")
        raise
    tc = dict(simul["tc"])
    base_ms = int(tc.get("baseSeconds", 600)) * 1000
    host_ms = base_ms + simul["extra"] * 60 * 1000
    host_rating = await run_db(_rating_for, simul["hostId"], simul["variant"], tc)
    host_player = _player_payload(simul["hostId"], simul["hostUsername"], host_rating)

    def _create_all() -> list[dict[str, Any]]:
        created: list[dict[str, Any]] = []
        for p in players:
            challenger = _player_payload(p["userId"], p["username"], p["rating"])
            match = create_play_match(
                white=host_player,
                black=challenger,
                variant=simul["variant"],
                time_control=tc,
                start_fen=start_fen,
                white_clock_ms=host_ms,
                black_clock_ms=base_ms,
                meta={"simulId": simul["id"]},
            )
            created.append(match)
        return created

    try:
        matches = await run_db(_create_all)
    except HTTPException:
        await run_db(_set_simul_status, simul["id"], "open")
        raise
    except Exception as exc:
        log.exception("simul %s start failed", simul["id"])
        await run_db(_set_simul_status, simul["id"], "open")
        raise api_error(500, "simul_start_failed", "Could not start the simul") from exc

    by_user = {m["black"]["id"]: m["id"] for m in matches}

    def _store() -> dict[str, Any]:
        sf = get_session_factory()
        with sf.begin() as session:
            for uid, mid in by_user.items():
                applicant = session.get(IcsSimulApplicant, (simul["id"], uid))
                if applicant is not None:
                    applicant.match_id = mid
        with sf() as session:
            return _load_simul_detail(session, simul["id"], user["id"])

    detail = await run_db(_store)
    detail["matches"] = matches
    emit_event({"type": "simul.started", "simulId": simul["id"], "hostId": simul["hostId"], "matchIds": list(by_user.values())})
    return detail


def _set_simul_status(simul_id: str, status: str) -> None:
    with get_session_factory().begin() as session:
        row = session.get(IcsSimul, simul_id)
        if row is not None:
            row.status = status


# ---------------------------------------------------------------------------
# Broadcasts
# ---------------------------------------------------------------------------


class CreateBroadcastBody(BaseModel):
    name: str
    description: str | None = None
    pgn: str | None = None


class PushBroadcastPgnBody(BaseModel):
    pgn: str
    status: str | None = None


def _broadcast_view(row: Any, viewer_id: str | None) -> dict[str, Any]:
    games = _json_loads(row.games_json, [])
    return {
        "id": str(row.id),
        "name": str(row.name),
        "description": str(row.description or ""),
        "ownerId": str(row.owner_id),
        "ownerUsername": str(row.owner_username or ""),
        "status": str(row.status or "live"),
        "createdAt": _int(row.created_at),
        "updatedAt": _int(row.updated_at),
        "gameCount": len(games),
        "isOwner": bool(viewer_id and viewer_id == str(row.owner_id)),
    }


def _load_broadcast_detail(session: Any, broadcast_id: str, viewer_id: str | None) -> dict[str, Any]:
    row = session.get(IcsBroadcast, broadcast_id)
    if row is None:
        raise api_error(404, "broadcast_not_found", "Broadcast not found")
    games = _json_loads(row.games_json, [])
    broadcast = _broadcast_view(row, viewer_id)
    broadcast["pgn"] = str(row.pgn or "")
    broadcast["games"] = games
    return {"broadcast": broadcast, "games": games, "isOwner": broadcast["isOwner"]}


def _check_broadcast_pgn(raw: str | None) -> str:
    pgn = normalize_pgn_text(raw or "")
    if len(pgn.encode("utf-8")) > MAX_BROADCAST_PGN_BYTES:
        raise api_error(413, "pgn_too_large", "Broadcast PGN exceeds 512 KiB")
    return pgn.strip()


@router.get("/api/broadcasts")
async def list_broadcasts(
    request: Request,
    status: str = "",
    limit: int = 50,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    status_q = (status or "").strip().lower()
    if status_q == "all":
        status_q = ""
    if status_q and status_q not in BROADCAST_STATUSES:
        raise api_error(400, "invalid_status", "status must be live, finished, or all")
    viewer = await resolve_account(request, authorization)
    viewer_id = viewer["id"] if viewer else None
    cap = clamp_limit(limit)

    def _run() -> list[dict[str, Any]]:
        with get_session_factory()() as session:
            stmt = select(IcsBroadcast)
            if status_q:
                stmt = stmt.where(IcsBroadcast.status == status_q)
            rows = session.execute(stmt.order_by(IcsBroadcast.updated_at.desc()).limit(cap)).scalars().all()
            return [_broadcast_view(r, viewer_id) for r in rows]

    return {"broadcasts": await run_db(_run)}


@router.post("/api/broadcasts")
async def create_broadcast(
    body: CreateBroadcastBody,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)
    name = require_name(body.name, field="name", min_len=3, max_len=100)
    description = clean_text(body.description, max_len=2000, multiline=True)
    pgn = _check_broadcast_pgn(body.pgn)
    games = await run_db(parse_pgn_games, pgn) if pgn else []

    def _run() -> dict[str, Any]:
        sf = get_session_factory()
        now = now_ms()
        bid = new_id("bcast")
        with sf.begin() as session:
            owned = int(session.execute(
                select(func.count()).select_from(IcsBroadcast).where(IcsBroadcast.owner_id == user["id"])
            ).scalar_one())
            if owned >= MAX_BROADCASTS_PER_OWNER:
                raise api_error(400, "too_many_broadcasts", f"You can own at most {MAX_BROADCASTS_PER_OWNER} broadcasts")
            session.add(IcsBroadcast(
                id=bid,
                name=name,
                description=description,
                owner_id=user["id"],
                owner_username=user["username"],
                status="live",
                pgn=pgn,
                games_json=_json_dumps(games),
                created_at=now,
                updated_at=now,
            ))
        with sf() as session:
            return _load_broadcast_detail(session, bid, user["id"])

    return await run_db(_run)


@router.get("/api/broadcasts/{broadcast_id}")
async def get_broadcast(
    broadcast_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    viewer = await resolve_account(request, authorization)
    viewer_id = viewer["id"] if viewer else None

    def _run() -> dict[str, Any]:
        with get_session_factory()() as session:
            return _load_broadcast_detail(session, broadcast_id[:64], viewer_id)

    return await run_db(_run)


@router.put("/api/broadcasts/{broadcast_id}/pgn")
async def push_broadcast_pgn(
    broadcast_id: str,
    body: PushBroadcastPgnBody,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await require_account(request, authorization)
    status = (body.status or "").strip().lower() or None
    if status is not None and status not in BROADCAST_STATUSES:
        raise api_error(400, "invalid_status", "status must be live or finished")
    pgn = _check_broadcast_pgn(body.pgn)

    def _check_owner() -> None:
        with get_session_factory()() as session:
            row = session.get(IcsBroadcast, broadcast_id[:64])
            if row is None:
                raise api_error(404, "broadcast_not_found", "Broadcast not found")
            if str(row.owner_id) != user["id"]:
                raise api_error(403, "not_broadcast_owner", "Only the broadcast owner can push PGN")

    await run_db(_check_owner)
    games = await run_db(parse_pgn_games, pgn) if pgn else []

    def _run() -> dict[str, Any]:
        sf = get_session_factory()
        with sf.begin() as session:
            row = session.get(IcsBroadcast, broadcast_id[:64])
            if row is None:
                raise api_error(404, "broadcast_not_found", "Broadcast not found")
            if str(row.owner_id) != user["id"]:
                raise api_error(403, "not_broadcast_owner", "Only the broadcast owner can push PGN")
            row.pgn = pgn
            row.games_json = _json_dumps(games)
            if status is not None:
                row.status = status
            row.updated_at = now_ms()
        with sf() as session:
            return _load_broadcast_detail(session, broadcast_id[:64], user["id"])

    detail = await run_db(_run)
    emit_event({
        "type": "broadcast.updated",
        "broadcastId": detail["broadcast"]["id"],
        "status": detail["broadcast"]["status"],
        "gameCount": detail["broadcast"]["gameCount"],
        "updatedAt": detail["broadcast"]["updatedAt"],
    })
    return detail
