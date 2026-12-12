"""Comprehensive Phase 2 backend tests:
- Alembic 0006_phase2_accounts upgrade/downgrade (SQLite + offline Postgres SQL)
- First-party accounts, scrypt hashing, timing-enumeration defense, SHA-256 session storage
- HttpOnly/SameSite/Secure session cookies, double-submit CSRF & Origin enforcement, CORS
- Public-beta route gating (public profile/leaderboard reads, authenticated mutations)
- Stubbed Jev bio moderation (zero network) + deterministic fallback
- Per-speed Glicko-2 ratings, rating history, ratingChanges deltas, and play_user_games indexing
- Direct user challenges (WS challenge.received / decline / accept) & live online presence
- Correspondence multi-day clock resets, restart durability, timeouts, & conditional premoves
- Guest-to-account upgrade migration on register
"""

from __future__ import annotations

import hashlib
import os
import sys
import time
from types import SimpleNamespace

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.environ.setdefault("SCIDB_ALLOW_INSECURE_DEV_AUTH", "1")

import pytest
from fastapi.testclient import TestClient

import accounts
import config
import jev_client
import native_play
import play_routes
import play_ws
import rating
import runtime_adapter as ra
from db.models import IcsSession, IcsUser
from db.play_state import PlayStateStore
from play_service import PlayService, play_service

PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT_LOCATION = os.path.join(PROJECT_ROOT, "db", "migrations")


@pytest.fixture(autouse=True)
def _clean_state(monkeypatch):
    ra._rate_buckets.clear()
    play_service.reset()
    accounts.account_service.reset()
    monkeypatch.setattr(config, "SCIDB_ENV", "development")
    monkeypatch.delenv("SCIDB_PUBLIC_BETA", raising=False)
    monkeypatch.delenv("SCIDB_REQUIRE_AUTH", raising=False)
    yield
    ra._rate_buckets.clear()
    play_service.reset()
    accounts.account_service.reset()


def _new_client() -> TestClient:
    return TestClient(ra.app)


def _register(
    client: TestClient,
    username: str,
    password: str = "SuperSecret123!",
    *,
    email: str | None = None,
    upgrade_guest: bool = False,
    headers: dict[str, str] | None = None,
):
    body = {"username": username, "password": password}
    if email is not None:
        body["email"] = email
    if upgrade_guest:
        body["upgradeGuest"] = True
    return client.post("/api/auth/register", json=body, headers=headers or {})


def _csrf_hdr(csrf_token: str) -> dict[str, str]:
    return {"X-CW-CSRF": csrf_token}


# ---------------------------------------------------------------------------
# 1. Alembic 0006_phase2_accounts upgrade / downgrade & offline SQL
# ---------------------------------------------------------------------------


def test_alembic_0006_upgrade_downgrade_and_offline_sql(monkeypatch, tmp_path, capsys):
    pytest.importorskip("alembic")
    sa = pytest.importorskip("sqlalchemy")
    from alembic import command
    from alembic.config import Config

    def cfg_for(url: str) -> Config:
        cfg = Config()
        cfg.set_main_option("script_location", SCRIPT_LOCATION)
        cfg.set_main_option("sqlalchemy.url", url)
        return cfg

    expected_tables = {
        "ics_users",
        "ics_sessions",
        "ics_follows",
        "play_perf_ratings",
        "play_rating_history",
        "play_user_games",
    }

    # Offline PostgreSQL SQL contains all 6 Phase 2 tables & indexes.
    pg_url = "postgresql://user:pass@localhost/scidb"
    monkeypatch.setenv("DATABASE_URL", pg_url)
    command.upgrade(cfg_for(pg_url), "base:head", sql=True)
    sql_out = capsys.readouterr().out
    for tbl in expected_tables:
        assert f"CREATE TABLE {tbl}" in sql_out
    assert "ix_ics_users_username_lower" in sql_out
    assert "ix_play_perf_ratings_perf_rating" in sql_out
    assert "ix_play_rating_history_user_perf_time" in sql_out
    assert "ix_play_user_games_user_finished" in sql_out

    # Online SQLite upgrade from 0005 -> 0006 -> downgrade to 0005 -> re-upgrade.
    db_url = f"sqlite:///{tmp_path}/phase2.db"
    monkeypatch.setenv("DATABASE_URL", db_url)
    cfg = cfg_for(db_url)
    command.upgrade(cfg, "0005_phase1_ics")
    engine = sa.create_engine(db_url)
    try:
        with engine.begin() as conn:
            conn.execute(
                sa.text(
                    "INSERT INTO play_matches (id, status, white_id, black_id, payload) "
                    "VALUES ('m-p1', 'finished', 'w1', 'b1', '{}')"
                )
            )

        command.upgrade(cfg, "head")
        insp = sa.inspect(engine)
        assert expected_tables <= set(insp.get_table_names())
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0009_puzzle_scale_indexes"

        command.downgrade(cfg, "0005_phase1_ics")
        tables_after = set(sa.inspect(engine).get_table_names())
        assert expected_tables.isdisjoint(tables_after)
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT id FROM play_matches WHERE id='m-p1'")).scalar_one() == "m-p1"
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0005_phase1_ics"

        command.upgrade(cfg, "head")
        assert expected_tables <= set(sa.inspect(engine).get_table_names())
    finally:
        engine.dispose()


