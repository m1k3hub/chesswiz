"""Phase 1 engine tests: Stockfish Play-vs-AI, Post-Game Game Review, and eco.bin lookup.

All Jev tests are strictly stubbed (zero network calls). Live Stockfish tests
exercise the repo's local ``engines/stockfish/stockfish-chesswiz`` binary when
present and verify clean process reaping (zero zombie processes).
"""

from __future__ import annotations

import asyncio
import os
import sys
import threading
import types
from pathlib import Path
from typing import Any

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

# Ensure opening-report/ is on sys.path whether pytest runs from repo root or opening-report/.
_OPENING_REPORT_DIR = Path(__file__).resolve().parent.parent
_REPO_ROOT = _OPENING_REPORT_DIR.parent
if str(_OPENING_REPORT_DIR) not in sys.path:
    sys.path.insert(0, str(_OPENING_REPORT_DIR))

import eco_lookup
import game_review
import native_play
import play_ai
import play_routes
import play_rules
from engines.engine_pool import EnginePool
from play_service import START_FEN, PlayService


def _local_stockfish_path() -> str | None:
    candidates = [
        os.environ.get("STOCKFISH_PATH", "").strip(),
        str(_REPO_ROOT / "engines" / "stockfish" / "stockfish-chesswiz"),
        "/opt/chesswiz/bin/stockfish",
    ]
    for cand in candidates:
        if cand and os.path.isfile(cand) and os.access(cand, os.X_OK):
            return cand
    return None


def _make_move_sequence(ucis: list[str], start_fen: str = START_FEN) -> list[dict[str, Any]]:
    fen = start_fen
    moves: list[dict[str, Any]] = []
    for idx, uci in enumerate(ucis, start=1):
        res = play_rules.make_move(fen, uci)
        assert res.legal, f"illegal test move {uci} from {fen}"
        moves.append({
            "ply": idx,
            "san": res.san,
            "uci": uci,
            "fenBefore": fen,
            "fen": res.fen,
        })
        fen = res.fen
    return moves


# ===========================================================================
# 1. Pure Deterministic Game Review Math (parity with tcl/app-gamereview.tcl)
# ===========================================================================

class TestGameReviewMath:
    def test_win_percent_matches_tcl_reference(self):
        assert game_review.win_percent(0) == pytest.approx(50.0, abs=1e-9)
        assert game_review.win_percent(100) == pytest.approx(59.10258971916128, abs=1e-9)
        assert game_review.win_percent(-100) == pytest.approx(40.89741028083871, abs=1e-9)
        assert game_review.win_percent(500) == pytest.approx(86.30716599681827, abs=1e-9)
        assert game_review.win_percent(1000) == pytest.approx(97.54474363414323, abs=1e-9)
        # Clamped beyond +/-1000 cp
        assert game_review.win_percent(2500) == pytest.approx(97.54474363414323, abs=1e-9)
        assert game_review.win_percent(-1500) == pytest.approx(2.4552563658567763, abs=1e-9)

    def test_win_percent_with_mate(self):
        assert game_review.win_percent(0, mate=3) == 100.0
        assert game_review.win_percent(-500, mate=1) == 100.0
        assert game_review.win_percent(0, mate=-2) == 0.0
        assert game_review.win_percent(500, mate=-1) == 0.0

    def test_move_accuracy_matches_tcl_reference(self):
        assert game_review.move_accuracy(50.0, 50.0) == pytest.approx(99.9999, abs=1e-6)
        assert game_review.move_accuracy(50.0, 60.0) == pytest.approx(99.9999, abs=1e-6)
        assert game_review.move_accuracy(60.0, 50.0) == pytest.approx(63.582619307109724, abs=1e-9)
        assert game_review.move_accuracy(90.0, 40.0) == pytest.approx(8.530271914344398, abs=1e-9)
        assert game_review.move_accuracy(100.0, 0.0) == 0.0

    def test_side_accuracy_matches_tcl_reference(self):
        assert game_review.side_accuracy([]) == 0.0
        assert game_review.side_accuracy([95.4, 88.2, 71.1]) == 84.9
        assert game_review.side_accuracy([100.0, 100.0]) == 100.0
        assert game_review.side_accuracy([0.0, 0.0]) == 0.0

    def test_classify_move_matches_tcl_reference(self):
        wp = game_review.win_percent
        assert game_review.classify_move(wp(100), wp(100), True, 0, gap_cp=200) == "Great"
        assert game_review.classify_move(wp(50), wp(45), True, 5) == "Best"
        assert game_review.classify_move(wp(50), wp(49), False, 1) == "Best"
        assert game_review.classify_move(wp(100), wp(85), False, 15) == "Excellent"
        assert game_review.classify_move(wp(100), wp(60), False, 40) == "Good"
        assert game_review.classify_move(wp(100), wp(20), False, 80) == "Inaccuracy"
        assert game_review.classify_move(wp(100), wp(-50), False, 150) == "Mistake"
        assert game_review.classify_move(wp(400), wp(0), False, 400) == "MissedWin"
        assert game_review.classify_move(wp(0), wp(-400), False, 400) == "Blunder"

    def test_mate_to_cp_signs(self):
        assert game_review.mate_to_cp(1) == 9990
        assert game_review.mate_to_cp(5) == 9950
        assert game_review.mate_to_cp(-1) == -9990
        assert game_review.mate_to_cp(-3) == -9970
        assert game_review.mate_to_cp(0) == 0


