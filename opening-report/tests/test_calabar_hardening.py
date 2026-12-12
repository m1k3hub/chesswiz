"""Regression tests for Calabar backend security, concurrency, billing, migration, and WS hardening."""
from __future__ import annotations

import asyncio
import base64
import concurrent.futures
import hashlib
import hmac
import json
import time

import pytest
from fastapi.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

import config
import play_routes
import play_ws
import runtime_adapter as ra
import security
from billing import BillingService, StripeProvider
from db.billing_store import BillingStore
from db.play_state import PlayStateStore
from play_rules import make_move
from play_service import PlayService, play_service
from rating import RatingStore
from scripts.migrate import configured_database_urls, run_migrations
from tests.test_billing import event as make_billing_event

client = TestClient(ra.app)


def _auth_headers(sub: str = "alice", name: str = "Alice") -> dict[str, str]:
    header = base64.urlsafe_b64encode(b'{"alg":"none","typ":"JWT"}').rstrip(b"=").decode()
    payload = base64.urlsafe_b64encode(json.dumps({"sub": sub, "name": name}).encode()).rstrip(b"=").decode()
    return {"Authorization": f"Bearer {header}.{payload}.sig"}


@pytest.fixture(autouse=True)
def _clean_state(monkeypatch):
    play_service.reset()
    ra._rate_buckets.clear()
    monkeypatch.delenv("BILLING_ENFORCE", raising=False)
    yield
    play_service.reset()
    ra._rate_buckets.clear()


# ---------------------------------------------------------------------------
# 1. Signed guest tokens & IDOR prevention (#10.1)
# ---------------------------------------------------------------------------

def test_signed_guest_token_prevents_impersonation(monkeypatch):
    monkeypatch.delenv("SCIDB_ALLOW_INSECURE_DEV_AUTH", raising=False)

    g1 = client.post("/api/play/guest").json()
    assert g1["guestId"].startswith("guest-")
    assert g1["guestToken"].startswith(g1["guestId"] + ".")
    assert g1["name"].startswith("Guest-")

    seek_resp = client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 2}, "rated": False, "color": "w"},
        headers={"X-Play-Guest-Token": g1["guestToken"]},
    )
    assert seek_resp.status_code == 200
    seek = seek_resp.json()
    # guestToken must never leak into public seek payloads.
    assert g1["guestToken"] not in json.dumps(seek)
    assert seek["owner"]["id"] == g1["guestId"]

    # Unsigned bare X-Play-Guest-Id impersonation must be rejected with 401.
    bare = client.delete(f"/api/play/seek/{seek['id']}", headers={"X-Play-Guest-Id": g1["guestId"]})
    assert bare.status_code == 401

    # Tampered X-Play-Guest-Token must be rejected with 401.
    forged = client.delete(
        f"/api/play/seek/{seek['id']}",
        headers={"X-Play-Guest-Token": f"{g1['guestId']}.forgedsignature"},
    )
    assert forged.status_code == 401

    # Legitimate signed token succeeds.
    ok = client.delete(f"/api/play/seek/{seek['id']}", headers={"X-Play-Guest-Token": g1["guestToken"]})
    assert ok.status_code == 200


# ---------------------------------------------------------------------------
# 2. Short-lived WS tickets, first-message auth, Origin check, malformed JSON (#9.3, #10.17)
# ---------------------------------------------------------------------------

def test_ws_ticket_works_for_oidc_and_guest_and_is_single_use(monkeypatch):
    monkeypatch.setenv("SCIDB_ALLOW_INSECURE_DEV_AUTH", "1")

    # Authenticated user ticket
    t_resp = client.post("/api/play/ws-ticket", headers=_auth_headers("alice", "Alice"))
    assert t_resp.status_code == 200
    body = t_resp.json()
    assert body["userId"] == "alice" and body["isGuest"] is False and body["expiresIn"] == 30
    ticket = body["ticket"]

    with client.websocket_connect(f"/api/ws/play?ticket={ticket}") as ws:
        msg = ws.receive_json()
        assert msg["type"] == "seek.list"
        # Malformed and non-dict JSON frames produce clean match.error instead of crashing.
        ws.send_text("{not-json")
        err1 = ws.receive_json()
        assert err1["type"] == "match.error" and err1["code"] == "invalid_message"
        ws.send_json([1, 2, 3])
        err2 = ws.receive_json()
        assert err2["type"] == "match.error" and err2["code"] == "invalid_message"
        ws.send_json({"type": "ping"})
        assert ws.receive_json()["type"] == "pong"

    # Replaying the single-use ticket must be rejected.
    with pytest.raises(WebSocketDisconnect) as exc_info:
        with client.websocket_connect(f"/api/ws/play?ticket={ticket}"):
            pass
    assert exc_info.value.code == 4401


def test_ws_first_message_auth_and_origin_enforcement(monkeypatch):
    g = client.post("/api/play/guest").json()
    t = client.post("/api/play/ws-ticket", headers={"X-Play-Guest-Token": g["guestToken"]}).json()

    # First-message auth flow.
    with client.websocket_connect("/api/ws/play") as ws:
        ws.send_json({"type": "auth", "ticket": t["ticket"]})
        auth_ok = ws.receive_json()
        assert auth_ok["type"] == "auth.ok" and auth_ok["userId"] == g["guestId"]
        assert ws.receive_json()["type"] == "seek.list"

    # Disallowed Origin is rejected with 4403.
    t2 = client.post("/api/play/ws-ticket", headers={"X-Play-Guest-Token": g["guestToken"]}).json()
    with pytest.raises(WebSocketDisconnect) as exc_info:
        with client.websocket_connect(
            f"/api/ws/play?ticket={t2['ticket']}",
            headers={"Origin": "https://evil.example"},
        ):
            pass
    assert exc_info.value.code == 4403

    # Raw ?token= is rejected in production.
    monkeypatch.setattr(config, "SCIDB_ENV", "production")
    with pytest.raises(WebSocketDisconnect) as prod_exc:
        with client.websocket_connect("/api/ws/play?token=raw-jwt"):
            pass
    assert prod_exc.value.code == 4401


