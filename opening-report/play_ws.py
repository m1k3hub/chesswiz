"""play_ws — WebSocket handler for /api/ws/play (live moves, clocks, offers, resync).

One multiplexed channel per session. Auth:
  - Primary: single-use, 30s ticket from `POST /api/play/ws-ticket`, passed as
    `?ticket=<ticket>` OR first-message `{"type": "auth", "ticket": "..."}`.
    Works identically for OIDC-signed-in users and signed guests, keeping raw
    OIDC JWTs out of WebSocket URLs and access logs.
  - Signed guest token via `?guest=<guestId>.<hmac>` is also accepted.
  - Legacy unsigned `?guest=guest-...` is accepted ONLY when
    `SCIDB_ALLOW_INSECURE_DEV_AUTH=1` (never in production).
  - Raw `?token=` JWT query params are rejected in production.

Server is the source of truth: incoming moves are authorized before native
validation, clocks are server-authoritative (background loop managed by the
FastAPI lifespan), and events are forwarded thread-safely to sockets.
"""

from __future__ import annotations

import asyncio
import json
import time
import uuid
from collections import deque
from typing import Any

from fastapi import APIRouter, WebSocket, WebSocketDisconnect

import config
import jev_client
import native_play
import play_routes
import security
from play_service import play_service

router = APIRouter()

# matchId -> set of connected sockets; userId -> set of sockets (for seeks & inbox);
# raceId -> set of connected sockets watching a Puzzle Racer room.
_match_sockets: dict[str, set[WebSocket]] = {}
_spectator_sockets: dict[str, set[WebSocket]] = {}
_racer_sockets: dict[str, set[WebSocket]] = {}
_user_sockets: dict[str, set[WebSocket]] = {}
_ip_connections: dict[str, int] = {}
_total_connections = 0


def get_racer_watcher_count(race_id: str) -> int:
    return len(_racer_sockets.get(race_id, ()))


def _add_racer_watcher(race_id: str, websocket: WebSocket) -> None:
    _racer_sockets.setdefault(race_id, set()).add(websocket)


def _remove_racer_watcher(race_id: str, websocket: WebSocket) -> None:
    room = _racer_sockets.get(race_id)
    if room is None:
        return
    room.discard(websocket)
    if not room:
        _racer_sockets.pop(race_id, None)


def get_spectator_count(match_id: str) -> int:
    return len(_spectator_sockets.get(match_id, ()))


def get_spectator_counts() -> dict[str, int]:
    return {mid: len(socks) for mid, socks in _spectator_sockets.items() if socks}


def is_user_online(user_id: str) -> bool:
    return bool(user_id and _user_sockets.get(user_id))


def online_user_ids() -> set[str]:
    return {uid for uid, socks in _user_sockets.items() if socks}


def _add_spectator(match_id: str, websocket: WebSocket) -> int | None:
    room = _spectator_sockets.setdefault(match_id, set())
    if websocket in room:
        return None
    room.add(websocket)
    return len(room)


def _remove_spectator(match_id: str, websocket: WebSocket) -> int | None:
    room = _spectator_sockets.get(match_id)
    if room is None or websocket not in room:
        return None
    room.discard(websocket)
    count = len(room)
    if count == 0:
        _spectator_sockets.pop(match_id, None)
    return count

_MAX_WS_PER_IP = 50
_MAX_WS_TOTAL = 2000
_MAX_FRAME_BYTES = 16 * 1024
_RATE_WINDOW_SECONDS = 10.0
_RATE_MAX_MESSAGES = 60
_RATE_DISCONNECT_THRESHOLD = 120
_AUTH_HANDSHAKE_TIMEOUT = 5.0

_clock_task: asyncio.Task | None = None


def _adapter():
    import runtime_adapter as ra

    return ra._authenticate_bearer


def _ws_client_ip(websocket: WebSocket) -> str:
    peer = websocket.client.host if websocket.client else "unknown"
    return security.client_ip(
        peer,
        websocket.headers.get("x-forwarded-for"),
        config.trust_proxy_hops(),
    )


