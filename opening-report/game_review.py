"""game_review — Post-Game Computer Analysis / Game Review engine and router.

Mounted directly by ``runtime_adapter.py`` via ``app.include_router(game_review.router)``
(prefix ``/api/play``) and wired via ``attach_review_services(play_service, engine_pool)``.

Architecture & grounding contract:
- Pure deterministic chess-review math (``win_percent``, ``move_accuracy``,
  ``side_accuracy``, ``classify_move``) faithfully ported from Chesswiz's
  ``tcl/app-gamereview.tcl:128-192``.
- Full-game Stockfish 19 sweep runs in a single reusable UCI subprocess per
  review job (bounded via ``EnginePool``, ``UCI_Chess960`` aware, max 300 plies,
  strict per-ply and total timeouts, guaranteed process-tree cleanup in
  ``finally``).
- Stockfish and deterministic math own 100% of evaluations, ACPL, accuracy %,
  and move classifications. ``jev_client.pick_key_moments()`` may ONLY choose
  up to 3 coaching-focus key moments from already-computed candidate mistakes,
  with a strict deterministic fallback (largest win-% drop).
"""

from __future__ import annotations

import asyncio
import logging
import math
import os
import re
import threading
import time
from collections import defaultdict
from dataclasses import dataclass
from typing import Any, Awaitable, Callable, Sequence

from fastapi import APIRouter, HTTPException, Request

from engines.engine_pool import EnginePool, EnginePoolBusyError, get_engine_pool
from engines.sandbox import (
    DEFAULT_FSIZE_MB,
    EngineSandboxConfig,
    build_preexec_fn,
    detect_sandbox_backend,
    kill_process_tree,
    wrap_engine_argv,
)
from play_ai import _drain_stream, _is_executable, _send_line, _terminate_engine, _wait_for_prefix, resolve_stockfish_path

__all__ = [
    "EngineUnavailableError",
    "PositionEval",
    "REVIEW_DEPTH",
    "REVIEW_MAX_PLIES",
    "REVIEW_MOVETIME_MS",
    "REVIEW_RATE_LIMIT_PER_MIN",
    "attach_review_services",
    "classify_move",
    "evaluate_positions_stockfish",
    "mate_to_cp",
    "move_accuracy",
    "reset_review_state",
    "router",
    "run_review_analysis",
    "shutdown_review_tasks",
    "side_accuracy",
    "win_percent",
]

logger = logging.getLogger("chesswiz.game_review")

router = APIRouter(prefix="/api/play", tags=["play-review"])

REVIEW_DEPTH = 10
REVIEW_MOVETIME_MS = 80
REVIEW_MAX_PLIES = 300
REVIEW_TOTAL_TIMEOUT_S = 90.0
REVIEW_PROGRESS_STRIDE = 3
REVIEW_RATE_LIMIT_PER_MIN = 6
REVIEW_RATE_WINDOW_S = 60.0

_SCORE_RE = re.compile(r"\bscore\s+(cp|mate)\s+(-?\d+)(?:\s+(lowerbound|upperbound))?")
_PV_RE = re.compile(r"\bpv\s+([a-h][1-8][a-h][1-8][qrbnQRBN]?)")
_MISTAKE_CLASSES = frozenset({"Inaccuracy", "Mistake", "MissedWin", "Blunder"})


class EngineUnavailableError(RuntimeError):
    """Raised when no executable Stockfish binary is configured or found."""


# ---------------------------------------------------------------------------
# Pure, deterministic Chesswiz review math (tcl/app-gamereview.tcl:128-192)
# ---------------------------------------------------------------------------

def mate_to_cp(mate: int) -> int:
    """Map a mate-in-N score (side-to-move POV) to centipawn equivalent (tcl/ai-engine.tcl:440)."""
    if mate > 0:
        return max(9000, 10000 - 10 * int(mate))
    if mate < 0:
        return min(-9000, -10000 - 10 * int(mate))
    return 0


def win_percent(cp: float, mate: int | None = None) -> float:
    """Convert centipawn eval (or forced mate) to winning percentage in [0, 100].

    Faithful port of ``::gamereview::winPercent`` (``tcl/app-gamereview.tcl:128-132``).
    When *mate* is a non-zero integer, positive mate maps to 100.0% and negative
    mate maps to 0.0%.
    """
    if mate is not None and mate != 0:
        return 100.0 if mate > 0 else 0.0
    clamped = max(-1000.0, min(1000.0, float(cp)))
    return 50.0 + 50.0 * (2.0 / (1.0 + math.exp(-0.00368208 * clamped)) - 1.0)