# ---------------------------------------------------------------------------
# 2. Accounts, scrypt hashing, timing defense, SHA-256 session storage, CSRF
# ---------------------------------------------------------------------------


def test_register_login_logout_me_and_change_password():
    c1 = _new_client()

    # Unauthenticated GET /api/auth/me always returns 200 with authenticated=False.
    me_anon = c1.get("/api/auth/me")
    assert me_anon.status_code == 200
    assert me_anon.json() == {"authenticated": False, "user": None, "csrfToken": None}

    # Register new account.
    reg = _register(c1, "Magnus_Test", "ChessPass99!", email="magnus@example.com")
    assert reg.status_code == 201, reg.text
    reg_data = reg.json()
    user = reg_data["user"]
    csrf1 = reg_data["csrfToken"]
    assert user["username"] == "Magnus_Test"
    assert user["displayName"] == "Magnus_Test"
    assert "password_hash" not in user
    assert "email" not in user
    assert csrf1 and len(csrf1) >= 20

    # Verify cookies set properly (cw_session is HttpOnly, cw_csrf is readable).
    set_cookies = reg.headers.get_list("set-cookie")
    session_cookie_hdr = next(h for h in set_cookies if h.startswith("cw_session="))
    csrf_cookie_hdr = next(h for h in set_cookies if h.startswith("cw_csrf="))
    assert "httponly" in session_cookie_hdr.lower()
    assert "samesite=lax" in session_cookie_hdr.lower()
    assert "httponly" not in csrf_cookie_hdr.lower()

    # Verify password is stored as scrypt hash (NOT plaintext) and session id is SHA-256 digest (NOT raw token).
    raw_session_cookie = c1.cookies.get("cw_session")
    assert raw_session_cookie
    expected_sha256 = hashlib.sha256(raw_session_cookie.encode("utf-8")).hexdigest()
    with accounts.account_service._session_factory() as sess:
        db_user = sess.get(IcsUser, user["id"])
        assert db_user is not None
        assert db_user.password_hash.startswith("scrypt$16384$8$1$")
        assert "ChessPass99!" not in db_user.password_hash
        assert sess.get(IcsSession, raw_session_cookie) is None
        db_sess = sess.get(IcsSession, expected_sha256)
        assert db_sess is not None
        assert db_sess.user_id == user["id"]

    # GET /api/auth/me now authenticated.
    me_auth = c1.get("/api/auth/me")
    assert me_auth.status_code == 200
    assert me_auth.json()["authenticated"] is True
    assert me_auth.json()["user"]["id"] == user["id"]
    assert me_auth.json()["csrfToken"] == csrf1

    # Second session logs in with case-insensitive username.
    c2 = _new_client()
    login2 = c2.post("/api/auth/login", json={"username": "magnus_test", "password": "ChessPass99!"})
    assert login2.status_code == 200
    csrf2 = login2.json()["csrfToken"]
    assert c2.get("/api/auth/me").json()["authenticated"] is True

    # Change password from session 1 -> revokes session 2, keeps session 1 active!
    bad_pw = c1.post(
        "/api/auth/change-password",
        json={"currentPassword": "WrongPassword1", "newPassword": "NewChessPass88!"},
        headers=_csrf_hdr(csrf1),
    )
    assert bad_pw.status_code == 400

    ok_pw = c1.post(
        "/api/auth/change-password",
        json={"currentPassword": "ChessPass99!", "newPassword": "NewChessPass88!"},
        headers=_csrf_hdr(csrf1),
    )
    assert ok_pw.status_code == 200
    assert ok_pw.json() == {"ok": True}
    assert c1.get("/api/auth/me").json()["authenticated"] is True
    assert c2.get("/api/auth/me").json()["authenticated"] is False

    # Old password no longer logs in; new password succeeds.
    assert c2.post("/api/auth/login", json={"username": "Magnus_Test", "password": "ChessPass99!"}).status_code == 401
    assert c2.post("/api/auth/login", json={"username": "Magnus_Test", "password": "NewChessPass88!"}).status_code == 200

    # Logout revokes session and clears cookies.
    out = c1.post("/api/auth/logout", headers=_csrf_hdr(csrf1))
    assert out.status_code == 200
    assert out.json() == {"ok": True}
    assert c1.get("/api/auth/me").json() == {"authenticated": False, "user": None, "csrfToken": None}


