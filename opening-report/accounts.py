"""accounts — First-party accounts, scrypt passwords, HttpOnly cookie+CSRF sessions,
per-speed Glicko-2 ratings/history, social follows, and game archive queries.

Security guarantees:
  - Password hashing uses stdlib ``hashlib.scrypt`` (n=16384, r=8, p=1, 16-byte salt)
    with constant-time ``hmac.compare_digest`` verification and a dummy scrypt check
    on unknown usernames to defeat timing enumeration.
  - Session tokens are 32-byte urlsafe secrets; ONLY their SHA-256 hex digest is
    stored in ``ics_sessions.id``.
  - ``cw_session`` cookie is ``HttpOnly``, ``SameSite=Lax``, ``Path=/``, ``Secure``
    in production or HTTPS requests, with a 30-day TTL.
  - ``cw_csrf`` double-submit cookie is paired with ``X-CW-CSRF`` header verification
    and ``Origin`` validation on cookie-authenticated state-changing requests.
  - Bio edits are moderated via ``jev_client.moderate_chat`` (cloud-only TypeSafe
    Jev with deterministic fallback and stubbed tests).
"""

from __future__ import annotations

import asyncio
import hashlib
import hmac
import logging
import os
import re
import secrets
import time
import uuid
from typing import Any
from urllib.parse import urlsplit

from fastapi import APIRouter, Header, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel
from sqlalchemy import create_engine, delete, func, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

import config
import jev_client
import rating
from db.models import (
    Base,
    IcsFollow,
    IcsSession,
    IcsUser,
    PlayPerfRating,
    PlayRatingHistory,
    PlayUserGame,
)
from db.play_state import _ACCOUNT_AND_PERF_TABLES, PlayStateStore, sync_url

log = logging.getLogger(__name__)

router = APIRouter(prefix="/api/auth", tags=["auth"])

SESSION_COOKIE_NAME = "cw_session"
CSRF_COOKIE_NAME = "cw_csrf"
CSRF_HEADER_NAME = "X-CW-CSRF"
SESSION_TTL_SECONDS = 30 * 86400
SESSION_TTL_MS = SESSION_TTL_SECONDS * 1000
_LAST_SEEN_THROTTLE_MS = 60_000

_SCRYPT_N = 16384
_SCRYPT_R = 8
_SCRYPT_P = 1
_SCRYPT_DKLEN = 32
_SALT_BYTES = 16

_USERNAME_RE = re.compile(r"^[A-Za-z][A-Za-z0-9_-]{2,23}$")
_EMAIL_RE = re.compile(r"^[^@\s]{1,64}@[^@\s]{1,189}\.[^@\s]{2,}$")
_COUNTRY_RE = re.compile(r"^[A-Za-z]{2}$")

RESERVED_USERNAMES: frozenset[str] = frozenset({
    "admin",
    "root",
    "system",
    "stockfish",
    "anonymous",
    "guest",
    "support",
    "chesswiz",
    "moderator",
    "staff",
    "official",
})

_AUTH_REGISTER_RATE_KEY = "/api/auth/register"
_AUTH_LOGIN_RATE_KEY = "/api/auth/login"
_AUTH_LOGIN_USER_RATE_KEY = "/api/auth/login:user"
_AUTH_PASSWORD_RATE_KEY = "/api/auth/change-password"
_AUTH_ME_PATCH_RATE_KEY = "/api/auth/me"

ACCOUNT_PERFS: tuple[str, ...] = (*rating.PERFS, "puzzle")
VALID_ACCOUNT_PERFS: frozenset[str] = frozenset(ACCOUNT_PERFS)
_ACCOUNT_PERF_CANONICAL: dict[str, str] = {p.lower(): p for p in ACCOUNT_PERFS}


def _now_ms() -> int:
    return int(time.time() * 1000)


# ---------------------------------------------------------------------------
# Scrypt password hashing (constant-time + timing-enumeration protection)
# ---------------------------------------------------------------------------


def hash_password(password: str) -> str:
    salt = secrets.token_bytes(_SALT_BYTES)
    dk = hashlib.scrypt(
        password.encode("utf-8"),
        salt=salt,
        n=_SCRYPT_N,
        r=_SCRYPT_R,
        p=_SCRYPT_P,
        dklen=_SCRYPT_DKLEN,
    )
    return f"scrypt${_SCRYPT_N}${_SCRYPT_R}${_SCRYPT_P}${salt.hex()}${dk.hex()}"


def verify_password(password: str, stored_hash: str) -> bool:
    if not isinstance(password, str) or not isinstance(stored_hash, str):
        return False
    parts = stored_hash.split("$")
    if len(parts) != 6 or parts[0] != "scrypt":
        return False
    try:
        n = int(parts[1])
        r = int(parts[2])
        p = int(parts[3])
        salt = bytes.fromhex(parts[4])
        expected = bytes.fromhex(parts[5])
    except (TypeError, ValueError):
        return False
    if not salt or not expected:
        return False
    try:
        actual = hashlib.scrypt(
            password.encode("utf-8"),
            salt=salt,
            n=n,
            r=r,
            p=p,
            dklen=len(expected),
        )
    except ValueError:
        return False
    return hmac.compare_digest(actual, expected)


# Precomputed dummy hash with identical scrypt cost parameters to defeat
# username timing enumeration when a login username does not exist.
_DUMMY_PASSWORD_HASH: str = hash_password("dummy-timing-equalizer-password-never-matches")


def hash_session_token(raw_token: str) -> str:
    return hashlib.sha256(raw_token.encode("utf-8")).hexdigest()


# ---------------------------------------------------------------------------
# Input validation helpers
# ---------------------------------------------------------------------------


class AccountError(ValueError):
    def __init__(self, code: str, message: str, status_code: int = 400) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.status_code = status_code


def validate_username(raw: Any) -> str:
    if not isinstance(raw, str):
        raise AccountError("invalid_username", "Username is required")
    username = raw.strip()
    if not _USERNAME_RE.fullmatch(username):
        raise AccountError(
            "invalid_username",
            "Username must be 3-24 characters, start with a letter, and contain only letters, digits, '_' or '-'",
        )
    if username.lower() in RESERVED_USERNAMES:
        raise AccountError("reserved_username", "This username is reserved")
    return username


def validate_password(raw: Any) -> str:
    if not isinstance(raw, str):
        raise AccountError("invalid_password", "Password is required")
    if "\x00" in raw or len(raw) < 8 or len(raw) > 128:
        raise AccountError("invalid_password", "Password must be 8-128 characters")
    return raw


