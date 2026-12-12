"""Phase 1 Lichess ICS backend play tests.

Covers:
  - Alembic 0005_phase1_ics upgrade/downgrade on SQLite & offline Postgres SQL
  - PlayStateStore challenge & game-review persistence
  - Cloud-only jev_client (moderate_chat, pick_key_moments) with zero network
  - Quick Pairing Pool (auto-match, bucket isolation, guest rated 403, WS paired)
  - Direct Friend Challenge links (create, get, accept, cancel, 15-min TTL, persistence)
  - AI match creation, hooks, and auto-takeback / auto-rematch
  - Takeback (1-ply, 2-ply, decline, rated rejection, clock/FEN restoration)
  - Give +15s (opponent clock increment, max 10 grants, WS match.clock)
  - Match chat moderation (rules + stubbed Jev over REST and WS)
  - PGN download endpoint with real ECO headers
  - Live Games, TV, and WebSocket spectator rooms (match.watch / match.unwatch)
  - Redis WS ticket store (fakeredis) + in-memory / error fallback
  - K+B vs K+B same-color vs opposite-color insufficient material draw
  - Pooled TclBridgePool concurrency & clean teardown
  - SCIDB_PUBLIC_BETA=1 route allowlist vs locked endpoints
"""

from __future__ import annotations

import asyncio
import os
import sys
import time
from typing import Any

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.environ.setdefault("SCIDB_ALLOW_INSECURE_DEV_AUTH", "1")

import pytest
from fastapi.testclient import TestClient

import config
import jev_client
import native_play
import play_routes
import play_rules
import play_ws
import runtime_adapter as ra
from db.play_state import PlayStateStore
from play_service import PlayService, START_FEN, play_service
from rating import RatingStore
from runtime_adapter import _rate_buckets, app

client = TestClient(app)

PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT_LOCATION = os.path.join(PROJECT_ROOT, "db", "migrations")


@pytest.fixture(autouse=True)
def _reset_state(monkeypatch):
    monkeypatch.delenv("TYPESAFE_API_KEY", raising=False)
    play_routes.configure_ws_ticket_store(redis_url="", redis_client=None)
    play_ws._spectator_sockets.clear()
    play_service.reset()
    _rate_buckets.clear()
    yield
    play_routes.configure_ws_ticket_store(redis_url="", redis_client=None)
    play_ws._spectator_sockets.clear()
    play_service.reset()
    _rate_buckets.clear()


def _new_guest() -> tuple[str, str]:
    r = client.post("/api/play/guest")
    assert r.status_code == 200, r.text
    body = r.json()
    return body["guestId"], body["guestToken"]


def _ws_ticket(guest_token: str) -> str:
    r = client.post("/api/play/ws-ticket", headers={"X-Play-Guest-Token": guest_token})
    assert r.status_code == 200, r.text
    return r.json()["ticket"]


def _pair_casual(color: str = "w", base_seconds: int = 180, inc_seconds: int = 2):
    a_id, a_tok = _new_guest()
    b_id, b_tok = _new_guest()
    s = client.post(
        "/api/play/seek",
        json={
            "timeControl": {"kind": "blitz", "baseSeconds": base_seconds, "incrementSeconds": inc_seconds},
            "rated": False,
            "color": color,
        },
        headers={"X-Play-Guest-Token": a_tok},
    )
    assert s.status_code == 200, s.text
    m = client.post(
        f"/api/play/seek/{s.json()['id']}/accept",
        headers={"X-Play-Guest-Token": b_tok},
    )
    assert m.status_code == 200, m.text
    return m.json()["id"], a_id, a_tok, b_id, b_tok


def _recv_until(ws, target_type: str, max_msgs: int = 10) -> dict[str, Any]:
    seen = []
    for _ in range(max_msgs):
        msg = ws.receive_json()
        seen.append(msg)
        if msg.get("type") == target_type:
            return msg
    raise AssertionError(f"Did not receive {target_type!r}; saw: {seen}")


# ---------------------------------------------------------------------------
# 1. Alembic 0005_phase1_ics & PlayStateStore persistence
# ---------------------------------------------------------------------------


