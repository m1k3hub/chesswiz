"""Phase 3 tests for Syzygy Endgame Tablebase probe and Unified Opening Explorer.

Zero live network calls are made: all HTTP requests to Lichess Tablebase and
Lichess Opening Explorer are stubbed in-process. Native Tcl bridge tests
exercise the real compiled ``src/tkchesswiz`` binary against
``opening-report/tcl_bridge_real.tcl`` (both unconfigured ``no_syzygy`` and
real local 3-piece Syzygy tables in ``tests/data/syzygy``).
"""

from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
import shutil
import subprocess
from typing import Any

from fastapi import FastAPI
from fastapi.testclient import TestClient
import pytest

try:
    import httpx2 as httpx
except ImportError:  # pragma: no cover
    import httpx  # type: ignore[no-redef]

import eco_lookup
import native_play
import play_rules
import tablebase
from tcl_bridge import TclBridge

REPO_ROOT = Path(__file__).resolve().parents[2]
TCL_BRIDGE_SCRIPT = REPO_ROOT / "opening-report" / "tcl_bridge_real.tcl"
TKCHESSWIZ_BIN = REPO_ROOT / "src" / "tkchesswiz"
LOCAL_SYZYGY_DIR = REPO_ROOT / "tests" / "data" / "syzygy"

FEN_START = play_rules.START_FEN
FEN_SICILIAN = "rnbqkbnr/pp1ppppp/8/2p5/4P3/8/PPPP1PPP/RNBQKBNR w KQkq c6 0 2"
FEN_8_PIECES = "4k3/pppp4/8/8/8/8/P7/4K1Q1 w - - 0 1"
FEN_7_PIECES = "4k3/ppp5/8/8/8/8/P7/4K1Q1 w - - 0 1"
FEN_4_PIECES_WIN = "4k3/6KP/8/8/8/8/7p/8 w - - 0 1"
FEN_3_PIECES_KQVK = "8/8/8/4k3/8/8/8/4KQ2 w - - 0 1"
FEN_3_PIECES_KPVK = "8/8/8/8/8/5k2/4P3/4K3 w - - 0 1"


@pytest.fixture()
def tb_app() -> FastAPI:
    app = FastAPI()
    app.include_router(tablebase.router)
    return app


@pytest.fixture()
def client(tb_app: FastAPI) -> TestClient:
    return TestClient(tb_app)


@pytest.fixture(autouse=True)
def clean_tablebase_state(monkeypatch: pytest.MonkeyPatch):
    tablebase.reset_tablebase_state()
    monkeypatch.setattr(tablebase, "TABLEBASE_RATE_LIMIT_PER_MIN", 60)
    yield
    tablebase.reset_tablebase_state()


_REAL_ASYNC_CLIENT = httpx.AsyncClient


def _install_mock_httpx(monkeypatch: pytest.MonkeyPatch, handler) -> list[httpx.Request]:
    """Patch ``tablebase.httpx.AsyncClient`` to route through ``MockTransport``."""
    recorded: list[httpx.Request] = []

    def _wrapped_handler(request: httpx.Request) -> httpx.Response:
        recorded.append(request)
        return handler(request)

    def _client_factory(*args, **kwargs):
        kwargs.pop("transport", None)
        return _REAL_ASYNC_CLIENT(*args, transport=httpx.MockTransport(_wrapped_handler), **kwargs)

    monkeypatch.setattr(tablebase.httpx, "AsyncClient", _client_factory)
    return recorded


# ---------------------------------------------------------------------------
# 1. Strict FEN validation & >7 piece fast-path
# ---------------------------------------------------------------------------

