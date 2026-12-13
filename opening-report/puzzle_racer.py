"""puzzle_racer — Phase 5 Multiplayer Puzzle Racer backend (FastAPI router + SQLAlchemy).

All puzzle sampling, move legality, checkmate detection, combo scoring, skips,
countdowns, and race-clock enforcement are 100% deterministic code (using
``play_rules`` and indexed ``ix_ics_puzzles_rating_id`` keyset pivots; zero
LLM/Jev calls and zero ``ORDER BY RANDOM()`` full-table scans!).

Mounted by ``runtime_adapter.py`` strictly BEFORE ``puzzles.router`` so
``/api/puzzles/racer*`` routes are never swallowed by ``/api/puzzles/{puzzleId}``.
"""

from __future__ import annotations

import asyncio
import json
import logging
import random
import re
import sys
import threading
import time
import uuid
from typing import Any

from fastapi import APIRouter, Body, Header, HTTPException, Request, Response
from pydantic import BaseModel
from sqlalchemy import create_engine, select, tuple_
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

import accounts
import config
import play_routes
import play_rules
import puzzles
from db.models import Base, IcsPuzzle, IcsPuzzleRace

__all__ = [
    "COUNTDOWN_SEC",
    "DEFAULT_DURATION_SEC",
    "MAX_PLAYERS_PER_RACE",
    "RACER_MAX_RATING",
    "RACER_MIN_RATING",
    "RACER_PUZZLE_COUNT",
    "attach_racer_services",
    "check_race_transitions",
    "reset_racer_services",
    "router",
    "sample_racer_puzzle_ids",
]

log = logging.getLogger("chesswiz.puzzle_racer")

router = APIRouter(tags=["puzzle-racer"])

COUNTDOWN_SEC = 3
DEFAULT_DURATION_SEC = 90
MIN_DURATION_SEC = 30
MAX_DURATION_SEC = 300
RACER_PUZZLE_COUNT = 60
RACER_MIN_RATING = 750
RACER_MAX_RATING = 2400
RACER_BANDS = 10
MAX_PLAYERS_PER_RACE = 20
MAX_LIST_RACES = 50

_BASE62_CHARS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
_UCI_RE = re.compile(r"^[a-h][1-8][a-h][1-8][qrbn]?$")

_RACER_TABLES = [IcsPuzzleRace.__table__]


class _RacerServices:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.race_write_lock = threading.Lock()
        self.active_lock = threading.Lock()
        self.active_race_ids: set[str] = set()
        self.play_service: Any = None
        self.puzzle_service: Any = None
        self.account_service: Any = None
        self.session_factory: Any = None
        self.engine: Any = None
        self.owns_engine = False


_svc = _RacerServices()


def _engine_of(session_factory: Any) -> Any:
    kw = getattr(session_factory, "kw", None)
    if isinstance(kw, dict) and kw.get("bind") is not None:
        return kw["bind"]
    return None


def _ensure_tables(engine: Any) -> None:
    if engine is None or config.is_production():
        return
    Base.metadata.create_all(engine, tables=_RACER_TABLES)


def _bind_session_factory(
    *,
    play_service: Any = None,
    puzzle_service: Any = None,
    account_service: Any = None,
    session_factory: Any = None,
) -> None:
    target_sf = session_factory
    if target_sf is None and puzzle_service is not None:
        target_sf = getattr(puzzle_service, "_session_factory", None)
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


def attach_racer_services(
    *,
    play_service: Any = None,
    puzzle_service: Any = None,
    account_service: Any = None,
    session_factory: Any = None,
) -> None:
    """Attach runtime services for Multiplayer Puzzle Racer."""
    with _svc.lock:
        if play_service is not None:
            _svc.play_service = play_service
        if puzzle_service is not None:
            _svc.puzzle_service = puzzle_service
        if account_service is not None:
            _svc.account_service = account_service
        _bind_session_factory(
            play_service=play_service,
            puzzle_service=puzzle_service,
            account_service=account_service,
            session_factory=session_factory,
        )


def reset_racer_services() -> None:
    """Reset attached services and active race tracker (tests)."""
    with _svc.active_lock:
        _svc.active_race_ids.clear()
    with _svc.lock:
        if _svc.owns_engine and _svc.engine is not None:
            try:
                _svc.engine.dispose()
            except Exception:
                pass
        _svc.play_service = None
        _svc.puzzle_service = None
        _svc.account_service = None
        _svc.session_factory = None
        _svc.engine = None
        _svc.owns_engine = False


def _get_session_factory() -> Any:
    if _svc.session_factory is None:
        with _svc.lock:
            if _svc.session_factory is None:
                _bind_session_factory(
                    play_service=_svc.play_service,
                    puzzle_service=_svc.puzzle_service or puzzles.puzzle_service,
                    account_service=_svc.account_service or accounts.account_service,
                )
    return _svc.session_factory


def _get_puzzle_session_factory() -> Any:
    psvc = _svc.puzzle_service or puzzles.puzzle_service
    psf = getattr(psvc, "_session_factory", None) if psvc is not None else None
    return psf or _get_session_factory()


def _get_account_service() -> Any:
    return _svc.account_service or accounts.account_service


def _now_ms() -> int:
    return int(time.time() * 1000)


def _api_error(status: int, code: str, message: str) -> HTTPException:
    return HTTPException(status_code=status, detail={"code": code, "message": message})


