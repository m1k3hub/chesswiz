"""Asynchronous native play-rule boundary for Calabar.

Standard chess keeps the existing in-process validator. Chess960 always uses
Chesswiz through the real Tcl bridge; no mock or standard-rules fallback is
allowed to masquerade as a Chess960 result.
"""
from __future__ import annotations

from play_rules import FILES, MoveResult, make_move, parse_fen, parse_square
from tcl_bridge import TclBridge
import asyncio
import atexit
import os
import signal
import time
import weakref


class NativeRulesUnavailable(RuntimeError):
    pass


_BRIDGE_ATTR = "_chesswiz_native_bridge"
_all_bridges: weakref.WeakSet[TclBridge] = weakref.WeakSet()
_pgid_boxes: list[list[int | None]] = []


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


def _get_bridge() -> TclBridge:
    loop = asyncio.get_running_loop()
    bridge = getattr(loop, _BRIDGE_ATTR, None)
    if bridge is None:
        bridge = TclBridge()
        # Attach bridge directly to the loop (no global strong reference to
        # bridge or loop), hook loop.close() so the subprocess group is reaped
        # BEFORE asyncio tears down its child watcher (which otherwise holds a
        # strong reference to loop while waitpid() blocks), and bind a plain
        # int-holder finalizer as backup.
        setattr(loop, _BRIDGE_ATTR, bridge)
        _all_bridges.add(bridge)
        pgid_box = bridge._pgid_box
        _pgid_boxes.append(pgid_box)
        weakref.finalize(loop, _kill_pgid_box, pgid_box)

        orig_close = loop.close

        def _closing_hook() -> None:
            _kill_pgid_box(pgid_box)
            try:
                _pgid_boxes.remove(pgid_box)
            except ValueError:
                pass
            if getattr(loop, _BRIDGE_ATTR, None) is bridge:
                delattr(loop, _BRIDGE_ATTR)
            bridge._proc = None
            bridge._stderr_task = None
            orig_close()

        try:
            loop.close = _closing_hook  # type: ignore[method-assign]
        except Exception:
            pass
    return bridge


async def close_all_bridges() -> None:
    """Gracefully terminate all live per-loop native bridges."""
    bridges = list(_all_bridges)
    for bridge in bridges:
        try:
            await bridge.aclose()
        except Exception:
            _kill_pgid_box(bridge._pgid_box)
    try:
        loop = asyncio.get_running_loop()
        if hasattr(loop, _BRIDGE_ATTR):
            delattr(loop, _BRIDGE_ATTR)
    except RuntimeError:
        pass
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
        result = await _get_bridge().chess960_start(index)
    except Exception as exc:
        raise NativeRulesUnavailable(f"native Chess960 start failed: {exc}") from exc
    if not result or not result.get("fen"):
        raise NativeRulesUnavailable("native Chess960 start is unavailable")
    return result["fen"]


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


async def validate_move(fen: str, uci: str, variant: str) -> MoveResult:
    if variant == "standard":
        return make_move(fen, uci)
    if variant != "chess960":
        raise ValueError(f"unsupported variant: {variant}")
    try:
        result = await _get_bridge().position_legal({"fen": fen, "uci": _native_uci(fen, uci), "variant": variant})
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