def validate_email(raw: Any) -> str | None:
    if raw is None:
        return None
    if not isinstance(raw, str):
        raise AccountError("invalid_email", "Invalid email address")
    cleaned = raw.strip()
    if not cleaned:
        return None
    if len(cleaned) > 254 or any(ord(ch) < 32 or ord(ch) == 127 for ch in cleaned):
        raise AccountError("invalid_email", "Invalid email address")
    if not _EMAIL_RE.fullmatch(cleaned):
        raise AccountError("invalid_email", "Invalid email address")
    return cleaned


def validate_display_name(raw: Any) -> str:
    if not isinstance(raw, str):
        raise AccountError("invalid_display_name", "Display name must be a string")
    cleaned = raw.strip()
    if not cleaned or len(cleaned) > 48:
        raise AccountError("invalid_display_name", "Display name must be 1-48 characters")
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in cleaned):
        raise AccountError("invalid_display_name", "Display name contains invalid characters")
    return cleaned


def validate_bio(raw: Any) -> str:
    if not isinstance(raw, str):
        raise AccountError("invalid_bio", "Bio must be a string")
    normalized = raw.replace("\r\n", "\n").replace("\r", "\n")
    cleaned = "".join(ch for ch in normalized if ch == "\n" or (ord(ch) >= 32 and ord(ch) != 127)).strip()
    if len(cleaned) > 400:
        raise AccountError("invalid_bio", "Bio must be at most 400 characters")
    return cleaned


def validate_country(raw: Any) -> str | None:
    if raw is None:
        return None
    if not isinstance(raw, str):
        raise AccountError("invalid_country", "Country must be a 2-letter ISO code")
    cleaned = raw.strip()
    if not cleaned:
        return None
    if not _COUNTRY_RE.fullmatch(cleaned):
        raise AccountError("invalid_country", "Country must be a 2-letter ISO code")
    return cleaned.upper()


def _escape_like_prefix(text: str) -> str:
    return text.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _user_dict(row: IcsUser) -> dict[str, Any]:
    return {
        "id": str(row.id),
        "username": str(row.username),
        "displayName": str(row.display_name),
        "bio": str(row.bio or ""),
        "country": str(row.country) if row.country else None,
        "title": str(row.title) if row.title else None,
        "createdAt": int(row.created_at),
        "lastSeenAt": int(row.last_seen_at),
    }


def _default_perf_entry() -> dict[str, Any]:
    return {
        "rating": 1500,
        "rd": 350,
        "vol": 0.06,
        "games": 0,
        "wins": 0,
        "losses": 0,
        "draws": 0,
        "provisional": True,
    }


# ---------------------------------------------------------------------------
# Cookie & CSRF helpers
# ---------------------------------------------------------------------------


def is_secure_request(request: Request) -> bool:
    if config.is_production():
        return True
    if request.url.scheme == "https":
        return True
    forwarded_proto = request.headers.get("x-forwarded-proto", "")
    if forwarded_proto:
        first = forwarded_proto.split(",")[0].strip().lower()
        if first == "https":
            return True
    return False


def set_session_cookies(
    response: Response,
    request: Request,
    raw_token: str,
    csrf_token: str,
) -> None:
    secure = is_secure_request(request)
    response.set_cookie(
        key=SESSION_COOKIE_NAME,
        value=raw_token,
        max_age=SESSION_TTL_SECONDS,
        httponly=True,
        samesite="lax",
        path="/",
        secure=secure,
    )
    response.set_cookie(
        key=CSRF_COOKIE_NAME,
        value=csrf_token,
        max_age=SESSION_TTL_SECONDS,
        httponly=False,
        samesite="lax",
        path="/",
        secure=secure,
    )


def clear_session_cookies(response: Response, request: Request) -> None:
    secure = is_secure_request(request)
    response.delete_cookie(
        key=SESSION_COOKIE_NAME,
        path="/",
        samesite="lax",
        secure=secure,
        httponly=True,
    )
    response.delete_cookie(
        key=CSRF_COOKIE_NAME,
        path="/",
        samesite="lax",
        secure=secure,
        httponly=False,
    )


def is_allowed_origin(request: Request) -> bool:
    """Validate the Origin header when present on browser requests."""
    origin = (request.headers.get("origin") or "").strip().rstrip("/")
    if not origin:
        return True
    try:
        allowed = config.parse_allowed_origins()
    except ValueError:
        return False
    if "*" in allowed and not config.is_production():
        return True
    if origin in {o.rstrip("/") for o in allowed}:
        return True
    # Also accept strict same-origin host match (e.g. local dev or proxy).
    req_host = (request.headers.get("host") or "").strip().lower()
    if req_host:
        parsed = urlsplit(origin)
        if parsed.netloc.lower() == req_host:
            if not config.is_production() or parsed.scheme == "https":
                return True
    return False


def verify_csrf(request: Request, expected_csrf_token: str) -> bool:
    """Verify double-submit CSRF cookie + X-CW-CSRF header + Origin."""
    if not expected_csrf_token:
        return False
    header_token = (request.headers.get(CSRF_HEADER_NAME) or "").strip()
    cookie_token = (request.cookies.get(CSRF_COOKIE_NAME) or "").strip()
    if not header_token or not cookie_token:
        return False
    if not hmac.compare_digest(header_token, cookie_token):
        return False
    if not hmac.compare_digest(header_token, expected_csrf_token):
        return False
    if not is_allowed_origin(request):
        return False
    return True


# ---------------------------------------------------------------------------
# AccountService
# ---------------------------------------------------------------------------