def move_accuracy(win_before: float, win_after: float) -> float:
    """Compute single-move accuracy percentage in [0, 100].

    Faithful port of ``::gamereview::moveAccuracy`` (``tcl/app-gamereview.tcl:135-142``).
    """
    loss = float(win_before) - float(win_after)
    if loss < 0.0:
        loss = 0.0
    acc = 103.1668 * math.exp(-0.04354 * loss) - 3.1669
    if acc > 100.0:
        return 100.0
    if acc < 0.0:
        return 0.0
    return acc


def side_accuracy(move_accuracies: Sequence[float]) -> float:
    """Compute rounded side accuracy percentage in [0.0, 100.0] (1 decimal place).

    Faithful port of ``::gamereview::sideAccuracy`` (``tcl/app-gamereview.tcl:145-153``).
    """
    if not move_accuracies:
        return 0.0
    avg = sum(float(a) for a in move_accuracies) / float(len(move_accuracies))
    avg = max(0.0, min(100.0, avg))
    # Match Tcl's round($avg * 10.0) / 10.0 (round half away from zero for positive values)
    return math.floor(avg * 10.0 + 0.5) / 10.0


def classify_move(
    win_before: float,
    win_after: float,
    is_best: bool,
    cp_loss: int = 0,
    gap_cp: int = 0,
) -> str:
    """Classify one move from mover-POV win percentages and best-move match.

    Faithful port of ``::gamereview::classifyMove`` (``tcl/app-gamereview.tcl:157-183``).
    Returns one of: ``Great``, ``Best``, ``Excellent``, ``Good``,
    ``Inaccuracy``, ``Mistake``, ``MissedWin``, ``Blunder``.
    """
    del cp_loss  # Retained in signature per contract; classification thresholds follow win% drop.
    wp_loss = max(0.0, float(win_before) - float(win_after))
    if is_best and gap_cp >= 150:
        return "Great"
    if is_best or wp_loss < 0.5:
        return "Best"
    if wp_loss < 2.0:
        return "Excellent"
    if wp_loss < 5.0:
        return "Good"
    if wp_loss < 10.0:
        return "Inaccuracy"
    if wp_loss < 20.0:
        return "Mistake"
    if float(win_before) >= 75.0 and float(win_after) < 58.0:
        return "MissedWin"
    return "Blunder"


# ---------------------------------------------------------------------------
# Single-process Stockfish 19 full-game evaluator
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class PositionEval:
    """Stockfish evaluation of one FEN from BOTH side-to-move and White POV."""

    fen: str
    # Side-to-move perspective
    stm_cp: int
    stm_mate: int | None
    best_move: str | None
    # True when side to move is already checkmated (UCI `score mate 0` + `bestmove (none)`)
    is_checkmated: bool = False

    @property
    def side_to_move(self) -> str:
        parts = self.fen.split()
        return "b" if (len(parts) > 1 and parts[1] == "b") else "w"

    @property
    def white_cp(self) -> int:
        sign = 1 if self.side_to_move == "w" else -1
        if self.is_checkmated:
            return -10000 * sign
        return sign * self.stm_cp

    @property
    def white_mate(self) -> int | None:
        if self.stm_mate is None or self.stm_mate == 0:
            return None
        sign = 1 if self.side_to_move == "w" else -1
        return sign * self.stm_mate


