"""Asynchronous native play-rule boundary for Calabar.

Standard chess keeps the existing in-process validator. Chess960 always uses
Chesswiz through the real Tcl bridge; no mock or standard-rules fallback is
allowed to masquerade as a Chess960 result.

To prevent head-of-line blocking under concurrent Chess960 / tree requests,
each running event loop manages a bounded pool (`PLAY_TCL_POOL_SIZE`, default 2)
of persistent `TclBridge` instances behind an `asyncio.Queue`. Bridges are
warmed once at adapter startup, then spawned on demand up to the pool limit and reaped automatically on loop close or
process exit.
"""
from __future__ import annotations

import asyncio
import atexit
from contextlib import asynccontextmanager
import os
import signal
import time
from typing import Any, Callable
import weakref

from play_rules import (
    FILES,
    START_FEN,
    VALID_VARIANTS_SET,
    MoveResult,
    extract_variant_state,
    initial_variant_state,
    make_koth_move,
    make_move,
    make_variant_move,
    parse_fen,
    parse_square,
    start_fen_for_variant,
)
from tcl_bridge import TclBridge


class NativeRulesUnavailable(RuntimeError):
    pass


_POOL_ATTR = "_chesswiz_native_bridge_pool"
_BRIDGE_ATTR = "_chesswiz_native_bridge"
_all_bridges: weakref.WeakSet[TclBridge] = weakref.WeakSet()
_pgid_boxes: list[list[int | None]] = []

DEFAULT_TCL_POOL_SIZE = 2
MAX_TCL_POOL_SIZE = 16


def _pool_size_from_env() -> int:
    raw = os.environ.get("PLAY_TCL_POOL_SIZE", str(DEFAULT_TCL_POOL_SIZE)).strip()
    try:
        val = int(raw)
    except (TypeError, ValueError):
        return DEFAULT_TCL_POOL_SIZE
    return max(1, min(MAX_TCL_POOL_SIZE, val))


def _kill_pgid_box(pgid_box: list[int | None]) -> None:
    """Terminate the interpreter process group without referencing the event loop."""
    pid = pgid_box[0]
    if pid is None:
        return
    pgid_box[0] = None
    try:
        os.killpg(pid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError, OSError):
        try:
            os.kill(pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError, OSError):
            return
    # Give xvfb-run a brief window to execute its EXIT cleanup trap before SIGKILL.
    deadline = time.monotonic() + 0.4
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        except PermissionError:
            break
        time.sleep(0.02)
    try:
        os.killpg(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError, OSError):
        try:
            os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError, OSError):
            pass


def _kill_pgid_boxes(boxes: list[list[int | None]]) -> None:
    for box in list(boxes):
        _kill_pgid_box(box)


class TclBridgePool:
    """Bounded pool of persistent `TclBridge` workers backed by `asyncio.Queue`."""

    def __init__(
        self,
        size: int | None = None,
        *,
        bridge_factory: Callable[[], TclBridge] = TclBridge,
    ) -> None:
        self.size = max(1, min(MAX_TCL_POOL_SIZE, int(size if size is not None else _pool_size_from_env())))
        self._bridge_factory = bridge_factory
        self._queue: asyncio.Queue[TclBridge] = asyncio.Queue(maxsize=self.size)
        self._bridges: list[TclBridge] = []
        self._pgid_boxes: list[list[int | None]] = []
        self._closed = False

    @property
    def created_count(self) -> int:
        return len(self._bridges)

    def _spawn_bridge(self) -> TclBridge:
        bridge = self._bridge_factory()
        self._bridges.append(bridge)
        _all_bridges.add(bridge)
        pgid_box = getattr(bridge, "_pgid_box", None)
        if isinstance(pgid_box, list):
            self._pgid_boxes.append(pgid_box)
            _pgid_boxes.append(pgid_box)
        return bridge

    @asynccontextmanager
    async def acquire(self):
        if self._closed:
            raise NativeRulesUnavailable("Tcl bridge pool is closed")
        bridge: TclBridge | None = None
        try:
            bridge = self._queue.get_nowait()
        except asyncio.QueueEmpty:
            if len(self._bridges) < self.size:
                bridge = self._spawn_bridge()
            else:
                bridge = await self._queue.get()
        try:
            yield bridge
        finally:
            if bridge is not None:
                if self._closed:
                    try:
                        await bridge.aclose()
                    except Exception:
                        pass
                else:
                    try:
                        self._queue.put_nowait(bridge)
                    except asyncio.QueueFull:
                        pass

    async def aclose(self) -> None:
        self._closed = True
        bridges = list(self._bridges)
        self._bridges.clear()
        while not self._queue.empty():
            try:
                self._queue.get_nowait()
            except asyncio.QueueEmpty:
                break
        for bridge in bridges:
            try:
                await bridge.aclose()
            except Exception:
                box = getattr(bridge, "_pgid_box", None)
                if isinstance(box, list):
                    _kill_pgid_box(box)
        for box in list(self._pgid_boxes):
            _kill_pgid_box(box)
            try:
                _pgid_boxes.remove(box)
            except ValueError:
                pass
        self._pgid_boxes.clear()

    def close_sync(self) -> None:
        self._closed = True
        for box in list(self._pgid_boxes):
            _kill_pgid_box(box)
            try:
                _pgid_boxes.remove(box)
            except ValueError:
                pass
        self._pgid_boxes.clear()
        for bridge in self._bridges:
            bridge._proc = None
            bridge._stderr_task = None
        self._bridges.clear()


