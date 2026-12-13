"""Phase 5 backend tests: Alembic 0010, Direct Inbox DMs (with stubbed cloud-only
Jev moderation, zero network), Multiplayer Puzzle Racer (fast indexed sampling,
multi-ply + alt checkmate + combo scoring + 1 free skip + timer auto-finish +
route non-collision), Recursive Study Variations & Shapes PGN export, and live
WebSocket room/inbox fanout.
"""

from __future__ import annotations

import json
import os
import sys
import time
from pathlib import Path
from typing import Any

import pytest
import sqlalchemy as sa
from fastapi import FastAPI
from fastapi.testclient import TestClient
from sqlalchemy import update

_OPENING_REPORT_DIR = Path(__file__).resolve().parent.parent
if str(_OPENING_REPORT_DIR) not in sys.path:
    sys.path.insert(0, str(_OPENING_REPORT_DIR))

os.environ.setdefault("SCIDB_ALLOW_INSECURE_DEV_AUTH", "1")

import accounts
import community
import inbox
import jev_client
import play_routes
import play_ws
import puzzle_racer
import puzzles
import runtime_adapter
from db.models import Base, IcsMessage, IcsPuzzle, IcsPuzzleRace
from db.play_state import PlayStateStore
from play_service import PlayService


def _alembic_cfg(db_url: str):
    from alembic.config import Config

    cfg = Config(str(_OPENING_REPORT_DIR / "alembic.ini"))
    cfg.set_main_option("script_location", str(_OPENING_REPORT_DIR / "db" / "migrations"))
    cfg.set_main_option("sqlalchemy.url", db_url)
    return cfg


def _register_and_auth(acct: accounts.AccountService, username: str) -> dict[str, Any]:
    user, raw_token, csrf = acct.register(username, "StrongPass!123")
    return {
        "user": user,
        "cookies": {
            accounts.SESSION_COOKIE_NAME: raw_token,
            accounts.CSRF_COOKIE_NAME: csrf,
        },
        "headers": {
            accounts.CSRF_HEADER_NAME: csrf,
        },
    }


def _req(client: TestClient, method: str, path: str, actor: dict[str, Any] | None = None, **kwargs: Any):
    headers = dict(kwargs.pop("headers", {}) or {})
    cookies = dict(kwargs.pop("cookies", {}) or {})
    if actor is not None:
        cookies.update(actor["cookies"])
        if method.upper() not in ("GET", "HEAD", "OPTIONS"):
            headers.setdefault(accounts.CSRF_HEADER_NAME, actor["headers"][accounts.CSRF_HEADER_NAME])
    if cookies:
        headers["Cookie"] = "; ".join(f"{k}={v}" for k, v in cookies.items())
    return client.request(method, path, headers=headers, **kwargs)


def _seed_racer_puzzles(session_factory) -> dict[str, dict[str, Any]]:
    """Seed 16 deterministic legal puzzles spanning ratings 760..2380.

    - Index 0 (rating 760): multi-ply back-rank sacrifice (`a7a6` setup, `e2e8 a8e8 e1e8`)
    - Index 1 (rating 860): alt-checkmate puzzle (`a7a6` setup, expected `e2e8`, alt mate `d1d8`)
    - Indices 2..15 (ratings 960..2380): mate-in-1 puzzles (`a7a6` setup, `e2e8` mate)
    """
    specs: list[dict[str, Any]] = [
        {
            "id": "p5r00",
            "fen": "r5k1/p4ppp/8/8/8/8/4RPPP/4R1K1 b - - 0 1",
            "moves": "a7a6 e2e8 a8e8 e1e8",
            "rating": 760,
            "themes": "mate mateIn2 backRankMate",
        },
        {
            "id": "p5r01",
            "fen": "6k1/p4ppp/8/8/8/8/4QPPP/3R2K1 b - - 0 1",
            "moves": "a7a6 e2e8",
            "rating": 860,
            "themes": "mate mateIn1 backRankMate",
        },
    ]
    ratings = [960, 1080, 1180, 1290, 1410, 1520, 1630, 1740, 1850, 1960, 2070, 2180, 2290, 2380]
    for i, r in enumerate(ratings, start=2):
        specs.append({
            "id": f"p5r{i:02d}",
            "fen": "6k1/p4ppp/8/8/8/8/4QPPP/6K1 b - - 0 1",
            "moves": "a7a6 e2e8",
            "rating": r,
            "themes": "mate mateIn1 backRankMate",
        })

    by_id: dict[str, dict[str, Any]] = {}
    with session_factory.begin() as session:
        for item in specs:
            session.add(IcsPuzzle(
                id=item["id"],
                fen=item["fen"],
                moves=item["moves"],
                rating=item["rating"],
                rating_deviation=75,
                popularity=95,
                nb_plays=10,
                themes=item["themes"],
            ))
            by_id[item["id"]] = item
    return by_id