def test_ws_rematch_cleans_old_match_socket_entry(monkeypatch):
    monkeypatch.setenv("SCIDB_ALLOW_INSECURE_DEV_AUTH", "1")
    g1 = client.post("/api/play/guest").json()
    g2 = client.post("/api/play/guest").json()
    seek = client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "rated": False, "color": "w"},
        headers={"X-Play-Guest-Token": g1["guestToken"]},
    ).json()
    m1 = client.post(
        f"/api/play/seek/{seek['id']}/accept",
        headers={"X-Play-Guest-Token": g2["guestToken"]},
    ).json()
    t1 = client.post("/api/play/ws-ticket", headers={"X-Play-Guest-Token": g1["guestToken"]}).json()
    with client.websocket_connect(f"/api/ws/play?ticket={t1['ticket']}") as ws:
        ws.receive_json()  # seek.list
        ws.receive_json()  # match.resync
        assert m1["id"] in play_ws._match_sockets
        client.post(f"/api/play/match/{m1['id']}/resign", headers={"X-Play-Guest-Token": g1["guestToken"]})
        ws.receive_json()  # match.finish
        client.post(f"/api/play/match/{m1['id']}/offer", json={"kind": "rematch"}, headers={"X-Play-Guest-Token": g1["guestToken"]})
        ws.receive_json()  # match.offer
        client.post(f"/api/play/match/{m1['id']}/offer/respond", json={"accept": True}, headers={"X-Play-Guest-Token": g2["guestToken"]})
        # Drain offer.response + match.paired
        got_paired = False
        for _ in range(3):
            msg = ws.receive_json()
            if msg["type"] == "match.paired":
                got_paired = True
                m2_id = msg["match"]["id"]
                break
        assert got_paired
        assert m1["id"] not in play_ws._match_sockets
        assert m2_id in play_ws._match_sockets
    assert m2_id not in play_ws._match_sockets


# ---------------------------------------------------------------------------
# 3. Guest rated accept blocked, startFen/timeControl/ratingRange validation (#10.3, #10.22)
# ---------------------------------------------------------------------------

def test_guest_cannot_accept_rated_seek_and_seek_inputs_validated(monkeypatch):
    monkeypatch.setenv("SCIDB_ALLOW_INSECURE_DEV_AUTH", "1")
    seek = client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 2}, "rated": True, "color": "w"},
        headers=_auth_headers("alice", "Alice"),
    ).json()

    guest = client.post("/api/play/guest").json()
    acc = client.post(
        f"/api/play/seek/{seek['id']}/accept",
        headers={"X-Play-Guest-Token": guest["guestToken"]},
    )
    assert acc.status_code == 403
    assert acc.json()["detail"]["code"] == "rated_requires_auth"

    # Custom startFen rejected on rated seek.
    bad_rated_fen = client.post(
        "/api/play/seek",
        json={
            "timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0},
            "rated": True,
            "startFen": "4k3/8/8/8/8/8/4Q3/4K3 w - - 0 1",
        },
        headers=_auth_headers("alice", "Alice"),
    )
    assert bad_rated_fen.status_code == 400

    # Malformed startFen rejected on casual seek.
    bad_fen = client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "startFen": "not-a-fen"},
        headers={"X-Play-Guest-Token": guest["guestToken"]},
    )
    assert bad_fen.status_code == 400

    # Negative baseSeconds rejected.
    bad_tc = client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": -5, "incrementSeconds": 0}},
        headers={"X-Play-Guest-Token": guest["guestToken"]},
    )
    assert bad_tc.status_code == 400

    # ratingRange enforced in accept_seek (default provisional rating is 1500).
    ranged = client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "ratingRange": [2000, 2500]},
        headers=_auth_headers("alice", "Alice"),
    ).json()
    outside = client.post(
        f"/api/play/seek/{ranged['id']}/accept",
        headers=_auth_headers("bob", "Bob"),
    )
    assert outside.status_code == 400


# ---------------------------------------------------------------------------
# 4. Ratings endpoint (#10.9), stale draw offer (#10.10), clock timeout (#10.11),
#    TOCTOU (#21), threefold repetition (#10.22), cache eviction (#10.18)
# ---------------------------------------------------------------------------

def test_my_rating_reflects_rated_games_and_stale_draw_blocked(monkeypatch):
    monkeypatch.setenv("SCIDB_ALLOW_INSECURE_DEV_AUTH", "1")
    seek = client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "rated": True, "color": "w"},
        headers=_auth_headers("alice", "Alice"),
    ).json()
    match = client.post(
        f"/api/play/seek/{seek['id']}/accept",
        headers=_auth_headers("bob", "Bob"),
    ).json()

    # Alice offers draw, then Bob resigns (drawOfferSide must be cleared).
    assert client.post(
        f"/api/play/match/{match['id']}/offer",
        json={"kind": "draw"},
        headers=_auth_headers("alice", "Alice"),
    ).status_code == 200
    assert client.post(
        f"/api/play/match/{match['id']}/resign",
        headers=_auth_headers("bob", "Bob"),
    ).status_code == 200

    rating_after_win = client.get("/api/play/me/rating", headers=_auth_headers("alice", "Alice")).json()
    assert rating_after_win["rating"] > 1500
    assert rating_after_win["perfs"]["blitz"]["rating"] > 1500

    # Bob tries to accept Alice's stale draw offer AFTER resigning -> must fail and preserve Alice's win & rating!
    stale = client.post(
        f"/api/play/match/{match['id']}/offer/respond",
        json={"accept": True},
        headers=_auth_headers("bob", "Bob"),
    )
    assert stale.status_code == 400
    assert play_service.get_match(match["id"])["result"] == {"kind": "resign", "winner": "w"}
    assert client.get("/api/play/me/rating", headers=_auth_headers("alice", "Alice")).json() == rating_after_win