def get_bridge_pool() -> TclBridgePool:
    """Return the per-event-loop `TclBridgePool`, creating and binding cleanup hooks once."""
    loop = asyncio.get_running_loop()
    pool = getattr(loop, _POOL_ATTR, None)
    if pool is None or pool._closed:
        pool = TclBridgePool(size=_pool_size_from_env())
        setattr(loop, _POOL_ATTR, pool)
        pool_boxes = pool._pgid_boxes
        weakref.finalize(loop, _kill_pgid_boxes, pool_boxes)

        orig_close = loop.close

        def _closing_hook() -> None:
            pool.close_sync()
            if getattr(loop, _POOL_ATTR, None) is pool:
                delattr(loop, _POOL_ATTR)
            if hasattr(loop, _BRIDGE_ATTR):
                delattr(loop, _BRIDGE_ATTR)
            orig_close()

        try:
            loop.close = _closing_hook  # type: ignore[method-assign]
        except Exception:
            pass
    return pool


def _get_bridge() -> TclBridge:
    """Backward-compatible single-bridge accessor backed by the loop pool."""
    pool = get_bridge_pool()
    if not pool._bridges:
        bridge = pool._spawn_bridge()
        pool._queue.put_nowait(bridge)
    return pool._bridges[0]


async def close_all_bridges() -> None:
    """Gracefully terminate all live per-loop native bridges and pools."""
    try:
        loop = asyncio.get_running_loop()
        pool = getattr(loop, _POOL_ATTR, None)
        if pool is not None:
            await pool.aclose()
            if getattr(loop, _POOL_ATTR, None) is pool:
                delattr(loop, _POOL_ATTR)
        if hasattr(loop, _BRIDGE_ATTR):
            delattr(loop, _BRIDGE_ATTR)
    except RuntimeError:
        pass
    bridges = list(_all_bridges)
    for bridge in bridges:
        try:
            await bridge.aclose()
        except Exception:
            _kill_pgid_box(bridge._pgid_box)
    for box in list(_pgid_boxes):
        _kill_pgid_box(box)
    _pgid_boxes.clear()


def close_all_bridges_sync() -> None:
    """Synchronous process-exit fallback for any remaining native bridge processes."""
    for box in list(_pgid_boxes):
        _kill_pgid_box(box)
    _pgid_boxes.clear()


atexit.register(close_all_bridges_sync)


async def chess960_start(index: int | None = None) -> str:
    try:
        async with get_bridge_pool().acquire() as bridge:
            result = await bridge.chess960_start(index)
    except Exception as exc:
        raise NativeRulesUnavailable(f"native Chess960 start failed: {exc}") from exc
    if not result or not result.get("fen"):
        raise NativeRulesUnavailable("native Chess960 start is unavailable")
    return result["fen"]


async def tree_query(payload: dict[str, Any]) -> list[dict[str, Any]] | None:
    """Execute a tree query through the pooled persistent TclBridge workers."""
    try:
        async with get_bridge_pool().acquire() as bridge:
            return await bridge.tree_query(payload)
    except Exception:
        return None


def _syzygy_path_available() -> bool:
    """Return True iff SCIDB_SYZYGY_PATH is set and includes an existing directory."""
    raw = os.environ.get("SCIDB_SYZYGY_PATH", "").strip()
    if not raw:
        return False
    for part in raw.split(os.pathsep):
        candidate = part.strip()
        if candidate and os.path.isdir(candidate):
            return True
    return False