def test_username_validation_reserved_blocklist_case_uniqueness_and_timing_defense(monkeypatch):
    c = _new_client()

    for bad_name in ("ab", "1startsdigit", "has space", "bad!char", "a" * 25):
        r = _register(c, bad_name)
        assert r.status_code == 400, f"expected 400 for {bad_name!r}, got {r.status_code}"

    ra._rate_buckets.clear()
    for reserved in ("admin", "Root", "SYSTEM", "stockfish", "ChessWiz", "moderator", "guest"):
        r = _register(c, reserved)
        assert r.status_code == 400, f"expected 400 for reserved {reserved!r}"

    # Password length bounds.
    ra._rate_buckets.clear()
    assert _register(c, "ValidName1", "short7").status_code == 400
    assert _register(c, "ValidName1", "x" * 129).status_code == 400

    # Case-insensitive uniqueness.
    assert _register(c, "UniquePlayer").status_code == 201
    dup = _register(_new_client(), "uniqueplayer")
    assert dup.status_code == 409

    # Timing enumeration defense: unknown username login STILL invokes verify_password (dummy scrypt).
    calls = {"count": 0}
    real_verify = accounts.verify_password

    def spy_verify(pw: str, stored: str) -> bool:
        calls["count"] += 1
        return real_verify(pw, stored)

    monkeypatch.setattr(accounts, "verify_password", spy_verify)
    r_unknown = _new_client().post("/api/auth/login", json={"username": "no_such_user_xyz", "password": "Password123!"})
    assert r_unknown.status_code == 401
    assert calls["count"] == 1


def test_csrf_rejection_origin_check_cors_and_public_beta_security(monkeypatch):
    assert "X-CW-CSRF" in config.cors_settings()["allow_headers"]

    c = _new_client()
    reg = _register(c, "CsrfPlayer")
    assert reg.status_code == 201
    csrf = reg.json()["csrfToken"]

    # Cookie-authenticated mutations WITHOUT X-CW-CSRF must be rejected with 403.
    assert c.patch("/api/auth/me", json={"bio": "hello"}).status_code == 403
    assert c.post("/api/play/ws-ticket").status_code == 403
    assert c.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "rated": True},
    ).status_code == 403
    assert c.post("/api/auth/logout").status_code == 403

    # Wrong X-CW-CSRF rejected.
    assert c.patch("/api/auth/me", json={"bio": "hello"}, headers={"X-CW-CSRF": "wrong-token"}).status_code == 403

    # Disallowed cross-origin rejected even with valid CSRF token.
    assert c.patch(
        "/api/auth/me",
        json={"bio": "hello"},
        headers={"X-CW-CSRF": csrf, "Origin": "https://evil.attacker.example"},
    ).status_code == 403

    # Valid X-CW-CSRF succeeds.
    ok_ticket = c.post("/api/play/ws-ticket", headers=_csrf_hdr(csrf))
    assert ok_ticket.status_code == 200
    assert ok_ticket.json()["isGuest"] is False
    assert ok_ticket.json()["userId"] == reg.json()["user"]["id"]

    # Production + SCIDB_PUBLIC_BETA=1 checks:
    monkeypatch.setattr(config, "SCIDB_ENV", "production")
    monkeypatch.setenv("SCIDB_PUBLIC_BETA", "1")
    monkeypatch.setenv("SCIDB_ALLOWED_ORIGINS", "https://play.chesswizapp.com")

    # Secure cookie flag emitted in production/HTTPS.
    c_prod = _new_client()
    reg_prod = _register(
        c_prod,
        "ProdPlayer",
        headers={"Origin": "https://play.chesswizapp.com", "X-Forwarded-Proto": "https"},
    )
    assert reg_prod.status_code == 201
    for hdr in reg_prod.headers.get_list("set-cookie"):
        assert "secure" in hdr.lower()

    anon = _new_client()
    # Public profile & leaderboard reads allowed in public beta without auth.
    assert anon.get("/api/users/CsrfPlayer").status_code == 200
    assert anon.get("/api/leaderboard").status_code == 200
    assert anon.get("/api/leaderboard/blitz").status_code == 200
    # Authenticated endpoints remain locked in public beta when unauthenticated.
    assert anon.patch("/api/auth/me", json={"bio": "nope"}).status_code == 401
    assert anon.post("/api/auth/change-password", json={"currentPassword": "a", "newPassword": "bbbbbbbb"}).status_code == 401
    assert anon.post("/api/users/CsrfPlayer/follow").status_code == 401
    assert anon.get("/api/social/following").status_code == 401

    # Cookie-authenticated user unlocks rated seek + following in SCIDB_PUBLIC_BETA=1 without OIDC!
    assert c.get("/api/social/following").status_code == 200
    seek_ok = c.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "rated": True},
        headers={**_csrf_hdr(csrf), "Origin": "https://play.chesswizapp.com"},
    )
    assert seek_ok.status_code == 200
    assert seek_ok.json()["rated"] is True