def test_submit_move_rejects_expired_clock_and_toctou_and_detects_threefold(tmp_path):
    svc = PlayService(store=PlayStateStore(f"sqlite:///{tmp_path}/play.db"), max_finished_cache=2)
    a = {"id": "alice", "name": "Alice", "rating": 1500}
    b = {"id": "bob", "name": "Bob", "rating": 1500}
    seek = svc.create_seek(a, {"timeControl": {"kind": "bullet", "baseSeconds": 1, "incrementSeconds": 5}, "color": "w"})
    m = svc.accept_seek(b, seek["id"])
    # Simulate clock overrun (2s elapsed on a 1s clock with 5s increment).
    svc._records[m["id"]]["match"]["clockUpdatedAt"] -= 2500
    with pytest.raises(ValueError, match="timeout"):
        svc.submit_move(a, m["id"], "e2e4")
    finished = svc.get_match(m["id"])
    assert finished["status"] == "finished"
    assert finished["result"] == {"kind": "timeout", "winner": "b"}
    assert finished["clocks"]["whiteMs"] == 0

    # Async Chess960 / stale expected_fen TOCTOU check (#21).
    s2 = svc.create_seek(a, {"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "color": "w"})
    m2 = svc.accept_seek(b, s2["id"])
    pre_fen, _ = svc.prepare_move(a, m2["id"])
    validated = make_move(pre_fen, "e2e4")
    svc.submit_move(a, m2["id"], "d2d4")
    svc.submit_move(b, m2["id"], "d7d5")
    with pytest.raises(ValueError, match="position changed"):
        svc.submit_move(a, m2["id"], "e2e4", validated=validated, expected_fen=pre_fen)

    # Threefold repetition automatically finishes as draw/threefold.
    s3 = svc.create_seek(a, {"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "color": "w"})
    m3 = svc.accept_seek(b, s3["id"])
    for mover, uci in [
        (a, "g1f3"), (b, "g8f6"), (a, "f3g1"), (b, "f6g8"),
        (a, "g1f3"), (b, "g8f6"), (a, "f3g1"), (b, "f6g8"),
    ]:
        svc.submit_move(mover, m3["id"], uci)
    assert svc.get_match(m3["id"])["status"] == "finished"
    assert svc.get_match(m3["id"])["result"] == {"kind": "draw", "reason": "threefold"}

    # Finished cache eviction caps RAM while evicted match remains readable from SQL.
    svc.resign(a, m2["id"])
    assert len([r for r in svc._records.values() if r["match"]["status"] == "finished"]) <= 2
    assert svc.get_match(m["id"]) is not None
    svc.store.close()


# ---------------------------------------------------------------------------
# 5. Billing webhook ordering, multi-sub protection, concurrent TOCTOU, items fallback, body cap (#10.5, #10.16)
# ---------------------------------------------------------------------------

def test_billing_webhook_ordering_multi_sub_and_items_period_end(tmp_path):
    store = BillingStore(f"sqlite:///{tmp_path}/billing.db")
    svc = BillingService(store)
    now = int(time.time())

    # Newer canceled event arrives first (created = now + 20).
    cancel_evt = make_billing_event("evt_cancel", kind="customer.subscription.deleted", status="canceled", user="u1", period=now + 3600)
    cancel_evt["created"] = now + 20
    assert svc.apply_event(cancel_evt) is True
    assert svc.is_entitled("u1") is False

    # Stale older active event arrives later (created = now + 10) -> must NOT revive canceled access!
    stale_active = make_billing_event("evt_stale", kind="customer.subscription.updated", status="active", user="u1", period=now + 3600)
    stale_active["created"] = now + 10
    assert svc.apply_event(stale_active) is False
    assert svc.is_entitled("u1") is False

    # User creates new active sub_2 (using Stripe basil items.data[0].current_period_end fallback).
    sub2_evt = make_billing_event("evt_sub2", kind="customer.subscription.created", status="active", user="u1", period=now + 7200)
    sub2_evt["created"] = now + 30
    sub2_evt["data"]["object"]["id"] = "sub_2"
    sub2_evt["data"]["object"].pop("current_period_end")
    sub2_evt["data"]["object"]["items"]["data"][0]["current_period_end"] = now + 7200
    assert svc.apply_event(sub2_evt) is True
    assert svc.is_entitled("u1") is True

    # Delayed deleted event for old sub_1 with newer timestamp must NOT clobber active sub_2!
    old_sub_deleted = make_billing_event("evt_old_del", kind="customer.subscription.deleted", status="canceled", user="u1", period=now + 3600)
    old_sub_deleted["created"] = now + 40
    old_sub_deleted["data"]["object"]["id"] = "sub_1"
    assert svc.apply_event(old_sub_deleted) is False
    assert svc.is_entitled("u1") is True

    # Concurrent duplicate webhook delivery never raises IntegrityError.
    dup_evt = make_billing_event("evt_race", kind="customer.subscription.updated", status="active", user="u2", period=now + 3600)
    dup_evt["data"]["object"]["id"] = "sub_u2"
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        outcomes = list(pool.map(lambda _: svc.apply_event(dup_evt), range(4)))
    assert outcomes.count(True) == 1
    assert outcomes.count(False) == 3
    store.close()


def test_billing_webhook_body_limit_and_duplicate_checkout_409_and_introspection(tmp_path, monkeypatch):
    class StubStripe(StripeProvider):
        async def _request(self, path, fields):
            return {"url": "https://checkout.stripe.test/session"}

    provider = StubStripe(
        secret_key="sk_test", price_id="price_1", webhook_secret="whsec_test",
        success_url="https://app.test/s", cancel_url="https://app.test/c", portal_return_url="https://app.test/p",
    )
    svc = BillingService(BillingStore(f"sqlite:///{tmp_path}/b.db"), provider)
    monkeypatch.setattr(ra.billing, "billing_service", svc)

    # Oversized webhook body (> 1 MiB) rejected with 413 before HMAC processing.
    huge = client.post("/api/billing/webhook", content=b"x" * (1024 * 1024 + 64))
    assert huge.status_code == 413

    # Unhandled Stripe event returns 200 processed:false (not 400).
    unhandled = make_billing_event("evt_inv", kind="invoice.paid", user="alice")
    raw_body = json.dumps(unhandled).encode()
    ts = int(time.time())
    sig = hmac.new(b"whsec_test", f"{ts}.".encode() + raw_body, hashlib.sha256).hexdigest()
    resp = client.post("/api/billing/webhook", content=raw_body, headers={"Stripe-Signature": f"t={ts},v1={sig}"})
    assert resp.status_code == 200
    assert resp.json() == {"received": True, "processed": False}

    # OIDC introspection path works across _billing_denied, /api/play/seek (rated), and engine lock (#10.6).
    async def fake_introspect(token: str):
        if token == "opaque-alice":
            return {"active": True, "sub": "alice", "name": "Alice"}
        return None

    monkeypatch.setattr(ra, "OIDC_JWKS_URI", "")
    monkeypatch.setattr(ra, "OIDC_INTROSPECTION_URI", "https://idp.test/introspect")
    monkeypatch.setattr(ra, "_introspect_token", fake_introspect)
    monkeypatch.setenv("BILLING_ENFORCE", "1")

    # Unpaid opaque-token user gets 402.
    r402 = client.post("/api/analysis/start", json={"engineId": "mock", "depth": 1}, headers={"Authorization": "Bearer opaque-alice"})
    assert r402.status_code == 402

    # Subscribe alice -> paid analysis succeeds, duplicate checkout gets 409.
    svc.apply_event(make_billing_event("evt_a", user="alice"))
    r409 = client.post("/api/billing/checkout", headers={"Authorization": "Bearer opaque-alice"})
    assert r409.status_code == 409
    assert r409.json()["code"] == "already_subscribed"

    # Opaque-token user can create rated seek, and once paired gets rated_engine_lock.
    seek = client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "rated": True},
        headers={"Authorization": "Bearer opaque-alice"},
    )
    assert seek.status_code == 200
    svc.store.close()


# ---------------------------------------------------------------------------
# 6. Migrations percent-encoded password, multi-DB, CORS headers, multi-hop XFF, prod readiness (#10.14, #10.20, #25)
# ---------------------------------------------------------------------------

def test_migrations_percent_encoded_url_and_multi_db(tmp_path, monkeypatch, capsys):
    from alembic import command
    from alembic.config import Config

    # Offline PostgreSQL SQL with percent-encoded password (%40) must NOT crash ConfigParser!
    url_pct = "postgresql+psycopg://scidb:p%40ss%2Fword@localhost:5432/scidb"
    monkeypatch.setenv("DATABASE_URL", url_pct)
    cfg = Config()
    cfg.set_main_option("script_location", "db/migrations")
    cfg.set_main_option("sqlalchemy.url", url_pct.replace("%", "%%"))
    command.upgrade(cfg, "base:head", sql=True)
    out = capsys.readouterr().out
    assert "ix_play_matches_black_id" in out
    assert "last_event_created" in out

    # Explicit target URL passed to run_migrations() is NOT overridden by ambient DATABASE_URL.
    db_a = f"sqlite:///{tmp_path}/db_a.db"
    db_b = f"sqlite:///{tmp_path}/db_b.db"
    monkeypatch.setenv("DATABASE_URL", db_a)
    run_migrations(db_b)
    import sqlalchemy as sa
    eng_b = sa.create_engine(db_b)
    try:
        with eng_b.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0009_puzzle_scale_indexes"
    finally:
        eng_b.dispose()

    # configured_database_urls deduplicates shared DBs and preserves distinct play/billing DBs.
    urls = configured_database_urls({
        "DATABASE_URL": "postgresql://u:p@host:5432/main",
        "PLAY_DATABASE_URL": "postgresql+psycopg2://u:p@host:5432/main",
        "BILLING_DATABASE_URL": "postgresql+psycopg2://u:p@host:5432/billing",
    })
    assert len(urls) == 2


def test_cors_guest_token_header_multihop_proxy_and_prod_readiness(monkeypatch):
    cors = config.cors_settings()
    assert "X-Play-Guest-Token" in cors["allow_headers"]
    assert "X-Play-Guest-Token" in cors["expose_headers"]

    # 2 trusted hops (e.g. Cloudflare + nginx): client IP extracted accurately, spoofed left entry ignored.
    ip = security.client_ip("172.18.0.5", "9.9.9.9, 198.51.100.7, 104.21.84.9", trust_hops=2)
    assert ip == "198.51.100.7"

    # In production, mock engine / disabled tclBridge / disabled playStore fails /api/health/ready with 503.
    monkeypatch.setattr(config, "SCIDB_ENV", "production")

    async def degraded_checks():
        return {
            "store": "ok", "redis": "ok", "s3": "disabled",
            "playStore": "ok", "billingStore": "ok",
            "tclBridge": "active", "engine": "mock",
        }

    monkeypatch.setattr(ra, "_ready_checks", degraded_checks)
    resp = client.get("/api/health/ready")
    assert resp.status_code == 503
    assert resp.json()["status"] == "degraded"


# ---------------------------------------------------------------------------
# 7. WS cross-thread FIFO ordering: match.paired -> immediate match.move (#32)
# ---------------------------------------------------------------------------

def test_ws_match_paired_then_immediate_move_fifo_no_drop():
    """Verify match.move emitted on a worker thread right after match.paired (or rematch)
    is never dropped even when the event loop has not processed _bind_match_socket yet."""
    import threading
    from types import SimpleNamespace

    class StubWebSocket:
        def __init__(self) -> None:
            self.headers: dict[str, str] = {}
            self.client = SimpleNamespace(host="127.0.0.1")
            self.sent: list[dict] = []
            self.seek_list_sent = asyncio.Event()
            self._disconnect = asyncio.Event()
            self.closed_code: int | None = None

        async def accept(self) -> None:
            pass

        async def send_json(self, data: dict) -> None:
            self.sent.append(data)
            if data.get("type") == "seek.list":
                self.seek_list_sent.set()

        async def receive_text(self) -> str:
            await self._disconnect.wait()
            raise WebSocketDisconnect(code=1000)

        async def close(self, code: int = 1000) -> None:
            self.closed_code = code

    async def scenario() -> None:
        user_a = {"id": "guest-fifo-a", "name": "Guest A", "rating": 1500}
        user_b = {"id": "guest-fifo-b", "name": "Guest B", "rating": 1500}
        ticket = play_routes.issue_ws_ticket(user_a, is_guest=True)
        ws = StubWebSocket()

        ws_task = asyncio.create_task(play_ws.ws_play(ws, ticket=ticket))
        try:
            await asyncio.wait_for(ws.seek_list_sent.wait(), timeout=2.0)

            # Create a seek for A while A is already connected and not yet in a match.
            seek = play_service.create_seek(
                user_a,
                {
                    "timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0},
                    "rated": False,
                    "color": "w",
                },
            )

            # Emit match.paired AND match.move back-to-back on a worker thread while
            # blocking the event-loop thread via join() so NO call_soon_threadsafe
            # callbacks can execute in between.
            ids: dict[str, str] = {}

            def worker_pair_and_move() -> None:
                m1 = play_service.accept_seek(user_b, seek["id"])
                ids["m1"] = m1["id"]
                play_service.submit_move(user_a, m1["id"], "e2e4")
                # Unrelated match event must still be ignored.
                play_service._emit({"type": "match.move", "matchId": "unrelated-match", "move": {"san": "d4"}})

            t1 = threading.Thread(target=worker_pair_and_move)
            t1.start()
            t1.join()

            # Yield to let queued FIFO callbacks and their send tasks complete.
            for _ in range(5):
                await asyncio.sleep(0)

            m1_id = ids["m1"]
            paired_idx = next(
                (i for i, e in enumerate(ws.sent) if e.get("type") == "match.paired" and e["match"]["id"] == m1_id),
                None,
            )
            move_idx = next(
                (i for i, e in enumerate(ws.sent) if e.get("type") == "match.move" and e.get("matchId") == m1_id),
                None,
            )
            assert paired_idx is not None, f"missing match.paired in {ws.sent}"
            assert move_idx is not None, f"match.move dropped in race! got {ws.sent}"
            assert paired_idx < move_idx
            assert not any(e.get("matchId") == "unrelated-match" for e in ws.sent)
            assert ws in play_ws._match_sockets.get(m1_id, set())

            # Now test the same back-to-back race across a rematch transition (m1 -> m2).
            play_service.resign(user_a, m1_id)
            play_service.offer(user_a, m1_id, "rematch")

            def worker_rematch_and_move() -> None:
                play_service.respond_offer(user_b, m1_id, True)
                m2_id_local = play_service.find_active_match_for_user(user_a["id"])
                assert m2_id_local is not None and m2_id_local != m1_id
                m2 = play_service.get_match(m2_id_local)
                assert m2 is not None
                ids["m2"] = m2["id"]
                white_user = user_a if m2["white"]["id"] == user_a["id"] else user_b
                play_service.submit_move(white_user, m2["id"], "d2d4")
                # Event for the old match after rematch must be filtered out once m2 binds.
                play_service._emit({"type": "match.chat", "matchId": m1_id, "text": "stale"})

            t2 = threading.Thread(target=worker_rematch_and_move)
            t2.start()
            t2.join()

            for _ in range(5):
                await asyncio.sleep(0)

            m2_id = ids["m2"]
            rematch_paired_idx = next(
                (i for i, e in enumerate(ws.sent) if e.get("type") == "match.paired" and e["match"]["id"] == m2_id),
                None,
            )
            rematch_move_idx = next(
                (i for i, e in enumerate(ws.sent) if e.get("type") == "match.move" and e.get("matchId") == m2_id),
                None,
            )
            assert rematch_paired_idx is not None
            assert rematch_move_idx is not None, f"rematch match.move dropped! got {ws.sent}"
            assert rematch_paired_idx < rematch_move_idx
            assert not any(e.get("type") == "match.chat" and e.get("matchId") == m1_id for e in ws.sent)
            assert m1_id not in play_ws._match_sockets
            assert ws in play_ws._match_sockets.get(m2_id, set())

            # Disconnect and verify late _dispatch_play_event cannot re-bind _match_sockets.
            ws._disconnect.set()
            await asyncio.wait_for(ws_task, timeout=2.0)
            assert m2_id not in play_ws._match_sockets

            closed_active = {"id": None, "closed": True}
            play_ws._dispatch_play_event(
                asyncio.get_running_loop(),
                closed_active,
                user_a["id"],
                ws,
                {
                    "type": "match.paired",
                    "match": {"id": "ghost-match", "white": user_a, "black": user_b},
                },
            )
            assert "ghost-match" not in play_ws._match_sockets
        finally:
            if not ws_task.done():
                ws._disconnect.set()
                try:
                    await asyncio.wait_for(ws_task, timeout=2.0)
                except Exception:
                    ws_task.cancel()
            await play_ws.stop_clock_loop()

    asyncio.run(scenario())


# ---------------------------------------------------------------------------
# 8. Fail-closed SCIDB_PUBLIC_BETA=1 mode (#42)
# ---------------------------------------------------------------------------

def test_public_beta_startup_validation_and_fail_closed(tmp_path, monkeypatch):
    fake_interp = tmp_path / "tkchesswiz"
    fake_interp.write_text("#!/bin/sh\nexit 0\n")
    fake_interp.chmod(0o755)
    fake_sf = tmp_path / "stockfish"
    fake_sf.write_text("#!/bin/sh\nexit 0\n")
    fake_sf.chmod(0o755)
    fake_bridge = tmp_path / "tcl_bridge_real.tcl"
    fake_bridge.write_text("# bridge\n")

    base_env = {
        "SCIDB_ENV": "production",
        "SCIDB_PUBLIC_BETA": "1",
        "BILLING_ENFORCE": "0",
        "SCIDB_ALLOW_INSECURE_DEV_AUTH": "0",
        "SCIDB_GUEST_SECRET": "a-strong-random-guest-secret-for-beta",
        "SCIDB_ALLOWED_ORIGINS": "https://play.chesswizapp.com",
        "DATABASE_URL": "postgresql://scidb:pw@postgres:5432/scidb",
        "PLAY_DATABASE_URL": "postgresql+psycopg2://scidb:pw@postgres:5432/scidb",
        "BILLING_DATABASE_URL": "postgresql+psycopg2://scidb:pw@postgres:5432/scidb",
        "TCL_INTERP": str(fake_interp),
        "TCL_BRIDGE_PATH": str(fake_bridge),
        "STOCKFISH_PATH": str(fake_sf),
    }

    # Valid public-beta production config passes without OIDC.
    assert config.Settings.from_env(base_env).validate_for_production() == []
    monkeypatch.setattr(config, "SCIDB_ENV", "production")
    monkeypatch.setattr(config, "OIDC_JWKS_URI", "")
    monkeypatch.setattr(config, "OIDC_INTROSPECTION_URI", "")
    for k, v in base_env.items():
        monkeypatch.setenv(k, v)
    security.validate_security_config()

    # Without SCIDB_PUBLIC_BETA=1, missing OIDC still fails closed.
    non_beta = dict(base_env, SCIDB_PUBLIC_BETA="0")
    assert any("OIDC" in p for p in config.Settings.from_env(non_beta).validate_for_production())

    # Fail closed if BILLING_ENFORCE=1 in public beta.
    bad_billing = dict(base_env, BILLING_ENFORCE="1")
    assert any("BILLING_ENFORCE" in p for p in config.Settings.from_env(bad_billing).validate_for_production())
    monkeypatch.setenv("BILLING_ENFORCE", "1")
    with pytest.raises(security.SecurityConfigError, match="BILLING_ENFORCE"):
        security.validate_security_config()
    monkeypatch.setenv("BILLING_ENFORCE", "0")

    # Fail closed if SCIDB_ALLOW_INSECURE_DEV_AUTH=1 in public beta.
    bad_dev = dict(base_env, SCIDB_ALLOW_INSECURE_DEV_AUTH="1")
    assert any("SCIDB_ALLOW_INSECURE_DEV_AUTH" in p for p in config.Settings.from_env(bad_dev).validate_for_production())
    monkeypatch.setenv("SCIDB_ALLOW_INSECURE_DEV_AUTH", "1")
    with pytest.raises(security.SecurityConfigError, match="SCIDB_ALLOW_INSECURE_DEV_AUTH"):
        security.validate_security_config()
    monkeypatch.setenv("SCIDB_ALLOW_INSECURE_DEV_AUTH", "0")

    # Fail closed if SCIDB_GUEST_SECRET is missing in public beta.
    bad_guest = dict(base_env, SCIDB_GUEST_SECRET="")
    assert any("SCIDB_GUEST_SECRET" in p for p in config.Settings.from_env(bad_guest).validate_for_production())
    monkeypatch.setenv("SCIDB_GUEST_SECRET", "")
    with pytest.raises(security.SecurityConfigError, match="SCIDB_GUEST_SECRET"):
        security.validate_security_config()
    monkeypatch.setenv("SCIDB_GUEST_SECRET", base_env["SCIDB_GUEST_SECRET"])

    # Standard production gates remain strictly enforced in public beta.
    for overrides, needle in [
        ({"SCIDB_ALLOWED_ORIGINS": "*"}, "wildcard"),
        ({"DATABASE_URL": ""}, "DATABASE_URL"),
        ({"PLAY_DATABASE_URL": ""}, "PLAY_DATABASE_URL"),
        ({"BILLING_DATABASE_URL": ""}, "BILLING_DATABASE_URL"),
        ({"STOCKFISH_PATH": str(tmp_path / "missing-sf")}, "STOCKFISH_PATH"),
        ({"TCL_INTERP": str(tmp_path / "missing-tk")}, "TCL_INTERP"),
        ({"TCL_BRIDGE_PATH": str(tmp_path / "missing.tcl")}, "TCL_BRIDGE_PATH"),
    ]:
        problems = config.Settings.from_env(dict(base_env, **overrides)).validate_for_production()
        assert any(needle in p for p in problems), f"expected {needle} error in {problems}"


def test_public_beta_route_policy_ws_origin_and_proxy_hops(tmp_path, monkeypatch):
    monkeypatch.setattr(config, "SCIDB_ENV", "production")
    monkeypatch.setattr(ra, "OIDC_JWKS_URI", "")
    monkeypatch.setattr(ra, "OIDC_INTROSPECTION_URI", "")
    monkeypatch.setenv("SCIDB_PUBLIC_BETA", "1")
    monkeypatch.setenv("SCIDB_GUEST_SECRET", "beta-guest-secret-value")
    monkeypatch.setenv("SCIDB_ALLOWED_ORIGINS", "https://play.chesswizapp.com")
    monkeypatch.setenv("SCIDB_TRUST_PROXY_HOPS", "2")
    monkeypatch.setenv("BILLING_ENFORCE", "0")

    # Free read/study routes work without OIDC.
    assert client.get("/api/databases").status_code == 200
    assert client.get("/api/databases/masters/games").status_code == 200
    assert client.get("/api/games/g-001").status_code == 200
    assert client.get("/api/games/g-001/pgn").status_code in (200, 404)
    assert client.get("/api/eco").status_code == 200
    assert client.get("/api/workspace").status_code == 200
    assert client.post("/api/tree/query", json={"moves": []}).status_code == 200
    assert client.post("/api/opening-info", json={"moves": []}).status_code == 200
    assert client.get("/api/analysis/does-not-exist").status_code == 404
    assert client.post("/api/analysis/does-not-exist/stop").status_code == 200

    # Production /api/engines omits mock, and /api/analysis/start refuses mock fallback (503).
    engines = client.get("/api/engines")
    assert engines.status_code == 200
    assert all(e["engineId"] != "mock" for e in engines.json())
    assert client.post("/api/analysis/start", json={"engineId": "mock", "depth": 1}).status_code == 503

    # Real engine path allowed + per-IP rate limiting respects SCIDB_TRUST_PROXY_HOPS=2.
    fake_sf = tmp_path / "stockfish"
    fake_sf.write_text("#!/bin/sh\nexit 0\n")
    fake_sf.chmod(0o755)
    monkeypatch.setattr(ra, "STOCKFISH_PATH", str(fake_sf))
    monkeypatch.setitem(ra._RATE_LIMIT_MAX_REQUESTS, "/api/analysis/start", 1)

    async def noop_real_analysis(job_id, *_args, **_kwargs):
        job = await ra.store.get_analysis(job_id)
        if job:
            job["status"] = "complete"
            await ra.store.set_analysis(job_id, job)

    monkeypatch.setattr(ra, "_run_real_analysis", noop_real_analysis)
    xff_user1 = {"X-Forwarded-For": "9.9.9.9, 203.0.113.42, 172.18.0.2"}
    xff_user2 = {"X-Forwarded-For": "9.9.9.9, 198.51.100.77, 172.18.0.2"}
    r_ok1 = client.post("/api/analysis/start", json={"engineId": "stockfish", "depth": 8}, headers=xff_user1)
    assert r_ok1.status_code == 200
    # Same real client IP (203.0.113.42) hits 429 even if attacker spoofs left-most XFF entry.
    r_429 = client.post(
        "/api/analysis/start",
        json={"engineId": "stockfish", "depth": 8},
        headers={"X-Forwarded-For": "8.8.8.8, 203.0.113.42, 172.18.0.2"},
    )
    assert r_429.status_code == 429
    # Different real client IP behind the same 2 proxy hops gets its own bucket.
    r_ok2 = client.post("/api/analysis/start", json={"engineId": "stockfish", "depth": 8}, headers=xff_user2)
    assert r_ok2.status_code == 200

    # All mutating DB/game/search/job/billing routes remain strictly 401 locked without OIDC.
    for method, path, kwargs in [
        ("POST", "/api/databases", {"json": {"name": "X", "format": "PGN"}}),
        ("POST", "/api/databases/masters/import-pgn", {"json": {"pgn": "1. e4 e5 *"}}),
        ("POST", "/api/databases/masters/convert", {"json": {"targetFormat": "SCI"}}),
        ("POST", "/api/databases/masters/export", {"json": {"format": "PGN"}}),
        ("PATCH", "/api/games/g-001", {"json": {"headers": {"White": "Evil"}}}),
        ("POST", "/api/games/g-001/variations", {"json": {"parentMoveId": "m-1", "moves": []}}),
        ("POST", "/api/games/g-001/moves/m-1/comments", {"json": {"text": "hi"}}),
        ("POST", "/api/searches", {"json": {"type": "advanced", "query": {}}}),
        ("DELETE", "/api/jobs/job-1", {}),
        ("POST", "/api/jobs/job-1/cancel", {}),
        ("GET", "/api/billing/status", {}),
        ("POST", "/api/billing/checkout", {}),
        ("POST", "/api/billing/portal", {}),
    ]:
        resp = client.request(method, path, **kwargs)
        assert resp.status_code == 401, f"{method} {path} must stay 401 in public beta, got {resp.status_code}"

    # Signed guest can play casual games, but rated seeks (403) and archiving (401) stay locked.
    g = client.post("/api/play/guest")
    assert g.status_code == 200
    gtok = g.json()["guestToken"]
    rated_seek = client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "rated": True},
        headers={"X-Play-Guest-Token": gtok},
    )
    assert rated_seek.status_code == 403
    archive_resp = client.post(
        "/api/play/match/match-does-not-exist/archive",
        json={"databaseId": "db-1"},
        headers={"X-Play-Guest-Token": gtok},
    )
    assert archive_resp.status_code == 401

    # WebSockets /api/ws/events & /api/ws/analysis/* work in public beta ONLY for allowed Origin.
    with pytest.raises(WebSocketDisconnect) as exc:
        with client.websocket_connect("/api/ws/events", headers={"Origin": "https://evil.example"}):
            pass
    assert exc.value.code == 4403

    with client.websocket_connect("/api/ws/events", headers={"Origin": "https://play.chesswizapp.com"}) as ws:
        assert ws is not None
    with client.websocket_connect("/api/ws/analysis/job-1", headers={"Origin": "https://play.chesswizapp.com"}) as ws:
        assert ws is not None

    # /api/health/ready remains strict in production even when SCIDB_PUBLIC_BETA=1.
    async def degraded_checks():
        return {
            "store": "ok", "redis": "ok", "s3": "disabled",
            "playStore": "ok", "billingStore": "ok",
            "tclBridge": "disabled", "engine": "available",
        }

    monkeypatch.setattr(ra, "_ready_checks", degraded_checks)
    ready = client.get("/api/health/ready")
    assert ready.status_code == 503
    assert ready.json()["status"] == "degraded"