def test_alembic_0005_upgrade_downgrade_and_offline_sql(monkeypatch, tmp_path, capsys):
    alembic = pytest.importorskip("alembic")
    sa = pytest.importorskip("sqlalchemy")
    from alembic import command
    from alembic.config import Config

    def cfg_for(url: str) -> Config:
        cfg = Config()
        cfg.set_main_option("script_location", SCRIPT_LOCATION)
        cfg.set_main_option("sqlalchemy.url", url)
        return cfg

    # Offline PostgreSQL SQL includes both new Phase 1 tables & indexes.
    pg_url = "postgresql://user:pass@localhost/scidb"
    monkeypatch.setenv("DATABASE_URL", pg_url)
    command.upgrade(cfg_for(pg_url), "base:head", sql=True)
    sql_out = capsys.readouterr().out
    assert "CREATE TABLE play_challenges" in sql_out
    assert "CREATE TABLE play_game_reviews" in sql_out
    assert "ix_play_challenges_expires_at" in sql_out
    assert "ix_play_game_reviews_status" in sql_out

    # Online SQLite upgrade -> populate -> downgrade to 0004 -> re-upgrade.
    db_url = f"sqlite:///{tmp_path}/phase1.db"
    monkeypatch.setenv("DATABASE_URL", db_url)
    cfg = cfg_for(db_url)
    command.upgrade(cfg, "0004_billing")
    engine = sa.create_engine(db_url)
    try:
        with engine.begin() as conn:
            conn.execute(
                sa.text(
                    "INSERT INTO play_matches (id, status, white_id, black_id, payload) "
                    "VALUES ('m-keep', 'finished', 'w1', 'b1', '{}')"
                )
            )

        command.upgrade(cfg, "head")
        insp = sa.inspect(engine)
        tables = set(insp.get_table_names())
        assert {"play_challenges", "play_game_reviews"} <= tables
        rev_cols = {c["name"] for c in insp.get_columns("play_game_reviews")}
        assert {"match_id", "status", "payload_json", "updated_at"} <= rev_cols
        ch_cols = {c["name"] for c in insp.get_columns("play_challenges")}
        assert {"id", "challenger_id", "status", "payload", "expires_at", "created_at"} <= ch_cols

        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0009_puzzle_scale_indexes"

        command.downgrade(cfg, "0004_billing")
        tables_after = set(sa.inspect(engine).get_table_names())
        assert "play_challenges" not in tables_after
        assert "play_game_reviews" not in tables_after
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT id FROM play_matches WHERE id='m-keep'")).scalar_one() == "m-keep"

        command.upgrade(cfg, "head")
        assert {"play_challenges", "play_game_reviews"} <= set(sa.inspect(engine).get_table_names())
    finally:
        engine.dispose()


