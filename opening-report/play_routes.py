"""play_routes — FastAPI router for /api/play/* (seeks, pairing, live play, guest tokens, WS tickets).

Mounted by runtime_adapter via `app.include_router(play_router, prefix="/api")`.
The auth/rate-limit helpers live in runtime_adapter; they are imported lazily
inside the route handlers so this module can be imported before the adapter
finishes initializing (no import-time circularity).

Identity:
  - Authenticated users come from the Bearer token (async OIDC JWKS / introspection
    or explicitly opted-in dev dummy JWT).
  - Guests obtain a server-signed HMAC token via `POST /api/play/guest` and
    present it via `X-Play-Guest-Token`. Unsigned bare `X-Play-Guest-Id` is
    rejected unless `SCIDB_ALLOW_INSECURE_DEV_AUTH=1` (never in production).
  - WebSocket connections authenticate via single-use, 30s tickets minted by
    `POST /api/play/ws-ticket` (no raw OIDC JWTs in WebSocket URLs).
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import threading
import time
import uuid
from typing import Any

from fastapi import APIRouter, Header, HTTPException, Request, Response
from pydantic import BaseModel

import config
import jev_client
import native_play
import play_rules
from play_service import START_FEN, play_service

log = logging.getLogger(__name__)

router = APIRouter(prefix="/play", tags=["play"])

# Rate-limit buckets for /api/play routes.
_PLAY_RATE_KEY = "/api/play"
_PLAY_CHAT_RATE_KEY = "/api/play/chat"
_PLAY_POOL_RATE_KEY = "/api/play/pool"
_PLAY_CHALLENGE_RATE_KEY = "/api/play/challenge"

# Server-signed guest tokens (HMAC-SHA256).
_PROCESS_GUEST_SECRET = secrets.token_bytes(32)
_GUEST_ID_RE = re.compile(r"^guest-[A-Za-z0-9_-]{4,58}$")
_SAFE_FILENAME_ID_RE = re.compile(r"[^A-Za-z0-9_-]+")

# Single-use short-lived WebSocket tickets (30s TTL).
_WS_TICKET_TTL_SECONDS = 30.0
_MAX_WS_TICKETS = 10_000
_WS_TICKET_REDIS_PREFIX = "scidb:play:ws_ticket:"
_ws_tickets: dict[str, dict[str, Any]] = {}
_ws_tickets_lock = threading.Lock()
_ws_ticket_redis_url: str = ""
_ws_ticket_redis_client: Any = None
_ws_ticket_redis_owned: bool = False

_CONSUME_TICKET_LUA = (
    "local v = redis.call('GET', KEYS[1]); "
    "if v then redis.call('DEL', KEYS[1]) end; "
    "return v"
)


def _guest_secret() -> bytes:
    configured = os.environ.get("SCIDB_GUEST_SECRET", "").strip()
    return configured.encode("utf-8") if configured else _PROCESS_GUEST_SECRET


def sign_guest_id(guest_id: str) -> str:
    mac = hmac.new(_guest_secret(), guest_id.encode("utf-8"), hashlib.sha256).digest()
    sig = base64.urlsafe_b64encode(mac).rstrip(b"=").decode("ascii")
    return f"{guest_id}.{sig}"


def verify_guest_token(token: str | None) -> str | None:
    if not token or not isinstance(token, str) or "." not in token:
        return None
    parts = token.split(".")
    if len(parts) != 2:
        return None
    guest_id, provided_sig = parts
    if not _GUEST_ID_RE.fullmatch(guest_id) or not provided_sig:
        return None
    expected_token = sign_guest_id(guest_id)
    expected_sig = expected_token.split(".", 1)[1]
    if not hmac.compare_digest(expected_sig, provided_sig):
        return None
    return guest_id


def _guest_display_name(guest_id: str) -> str:
    return "Guest-" + guest_id[-4:].upper()


def mint_guest() -> dict[str, str]:
    guest_id = "guest-" + secrets.token_hex(6)
    guest_token = sign_guest_id(guest_id)
    return {
        "guestId": guest_id,
        "guestToken": guest_token,
        "name": _guest_display_name(guest_id),
    }


def configure_ws_ticket_store(*, redis_url: str = "", redis_client: Any = None) -> None:
    """Attach a Redis client (or URL) for cross-worker WS tickets.

    Falls back cleanly to in-memory `_ws_tickets` when neither is configured
    or when Redis is unavailable.
    """
    global _ws_ticket_redis_url, _ws_ticket_redis_client, _ws_ticket_redis_owned
    _ws_ticket_redis_url = (redis_url or "").strip()
    if redis_client is not None:
        _ws_ticket_redis_client = redis_client
        _ws_ticket_redis_owned = False
    else:
        _ws_ticket_redis_client = None
        _ws_ticket_redis_owned = False


async def close_ws_ticket_store() -> None:
    """Close any Redis client owned by the WS ticket store on shutdown."""
    global _ws_ticket_redis_client, _ws_ticket_redis_owned
    client = _ws_ticket_redis_client
    owned = _ws_ticket_redis_owned
    _ws_ticket_redis_client = None
    _ws_ticket_redis_owned = False
    if client is not None and owned:
        try:
            await client.aclose()
        except AttributeError:
            try:
                await client.close()
            except Exception:
                pass
        except Exception:
            pass


def _get_ws_ticket_redis() -> Any:
    global _ws_ticket_redis_client, _ws_ticket_redis_owned
    if _ws_ticket_redis_client is not None:
        return _ws_ticket_redis_client
    url = _ws_ticket_redis_url or os.environ.get("REDIS_URL", "").strip()
    if not url:
        return None
    try:
        import redis.asyncio as aioredis  # type: ignore
        _ws_ticket_redis_client = aioredis.from_url(url, decode_responses=True)
        _ws_ticket_redis_owned = True
        return _ws_ticket_redis_client
    except Exception as exc:
        log.warning("WS ticket Redis init failed (%s); using in-memory fallback", exc)
        return None


def issue_ws_ticket(user: dict[str, Any], is_guest: bool) -> str:
    now = time.monotonic()
    ticket = secrets.token_urlsafe(32)
    with _ws_tickets_lock:
        expired = [k for k, v in _ws_tickets.items() if v["expires_at"] <= now]
        for k in expired:
            _ws_tickets.pop(k, None)
        while len(_ws_tickets) >= _MAX_WS_TICKETS:
            oldest = next(iter(_ws_tickets))
            _ws_tickets.pop(oldest, None)
        _ws_tickets[ticket] = {
            "user": dict(user),
            "is_guest": is_guest,
            "expires_at": now + _WS_TICKET_TTL_SECONDS,
        }
    return ticket


def consume_ws_ticket(ticket: str | None) -> tuple[dict[str, Any], bool] | None:
    if not ticket or not isinstance(ticket, str):
        return None
    now = time.monotonic()
    with _ws_tickets_lock:
        entry = _ws_tickets.pop(ticket, None)
    if entry is None or entry["expires_at"] <= now:
        return None
    return dict(entry["user"]), bool(entry["is_guest"])


async def issue_ws_ticket_async(user: dict[str, Any], is_guest: bool) -> str:
    """Issue a single-use WS ticket backed by Redis when configured, else memory."""
    redis_client = _get_ws_ticket_redis()
    if redis_client is not None:
        ticket = secrets.token_urlsafe(32)
        payload = json.dumps({"user": dict(user), "is_guest": bool(is_guest)}, separators=(",", ":"))
        try:
            await redis_client.set(
                f"{_WS_TICKET_REDIS_PREFIX}{ticket}",
                payload,
                ex=max(1, int(_WS_TICKET_TTL_SECONDS)),
            )
            return ticket
        except Exception as exc:
            log.warning("Redis WS ticket write failed (%s); falling back to memory", exc)
    return issue_ws_ticket(user, is_guest)


async def consume_ws_ticket_async(ticket: str | None) -> tuple[dict[str, Any], bool] | None:
    """Atomically consume a single-use WS ticket from Redis (falling back to memory)."""
    if not ticket or not isinstance(ticket, str):
        return None
    redis_client = _get_ws_ticket_redis()
    if redis_client is not None:
        key = f"{_WS_TICKET_REDIS_PREFIX}{ticket}"
        raw = None
        try:
            if hasattr(redis_client, "getdel"):
                raw = await redis_client.getdel(key)
            else:
                raw = await redis_client.eval(_CONSUME_TICKET_LUA, 1, key)
        except Exception as exc:
            log.warning("Redis WS ticket consume failed (%s); checking in-memory fallback", exc)
            raw = None
        if raw is not None:
            try:
                doc = json.loads(raw)
                if isinstance(doc, dict) and isinstance(doc.get("user"), dict):
                    return dict(doc["user"]), bool(doc.get("is_guest", True))
            except (TypeError, ValueError):
                return None
    return consume_ws_ticket(ticket)


class SeekPayload(BaseModel):
    timeControl: dict[str, Any]
    variant: str = "standard"
    rated: bool = False
    color: str = "random"
    ratingRange: list[int] | None = None
    startFen: str | None = None


class PoolJoinPayload(BaseModel):
    baseSeconds: int
    incrementSeconds: int = 0
    rated: bool = False
    variant: str = "standard"


class ChallengePayload(BaseModel):
    timeControl: dict[str, Any]
    variant: str = "standard"
    color: str = "random"
    rated: bool = False
    startFen: str | None = None
    targetUsername: str | None = None


class ConditionalPremovesPayload(BaseModel):
    conditions: dict[str, str]


def _adapter():
    """Lazy import of runtime_adapter helpers (avoids circular import)."""
    import runtime_adapter as ra

    return ra._authenticate_bearer, ra._check_rate_limit, ra._client_ip


async def _play_user(request: Request, authorization: str | None) -> tuple[dict[str, Any], bool, str | None]:
    """Return (user, is_guest, guest_token).

    Auth resolution priority:
      1. OIDC Bearer JWT (or explicitly opted-in dev dummy JWT).
      2. Valid first-party ``cw_session`` cookie -> authenticated non-guest account.
      3. Signed HMAC ``X-Play-Guest-Token`` -> guest.
      4. Unsigned ``X-Play-Guest-Id`` ONLY when ``SCIDB_ALLOW_INSECURE_DEV_AUTH=1``,
         else mint a fresh guest identity.
    """
    authenticate, _, _ = _adapter()
    state_user = getattr(request.state, "user", None)
    payload: dict[str, Any] | None = None

    # Priority 1: OIDC Bearer JWT.
    if authorization:
        if isinstance(state_user, dict) and state_user.get("authKind") != "account":
            payload = state_user
        else:
            payload = await authenticate(authorization)
        if payload:
            sub = payload.get("sub") or payload.get("id") or "user-" + uuid.uuid4().hex[:8]
            name = payload.get("name") or payload.get("preferred_username") or sub
            username = payload.get("username") or payload.get("preferred_username") or name
            return {
                "id": sub,
                "username": username,
                "name": name,
                "rating": 1500,
                "title": payload.get("title"),
                "isGuest": False,
                "authKind": "oidc",
            }, False, None
    else:
        # Priority 2: First-party cw_session cookie (from middleware or direct lookup).
        if isinstance(state_user, dict) and not state_user.get("isGuest"):
            sub = state_user.get("sub") or state_user.get("id")
            if sub:
                username = state_user.get("username") or state_user.get("name") or sub
                return {
                    "id": sub,
                    "username": username,
                    "name": username,
                    "displayName": state_user.get("displayName") or username,
                    "rating": 1500,
                    "title": state_user.get("title"),
                    "isGuest": False,
                    "authKind": state_user.get("authKind", "account"),
                }, False, None
        raw_session = request.cookies.get("cw_session")
        if raw_session:
            import accounts  # noqa: WPS433

            resolved = await asyncio.to_thread(accounts.account_service.get_session, raw_session)
            if resolved is not None:
                acct_user = resolved[0]
                return {
                    "id": acct_user["id"],
                    "username": acct_user["username"],
                    "name": acct_user["username"],
                    "displayName": acct_user["displayName"],
                    "rating": 1500,
                    "title": acct_user.get("title"),
                    "isGuest": False,
                    "authKind": "account",
                }, False, None

    guest_token_hdr = request.headers.get("x-play-guest-token")
    if guest_token_hdr is not None:
        guest_id = verify_guest_token(guest_token_hdr.strip())
        if guest_id is None:
            raise HTTPException(
                status_code=401,
                detail={"code": "invalid_guest_token", "message": "Invalid or expired guest token"},
            )
        return {"id": guest_id, "name": _guest_display_name(guest_id), "rating": 1500}, True, guest_token_hdr.strip()

    bare_guest_id = request.headers.get("x-play-guest-id")
    if bare_guest_id is not None:
        if config.allow_insecure_dev_auth():
            if _GUEST_ID_RE.fullmatch(bare_guest_id):
                token = sign_guest_id(bare_guest_id)
                return {"id": bare_guest_id, "name": _guest_display_name(bare_guest_id), "rating": 1500}, True, token
        else:
            raise HTTPException(
                status_code=401,
                detail={"code": "guest_token_required", "message": "Signed X-Play-Guest-Token is required"},
            )

    minted = mint_guest()
    return {"id": minted["guestId"], "name": minted["name"], "rating": 1500}, True, minted["guestToken"]


def _set_guest_header(
    response: Response,
    user: dict[str, Any],
    is_guest: bool,
    guest_token: str | None = None,
) -> None:
    if is_guest:
        response.headers["X-Play-Guest-Id"] = user["id"]
        response.headers["X-Play-Guest-Token"] = guest_token or sign_guest_id(user["id"])


async def _rate_limit(request: Request, bucket: str = _PLAY_RATE_KEY) -> None:
    _, check, client_ip = _adapter()
    ip = client_ip(request)
    if not await check(ip, bucket):
        raise HTTPException(status_code=429, detail="rate limit exceeded")


@router.post("/guest")
async def create_guest(request: Request, response: Response) -> dict[str, str]:
    await _rate_limit(request)
    minted = mint_guest()
    response.headers["X-Play-Guest-Id"] = minted["guestId"]
    response.headers["X-Play-Guest-Token"] = minted["guestToken"]
    return minted


@router.get("/me")
async def play_me(
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    return {"userId": user["id"], "name": user["name"], "isGuest": is_guest}


@router.post("/ws-ticket")
async def create_ws_ticket(
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    ticket = await issue_ws_ticket_async(user, is_guest)
    return {
        "ticket": ticket,
        "userId": user["id"],
        "name": user["name"],
        "isGuest": is_guest,
        "expiresIn": int(_WS_TICKET_TTL_SECONDS),
    }


@router.post("/pool/join")
async def join_pool(
    body: PoolJoinPayload,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    await _rate_limit(request, _PLAY_POOL_RATE_KEY)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    if body.rated and is_guest:
        raise HTTPException(
            status_code=403,
            detail={"code": "rated_requires_auth", "message": "Rated games require sign-in"},
        )
    if body.variant not in play_rules.VALID_VARIANTS_SET:
        raise HTTPException(status_code=400, detail="unsupported variant")
    start_fen: str | None = None
    if body.variant == "chess960":
        try:
            start_fen = await native_play.chess960_start()
        except native_play.NativeRulesUnavailable as exc:
            raise HTTPException(status_code=503, detail={"code": "native_unavailable", "message": str(exc)}) from exc
    elif body.variant not in ("standard", "kingOfTheHill"):
        vstart = await native_play.variant_start(body.variant)
        start_fen = vstart.get("fen")
    try:
        return await asyncio.to_thread(
            play_service.join_pool,
            user,
            base_seconds=body.baseSeconds,
            increment_seconds=body.incrementSeconds,
            rated=body.rated,
            variant=body.variant,
            is_guest=is_guest,
            start_fen=start_fen,
        )
    except PermissionError:
        raise HTTPException(
            status_code=403,
            detail={"code": "rated_requires_auth", "message": "Rated games require sign-in"},
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.delete("/pool/leave")
async def leave_pool(
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    await asyncio.to_thread(play_service.leave_pool, user["id"])
    return {"ok": True}


@router.post("/challenge")
async def create_challenge(
    body: ChallengePayload,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    await _rate_limit(request, _PLAY_CHALLENGE_RATE_KEY)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    if body.rated and is_guest:
        raise HTTPException(
            status_code=403,
            detail={"code": "rated_requires_auth", "message": "Rated games require sign-in"},
        )
    target_user: dict[str, Any] | None = None
    if body.targetUsername is not None and body.targetUsername.strip():
        if is_guest:
            raise HTTPException(
                status_code=401,
                detail={"code": "auth_required", "message": "Sign in to challenge a player directly"},
            )
        import accounts  # noqa: WPS433

        target_user = await asyncio.to_thread(
            accounts.account_service.get_user_by_username, body.targetUsername.strip()
        )
        if target_user is None:
            raise HTTPException(
                status_code=404,
                detail={"code": "user_not_found", "message": "Player not found"},
            )
        if target_user["id"] == user["id"]:
            raise HTTPException(status_code=400, detail="cannot challenge yourself")
    if body.variant not in play_rules.VALID_VARIANTS_SET:
        raise HTTPException(status_code=400, detail="unsupported variant")
    payload = body.model_dump()
    if body.rated and payload.get("startFen"):
        if body.variant == "chess960" or payload["startFen"].strip() != play_rules.start_fen_for_variant(body.variant):
            raise HTTPException(status_code=400, detail="custom startFen is not allowed for rated challenges")
    if body.variant == "chess960" and not payload.get("startFen"):
        try:
            payload["startFen"] = await native_play.chess960_start()
        except native_play.NativeRulesUnavailable as exc:
            raise HTTPException(status_code=503, detail={"code": "native_unavailable", "message": str(exc)}) from exc
    elif body.variant not in ("standard", "kingOfTheHill") and not payload.get("startFen"):
        vstart = await native_play.variant_start(body.variant)
        payload["startFen"] = vstart.get("fen")
    try:
        return await asyncio.to_thread(
            play_service.create_challenge,
            user,
            payload,
            is_guest=is_guest,
            target_user=target_user,
        )
    except PermissionError as exc:
        if str(exc) == "auth_required":
            raise HTTPException(
                status_code=401,
                detail={"code": "auth_required", "message": "Sign in required"},
            ) from exc
        raise HTTPException(
            status_code=403,
            detail={"code": "rated_requires_auth", "message": "Rated games require sign-in"},
        ) from exc
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.get("/challenges/incoming")
async def incoming_challenges(
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    challenges = await asyncio.to_thread(play_service.list_incoming_challenges, user["id"])
    return {"challenges": challenges}


@router.get("/challenges/outgoing")
async def outgoing_challenges(
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    challenges = await asyncio.to_thread(play_service.list_outgoing_challenges, user["id"])
    return {"challenges": challenges}


@router.get("/challenge/{challenge_id}")
async def get_challenge(challenge_id: str) -> dict[str, Any]:
    ch = await asyncio.to_thread(play_service.get_challenge, challenge_id)
    if ch is None:
        raise HTTPException(status_code=404, detail="challenge not found")
    return ch


@router.post("/challenge/{challenge_id}/accept")
async def accept_challenge(
    challenge_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        return await asyncio.to_thread(play_service.accept_challenge, user, challenge_id, is_guest=is_guest)
    except KeyError:
        raise HTTPException(status_code=404, detail="challenge not found")
    except PermissionError as exc:
        if str(exc) == "challenge_wrong_target":
            raise HTTPException(
                status_code=403,
                detail={"code": "challenge_wrong_target", "message": "This challenge is for another player"},
            ) from exc
        raise HTTPException(
            status_code=403,
            detail={"code": "rated_requires_auth", "message": "Rated games require sign-in"},
        ) from exc
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/challenge/{challenge_id}/decline")
async def decline_challenge(
    challenge_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        return await asyncio.to_thread(play_service.decline_challenge, user["id"], challenge_id)
    except KeyError:
        raise HTTPException(status_code=404, detail="challenge not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not your challenge")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.delete("/challenge/{challenge_id}")
async def cancel_challenge(
    challenge_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        await asyncio.to_thread(play_service.cancel_challenge, user["id"], challenge_id)
    except KeyError:
        raise HTTPException(status_code=404, detail="challenge not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not your challenge")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    return {"ok": True}


@router.get("/live")
async def list_live_games() -> dict[str, Any]:
    import play_ws as _play_ws  # noqa: WPS433

    counts = _play_ws.get_spectator_counts()
    matches = await asyncio.to_thread(play_service.list_live_matches, counts)
    return {"matches": matches, "count": len(matches)}


@router.get("/tv")
async def get_tv() -> dict[str, Any]:
    import play_ws as _play_ws  # noqa: WPS433

    counts = _play_ws.get_spectator_counts()
    return await asyncio.to_thread(play_service.get_tv_match, counts)


@router.post("/seek")
async def create_seek(
    body: SeekPayload,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    if body.rated and is_guest:
        raise HTTPException(
            status_code=403,
            detail={"code": "rated_requires_auth", "message": "Rated games require sign-in"},
        )
    payload = body.model_dump()
    if body.variant not in play_rules.VALID_VARIANTS_SET:
        raise HTTPException(status_code=400, detail="unsupported variant")
    if body.rated and payload.get("startFen"):
        if body.variant == "chess960" or payload["startFen"].strip() != play_rules.start_fen_for_variant(body.variant):
            raise HTTPException(status_code=400, detail="custom startFen is not allowed for rated seeks")
    if body.variant == "chess960" and not payload.get("startFen"):
        try:
            payload["startFen"] = await native_play.chess960_start()
        except native_play.NativeRulesUnavailable as exc:
            raise HTTPException(status_code=503, detail={"code": "native_unavailable", "message": str(exc)}) from exc
    elif body.variant not in ("standard", "kingOfTheHill") and not payload.get("startFen"):
        vstart = await native_play.variant_start(body.variant)
        payload["startFen"] = vstart.get("fen")
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        return await asyncio.to_thread(play_service.create_seek, user, payload)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.get("/seeks")
async def list_seeks(
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> list[dict[str, Any]]:
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    return play_service.list_seeks(user["id"])


@router.get("/seeks/mine")
async def list_my_seeks(
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> list[dict[str, Any]]:
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    return play_service.list_my_seeks(user["id"])


@router.delete("/seek/{seek_id}")
async def cancel_seek(
    seek_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        await asyncio.to_thread(play_service.cancel_seek, user["id"], seek_id)
    except KeyError:
        raise HTTPException(status_code=404, detail="seek not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not your seek")
    return {"ok": True}


@router.post("/seek/{seek_id}/accept")
async def accept_seek(
    seek_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        return await asyncio.to_thread(play_service.accept_seek, user, seek_id, is_guest=is_guest)
    except KeyError:
        raise HTTPException(status_code=404, detail="seek not found")
    except PermissionError:
        raise HTTPException(
            status_code=403,
            detail={"code": "rated_requires_auth", "message": "Rated games require sign-in"},
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.get("/match/{match_id}")
async def get_match(match_id: str) -> dict[str, Any] | None:
    m = await asyncio.to_thread(play_service.get_match, match_id)
    if m is None:
        raise HTTPException(status_code=404, detail="match not found")
    return m


@router.get("/me/rating")
async def my_rating(
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    return await asyncio.to_thread(play_service.get_my_rating_summary, user["id"])


class MovePayload(BaseModel):
    uci: str


def _participant_or_403(user: dict[str, Any], match: dict[str, Any]) -> None:
    if user["id"] not in (match["white"]["id"], match["black"]["id"]):
        raise HTTPException(status_code=403, detail="not a participant")


async def _drain_conditional_premoves(match_id: str, move_res: dict[str, Any]) -> dict[str, Any]:
    """Execute any deferred non-standard (Chess960) correspondence conditional premove chain."""
    while True:
        pending = move_res.pop("pendingConditionalPremove", None)
        if not isinstance(pending, dict):
            break
        try:
            c_validated = await native_play.validate_move(
                pending["fen"], pending["uci"], pending["variant"]
            )
        except Exception:
            break
        if not c_validated.legal:
            break
        try:
            c_res = await asyncio.to_thread(
                play_service.submit_move,
                pending["user"],
                match_id,
                pending["uci"],
                validated=c_validated,
                expected_fen=pending["fen"],
                _chain_depth=int(pending.get("chainDepth", 1)),
            )
        except Exception:
            break
        move_res["match"] = c_res["match"]
        move_res["result"] = c_res["result"]
        move_res.setdefault("autoMoves", []).append(c_res["move"])
        if "pendingConditionalPremove" in c_res:
            move_res["pendingConditionalPremove"] = c_res["pendingConditionalPremove"]
    return move_res


@router.post("/match/{match_id}/move")
async def submit_move(
    match_id: str,
    body: MovePayload,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        # Authorize participant/turn/status/clock BEFORE calling native Tcl rules,
        # and pin expected_fen so an async validation cannot rewind a newer position.
        fen, variant = await asyncio.to_thread(play_service.prepare_move, user, match_id)
        validated = await native_play.validate_move(fen, body.uci, variant)
        res = await asyncio.to_thread(
            play_service.submit_move, user, match_id, body.uci, validated=validated, expected_fen=fen
        )
        return await _drain_conditional_premoves(match_id, res)
    except native_play.NativeRulesUnavailable as exc:
        raise HTTPException(status_code=503, detail={"code": "native_unavailable", "message": str(exc)}) from exc
    except KeyError:
        raise HTTPException(status_code=404, detail="match not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not a participant")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.get("/match/{match_id}/conditional-premoves")
async def get_conditional_premoves(
    match_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        return await asyncio.to_thread(play_service.get_conditional_premoves, user, match_id)
    except KeyError:
        raise HTTPException(status_code=404, detail="match not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not a participant")


@router.post("/match/{match_id}/conditional-premoves")
async def set_conditional_premoves(
    match_id: str,
    body: ConditionalPremovesPayload,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        return await asyncio.to_thread(
            play_service.set_conditional_premoves, user, match_id, body.conditions
        )
    except KeyError:
        raise HTTPException(status_code=404, detail="match not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not a participant")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.delete("/match/{match_id}/conditional-premoves")
async def delete_conditional_premoves(
    match_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        return await asyncio.to_thread(play_service.clear_conditional_premoves, user, match_id)
    except KeyError:
        raise HTTPException(status_code=404, detail="match not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not a participant")


@router.post("/match/{match_id}/berserk")
async def berserk_match(
    match_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        res = await asyncio.to_thread(play_service.berserk_match, user, match_id)
    except KeyError:
        raise HTTPException(status_code=404, detail="match not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not a participant")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    try:
        import tournaments  # noqa: WPS433

        if hasattr(tournaments, "tournament_service"):
            await asyncio.to_thread(tournaments.tournament_service.record_berserk, match_id, res["side"])
    except Exception:
        pass
    return res


@router.post("/match/{match_id}/resign")
async def resign_match(
    match_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        return await asyncio.to_thread(play_service.resign, user, match_id)
    except KeyError:
        raise HTTPException(status_code=404, detail="match not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not a participant")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.get("/match/{match_id}/moves")
async def match_moves(match_id: str) -> list[dict[str, Any]]:
    return await asyncio.to_thread(play_service.get_match_moves, match_id)


@router.get("/me/games")
async def my_games(
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    return await asyncio.to_thread(play_service.get_my_games_summary, user["id"])


class OfferPayload(BaseModel):
    kind: str  # 'draw' | 'rematch' | 'takeback'


class OfferResponsePayload(BaseModel):
    accept: bool
    kind: str | None = None


class ChatPayload(BaseModel):
    text: str


@router.post("/match/{match_id}/offer")
async def offer(
    match_id: str,
    body: OfferPayload,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        await asyncio.to_thread(play_service.offer, user, match_id, body.kind)
    except KeyError:
        raise HTTPException(status_code=404, detail="match not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not a participant")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    return {"ok": True}


@router.post("/match/{match_id}/offer/respond")
async def respond_offer(
    match_id: str,
    body: OfferResponsePayload,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        await asyncio.to_thread(play_service.respond_offer, user, match_id, body.accept, body.kind)
    except KeyError:
        raise HTTPException(status_code=404, detail="match not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not a participant")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    return {"ok": True}


@router.post("/match/{match_id}/add-time")
async def add_time(
    match_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        return await asyncio.to_thread(play_service.add_time, user, match_id)
    except KeyError:
        raise HTTPException(status_code=404, detail="match not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not a participant")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.get("/match/{match_id}/pgn")
async def match_pgn(match_id: str) -> Response:
    pgn = await asyncio.to_thread(play_service.match_to_pgn, match_id)
    if pgn is None:
        raise HTTPException(status_code=404, detail="match not found")
    safe_id = _SAFE_FILENAME_ID_RE.sub("", match_id)[:48] or "match"
    return Response(
        content=pgn,
        media_type="text/plain; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="{safe_id}.pgn"'},
    )


@router.post("/match/{match_id}/abort")
async def abort_match(
    match_id: str,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    try:
        return await asyncio.to_thread(play_service.abort, user, match_id)
    except KeyError:
        raise HTTPException(status_code=404, detail="match not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not a participant")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@router.post("/match/{match_id}/chat")
async def match_chat(
    match_id: str,
    body: ChatPayload,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    await _rate_limit(request, _PLAY_CHAT_RATE_KEY)
    user, is_guest, guest_token = await _play_user(request, authorization)
    _set_guest_header(response, user, is_guest, guest_token)
    match = await asyncio.to_thread(play_service.get_match, match_id)
    if match is None:
        raise HTTPException(status_code=404, detail="match not found")
    _participant_or_403(user, match)
    if not body.text.strip():
        raise HTTPException(status_code=400, detail="empty message")
    moderation = await jev_client.moderate_chat(body.text)
    if not moderation.get("allowed", True):
        raise HTTPException(
            status_code=400,
            detail={
                "code": "chat_moderated",
                "category": moderation.get("choice", "harassment_hate"),
                "message": moderation.get("reason") or "Message blocked by chat moderation",
            },
        )
    try:
        return await asyncio.to_thread(play_service.chat, user, match_id, body.text)
    except KeyError:
        raise HTTPException(status_code=404, detail="match not found")
    except PermissionError:
        raise HTTPException(status_code=403, detail="not a participant")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))


class ArchivePayload(BaseModel):
    databaseId: str


async def _find_target_database(ra: Any, database_id: str) -> dict[str, Any] | None:
    try:
        store_dbs = await ra.store.list_databases()
        for db in store_dbs or []:
            if db.get("id") == database_id:
                return db
    except Exception:
        pass
    for db in getattr(ra, "MOCK_DATABASES", []):
        if db.get("id") == database_id:
            return db
    if ra._tcl_bridge.is_available():
        try:
            bridge_dbs = await ra._tcl_bridge.list_databases()
            for db in bridge_dbs or []:
                if db.get("id") == database_id:
                    return db
        except Exception:
            pass
    return None


@router.post("/match/{match_id}/archive")
async def archive_match(
    match_id: str,
    body: ArchivePayload,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    await _rate_limit(request)
    user, is_guest, guest_token = await _play_user(request, authorization)
    if is_guest:
        raise HTTPException(
            status_code=401,
            detail={"code": "auth_required", "message": "Sign in to archive matches to a database"},
        )

    # Reuse the adapter's billing/import/job pipeline (lazy import avoids circularity).
    import runtime_adapter as ra  # noqa: WPS433
    import security as _security

    denied = await ra._billing_denied(authorization, request=request)
    if denied:
        return denied

    match = await asyncio.to_thread(play_service.get_match, match_id)
    if match is None:
        raise HTTPException(status_code=404, detail="match not found")
    if user["id"] not in (match["white"]["id"], match["black"]["id"]):
        raise HTTPException(status_code=403, detail="not a participant")
    if match["status"] != "finished":
        raise HTTPException(status_code=400, detail="match not finished")

    database_id = body.databaseId
    if not _security.is_safe_key_component(database_id):
        raise HTTPException(status_code=400, detail="invalid database id")

    target_db = await _find_target_database(ra, database_id)
    if target_db is None:
        raise HTTPException(status_code=404, detail="database not found")
    if target_db.get("readOnly"):
        raise HTTPException(status_code=403, detail="database is read-only")
    owner_id = target_db.get("ownerId") or target_db.get("userId")
    if owner_id and owner_id != user["id"]:
        raise HTTPException(status_code=403, detail="not database owner")

    pgn = await asyncio.to_thread(play_service.match_to_pgn, match_id)
    if not pgn:
        raise HTTPException(status_code=500, detail="could not generate PGN")

    filename = f"{match_id}.pgn"
    storage_key = f"uploads/{database_id}/{filename}"
    await ra._store_file(storage_key, pgn.encode("utf-8"))
    job_id = f"import-{uuid.uuid4().hex[:8]}"
    job_data = {
        "jobId": job_id,
        "type": "import",
        "status": "running",
        "progress": 0,
        "total": 10,
        "databaseId": database_id,
        "filename": filename,
        "storageKey": storage_key,
        "fileSize": len(pgn.encode("utf-8")),
        "source": "play-archive",
        "userId": user["id"],
    }
    await ra.store.set_job(job_id, job_data)
    ra._JOBS[job_id] = job_data  # backward-compat sync view
    asyncio.create_task(ra._simulate_job_progress(job_id, "import", 10))
    return {"jobId": job_id}