def test_bio_moderation_with_stubbed_jev_zero_network(monkeypatch):
    c = _new_client()
    reg = _register(c, "BioPlayer")
    csrf = reg.json()["csrfToken"]

    # 1. Deterministic fallback blocks URL spam without network.
    r_spam = c.patch(
        "/api/auth/me",
        json={"bio": "Visit https://scam.example/free-crypto now!"},
        headers=_csrf_hdr(csrf),
    )
    assert r_spam.status_code == 400
    assert r_spam.json()["detail"]["code"] == "bio_moderated"

    # 2. Stubbed Jev returning harassment_hate blocks bio (zero network).
    async def stub_harass(text: str, **_kwargs):
        return {
            "allowed": False,
            "choice": "harassment_hate",
            "confidence": 0.94,
            "source": "jev",
            "reason": "Message blocked by chat moderation",
        }

    monkeypatch.setattr(jev_client, "moderate_chat", stub_harass)
    r_jev_block = c.patch("/api/auth/me", json={"bio": "subtle abuse"}, headers=_csrf_hdr(csrf))
    assert r_jev_block.status_code == 400
    assert r_jev_block.json()["detail"]["code"] == "bio_moderated"

    # 3. Stubbed Jev returning ok allows bio + country + displayName update.
    async def stub_ok(text: str, **_kwargs):
        return {"allowed": True, "choice": "ok", "confidence": 0.98, "source": "jev", "reason": None}

    monkeypatch.setattr(jev_client, "moderate_chat", stub_ok)
    r_ok = c.patch(
        "/api/auth/me",
        json={"bio": "Sicilian Najdorf enthusiast.", "country": "us", "displayName": "Bio Master"},
        headers=_csrf_hdr(csrf),
    )
    assert r_ok.status_code == 200
    updated = r_ok.json()["user"]
    assert updated["bio"] == "Sicilian Najdorf enthusiast."
    assert updated["country"] == "US"
    assert updated["displayName"] == "Bio Master"

    # 4. Bio length cap (>400 chars rejected).
    r_long = c.patch("/api/auth/me", json={"bio": "a" * 401}, headers=_csrf_hdr(csrf))
    assert r_long.status_code == 400


def test_auth_rate_limits():
    c = _new_client()
    # Register rate limit (10/min per IP).
    for i in range(10):
        r = _register(_new_client(), f"RateUser{i}")
        assert r.status_code == 201
    r_limited = _register(_new_client(), "RateUser10")
    assert r_limited.status_code == 429

    # Login rate limit per IP + username (10/min).
    ra._rate_buckets.clear()
    for _ in range(10):
        r = c.post("/api/auth/login", json={"username": "RateUser0", "password": "WrongPassword!"})
        assert r.status_code == 401
    r_login_limited = c.post("/api/auth/login", json={"username": "RateUser0", "password": "WrongPassword!"})
    assert r_login_limited.status_code == 429


# ---------------------------------------------------------------------------
# 3. Per-speed Glicko-2 ratings, history, ratingChanges, game archive & /me/*
# ---------------------------------------------------------------------------


def test_perf_for_match_boundaries():
    assert rating.perf_for_match("chess960", {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}) == "chess960"
    assert rating.perf_for_match("standard", {"kind": "correspondence", "daysPerMove": 3, "baseSeconds": 259200, "incrementSeconds": 0}) == "correspondence"
    assert rating.perf_for_match("standard", {"kind": "bullet", "baseSeconds": 60, "incrementSeconds": 0}) == "bullet"
    assert rating.perf_for_match("standard", {"kind": "bullet", "baseSeconds": 120, "incrementSeconds": 1}) == "bullet"  # 160 < 180
    assert rating.perf_for_match("standard", {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}) == "blitz"
    assert rating.perf_for_match("standard", {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 2}) == "blitz"  # 260 < 480
    assert rating.perf_for_match("standard", {"kind": "rapid", "baseSeconds": 480, "incrementSeconds": 0}) == "rapid"
    assert rating.perf_for_match("standard", {"kind": "rapid", "baseSeconds": 600, "incrementSeconds": 5}) == "rapid"  # 800 < 1500
    assert rating.perf_for_match("standard", {"kind": "classical", "baseSeconds": 1500, "incrementSeconds": 0}) == "classical"
    assert rating.perf_for_match("standard", {"kind": "classical", "baseSeconds": 1800, "incrementSeconds": 20}) == "classical"


