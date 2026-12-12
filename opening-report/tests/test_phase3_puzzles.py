"""Phase 3 Puzzles, Glicko-2 Puzzle Rating, Daily/Streak/Storm, Alembic 0007, and CC0 Importer tests."""

from __future__ import annotations

import gzip
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest
import sqlalchemy as sa
from fastapi.testclient import TestClient

PROJECT_ROOT = Path(__file__).resolve().parent.parent
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

import accounts
import config
import play_routes
import play_rules
import profiles
import puzzles
import runtime_adapter
from db.models import Base, IcsPuzzle, IcsPuzzleRun
from scripts.import_lichess_puzzles import import_puzzles_from_csv

SEED_PATH = PROJECT_ROOT / "data" / "puzzles_seed.json"
SCRIPT_LOCATION = str(PROJECT_ROOT / "db" / "migrations")

CORE_THEMES = {
    "mateIn1",
    "mateIn2",
    "mateIn3",
    "backRankMate",
    "smotheredMate",
    "fork",
    "pin",
    "skewer",
    "discoveredAttack",
    "deflection",
    "attraction",
    "sacrifice",
    "hangingPiece",
    "promotion",
    "endgame",
    "opening",
    "middlegame",
    "trappedPiece",
    "doubleCheck",
    "crushing",
}

MATE_THEMES = {"mateIn1", "mateIn2", "mateIn3", "backRankMate", "smotheredMate"}


# ---------------------------------------------------------------------------
# Helpers & Fixtures
# ---------------------------------------------------------------------------


def _alembic_cfg(url: str):
    from alembic.config import Config

    cfg = Config()
    cfg.set_main_option("script_location", SCRIPT_LOCATION)
    cfg.set_main_option("sqlalchemy.url", url)
    return cfg


def _csrf_hdr(csrf_token: str) -> dict[str, str]:
    return {"X-CW-CSRF": csrf_token}


def _register(client: TestClient, username: str, password: str = "StrongPass123!"):
    res = client.post(
        "/api/auth/register",
        json={"username": username, "password": password},
    )
    assert res.status_code == 201, res.text
    return res.json()


@pytest.fixture(autouse=True)
def _clean_puzzle_and_account_state(monkeypatch):
    monkeypatch.delenv("SCIDB_PUBLIC_BETA", raising=False)
    monkeypatch.delenv("SCIDB_REQUIRE_AUTH", raising=False)
    monkeypatch.setenv("SCIDB_ENV", "development")
    runtime_adapter._rate_buckets.clear()
    runtime_adapter._attach_phase1_play_services()
    accounts.account_service.reset()
    # Bind puzzle_service to the same engine as account_service and seed once.
    puzzles.attach_puzzle_services(
        account_service=accounts.account_service,
        seed_if_empty=False,
    )
    puzzles.puzzle_service.reset(keep_puzzles=True)
    if puzzles.puzzle_service.puzzle_count() == 0:
        puzzles.puzzle_service.seed_if_empty(SEED_PATH)
    yield
    puzzles.puzzle_service.reset(keep_puzzles=True)
    accounts.account_service.reset()
    runtime_adapter._rate_buckets.clear()


def _new_client() -> TestClient:
    return TestClient(runtime_adapter.app)


# ---------------------------------------------------------------------------
# 1. Seed Dataset Integrity (100% legality & checkmate verification!)
# ---------------------------------------------------------------------------


def test_seed_dataset_100_percent_legal_and_verified():
    assert SEED_PATH.is_file(), f"Missing seed dataset at {SEED_PATH}"
    items = json.loads(SEED_PATH.read_text(encoding="utf-8"))
    assert isinstance(items, list)
    assert len(items) >= 150, f"Expected >= 150 puzzles, got {len(items)}"

    seen_ids: set[str] = set()
    seen_positions: set[tuple[str, str]] = set()
    all_themes: set[str] = set()
    ratings: list[int] = []

    for idx, p in enumerate(items):
        pid = str(p["id"])
        fen = str(p["fen"])
        moves_str = str(p["moves"])
        moves = moves_str.split()
        rating_val = int(p["rating"])
        themes = set(str(p["themes"]).split())

        assert pid and pid not in seen_ids, f"Duplicate or empty id at index {idx}: {pid}"
        seen_ids.add(pid)
        key = (fen, moves_str)
        assert key not in seen_positions, f"Duplicate FEN+moves at {pid}"
        seen_positions.add(key)

        assert 600 <= rating_val <= 2700, f"Unexpected rating {rating_val} for {pid}"
        ratings.append(rating_val)
        all_themes |= themes

        # Must have setupMove + odd number of solution plies -> even total >= 2.
        assert len(moves) >= 2 and len(moves) % 2 == 0, f"{pid} has invalid ply count {len(moves)}"

        # Pre-setup FEN sanity: both kings exist, opponent not already in check.
        pos0 = play_rules.parse_fen(fen)
        assert sum(1 for pc in pos0.board.values() if pc == "K") == 1, f"{pid}: bad white king count"
        assert sum(1 for pc in pos0.board.values() if pc == "k") == 1, f"{pid}: bad black king count"
        assert not play_rules._in_check(pos0, play_rules._opposite(pos0.turn)), f"{pid}: opponent in check pre-setup"

        # Replay every single ply strictly through play_rules.make_move!
        cur_fen = fen
        last_res = None
        for ply_i, uci in enumerate(moves):
            last_res = play_rules.make_move(cur_fen, uci)
            assert last_res.legal and last_res.fen, f"{pid} illegal ply {ply_i} ({uci}) at {cur_fen}"
            cur_fen = last_res.fen

        assert last_res is not None
        if themes & MATE_THEMES:
            assert last_res.checkmate, f"{pid} ({themes}) did NOT end in checkmate!"
        if "mateIn1" in themes:
            assert len(moves) == 2, f"{pid} mateIn1 has {len(moves)} plies"
        if "mateIn2" in themes:
            assert len(moves) == 4, f"{pid} mateIn2 has {len(moves)} plies"
        if "mateIn3" in themes:
            assert len(moves) == 6, f"{pid} mateIn3 has {len(moves)} plies"

    assert min(ratings) <= 750, f"Minimum rating too high: {min(ratings)}"
    assert max(ratings) >= 2400, f"Maximum rating too low: {max(ratings)}"
    missing_themes = CORE_THEMES - all_themes
    assert not missing_themes, f"Missing required core themes: {sorted(missing_themes)}"