@pytest.fixture()
def env(monkeypatch: pytest.MonkeyPatch, tmp_path: Path):
    monkeypatch.delenv("TYPESAFE_API_KEY", raising=False)

    db_url = f"sqlite:///{tmp_path}/phase5_polish.db"
    store = PlayStateStore(database_url=db_url)
    assert store.engine is not None and store.session_factory is not None
    Base.metadata.create_all(store.engine)
    sf = store.session_factory

    acct = accounts.AccountService(play_store=store)
    ps = PlayService(store=store, account_service=acct)
    puz_svc = puzzles.PuzzleService(play_store=store, account_service=acct)
    puzzles_by_id = _seed_racer_puzzles(sf)

    events: list[dict[str, Any]] = []
    ps.subscribe(lambda evt: events.append(dict(evt)))

    online_ids: set[str] = set()
    inbox.attach_inbox_services(
        play_service=ps,
        account_service=acct,
        session_factory=sf,
        is_online_fn=lambda uid: uid in online_ids,
    )
    puzzle_racer.attach_racer_services(
        play_service=ps,
        puzzle_service=puz_svc,
        account_service=acct,
        session_factory=sf,
    )
    community.attach_community_services(
        play_service=ps,
        account_service=acct,
        session_factory=sf,
    )

    app = FastAPI()
    app.include_router(puzzle_racer.router)
    app.include_router(puzzles.router)
    app.include_router(inbox.router)
    app.include_router(community.router)
    client = TestClient(app)

    alice = _register_and_auth(acct, "alice_p5")
    bob = _register_and_auth(acct, "bob_p5")
    carol = _register_and_auth(acct, "carol_p5")

    yield {
        "client": client,
        "acct": acct,
        "ps": ps,
        "puz_svc": puz_svc,
        "store": store,
        "sf": sf,
        "events": events,
        "online_ids": online_ids,
        "puzzles_by_id": puzzles_by_id,
        "alice": alice,
        "bob": bob,
        "carol": carol,
    }

    inbox.reset_inbox_services()
    puzzle_racer.reset_racer_services()
    community.reset_community_services()
    puz_svc.close()
    acct.close()
    store.close()


# ---------------------------------------------------------------------------
# 1. Alembic 0010_phase5_polish upgrade & downgrade (SQLite + Postgres SQL)
# ---------------------------------------------------------------------------


def test_alembic_0010_phase5_polish_sqlite_and_postgres_sql(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path, capsys
) -> None:
    pytest.importorskip("alembic")
    from alembic import command

    # Offline PostgreSQL SQL verification (portable, zero network).
    pg_url = "postgresql://user:pass@localhost:5432/scidb"
    monkeypatch.setenv("DATABASE_URL", pg_url)
    command.upgrade(_alembic_cfg(pg_url), "0009_puzzle_scale_indexes:0010_phase5_polish", sql=True)
    pg_sql = capsys.readouterr().out
    assert "CREATE TABLE ics_messages" in pg_sql
    assert "CREATE TABLE ics_puzzle_races" in pg_sql
    assert "ix_ics_messages_recipient_id" in pg_sql
    assert "ix_ics_puzzle_races_status" in pg_sql

    # Live SQLite upgrade 0009 -> 0010 -> downgrade 0009 -> re-upgrade head.
    db_url = f"sqlite:///{tmp_path}/phase5_0010.db"
    monkeypatch.setenv("DATABASE_URL", db_url)
    cfg = _alembic_cfg(db_url)
    command.upgrade(cfg, "0009_puzzle_scale_indexes")

    engine = sa.create_engine(db_url)
    try:
        command.upgrade(cfg, "head")
        insp = sa.inspect(engine)
        tables = set(insp.get_table_names())
        assert {"ics_messages", "ics_puzzle_races"} <= tables

        msg_cols = {c["name"] for c in insp.get_columns("ics_messages")}
        assert {
            "id",
            "sender_id",
            "sender_username",
            "recipient_id",
            "recipient_username",
            "body",
            "read_at",
            "created_at",
        } <= msg_cols

        race_cols = {c["name"] for c in insp.get_columns("ics_puzzle_races")}
        assert {
            "id",
            "host_id",
            "host_username",
            "status",
            "duration_sec",
            "puzzle_ids_json",
            "players_json",
            "starts_at",
            "ends_at",
            "created_at",
        } <= race_cols

        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0010_phase5_polish"

        command.downgrade(cfg, "0009_puzzle_scale_indexes")
        tables_after = set(sa.inspect(engine).get_table_names())
        assert "ics_messages" not in tables_after
        assert "ics_puzzle_races" not in tables_after
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0009_puzzle_scale_indexes"

        command.upgrade(cfg, "head")
        assert {"ics_messages", "ics_puzzle_races"} <= set(sa.inspect(engine).get_table_names())
    finally:
        engine.dispose()


# ---------------------------------------------------------------------------
# 2. Direct Inbox DMs (auth, self-DM, read receipts, stubbed Jev mod, rate limit)
# ---------------------------------------------------------------------------