async def probe_tablebase(fen: str) -> dict[str, Any] | None:
    """Probe local Syzygy endgame tablebases via the pooled native TclBridge.

    Returns ``None`` immediately (zero bridge IPC) when ``SCIDB_SYZYGY_PATH`` is
    unset or does not reference an existing directory. Returns the parsed probe
    dict when ``available`` is truthy, otherwise ``None``.
    """
    if not fen or not isinstance(fen, str) or not _syzygy_path_available():
        return None
    try:
        async with get_bridge_pool().acquire() as bridge:
            tb_fn = getattr(bridge, "tb_probe", None)
            if callable(tb_fn):
                result = await tb_fn(fen)
            else:
                result = await bridge._call("POST", "tb_probe", {"fen": fen})
    except Exception:
        return None
    if not isinstance(result, dict) or not result.get("available"):
        return None
    return result


def _native_uci(fen: str, uci: str) -> str:
    """Translate a king-to-own-castling-rook Chess960 intent into native castling SAN."""
    if uci in ("O-O", "O-O-O"):
        return uci
    if len(uci) != 4:
        return uci
    try:
        parts = fen.strip().split()
        castling_field = parts[2] if len(parts) > 2 else "-"
        if castling_field == "-":
            return uci
        position = parse_fen(fen)
        king_from = parse_square(uci[:2])
        rook_to = parse_square(uci[2:4])
        king = position.board.get(king_from)
        rook = position.board.get(rook_to)
    except Exception:
        return uci
    if not king or not rook or king.lower() != "k" or rook.lower() != "r":
        return uci
    is_white = king.isupper()
    home_rank = 0 if is_white else 7
    if rook.isupper() != is_white or king_from[1] != home_rank or rook_to[1] != home_rank:
        return uci

    rook_file_char = FILES[rook_to[0]]
    shredder_token = rook_file_char.upper() if is_white else rook_file_char.lower()
    kingside = rook_to[0] > king_from[0]

    # Match explicit Shredder/X-FEN rook file letter first.
    if shredder_token in castling_field:
        return "O-O" if kingside else "O-O-O"

    # Otherwise match standard K/Q/k/q ONLY for the outermost rook on that side.
    std_token = ("K" if kingside else "Q") if is_white else ("k" if kingside else "q")
    if std_token not in castling_field:
        return uci
    own_rook = "R" if is_white else "r"
    same_side_files = [
        f for f in range(8)
        if position.board.get((f, home_rank)) == own_rook
        and ((f > king_from[0]) if kingside else (f < king_from[0]))
    ]
    if not same_side_files:
        return uci
    outermost = max(same_side_files) if kingside else min(same_side_files)
    if rook_to[0] != outermost:
        return uci
    return "O-O" if kingside else "O-O-O"


_NATIVE_EXTRA_VARIANTS = frozenset({"threeCheck", "crazyhouse", "antichess", "losers"})


def _tcl_bridge_configured() -> bool:
    interp = os.environ.get("TCL_INTERP", "").strip()
    script = os.environ.get("TCL_BRIDGE_PATH", "").strip()
    return bool(interp and script and os.path.isfile(interp) and os.path.isfile(script))


async def warm_rules_worker() -> bool:
    """Complete one interpreter handshake before the first native move.

    Hold a normal pool lease until the handshake completes. A cancelled or
    failed start must never leave a half-ready interpreter in the queue.
    """
    if not _tcl_bridge_configured():
        return False
    async with get_bridge_pool().acquire() as bridge:
        try:
            return await asyncio.wait_for(bridge._ensure_proc(), timeout=5)
        except asyncio.CancelledError:
            await bridge.aclose()
            raise
        except Exception:
            await bridge.aclose()
            return False


def _move_result_to_variant_dict(res: MoveResult) -> dict[str, Any]:
    if not res.legal:
        return {
            "ok": False,
            "fen": None,
            "san": None,
            "status": "illegal",
            "winner": None,
            "termination": None,
            "variantState": None,
        }
    status = res.variant_status
    if not status:
        if res.checkmate:
            status = "checkmate"
        elif res.stalemate:
            status = "stalemate"
        elif res.draw:
            status = "draw"
        else:
            status = "playing"
    return {
        "ok": True,
        "fen": res.fen,
        "san": res.san,
        "status": status,
        "winner": res.winner,
        "termination": res.termination or (res.draw if res.draw else None),
        "variantState": res.variant_state,
    }