async def _eval_single_position(
    proc: asyncio.subprocess.Process,
    fen: str,
    *,
    depth: int,
    movetime_ms: int,
    timeout_s: float,
) -> PositionEval:
    """Run one ``position fen`` + ``go`` query on an already-initialized Stockfish process."""
    assert proc.stdout is not None
    await _send_line(proc, f"position fen {fen}")
    await _send_line(proc, f"go depth {depth} movetime {movetime_ms}")

    deadline = time.monotonic() + timeout_s
    last_cp = 0
    last_mate: int | None = None
    has_exact_score = False
    is_checkmated = False
    pv_best: str | None = None
    best_move: str | None = None

    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            await _send_line(proc, "stop")
            raise asyncio.TimeoutError(f"Stockfish timed out evaluating position {fen!r}")
        raw = await asyncio.wait_for(proc.stdout.readline(), timeout=remaining)
        if not raw:
            raise EOFError("Stockfish exited unexpectedly during game review")
        line = raw.decode("utf-8", errors="replace").strip()
        if not line:
            continue

        if line.startswith("info "):
            score_m = _SCORE_RE.search(line)
            if score_m:
                kind = score_m.group(1)
                val = int(score_m.group(2))
                bound = score_m.group(3)
                # Prefer exact scores over lowerbound/upperbound aspirational lines,
                # unless we haven't seen an exact score yet.
                if bound is None or not has_exact_score:
                    if bound is None:
                        has_exact_score = True
                    if kind == "cp":
                        last_cp = val
                        last_mate = None
                        is_checkmated = False
                    else:
                        if val == 0:
                            last_cp = -10000
                            last_mate = 0
                            is_checkmated = True
                        else:
                            last_cp = mate_to_cp(val)
                            last_mate = val
                            is_checkmated = False
            pv_m = _PV_RE.search(line)
            if pv_m:
                pv_best = pv_m.group(1).strip()
        elif line.startswith("bestmove"):
            parts = line.split()
            if len(parts) >= 2 and parts[1] not in ("(none)", "0000"):
                best_move = parts[1].strip()
            break

    return PositionEval(
        fen=fen,
        stm_cp=last_cp,
        stm_mate=None if is_checkmated else last_mate,
        best_move=best_move or pv_best,
        is_checkmated=is_checkmated,
    )


async def evaluate_positions_stockfish(
    fens: Sequence[str],
    *,
    variant: str = "standard",
    depth: int = REVIEW_DEPTH,
    movetime_ms: int = REVIEW_MOVETIME_MS,
    engine_path: str | None = None,
    total_timeout_s: float = REVIEW_TOTAL_TIMEOUT_S,
    on_progress: Callable[[int, int], Awaitable[None] | None] | None = None,
) -> list[PositionEval]:
    """Evaluate *fens* sequentially using ONE reusable Stockfish 19 UCI process."""
    if not fens:
        return []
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
    stderr_task: asyncio.Task[Any] | None = None
    results: list[PositionEval] = []
    total_plies = max(0, len(fens) - 1)
    overall_deadline = time.monotonic() + total_timeout_s

    try:
        proc = await asyncio.create_subprocess_exec(
            *argv,
            stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
            env={**os.environ, "OMP_NUM_THREADS": "1"},
            preexec_fn=preexec_fn,
            start_new_session=True,
        )
        stderr_task = asyncio.create_task(_drain_stream(proc.stderr))

        await _send_line(proc, "uci")
        await _wait_for_prefix(proc, "uciok", timeout=5.0)
        await _send_line(proc, "setoption name Threads value 1")
        await _send_line(proc, "setoption name Hash value 32")
        await _send_line(proc, "setoption name MultiPV value 1")
        await _send_line(proc, "setoption name Skill Level value 20")
        await _send_line(proc, "setoption name UCI_LimitStrength value false")
        await _send_line(proc, f"setoption name UCI_Chess960 value {'true' if variant == 'chess960' else 'false'}")
        await _send_line(proc, "isready")
        await _wait_for_prefix(proc, "readyok", timeout=5.0)

        for idx, fen in enumerate(fens):
            remaining = overall_deadline - time.monotonic()
            if remaining <= 0.2:
                raise asyncio.TimeoutError("game review exceeded total time budget")
            per_pos_timeout = min(max(2.0, movetime_ms / 1000.0 + 4.0), remaining)
            ev = await _eval_single_position(
                proc,
                fen,
                depth=depth,
                movetime_ms=movetime_ms,
                timeout_s=per_pos_timeout,
            )
            results.append(ev)
            if idx >= 1 and on_progress is not None:
                completed = idx
                if completed == 1 or completed == total_plies or completed % REVIEW_PROGRESS_STRIDE == 0:
                    maybe = on_progress(completed, total_plies)
                    if asyncio.iscoroutine(maybe):
                        await maybe

        return results
    finally:
        await asyncio.shield(_terminate_engine(proc, stderr_task))