def test_inbox_guest_401_self_dm_threads_and_read_receipts(env: dict[str, Any]) -> None:
    client = env["client"]
    alice, bob, carol = env["alice"], env["bob"], env["carol"]
    online_ids = env["online_ids"]
    events = env["events"]

    # Unauthenticated and signed guest callers MUST receive 401 on all 4 endpoints.
    guest = play_routes.mint_guest()
    guest_hdr = {"X-Play-Guest-Token": guest["guestToken"]}
    for method, path, payload in (
        ("GET", "/api/inbox/unread-count", None),
        ("GET", "/api/inbox/threads", None),
        ("GET", "/api/inbox/threads/alice_p5", None),
        ("POST", "/api/inbox/send", {"toUsername": "alice_p5", "body": "Hi"}),
    ):
        assert client.request(method, path, json=payload).status_code == 401
        assert client.request(method, path, json=payload, headers=guest_hdr).status_code == 401

    # Cookie-authenticated POST without CSRF fails with 403.
    cookie_hdr = "; ".join(f"{k}={v}" for k, v in alice["cookies"].items())
    r_nocsrf = client.post(
        "/api/inbox/send",
        json={"toUsername": "bob_p5", "body": "No CSRF"},
        headers={"Cookie": cookie_hdr},
    )
    assert r_nocsrf.status_code == 403

    # Self-DM -> 400; unknown user -> 404; empty / >2000 chars -> 400.
    r_self = _req(client, "POST", "/api/inbox/send", alice, json={"toUsername": "alice_p5", "body": "Talking to self"})
    assert r_self.status_code == 400
    assert r_self.json()["detail"]["code"] == "cannot_message_self"

    r_missing = _req(client, "POST", "/api/inbox/send", alice, json={"toUsername": "nobody_here", "body": "Hello?"})
    assert r_missing.status_code == 404

    r_empty = _req(client, "POST", "/api/inbox/send", alice, json={"toUsername": "bob_p5", "body": "   "})
    assert r_empty.status_code == 400

    r_long = _req(client, "POST", "/api/inbox/send", alice, json={"toUsername": "bob_p5", "body": "a" * 2001})
    assert r_long.status_code == 400

    # Send 2 DMs from Alice -> Bob and 1 from Carol -> Bob.
    online_ids.add(alice["user"]["id"])
    events.clear()
    r1 = _req(client, "POST", "/api/inbox/send", alice, json={"toUsername": "BOB_P5", "body": "Good game!"})
    assert r1.status_code == 201
    msg1 = r1.json()["message"]
    assert msg1["senderUsername"] == "alice_p5"
    assert msg1["recipientUsername"] == "bob_p5"
    assert msg1["body"] == "Good game!"
    assert msg1["readAt"] is None
    assert any(
        e.get("type") == "inbox.message"
        and e.get("recipientId") == bob["user"]["id"]
        and e.get("message", {}).get("id") == msg1["id"]
        for e in events
    )

    time.sleep(0.01)
    r2 = _req(client, "POST", "/api/inbox/send", alice, json={"toUsername": "bob_p5", "body": "Rematch?"})
    assert r2.status_code == 201
    time.sleep(0.01)
    r3 = _req(client, "POST", "/api/inbox/send", carol, json={"toUsername": "bob_p5", "body": "Nice tactic!"})
    assert r3.status_code == 201

    # Bob has 3 unread total (2 from Alice, 1 from Carol), Carol thread newest first.
    r_cnt = _req(client, "GET", "/api/inbox/unread-count", bob)
    assert r_cnt.status_code == 200
    assert r_cnt.json() == {"unread": 3}

    r_threads = _req(client, "GET", "/api/inbox/threads", bob)
    assert r_threads.status_code == 200
    threads = r_threads.json()["threads"]
    assert len(threads) == 2
    assert threads[0]["username"] == "carol_p5"
    assert threads[0]["lastBody"] == "Nice tactic!"
    assert threads[0]["unread"] == 1
    assert threads[0]["online"] is False
    assert threads[1]["username"] == "alice_p5"
    assert threads[1]["lastBody"] == "Rematch?"
    assert threads[1]["unread"] == 2
    assert threads[1]["online"] is True

    # Alice viewing her thread with Bob MUST NOT mark Bob's unread incoming messages read.
    r_alice_view = _req(client, "GET", "/api/inbox/threads/bob_p5", alice)
    assert r_alice_view.status_code == 200
    assert _req(client, "GET", "/api/inbox/unread-count", bob).json() == {"unread": 3}

    # Bob opens thread with Alice -> returns chronological messages AND marks Alice's 2 messages read!
    r_bob_view = _req(client, "GET", "/api/inbox/threads/alice_p5?limit=50", bob)
    assert r_bob_view.status_code == 200
    data = r_bob_view.json()
    assert data["peer"]["username"] == "alice_p5"
    assert data["peer"]["online"] is True
    assert [m["body"] for m in data["messages"]] == ["Good game!", "Rematch?"]
    assert all(m["readAt"] is not None for m in data["messages"])

    # Unread count drops from 3 -> 1 (only Carol's message remains unread).
    assert _req(client, "GET", "/api/inbox/unread-count", bob).json() == {"unread": 1}