# ---------------------------------------------------------------------------
# 9. Container runtime hardening: greenlet, store.ping(), RLIMIT_FSIZE, worker crash (#54)
# ---------------------------------------------------------------------------

def test_prod_requirements_greenlet_and_sandbox_fsize(monkeypatch):
    from pathlib import Path
    from engines import sandbox

    req_text = (Path(__file__).resolve().parent.parent / "requirements.prod.txt").read_text(encoding="utf-8")
    assert "sqlalchemy[asyncio]" in req_text

    assert sandbox.DEFAULT_FSIZE_MB >= 256
    monkeypatch.delenv("SCIDB_ENGINE_FSIZE_MB", raising=False)
    assert ra._build_engine_sandbox_config().fsize_mb == sandbox.DEFAULT_FSIZE_MB
    monkeypatch.setenv("SCIDB_ENGINE_FSIZE_MB", "384")
    assert ra._build_engine_sandbox_config().fsize_mb == 384


def test_postgres_store_ping_surfaces_error_in_ready_probe(monkeypatch):
    from db.store import PostgresStore

    pg = PostgresStore("postgresql+asyncpg://scidb:pw@127.0.0.1:1/scidb")

    async def broken_ready():
        raise ImportError("greenlet missing")

    monkeypatch.setattr(pg, "_ensure_ready", broken_ready)
    # list_jobs falls back to memory, but ping() MUST fail rather than masking DB failure.
    assert asyncio.run(pg.list_jobs()) == []
    with pytest.raises(ImportError, match="greenlet missing"):
        asyncio.run(pg.ping())

    monkeypatch.setattr(ra, "store", pg)
    resp = client.get("/api/health/ready")
    assert resp.status_code == 503
    assert resp.json()["components"]["store"] == "error"


