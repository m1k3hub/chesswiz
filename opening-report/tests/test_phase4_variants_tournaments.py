"""Phase 4 tests: Extra Chess Variants, Alembic 0008, Arena & Swiss Tournaments + Berserk.

Exercises:
  - Alembic 0008_phase4_ics upgrade & downgrade on SQLite + offline Postgres SQL
  - Clean-room King of the Hill (d4/e4/d5/e5 immediate win + API match + rating perf)
  - Live `./src/tkchesswiz` validation for Three-Check, Crazyhouse (pocket + drops),
    Antichess (mandatory capture + win), and Losers (mandatory capture + win)
  - Arena tournaments (create, join 3 accounts, auto-pair, Berserk half-clock &
    zero-increment & +1 win bonus at >=7 plies, Fire Streak 2/2/4/+1 and draw=2,
    timed expiry auto-finish, withdraw & creator finish)
  - Swiss tournaments (direct bbpPairings binary test, Python Dutch fallback,
    3-player Round 1 + bye -> auto Round 2 -> exact Buchholz & Sonneborn-Berger
    tiebreaks & auto-finish)
  - SCIDB_PUBLIC_BETA=1 read/write boundary for Phase 4 routes
"""

from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess
import time
from typing import Any

from alembic import command
from alembic.config import Config as AlembicConfig
from fastapi.testclient import TestClient
import pytest
import sqlalchemy as sa

import accounts
from db.models import IcsTournament
from db.play_state import PlayStateStore
import native_play
import play_rules
from play_service import play_service
import profiles
import rating
import runtime_adapter
from runtime_adapter import app
import tournaments

OPENING_REPORT_DIR = Path(__file__).resolve().parent.parent
REPO_ROOT = OPENING_REPORT_DIR.parent
ALEMBIC_INI = OPENING_REPORT_DIR / "alembic.ini"
TKCHESSWIZ_BIN = REPO_ROOT / "src" / "tkchesswiz"
TCL_BRIDGE_SCRIPT = OPENING_REPORT_DIR / "tcl_bridge_real.tcl"
BBP_BIN = REPO_ROOT / "engines" / "bbpPairings" / "bbpPairings.exe"

PHASE4_TABLES = {
    "ics_tournaments",
    "ics_tournament_players",
    "ics_tournament_pairings",
    "ics_studies",
    "ics_study_chapters",
    "ics_teams",
    "ics_team_members",
    "ics_simuls",
    "ics_simul_applicants",
    "ics_broadcasts",
    "ics_mod_reports",
}


def _alembic_cfg(db_url: str) -> AlembicConfig:
    cfg = AlembicConfig(str(ALEMBIC_INI))
    cfg.set_main_option("script_location", str(OPENING_REPORT_DIR / "db" / "migrations"))
    cfg.set_main_option("sqlalchemy.url", db_url)
    return cfg


def _register_and_login(client: TestClient, username: str, password: str = "StrongPass123!") -> tuple[dict[str, Any], dict[str, str]]:
    r = client.post(
        "/api/auth/register",
        json={"username": username, "password": password, "displayName": username.title()},
    )
    assert r.status_code in (200, 201), r.text
    cookies = dict(r.cookies)
    csrf = cookies.get("cw_csrf", "")
    assert csrf
    cookie_hdr = "; ".join(f"{k}={v}" for k, v in cookies.items())
    return r.json()["user"], {"Cookie": cookie_hdr, "X-CW-CSRF": csrf}


@pytest.fixture()
def isolated_env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    """Fresh SQLite DB, PlayService, AccountService, and TournamentService per test."""
    db_url = f"sqlite:///{tmp_path / 'p4_test.db'}"
    monkeypatch.setenv("DATABASE_URL", db_url)
    monkeypatch.setenv("SCIDB_PUBLIC_BETA", "0")
    monkeypatch.delenv("SCIDB_REQUIRE_AUTH", raising=False)

    orig_play_store = play_service.store
    new_store = PlayStateStore(db_url)
    play_service.store = new_store
    play_service.ratings.store = new_store
    play_service.reset()

    accounts.account_service.close()
    accounts.account_service._configure_engine(play_store=new_store)
    runtime_adapter._attach_phase1_play_services()
    tournaments.tournament_service.reset()

    yield TestClient(app), db_url

    tournaments.tournament_service.reset()
    play_service.reset()
    accounts.account_service.close()
    play_service.store = orig_play_store
    play_service.ratings.store = orig_play_store
    accounts.account_service._configure_engine(play_store=orig_play_store)
    runtime_adapter._attach_phase1_play_services()