def test_rated_match_updates_per_speed_glicko2_history_ws_and_game_index():
    ca = _new_client()
    cb = _new_client()
    ra_reg = _register(ca, "AliceRated").json()
    rb_reg = _register(cb, "BobRated").json()
    csrf_a, csrf_b = ra_reg["csrfToken"], rb_reg["csrfToken"]

    # Connect Alice via WS ticket from cookie session to inspect match.finish ratingChanges!
    ticket_a = ca.post("/api/play/ws-ticket", headers=_csrf_hdr(csrf_a)).json()["ticket"]
    with ca.websocket_connect(f"/api/ws/play?ticket={ticket_a}") as ws_a:
        assert ws_a.receive_json()["type"] == "seek.list"

        # Verify live online presence on profile endpoint.
        prof_online = cb.get("/api/users/AliceRated").json()
        assert prof_online["online"] is True

        # Create & accept rated 3+2 blitz seek.
        seek = ca.post(
            "/api/play/seek",
            json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 2}, "rated": True, "color": "w"},
            headers=_csrf_hdr(csrf_a),
        ).json()
        match = cb.post(f"/api/play/seek/{seek['id']}/accept", headers=_csrf_hdr(csrf_b)).json()
        match_id = match["id"]

        # GET /api/play/me/games highlights myTurn accurately.
        games_a = ca.get("/api/play/me/games").json()
        games_b = cb.get("/api/play/me/games").json()
        assert len(games_a["active"]) == 1 and games_a["active"][0]["myTurn"] is True
        assert len(games_b["active"]) == 1 and games_b["active"][0]["myTurn"] is False

        # Play 1. e4 c5 2. Nf3 so ECO/opening gets populated!
        assert ca.post(f"/api/play/match/{match_id}/move", json={"uci": "e2e4"}, headers=_csrf_hdr(csrf_a)).status_code == 200
        games_a2 = ca.get("/api/play/me/games").json()
        games_b2 = cb.get("/api/play/me/games").json()
        assert games_a2["active"][0]["myTurn"] is False
        assert games_b2["active"][0]["myTurn"] is True

        assert cb.post(f"/api/play/match/{match_id}/move", json={"uci": "c7c5"}, headers=_csrf_hdr(csrf_b)).status_code == 200
        assert ca.post(f"/api/play/match/{match_id}/move", json={"uci": "g1f3"}, headers=_csrf_hdr(csrf_a)).status_code == 200

        # Bob resigns -> Alice wins rated blitz!
        res = cb.post(f"/api/play/match/{match_id}/resign", headers=_csrf_hdr(csrf_b))
        assert res.status_code == 200

        # Drain WS events until match.finish and verify ratingChanges is attached!
        finish_evt = None
        for _ in range(12):
            evt = ws_a.receive_json()
            if evt["type"] == "match.finish":
                finish_evt = evt
                break
        assert finish_evt is not None
        rc = finish_evt["ratingChanges"]
        assert rc["white"]["perf"] == "blitz"
        assert rc["white"]["before"] == 1500
        assert rc["white"]["after"] > 1500
        assert rc["white"]["delta"] == rc["white"]["after"] - 1500
        assert rc["black"]["delta"] < 0

    # After WS disconnect, online presence drops back to False.
    assert cb.get("/api/users/AliceRated").json()["online"] is False

    # Match payload also stores ratingChanges.
    finished_match = ca.get(f"/api/play/match/{match_id}").json()
    assert finished_match["ratingChanges"] == rc

    # GET /api/play/me/rating returns legacy rating/rd + perfs dict; rapid untouched.
    rating_a = ca.get("/api/play/me/rating").json()
    assert rating_a["rating"] == rc["white"]["after"]
    assert rating_a["rd"] < 350
    assert rating_a["perfs"]["blitz"]["games"] == 1
    assert rating_a["perfs"]["blitz"]["wins"] == 1
    assert rating_a["perfs"]["blitz"]["provisional"] is True
    assert rating_a["perfs"]["rapid"]["rating"] == 1500
    assert rating_a["perfs"]["rapid"]["games"] == 0

    # Rating history recorded for both players.
    hist_a = ca.get("/api/users/AliceRated/rating-history").json()
    hist_b = cb.get("/api/users/BobRated/rating-history").json()
    assert len(hist_a["perfs"]["blitz"]) == 1
    assert hist_a["perfs"]["blitz"][0]["matchId"] == match_id
    assert hist_a["perfs"]["blitz"][0]["rating"] == rc["white"]["after"]
    assert len(hist_b["perfs"]["blitz"]) == 1
    assert hist_b["perfs"]["blitz"][0]["rating"] == rc["black"]["after"]

    # Game indexed in play_user_games for both players (with ECO/opening!).
    archive_a = ca.get("/api/users/AliceRated/games").json()
    assert archive_a["total"] == 1
    g_a = archive_a["games"][0]
    assert g_a["matchId"] == match_id
    assert g_a["perf"] == "blitz"
    assert g_a["rated"] is True
    assert g_a["outcome"] == "win"
    assert g_a["movesCount"] == 3
    assert g_a["opponentName"] == "BobRated"

    # Leaderboard ranks Alice #1 above Bob #2 in blitz.
    lb = ca.get("/api/leaderboard/blitz").json()
    assert [p["username"] for p in lb["players"]] == ["AliceRated", "BobRated"]

    # Casual game also indexed into play_user_games without modifying ratings/history.
    s_cas = ca.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "rapid", "baseSeconds": 600, "incrementSeconds": 0}, "rated": False, "color": "w"},
        headers=_csrf_hdr(csrf_a),
    ).json()
    m_cas = cb.post(f"/api/play/seek/{s_cas['id']}/accept", headers=_csrf_hdr(csrf_b)).json()
    ca.post(f"/api/play/match/{m_cas['id']}/resign", headers=_csrf_hdr(csrf_a))
    assert ca.get("/api/users/AliceRated/games").json()["total"] == 2
    assert ca.get("/api/users/AliceRated/games?rated=false").json()["total"] == 1
    assert ca.get("/api/play/me/rating").json()["perfs"]["rapid"]["games"] == 0


# ---------------------------------------------------------------------------
# 4. Direct user challenges (WS delivery, incoming/outgoing, decline, accept)
# ---------------------------------------------------------------------------