@pytest.mark.parametrize(
    "bad_fen",
    [
        "",
        "   ",
        "not-a-fen",
        "8/8/8/8/8/8/8/8 w - - 0 1",  # missing both kings
        "4k3/8/8/8/8/8/8/8 w - - 0 1",  # missing white king
        "4k3/8/8/8/8/8/8/3KK3 w - - 0 1",  # two white kings
        "4k3/8/8/8/8/8/8 w - - 0 1",  # only 7 ranks
        "4k3/9/8/8/8/8/8/4K3 w - - 0 1",  # invalid digit 9
        "4k3/44/8/8/8/8/8/4K3 w - - 0 1",  # consecutive digits
        "4k2P/8/8/8/8/8/8/4K3 w - - 0 1",  # pawn on rank 8
        "4k3/8/8/8/8/8/8/4K2p w - - 0 1",  # pawn on rank 1
        "4k3/8/8/8/8/8/8/4K3 x - - 0 1",  # invalid side to move
        "4k3/8/8/8/8/8/8/4K3 w KQXYZ - 0 1",  # invalid castling
        "4k3/8/8/8/8/8/8/4K3 w KK - 0 1",  # duplicate castling flag
        "4k3/8/8/8/8/8/8/4K3 w - e4 0 1",  # invalid ep rank
        "4k3/8/8/8/8/8/8/4K3 w - - -1 1",  # negative halfmove
        "4k3/8/8/8/8/8/8/4K3 w - - 0 0",  # zero fullmove
        "4k3/8/8/8/8/8/8/4K3 w -",  # fewer than 4 fields
        "4k3/8/8/8/8/8/8/4K3 w - - 0 1 extra",  # more than 6 fields
    ],
)
def test_tablebase_invalid_fen_returns_400(client: TestClient, bad_fen: str):
    resp = client.get("/api/tablebase", params={"fen": bad_fen})
    assert resp.status_code == 400
    detail = resp.json()["detail"]
    assert detail["error"] == "invalid_fen"


def test_tablebase_gt_7_pieces_fast_path_zero_calls(client: TestClient, monkeypatch: pytest.MonkeyPatch):
    bridge_calls = 0

    async def fail_if_called_bridge(fen: str):
        nonlocal bridge_calls
        bridge_calls += 1
        raise AssertionError("tcl_probe_fn must NOT be called for >7 pieces")

    tablebase.attach_tablebase_services(tcl_probe_fn=fail_if_called_bridge)
    recorded_http = _install_mock_httpx(
        monkeypatch,
        lambda req: (_ for _ in ()).throw(AssertionError("httpx must NOT be called for >7 pieces")),
    )

    for fen, expected_count in ((FEN_START, 32), (FEN_8_PIECES, 8)):
        resp = client.get("/api/tablebase", params={"fen": fen})
        assert resp.status_code == 200
        data = resp.json()
        assert data == {
            "available": False,
            "reason": "too_many_pieces",
            "pieceCount": expected_count,
            "fen": fen,
            "moves": [],
        }

    assert bridge_calls == 0
    assert recorded_http == []


# ---------------------------------------------------------------------------
# 2. Local Syzygy precedence + Mover's perspective normalization
# ---------------------------------------------------------------------------

def test_tablebase_local_syzygy_precedence_and_normalization(client: TestClient, monkeypatch: pytest.MonkeyPatch):
    bridge_calls: list[str] = []

    async def fake_tcl_probe(fen: str) -> dict[str, Any]:
        bridge_calls.append(fen)
        # Raw Fathom shape: unsigned dtz, opponent-POV move categories (no san/zeroing).
        return {
            "available": True,
            "category": "win",
            "dtz": 15,
            "checkmate": False,
            "stalemate": False,
            "moves": [
                {"uci": "f1f7", "category": "loss", "dtz": 14},  # winning move for White
                {"uci": "f1e2", "category": "draw", "dtz": 0},   # drawing blunder (stalemate/etc. stub)
                {"uci": "e1d1", "category": "loss", "dtz": 16},  # slower winning move
                {"uci": "f1e5", "category": "win", "dtz": 5},    # losing blunder (not legal capture here, stub test)
            ],
        }

    tablebase.attach_tablebase_services(tcl_probe_fn=fake_tcl_probe)
    recorded_http = _install_mock_httpx(
        monkeypatch,
        lambda req: (_ for _ in ()).throw(AssertionError("Lichess TB must NOT be queried when local Syzygy hits")),
    )

    resp = client.get("/api/tablebase", params={"fen": FEN_3_PIECES_KQVK})
    assert resp.status_code == 200
    body = resp.json()
    assert body["available"] is True
    assert body["source"] == "syzygy_local"
    assert body["fen"] == FEN_3_PIECES_KQVK
    assert body["pieceCount"] == 3
    assert body["category"] == "win"
    assert body["dtz"] == 15
    assert body["dtm"] is None
    assert body["checkmate"] is False
    assert body["stalemate"] is False
    assert body["insufficientMaterial"] is False

    # Moves normalized to MOVER's perspective & sorted best-first (shortest win first).
    moves = body["moves"]
    assert [m["uci"] for m in moves] == ["f1f7", "e1d1", "f1e2", "f1e5"]
    assert moves[0]["san"] == "Qf7"
    assert moves[0]["category"] == "win"
    assert moves[0]["dtz"] == 14
    assert moves[0]["dtm"] is None
    assert moves[0]["zeroing"] is False

    assert moves[1]["san"] == "Kd1"
    assert moves[1]["category"] == "win"
    assert moves[1]["dtz"] == 16

    assert moves[2]["category"] == "draw"
    assert moves[2]["dtz"] == 0

    assert moves[3]["category"] == "loss"
    assert moves[3]["dtz"] == -5
    assert moves[3]["zeroing"] is True  # destination e5 holds black king (capture square)

    assert len(bridge_calls) == 1
    assert recorded_http == []