# Reference kept so monkeypatching evaluate_positions_stockfish in tests is recognized.
_DEFAULT_EVAL_FN = evaluate_positions_stockfish
_custom_evaluator: Callable[..., Awaitable[list[PositionEval]]] | None = None


def _is_evaluator_stubbed() -> bool:
    return _custom_evaluator is not None or evaluate_positions_stockfish is not _DEFAULT_EVAL_FN


# ---------------------------------------------------------------------------
# Pure review aggregation & Jev coaching focus with deterministic fallback
# ---------------------------------------------------------------------------

def _default_key_moment_reason(
    classification: str,
    wp_loss: float,
    cp_loss: int,
    best_move: str | None,
) -> str:
    label = "Missed Win" if classification == "MissedWin" else classification
    pawns = cp_loss / 100.0
    if best_move:
        return f"{label}: lost {wp_loss:.0f}% win chance ({pawns:.1f} pawns); best was {best_move}."
    return f"{label}: lost {wp_loss:.0f}% win chance ({pawns:.1f} pawns)."


def _deterministic_key_moments(candidates: Sequence[dict[str, Any]], max_moments: int = 3) -> list[dict[str, Any]]:
    ranked = sorted(
        candidates,
        key=lambda c: (-float(c.get("wpLoss", 0.0)), -int(c.get("cpLoss", 0)), int(c.get("ply", 0))),
    )
    out: list[dict[str, Any]] = []
    for item in ranked[:max_moments]:
        out.append({
            "ply": int(item["ply"]),
            "san": str(item["san"]),
            "reason": str(item["reason"]),
            "bestMove": item.get("bestMove"),
        })
    return out


async def _select_key_moments(
    summary: dict[str, Any],
    candidates: list[dict[str, Any]],
    *,
    max_moments: int = 3,
) -> list[dict[str, Any]]:
    """Ask ``jev_client.pick_key_moments`` to prioritize coaching moments, with deterministic fallback."""
    if not candidates:
        return []

    # Bound candidate list sent to Jev so state stays compact and predictable.
    bounded = sorted(
        candidates,
        key=lambda c: (-float(c.get("wpLoss", 0.0)), -int(c.get("cpLoss", 0)), int(c.get("ply", 0))),
    )[:12]
    by_ply = {int(c["ply"]): c for c in bounded}

    try:
        import jev_client  # type: ignore[import-not-found]
        pick_fn = getattr(jev_client, "pick_key_moments", None)
        if callable(pick_fn):
            picked = await pick_fn(summary, bounded, max_moments=max_moments)
            if isinstance(picked, list) and picked:
                validated: list[dict[str, Any]] = []
                seen_plies: set[int] = set()
                for entry in picked:
                    if not isinstance(entry, dict):
                        continue
                    try:
                        ply_num = int(entry["ply"])
                    except (KeyError, TypeError, ValueError):
                        continue
                    src = by_ply.get(ply_num)
                    if src is None or ply_num in seen_plies:
                        continue
                    seen_plies.add(ply_num)
                    reason = str(entry.get("reason") or src["reason"]).strip() or str(src["reason"])
                    validated.append({
                        "ply": ply_num,
                        "san": str(src["san"]),
                        "reason": reason,
                        "bestMove": src.get("bestMove"),
                    })
                    if len(validated) >= max_moments:
                        break
                if validated:
                    return validated
    except Exception as exc:
        logger.debug("jev_client.pick_key_moments unavailable/failed, using deterministic fallback: %s", exc)

    return _deterministic_key_moments(bounded, max_moments=max_moments)