async def variant_start(variant: str = "standard", idn: int | None = None) -> dict[str, Any]:
    """Return initial position and variantState for any supported Chesswiz variant."""
    if variant not in VALID_VARIANTS_SET:
        raise ValueError(f"unsupported variant: {variant}")
    if variant == "standard":
        return {"ok": True, "variant": "standard", "fen": START_FEN, "variantState": None}
    if variant == "kingOfTheHill":
        return {"ok": True, "variant": "kingOfTheHill", "fen": START_FEN, "variantState": None}
    if variant == "chess960":
        fen = await chess960_start(idn)
        return {"ok": True, "variant": "chess960", "fen": fen, "variantState": None}

    # Native tkchesswiz variants (threeCheck, crazyhouse, antichess, losers)
    if _tcl_bridge_configured():
        try:
            payload: dict[str, Any] = {"variant": variant}
            if idn is not None:
                payload["idn"] = idn
            async with get_bridge_pool().acquire() as bridge:
                result = await bridge._call("POST", "/api/position/variant-start", payload)
            if isinstance(result, dict) and result.get("fen"):
                return {
                    "ok": True,
                    "variant": variant,
                    "fen": result["fen"],
                    "variantState": result.get("variantState") or initial_variant_state(variant),
                }
        except Exception:
            pass

    # Pure-Python fallback when tkchesswiz bridge is unavailable (e.g. non-TCL unit tests).
    fen = start_fen_for_variant(variant)
    return {
        "ok": True,
        "variant": variant,
        "fen": fen,
        "variantState": initial_variant_state(variant),
    }


async def variant_validate_move(
    variant: str,
    fen: str,
    uci: str,
    moves_so_far: list[str] | None = None,
) -> dict[str, Any]:
    """Validate and apply a move for any variant, returning the Phase 4 `#147` §1 payload."""
    if variant not in VALID_VARIANTS_SET:
        raise ValueError(f"unsupported variant: {variant}")
    if variant == "standard":
        return _move_result_to_variant_dict(make_variant_move("standard", fen, uci))
    if variant == "kingOfTheHill":
        return _move_result_to_variant_dict(make_koth_move(fen, uci))
    if variant == "chess960":
        res = await validate_move(fen, uci, "chess960")
        return _move_result_to_variant_dict(res)

    if _tcl_bridge_configured():
        try:
            payload: dict[str, Any] = {
                "variant": variant,
                "fen": fen,
                "uci": uci,
                "history": list(moves_so_far or []),
            }
            async with get_bridge_pool().acquire() as bridge:
                result = await bridge._call("POST", "/api/position/variant-move", payload)
            if isinstance(result, dict) and ("ok" in result or "legal" in result):
                ok = bool(result.get("ok", result.get("legal")))
                if not ok:
                    return {
                        "ok": False,
                        "fen": None,
                        "san": None,
                        "status": "illegal",
                        "winner": None,
                        "termination": None,
                        "variantState": None,
                    }
                next_fen = result.get("fen") or None
                vstate = result.get("variantState")
                if vstate is None and next_fen:
                    vstate = extract_variant_state(variant, next_fen)
                return {
                    "ok": True,
                    "fen": next_fen,
                    "san": result.get("san") or None,
                    "status": result.get("status") or "playing",
                    "winner": result.get("winner") or None,
                    "termination": result.get("termination") or None,
                    "variantState": vstate,
                }
        except Exception:
            pass

    return _move_result_to_variant_dict(make_variant_move(variant, fen, uci))


async def validate_move(fen: str, uci: str, variant: str) -> MoveResult:
    if variant == "standard":
        return make_move(fen, uci)
    if variant == "kingOfTheHill":
        return make_koth_move(fen, uci)
    if variant == "chess960":
        try:
            async with get_bridge_pool().acquire() as bridge:
                result = await bridge.position_legal({"fen": fen, "uci": _native_uci(fen, uci), "variant": variant})
        except Exception as exc:
            raise NativeRulesUnavailable(f"native Chess960 validation failed: {exc}") from exc
        if result is None:
            raise NativeRulesUnavailable("native Chess960 validation is unavailable")
        return MoveResult(
            legal=bool(result.get("legal")),
            san=result.get("san") or None,
            fen=result.get("fen") or None,
            checkmate=bool(result.get("checkmate")),
            stalemate=bool(result.get("stalemate")),
            draw=(result.get("termination") or "rule") if result.get("draw") else None,
        )
    if variant in _NATIVE_EXTRA_VARIANTS:
        res = await variant_validate_move(variant, fen, uci)
        if not res.get("ok"):
            return MoveResult(legal=False)
        status = str(res.get("status") or "playing")
        term = res.get("termination")
        return MoveResult(
            legal=True,
            san=res.get("san") or None,
            fen=res.get("fen") or None,
            checkmate=(status == "checkmate"),
            stalemate=(status == "stalemate"),
            draw=(term or "draw") if status in ("stalemate", "draw") else None,
            winner=res.get("winner") or None,
            termination=term,
            variant_status=status,
            variant_state=res.get("variantState"),
        )
    raise ValueError(f"unsupported variant: {variant}")