# ---------------------------------------------------------------------------
# 3. Lichess TB fallback, normalization, LRU cache hit, timeout/503/oversize, rate limit
# ---------------------------------------------------------------------------

def test_tablebase_lichess_fallback_normalization_and_lru_cache(client: TestClient, monkeypatch: pytest.MonkeyPatch):
    local_calls = 0

    async def unavailable_local(fen: str):
        nonlocal local_calls
        local_calls += 1
        return None

    tablebase.attach_tablebase_services(tcl_probe_fn=unavailable_local)

    lichess_payload = {
        "checkmate": False,
        "stalemate": False,
        "insufficient_material": False,
        "dtz": 1,
        "dtm": 17,
        "category": "win",
        "moves": [
            {"uci": "g7f6", "san": "Kf6", "dtz": 5, "dtm": 21, "category": "win", "zeroing": False},
            {"uci": "g7g8", "san": "Kg8", "dtz": 0, "dtm": 0, "category": "draw", "zeroing": False},
            {"uci": "h7h8r", "san": "h8=R+", "dtz": -2, "dtm": -26, "category": "loss", "zeroing": True},
            {"uci": "h7h8q", "san": "h8=Q+", "dtz": -2, "dtm": -16, "category": "loss", "zeroing": True},
        ],
    }

    recorded_http = _install_mock_httpx(
        monkeypatch,
        lambda req: httpx.Response(200, json=lichess_payload),
    )

    resp1 = client.get("/api/tablebase", params={"fen": FEN_4_PIECES_WIN})
    assert resp1.status_code == 200
    body1 = resp1.json()
    assert body1["available"] is True
    assert body1["source"] == "lichess_tb"
    assert body1["pieceCount"] == 4
    assert body1["category"] == "win"
    assert body1["dtz"] == 1
    assert body1["dtm"] == 17
    assert body1["checkmate"] is False
    assert body1["stalemate"] is False
    assert body1["insufficientMaterial"] is False

    # Mover's perspective: h8=Q+ (mate in 16) before h8=R+ (mate in 26), then draw, then loss.
    assert [m["uci"] for m in body1["moves"]] == ["h7h8q", "h7h8r", "g7g8", "g7f6"]
    assert body1["moves"][0] == {
        "uci": "h7h8q",
        "san": "h8=Q+",
        "category": "win",
        "dtz": 2,
        "dtm": 16,
        "zeroing": True,
    }
    assert body1["moves"][1]["category"] == "win"
    assert body1["moves"][1]["dtm"] == 26
    assert body1["moves"][2]["category"] == "draw"
    assert body1["moves"][2]["dtz"] == 0
    assert body1["moves"][3]["category"] == "loss"
    assert body1["moves"][3]["dtz"] == -5
    assert body1["moves"][3]["dtm"] == -21

    assert local_calls == 1
    assert len(recorded_http) == 1
    assert "tablebase.lichess.ovh/standard" in str(recorded_http[0].url)

    # Second request with same 4-field position (different halfmove/fullmove clocks) -> LRU cache hit!
    same_pos_diff_clocks = "4k3/6KP/8/8/8/8/7p/8 w - - 12 45"
    resp2 = client.get("/api/tablebase", params={"fen": same_pos_diff_clocks})
    assert resp2.status_code == 200
    body2 = resp2.json()
    assert body2["available"] is True
    assert body2["fen"] == same_pos_diff_clocks
    assert body2["moves"] == body1["moves"]
    assert local_calls == 1
    assert len(recorded_http) == 1  # zero extra network calls

    # 4-field FEN also normalizes & hits the same LRU cache entry!
    resp3 = client.get("/api/tablebase", params={"fen": "4k3/6KP/8/8/8/8/7p/8 w - -"})
    assert resp3.status_code == 200
    assert resp3.json()["fen"] == FEN_4_PIECES_WIN
    assert len(recorded_http) == 1