def _is_allowed_origin(websocket: WebSocket) -> bool:
    origin = websocket.headers.get("origin")
    if not origin:
        return True
    try:
        allowed = config.parse_allowed_origins()
    except ValueError:
        return False
    if "*" in allowed and not config.is_production():
        return True
    return origin.rstrip("/") in {o.rstrip("/") for o in allowed}


async def _resolve_query_user(
    ticket: str | None,
    token: str | None,
    guest: str | None,
) -> tuple[dict[str, Any] | None, bool]:
    """Resolve user from query params. Returns (user, rejected)."""
    if ticket is not None:
        consumed = await play_routes.consume_ws_ticket_async(ticket)
        if consumed is None:
            return None, True
        return consumed[0], False

    if token is not None:
        if config.is_production():
            return None, True
        authenticate = _adapter()
        payload = await authenticate(f"Bearer {token}")
        if not payload:
            return None, True
        sub = payload.get("sub") or payload.get("id") or "user-" + uuid.uuid4().hex[:8]
        name = payload.get("name") or payload.get("preferred_username") or sub
        return {"id": sub, "name": name, "rating": 1500}, False

    if guest is not None:
        if "." in guest:
            gid = play_routes.verify_guest_token(guest)
            if gid is None:
                return None, True
            return {"id": gid, "name": play_routes._guest_display_name(gid), "rating": 1500}, False
        if config.allow_insecure_dev_auth() and play_routes._GUEST_ID_RE.fullmatch(guest):
            return {"id": guest, "name": play_routes._guest_display_name(guest), "rating": 1500}, False
        return None, True

    return None, False


async def _send(ws: WebSocket, data: dict[str, Any]) -> None:
    try:
        await ws.send_json(data)
    except Exception:
        pass


def _schedule_send(loop: asyncio.AbstractEventLoop, ws: WebSocket, event: dict[str, Any]) -> None:
    if not loop.is_closed():
        loop.create_task(_send(ws, event))


def start_clock_loop() -> None:
    """Start the background clock-timeout & Arena-expiry monitor (idempotent)."""
    global _clock_task
    if _clock_task is None or _clock_task.done():
        async def loop():
            tick = 0
            while True:
                try:
                    await asyncio.to_thread(play_service.check_timeouts)
                    tick += 1
                    if tick % 2 == 0:
                        try:
                            import puzzle_racer  # noqa: WPS433

                            await asyncio.to_thread(puzzle_racer.check_race_transitions)
                        except Exception:
                            pass
                    if tick % 5 == 0:
                        import tournaments  # noqa: WPS433

                        await asyncio.to_thread(tournaments.tournament_service.check_expiries)
                except asyncio.CancelledError:
                    raise
                except Exception:
                    pass
                await asyncio.sleep(0.2)

        _clock_task = asyncio.create_task(loop())


async def stop_clock_loop() -> None:
    """Stop and await the background clock-timeout monitor on shutdown."""
    global _clock_task
    task = _clock_task
    _clock_task = None
    if task is not None and not task.done():
        task.cancel()
        try:
            await task
        except BaseException:
            pass


# Backward-compat alias.
_ensure_clock_loop = start_clock_loop


_PUBLIC_MATCH_EVENT_TYPES = frozenset({
    "match.move",
    "match.finish",
    "match.clock",
    "match.berserk",
    "match.takeback",
    "match.chat",
    "match.spectators",
    "match.review.progress",
    "match.review.done",
})
_PARTICIPANT_MATCH_EVENT_TYPES = frozenset({
    "match.offer",
    "match.offer.response",
})
_MATCH_EVENT_TYPES = _PUBLIC_MATCH_EVENT_TYPES | _PARTICIPANT_MATCH_EVENT_TYPES
_RACER_EVENT_TYPES = frozenset({
    "racer.state",
    "racer.progress",
    "racer.finish",
})


