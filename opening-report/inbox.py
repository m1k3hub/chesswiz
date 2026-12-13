"""inbox — Phase 5 Authenticated Direct Inbox Messages (DMs) backend.

Mounted by ``runtime_adapter.py`` via ``app.include_router(inbox.router)``
and wired during lifespan startup via::

    inbox.attach_inbox_services(
        play_service=...,
        account_service=...,
        session_factory=...,
        is_online_fn=...,
    )

Auth & security:
  - ALL endpoints require an authenticated non-guest account (HTTP 401 for
    guests and unauthenticated callers, even in ``SCIDB_PUBLIC_BETA=1``).
  - Cookie-authenticated ``POST /api/inbox/send`` enforces double-submit CSRF.
  - Per-user sliding-window rate limiting (HTTP 429).
  - Outgoing messages are checked by cloud-only ``jev_client.moderate_chat``
    (model ``jev-latest``, bounded state, confidence >= 0.70, deterministic
    regex fallback on unset key / timeout / error / abstention; zero network
    in pytest). Blocked messages return HTTP 400 ``{"code": "message_moderated"}``.
"""

from __future__ import annotations

import asyncio
import logging
import re
import sys
import threading
import time
import uuid
from collections import deque
from typing import Any, Callable

from fastapi import APIRouter, Header, HTTPException, Request
from pydantic import BaseModel
from sqlalchemy import create_engine, func, or_, select, update
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

import accounts
import config
import jev_client
from db.models import Base, IcsMessage, IcsUser

__all__ = [
    "INBOX_MAX_BODY_LEN",
    "INBOX_RATE_MAX_MESSAGES",
    "INBOX_RATE_WINDOW_SEC",
    "attach_inbox_services",
    "reset_inbox_services",
    "router",
]

log = logging.getLogger("chesswiz.inbox")

router = APIRouter(tags=["inbox"])

INBOX_MAX_BODY_LEN = 2000
INBOX_DEFAULT_LIMIT = 50
INBOX_MAX_LIMIT = 200
INBOX_MAX_THREADS = 100
INBOX_RATE_WINDOW_SEC = 60.0
INBOX_RATE_MAX_MESSAGES = 20

_CONTROL_CHARS_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")

_INBOX_TABLES = [IcsMessage.__table__]


class _InboxServices:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.play_service: Any = None
        self.account_service: Any = None
        self.session_factory: Any = None
        self.engine: Any = None
        self.owns_engine = False
        self.is_online_fn: Callable[[str], bool] | None = None
        self.rate_lock = threading.Lock()
        self.rate_buckets: dict[str, deque[float]] = {}


_svc = _InboxServices()


def _engine_of(session_factory: Any) -> Any:
    kw = getattr(session_factory, "kw", None)
    if isinstance(kw, dict) and kw.get("bind") is not None:
        return kw["bind"]
    return None


def _ensure_tables(engine: Any) -> None:
    if engine is None or config.is_production():
        return
    Base.metadata.create_all(engine, tables=_INBOX_TABLES)


def _bind_session_factory(
    *,
    play_service: Any = None,
    account_service: Any = None,
    session_factory: Any = None,
) -> None:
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


def attach_inbox_services(
    *,
    play_service: Any = None,
    account_service: Any = None,
    session_factory: Any = None,
    is_online_fn: Callable[[str], bool] | None = None,
) -> None:
    """Attach runtime services for Direct Inbox DMs."""
    with _svc.lock:
        if play_service is not None:
            _svc.play_service = play_service
        if account_service is not None:
            _svc.account_service = account_service
        if is_online_fn is not None:
            _svc.is_online_fn = is_online_fn
        _bind_session_factory(
            play_service=play_service,
            account_service=account_service,
            session_factory=session_factory,
        )


def reset_inbox_services() -> None:
    """Reset attached services and per-user rate buckets (tests)."""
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
        _svc.is_online_fn = None
    with _svc.rate_lock:
        _svc.rate_buckets.clear()