def test_tablebase_cursed_win_and_blessed_loss_inversion(client: TestClient, monkeypatch: pytest.MonkeyPatch):
    payload = {
        "category": "cursed-win",
        "dtz": 105,
        "dtm": None,
        "checkmate": False,
        "stalemate": False,
        "insufficient_material": False,
        "moves": [
            {"uci": "e1f1", "san": "Kf1", "category": "blessed-loss", "dtz": -104, "dtm": None, "zeroing": False},
            {"uci": "e1d1", "san": "Kd1", "category": "cursed-win", "dtz": 108, "dtm": None, "zeroing": False},
        ],
    }
    _install_mock_httpx(monkeypatch, lambda req: httpx.Response(200, json=payload))

    resp = client.get("/api/tablebase", params={"fen": FEN_3_PIECES_KPVK})
    assert resp.status_code == 200
    body = resp.json()
    assert body["category"] == "cursed-win"
    assert body["moves"][0]["uci"] == "e1f1"
    assert body["moves"][0]["category"] == "cursed-win"
    assert body["moves"][0]["dtz"] == 104
    assert body["moves"][1]["uci"] == "e1d1"
    assert body["moves"][1]["category"] == "blessed-loss"
    assert body["moves"][1]["dtz"] == -108


def test_tablebase_upstream_timeout_and_503_graceful_fallback(client: TestClient, monkeypatch: pytest.MonkeyPatch):
    # 1. Timeout returns 200 available=False (never 500) and is NOT cached.
    def raise_timeout(req: httpx.Request) -> httpx.Response:
        raise httpx.ReadTimeout("upstream timed out", request=req)

    recorded1 = _install_mock_httpx(monkeypatch, raise_timeout)
    resp = client.get("/api/tablebase", params={"fen": FEN_3_PIECES_KPVK})
    assert resp.status_code == 200
    assert resp.json() == {
        "available": False,
        "reason": "upstream_unavailable",
        "pieceCount": 3,
        "fen": FEN_3_PIECES_KPVK,
        "moves": [],
    }
    assert len(recorded1) == 1

    # 2. HTTP 503 returns 200 available=False (never 500).
    recorded2 = _install_mock_httpx(monkeypatch, lambda req: httpx.Response(503, text="Service Unavailable"))
    resp503 = client.get("/api/tablebase", params={"fen": FEN_3_PIECES_KPVK})
    assert resp503.status_code == 200
    assert resp503.json()["available"] is False
    assert resp503.json()["reason"] == "upstream_unavailable"
    assert len(recorded2) == 1

    # 3. Oversized (> 256 KiB) upstream payload is rejected safely without 500.
    huge_body = b"{" + (b" " * (tablebase.TABLEBASE_MAX_RESPONSE_BYTES + 128)) + b"}"
    _install_mock_httpx(monkeypatch, lambda req: httpx.Response(200, content=huge_body))
    resp_huge = client.get("/api/tablebase", params={"fen": FEN_3_PIECES_KPVK})
    assert resp_huge.status_code == 200
    assert resp_huge.json()["available"] is False
    assert resp_huge.json()["reason"] == "upstream_unavailable"


def test_tablebase_per_ip_rate_limit(client: TestClient, monkeypatch: pytest.MonkeyPatch):
    monkeypatch.setattr(tablebase, "TABLEBASE_RATE_LIMIT_PER_MIN", 3)
    _install_mock_httpx(
        monkeypatch,
        lambda req: httpx.Response(200, json={"category": "draw", "dtz": 0, "moves": []}),
    )

    for _ in range(3):
        r = client.get("/api/tablebase", params={"fen": FEN_3_PIECES_KPVK})
        assert r.status_code == 200

    blocked = client.get("/api/tablebase", params={"fen": FEN_3_PIECES_KPVK})
    assert blocked.status_code == 429
    assert blocked.json()["detail"]["error"] == "rate_limit_exceeded"


