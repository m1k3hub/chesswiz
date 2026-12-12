"""puzzles — Phase 3 Tactical Puzzles, Glicko-2 Puzzle Ratings, Daily Puzzle,
Puzzle Streak, and Puzzle Storm backend service & FastAPI router.

All chess move legality, checkmate verification, Glicko-2 rating updates,
Daily Puzzle selection, Streak/Storm escalation, and timer enforcement are
100% deterministic code (using ``play_rules`` and ``rating``; zero LLM/Jev calls).

Mounted by ``runtime_adapter.py`` via ``app.include_router(puzzles.router)``
and wired during lifespan startup via ``puzzles.attach_puzzle_services(...)``.
"""

from __future__ import annotations

import asyncio
import hashlib
import hmac
import json
import logging
import os
import random
import re
import threading
import time
import uuid
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from fastapi import APIRouter, Header, HTTPException, Request
from pydantic import BaseModel
from sqlalchemy import create_engine, delete, func, select
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.dialects.sqlite import insert as sqlite_insert
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

import config
import play_rules
from db.models import (
    Base,
    IcsPuzzle,
    IcsPuzzleAttempt,
    IcsPuzzleRun,
)
from db.play_state import PlayStateStore, sync_url

log = logging.getLogger("chesswiz.puzzles")

router = APIRouter(prefix="/api/puzzles", tags=["puzzles"])

_PUZZLE_TABLES = [
    IcsPuzzle.__table__,
    IcsPuzzleAttempt.__table__,
    IcsPuzzleRun.__table__,
]

STORM_BASE_DURATION_SEC = 180
STORM_WRONG_PENALTY_SEC = 10
STORM_COMBO_BONUSES: dict[int, int] = {
    5: 3,
    12: 5,
    20: 7,
    30: 10,
}

VALID_STEP_MODES = frozenset({"rated", "casual", "daily", "streak", "storm"})
VALID_RUN_MODES = frozenset({"streak", "storm"})

_UCI_RE = re.compile(r"^[a-h][1-8][a-h][1-8][qrbn]?$")

THEME_LABELS: dict[str, str] = {
    "mateIn1": "Mate in 1",
    "mateIn2": "Mate in 2",
    "mateIn3": "Mate in 3",
    "mateIn4": "Mate in 4",
    "mateIn5": "Mate in 5",
    "mate": "Checkmate",
    "backRankMate": "Back Rank Mate",
    "smotheredMate": "Smothered Mate",
    "arabianMate": "Arabian Mate",
    "anastasiaMate": "Anastasia's Mate",
    "bodenMate": "Boden's Mate",
    "hookMate": "Hook Mate",
    "fork": "Fork",
    "pin": "Pin",
    "skewer": "Skewer",
    "discoveredAttack": "Discovered Attack",
    "doubleCheck": "Double Check",
    "deflection": "Deflection",
    "attraction": "Attraction",
    "sacrifice": "Sacrifice",
    "hangingPiece": "Hanging Piece",
    "promotion": "Promotion",
    "underPromotion": "Underpromotion",
    "trappedPiece": "Trapped Piece",
    "endgame": "Endgame",
    "opening": "Opening",
    "middlegame": "Middlegame",
    "crushing": "Crushing",
    "advantage": "Advantage",
    "short": "Short Puzzle",
    "long": "Long Puzzle",
    "veryLong": "Very Long Puzzle",
    "oneMove": "One-Move Puzzle",
    "quietMove": "Quiet Move",
    "xRayAttack": "X-Ray Attack",
    "interference": "Interference",
    "clearance": "Clearance",
    "intermezzo": "Intermezzo",
    "zugzwang": "Zugzwang",
    "exposedKing": "Exposed King",
    "kingsideAttack": "Kingside Attack",
    "queensideAttack": "Queenside Attack",
    "rookEndgame": "Rook Endgame",
    "pawnEndgame": "Pawn Endgame",
    "queenEndgame": "Queen Endgame",
    "bishopEndgame": "Bishop Endgame",
    "knightEndgame": "Knight Endgame",
}


def theme_label(theme_id: str) -> str:
    if theme_id in THEME_LABELS:
        return THEME_LABELS[theme_id]
    # Split camelCase nicely for any extra Lichess CC0 theme tags.
    spaced = re.sub(r"([a-z])([A-Z0-9])", r"\1 \2", theme_id)
    return spaced.replace("_", " ").strip().title()


def _now_ms() -> int:
    return int(time.time() * 1000)


def _today_utc() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%d")


def default_seed_path() -> Path:
    """Locate bundled ``puzzles_seed.json`` (works both locally and in Docker containers).

    In production Docker, ``/app/data`` is a mounted volume that can shadow files
    baked into ``/app/data``; ``Dockerfile`` therefore also bakes a copy at
    ``/app/seed/puzzles_seed.json``.
    """
    env_path = os.environ.get("PUZZLES_SEED_PATH", "").strip()
    if env_path:
        return Path(env_path)
    base = Path(__file__).resolve().parent
    candidates = [
        base / "data" / "puzzles_seed.json",
        base / "seed" / "puzzles_seed.json",
    ]
    for cand in candidates:
        if cand.is_file():
            return cand
    return candidates[0]


def _build_puzzle_payload(row: IcsPuzzle) -> dict[str, Any]:
    """Serialize an ``IcsPuzzle`` into ``PuzzlePayload`` WITHOUT leaking solution moves."""
    moves = [m for m in str(row.moves or "").strip().split() if m]
    if len(moves) < 2:
        raise ValueError(f"Puzzle {row.id} has fewer than 2 plies")
    setup_move = moves[0]
    res = play_rules.make_move(str(row.fen), setup_move)
    if not res.legal or not res.fen:
        raise ValueError(f"Puzzle {row.id} has illegal setup move {setup_move}")
    fen_after_setup = res.fen
    fen_parts = fen_after_setup.split()
    to_move = "b" if (len(fen_parts) > 1 and fen_parts[1] == "b") else "w"
    themes = [t for t in str(row.themes or "").strip().split() if t]
    return {
        "id": str(row.id),
        "fen": str(row.fen),
        "setupMove": setup_move,
        "fenAfterSetup": fen_after_setup,
        "toMove": to_move,
        "rating": int(row.rating),
        "themes": themes,
        "solutionPlies": len(moves) - 1,
        "openingTags": str(row.opening_tags) if row.opening_tags else None,
        "gameUrl": str(row.game_url) if row.game_url else None,
    }