class AccountService:
    """SQLAlchemy-backed first-party account, session, rating, and social service."""

    def __init__(
        self,
        *,
        database_url: str = "",
        play_store: PlayStateStore | None = None,
    ) -> None:
        self._owns_engine = False
        self.engine = None
        self._session_factory = None
        self._configure_engine(database_url=database_url, play_store=play_store)

    def _configure_engine(
        self,
        *,
        database_url: str = "",
        play_store: PlayStateStore | None = None,
    ) -> None:
        if play_store is not None and play_store.enabled and play_store.engine is not None:
            self.engine = play_store.engine
            self._session_factory = play_store.session_factory
            self._owns_engine = False
            if not config.is_production():
                Base.metadata.create_all(self.engine, tables=_ACCOUNT_AND_PERF_TABLES)
            return

        url = (
            database_url
            or os.environ.get("PLAY_DATABASE_URL", "").strip()
            or os.environ.get("DATABASE_URL", "").strip()
        )
        if url:
            self.engine = create_engine(sync_url(url), pool_pre_ping=True)
            self._owns_engine = True
            if not config.is_production():
                Base.metadata.create_all(self.engine, tables=_ACCOUNT_AND_PERF_TABLES)
            self._session_factory = sessionmaker(self.engine, expire_on_commit=False)
            return

        # Local dev / unit-test fallback: thread-safe in-memory SQLite using the
        # exact same SQLAlchemy schema and queries as production PostgreSQL.
        self.engine = create_engine(
            "sqlite://",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        self._owns_engine = True
        Base.metadata.create_all(self.engine, tables=_ACCOUNT_AND_PERF_TABLES)
        self._session_factory = sessionmaker(self.engine, expire_on_commit=False)

    def attach_play_store(self, play_store: PlayStateStore | None) -> None:
        """Rebind to *play_store*'s engine/session factory when enabled."""
        if play_store is None or not play_store.enabled:
            return
        if self.engine is play_store.engine:
            return
        self.close()
        self._configure_engine(play_store=play_store)

    @property
    def enabled(self) -> bool:
        return self._session_factory is not None

    def close(self) -> None:
        if self.engine is not None and self._owns_engine:
            self.engine.dispose()
        self.engine = None
        self._session_factory = None
        self._owns_engine = False

    def reset_play_data(self) -> None:
        """Clear rating, rating-history, and game-index rows (used by play_service.reset)."""
        if self._session_factory is None:
            return
        with self._session_factory.begin() as session:
            for model in (PlayUserGame, PlayRatingHistory, PlayPerfRating):
                session.execute(delete(model))

    def reset(self) -> None:
        """Wipe all Phase 2 tables (used between test cases)."""
        if self._session_factory is None:
            return
        with self._session_factory.begin() as session:
            for model in (
                PlayUserGame,
                PlayRatingHistory,
                PlayPerfRating,
                IcsFollow,
                IcsSession,
                IcsUser,
            ):
                session.execute(delete(model))

    # ---- Accounts & sessions ----

    def register(
        self,
        username: str,
        password: str,
        *,
        email: str | None = None,
        user_agent: str | None = None,
        ip: str | None = None,
    ) -> tuple[dict[str, Any], str, str]:
        """Create a new account and an initial session.

        Returns ``(account_user, raw_session_token, csrf_token)``.
        """
        clean_username = validate_username(username)
        clean_password = validate_password(password)
        clean_email = validate_email(email)
        username_lower = clean_username.lower()
        pw_hash = hash_password(clean_password)
        now = _now_ms()
        user_id = f"u-{uuid.uuid4().hex[:16]}"

        raw_token = secrets.token_urlsafe(32)
        token_hash = hash_session_token(raw_token)
        csrf_token = secrets.token_urlsafe(24)

        assert self._session_factory is not None
        try:
            with self._session_factory.begin() as session:
                existing = session.execute(
                    select(IcsUser.id).where(IcsUser.username_lower == username_lower)
                ).scalar_one_or_none()
                if existing is not None:
                    raise AccountError("username_taken", "Username is already taken", status_code=409)
                user_row = IcsUser(
                    id=user_id,
                    username=clean_username,
                    username_lower=username_lower,
                    display_name=clean_username,
                    email=clean_email,
                    password_hash=pw_hash,
                    bio="",
                    country=None,
                    title=None,
                    created_at=now,
                    last_seen_at=now,
                )
                session.add(user_row)
                session.flush()
                session.add(IcsSession(
                    id=token_hash,
                    user_id=user_id,
                    csrf_token=csrf_token,
                    created_at=now,
                    expires_at=now + SESSION_TTL_MS,
                    user_agent=(user_agent or "")[:256] or None,
                    ip=(ip or "")[:64] or None,
                ))
                user_out = _user_dict(user_row)
        except IntegrityError as exc:
            raise AccountError("username_taken", "Username is already taken", status_code=409) from exc

        return user_out, raw_token, csrf_token

    def login(
        self,
        username: str,
        password: str,
        *,
        user_agent: str | None = None,
        ip: str | None = None,
    ) -> tuple[dict[str, Any], str, str]:
        """Authenticate an account and issue a fresh session.

        Always executes an scrypt check even when the username does not exist
        to prevent timing-based username enumeration.
        """
        if not isinstance(username, str) or not isinstance(password, str):
            verify_password("", _DUMMY_PASSWORD_HASH)
            raise AccountError("invalid_credentials", "Invalid username or password", status_code=401)
        username_lower = username.strip().lower()
        if not username_lower or not password or len(password) > 128:
            verify_password(password[:128] if password else "", _DUMMY_PASSWORD_HASH)
            raise AccountError("invalid_credentials", "Invalid username or password", status_code=401)

        assert self._session_factory is not None
        with self._session_factory() as session:
            user_row = session.execute(
                select(IcsUser).where(IcsUser.username_lower == username_lower)
            ).scalar_one_or_none()

        if user_row is None:
            verify_password(password, _DUMMY_PASSWORD_HASH)
            raise AccountError("invalid_credentials", "Invalid username or password", status_code=401)

        if not verify_password(password, str(user_row.password_hash)):
            raise AccountError("invalid_credentials", "Invalid username or password", status_code=401)

        now = _now_ms()
        raw_token = secrets.token_urlsafe(32)
        token_hash = hash_session_token(raw_token)
        csrf_token = secrets.token_urlsafe(24)

        with self._session_factory.begin() as session:
            db_user = session.get(IcsUser, user_row.id)
            if db_user is None:
                raise AccountError("invalid_credentials", "Invalid username or password", status_code=401)
            db_user.last_seen_at = now
            session.add(IcsSession(
                id=token_hash,
                user_id=db_user.id,
                csrf_token=csrf_token,
                created_at=now,
                expires_at=now + SESSION_TTL_MS,
                user_agent=(user_agent or "")[:256] or None,
                ip=(ip or "")[:64] or None,
            ))
            user_out = _user_dict(db_user)

        return user_out, raw_token, csrf_token

    def get_session(self, raw_token: str | None) -> tuple[dict[str, Any], str, str] | None:
        """Resolve a raw ``cw_session`` cookie token.

        Returns ``(account_user, csrf_token, session_hash)`` or ``None``.
        """
        if not raw_token or not isinstance(raw_token, str):
            return None
        token_hash = hash_session_token(raw_token.strip())
        now = _now_ms()
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            sess = session.get(IcsSession, token_hash)
            if sess is None:
                return None
            if int(sess.expires_at) <= now:
                session.delete(sess)
                return None
            user_row = session.get(IcsUser, sess.user_id)
            if user_row is None:
                session.delete(sess)
                return None
            if now - int(user_row.last_seen_at) >= _LAST_SEEN_THROTTLE_MS:
                user_row.last_seen_at = now
            return _user_dict(user_row), str(sess.csrf_token), str(sess.id)

    def get_session_user(self, raw_token: str | None) -> dict[str, Any] | None:
        """Return the authenticated ``AccountUser`` for *raw_token*, or ``None``."""
        resolved = self.get_session(raw_token)
        return resolved[0] if resolved is not None else None

    def revoke_session(self, raw_token: str | None) -> bool:
        if not raw_token or not isinstance(raw_token, str):
            return False
        token_hash = hash_session_token(raw_token.strip())
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            sess = session.get(IcsSession, token_hash)
            if sess is None:
                return False
            session.delete(sess)
            return True

    def update_profile(
        self,
        user_id: str,
        *,
        bio: str | None = None,
        country: str | None = None,
        display_name: str | None = None,
        set_bio: bool = False,
        set_country: bool = False,
        set_display_name: bool = False,
    ) -> dict[str, Any]:
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            user_row = session.get(IcsUser, user_id)
            if user_row is None:
                raise AccountError("user_not_found", "Account not found", status_code=404)
            if set_bio:
                user_row.bio = validate_bio(bio if bio is not None else "")
            if set_country:
                user_row.country = validate_country(country)
            if set_display_name:
                user_row.display_name = validate_display_name(display_name)
            user_row.last_seen_at = _now_ms()
            return _user_dict(user_row)

    def change_password(
        self,
        user_id: str,
        current_password: str,
        new_password: str,
        *,
        keep_session_hash: str | None = None,
    ) -> None:
        clean_new = validate_password(new_password)
        assert self._session_factory is not None
        with self._session_factory() as session:
            user_row = session.get(IcsUser, user_id)
            if user_row is None:
                raise AccountError("user_not_found", "Account not found", status_code=404)
            stored_hash = str(user_row.password_hash)

        if not isinstance(current_password, str) or not verify_password(current_password, stored_hash):
            raise AccountError("invalid_password", "Current password is incorrect", status_code=400)

        new_hash = hash_password(clean_new)
        with self._session_factory.begin() as session:
            db_user = session.get(IcsUser, user_id)
            if db_user is None:
                raise AccountError("user_not_found", "Account not found", status_code=404)
            db_user.password_hash = new_hash
            stmt = delete(IcsSession).where(IcsSession.user_id == user_id)
            if keep_session_hash:
                stmt = stmt.where(IcsSession.id != keep_session_hash)
            session.execute(stmt)

    # ---- User lookups & search (contract for profiles.py) ----

    def get_user_by_username(self, username: str) -> dict[str, Any] | None:
        if not isinstance(username, str) or not username.strip():
            return None
        lowered = username.strip().lower()
        assert self._session_factory is not None
        with self._session_factory() as session:
            row = session.execute(
                select(IcsUser).where(IcsUser.username_lower == lowered)
            ).scalar_one_or_none()
            return _user_dict(row) if row is not None else None

    def get_user_by_id(self, user_id: str) -> dict[str, Any] | None:
        if not isinstance(user_id, str) or not user_id.strip():
            return None
        assert self._session_factory is not None
        with self._session_factory() as session:
            row = session.get(IcsUser, user_id.strip())
            return _user_dict(row) if row is not None else None

    def get_usernames_by_ids(self, user_ids: list[str]) -> dict[str, str]:
        clean = [u for u in dict.fromkeys(user_ids) if isinstance(u, str) and u]
        if not clean or self._session_factory is None:
            return {}
        with self._session_factory() as session:
            rows = session.execute(
                select(IcsUser.id, IcsUser.username).where(IcsUser.id.in_(clean))
            ).all()
            return {str(uid): str(uname) for uid, uname in rows}

    def search_users(self, query: str, limit: int = 15) -> list[dict[str, Any]]:
        if not isinstance(query, str):
            return []
        q = query.strip().lower()
        if not q:
            return []
        cap = max(1, min(int(limit), 50))
        pattern = f"{_escape_like_prefix(q)}%"
        assert self._session_factory is not None
        with self._session_factory() as session:
            rows = session.execute(
                select(IcsUser, PlayPerfRating.rating)
                .outerjoin(
                    PlayPerfRating,
                    (PlayPerfRating.user_id == IcsUser.id) & (PlayPerfRating.perf == "blitz"),
                )
                .where(IcsUser.username_lower.like(pattern, escape="\\"))
                .order_by(IcsUser.username_lower.asc())
                .limit(cap)
            ).all()
            out: list[dict[str, Any]] = []
            for user_row, blitz_rating in rows:
                out.append({
                    "id": str(user_row.id),
                    "username": str(user_row.username),
                    "displayName": str(user_row.display_name),
                    "title": str(user_row.title) if user_row.title else None,
                    "country": str(user_row.country) if user_row.country else None,
                    "blitzRating": int(round(float(blitz_rating))) if blitz_rating is not None else 1500,
                })
            return out

    # ---- Social follows (contract for profiles.py) ----

    def follow(self, follower_id: str, target_id: str) -> bool:
        if not follower_id or not target_id:
            raise ValueError("invalid follow target")
        if follower_id == target_id:
            raise ValueError("cannot follow yourself")
        now = _now_ms()
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            existing = session.get(IcsFollow, (follower_id, target_id))
            if existing is None:
                session.add(IcsFollow(
                    follower_id=follower_id,
                    target_id=target_id,
                    created_at=now,
                ))
        return True

    def unfollow(self, follower_id: str, target_id: str) -> bool:
        if not follower_id or not target_id:
            return False
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            existing = session.get(IcsFollow, (follower_id, target_id))
            if existing is None:
                return False
            session.delete(existing)
            return True

    def is_following(self, follower_id: str, target_id: str) -> bool:
        if not follower_id or not target_id:
            return False
        assert self._session_factory is not None
        with self._session_factory() as session:
            return session.get(IcsFollow, (follower_id, target_id)) is not None

    def follow_counts(self, user_id: str) -> tuple[int, int]:
        """Return ``(followers_count, following_count)`` for *user_id*."""
        if not user_id:
            return 0, 0
        assert self._session_factory is not None
        with self._session_factory() as session:
            followers = int(
                session.execute(
                    select(func.count()).select_from(IcsFollow).where(IcsFollow.target_id == user_id)
                ).scalar_one()
            )
            following = int(
                session.execute(
                    select(func.count()).select_from(IcsFollow).where(IcsFollow.follower_id == user_id)
                ).scalar_one()
            )
            return followers, following

    def list_following(self, user_id: str) -> list[dict[str, Any]]:
        if not user_id:
            return []
        assert self._session_factory is not None
        with self._session_factory() as session:
            rows = session.execute(
                select(IcsUser, PlayPerfRating.rating)
                .join(IcsFollow, IcsFollow.target_id == IcsUser.id)
                .outerjoin(
                    PlayPerfRating,
                    (PlayPerfRating.user_id == IcsUser.id) & (PlayPerfRating.perf == "blitz"),
                )
                .where(IcsFollow.follower_id == user_id)
                .order_by(IcsUser.username_lower.asc())
            ).all()
            return [
                {
                    "id": str(user_row.id),
                    "username": str(user_row.username),
                    "displayName": str(user_row.display_name),
                    "title": str(user_row.title) if user_row.title else None,
                    "country": str(user_row.country) if user_row.country else None,
                    "blitzRating": int(round(float(blitz_rating))) if blitz_rating is not None else 1500,
                }
                for user_row, blitz_rating in rows
            ]

    # ---- Per-speed & puzzle Glicko-2 ratings, history, leaderboards, game archive ----

    def get_perf_rating_value(self, user_id: str, perf: str) -> int:
        canon = _ACCOUNT_PERF_CANONICAL.get(str(perf or "").strip().lower())
        if not user_id or canon is None:
            return 1500
        assert self._session_factory is not None
        with self._session_factory() as session:
            row = session.get(PlayPerfRating, (user_id, canon))
            return int(round(float(row.rating))) if row is not None else 1500

    def get_perf_ratings(self, user_id: str) -> dict[str, dict[str, Any]]:
        perfs: dict[str, dict[str, Any]] = {p: _default_perf_entry() for p in ACCOUNT_PERFS}
        if not user_id:
            return perfs
        assert self._session_factory is not None
        with self._session_factory() as session:
            rows = session.execute(
                select(PlayPerfRating).where(PlayPerfRating.user_id == user_id)
            ).scalars().all()
            for row in rows:
                if row.perf in perfs:
                    games = int(row.games)
                    perfs[row.perf] = {
                        "rating": int(round(float(row.rating))),
                        "rd": int(round(float(row.rd))),
                        "vol": round(float(row.vol), 4),
                        "games": games,
                        "wins": int(row.wins),
                        "losses": int(row.losses),
                        "draws": int(row.draws),
                        "provisional": games < 5,
                        "updatedAt": int(row.updated_at),
                    }
        return perfs

    def get_puzzle_rating(self, user_id: str) -> dict[str, Any]:
        """Return the caller's Glicko-2 puzzle rating summary."""
        return self.get_perf_ratings(user_id)["puzzle"]

    def update_puzzle_rating(
        self,
        user_id: str,
        *,
        puzzle_rating: float,
        puzzle_rd: float = 75.0,
        solved: bool,
        puzzle_id: str,
        recorded_at: int | None = None,
    ) -> dict[str, Any]:
        """Apply a Glicko-2 update to ``play_perf_ratings["puzzle"]`` and record history."""
        now = _now_ms() if recorded_at is None else int(recorded_at)
        clamped_puzzle_r = max(100.0, float(puzzle_rating))
        clamped_puzzle_rd = max(30.0, min(350.0, float(puzzle_rd)))
        score = 1.0 if solved else 0.0

        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            row = session.get(PlayPerfRating, (user_id, "puzzle"))
            before_state = {
                "r": float(row.rating) if row is not None else 1500.0,
                "rd": float(row.rd) if row is not None else 350.0,
                "vol": float(row.vol) if row is not None else 0.06,
            }
            puzzle_state = {
                "r": clamped_puzzle_r,
                "rd": clamped_puzzle_rd,
                "vol": 0.06,
            }
            after_state, _ = rating.calculate_glicko2_pair(before_state, puzzle_state, score)

            win_inc = 1 if solved else 0
            loss_inc = 0 if solved else 1
            if row is None:
                new_games = 1
                session.add(PlayPerfRating(
                    user_id=user_id,
                    perf="puzzle",
                    rating=after_state["r"],
                    rd=after_state["rd"],
                    vol=after_state["vol"],
                    games=1,
                    wins=win_inc,
                    losses=loss_inc,
                    draws=0,
                    updated_at=now,
                ))
            else:
                row.rating = after_state["r"]
                row.rd = after_state["rd"]
                row.vol = after_state["vol"]
                row.games = int(row.games) + 1
                row.wins = int(row.wins) + win_inc
                row.losses = int(row.losses) + loss_inc
                row.updated_at = now
                new_games = int(row.games)

            session.add(PlayRatingHistory(
                user_id=user_id,
                perf="puzzle",
                rating=after_state["r"],
                rd=after_state["rd"],
                match_id=str(puzzle_id)[:64] if puzzle_id else None,
                recorded_at=now,
            ))

        before_int = int(round(before_state["r"]))
        after_int = int(round(after_state["r"]))
        return {
            "before": before_int,
            "after": after_int,
            "delta": after_int - before_int,
            "rd": int(round(after_state["rd"])),
            "games": new_games,
        }

    def get_primary_rating_summary(self, user_id: str) -> dict[str, Any]:
        """Return ``{"rating", "rd", "perf", "perfs"}`` for ``GET /api/play/me/rating``."""
        perfs = self.get_perf_ratings(user_id)
        # Prefer blitz if played, else highest-played perf, else blitz default.
        chosen_perf = "blitz"
        if perfs["blitz"]["games"] == 0:
            best = max(rating.PERFS, key=lambda p: (perfs[p]["games"], 1 if p == "blitz" else 0))
            if perfs[best]["games"] > 0:
                chosen_perf = best
        primary = perfs[chosen_perf]
        return {
            "rating": primary["rating"],
            "rd": primary["rd"],
            "perf": chosen_perf,
            "perfs": perfs,
        }

    def record_rated_match(
        self,
        *,
        white_id: str,
        black_id: str,
        score_white: float,
        perf: str,
        match_id: str,
        recorded_at: int | None = None,
    ) -> dict[str, dict[str, Any]]:
        """Atomically update ``play_perf_ratings`` and append 2 rows to ``play_rating_history``."""
        if perf not in rating.VALID_PERFS:
            perf = "blitz"
        now = _now_ms() if recorded_at is None else int(recorded_at)
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            w_row = session.get(PlayPerfRating, (white_id, perf))
            b_row = session.get(PlayPerfRating, (black_id, perf))

            w_before_state = {
                "r": float(w_row.rating) if w_row is not None else 1500.0,
                "rd": float(w_row.rd) if w_row is not None else 350.0,
                "vol": float(w_row.vol) if w_row is not None else 0.06,
            }
            b_before_state = {
                "r": float(b_row.rating) if b_row is not None else 1500.0,
                "rd": float(b_row.rd) if b_row is not None else 350.0,
                "vol": float(b_row.vol) if b_row is not None else 0.06,
            }
            w_after_state, b_after_state = rating.calculate_glicko2_pair(
                w_before_state, b_before_state, score_white
            )

            w_win = 1 if score_white == 1.0 else 0
            w_loss = 1 if score_white == 0.0 else 0
            w_draw = 1 if score_white == 0.5 else 0
            b_win = 1 if score_white == 0.0 else 0
            b_loss = 1 if score_white == 1.0 else 0
            b_draw = 1 if score_white == 0.5 else 0

            if w_row is None:
                session.add(PlayPerfRating(
                    user_id=white_id,
                    perf=perf,
                    rating=w_after_state["r"],
                    rd=w_after_state["rd"],
                    vol=w_after_state["vol"],
                    games=1,
                    wins=w_win,
                    losses=w_loss,
                    draws=w_draw,
                    updated_at=now,
                ))
            else:
                w_row.rating = w_after_state["r"]
                w_row.rd = w_after_state["rd"]
                w_row.vol = w_after_state["vol"]
                w_row.games = int(w_row.games) + 1
                w_row.wins = int(w_row.wins) + w_win
                w_row.losses = int(w_row.losses) + w_loss
                w_row.draws = int(w_row.draws) + w_draw
                w_row.updated_at = now

            if b_row is None:
                session.add(PlayPerfRating(
                    user_id=black_id,
                    perf=perf,
                    rating=b_after_state["r"],
                    rd=b_after_state["rd"],
                    vol=b_after_state["vol"],
                    games=1,
                    wins=b_win,
                    losses=b_loss,
                    draws=b_draw,
                    updated_at=now,
                ))
            else:
                b_row.rating = b_after_state["r"]
                b_row.rd = b_after_state["rd"]
                b_row.vol = b_after_state["vol"]
                b_row.games = int(b_row.games) + 1
                b_row.wins = int(b_row.wins) + b_win
                b_row.losses = int(b_row.losses) + b_loss
                b_row.draws = int(b_row.draws) + b_draw
                b_row.updated_at = now

            session.add(PlayRatingHistory(
                user_id=white_id,
                perf=perf,
                rating=w_after_state["r"],
                rd=w_after_state["rd"],
                match_id=match_id,
                recorded_at=now,
            ))
            session.add(PlayRatingHistory(
                user_id=black_id,
                perf=perf,
                rating=b_after_state["r"],
                rd=b_after_state["rd"],
                match_id=match_id,
                recorded_at=now,
            ))

        w_before_int = int(round(w_before_state["r"]))
        w_after_int = int(round(w_after_state["r"]))
        b_before_int = int(round(b_before_state["r"]))
        b_after_int = int(round(b_after_state["r"]))
        return {
            "white": {
                "perf": perf,
                "before": w_before_int,
                "after": w_after_int,
                "delta": w_after_int - w_before_int,
            },
            "black": {
                "perf": perf,
                "before": b_before_int,
                "after": b_after_int,
                "delta": b_after_int - b_before_int,
            },
        }

    def get_rating_history(self, user_id: str) -> dict[str, list[dict[str, Any]]]:
        history: dict[str, list[dict[str, Any]]] = {p: [] for p in ACCOUNT_PERFS}
        if not user_id:
            return history
        assert self._session_factory is not None
        with self._session_factory() as session:
            rows = session.execute(
                select(PlayRatingHistory)
                .where(PlayRatingHistory.user_id == user_id)
                .order_by(PlayRatingHistory.recorded_at.asc(), PlayRatingHistory.id.asc())
            ).scalars().all()
            for row in rows:
                if row.perf in history:
                    history[row.perf].append({
                        "ts": int(row.recorded_at),
                        "rating": int(round(float(row.rating))),
                        "rd": int(round(float(row.rd))),
                        "matchId": str(row.match_id) if row.match_id else None,
                    })
        return history

    def get_leaderboard(self, perf: str, limit: int = 50) -> list[dict[str, Any]]:
        canon = _ACCOUNT_PERF_CANONICAL.get(str(perf or "").strip().lower())
        if canon is None:
            raise ValueError(f"invalid perf: {perf}")
        perf = canon
        cap = max(1, min(int(limit), 100))
        assert self._session_factory is not None
        with self._session_factory() as session:
            rows = session.execute(
                select(PlayPerfRating, IcsUser)
                .join(IcsUser, IcsUser.id == PlayPerfRating.user_id)
                .where((PlayPerfRating.perf == perf) & (PlayPerfRating.games > 0))
                .order_by(
                    PlayPerfRating.rating.desc(),
                    PlayPerfRating.games.desc(),
                    IcsUser.username_lower.asc(),
                )
                .limit(cap)
            ).all()
            out: list[dict[str, Any]] = []
            for rank, (pr, usr) in enumerate(rows, start=1):
                games = int(pr.games)
                out.append({
                    "rank": rank,
                    "userId": str(usr.id),
                    "username": str(usr.username),
                    "displayName": str(usr.display_name),
                    "title": str(usr.title) if usr.title else None,
                    "rating": int(round(float(pr.rating))),
                    "rd": int(round(float(pr.rd))),
                    "games": games,
                    "provisional": games < 5,
                })
            return out

    def record_user_games(self, entries: list[dict[str, Any]]) -> None:
        """Upsert finished game index rows into ``play_user_games``."""
        if not entries or self._session_factory is None:
            return
        with self._session_factory.begin() as session:
            for e in entries:
                session.merge(PlayUserGame(
                    match_id=str(e["matchId"]),
                    user_id=str(e["userId"]),
                    opponent_id=str(e["opponentId"]),
                    opponent_name=str(e["opponentName"])[:128],
                    perf=str(e["perf"])[:24],
                    variant=str(e["variant"])[:24],
                    rated=bool(e["rated"]),
                    color=str(e["color"])[:8],
                    result=str(e["result"])[:16],
                    outcome=str(e["outcome"])[:16],
                    moves_count=int(e.get("movesCount", 0)),
                    eco=str(e.get("eco") or "")[:16],
                    opening=str(e.get("opening") or "")[:256],
                    white_rating=int(e["whiteRating"]) if e.get("whiteRating") is not None else None,
                    black_rating=int(e["blackRating"]) if e.get("blackRating") is not None else None,
                    created_at=int(e["createdAt"]),
                    finished_at=int(e["finishedAt"]),
                ))

    def get_user_games(
        self,
        user_id: str,
        *,
        perf: str | None = None,
        rated: bool | None = None,
        outcome: str | None = None,
        variant: str | None = None,
        limit: int = 20,
        offset: int = 0,
    ) -> tuple[list[dict[str, Any]], int]:
        if not user_id:
            return [], 0
        cap = max(1, min(int(limit), 100))
        skip = max(0, int(offset))
        conditions = [PlayUserGame.user_id == user_id]
        if perf is not None and perf != "":
            conditions.append(PlayUserGame.perf == perf)
        if rated is not None:
            conditions.append(PlayUserGame.rated == bool(rated))
        if outcome is not None and outcome != "":
            conditions.append(PlayUserGame.outcome == outcome)
        if variant is not None and variant != "":
            conditions.append(PlayUserGame.variant == variant)

        assert self._session_factory is not None
        with self._session_factory() as session:
            total = int(
                session.execute(
                    select(func.count()).select_from(PlayUserGame).where(*conditions)
                ).scalar_one()
            )
            rows = session.execute(
                select(PlayUserGame)
                .where(*conditions)
                .order_by(PlayUserGame.finished_at.desc(), PlayUserGame.match_id.desc())
                .offset(skip)
                .limit(cap)
            ).scalars().all()
            games = [
                {
                    "matchId": str(row.match_id),
                    "opponentId": str(row.opponent_id),
                    "opponentName": str(row.opponent_name),
                    "perf": str(row.perf),
                    "variant": str(row.variant),
                    "rated": bool(row.rated),
                    "color": str(row.color),
                    "result": str(row.result),
                    "outcome": str(row.outcome),
                    "movesCount": int(row.moves_count),
                    "eco": str(row.eco or ""),
                    "opening": str(row.opening or ""),
                    "whiteRating": int(row.white_rating) if row.white_rating is not None else None,
                    "blackRating": int(row.black_rating) if row.black_rating is not None else None,
                    "createdAt": int(row.created_at),
                    "finishedAt": int(row.finished_at),
                }
                for row in rows
            ]
            return games, total

    def get_user_game_counts(self, user_id: str) -> dict[str, int]:
        if not user_id or self._session_factory is None:
            return {"all": 0, "rated": 0, "win": 0, "loss": 0, "draw": 0}
        with self._session_factory() as session:
            rows = session.execute(
                select(PlayUserGame.rated, PlayUserGame.outcome).where(PlayUserGame.user_id == user_id)
            ).all()
            counts = {"all": 0, "rated": 0, "win": 0, "loss": 0, "draw": 0}
            for is_rated, outcome in rows:
                counts["all"] += 1
                if is_rated:
                    counts["rated"] += 1
                if outcome in ("win", "loss", "draw"):
                    counts[outcome] += 1
            return counts

    def upgrade_guest_games(self, guest_id: str, new_user_id: str) -> int:
        """Migrate caller's finished casual game index entries from *guest_id* to *new_user_id*."""
        if not guest_id or not new_user_id or guest_id == new_user_id:
            return 0
        migrated = 0
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            rows = session.execute(
                select(PlayUserGame).where(
                    (PlayUserGame.user_id == guest_id) & (PlayUserGame.rated == False)  # noqa: E712
                )
            ).scalars().all()
            for row in rows:
                already = session.get(PlayUserGame, (row.match_id, new_user_id))
                if already is None:
                    session.add(PlayUserGame(
                        match_id=row.match_id,
                        user_id=new_user_id,
                        opponent_id=row.opponent_id,
                        opponent_name=row.opponent_name,
                        perf=row.perf,
                        variant=row.variant,
                        rated=False,
                        color=row.color,
                        result=row.result,
                        outcome=row.outcome,
                        moves_count=row.moves_count,
                        eco=row.eco,
                        opening=row.opening,
                        white_rating=row.white_rating,
                        black_rating=row.black_rating,
                        created_at=row.created_at,
                        finished_at=row.finished_at,
                    ))
                    migrated += 1
                session.delete(row)
        return migrated


# Module singleton — rebound to play_service.store in runtime_adapter.py.
account_service = AccountService()


# ---------------------------------------------------------------------------
# FastAPI routes (/api/auth/*)
# ---------------------------------------------------------------------------


class RegisterPayload(BaseModel):
    username: str
    password: str
    email: str | None = None
    upgradeGuest: bool = False


class LoginPayload(BaseModel):
    username: str
    password: str


class PatchMePayload(BaseModel):
    bio: str | None = None
    country: str | None = None
    displayName: str | None = None


class ChangePasswordPayload(BaseModel):
    currentPassword: str
    newPassword: str


def _adapter():
    import runtime_adapter as ra  # noqa: WPS433

    return ra._authenticate_bearer, ra._check_rate_limit, ra._client_ip, ra._audit_log


def _resolve_cookie_auth(request: Request) -> tuple[dict[str, Any], str, str] | None:
    """Resolve authenticated account from request.state (set by middleware) or cw_session cookie."""
    state_user = getattr(request.state, "user", None)
    if isinstance(state_user, dict) and state_user.get("authKind") == "account":
        acct = state_user.get("accountUser")
        csrf = state_user.get("csrfToken")
        shash = state_user.get("sessionHash")
        if isinstance(acct, dict) and isinstance(csrf, str) and isinstance(shash, str):
            return acct, csrf, shash
    raw = request.cookies.get(SESSION_COOKIE_NAME)
    if not raw:
        return None
    return account_service.get_session(raw)


@router.post("/register", status_code=201)
async def register(body: RegisterPayload, request: Request, response: Response) -> dict[str, Any]:
    _, check_rate_limit, client_ip, audit_log = _adapter()
    ip = client_ip(request)
    if not await check_rate_limit(ip, _AUTH_REGISTER_RATE_KEY):
        raise HTTPException(status_code=429, detail="rate limit exceeded")
    if not is_allowed_origin(request):
        raise HTTPException(status_code=403, detail={"code": "csrf_failed", "message": "Invalid Origin"})

    ua = request.headers.get("user-agent")
    try:
        user, raw_token, csrf_token = await asyncio.to_thread(
            account_service.register,
            body.username,
            body.password,
            email=body.email,
            user_agent=ua,
            ip=ip,
        )
    except AccountError as exc:
        raise HTTPException(
            status_code=exc.status_code,
            detail={"code": exc.code, "message": exc.message},
        ) from exc

    upgraded_guest: str | None = None
    if body.upgradeGuest:
        import play_routes  # noqa: WPS433

        guest_hdr = request.headers.get("x-play-guest-token")
        guest_id = play_routes.verify_guest_token(guest_hdr.strip()) if guest_hdr else None
        if guest_id:
            await asyncio.to_thread(account_service.upgrade_guest_games, guest_id, user["id"])
            upgraded_guest = guest_id

    set_session_cookies(response, request, raw_token, csrf_token)
    audit_log("auth.register", user_id=user["id"], username=user["username"], ip=ip)
    result: dict[str, Any] = {"user": user, "csrfToken": csrf_token}
    if upgraded_guest:
        result["upgradedFromGuest"] = upgraded_guest
    return result


@router.post("/login")
async def login(body: LoginPayload, request: Request, response: Response) -> dict[str, Any]:
    _, check_rate_limit, client_ip, audit_log = _adapter()
    ip = client_ip(request)
    user_key = f"{ip}:{(body.username or '').strip().lower()[:32]}"
    if not await check_rate_limit(ip, _AUTH_LOGIN_RATE_KEY) or not await check_rate_limit(user_key, _AUTH_LOGIN_USER_RATE_KEY):
        raise HTTPException(status_code=429, detail="rate limit exceeded")
    if not is_allowed_origin(request):
        raise HTTPException(status_code=403, detail={"code": "csrf_failed", "message": "Invalid Origin"})

    ua = request.headers.get("user-agent")
    try:
        user, raw_token, csrf_token = await asyncio.to_thread(
            account_service.login,
            body.username,
            body.password,
            user_agent=ua,
            ip=ip,
        )
    except AccountError as exc:
        audit_log("auth.login_failed", username=(body.username or "").strip()[:32], ip=ip)
        raise HTTPException(
            status_code=exc.status_code,
            detail={"code": exc.code, "message": exc.message},
        ) from exc

    set_session_cookies(response, request, raw_token, csrf_token)
    audit_log("auth.login", user_id=user["id"], username=user["username"], ip=ip)
    return {"user": user, "csrfToken": csrf_token}


@router.post("/logout")
async def logout(request: Request, response: Response) -> dict[str, Any]:
    _, _, client_ip, audit_log = _adapter()
    raw_token = request.cookies.get(SESSION_COOKIE_NAME)
    if raw_token:
        await asyncio.to_thread(account_service.revoke_session, raw_token)
    clear_session_cookies(response, request)
    audit_log("auth.logout", ip=client_ip(request))
    return {"ok": True}


@router.get("/me")
async def get_me(
    request: Request,
    authorization: str | None = Header(default=None),
):
    """Return current auth state.

    - When an explicit ``Authorization`` header is presented, validates the OIDC/dev
      Bearer token (returning 401 on invalid tokens for OIDC compatibility, and 200
      with both Phase 2 and legacy OIDC fields when valid).
    - Otherwise resolves the ``cw_session`` cookie and always returns 200 with
      ``{"authenticated": bool, "user": AccountUser | null, "csrfToken": str | null}``.
    """
    authenticate, _, _, _ = _adapter()
    if authorization:
        payload = await authenticate(authorization)
        if not payload:
            return JSONResponse({"error": "unauthorized"}, status_code=401)
        sub = str(payload.get("sub") or payload.get("id") or "")
        name = str(payload.get("name") or payload.get("preferred_username") or sub)
        username = str(payload.get("preferred_username") or payload.get("username") or name)
        return {
            "authenticated": True,
            "user": {
                "id": sub,
                "username": username,
                "displayName": name,
                "bio": "",
                "country": None,
                "title": payload.get("title"),
                "createdAt": 0,
                "lastSeenAt": 0,
            },
            "csrfToken": None,
            "id": sub,
            "name": name,
            "email": payload.get("email", ""),
            "profile": payload,
        }

    resolved = await asyncio.to_thread(_resolve_cookie_auth, request)
    if resolved is None:
        return {"authenticated": False, "user": None, "csrfToken": None}
    user, csrf_token, _ = resolved
    return {"authenticated": True, "user": user, "csrfToken": csrf_token}


@router.patch("/me")
async def patch_me(
    body: PatchMePayload,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    authenticate, check_rate_limit, client_ip, _ = _adapter()
    ip = client_ip(request)
    if not await check_rate_limit(ip, _AUTH_ME_PATCH_RATE_KEY):
        raise HTTPException(status_code=429, detail="rate limit exceeded")

    user_id: str | None = None
    if authorization:
        payload = await authenticate(authorization)
        if payload:
            user_id = str(payload.get("sub") or payload.get("id") or "")
    else:
        resolved = await asyncio.to_thread(_resolve_cookie_auth, request)
        if resolved is not None:
            user_id = resolved[0]["id"]

    if not user_id:
        raise HTTPException(status_code=401, detail={"code": "auth_required", "message": "Sign in required"})

    fields_set = body.model_fields_set
    cleaned_bio: str | None = None
    if "bio" in fields_set:
        try:
            cleaned_bio = validate_bio(body.bio if body.bio is not None else "")
        except AccountError as exc:
            raise HTTPException(status_code=exc.status_code, detail={"code": exc.code, "message": exc.message}) from exc
        if cleaned_bio:
            moderation = await jev_client.moderate_chat(cleaned_bio)
            if not moderation.get("allowed", True):
                raise HTTPException(
                    status_code=400,
                    detail={
                        "code": "bio_moderated",
                        "category": moderation.get("choice", "harassment_hate"),
                        "message": moderation.get("reason") or "Bio blocked by moderation",
                    },
                )

    try:
        updated = await asyncio.to_thread(
            account_service.update_profile,
            user_id,
            bio=cleaned_bio,
            country=body.country,
            display_name=body.displayName,
            set_bio="bio" in fields_set,
            set_country="country" in fields_set,
            set_display_name="displayName" in fields_set,
        )
    except AccountError as exc:
        raise HTTPException(status_code=exc.status_code, detail={"code": exc.code, "message": exc.message}) from exc

    return {"user": updated}


@router.post("/change-password")
async def change_password(
    body: ChangePasswordPayload,
    request: Request,
) -> dict[str, Any]:
    _, check_rate_limit, client_ip, audit_log = _adapter()
    ip = client_ip(request)
    if not await check_rate_limit(ip, _AUTH_PASSWORD_RATE_KEY):
        raise HTTPException(status_code=429, detail="rate limit exceeded")

    resolved = await asyncio.to_thread(_resolve_cookie_auth, request)
    if resolved is None:
        raise HTTPException(status_code=401, detail={"code": "auth_required", "message": "Sign in required"})
    user, _, session_hash = resolved

    try:
        await asyncio.to_thread(
            account_service.change_password,
            user["id"],
            body.currentPassword,
            body.newPassword,
            keep_session_hash=session_hash,
        )
    except AccountError as exc:
        raise HTTPException(status_code=exc.status_code, detail={"code": exc.code, "message": exc.message}) from exc

    audit_log("auth.change_password", user_id=user["id"], ip=ip)
    return {"ok": True}