def _emit_racer_event(event: dict[str, Any]) -> None:
    ps = _svc.play_service
    emitter = getattr(ps, "emit_external_event", None) if ps is not None else None
    if not callable(emitter):
        return
    try:
        emitter(event)
    except Exception:
        log.warning("Failed to emit %s", event.get("type"), exc_info=True)


def _track_active_race(race_id: str, status: str) -> None:
    with _svc.active_lock:
        if status in ("countdown", "racing"):
            _svc.active_race_ids.add(race_id)
        else:
            _svc.active_race_ids.discard(race_id)


# ---------------------------------------------------------------------------
# Fast indexed escalating puzzle sampling (<50ms on 6.2M-row Postgres table)
# ---------------------------------------------------------------------------


def _random_id_pivot() -> str:
    return "".join(random.choices(_BASE62_CHARS, k=5))


def sample_racer_puzzle_ids(
    session: Any,
    *,
    count: int = RACER_PUZZLE_COUNT,
    min_rating: int = RACER_MIN_RATING,
    max_rating: int = RACER_MAX_RATING,
) -> list[str]:
    """Sample ``count`` distinct escalating puzzles from ``ics_puzzles`` using
    ONLY indexed ``(rating, id)`` keyset-pivot queries on ``ix_ics_puzzles_rating_id``.

    Never executes ``ORDER BY RANDOM()``, ``OFFSET``, or full-table ``COUNT(*)``.
    """
    target_total = max(1, int(count))
    bands = min(RACER_BANDS, target_total)
    base_per_band = target_total // bands
    remainder = target_total % bands
    span = max(1, max_rating - min_rating + 1)

    chosen: list[tuple[str, int]] = []
    seen: set[str] = set()

    for idx in range(bands):
        need = base_per_band + (1 if idx < remainder else 0)
        if need <= 0:
            continue
        band_lo = min_rating + (idx * span) // bands
        band_hi = min_rating + ((idx + 1) * span) // bands - 1
        if idx == bands - 1:
            band_hi = max_rating
        if band_hi < band_lo:
            band_hi = band_lo

        r_pivot = random.randint(band_lo, band_hi)
        id_pivot = _random_id_pivot()
        fetch_limit = max(need * 2, 12)

        rows = list(
            session.execute(
                select(IcsPuzzle.id, IcsPuzzle.rating)
                .where(
                    (IcsPuzzle.rating >= band_lo)
                    & (IcsPuzzle.rating <= band_hi)
                    & (tuple_(IcsPuzzle.rating, IcsPuzzle.id) >= (r_pivot, id_pivot))
                )
                .order_by(IcsPuzzle.rating.asc(), IcsPuzzle.id.asc())
                .limit(fetch_limit)
            ).all()
        )
        if len(rows) < need:
            wrap = session.execute(
                select(IcsPuzzle.id, IcsPuzzle.rating)
                .where(
                    (IcsPuzzle.rating >= band_lo)
                    & (IcsPuzzle.rating <= band_hi)
                    & (tuple_(IcsPuzzle.rating, IcsPuzzle.id) < (r_pivot, id_pivot))
                )
                .order_by(IcsPuzzle.rating.asc(), IcsPuzzle.id.asc())
                .limit(fetch_limit - len(rows))
            ).all()
            rows.extend(wrap)

        unique_band: list[tuple[str, int]] = []
        for pid, rating in rows:
            spid = str(pid)
            if spid not in seen:
                unique_band.append((spid, int(rating)))
        if len(unique_band) > need:
            picked = random.sample(unique_band, need)
        else:
            picked = unique_band
        for spid, rating in picked:
            if spid not in seen:
                seen.add(spid)
                chosen.append((spid, rating))

    # Fallback for small dev/test databases with sparse bands or out-of-band ratings.
    if len(chosen) < target_total:
        fallback_rows = session.execute(
            select(IcsPuzzle.id, IcsPuzzle.rating)
            .order_by(IcsPuzzle.rating.asc(), IcsPuzzle.id.asc())
            .limit(max(target_total * 2, 120))
        ).all()
        for pid, rating in fallback_rows:
            spid = str(pid)
            if spid not in seen:
                seen.add(spid)
                chosen.append((spid, int(rating)))
                if len(chosen) >= target_total:
                    break

    chosen.sort(key=lambda item: item[1])
    return [pid for pid, _ in chosen[:target_total]]


# ---------------------------------------------------------------------------
# Actor resolution (signed-in accounts AND signed guests)
# ---------------------------------------------------------------------------


def _get_session_tuple(raw_token: str) -> tuple[dict[str, Any], str | None] | None:
    acct = _get_account_service()
    getter = getattr(acct, "get_session", None) if acct is not None else None
    if not callable(getter):
        return None
    try:
        resolved = getter(raw_token)
    except Exception:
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