# ---------------------------------------------------------------------------
# 2. Alembic 0007_phase3_puzzles Upgrade / Downgrade & Offline Postgres SQL
# ---------------------------------------------------------------------------


def test_alembic_0007_upgrade_downgrade_and_postgres_sql(monkeypatch, tmp_path, capsys):
    pytest.importorskip("alembic")
    from alembic import command

    # Offline PostgreSQL SQL verification.
    pg_url = "postgresql://user:pass@localhost:5432/scidb"
    monkeypatch.setenv("DATABASE_URL", pg_url)
    command.upgrade(_alembic_cfg(pg_url), "0006_phase2_accounts:0007_phase3_puzzles", sql=True)
    sql_out = capsys.readouterr().out
    for tbl in ("ics_puzzles", "ics_puzzle_attempts", "ics_puzzle_runs"):
        assert f"CREATE TABLE {tbl}" in sql_out
    assert "ix_ics_puzzles_rating" in sql_out
    assert "ix_ics_puzzles_daily_date" in sql_out
    assert "ix_ics_puzzle_runs_mode_score" in sql_out

    # Online SQLite upgrade 0006 -> 0007 -> downgrade 0006 -> re-upgrade head.
    db_url = f"sqlite:///{tmp_path}/phase3.db"
    monkeypatch.setenv("DATABASE_URL", db_url)
    cfg = _alembic_cfg(db_url)
    command.upgrade(cfg, "0006_phase2_accounts")
    engine = sa.create_engine(db_url)
    puzzle_tables = {"ics_puzzles", "ics_puzzle_attempts", "ics_puzzle_runs"}
    try:
        with engine.begin() as conn:
            conn.execute(
                sa.text(
                    "INSERT INTO ics_users (id, username, username_lower, display_name, password_hash, bio, created_at, last_seen_at) "
                    "VALUES ('u-keep', 'KeepMe', 'keepme', 'KeepMe', 'hash', '', 1, 1)"
                )
            )

        command.upgrade(cfg, "head")
        insp = sa.inspect(engine)
        assert puzzle_tables <= set(insp.get_table_names())
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0009_puzzle_scale_indexes"

        command.downgrade(cfg, "0006_phase2_accounts")
        tables_after = set(sa.inspect(engine).get_table_names())
        assert puzzle_tables.isdisjoint(tables_after)
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT username FROM ics_users WHERE id='u-keep'")).scalar_one() == "KeepMe"
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0006_phase2_accounts"

        command.upgrade(cfg, "head")
        assert puzzle_tables <= set(sa.inspect(engine).get_table_names())
    finally:
        engine.dispose()


# ---------------------------------------------------------------------------
# 3. Core Endpoints: /themes, /daily, /next, /{id}, /hint (No Solution Leak!)
# ---------------------------------------------------------------------------


