"""play_ai — Stockfish 19 Play-vs-AI router and async UCI move scheduler.

Mounted directly by ``runtime_adapter.py`` via ``app.include_router(play_ai.router)``
(prefix ``/api/play``) and wired into ``PlayService`` during lifespan startup via
``attach_to_play_service(play_service, engine_pool)``.

Design guarantees:
- Stockfish 19 owns 100% of AI move selection (calibrated levels 1–8 via
  ``Skill Level``, ``UCI_LimitStrength`` + ``UCI_Elo``, ``depth``, and
  ``movetime``; ``UCI_Chess960`` enabled for Chess960 matches).
- Every Stockfish subprocess runs with ``Threads 1``, ``Hash 32``, POSIX
  sandbox limits (``EngineSandboxConfig`` with 512 MiB FSIZE for Stockfish 19
  NNUE replicas), bounded concurrency via ``EnginePool``, strict timeouts, and
  guaranteed process-tree cleanup in ``finally`` (zero zombie processes).
- Never fakes moves in production: if no Stockfish binary is available,
  ``POST /api/play/ai`` fails closed with HTTP 503.
- Per-match concurrency guard ensures at most one Stockfish calculation is in
  flight per match, and in-flight calculations are immediately cancelled if
  the match finishes, aborts, resigns, or rolls back via takeback.
"""

from __future__ import annotations

import asyncio
import logging
import os
import shutil
import threading
import time
from dataclasses import dataclass
from typing import Any, Awaitable, Callable

from fastapi import APIRouter, Header, HTTPException, Request, Response
from pydantic import BaseModel, Field

import native_play
from engines.engine_pool import EnginePool, EnginePoolBusyError, get_engine_pool
from engines.sandbox import (
    DEFAULT_FSIZE_MB,
    EngineSandboxConfig,
    build_preexec_fn,
    detect_sandbox_backend,
    kill_process_tree,
    wrap_engine_argv,
)

__all__ = [
    "AI_RATINGS",
    "AiLevelConfig",
    "EngineUnavailableError",
    "LEVEL_CONFIGS",
    "attach_to_play_service",
    "cancel_ai_task",
    "cancel_all_ai_tasks",
    "compute_stockfish_move",
    "get_level_config",
    "resolve_stockfish_path",
    "router",
    "schedule_ai_move",
    "shutdown_ai_tasks",
]

logger = logging.getLogger("chesswiz.play_ai")

router = APIRouter(prefix="/api/play", tags=["play-ai"])

AI_RATINGS: tuple[int, ...] = (800, 1100, 1400, 1700, 2000, 2300, 2600, 3000)

_VALID_VARIANTS = frozenset({"standard", "chess960"})
_VALID_COLORS = frozenset({"random", "white", "black", "w", "b"})
_COLOR_NORMALIZE = {
    "random": "random",
    "white": "white",
    "black": "black",
    "w": "white",
    "b": "black",
}
_MAX_BASE_SECONDS = 86400
_MAX_INCREMENT_SECONDS = 300


class EngineUnavailableError(RuntimeError):
    """Raised when no executable Stockfish binary is configured or found."""


@dataclass(frozen=True)
class AiLevelConfig:
    """Calibrated Stockfish 19 UCI parameters for a single AI level (1–8)."""

    level: int
    rating: int
    skill_level: int
    limit_strength: bool
    uci_elo: int | None
    depth: int
    movetime_ms: int
    threads: int = 1
    hash_mb: int = 32


# Calibrated against Stockfish 19 UCI limits (Skill Level 0..20, UCI_Elo 1320..3190).
# Levels 1-2 stay below Stockfish's 1320 UCI_Elo floor using low Skill Level + shallow depth.
# Levels 3-7 combine calibrated UCI_Elo + Skill Level + bounded depth/movetime.
# Level 8 runs full Stockfish 19 strength (Skill Level 20, UCI_LimitStrength false).
LEVEL_CONFIGS: dict[int, AiLevelConfig] = {
    1: AiLevelConfig(level=1, rating=800, skill_level=0, limit_strength=False, uci_elo=None, depth=1, movetime_ms=50),
    2: AiLevelConfig(level=2, rating=1100, skill_level=2, limit_strength=False, uci_elo=None, depth=2, movetime_ms=80),
    3: AiLevelConfig(level=3, rating=1400, skill_level=5, limit_strength=True, uci_elo=1350, depth=4, movetime_ms=120),
    4: AiLevelConfig(level=4, rating=1700, skill_level=8, limit_strength=True, uci_elo=1650, depth=6, movetime_ms=180),
    5: AiLevelConfig(level=5, rating=2000, skill_level=11, limit_strength=True, uci_elo=1950, depth=8, movetime_ms=250),
    6: AiLevelConfig(level=6, rating=2300, skill_level=14, limit_strength=True, uci_elo=2300, depth=10, movetime_ms=400),
    7: AiLevelConfig(level=7, rating=2600, skill_level=17, limit_strength=True, uci_elo=2600, depth=13, movetime_ms=600),
    8: AiLevelConfig(level=8, rating=3000, skill_level=20, limit_strength=False, uci_elo=None, depth=16, movetime_ms=800),
}