def _get_session_factory() -> Any:
    if _svc.session_factory is None:
        with _svc.lock:
            if _svc.session_factory is None:
                _bind_session_factory(
                    play_service=_svc.play_service,
                    account_service=_svc.account_service or accounts.account_service,
                )
    return _svc.session_factory


def _get_account_service() -> Any:
    return _svc.account_service or accounts.account_service


def _is_online(user_id: str) -> bool:
    fn = _svc.is_online_fn
    if not callable(fn) or not user_id:
        return False
    try:
        return bool(fn(user_id))
    except Exception:
        return False


def _emit_inbox_event(recipient_id: str, message: dict[str, Any]) -> None:
    ps = _svc.play_service
    emitter = getattr(ps, "emit_external_event", None) if ps is not None else None
    if not callable(emitter):
        return
    try:
        emitter({
            "type": "inbox.message",
            "recipientId": recipient_id,
            "message": message,
        })
    except Exception:
        log.warning("Failed to emit inbox.message event for %s", recipient_id, exc_info=True)


def _now_ms() -> int:
    return int(time.time() * 1000)


def _api_error(status: int, code: str, message: str) -> HTTPException:
    return HTTPException(status_code=status, detail={"code": code, "message": message})


def _check_rate_limit(user_id: str) -> None:
    now = time.monotonic()
    with _svc.rate_lock:
        bucket = _svc.rate_buckets.get(user_id)
        if bucket is None:
            bucket = deque()
            _svc.rate_buckets[user_id] = bucket
        cutoff = now - INBOX_RATE_WINDOW_SEC
        while bucket and bucket[0] <= cutoff:
            bucket.popleft()
        if len(bucket) >= INBOX_RATE_MAX_MESSAGES:
            raise _api_error(
                429,
                "rate_limited",
                "Too many direct messages sent. Please wait a moment.",
            )
        bucket.append(now)


# ---------------------------------------------------------------------------
# Strict non-guest account auth & CSRF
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


async def _require_inbox_account(
    request: Request,
    authorization: str | None,
    *,
    require_csrf: bool = False,
) -> dict[str, Any]:
    """Resolve authenticated non-guest account or raise HTTP 401.

    Guests (including signed ``X-Play-Guest-Token`` callers) are ALWAYS rejected
    with HTTP 401. Cookie-authenticated mutations verify double-submit CSRF.
    """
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
            display = str(state_user.get("displayName") or uname)[:64]
            return {"id": uid, "username": uname, "displayName": display}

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
                    display = str(payload.get("displayName") or uname)[:64]
                    return {"id": uid, "username": uname, "displayName": display}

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
            display = str(user.get("displayName") or uname)[:64]
            return {"id": uid, "username": uname, "displayName": display}

    raise _api_error(401, "auth_required", "Sign in with an account to use direct messages")


# ---------------------------------------------------------------------------
# Serialization & user lookup helpers
# ---------------------------------------------------------------------------


def _serialize_message(row: IcsMessage) -> dict[str, Any]:
    return {
        "id": str(row.id),
        "senderId": str(row.sender_id),
        "senderUsername": str(row.sender_username),
        "recipientId": str(row.recipient_id),
        "recipientUsername": str(row.recipient_username),
        "body": str(row.body),
        "readAt": int(row.read_at) if row.read_at is not None else None,
        "createdAt": int(row.created_at),
    }


def _lookup_user_by_username(session: Any, raw_username: str) -> dict[str, Any] | None:
    cleaned = str(raw_username or "").strip().lstrip("@").strip()
    if not cleaned or len(cleaned) > 64:
        return None
    acct = _get_account_service()
    getter = getattr(acct, "get_user_by_username", None) if acct is not None else None
    if callable(getter):
        try:
            u = getter(cleaned)
            if isinstance(u, dict) and u.get("id"):
                return {
                    "id": str(u["id"]),
                    "username": str(u.get("username") or cleaned),
                    "displayName": str(u.get("displayName") or u.get("username") or cleaned),
                }
        except Exception:
            pass
    row = session.execute(
        select(IcsUser).where(IcsUser.username_lower == cleaned.lower())
    ).scalar_one_or_none()
    if row is None:
        return None
    return {
        "id": str(row.id),
        "username": str(row.username),
        "displayName": str(row.display_name or row.username),
    }