async def run_review_analysis(
    match_id: str,
    start_fen: str,
    moves: Sequence[dict[str, Any]],
    *,
    variant: str = "standard",
    depth: int = REVIEW_DEPTH,
    movetime_ms: int = REVIEW_MOVETIME_MS,
    engine_path: str | None = None,
    on_progress: Callable[[int, int], Awaitable[None] | None] | None = None,
) -> dict[str, Any]:
    """Run full-game evaluation and build the complete ``GameReviewResult`` dict."""
    capped_moves = list(moves[:REVIEW_MAX_PLIES])
    total = len(capped_moves)

    if total == 0:
        return {
            "status": "complete",
            "matchId": match_id,
            "completed": 0,
            "total": 0,
            "whiteAccuracy": 0.0,
            "blackAccuracy": 0.0,
            "whiteAcpl": 0,
            "blackAcpl": 0,
            "summary": {
                "white": {"inaccuracies": 0, "mistakes": 0, "blunders": 0},
                "black": {"inaccuracies": 0, "mistakes": 0, "blunders": 0},
            },
            "plies": [],
            "keyMoments": [],
        }

    # Build the N + 1 FEN sequence: [fenBefore_1, fenAfter_1, ..., fenAfter_N].
    fens: list[str] = [str(capped_moves[0].get("fenBefore") or start_fen)]
    for idx, mv in enumerate(capped_moves):
        fen_after = str(mv.get("fen") or "")
        if not fen_after:
            raise ValueError(f"move at ply {idx + 1} is missing post-move FEN")
        fens.append(fen_after)

    eval_fn = _custom_evaluator or evaluate_positions_stockfish
    evals = await eval_fn(
        fens,
        variant=variant,
        depth=depth,
        movetime_ms=movetime_ms,
        engine_path=engine_path,
        on_progress=on_progress,
    )
    if len(evals) != len(fens):
        raise RuntimeError(f"expected {len(fens)} position evaluations, got {len(evals)}")

    plies_out: list[dict[str, Any]] = []
    white_accs: list[float] = []
    black_accs: list[float] = []
    white_cp_losses: list[int] = []
    black_cp_losses: list[int] = []
    summary: dict[str, dict[str, int]] = {
        "white": {"inaccuracies": 0, "mistakes": 0, "blunders": 0},
        "black": {"inaccuracies": 0, "mistakes": 0, "blunders": 0},
    }
    key_candidates: list[dict[str, Any]] = []

    for idx, mv in enumerate(capped_moves):
        ply_num = int(mv.get("ply") or (idx + 1))
        san = str(mv.get("san") or "")
        uci = str(mv.get("uci") or "")
        fen_before = fens[idx]

        ev_before = evals[idx]
        ev_after = evals[idx + 1]

        mover = ev_before.side_to_move  # 'w' or 'b'
        side_key = "white" if mover == "w" else "black"

        # Mover-POV eval before move
        mover_cp_before = ev_before.stm_cp
        mover_mate_before = ev_before.stm_mate

        # Mover-POV eval after move (negated from opponent's POV)
        if ev_after.is_checkmated:
            mover_cp_after = 10000
            mover_mate_after: int | None = 1
        else:
            mover_cp_after = -ev_after.stm_cp
            mover_mate_after = (-ev_after.stm_mate) if ev_after.stm_mate is not None else None

        wp_before = win_percent(mover_cp_before, mover_mate_before)
        wp_after = win_percent(mover_cp_after, mover_mate_after)
        wp_loss = max(0.0, wp_before - wp_after)

        best_move = ev_before.best_move
        is_best = bool(uci and best_move and uci.lower() == best_move.lower())

        before_clamped = max(-1000, min(1000, mover_cp_before))
        after_clamped = max(-1000, min(1000, mover_cp_after))
        cp_loss = 0 if is_best else max(0, int(round(before_clamped - after_clamped)))

        acc = move_accuracy(wp_before, wp_after)
        classification = classify_move(wp_before, wp_after, is_best, cp_loss)

        # White-perspective eval AFTER this move (for eval bar & eval chart)
        white_cp_after = ev_after.white_cp
        white_mate_after = ev_after.white_mate
        if ev_after.is_checkmated:
            white_win_pct = 100.0 if mover == "w" else 0.0
        else:
            white_win_pct = round(win_percent(white_cp_after, white_mate_after), 1)

        if side_key == "white":
            white_accs.append(acc)
            white_cp_losses.append(cp_loss)
        else:
            black_accs.append(acc)
            black_cp_losses.append(cp_loss)

        if classification == "Inaccuracy":
            summary[side_key]["inaccuracies"] += 1
        elif classification == "Mistake":
            summary[side_key]["mistakes"] += 1
        elif classification in ("Blunder", "MissedWin"):
            summary[side_key]["blunders"] += 1

        ply_row = {
            "ply": ply_num,
            "san": san,
            "uci": uci,
            "fenBefore": fen_before,
            "evalCp": int(white_cp_after),
            "mate": white_mate_after,
            "winPct": white_win_pct,
            "bestMove": best_move,
            "classification": classification,
            "cpLoss": int(cp_loss),
        }
        plies_out.append(ply_row)

        if classification in _MISTAKE_CLASSES:
            key_candidates.append({
                "ply": ply_num,
                "san": san,
                "uci": uci,
                "side": side_key,
                "classification": classification,
                "cpLoss": int(cp_loss),
                "wpLoss": round(wp_loss, 1),
                "winDrop": round(wp_loss, 1),
                "bestMove": best_move,
                "evalCp": int(white_cp_after),
                "reason": _default_key_moment_reason(classification, wp_loss, cp_loss, best_move),
            })

    white_acc = side_accuracy(white_accs)
    black_acc = side_accuracy(black_accs)
    white_acpl = int(round(sum(white_cp_losses) / len(white_cp_losses))) if white_cp_losses else 0
    black_acpl = int(round(sum(black_cp_losses) / len(black_cp_losses))) if black_cp_losses else 0

    summary_context = {
        "matchId": match_id,
        "totalPlies": total,
        "whiteAccuracy": white_acc,
        "blackAccuracy": black_acc,
        "whiteAcpl": white_acpl,
        "blackAcpl": black_acpl,
        "summary": summary,
    }
    key_moments = await _select_key_moments(summary_context, key_candidates, max_moments=3)

    return {
        "status": "complete",
        "matchId": match_id,
        "completed": total,
        "total": total,
        "whiteAccuracy": white_acc,
        "blackAccuracy": black_acc,
        "whiteAcpl": white_acpl,
        "blackAcpl": black_acpl,
        "summary": summary,
        "plies": plies_out,
        "keyMoments": key_moments,
    }