def test_inbox_moderation_stubbed_jev_and_rate_limit(
    env: dict[str, Any], monkeypatch: pytest.MonkeyPatch
) -> None:
    client = env["client"]
    alice, bob = env["alice"], env["bob"]

    # 1. Deterministic fallback (no API key) blocks scam URL spam with 400 message_moderated.
    r_spam_rule = _req(
        client,
        "POST",
        "/api/inbox/send",
        alice,
        json={"toUsername": "bob_p5", "body": "Free crypto! Click https://scam.example/win"},
    )
    assert r_spam_rule.status_code == 400
    assert r_spam_rule.json()["detail"]["code"] == "message_moderated"

    # 2. Stubbed cloud-only Jev response (ZERO network!) blocks spam_scam at high confidence.
    captured: list[tuple[str, dict[str, Any]]] = []
    orig_moderate = jev_client.moderate_chat

    async def stubbed_http_post(url: str, payload: dict[str, Any], timeout: float) -> dict[str, Any]:
        captured.append((url, payload))
        return {
            "answers": {
                "moderation": {
                    "choice": "spam_scam",
                    "confidence": 0.94,
                    "probabilities": {"spam_scam": 0.94, "ok": 0.06},
                }
            }
        }

    async def patched_moderate(text: str) -> dict[str, Any]:
        return await orig_moderate(text, http_post=stubbed_http_post)

    monkeypatch.setattr(jev_client, "moderate_chat", patched_moderate)

    r_jev_block = _req(
        client,
        "POST",
        "/api/inbox/send",
        alice,
        json={"toUsername": "bob_p5", "body": "Totally innocent looking promo text"},
    )
    assert r_jev_block.status_code == 400
    assert r_jev_block.json()["detail"]["code"] == "message_moderated"
    assert len(captured) == 1
    assert captured[0][0] == "https://api.typesafe.ai/v1/systemone"
    assert captured[0][1]["model"] == "jev-latest"

    # Ensure blocked messages were NOT persisted.
    with env["sf"]() as session:
        assert session.query(IcsMessage).count() == 0

    # 3. Per-user rate limit returns 429 after INBOX_RATE_MAX_MESSAGES.
    monkeypatch.setattr(jev_client, "moderate_chat", orig_moderate)
    monkeypatch.setattr(inbox, "INBOX_RATE_MAX_MESSAGES", 2)
    with inbox._svc.rate_lock:
        inbox._svc.rate_buckets.clear()

    assert _req(client, "POST", "/api/inbox/send", alice, json={"toUsername": "bob_p5", "body": "Msg 1"}).status_code == 201
    assert _req(client, "POST", "/api/inbox/send", alice, json={"toUsername": "bob_p5", "body": "Msg 2"}).status_code == 201
    r_rl = _req(client, "POST", "/api/inbox/send", alice, json={"toUsername": "bob_p5", "body": "Msg 3"})
    assert r_rl.status_code == 429
    assert r_rl.json()["detail"]["code"] == "rate_limited"


# ---------------------------------------------------------------------------
# 3. Multiplayer Puzzle Racer (sampling, lifecycle, scoring, skip, finish)
# ---------------------------------------------------------------------------