@dataclass
class _RunRuntimeState:
    seen_ids: list[str] = field(default_factory=list)
    current_puzzle_id: str | None = None
    current_puzzle_done: bool = False
    combo: int = 0
    bonus_sec: int = 0
    penalty_sec: int = 0


# ---------------------------------------------------------------------------
# PuzzleService
# ---------------------------------------------------------------------------


class PuzzleService:
    """SQLAlchemy-backed puzzle repository, Daily/Streak/Storm engine, and stats."""

    def __init__(
        self,
        *,
        database_url: str = "",
        play_store: PlayStateStore | None = None,
        account_service: Any = None,
    ) -> None:
        self._owns_engine = False
        self.engine = None
        self._session_factory = None
        self.account_service = account_service
        self._run_states: dict[str, _RunRuntimeState] = {}
        self._run_lock = threading.Lock()
        self._configure_engine(database_url=database_url, play_store=play_store)

    def _configure_engine(
        self,
        *,
        database_url: str = "",
        play_store: PlayStateStore | None = None,
    ) -> None:
        if play_store is not None and play_store.enabled and play_store.engine is not None:
            self.engine = play_store.engine
            self._session_factory = play_store.session_factory
            self._owns_engine = False
            if not config.is_production():
                Base.metadata.create_all(self.engine, tables=_PUZZLE_TABLES)
            return

        url = (
            database_url
            or os.environ.get("PLAY_DATABASE_URL", "").strip()
            or os.environ.get("DATABASE_URL", "").strip()
        )
        if url:
            self.engine = create_engine(sync_url(url), pool_pre_ping=True)
            self._owns_engine = True
            if not config.is_production():
                Base.metadata.create_all(self.engine, tables=_PUZZLE_TABLES)
            self._session_factory = sessionmaker(self.engine, expire_on_commit=False)
            return

        # Local dev / unit-test fallback: share account_service's in-memory SQLite engine
        # when available so joins against ics_users work seamlessly!
        if self.account_service is not None and getattr(self.account_service, "engine", None) is not None:
            self.engine = self.account_service.engine
            self._session_factory = getattr(self.account_service, "_session_factory", None) or sessionmaker(
                self.engine, expire_on_commit=False
            )
            self._owns_engine = False
            Base.metadata.create_all(self.engine, tables=_PUZZLE_TABLES)
            return

        self.engine = create_engine(
            "sqlite://",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        self._owns_engine = True
        Base.metadata.create_all(self.engine, tables=_PUZZLE_TABLES)
        self._session_factory = sessionmaker(self.engine, expire_on_commit=False)

    def attach(
        self,
        *,
        play_store: PlayStateStore | None = None,
        account_service: Any = None,
    ) -> None:
        """Bind to the shared PlayStateStore / AccountService engine."""
        if account_service is not None:
            self.account_service = account_service

        target_engine = None
        target_sf = None
        if play_store is not None and play_store.enabled and play_store.engine is not None:
            target_engine = play_store.engine
            target_sf = play_store.session_factory
        elif account_service is not None and getattr(account_service, "engine", None) is not None:
            target_engine = account_service.engine
            target_sf = getattr(account_service, "_session_factory", None) or sessionmaker(
                target_engine, expire_on_commit=False
            )

        if target_engine is not None and target_engine is not self.engine:
            self.close()
            self.engine = target_engine
            self._session_factory = target_sf
            self._owns_engine = False
            if not config.is_production():
                Base.metadata.create_all(self.engine, tables=_PUZZLE_TABLES)
        elif self.engine is None:
            self._configure_engine(play_store=play_store)

    @property
    def enabled(self) -> bool:
        return self._session_factory is not None

    def close(self) -> None:
        with self._run_lock:
            self._run_states.clear()
        if self.engine is not None and self._owns_engine:
            self.engine.dispose()
        self.engine = None
        self._session_factory = None
        self._owns_engine = False

    def reset(self, *, keep_puzzles: bool = False) -> None:
        """Clear puzzle attempts/runs (and optionally puzzles) between tests."""
        with self._run_lock:
            self._run_states.clear()
        if self._session_factory is None:
            return
        with self._session_factory.begin() as session:
            session.execute(delete(IcsPuzzleAttempt))
            session.execute(delete(IcsPuzzleRun))
            if not keep_puzzles:
                session.execute(delete(IcsPuzzle))

    # ---- Seeding ----

    def puzzle_count(self) -> int:
        if self._session_factory is None:
            return 0
        with self._session_factory() as session:
            return int(session.execute(select(func.count()).select_from(IcsPuzzle)).scalar_one())

    def seed_if_empty(self, seed_path: str | Path | None = None) -> int:
        """Populate ``ics_puzzles`` from ``puzzles_seed.json`` when the table is empty."""
        if self._session_factory is None or self.engine is None:
            return 0
        try:
            if self.puzzle_count() > 0:
                return 0
        except Exception as exc:
            log.warning("Could not query ics_puzzles during auto-seed check: %s", exc)
            return 0

        path = Path(seed_path) if seed_path is not None else default_seed_path()
        if not path.is_file():
            log.warning("Puzzle seed file not found at %s; skipping auto-seed", path)
            return 0

        raw_items = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(raw_items, list) or not raw_items:
            return 0

        rows: list[dict[str, Any]] = []
        seen: set[str] = set()
        for item in raw_items:
            if not isinstance(item, dict):
                continue
            pid = str(item.get("id") or "").strip()
            fen = str(item.get("fen") or "").strip()
            moves = " ".join(str(item.get("moves") or "").strip().split())
            if not pid or not fen or len(moves.split()) < 2 or pid in seen:
                continue
            seen.add(pid)
            raw_themes = item.get("themes", "")
            if isinstance(raw_themes, list):
                themes_str = " ".join(str(t).strip() for t in raw_themes if str(t).strip())
            else:
                themes_str = " ".join(str(raw_themes).strip().split())
            rows.append({
                "id": pid[:64],
                "fen": fen,
                "moves": moves,
                "rating": int(item.get("rating", 1500)),
                "rating_deviation": int(item.get("ratingDeviation", item.get("rating_deviation", 75))),
                "popularity": int(item.get("popularity", 90)),
                "nb_plays": int(item.get("nbPlays", item.get("nb_plays", 0))),
                "themes": themes_str,
                "opening_tags": item.get("openingTags") or item.get("opening_tags") or None,
                "game_url": item.get("gameUrl") or item.get("game_url") or None,
                "daily_date": item.get("dailyDate") or item.get("daily_date") or None,
            })

        if not rows:
            return 0

        dialect = self.engine.dialect.name
        table = IcsPuzzle.__table__
        with self.engine.begin() as conn:
            if dialect == "postgresql":
                stmt = pg_insert(table).values(rows).on_conflict_do_nothing(index_elements=["id"])
                conn.execute(stmt)
            elif dialect == "sqlite":
                stmt = sqlite_insert(table).values(rows).on_conflict_do_nothing(index_elements=["id"])
                conn.execute(stmt)
            else:
                with self._session_factory.begin() as session:
                    for r in rows:
                        if session.get(IcsPuzzle, r["id"]) is None:
                            session.add(IcsPuzzle(**r))
        log.info("Auto-seeded %d tactical puzzles from %s", len(rows), path)
        return len(rows)

    # ---- Queries ----

    def list_themes(self) -> dict[str, Any]:
        assert self._session_factory is not None
        with self._session_factory() as session:
            rows = session.execute(select(IcsPuzzle.themes)).scalars().all()
        counts: dict[str, int] = {}
        for raw in rows:
            for token in str(raw or "").split():
                counts[token] = counts.get(token, 0) + 1
        themes = [
            {"id": tid, "label": theme_label(tid), "count": cnt}
            for tid, cnt in sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))
        ]
        return {"themes": themes, "total": len(rows)}

    def get_puzzle(self, puzzle_id: str) -> dict[str, Any] | None:
        if not puzzle_id or len(puzzle_id) > 64:
            return None
        assert self._session_factory is not None
        with self._session_factory() as session:
            row = session.get(IcsPuzzle, puzzle_id)
            if row is None:
                return None
            return _build_puzzle_payload(row)

    def get_hint(self, puzzle_id: str, ply_index: int = 0) -> dict[str, str]:
        if ply_index < 0 or ply_index % 2 != 0:
            raise HTTPException(
                status_code=400,
                detail={"code": "invalid_ply", "message": "plyIndex must be an even non-negative integer"},
            )
        assert self._session_factory is not None
        with self._session_factory() as session:
            row = session.get(IcsPuzzle, puzzle_id)
        if row is None:
            raise HTTPException(
                status_code=404,
                detail={"code": "puzzle_not_found", "message": "Puzzle not found"},
            )
        moves = [m for m in str(row.moves).strip().split() if m]
        solution = moves[1:]
        if ply_index >= len(solution):
            raise HTTPException(
                status_code=400,
                detail={"code": "invalid_ply", "message": "plyIndex is out of range for this puzzle"},
            )
        return {"fromSquare": solution[ply_index][:2]}

    def get_daily_puzzle(self, viewer_id: str | None = None, *, today: str | None = None) -> dict[str, Any]:
        date_str = today or _today_utc()
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            row = session.execute(
                select(IcsPuzzle).where(IcsPuzzle.daily_date == date_str).limit(1)
            ).scalar_one_or_none()
            if row is None:
                # Prefer a balanced daily puzzle in 1100..1950, falling back to any puzzle.
                candidates = session.execute(
                    select(IcsPuzzle)
                    .where((IcsPuzzle.rating >= 1100) & (IcsPuzzle.rating <= 1950))
                    .order_by(IcsPuzzle.id.asc())
                ).scalars().all()
                if not candidates:
                    candidates = session.execute(
                        select(IcsPuzzle).order_by(IcsPuzzle.id.asc())
                    ).scalars().all()
                if not candidates:
                    raise HTTPException(
                        status_code=503,
                        detail={"code": "no_puzzles", "message": "No puzzles available"},
                    )
                digest = int(hashlib.sha256(date_str.encode("utf-8")).hexdigest(), 16)
                row = candidates[digest % len(candidates)]
                row.daily_date = date_str

            already_solved = False
            if viewer_id:
                solved_id = session.execute(
                    select(IcsPuzzleAttempt.id)
                    .where(
                        (IcsPuzzleAttempt.user_id == viewer_id)
                        & (IcsPuzzleAttempt.puzzle_id == row.id)
                        & (IcsPuzzleAttempt.solved == True)  # noqa: E712
                    )
                    .limit(1)
                ).scalar_one_or_none()
                already_solved = solved_id is not None

            payload = _build_puzzle_payload(row)

        return {
            "puzzle": payload,
            "date": date_str,
            "alreadySolved": already_solved,
        }

    def _matches_theme(self, row_themes: str, theme: str | None) -> bool:
        if not theme or theme.lower() == "all":
            return True
        return theme in str(row_themes or "").split()

    def _user_rating_summary(self, user_id: str | None, is_account: bool) -> dict[str, int] | None:
        if not user_id or not is_account or self.account_service is None:
            return None
        if hasattr(self.account_service, "get_puzzle_rating"):
            pr = self.account_service.get_puzzle_rating(user_id)
        else:
            perfs = self.account_service.get_perf_ratings(user_id)
            pr = perfs.get("puzzle", {"rating": 1500, "rd": 350, "games": 0})
        return {
            "rating": int(pr.get("rating", 1500)),
            "rd": int(pr.get("rd", 350)),
            "games": int(pr.get("games", 0)),
        }

    def get_next_puzzle(
        self,
        *,
        viewer_id: str | None = None,
        is_account: bool = False,
        theme: str | None = None,
        min_rating: int | None = None,
        max_rating: int | None = None,
        mode: str = "rated",
        exclude_ids: set[str] | None = None,
    ) -> dict[str, Any]:
        clean_theme = (theme or "").strip() or None
        if clean_theme and clean_theme.lower() == "all":
            clean_theme = None
        if min_rating is not None and max_rating is not None and min_rating > max_rating:
            min_rating, max_rating = max_rating, min_rating

        user_rating = self._user_rating_summary(viewer_id, is_account)
        target_rating = user_rating["rating"] if user_rating is not None else 1350
        excluded = set(exclude_ids or set())

        assert self._session_factory is not None
        with self._session_factory() as session:
            all_rows = session.execute(select(IcsPuzzle)).scalars().all()
            if not all_rows:
                raise HTTPException(
                    status_code=503,
                    detail={"code": "no_puzzles", "message": "No puzzles available"},
                )

            attempted_ids: set[str] = set()
            if viewer_id:
                attempted_ids = set(
                    session.execute(
                        select(IcsPuzzleAttempt.puzzle_id).where(IcsPuzzleAttempt.user_id == viewer_id)
                    ).scalars().all()
                )

        # Filter by theme first.
        theme_rows = [r for r in all_rows if self._matches_theme(str(r.themes), clean_theme)]
        if not theme_rows:
            raise HTTPException(
                status_code=404,
                detail={"code": "no_matching_puzzles", "message": f"No puzzles found for theme '{clean_theme}'"},
            )

        # Explicit rating bounds vs adaptive window around user's puzzle rating.
        if min_rating is not None or max_rating is not None:
            lo = min_rating if min_rating is not None else 0
            hi = max_rating if max_rating is not None else 4000
            ranged = [r for r in theme_rows if lo <= int(r.rating) <= hi]
            if not ranged:
                raise HTTPException(
                    status_code=404,
                    detail={
                        "code": "no_matching_puzzles",
                        "message": f"No puzzles found in rating range {lo}-{hi}",
                    },
                )
            pool = [r for r in ranged if r.id not in excluded and r.id not in attempted_ids]
            if not pool:
                pool = [r for r in ranged if r.id not in excluded]
            if not pool:
                pool = ranged
            chosen = random.choice(pool)
        else:
            # Adaptive rating window widening: +-150 -> +-300 -> +-600 -> all.
            chosen = None
            for spread in (150, 300, 600, 1200, 5000):
                lo, hi = target_rating - spread, target_rating + spread
                band = [r for r in theme_rows if lo <= int(r.rating) <= hi]
                fresh = [r for r in band if r.id not in excluded and r.id not in attempted_ids]
                if fresh:
                    chosen = random.choice(fresh)
                    break
            if chosen is None:
                unexcluded = [r for r in theme_rows if r.id not in excluded]
                chosen = random.choice(unexcluded or theme_rows)

        return {
            "puzzle": _build_puzzle_payload(chosen),
            "userRating": user_rating,
        }

    # ---- Step verification & Glicko-2 updates ----

    def _run_to_dict(self, row: IcsPuzzleRun, state: _RunRuntimeState | None, now_ms: int) -> dict[str, Any]:
        is_storm = str(row.mode) == "storm"
        combo = state.combo if state is not None else 0
        bonus = state.bonus_sec if state is not None else 0
        penalty = state.penalty_sec if state is not None else 0
        duration_sec: int | None = (STORM_BASE_DURATION_SEC + bonus - penalty) if is_storm else None
        remaining_sec: int | None = None
        if is_storm and duration_sec is not None:
            if row.active:
                elapsed_sec = max(0.0, (now_ms - int(row.started_at)) / 1000.0)
                remaining_sec = max(0, int(round(duration_sec - elapsed_sec)))
            else:
                remaining_sec = 0
        return {
            "id": str(row.id),
            "mode": str(row.mode),
            "score": int(row.score),
            "combo": int(combo),
            "bestCombo": int(row.best_combo),
            "solvedCount": int(row.solved_count),
            "mistakes": int(row.mistakes),
            "durationSec": duration_sec,
            "remainingSec": remaining_sec,
            "startedAt": int(row.started_at),
            "finishedAt": int(row.finished_at) if row.finished_at is not None else None,
            "active": bool(row.active),
        }

    def _is_storm_expired(self, row: IcsPuzzleRun, state: _RunRuntimeState, now_ms: int) -> bool:
        if str(row.mode) != "storm":
            return False
        allowed_sec = max(0, STORM_BASE_DURATION_SEC + state.bonus_sec - state.penalty_sec)
        return (now_ms - int(row.started_at)) >= allowed_sec * 1000

    def _get_or_init_run_state(self, run_id: str, row: IcsPuzzleRun) -> _RunRuntimeState:
        with self._run_lock:
            st = self._run_states.get(run_id)
            if st is None:
                st = _RunRuntimeState(combo=0)
                self._run_states[run_id] = st
            return st

    def submit_step(
        self,
        puzzle_id: str,
        *,
        uci: str,
        ply_index: int,
        viewer_id: str,
        is_account: bool,
        mode: str = "rated",
        run_id: str | None = None,
        hint_used: bool = False,
        time_ms: int | None = None,
    ) -> dict[str, Any]:
        norm_mode = (mode or "casual").strip().lower()
        if norm_mode not in VALID_STEP_MODES:
            raise HTTPException(
                status_code=400,
                detail={"code": "invalid_mode", "message": f"Invalid puzzle mode: {mode}"},
            )
        if ply_index < 0 or ply_index % 2 != 0:
            raise HTTPException(
                status_code=400,
                detail={"code": "invalid_ply", "message": "plyIndex must be an even non-negative integer"},
            )
        clean_uci = (uci or "").strip().lower()
        if not _UCI_RE.fullmatch(clean_uci):
            raise HTTPException(
                status_code=400,
                detail={"code": "illegal_move", "message": "Invalid UCI move format"},
            )

        assert self._session_factory is not None
        with self._session_factory() as session:
            puzzle = session.get(IcsPuzzle, puzzle_id)
            if puzzle is None:
                raise HTTPException(
                    status_code=404,
                    detail={"code": "puzzle_not_found", "message": "Puzzle not found"},
                )

        moves = [m for m in str(puzzle.moves).strip().split() if m]
        if len(moves) < 2:
            raise HTTPException(status_code=500, detail={"code": "corrupt_puzzle", "message": "Corrupt puzzle data"})
        solution = moves[1:]
        if ply_index >= len(solution):
            raise HTTPException(
                status_code=400,
                detail={"code": "invalid_ply", "message": "plyIndex out of range"},
            )

        # Replay deterministically from puzzle.fen -> setupMove -> solution[:ply_index].
        cur_fen = str(puzzle.fen)
        setup_res = play_rules.make_move(cur_fen, moves[0])
        if not setup_res.legal or not setup_res.fen:
            raise HTTPException(status_code=500, detail={"code": "corrupt_puzzle", "message": "Corrupt setup move"})
        cur_fen = setup_res.fen
        for prev_uci in solution[:ply_index]:
            prev_res = play_rules.make_move(cur_fen, prev_uci)
            if not prev_res.legal or not prev_res.fen:
                raise HTTPException(status_code=500, detail={"code": "corrupt_puzzle", "message": "Corrupt solution line"})
            cur_fen = prev_res.fen

        # Validate caller's move legality.
        move_res = play_rules.make_move(cur_fen, clean_uci)
        if not move_res.legal or not move_res.fen:
            raise HTTPException(
                status_code=400,
                detail={"code": "illegal_move", "message": f"Illegal move: {clean_uci}"},
            )

        expected_uci = solution[ply_index].lower()
        is_alt_mate = bool(move_res.checkmate)
        is_correct = (clean_uci == expected_uci) or is_alt_mate
        now = _now_ms()

        # Intermediate correct ply (more solver moves remain).
        if is_correct and not is_alt_mate and ply_index < len(solution) - 1:
            reply_uci = solution[ply_index + 1]
            reply_res = play_rules.make_move(move_res.fen, reply_uci)
            if not reply_res.legal or not reply_res.fen:
                raise HTTPException(
                    status_code=500,
                    detail={"code": "corrupt_puzzle", "message": "Corrupt opponent reply"},
                )
            return {
                "correct": True,
                "complete": False,
                "failed": False,
                "replyUci": reply_uci,
                "replySan": reply_res.san,
                "fenAfter": reply_res.fen,
                "nextPlyIndex": ply_index + 2,
            }

        # Terminal ply: either solved (complete=True) or failed (correct=False).
        solved = bool(is_correct)
        rating_change: dict[str, int] | None = None
        rating_before: int | None = None
        rating_after: int | None = None

        # Check idempotency BEFORE inserting attempt: only first attempt on a puzzle
        # for an authenticated account in rated mode (without hints) adjusts Glicko-2.
        should_rate = (
            is_account
            and norm_mode == "rated"
            and not hint_used
            and self.account_service is not None
            and hasattr(self.account_service, "update_puzzle_rating")
        )
        if should_rate:
            with self._session_factory() as session:
                prior = session.execute(
                    select(IcsPuzzleAttempt.id)
                    .where(
                        (IcsPuzzleAttempt.user_id == viewer_id)
                        & (IcsPuzzleAttempt.puzzle_id == puzzle_id)
                    )
                    .limit(1)
                ).scalar_one_or_none()
            if prior is None:
                rc = self.account_service.update_puzzle_rating(
                    viewer_id,
                    puzzle_rating=float(puzzle.rating),
                    puzzle_rd=float(puzzle.rating_deviation),
                    solved=solved,
                    puzzle_id=puzzle_id,
                    recorded_at=now,
                )
                rating_before = int(rc["before"])
                rating_after = int(rc["after"])
                rating_change = {
                    "before": rating_before,
                    "after": rating_after,
                    "delta": int(rc["delta"]),
                }

        # Persist attempt + increment nb_plays + update optional Streak/Storm run.
        run_payload: dict[str, Any] | None = None
        time_bonus_sec: int | None = None
        safe_time_ms = max(0, min(int(time_ms), 86_400_000)) if time_ms is not None else None

        with self._session_factory.begin() as session:
            db_puzzle = session.get(IcsPuzzle, puzzle_id)
            if db_puzzle is not None:
                db_puzzle.nb_plays = int(db_puzzle.nb_plays or 0) + 1

            session.add(IcsPuzzleAttempt(
                user_id=viewer_id,
                puzzle_id=puzzle_id,
                solved=solved,
                rating_before=rating_before,
                rating_after=rating_after,
                mode=norm_mode,
                time_ms=safe_time_ms,
                created_at=now,
            ))

            if run_id:
                run_row = session.get(IcsPuzzleRun, run_id)
                if run_row is None:
                    raise HTTPException(status_code=404, detail={"code": "run_not_found", "message": "Puzzle run not found"})
                if str(run_row.user_id) != viewer_id:
                    raise HTTPException(status_code=403, detail={"code": "forbidden", "message": "Not your puzzle run"})

                st = self._get_or_init_run_state(run_id, run_row)
                with self._run_lock:
                    if run_row.active and self._is_storm_expired(run_row, st, now):
                        run_row.active = False
                        run_row.finished_at = now
                    elif run_row.active:
                        # Prevent double-counting the same puzzle in a run.
                        already_done = st.current_puzzle_done and st.current_puzzle_id == puzzle_id
                        if not already_done:
                            st.current_puzzle_id = puzzle_id
                            st.current_puzzle_done = True
                            if solved:
                                run_row.solved_count = int(run_row.solved_count) + 1
                                run_row.score = int(run_row.solved_count)
                                st.combo += 1
                                if st.combo > int(run_row.best_combo):
                                    run_row.best_combo = st.combo
                                if str(run_row.mode) == "storm":
                                    bonus = STORM_COMBO_BONUSES.get(st.combo, 0)
                                    if bonus > 0:
                                        st.bonus_sec += bonus
                                        time_bonus_sec = bonus
                            else:
                                run_row.mistakes = int(run_row.mistakes) + 1
                                st.combo = 0
                                if str(run_row.mode) == "streak":
                                    run_row.active = False
                                    run_row.finished_at = now
                                    run_row.score = int(run_row.solved_count)
                                elif str(run_row.mode) == "storm":
                                    st.penalty_sec += STORM_WRONG_PENALTY_SEC
                                    time_bonus_sec = -STORM_WRONG_PENALTY_SEC
                                    if self._is_storm_expired(run_row, st, now):
                                        run_row.active = False
                                        run_row.finished_at = now
                    run_payload = self._run_to_dict(run_row, st, now)

        if solved:
            resp: dict[str, Any] = {
                "correct": True,
                "complete": True,
                "failed": False,
                "replyUci": None,
                "replySan": None,
                "fenAfter": move_res.fen,
                "nextPlyIndex": len(solution),
                "solution": solution,
            }
        else:
            resp = {
                "correct": False,
                "complete": False,
                "failed": True,
                "replyUci": None,
                "replySan": None,
                "fenAfter": None,
                "nextPlyIndex": ply_index,
                "expectedUci": expected_uci,
                "solution": solution,
            }

        if rating_change is not None:
            resp["ratingChange"] = rating_change
        if run_payload is not None:
            resp["run"] = run_payload
        if time_bonus_sec is not None:
            resp["timeBonusSec"] = time_bonus_sec
        return resp

    # ---- Streak & Storm Runs ----

    def _pick_run_puzzle(self, session, solved_count: int, seen_ids: set[str]) -> IcsPuzzle | None:
        """Select the next escalating unseen puzzle for a Streak/Storm run."""
        # Start around 950..1050 and climb +75 per solve up to ~2450.
        target = min(2450, 950 + int(solved_count) * 75)
        all_rows = session.execute(select(IcsPuzzle)).scalars().all()
        unseen = [r for r in all_rows if r.id not in seen_ids]
        if not unseen:
            return None
        for spread in (120, 220, 400, 800, 5000):
            lo, hi = target - spread, target + spread
            band = [r for r in unseen if lo <= int(r.rating) <= hi]
            if band:
                return random.choice(band)
        return random.choice(unseen)

    def start_run(self, *, viewer_id: str, mode: str) -> dict[str, Any]:
        norm_mode = (mode or "").strip().lower()
        if norm_mode not in VALID_RUN_MODES:
            raise HTTPException(
                status_code=400,
                detail={"code": "invalid_run_mode", "message": "Mode must be 'streak' or 'storm'"},
            )

        now = _now_ms()
        run_id = f"run-{uuid.uuid4().hex[:16]}"
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            puzzle = self._pick_run_puzzle(session, solved_count=0, seen_ids=set())
            if puzzle is None:
                raise HTTPException(
                    status_code=503,
                    detail={"code": "no_puzzles", "message": "No puzzles available"},
                )
            run_row = IcsPuzzleRun(
                id=run_id,
                user_id=viewer_id,
                mode=norm_mode,
                score=0,
                best_combo=0,
                solved_count=0,
                mistakes=0,
                started_at=now,
                finished_at=None,
                active=True,
            )
            session.add(run_row)
            puzzle_payload = _build_puzzle_payload(puzzle)

        st = _RunRuntimeState(
            seen_ids=[puzzle_payload["id"]],
            current_puzzle_id=puzzle_payload["id"],
            current_puzzle_done=False,
            combo=0,
            bonus_sec=0,
            penalty_sec=0,
        )
        with self._run_lock:
            self._run_states[run_id] = st
            run_dict = self._run_to_dict(run_row, st, now)

        return {"run": run_dict, "puzzle": puzzle_payload}

    def next_run_puzzle(self, run_id: str, *, viewer_id: str) -> dict[str, Any]:
        now = _now_ms()
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            run_row = session.get(IcsPuzzleRun, run_id)
            if run_row is None:
                raise HTTPException(status_code=404, detail={"code": "run_not_found", "message": "Puzzle run not found"})
            if str(run_row.user_id) != viewer_id:
                raise HTTPException(status_code=403, detail={"code": "forbidden", "message": "Not your puzzle run"})

            st = self._get_or_init_run_state(run_id, run_row)
            with self._run_lock:
                if run_row.active and self._is_storm_expired(run_row, st, now):
                    run_row.active = False
                    run_row.finished_at = now
                if not run_row.active:
                    return {
                        "run": self._run_to_dict(run_row, st, now),
                        "puzzle": None,
                        "finished": True,
                    }

                next_puz = self._pick_run_puzzle(
                    session,
                    solved_count=int(run_row.solved_count),
                    seen_ids=set(st.seen_ids),
                )
                if next_puz is None:
                    run_row.active = False
                    run_row.finished_at = now
                    return {
                        "run": self._run_to_dict(run_row, st, now),
                        "puzzle": None,
                        "finished": True,
                    }

                puzzle_payload = _build_puzzle_payload(next_puz)
                st.seen_ids.append(puzzle_payload["id"])
                st.current_puzzle_id = puzzle_payload["id"]
                st.current_puzzle_done = False
                run_dict = self._run_to_dict(run_row, st, now)

        return {"run": run_dict, "puzzle": puzzle_payload, "finished": False}

    def finish_run(self, run_id: str, *, viewer_id: str) -> dict[str, Any]:
        now = _now_ms()
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            run_row = session.get(IcsPuzzleRun, run_id)
            if run_row is None:
                raise HTTPException(status_code=404, detail={"code": "run_not_found", "message": "Puzzle run not found"})
            if str(run_row.user_id) != viewer_id:
                raise HTTPException(status_code=403, detail={"code": "forbidden", "message": "Not your puzzle run"})

            st = self._get_or_init_run_state(run_id, run_row)
            with self._run_lock:
                if run_row.active:
                    run_row.active = False
                    run_row.finished_at = now
                elif run_row.finished_at is None:
                    run_row.finished_at = now
                run_dict = self._run_to_dict(run_row, st, now)

            session.flush()
            best = session.execute(
                select(func.max(IcsPuzzleRun.score)).where(
                    (IcsPuzzleRun.user_id == viewer_id) & (IcsPuzzleRun.mode == run_row.mode)
                )
            ).scalar_one_or_none()
            personal_best = int(best) if best is not None else int(run_row.score)

        return {"run": run_dict, "personalBest": personal_best}

    def get_run_leaderboard(self, *, mode: str, limit: int = 20) -> dict[str, Any]:
        norm_mode = (mode or "").strip().lower()
        if norm_mode not in VALID_RUN_MODES:
            raise HTTPException(
                status_code=400,
                detail={"code": "invalid_run_mode", "message": "Mode must be 'streak' or 'storm'"},
            )
        cap = max(1, min(int(limit), 100))
        assert self._session_factory is not None
        with self._session_factory() as session:
            rows = session.execute(
                select(IcsPuzzleRun)
                .where(
                    (IcsPuzzleRun.mode == norm_mode)
                    & (IcsPuzzleRun.active == False)  # noqa: E712
                    & (IcsPuzzleRun.score > 0)
                )
                .order_by(
                    IcsPuzzleRun.score.desc(),
                    IcsPuzzleRun.best_combo.desc(),
                    IcsPuzzleRun.solved_count.desc(),
                    IcsPuzzleRun.finished_at.asc(),
                )
            ).scalars().all()

        # Resolve registered account usernames via AccountService (best run per registered user).
        user_ids = [str(r.user_id) for r in rows]
        username_map: dict[str, str] = {}
        if self.account_service is not None:
            if hasattr(self.account_service, "get_usernames_by_ids"):
                username_map = self.account_service.get_usernames_by_ids(user_ids)
            else:
                for uid in dict.fromkeys(user_ids):
                    u = self.account_service.get_user_by_id(uid)
                    if isinstance(u, dict) and u.get("username"):
                        username_map[uid] = str(u["username"])

        entries: list[dict[str, Any]] = []
        seen_users: set[str] = set()
        for row in rows:
            uid = str(row.user_id)
            if uid in seen_users:
                continue
            uname = username_map.get(uid)
            if not uname:
                # Only registered accounts appear on the public leaderboard.
                continue
            seen_users.add(uid)
            entries.append({
                "rank": len(entries) + 1,
                "userId": uid,
                "username": uname,
                "score": int(row.score),
                "bestCombo": int(row.best_combo),
                "solvedCount": int(row.solved_count),
                "finishedAt": int(row.finished_at or row.started_at),
            })
            if len(entries) >= cap:
                break

        return {"mode": norm_mode, "entries": entries}

    # ---- Dashboard ----

    def get_dashboard(self, *, viewer_id: str | None, is_account: bool) -> dict[str, Any]:
        rating_summary = {
            "rating": 1500,
            "rd": 350,
            "games": 0,
            "wins": 0,
            "losses": 0,
            "provisional": True,
        }
        if viewer_id and is_account and self.account_service is not None:
            if hasattr(self.account_service, "get_puzzle_rating"):
                pr = self.account_service.get_puzzle_rating(viewer_id)
            else:
                pr = self.account_service.get_perf_ratings(viewer_id).get("puzzle", {})
            if isinstance(pr, dict):
                games = int(pr.get("games", 0))
                rating_summary = {
                    "rating": int(pr.get("rating", 1500)),
                    "rd": int(pr.get("rd", 350)),
                    "games": games,
                    "wins": int(pr.get("wins", 0)),
                    "losses": int(pr.get("losses", 0)),
                    "provisional": bool(pr.get("provisional", games < 5)),
                }

        if not viewer_id:
            return {
                "rating": rating_summary,
                "recent": [],
                "byTheme": [],
                "bestStreak": 0,
                "bestStorm": 0,
            }

        assert self._session_factory is not None
        with self._session_factory() as session:
            attempt_rows = session.execute(
                select(IcsPuzzleAttempt, IcsPuzzle.rating, IcsPuzzle.themes)
                .join(IcsPuzzle, IcsPuzzle.id == IcsPuzzleAttempt.puzzle_id)
                .where(IcsPuzzleAttempt.user_id == viewer_id)
                .order_by(IcsPuzzleAttempt.created_at.desc(), IcsPuzzleAttempt.id.desc())
            ).all()

            best_streak = session.execute(
                select(func.max(IcsPuzzleRun.score)).where(
                    (IcsPuzzleRun.user_id == viewer_id) & (IcsPuzzleRun.mode == "streak")
                )
            ).scalar_one_or_none()
            best_storm = session.execute(
                select(func.max(IcsPuzzleRun.score)).where(
                    (IcsPuzzleRun.user_id == viewer_id) & (IcsPuzzleRun.mode == "storm")
                )
            ).scalar_one_or_none()

        recent: list[dict[str, Any]] = []
        theme_stats: dict[str, list[int]] = {}  # theme -> [solved, failed]
        for att, p_rating, p_themes in attempt_rows:
            themes_list = [t for t in str(p_themes or "").split() if t]
            if len(recent) < 25:
                delta: int | None = None
                if att.rating_before is not None and att.rating_after is not None:
                    delta = int(att.rating_after) - int(att.rating_before)
                recent.append({
                    "puzzleId": str(att.puzzle_id),
                    "solved": bool(att.solved),
                    "rating": int(p_rating),
                    "ratingDelta": delta,
                    "themes": themes_list,
                    "mode": str(att.mode),
                    "createdAt": int(att.created_at),
                })
            for t in themes_list:
                bucket = theme_stats.setdefault(t, [0, 0])
                if att.solved:
                    bucket[0] += 1
                else:
                    bucket[1] += 1

        by_theme = [
            {
                "theme": t,
                "solved": s,
                "failed": f,
                "pct": int(round(100.0 * s / (s + f))) if (s + f) > 0 else 0,
            }
            for t, (s, f) in sorted(
                theme_stats.items(),
                key=lambda kv: (-(kv[1][0] + kv[1][1]), kv[0]),
            )
        ]

        return {
            "rating": rating_summary,
            "recent": recent,
            "byTheme": by_theme,
            "bestStreak": int(best_streak) if best_streak is not None else 0,
            "bestStorm": int(best_storm) if best_storm is not None else 0,
        }