# ---------------------------------------------------------------------------
# Service attachment, state cache, persistence & background task management
# ---------------------------------------------------------------------------

_state_lock = threading.Lock()
_play_service: Any = None
_engine_pool: EnginePool | None = None
_reviews: dict[str, dict[str, Any]] = {}
_review_tasks: dict[str, asyncio.Task[Any]] = {}
_review_rate_buckets: dict[str, list[float]] = defaultdict(list)


def attach_review_services(play_service: Any, engine_pool: EnginePool | None = None) -> None:
    """Bind ``game_review`` to *play_service* and optional *engine_pool*."""
    global _play_service, _engine_pool
    with _state_lock:
        _play_service = play_service
        _engine_pool = engine_pool


def _get_play_service() -> Any:
    if _play_service is not None:
        return _play_service
    from play_service import play_service as default_svc
    return default_svc


def _get_pool() -> EnginePool:
    if _engine_pool is not None:
        return _engine_pool
    return get_engine_pool()


def reset_review_state() -> None:
    """Clear in-memory review cache, tasks, and rate-limit buckets (for tests)."""
    with _state_lock:
        tasks = list(_review_tasks.values())
        _review_tasks.clear()
        _reviews.clear()
        _review_rate_buckets.clear()
    for task in tasks:
        if not task.done():
            task.cancel()


async def shutdown_review_tasks() -> None:
    """Cancel and await all in-flight review tasks cleanly."""
    with _state_lock:
        tasks = list(_review_tasks.values())
        _review_tasks.clear()
    for task in tasks:
        if not task.done():
            task.cancel()
    if tasks:
        await asyncio.gather(*tasks, return_exceptions=True)


def _normalize_stored_review(match_id: str, raw: Any) -> dict[str, Any] | None:
    if not isinstance(raw, dict):
        return None
    status = raw.get("status")
    if not status:
        return None
    if isinstance(raw.get("payload"), dict):
        merged = dict(raw["payload"])
        merged["status"] = status
        merged["matchId"] = match_id
        return merged
    out = dict(raw)
    out.setdefault("matchId", match_id)
    return out


def _store_get_review(svc: Any, match_id: str) -> dict[str, Any] | None:
    store = getattr(svc, "store", None)
    getter = getattr(store, "get_game_review", None)
    if callable(getter):
        try:
            return _normalize_stored_review(match_id, getter(match_id))
        except Exception as exc:
            logger.debug("store.get_game_review(%s) failed: %s", match_id, exc)
    return None