def test_racer_indexed_sampling_and_full_lifecycle(
    env: dict[str, Any], monkeypatch: pytest.MonkeyPatch
) -> None:
    client = env["client"]
    alice = env["alice"]
    sf = env["sf"]
    events = env["events"]
    puzzles_by_id = env["puzzles_by_id"]

    # Verify fast indexed escalating sampling returns sorted ratings (760 -> 2380).
    with sf() as session:
        sampled = puzzle_racer.sample_racer_puzzle_ids(session, count=16)
    assert len(sampled) == 16
    assert len(set(sampled)) == 16
    sampled_ratings = [puzzles_by_id[pid]["rating"] for pid in sampled]
    assert sampled_ratings == sorted(sampled_ratings)
    assert sampled_ratings[0] == 760
    assert sampled_ratings[-1] == 2380

    # Host (signed-in Alice) creates a public race.
    r_create = _req(client, "POST", "/api/puzzles/racer", alice, json={"durationSec": 90, "isPublic": True})
    assert r_create.status_code == 200
    race = r_create.json()["race"]
    race_id = race["id"]
    assert race_id.startswith("race-")
    assert race["status"] == "lobby"
    assert race["hostId"] == alice["user"]["id"]
    assert race["totalPuzzles"] == 16
    assert race["currentPuzzle"] is None
    assert len(race["players"]) == 1
    assert race["myPlayer"]["isHost"] is True

    # Open race appears in GET /api/puzzles/racer.
    r_list = client.get("/api/puzzles/racer")
    assert r_list.status_code == 200
    assert any(r["id"] == race_id for r in r_list.json()["races"])

    # Signed guest joins the race (emits racer.state); re-join is idempotent.
    guest = play_routes.mint_guest()
    guest_hdr = {"X-Play-Guest-Token": guest["guestToken"]}
    events.clear()
    r_join = client.post(f"/api/puzzles/racer/{race_id}/join", headers=guest_hdr)
    assert r_join.status_code == 200
    assert len(r_join.json()["race"]["players"]) == 2
    assert r_join.json()["race"]["myPlayer"]["userId"] == guest["guestId"]
    assert any(e.get("type") == "racer.state" and e.get("raceId") == race_id for e in events)
    assert client.post(f"/api/puzzles/racer/{race_id}/join", headers=guest_hdr).status_code == 200

    # Non-host guest cannot start the race (403).
    assert client.post(f"/api/puzzles/racer/{race_id}/start", headers=guest_hdr).status_code == 403

    # Host starts race -> enters 3s countdown; step rejected before countdown completes.
    events.clear()
    r_start = _req(client, "POST", f"/api/puzzles/racer/{race_id}/start", alice)
    assert r_start.status_code == 200
    started_race = r_start.json()["race"]
    assert started_race["status"] == "countdown"
    assert started_race["endsAt"] - started_race["startsAt"] == 90_000
    assert any(e.get("type") == "racer.state" and e.get("raceId") == race_id for e in events)

    r_early = _req(client, "POST", f"/api/puzzles/racer/{race_id}/step", alice, json={"uci": "e2e8", "plyIndex": 0})
    assert r_early.status_code == 400
    assert r_early.json()["detail"]["code"] == "race_not_started"

    # Advance starts_at into the past to enter "racing" deterministically without sleeping 3s.
    now_ms = int(time.time() * 1000)
    with sf.begin() as session:
        session.execute(
            update(IcsPuzzleRace)
            .where(IcsPuzzleRace.id == race_id)
            .values(starts_at=now_ms - 1000, ends_at=now_ms + 89_000)
        )

    r_get = _req(client, "GET", f"/api/puzzles/racer/{race_id}", alice)
    assert r_get.status_code == 200
    live_race = r_get.json()["race"]
    assert live_race["status"] == "racing"
    assert live_race["currentPuzzle"]["id"] == "p5r00"
    assert "moves" not in live_race["currentPuzzle"]

    # Illegal UCI rejected with 400 without advancing puzzleIndex (rook on e2 cannot move to f5).
    r_ill = _req(client, "POST", f"/api/puzzles/racer/{race_id}/step", alice, json={"uci": "e2f5", "plyIndex": 0})
    assert r_ill.status_code == 400
    assert r_ill.json()["detail"]["code"] == "illegal_move"

    # Puzzle 0 (p5r00): multi-ply back-rank sacrifice (ply 0 -> auto-reply a8e8 -> ply 2 e1e8#).
    r_s0 = _req(client, "POST", f"/api/puzzles/racer/{race_id}/step", alice, json={"uci": "e2e8", "plyIndex": 0})
    assert r_s0.status_code == 200
    b0 = r_s0.json()
    assert b0["correct"] is True and b0["complete"] is False and b0["failed"] is False
    assert b0["replyUci"] == "a8e8"
    assert b0["nextPlyIndex"] == 2

    events.clear()
    r_s0b = _req(client, "POST", f"/api/puzzles/racer/{race_id}/step", alice, json={"uci": "e1e8", "plyIndex": 2})
    assert r_s0b.status_code == 200
    b0b = r_s0b.json()
    assert b0b["correct"] is True and b0b["complete"] is True and b0b["failed"] is False
    assert b0b["pointsEarned"] == 1
    assert b0b["race"]["myPlayer"]["score"] == 1
    assert b0b["race"]["myPlayer"]["combo"] == 1
    assert b0b["race"]["myPlayer"]["puzzleIndex"] == 1
    assert b0b["nextPuzzle"]["id"] == "p5r01"
    assert any(e.get("type") == "racer.progress" and e.get("raceId") == race_id for e in events)

    # Puzzle 1 (p5r01): alternate checkmate d1d8 (expected is e2e8) accepted immediately!
    r_alt = _req(client, "POST", f"/api/puzzles/racer/{race_id}/step", alice, json={"uci": "d1d8", "plyIndex": 0})
    assert r_alt.status_code == 200
    assert r_alt.json()["correct"] is True and r_alt.json()["complete"] is True
    assert r_alt.json()["race"]["myPlayer"]["score"] == 2
    assert r_alt.json()["race"]["myPlayer"]["combo"] == 2

    # Solve puzzles 2..11 (10 more solves -> combos 3..12) to verify +1 / +2 (combo>=5) / +3 (combo>=12)!
    # Expected cumulative score:
    # combo 1: +1 (1), 2: +1 (2), 3: +1 (3), 4: +1 (4),
    # combo 5..11: 7 * +2 (+14 -> 18),
    # combo 12: +3 (-> 21).
    for expected_combo in range(3, 13):
        r_ok = _req(client, "POST", f"/api/puzzles/racer/{race_id}/step", alice, json={"uci": "e2e8", "plyIndex": 0})
        assert r_ok.status_code == 200
        body = r_ok.json()
        assert body["complete"] is True
        assert body["race"]["myPlayer"]["combo"] == expected_combo
        expected_pts = 3 if expected_combo >= 12 else (2 if expected_combo >= 5 else 1)
        assert body["pointsEarned"] == expected_pts
    assert body["race"]["myPlayer"]["score"] == 21
    assert body["race"]["myPlayer"]["puzzleIndex"] == 12

    # Free skip #1 preserves combo and advances puzzleIndex (12 -> 13); skip #2 is rejected!
    r_skip1 = _req(client, "POST", f"/api/puzzles/racer/{race_id}/skip", alice)
    assert r_skip1.status_code == 200
    assert r_skip1.json()["race"]["myPlayer"]["skipped"] is True
    assert r_skip1.json()["race"]["myPlayer"]["combo"] == 12
    assert r_skip1.json()["race"]["myPlayer"]["puzzleIndex"] == 13
    assert r_skip1.json()["nextPuzzle"]["id"] == "p5r13"

    r_skip2 = _req(client, "POST", f"/api/puzzles/racer/{race_id}/skip", alice)
    assert r_skip2.status_code == 400
    assert r_skip2.json()["detail"]["code"] == "skip_already_used"

    # Miss (wrong legal move h2h3) resets combo to 0, increments mistakes, and advances puzzleIndex (13 -> 14)!
    r_miss = _req(client, "POST", f"/api/puzzles/racer/{race_id}/step", alice, json={"uci": "h2h3", "plyIndex": 0})
    assert r_miss.status_code == 200
    miss_body = r_miss.json()
    assert miss_body["correct"] is False and miss_body["failed"] is True and miss_body["complete"] is False
    assert miss_body["race"]["myPlayer"]["combo"] == 0
    assert miss_body["race"]["myPlayer"]["mistakes"] == 1
    assert miss_body["race"]["myPlayer"]["puzzleIndex"] == 14
    assert miss_body["nextPuzzle"]["id"] == "p5r14"

    # Guest cannot finish race before timer expires (403).
    assert client.post(f"/api/puzzles/racer/{race_id}/finish", headers=guest_hdr).status_code == 403

    # Once ends_at elapses, auto-finish transitions status -> finished and emits racer.finish!
    with sf.begin() as session:
        session.execute(
            update(IcsPuzzleRace)
            .where(IcsPuzzleRace.id == race_id)
            .values(ends_at=int(time.time() * 1000) - 500)
        )
    events.clear()
    r_fin = client.post(f"/api/puzzles/racer/{race_id}/finish", headers=guest_hdr)
    assert r_fin.status_code == 200
    assert r_fin.json()["race"]["status"] == "finished"
    assert r_fin.json()["race"]["players"][0]["userId"] == alice["user"]["id"]
    assert r_fin.json()["race"]["players"][0]["score"] == 21
    assert any(e.get("type") == "racer.finish" and e.get("raceId") == race_id for e in events)


