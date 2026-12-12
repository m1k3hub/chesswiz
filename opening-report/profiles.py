"""profiles — Phase 2 Public Profiles, Rating History, Game Archive + Bulk PGN,
Leaderboards, Player Search, and Friends/Following API router.

Mounted directly by ``runtime_adapter.py`` via ``app.include_router(profiles.router)``
and wired during lifespan startup via:

    profiles.attach_profile_services(
        play_service=...,
        account_service=...,
        is_online_fn=...,
        active_match_fn=...,
    )

All endpoints are deterministic queries/mutations against ``account_service`` and
``play_service`` (no LLM/Jev calls). When ``account_service`` is not attached
(``None``), every endpoint fails closed with HTTP 503.
"""

from __future__ import annotations

import asyncio
import hmac
import logging
import re
import sys
from typing import Any, Callable

from fastapi import APIRouter, Header, HTTPException, Request, Response

import config

__all__ = [
    "PERF_ORDER",
    "PROVISIONAL_GAMES_THRESHOLD",
    "VALID_OUTCOMES",
    "VALID_PERFS",
    "VALID_VARIANTS",
    "attach_profile_services",
    "reset_profile_services",
    "router",
]

logger = logging.getLogger("chesswiz.profiles")

router = APIRouter(tags=["profiles"])

VALID_PERFS: tuple[str, ...] = (
    "bullet",
    "blitz",
    "rapid",
    "classical",
    "correspondence",
    "chess960",
    "threeCheck",
    "kingOfTheHill",
    "crazyhouse",
    "antichess",
    "losers",
    "puzzle",
)
PERF_ORDER: tuple[str, ...] = VALID_PERFS
_VALID_PERFS_SET = frozenset(VALID_PERFS)
_PERF_CANONICAL_MAP: dict[str, str] = {p.lower(): p for p in VALID_PERFS}
VALID_OUTCOMES = frozenset({"win", "loss", "draw"})
VALID_VARIANTS = frozenset({
    "standard",
    "chess960",
    "threeCheck",
    "kingOfTheHill",
    "crazyhouse",
    "antichess",
    "losers",
})
_VARIANT_CANONICAL_MAP: dict[str, str] = {v.lower(): v for v in VALID_VARIANTS}

PROVISIONAL_GAMES_THRESHOLD = 5
_DEFAULT_RATING = 1500
_DEFAULT_RD = 350

_SEARCH_MIN_QUERY_LEN = 2
_SEARCH_MAX_QUERY_LEN = 64
_SEARCH_MAX_LIMIT = 15
_MAX_USERNAME_LEN = 64
_LEADERBOARD_OVERVIEW_LIMIT = 10
_MAX_PAGE_LIMIT = 100

_SAFE_FILENAME_RE = re.compile(r"[^A-Za-z0-9_-]+")
_FILENAME_SPLIT_RE = re.compile(r"[\r\n\x00\"';/\\]")
_CONTROL_CHARS_RE = re.compile(r"[\x00-\x1f\x7f]")

_SESSION_LOOKUP_METHODS: tuple[str, ...] = (
    "get_session",
    "get_user_by_session",
    "get_session_user",
    "resolve_session",
    "authenticate_session",
    "verify_session",
    "validate_session",
)

# Attached service references (wired via attach_profile_services).
_play_service: Any = None
_account_service: Any = None
_is_online_fn: Callable[[str], bool] | None = None
_active_match_fn: Callable[[str], str | None] | None = None


def attach_profile_services(
    *,
    play_service: Any = None,
    account_service: Any = None,
    is_online_fn: Callable[[str], bool] | None = None,
    active_match_fn: Callable[[str], str | None] | None = None,
) -> None:
    """Attach runtime services used by the profiles/social router."""
    global _play_service, _account_service, _is_online_fn, _active_match_fn
    _play_service = play_service
    _account_service = account_service
    _is_online_fn = is_online_fn
    _active_match_fn = active_match_fn


def reset_profile_services() -> None:
    """Clear attached services (primarily for tests)."""
    attach_profile_services(
        play_service=None,
        account_service=None,
        is_online_fn=None,
        active_match_fn=None,
    )