def test_play_state_store_challenges_and_game_reviews_roundtrip(tmp_path):
    url = f"sqlite:///{tmp_path}/store_phase1.db"
    store1 = PlayStateStore(url)
    try:
        svc1 = PlayService(store=store1, ratings=RatingStore(store1))
        ch = svc1.create_challenge(
            {"id": "u1", "name": "Alice", "rating": 1600},
            {"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 2}, "color": "white"},
        )
        store1.save_game_review(
            "match-rev1",
            "complete",
            {"whiteAccuracy": 91.5, "blackAccuracy": 84.2, "plies": []},
        )
        # Re-open fresh store + service to simulate process restart.
        store2 = PlayStateStore(url)
        try:
            loaded_ch = store2.load_challenges()
            assert ch["id"] in loaded_ch
            assert loaded_ch[ch["id"]]["challenger"]["id"] == "u1"

            rev = store2.get_game_review("match-rev1")
            assert rev is not None
            assert rev["status"] == "complete"
            assert rev["matchId"] == "match-rev1"
            assert rev["whiteAccuracy"] == 91.5

            svc2 = PlayService(store=store2, ratings=RatingStore(store2))
            restored_ch = svc2.get_challenge(ch["id"])
            assert restored_ch is not None
            assert restored_ch["status"] == "open"

            store2.delete_challenge(ch["id"])
            assert ch["id"] not in store2.load_challenges()
        finally:
            store2.close()
    finally:
        store1.close()


# ---------------------------------------------------------------------------
# 2. Cloud-only Jev Client (zero network)
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_jev_client_cloud_only_and_deterministic_fallbacks():
    assert jev_client.JEV_ENDPOINT == "https://api.typesafe.ai/v1/systemone"
    assert jev_client.JEV_MODEL == "jev-latest"

    # Unset key -> deterministic fallback with zero network calls.
    ok_res = await jev_client.moderate_chat("gg, well played!")
    assert ok_res["allowed"] is True
    assert ok_res["choice"] == "ok"
    assert ok_res["source"] == "rules"

    mild_res = await jev_client.moderate_chat("you play like a noob")
    assert mild_res["allowed"] is True
    assert mild_res["choice"] == "mild"
    assert mild_res["source"] == "rules"

    spam_res = await jev_client.moderate_chat("free crypto at https://scam.example/win")
    assert spam_res["allowed"] is False
    assert spam_res["choice"] == "spam_scam"
    assert spam_res["source"] == "rules"

    hate_res = await jev_client.moderate_chat("go kill yourself")
    assert hate_res["allowed"] is False
    assert hate_res["choice"] == "harassment_hate"
    assert hate_res["source"] == "rules"

    # Stubbed cloud Jev response above threshold (>= 0.70) overrides rules.
    captured: list[tuple[str, dict[str, Any]]] = []

    async def stub_block(url: str, payload: dict[str, Any], timeout: float) -> dict[str, Any]:
        captured.append((url, payload))
        return {
            "answers": {
                "moderation": {
                    "type": "choice",
                    "choice": "harassment_hate",
                    "confidence": 0.91,
                    "probabilities": {"ok": 0.03, "mild": 0.04, "harassment_hate": 0.91, "spam_scam": 0.02},
                }
            }
        }

    jev_res = await jev_client.moderate_chat("subtle personal insult", http_post=stub_block)
    assert jev_res["allowed"] is False
    assert jev_res["choice"] == "harassment_hate"
    assert jev_res["source"] == "jev"
    assert jev_res["confidence"] == pytest.approx(0.91)
    assert captured[0][0] == "https://api.typesafe.ai/v1/systemone"
    assert captured[0][1]["model"] == "jev-latest"
    assert len(captured[0][1]["state"]) <= jev_client.MAX_STATE_CHARS

    # Low confidence (< 0.70) abstains and falls back to rules.
    async def stub_abstain(_url: str, _payload: dict[str, Any], _timeout: float) -> dict[str, Any]:
        return {
            "answers": {
                "moderation": {
                    "type": "choice",
                    "choice": "harassment_hate",
                    "confidence": 0.55,
                }
            }
        }

    abstain_res = await jev_client.moderate_chat("nice knight fork", http_post=stub_abstain)
    assert abstain_res["allowed"] is True
    assert abstain_res["choice"] == "ok"
    assert abstain_res["source"] == "rules"

    # Transport error falls back cleanly without raising.
    async def stub_error(_url: str, _payload: dict[str, Any], _timeout: float) -> dict[str, Any]:
        raise TimeoutError("simulated timeout")

    err_res = await jev_client.moderate_chat("visit https://bad.example/x", http_post=stub_error)
    assert err_res["allowed"] is False
    assert err_res["choice"] == "spam_scam"
    assert err_res["source"] == "rules"


@pytest.mark.asyncio
async def test_jev_pick_key_moments_fallback_and_stub():
    candidates = [
        {"ply": 10, "san": "Nxe5", "classification": "Mistake", "wpLoss": 14.2, "cpLoss": 160, "bestMove": "d2d4"},
        {"ply": 22, "san": "Qh5", "classification": "Blunder", "wpLoss": 31.5, "cpLoss": 420, "bestMove": "e1g1"},
        {"ply": 30, "san": "Rf1", "classification": "Inaccuracy", "wpLoss": 8.0, "cpLoss": 90, "bestMove": "a1d1"},
        {"ply": 40, "san": "Kg2", "classification": "Blunder", "wpLoss": 25.0, "cpLoss": 310, "bestMove": "g1h1"},
    ]
    summary = {"whiteAccuracy": 76.4, "blackAccuracy": 88.1}

    # Deterministic fallback: top 3 by win-% drop (plies 22, 40, 10).
    fallback = await jev_client.pick_key_moments(summary, candidates, max_moments=3)
    assert [m["ply"] for m in fallback] == [22, 40, 10]
    assert fallback[0]["bestMove"] == "e1g1"
    assert all({"ply", "san", "reason", "bestMove"} <= set(m.keys()) for m in fallback)

    # Stubbed Jev promotes candidate c2 (ply 10) to primary coaching focus.
    async def stub_focus(_url: str, _payload: dict[str, Any], _timeout: float) -> dict[str, Any]:
        return {
            "answers": {
                "primary_moment": {
                    "type": "choice",
                    "choice": "c2",
                    "confidence": 0.86,
                    "probabilities": {"c0": 0.08, "c1": 0.04, "c2": 0.86, "c3": 0.02},
                }
            }
        }

    picked = await jev_client.pick_key_moments(summary, candidates, max_moments=3, http_post=stub_focus)
    assert picked[0]["ply"] == 10
    assert len(picked) == 3


# ---------------------------------------------------------------------------
# 3. Quick Pairing Pool
# ---------------------------------------------------------------------------


def test_quick_pairing_pool_auto_match_buckets_and_ws_broadcast():
    a_id, a_tok = _new_guest()
    b_id, b_tok = _new_guest()

    # Guests cannot join rated pool.
    r_rated = client.post(
        "/api/play/pool/join",
        json={"baseSeconds": 180, "incrementSeconds": 2, "rated": True, "variant": "standard"},
        headers={"X-Play-Guest-Token": a_tok},
    )
    assert r_rated.status_code == 403

    with client.websocket_connect(f"/api/ws/play?ticket={_ws_ticket(a_tok)}") as ws_a, \
         client.websocket_connect(f"/api/ws/play?ticket={_ws_ticket(b_tok)}") as ws_b:
        ws_a.receive_json()  # seek.list
        ws_b.receive_json()  # seek.list

        # Player A joins 3+2 casual -> waiting.
        j1 = client.post(
            "/api/play/pool/join",
            json={"baseSeconds": 180, "incrementSeconds": 2, "rated": False, "variant": "standard"},
            headers={"X-Play-Guest-Token": a_tok},
        )
        assert j1.status_code == 200
        assert j1.json()["status"] == "waiting"
        assert j1.json()["poolKey"] == "180+2:casual:standard"
        assert j1.json()["entryId"].startswith("pool-")

        # Player A re-joining same bucket never self-pairs.
        j1_dup = client.post(
            "/api/play/pool/join",
            json={"baseSeconds": 180, "incrementSeconds": 2, "rated": False, "variant": "standard"},
            headers={"X-Play-Guest-Token": a_tok},
        )
        assert j1_dup.status_code == 200
        assert j1_dup.json()["status"] == "waiting"

        # Player B joins a different bucket (5+0) -> waiting.
        j2_other = client.post(
            "/api/play/pool/join",
            json={"baseSeconds": 300, "incrementSeconds": 0, "rated": False, "variant": "standard"},
            headers={"X-Play-Guest-Token": b_tok},
        )
        assert j2_other.status_code == 200
        assert j2_other.json()["status"] == "waiting"

        # Player B switches to 3+2 -> atomic auto-match!
        j2_match = client.post(
            "/api/play/pool/join",
            json={"baseSeconds": 180, "incrementSeconds": 2, "rated": False, "variant": "standard"},
            headers={"X-Play-Guest-Token": b_tok},
        )
        assert j2_match.status_code == 200
        assert j2_match.json()["status"] == "paired"
        match = j2_match.json()["match"]
        assert {match["white"]["id"], match["black"]["id"]} == {a_id, b_id}

        paired_a = _recv_until(ws_a, "match.paired")
        paired_b = _recv_until(ws_b, "match.paired")
        assert paired_a["match"]["id"] == match["id"]
        assert paired_b["match"]["id"] == match["id"]

    # Pool leave removes waiting entry cleanly.
    c_id, c_tok = _new_guest()
    d_id, d_tok = _new_guest()
    assert client.post(
        "/api/play/pool/join",
        json={"baseSeconds": 60, "incrementSeconds": 0, "rated": False, "variant": "standard"},
        headers={"X-Play-Guest-Token": c_tok},
    ).json()["status"] == "waiting"
    leave = client.delete("/api/play/pool/leave", headers={"X-Play-Guest-Token": c_tok})
    assert leave.status_code == 200 and leave.json() == {"ok": True}
    # Next player in 60+0 now waits instead of pairing with C.
    assert client.post(
        "/api/play/pool/join",
        json={"baseSeconds": 60, "incrementSeconds": 0, "rated": False, "variant": "standard"},
        headers={"X-Play-Guest-Token": d_tok},
    ).json()["status"] == "waiting"


# ---------------------------------------------------------------------------
# 4. Direct Friend Challenge Links
# ---------------------------------------------------------------------------


def test_friend_challenge_lifecycle_ttl_and_ws():
    a_id, a_tok = _new_guest()
    b_id, b_tok = _new_guest()

    # Guest cannot create rated challenge.
    r_rated = client.post(
        "/api/play/challenge",
        json={
            "timeControl": {"kind": "rapid", "baseSeconds": 600, "incrementSeconds": 0},
            "variant": "standard",
            "color": "white",
            "rated": True,
        },
        headers={"X-Play-Guest-Token": a_tok},
    )
    assert r_rated.status_code == 403

    with client.websocket_connect(f"/api/ws/play?ticket={_ws_ticket(a_tok)}") as ws_a:
        ws_a.receive_json()  # seek.list

        created = client.post(
            "/api/play/challenge",
            json={
                "timeControl": {"kind": "rapid", "baseSeconds": 600, "incrementSeconds": 5},
                "variant": "standard",
                "color": "white",
                "rated": False,
            },
            headers={"X-Play-Guest-Token": a_tok},
        )
        assert created.status_code == 200, created.text
        ch = created.json()
        cid = ch["id"]
        assert ch["url"] == f"/challenge/{cid}"
        assert ch["status"] == "open"
        assert ch["expiresAt"] - ch["createdAt"] == 15 * 60 * 1000

        # Public GET works without credentials.
        fetched = client.get(f"/api/play/challenge/{cid}")
        assert fetched.status_code == 200
        assert fetched.json()["challenger"]["id"] == a_id

        # Cannot self-accept.
        self_acc = client.post(
            f"/api/play/challenge/{cid}/accept",
            headers={"X-Play-Guest-Token": a_tok},
        )
        assert self_acc.status_code == 400

        # Non-owner cannot cancel.
        bad_del = client.delete(
            f"/api/play/challenge/{cid}",
            headers={"X-Play-Guest-Token": b_tok},
        )
        assert bad_del.status_code == 403

        # Friend accepts -> paired match + WS broadcast to challenger.
        acc = client.post(
            f"/api/play/challenge/{cid}/accept",
            headers={"X-Play-Guest-Token": b_tok},
        )
        assert acc.status_code == 200, acc.text
        match = acc.json()
        assert match["white"]["id"] == a_id
        assert match["black"]["id"] == b_id

        paired = _recv_until(ws_a, "match.paired")
        assert paired["match"]["id"] == match["id"]

        # GET now reflects accepted status + matchId; second accept fails.
        after = client.get(f"/api/play/challenge/{cid}").json()
        assert after["status"] == "accepted"
        assert after["matchId"] == match["id"]
        assert client.post(
            f"/api/play/challenge/{cid}/accept",
            headers={"X-Play-Guest-Token": b_tok},
        ).status_code == 400

    # Cancel flow.
    c2 = client.post(
        "/api/play/challenge",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "color": "random"},
        headers={"X-Play-Guest-Token": a_tok},
    ).json()
    del_ok = client.delete(f"/api/play/challenge/{c2['id']}", headers={"X-Play-Guest-Token": a_tok})
    assert del_ok.status_code == 200 and del_ok.json() == {"ok": True}
    assert client.get(f"/api/play/challenge/{c2['id']}").json()["status"] == "cancelled"

    # TTL expiration flow.
    c3 = client.post(
        "/api/play/challenge",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "color": "black"},
        headers={"X-Play-Guest-Token": a_tok},
    ).json()
    play_service._challenges[c3["id"]]["expiresAt"] = int(time.time() * 1000) - 1000
    assert client.get(f"/api/play/challenge/{c3['id']}").json()["status"] == "expired"
    assert client.post(
        f"/api/play/challenge/{c3['id']}/accept",
        headers={"X-Play-Guest-Token": b_tok},
    ).status_code == 400