def get_level_config(level: int) -> AiLevelConfig:
    """Return the calibrated ``AiLevelConfig`` for *level* (1..8)."""
    if isinstance(level, bool) or not isinstance(level, int) or level not in LEVEL_CONFIGS:
        raise ValueError("level must be an integer between 1 and 8")
    return LEVEL_CONFIGS[level]


# ---------------------------------------------------------------------------
# Engine path discovery & UCI subprocess driver
# ---------------------------------------------------------------------------

def _is_executable(path: str) -> bool:
    if not path:
        return False
    if os.path.isfile(path) and os.access(path, os.X_OK):
        return True
    resolved = shutil.which(path)
    return bool(resolved and os.path.isfile(resolved) and os.access(resolved, os.X_OK))


def resolve_stockfish_path() -> str:
    """Resolve an executable Stockfish binary path, or return empty string."""
    env_path = os.environ.get("STOCKFISH_PATH", "").strip()
    if env_path:
        return env_path if _is_executable(env_path) else ""

    # Check runtime_adapter.STOCKFISH_PATH if already imported
    try:
        import sys
        ra = sys.modules.get("runtime_adapter")
        if ra is not None:
            ra_path = getattr(ra, "STOCKFISH_PATH", "") or ""
            if ra_path and _is_executable(ra_path):
                return ra_path
    except Exception:
        pass

    here = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(here)

    bundled_dir = os.path.join(here, "engines", "stockfish")
    if os.path.isdir(bundled_dir):
        for name in sorted(os.listdir(bundled_dir)):
            cand = os.path.join(bundled_dir, name)
            if _is_executable(cand):
                return cand

    for candidate in (
        os.path.join(repo_root, "engines", "stockfish", "stockfish-chesswiz"),
        "/opt/chesswiz/bin/stockfish",
        "/usr/bin/stockfish",
        "/usr/local/bin/stockfish",
    ):
        if _is_executable(candidate):
            return candidate
    return ""


async def _send_line(proc: asyncio.subprocess.Process, line: str) -> None:
    if proc.stdin is None:
        raise RuntimeError("engine stdin unavailable")
    proc.stdin.write((line + "\n").encode("ascii"))
    await proc.stdin.drain()


async def _wait_for_prefix(
    proc: asyncio.subprocess.Process,
    prefix: str,
    timeout: float,
) -> str:
    """Read stdout lines until one starts with *prefix*, or raise TimeoutError/EOFError."""
    assert proc.stdout is not None
    deadline = time.monotonic() + timeout
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise asyncio.TimeoutError(f"timed out waiting for UCI {prefix!r}")
        raw = await asyncio.wait_for(proc.stdout.readline(), timeout=remaining)
        if not raw:
            raise EOFError(f"engine exited before sending {prefix!r}")
        text = raw.decode("utf-8", errors="replace").strip()
        if text.startswith(prefix):
            return text


async def _drain_stream(stream: asyncio.StreamReader | None) -> None:
    if stream is None:
        return
    try:
        while await stream.readline():
            pass
    except asyncio.CancelledError:
        return
    except Exception:
        pass


async def _terminate_engine(proc: asyncio.subprocess.Process | None, stderr_task: asyncio.Task | None) -> None:
    """Cleanly stop and reap a UCI engine subprocess (guaranteeing zero zombies)."""
    if proc is not None and proc.returncode is None:
        try:
            if proc.stdin is not None and not proc.stdin.is_closing():
                proc.stdin.write(b"stop\nquit\n")
                await asyncio.wait_for(proc.stdin.drain(), timeout=0.3)
        except Exception:
            pass
        try:
            await asyncio.wait_for(proc.wait(), timeout=0.6)
        except Exception:
            kill_process_tree(proc)
            try:
                await asyncio.wait_for(proc.wait(), timeout=1.0)
            except Exception:
                pass
    elif proc is not None:
        try:
            await asyncio.wait_for(proc.wait(), timeout=0.2)
        except Exception:
            pass

    if stderr_task is not None and not stderr_task.done():
        stderr_task.cancel()
        try:
            await asyncio.wait_for(stderr_task, timeout=0.3)
        except (asyncio.CancelledError, asyncio.TimeoutError, Exception):
            pass