def test_themes_daily_next_and_hint_no_solution_leak():
    client = _new_client()

    # /themes
    r_themes = client.get("/api/puzzles/themes")
    assert r_themes.status_code == 200
    themes_data = r_themes.json()
    assert themes_data["total"] >= 150
    theme_ids = {t["id"] for t in themes_data["themes"]}
    assert CORE_THEMES <= theme_ids
    mate1_entry = next(t for t in themes_data["themes"] if t["id"] == "mateIn1")
    assert mate1_entry["label"] == "Mate in 1"
    assert mate1_entry["count"] > 0

    # /daily (must NOT be swallowed by /{puzzleId}!)
    r_daily1 = client.get("/api/puzzles/daily")
    assert r_daily1.status_code == 200
    d1 = r_daily1.json()
    assert d1["alreadySolved"] is False
    assert len(d1["date"]) == 10
    puz = d1["puzzle"]
    assert "moves" not in puz and "solution" not in puz
    assert puz["toMove"] in ("w", "b")
    assert puz["solutionPlies"] >= 1
    assert puz["fenAfterSetup"] != puz["fen"]

    # Deterministic on second call
    r_daily2 = client.get("/api/puzzles/daily")
    assert r_daily2.status_code == 200
    assert r_daily2.json()["puzzle"]["id"] == puz["id"]

    # /next with theme and rating window + guest null userRating
    r_next = client.get("/api/puzzles/next", params={"theme": "mateIn2", "minRating": 1000, "maxRating": 1700})
    assert r_next.status_code == 200
    nd = r_next.json()
    assert nd["userRating"] is None
    assert "mateIn2" in nd["puzzle"]["themes"]
    assert 1000 <= nd["puzzle"]["rating"] <= 1700
    assert "moves" not in nd["puzzle"] and "solution" not in nd["puzzle"]

    # /next exclude skips puzzle ID
    first_id = nd["puzzle"]["id"]
    r_next2 = client.get("/api/puzzles/next", params={"theme": "mateIn2", "exclude": first_id})
    assert r_next2.status_code == 200
    assert r_next2.json()["puzzle"]["id"] != first_id

    # /{puzzleId}
    r_by_id = client.get(f"/api/puzzles/{first_id}")
    assert r_by_id.status_code == 200
    assert r_by_id.json()["puzzle"]["id"] == first_id
    assert client.get("/api/puzzles/does-not-exist-999").status_code == 404

    # /{puzzleId}/hint returns ONLY 2-char fromSquare
    r_hint = client.get(f"/api/puzzles/{first_id}/hint", params={"plyIndex": 0})
    assert r_hint.status_code == 200
    hint = r_hint.json()
    assert set(hint.keys()) == {"fromSquare"}
    assert len(hint["fromSquare"]) == 2
    assert client.get(f"/api/puzzles/{first_id}/hint", params={"plyIndex": 1}).status_code == 400


# ---------------------------------------------------------------------------
# 4. Multi-Ply Solve, Alt Checkmate, Wrong Move, Glicko-2, Idempotency & Profile
# ---------------------------------------------------------------------------


def _get_puzzle_moves(puzzle_id: str) -> list[str]:
    with puzzles.puzzle_service._session_factory() as session:
        row = session.get(IcsPuzzle, puzzle_id)
        assert row is not None
        return str(row.moves).split()