def _bind_match_socket(active: dict[str, Any], new_match_id: str | None, websocket: WebSocket) -> None:
    old_match_id = active.get("id")
    if old_match_id and old_match_id != new_match_id:
        old_set = _match_sockets.get(old_match_id)
        if old_set is not None:
            old_set.discard(websocket)
            if not old_set:
                _match_sockets.pop(old_match_id, None)
    active["id"] = new_match_id
    if new_match_id:
        _match_sockets.setdefault(new_match_id, set()).add(websocket)


def _dispatch_play_event(
    loop: asyncio.AbstractEventLoop,
    active: dict[str, Any],
    uid: str,
    websocket: WebSocket,
    event: dict[str, Any],
) -> None:
    """Handle a play_service event on the event-loop thread in strict FIFO order.

    Running both ``match.paired`` binding and match-event ``active["id"]``
    filtering on the event-loop thread guarantees that a ``match.move`` (or
    other match event) emitted immediately after ``match.paired`` or a rematch
    never observes a stale ``active["id"]``.
    """
    if active.get("closed"):
        return
    etype = event.get("type")
    if etype in ("seek.created", "seek.cancelled"):
        _schedule_send(loop, websocket, event)
    elif etype == "challenge.received":
        ch = event.get("challenge")
        if isinstance(ch, dict) and ch.get("targetUserId") == uid:
            _schedule_send(loop, websocket, {"type": "challenge.received", "challenge": ch})
    elif etype == "challenge.declined":
        if event.get("challengerId") == uid:
            _schedule_send(loop, websocket, {"type": "challenge.declined", "challengeId": event.get("challengeId")})
    elif etype in ("match.paired", "tournament.paired"):
        m = event.get("match")
        if isinstance(m, dict) and uid in (m["white"]["id"], m["black"]["id"]):
            _bind_match_socket(active, m["id"], websocket)
            _schedule_send(loop, websocket, event)
    elif etype in _PUBLIC_MATCH_EVENT_TYPES:
        mid = event.get("matchId")
        if mid and (mid == active["id"] or mid in active["watched"]):
            _schedule_send(loop, websocket, event)
    elif etype in _PARTICIPANT_MATCH_EVENT_TYPES and event.get("matchId") == active["id"]:
        _schedule_send(loop, websocket, event)
    elif etype in _RACER_EVENT_TYPES:
        rid = event.get("raceId")
        if rid and (rid in active["racerWatched"] or websocket in _racer_sockets.get(rid, ())):
            _schedule_send(loop, websocket, event)
    elif etype == "inbox.message":
        if event.get("recipientId") == uid:
            _schedule_send(loop, websocket, {
                "type": "inbox.message",
                "message": event.get("message"),
            })


