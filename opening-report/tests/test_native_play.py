"""Chess960 native-rules integration for Calabar."""
from __future__ import annotations

import asyncio
import os
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from play_rules import MoveResult
from play_service import PlayService, play_service
from runtime_adapter import app
from tcl_bridge import TclBridge
import native_play

client = TestClient(app)


@pytest.fixture(autouse=True)
def reset_service():
    play_service.reset()
    yield
    play_service.reset()


def native_bridge() -> TclBridge:
    interp = os.environ.get("TCL_INTERP", "")
    script = os.environ.get("TCL_BRIDGE_PATH", "")
    if not interp or not Path(interp).exists() or not script or not Path(script).exists():
        pytest.skip("real native bridge is not configured")
    return TclBridge()


def seek_payload(start_fen: str | None) -> dict:
    payload = {
        "timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 2},
        "rated": False,
        "variant": "chess960",
        "color": "w",
    }
    if start_fen is not None:
        payload["startFen"] = start_fen
    return payload


def test_native_uci_rejects_promotion_suffix_and_non_castling_rook():
    # Standard X-FEN with two rooks on kingside: castling rook is outermost h1.
    fen_two_rooks = "r4k1r/8/8/8/8/8/8/R2K1R1R w KQkq - 0 1"
    assert native_play._native_uci(fen_two_rooks, "d1h1") == "O-O"
    assert native_play._native_uci(fen_two_rooks, "d1f1") == "d1f1"  # non-castling rook
    assert native_play._native_uci(fen_two_rooks, "d1h1q") == "d1h1q"  # 5-char bogus suffix

    # Explicit Shredder/X-FEN castling rook letter F allows d1f1 and blocks d1h1.
    fen_shredder = "r4k1r/8/8/8/8/8/8/R2K1R1R w Fkq - 0 1"
    assert native_play._native_uci(fen_shredder, "d1f1") == "O-O"
    assert native_play._native_uci(fen_shredder, "d1h1") == "d1h1"

    # No castling rights at all -> never translates to O-O.
    fen_no_rights = "r4k1r/8/8/8/8/8/8/R2K3R w - - 0 1"
    assert native_play._native_uci(fen_no_rights, "d1h1") == "d1h1"


@pytest.mark.asyncio
async def test_native_chess960_start_bounds_and_castling():
    bridge = native_bridge()
    try:
        start = await bridge.chess960_start(1)
        assert start["fen"] != "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
        assert len(start["fen"].split()) == 6

        # 1-indexed upper bound 960 must succeed; out-of-range 0 must return 400 cleanly (no crash/hang).
        start_960 = await bridge.chess960_start(960)
        assert start_960 and start_960.get("fen")
        bad_zero = await bridge.chess960_start(0)
        assert bad_zero and bad_zero.get("code") == 400 and "fen" not in bad_zero

        fen = "r4k1r/8/8/8/8/8/8/R2K3R w KQkq - 0 1"
        result = await bridge.position_legal({"fen": fen, "uci": "O-O", "variant": "chess960"})
        assert result["legal"] is True
        assert result["san"] == "O-O"
        assert result["fen"].endswith("R4RK1 b kq - 1 1")

        illegal = await bridge.position_legal({"fen": fen, "uci": "d1g1", "variant": "chess960"})
        assert illegal["legal"] is False

        attacked = "r4k1r/5r2/8/8/8/8/8/R2K3R w KQkq - 0 1"
        through_check = await bridge.position_legal({"fen": attacked, "uci": "O-O", "variant": "chess960"})
        assert through_check["legal"] is False

        # Concurrent persistent RPC calls must serialize cleanly without StreamReader RuntimeError.
        results = await asyncio.gather(
            bridge.chess960_start(1),
            bridge.chess960_start(518),
            bridge.position_legal({"fen": fen, "uci": "O-O", "variant": "chess960"}),
            bridge.position_legal({"fen": fen, "uci": "O-O-O", "variant": "chess960"}),
        )
        assert results[0]["idn"] == 1
        assert results[1]["idn"] == 518
        assert results[2]["legal"] is True and results[2]["san"] == "O-O"
        assert results[3]["legal"] is True and results[3]["san"] == "O-O-O"
    finally:
        await bridge.aclose()