def test_run_real_analysis_handles_worker_crash_early_exit_and_fast_complete(tmp_path, monkeypatch):
    import engines.stockfish_worker as sw

    fake_engine = tmp_path / "stockfish"
    fake_engine.write_text("#!/bin/sh\nexit 0\n")
    fake_engine.chmod(0o755)
    monkeypatch.setattr(ra, "ENGINE_ALLOWLIST", [str(fake_engine)])

    async def run_case(mode: str) -> tuple[dict, list[dict]]:
        published: list[dict] = []

        class FakeWorker:
            def __init__(self, *_a, **_kw):
                pass

            async def start(self, _fen, *, depth, multi_pv, queue):
                if mode == "crash":
                    raise ConnectionResetError("SIGXFSZ")
                if mode == "early_exit":
                    return
                if mode == "fast_complete":
                    await queue.put({"type": "analysis.update", "depth": 1, "nodes": 100, "nps": 1000, "lines": [{"pv": "e2e4", "eval": "+0.30", "depth": 1}]})
                    await queue.put({"type": "analysis.complete", "depth": 2, "nodes": 250, "nps": 2000, "lines": [{"pv": "e2e4 e7e5", "eval": "+0.25", "depth": 2}]})

            async def stop(self):
                pass

            async def quit(self):
                pass

        monkeypatch.setattr(sw, "UciWorker", FakeWorker)
        job_id = f"analysis-{mode}"
        await ra.store.set_analysis(job_id, {
            "jobId": job_id,
            "status": "running",
            "fen": "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
            "depth": 0,
            "multiPv": 1,
            "lines": [],
            "nodes": 0,
            "nps": 0,
            "engineId": "stockfish",
        })
        q: asyncio.Queue = asyncio.Queue()
        ra._ANALYSIS_SUBSCRIBERS.setdefault(job_id, []).append(q)
        try:
            await ra._run_real_analysis(job_id, str(fake_engine), "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", 2, 1)
            while not q.empty():
                published.append(q.get_nowait())
            final = await ra.store.get_analysis(job_id)
            assert final is not None
            return final, published
        finally:
            ra._ANALYSIS_SUBSCRIBERS.pop(job_id, None)

    crash_job, crash_events = asyncio.run(run_case("crash"))
    assert crash_job["status"] == "error"
    assert "ConnectionResetError" in crash_job["error"]
    assert any(e.get("type") == "analysis.error" for e in crash_events)

    early_job, early_events = asyncio.run(run_case("early_exit"))
    assert early_job["status"] == "error"
    assert early_job["error"] == "engine-exited-unexpectedly"
    assert any(e.get("type") == "analysis.error" for e in early_events)

    ok_job, ok_events = asyncio.run(run_case("fast_complete"))
    assert ok_job["status"] == "complete"
    assert ok_job["depth"] == 2
    assert ok_job["lines"] == [{"pv": "e2e4 e7e5", "eval": "+0.25", "depth": 2}]
    assert any(e.get("type") == "analysis.complete" for e in ok_events)