# ===========================================================================
# 2. Real eco.bin Opening Lookup (eco_lookup.py)
# ===========================================================================

class TestEcoLookup:
    @pytest.mark.parametrize(
        "sans,expected_code,name_substr",
        [
            (["e4", "e5", "Nf3", "Nc6", "Bb5"], "C60", "Ruy"),
            (["e4", "e5", "Nf3", "Nc6", "Bb5", "Nf6"], "C65", "Berlin"),
            (["e4", "c5"], "B20", "Sicilian"),
            (["e4", "c5", "Nf3", "d6", "d4", "cxd4", "Nxd4", "Nf6", "Nc3", "a6"], "B90", "Najdorf"),
            (["e4", "e6"], "C00", "French"),
            (["e4", "c6"], "B10", "Caro-Kann"),
            (["d4", "d5", "c4"], "D06", "Queen's Gambit"),
            (["e4", "e5", "Nf3", "Nc6", "Bc4"], "C50", "Italian"),
            (["d4", "Nf6", "c4", "g6"], "E60", "King's Indian"),
            (["d4", "Nf6", "c4", "g6", "Nc3", "Bg7", "e4", "d6"], "E70", "King's Indian"),
            (["d4", "d5", "Nf3", "Nf6", "Bf4"], "D02", "London"),
            (["c4"], "A10", "English Opening"),
            (["Nf3"], "A04", "Réti"),
        ],
    )
    def test_major_openings_from_eco_bin(self, sans, expected_code, name_substr):
        code, name = eco_lookup.lookup_eco(sans)
        assert code == expected_code
        assert name_substr in name

    def test_transposition_and_uci_and_pgn_formats(self):
        # King's Indian reached via English move order (1. c4 Nf6 2. d4 g6 3. Nc3 Bg7 4. e4 d6)
        code, name = eco_lookup.lookup_eco(["c4", "Nf6", "d4", "g6", "Nc3", "Bg7", "e4", "d6"])
        assert code == "E70"
        assert "King's Indian" in name

        # Comma-separated UCI string (as used by /api/opening-info)
        uci_code, uci_name = eco_lookup.lookup_eco(
            "e2e4,c7c5,g1f3,d7d6,d2d4,c5d4,f3d4,g8f6,b1c3,a7a6"
        )
        assert uci_code == "B90"
        assert "Najdorf" in uci_name

        # PGN string with move numbers and castling
        pgn_code, pgn_name = eco_lookup.lookup_eco("1. e4 e5 2. Nf3 Nc6 3. Bb5 a6 4. Ba4 Nf6 5. O-O")
        assert pgn_code == "C78"
        assert "Morphy" in pgn_name

    def test_empty_invalid_and_missing_eco_fallback(self):
        assert eco_lookup.lookup_eco([]) == ("", "")
        assert eco_lookup.lookup_eco("") == ("", "")
        assert eco_lookup.lookup_eco(["notamove"]) == ("", "")
        assert eco_lookup.lookup_eco(["e4", "e5"], eco_path="/nonexistent/does_not_exist.bin") == ("", "")


# ===========================================================================
# 3. Play vs Stockfish AI (play_ai.py)
# ===========================================================================