def test_direct_user_challenges_ws_decline_and_accept():
    ca = _new_client()
    cb = _new_client()
    cc = _new_client()
    ra_reg = _register(ca, "ChallengerA").json()
    rb_reg = _register(cb, "TargetB").json()
    rc_reg = _register(cc, "BystanderC").json()
    csrf_a, csrf_b, csrf_c = ra_reg["csrfToken"], rb_reg["csrfToken"], rc_reg["csrfToken"]

    # Validation: guest cannot direct-challenge, unknown target -> 404, self-challenge -> 400.
    guest_c = _new_client()
    assert guest_c.post(
        "/api/play/challenge",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 300, "incrementSeconds": 0}, "targetUsername": "TargetB"},
    ).status_code == 401
    assert ca.post(
        "/api/play/challenge",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 300, "incrementSeconds": 0}, "targetUsername": "NoSuchUser"},
        headers=_csrf_hdr(csrf_a),
    ).status_code == 404
    assert ca.post(
        "/api/play/challenge",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 300, "incrementSeconds": 0}, "targetUsername": "ChallengerA"},
        headers=_csrf_hdr(csrf_a),
    ).status_code == 400

    ticket_a = ca.post("/api/play/ws-ticket", headers=_csrf_hdr(csrf_a)).json()["ticket"]
    ticket_b = cb.post("/api/play/ws-ticket", headers=_csrf_hdr(csrf_b)).json()["ticket"]

    with ca.websocket_connect(f"/api/ws/play?ticket={ticket_a}") as ws_a, cb.websocket_connect(
        f"/api/ws/play?ticket={ticket_b}"
    ) as ws_b:
        assert ws_a.receive_json()["type"] == "seek.list"
        assert ws_b.receive_json()["type"] == "seek.list"

        ch1 = ca.post(
            "/api/play/challenge",
            json={
                "timeControl": {"kind": "blitz", "baseSeconds": 300, "incrementSeconds": 0},
                "rated": True,
                "color": "white",
                "targetUsername": "TargetB",
            },
            headers=_csrf_hdr(csrf_a),
        )
        assert ch1.status_code == 200, ch1.text
        ch1_data = ch1.json()
        assert ch1_data["targetUserId"] == rb_reg["user"]["id"]
        assert ch1_data["targetUsername"] == "TargetB"

        # TargetB receives live WS challenge.received!
        received = ws_b.receive_json()
        assert received["type"] == "challenge.received"
        assert received["challenge"]["id"] == ch1_data["id"]

        # Incoming/outgoing endpoints reflect it.
        inc = cb.get("/api/play/challenges/incoming").json()["challenges"]
        out = ca.get("/api/play/challenges/outgoing").json()["challenges"]
        assert any(c["id"] == ch1_data["id"] for c in inc)
        assert any(c["id"] == ch1_data["id"] for c in out)

        # BystanderC cannot accept or decline TargetB's direct challenge.
        assert cc.post(f"/api/play/challenge/{ch1_data['id']}/accept", headers=_csrf_hdr(csrf_c)).status_code == 403
        assert cc.post(f"/api/play/challenge/{ch1_data['id']}/decline", headers=_csrf_hdr(csrf_c)).status_code == 403

        # TargetB declines -> ChallengerA gets WS challenge.declined!
        dec = cb.post(f"/api/play/challenge/{ch1_data['id']}/decline", headers=_csrf_hdr(csrf_b))
        assert dec.status_code == 200
        assert dec.json()["status"] == "declined"
        declined_evt = ws_a.receive_json()
        assert declined_evt == {"type": "challenge.declined", "challengeId": ch1_data["id"]}
        assert cb.get("/api/play/challenges/incoming").json()["challenges"] == []

        # Second direct challenge -> TargetB accepts -> paired match!
        ch2 = ca.post(
            "/api/play/challenge",
            json={
                "timeControl": {"kind": "rapid", "baseSeconds": 600, "incrementSeconds": 0},
                "rated": True,
                "color": "white",
                "targetUsername": "TargetB",
            },
            headers=_csrf_hdr(csrf_a),
        ).json()
        assert ws_b.receive_json()["type"] == "challenge.received"
        accepted = cb.post(f"/api/play/challenge/{ch2['id']}/accept", headers=_csrf_hdr(csrf_b))
        assert accepted.status_code == 200
        match = accepted.json()
        assert match["white"]["id"] == ra_reg["user"]["id"]
        assert match["black"]["id"] == rb_reg["user"]["id"]
        assert ws_a.receive_json()["type"] == "match.paired"


# ---------------------------------------------------------------------------
# 5. Correspondence chess clocks, restart durability & conditional premoves
# ---------------------------------------------------------------------------