def build_uci_commands(fen: str, cfg: AiLevelConfig, *, variant: str = "standard") -> list[str]:
    """Build the ordered UCI option/position/go command list for a Stockfish move."""
    is_960 = variant == "chess960"
    cmds = [
        f"setoption name Threads value {cfg.threads}",
        f"setoption name Hash value {cfg.hash_mb}",
        f"setoption name UCI_Chess960 value {'true' if is_960 else 'false'}",
        f"setoption name Skill Level value {cfg.skill_level}",
        f"setoption name UCI_LimitStrength value {'true' if cfg.limit_strength else 'false'}",
    ]
    if cfg.limit_strength and cfg.uci_elo is not None:
        cmds.append(f"setoption name UCI_Elo value {cfg.uci_elo}")
    cmds.append("isready")
    cmds.append(f"position fen {fen}")
    cmds.append(f"go depth {cfg.depth} movetime {cfg.movetime_ms}")
    return cmds


async def compute_stockfish_move(
    fen: str,
    *,
    level: int,
    variant: str = "standard",
    engine_path: str | None = None,
    timeout_s: float = 12.0,
) -> str:
    """Compute a single move for *fen* at calibrated Stockfish *level* (1–8).

    Returns a UCI move string (e.g. ``"e2e4"`` or Chess960 ``"e1h1"``), or
    ``""`` if no legal move exists (``bestmove (none)``).
    """
    cfg = get_level_config(level)
    path = engine_path if engine_path is not None else resolve_stockfish_path()
    if not path or not _is_executable(path):
        raise EngineUnavailableError("Stockfish binary is not available")

    sandbox = EngineSandboxConfig(
        memory_mb=256,
        fsize_mb=DEFAULT_FSIZE_MB,
        sandbox_backend=os.environ.get("SCIDB_ENGINE_SANDBOX", "none").strip() or "none",
    )
    backend = detect_sandbox_backend(sandbox.sandbox_backend)
    argv = wrap_engine_argv([path], backend)
    preexec_fn = build_preexec_fn(sandbox)

    proc: asyncio.subprocess.Process | None = None
    stderr_task: asyncio.Task | None = None
    try:
        proc = await asyncio.create_subprocess_exec(
            *argv,
            stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
            env={**os.environ, "OMP_NUM_THREADS": str(cfg.threads)},
            preexec_fn=preexec_fn,
            start_new_session=True,
        )
        stderr_task = asyncio.create_task(_drain_stream(proc.stderr))

        await _send_line(proc, "uci")
        await _wait_for_prefix(proc, "uciok", timeout=min(5.0, timeout_s))

        cmds = build_uci_commands(fen, cfg, variant=variant)
        isready_idx = cmds.index("isready")
        for cmd in cmds[: isready_idx + 1]:
            await _send_line(proc, cmd)
        await _wait_for_prefix(proc, "readyok", timeout=min(5.0, timeout_s))

        for cmd in cmds[isready_idx + 1 :]:
            await _send_line(proc, cmd)

        best_line = await _wait_for_prefix(proc, "bestmove", timeout=timeout_s)
        parts = best_line.split()
        if len(parts) < 2 or parts[1] in ("(none)", "0000"):
            return ""
        return parts[1].strip()
    finally:
        await asyncio.shield(_terminate_engine(proc, stderr_task))


# Keep reference to the real Stockfish driver so monkeypatching compute_stockfish_move in tests is recognized.
_DEFAULT_COMPUTE_FN = compute_stockfish_move


def _is_engine_stubbed() -> bool:
    return _custom_move_computer is not None or compute_stockfish_move is not _DEFAULT_COMPUTE_FN


# ---------------------------------------------------------------------------
# Service attachment, per-match concurrency guard, and background runner
# ---------------------------------------------------------------------------