class TestPlayAi:
    def test_level_config_calibration_and_validation(self):
        prev_skill = -1
        prev_depth = 0
        prev_movetime = 0
        for lvl in range(1, 9):
            cfg = play_ai.get_level_config(lvl)
            assert cfg.level == lvl
            assert cfg.rating == play_ai.AI_RATINGS[lvl - 1]
            assert cfg.threads == 1
            assert cfg.hash_mb == 32
            assert cfg.skill_level > prev_skill
            assert cfg.depth > prev_depth
            assert cfg.movetime_ms > prev_movetime
            if cfg.limit_strength:
                assert cfg.uci_elo is not None
                assert 1320 <= cfg.uci_elo <= 3190
            prev_skill = cfg.skill_level
            prev_depth = cfg.depth
            prev_movetime = cfg.movetime_ms

        for bad in (0, 9, -1, True, False, "4", None):
            with pytest.raises(ValueError):
                play_ai.get_level_config(bad)  # type: ignore[arg-type]

    def test_build_uci_commands_standard_and_chess960(self):
        cfg_low = play_ai.get_level_config(1)
        cmds_std = play_ai.build_uci_commands(START_FEN, cfg_low, variant="standard")
        assert "setoption name UCI_Chess960 value false" in cmds_std
        assert "setoption name Skill Level value 0" in cmds_std
        assert "setoption name UCI_LimitStrength value false" in cmds_std
        assert any(c.startswith("go depth 1 movetime 50") for c in cmds_std)

        cfg_mid = play_ai.get_level_config(5)
        cmds_960 = play_ai.build_uci_commands("brkqnnrb/pppppppp/8/8/8/8/PPPPPPPP/BRKQNNRB w KQkq - 0 1", cfg_mid, variant="chess960")
        assert "setoption name UCI_Chess960 value true" in cmds_960
        assert "setoption name UCI_LimitStrength value true" in cmds_960
        assert "setoption name UCI_Elo value 1950" in cmds_960
        assert "setoption name Threads value 1" in cmds_960
        assert "setoption name Hash value 32" in cmds_960

    def test_concurrency_guard_and_cancellation_on_finish(self, monkeypatch):
        async def _scenario():
            started = asyncio.Event()
            release = asyncio.Event()
            calls = 0

            async def slow_computer(fen: str, *, level: int, variant: str = "standard", **_kw) -> str:
                nonlocal calls
                calls += 1
                started.set()
                await release.wait()
                return "e2e4"

            class StubService:
                def __init__(self):
                    self.match = {
                        "id": "match-ai-1",
                        "variant": "standard",
                        "status": "playing",
                        "startFen": START_FEN,
                        "white": {"id": "ai-stockfish-L3", "name": "Stockfish Level 3", "isAi": True, "aiLevel": 3},
                        "black": {"id": "guest-1234", "name": "Guest", "isGuest": True},
                    }
                    self.fen = START_FEN
                    self.submitted: list[tuple[Any, ...]] = []
                    self.subs: list[Any] = []
                    self.hooks: list[Any] = []

                def register_ai_hook(self, cb):
                    self.hooks.append(cb)

                def subscribe(self, cb):
                    self.subs.append(cb)
                    return lambda: self.subs.remove(cb) if cb in self.subs else None

                def get_match(self, mid):
                    return dict(self.match) if mid == self.match["id"] else None

                def get_match_fen(self, mid):
                    return self.fen, self.match["variant"]

                def submit_move(self, user, match_id, uci, *, validated=None, expected_fen=None):
                    self.submitted.append((user["id"], match_id, uci, expected_fen))
                    return {"move": {"uci": uci}}

                def emit(self, ev):
                    for cb in list(self.subs):
                        cb(ev)

            svc = StubService()
            pool = EnginePool(2)
            monkeypatch.setattr(play_ai, "_custom_move_computer", slow_computer)
            play_ai.attach_to_play_service(svc, pool)

            try:
                # Two rapid calls for the same match + FEN must spawn only ONE Stockfish task.
                t1 = play_ai.schedule_ai_move("match-ai-1")
                t2 = play_ai.schedule_ai_move("match-ai-1")
                assert t1 is not None
                assert t1 is t2

                await asyncio.wait_for(started.wait(), timeout=2.0)
                assert calls == 1

                # Match finishes while AI is thinking -> task must cancel cleanly and NOT submit a move.
                svc.match["status"] = "finished"
                svc.emit({"type": "match.finish", "matchId": "match-ai-1"})
                await asyncio.gather(t1, return_exceptions=True)
                assert t1.cancelled() or t1.done()
                assert svc.submitted == []
            finally:
                await play_ai.shutdown_ai_tasks()

        asyncio.run(_scenario())

    def test_chess960_castling_validates_through_native_play(self, monkeypatch):
        async def _scenario():
            fen_960 = "4k3/8/8/8/8/8/PPPPPPPP/3K2R1 w G - 0 1"
            fen_after = "4k3/8/8/8/8/8/PPPPPPPP/5RK1 b - - 1 1"
            validated_calls: list[tuple[str, str, str]] = []

            async def fake_validate(fen: str, uci: str, variant: str):
                validated_calls.append((fen, uci, variant))
                return play_rules.MoveResult(legal=True, san="O-O", fen=fen_after)

            async def fake_computer(fen: str, *, level: int, variant: str = "standard", **_kw) -> str:
                assert variant == "chess960"
                return "d1g1"  # Stockfish Chess960 KxR castling UCI

            class StubService:
                def __init__(self):
                    self.match = {
                        "id": "match-960",
                        "variant": "chess960",
                        "status": "playing",
                        "startFen": fen_960,
                        "white": {"id": "ai-stockfish-L6", "name": "Stockfish Level 6", "isAi": True, "aiLevel": 6},
                        "black": {"id": "u1", "name": "Human"},
                    }
                    self.fen = fen_960
                    self.submitted: list[tuple[Any, ...]] = []

                def register_ai_hook(self, _cb):
                    pass

                def subscribe(self, _cb):
                    return lambda: None

                def get_match(self, mid):
                    return dict(self.match) if mid == "match-960" else None

                def get_match_fen(self, mid):
                    return self.fen, "chess960"

                def submit_move(self, user, match_id, uci, *, validated=None, expected_fen=None):
                    self.submitted.append((user, match_id, uci, validated, expected_fen))
                    return {"move": {"uci": uci, "san": validated.san}}

            svc = StubService()
            monkeypatch.setattr(native_play, "validate_move", fake_validate)
            monkeypatch.setattr(play_ai, "_custom_move_computer", fake_computer)
            play_ai.attach_to_play_service(svc, EnginePool(2))

            try:
                task = play_ai.schedule_ai_move("match-960")
                assert task is not None
                await asyncio.wait_for(task, timeout=2.0)

                assert validated_calls == [(fen_960, "d1g1", "chess960")]
                assert len(svc.submitted) == 1
                ai_user, mid, uci, validated, exp_fen = svc.submitted[0]
                assert ai_user["id"] == "ai-stockfish-L6"
                assert mid == "match-960"
                assert uci == "d1g1"
                assert validated.san == "O-O"
                assert validated.fen == fen_after
                assert exp_fen == fen_960
            finally:
                await play_ai.shutdown_ai_tasks()

        asyncio.run(_scenario())

    def test_post_api_play_ai_validation_and_creation(self, monkeypatch):
        created_args: list[dict[str, Any]] = []

        class StubService:
            def register_ai_hook(self, _cb):
                pass

            def subscribe(self, _cb):
                return lambda: None

            def get_match(self, _mid):
                return None

            def create_ai_match(self, user, *, level, color, variant, time_control, start_fen=None):
                created_args.append({
                    "user": user,
                    "level": level,
                    "color": color,
                    "variant": variant,
                    "time_control": time_control,
                    "start_fen": start_fen,
                })
                return {
                    "id": "match-new-ai",
                    "variant": variant,
                    "timeControl": time_control,
                    "rated": False,
                    "white": user,
                    "black": {
                        "id": f"ai-stockfish-L{level}",
                        "name": f"Stockfish Level {level}",
                        "rating": play_ai.AI_RATINGS[level - 1],
                        "isGuest": False,
                        "isAi": True,
                        "aiLevel": level,
                    },
                    "startFen": start_fen or START_FEN,
                    "ply": 0,
                    "status": "playing",
                }

        async def fake_rate_limit(_req):
            return None

        async def fake_play_user(_req, _auth):
            return {"id": "guest-aaaa1111", "name": "Guest-1111", "rating": 1500}, True, "guest-aaaa1111.sig"

        async def fake_computer(fen: str, *, level: int, variant: str = "standard", **_kw) -> str:
            return "e7e5"

        svc = StubService()
        monkeypatch.setattr(play_routes, "_rate_limit", fake_rate_limit)
        monkeypatch.setattr(play_routes, "_play_user", fake_play_user)
        monkeypatch.setattr(play_ai, "_custom_move_computer", fake_computer)
        play_ai.attach_to_play_service(svc, EnginePool(2))

        app = FastAPI()
        app.include_router(play_ai.router)
        client = TestClient(app)

        # Invalid level -> 400
        bad_lvl = client.post("/api/play/ai", json={"level": 9, "color": "white", "variant": "standard"})
        assert bad_lvl.status_code == 400

        # Invalid variant -> 400
        bad_var = client.post("/api/play/ai", json={"level": 3, "color": "white", "variant": "crazyhouse"})
        assert bad_var.status_code == 400

        # Invalid startFen -> 400
        bad_fen = client.post("/api/play/ai", json={"level": 3, "color": "white", "startFen": "not a fen"})
        assert bad_fen.status_code == 400

        # Valid request -> 200
        ok = client.post(
            "/api/play/ai",
            json={
                "level": 4,
                "color": "white",
                "variant": "standard",
                "timeControl": {"baseSeconds": 300, "incrementSeconds": 3, "kind": "blitz"},
            },
        )
        assert ok.status_code == 200
        data = ok.json()
        assert data["id"] == "match-new-ai"
        assert data["black"]["id"] == "ai-stockfish-L4"
        assert data["black"]["rating"] == 1700
        assert ok.headers.get("X-Play-Guest-Id") == "guest-aaaa1111"
        assert len(created_args) == 1
        assert created_args[0]["level"] == 4
        assert created_args[0]["color"] == "white"

        # Missing Stockfish binary with no stub -> 503 fail closed
        monkeypatch.setattr(play_ai, "_custom_move_computer", None)
        monkeypatch.setattr(play_ai, "resolve_stockfish_path", lambda: "")
        no_sf = client.post("/api/play/ai", json={"level": 2, "color": "white"})
        assert no_sf.status_code == 503

    def test_live_stockfish_standard_and_chess960(self):
        sf_path = _local_stockfish_path()
        if not sf_path:
            pytest.skip("local Stockfish binary not present")

        async def _run():
            # Standard opening move at level 1 and level 5
            uci_l1 = await play_ai.compute_stockfish_move(START_FEN, level=1, variant="standard", engine_path=sf_path)
            assert play_rules.make_move(START_FEN, uci_l1).legal

            uci_l5 = await play_ai.compute_stockfish_move(START_FEN, level=5, variant="standard", engine_path=sf_path)
            assert play_rules.make_move(START_FEN, uci_l5).legal

            # Chess960 position
            fen_960 = "brkqnnrb/pppppppp/8/8/8/8/PPPPPPPP/BRKQNNRB w KQkq - 0 1"
            uci_960 = await play_ai.compute_stockfish_move(fen_960, level=3, variant="chess960", engine_path=sf_path)
            assert len(uci_960) in (4, 5)
            assert uci_960[:2] != uci_960[2:4]

        asyncio.run(_run())

    def test_terminate_engine_swallows_pending_stderr_task_cancellation(self):
        async def _scenario():
            # Case 1: stderr_task actively blocked inside _drain_stream waiting on readline()
            class BlockingReader:
                async def readline(self) -> bytes:
                    await asyncio.Event().wait()
                    return b""

            drain_task = asyncio.create_task(play_ai._drain_stream(BlockingReader()))  # type: ignore[arg-type]
            await asyncio.sleep(0)  # let drain_task enter readline()
            assert not drain_task.done()
            await play_ai._terminate_engine(None, drain_task)
            assert drain_task.done()

            # Case 2: stderr_task scheduled but not yet started (cancel raises CancelledError directly)
            unstarted_task = asyncio.create_task(asyncio.Event().wait())
            assert not unstarted_task.done()
            await play_ai._terminate_engine(None, unstarted_task)
            assert unstarted_task.cancelled() or unstarted_task.done()

        asyncio.run(_scenario())