# ---------------------------------------------------------------------------
# Internal helpers
# ---------------------------------------------------------------------------

def _require_account_service() -> Any:
    if _account_service is None:
        raise HTTPException(
            status_code=503,
            detail="Account service is not available",
        )
    return _account_service


def _is_online(user_id: str) -> bool:
    if not user_id or _is_online_fn is None:
        return False
    try:
        return bool(_is_online_fn(user_id))
    except Exception:
        logger.warning("is_online_fn raised for user %s", user_id, exc_info=True)
        return False


def _active_match_id(user_id: str) -> str | None:
    if not user_id or _active_match_fn is None:
        return None
    try:
        match_id = _active_match_fn(user_id)
        return str(match_id) if match_id else None
    except Exception:
        logger.warning("active_match_fn raised for user %s", user_id, exc_info=True)
        return None


def _clamp_limit(limit: int, *, minimum: int = 1, maximum: int = _MAX_PAGE_LIMIT) -> int:
    return max(minimum, min(int(limit), maximum))


def _clamp_offset(offset: int) -> int:
    return max(0, int(offset))


def _safe_filename_stem(raw: str, fallback: str = "player") -> str:
    """Sanitize a username into an ASCII-safe Content-Disposition filename stem."""
    head = _FILENAME_SPLIT_RE.split(raw or "", maxsplit=1)[0]
    cleaned = _SAFE_FILENAME_RE.sub("", head.strip())[:48]
    return cleaned or fallback


def _sanitize_pgn_text(raw_pgn: str) -> str:
    """Normalize line endings and strip NUL bytes from a PGN chunk."""
    cleaned = raw_pgn.replace("\r\n", "\n").replace("\r", "\n").replace("\x00", "")
    return cleaned.strip()


def _normalize_username_param(username: str) -> str:
    if not username or len(username) > _MAX_USERNAME_LEN or _CONTROL_CHARS_RE.search(username):
        raise HTTPException(status_code=404, detail="User not found")
    return username


def _lookup_user_or_404(account_service: Any, username: str) -> dict[str, Any]:
    clean_username = _normalize_username_param(username)
    user = account_service.get_user_by_username(clean_username)
    if user is None:
        raise HTTPException(status_code=404, detail="User not found")
    return user


def _extract_user_id(obj: Any) -> str:
    if isinstance(obj, dict):
        val = obj.get("id") or obj.get("userId") or obj.get("user_id") or obj.get("sub") or ""
        return str(val)
    val = getattr(obj, "id", None) or getattr(obj, "user_id", None) or ""
    return str(val)


def _extract_username(obj: Any, fallback: str = "") -> str:
    if isinstance(obj, dict):
        val = obj.get("username") or obj.get("preferred_username") or obj.get("name") or fallback
        return str(val)
    val = getattr(obj, "username", None) or fallback
    return str(val)


def _int_field(d: dict[str, Any], *keys: str, default: int = 0) -> int:
    for key in keys:
        if key in d and d[key] is not None:
            try:
                return int(round(float(d[key])))
            except (TypeError, ValueError):
                continue
    return default


def _optional_int_field(d: dict[str, Any], *keys: str) -> int | None:
    for key in keys:
        if key in d and d[key] is not None:
            try:
                return int(round(float(d[key])))
            except (TypeError, ValueError):
                continue
    return None


def _normalize_perf_entry(raw: dict[str, Any] | None) -> dict[str, Any]:
    src = raw if isinstance(raw, dict) else {}
    rating = _int_field(src, "rating", "r", default=_DEFAULT_RATING)
    rd = _int_field(src, "rd", default=_DEFAULT_RD)
    games = max(0, _int_field(src, "games", default=0))
    wins = max(0, _int_field(src, "wins", "win", default=0))
    losses = max(0, _int_field(src, "losses", "loss", default=0))
    draws = max(0, _int_field(src, "draws", "draw", default=0))
    entry: dict[str, Any] = {
        "rating": rating,
        "rd": rd,
        "games": games,
        "wins": wins,
        "losses": losses,
        "draws": draws,
        "provisional": games < PROVISIONAL_GAMES_THRESHOLD,
    }
    if "updatedAt" in src or "updated_at" in src:
        updated_at = _optional_int_field(src, "updatedAt", "updated_at")
        if updated_at is not None:
            entry["updatedAt"] = updated_at
    return entry