_state_lock = threading.Lock()
_play_service: Any = None
_engine_pool: EnginePool | None = None
_event_loop: asyncio.AbstractEventLoop | None = None
# match_id -> (fen_being_computed, asyncio.Task)
_active_tasks: dict[str, tuple[str, asyncio.Task[Any]]] = {}
_event_unsub: Callable[[], None] | None = None
# Optional test hook overriding compute_stockfish_move without touching global function
_custom_move_computer: Callable[..., Awaitable[str]] | None = None


def _get_play_service() -> Any:
    if _play_service is not None:
        return _play_service
    from play_service import play_service as default_svc
    return default_svc


def _get_pool() -> EnginePool:
    if _engine_pool is not None:
        return _engine_pool
    return get_engine_pool()


def _is_ai_player(player: dict[str, Any] | None) -> bool:
    if not isinstance(player, dict):
        return False
    if player.get("isAi"):
        return True
    pid = str(player.get("id") or "")
    return pid.startswith("ai-stockfish-")


def _extract_ai_level(player: dict[str, Any]) -> int:
    raw = player.get("aiLevel")
    if isinstance(raw, int) and not isinstance(raw, bool) and raw in LEVEL_CONFIGS:
        return raw
    pid = str(player.get("id") or "")
    if pid.startswith("ai-stockfish-L"):
        try:
            lvl = int(pid.split("ai-stockfish-L", 1)[1])
            if lvl in LEVEL_CONFIGS:
                return lvl
        except ValueError:
            pass
    return 4


def _read_match_snapshot(svc: Any, match_id: str, record: dict[str, Any] | None = None) -> tuple[dict[str, Any] | None, str | None]:
    """Return ``(match_dict, fen)`` using *record* or thread-safe PlayService getters."""
    if isinstance(record, dict) and isinstance(record.get("match"), dict):
        match = dict(record["match"])
        fen = record.get("fen") or match.get("startFen")
        return match, str(fen) if fen else None

    if hasattr(svc, "get_match_record"):
        rec = svc.get_match_record(match_id)
        if isinstance(rec, dict) and isinstance(rec.get("match"), dict):
            return dict(rec["match"]), str(rec.get("fen") or rec["match"].get("startFen") or "")

    match = svc.get_match(match_id)
    if match is None:
        return None, None
    try:
        fen, _variant = svc.get_match_fen(match_id)
    except Exception:
        fen = match.get("startFen", "")
    return match, fen


def _on_play_event(event: dict[str, Any]) -> None:
    """Cancel any in-flight AI search when a match terminates or rolls back."""
    ev_type = event.get("type")
    if ev_type not in ("match.finish", "match.takeback"):
        return
    match_id = event.get("matchId")
    if not match_id:
        return
    cancel_ai_task(str(match_id))


def attach_to_play_service(play_service: Any, engine_pool: EnginePool | None = None) -> None:
    """Bind ``play_ai`` to *play_service* and optional *engine_pool*."""
    global _play_service, _engine_pool, _event_loop, _event_unsub

    with _state_lock:
        if _event_unsub is not None:
            try:
                _event_unsub()
            except Exception:
                pass
            _event_unsub = None
        _play_service = play_service
        _engine_pool = engine_pool
        try:
            _event_loop = asyncio.get_running_loop()
        except RuntimeError:
            pass

    if hasattr(play_service, "register_ai_hook"):
        play_service.register_ai_hook(schedule_ai_move)

    if hasattr(play_service, "subscribe"):
        unsub = play_service.subscribe(_on_play_event)
        with _state_lock:
            _event_unsub = unsub


def cancel_ai_task(match_id: str) -> bool:
    """Cancel any in-flight AI move task for *match_id* (thread-safe)."""
    with _state_lock:
        entry = _active_tasks.pop(match_id, None)
        loop = _event_loop
    if entry is None:
        return False
    _fen, task = entry
    if task.done():
        return False
    try:
        running = asyncio.get_running_loop()
    except RuntimeError:
        running = None
    if running is task.get_loop():
        task.cancel()
    else:
        target_loop = task.get_loop() or loop
        if target_loop is not None and not target_loop.is_closed():
            try:
                target_loop.call_soon_threadsafe(task.cancel)
            except RuntimeError:
                pass
    return True


def cancel_all_ai_tasks() -> None:
    """Cancel all in-flight AI tasks (synchronous helper for tests/shutdown)."""
    with _state_lock:
        match_ids = list(_active_tasks.keys())
    for mid in match_ids:
        cancel_ai_task(mid)


async def shutdown_ai_tasks() -> None:
    """Cancel and await all in-flight AI tasks cleanly."""
    with _state_lock:
        tasks = [task for (_fen, task) in _active_tasks.values()]
        _active_tasks.clear()
    for task in tasks:
        if not task.done():
            task.cancel()
    if tasks:
        await asyncio.gather(*tasks, return_exceptions=True)