def test_multiplying_step_glicko2_idempotency_and_profile_leaderboard():
    client = _new_client()
    reg = _register(client, "PuzzleMaster")
    csrf = reg["csrfToken"]

    # Cookie-authenticated POST without CSRF is rejected with 403!
    r_no_csrf = client.post("/api/puzzles/runs", json={"mode": "streak"})
    assert r_no_csrf.status_code == 403

    # Fetch a multi-ply (mateIn2 -> 3 solution plies: sol0, opp1, sol2) puzzle.
    r_next = client.get("/api/puzzles/next", params={"theme": "mateIn2", "mode": "rated"})
    assert r_next.status_code == 200
    nd = r_next.json()
    assert nd["userRating"] == {"rating": 1500, "rd": 350, "games": 0}
    pid = nd["puzzle"]["id"]
    moves = _get_puzzle_moves(pid)
    sol = moves[1:]
    assert len(sol) == 3  # sol0, opp1, sol2

    # Illegal move returns 400 and does NOT fail the puzzle.
    r_illegal = client.post(
        f"/api/puzzles/{pid}/step",
        json={"uci": "a1h8", "plyIndex": 0, "mode": "rated"},
        headers=_csrf_hdr(csrf),
    )
    assert r_illegal.status_code == 400

    # Step 0: correct first move -> returns opponent auto-reply!
    r_step0 = client.post(
        f"/api/puzzles/{pid}/step",
        json={"uci": sol[0], "plyIndex": 0, "mode": "rated"},
        headers=_csrf_hdr(csrf),
    )
    assert r_step0.status_code == 200
    s0 = r_step0.json()
    assert s0["correct"] is True
    assert s0["complete"] is False
    assert s0["failed"] is False
    assert s0["replyUci"] == sol[1]
    assert s0["replySan"]
    assert s0["fenAfter"]
    assert s0["nextPlyIndex"] == 2
    assert "solution" not in s0  # Still not leaked mid-puzzle!

    # Step 2: final move -> solved + Glicko-2 rating increase!
    r_step2 = client.post(
        f"/api/puzzles/{pid}/step",
        json={"uci": sol[2], "plyIndex": 2, "mode": "rated", "timeMs": 4200},
        headers=_csrf_hdr(csrf),
    )
    assert r_step2.status_code == 200
    s2 = r_step2.json()
    assert s2["correct"] is True
    assert s2["complete"] is True
    assert s2["failed"] is False
    assert s2["solution"] == sol
    rc = s2["ratingChange"]
    assert rc["before"] == 1500
    assert rc["after"] > 1500
    assert rc["delta"] == rc["after"] - rc["before"]

    # Repeat solve of the SAME puzzle is idempotent: no second Glicko-2 boost!
    r_repeat = client.post(
        f"/api/puzzles/{pid}/step",
        json={"uci": sol[2], "plyIndex": 2, "mode": "rated"},
        headers=_csrf_hdr(csrf),
    )
    assert r_repeat.status_code == 200
    assert "ratingChange" not in r_repeat.json()

    # Check Profile + Rating History + Leaderboards include "puzzle" perf!
    prof = client.get("/api/users/PuzzleMaster").json()
    assert "puzzle" in prof["perfs"]
    assert prof["perfs"]["puzzle"]["rating"] == rc["after"]
    assert prof["perfs"]["puzzle"]["games"] == 1
    assert prof["perfs"]["puzzle"]["wins"] == 1
    # Puzzle attempt does NOT inflate chess game counts!
    assert prof["counts"]["all"] == 0

    hist = client.get("/api/users/PuzzleMaster/rating-history").json()
    assert "puzzle" in hist["perfs"]
    assert len(hist["perfs"]["puzzle"]) == 1
    assert hist["perfs"]["puzzle"][0]["rating"] == rc["after"]
    assert hist["perfs"]["puzzle"][0]["matchId"] == pid

    lb_all = client.get("/api/leaderboard").json()
    assert "puzzle" in lb_all["perfs"]
    assert lb_all["perfs"]["puzzle"][0]["username"] == "PuzzleMaster"

    lb_puz = client.get("/api/leaderboard/puzzle").json()
    assert lb_puz["perf"] == "puzzle"
    assert lb_puz["players"][0]["username"] == "PuzzleMaster"

    # Next fresh puzzle with hintUsed=True -> NO rating change!
    p2_id = client.get("/api/puzzles/next", params={"theme": "mateIn1", "exclude": pid}).json()["puzzle"]["id"]
    p2_sol = _get_puzzle_moves(p2_id)[1:]
    r_hint_solve = client.post(
        f"/api/puzzles/{p2_id}/step",
        json={"uci": p2_sol[0], "plyIndex": 0, "mode": "rated", "hintUsed": True},
        headers=_csrf_hdr(csrf),
    )
    assert r_hint_solve.status_code == 200
    assert r_hint_solve.json()["complete"] is True
    assert "ratingChange" not in r_hint_solve.json()

    # Wrong move on a fresh rated puzzle reveals solution AND lowers puzzle Elo!
    p3_resp = client.get("/api/puzzles/next", params={"theme": "mateIn1", "exclude": f"{pid},{p2_id}"}).json()["puzzle"]
    p3_id = p3_resp["id"]
    p3_sol = _get_puzzle_moves(p3_id)[1:]
    # Find a legal non-winning move from fenAfterSetup
    pos_after = play_rules.parse_fen(p3_resp["fenAfterSetup"])
    wrong_uci = None
    for mv in play_rules.legal_moves(pos_after):
        cand = play_rules.sq(*mv.from_sq) + play_rules.sq(*mv.to_sq) + (mv.promo or "")
        if cand != p3_sol[0]:
            mr = play_rules.make_move(p3_resp["fenAfterSetup"], cand)
            if mr.legal and not mr.checkmate:
                wrong_uci = cand
                break
    assert wrong_uci is not None

    r_wrong = client.post(
        f"/api/puzzles/{p3_id}/step",
        json={"uci": wrong_uci, "plyIndex": 0, "mode": "rated"},
        headers=_csrf_hdr(csrf),
    )
    assert r_wrong.status_code == 200
    sw = r_wrong.json()
    assert sw["correct"] is False
    assert sw["failed"] is True
    assert sw["expectedUci"] == p3_sol[0]
    assert sw["solution"] == p3_sol
    assert sw["ratingChange"]["delta"] < 0

    # Dashboard reflects rating, recent attempts, theme breakdown, bestStreak, bestStorm
    dash = client.get("/api/puzzles/dashboard").json()
    assert dash["rating"]["games"] == 2  # pid (win) + p3_id (loss); p2_id had hintUsed
    assert dash["rating"]["wins"] == 1
    assert dash["rating"]["losses"] == 1
    assert len(dash["recent"]) == 4  # pid, pid repeat, p2_id, p3_id
    assert any(t["theme"] == "mateIn2" and t["solved"] >= 1 for t in dash["byTheme"])
    assert dash["bestStreak"] == 0
    assert dash["bestStorm"] == 0

    # Daily puzzle alreadySolved toggles to True once solved!
    daily = client.get("/api/puzzles/daily").json()
    assert daily["alreadySolved"] is False
    daily_id = daily["puzzle"]["id"]
    daily_sol = _get_puzzle_moves(daily_id)[1:]
    for idx in range(0, len(daily_sol), 2):
        r_d = client.post(
            f"/api/puzzles/{daily_id}/step",
            json={"uci": daily_sol[idx], "plyIndex": idx, "mode": "daily"},
            headers=_csrf_hdr(csrf),
        )
        assert r_d.status_code == 200
        assert r_d.json()["correct"] is True
    assert client.get("/api/puzzles/daily").json()["alreadySolved"] is True


