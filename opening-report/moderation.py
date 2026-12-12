"""moderation — Phase 4 Fair-Play Reporting & Jev-Assisted Moderator Queue.

Mounted by ``runtime_adapter.py`` via ``app.include_router(moderation.router)``
and wired during lifespan startup via::

    moderation.attach_moderation_services(
        play_service=...,
        account_service=...,
        session_factory=...,
    )

Design invariants (matching ``~/.config/jev-kb/JEV-REQUIRED-READING.md``):
  - ``POST /api/reports`` extracts ONLY bounded structured numeric signals
    (``acpl``, ``accuracy``, ``instantMoves``, ``blurCount``, ``moveTimeStdMs``,
    ``movesCount``, ``earlyResigns``) + report ``category`` and passes them to
    ``jev_client.triage_fair_play``. Raw FEN, PGN, move lists, chat text, and
    usernames are NEVER sent to Jev.
  - Triage is strictly **advisory** to prioritize human moderator review:
    this module NEVER auto-bans, mutes, or sanctions any player.
  - ``GET /api/mod/queue`` and ``POST /api/mod/reports/{id}/resolve`` require
    an authenticated non-guest moderator (``user.title == "MOD"`` from trusted
    account storage OR ``username.lower()`` in ``SCIDB_MODERATOR_USERNAMES``).
"""

from __future__ import annotations

import asyncio
import json
import logging
import math
import os
import statistics
import sys
import threading
import time
import uuid
from collections import defaultdict
from typing import Any

from fastapi import APIRouter, Header, HTTPException, Request
from pydantic import BaseModel
from sqlalchemy import case, create_engine, select
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

import accounts
import community
import config
import jev_client
import security
from db.models import (
    Base,
    IcsModReport,
    PlayGameReview,
    PlayReview,
    PlayUserGame,
)

__all__ = [
    "REPORT_CATEGORIES",
    "RESOLVE_DECISIONS",
    "attach_moderation_services",
    "is_moderator",
    "reset_moderation_services",
    "router",
]

log = logging.getLogger("chesswiz.moderation")

router = APIRouter(tags=["moderation"])

REPORT_CATEGORIES = frozenset({"cheat", "abuse", "sandbagging", "stall"})
RESOLVE_DECISIONS = frozenset({"dismiss", "warn", "mark_fair_play"})
QUEUE_STATUSES = frozenset({"open", "resolved", "all"})

MAX_REPORT_NOTE_LEN = 500
MAX_MOD_NOTE_LEN = 500
MAX_QUEUE_LIMIT = 200
EARLY_RESIGN_MAX_MOVES = 6

# Per-user and per-IP sliding-window rate limits for POST /api/reports.
REPORT_RATE_WINDOW_SEC = 600.0
REPORT_USER_RATE_LIMIT = 10
REPORT_IP_RATE_LIMIT = 25

_MOD_TABLES = [IcsModReport.__table__]


class _ModServices:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.play_service: Any = None
        self.account_service: Any = None
        self.session_factory: Any = None
        self.engine: Any = None
        self.owns_engine = False
        self.rate_lock = threading.Lock()
        self.user_hits: dict[str, list[float]] = defaultdict(list)
        self.ip_hits: dict[str, list[float]] = defaultdict(list)


_mod = _ModServices()


def _engine_of(session_factory: Any) -> Any:
    kw = getattr(session_factory, "kw", None)
    if isinstance(kw, dict) and kw.get("bind") is not None:
        return kw["bind"]
    return None


def _ensure_tables(engine: Any) -> None:
    if engine is None or config.is_production():
        return
    Base.metadata.create_all(engine, tables=_MOD_TABLES)


def attach_moderation_services(
    *,
    play_service: Any = None,
    account_service: Any = None,
    session_factory: Any = None,
) -> None:
    """Attach runtime services used by the fair-play reporting & mod queue router."""
    with _mod.lock:
        if play_service is not None:
            _mod.play_service = play_service
        if account_service is not None:
            _mod.account_service = account_service

        target_sf = session_factory
        if target_sf is None and play_service is not None:
            store = getattr(play_service, "store", None)
            if store is not None and getattr(store, "enabled", False):
                target_sf = getattr(store, "session_factory", None)
        if target_sf is None and account_service is not None:
            target_sf = getattr(account_service, "_session_factory", None)

        if target_sf is not None:
            if _mod.owns_engine and _mod.engine is not None:
                try:
                    _mod.engine.dispose()
                except Exception:
                    pass
                _mod.owns_engine = False
            _mod.session_factory = target_sf
            _mod.engine = _engine_of(target_sf)
            _ensure_tables(_mod.engine)