async def _run_ai_turn(match_id: str, expected_fen: str) -> None:
    """Background coroutine: compute Stockfish's move and submit it safely."""
    svc = _get_play_service()
    pool = _get_pool()
    current_task = asyncio.current_task()

    try:
        match, fen = await asyncio.to_thread(_read_match_snapshot, svc, match_id, None)
        if match is None or not fen or match.get("status") != "playing":
            return
        if fen != expected_fen:
            return

        parts = fen.split()
        side = "w" if (len(parts) > 1 and parts[1] == "w") else "b"
        ai_player = match["white"] if side == "w" else match["black"]
        if not _is_ai_player(ai_player):
            return

        level = _extract_ai_level(ai_player)
        variant = str(match.get("variant") or "standard")
        computer = _custom_move_computer or compute_stockfish_move

        try:
            async with pool.slot(timeout=15.0):
                # Re-verify match is still active at this exact FEN before launching Stockfish.
                match_now, fen_now = await asyncio.to_thread(_read_match_snapshot, svc, match_id, None)
                if match_now is None or match_now.get("status") != "playing" or fen_now != expected_fen:
                    return
                best_uci = await computer(expected_fen, level=level, variant=variant)
        except EnginePoolBusyError:
            logger.warning("EnginePool busy while computing AI move for match %s", match_id)
            return

        if not best_uci:
            return

        # Re-check match state before validating/submitting (guards against resign/abort/takeback).
        match_after, fen_after = await asyncio.to_thread(_read_match_snapshot, svc, match_id, None)
        if match_after is None or match_after.get("status") != "playing" or fen_after != expected_fen:
            return

        # Validate move (essential for Chess960 where Stockfish emits king-to-rook castling UCI).
        validated = await native_play.validate_move(expected_fen, best_uci, variant)
        if not validated.legal:
            logger.error(
                "Stockfish move %r failed validation for match %s (variant=%s, fen=%s)",
                best_uci,
                match_id,
                variant,
                expected_fen,
            )
            return

        try:
            await asyncio.to_thread(
                svc.submit_move,
                ai_player,
                match_id,
                best_uci,
                validated=validated,
                expected_fen=expected_fen,
            )
        except (KeyError, ValueError) as exc:
            # Expected race if match finished, timed out, or took back concurrently.
            logger.debug("Ignoring stale AI move for match %s: %s", match_id, exc)
    except asyncio.CancelledError:
        raise
    except Exception:
        logger.exception("Unhandled error in AI turn for match %s", match_id)
    finally:
        with _state_lock:
            existing = _active_tasks.get(match_id)
            if existing is not None and existing[1] is current_task:
                _active_tasks.pop(match_id, None)


def _schedule_on_loop(match_id: str, record: dict[str, Any] | None = None) -> asyncio.Task[Any] | None:
    svc = _get_play_service()
    match, fen = _read_match_snapshot(svc, match_id, record)
    if match is None or not fen or match.get("status") != "playing":
        cancel_ai_task(match_id)
        return None

    parts = fen.split()
    side = "w" if (len(parts) > 1 and parts[1] == "w") else "b"
    side_player = match["white"] if side == "w" else match["black"]
    if not _is_ai_player(side_player):
        return None

    with _state_lock:
        existing = _active_tasks.get(match_id)
        if existing is not None:
            existing_fen, existing_task = existing
            if not existing_task.done():
                if existing_fen == fen:
                    # Per-match concurrency guard: already computing this exact position.
                    return existing_task
                # Position changed (e.g. takeback); cancel stale calculation.
                existing_task.cancel()
        task = asyncio.create_task(_run_ai_turn(match_id, fen), name=f"ai-move-{match_id}")
        _active_tasks[match_id] = (fen, task)
        return task


def schedule_ai_move(match_id: str, record: dict[str, Any] | None = None) -> asyncio.Task[Any] | None:
    """Schedule an asynchronous Stockfish reply for *match_id* if it is the AI's turn.

    Thread-safe: may be invoked either on the asyncio event loop or from a
    synchronous ``asyncio.to_thread`` worker thread (e.g. ``PlayService`` hooks).
    """
    global _event_loop
    try:
        running = asyncio.get_running_loop()
    except RuntimeError:
        running = None

    if running is not None:
        with _state_lock:
            _event_loop = running
        return _schedule_on_loop(match_id, record)

    with _state_lock:
        loop = _event_loop
    if loop is not None and not loop.is_closed() and loop.is_running():
        try:
            loop.call_soon_threadsafe(_schedule_on_loop, match_id, record)
        except RuntimeError:
            pass
    else:
        logger.debug("No running event loop captured yet for schedule_ai_move(%s)", match_id)
    return None