def test_alternative_checkmate_move_is_accepted():
    """Any legal move delivering immediate checkmate is accepted even if != canonical solution."""
    # Back-rank mate where BOTH Ra1-a8# and Rb1-b8# deliver immediate mate in 1!
    alt_id = "test_alt_mate"
    with puzzles.puzzle_service._session_factory.begin() as session:
        session.merge(IcsPuzzle(
            id=alt_id,
            fen="6k1/5ppp/8/8/8/8/5PPP/RR4K1 b - - 0 1",
            moves="g8h8 b1b8",  # canonical solution is b1b8#, but a1a8# is ALSO mate in 1!
            rating=800,
            rating_deviation=75,
            popularity=90,
            nb_plays=0,
            themes="mateIn1 backRankMate endgame",
        ))

    client = _new_client()
    # Submit a1a8 (alternative immediate checkmate, NOT canonical b1b8!)
    res = client.post(
        f"/api/puzzles/{alt_id}/step",
        json={"uci": "a1a8", "plyIndex": 0, "mode": "casual"},
    )
    assert res.status_code == 200
    body = res.json()
    assert body["correct"] is True
    assert body["complete"] is True
    assert body["failed"] is False


# ---------------------------------------------------------------------------
# 5. Puzzle Streak & Puzzle Storm Runs + Leaderboard + Server Timer Cap
# ---------------------------------------------------------------------------


def _solve_puzzle_in_run(client: TestClient, puzzle_id: str, mode: str, run_id: str, csrf: str) -> dict:
    sol = _get_puzzle_moves(puzzle_id)[1:]
    last = {}
    for ply in range(0, len(sol), 2):
        res = client.post(
            f"/api/puzzles/{puzzle_id}/step",
            json={"uci": sol[ply], "plyIndex": ply, "mode": mode, "runId": run_id},
            headers=_csrf_hdr(csrf),
        )
        assert res.status_code == 200, res.text
        last = res.json()
        assert last["correct"] is True
    assert last["complete"] is True
    return last


def _find_wrong_legal_uci(fen_after_setup: str, expected_uci: str) -> str:
    pos = play_rules.parse_fen(fen_after_setup)
    for mv in play_rules.legal_moves(pos):
        cand = play_rules.sq(*mv.from_sq) + play_rules.sq(*mv.to_sq) + (mv.promo or "")
        if cand != expected_uci:
            mr = play_rules.make_move(fen_after_setup, cand)
            if mr.legal and not mr.checkmate:
                return cand
    raise AssertionError("No non-mate wrong legal move found")


def test_puzzle_streak_escalation_miss_ends_and_leaderboard():
    client = _new_client()
    reg = _register(client, "StreakRunner")
    csrf = reg["csrfToken"]

    start = client.post("/api/puzzles/runs", json={"mode": "streak"}, headers=_csrf_hdr(csrf))
    assert start.status_code == 200
    sdata = start.json()
    run_id = sdata["run"]["id"]
    assert sdata["run"]["mode"] == "streak"
    assert sdata["run"]["durationSec"] is None
    assert sdata["run"]["active"] is True
    p1 = sdata["puzzle"]
    assert 700 <= p1["rating"] <= 1250

    # Solve 2 puzzles -> score=2, combo=2, no duplicates
    res1 = _solve_puzzle_in_run(client, p1["id"], "streak", run_id, csrf)
    assert res1["run"]["score"] == 1
    assert res1["run"]["combo"] == 1

    nxt1 = client.post(f"/api/puzzles/runs/{run_id}/next", headers=_csrf_hdr(csrf)).json()
    assert nxt1["finished"] is False
    p2 = nxt1["puzzle"]
    assert p2["id"] != p1["id"]

    res2 = _solve_puzzle_in_run(client, p2["id"], "streak", run_id, csrf)
    assert res2["run"]["score"] == 2
    assert res2["run"]["bestCombo"] == 2

    nxt2 = client.post(f"/api/puzzles/runs/{run_id}/next", headers=_csrf_hdr(csrf)).json()
    p3 = nxt2["puzzle"]
    assert p3["id"] not in {p1["id"], p2["id"]}

    # 1 wrong move IMMEDIATELY ends Streak run!
    p3_expected = _get_puzzle_moves(p3["id"])[1]
    wrong = _find_wrong_legal_uci(p3["fenAfterSetup"], p3_expected)
    miss = client.post(
        f"/api/puzzles/{p3['id']}/step",
        json={"uci": wrong, "plyIndex": 0, "mode": "streak", "runId": run_id},
        headers=_csrf_hdr(csrf),
    ).json()
    assert miss["failed"] is True
    assert miss["run"]["active"] is False
    assert miss["run"]["score"] == 2
    assert miss["run"]["mistakes"] == 1

    # Subsequent /next reports finished=True
    after_end = client.post(f"/api/puzzles/runs/{run_id}/next", headers=_csrf_hdr(csrf)).json()
    assert after_end["finished"] is True
    assert after_end["puzzle"] is None

    # Appears on Streak leaderboard & dashboard bestStreak
    lb = client.get("/api/puzzles/runs/leaderboard", params={"mode": "streak"}).json()
    assert lb["mode"] == "streak"
    assert len(lb["entries"]) == 1
    assert lb["entries"][0]["username"] == "StreakRunner"
    assert lb["entries"][0]["score"] == 2
    assert lb["entries"][0]["rank"] == 1

    dash = client.get("/api/puzzles/dashboard").json()
    assert dash["bestStreak"] == 2