def test_tablebase_lru_cache_eviction_bounded(client: TestClient, monkeypatch: pytest.MonkeyPatch):
    monkeypatch.setattr(tablebase, "TABLEBASE_CACHE_MAX_ENTRIES", 2)
    recorded = _install_mock_httpx(
        monkeypatch,
        lambda req: httpx.Response(200, json={"category": "draw", "dtz": 0, "moves": []}),
    )

    fen_a = "8/8/8/4k3/8/8/8/4K3 w - - 0 1"
    fen_b = "8/8/8/4k3/8/8/4P3/4K3 w - - 0 1"
    fen_c = "8/8/8/4k3/8/8/3P4/4K3 w - - 0 1"

    assert client.get("/api/tablebase", params={"fen": fen_a}).status_code == 200
    assert client.get("/api/tablebase", params={"fen": fen_b}).status_code == 200
    assert len(recorded) == 2

    # Touch fen_a so fen_b becomes least-recently-used.
    assert client.get("/api/tablebase", params={"fen": fen_a}).status_code == 200
    assert len(recorded) == 2

    # Inserting fen_c evicts fen_b, keeping fen_a hot.
    assert client.get("/api/tablebase", params={"fen": fen_c}).status_code == 200
    assert len(recorded) == 3

    # fen_a is still cached; fen_b must re-fetch.
    assert client.get("/api/tablebase", params={"fen": fen_a}).status_code == 200
    assert len(recorded) == 3
    assert client.get("/api/tablebase", params={"fen": fen_b}).status_code == 200
    assert len(recorded) == 4


# ---------------------------------------------------------------------------
# 4. Unified Opening Explorer (/api/analysis/explorer)
# ---------------------------------------------------------------------------

def test_analysis_explorer_real_eco_sicilian_and_normalization(client: TestClient):
    fetch_calls: list[tuple[str, str]] = []

    async def fake_explorer_fetch(source: str, *, query_string: str = "") -> dict[str, Any]:
        fetch_calls.append((source, query_string))
        return {
            "white": 1200,
            "draws": 900,
            "black": 800,
            "moves": [
                {"uci": "g1f3", "san": "Nf3", "white": 700, "draws": 500, "black": 400, "averageRating": 2510},
                {"uci": "b1c3", "san": "Nc3", "white": 300, "draws": 200, "black": 200, "averageRating": 2440},
            ],
            "topGames": [
                {
                    "id": "gm001",
                    "white": {"name": "Kasparov, G.", "rating": 2812},
                    "black": {"name": "Karpov, A.", "rating": 2740},
                    "winner": "white",
                    "year": 1990,
                },
                {
                    "id": "gm002",
                    "white": {"name": "Carlsen, M.", "rating": 2855},
                    "black": {"name": "Caruana, F.", "rating": 2832},
                    "winner": None,
                    "year": 2018,
                },
            ],
        }

    tablebase.attach_tablebase_services(
        eco_lookup_fn=eco_lookup.lookup_eco,
        explorer_fetch_fn=fake_explorer_fetch,
    )

    # SAN movetext with move numbers: 1. e4 c5 -> B20 Sicilian Defence
    resp = client.get("/api/analysis/explorer", params={"moves": "1. e4 c5", "source": "masters"})
    assert resp.status_code == 200
    body = resp.json()
    assert body["source"] == "masters"
    assert body["fen"].startswith("rnbqkbnr/pp1ppppp/8/2p5/4P3/8/PPPP1PPP/RNBQKBNR w KQkq")
    assert body["eco"] == "B20"
    assert body["opening"] == "Sicilian Defence"
    assert body["pieceCount"] == 32
    assert body["tablebaseEligible"] is False
    assert body["white"] == 1200
    assert body["draws"] == 900
    assert body["black"] == 800
    assert body["moves"][0] == {
        "uci": "g1f3",
        "san": "Nf3",
        "white": 700,
        "draws": 500,
        "black": 400,
        "averageRating": 2510,
    }
    assert body["topGames"][0] == {
        "id": "gm001",
        "white": "Kasparov, G.",
        "black": "Karpov, A.",
        "winner": "white",
        "year": 1990,
    }
    assert body["topGames"][1] == {
        "id": "gm002",
        "white": "Carlsen, M.",
        "black": "Caruana, F.",
        "year": 2018,
    }
    assert len(fetch_calls) == 1
    assert fetch_calls[0][0] == "masters"

    # Workspace style: current FEN after 1. e4 c5 PLUS SAN move history -> same B20 Sicilian Defence!
    resp_both = client.get(
        "/api/analysis/explorer",
        params={"fen": FEN_SICILIAN, "moves": "e4,c5", "source": "lichess"},
    )
    assert resp_both.status_code == 200
    body_both = resp_both.json()
    assert body_both["source"] == "lichess"
    assert body_both["eco"] == "B20"
    assert body_both["opening"] == "Sicilian Defence"
    assert body_both["fen"] == FEN_SICILIAN
    assert fetch_calls[1][0] == "lichess"
    assert "speeds=" in fetch_calls[1][1]

    # FEN-only Sicilian lookup (no moves param) still resolves eco.bin by position!
    resp_fen_only = client.get("/api/analysis/explorer", params={"fen": FEN_SICILIAN})
    assert resp_fen_only.status_code == 200
    assert resp_fen_only.json()["eco"] == "B20"
    assert resp_fen_only.json()["opening"] == "Sicilian Defence"