@router.websocket("/api/ws/play")
async def ws_play(
    websocket: WebSocket,
    ticket: str | None = None,
    token: str | None = None,
    guest: str | None = None,
):
    global _total_connections

    if not _is_allowed_origin(websocket):
        await websocket.close(code=4403)
        return

    client_ip = _ws_client_ip(websocket)
    if _total_connections >= _MAX_WS_TOTAL or _ip_connections.get(client_ip, 0) >= _MAX_WS_PER_IP:
        await websocket.close(code=4429)
        return

    user, rejected = await _resolve_query_user(ticket, token, guest)
    if rejected:
        await websocket.close(code=4401)
        return

    await websocket.accept()
    _total_connections += 1
    _ip_connections[client_ip] = _ip_connections.get(client_ip, 0) + 1

    unsub = None
    uid: str | None = None
    active: dict[str, Any] = {"id": None, "watched": set(), "racerWatched": set(), "closed": False}

    try:
        # Support first-message ticket auth when no query parameter was passed.
        if user is None:
            try:
                raw_auth = await asyncio.wait_for(websocket.receive_text(), timeout=_AUTH_HANDSHAKE_TIMEOUT)
            except (asyncio.TimeoutError, WebSocketDisconnect):
                await websocket.close(code=4401)
                return
            if len(raw_auth.encode("utf-8")) > _MAX_FRAME_BYTES:
                await websocket.close(code=1009)
                return
            try:
                auth_msg = json.loads(raw_auth)
            except json.JSONDecodeError:
                await websocket.close(code=4401)
                return
            if not isinstance(auth_msg, dict) or auth_msg.get("type") != "auth":
                await websocket.close(code=4401)
                return
            consumed = await play_routes.consume_ws_ticket_async(auth_msg.get("ticket"))
            if consumed is None:
                await websocket.close(code=4401)
                return
            user, is_guest = consumed
            await _send(websocket, {
                "type": "auth.ok",
                "userId": user["id"],
                "name": user["name"],
                "isGuest": is_guest,
            })

        uid = user["id"]
        start_clock_loop()
        loop = asyncio.get_running_loop()

        # Register the socket for seek broadcasts.
        _user_sockets.setdefault(uid, set()).add(websocket)

        # If the user already has an active match, register for it (thread-safe).
        active_id = await asyncio.to_thread(play_service.find_active_match_for_user, uid)
        if active_id:
            _bind_match_socket(active, active_id, websocket)

        # Subscribe to play_service events and forward relevant ones thread-safely.
        # Both match binding (match.paired) and active["id"] filtering run on the
        # event-loop thread via call_soon_threadsafe so they execute strictly FIFO.
        def forward(event: dict[str, Any]) -> None:
            etype = event.get("type")
            if etype in ("seek.created", "seek.cancelled") or etype in _MATCH_EVENT_TYPES:
                pass
            elif etype == "challenge.received":
                ch = event.get("challenge")
                if not isinstance(ch, dict) or ch.get("targetUserId") != uid:
                    return
            elif etype == "challenge.declined":
                if event.get("challengerId") != uid:
                    return
            elif etype in ("match.paired", "tournament.paired"):
                m = event.get("match")
                if not isinstance(m, dict) or uid not in (m["white"]["id"], m["black"]["id"]):
                    return
            elif etype in _RACER_EVENT_TYPES:
                if not event.get("raceId"):
                    return
            elif etype == "inbox.message":
                if event.get("recipientId") != uid:
                    return
            else:
                return
            try:
                loop.call_soon_threadsafe(_dispatch_play_event, loop, active, uid, websocket, event)
            except RuntimeError:
                pass

        unsub = play_service.subscribe(forward)

        # Resync: send current seeks and the active match (if any).
        seeks = await asyncio.to_thread(play_service.list_seeks, uid)
        await _send(websocket, {"type": "seek.list", "seeks": seeks})
        if active["id"]:
            match = await asyncio.to_thread(play_service.get_match, active["id"])
            moves = await asyncio.to_thread(play_service.get_match_moves, active["id"])
            if match:
                resync_evt: dict[str, Any] = {
                    "type": "match.resync",
                    "match": match,
                    "moves": moves,
                    "spectators": get_spectator_count(active["id"]),
                }
                if match.get("variantState") is not None:
                    resync_evt["variantState"] = match["variantState"]
                await _send(websocket, resync_evt)

        msg_times: deque[float] = deque()
        while True:
            raw = await websocket.receive_text()
            if len(raw.encode("utf-8")) > _MAX_FRAME_BYTES:
                await _send(websocket, {"type": "match.error", "code": "frame_too_large", "message": "Message exceeds size limit"})
                continue

            now = time.monotonic()
            while msg_times and now - msg_times[0] > _RATE_WINDOW_SECONDS:
                msg_times.popleft()
            msg_times.append(now)
            if len(msg_times) > _RATE_DISCONNECT_THRESHOLD:
                await websocket.close(code=1008)
                return
            if len(msg_times) > _RATE_MAX_MESSAGES:
                await _send(websocket, {"type": "match.error", "code": "rate_limited", "message": "Too many messages"})
                continue

            try:
                msg = json.loads(raw)
            except json.JSONDecodeError:
                await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "Malformed JSON"})
                continue
            if not isinstance(msg, dict):
                await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "Expected JSON object"})
                continue

            mtype = msg.get("type")
            if mtype == "ping":
                await _send(websocket, {"type": "pong"})
            elif mtype == "move":
                match_id = msg.get("matchId")
                uci = msg.get("uci")
                if not isinstance(match_id, str) or not isinstance(uci, str):
                    await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "matchId and uci are required"})
                    continue
                try:
                    fen, variant = await asyncio.to_thread(play_service.prepare_move, user, match_id)
                    validated = await native_play.validate_move(fen, uci, variant)
                    move_res = await asyncio.to_thread(
                        play_service.submit_move, user, match_id, uci, validated=validated, expected_fen=fen
                    )
                    await play_routes._drain_conditional_premoves(match_id, move_res)
                except native_play.NativeRulesUnavailable as exc:
                    await _send(websocket, {"type": "match.error", "code": "native_unavailable", "message": str(exc)})
                    continue
                except Exception as exc:
                    await _send(websocket, {"type": "match.error", "code": _err_code(exc), "message": str(exc)})
                    continue
            elif mtype == "resign":
                match_id = msg.get("matchId")
                if not isinstance(match_id, str):
                    await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "matchId is required"})
                    continue
                try:
                    await asyncio.to_thread(play_service.resign, user, match_id)
                except Exception as exc:
                    await _send(websocket, {"type": "match.error", "code": _err_code(exc), "message": str(exc)})
            elif mtype == "offer":
                match_id = msg.get("matchId")
                kind = msg.get("kind")
                if not isinstance(match_id, str) or not isinstance(kind, str):
                    await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "matchId and kind are required"})
                    continue
                try:
                    await asyncio.to_thread(play_service.offer, user, match_id, kind)
                except Exception as exc:
                    await _send(websocket, {"type": "match.error", "code": _err_code(exc), "message": str(exc)})
            elif mtype == "offer.respond":
                match_id = msg.get("matchId")
                if not isinstance(match_id, str):
                    await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "matchId is required"})
                    continue
                kind = msg.get("kind")
                if kind is not None and not isinstance(kind, str):
                    await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "kind must be a string"})
                    continue
                try:
                    await asyncio.to_thread(play_service.respond_offer, user, match_id, bool(msg.get("accept")), kind)
                except Exception as exc:
                    await _send(websocket, {"type": "match.error", "code": _err_code(exc), "message": str(exc)})
            elif mtype in ("add_time", "add-time"):
                match_id = msg.get("matchId")
                if not isinstance(match_id, str):
                    await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "matchId is required"})
                    continue
                try:
                    await asyncio.to_thread(play_service.add_time, user, match_id)
                except Exception as exc:
                    await _send(websocket, {"type": "match.error", "code": _err_code(exc), "message": str(exc)})
            elif mtype == "match.watch":
                match_id = msg.get("matchId")
                if not isinstance(match_id, str) or not match_id:
                    await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "matchId is required"})
                    continue
                match = await asyncio.to_thread(play_service.get_match, match_id)
                if match is None:
                    await _send(websocket, {"type": "match.error", "code": "not_found", "message": "match not found"})
                    continue
                moves = await asyncio.to_thread(play_service.get_match_moves, match_id)
                active["watched"].add(match_id)
                is_participant = uid in (match["white"]["id"], match["black"]["id"])
                added_count: int | None = None
                if is_participant:
                    if active["id"] != match_id and match["status"] == "playing":
                        _bind_match_socket(active, match_id, websocket)
                else:
                    added_count = _add_spectator(match_id, websocket)
                spec_count = get_spectator_count(match_id)
                resync_watch_evt: dict[str, Any] = {
                    "type": "match.resync",
                    "match": match,
                    "moves": moves,
                    "spectators": spec_count,
                }
                if match.get("variantState") is not None:
                    resync_watch_evt["variantState"] = match["variantState"]
                await _send(websocket, resync_watch_evt)
                if added_count is not None:
                    play_service.emit_external_event({
                        "type": "match.spectators",
                        "matchId": match_id,
                        "count": added_count,
                    })
            elif mtype == "match.unwatch":
                match_id = msg.get("matchId")
                if not isinstance(match_id, str) or not match_id:
                    await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "matchId is required"})
                    continue
                active["watched"].discard(match_id)
                removed_count = _remove_spectator(match_id, websocket)
                if removed_count is not None:
                    play_service.emit_external_event({
                        "type": "match.spectators",
                        "matchId": match_id,
                        "count": removed_count,
                    })
            elif mtype == "racer.watch":
                race_id = msg.get("raceId")
                if not isinstance(race_id, str) or not race_id.strip():
                    await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "raceId is required"})
                    continue
                rid = race_id.strip()[:64]
                active["racerWatched"].add(rid)
                _add_racer_watcher(rid, websocket)
            elif mtype == "racer.unwatch":
                race_id = msg.get("raceId")
                if not isinstance(race_id, str) or not race_id.strip():
                    await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "raceId is required"})
                    continue
                rid = race_id.strip()[:64]
                active["racerWatched"].discard(rid)
                _remove_racer_watcher(rid, websocket)
            elif mtype == "abort":
                match_id = msg.get("matchId")
                if not isinstance(match_id, str):
                    await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "matchId is required"})
                    continue
                try:
                    await asyncio.to_thread(play_service.abort, user, match_id)
                except Exception as exc:
                    await _send(websocket, {"type": "match.error", "code": _err_code(exc), "message": str(exc)})
            elif mtype == "chat":
                match_id = msg.get("matchId")
                text = msg.get("text", "")
                if not isinstance(match_id, str) or not isinstance(text, str):
                    await _send(websocket, {"type": "match.error", "code": "invalid_message", "message": "matchId and text are required"})
                    continue
                match = await asyncio.to_thread(play_service.get_match, match_id)
                if match is None:
                    await _send(websocket, {"type": "match.error", "code": "not_found", "message": "match not found"})
                    continue
                if uid not in (match["white"]["id"], match["black"]["id"]):
                    await _send(websocket, {"type": "match.error", "code": "not_participant", "message": "not a participant"})
                    continue
                if not text.strip():
                    await _send(websocket, {"type": "match.error", "code": "error", "message": "empty message"})
                    continue
                moderation = await jev_client.moderate_chat(text)
                if not moderation.get("allowed", True):
                    await _send(websocket, {
                        "type": "match.error",
                        "code": "chat_moderated",
                        "message": moderation.get("reason") or "Message blocked by chat moderation",
                    })
                    continue
                try:
                    await asyncio.to_thread(play_service.chat, user, match_id, text)
                except Exception as exc:
                    await _send(websocket, {"type": "match.error", "code": _err_code(exc), "message": str(exc)})
            elif mtype == "blur":
                mid = msg.get("matchId") or active["id"]
                if isinstance(mid, str) and mid:
                    try:
                        await asyncio.to_thread(play_service.record_blur, user, mid)
                    except Exception:
                        pass
    except WebSocketDisconnect:
        pass
    finally:
        active["closed"] = True
        if unsub is not None:
            unsub()
        for watched_mid in list(active.get("watched") or ()):
            removed_count = _remove_spectator(watched_mid, websocket)
            if removed_count is not None:
                play_service.emit_external_event({
                    "type": "match.spectators",
                    "matchId": watched_mid,
                    "count": removed_count,
                })
        active["watched"].clear()
        for watched_rid in list(active.get("racerWatched") or ()):
            _remove_racer_watcher(watched_rid, websocket)
        active["racerWatched"].clear()
        if uid is not None:
            _user_sockets.get(uid, set()).discard(websocket)
            if not _user_sockets.get(uid):
                _user_sockets.pop(uid, None)
        _bind_match_socket(active, None, websocket)
        _total_connections = max(0, _total_connections - 1)
        remaining_ip = _ip_connections.get(client_ip, 1) - 1
        if remaining_ip <= 0:
            _ip_connections.pop(client_ip, None)
        else:
            _ip_connections[client_ip] = remaining_ip


def _err_code(exc: Exception) -> str:
    msg = str(exc)
    if "not your turn" in msg:
        return "not_your_turn"
    if "illegal" in msg:
        return "illegal_move"
    if "not a participant" in msg or "not your seek" in msg:
        return "not_participant"
    if "finished" in msg:
        return "match_finished"
    return "error"