def _store_save_review(svc: Any, match_id: str, status: str, payload: dict[str, Any]) -> None:
    store = getattr(svc, "store", None)
    saver = getattr(store, "save_game_review", None)
    if callable(saver):
        try:
            saver(match_id, status, payload)
        except Exception as exc:
            logger.warning("store.save_game_review(%s, %s) failed: %s", match_id, status, exc)


def _emit_review_event(svc: Any, event: dict[str, Any]) -> None:
    emitter = getattr(svc, "emit_external_event", None)
    if callable(emitter):
        emitter(event)
        return
    fallback = getattr(svc, "_emit", None)
    if callable(fallback):
        fallback(event)


async def _check_review_rate_limit(client_ip: str) -> bool:
    """Sliding-window 6/min per-IP rate limiter for POST /api/play/match/{id}/review.

    Uses ``runtime_adapter.store.check_rate_limit`` when available so limits
    are shared across workers in Redis and cleared cleanly with ``_rate_buckets``
    in tests; falls back to an in-process sliding window otherwise.
    """
    try:
        import sys
        ra = sys.modules.get("runtime_adapter")
        if ra is not None and hasattr(ra, "store") and hasattr(ra.store, "check_rate_limit"):
            return bool(
                await ra.store.check_rate_limit(
                    client_ip,
                    "/api/play/review",
                    REVIEW_RATE_LIMIT_PER_MIN,
                    REVIEW_RATE_WINDOW_S,
                )
            )
    except Exception:
        pass

    now = time.monotonic()
    cutoff = now - REVIEW_RATE_WINDOW_S
    with _state_lock:
        bucket = _review_rate_buckets[client_ip]
        bucket[:] = [ts for ts in bucket if ts > cutoff]
        if len(bucket) >= REVIEW_RATE_LIMIT_PER_MIN:
            return False
        bucket.append(now)
        return True


def _client_ip_from_request(request: Request) -> str:
    try:
        import sys
        ra = sys.modules.get("runtime_adapter")
        if ra is not None and hasattr(ra, "_client_ip"):
            return str(ra._client_ip(request))
    except Exception:
        pass
    return request.client.host if request.client else "unknown"


async def _run_review_job(
    match_id: str,
    start_fen: str,
    moves: list[dict[str, Any]],
    variant: str,
) -> None:
    """Background coroutine executing the Stockfish review sweep and persisting results."""
    svc = _get_play_service()
    pool = _get_pool()
    total = min(len(moves), REVIEW_MAX_PLIES)
    current_task = asyncio.current_task()

    async def on_progress(completed: int, tot: int) -> None:
        running_snapshot = {
            "status": "running",
            "matchId": match_id,
            "completed": completed,
            "total": tot,
        }
        with _state_lock:
            _reviews[match_id] = running_snapshot
        _emit_review_event(
            svc,
            {
                "type": "match.review.progress",
                "matchId": match_id,
                "completed": completed,
                "total": tot,
            },
        )

    try:
        running_initial = {
            "status": "running",
            "matchId": match_id,
            "completed": 0,
            "total": total,
        }
        await asyncio.to_thread(_store_save_review, svc, match_id, "running", running_initial)
        try:
            async with pool.slot(timeout=20.0):
                result = await run_review_analysis(
                    match_id,
                    start_fen,
                    moves,
                    variant=variant,
                    on_progress=on_progress,
                )
        except EnginePoolBusyError as exc:
            err_payload = {
                "status": "error",
                "matchId": match_id,
                "completed": 0,
                "total": total,
                "error": f"engine pool busy: {exc}",
            }
            await asyncio.to_thread(_store_save_review, svc, match_id, "error", err_payload)
            with _state_lock:
                _reviews[match_id] = err_payload
            _emit_review_event(svc, {"type": "match.review.done", "matchId": match_id, "review": err_payload})
            return

        await asyncio.to_thread(_store_save_review, svc, match_id, "complete", result)
        with _state_lock:
            _reviews[match_id] = result
        _emit_review_event(svc, {"type": "match.review.done", "matchId": match_id, "review": result})
    except asyncio.CancelledError:
        raise
    except Exception as exc:
        logger.exception("Game review failed for match %s", match_id)
        err_payload = {
            "status": "error",
            "matchId": match_id,
            "completed": _reviews.get(match_id, {}).get("completed", 0),
            "total": total,
            "error": str(exc) or "analysis failed",
        }
        await asyncio.to_thread(_store_save_review, svc, match_id, "error", err_payload)
        with _state_lock:
            _reviews[match_id] = err_payload
        _emit_review_event(svc, {"type": "match.review.done", "matchId": match_id, "review": err_payload})
    finally:
        with _state_lock:
            if _review_tasks.get(match_id) is current_task:
                _review_tasks.pop(match_id, None)