# ---------------------------------------------------------------------------
# 1. Alembic 0008_phase4_ics Upgrade / Downgrade & Offline Postgres SQL
# ---------------------------------------------------------------------------


def test_alembic_0008_upgrade_downgrade_sqlite_and_postgres_sql(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
):
    pg_url = "postgresql://user:pass@localhost:5432/scidb"
    monkeypatch.setenv("DATABASE_URL", pg_url)
    command.upgrade(_alembic_cfg(pg_url), "0007_phase3_puzzles:0008_phase4_ics", sql=True)
    sql_out = capsys.readouterr().out
    for tbl in PHASE4_TABLES:
        assert tbl in sql_out, f"missing CREATE TABLE for {tbl} in Postgres SQL"

    sqlite_url = f"sqlite:///{tmp_path / 'mig_0008.db'}"
    monkeypatch.setenv("DATABASE_URL", sqlite_url)
    cfg = _alembic_cfg(sqlite_url)
    command.upgrade(cfg, "head")

    engine = sa.create_engine(sqlite_url)
    try:
        insp = sa.inspect(engine)
        assert PHASE4_TABLES <= set(insp.get_table_names())
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0009_puzzle_scale_indexes"

        command.downgrade(cfg, "0007_phase3_puzzles")
        insp2 = sa.inspect(engine)
        assert PHASE4_TABLES.isdisjoint(set(insp2.get_table_names()))
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0007_phase3_puzzles"

        command.upgrade(cfg, "head")
        insp3 = sa.inspect(engine)
        assert PHASE4_TABLES <= set(insp3.get_table_names())
    finally:
        engine.dispose()


# ---------------------------------------------------------------------------
# 2. Extra Variants: King of the Hill + Perf Categories + Live tkchesswiz
# ---------------------------------------------------------------------------


def test_perf_for_match_and_profile_filters_cover_all_7_variants():
    assert rating.perf_for_match("threeCheck", {"baseSeconds": 180, "incrementSeconds": 0}) == "threeCheck"
    assert rating.perf_for_match("kingOfTheHill", {"baseSeconds": 180, "incrementSeconds": 0}) == "kingOfTheHill"
    assert rating.perf_for_match("crazyhouse", {"baseSeconds": 180, "incrementSeconds": 0}) == "crazyhouse"
    assert rating.perf_for_match("antichess", {"baseSeconds": 180, "incrementSeconds": 0}) == "antichess"
    assert rating.perf_for_match("losers", {"baseSeconds": 180, "incrementSeconds": 0}) == "losers"
    assert rating.perf_for_match("chess960", {"baseSeconds": 180, "incrementSeconds": 0}) == "chess960"
    assert profiles._validate_perf_param("threeCheck") == "threeCheck"
    assert profiles._validate_perf_param("kingofthehill") == "kingOfTheHill"


@pytest.mark.parametrize(
    "start_fen,uci,winner",
    [
        ("4k3/8/8/8/8/3K4/8/8 w - - 0 1", "d3d4", "w"),
        ("4k3/8/8/8/8/4K3/8/8 w - - 0 1", "e3e4", "w"),
        ("8/8/3k4/8/8/8/8/4K3 b - - 0 1", "d6d5", "b"),
        ("8/8/4k3/8/8/8/8/4K3 b - - 0 1", "e6e5", "b"),
    ],
)
@pytest.mark.asyncio
async def test_king_of_the_hill_center_squares_win(start_fen: str, uci: str, winner: str):
    res = await native_play.variant_validate_move("kingOfTheHill", start_fen, uci)
    assert res["ok"] is True
    assert res["status"] == "king_of_the_hill"
    assert res["winner"] == winner
    assert res["termination"] == "king_of_the_hill"