# Module singleton — wired during runtime_adapter lifespan startup.
puzzle_service = PuzzleService()


def attach_puzzle_services(
    *,
    play_store: PlayStateStore | None = None,
    account_service: Any = None,
    seed_if_empty: bool = True,
    seed_path: str | Path | None = None,
) -> int:
    """Attach shared DB/account services to ``puzzle_service`` and optionally auto-seed."""
    puzzle_service.attach(play_store=play_store, account_service=account_service)
    if seed_if_empty:
        return puzzle_service.seed_if_empty(seed_path=seed_path)
    return 0


def reset_puzzle_services(*, keep_puzzles: bool = False) -> None:
    puzzle_service.reset(keep_puzzles=keep_puzzles)


# ---------------------------------------------------------------------------
# Request authentication & CSRF resolution
# ---------------------------------------------------------------------------


def _verify_cookie_csrf_if_needed(request: Request, expected_csrf: str | None) -> None:
    """Enforce double-submit CSRF on cookie-authenticated POSTs even when router is mounted standalone."""
    if getattr(request.state, "user", None) is not None:
        # runtime_adapter's middleware already enforced CSRF on cookie-backed mutating requests.
        return
    csrf_cookie = (request.cookies.get("cw_csrf") or "").strip()
    csrf_header = (request.headers.get("x-cw-csrf") or "").strip()
    if not csrf_cookie or not csrf_header or not hmac.compare_digest(csrf_cookie, csrf_header):
        raise HTTPException(
            status_code=403,
            detail={"code": "csrf_failed", "message": "Invalid or missing CSRF token"},
        )
    if expected_csrf and not hmac.compare_digest(csrf_header, expected_csrf):
        raise HTTPException(
            status_code=403,
            detail={"code": "csrf_failed", "message": "Invalid or missing CSRF token"},
        )