def reset_moderation_services() -> None:
    """Detach services and clear rate-limit state (tests)."""
    with _mod.lock:
        if _mod.owns_engine and _mod.engine is not None:
            try:
                _mod.engine.dispose()
            except Exception:
                pass
        _mod.play_service = None
        _mod.account_service = None
        _mod.session_factory = None
        _mod.engine = None
        _mod.owns_engine = False
    with _mod.rate_lock:
        _mod.user_hits.clear()
        _mod.ip_hits.clear()


def _get_session_factory() -> Any:
    if _mod.session_factory is not None:
        return _mod.session_factory
    with _mod.lock:
        if _mod.session_factory is not None:
            return _mod.session_factory
        # Reuse community's bound session factory if already wired, else create in-memory fallback.
        if community._svc.session_factory is not None:  # noqa: SLF001
            _mod.session_factory = community._svc.session_factory  # noqa: SLF001
            _mod.engine = _engine_of(_mod.session_factory)
            _ensure_tables(_mod.engine)
            return _mod.session_factory
        acct = _mod.account_service or community.get_account_service()
        acct_sf = getattr(acct, "_session_factory", None) if acct is not None else None
        if acct_sf is not None:
            _mod.session_factory = acct_sf
            _mod.engine = _engine_of(acct_sf)
            _ensure_tables(_mod.engine)
            return _mod.session_factory
        engine = create_engine(
            "sqlite://",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        sf = sessionmaker(engine, expire_on_commit=False)
        _mod.engine = engine
        _mod.session_factory = sf
        _mod.owns_engine = True
        _ensure_tables(engine)
        return sf


def _get_play_service() -> Any:
    return _mod.play_service if _mod.play_service is not None else community.get_play_service()


def _get_account_service() -> Any:
    return _mod.account_service if _mod.account_service is not None else community.get_account_service()


# ---------------------------------------------------------------------------
# Auth & Moderator authorization
# ---------------------------------------------------------------------------


def _moderator_usernames_from_env() -> set[str]:
    raw = os.environ.get("SCIDB_MODERATOR_USERNAMES", "")
    return {item.strip().lower() for item in raw.split(",") if item.strip()}


def is_moderator(user: dict[str, Any] | None) -> bool:
    """Return True iff *user* is an authenticated non-guest moderator."""
    if not isinstance(user, dict) or user.get("isGuest"):
        return False
    uid = str(user.get("id") or "").strip()
    if not uid or uid.startswith("guest-"):
        return False
    title = str(user.get("title") or "").strip()
    if title == "MOD":
        return True
    username = str(user.get("username") or "").strip().lower()
    if username and username in _moderator_usernames_from_env():
        return True
    return False


def _lookup_account_record(user_id: str) -> dict[str, Any] | None:
    acct = _get_account_service()
    getter = getattr(acct, "get_user_by_id", None) if acct is not None else None
    if not callable(getter):
        return None
    try:
        row = getter(user_id)
    except Exception:
        return None
    return row if isinstance(row, dict) else None


def _get_session_tuple(raw_token: str) -> tuple[dict[str, Any], str | None] | None:
    acct = _get_account_service()
    getter = getattr(acct, "get_session", None) if acct is not None else None
    if not callable(getter):
        return None
    try:
        resolved = getter(raw_token)
    except Exception:
        log.debug("moderation session lookup failed", exc_info=True)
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


async def _resolve_account(
    request: Request,
    authorization: str | None,
    *,
    require_csrf: bool = False,
) -> dict[str, Any] | None:
    state_user = getattr(request.state, "user", None)
    if isinstance(state_user, dict) and not state_user.get("isGuest"):
        uid = str(state_user.get("id") or state_user.get("sub") or "")
        if uid and not uid.startswith("guest-"):
            is_acct = state_user.get("authKind") == "account"
            # Trust title directly only when runtime_adapter verified a first-party account session;
            # otherwise look it up from authoritative account storage.
            title = state_user.get("title") if is_acct else None
            db_user = await asyncio.to_thread(_lookup_account_record, uid)
            if db_user is not None:
                title = db_user.get("title") or title
                username = str(db_user.get("username") or state_user.get("username") or uid)
            else:
                username = str(
                    state_user.get("username")
                    or state_user.get("preferred_username")
                    or state_user.get("name")
                    or uid
                )
            return {
                "id": uid,
                "username": username[:64],
                "title": str(title) if title else None,
                "isGuest": False,
                "authKind": "account" if is_acct else "oidc",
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
                if uid and not uid.startswith("guest-"):
                    db_user = await asyncio.to_thread(_lookup_account_record, uid)
                    username = (
                        str(db_user.get("username"))
                        if db_user and db_user.get("username")
                        else str(payload.get("username") or payload.get("preferred_username") or payload.get("name") or uid)
                    )
                    title = db_user.get("title") if db_user else None
                    return {
                        "id": uid,
                        "username": username[:64],
                        "title": str(title) if title else None,
                        "isGuest": False,
                        "authKind": "oidc",
                    }

    raw_session = (request.cookies.get(accounts.SESSION_COOKIE_NAME) or "").strip()
    if raw_session:
        resolved = await asyncio.to_thread(_get_session_tuple, raw_session)
        if resolved is not None:
            user, csrf = resolved
            if require_csrf and request.method.upper() not in ("GET", "HEAD", "OPTIONS"):
                if not csrf or not accounts.verify_csrf(request, csrf):
                    raise community.api_error(403, "csrf_failed", "Invalid or missing CSRF token")
            uid = str(user["id"])
            return {
                "id": uid,
                "username": str(user.get("username") or uid)[:64],
                "title": str(user["title"]) if user.get("title") else None,
                "isGuest": False,
                "authKind": "account",
            }

    return None


async def _require_account(
    request: Request,
    authorization: str | None,
    *,
    require_csrf: bool = True,
) -> dict[str, Any]:
    user = await _resolve_account(request, authorization, require_csrf=require_csrf)
    if user is None:
        raise community.api_error(401, "auth_required", "Authentication required")
    return user


async def _require_moderator(
    request: Request,
    authorization: str | None,
    *,
    require_csrf: bool = False,
) -> dict[str, Any]:
    user = await _require_account(request, authorization, require_csrf=require_csrf)
    if not is_moderator(user):
        raise community.api_error(403, "moderator_required", "Moderator access required")
    return user


# ---------------------------------------------------------------------------
# Rate limiting (per-user & per-IP sliding window)
# ---------------------------------------------------------------------------


def _request_ip(request: Request) -> str:
    peer = request.client.host if request.client else "unknown"
    try:
        hops = config.trust_proxy_hops()
    except Exception:
        hops = 0
    return security.client_ip(peer, request.headers.get("x-forwarded-for"), hops)


def _check_report_rate_limit(user_id: str, ip: str) -> None:
    now = time.monotonic()
    cutoff = now - REPORT_RATE_WINDOW_SEC
    with _mod.rate_lock:
        u_bucket = [ts for ts in _mod.user_hits[user_id] if ts > cutoff]
        i_bucket = [ts for ts in _mod.ip_hits[ip] if ts > cutoff]
        _mod.user_hits[user_id] = u_bucket
        _mod.ip_hits[ip] = i_bucket
        if len(u_bucket) >= REPORT_USER_RATE_LIMIT or len(i_bucket) >= REPORT_IP_RATE_LIMIT:
            raise community.api_error(
                429,
                "rate_limited",
                "Too many reports submitted recently; please wait before reporting again",
            )
        u_bucket.append(now)
        i_bucket.append(now)


# ---------------------------------------------------------------------------
# Structured numeric fair-play stats extraction (NEVER raw FEN/PGN!)
# ---------------------------------------------------------------------------


def _extract_match_record(play_svc: Any, match_id: str) -> dict[str, Any] | None:
    if play_svc is None or not match_id:
        return None
    # Prefer in-memory record (carries live anticheat dict) under its lock.
    lock = getattr(play_svc, "_lock", None)
    records = getattr(play_svc, "_records", None)
    if lock is not None and isinstance(records, dict):
        try:
            with lock:
                rec = records.get(match_id)
                if isinstance(rec, dict):
                    ac = rec.get("anticheat")
                    ac_copy: dict[str, Any] | None = None
                    if isinstance(ac, dict):
                        ac_copy = {
                            "w": {
                                "times": list(ac.get("w", {}).get("times") or []),
                                "instant": int(ac.get("w", {}).get("instant") or 0),
                            },
                            "b": {
                                "times": list(ac.get("b", {}).get("times") or []),
                                "instant": int(ac.get("b", {}).get("instant") or 0),
                            },
                            "blur": {
                                "w": int(ac.get("blur", {}).get("w") or 0),
                                "b": int(ac.get("blur", {}).get("b") or 0),
                            },
                        }
                    return {
                        "match": dict(rec.get("match") or {}),
                        "movesCountTotal": len(rec.get("moves") or []),
                        "anticheat": ac_copy,
                    }
        except Exception:
            log.debug("in-memory match record lookup failed for %s", match_id, exc_info=True)

    # Fallback: persisted match record via PlayStateStore.load_match
    store = getattr(play_svc, "store", None)
    loader = getattr(store, "load_match", None) if store is not None else None
    if callable(loader):
        try:
            rec = loader(match_id)
            if isinstance(rec, dict):
                return {
                    "match": dict(rec.get("match") or {}),
                    "movesCountTotal": len(rec.get("moves") or []),
                    "anticheat": rec.get("anticheat") if isinstance(rec.get("anticheat"), dict) else None,
                }
        except Exception:
            log.debug("persisted match lookup failed for %s", match_id, exc_info=True)

    # Final fallback: public get_match_record snapshot
    getter = getattr(play_svc, "get_match_record", None)
    if callable(getter):
        try:
            snap = getter(match_id)
            if isinstance(snap, dict):
                return {
                    "match": dict(snap.get("match") or {}),
                    "movesCountTotal": len(snap.get("moves") or []),
                    "anticheat": None,
                }
        except Exception:
            pass
    return None


def _load_game_review(play_svc: Any, session: Any, match_id: str) -> dict[str, Any] | None:
    if not match_id:
        return None
    store = getattr(play_svc, "store", None) if play_svc is not None else None
    getter = getattr(store, "get_game_review", None) if store is not None else None
    if callable(getter):
        try:
            doc = getter(match_id)
            if isinstance(doc, dict):
                return doc
        except Exception:
            pass
    try:
        row = session.get(PlayGameReview, match_id)
        if row is not None and row.payload_json:
            doc = json.loads(str(row.payload_json))
            if isinstance(doc, dict):
                return doc
    except Exception:
        pass
    return None


def _side_for_user(match: dict[str, Any], target_user_id: str, target_username: str) -> str | None:
    white = match.get("white") if isinstance(match.get("white"), dict) else {}
    black = match.get("black") if isinstance(match.get("black"), dict) else {}
    if str(white.get("id") or "") == target_user_id:
        return "w"
    if str(black.get("id") or "") == target_user_id:
        return "b"
    uname_lo = target_username.lower()
    if uname_lo:
        w_name = str(white.get("username") or white.get("name") or "").lower()
        b_name = str(black.get("username") or black.get("name") or "").lower()
        if w_name == uname_lo:
            return "w"
        if b_name == uname_lo:
            return "b"
    return None


def _gather_fair_play_stats(
    *,
    target_user_id: str,
    target_username: str,
    match_id: str | None,
    category: str,
) -> dict[str, Any]:
    """Gather ONLY bounded structured numeric fair-play signals (never FEN/PGN)."""
    play_svc = _get_play_service()
    acct_svc = _get_account_service()
    sf = _get_session_factory()

    acpl: float | None = None
    accuracy: float | None = None
    instant_moves: int = 0
    blur_count: int = 0
    move_time_std_ms: float | None = None
    moves_count: int = 0
    early_resigns: int = 0

    side: str | None = None
    if match_id:
        rec = _extract_match_record(play_svc, match_id)
        if rec is not None:
            match = rec["match"]
            side = _side_for_user(match, target_user_id, target_username)
            total_plies = int(rec.get("movesCountTotal") or 0)
            if side is not None:
                moves_count = (total_plies + (1 if side == "w" else 0)) // 2
                ac = rec.get("anticheat")
                if isinstance(ac, dict):
                    side_ac = ac.get(side) if isinstance(ac.get(side), dict) else {}
                    instant_moves = int(side_ac.get("instant") or 0)
                    raw_times = side_ac.get("times") or []
                    times = [
                        float(t)
                        for t in raw_times
                        if not isinstance(t, bool) and isinstance(t, (int, float)) and math.isfinite(float(t)) and float(t) >= 0
                    ]
                    if times:
                        moves_count = max(moves_count, len(times))
                    if len(times) >= 2:
                        move_time_std_ms = round(float(statistics.pstdev(times)), 1)
                    blur = ac.get("blur") if isinstance(ac.get("blur"), dict) else {}
                    blur_count = int(blur.get(side) or 0)

    # Supplement from play_game_reviews, play_reviews, and play_user_games in DB / services.
    with sf() as session:
        if match_id:
            review = _load_game_review(play_svc, session, match_id)
            if isinstance(review, dict):
                # Default to white only if side couldn't be determined and match has review?
                # No — only attribute review metrics when we know which side the target played!
                if side is None:
                    try:
                        pug = session.get(PlayUserGame, (match_id, target_user_id))
                        if pug is not None:
                            side = "w" if str(pug.color).lower().startswith("w") else "b"
                            moves_count = max(moves_count, int(pug.moves_count or 0))
                    except Exception:
                        pass
                if side == "w":
                    if review.get("whiteAccuracy") is not None:
                        accuracy = float(review["whiteAccuracy"])
                    if review.get("whiteAcpl") is not None:
                        acpl = float(review["whiteAcpl"])
                elif side == "b":
                    if review.get("blackAccuracy") is not None:
                        accuracy = float(review["blackAccuracy"])
                    if review.get("blackAcpl") is not None:
                        acpl = float(review["blackAcpl"])
                if moves_count == 0 and review.get("total") is not None and side is not None:
                    total_r = int(review["total"])
                    moves_count = (total_r + (1 if side == "w" else 0)) // 2

        # Check PlayReview anticheat flags (DB + in-memory review queue).
        flag_reasons: list[str] = []
        if play_svc is not None and callable(getattr(play_svc, "get_review_queue", None)):
            try:
                for entry in play_svc.get_review_queue() or []:
                    if not isinstance(entry, dict):
                        continue
                    if str(entry.get("userId") or "") != target_user_id:
                        continue
                    if match_id and str(entry.get("matchId") or "") != match_id:
                        continue
                    flag_reasons.append(str(entry.get("reason") or ""))
            except Exception:
                pass
        try:
            stmt = select(PlayReview.reason).where(PlayReview.user_id == target_user_id)
            if match_id:
                stmt = stmt.where(PlayReview.match_id == match_id)
            for reason in session.execute(stmt.limit(50)).scalars().all():
                flag_reasons.append(str(reason or ""))
        except Exception:
            pass
        if "instant_moves" in flag_reasons:
            instant_moves = max(instant_moves, 3)
        if "blur_loss" in flag_reasons:
            blur_count = max(blur_count, 3)

        # Count recent rapid losses / early resignations (sandbagging signal).
        recent_games: list[dict[str, Any]] = []
        if acct_svc is not None and callable(getattr(acct_svc, "get_user_games", None)):
            try:
                games_res = acct_svc.get_user_games(target_user_id, limit=20, offset=0)
                if isinstance(games_res, tuple) and games_res:
                    recent_games = list(games_res[0] or [])
            except Exception:
                pass
        if not recent_games:
            try:
                rows = session.execute(
                    select(PlayUserGame)
                    .where(PlayUserGame.user_id == target_user_id)
                    .order_by(PlayUserGame.finished_at.desc())
                    .limit(20)
                ).scalars().all()
                recent_games = [
                    {"outcome": str(r.outcome), "movesCount": int(r.moves_count or 0)}
                    for r in rows
                ]
            except Exception:
                pass
        for g in recent_games:
            if str(g.get("outcome") or "").lower() == "loss" and int(g.get("movesCount") or 0) <= EARLY_RESIGN_MAX_MOVES:
                early_resigns += 1

    raw_stats: dict[str, Any] = {
        "acpl": acpl,
        "accuracy": accuracy,
        "instantMoves": instant_moves,
        "blurCount": blur_count,
        "moveTimeStdMs": move_time_std_ms,
        "movesCount": moves_count,
        "earlyResigns": early_resigns,
        "category": category,
    }
    return jev_client.sanitize_fair_play_stats(raw_stats)


# ---------------------------------------------------------------------------
# Serialization & Pydantic request bodies
# ---------------------------------------------------------------------------


class CreateReportBody(BaseModel):
    targetUsername: str
    category: str
    matchId: str | None = None
    note: str | None = ""


class ResolveReportBody(BaseModel):
    decision: str
    note: str | None = ""


def _json_loads(raw: Any, default: Any) -> Any:
    if raw is None or raw == "":
        return default
    try:
        val = json.loads(str(raw))
    except (TypeError, ValueError):
        return default
    return val if isinstance(val, type(default)) else default


def _json_dumps(val: Any) -> str:
    return json.dumps(val, separators=(",", ":"), ensure_ascii=False)


def _int_ts(val: Any) -> int | None:
    if val is None:
        return None
    if hasattr(val, "timestamp"):
        try:
            return int(val.timestamp() * 1000)
        except Exception:
            return None
    try:
        return int(val)
    except (TypeError, ValueError):
        return None


def _report_view(row: Any) -> dict[str, Any]:
    verdict = str(row.triage_verdict or "likely_clean")
    confidence = float(row.triage_confidence) if row.triage_confidence is not None else None
    source = str(row.triage_source or "fallback")
    reasons = _json_loads(row.triage_reasons_json, [])
    stats = _json_loads(row.stats_json, {})
    return {
        "id": str(row.id),
        "reporterId": str(row.reporter_id),
        "reporterUsername": str(row.reporter_username or ""),
        "targetUserId": str(row.target_user_id),
        "targetUsername": str(row.target_username or ""),
        "matchId": str(row.match_id) if row.match_id else None,
        "category": str(row.category),
        "note": str(row.note or ""),
        "status": str(row.status or "open"),
        "triage": {
            "verdict": verdict,
            "confidence": confidence,
            "source": source,
            "reasons": reasons,
        },
        "stats": stats,
        "decision": str(row.decision) if row.decision else None,
        "moderatorId": str(row.moderator_id) if row.moderator_id else None,
        "moderatorNote": str(row.moderator_note) if row.moderator_note is not None else None,
        "createdAt": _int_ts(row.created_at) or 0,
        "resolvedAt": _int_ts(row.resolved_at),
    }


# ---------------------------------------------------------------------------
# FastAPI routes
# ---------------------------------------------------------------------------


@router.post("/api/reports")
async def create_report(
    body: CreateReportBody,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    reporter = await _require_account(request, authorization, require_csrf=True)
    category = (body.category or "").strip().lower()
    if category not in REPORT_CATEGORIES:
        raise community.api_error(
            400,
            "invalid_category",
            "category must be one of cheat, abuse, sandbagging, stall",
        )
    target_raw = community.clean_text(body.targetUsername, max_len=64)
    if not target_raw:
        raise community.api_error(400, "invalid_target", "targetUsername is required")

    raw_note = "" if body.note is None else str(body.note)
    cleaned_note = community.clean_text(raw_note, max_len=MAX_REPORT_NOTE_LEN + 1, multiline=True)
    if len(cleaned_note) > MAX_REPORT_NOTE_LEN:
        raise community.api_error(
            400,
            "note_too_long",
            f"note must be at most {MAX_REPORT_NOTE_LEN} characters",
        )
    match_id = community.clean_text(body.matchId, max_len=64) or None

    # Rate limit per user and per client IP before touching Jev or DB writes.
    _check_report_rate_limit(reporter["id"], _request_ip(request))

    def _lookup_target() -> dict[str, Any]:
        acct = _get_account_service()
        getter = getattr(acct, "get_user_by_username", None) if acct is not None else None
        if not callable(getter):
            raise community.api_error(503, "account_unavailable", "Account service is not available")
        found = getter(target_raw)
        if not isinstance(found, dict) or not found.get("id"):
            raise community.api_error(404, "user_not_found", "Reported user not found")
        return found

    target_user = await asyncio.to_thread(_lookup_target)
    target_id = str(target_user["id"])
    target_username = str(target_user.get("username") or target_raw)
    if target_id == reporter["id"]:
        raise community.api_error(400, "cannot_report_self", "You cannot report yourself")

    # Gather strictly numeric signals and request advisory Jev triage (never auto-bans).
    stats = await asyncio.to_thread(
        _gather_fair_play_stats,
        target_user_id=target_id,
        target_username=target_username,
        match_id=match_id,
        category=category,
    )
    triage = await jev_client.triage_fair_play(stats)

    public_stats = {
        "acpl": stats.get("acpl"),
        "accuracy": stats.get("accuracy"),
        "instantMoves": stats.get("instantMoves"),
        "blurCount": stats.get("blurCount"),
        "moveTimeStdMs": stats.get("moveTimeStdMs"),
        "movesCount": stats.get("movesCount"),
    }
    if stats.get("earlyResigns"):
        public_stats["earlyResigns"] = stats["earlyResigns"]

    def _persist() -> dict[str, Any]:
        sf = _get_session_factory()
        report_id = f"rep-{uuid.uuid4().hex[:12]}"
        now = int(time.time() * 1000)
        row = IcsModReport(
            id=report_id,
            reporter_id=reporter["id"],
            reporter_username=reporter["username"],
            target_user_id=target_id,
            target_username=target_username,
            match_id=match_id,
            category=category,
            note=cleaned_note,
            status="open",
            triage_verdict=str(triage.get("verdict") or "likely_clean"),
            triage_confidence=triage.get("confidence"),
            triage_source=str(triage.get("source") or "fallback"),
            triage_reasons_json=_json_dumps(list(triage.get("reasons") or [])),
            stats_json=_json_dumps(public_stats),
            decision=None,
            moderator_id=None,
            moderator_note=None,
            created_at=now,
            resolved_at=None,
        )
        with sf.begin() as session:
            session.add(row)
        return _report_view(row)

    report = await asyncio.to_thread(_persist)
    return {"report": report}


@router.get("/api/mod/queue")
async def get_mod_queue(
    request: Request,
    status: str = "open",
    limit: int = 100,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _require_moderator(request, authorization, require_csrf=False)
    status_q = (status or "open").strip().lower()
    if status_q not in QUEUE_STATUSES:
        raise community.api_error(400, "invalid_status", "status must be open, resolved, or all")
    cap = max(1, min(int(limit), MAX_QUEUE_LIMIT))

    def _load() -> list[dict[str, Any]]:
        sf = _get_session_factory()
        severity_expr = case(
            jev_client.FAIR_PLAY_SEVERITY,
            value=IcsModReport.triage_verdict,
            else_=0,
        )
        with sf() as session:
            stmt = select(IcsModReport)
            if status_q != "all":
                stmt = stmt.where(IcsModReport.status == status_q)
            rows = session.execute(
                stmt.order_by(severity_expr.desc(), IcsModReport.created_at.desc(), IcsModReport.id.asc()).limit(cap)
            ).scalars().all()
            return [_report_view(r) for r in rows]

    return {"reports": await asyncio.to_thread(_load)}


@router.post("/api/mod/reports/{report_id}/resolve")
async def resolve_report(
    report_id: str,
    body: ResolveReportBody,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    moderator = await _require_moderator(request, authorization, require_csrf=True)
    decision = (body.decision or "").strip().lower()
    if decision not in RESOLVE_DECISIONS:
        raise community.api_error(
            400,
            "invalid_decision",
            "decision must be dismiss, warn, or mark_fair_play",
        )
    raw_note = "" if body.note is None else str(body.note)
    mod_note = community.clean_text(raw_note, max_len=MAX_MOD_NOTE_LEN + 1, multiline=True)
    if len(mod_note) > MAX_MOD_NOTE_LEN:
        raise community.api_error(
            400,
            "note_too_long",
            f"note must be at most {MAX_MOD_NOTE_LEN} characters",
        )

    def _update() -> dict[str, Any]:
        sf = _get_session_factory()
        now = int(time.time() * 1000)
        with sf.begin() as session:
            row = session.get(IcsModReport, report_id[:64])
            if row is None:
                raise community.api_error(404, "report_not_found", "Report not found")
            row.status = "resolved"
            row.decision = decision
            row.moderator_id = moderator["id"]
            row.moderator_note = mod_note
            row.resolved_at = now
            return _report_view(row)

    report = await asyncio.to_thread(_update)
    return {"report": report}