# ---------------------------------------------------------------------------
# FastAPI endpoint: POST /api/play/ai
# ---------------------------------------------------------------------------

class AiMatchPayload(BaseModel):
    level: int
    color: str = "random"
    variant: str = "standard"
    timeControl: dict[str, Any] = Field(
        default_factory=lambda: {"baseSeconds": 0, "incrementSeconds": 0, "kind": "unlimited"}
    )
    startFen: str | None = None


def _validate_time_control(raw_tc: Any) -> dict[str, Any]:
    if not isinstance(raw_tc, dict):
        raise ValueError("invalid timeControl")
    raw_base = raw_tc.get("baseSeconds", 0)
    raw_inc = raw_tc.get("incrementSeconds", 0)
    if isinstance(raw_base, bool) or isinstance(raw_inc, bool):
        raise ValueError("invalid timeControl")
    try:
        base_seconds = int(raw_base)
        inc_seconds = int(raw_inc)
    except (TypeError, ValueError) as exc:
        raise ValueError("invalid timeControl") from exc
    if base_seconds < 0 or base_seconds > _MAX_BASE_SECONDS:
        raise ValueError(f"baseSeconds must be between 0 and {_MAX_BASE_SECONDS}")
    if inc_seconds < 0 or inc_seconds > _MAX_INCREMENT_SECONDS:
        raise ValueError(f"incrementSeconds must be between 0 and {_MAX_INCREMENT_SECONDS}")
    default_kind = "unlimited" if base_seconds == 0 else "blitz"
    kind = str(raw_tc.get("kind") or default_kind).strip()[:24] or default_kind
    return {
        "kind": kind,
        "baseSeconds": base_seconds,
        "incrementSeconds": inc_seconds,
    }


@router.post("/ai")
async def create_ai_match(
    body: AiMatchPayload,
    request: Request,
    response: Response,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    """Create a casual Play-vs-Stockfish match (levels 1–8, Standard or Chess960)."""
    global _event_loop
    import play_routes
    import play_service as ps_mod

    with _state_lock:
        _event_loop = asyncio.get_running_loop()

    await play_routes._rate_limit(request)
    user, is_guest, guest_token = await play_routes._play_user(request, authorization)
    play_routes._set_guest_header(response, user, is_guest, guest_token)

    try:
        get_level_config(body.level)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    if body.variant not in _VALID_VARIANTS:
        raise HTTPException(status_code=400, detail="unsupported variant")

    color_raw = (body.color or "random").strip().lower()
    if color_raw not in _VALID_COLORS:
        raise HTTPException(status_code=400, detail="invalid color")
    norm_color = _COLOR_NORMALIZE[color_raw]

    try:
        tc = _validate_time_control(body.timeControl)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    start_fen = body.startFen.strip() if isinstance(body.startFen, str) and body.startFen.strip() else None
    if start_fen is not None:
        try:
            start_fen = ps_mod._validate_start_fen(start_fen, body.variant)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
    elif body.variant == "chess960":
        try:
            start_fen = await native_play.chess960_start()
        except native_play.NativeRulesUnavailable as exc:
            raise HTTPException(
                status_code=503,
                detail={"code": "native_unavailable", "message": str(exc)},
            ) from exc

    # Fail closed if no real Stockfish binary is available (unless stubbed in tests).
    if not _is_engine_stubbed() and not resolve_stockfish_path():
        raise HTTPException(
            status_code=503,
            detail={"code": "engine_unavailable", "message": "Stockfish engine is not available"},
        )

    svc = _get_play_service()
    if not hasattr(svc, "create_ai_match"):
        raise HTTPException(status_code=503, detail="AI match creation unavailable")

    try:
        match = await asyncio.to_thread(
            svc.create_ai_match,
            user,
            level=body.level,
            color=norm_color,
            variant=body.variant,
            time_control=tc,
            start_fen=start_fen,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    except RuntimeError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc

    # Ensure AI first move is scheduled if AI is White (idempotent with PlayService hook).
    if isinstance(match, dict) and match.get("id"):
        schedule_ai_move(match["id"])

    return match