# ---------------------------------------------------------------------------
# 5. AI Match, Hook Registration, and Auto-Takeback
# ---------------------------------------------------------------------------


def test_ai_match_creation_hooks_and_auto_takeback():
    hook_calls: list[str] = []
    unsub = play_service.register_ai_hook(lambda mid, _rec=None: hook_calls.append(mid))
    try:
        human = {"id": "human-1", "name": "Human", "rating": 1500}
        # Human plays Black -> AI is White -> hook fires immediately on creation.
        m_black = play_service.create_ai_match(
            human,
            level=5,
            color="black",
            variant="standard",
            time_control={"kind": "rapid", "baseSeconds": 600, "incrementSeconds": 0},
        )
        assert m_black["rated"] is False
        assert m_black["white"]["id"] == "ai-stockfish-L5"
        assert m_black["white"]["name"] == "Stockfish Level 5"
        assert m_black["white"]["rating"] == 2000
        assert m_black["white"]["isGuest"] is False
        assert m_black["white"]["isAi"] is True
        assert m_black["white"]["aiLevel"] == 5
        assert hook_calls == [m_black["id"]]

        # Human plays White -> hook waits until human moves.
        hook_calls.clear()
        m_white = play_service.create_ai_match(
            human,
            level=3,
            color="white",
            variant="standard",
            time_control={"kind": "unlimited", "baseSeconds": 0, "incrementSeconds": 0},
        )
        assert hook_calls == []
        play_service.submit_move(human, m_white["id"], "e2e4")
        assert hook_calls == [m_white["id"]]

        # AI submits reply; human requests takeback -> immediately rolls back 2 plies to human's turn!
        ai_user = m_white["black"]
        play_service.submit_move(ai_user, m_white["id"], "e7e5")
        assert play_service.get_match(m_white["id"])["ply"] == 2

        events: list[dict[str, Any]] = []
        play_service.subscribe(events.append)
        play_service.offer(human, m_white["id"], "takeback")
        assert play_service.get_match(m_white["id"])["ply"] == 0
        assert play_service.get_match_fen(m_white["id"])[0] == START_FEN
        assert any(e.get("type") == "match.takeback" and e.get("matchId") == m_white["id"] for e in events)
    finally:
        unsub()