def test_puzzle_storm_combo_bonus_penalty_server_timer_and_finish():
    client = _new_client()
    reg = _register(client, "StormChaser")
    csrf = reg["csrfToken"]

    start = client.post("/api/puzzles/runs", json={"mode": "storm"}, headers=_csrf_hdr(csrf)).json()
    run_id = start["run"]["id"]
    assert start["run"]["durationSec"] == 180
    seen_ids: list[str] = [start["puzzle"]["id"]]
    cur_puz = start["puzzle"]

    # Solve 5 consecutive puzzles -> combo 5 awards +3s timeBonusSec!
    last_step = None
    for idx in range(5):
        last_step = _solve_puzzle_in_run(client, cur_puz["id"], "storm", run_id, csrf)
        if idx < 4:
            nxt = client.post(f"/api/puzzles/runs/{run_id}/next", headers=_csrf_hdr(csrf)).json()
            assert nxt["finished"] is False
            cur_puz = nxt["puzzle"]
            assert cur_puz["id"] not in seen_ids
            seen_ids.append(cur_puz["id"])

    assert last_step is not None
    assert last_step["run"]["score"] == 5
    assert last_step["run"]["combo"] == 5
    assert last_step["run"]["bestCombo"] == 5
    assert last_step["timeBonusSec"] == 3
    assert last_step["run"]["durationSec"] == 183

    # Wrong move in Storm: -10s penalty, resets combo to 0, run stays active!
    nxt_p = client.post(f"/api/puzzles/runs/{run_id}/next", headers=_csrf_hdr(csrf)).json()["puzzle"]
    wrong = _find_wrong_legal_uci(nxt_p["fenAfterSetup"], _get_puzzle_moves(nxt_p["id"])[1])
    miss = client.post(
        f"/api/puzzles/{nxt_p['id']}/step",
        json={"uci": wrong, "plyIndex": 0, "mode": "storm", "runId": run_id},
        headers=_csrf_hdr(csrf),
    ).json()
    assert miss["failed"] is True
    assert miss["timeBonusSec"] == -10
    assert miss["run"]["active"] is True
    assert miss["run"]["combo"] == 0
    assert miss["run"]["bestCombo"] == 5
    assert miss["run"]["durationSec"] == 173

    # Explicit finish returns personalBest and populates Storm leaderboard.
    fin = client.post(f"/api/puzzles/runs/{run_id}/finish", headers=_csrf_hdr(csrf)).json()
    assert fin["run"]["active"] is False
    assert fin["personalBest"] == 5

    lb = client.get("/api/puzzles/runs/leaderboard", params={"mode": "storm"}).json()
    assert lb["mode"] == "storm"
    assert lb["entries"][0]["username"] == "StormChaser"
    assert lb["entries"][0]["score"] == 5
    assert lb["entries"][0]["bestCombo"] == 5

    # Server enforces wall-clock Storm cap even if client keeps requesting /next!
    run2 = client.post("/api/puzzles/runs", json={"mode": "storm"}, headers=_csrf_hdr(csrf)).json()
    run2_id = run2["run"]["id"]
    # Backdate started_at by 200 seconds in DB (> 180s cap).
    with puzzles.puzzle_service._session_factory.begin() as session:
        row = session.get(IcsPuzzleRun, run2_id)
        assert row is not None
        row.started_at = int(row.started_at) - 200_000

    expired = client.post(f"/api/puzzles/runs/{run2_id}/next", headers=_csrf_hdr(csrf)).json()
    assert expired["finished"] is True
    assert expired["run"]["active"] is False


# ---------------------------------------------------------------------------
# 6. Public Beta Allowlist (SCIDB_PUBLIC_BETA=1 vs 0 in production)
# ---------------------------------------------------------------------------


def test_public_beta_allowlist_for_puzzles_tablebase_and_explorer(monkeypatch):
    monkeypatch.setattr(config, "SCIDB_ENV", "production")
    monkeypatch.setenv("SCIDB_ENV", "production")
    client = _new_client()

    # SCIDB_PUBLIC_BETA=0: unauthenticated calls must fail closed with 401.
    monkeypatch.setenv("SCIDB_PUBLIC_BETA", "0")
    assert client.get("/api/puzzles/themes").status_code == 401
    assert client.get("/api/tablebase", params={"fen": play_rules.START_FEN}).status_code == 401
    assert client.get("/api/analysis/explorer", params={"fen": play_rules.START_FEN}).status_code == 401

    # SCIDB_PUBLIC_BETA=1: puzzles, tablebase, and explorer are accessible to guests!
    monkeypatch.setenv("SCIDB_PUBLIC_BETA", "1")
    assert client.get("/api/puzzles/themes").status_code == 200
    assert client.get("/api/puzzles/daily").status_code == 200
    r_tb = client.get("/api/tablebase", params={"fen": play_rules.START_FEN})
    assert r_tb.status_code == 200
    assert r_tb.json()["available"] is False
    assert r_tb.json()["reason"] == "too_many_pieces"

    # Guest can also POST puzzle steps in SCIDB_PUBLIC_BETA=1 with guest token!
    guest = play_routes.mint_guest()
    daily = client.get("/api/puzzles/daily", headers={"X-Play-Guest-Token": guest["guestToken"]}).json()
    did = daily["puzzle"]["id"]
    dsol = _get_puzzle_moves(did)[1:]
    r_step = client.post(
        f"/api/puzzles/{did}/step",
        json={"uci": dsol[0], "plyIndex": 0, "mode": "daily"},
        headers={"X-Play-Guest-Token": guest["guestToken"]},
    )
    assert r_step.status_code == 200
    assert r_step.json()["correct"] is True