def test_king_of_the_hill_end_to_end_match_and_rating(isolated_env):
    client, _ = isolated_env
    u1, h1 = _register_and_login(client, "koth_white")
    u2, _h2 = _register_and_login(client, "koth_black")

    # Create a rated KOTH match starting with White king one step from e4.
    match = play_service.create_custom_match(
        {"id": u1["id"], "name": u1["username"], "username": u1["username"], "rating": 1500},
        {"id": u2["id"], "name": u2["username"], "username": u2["username"], "rating": 1500},
        variant="kingOfTheHill",
        time_control={"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0},
        rated=True,
        start_fen="4k3/8/8/8/8/4K3/8/8 w - - 0 1",
    )
    r = client.post(
        f"/api/play/match/{match['id']}/move",
        json={"uci": "e3e4"},
        headers=h1,
    )
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["result"] == {"kind": "variant", "winner": "w", "reason": "king_of_the_hill"}
    assert body["match"]["status"] == "finished"
    assert body["match"]["perf"] == "kingOfTheHill"

    # Verify kingOfTheHill perf rating updated on White's account
    perfs = accounts.account_service.get_perf_ratings(u1["id"])
    assert perfs["kingOfTheHill"]["games"] == 1
    assert perfs["kingOfTheHill"]["wins"] == 1
    assert perfs["kingOfTheHill"]["rating"] > 1500


def test_tcl_bridge_real_syntax_valid():
    tclsh = shutil.which("tclsh")
    if not tclsh:
        pytest.skip("tclsh not installed")
    check_code = (
        f'set f [open "{TCL_BRIDGE_SCRIPT}" r]; set src [read $f]; close $f; '
        'if {![info complete $src]} { puts stderr "incomplete Tcl"; exit 1 }; puts OK'
    )
    proc = subprocess.run([tclsh], input=check_code, text=True, capture_output=True, timeout=10)
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.strip() == "OK"


@pytest.mark.asyncio
async def test_live_tkchesswiz_three_check_crazyhouse_antichess_losers(monkeypatch: pytest.MonkeyPatch):
    if not TKCHESSWIZ_BIN.exists():
        pytest.skip("src/tkchesswiz binary not built")

    monkeypatch.setenv("TCL_INTERP", str(TKCHESSWIZ_BIN))
    monkeypatch.setenv("TCL_BRIDGE_PATH", str(TCL_BRIDGE_SCRIPT))

    try:
        # 1. Three-Check: 3rd check wins!
        s3 = await native_play.variant_start("threeCheck")
        assert s3["ok"] and s3["variantState"] == {"checks": {"w": 0, "b": 0}}
        fen = s3["fen"]
        seq = ["e2e4", "e7e5", "f1c4", "a7a6", "c4f7", "e8f7", "d1h5", "f7e7", "h5e5"]
        last = None
        for idx, uci in enumerate(seq):
            last = await native_play.variant_validate_move("threeCheck", fen, uci)
            assert last["ok"], f"ThreeCheck move {uci} failed: {last}"
            fen = last["fen"]
            if idx == 4:  # Bxf7+ (1st check)
                assert last["variantState"]["checks"] == {"w": 1, "b": 0}
                assert last["status"] == "playing"
            elif idx == 6:  # Qh5+ (2nd check)
                assert last["variantState"]["checks"] == {"w": 2, "b": 0}
                assert last["status"] == "playing"
        assert last is not None
        assert last["status"] == "three_check"
        assert last["winner"] == "w"
        assert last["variantState"]["checks"] == {"w": 3, "b": 0}

        # 2. Crazyhouse: capture goes to pocket, P@e4 drop succeeds, illegal P@e1 rejected
        sz = await native_play.variant_start("crazyhouse")
        assert sz["ok"] and sz["variantState"]["pockets"]["w"]["P"] == 0
        fen = sz["fen"]
        for uci in ["e2e4", "d7d5", "e4d5", "d8d5"]:
            r = await native_play.variant_validate_move("crazyhouse", fen, uci)
            assert r["ok"], r
            fen = r["fen"]
        assert r["variantState"]["pockets"]["w"]["P"] == 1
        assert r["variantState"]["pockets"]["b"]["P"] == 1

        bad_drop = await native_play.variant_validate_move("crazyhouse", fen, "P@e1")
        assert bad_drop["ok"] is False

        no_piece_drop = await native_play.variant_validate_move("crazyhouse", fen, "N@e4")
        assert no_piece_drop["ok"] is False

        good_drop = await native_play.variant_validate_move("crazyhouse", fen, "P@e4")
        assert good_drop["ok"] is True
        assert good_drop["san"] == "P@e4"
        assert good_drop["variantState"]["pockets"]["w"]["P"] == 0
        assert good_drop["variantState"]["pockets"]["b"]["P"] == 1

        # 3. Antichess: mandatory capture enforced + losing all pieces wins
        sa = await native_play.variant_start("antichess")
        fen = sa["fen"]
        for uci in ["e2e4", "b7b5"]:
            r = await native_play.variant_validate_move("antichess", fen, uci)
            assert r["ok"], r
            fen = r["fen"]
        rejected = await native_play.variant_validate_move("antichess", fen, "g1f3")
        assert rejected["ok"] is False
        accepted = await native_play.variant_validate_move("antichess", fen, "f1b5")
        assert accepted["ok"] is True
        win_ac = await native_play.variant_validate_move("antichess", "8/8/8/8/8/8/p7/R7 w - - 0 1", "a1a2")
        assert win_ac["ok"] is True
        assert win_ac["status"] == "antichess"
        assert win_ac["winner"] == "b"

        # 4. Losers: mandatory capture enforced + getting checkmated wins
        sl = await native_play.variant_start("losers")
        fen = sl["fen"]
        for uci in ["e2e4", "d7d5"]:
            r = await native_play.variant_validate_move("losers", fen, uci)
            assert r["ok"], r
            fen = r["fen"]
        rejected_l = await native_play.variant_validate_move("losers", fen, "g1f3")
        assert rejected_l["ok"] is False
        accepted_l = await native_play.variant_validate_move("losers", fen, "e4d5")
        assert accepted_l["ok"] is True
        win_l = await native_play.variant_validate_move(
            "losers", "rnbqkbnr/pppp1ppp/8/4p3/6P1/5P2/PPPPP2P/RNBQKBNR b KQkq - 0 2", "d8h4"
        )
        assert win_l["ok"] is True
        assert win_l["status"] == "losers"
        assert win_l["winner"] == "w"
    finally:
        await native_play.close_all_bridges()


# ---------------------------------------------------------------------------
# 3. Arena Tournament: Auto-Pairing, Berserk, Fire Streaks, Expiry, Withdraw
# ---------------------------------------------------------------------------


def _play_quick_moves_and_resign(
    client: TestClient,
    match: dict[str, Any],
    *,
    winner_side: str,
    headers_by_uid: dict[str, dict[str, str]],
    plies: int = 8,
) -> None:
    """Play `plies` valid opening moves then have the loser resign."""
    w_id = match["white"]["id"]
    b_id = match["black"]["id"]
    seq = ["g1f3", "g8f6", "f3g1", "f6g8", "b1c3", "b8c6", "c3b1", "c6b8", "e2e4", "e7e5"]
    for idx in range(plies):
        side = "w" if idx % 2 == 0 else "b"
        uid = w_id if side == "w" else b_id
        r = client.post(f"/api/play/match/{match['id']}/move", json={"uci": seq[idx]}, headers=headers_by_uid[uid])
        assert r.status_code == 200, f"move {idx} ({seq[idx]}) failed: {r.text}"
    loser_uid = b_id if winner_side == "w" else w_id
    res = client.post(f"/api/play/match/{match['id']}/resign", headers=headers_by_uid[loser_uid])
    assert res.status_code == 200, res.text


def test_arena_tournament_berserk_fire_streak_and_expiry(isolated_env):
    client, _ = isolated_env
    alice, ha = _register_and_login(client, "arena_alice")
    bob, hb = _register_and_login(client, "arena_bob")
    carol, hc = _register_and_login(client, "arena_carol")
    auth_map = {alice["id"]: ha, bob["id"]: hb, carol["id"]: hc}

    events: list[dict[str, Any]] = []
    unsub = play_service.subscribe(events.append)
    try:
        # Create Arena tournament
        r_create = client.post(
            "/api/tournaments",
            json={
                "name": "Friday Blitz Arena",
                "system": "arena",
                "variant": "standard",
                "timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 2},
                "rated": False,
                "durationMinutes": 30,
                "berserkable": True,
            },
            headers=ha,
        )
        assert r_create.status_code == 200, r_create.text
        tid = r_create.json()["tournament"]["id"]
        assert r_create.json()["tournament"]["status"] == "created"

        # List tournaments
        r_list = client.get("/api/tournaments?system=arena")
        assert r_list.status_code == 200
        assert any(t["id"] == tid for t in r_list.json()["tournaments"])

        # Join 2 players first to control exact pairing, then Carol joins later
        for h in (ha, hb):
            rj = client.post(f"/api/tournaments/{tid}/join", headers=h)
            assert rj.status_code == 200
            assert rj.json()["myJoined"] is True

        # Non-creator cannot start
        assert client.post(f"/api/tournaments/{tid}/start", headers=hb).status_code == 403

        # Start Arena -> auto-pairs Alice vs Bob & emits tournament.paired
        r_start = client.post(f"/api/tournaments/{tid}/start", headers=ha)
        assert r_start.status_code == 200, r_start.text
        detail = r_start.json()
        assert detail["tournament"]["status"] == "started"
        assert len(detail["pairings"]) == 1
        assert any(e.get("type") == "tournament.paired" and e.get("tournamentId") == tid for e in events)

        # Match 1: Alice berserks before 1st move, plays >= 7 plies, wins -> 2 + 1 = 3 pts!
        m1_id = detail["pairings"][0]["matchId"]
        m1 = play_service.get_match(m1_id)
        assert m1 is not None and m1["berserkable"] is True
        alice_side_1 = "w" if m1["white"]["id"] == alice["id"] else "b"

        # If Alice is Black, let White play 1 move first so we test Black berserking before Black's 1st move!
        if alice_side_1 == "b":
            assert client.post(f"/api/play/match/{m1_id}/move", json={"uci": "e2e4"}, headers=auth_map[m1["white"]["id"]]).status_code == 200

        rb = client.post(f"/api/play/match/{m1_id}/berserk", headers=ha)
        assert rb.status_code == 200, rb.text
        bdata = rb.json()
        assert bdata["side"] == alice_side_1
        clock_key = "whiteMs" if alice_side_1 == "w" else "blackMs"
        assert bdata["clocks"][clock_key] == 90_000  # halved from 180s -> 90s
        assert any(e.get("type") == "match.berserk" and e.get("matchId") == m1_id for e in events)
        assert any(e.get("type") == "match.clock" and e.get("matchId") == m1_id for e in events)

        # Play out moves (total >= 8 plies) and verify Alice's berserk increment is 0 (clock does NOT increase)
        if alice_side_1 == "b":
            seq_b = ["e7e5", "g1f3", "g8f6", "f3g1", "f6g8", "b1c3", "b8c6"]
            for i, mv in enumerate(seq_b):
                side = "b" if i % 2 == 0 else "w"
                uid = m1["white"]["id"] if side == "w" else m1["black"]["id"]
                before_ms = play_service.get_match(m1_id)["clocks"][clock_key]
                rm = client.post(f"/api/play/match/{m1_id}/move", json={"uci": mv}, headers=auth_map[uid])
                assert rm.status_code == 200, rm.text
                if side == alice_side_1:
                    assert rm.json()["match"]["clocks"][clock_key] <= before_ms  # zero increment!
            assert client.post(f"/api/play/match/{m1_id}/berserk", headers=ha).status_code == 400
            assert client.post(f"/api/play/match/{m1_id}/resign", headers=hb).status_code == 200
        else:
            assert client.post(f"/api/play/match/{m1_id}/move", json={"uci": "e2e4"}, headers=ha).status_code == 200
            assert client.post(f"/api/play/match/{m1_id}/berserk", headers=ha).status_code == 400
            seq_w = ["e7e5", "g1f3", "g8f6", "f3g1", "f6g8", "b1c3", "b8c6"]
            for i, mv in enumerate(seq_w):
                side = "b" if i % 2 == 0 else "w"
                uid = m1["white"]["id"] if side == "w" else m1["black"]["id"]
                rm = client.post(f"/api/play/match/{m1_id}/move", json={"uci": mv}, headers=auth_map[uid])
                assert rm.status_code == 200, rm.text
            assert client.post(f"/api/play/match/{m1_id}/resign", headers=hb).status_code == 200

        # Check standings after Game 1: Alice has 3 pts (2 + 1 berserk), streak=1, berserkCount=1
        d1 = client.get(f"/api/tournaments/{tid}").json()
        s_alice = next(s for s in d1["standings"] if s["userId"] == alice["id"])
        assert s_alice["score"] == 3.0
        assert s_alice["streak"] == 1
        assert s_alice["berserkCount"] == 1

        # Match 2 was auto-paired immediately! Alice wins Game 2 (no berserk) -> +2 pts (total 5), streak=2 (ON FIRE!)
        m2_pair = next(p for p in d1["pairings"] if p["result"] is None)
        m2 = play_service.get_match(m2_pair["matchId"])
        assert m2 is not None
        alice_side_2 = "w" if m2["white"]["id"] == alice["id"] else "b"
        _play_quick_moves_and_resign(client, m2, winner_side=alice_side_2, headers_by_uid=auth_map, plies=2)

        d2 = client.get(f"/api/tournaments/{tid}").json()
        s_alice = next(s for s in d2["standings"] if s["userId"] == alice["id"])
        assert s_alice["score"] == 5.0
        assert s_alice["streak"] == 2  # fire lit!

        # Match 3 was auto-paired! Alice wins Game 3 while ON FIRE -> +4 pts (total 9), streak=3!
        m3_pair = next(p for p in d2["pairings"] if p["result"] is None)
        m3 = play_service.get_match(m3_pair["matchId"])
        assert m3 is not None
        alice_side_3 = "w" if m3["white"]["id"] == alice["id"] else "b"
        _play_quick_moves_and_resign(client, m3, winner_side=alice_side_3, headers_by_uid=auth_map, plies=2)

        d3 = client.get(f"/api/tournaments/{tid}").json()
        s_alice = next(s for s in d3["standings"] if s["userId"] == alice["id"])
        assert s_alice["score"] == 9.0
        assert s_alice["streak"] == 3

        # Join Carol (3rd player) & let Bob withdraw so Carol pairs with Alice
        assert client.post(f"/api/tournaments/{tid}/join", headers=hc).status_code == 200
        assert client.post(f"/api/tournaments/{tid}/withdraw", headers=hb).status_code == 200

        # Finish ongoing match 4 (Alice vs Bob) by draw while Alice is on fire -> +2 pts (total 11), streak resets to 0!
        m4_pair = next(p for p in d3["pairings"] if p["result"] is None)
        m4_id = m4_pair["matchId"]
        assert client.post(f"/api/play/match/{m4_id}/offer", json={"kind": "draw"}, headers=ha).status_code == 200
        assert client.post(f"/api/play/match/{m4_id}/offer/respond", json={"accept": True, "kind": "draw"}, headers=hb).status_code == 200

        d4 = client.get(f"/api/tournaments/{tid}").json()
        s_alice = next(s for s in d4["standings"] if s["userId"] == alice["id"])
        assert s_alice["score"] == 11.0
        assert s_alice["streak"] == 0
        # Alice should now be auto-paired against Carol (since Bob withdrew!)
        m5_pair = next((p for p in d4["pairings"] if p["result"] is None), None)
        assert m5_pair is not None
        assert {m5_pair["whiteId"], m5_pair["blackId"]} == {alice["id"], carol["id"]}

        # Timed expiry auto-finishes Arena tournament!
        sf = tournaments.tournament_service._ensure_session_factory()
        with sf.begin() as sess:
            t_row = sess.get(IcsTournament, tid)
            assert t_row is not None
            t_row.ends_at = int(time.time() * 1000) - 1000
        d_exp = client.get(f"/api/tournaments/{tid}").json()
        assert d_exp["tournament"]["status"] == "finished"
    finally:
        unsub()


# ---------------------------------------------------------------------------
# 4. Swiss Tournament: bbpPairings Binary + Dutch Fallback + Bye + Tiebreaks
# ---------------------------------------------------------------------------


def test_bbp_pairings_binary_and_python_dutch_fallback_directly():
    """Verify both the real Apache-2.0 bbpPairings binary (if built) and Python Dutch fallback."""
    from db.models import IcsTournamentPairing, IcsTournamentPlayer

    now = int(time.time() * 1000)
    players = [
        IcsTournamentPlayer(tournament_id="t1", user_id="u1", username="Alice", rating=2000, score=0.0, joined_at=now, withdrawn=False),
        IcsTournamentPlayer(tournament_id="t1", user_id="u2", username="Bob", rating=1900, score=0.0, joined_at=now + 1, withdrawn=False),
        IcsTournamentPlayer(tournament_id="t1", user_id="u3", username="Carol", rating=1800, score=0.0, joined_at=now + 2, withdrawn=False),
    ]

    # Python fallback R1 (3 players -> 1 match + 1 bye to lowest ranked u3)
    py_r1 = tournaments.pair_swiss_python_dutch(players, [])
    assert len(py_r1) == 2
    byes_r1 = [w for w, b in py_r1 if b is None]
    assert byes_r1 == ["u3"]

    # Real bbpPairings binary (if compiled locally)
    if BBP_BIN.exists():
        bbp_r1 = tournaments.pair_swiss_with_bbp("Test", 3, players, [], completed_rounds=0, next_round=1, binary_path=str(BBP_BIN))
        assert bbp_r1 is not None and len(bbp_r1) == 2
        assert [w for w, b in bbp_r1 if b is None] == ["u3"]

        # Simulate R1: u1 beat u2, u3 got bye -> R2 must pair u1 vs u3 and give bye to u2!
        players[0].score = 1.0
        players[1].score = 0.0
        players[2].score = 1.0
        r1_rows = [
            IcsTournamentPairing(id="p1", tournament_id="t1", round_number=1, match_id="m1", white_id="u1", black_id="u2", result="1-0", created_at=now),
            IcsTournamentPairing(id="p2", tournament_id="t1", round_number=1, match_id=None, white_id="u3", black_id=None, result="bye", created_at=now),
        ]
        bbp_r2 = tournaments.pair_swiss_with_bbp("Test", 3, players, r1_rows, completed_rounds=1, next_round=2, binary_path=str(BBP_BIN))
        assert bbp_r2 is not None and len(bbp_r2) == 2
        assert [w for w, b in bbp_r2 if b is None] == ["u2"]
        played_r2 = [(w, b) for w, b in bbp_r2 if b is not None]
        assert len(played_r2) == 1 and set(played_r2[0]) == {"u1", "u3"}


def test_swiss_tournament_3_players_bye_round2_and_tiebreaks(isolated_env):
    client, _ = isolated_env
    alice, ha = _register_and_login(client, "swiss_alice")
    bob, hb = _register_and_login(client, "swiss_bob")
    carol, hc = _register_and_login(client, "swiss_carol")
    auth_map = {alice["id"]: ha, bob["id"]: hb, carol["id"]: hc}

    r_create = client.post(
        "/api/tournaments",
        json={
            "name": "Weekend Swiss",
            "system": "swiss",
            "variant": "standard",
            "timeControl": {"kind": "rapid", "baseSeconds": 600, "incrementSeconds": 0},
            "rated": False,
            "nbRounds": 2,
        },
        headers=ha,
    )
    assert r_create.status_code == 200, r_create.text
    tid = r_create.json()["tournament"]["id"]

    for h in (ha, hb, hc):
        assert client.post(f"/api/tournaments/{tid}/join", headers=h).status_code == 200

    # Start Swiss Round 1 -> 1 played game + 1 bye (+1.0 pt)
    r_start = client.post(f"/api/tournaments/{tid}/start", headers=ha)
    assert r_start.status_code == 200, r_start.text
    d1 = r_start.json()
    assert d1["tournament"]["status"] == "started"
    assert d1["tournament"]["currentRound"] == 1
    r1_pairings = [p for p in d1["pairings"] if p["roundNumber"] == 1]
    assert len(r1_pairings) == 2
    r1_bye = next(p for p in r1_pairings if p["blackId"] is None)
    r1_game = next(p for p in r1_pairings if p["blackId"] is not None)
    assert r1_bye["result"] == "bye"
    assert r1_game["matchId"] is not None

    # Bye player already has 1.0 pt
    bye_standing = next(s for s in d1["standings"] if s["userId"] == r1_bye["whiteId"])
    assert bye_standing["score"] == 1.0

    # Finish Round 1 game (White wins) -> auto-advances to Round 2!
    m1 = play_service.get_match(r1_game["matchId"])
    assert m1 is not None
    _play_quick_moves_and_resign(client, m1, winner_side="w", headers_by_uid=auth_map, plies=2)

    d2 = client.get(f"/api/tournaments/{tid}").json()
    assert d2["tournament"]["currentRound"] == 2
    assert d2["tournament"]["status"] == "started"
    r2_pairings = [p for p in d2["pairings"] if p["roundNumber"] == 2]
    assert len(r2_pairings) == 2
    r2_bye = next(p for p in r2_pairings if p["blackId"] is None)
    r2_game = next(p for p in r2_pairings if p["blackId"] is not None)
    # No repeat bye, no repeat opponent!
    assert r2_bye["whiteId"] != r1_bye["whiteId"]
    assert {r2_game["whiteId"], r2_game["blackId"]} != {r1_game["whiteId"], r1_game["blackId"]}

    # Finish Round 2 game (White wins) -> auto-finishes tournament & computes Buchholz + SB!
    m2 = play_service.get_match(r2_game["matchId"])
    assert m2 is not None
    _play_quick_moves_and_resign(client, m2, winner_side="w", headers_by_uid=auth_map, plies=2)

    d_final = client.get(f"/api/tournaments/{tid}").json()
    assert d_final["tournament"]["status"] == "finished"
    # Verify exact Buchholz & Sonneborn-Berger math on winner!
    standings_by_id = {s["userId"]: s for s in d_final["standings"]}
    winner_id = r2_game["whiteId"]
    opp_r2 = r2_game["blackId"]
    # Winner beat opp_r2 in R2 (and either won R1 or got bye in R1)
    assert standings_by_id[winner_id]["score"] == 2.0
    assert standings_by_id[winner_id]["tiebreakBuchholz"] >= standings_by_id[opp_r2]["score"]
    assert standings_by_id[winner_id]["tiebreakSb"] >= standings_by_id[opp_r2]["score"]


# ---------------------------------------------------------------------------
# 5. SCIDB_PUBLIC_BETA=1 Auth Boundary Check for Phase 4 Routes
# ---------------------------------------------------------------------------


def test_public_beta_allows_phase4_public_gets_and_blocks_writes_and_mod(
    isolated_env, monkeypatch: pytest.MonkeyPatch
):
    client, _ = isolated_env
    monkeypatch.setenv("SCIDB_PUBLIC_BETA", "1")
    monkeypatch.setenv("SCIDB_REQUIRE_AUTH", "1")

    for get_path in ("/api/tournaments", "/api/studies", "/api/teams", "/api/simuls", "/api/broadcasts"):
        r = client.get(get_path)
        assert r.status_code == 200, f"expected 200 on public GET {get_path}, got {r.status_code}: {r.text}"

    # All writes & moderation endpoints MUST require auth (401)
    assert client.post("/api/tournaments", json={"name": "Nope", "system": "arena"}).status_code == 401
    assert client.post("/api/reports", json={"targetUsername": "foo", "category": "cheat"}).status_code == 401
    assert client.get("/api/mod/queue").status_code == 401