def test_analysis_explorer_tablebase_eligible_toggle_and_errors(client: TestClient):
    async def failing_explorer(source: str, *, query_string: str = ""):
        raise RuntimeError("upstream explorer down")

    tablebase.attach_tablebase_services(
        eco_lookup_fn=eco_lookup.lookup_eco,
        explorer_fetch_fn=failing_explorer,
    )

    # 8 pieces -> tablebaseEligible=False, graceful empty stats on upstream failure
    r8 = client.get("/api/analysis/explorer", params={"fen": FEN_8_PIECES})
    assert r8.status_code == 200
    d8 = r8.json()
    assert d8["pieceCount"] == 8
    assert d8["tablebaseEligible"] is False
    assert d8["white"] == 0 and d8["draws"] == 0 and d8["black"] == 0
    assert d8["moves"] == [] and d8["topGames"] == []

    # 7 pieces -> tablebaseEligible=True
    r7 = client.get("/api/analysis/explorer", params={"fen": FEN_7_PIECES})
    assert r7.status_code == 200
    d7 = r7.json()
    assert d7["pieceCount"] == 7
    assert d7["tablebaseEligible"] is True

    # Invalid source -> 400
    r_bad_src = client.get("/api/analysis/explorer", params={"source": "invalid_db"})
    assert r_bad_src.status_code == 400
    assert r_bad_src.json()["detail"]["error"] == "invalid_source"

    # Invalid FEN -> 400
    r_bad_fen = client.get("/api/analysis/explorer", params={"fen": "bogus"})
    assert r_bad_fen.status_code == 400
    assert r_bad_fen.json()["detail"]["error"] == "invalid_fen"


def test_analysis_explorer_async_dict_eco_lookup_compat(client: TestClient):
    """Supports async dict-returning eco_lookup_fn (matching runtime_adapter._lookup_eco)."""
    async def fake_async_eco(play: str) -> dict[str, str] | None:
        if "e2e4" in play and "c7c5" in play:
            return {"eco": "B20", "name": "Sicilian Defence"}
        return None

    tablebase.attach_tablebase_services(eco_lookup_fn=fake_async_eco, explorer_fetch_fn=None)
    resp = client.get("/api/analysis/explorer", params={"moves": "e4 c5"})
    assert resp.status_code == 200
    body = resp.json()
    assert body["eco"] == "B20"
    assert body["opening"] == "Sicilian Defence"
    assert body["moves"] == []


# ---------------------------------------------------------------------------
# 5. native_play.probe_tablebase zero-IPC guard when SCIDB_SYZYGY_PATH unset
# ---------------------------------------------------------------------------

@pytest.mark.asyncio
async def test_native_probe_tablebase_skips_bridge_when_unconfigured(monkeypatch: pytest.MonkeyPatch):
    monkeypatch.delenv("SCIDB_SYZYGY_PATH", raising=False)
    monkeypatch.setattr(
        native_play,
        "get_bridge_pool",
        lambda: (_ for _ in ()).throw(AssertionError("bridge pool must NOT be touched when unconfigured")),
    )
    assert await native_play.probe_tablebase(FEN_3_PIECES_KQVK) is None

    # Also skip when path does not exist.
    monkeypatch.setenv("SCIDB_SYZYGY_PATH", "/nonexistent/chesswiz/syzygy/tables")
    assert await native_play.probe_tablebase(FEN_3_PIECES_KQVK) is None