async def _resolve_viewer(
    request: Request,
    authorization: str | None,
    *,
    require_csrf: bool = False,
) -> tuple[str | None, bool]:
    """Resolve ``(viewer_id, is_account)`` from Bearer, ``cw_session`` cookie, or ``X-Play-Guest-Token``."""
    # 1. Middleware-populated account/OIDC user
    state_user = getattr(request.state, "user", None)
    if isinstance(state_user, dict) and not state_user.get("isGuest"):
        uid = str(state_user.get("id") or state_user.get("sub") or "")
        if uid:
            return uid, True

    # 2. Explicit Bearer token
    if authorization:
        import sys
        ra = sys.modules.get("runtime_adapter")
        auth_bearer = getattr(ra, "_authenticate_bearer", None) if ra is not None else None
        if callable(auth_bearer):
            try:
                payload = await auth_bearer(authorization)
            except Exception:
                payload = None
            if isinstance(payload, dict) and not payload.get("isGuest"):
                uid = str(payload.get("sub") or payload.get("id") or "")
                if uid:
                    return uid, True

    # 3. First-party cw_session cookie
    raw_session = (request.cookies.get("cw_session") or "").strip()
    acct_svc = puzzle_service.account_service
    if raw_session and acct_svc is not None and hasattr(acct_svc, "get_session"):
        resolved = await asyncio.to_thread(acct_svc.get_session, raw_session)
        if resolved is not None:
            user_obj, csrf_token, _ = resolved
            if require_csrf:
                _verify_cookie_csrf_if_needed(request, csrf_token)
            uid = str(user_obj.get("id") or "")
            if uid:
                return uid, True

    # 4. Signed guest token (X-Play-Guest-Token)
    guest_hdr = (request.headers.get("x-play-guest-token") or "").strip()
    if guest_hdr:
        try:
            import play_routes
            guest_id = play_routes.verify_guest_token(guest_hdr)
            if guest_id:
                return guest_id, False
        except Exception:
            pass

    return None, False