# ===========================================================================
# 4. Post-Game Computer Analysis / Game Review (game_review.py)
# ===========================================================================

class TestGameReview:
    def test_stubbed_review_pipeline_and_jev_key_moments(self, monkeypatch):
        # 4-ply Fool's Mate: 1. f3 e5 2. g4 Qh4#
        moves = _make_move_sequence(["f2f3", "e7e5", "g2g4", "d8h4"])
        fens = [START_FEN] + [m["fen"] for m in moves]

        # Stub UCI evaluations (side-to-move POV!)
        stub_evals = [
            game_review.PositionEval(fen=fens[0], stm_cp=20, stm_mate=None, best_move="e2e4"),
            # After 1. f3 (Black to move, Black is better +60 -> White is -60)
            game_review.PositionEval(fen=fens[1], stm_cp=60, stm_mate=None, best_move="e7e5"),
            # After 1... e5 (White to move, White is -60)
            game_review.PositionEval(fen=fens[2], stm_cp=-60, stm_mate=None, best_move="e2e4"),
            # After 2. g4 (Black to move, Black has Mate in 1!)
            game_review.PositionEval(fen=fens[3], stm_cp=9990, stm_mate=1, best_move="d8h4"),
            # After 2... Qh4# (White to move, White is checkmated!)
            game_review.PositionEval(fen=fens[4], stm_cp=-10000, stm_mate=None, best_move=None, is_checkmated=True),
        ]

        async def fake_eval(in_fens, **_kw):
            assert len(in_fens) == 5
            return stub_evals

        jev_calls: list[tuple[dict[str, Any], list[dict[str, Any]], int]] = []

        async def fake_pick_key_moments(summary, candidates, max_moments=3):
            jev_calls.append((summary, candidates, max_moments))
            # Pick ply 3 with custom coaching wording AND include a bogus ply 99 that must be filtered out!
            return [
                {"ply": 3, "san": "g4", "reason": "Exposes the king diagonal to immediate checkmate.", "bestMove": "e2e4"},
                {"ply": 99, "san": "??", "reason": "Hallucinated ply should be ignored", "bestMove": None},
            ]

        fake_jev_mod = types.ModuleType("jev_client")
        fake_jev_mod.pick_key_moments = fake_pick_key_moments  # type: ignore[attr-defined]
        monkeypatch.setitem(sys.modules, "jev_client", fake_jev_mod)
        monkeypatch.setattr(game_review, "_custom_evaluator", fake_eval)

        result = asyncio.run(game_review.run_review_analysis("match-fools", START_FEN, moves))

        assert result["status"] == "complete"
        assert result["matchId"] == "match-fools"
        assert result["total"] == 4
        assert result["completed"] == 4
        assert len(result["plies"]) == 4

        # Ply 1 (1. f3): wpBefore=51.8 -> wpAfter=44.5 (wpLoss ~7.3 => Inaccuracy)
        p1 = result["plies"][0]
        assert p1["ply"] == 1
        assert p1["san"] == "f3"
        assert p1["evalCp"] == -60  # White POV!
        assert p1["classification"] == "Inaccuracy"
        assert p1["bestMove"] == "e2e4"

        # Ply 2 (1... e5): played bestMove -> Best
        p2 = result["plies"][1]
        assert p2["classification"] == "Best"
        assert p2["cpLoss"] == 0

        # Ply 3 (2. g4): blunder into Mate in 1 -> Blunder, White-POV mate = -1
        p3 = result["plies"][2]
        assert p3["classification"] == "Blunder"
        assert p3["mate"] == -1
        assert p3["evalCp"] == -9990
        assert p3["winPct"] == 0.0

        # Ply 4 (2... Qh4#): delivered checkmate -> Best, White-POV winPct = 0.0
        p4 = result["plies"][3]
        assert p4["classification"] == "Best"
        assert p4["evalCp"] == -10000
        assert p4["winPct"] == 0.0

        assert result["summary"]["white"]["inaccuracies"] == 1
        assert result["summary"]["white"]["blunders"] == 1
        assert result["summary"]["black"]["blunders"] == 0
        assert result["blackAccuracy"] > result["whiteAccuracy"]
        assert result["whiteAcpl"] > result["blackAcpl"]

        # Jev was called with bounded candidates and bogus ply 99 was rejected
        assert len(jev_calls) == 1
        assert len(result["keyMoments"]) == 1
        assert result["keyMoments"][0]["ply"] == 3
        assert result["keyMoments"][0]["reason"] == "Exposes the king diagonal to immediate checkmate."

        # Verify deterministic fallback when Jev raises an exception
        async def failing_pick(_summary, _candidates, max_moments=3):
            raise RuntimeError("Jev unavailable")

        fake_jev_mod.pick_key_moments = failing_pick  # type: ignore[attr-defined]
        fallback_res = asyncio.run(game_review.run_review_analysis("match-fools-fb", START_FEN, moves))
        assert len(fallback_res["keyMoments"]) == 2
        # Largest win-% drop (ply 3 Blunder) comes first deterministically
        assert fallback_res["keyMoments"][0]["ply"] == 3
        assert fallback_res["keyMoments"][1]["ply"] == 1

    def test_review_endpoints_idempotency_events_persistence_and_rate_limit(self, monkeypatch):
        game_review.reset_review_state()
        moves = _make_move_sequence(["e2e4", "e7e5"])
        fens = [START_FEN] + [m["fen"] for m in moves]
        eval_count = 0

        async def fake_eval(in_fens, *, on_progress=None, **_kw):
            nonlocal eval_count
            eval_count += 1
            if on_progress is not None:
                res = on_progress(1, 2)
                if asyncio.iscoroutine(res):
                    await res
                res2 = on_progress(2, 2)
                if asyncio.iscoroutine(res2):
                    await res2
            return [
                game_review.PositionEval(fen=fens[0], stm_cp=20, stm_mate=None, best_move="e2e4"),
                game_review.PositionEval(fen=fens[1], stm_cp=-20, stm_mate=None, best_move="e7e5"),
                game_review.PositionEval(fen=fens[2], stm_cp=20, stm_mate=None, best_move="g1f3"),
            ]

        class MemoryReviewStore:
            def __init__(self):
                self.saved: dict[str, dict[str, Any]] = {}
                self.history: list[tuple[str, str]] = []

            def save_game_review(self, match_id: str, status: str, payload: dict[str, Any]) -> None:
                self.history.append((match_id, status))
                self.saved[match_id] = {"status": status, "matchId": match_id, **payload}

            def get_game_review(self, match_id: str) -> dict[str, Any] | None:
                return self.saved.get(match_id)

        class StubPlayService:
            def __init__(self):
                self.store = MemoryReviewStore()
                self.events: list[dict[str, Any]] = []
                self.matches = {
                    "m-playing": {"id": "m-playing", "status": "playing", "variant": "standard", "startFen": START_FEN},
                    "m-done": {"id": "m-done", "status": "finished", "variant": "standard", "startFen": START_FEN},
                    "m-empty": {"id": "m-empty", "status": "finished", "variant": "standard", "startFen": START_FEN},
                    "m-preseeded": {"id": "m-preseeded", "status": "finished", "variant": "standard", "startFen": START_FEN},
                }
                self.moves_map = {
                    "m-done": moves,
                    "m-empty": [],
                    "m-preseeded": moves,
                }

            def get_match(self, mid: str):
                return self.matches.get(mid)

            def get_match_moves(self, mid: str):
                return list(self.moves_map.get(mid, []))

            def emit_external_event(self, ev: dict[str, Any]) -> None:
                self.events.append(ev)

        svc = StubPlayService()
        svc.store.save_game_review("m-preseeded", "complete", {
            "completed": 2,
            "total": 2,
            "whiteAccuracy": 95.0,
            "blackAccuracy": 94.0,
            "whiteAcpl": 10,
            "blackAcpl": 12,
            "summary": {
                "white": {"inaccuracies": 0, "mistakes": 0, "blunders": 0},
                "black": {"inaccuracies": 0, "mistakes": 0, "blunders": 0},
            },
            "plies": [],
            "keyMoments": [],
        })

        fake_jev_mod = types.ModuleType("jev_client")
        async def _noop_pick(_s, _c, max_moments=3):
            return []
        fake_jev_mod.pick_key_moments = _noop_pick  # type: ignore[attr-defined]
        monkeypatch.setitem(sys.modules, "jev_client", fake_jev_mod)
        monkeypatch.setattr(game_review, "_custom_evaluator", fake_eval)
        # Ensure local rate-limiter is used cleanly in this isolated test
        monkeypatch.delitem(sys.modules, "runtime_adapter", raising=False)
        game_review.attach_review_services(svc, EnginePool(2))

        app = FastAPI()
        app.include_router(game_review.router)
        with TestClient(app) as client:
            # GET before review -> status "none"
            r0 = client.get("/api/play/match/m-done/review")
            assert r0.status_code == 200
            assert r0.json() == {"status": "none", "matchId": "m-done"}

            # POST unknown match -> 404
            assert client.post("/api/play/match/m-unknown/review").status_code == 404

            # POST playing match -> 400
            assert client.post("/api/play/match/m-playing/review").status_code == 400

            # POST pre-seeded complete match in store -> idempotent return without calling evaluator
            r_pre = client.post("/api/play/match/m-preseeded/review")
            assert r_pre.status_code == 200
            assert r_pre.json()["status"] == "complete"
            assert eval_count == 0

            # POST finished empty match -> immediate complete
            r_empty = client.post("/api/play/match/m-empty/review")
            assert r_empty.status_code == 200
            assert r_empty.json()["status"] == "complete"
            assert r_empty.json()["plies"] == []

            # POST finished match -> runs background review & finishes
            r_start = client.post("/api/play/match/m-done/review")
            assert r_start.status_code == 200
            assert r_start.json()["status"] in ("running", "complete")

            # Poll GET briefly until background task transitions to complete
            import time as _time
            done_body = {}
            for _ in range(100):
                r_get = client.get("/api/play/match/m-done/review")
                assert r_get.status_code == 200
                done_body = r_get.json()
                if done_body.get("status") == "complete":
                    break
                _time.sleep(0.01)
            assert done_body["status"] == "complete"
            assert done_body["whiteAccuracy"] == 100.0
            assert done_body["blackAccuracy"] == 100.0
            assert eval_count == 1

            # Second POST on same completed match -> idempotent (eval_count stays 1!)
            r_idem = client.post("/api/play/match/m-done/review")
            assert r_idem.status_code == 200
            assert r_idem.json()["status"] == "complete"
            assert eval_count == 1

            # Verify WS events emitted and persistence transitions recorded
            ev_types = [e["type"] for e in svc.events if e.get("matchId") == "m-done"]
            assert "match.review.progress" in ev_types
            assert "match.review.done" in ev_types
            assert ("m-done", "running") in svc.store.history
            assert ("m-done", "complete") in svc.store.history

            # Verify 6/min per-IP rate limit triggers 429 on 7th POST
            # (We already made 6 POSTs above: unknown, playing, preseeded, empty, done, done-idem)
            r_429 = client.post("/api/play/match/m-done/review")
            assert r_429.status_code == 429

        game_review.reset_review_state()

    def test_orphaned_persisted_running_review_recovers_while_active_task_is_idempotent(self, monkeypatch):
        game_review.reset_review_state()
        moves = _make_move_sequence(["e2e4", "e7e5"])
        fens = [START_FEN] + [m["fen"] for m in moves]
        eval_calls = 0
        eval_started = threading.Event()
        release_eval = threading.Event()

        async def gated_eval(in_fens, **_kw):
            nonlocal eval_calls
            eval_calls += 1
            eval_started.set()
            await asyncio.to_thread(release_eval.wait, 5.0)
            return [
                game_review.PositionEval(fen=fens[0], stm_cp=20, stm_mate=None, best_move="e2e4"),
                game_review.PositionEval(fen=fens[1], stm_cp=-20, stm_mate=None, best_move="e7e5"),
                game_review.PositionEval(fen=fens[2], stm_cp=20, stm_mate=None, best_move="g1f3"),
            ]

        class MemoryReviewStore:
            def __init__(self):
                self.saved: dict[str, dict[str, Any]] = {}

            def save_game_review(self, match_id: str, status: str, payload: dict[str, Any]) -> None:
                self.saved[match_id] = {"status": status, "matchId": match_id, **payload}

            def get_game_review(self, match_id: str) -> dict[str, Any] | None:
                return self.saved.get(match_id)

        class StubPlayService:
            def __init__(self):
                self.store = MemoryReviewStore()
                self.match = {"id": "m-orphan", "status": "finished", "variant": "standard", "startFen": START_FEN}

            def get_match(self, mid: str):
                return self.match if mid == "m-orphan" else None

            def get_match_moves(self, mid: str):
                return list(moves) if mid == "m-orphan" else []

            def emit_external_event(self, _ev: dict[str, Any]) -> None:
                pass

        svc = StubPlayService()
        # Simulate orphaned Postgres row left in "running" after a server crash/restart (no live task!)
        svc.store.save_game_review("m-orphan", "running", {"completed": 1, "total": 2})

        fake_jev_mod = types.ModuleType("jev_client")
        async def _noop_pick(_s, _c, max_moments=3):
            return []
        fake_jev_mod.pick_key_moments = _noop_pick  # type: ignore[attr-defined]
        monkeypatch.setitem(sys.modules, "jev_client", fake_jev_mod)
        monkeypatch.setattr(game_review, "_custom_evaluator", gated_eval)
        monkeypatch.delitem(sys.modules, "runtime_adapter", raising=False)
        game_review.attach_review_services(svc, EnginePool(2))

        app = FastAPI()
        app.include_router(game_review.router)
        with TestClient(app) as client:
            # 1. GET on orphaned persisted "running" row returns "none" (does not poll forever)
            r_get_orphan = client.get("/api/play/match/m-orphan/review")
            assert r_get_orphan.status_code == 200
            assert r_get_orphan.json() == {"status": "none", "matchId": "m-orphan"}

            # 2. POST re-starts the review cleanly
            r_post_1 = client.post("/api/play/match/m-orphan/review")
            assert r_post_1.status_code == 200
            assert r_post_1.json()["status"] == "running"
            assert eval_started.wait(timeout=2.0)

            # 3. While active task IS running, GET returns "running" and second POST is idempotent (no duplicate work)
            r_get_active = client.get("/api/play/match/m-orphan/review")
            assert r_get_active.status_code == 200
            assert r_get_active.json()["status"] == "running"

            r_post_2 = client.post("/api/play/match/m-orphan/review")
            assert r_post_2.status_code == 200
            assert r_post_2.json()["status"] == "running"
            assert eval_calls == 1

            # 4. Release evaluator -> completes cleanly
            release_eval.set()
            import time as _time
            final_body = {}
            for _ in range(100):
                final_body = client.get("/api/play/match/m-orphan/review").json()
                if final_body.get("status") == "complete":
                    break
                _time.sleep(0.01)
            assert final_body["status"] == "complete"
            assert eval_calls == 1

        game_review.reset_review_state()

    def test_live_stockfish_fools_mate_review(self, monkeypatch):
        sf_path = _local_stockfish_path()
        if not sf_path:
            pytest.skip("local Stockfish binary not present")

        # Ensure zero network calls to Jev
        fake_jev_mod = types.ModuleType("jev_client")
        async def _no_jev(_s, _c, max_moments=3):
            return []
        fake_jev_mod.pick_key_moments = _no_jev  # type: ignore[attr-defined]
        monkeypatch.setitem(sys.modules, "jev_client", fake_jev_mod)
        monkeypatch.setattr(game_review, "_custom_evaluator", None)

        moves = _make_move_sequence(["f2f3", "e7e5", "g2g4", "d8h4"])
        progress_seen: list[tuple[int, int]] = []

        result = asyncio.run(
            game_review.run_review_analysis(
                "match-live-fools",
                START_FEN,
                moves,
                depth=8,
                movetime_ms=60,
                engine_path=sf_path,
                on_progress=lambda c, t: progress_seen.append((c, t)),
            )
        )

        assert result["status"] == "complete"
        assert result["total"] == 4
        assert len(result["plies"]) == 4
        assert progress_seen  # at least one progress callback fired

        # Ply 3 (2. g4??) walks straight into forced mate-in-1 (Qh4#)
        p3 = result["plies"][2]
        assert p3["san"] == "g4"
        assert p3["classification"] == "Blunder"
        assert p3["mate"] == -1
        assert p3["winPct"] == 0.0

        # Ply 4 (2... Qh4#) delivers mate
        p4 = result["plies"][3]
        assert p4["san"] == "Qh4#"
        assert p4["classification"] == "Best"
        assert p4["winPct"] == 0.0

        assert result["blackAccuracy"] > result["whiteAccuracy"]
        assert result["summary"]["white"]["blunders"] >= 1
        assert any(km["ply"] == 3 for km in result["keyMoments"])