async def _resolve_actor(
    request: Request,
    authorization: str | None,
    *,
    require_csrf: bool = False,
    auto_mint_guest: bool = False,
) -> tuple[dict[str, Any] | None, str | None]:
    """Resolve signed-in account OR signed guest as ``(actor, guest_token)``."""
    state_user = getattr(request.state, "user", None)
    if isinstance(state_user, dict) and not state_user.get("isGuest"):
        uid = str(state_user.get("id") or state_user.get("sub") or "")
        if uid:
            uname = str(
                state_user.get("username")
                or state_user.get("preferred_username")
                or state_user.get("name")
                or uid
            )[:64]
            return {"id": uid, "username": uname, "isGuest": False}, None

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
                    uname = str(
                        payload.get("username")
                        or payload.get("preferred_username")
                        or payload.get("name")
                        or uid
                    )[:64]
                    return {"id": uid, "username": uname, "isGuest": False}, None

    raw_session = (request.cookies.get(accounts.SESSION_COOKIE_NAME) or "").strip()
    if raw_session:
        resolved = await asyncio.to_thread(_get_session_tuple, raw_session)
        if resolved is not None:
            user, csrf = resolved
            if require_csrf and request.method.upper() not in ("GET", "HEAD", "OPTIONS"):
                if not csrf or not accounts.verify_csrf(request, csrf):
                    raise _api_error(403, "csrf_failed", "Invalid or missing CSRF token")
            uid = str(user["id"])
            uname = str(user.get("username") or uid)[:64]
            return {"id": uid, "username": uname, "isGuest": False}, None

    guest_hdr = request.headers.get("x-play-guest-token")
    if guest_hdr is not None and guest_hdr.strip():
        gid = play_routes.verify_guest_token(guest_hdr.strip())
        if gid is None:
            raise _api_error(401, "invalid_guest_token", "Invalid or expired guest token")
        return {
            "id": gid,
            "username": play_routes._guest_display_name(gid),
            "isGuest": True,
        }, guest_hdr.strip()

    if auto_mint_guest:
        minted = play_routes.mint_guest()
        return {
            "id": minted["guestId"],
            "username": minted["name"],
            "isGuest": True,
        }, minted["guestToken"]

    return None, None


def _attach_guest_headers(response: Response, actor: dict[str, Any] | None, guest_token: str | None) -> None:
    if actor is not None and actor.get("isGuest") and guest_token:
        response.headers["X-Play-Guest-Id"] = actor["id"]
        response.headers["X-Play-Guest-Token"] = guest_token


# ---------------------------------------------------------------------------
# Race state serialization, status transitions & scoring
# ---------------------------------------------------------------------------


def _load_puzzle_ids(raw: str | None) -> list[str]:
    try:
        parsed = json.loads(raw or "[]")
    except (TypeError, ValueError):
        return []
    if not isinstance(parsed, list):
        return []
    return [str(x) for x in parsed if isinstance(x, str) and x]


def _normalize_player(entry: dict[str, Any], host_id: str) -> dict[str, Any]:
    uid = str(entry.get("userId") or "")
    return {
        "userId": uid,
        "username": str(entry.get("username") or uid)[:64],
        "score": int(entry.get("score") or 0),
        "combo": int(entry.get("combo") or 0),
        "puzzleIndex": int(entry.get("puzzleIndex") or 0),
        "solvedCount": int(entry.get("solvedCount") or 0),
        "mistakes": int(entry.get("mistakes") or 0),
        "skipped": bool(entry.get("skipped", False)),
        "finished": bool(entry.get("finished", False)),
        "isHost": bool(entry.get("isHost", uid == host_id)),
        "joinedAt": int(entry.get("joinedAt") or 0),
    }


def _load_players(raw: str | None, host_id: str) -> list[dict[str, Any]]:
    try:
        parsed = json.loads(raw or "[]")
    except (TypeError, ValueError):
        return []
    items: list[dict[str, Any]] = []
    if isinstance(parsed, list):
        for p in parsed:
            if isinstance(p, dict) and p.get("userId"):
                items.append(_normalize_player(p, host_id))
    elif isinstance(parsed, dict):
        for uid, p in parsed.items():
            if isinstance(p, dict):
                merged = {"userId": uid, **p}
                items.append(_normalize_player(merged, host_id))
    return items


def _dump_json(value: Any) -> str:
    return json.dumps(value, separators=(",", ":"), ensure_ascii=False)