def _normalize_perfs(raw_perfs: dict[str, Any] | None) -> dict[str, dict[str, Any]]:
    src = raw_perfs if isinstance(raw_perfs, dict) else {}
    return {perf: _normalize_perf_entry(src.get(perf)) for perf in VALID_PERFS}


def _blitz_rating_for_user(account_service: Any, row: dict[str, Any], user_id: str) -> int:
    direct = _optional_int_field(row, "blitzRating", "blitz_rating")
    if direct is not None:
        return direct
    if user_id and hasattr(account_service, "get_perf_ratings"):
        try:
            perfs = account_service.get_perf_ratings(user_id) or {}
            blitz = perfs.get("blitz")
            if isinstance(blitz, dict):
                return _int_field(blitz, "rating", "r", default=_DEFAULT_RATING)
        except Exception:
            logger.warning("get_perf_ratings failed for user %s", user_id, exc_info=True)
    return _DEFAULT_RATING


def _normalize_color(raw: Any) -> str:
    val = str(raw or "w").strip().lower()
    return "b" if val in ("b", "black") else "w"


def _normalize_game_row(row: dict[str, Any]) -> dict[str, Any]:
    opponent_id = row.get("opponentId") if "opponentId" in row else row.get("opponent_id")
    eco = row.get("eco")
    opening = row.get("opening")
    return {
        "matchId": str(row.get("matchId") or row.get("match_id") or ""),
        "opponentId": str(opponent_id) if opponent_id is not None else None,
        "opponentName": str(row.get("opponentName") or row.get("opponent_name") or ""),
        "perf": str(row.get("perf") or "blitz"),
        "variant": str(row.get("variant") or "standard"),
        "rated": bool(row.get("rated", False)),
        "color": _normalize_color(row.get("color")),
        "result": str(row.get("result") or "*"),
        "outcome": str(row.get("outcome") or "draw").lower(),
        "movesCount": max(0, _int_field(row, "movesCount", "moves_count", default=0)),
        "eco": str(eco) if eco else None,
        "opening": str(opening) if opening else None,
        "whiteRating": _optional_int_field(row, "whiteRating", "white_rating"),
        "blackRating": _optional_int_field(row, "blackRating", "black_rating"),
        "createdAt": _int_field(row, "createdAt", "created_at", default=0),
        "finishedAt": _optional_int_field(row, "finishedAt", "finished_at"),
    }


def _normalize_leaderboard_rows(rows: list[dict[str, Any]], limit: int) -> list[dict[str, Any]]:
    players: list[dict[str, Any]] = []
    for idx, row in enumerate(rows[:limit], start=1):
        uid = _extract_user_id(row)
        uname = str(row.get("username") or "")
        display_name = str(row.get("displayName") or row.get("display_name") or uname)
        games = max(0, _int_field(row, "games", default=0))
        players.append({
            "rank": idx,
            "userId": uid,
            "username": uname,
            "displayName": display_name,
            "rating": _int_field(row, "rating", "r", default=_DEFAULT_RATING),
            "rd": _int_field(row, "rd", default=_DEFAULT_RD),
            "games": games,
            "provisional": games < PROVISIONAL_GAMES_THRESHOLD,
            "online": _is_online(uid),
        })
    return players


def _parse_game_filters(
    *,
    perf: str | None = None,
    rated: str | None = None,
    outcome: str | None = None,
    variant: str | None = None,
) -> tuple[str | None, bool | None, str | None, str | None]:
    perf_val: str | None = None
    if perf is not None and perf.strip() != "":
        cand = _PERF_CANONICAL_MAP.get(perf.strip().lower())
        if cand is None:
            raise HTTPException(
                status_code=400,
                detail=f"Invalid perf filter: {perf}",
            )
        perf_val = cand

    rated_val: bool | None = None
    if rated is not None and rated.strip() != "":
        cand = rated.strip().lower()
        if cand in ("true", "1", "yes"):
            rated_val = True
        elif cand in ("false", "0", "no"):
            rated_val = False
        else:
            raise HTTPException(
                status_code=400,
                detail=f"Invalid rated filter: {rated}",
            )

    outcome_val: str | None = None
    if outcome is not None and outcome.strip() != "":
        cand = outcome.strip().lower()
        if cand not in VALID_OUTCOMES:
            raise HTTPException(
                status_code=400,
                detail=f"Invalid outcome filter: {outcome}",
            )
        outcome_val = cand

    variant_val: str | None = None
    if variant is not None and variant.strip() != "":
        cand = _VARIANT_CANONICAL_MAP.get(variant.strip().lower())
        if cand is None:
            raise HTTPException(
                status_code=400,
                detail=f"Invalid variant filter: {variant}",
            )
        variant_val = cand

    return perf_val, rated_val, outcome_val, variant_val