def test_correspondence_clock_reset_timeout_and_restart_persistence(tmp_path):
    db_url = f"sqlite:///{tmp_path}/corr.db"
    store1 = PlayStateStore(db_url)
    acct1 = accounts.AccountService(play_store=store1)
    svc1 = PlayService(store=store1, account_service=acct1)

    alice = {"id": "u-alice", "name": "AliceCorr", "rating": 1500}
    bob = {"id": "u-bob", "name": "BobCorr", "rating": 1500}

    # Invalid daysPerMove rejected.
    with pytest.raises(ValueError, match="daysPerMove"):
        svc1.create_seek(alice, {"timeControl": {"kind": "correspondence", "daysPerMove": 4}})

    seek = svc1.create_seek(
        alice,
        {
            "timeControl": {"kind": "correspondence", "daysPerMove": 3},
            "rated": True,
            "color": "white",
        },
    )
    assert seek["timeControl"] == {
        "kind": "correspondence",
        "daysPerMove": 3,
        "baseSeconds": 3 * 86400,
        "incrementSeconds": 0,
    }
    match = svc1.accept_seek(bob, seek["id"])
    mid = match["id"]
    three_days_ms = 3 * 86400 * 1000
    assert match["clocks"]["whiteMs"] == three_days_ms
    assert match["clocks"]["blackMs"] == three_days_ms

    # Simulate 12 hours passing before White plays 1. e4 -> White's clock resets to full 3 days!
    svc1._records[mid]["match"]["clockUpdatedAt"] -= 12 * 3600 * 1000
    res = svc1.submit_move(alice, mid, "e2e4")
    assert res["match"]["clocks"]["whiteMs"] == three_days_ms

    # Restart persistence: reload PlayService from same SQLite DB.
    store1.close()
    store2 = PlayStateStore(db_url)
    acct2 = accounts.AccountService(play_store=store2)
    svc2 = PlayService(store=store2, account_service=acct2)
    restored = svc2.get_match(mid)
    assert restored is not None
    assert restored["timeControl"]["daysPerMove"] == 3
    assert restored["ply"] == 1

    # Simulate > 3 days elapsed on Black's turn -> check_timeouts flags Black cleanly!
    svc2._records[mid]["match"]["clockUpdatedAt"] -= (three_days_ms + 5000)
    svc2.check_timeouts()
    finished = svc2.get_match(mid)
    assert finished["status"] == "finished"
    assert finished["result"] == {"kind": "timeout", "winner": "w"}
    assert finished["ratingChanges"]["white"]["perf"] == "correspondence"
    assert finished["ratingChanges"]["white"]["delta"] > 0
    store2.close()