# ---------------------------------------------------------------------------
# 7. CC0 Lichess Bulk Puzzle Importer (.csv, .csv.gz, .csv.zst)
# ---------------------------------------------------------------------------


SAMPLE_LICHESS_CSV = """\
PuzzleId,FEN,Moves,Rating,RatingDeviation,Popularity,NbPlays,Themes,GameUrl,OpeningTags
00008,r6k/pp2r2p/4Rp1Q/3p4/8/1N1P2R1/PqP2bPP/7K b - - 0 24,f2g3 e6e7 b2b1 b3c1 b1c1 h6c1,1850,76,95,4321,crushing hangingPiece long middlegame,https://lichess.org/787zsVup/black#48,Sicilian_Defense
0000D,5rk1/1p3ppp/pq3b2/8/8/1P1Q1N2/P4PPP/3R2K1 w - - 2 27,d3d6 f8d8 d6d8 f6d8,1420,74,97,18900,advantage endgame short,https://lichess.org/F8M8OS71#53,
0008Q,8/4R3/1p2P3/p4r2/P6p/1P3Pk1/4K3/8 w - - 1 64,e7f7 f5e5 e2f1 e5e6,1310,75,45,300,advantage endgame rookEndgame short,https://lichess.org/MQSyb3KW#127,
bad_row,missing_columns
"""


def test_import_lichess_puzzles_csv_gz_and_zst(tmp_path):
    db_path = tmp_path / "import_test.db"
    db_url = f"sqlite:///{db_path}"

    # 1. Plain .csv with --min-popularity 80 filters out low-popularity & malformed rows.
    csv_file = tmp_path / "sample.csv"
    csv_file.write_text(SAMPLE_LICHESS_CSV, encoding="utf-8")
    stats = import_puzzles_from_csv(
        csv_file,
        database_url=db_url,
        min_popularity=80,
        batch_size=1,
    )
    assert stats["imported"] == 2
    assert stats["skipped"] == 2  # popularity 45 + bad_row
    assert stats["batches"] == 2

    # Verify rows persisted and re-importing upserts cleanly without error.
    stats_reimport = import_puzzles_from_csv(
        csv_file,
        database_url=db_url,
        min_popularity=80,
        batch_size=5000,
    )
    assert stats_reimport["imported"] == 2

    engine = sa.create_engine(db_url)
    try:
        with engine.connect() as conn:
            count = conn.execute(sa.text("SELECT COUNT(*) FROM ics_puzzles")).scalar_one()
            assert count == 2
            row = conn.execute(
                sa.text("SELECT rating, themes, opening_tags FROM ics_puzzles WHERE id='00008'")
            ).one()
            assert row[0] == 1850
            assert "crushing" in row[1]
            assert row[2] == "Sicilian_Defense"
    finally:
        engine.dispose()

    # 2. .csv.gz with --limit 1
    gz_file = tmp_path / "sample.csv.gz"
    with gzip.open(gz_file, "wt", encoding="utf-8") as fh:
        fh.write(SAMPLE_LICHESS_CSV)
    db_url_gz = f"sqlite:///{tmp_path / 'import_gz.db'}"
    stats_gz = import_puzzles_from_csv(gz_file, database_url=db_url_gz, limit=1)
    assert stats_gz["imported"] == 1

    # 3. .csv.zst (if zstd/zstdcat or zstandard is available)
    zstd_bin = shutil.which("zstd")
    if zstd_bin:
        zst_file = tmp_path / "sample.csv.zst"
        subprocess.run([zstd_bin, "-q", "-f", str(csv_file), "-o", str(zst_file)], check=True)
        db_url_zst = f"sqlite:///{tmp_path / 'import_zst.db'}"
        stats_zst = import_puzzles_from_csv(zst_file, database_url=db_url_zst)
        assert stats_zst["imported"] == 3
        assert stats_zst["theme_count_total"] == 3


# ---------------------------------------------------------------------------
# 8. Phase 4 Scale Optimization: Alembic 0009, Theme Counts, Pivot Queries,
#    Postgres COPY Helper, Moderator Env Wiring & Lean Backup Verification
# ---------------------------------------------------------------------------