def _validate_perf_param(perf: str) -> str:
    cand = _PERF_CANONICAL_MAP.get((perf or "").strip().lower())
    if cand is None:
        raise HTTPException(
            status_code=400,
            detail=f"Invalid perf category: {perf}",
        )
    return cand


def _compute_counts(
    account_service: Any,
    user_id: str,
    perfs: dict[str, dict[str, Any]],
) -> dict[str, int]:
    counts_fn = getattr(account_service, "get_user_game_counts", None)
    if callable(counts_fn):
        raw = counts_fn(user_id)
        if isinstance(raw, dict) and int(raw.get("all", 0)) > 0:
            return {
                "all": int(raw.get("all", 0)),
                "rated": int(raw.get("rated", 0)),
                "win": int(raw.get("win", 0)),
                "loss": int(raw.get("loss", 0)),
                "draw": int(raw.get("draw", 0)),
            }

    _, total_all = account_service.get_user_games(user_id, limit=1, offset=0)
    if total_all > 0:
        _, total_rated = account_service.get_user_games(user_id, rated=True, limit=1, offset=0)
        _, total_win = account_service.get_user_games(user_id, outcome="win", limit=1, offset=0)
        _, total_loss = account_service.get_user_games(user_id, outcome="loss", limit=1, offset=0)
        _, total_draw = account_service.get_user_games(user_id, outcome="draw", limit=1, offset=0)
        return {
            "all": int(total_all),
            "rated": int(total_rated),
            "win": int(total_win),
            "loss": int(total_loss),
            "draw": int(total_draw),
        }

    # Fallback when perf ratings exist without indexed game rows (exclude puzzle perf).
    game_perfs = [p for k, p in perfs.items() if k != "puzzle"]
    perf_games = sum(int(p.get("games", 0)) for p in game_perfs)
    perf_wins = sum(int(p.get("wins", 0)) for p in game_perfs)
    perf_losses = sum(int(p.get("losses", 0)) for p in game_perfs)
    perf_draws = sum(int(p.get("draws", 0)) for p in game_perfs)
    return {
        "all": perf_games,
        "rated": perf_games,
        "win": perf_wins,
        "loss": perf_losses,
        "draw": perf_draws,
    }


# ---------------------------------------------------------------------------
# Authentication & CSRF helpers (OIDC Bearer -> cw_session cookie -> reject)
# ---------------------------------------------------------------------------

def _is_origin_allowed(request: Request, origin: str) -> bool:
    normalized = origin.strip().rstrip("/").lower()
    if not normalized:
        return False
    allowed = [
        o.strip().rstrip("/").lower()
        for o in config.cors_settings().get("allow_origins", [])
        if isinstance(o, str) and o.strip() and o.strip() != "*"
    ]
    if normalized in allowed:
        return True
    host = (
        request.headers.get("x-forwarded-host")
        or request.headers.get("host")
        or ""
    ).split(",")[0].strip().lower()
    proto = (
        request.headers.get("x-forwarded-proto")
        or request.url.scheme
        or "http"
    ).split(",")[0].strip().lower()
    if host:
        if normalized == f"{proto}://{host}":
            return True
        if normalized == f"https://{host}":
            return True
        if normalized == f"http://{host}" and proto != "https":
            return True
    return False


