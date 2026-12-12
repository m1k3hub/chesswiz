"""Phase 4 tests: Jev fair-play triage (stubbed, zero network), Studies,
Teams/Clubs, Simuls, Live PGN Broadcasts, and Fair-Play Moderator Queue.
"""

from __future__ import annotations

import asyncio
import json
import sys
import time
from pathlib import Path
from typing import Any

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient
from sqlalchemy import create_engine, update
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

_OPENING_REPORT_DIR = Path(__file__).resolve().parent.parent
if str(_OPENING_REPORT_DIR) not in sys.path:
    sys.path.insert(0, str(_OPENING_REPORT_DIR))

import accounts
import community
import jev_client
import moderation
import play_routes
import play_rules
from db.models import Base, IcsUser, PlayGameReview, PlayUserGame
from db.play_state import PlayStateStore
from play_service import PlayService


# ---------------------------------------------------------------------------
# Test harness fixture (isolated in-memory SQLite + real AccountService & PlayService)
# ---------------------------------------------------------------------------


def _register_and_auth(
    acct: accounts.AccountService,
    username: str,
    *,
    title: str | None = None,
) -> dict[str, Any]:
    user, raw_token, csrf = acct.register(username, "StrongPass!123")
    if title is not None:
        assert acct._session_factory is not None
        with acct._session_factory.begin() as session:
            session.execute(
                update(IcsUser).where(IcsUser.id == user["id"]).values(title=title)
            )
        user["title"] = title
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


@pytest.fixture()
def env(monkeypatch: pytest.MonkeyPatch, tmp_path: Path):
    monkeypatch.delenv("TYPESAFE_API_KEY", raising=False)
    monkeypatch.delenv("SCIDB_MODERATOR_USERNAMES", raising=False)

    db_url = f"sqlite:///{tmp_path}/phase4_community_mod.db"
    store = PlayStateStore(database_url=db_url)
    assert store.engine is not None and store.session_factory is not None
    Base.metadata.create_all(store.engine)
    sf = store.session_factory

    acct = accounts.AccountService(play_store=store)
    ps = PlayService(store=store, account_service=acct)

    events: list[dict[str, Any]] = []
    ps.subscribe(lambda evt: events.append(dict(evt)))

    community.attach_community_services(play_service=ps, account_service=acct, session_factory=sf)
    moderation.attach_moderation_services(play_service=ps, account_service=acct, session_factory=sf)

    app = FastAPI()
    app.include_router(community.router)
    app.include_router(moderation.router)
    client = TestClient(app)

    alice = _register_and_auth(acct, "alice_p4")
    bob = _register_and_auth(acct, "bob_p4")
    carol = _register_and_auth(acct, "carol_p4")
    mod = _register_and_auth(acct, "mod_p4", title="MOD")

    yield {
        "client": client,
        "acct": acct,
        "ps": ps,
        "store": store,
        "sf": sf,
        "events": events,
        "alice": alice,
        "bob": bob,
        "carol": carol,
        "mod": mod,
    }

    community.reset_community_services()
    moderation.reset_moderation_services()
    acct.close()
    store.close()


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


# ---------------------------------------------------------------------------
# 1. Stubbed Jev Fair-Play Triage tests (ZERO network!)
# ---------------------------------------------------------------------------


def test_jev_triage_high_confidence_cloud_and_strips_raw_chess_data() -> None:
    captured: list[tuple[str, dict[str, Any], float]] = []

    async def fake_post(url: str, payload: dict[str, Any], timeout: float) -> dict[str, Any]:
        captured.append((url, payload, timeout))
        return {
            "answers": {
                "triage": {
                    "choice": "review_high_engine",
                    "confidence": 0.91,
                    "probabilities": {
                        "review_high_engine": 0.91,
                        "review_low": 0.06,
                        "sandbagging": 0.01,
                        "likely_clean": 0.02,
                    },
                }
            }
        }

    # Deliberately pass forbidden fields (FEN, PGN, moves, username, chat) to prove they are stripped.
    raw_stats = {
        "acpl": 11,
        "accuracy": 97.8,
        "instantMoves": 9,
        "blurCount": 4,
        "moveTimeStdMs": 85.4,
        "movesCount": 32,
        "category": "cheat",
        "fen": "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1",
        "pgn": "1. e4 e5 2. Nf3 Nc6 3. Bb5 a6",
        "moves": ["e2e4", "e7e5"],
        "username": "secret_player_name",
        "note": "He definitely used Stockfish 17!",
    }

    res = asyncio.run(jev_client.triage_fair_play(raw_stats, http_post=fake_post))
    assert res["verdict"] == "review_high_engine"
    assert res["source"] == "jev"
    assert res["confidence"] == pytest.approx(0.91)
    assert res["advisoryOnly"] is True
    assert res["autoAction"] is None
    assert len(res["reasons"]) >= 1

    assert len(captured) == 1
    url, payload, _ = captured[0]
    assert url == "https://api.typesafe.ai/v1/systemone"
    assert payload["model"] == "jev-latest"
    state = payload["state"]
    assert len(state) <= jev_client.MAX_STATE_CHARS
    # Verify NO raw FEN, PGN, SAN/UCI moves, usernames, or free-text notes reached Jev.
    for forbidden in ("rnbqkbnr", "1. e4", "e2e4", "secret_player_name", "Stockfish"):
        assert forbidden not in state