# ---------------------------------------------------------------------------
# 4. Full runtime_adapter integration: route precedence, PUBLIC_BETA, WS fanout
# ---------------------------------------------------------------------------


def test_runtime_adapter_route_precedence_public_beta_and_ws_fanout(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv("SCIDB_PUBLIC_BETA", "1")
    monkeypatch.setenv("SCIDB_REQUIRE_AUTH", "1")
    monkeypatch.delenv("TYPESAFE_API_KEY", raising=False)

    runtime_adapter._attach_phase1_play_services()
    runtime_adapter._rate_buckets.clear()
    with inbox._svc.rate_lock:
        inbox._svc.rate_buckets.clear()

    try:
        with TestClient(runtime_adapter.app) as client:
            # 1. /api/puzzles/racer is NOT swallowed by /api/puzzles/{puzzleId} and works in PUBLIC_BETA=1!
            r_racer_list = client.get("/api/puzzles/racer")
            assert r_racer_list.status_code == 200
            assert "races" in r_racer_list.json()

            # Verify /api/puzzles/{puzzleId} still works cleanly for actual puzzles.
            r_next = client.get("/api/puzzles/next")
            assert r_next.status_code == 200
            pid = r_next.json()["puzzle"]["id"]
            assert client.get(f"/api/puzzles/{pid}").status_code == 200

            # 2. /api/inbox/* remains strictly 401 for unauth & signed guests even in SCIDB_PUBLIC_BETA=1!
            guest_resp = client.post("/api/play/guest")
            assert guest_resp.status_code == 200
            guest_tok = guest_resp.json()["guestToken"]
            guest_hdr = {"X-Play-Guest-Token": guest_tok}
            assert client.get("/api/inbox/unread-count").status_code == 401
            assert client.get("/api/inbox/threads", headers=guest_hdr).status_code == 401
            assert client.post(
                "/api/inbox/send",
                json={"toUsername": "anyone", "body": "hi"},
                headers=guest_hdr,
            ).status_code == 401

            # 3. Signed guest can create a race in SCIDB_PUBLIC_BETA=1 and watch it over WS!
            r_cr = client.post("/api/puzzles/racer", json={"durationSec": 60}, headers=guest_hdr)
            assert r_cr.status_code == 200
            race_id = r_cr.json()["race"]["id"]

            guest2_tok = client.post("/api/play/guest").json()["guestToken"]
            guest2_hdr = {"X-Play-Guest-Token": guest2_tok}

            t1 = client.post("/api/play/ws-ticket", headers=guest_hdr).json()["ticket"]
            t2 = client.post("/api/play/ws-ticket", headers=guest2_hdr).json()["ticket"]

            with client.websocket_connect(f"/api/ws/play?ticket={t1}") as ws1, \
                 client.websocket_connect(f"/api/ws/play?ticket={t2}") as ws2:
                assert ws1.receive_json()["type"] == "seek.list"
                assert ws2.receive_json()["type"] == "seek.list"

                # Subscribe ws1 to racer room, leave ws2 unsubscribed.
                ws1.send_json({"type": "racer.watch", "raceId": race_id})
                ws1.send_json({"type": "ping"})
                assert ws1.receive_json()["type"] == "pong"
                assert play_ws.get_racer_watcher_count(race_id) == 1

                # Guest 2 joins -> ws1 receives racer.state!
                assert client.post(f"/api/puzzles/racer/{race_id}/join", headers=guest2_hdr).status_code == 200
                evt_join = ws1.receive_json()
                assert evt_join["type"] == "racer.state"
                assert evt_join["raceId"] == race_id
                assert len(evt_join["race"]["players"]) == 2

                # Host finishes race -> ws1 receives racer.finish!
                assert client.post(f"/api/puzzles/racer/{race_id}/finish", headers=guest_hdr).status_code == 200
                evt_fin = ws1.receive_json()
                assert evt_fin["type"] == "racer.finish"
                assert evt_fin["raceId"] == race_id

                # Unwatch removes socket from _racer_sockets cleanly.
                ws1.send_json({"type": "racer.unwatch", "raceId": race_id})
                ws1.send_json({"type": "ping"})
                assert ws1.receive_json()["type"] == "pong"
                assert play_ws.get_racer_watcher_count(race_id) == 0

            # 4. Register 2 real accounts and verify live WS inbox.message delivery to recipient!
            suffix = hex(int(time.time() * 1000))[-6:]
            u_a = f"ws_a_{suffix}"
            u_b = f"ws_b_{suffix}"
            acct_a = _register_and_auth(accounts.account_service, u_a)
            acct_b = _register_and_auth(accounts.account_service, u_b)

            tb = _req(client, "POST", "/api/play/ws-ticket", acct_b).json()["ticket"]
            with client.websocket_connect(f"/api/ws/play?ticket={tb}") as ws_b:
                assert ws_b.receive_json()["type"] == "seek.list"
                assert play_ws.is_user_online(acct_b["user"]["id"]) is True

                r_dm = _req(
                    client,
                    "POST",
                    "/api/inbox/send",
                    acct_a,
                    json={"toUsername": u_b, "body": "Live DM over WS!"},
                )
                assert r_dm.status_code == 201
                sent_id = r_dm.json()["message"]["id"]

                ws_evt = ws_b.receive_json()
                assert ws_evt["type"] == "inbox.message"
                assert ws_evt["message"]["id"] == sent_id
                assert ws_evt["message"]["senderUsername"] == u_a
                assert ws_evt["message"]["body"] == "Live DM over WS!"

            assert play_ws.get_racer_watcher_count(race_id) == 0
    finally:
        # Re-attach global runtime_adapter services after TestClient lifespan shutdown
        # so subsequent tests using module-level TestClient(app) have live stores.
        runtime_adapter._attach_phase1_play_services()
        runtime_adapter._rate_buckets.clear()
        with inbox._svc.rate_lock:
            inbox._svc.rate_buckets.clear()


# ---------------------------------------------------------------------------
# 5. Recursive Study Variations & Shapes persistence + recursive PGN export
# ---------------------------------------------------------------------------


def test_study_recursive_variations_shapes_and_pgn_export(env: dict[str, Any]) -> None:
    client = env["client"]
    alice = env["alice"]

    r_study = _req(client, "POST", "/api/studies", alice, json={"name": "Branching Prep", "visibility": "public"})
    assert r_study.status_code == 200
    study_id = r_study.json()["study"]["id"]
    chap_id = r_study.json()["chapters"][0]["id"]

    # Build a 3-level nested variation tree with NAGs, comments, arrows, and circles.
    nodes = [
        {
            "id": "m1",
            "ply": 1,
            "san": "e4",
            "uci": "e2e4",
            "fen": "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1",
            "nags": ["!"],
            "comment": "Mainline king pawn",
            "shapes": [
                {"brush": "green", "orig": "e2", "dest": "e4"},
                {"brush": "red", "orig": "d5"},
                {"brush": "paleBlue", "orig": "f7", "dest": "f7"},  # orig==dest normalizes to circle
            ],
            "variations": [
                [
                    {
                        "id": "v1_1",
                        "ply": 1,
                        "san": "d4",
                        "uci": "d2d4",
                        "comment": "Queen pawn sideline",
                        "shapes": [{"brush": "blue", "orig": "d2", "dest": "d4"}],
                    }
                ]
            ],
        },
        {
            "id": "m2",
            "ply": 2,
            "san": "e5",
            "uci": "e7e5",
            "variations": [
                [
                    {
                        "id": "v2_1",
                        "ply": 2,
                        "san": "c5",
                        "uci": "c7c5",
                        "nags": [5],
                        "comment": "Sicilian Defense",
                        "shapes": [{"brush": "yellow", "orig": "c7", "dest": "c5"}],
                        "variations": [
                            [
                                {
                                    "id": "v2_1_1",
                                    "ply": 2,
                                    "san": "e6",
                                    "uci": "e7e6",
                                    "comment": "French nested inside Sicilian",
                                },
                                {
                                    "id": "v2_1_2",
                                    "ply": 3,
                                    "san": "d4",
                                    "uci": "d2d4",
                                },
                            ]
                        ],
                    },
                    {
                        "id": "v2_2",
                        "ply": 3,
                        "san": "Nf3",
                        "uci": "g1f3",
                    },
                ]
            ],
        },
        {
            "id": "m3",
            "ply": 3,
            "san": "Nf3",
            "uci": "g1f3",
        },
    ]

    r_patch = _req(
        client,
        "PATCH",
        f"/api/studies/{study_id}/chapters/{chap_id}",
        alice,
        json={"name": "Repertoire Tree", "nodes": nodes},
    )
    assert r_patch.status_code == 200
    saved_nodes = r_patch.json()["chapter"]["nodes"]

    # Confirm recursive variations & normalized shapes persisted cleanly.
    assert saved_nodes[0]["shapes"] == [
        {"brush": "green", "orig": "e2", "dest": "e4"},
        {"brush": "red", "orig": "d5"},
        {"brush": "paleBlue", "orig": "f7"},
    ]
    assert saved_nodes[1]["variations"][0][0]["san"] == "c5"
    assert saved_nodes[1]["variations"][0][0]["variations"][0][0]["san"] == "e6"
    assert saved_nodes[1]["variations"][0][0]["variations"][0][1]["san"] == "d4"

    # Confirm PGN export emits recursive (...), $n NAGs, {comment}, [%cal ...], [%csl ...].
    r_pgn = _req(client, "GET", f"/api/studies/{study_id}/pgn", alice)
    assert r_pgn.status_code == 200
    pgn_text = r_pgn.text
    assert "$1" in pgn_text
    assert "$5" in pgn_text
    assert "[%cal Ge2e4]" in pgn_text
    assert "[%csl Rd5,Bf7]" in pgn_text
    assert "[%cal Bd2d4]" in pgn_text
    assert "[%cal Yc7c5]" in pgn_text
    assert "( 1. d4 {[%cal Bd2d4] Queen pawn sideline} )" in pgn_text
    assert "( 1... c5 $5 {[%cal Yc7c5] Sicilian Defense} ( 1... e6 {French nested inside Sicilian} 2. d4 ) 2. Nf3 )" in pgn_text

    # Round-trip exported movetext back through parse_pgn_to_nodes!
    _, body_text = community._split_headers(pgn_text)
    parsed_nodes, _ = community.parse_pgn_to_nodes(body_text)
    assert [n["san"] for n in parsed_nodes] == ["e4", "e5", "Nf3"]
    assert parsed_nodes[1]["variations"][0][0]["san"] == "c5"
    assert parsed_nodes[1]["variations"][0][0]["variations"][0][0]["san"] == "e6"

    # Depth cap (> 6) rejected with 400.
    deep: dict[str, Any] = {"ply": 1, "san": "e4"}
    cur = deep
    for _ in range(7):
        nxt: dict[str, Any] = {"ply": 1, "san": "d4"}
        cur["variations"] = [[nxt]]
        cur = nxt
    r_deep = _req(
        client,
        "PATCH",
        f"/api/studies/{study_id}/chapters/{chap_id}",
        alice,
        json={"nodes": [deep]},
    )
    assert r_deep.status_code == 400

    # Total node cap (> 1500) rejected with 413.
    too_many = [{"ply": i + 1, "san": "e4" if i % 2 == 0 else "e5"} for i in range(1501)]
    r_many = _req(
        client,
        "PATCH",
        f"/api/studies/{study_id}/chapters/{chap_id}",
        alice,
        json={"nodes": too_many},
    )
    assert r_many.status_code == 413


def test_play_guest_csrf_exempt_while_inbox_send_enforces_csrf(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """POST /api/play/guest is a pure stateless HMAC minter and must succeed with
    a cw_session cookie even without X-CW-CSRF (e.g. during SPA boot before
    /api/auth/me resolves), while authenticated mutations like POST /api/inbox/send
    MUST still enforce CSRF and return 403.
    """
    monkeypatch.setenv("SCIDB_PUBLIC_BETA", "1")
    monkeypatch.setenv("SCIDB_REQUIRE_AUTH", "1")
    monkeypatch.delenv("TYPESAFE_API_KEY", raising=False)

    runtime_adapter._attach_phase1_play_services()
    runtime_adapter._rate_buckets.clear()
    with inbox._svc.rate_lock:
        inbox._svc.rate_buckets.clear()

    try:
        with TestClient(runtime_adapter.app) as client:
            suffix = hex(int(time.time() * 1000))[-6:]
            acct = _register_and_auth(accounts.account_service, f"csrf_{suffix}")
            cookie_hdr = "; ".join(f"{k}={v}" for k, v in acct["cookies"].items())

            # Stateless guest minter succeeds without X-CW-CSRF even when cw_session cookie is present.
            r_guest = client.post("/api/play/guest", headers={"Cookie": cookie_hdr})
            assert r_guest.status_code == 200
            guest_body = r_guest.json()
            assert guest_body["guestId"].startswith("guest-")
            assert "." in guest_body["guestToken"]

            # Authenticated mutation without X-CW-CSRF MUST still be rejected with 403 csrf_failed!
            r_inbox = client.post(
                "/api/inbox/send",
                json={"toUsername": "someone", "body": "no csrf"},
                headers={"Cookie": cookie_hdr},
            )
            assert r_inbox.status_code == 403
            assert r_inbox.json()["detail"]["code"] == "csrf_failed"
    finally:
        runtime_adapter._attach_phase1_play_services()
        runtime_adapter._rate_buckets.clear()
        with inbox._svc.rate_lock:
            inbox._svc.rate_buckets.clear()