def _enforce_csrf(request: Request, *, expected_csrf_token: str | None = None) -> None:
    """Enforce double-submit X-CW-CSRF (+ server-bound CSRF token when known) + Origin check."""
    csrf_cookie = (request.cookies.get("cw_csrf") or "").strip()
    csrf_header = (request.headers.get("x-cw-csrf") or "").strip()
    if not csrf_cookie or not csrf_header or not hmac.compare_digest(csrf_cookie, csrf_header):
        raise HTTPException(status_code=403, detail="Missing or invalid CSRF token")
    if expected_csrf_token is not None:
        if not expected_csrf_token or not hmac.compare_digest(csrf_header, expected_csrf_token):
            raise HTTPException(status_code=403, detail="Missing or invalid CSRF token")
    origin = request.headers.get("origin")
    if origin is not None and not _is_origin_allowed(request, origin):
        raise HTTPException(status_code=403, detail="Origin not allowed")


def _lookup_session_in_account_service(
    account_service: Any,
    token: str,
) -> tuple[dict[str, str], str | None] | None:
    """Return ``(user_dict, expected_csrf_token)`` from ``account_service`` or ``None``."""
    if account_service is None or not token:
        return None
    for method_name in _SESSION_LOOKUP_METHODS:
        fn = getattr(account_service, method_name, None)
        if callable(fn):
            result = fn(token)
            if result is None:
                return None
            expected_csrf: str | None = None
            user_obj = result
            if isinstance(result, tuple) and result:
                user_obj = result[0]
                if len(result) >= 2 and isinstance(result[1], str):
                    expected_csrf = result[1]
            uid = _extract_user_id(user_obj)
            if uid:
                return (
                    {"id": uid, "username": _extract_username(user_obj, fallback=uid)},
                    expected_csrf,
                )
            return None
    return None


async def _resolve_account_viewer(
    request: Request,
    authorization: str | None,
    *,
    account_service: Any,
) -> tuple[dict[str, str] | None, bool, str | None]:
    """Resolve authenticated non-guest viewer as ``(user_dict, via_cookie, expected_csrf)``.

    Priority matches the Phase 2 auth contract:
      1. ``request.state.user`` (if already populated by middleware) or OIDC Bearer JWT.
      2. Valid ``cw_session`` cookie (via ``account_service`` or ``play_routes._play_user``).
      3. Guests / unauthenticated callers return ``(None, False, None)``.
    """
    session_token = (request.cookies.get("cw_session") or "").strip()

    state_user = getattr(request.state, "user", None)
    if isinstance(state_user, dict) and not state_user.get("isGuest"):
        uid = _extract_user_id(state_user)
        if uid:
            via_cookie = (
                state_user.get("authKind") == "account"
                or (not authorization and bool(session_token))
            )
            expected_csrf: str | None = None
            if via_cookie:
                state_csrf = state_user.get("csrfToken") or state_user.get("csrf_token")
                if isinstance(state_csrf, str) and state_csrf:
                    expected_csrf = state_csrf
                elif session_token:
                    sess = await asyncio.to_thread(
                        _lookup_session_in_account_service,
                        account_service,
                        session_token,
                    )
                    if sess is not None:
                        expected_csrf = sess[1]
            return (
                {"id": uid, "username": _extract_username(state_user, fallback=uid)},
                via_cookie,
                expected_csrf,
            )

    # Priority 1: OIDC / Bearer JWT via runtime_adapter (if loaded).
    if authorization:
        ra = sys.modules.get("runtime_adapter")
        auth_bearer = getattr(ra, "_authenticate_bearer", None) if ra is not None else None
        if callable(auth_bearer):
            try:
                payload = await auth_bearer(authorization)
            except Exception:
                payload = None
            if isinstance(payload, dict) and not payload.get("isGuest"):
                uid = _extract_user_id(payload)
                if uid:
                    return (
                        {"id": uid, "username": _extract_username(payload, fallback=uid)},
                        False,
                        None,
                    )

    # Priority 2: First-party cw_session cookie via account_service directly.
    if session_token:
        sess = await asyncio.to_thread(
            _lookup_session_in_account_service,
            account_service,
            session_token,
        )
        if sess is not None:
            return sess[0], True, sess[1]

    # Fallback: delegate to play_routes._play_user (handles both Bearer & cw_session once wired).
    try:
        import play_routes  # noqa: WPS433

        user, is_guest, _ = await play_routes._play_user(request, authorization)
        if not is_guest and isinstance(user, dict):
            uid = _extract_user_id(user)
            if uid:
                via_cookie = bool(session_token) and not authorization
                return (
                    {"id": uid, "username": _extract_username(user, fallback=uid)},
                    via_cookie,
                    None,
                )
    except HTTPException:
        return None, False, None
    except Exception:
        logger.debug("play_routes._play_user fallback failed", exc_info=True)

    return None, False, None