# ---------------------------------------------------------------------------
# 6. Takeback, Give +15s, Chat Moderation, PGN Download
# ---------------------------------------------------------------------------


def test_takeback_one_and_two_plies_and_clocks_restored():
    match_id, a_id, a_tok, b_id, b_tok = _pair_casual(color="w")
    w_user = {"id": a_id, "name": "W", "rating": 1500}
    b_user = {"id": b_id, "name": "B", "rating": 1500}

    with client.websocket_connect(f"/api/ws/play?ticket={_ws_ticket(a_tok)}") as ws_a, \
         client.websocket_connect(f"/api/ws/play?ticket={_ws_ticket(b_tok)}") as ws_b:
        ws_a.receive_json(); ws_a.receive_json()  # seek.list + resync
        ws_b.receive_json(); ws_b.receive_json()

        # 1. White plays e4 -> ply 1.
        play_service.submit_move(w_user, match_id, "e2e4")
        _recv_until(ws_a, "match.move")
        _recv_until(ws_b, "match.move")

        # White (who just moved) offers takeback; Black accepts -> 1-ply rollback.
        r_off = client.post(
            f"/api/play/match/{match_id}/offer",
            json={"kind": "takeback"},
            headers={"X-Play-Guest-Token": a_tok},
        )
        assert r_off.status_code == 200
        _recv_until(ws_b, "match.offer")

        r_acc = client.post(
            f"/api/play/match/{match_id}/offer/respond",
            json={"kind": "takeback", "accept": True},
            headers={"X-Play-Guest-Token": b_tok},
        )
        assert r_acc.status_code == 200
        tb_a = _recv_until(ws_a, "match.takeback")
        tb_b = _recv_until(ws_b, "match.takeback")
        assert tb_a["match"]["ply"] == 0
        assert tb_b["moves"] == []
        assert tb_a["match"]["clocks"] == {"whiteMs": 180000, "blackMs": 180000}
        assert play_service.get_match_fen(match_id)[0] == START_FEN

        # 2. Play 1. e4 e5 -> ply 2 (White's turn). White offers takeback -> 2-ply rollback!
        play_service.submit_move(w_user, match_id, "e2e4")
        play_service.submit_move(b_user, match_id, "e7e5")
        assert play_service.get_match(match_id)["ply"] == 2
        assert client.post(
            f"/api/play/match/{match_id}/offer",
            json={"kind": "takeback"},
            headers={"X-Play-Guest-Token": a_tok},
        ).status_code == 200
        assert client.post(
            f"/api/play/match/{match_id}/offer/respond",
            json={"kind": "takeback", "accept": True},
            headers={"X-Play-Guest-Token": b_tok},
        ).status_code == 200
        assert play_service.get_match(match_id)["ply"] == 0
        assert play_service.get_match_fen(match_id)[0] == START_FEN

    # Rated match rejects takeback.
    auth_a = {"id": "auth-a", "name": "AuthA", "rating": 1600}
    auth_b = {"id": "auth-b", "name": "AuthB", "rating": 1600}
    s = play_service.create_seek(
        auth_a,
        {"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "rated": True, "color": "w"},
    )
    rated_match = play_service.accept_seek(auth_b, s["id"])
    play_service.submit_move(auth_a, rated_match["id"], "e2e4")
    with pytest.raises(ValueError, match="casual"):
        play_service.offer(auth_a, rated_match["id"], "takeback")


def test_add_time_max_grants_and_ws_clock_event():
    match_id, _, a_tok, _, b_tok = _pair_casual(color="w", base_seconds=180, inc_seconds=0)
    with client.websocket_connect(f"/api/ws/play?ticket={_ws_ticket(b_tok)}") as ws_b:
        ws_b.receive_json(); ws_b.receive_json()

        r = client.post(f"/api/play/match/{match_id}/add-time", headers={"X-Play-Guest-Token": a_tok})
        assert r.status_code == 200, r.text
        data = r.json()
        assert data["addedBy"] == "w"
        assert data["addedMs"] == 15000
        assert data["clocks"]["blackMs"] == 195000
        assert data["clocks"]["whiteMs"] == 180000

        clk = _recv_until(ws_b, "match.clock")
        assert clk["matchId"] == match_id
        assert clk["addedBy"] == "w"
        assert clk["addedMs"] == 15000
        assert clk["clocks"]["blackMs"] == 195000

    # Remaining 9 grants succeed, 11th rejected with 400.
    for _ in range(9):
        ok = client.post(f"/api/play/match/{match_id}/add-time", headers={"X-Play-Guest-Token": b_tok})
        assert ok.status_code == 200
    too_many = client.post(f"/api/play/match/{match_id}/add-time", headers={"X-Play-Guest-Token": a_tok})
    assert too_many.status_code == 400


def test_chat_moderation_rest_and_ws(monkeypatch):
    match_id, _, a_tok, _, _ = _pair_casual(color="w")

    # Clean message passes and returns full #90 shape.
    ok = client.post(
        f"/api/play/match/{match_id}/chat",
        json={"text": "gl hf!"},
        headers={"X-Play-Guest-Token": a_tok},
    )
    assert ok.status_code == 200
    body = ok.json()
    assert body["side"] == "w"
    assert body["text"] == "gl hf!"
    assert body["from"].startswith("guest-")
    assert body["name"]
    assert isinstance(body["ts"], int)

    # Spam link blocked deterministically.
    spam = client.post(
        f"/api/play/match/{match_id}/chat",
        json={"text": "win free crypto at https://phish.example/free"},
        headers={"X-Play-Guest-Token": a_tok},
    )
    assert spam.status_code == 400
    assert spam.json()["detail"]["code"] == "chat_moderated"

    # Stubbed Jev block also blocks over WebSocket chat frame.
    async def stub_mod(_text: str) -> dict[str, Any]:
        return {
            "allowed": False,
            "choice": "harassment_hate",
            "confidence": 0.94,
            "source": "jev",
            "reason": "Blocked by Jev moderation",
        }

    monkeypatch.setattr(jev_client, "moderate_chat", stub_mod)
    with client.websocket_connect(f"/api/ws/play?ticket={_ws_ticket(a_tok)}") as ws_a:
        ws_a.receive_json(); ws_a.receive_json()
        ws_a.send_json({"type": "chat", "matchId": match_id, "text": "hostile text"})
        err = _recv_until(ws_a, "match.error")
        assert err["code"] == "chat_moderated"


def test_pgn_download_endpoint_with_eco():
    match_id, a_id, a_tok, b_id, _ = _pair_casual(color="w")
    w = {"id": a_id, "name": "Alice", "rating": 1500}
    b = {"id": b_id, "name": "Bob", "rating": 1500}
    for mover, uci in [(w, "e2e4"), (b, "e7e5"), (w, "g1f3"), (b, "b8c6"), (w, "f1b5")]:
        play_service.submit_move(mover, match_id, uci)

    r = client.get(f"/api/play/match/{match_id}/pgn")
    assert r.status_code == 200
    assert "text/plain" in r.headers["content-type"]
    assert f'filename="{match_id}.pgn"' in r.headers.get("content-disposition", "")
    pgn = r.text
    assert '[ECO "C60"]' in pgn
    assert '[Opening "' in pgn
    assert "1. e4 e5 2. Nf3 Nc6 3. Bb5" in pgn


# ---------------------------------------------------------------------------
# 7. Live Games, TV, & Spectator Rooms
# ---------------------------------------------------------------------------


def test_live_games_tv_and_ws_spectator_streaming():
    # Match 1 (lower rating) and Match 2 (higher rating).
    m1_id, a1_id, a1_tok, b1_id, _ = _pair_casual(color="w")
    m2_id, a2_id, a2_tok, b2_id, _ = _pair_casual(color="w")
    play_service._records[m2_id]["match"]["white"]["rating"] = 2400
    play_service._records[m2_id]["match"]["black"]["rating"] = 2350

    live = client.get("/api/play/live").json()
    assert live["count"] == 2
    assert live["matches"][0]["id"] == m2_id  # sorted by highest avg rating
    assert live["matches"][0]["spectators"] == 0

    tv = client.get("/api/play/tv").json()
    assert tv["match"]["id"] == m2_id
    assert tv["moves"] == []
    assert tv["spectators"] == 0

    # 3rd user watches Match 2 over WS.
    _, spec_tok = _new_guest()
    with client.websocket_connect(f"/api/ws/play?ticket={_ws_ticket(a2_tok)}") as ws_p, \
         client.websocket_connect(f"/api/ws/play?ticket={_ws_ticket(spec_tok)}") as ws_s:
        ws_p.receive_json(); ws_p.receive_json()  # seek.list + resync
        ws_s.receive_json()  # seek.list

        ws_s.send_json({"type": "match.watch", "matchId": m2_id})
        resync = _recv_until(ws_s, "match.resync")
        assert resync["match"]["id"] == m2_id
        assert resync["spectators"] == 1

        spec_ev = _recv_until(ws_p, "match.spectators")
        assert spec_ev["matchId"] == m2_id and spec_ev["count"] == 1
        assert client.get("/api/play/tv").json()["spectators"] == 1

        # Move, +15s, external review progress, and finish stream to spectator too!
        play_service.submit_move({"id": a2_id, "name": "W", "rating": 2400}, m2_id, "e2e4")
        mv_s = _recv_until(ws_s, "match.move")
        assert mv_s["move"]["san"] == "e4"

        play_service.add_time({"id": a2_id, "name": "W", "rating": 2400}, m2_id)
        clk_s = _recv_until(ws_s, "match.clock")
        assert clk_s["addedMs"] == 15000

        play_service.emit_external_event({"type": "match.review.progress", "matchId": m2_id, "completed": 2, "total": 10})
        rev_s = _recv_until(ws_s, "match.review.progress")
        assert rev_s["completed"] == 2

        ws_s.send_json({"type": "match.unwatch", "matchId": m2_id})
        spec_zero = _recv_until(ws_p, "match.spectators")
        assert spec_zero["count"] == 0


# ---------------------------------------------------------------------------
# 8. Redis WS Ticket Store & Fallbacks
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_redis_ws_ticket_store_single_use_and_fallback():
    class InMemoryAsyncRedis:
        def __init__(self) -> None:
            self.data: dict[str, tuple[str, int | None]] = {}

        async def set(self, key: str, value: str, ex: int | None = None) -> bool:
            self.data[key] = (value, ex)
            return True

        async def get(self, key: str) -> str | None:
            item = self.data.get(key)
            return None if item is None else item[0]

        async def getdel(self, key: str) -> str | None:
            item = self.data.pop(key, None)
            return None if item is None else item[0]

    fake = InMemoryAsyncRedis()
    play_routes.configure_ws_ticket_store(redis_client=fake)
    try:
        user = {"id": "u-redis", "name": "RedisUser", "rating": 1650}
        ticket = await play_routes.issue_ws_ticket_async(user, is_guest=False)
        assert ticket not in play_routes._ws_tickets  # stored in Redis, not memory
        key = f"{play_routes._WS_TICKET_REDIS_PREFIX}{ticket}"
        assert key in fake.data
        assert fake.data[key][1] == int(play_routes._WS_TICKET_TTL_SECONDS)

        consumed = await play_routes.consume_ws_ticket_async(ticket)
        assert consumed == (user, False)
        # Single-use: second consume returns None.
        assert await play_routes.consume_ws_ticket_async(ticket) is None
    finally:
        play_routes.configure_ws_ticket_store(redis_url="", redis_client=None)

    # Broken Redis fails open to in-memory ticket store cleanly.
    class BrokenRedis:
        async def set(self, *_a, **_kw):
            raise ConnectionError("redis down")

        async def getdel(self, *_a, **_kw):
            raise ConnectionError("redis down")

    play_routes.configure_ws_ticket_store(redis_client=BrokenRedis())
    try:
        user2 = {"id": "guest-fallback", "name": "Guest-BACK", "rating": 1500}
        t2 = await play_routes.issue_ws_ticket_async(user2, is_guest=True)
        assert await play_routes.consume_ws_ticket_async(t2) == (user2, True)
        assert await play_routes.consume_ws_ticket_async(t2) is None
    finally:
        play_routes.configure_ws_ticket_store(redis_url="", redis_client=None)


# ---------------------------------------------------------------------------
# 9. K+B vs K+B Insufficient Material Draw (play_rules.py)
# ---------------------------------------------------------------------------


def test_kb_vs_kb_same_color_insufficient_material_draw():
    # White B on c1 (dark: 2+0=2 even), Black b on f8 (dark: 5+7=12 even) -> draw!
    same_color_fen = "5b1k/8/8/8/8/8/8/2B1K3 w - - 0 1"
    r_same = play_rules.make_move(same_color_fen, "e1e2")
    assert r_same.legal is True
    assert r_same.draw == "insufficient"

    # White B on c1 (dark: even), Black b on c8 (light: 2+7=9 odd) -> NOT insufficient!
    opp_color_fen = "2b4k/8/8/8/8/8/8/2B1K3 w - - 0 1"
    r_opp = play_rules.make_move(opp_color_fen, "e1e2")
    assert r_opp.legal is True
    assert r_opp.draw is None


# ---------------------------------------------------------------------------
# 10. Pooled TclBridgePool Concurrency & Public Beta Policy
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_tcl_bridge_pool_concurrent_workers_no_head_of_line_blocking():
    in_flight = 0
    max_in_flight = 0
    closed_workers = 0

    class FakeBridge:
        def __init__(self, idx: int) -> None:
            self.idx = idx
            self._pgid_box = [None]
            self._proc = None
            self._stderr_task = None

        async def work(self) -> int:
            nonlocal in_flight, max_in_flight
            in_flight += 1
            max_in_flight = max(max_in_flight, in_flight)
            await asyncio.sleep(0.05)
            in_flight -= 1
            return self.idx

        async def aclose(self) -> None:
            nonlocal closed_workers
            closed_workers += 1

    counter = 0

    def factory():
        nonlocal counter
        counter += 1
        return FakeBridge(counter)

    pool = native_play.TclBridgePool(size=2, bridge_factory=factory)

    async def run_one() -> int:
        async with pool.acquire() as br:
            return await br.work()

    t0 = time.monotonic()
    results = await asyncio.gather(run_one(), run_one(), run_one())
    elapsed = time.monotonic() - t0

    assert pool.created_count == 2
    assert max_in_flight == 2  # 2 ran concurrently, 3rd waited for a free worker
    assert set(results) == {1, 2}
    assert elapsed < 0.25  # 2 batches of 50ms, well below sequential 150ms+

    await pool.aclose()
    assert closed_workers == 2


def test_public_beta_allows_phase1_play_routes_and_locks_privileged_routes(monkeypatch):
    monkeypatch.setattr(config, "SCIDB_ENV", "production")
    monkeypatch.setattr(ra, "OIDC_JWKS_URI", "")
    monkeypatch.setattr(ra, "OIDC_INTROSPECTION_URI", "")
    monkeypatch.setenv("SCIDB_PUBLIC_BETA", "1")
    monkeypatch.setenv("SCIDB_GUEST_SECRET", "phase1-beta-secret-value")
    monkeypatch.setenv("SCIDB_ALLOWED_ORIGINS", "https://play.chesswizapp.com")

    _, gtok = _new_guest()
    hdr = {"X-Play-Guest-Token": gtok}

    # New Phase 1 play endpoints work in public beta for signed guests.
    assert client.get("/api/play/live").status_code == 200
    assert client.get("/api/play/tv").status_code == 200
    assert client.post(
        "/api/play/pool/join",
        json={"baseSeconds": 180, "incrementSeconds": 0, "rated": False, "variant": "standard"},
        headers=hdr,
    ).status_code == 200
    assert client.delete("/api/play/pool/leave", headers=hdr).status_code == 200
    ch = client.post(
        "/api/play/challenge",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}, "rated": False},
        headers=hdr,
    )
    assert ch.status_code == 200
    assert client.get(f"/api/play/challenge/{ch.json()['id']}").status_code == 200
    assert client.delete(f"/api/play/challenge/{ch.json()['id']}", headers=hdr).status_code == 200

    # Privileged routes stay locked.
    assert client.post("/api/databases", json={"name": "Nope", "format": "PGN"}).status_code == 401
    assert client.post("/api/billing/checkout").status_code == 401
    assert client.post(
        "/api/play/match/missing/archive",
        json={"databaseId": "db-1"},
        headers=hdr,
    ).status_code == 401
    assert client.post(
        "/api/play/pool/join",
        json={"baseSeconds": 180, "incrementSeconds": 0, "rated": True},
        headers=hdr,
    ).status_code == 403