def test_correspondence_conditional_premoves_standard_and_chess960(monkeypatch):
    ca = _new_client()
    cb = _new_client()
    ra_reg = _register(ca, "CorrWhite").json()
    rb_reg = _register(cb, "CorrBlack").json()
    csrf_a, csrf_b = ra_reg["csrfToken"], rb_reg["csrfToken"]

    # Non-correspondence match rejects conditional premoves.
    s_blitz = ca.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "color": "w"},
        headers=_csrf_hdr(csrf_a),
    ).json()
    m_blitz = cb.post(f"/api/play/seek/{s_blitz['id']}/accept", headers=_csrf_hdr(csrf_b)).json()
    assert cb.post(
        f"/api/play/match/{m_blitz['id']}/conditional-premoves",
        json={"conditions": {"e2e4": "c7c5"}},
        headers=_csrf_hdr(csrf_b),
    ).status_code == 400
    cb.post(f"/api/play/match/{m_blitz['id']}/resign", headers=_csrf_hdr(csrf_b))

    # Start a correspondence match.
    ticket_a = ca.post("/api/play/ws-ticket", headers=_csrf_hdr(csrf_a)).json()["ticket"]
    with ca.websocket_connect(f"/api/ws/play?ticket={ticket_a}") as ws_a:
        assert ws_a.receive_json()["type"] == "seek.list"

        s_corr = ca.post(
            "/api/play/seek",
            json={"timeControl": {"kind": "correspondence", "daysPerMove": 3}, "color": "w"},
            headers=_csrf_hdr(csrf_a),
        ).json()
        m_corr = cb.post(f"/api/play/seek/{s_corr['id']}/accept", headers=_csrf_hdr(csrf_b)).json()
        mid = m_corr["id"]

        # Drain seek/paired messages.
        for _ in range(4):
            evt = ws_a.receive_json()
            if evt["type"] == "match.paired":
                break

        # Reject >12 entries and invalid UCI.
        keys13 = [f"{f}2{f}3" for f in "abcdefgh"] + [f"{f}2{f}4" for f in "abcde"]
        assert cb.post(
            f"/api/play/match/{mid}/conditional-premoves",
            json={"conditions": {k: "e7e5" for k in keys13}},
            headers=_csrf_hdr(csrf_b),
        ).status_code == 400
        assert cb.post(
            f"/api/play/match/{mid}/conditional-premoves",
            json={"conditions": {"notuci": "e7e5"}},
            headers=_csrf_hdr(csrf_b),
        ).status_code == 400

        # Black sets conditional premoves: if e2e4 -> c7c5, if d2d4 -> g8f6.
        set_r = cb.post(
            f"/api/play/match/{mid}/conditional-premoves",
            json={"conditions": {"e2e4": "c7c5", "d2d4": "g8f6"}},
            headers=_csrf_hdr(csrf_b),
        )
        assert set_r.status_code == 200
        assert set_r.json() == {"conditions": {"e2e4": "c7c5", "d2d4": "g8f6"}}

        # DELETE clears conditional premoves.
        assert cb.delete(f"/api/play/match/{mid}/conditional-premoves", headers=_csrf_hdr(csrf_b)).json() == {"ok": True}
        assert cb.get(f"/api/play/match/{mid}/conditional-premoves").json() == {"conditions": {}}

        # Re-set and trigger auto-reply when White plays e2e4!
        cb.post(
            f"/api/play/match/{mid}/conditional-premoves",
            json={"conditions": {"e2e4": "c7c5", "d2d4": "g8f6"}},
            headers=_csrf_hdr(csrf_b),
        )
        mv_resp = ca.post(f"/api/play/match/{mid}/move", json={"uci": "e2e4"}, headers=_csrf_hdr(csrf_a))
        assert mv_resp.status_code == 200
        mv_data = mv_resp.json()
        assert mv_data["match"]["ply"] == 2
        assert len(mv_data["autoMoves"]) == 1
        assert mv_data["autoMoves"][0]["uci"] == "c7c5"

        # Both moves emitted over WS in order!
        ws_mv1 = ws_a.receive_json()
        ws_mv2 = ws_a.receive_json()
        assert ws_mv1["type"] == "match.move" and ws_mv1["move"]["uci"] == "e2e4"
        assert ws_mv2["type"] == "match.move" and ws_mv2["move"]["uci"] == "c7c5"

        # Conditions cleared after auto-execution.
        assert cb.get(f"/api/play/match/{mid}/conditional-premoves").json() == {"conditions": {}}

    # Chess960 correspondence conditional premove executes cleanly via async native_play.validate_move!
    start_960 = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w HAha - 0 1"
    fen_after_e4 = "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b HAha e3 0 1"
    fen_after_c5 = "rnbqkbnr/pp1ppppp/8/2p5/4P3/8/PPPP1PPP/RNBQKBNR w HAha c6 0 2"

    async def fake_960_start():
        return start_960

    async def fake_validate(fen: str, uci: str, variant: str):
        if variant == "chess960" and uci == "e2e4":
            return SimpleNamespace(legal=True, san="e4", fen=fen_after_e4, checkmate=False, stalemate=False, draw=None)
        if variant == "chess960" and uci == "c7c5":
            return SimpleNamespace(legal=True, san="c5", fen=fen_after_c5, checkmate=False, stalemate=False, draw=None)
        return SimpleNamespace(legal=False, san="", fen=fen, checkmate=False, stalemate=False, draw=None)

    monkeypatch.setattr(native_play, "chess960_start", fake_960_start)
    monkeypatch.setattr(native_play, "validate_move", fake_validate)

    s960 = ca.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "correspondence", "daysPerMove": 5}, "variant": "chess960", "color": "w"},
        headers=_csrf_hdr(csrf_a),
    ).json()
    m960 = cb.post(f"/api/play/seek/{s960['id']}/accept", headers=_csrf_hdr(csrf_b)).json()
    cb.post(
        f"/api/play/match/{m960['id']}/conditional-premoves",
        json={"conditions": {"e2e4": "c7c5"}},
        headers=_csrf_hdr(csrf_b),
    )
    mv960 = ca.post(f"/api/play/match/{m960['id']}/move", json={"uci": "e2e4"}, headers=_csrf_hdr(csrf_a))
    assert mv960.status_code == 200
    assert mv960.json()["match"]["ply"] == 2
    assert mv960.json()["autoMoves"][0]["uci"] == "c7c5"


# ---------------------------------------------------------------------------
# 6. Guest-to-account upgrade migration on POST /api/auth/register
# ---------------------------------------------------------------------------


def test_guest_upgrade_migrates_only_callers_casual_games():
    g1_client = _new_client()
    g2_client = _new_client()
    g1 = g1_client.post("/api/play/guest").json()
    g2 = g2_client.post("/api/play/guest").json()
    h1 = {"X-Play-Guest-Token": g1["guestToken"]}
    h2 = {"X-Play-Guest-Token": g2["guestToken"]}

    # Guest 1 and Guest 2 play a casual game and finish it.
    s = g1_client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "rated": False, "color": "w"},
        headers=h1,
    ).json()
    m = g2_client.post(f"/api/play/seek/{s['id']}/accept", headers=h2).json()
    g2_client.post(f"/api/play/match/{m['id']}/resign", headers=h2)

    # Guest 1 upgrades to a registered account.
    reg = _register(g1_client, "UpgradedHero", upgrade_guest=True, headers=h1)
    assert reg.status_code == 201
    assert reg.json()["upgradedFromGuest"] == g1["guestId"]

    # UpgradedHero now owns the finished casual game in their profile archive!
    arch = g1_client.get("/api/users/UpgradedHero/games").json()
    assert arch["total"] == 1
    assert arch["games"][0]["matchId"] == m["id"]
    assert arch["games"][0]["outcome"] == "win"

    # Guest 2's own game index row was NOT mutated or stolen.
    g2_games, g2_total = accounts.account_service.get_user_games(g2["guestId"])
    assert g2_total == 1
    assert g2_games[0]["matchId"] == m["id"]