@pytest.mark.asyncio
async def test_native_result_can_commit_and_service_never_falls_back():
    bridge = native_bridge()
    try:
        fen = "r4k1r/8/8/8/8/8/8/R2K3R w KQkq - 0 1"
        service = PlayService()
        seek = service.create_seek({"id": "a", "name": "A", "rating": 1500}, seek_payload(fen))
        match = service.accept_seek({"id": "b", "name": "B", "rating": 1500}, seek["id"])

        # Without a native result, Chess960 must not silently use the standard fallback.
        with pytest.raises(RuntimeError, match="native"):
            service.submit_move({"id": "a", "name": "A", "rating": 1500}, match["id"], "O-O")

        native = await bridge.position_legal({"fen": fen, "uci": "O-O", "variant": "chess960"})
        validated = MoveResult(
            legal=native["legal"], san=native["san"], fen=native["fen"],
            checkmate=native.get("checkmate", False),
            stalemate=native.get("stalemate", False), draw=native.get("draw"),
        )
        outcome = service.submit_move({"id": "a", "name": "A", "rating": 1500}, match["id"], "O-O", validated=validated)
        assert outcome["move"]["san"] == "O-O"
        assert service.get_match_moves(match["id"])[0]["fen"].endswith("R4RK1 b kq - 1 1")
    finally:
        await bridge.aclose()


@pytest.mark.asyncio
async def test_fastapi_chess960_start_and_move_round_trip():
    bridge = native_bridge()
    assert bridge.is_available()
    # Native generation is genuinely exercised when no startFen is supplied.
    generated = client.post("/api/play/seek", json=seek_payload(None))
    assert generated.status_code == 200, generated.text
    assert generated.json()["variant"] == "chess960"
    assert len(generated.json()["startFen"].split()) == 6

    # An explicit native castling FEN exercises the REST move path with signed guest token.
    fen = "r4k1r/8/8/8/8/8/8/R2K3R w KQkq - 0 1"
    guest_a = client.post("/api/play/guest").json()
    guest_b = client.post("/api/play/guest").json()
    first = client.post("/api/play/seek", json=seek_payload(fen), headers={"X-Play-Guest-Token": guest_a["guestToken"]})
    match = client.post(
        f"/api/play/seek/{first.json()['id']}/accept",
        headers={"X-Play-Guest-Token": guest_b["guestToken"]},
    ).json()
    response = client.post(
        f"/api/play/match/{match['id']}/move",
        json={"uci": "O-O"},
        headers={"X-Play-Guest-Token": guest_a["guestToken"]},
    )
    assert response.status_code == 200, response.text
    assert response.json()["move"]["san"] == "O-O"
    moves = client.get(f"/api/play/match/{match['id']}/moves").json()
    assert moves[0]["fen"].endswith("R4RK1 b kq - 1 1")

    # The browser's king-to-own-rook intent is translated to the same native
    # castling result rather than being treated as a rook capture.
    translated = await native_play.validate_move(fen, "d1h1", "chess960")
    assert translated.legal and translated.san == "O-O"
    assert translated.fen.endswith("R4RK1 b kq - 1 1")
    await native_play.close_all_bridges()


@pytest.mark.asyncio
async def test_warm_worker_reuses_process_for_first_native_move():
    native_bridge()  # Skip when there is no configured interpreter.
    try:
        assert await native_play.warm_rules_worker()
        pool = native_play.get_bridge_pool()
        async with pool.acquire() as worker:
            process = worker._proc
            assert process and process.returncode is None
        result = await native_play.validate_move("r4k1r/8/8/8/8/8/8/R2K3R w KQkq - 0 1", "d1h1", "chess960")
        assert result.legal and result.san == "O-O"
        assert worker._proc is process
        assert pool.created_count == 1
    finally:
        await native_play.close_all_bridges()


@pytest.mark.asyncio
async def test_warm_worker_can_retry_after_failure_and_cancellation(monkeypatch):
    from unittest.mock import AsyncMock

    monkeypatch.setattr(native_play, "_tcl_bridge_configured", lambda: False)
    assert not await native_play.warm_rules_worker()
    monkeypatch.setattr(native_play, "_tcl_bridge_configured", lambda: True)
    worker = AsyncMock()
    worker._ensure_proc.side_effect = [TimeoutError(), asyncio.CancelledError(), True]
    pool = native_play.TclBridgePool(size=1, bridge_factory=lambda: worker)
    monkeypatch.setattr(native_play, "get_bridge_pool", lambda: pool)
    try:
        assert not await native_play.warm_rules_worker()
        with pytest.raises(asyncio.CancelledError):
            await native_play.warm_rules_worker()
        assert worker.aclose.await_count == 2
        assert await native_play.warm_rules_worker()
        assert pool.created_count == 1
    finally:
        await pool.aclose()