async def _require_authenticated_account(
    request: Request,
    authorization: str | None,
    *,
    account_service: Any,
    require_csrf: bool = False,
) -> dict[str, str]:
    viewer, via_cookie, expected_csrf = await _resolve_account_viewer(
        request,
        authorization,
        account_service=account_service,
    )
    if viewer is None:
        raise HTTPException(status_code=401, detail="Authentication required")
    if require_csrf and via_cookie:
        _enforce_csrf(request, expected_csrf_token=expected_csrf)
    return viewer


# ---------------------------------------------------------------------------
# Endpoints
# ---------------------------------------------------------------------------

@router.get("/api/users/search")
async def search_users(q: str = "", limit: int = _SEARCH_MAX_LIMIT) -> dict[str, Any]:
    """Prefix-search registered users (max 15 results; empty/short query returns [])."""
    account_service = _require_account_service()
    query = (q or "").strip()
    if len(query) < _SEARCH_MIN_QUERY_LEN or len(query) > _SEARCH_MAX_QUERY_LEN:
        return {"users": []}
    if _CONTROL_CHARS_RE.search(query):
        return {"users": []}

    safe_limit = _clamp_limit(limit, minimum=1, maximum=_SEARCH_MAX_LIMIT)

    def _run() -> list[dict[str, Any]]:
        matches = account_service.search_users(query, limit=safe_limit) or []
        out: list[dict[str, Any]] = []
        for row in matches[:safe_limit]:
            uid = _extract_user_id(row)
            uname = str(row.get("username") or "")
            display_name = str(row.get("displayName") or row.get("display_name") or uname)
            out.append({
                "id": uid,
                "username": uname,
                "displayName": display_name,
                "online": _is_online(uid),
                "blitzRating": _blitz_rating_for_user(account_service, row, uid),
            })
        return out

    users = await asyncio.to_thread(_run)
    return {"users": users}