def _lookup_users_by_ids(session: Any, user_ids: list[str]) -> dict[str, dict[str, str]]:
    clean = [uid for uid in dict.fromkeys(user_ids) if uid]
    if not clean:
        return {}
    out: dict[str, dict[str, str]] = {}
    try:
        rows = session.execute(
            select(IcsUser.id, IcsUser.username, IcsUser.display_name).where(IcsUser.id.in_(clean))
        ).all()
        for uid, uname, dname in rows:
            s_uid = str(uid)
            s_uname = str(uname)
            out[s_uid] = {
                "username": s_uname,
                "displayName": str(dname or s_uname),
            }
    except Exception:
        pass
    missing = [uid for uid in clean if uid not in out]
    if missing:
        acct = _get_account_service()
        getter = getattr(acct, "get_user_by_id", None) if acct is not None else None
        if callable(getter):
            for uid in missing:
                try:
                    u = getter(uid)
                    if isinstance(u, dict) and u.get("username"):
                        out[uid] = {
                            "username": str(u["username"]),
                            "displayName": str(u.get("displayName") or u["username"]),
                        }
                except Exception:
                    pass
    return out


# ---------------------------------------------------------------------------
# Request schemas & routes
# ---------------------------------------------------------------------------


class SendMessageBody(BaseModel):
    toUsername: str
    body: str


@router.get("/api/inbox/unread-count")
async def get_unread_count(
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, int]:
    user = await _require_inbox_account(request, authorization, require_csrf=False)

    def _run() -> int:
        with _get_session_factory()() as session:
            cnt = session.execute(
                select(func.count())
                .select_from(IcsMessage)
                .where(
                    (IcsMessage.recipient_id == user["id"])
                    & (IcsMessage.read_at.is_(None))
                )
            ).scalar_one()
            return int(cnt or 0)

    return {"unread": await asyncio.to_thread(_run)}