# ---------------------------------------------------------------------------
# 10. Explorer GET/POST endpoints, TTL dict non-shadowing, play_rules FEN (#56)
# ---------------------------------------------------------------------------

def test_explorer_get_post_endpoints_cache_ttl_and_no_python_chess(monkeypatch):
    import httpx2 as httpx

    assert isinstance(ra._EXPLORER_CACHE_TTL, dict)
    assert ra._EXPLORER_CACHE_TTL["masters"] == 3600.0
    assert ra._POST_EXPLORER_CACHE_TTL == 60.0

    # Clear explorer cache entries before testing.
    asyncio.run(ra.get_cache().clear_prefix("explorer"))

    sample_upstream = {
        "white": 120,
        "draws": 40,
        "black": 60,
        "moves": [
            {"uci": "c7c5", "san": "c5", "white": 70, "draws": 20, "black": 30, "averageRating": 2150},
            {"uci": "e7e5", "san": "e5", "white": 50, "draws": 20, "black": 30, "averageRating": 2100},
        ],
        "opening": {"eco": "A10", "name": "English Opening"},
    }

    class FakeResp:
        def __init__(self, status_code: int, payload: dict):
            self.status_code = status_code
            self._payload = payload

        def json(self):
            return self._payload

    calls: list[str] = []

    class FakeHttpClient:
        async def get(self, url: str, headers: dict | None = None):
            calls.append(url)
            return FakeResp(200, sample_upstream)

    monkeypatch.setattr(ra, "get_http_client", lambda: FakeHttpClient())

    # GET /api/explorer/masters caches using _EXPLORER_CACHE_TTL dict (no float.get crash).
    g = client.get("/api/explorer/masters?play=e2e4")
    assert g.status_code == 200
    assert g.json()["white"] == 120

    # POST /api/explorer returns 200 and computes FEN via play_rules (no python-chess needed).
    p = client.post("/api/explorer", json={"moves": [{"uci": "e2e4"}, {"uci": "c7c5"}], "source": "lichess"})
    assert p.status_code == 200
    body = p.json()
    assert body["white"] == 120
    assert body["turn"] == "w"
    assert body["fen"].startswith("rnbqkbnr/pp1ppppp/8/2p5/4P3/8/PPPP1PPP/RNBQKBNR w KQkq")
    assert len(body["moves"]) == 2

    # POST /api/explorer/elo returns 200 with 4 rating segments.
    elo = client.post("/api/explorer/elo", json={"moves": [{"uci": "e2e4"}]})
    assert elo.status_code == 200
    segs = elo.json()
    assert len(segs) == 4
    assert segs[0]["data"]["white"] == 120
    assert segs[0]["data"]["turn"] == "b"

    # POST /api/explorer/historical returns 200 with summed totalGames + yearlyData.
    hist = client.post("/api/explorer/historical", json={"moves": [{"uci": "e2e4"}]})
    assert hist.status_code == 200
    assert hist.json()["totalGames"] == 220
    assert len(hist.json()["yearlyData"]) == 11

    # POST /api/opening-info for a move not in _lookup_eco falls through to Lichess dict cleanly.
    info = client.post("/api/opening-info", json={"moves": [{"uci": "c2c4"}]})
    assert info.status_code == 200
    assert info.json() == {"eco": "A10", "name": "English Opening"}

    # Upstream network error degrades gracefully to 200 fallback (never 500).
    asyncio.run(ra.get_cache().clear_prefix("explorer"))

    class FailingHttpClient:
        async def get(self, url: str, headers: dict | None = None):
            raise httpx.ConnectError("offline")

    monkeypatch.setattr(ra, "get_http_client", lambda: FailingHttpClient())
    p_err = client.post("/api/explorer", json={"moves": [{"uci": "b1c3"}]})
    assert p_err.status_code == 200
    assert p_err.json()["moves"] == []
    elo_err = client.post("/api/explorer/elo", json={"moves": [{"uci": "b1c3"}]})
    assert elo_err.status_code == 200
    assert len(elo_err.json()) == 4