def test_alembic_0009_puzzle_scale_indexes_sqlite_and_postgres_sql(monkeypatch, tmp_path, capsys):
    pytest.importorskip("alembic")
    from alembic import command

    # Offline PostgreSQL SQL must emit table + composite B-tree + GIN expression index.
    pg_url = "postgresql://user:pass@localhost:5432/scidb"
    monkeypatch.setenv("DATABASE_URL", pg_url)
    command.upgrade(_alembic_cfg(pg_url), "0008_phase4_ics:0009_puzzle_scale_indexes", sql=True)
    sql_out = capsys.readouterr().out
    assert "CREATE TABLE ics_puzzle_theme_counts" in sql_out
    assert "ix_ics_puzzles_rating_id" in sql_out
    assert "ix_ics_puzzles_themes_tsv" in sql_out
    assert "to_tsvector('simple', themes)" in sql_out

    # Online SQLite upgrade 0008 -> 0009 -> downgrade 0008 -> re-upgrade head.
    db_url = f"sqlite:///{tmp_path}/scale_0009.db"
    monkeypatch.setenv("DATABASE_URL", db_url)
    cfg = _alembic_cfg(db_url)
    command.upgrade(cfg, "0008_phase4_ics")
    engine = sa.create_engine(db_url)
    try:
        command.upgrade(cfg, "head")
        insp = sa.inspect(engine)
        assert "ics_puzzle_theme_counts" in insp.get_table_names()
        idx_names = {ix["name"] for ix in insp.get_indexes("ics_puzzles")}
        assert "ix_ics_puzzles_rating_id" in idx_names
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0009_puzzle_scale_indexes"

        command.downgrade(cfg, "0008_phase4_ics")
        insp2 = sa.inspect(engine)
        assert "ics_puzzle_theme_counts" not in insp2.get_table_names()
        idx_names2 = {ix["name"] for ix in insp2.get_indexes("ics_puzzles")}
        assert "ix_ics_puzzles_rating_id" not in idx_names2
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0008_phase4_ics"

        command.upgrade(cfg, "head")
        assert "ics_puzzle_theme_counts" in sa.inspect(engine).get_table_names()
    finally:
        engine.dispose()


def test_theme_counts_table_cache_exact_token_match_and_stdin_import(tmp_path, monkeypatch):
    client = _new_client()

    # Seed populates ics_puzzle_theme_counts automatically and list_themes reads from it.
    with puzzles.puzzle_service._session_factory() as session:
        total_row = session.execute(
            sa.text("SELECT count FROM ics_puzzle_theme_counts WHERE theme = '__total__'")
        ).scalar_one()
        assert total_row >= 150

    t1 = client.get("/api/puzzles/themes").json()
    assert t1["total"] == total_row
    assert all(item["id"] != "__total__" for item in t1["themes"])

    # Unknown theme and impossible rating range return clean 404s.
    r_bad_theme = client.get("/api/puzzles/next", params={"theme": "nonExistentTheme999"})
    assert r_bad_theme.status_code == 404
    r_bad_range = client.get("/api/puzzles/next", params={"minRating": 3800, "maxRating": 3950})
    assert r_bad_range.status_code == 404

    # Exact-token theme match: a puzzle tagged ONLY "mateIn1" must not match theme="mate".
    isolated_url = f"sqlite:///{tmp_path}/exact_theme.db"
    svc = puzzles.PuzzleService(database_url=isolated_url)
    try:
        with svc._session_factory.begin() as session:
            session.add(IcsPuzzle(
                id="p_exact_1",
                fen="6k1/5ppp/8/8/8/8/5PPP/RR4K1 b - - 0 1",
                moves="g8h8 b1b8",
                rating=1200,
                rating_deviation=75,
                popularity=95,
                nb_plays=0,
                themes="mateIn1 backRankMate",
            ))
        svc.refresh_theme_counts()
        assert svc.get_next_puzzle(theme="mateIn1")["puzzle"]["id"] == "p_exact_1"
        with pytest.raises(puzzles.HTTPException) as exc_info:
            svc.get_next_puzzle(theme="mate")
        assert exc_info.value.status_code == 404
    finally:
        svc.close()

    # Stdin ('-') streaming import refreshes ics_puzzle_theme_counts as well.
    import io
    db_stdin = f"sqlite:///{tmp_path}/stdin_import.db"
    monkeypatch.setattr(sys, "stdin", io.StringIO(SAMPLE_LICHESS_CSV))
    stats = import_puzzles_from_csv("-", database_url=db_stdin)
    assert stats["imported"] == 3
    assert stats["theme_count_total"] == 3
    eng = sa.create_engine(db_stdin)
    try:
        with eng.connect() as conn:
            endgame_cnt = conn.execute(
                sa.text("SELECT count FROM ics_puzzle_theme_counts WHERE theme='endgame'")
            ).scalar_one()
            assert endgame_cnt == 2
    finally:
        eng.dispose()


def test_compose_moderator_env_and_lean_backup_script():
    compose_text = (PROJECT_ROOT / "docker-compose.prod.yml").read_text(encoding="utf-8")
    assert "SCIDB_MODERATOR_USERNAMES" in compose_text

    env_example_text = (PROJECT_ROOT / ".env.production.example").read_text(encoding="utf-8")
    assert "SCIDB_MODERATOR_USERNAMES=" in env_example_text

    backup_script = PROJECT_ROOT / "scripts" / "backup-postgres.sh"
    backup_text = backup_script.read_text(encoding="utf-8")
    assert "--exclude-table-data=public.ics_puzzles" in backup_text
    assert "CREATE TABLE public\\.ics_puzzles" in backup_text

    res = subprocess.run(["bash", "-n", str(backup_script)], capture_output=True, text=True)
    assert res.returncode == 0, res.stderr