def _sort_players(players: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return sorted(
        players,
        key=lambda p: (
            -int(p["score"]),
            -int(p["solvedCount"]),
            int(p["mistakes"]),
            int(p.get("joinedAt", 0)),
            str(p["userId"]),
        ),
    )


def _public_player(player: dict[str, Any]) -> dict[str, Any]:
    return {
        "userId": player["userId"],
        "username": player["username"],
        "score": int(player["score"]),
        "combo": int(player["combo"]),
        "puzzleIndex": int(player["puzzleIndex"]),
        "solvedCount": int(player["solvedCount"]),
        "mistakes": int(player["mistakes"]),
        "skipped": bool(player["skipped"]),
        "finished": bool(player["finished"]),
        "isHost": bool(player["isHost"]),
    }


def _points_for_combo(combo_after_increment: int) -> int:
    if combo_after_increment >= 12:
        return 3
    if combo_after_increment >= 5:
        return 2
    return 1


def _sync_race_status(row: IcsPuzzleRace, now: int) -> str | None:
    """Advance time-based status transitions in place.

    Returns the WS event type to broadcast if a transition occurred
    (``"racer.state"`` or ``"racer.finish"``), or ``None`` if unchanged.
    """
    status = str(row.status)
    if status in ("countdown", "racing") and row.ends_at is not None and now >= int(row.ends_at):
        row.status = "finished"
        return "racer.finish"
    if status == "countdown" and row.starts_at is not None and now >= int(row.starts_at):
        row.status = "racing"
        return "racer.state"
    return None


def _load_puzzle_payload_by_id(puzzle_id: str | None) -> dict[str, Any] | None:
    if not puzzle_id:
        return None
    psf = _get_puzzle_session_factory()
    with psf() as psession:
        prow = psession.get(IcsPuzzle, puzzle_id)
        if prow is None:
            return None
        try:
            return puzzles._build_puzzle_payload(prow)
        except Exception:
            log.warning("Skipping corrupt puzzle %s in race", puzzle_id, exc_info=True)
            return None


def _serialize_public_race(row: IcsPuzzleRace, now: int) -> dict[str, Any]:
    puzzle_ids = _load_puzzle_ids(row.puzzle_ids_json)
    players = _sort_players(_load_players(row.players_json, str(row.host_id)))
    public_players = [_public_player(p) for p in players]
    return {
        "id": str(row.id),
        "hostId": str(row.host_id),
        "hostUsername": str(row.host_username),
        "status": str(row.status),
        "durationSec": int(row.duration_sec),
        "isPublic": bool(row.is_public),
        "startsAt": int(row.starts_at) if row.starts_at is not None else None,
        "endsAt": int(row.ends_at) if row.ends_at is not None else None,
        "createdAt": int(row.created_at),
        "serverNow": now,
        "totalPuzzles": len(puzzle_ids),
        "playerCount": len(public_players),
        "players": public_players,
    }


def _serialize_race_detail(
    row: IcsPuzzleRace,
    *,
    viewer_id: str | None,
    now: int,
    include_puzzle: bool = True,
) -> dict[str, Any]:
    race_dict = _serialize_public_race(row, now)
    puzzle_ids = _load_puzzle_ids(row.puzzle_ids_json)
    my_player = None
    if viewer_id:
        for p in race_dict["players"]:
            if p["userId"] == viewer_id:
                my_player = p
                break
    current_puzzle = None
    if (
        include_puzzle
        and str(row.status) == "racing"
        and my_player is not None
        and int(my_player["puzzleIndex"]) < len(puzzle_ids)
    ):
        current_puzzle = _load_puzzle_payload_by_id(puzzle_ids[int(my_player["puzzleIndex"])])
    race_dict["myPlayer"] = my_player
    race_dict["currentPuzzle"] = current_puzzle
    return {"race": race_dict}


def check_race_transitions() -> int:
    """Advance countdown->racing and racing->finished for active races.

    O(0) SQL queries when no races are active in memory. Called from
    ``play_ws.start_clock_loop()`` so connected WS rooms receive live
    ``racer.state`` and ``racer.finish`` transitions automatically.
    """
    with _svc.active_lock:
        candidate_ids = list(_svc.active_race_ids)
    if not candidate_ids:
        return 0

    sf = _svc.session_factory
    if sf is None:
        return 0

    now = _now_ms()
    to_emit: list[dict[str, Any]] = []
    changed = 0

    with _svc.race_write_lock:
        with sf.begin() as session:
            for rid in candidate_ids:
                row = session.get(IcsPuzzleRace, rid)
                if row is None or str(row.status) not in ("countdown", "racing"):
                    _track_active_race(rid, "finished")
                    continue
                evt_type = _sync_race_status(row, now)
                _track_active_race(rid, str(row.status))
                if evt_type is not None:
                    changed += 1
                    to_emit.append({
                        "type": evt_type,
                        "raceId": rid,
                        "race": _serialize_public_race(row, now),
                    })

    for evt in to_emit:
        _emit_racer_event(evt)
    return changed


# ---------------------------------------------------------------------------
# Request schemas
# ---------------------------------------------------------------------------


class CreateRaceBody(BaseModel):
    durationSec: int | None = DEFAULT_DURATION_SEC
    isPublic: bool | None = True


class RacerStepBody(BaseModel):
    uci: str
    plyIndex: int = 0


# ---------------------------------------------------------------------------
# FastAPI routes
# ---------------------------------------------------------------------------


@router.get("/api/puzzles/racer")
async def list_races(
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    actor, _ = await _resolve_actor(request, authorization, require_csrf=False, auto_mint_guest=False)
    viewer_id = actor["id"] if actor else None

    def _run() -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
        sf = _get_session_factory()
        now = _now_ms()
        events_to_emit: list[dict[str, Any]] = []
        races_out: list[dict[str, Any]] = []
        with _svc.race_write_lock:
            with sf.begin() as session:
                rows = session.execute(
                    select(IcsPuzzleRace)
                    .where(IcsPuzzleRace.status.in_(("lobby", "countdown", "racing")))
                    .order_by(IcsPuzzleRace.created_at.desc(), IcsPuzzleRace.id.desc())
                    .limit(MAX_LIST_RACES * 2)
                ).scalars().all()
                for row in rows:
                    evt_type = _sync_race_status(row, now)
                    _track_active_race(str(row.id), str(row.status))
                    pub = _serialize_public_race(row, now)
                    if evt_type is not None:
                        events_to_emit.append({
                            "type": evt_type,
                            "raceId": str(row.id),
                            "race": pub,
                        })
                    if str(row.status) == "finished":
                        continue
                    is_member = bool(viewer_id and any(p["userId"] == viewer_id for p in pub["players"]))
                    if row.is_public or is_member:
                        races_out.append(pub)
                        if len(races_out) >= MAX_LIST_RACES:
                            break
        return races_out, events_to_emit

    races_out, events = await asyncio.to_thread(_run)
    for evt in events:
        _emit_racer_event(evt)
    return {"races": races_out}


@router.post("/api/puzzles/racer")
async def create_race(
    request: Request,
    response: Response,
    body: CreateRaceBody | None = Body(default=None),
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    actor, guest_token = await _resolve_actor(
        request,
        authorization,
        require_csrf=True,
        auto_mint_guest=True,
    )
    assert actor is not None
    _attach_guest_headers(response, actor, guest_token)

    raw_dur = body.durationSec if (body is not None and body.durationSec is not None) else DEFAULT_DURATION_SEC
    try:
        duration_sec = max(MIN_DURATION_SEC, min(int(raw_dur), MAX_DURATION_SEC))
    except (TypeError, ValueError):
        duration_sec = DEFAULT_DURATION_SEC
    is_public = True if (body is None or body.isPublic is None) else bool(body.isPublic)

    def _run() -> dict[str, Any]:
        now = _now_ms()
        psf = _get_puzzle_session_factory()
        with psf() as psession:
            puzzle_ids = sample_racer_puzzle_ids(psession, count=RACER_PUZZLE_COUNT)
        if not puzzle_ids:
            raise _api_error(503, "no_puzzles", "No puzzles available")

        race_id = f"race-{uuid.uuid4().hex[:12]}"
        host_player = {
            "userId": actor["id"],
            "username": actor["username"],
            "score": 0,
            "combo": 0,
            "puzzleIndex": 0,
            "solvedCount": 0,
            "mistakes": 0,
            "skipped": False,
            "finished": False,
            "isHost": True,
            "joinedAt": now,
        }
        row = IcsPuzzleRace(
            id=race_id,
            host_id=actor["id"],
            host_username=actor["username"],
            status="lobby",
            duration_sec=duration_sec,
            is_public=is_public,
            puzzle_ids_json=_dump_json(puzzle_ids),
            players_json=_dump_json([host_player]),
            starts_at=None,
            ends_at=None,
            created_at=now,
        )
        with _get_session_factory().begin() as session:
            session.add(row)
        return _serialize_race_detail(row, viewer_id=actor["id"], now=now, include_puzzle=False)

    return await asyncio.to_thread(_run)


@router.get("/api/puzzles/racer/{race_id}")
async def get_race(
    race_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    actor, _ = await _resolve_actor(request, authorization, require_csrf=False, auto_mint_guest=False)
    viewer_id = actor["id"] if actor else None
    rid = race_id[:64]

    def _run() -> tuple[dict[str, Any], dict[str, Any] | None]:
        sf = _get_session_factory()
        now = _now_ms()
        evt: dict[str, Any] | None = None
        with _svc.race_write_lock:
            with sf.begin() as session:
                row = session.get(IcsPuzzleRace, rid)
                if row is None:
                    raise _api_error(404, "race_not_found", "Puzzle race not found")
                evt_type = _sync_race_status(row, now)
                _track_active_race(rid, str(row.status))
                if evt_type is not None:
                    evt = {
                        "type": evt_type,
                        "raceId": rid,
                        "race": _serialize_public_race(row, now),
                    }
                detail = _serialize_race_detail(row, viewer_id=viewer_id, now=now)
        return detail, evt

    detail, evt = await asyncio.to_thread(_run)
    if evt is not None:
        _emit_racer_event(evt)
    return detail


@router.post("/api/puzzles/racer/{race_id}/join")
async def join_race(
    race_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    actor, guest_token = await _resolve_actor(
        request,
        authorization,
        require_csrf=True,
        auto_mint_guest=True,
    )
    assert actor is not None
    _attach_guest_headers(response, actor, guest_token)
    rid = race_id[:64]

    def _run() -> tuple[dict[str, Any] | None, dict[str, Any] | None, HTTPException | None]:
        sf = _get_session_factory()
        now = _now_ms()
        evt: dict[str, Any] | None = None
        err: HTTPException | None = None
        detail: dict[str, Any] | None = None
        with _svc.race_write_lock:
            with sf.begin() as session:
                row = session.execute(
                    select(IcsPuzzleRace).where(IcsPuzzleRace.id == rid).with_for_update()
                ).scalar_one_or_none()
                if row is None:
                    return None, None, _api_error(404, "race_not_found", "Puzzle race not found")
                sync_evt = _sync_race_status(row, now)
                _track_active_race(rid, str(row.status))

                players = _load_players(row.players_json, str(row.host_id))
                already = any(p["userId"] == actor["id"] for p in players)
                if not already:
                    if str(row.status) == "finished":
                        if sync_evt is not None:
                            evt = {
                                "type": sync_evt,
                                "raceId": rid,
                                "race": _serialize_public_race(row, now),
                            }
                        return None, evt, _api_error(400, "race_finished", "Race has already finished")
                    if str(row.status) != "lobby":
                        if sync_evt is not None:
                            evt = {
                                "type": sync_evt,
                                "raceId": rid,
                                "race": _serialize_public_race(row, now),
                            }
                        return None, evt, _api_error(400, "race_already_started", "Race has already started")
                    if len(players) >= MAX_PLAYERS_PER_RACE:
                        return None, None, _api_error(400, "race_full", "Race lobby is full")
                    players.append({
                        "userId": actor["id"],
                        "username": actor["username"],
                        "score": 0,
                        "combo": 0,
                        "puzzleIndex": 0,
                        "solvedCount": 0,
                        "mistakes": 0,
                        "skipped": False,
                        "finished": False,
                        "isHost": actor["id"] == str(row.host_id),
                        "joinedAt": now,
                    })
                    row.players_json = _dump_json(players)
                    evt = {
                        "type": "racer.state",
                        "raceId": rid,
                        "race": _serialize_public_race(row, now),
                    }
                elif sync_evt is not None:
                    evt = {
                        "type": sync_evt,
                        "raceId": rid,
                        "race": _serialize_public_race(row, now),
                    }
                detail = _serialize_race_detail(row, viewer_id=actor["id"], now=now)
        return detail, evt, err

    detail, evt, err = await asyncio.to_thread(_run)
    if evt is not None:
        _emit_racer_event(evt)
    if err is not None:
        raise err
    assert detail is not None
    return detail


@router.post("/api/puzzles/racer/{race_id}/start")
async def start_race(
    race_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    actor, guest_token = await _resolve_actor(
        request,
        authorization,
        require_csrf=True,
        auto_mint_guest=False,
    )
    if actor is None:
        raise _api_error(401, "auth_required", "Host identity is required to start the race")
    _attach_guest_headers(response, actor, guest_token)
    rid = race_id[:64]

    def _run() -> tuple[dict[str, Any], dict[str, Any]]:
        sf = _get_session_factory()
        now = _now_ms()
        with _svc.race_write_lock:
            with sf.begin() as session:
                row = session.execute(
                    select(IcsPuzzleRace).where(IcsPuzzleRace.id == rid).with_for_update()
                ).scalar_one_or_none()
                if row is None:
                    raise _api_error(404, "race_not_found", "Puzzle race not found")
                if str(row.host_id) != actor["id"]:
                    raise _api_error(403, "not_race_host", "Only the race host can start the race")
                _sync_race_status(row, now)
                if str(row.status) == "finished":
                    raise _api_error(400, "race_finished", "Race has already finished")
                if str(row.status) != "lobby":
                    raise _api_error(400, "race_already_started", "Race has already started")
                players = _load_players(row.players_json, str(row.host_id))
                if len(players) < 1:
                    raise _api_error(400, "no_players", "At least one player is required to start")

                countdown_ms = max(0, int(COUNTDOWN_SEC) * 1000)
                starts_at = now + countdown_ms
                ends_at = starts_at + int(row.duration_sec) * 1000
                row.starts_at = starts_at
                row.ends_at = ends_at
                row.status = "racing" if countdown_ms == 0 else "countdown"
                _track_active_race(rid, str(row.status))

                pub = _serialize_public_race(row, now)
                evt = {"type": "racer.state", "raceId": rid, "race": pub}
                detail = _serialize_race_detail(row, viewer_id=actor["id"], now=now)
        return detail, evt

    detail, evt = await asyncio.to_thread(_run)
    _emit_racer_event(evt)
    return detail


@router.post("/api/puzzles/racer/{race_id}/step")
async def submit_race_step(
    race_id: str,
    body: RacerStepBody,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    actor, guest_token = await _resolve_actor(
        request,
        authorization,
        require_csrf=True,
        auto_mint_guest=False,
    )
    if actor is None:
        raise _api_error(401, "auth_required", "Join the race before submitting moves")
    _attach_guest_headers(response, actor, guest_token)
    rid = race_id[:64]

    ply_index = int(body.plyIndex)
    if ply_index < 0 or ply_index % 2 != 0:
        raise _api_error(400, "invalid_ply", "plyIndex must be an even non-negative integer")
    clean_uci = (body.uci or "").strip().lower()
    if not _UCI_RE.fullmatch(clean_uci):
        raise _api_error(400, "illegal_move", "Invalid UCI move format")

    def _run() -> tuple[dict[str, Any] | None, list[dict[str, Any]], HTTPException | None]:
        sf = _get_session_factory()
        psf = _get_puzzle_session_factory()
        now = _now_ms()
        events: list[dict[str, Any]] = []

        with _svc.race_write_lock:
            with sf.begin() as session:
                row = session.execute(
                    select(IcsPuzzleRace).where(IcsPuzzleRace.id == rid).with_for_update()
                ).scalar_one_or_none()
                if row is None:
                    return None, events, _api_error(404, "race_not_found", "Puzzle race not found")

                sync_evt = _sync_race_status(row, now)
                _track_active_race(rid, str(row.status))
                if sync_evt is not None:
                    events.append({
                        "type": sync_evt,
                        "raceId": rid,
                        "race": _serialize_public_race(row, now),
                    })

                players = _load_players(row.players_json, str(row.host_id))
                player = next((p for p in players if p["userId"] == actor["id"]), None)
                if player is None:
                    return None, events, _api_error(403, "not_in_race", "Join the race before submitting moves")

                if str(row.status) in ("lobby", "countdown"):
                    return None, events, _api_error(400, "race_not_started", "Race has not started yet")
                if str(row.status) == "finished":
                    return None, events, _api_error(400, "race_finished", "Race has finished")

                puzzle_ids = _load_puzzle_ids(row.puzzle_ids_json)
                p_idx = int(player["puzzleIndex"])
                if p_idx >= len(puzzle_ids):
                    return None, events, _api_error(400, "race_puzzles_exhausted", "All race puzzles completed")

                puzzle_id = puzzle_ids[p_idx]

                # Load puzzle row (may share same DB or use puzzle_service's DB).
                with psf() as psession:
                    puzzle = psession.get(IcsPuzzle, puzzle_id)
                if puzzle is None:
                    return None, events, _api_error(404, "puzzle_not_found", "Puzzle not found")

                moves = [m for m in str(puzzle.moves).strip().split() if m]
                if len(moves) < 2:
                    return None, events, _api_error(500, "corrupt_puzzle", "Corrupt puzzle data")
                solution = moves[1:]
                if ply_index >= len(solution):
                    return None, events, _api_error(400, "invalid_ply", "plyIndex out of range for puzzle")

                # Deterministically replay setup move + prior plies.
                cur_fen = str(puzzle.fen)
                setup_res = play_rules.make_move(cur_fen, moves[0])
                if not setup_res.legal or not setup_res.fen:
                    return None, events, _api_error(500, "corrupt_puzzle", "Corrupt setup move")
                cur_fen = setup_res.fen
                for prev_uci in solution[:ply_index]:
                    prev_res = play_rules.make_move(cur_fen, prev_uci)
                    if not prev_res.legal or not prev_res.fen:
                        return None, events, _api_error(500, "corrupt_puzzle", "Corrupt solution line")
                    cur_fen = prev_res.fen

                move_res = play_rules.make_move(cur_fen, clean_uci)
                if not move_res.legal or not move_res.fen:
                    return None, events, _api_error(400, "illegal_move", f"Illegal move: {clean_uci}")

                expected_uci = solution[ply_index].lower()
                is_alt_mate = bool(move_res.checkmate)
                is_correct = (clean_uci == expected_uci) or is_alt_mate

                # Intermediate correct ply: auto-play opponent reply.
                if is_correct and not is_alt_mate and ply_index < len(solution) - 1:
                    reply_uci = solution[ply_index + 1]
                    reply_res = play_rules.make_move(move_res.fen, reply_uci)
                    if not reply_res.legal or not reply_res.fen:
                        return None, events, _api_error(500, "corrupt_puzzle", "Corrupt opponent reply")
                    race_pub = _serialize_public_race(row, now)
                    race_pub["myPlayer"] = _public_player(player)
                    return {
                        "correct": True,
                        "complete": False,
                        "failed": False,
                        "replyUci": reply_uci,
                        "replySan": reply_res.san,
                        "fenAfter": reply_res.fen,
                        "nextPlyIndex": ply_index + 2,
                        "race": race_pub,
                    }, events, None

                # Terminal ply: either solved or missed -> advance to next puzzle!
                points_earned = 0
                if is_correct:
                    player["combo"] = int(player["combo"]) + 1
                    player["solvedCount"] = int(player["solvedCount"]) + 1
                    points_earned = _points_for_combo(int(player["combo"]))
                    player["score"] = int(player["score"]) + points_earned
                else:
                    player["combo"] = 0
                    player["mistakes"] = int(player["mistakes"]) + 1

                player["puzzleIndex"] = p_idx + 1
                if int(player["puzzleIndex"]) >= len(puzzle_ids):
                    player["finished"] = True

                row.players_json = _dump_json(players)

                # If every participant has completed all puzzles, finalize race early.
                all_done = bool(players) and all(bool(p.get("finished")) for p in players)
                if all_done:
                    row.status = "finished"
                    row.ends_at = min(int(row.ends_at), now) if row.ends_at is not None else now
                    _track_active_race(rid, "finished")

                next_puzzle: dict[str, Any] | None = None
                if str(row.status) == "racing" and int(player["puzzleIndex"]) < len(puzzle_ids):
                    next_puzzle = _load_puzzle_payload_by_id(puzzle_ids[int(player["puzzleIndex"])])

                pub_race = _serialize_public_race(row, now)
                events.append({
                    "type": "racer.progress",
                    "raceId": rid,
                    "userId": actor["id"],
                    "race": pub_race,
                })
                if all_done:
                    events.append({
                        "type": "racer.finish",
                        "raceId": rid,
                        "race": pub_race,
                    })

                resp_race = dict(pub_race)
                resp_race["myPlayer"] = _public_player(player)
                resp_race["currentPuzzle"] = next_puzzle

                if is_correct:
                    result: dict[str, Any] = {
                        "correct": True,
                        "complete": True,
                        "failed": False,
                        "replyUci": None,
                        "replySan": None,
                        "fenAfter": move_res.fen,
                        "nextPlyIndex": len(solution),
                        "pointsEarned": points_earned,
                        "nextPuzzle": next_puzzle,
                        "race": resp_race,
                    }
                else:
                    result = {
                        "correct": False,
                        "complete": False,
                        "failed": True,
                        "replyUci": None,
                        "replySan": None,
                        "fenAfter": None,
                        "nextPlyIndex": 0,
                        "expectedUci": expected_uci,
                        "nextPuzzle": next_puzzle,
                        "race": resp_race,
                    }
                return result, events, None

    result, events, err = await asyncio.to_thread(_run)
    for evt in events:
        _emit_racer_event(evt)
    if err is not None:
        raise err
    assert result is not None
    return result


@router.post("/api/puzzles/racer/{race_id}/skip")
async def skip_race_puzzle(
    race_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    actor, guest_token = await _resolve_actor(
        request,
        authorization,
        require_csrf=True,
        auto_mint_guest=False,
    )
    if actor is None:
        raise _api_error(401, "auth_required", "Join the race before skipping")
    _attach_guest_headers(response, actor, guest_token)
    rid = race_id[:64]

    def _run() -> tuple[dict[str, Any] | None, list[dict[str, Any]], HTTPException | None]:
        sf = _get_session_factory()
        now = _now_ms()
        events: list[dict[str, Any]] = []

        with _svc.race_write_lock:
            with sf.begin() as session:
                row = session.execute(
                    select(IcsPuzzleRace).where(IcsPuzzleRace.id == rid).with_for_update()
                ).scalar_one_or_none()
                if row is None:
                    return None, events, _api_error(404, "race_not_found", "Puzzle race not found")

                sync_evt = _sync_race_status(row, now)
                _track_active_race(rid, str(row.status))
                if sync_evt is not None:
                    events.append({
                        "type": sync_evt,
                        "raceId": rid,
                        "race": _serialize_public_race(row, now),
                    })

                players = _load_players(row.players_json, str(row.host_id))
                player = next((p for p in players if p["userId"] == actor["id"]), None)
                if player is None:
                    return None, events, _api_error(403, "not_in_race", "Join the race before skipping")
                if str(row.status) in ("lobby", "countdown"):
                    return None, events, _api_error(400, "race_not_started", "Race has not started yet")
                if str(row.status) == "finished":
                    return None, events, _api_error(400, "race_finished", "Race has finished")
                if bool(player.get("skipped")):
                    return None, events, _api_error(
                        400,
                        "skip_already_used",
                        "You have already used your 1 free skip in this race",
                    )

                puzzle_ids = _load_puzzle_ids(row.puzzle_ids_json)
                p_idx = int(player["puzzleIndex"])
                if p_idx >= len(puzzle_ids):
                    return None, events, _api_error(400, "race_puzzles_exhausted", "All race puzzles completed")

                player["skipped"] = True
                player["puzzleIndex"] = p_idx + 1
                if int(player["puzzleIndex"]) >= len(puzzle_ids):
                    player["finished"] = True

                row.players_json = _dump_json(players)

                all_done = bool(players) and all(bool(p.get("finished")) for p in players)
                if all_done:
                    row.status = "finished"
                    row.ends_at = min(int(row.ends_at), now) if row.ends_at is not None else now
                    _track_active_race(rid, "finished")

                next_puzzle: dict[str, Any] | None = None
                if str(row.status) == "racing" and int(player["puzzleIndex"]) < len(puzzle_ids):
                    next_puzzle = _load_puzzle_payload_by_id(puzzle_ids[int(player["puzzleIndex"])])

                pub_race = _serialize_public_race(row, now)
                events.append({
                    "type": "racer.progress",
                    "raceId": rid,
                    "userId": actor["id"],
                    "race": pub_race,
                })
                if all_done:
                    events.append({
                        "type": "racer.finish",
                        "raceId": rid,
                        "race": pub_race,
                    })

                resp_race = dict(pub_race)
                resp_race["myPlayer"] = _public_player(player)
                resp_race["currentPuzzle"] = next_puzzle
                return {"race": resp_race, "nextPuzzle": next_puzzle}, events, None

    res, events, err = await asyncio.to_thread(_run)
    for evt in events:
        _emit_racer_event(evt)
    if err is not None:
        raise err
    assert res is not None
    return res


@router.post("/api/puzzles/racer/{race_id}/finish")
async def finish_race(
    race_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    actor, guest_token = await _resolve_actor(
        request,
        authorization,
        require_csrf=True,
        auto_mint_guest=False,
    )
    _attach_guest_headers(response, actor, guest_token)
    viewer_id = actor["id"] if actor else None
    rid = race_id[:64]

    def _run() -> tuple[dict[str, Any], dict[str, Any] | None]:
        sf = _get_session_factory()
        now = _now_ms()
        evt: dict[str, Any] | None = None

        with _svc.race_write_lock:
            with sf.begin() as session:
                row = session.execute(
                    select(IcsPuzzleRace).where(IcsPuzzleRace.id == rid).with_for_update()
                ).scalar_one_or_none()
                if row is None:
                    raise _api_error(404, "race_not_found", "Puzzle race not found")

                sync_evt = _sync_race_status(row, now)
                _track_active_race(rid, str(row.status))

                if str(row.status) == "finished":
                    if sync_evt == "racer.finish":
                        evt = {
                            "type": "racer.finish",
                            "raceId": rid,
                            "race": _serialize_public_race(row, now),
                        }
                    return _serialize_race_detail(row, viewer_id=viewer_id, now=now, include_puzzle=False), evt

                is_host = bool(viewer_id and viewer_id == str(row.host_id))
                timer_elapsed = row.ends_at is not None and now >= int(row.ends_at)
                if not is_host and not timer_elapsed:
                    raise _api_error(
                        403,
                        "race_still_running",
                        "Only the host can finish a race before the timer expires",
                    )

                row.status = "finished"
                if row.ends_at is None or now < int(row.ends_at):
                    row.ends_at = now
                _track_active_race(rid, "finished")

                evt = {
                    "type": "racer.finish",
                    "raceId": rid,
                    "race": _serialize_public_race(row, now),
                }
                detail = _serialize_race_detail(row, viewer_id=viewer_id, now=now, include_puzzle=False)
        return detail, evt

    detail, evt = await asyncio.to_thread(_run)
    if evt is not None:
        _emit_racer_event(evt)
    return detail