# ---------------------------------------------------------------------------
# 6. Tcl syntax check (`info complete`) & live `tkchesswiz` `tb_probe` tests
# ---------------------------------------------------------------------------

def test_tcl_bridge_real_info_complete_syntax():
    tclsh = shutil.which("tclsh")
    assert tclsh is not None, "tclsh must be installed to validate Tcl syntax"
    script_code = (
        f'set fh [open "{TCL_BRIDGE_SCRIPT}" r]; '
        "set content [read $fh]; close $fh; "
        "if {![info complete $content]} { puts stderr {INCOMPLETE}; exit 1 }; "
        "puts OK"
    )
    proc = subprocess.run([tclsh], input=script_code, text=True, capture_output=True, timeout=10)
    assert proc.returncode == 0, f"Tcl syntax check failed: {proc.stderr}"
    assert proc.stdout.strip() == "OK"


@pytest.mark.asyncio
async def test_live_tkchesswiz_tb_probe_no_syzygy(monkeypatch: pytest.MonkeyPatch):
    if not TKCHESSWIZ_BIN.exists():
        pytest.skip("src/tkchesswiz binary not built")

    monkeypatch.setenv("TCL_INTERP", str(TKCHESSWIZ_BIN))
    monkeypatch.setenv("TCL_BRIDGE_PATH", str(TCL_BRIDGE_SCRIPT))
    monkeypatch.delenv("SCIDB_SYZYGY_PATH", raising=False)

    bridge = TclBridge()
    try:
        res = await bridge._call("POST", "tb_probe", {"fen": FEN_3_PIECES_KQVK})
        assert isinstance(res, dict)
        assert res["available"] is False
        assert res["reason"] == "no_syzygy"
        assert res["moves"] == []
    finally:
        await bridge.aclose()


@pytest.mark.asyncio
async def test_live_tkchesswiz_tb_probe_with_real_local_syzygy(monkeypatch: pytest.MonkeyPatch):
    if not TKCHESSWIZ_BIN.exists() or not LOCAL_SYZYGY_DIR.is_dir():
        pytest.skip("src/tkchesswiz or tests/data/syzygy unavailable")

    monkeypatch.setenv("TCL_INTERP", str(TKCHESSWIZ_BIN))
    monkeypatch.setenv("TCL_BRIDGE_PATH", str(TCL_BRIDGE_SCRIPT))
    monkeypatch.setenv("SCIDB_SYZYGY_PATH", str(LOCAL_SYZYGY_DIR))

    await native_play.close_all_bridges()
    try:
        # 3-piece KQvK covered by tests/data/syzygy/KQvK.rtbw/.rtbz
        raw = await native_play.probe_tablebase(FEN_3_PIECES_KQVK)
        assert raw is not None
        assert raw["available"] is True
        assert raw["category"] == "win"
        assert raw["dtz"] == 15
        assert raw["checkmate"] is False
        assert raw["stalemate"] is False
        assert len(raw["moves"]) > 0

        # End-to-end through FastAPI /api/tablebase with zero HTTP calls!
        tablebase.attach_tablebase_services(tcl_probe_fn=native_play.probe_tablebase)
        recorded_http = _install_mock_httpx(
            monkeypatch,
            lambda req: (_ for _ in ()).throw(AssertionError("Lichess TB must not be called for local 3-piece hit")),
        )
        app = FastAPI()
        app.include_router(tablebase.router)
        async with _REAL_ASYNC_CLIENT(
            transport=httpx.ASGITransport(app=app),
            base_url="http://testserver",
        ) as ac:
            resp = await ac.get("/api/tablebase", params={"fen": FEN_3_PIECES_KQVK})
        assert resp.status_code == 200
        body = resp.json()
        assert body["available"] is True
        assert body["source"] == "syzygy_local"
        assert body["category"] == "win"
        assert body["dtz"] == 15
        assert body["moves"][0]["category"] == "win"
        assert any(m["san"] == "Qf7" and m["category"] == "win" for m in body["moves"])
        assert recorded_http == []

        # 4-piece position not covered by 3-piece local tables -> probe_tablebase returns None cleanly
        uncovered = await native_play.probe_tablebase(FEN_4_PIECES_WIN)
        assert uncovered is None
    finally:
        await native_play.close_all_bridges()