# ---------------------------------------------------------------------------
# FastAPI endpoints: POST / GET /api/play/match/{match_id}/review
# ---------------------------------------------------------------------------

@router.post("/match/{match_id}/review")
async def start_match_review(match_id: str, request: Request) -> dict[str, Any]:
    """Start (or return existing) post-game Stockfish 19 computer analysis."""
    client_ip = _client_ip_from_request(request)
    if not await _check_review_rate_limit(client_ip):
        raise HTTPException(status_code=429, detail="review rate limit exceeded")

    svc = _get_play_service()
    match = await asyncio.to_thread(svc.get_match, match_id)
    if match is None:
        raise HTTPException(status_code=404, detail="match not found")
    if match.get("status") != "finished":
        raise HTTPException(status_code=400, detail="computer analysis is only available for finished matches")

    # Idempotency check: return cached or persisted complete/running review immediately.
    with _state_lock:
        cached = _reviews.get(match_id)
        active_task = _review_tasks.get(match_id)
        if cached is not None:
            if cached.get("status") == "complete":
                return dict(cached)
            if cached.get("status") == "running" and active_task is not None and not active_task.done():
                return dict(cached)

    stored = await asyncio.to_thread(_store_get_review, svc, match_id)
    if stored is not None and stored.get("status") == "complete":
        with _state_lock:
            _reviews[match_id] = stored
        return dict(stored)

    moves = await asyncio.to_thread(svc.get_match_moves, match_id)
    start_fen = str(match.get("startFen") or "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1")
    variant = str(match.get("variant") or "standard")
    total = min(len(moves), REVIEW_MAX_PLIES)

    if total == 0:
        empty_result = await run_review_analysis(match_id, start_fen, [], variant=variant)
        with _state_lock:
            _reviews[match_id] = empty_result
        await asyncio.to_thread(_store_save_review, svc, match_id, "complete", empty_result)
        _emit_review_event(svc, {"type": "match.review.done", "matchId": match_id, "review": empty_result})
        return empty_result

    # Fail closed if no real Stockfish binary is available (unless stubbed in tests).
    if not _is_evaluator_stubbed() and not resolve_stockfish_path():
        raise HTTPException(
            status_code=503,
            detail={"code": "engine_unavailable", "message": "Stockfish engine is not available"},
        )

    running_payload = {
        "status": "running",
        "matchId": match_id,
        "completed": 0,
        "total": total,
    }
    with _state_lock:
        # Double-check under lock in case two POSTs raced through the awaits above.
        existing = _reviews.get(match_id)
        existing_task = _review_tasks.get(match_id)
        if existing is not None:
            if existing.get("status") == "complete":
                return dict(existing)
            if existing.get("status") == "running" and existing_task is not None and not existing_task.done():
                return dict(existing)
        _reviews[match_id] = running_payload
        task = asyncio.create_task(
            _run_review_job(match_id, start_fen, list(moves), variant),
            name=f"game-review-{match_id}",
        )
        _review_tasks[match_id] = task

    return dict(running_payload)


@router.get("/match/{match_id}/review")
async def get_match_review(match_id: str) -> dict[str, Any]:
    """Return cached or persisted game review, or ``{"status": "none", "matchId": ...}``."""
    with _state_lock:
        cached = _reviews.get(match_id)
        active_task = _review_tasks.get(match_id)
        if cached is not None:
            if cached.get("status") != "running" or (active_task is not None and not active_task.done()):
                return dict(cached)

    svc = _get_play_service()
    stored = await asyncio.to_thread(_store_get_review, svc, match_id)
    if stored is not None:
        if stored.get("status") == "complete":
            with _state_lock:
                _reviews[match_id] = stored
            return dict(stored)
        if stored.get("status") == "error":
            return dict(stored)
        # Orphaned persisted "running" row with no active task in _review_tasks:
        # treat as stale ("none") so clients do not poll forever after a restart/crash.

    return {"status": "none", "matchId": match_id}