def test_jev_triage_abstains_below_070_and_falls_back() -> None:
    async def low_conf_post(url: str, payload: dict[str, Any], timeout: float) -> dict[str, Any]:
        return {
            "answers": {
                "triage": {
                    "choice": "review_high_engine",
                    "confidence": 0.54,
                    "probabilities": {"review_high_engine": 0.54, "likely_clean": 0.46},
                }
            }
        }

    # Numeric stats look clean, so abstained Jev response MUST fall back to likely_clean!
    res = asyncio.run(
        jev_client.triage_fair_play(
            {
                "acpl": 42,
                "accuracy": 79.0,
                "instantMoves": 1,
                "blurCount": 0,
                "moveTimeStdMs": 2400.0,
                "movesCount": 28,
                "category": "cheat",
            },
            http_post=low_conf_post,
        )
    )
    assert res["source"] == "fallback"
    assert res["verdict"] == "likely_clean"
    assert res["confidence"] is None
    assert res["advisoryOnly"] is True
    assert res["autoAction"] is None
    assert res["reasons"]


def test_jev_triage_error_and_deterministic_fallbacks(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("TYPESAFE_API_KEY", raising=False)

    async def exploding_post(url: str, payload: dict[str, Any], timeout: float) -> dict[str, Any]:
        raise TimeoutError("simulated timeout")

    # 1. Error fallback -> review_high_engine via accuracy/ACPL
    r_engine = asyncio.run(
        jev_client.triage_fair_play(
            {"accuracy": 97.5, "acpl": 12, "movesCount": 24, "instantMoves": 0, "blurCount": 0, "category": "cheat"},
            http_post=exploding_post,
        )
    )
    assert r_engine["source"] == "fallback"
    assert r_engine["verdict"] == "review_high_engine"
    assert r_engine["advisoryOnly"] is True
    assert any("accuracy" in reason.lower() for reason in r_engine["reasons"])

    # 2. Missing key -> review_high_engine via timing + blur
    r_timing = asyncio.run(
        jev_client.triage_fair_play(
            {"accuracy": None, "acpl": None, "movesCount": 18, "instantMoves": 8, "blurCount": 3, "category": "cheat"}
        )
    )
    assert r_timing["source"] == "fallback"
    assert r_timing["verdict"] == "review_high_engine"
    assert any("instant" in reason.lower() for reason in r_timing["reasons"])

    # 3. Missing key -> sandbagging via category AND via early resign pattern
    r_sand_cat = asyncio.run(
        jev_client.triage_fair_play({"movesCount": 5, "category": "sandbagging"})
    )
    assert r_sand_cat["verdict"] == "sandbagging"
    assert r_sand_cat["source"] == "fallback"

    r_sand_resign = asyncio.run(
        jev_client.triage_fair_play({"movesCount": 4, "earlyResigns": 4, "category": "cheat"})
    )
    assert r_sand_resign["verdict"] == "sandbagging"
    assert any("resign" in reason.lower() for reason in r_sand_resign["reasons"])

    # 4. Missing key -> review_low via blur or instant moves
    r_low = asyncio.run(
        jev_client.triage_fair_play({"movesCount": 20, "instantMoves": 5, "blurCount": 1, "category": "cheat"})
    )
    assert r_low["verdict"] == "review_low"
    assert r_low["source"] == "fallback"

    # 5. Missing key -> likely_clean
    r_clean = asyncio.run(
        jev_client.triage_fair_play({"accuracy": 74.0, "acpl": 55, "movesCount": 25, "instantMoves": 0, "blurCount": 0, "category": "abuse"})
    )
    assert r_clean["verdict"] == "likely_clean"
    assert r_clean["source"] == "fallback"
    assert r_clean["autoAction"] is None


# ---------------------------------------------------------------------------
# 2. Studies CRUD, Visibility, Chapters, PGN Export & WS Events
# ---------------------------------------------------------------------------


def test_studies_crud_visibility_chapters_and_pgn_export(env: dict[str, Any]) -> None:
    client = env["client"]
    alice, bob = env["alice"], env["bob"]
    events = env["events"]

    # Auth required + CSRF required on cookie auth
    assert client.post("/api/studies", json={"name": "NoAuth"}).status_code == 401
    cookie_hdr = "; ".join(f"{k}={v}" for k, v in alice["cookies"].items())
    r_nocsrf = client.post("/api/studies", json={"name": "NoCSRF"}, headers={"Cookie": cookie_hdr})
    assert r_nocsrf.status_code == 403

    # Create public study -> creates initial Chapter 1
    r = _req(client, "POST", "/api/studies", alice, json={
        "name": 'Sicilian "Najdorf" Repertoire',
        "description": "Sharp lines for Black",
        "visibility": "public",
    })
    assert r.status_code == 200
    body = r.json()
    study_id = body["study"]["id"]
    assert body["study"]["visibility"] == "public"
    assert body["study"]["isOwner"] is True
    assert len(body["chapters"]) == 1
    assert body["chapters"][0]["initialFen"] == play_rules.START_FEN
    assert body["chapters"][0]["nodes"] == []
    chap1_id = body["chapters"][0]["id"]

    # Create private & unlisted studies for visibility checks
    r_priv = _req(client, "POST", "/api/studies", alice, json={"name": "Secret Prep", "visibility": "private"})
    assert r_priv.status_code == 200
    priv_id = r_priv.json()["study"]["id"]

    r_unlisted = _req(client, "POST", "/api/studies", alice, json={"name": "Coach Link", "visibility": "unlisted"})
    assert r_unlisted.status_code == 200
    unlisted_id = r_unlisted.json()["study"]["id"]

    # List visibility: Alice sees all 3; Bob/anon sees only public
    alice_ids = {s["id"] for s in _req(client, "GET", "/api/studies", alice).json()["studies"]}
    assert {study_id, priv_id, unlisted_id}.issubset(alice_ids)
    bob_ids = {s["id"] for s in _req(client, "GET", "/api/studies", bob).json()["studies"]}
    assert study_id in bob_ids
    assert priv_id not in bob_ids
    assert unlisted_id not in bob_ids

    # Private study returns 403 to non-owner & anon (including PGN export!)
    assert _req(client, "GET", f"/api/studies/{priv_id}", bob).status_code == 403
    assert _req(client, "GET", f"/api/studies/{priv_id}/pgn", bob).status_code == 403
    assert client.get(f"/api/studies/{priv_id}").status_code == 403
    assert _req(client, "GET", f"/api/studies/{priv_id}", alice).status_code == 200

    # Unlisted study is accessible directly by URL
    assert _req(client, "GET", f"/api/studies/{unlisted_id}", bob).status_code == 200

    # Non-owner cannot add chapter, patch chapter, or delete study
    assert _req(client, "POST", f"/api/studies/{study_id}/chapters", bob, json={"name": "Hijack"}).status_code == 403
    assert _req(client, "PATCH", f"/api/studies/{study_id}/chapters/{chap1_id}", bob, json={"name": "Hijack"}).status_code == 403
    assert _req(client, "DELETE", f"/api/studies/{study_id}", bob).status_code == 403

    # Owner adds Chapter 2 with PGN (moves, NAG, comment, arrow, variation)
    r_ch2 = _req(client, "POST", f"/api/studies/{study_id}/chapters", alice, json={
        "name": "6. Bg5 Mainline",
        "orientation": "black",
        "pgn": "1. e4! {Best by test [%cal Ge2e4]} c5 (1... e5 2. Nf3) 2. Nf3 d6 3. d4 cxd4 4. Nxd4 Nf6 5. Nc3 a6 6. Bg5",
    })
    assert r_ch2.status_code == 200
    ch2 = r_ch2.json()["chapter"]
    assert ch2["orientation"] == "black"
    assert len(ch2["nodes"]) == 11
    assert ch2["nodes"][0]["san"] == "e4"
    assert ch2["nodes"][0]["uci"] == "e2e4"
    assert ch2["nodes"][0]["nags"] == [1]
    assert "Best by test" in ch2["nodes"][0]["comment"]
    assert ch2["nodes"][0]["shapes"] == [{"brush": "green", "orig": "e2", "dest": "e4"}]
    assert len(ch2["nodes"][1]["variations"]) == 1
    assert ch2["nodes"][1]["variations"][0][0]["san"] == "e5"

    # Owner patches Chapter 1 with structured nodes (glyph NAGs + arrow + comment) -> emits WS event
    events.clear()
    r_patch = _req(client, "PATCH", f"/api/studies/{study_id}/chapters/{chap1_id}", alice, json={
        "name": "Intro Line",
        "nodes": [
            {
                "ply": 1,
                "san": "e4",
                "uci": "e2e4",
                "fen": "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1",
                "nags": ["!!"],
                "comment": "King pawn opening",
                "shapes": [{"brush": "red", "orig": "d5"}],
            }
        ],
    })
    assert r_patch.status_code == 200
    patched = r_patch.json()["chapter"]
    assert patched["name"] == "Intro Line"
    assert patched["nodes"][0]["nags"] == [3]
    assert any(e.get("type") == "study.chapter.updated" and e.get("studyId") == study_id for e in events)

    # Oversized PGN rejected with 413
    r_big = _req(client, "PATCH", f"/api/studies/{study_id}/chapters/{chap1_id}", alice, json={
        "pgn": "1. e4 " + ("{x}" * 100_000),
    })
    assert r_big.status_code == 413

    # Multi-chapter PGN export: safe filename, text/plain utf-8, both chapters present
    r_pgn = _req(client, "GET", f"/api/studies/{study_id}/pgn", bob)
    assert r_pgn.status_code == 200
    assert r_pgn.headers["content-type"].startswith("text/plain")
    disp = r_pgn.headers["content-disposition"]
    assert 'attachment; filename="' in disp and disp.endswith('.pgn"')
    assert "\n" not in disp and "\r" not in disp
    assert "Intro Line" in r_pgn.text
    assert "6. Bg5 Mainline" in r_pgn.text
    assert "$3" in r_pgn.text
    assert "King pawn opening" in r_pgn.text
    assert "[%csl Rd5]" in r_pgn.text

    # Owner deletes study -> 404 thereafter
    assert _req(client, "DELETE", f"/api/studies/{study_id}", alice).status_code == 200
    assert _req(client, "GET", f"/api/studies/{study_id}", alice).status_code == 404


# ---------------------------------------------------------------------------
# 3. Teams / Clubs
# ---------------------------------------------------------------------------


def test_teams_slug_validation_join_leave_and_leader_protection(env: dict[str, Any]) -> None:
    client = env["client"]
    alice, bob = env["alice"], env["bob"]

    # Auth required
    assert client.post("/api/teams", json={"name": "Club", "slug": "club-one"}).status_code == 401

    # Invalid slugs -> 400
    for bad_slug in ("ab", "UPPER", "has space", "bad_underscore", "a" * 33):
        r_bad = _req(client, "POST", "/api/teams", alice, json={"name": "Good Name", "slug": bad_slug})
        assert r_bad.status_code == 400, f"expected 400 for {bad_slug}"

    # Create valid team -> creator is leader, memberCount=1
    r = _req(client, "POST", "/api/teams", alice, json={
        "name": "Chesswiz Masters",
        "slug": "chesswiz-masters",
        "description": "Weekly arenas & study sessions",
    })
    assert r.status_code == 200
    data = r.json()
    assert data["team"]["slug"] == "chesswiz-masters"
    assert data["team"]["memberCount"] == 1
    assert data["isMember"] is True
    assert data["myRole"] == "leader"

    # Duplicate slug -> 409
    assert _req(client, "POST", "/api/teams", bob, json={"name": "Other", "slug": "chesswiz-masters"}).status_code == 409

    # Last leader cannot orphan an empty team -> 400
    r_orphan = _req(client, "POST", "/api/teams/chesswiz-masters/leave", alice)
    assert r_orphan.status_code == 400
    assert r_orphan.json()["detail"]["code"] == "last_leader"

    # Bob joins (idempotent on second join)
    r_join1 = _req(client, "POST", "/api/teams/chesswiz-masters/join", bob)
    assert r_join1.status_code == 200
    assert r_join1.json()["team"]["memberCount"] == 2
    assert r_join1.json()["isMember"] is True
    r_join2 = _req(client, "POST", "/api/teams/chesswiz-masters/join", bob)
    assert r_join2.status_code == 200
    assert r_join2.json()["team"]["memberCount"] == 2

    # List teams search
    listed = client.get("/api/teams?q=masters").json()["teams"]
    assert len(listed) == 1 and listed[0]["memberCount"] == 2

    # Bob leaves -> memberCount=1, isMember=False
    r_leave = _req(client, "POST", "/api/teams/chesswiz-masters/leave", bob)
    assert r_leave.status_code == 200
    assert r_leave.json()["team"]["memberCount"] == 1
    assert r_leave.json()["isMember"] is False

    # Bob rejoins and Alice leaves -> leadership cleanly transfers to Bob (no orphan!)
    assert _req(client, "POST", "/api/teams/chesswiz-masters/join", bob).status_code == 200
    r_xfer = _req(client, "POST", "/api/teams/chesswiz-masters/leave", alice)
    assert r_xfer.status_code == 200
    assert r_xfer.json()["team"]["memberCount"] == 1
    assert r_xfer.json()["team"]["leaderId"] == bob["user"]["id"]
    assert r_xfer.json()["members"][0]["role"] == "leader"


# ---------------------------------------------------------------------------
# 4. Simuls (create, join, accept/reject, start -> live PlayMatch + extra clock)
# ---------------------------------------------------------------------------


def test_simuls_lifecycle_and_spawning_real_matches_with_extra_host_clock(env: dict[str, Any]) -> None:
    client = env["client"]
    ps = env["ps"]
    events = env["events"]
    alice, bob, carol = env["alice"], env["bob"], env["carol"]

    # Invalid clockExtraMinutes -> 400
    r_bad = _req(client, "POST", "/api/simuls", alice, json={
        "name": "Invalid Extra",
        "variant": "standard",
        "timeControl": {"baseSeconds": 300, "incrementSeconds": 2},
        "clockExtraMinutes": 61,
    })
    assert r_bad.status_code == 400

    # Host creates simul with 10 extra minutes
    r = _req(client, "POST", "/api/simuls", alice, json={
        "name": "Friday Night Simul",
        "variant": "standard",
        "timeControl": {"baseSeconds": 300, "incrementSeconds": 3},
        "clockExtraMinutes": 10,
    })
    assert r.status_code == 200
    simul_id = r.json()["simul"]["id"]
    assert r.json()["simul"]["status"] == "open"
    assert r.json()["simul"]["clockExtraMinutes"] == 10

    # Host cannot join own simul; cannot start with 0 accepted applicants
    assert _req(client, "POST", f"/api/simuls/{simul_id}/join", alice).status_code == 400
    assert _req(client, "POST", f"/api/simuls/{simul_id}/start", alice).status_code == 400

    # Bob & Carol join
    assert _req(client, "POST", f"/api/simuls/{simul_id}/join", bob).status_code == 200
    assert _req(client, "POST", f"/api/simuls/{simul_id}/join", carol).status_code == 200

    # Non-host cannot accept or start
    assert _req(client, "POST", f"/api/simuls/{simul_id}/accept/{bob['user']['id']}", bob).status_code == 403
    assert _req(client, "POST", f"/api/simuls/{simul_id}/start", bob).status_code == 403

    # Host accepts Bob and rejects Carol
    r_acc = _req(client, "POST", f"/api/simuls/{simul_id}/accept/{bob['user']['id']}", alice)
    assert r_acc.status_code == 200
    assert r_acc.json()["simul"]["acceptedCount"] == 1

    r_rej = _req(client, "POST", f"/api/simuls/{simul_id}/reject/{carol['user']['id']}", alice)
    assert r_rej.status_code == 200

    # Start simul -> spawns real PlayMatch for Bob ONLY with host extra clock & match.paired WS event
    events.clear()
    r_start = _req(client, "POST", f"/api/simuls/{simul_id}/start", alice)
    assert r_start.status_code == 200
    started = r_start.json()
    assert started["simul"]["status"] == "started"
    assert len(started["matches"]) == 1
    match = started["matches"][0]
    match_id = match["id"]

    # Verify host (white) gets 300s + 600s = 900_000ms, challenger (black) gets 300_000ms
    assert match["white"]["id"] == alice["user"]["id"]
    assert match["black"]["id"] == bob["user"]["id"]
    assert match["clocks"]["whiteMs"] == 900_000
    assert match["clocks"]["blackMs"] == 300_000

    # Verify match_id persisted on Bob's applicant row and NOT on Carol's
    by_uid = {a["userId"]: a for a in started["applicants"]}
    assert by_uid[bob["user"]["id"]]["matchId"] == match_id
    assert by_uid[carol["user"]["id"]]["matchId"] is None

    # Verify PlayService actually holds the live playable match AND emitted match.paired
    live = ps.get_match(match_id)
    assert live is not None
    assert live["status"] == "playing"
    assert live["clocks"]["whiteMs"] == 900_000
    assert any(
        e.get("type") == "match.paired" and (e.get("match") or {}).get("id") == match_id
        for e in events
    )

    # Filter list by status=started
    listed = client.get("/api/simuls?status=started").json()["simuls"]
    assert any(s["id"] == simul_id for s in listed)


# ---------------------------------------------------------------------------
# 5. Broadcasts (create, multi-game PGN push, owner gate, size limit)
# ---------------------------------------------------------------------------


def test_broadcasts_create_and_multi_game_pgn_push(env: dict[str, Any]) -> None:
    client = env["client"]
    alice, bob = env["alice"], env["bob"]
    events = env["events"]

    r = _req(client, "POST", "/api/broadcasts", alice, json={
        "name": "Spring Open Round 1",
        "description": "Live top boards",
    })
    assert r.status_code == 200
    bid = r.json()["broadcast"]["id"]
    assert r.json()["broadcast"]["status"] == "live"
    assert r.json()["games"] == []

    # Non-owner cannot push PGN
    assert _req(client, "PUT", f"/api/broadcasts/{bid}/pgn", bob, json={"pgn": "1. e4 e5 *"}).status_code == 403

    multi_pgn = (
        '[Event "Spring Open"]\n'
        '[Round "1.1"]\n'
        '[White "GM Alpha"]\n'
        '[Black "GM Beta"]\n'
        '[ECO "C65"]\n'
        '[Result "1-0"]\n\n'
        '1. e4 e5 2. Nf3 Nc6 3. Bb5 Nf6 1-0\n\n'
        '[Event "Spring Open"]\n'
        '[Round "1.2"]\n'
        '[White "IM Gamma"]\n'
        '[Black "IM Delta"]\n'
        '[ECO "D30"]\n'
        '[Result "*"]\n\n'
        '1. d4 d5 2. c4 e6 *\n'
    )
    events.clear()
    r_push = _req(client, "PUT", f"/api/broadcasts/{bid}/pgn", alice, json={"pgn": multi_pgn})
    assert r_push.status_code == 200
    body = r_push.json()
    assert body["broadcast"]["gameCount"] == 2
    assert len(body["games"]) == 2

    g0, g1 = body["games"]
    assert g0["white"] == "GM Alpha"
    assert g0["black"] == "GM Beta"
    assert g0["eco"] == "C65"
    assert g0["result"] == "1-0"
    assert g0["moves"] == ["e4", "e5", "Nf3", "Nc6", "Bb5", "Nf6"]
    assert g0["uci"] == ["e2e4", "e7e5", "g1f3", "b8c6", "f1b5", "g8f6"]
    assert g0["fen"] != play_rules.START_FEN
    assert g1["white"] == "IM Gamma"
    assert g1["result"] == "*"
    assert g1["moves"] == ["d4", "d5", "c4", "e6"]
    assert any(e.get("type") == "broadcast.updated" and e.get("broadcastId") == bid for e in events)

    # Oversized PGN (>512 KiB) -> 413
    r_big = _req(client, "PUT", f"/api/broadcasts/{bid}/pgn", alice, json={"pgn": "x" * (513 * 1024)})
    assert r_big.status_code == 413

    # GET detail returns parsed games to anonymous spectator
    r_get = client.get(f"/api/broadcasts/{bid}")
    assert r_get.status_code == 200
    assert len(r_get.json()["games"]) == 2
    assert r_get.json()["isOwner"] is False


# ---------------------------------------------------------------------------
# 6. Fair-Play Moderation Queue, Auth Gates, Stats Extraction & Resolution
# ---------------------------------------------------------------------------


def test_moderation_auth_gates_prioritization_and_resolution(
    env: dict[str, Any],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client = env["client"]
    ps = env["ps"]
    sf = env["sf"]
    alice, bob, carol, mod = env["alice"], env["bob"], env["carol"], env["mod"]

    # Unauthenticated -> 401 on reports, queue, resolve
    assert client.post("/api/reports", json={"targetUsername": "bob_p4", "category": "cheat"}).status_code == 401
    assert client.get("/api/mod/queue").status_code == 401
    assert client.post("/api/mod/reports/rep-1/resolve", json={"decision": "dismiss"}).status_code == 401

    # Guest token -> 401 (must be non-guest account!)
    guest_tok = play_routes.sign_guest_id("guest-abc123")
    assert client.get("/api/mod/queue", headers={"X-Play-Guest-Token": guest_tok}).status_code == 401
    assert client.post(
        "/api/reports",
        json={"targetUsername": "bob_p4", "category": "cheat"},
        headers={"X-Play-Guest-Token": guest_tok},
    ).status_code == 401

    # Regular authenticated user -> 403 on queue & resolve
    assert _req(client, "GET", "/api/mod/queue", alice).status_code == 403
    assert _req(client, "POST", "/api/mod/reports/rep-1/resolve", alice, json={"decision": "dismiss"}).status_code == 403

    # Validation checks on POST /api/reports
    assert _req(client, "POST", "/api/reports", alice, json={"targetUsername": "alice_p4", "category": "cheat"}).status_code == 400
    assert _req(client, "POST", "/api/reports", alice, json={"targetUsername": "bob_p4", "category": "invalid"}).status_code == 400
    assert _req(client, "POST", "/api/reports", alice, json={"targetUsername": "nobody_here", "category": "cheat"}).status_code == 404
    assert _req(client, "POST", "/api/reports", alice, json={"targetUsername": "bob_p4", "category": "cheat", "note": "x" * 501}).status_code == 400

    # Create a real match where Bob plays White with suspicious timing + high-accuracy PlayGameReview
    match = community.create_play_match(
        white={"id": bob["user"]["id"], "username": bob["user"]["username"], "name": bob["user"]["username"]},
        black={"id": alice["user"]["id"], "username": alice["user"]["username"], "name": alice["user"]["username"]},
        variant="standard",
        time_control={"kind": "blitz", "baseSeconds": 300, "incrementSeconds": 0},
        start_fen=play_rules.START_FEN,
        white_clock_ms=300_000,
        black_clock_ms=300_000,
        meta={},
    )
    mid = match["id"]
    with ps._lock:
        rec = ps._records[mid]
        rec["anticheat"]["w"] = {"times": [120] * 20, "instant": 9}
        rec["anticheat"]["blur"]["w"] = 4
    with sf.begin() as session:
        session.merge(PlayGameReview(
            match_id=mid,
            status="complete",
            payload_json=json.dumps({
                "status": "complete",
                "matchId": mid,
                "total": 40,
                "whiteAccuracy": 98.4,
                "blackAccuracy": 76.2,
                "whiteAcpl": 8,
                "blackAcpl": 54,
            }),
        ))

    # Spy on jev_client.triage_fair_play to confirm ONLY numeric stats + category are passed (zero FEN/PGN!)
    seen_stats: list[dict[str, Any]] = []
    real_triage = jev_client.triage_fair_play

    async def spy_triage(stats: dict[str, Any], **kwargs: Any) -> dict[str, Any]:
        seen_stats.append(dict(stats))
        return await real_triage(stats, **kwargs)

    monkeypatch.setattr(jev_client, "triage_fair_play", spy_triage)

    # 1) High-engine report (with matchId)
    r_high = _req(client, "POST", "/api/reports", alice, json={
        "targetUsername": "bob_p4",
        "matchId": mid,
        "category": "cheat",
        "note": "Played 20 instant engine moves",
    })
    assert r_high.status_code == 200
    rep_high = r_high.json()["report"]
    assert rep_high["triage"]["verdict"] == "review_high_engine"
    assert rep_high["triage"]["source"] == "fallback"
    assert rep_high["stats"]["accuracy"] == pytest.approx(98.4)
    assert rep_high["stats"]["acpl"] == pytest.approx(8.0)
    assert rep_high["stats"]["instantMoves"] == 9
    assert rep_high["stats"]["blurCount"] == 4
    assert rep_high["status"] == "open"
    assert rep_high["decision"] is None

    # Confirm spy received strictly structured numeric stats + category (NO FEN/PGN/moves/note/usernames)
    assert set(seen_stats[-1].keys()) <= {
        "acpl", "accuracy", "instantMoves", "blurCount", "moveTimeStdMs", "movesCount", "earlyResigns", "category",
    }
    # Confirm NEVER auto-banned: Bob's match is still playing and his session still works!
    assert ps.get_match(mid)["status"] == "playing"
    assert _req(client, "GET", "/api/studies", bob).status_code == 200

    # 2) Likely-clean report
    r_clean = _req(client, "POST", "/api/reports", alice, json={
        "targetUsername": "carol_p4",
        "category": "abuse",
        "note": "Rude emote",
    })
    assert r_clean.status_code == 200
    rep_clean = r_clean.json()["report"]
    assert rep_clean["triage"]["verdict"] == "likely_clean"

    # 3) Sandbagging report (via category)
    r_sand = _req(client, "POST", "/api/reports", bob, json={
        "targetUsername": "carol_p4",
        "category": "sandbagging",
        "note": "Resigned move 2 repeatedly",
    })
    assert r_sand.status_code == 200
    rep_sand = r_sand.json()["report"]
    assert rep_sand["triage"]["verdict"] == "sandbagging"

    # 4) Review-low report (via blur flag on another match)
    m2 = community.create_play_match(
        white={"id": carol["user"]["id"], "username": carol["user"]["username"], "name": carol["user"]["username"]},
        black={"id": bob["user"]["id"], "username": bob["user"]["username"], "name": bob["user"]["username"]},
        variant="standard",
        time_control={"kind": "blitz", "baseSeconds": 300, "incrementSeconds": 0},
        start_fen=play_rules.START_FEN,
        white_clock_ms=300_000,
        black_clock_ms=300_000,
        meta={},
    )
    with ps._lock:
        ps._records[m2["id"]]["anticheat"]["blur"]["w"] = 3
    r_low = _req(client, "POST", "/api/reports", bob, json={
        "targetUsername": "carol_p4",
        "matchId": m2["id"],
        "category": "cheat",
    })
    assert r_low.status_code == 200
    rep_low = r_low.json()["report"]
    assert rep_low["triage"]["verdict"] == "review_low"

    # MOD queue returns reports prioritized: review_high_engine > sandbagging > review_low > likely_clean
    r_q = _req(client, "GET", "/api/mod/queue?status=open", mod)
    assert r_q.status_code == 200
    verdicts = [r["triage"]["verdict"] for r in r_q.json()["reports"]]
    assert verdicts == ["review_high_engine", "sandbagging", "review_low", "likely_clean"]

    # SCIDB_MODERATOR_USERNAMES env var also grants moderator access to a regular user
    monkeypatch.setenv("SCIDB_MODERATOR_USERNAMES", "alice_p4, other_mod")
    assert _req(client, "GET", "/api/mod/queue", alice).status_code == 200
    monkeypatch.delenv("SCIDB_MODERATOR_USERNAMES")
    assert _req(client, "GET", "/api/mod/queue", alice).status_code == 403

    # MOD resolves the high-priority report
    assert _req(
        client, "POST", f"/api/mod/reports/{rep_high['id']}/resolve", mod, json={"decision": "auto_ban"}
    ).status_code == 400
    r_res = _req(
        client,
        "POST",
        f"/api/mod/reports/{rep_high['id']}/resolve",
        mod,
        json={"decision": "mark_fair_play", "note": "Reviewed games manually"},
    )
    assert r_res.status_code == 200
    resolved = r_res.json()["report"]
    assert resolved["status"] == "resolved"
    assert resolved["decision"] == "mark_fair_play"
    assert resolved["moderatorId"] == mod["user"]["id"]
    assert resolved["moderatorNote"] == "Reviewed games manually"
    assert resolved["resolvedAt"] is not None

    # Open queue now has 3 reports; resolved queue has 1; all has 4
    assert len(_req(client, "GET", "/api/mod/queue?status=open", mod).json()["reports"]) == 3
    res_list = _req(client, "GET", "/api/mod/queue?status=resolved", mod).json()["reports"]
    assert len(res_list) == 1 and res_list[0]["id"] == rep_high["id"]
    assert len(_req(client, "GET", "/api/mod/queue?status=all", mod).json()["reports"]) == 4


def test_reports_rate_limit_returns_429(env: dict[str, Any], monkeypatch: pytest.MonkeyPatch) -> None:
    client = env["client"]
    alice = env["alice"]
    monkeypatch.setattr(moderation, "REPORT_USER_RATE_LIMIT", 2)

    assert _req(client, "POST", "/api/reports", alice, json={"targetUsername": "bob_p4", "category": "stall"}).status_code == 200
    assert _req(client, "POST", "/api/reports", alice, json={"targetUsername": "carol_p4", "category": "stall"}).status_code == 200
    r3 = _req(client, "POST", "/api/reports", alice, json={"targetUsername": "bob_p4", "category": "stall"})
    assert r3.status_code == 429
    assert r3.json()["detail"]["code"] == "rate_limited"


def test_simul_uses_create_custom_match_when_available(
    env: dict[str, Any],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client = env["client"]
    ps = env["ps"]
    alice, bob = env["alice"], env["bob"]
    calls: list[dict[str, Any]] = []

    def fake_create_custom_match(white, black, **kwargs):
        calls.append({"white": white, "black": black, **kwargs})
        base_ms = int(kwargs["time_control"]["baseSeconds"]) * 1000
        return {
            "id": "match-custom-1",
            "white": white,
            "black": black,
            "variant": kwargs["variant"],
            "timeControl": kwargs["time_control"],
            "status": "playing",
            "clocks": {
                "whiteMs": base_ms + int(kwargs.get("white_extra_ms", 0)),
                "blackMs": base_ms + int(kwargs.get("black_extra_ms", 0)),
            },
        }

    monkeypatch.setattr(ps, "create_custom_match", fake_create_custom_match, raising=False)

    r = _req(client, "POST", "/api/simuls", alice, json={
        "name": "Custom Match Simul",
        "variant": "kingOfTheHill",
        "timeControl": {"baseSeconds": 180, "incrementSeconds": 2},
        "clockExtraMinutes": 5,
    })
    assert r.status_code == 200
    simul_id = r.json()["simul"]["id"]
    assert _req(client, "POST", f"/api/simuls/{simul_id}/join", bob).status_code == 200
    assert _req(client, "POST", f"/api/simuls/{simul_id}/accept/{bob['user']['id']}", alice).status_code == 200
    r_start = _req(client, "POST", f"/api/simuls/{simul_id}/start", alice)
    assert r_start.status_code == 200
    assert len(calls) == 1
    assert calls[0]["variant"] == "kingOfTheHill"
    assert calls[0]["white_extra_ms"] == 300_000
    assert calls[0]["black_extra_ms"] == 0
    assert calls[0]["emit_type"] == "match.paired"
    assert r_start.json()["matches"][0]["clocks"]["whiteMs"] == 480_000
    assert r_start.json()["matches"][0]["clocks"]["blackMs"] == 180_000


def test_moderation_detects_early_resign_sandbagging_from_user_games(env: dict[str, Any]) -> None:
    client = env["client"]
    sf = env["sf"]
    alice, bob = env["alice"], env["bob"]
    now = int(time.time() * 1000)

    # Seed 4 rapid losses (<= 6 moves) for Bob in PlayUserGame
    with sf.begin() as session:
        for i in range(4):
            session.add(PlayUserGame(
                match_id=f"m-early-{i}",
                user_id=bob["user"]["id"],
                opponent_id=alice["user"]["id"],
                opponent_name=alice["user"]["username"],
                perf="blitz",
                variant="standard",
                rated=True,
                color="white",
                result="0-1",
                outcome="loss",
                moves_count=3,
                eco="",
                opening="",
                created_at=now - (4 - i) * 1000,
                finished_at=now - (4 - i) * 1000 + 500,
            ))

    # Even when reported under category="cheat", rapid-resign stats trigger sandbagging fallback!
    r = _req(client, "POST", "/api/reports", alice, json={
        "targetUsername": "bob_p4",
        "category": "cheat",
        "note": "Keeps resigning on move 3",
    })
    assert r.status_code == 200
    rep = r.json()["report"]
    assert rep["triage"]["verdict"] == "sandbagging"
    assert rep["stats"]["earlyResigns"] == 4