def _fallback_anon_id(request: Request) -> str:
    host = request.client.host if request.client else "local"
    digest = hashlib.sha256(f"anon:{host}".encode("utf-8")).hexdigest()[:12]
    return f"anon-{digest}"


# ---------------------------------------------------------------------------
# Pydantic request bodies
# ---------------------------------------------------------------------------


class StartRunPayload(BaseModel):
    mode: str


class PuzzleStepPayload(BaseModel):
    uci: str
    plyIndex: int
    mode: str = "rated"
    runId: str | None = None
    hintUsed: bool = False
    timeMs: int | None = None


# ---------------------------------------------------------------------------
# FastAPI routes — STATIC paths strictly BEFORE /{puzzleId}!
# ---------------------------------------------------------------------------


@router.get("/themes")
async def get_puzzle_themes() -> dict[str, Any]:
    return await asyncio.to_thread(puzzle_service.list_themes)


@router.get("/daily")
async def get_daily_puzzle(
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    viewer_id, _ = await _resolve_viewer(request, authorization, require_csrf=False)
    return await asyncio.to_thread(puzzle_service.get_daily_puzzle, viewer_id)


@router.get("/next")
async def get_next_puzzle(
    request: Request,
    theme: str | None = None,
    minRating: int | None = None,
    maxRating: int | None = None,
    mode: str = "rated",
    exclude: str | None = None,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    viewer_id, is_account = await _resolve_viewer(request, authorization, require_csrf=False)
    exclude_ids = {s.strip() for s in (exclude or "").split(",") if s.strip()}
    return await asyncio.to_thread(
        puzzle_service.get_next_puzzle,
        viewer_id=viewer_id,
        is_account=is_account,
        theme=theme,
        min_rating=minRating,
        max_rating=maxRating,
        mode=mode,
        exclude_ids=exclude_ids,
    )


@router.get("/dashboard")
async def get_puzzle_dashboard(
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    viewer_id, is_account = await _resolve_viewer(request, authorization, require_csrf=False)
    return await asyncio.to_thread(
        puzzle_service.get_dashboard,
        viewer_id=viewer_id,
        is_account=is_account,
    )


@router.get("/runs/leaderboard")
async def get_puzzle_runs_leaderboard(
    mode: str = "streak",
    limit: int = 20,
) -> dict[str, Any]:
    return await asyncio.to_thread(puzzle_service.get_run_leaderboard, mode=mode, limit=limit)


@router.post("/runs")
async def start_puzzle_run(
    body: StartRunPayload,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    viewer_id, _ = await _resolve_viewer(request, authorization, require_csrf=True)
    effective_id = viewer_id or _fallback_anon_id(request)
    return await asyncio.to_thread(puzzle_service.start_run, viewer_id=effective_id, mode=body.mode)


@router.post("/runs/{runId}/next")
async def next_puzzle_in_run(
    runId: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    viewer_id, _ = await _resolve_viewer(request, authorization, require_csrf=True)
    effective_id = viewer_id or _fallback_anon_id(request)
    return await asyncio.to_thread(puzzle_service.next_run_puzzle, runId, viewer_id=effective_id)


@router.post("/runs/{runId}/finish")
async def finish_puzzle_run(
    runId: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    viewer_id, _ = await _resolve_viewer(request, authorization, require_csrf=True)
    effective_id = viewer_id or _fallback_anon_id(request)
    return await asyncio.to_thread(puzzle_service.finish_run, runId, viewer_id=effective_id)


@router.get("/{puzzleId}")
async def get_puzzle_by_id(puzzleId: str) -> dict[str, Any]:
    payload = await asyncio.to_thread(puzzle_service.get_puzzle, puzzleId)
    if payload is None:
        raise HTTPException(
            status_code=404,
            detail={"code": "puzzle_not_found", "message": "Puzzle not found"},
        )
    return {"puzzle": payload}


@router.get("/{puzzleId}/hint")
async def get_puzzle_hint(puzzleId: str, plyIndex: int = 0) -> dict[str, str]:
    return await asyncio.to_thread(puzzle_service.get_hint, puzzleId, plyIndex)


@router.post("/{puzzleId}/step")
async def submit_puzzle_step(
    puzzleId: str,
    body: PuzzleStepPayload,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    viewer_id, is_account = await _resolve_viewer(request, authorization, require_csrf=True)
    effective_id = viewer_id or _fallback_anon_id(request)
    return await asyncio.to_thread(
        puzzle_service.submit_step,
        puzzleId,
        uci=body.uci,
        ply_index=body.plyIndex,
        viewer_id=effective_id,
        is_account=is_account,
        mode=body.mode,
        run_id=body.runId,
        hint_used=body.hintUsed,
        time_ms=body.timeMs,
    )