@router.get("/api/inbox/threads")
async def list_threads(
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await _require_inbox_account(request, authorization, require_csrf=False)
    me_id = user["id"]

    def _run() -> list[dict[str, Any]]:
        with _get_session_factory()() as session:
            rows = session.execute(
                select(IcsMessage)
                .where(
                    or_(
                        IcsMessage.sender_id == me_id,
                        IcsMessage.recipient_id == me_id,
                    )
                )
                .order_by(IcsMessage.created_at.desc(), IcsMessage.id.desc())
                .limit(5000)
            ).scalars().all()

            threads_by_peer: dict[str, dict[str, Any]] = {}
            for row in rows:
                s_id = str(row.sender_id)
                r_id = str(row.recipient_id)
                is_incoming = r_id == me_id
                peer_id = s_id if is_incoming else r_id
                fallback_uname = str(row.sender_username if is_incoming else row.recipient_username)

                entry = threads_by_peer.get(peer_id)
                if entry is None:
                    entry = {
                        "userId": peer_id,
                        "username": fallback_uname,
                        "displayName": fallback_uname,
                        "lastBody": str(row.body),
                        "lastAt": int(row.created_at),
                        "unread": 0,
                    }
                    threads_by_peer[peer_id] = entry
                if is_incoming and row.read_at is None:
                    entry["unread"] += 1

            peer_ids = list(threads_by_peer.keys())
            profiles = _lookup_users_by_ids(session, peer_ids)

            out: list[dict[str, Any]] = []
            for peer_id, entry in threads_by_peer.items():
                prof = profiles.get(peer_id)
                if prof:
                    entry["username"] = prof["username"]
                    entry["displayName"] = prof["displayName"]
                entry["online"] = _is_online(peer_id)
                out.append(entry)

            out.sort(key=lambda t: (-t["lastAt"], t["username"].lower()))
            return out[:INBOX_MAX_THREADS]

    return {"threads": await asyncio.to_thread(_run)}


@router.get("/api/inbox/threads/{username}")
async def get_thread(
    username: str,
    request: Request,
    limit: int = INBOX_DEFAULT_LIMIT,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await _require_inbox_account(request, authorization, require_csrf=False)
    me_id = user["id"]
    try:
        cap = max(1, min(int(limit), INBOX_MAX_LIMIT))
    except (TypeError, ValueError):
        cap = INBOX_DEFAULT_LIMIT

    def _run() -> dict[str, Any]:
        sf = _get_session_factory()
        now = _now_ms()
        with sf.begin() as session:
            peer = _lookup_user_by_username(session, username)
            if peer is None:
                raise _api_error(404, "user_not_found", "User not found")
            peer_id = peer["id"]

            # Mark unread incoming messages from peer -> me as read.
            if peer_id != me_id:
                session.execute(
                    update(IcsMessage)
                    .where(
                        (IcsMessage.sender_id == peer_id)
                        & (IcsMessage.recipient_id == me_id)
                        & (IcsMessage.read_at.is_(None))
                    )
                    .values(read_at=now)
                )

            rows = session.execute(
                select(IcsMessage)
                .where(
                    or_(
                        (IcsMessage.sender_id == me_id) & (IcsMessage.recipient_id == peer_id),
                        (IcsMessage.sender_id == peer_id) & (IcsMessage.recipient_id == me_id),
                    )
                )
                .order_by(IcsMessage.created_at.desc(), IcsMessage.id.desc())
                .limit(cap)
            ).scalars().all()

            messages = [_serialize_message(r) for r in reversed(rows)]

        return {
            "peer": {
                "id": peer["id"],
                "username": peer["username"],
                "displayName": peer["displayName"],
                "online": _is_online(peer["id"]),
            },
            "messages": messages,
        }

    return await asyncio.to_thread(_run)


@router.post("/api/inbox/send", status_code=201)
async def send_message(
    body: SendMessageBody,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    sender = await _require_inbox_account(request, authorization, require_csrf=True)

    raw_text = "" if body.body is None else str(body.body)
    raw_text = raw_text.replace("\r\n", "\n").replace("\r", "\n")
    cleaned = _CONTROL_CHARS_RE.sub("", raw_text).strip()
    if not cleaned:
        raise _api_error(400, "empty_message", "Message body cannot be empty")
    if len(cleaned) > INBOX_MAX_BODY_LEN:
        raise _api_error(
            400,
            "message_too_long",
            f"Message cannot exceed {INBOX_MAX_BODY_LEN} characters",
        )

    to_raw = str(body.toUsername or "").strip().lstrip("@").strip()
    if not to_raw:
        raise _api_error(400, "invalid_recipient", "Recipient username is required")

    def _resolve_recipient() -> dict[str, Any]:
        with _get_session_factory()() as session:
            peer = _lookup_user_by_username(session, to_raw)
        if peer is None:
            raise _api_error(404, "user_not_found", "Recipient user not found")
        if peer["id"] == sender["id"]:
            raise _api_error(400, "cannot_message_self", "You cannot send a direct message to yourself")
        return peer

    recipient = await asyncio.to_thread(_resolve_recipient)

    # Enforce per-user rate limit BEFORE moderation to protect external quota.
    _check_rate_limit(sender["id"])

    # Cloud-only TypeSafe Jev moderation with deterministic regex fallback.
    moderation = await jev_client.moderate_chat(cleaned)
    if not moderation.get("allowed", True):
        raise _api_error(
            400,
            "message_moderated",
            str(moderation.get("reason") or "Message blocked by moderation"),
        )

    def _persist() -> dict[str, Any]:
        now = _now_ms()
        msg_row = IcsMessage(
            id=f"msg-{uuid.uuid4().hex[:16]}",
            sender_id=sender["id"],
            sender_username=sender["username"],
            recipient_id=recipient["id"],
            recipient_username=recipient["username"],
            body=cleaned,
            read_at=None,
            created_at=now,
        )
        with _get_session_factory().begin() as session:
            session.add(msg_row)
        return _serialize_message(msg_row)

    msg_dict = await asyncio.to_thread(_persist)
    _emit_inbox_event(recipient["id"], msg_dict)
    return {"message": msg_dict}