@router.get("/api/users/{username}")
async def get_user_profile(
    username: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    """Return full public UserProfile (including viewer-relative isFollowing when signed in)."""
    account_service = _require_account_service()
    viewer, _, _ = await _resolve_account_viewer(
        request,
        authorization,
        account_service=account_service,
    )

    def _load() -> dict[str, Any]:
        user = _lookup_user_or_404(account_service, username)
        uid = _extract_user_id(user)
        uname = str(user.get("username") or username)
        display_name = str(user.get("displayName") or user.get("display_name") or uname)
        created_at = _int_field(user, "createdAt", "created_at", default=0)
        last_seen_at = _int_field(user, "lastSeenAt", "last_seen_at", default=created_at)

        raw_perfs = account_service.get_perf_ratings(uid)
        perfs = _normalize_perfs(raw_perfs)
        counts = _compute_counts(account_service, uid, perfs)
        followers_count, following_count = account_service.follow_counts(uid)

        is_following = False
        if viewer is not None and viewer["id"] != uid:
            is_following = bool(account_service.is_following(viewer["id"], uid))

        return {
            "id": uid,
            "username": uname,
            "displayName": display_name,
            "bio": str(user.get("bio") or ""),
            "country": user.get("country") or None,
            "title": user.get("title") or None,
            "createdAt": created_at,
            "lastSeenAt": last_seen_at,
            "online": _is_online(uid),
            "currentMatchId": _active_match_id(uid),
            "perfs": perfs,
            "counts": counts,
            "followersCount": int(followers_count),
            "followingCount": int(following_count),
            "isFollowing": is_following,
        }

    return await asyncio.to_thread(_load)


@router.get("/api/users/{username}/rating-history")
async def get_user_rating_history(username: str) -> dict[str, Any]:
    """Return chronological per-perf rating history points for a user."""
    account_service = _require_account_service()

    def _load() -> dict[str, Any]:
        user = _lookup_user_or_404(account_service, username)
        uid = _extract_user_id(user)
        uname = str(user.get("username") or username)
        raw_history = account_service.get_rating_history(uid) or {}

        perfs: dict[str, list[dict[str, Any]]] = {}
        for perf in VALID_PERFS:
            raw_points = raw_history.get(perf) or []
            points = [
                {
                    "ts": _int_field(pt, "ts", "recordedAt", "recorded_at", default=0),
                    "rating": _int_field(pt, "rating", default=_DEFAULT_RATING),
                    "matchId": (
                        str(pt["matchId"])
                        if pt.get("matchId")
                        else (str(pt["match_id"]) if pt.get("match_id") else None)
                    ),
                }
                for pt in raw_points
                if isinstance(pt, dict)
            ]
            points.sort(key=lambda p: p["ts"])
            perfs[perf] = points

        return {"username": uname, "perfs": perfs}

    return await asyncio.to_thread(_load)


@router.get("/api/users/{username}/games/pgn")
async def download_user_games_pgn(
    username: str,
    limit: int = 50,
    perf: str | None = None,
    rated: str | None = None,
    outcome: str | None = None,
    variant: str | None = None,
) -> Response:
    """Download a user's recent games as a multi-game PGN file."""
    account_service = _require_account_service()
    perf_val, rated_val, outcome_val, variant_val = _parse_game_filters(
        perf=perf,
        rated=rated,
        outcome=outcome,
        variant=variant,
    )
    safe_limit = _clamp_limit(limit, minimum=1, maximum=_MAX_PAGE_LIMIT)
    play_svc = _play_service

    def _build() -> tuple[str, str]:
        user = _lookup_user_or_404(account_service, username)
        uid = _extract_user_id(user)
        uname = str(user.get("username") or username)
        games, _ = account_service.get_user_games(
            uid,
            perf=perf_val,
            rated=rated_val,
            outcome=outcome_val,
            variant=variant_val,
            limit=safe_limit,
            offset=0,
        )
        chunks: list[str] = []
        if play_svc is not None and hasattr(play_svc, "match_to_pgn"):
            for row in games[:safe_limit]:
                match_id = row.get("matchId") or row.get("match_id")
                if not match_id:
                    continue
                try:
                    raw_pgn = play_svc.match_to_pgn(str(match_id))
                except Exception:
                    logger.warning("Skipping PGN export for match %s", match_id, exc_info=True)
                    continue
                if isinstance(raw_pgn, str) and raw_pgn.strip():
                    cleaned = _sanitize_pgn_text(raw_pgn)
                    if cleaned:
                        chunks.append(cleaned)
        body = ("\n\n".join(chunks) + "\n") if chunks else ""
        return _safe_filename_stem(uname), body

    safe_name, pgn_body = await asyncio.to_thread(_build)
    return Response(
        content=pgn_body,
        media_type="text/plain; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="{safe_name}-games.pgn"'},
    )


@router.get("/api/users/{username}/games")
async def get_user_games(
    username: str,
    perf: str | None = None,
    rated: str | None = None,
    outcome: str | None = None,
    variant: str | None = None,
    limit: int = 20,
    offset: int = 0,
) -> dict[str, Any]:
    """Return a user's filterable, paginated game archive."""
    account_service = _require_account_service()
    perf_val, rated_val, outcome_val, variant_val = _parse_game_filters(
        perf=perf,
        rated=rated,
        outcome=outcome,
        variant=variant,
    )
    safe_limit = _clamp_limit(limit, minimum=1, maximum=_MAX_PAGE_LIMIT)
    safe_offset = _clamp_offset(offset)

    def _load() -> dict[str, Any]:
        user = _lookup_user_or_404(account_service, username)
        uid = _extract_user_id(user)
        rows, total = account_service.get_user_games(
            uid,
            perf=perf_val,
            rated=rated_val,
            outcome=outcome_val,
            variant=variant_val,
            limit=safe_limit,
            offset=safe_offset,
        )
        normalized = [_normalize_game_row(r) for r in (rows or [])[:safe_limit]]
        return {"games": normalized, "total": int(total)}

    return await asyncio.to_thread(_load)


@router.post("/api/users/{username}/follow")
async def follow_user(
    username: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    """Follow a registered user (requires authenticated non-guest account)."""
    account_service = _require_account_service()
    viewer = await _require_authenticated_account(
        request,
        authorization,
        account_service=account_service,
        require_csrf=True,
    )

    def _mutate() -> dict[str, Any]:
        target = _lookup_user_or_404(account_service, username)
        target_id = _extract_user_id(target)
        if viewer["id"] == target_id:
            raise HTTPException(status_code=400, detail="Cannot follow yourself")
        try:
            account_service.follow(viewer["id"], target_id)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        followers_count, _ = account_service.follow_counts(target_id)
        return {"following": True, "followersCount": int(followers_count)}

    return await asyncio.to_thread(_mutate)


@router.delete("/api/users/{username}/follow")
async def unfollow_user(
    username: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    """Unfollow a registered user (requires authenticated non-guest account)."""
    account_service = _require_account_service()
    viewer = await _require_authenticated_account(
        request,
        authorization,
        account_service=account_service,
        require_csrf=True,
    )

    def _mutate() -> dict[str, Any]:
        target = _lookup_user_or_404(account_service, username)
        target_id = _extract_user_id(target)
        if viewer["id"] == target_id:
            raise HTTPException(status_code=400, detail="Cannot unfollow yourself")
        try:
            account_service.unfollow(viewer["id"], target_id)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        followers_count, _ = account_service.follow_counts(target_id)
        return {"following": False, "followersCount": int(followers_count)}

    return await asyncio.to_thread(_mutate)


@router.get("/api/social/following")
async def list_following(
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    """Return the authenticated user's followed players, sorted online-first then username."""
    account_service = _require_account_service()
    viewer = await _require_authenticated_account(
        request,
        authorization,
        account_service=account_service,
        require_csrf=False,
    )

    def _load() -> list[dict[str, Any]]:
        rows = account_service.list_following(viewer["id"]) or []
        entries: list[dict[str, Any]] = []
        for row in rows:
            uid = _extract_user_id(row)
            uname = str(row.get("username") or "")
            display_name = str(row.get("displayName") or row.get("display_name") or uname)
            entries.append({
                "id": uid,
                "username": uname,
                "displayName": display_name,
                "online": _is_online(uid),
                "currentMatchId": _active_match_id(uid),
                "blitzRating": _blitz_rating_for_user(account_service, row, uid),
            })
        entries.sort(key=lambda e: (not e["online"], e["username"].lower(), e["username"]))
        return entries

    following = await asyncio.to_thread(_load)
    return {"following": following}


@router.get("/api/leaderboard")
async def get_leaderboard_overview() -> dict[str, Any]:
    """Return top-10 leaderboards across all 6 perf categories."""
    account_service = _require_account_service()

    def _load() -> dict[str, list[dict[str, Any]]]:
        perfs: dict[str, list[dict[str, Any]]] = {}
        for perf in VALID_PERFS:
            rows = account_service.get_leaderboard(perf, limit=_LEADERBOARD_OVERVIEW_LIMIT) or []
            perfs[perf] = _normalize_leaderboard_rows(rows, _LEADERBOARD_OVERVIEW_LIMIT)
        return perfs

    perfs = await asyncio.to_thread(_load)
    return {"perfs": perfs}


@router.get("/api/leaderboard/{perf}")
async def get_perf_leaderboard(perf: str, limit: int = 50) -> dict[str, Any]:
    """Return top-N leaderboard for a single validated perf category."""
    account_service = _require_account_service()
    perf_norm = _validate_perf_param(perf)
    safe_limit = _clamp_limit(limit, minimum=1, maximum=_MAX_PAGE_LIMIT)

    def _load() -> list[dict[str, Any]]:
        rows = account_service.get_leaderboard(perf_norm, limit=safe_limit) or []
        return _normalize_leaderboard_rows(rows, safe_limit)

    players = await asyncio.to_thread(_load)
    return {"perf": perf_norm, "players": players}
