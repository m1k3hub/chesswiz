"""tournaments — Phase 4 Arena & Swiss Tournaments for Chesswiz ICS.

Implements:
  - Arena tournaments: continuous auto-pairing of idle players (avoiding immediate
    repeat opponents when >= 3 players are active), timed expiry auto-finish,
    Berserk (+1 bonus on win with >= 7 plies), and Lichess Fire Streaks
    (2 consecutive wins lights fire: win=4 [+1 berserk=5], draw=2; loss resets).
  - Swiss tournaments: FIDE Dutch pairings via the compiled Apache-2.0
    `bbpPairings` binary (`--dutch <trf16> -p`) with a deterministic Python Dutch
    Swiss fallback (score-group pairing, no repeat opponents, color balance,
    pairing-allocated bye = +1.0 pt), exact Buchholz & Sonneborn-Berger tiebreaks,
    and automatic next-round progression when all round games finish (plus creator
    `POST /next-round`).

All chess variant rules, pairings, tiebreaks, and Berserk clock math remain
strictly deterministic code / native binaries (no LLM/Jev calls).
"""

from __future__ import annotations

import asyncio
import hmac
import json
import logging
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from typing import Any, Callable
import uuid

from fastapi import APIRouter, Header, HTTPException, Query, Request
from pydantic import BaseModel, Field
from sqlalchemy import create_engine, delete, select
from sqlalchemy.orm import Session, sessionmaker

import config
from db.models import Base, IcsTournament, IcsTournamentPairing, IcsTournamentPlayer
import play_rules
import rating

log = logging.getLogger("chesswiz.tournaments")

router = APIRouter(prefix="/api/tournaments", tags=["tournaments"])

_REPO_ROOT = Path(__file__).resolve().parent.parent
_VALID_SYSTEMS = frozenset({"arena", "swiss"})
_VALID_STATUSES = frozenset({"created", "started", "finished"})
_MIN_BERSERK_PLIES = 7
_BBP_TIMEOUT_SECONDS = 5


def _now_ms() -> int:
    return int(time.time() * 1000)


def _new_id() -> str:
    return uuid.uuid4().hex


def _find_bbp_pairings_binary() -> str | None:
    """Locate the compiled Apache-2.0 bbpPairings executable if installed."""
    candidates: list[str] = []
    for env_key in ("BBP_PAIRINGS_PATH", "SCIDB_BBP_PAIRINGS"):
        val = (os.environ.get(env_key) or "").strip()
        if val:
            candidates.append(val)
    candidates.extend([
        "/opt/chesswiz/bin/bbpPairings",
        str(_REPO_ROOT / "engines" / "bbpPairings" / "bbpPairings.exe"),
        str(_REPO_ROOT / "engines" / "bbpPairings" / "bbpPairings"),
    ])
    which = shutil.which("bbpPairings")
    if which:
        candidates.append(which)
    for path in candidates:
        if path and os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    return None


def _scharnagl_chess960_fen(idn: int | None = None) -> str:
    """Deterministic Scharnagl Chess960 start FEN generator (IDN 1..960, 518=standard)."""
    import random

    n = (int(idn) - 1) if idn is not None else random.randint(0, 959)
    n = max(0, min(959, n))
    rank = [None] * 8  # type: list[str | None]
    n2, b1 = divmod(n, 4)
    rank[2 * b1 + 1] = "b"
    n3, b2 = divmod(n2, 4)
    rank[2 * b2] = "b"
    n4, q = divmod(n3, 6)
    empty = [i for i, v in enumerate(rank) if v is None]
    rank[empty[q]] = "q"
    knights_table = [
        (0, 1), (0, 2), (0, 3), (0, 4),
        (1, 2), (1, 3), (1, 4),
        (2, 3), (2, 4),
        (3, 4),
    ]
    k1, k2 = knights_table[n4]
    empty = [i for i, v in enumerate(rank) if v is None]
    rank[empty[k1]] = "n"
    rank[empty[k2]] = "n"
    empty = [i for i, v in enumerate(rank) if v is None]
    rank[empty[0]] = "r"
    rank[empty[1]] = "k"
    rank[empty[2]] = "r"
    black_rank = "".join(rank)  # type: ignore[arg-type]
    white_rank = black_rank.upper()
    return f"{black_rank}/pppppppp/8/8/8/8/PPPPPPPP/{white_rank} w KQkq - 0 1"


# ---------------------------------------------------------------------------
# Swiss Pairing Engine: bbpPairings TRF-16 + deterministic Python Dutch fallback
# ---------------------------------------------------------------------------


def build_trf16(
    tournament_name: str,
    nb_rounds: int,
    players_ordered: list[IcsTournamentPlayer],
    pairings: list[IcsTournamentPairing],
    completed_rounds: int,
    next_round: int,
) -> tuple[str, dict[int, str]]:
    """Build a strict TRF-16 file accepted by bbpPairings v6.0.0 `--dutch`."""
    num_by_uid: dict[str, int] = {}
    uid_by_num: dict[int, str] = {}
    for idx, p in enumerate(players_ordered, start=1):
        num_by_uid[str(p.user_id)] = idx
        uid_by_num[idx] = str(p.user_id)

    # Index pairings by (round_number, user_id) -> (opp_num, color_char, code, pts_2x)
    round_entries: dict[tuple[int, str], tuple[int, str, str, int]] = {}
    for pr in pairings:
        rno = int(pr.round_number)
        if rno < 1 or rno > completed_rounds:
            continue
        w_id = str(pr.white_id)
        b_id = str(pr.black_id) if pr.black_id else None
        res = pr.result
        if b_id is None:
            # Pairing-allocated bye = 1.0 pt ('U')
            round_entries[(rno, w_id)] = (0, "-", "U", 2)
            continue
        w_no = num_by_uid.get(w_id, 0)
        b_no = num_by_uid.get(b_id, 0)
        if res == "1-0":
            round_entries[(rno, w_id)] = (b_no, "w", "1", 2)
            round_entries[(rno, b_id)] = (w_no, "b", "0", 0)
        elif res == "0-1":
            round_entries[(rno, w_id)] = (b_no, "w", "0", 0)
            round_entries[(rno, b_id)] = (w_no, "b", "1", 2)
        elif res == "1/2-1/2":
            round_entries[(rno, w_id)] = (b_no, "w", "=", 1)
            round_entries[(rno, b_id)] = (w_no, "b", "=", 1)
        else:
            # Aborted or unplayed game: treat as zero-point unplayed
            round_entries[(rno, w_id)] = (0, "-", "Z", 0)
            round_entries[(rno, b_id)] = (0, "-", "Z", 0)

    safe_name = " ".join(str(tournament_name or "Swiss Tournament").split())[:80]
    lines: list[str] = [
        f"012 {safe_name}",
        "042 2026-01-01",
        "052 2026-01-01",
        f"062 {len(players_ordered)}",
        f"072 {len(players_ordered)}",
        "092 Individual: Swiss-System",
        "102 Chesswiz",
        "112",
        "122 Standard",
        f"XXR {max(int(nb_rounds), next_round)}",
        "XXC white1",
    ]

    for rank_idx, p in enumerate(players_ordered, start=1):
        uid = str(p.user_id)
        no = num_by_uid[uid]
        name_field = "".join(ch if 32 <= ord(ch) < 127 else " " for ch in str(p.username or uid))[:33]
        rat = max(0, min(9999, int(p.rating or 1500)))
        score_2x = 0
        cols: list[str] = []
        for rno in range(1, completed_rounds + 1):
            entry = round_entries.get((rno, uid))
            if entry is None:
                cols.append("  0000 - Z")
            else:
                opp_no, col_c, code_c, pts2 = entry
                score_2x += pts2
                if opp_no == 0:
                    cols.append(f"  0000 {col_c} {code_c}")
                else:
                    cols.append(f"  {opp_no:4d} {col_c} {code_c}")
        if bool(p.withdrawn):
            cols.append("  0000 - Z")
        score_val = score_2x / 2.0
        prefix = (
            f"001 {no:4d} {' ':1s}{' ':3s} {name_field:<33s} "
            f"{rat:4d} {' ':3s} {'':>11s} {'':<10s} {score_val:4.1f} {rank_idx:4d}"
        )
        lines.append(prefix + "".join(cols))

    return "\n".join(lines) + "\n", uid_by_num


def pair_swiss_with_bbp(
    tournament_name: str,
    nb_rounds: int,
    players_ordered: list[IcsTournamentPlayer],
    pairings: list[IcsTournamentPairing],
    completed_rounds: int,
    next_round: int,
    *,
    binary_path: str | None = None,
) -> list[tuple[str, str | None]] | None:
    """Invoke bbpPairings (`--dutch <trf> -p`) and return `[(white_id, black_id_or_None), ...]`.

    Returns ``None`` if the binary is missing or cannot pair the round, so the
    caller can cleanly fall back to the deterministic Python Dutch Swiss engine.
    """
    exe = binary_path or _find_bbp_pairings_binary()
    if not exe:
        return None
    eligible_ids = {str(p.user_id) for p in players_ordered if not p.withdrawn}
    if len(eligible_ids) < 2:
        return None

    trf_text, uid_by_num = build_trf16(
        tournament_name, nb_rounds, players_ordered, pairings, completed_rounds, next_round
    )
    tmp_path: str | None = None
    try:
        with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=".trf", delete=False) as tf:
            tf.write(trf_text)
            tmp_path = tf.name
        proc = subprocess.run(
            [exe, "--dutch", tmp_path, "-p"],
            capture_output=True,
            text=True,
            timeout=_BBP_TIMEOUT_SECONDS,
            check=False,
        )
        if proc.returncode != 0:
            log.debug("bbpPairings returned %s: %s", proc.returncode, proc.stderr.strip())
            return None
        raw_lines = [ln.strip() for ln in proc.stdout.strip().splitlines() if ln.strip()]
        if not raw_lines or not raw_lines[0].isdigit():
            return None
        count = int(raw_lines[0])
        if count < 1 or len(raw_lines) != count + 1:
            return None
        seen: set[str] = set()
        out: list[tuple[str, str | None]] = []
        for ln in raw_lines[1:]:
            parts = ln.split()
            if len(parts) != 2 or not parts[0].isdigit() or not parts[1].isdigit():
                return None
            w_no, b_no = int(parts[0]), int(parts[1])
            if w_no == 0 or w_no == b_no:
                return None
            w_id = uid_by_num.get(w_no)
            if not w_id or w_id not in eligible_ids or w_id in seen:
                return None
            seen.add(w_id)
            if b_no == 0:
                out.append((w_id, None))
            else:
                b_id = uid_by_num.get(b_no)
                if not b_id or b_id not in eligible_ids or b_id in seen:
                    return None
                seen.add(b_id)
                out.append((w_id, b_id))
        if seen != eligible_ids:
            return None
        return out
    except Exception as exc:
        log.debug("bbpPairings invocation failed: %s", exc)
        return None
    finally:
        if tmp_path:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass


def pair_swiss_python_dutch(
    players: list[IcsTournamentPlayer],
    pairings: list[IcsTournamentPairing],
) -> list[tuple[str, str | None]]:
    """Deterministic Python Dutch Swiss pairing fallback.

    Enforces:
      - Score-group ordering (`-score`, `-rating`, `joined_at`, `user_id`),
      - Odd-player pairing-allocated bye to lowest-ranked player without a prior bye,
      - Zero repeat opponents whenever any repeat-free perfect matching exists,
      - Color balancing (`whites - blacks` & alternating from last game).
    """
    active = [p for p in players if not p.withdrawn]
    if not active:
        return []
    if len(active) == 1:
        return [(str(active[0].user_id), None)]

    played: dict[str, set[str]] = {str(p.user_id): set() for p in active}
    had_bye: set[str] = set()
    color_bal: dict[str, int] = {str(p.user_id): 0 for p in active}
    last_color: dict[str, str | None] = {str(p.user_id): None for p in active}

    for pr in sorted(pairings, key=lambda x: (int(x.round_number), int(x.created_at))):
        w_id = str(pr.white_id)
        b_id = str(pr.black_id) if pr.black_id else None
        if b_id is None:
            had_bye.add(w_id)
            continue
        if w_id in played:
            played[w_id].add(b_id)
            color_bal[w_id] += 1
            last_color[w_id] = "w"
        if b_id in played:
            played[b_id].add(w_id)
            color_bal[b_id] -= 1
            last_color[b_id] = "b"

    ordered = sorted(
        active,
        key=lambda p: (-float(p.score), -int(p.rating), int(p.joined_at), str(p.user_id)),
    )
    ordered_ids = [str(p.user_id) for p in ordered]
    scores_map = {str(p.user_id): float(p.score) for p in ordered}

    bye_uid: str | None = None
    pool = list(ordered_ids)
    if len(pool) % 2 == 1:
        # Lowest-ranked player who has not received a bye yet.
        for uid in reversed(pool):
            if uid not in had_bye:
                bye_uid = uid
                break
        if bye_uid is None:
            bye_uid = pool[-1]
        pool.remove(bye_uid)

    # Dutch top-half / bottom-half preference order with backtracking for repeat-free matching.
    def _candidate_order(uid: str, remaining: list[str], *, allow_repeats: bool) -> list[str]:
        same_group = [o for o in remaining if scores_map[o] == scores_map[uid]]
        other_group = [o for o in remaining if scores_map[o] != scores_map[uid]]
        if len(same_group) >= 2:
            half = len(same_group) // 2
            preferred_same = same_group[half:] + same_group[:half]
        else:
            preferred_same = same_group
        candidates = preferred_same + other_group
        if not allow_repeats:
            candidates = [o for o in candidates if o not in played[uid]]
        return candidates

    def _match(rem: list[str], *, allow_repeats: bool) -> list[tuple[str, str]] | None:
        if not rem:
            return []
        first = rem[0]
        rest = rem[1:]
        for opp in _candidate_order(first, rest, allow_repeats=allow_repeats):
            nxt = [x for x in rest if x != opp]
            sub = _match(nxt, allow_repeats=allow_repeats)
            if sub is not None:
                return [(first, opp), *sub]
        return None

    raw_pairs = _match(pool, allow_repeats=False)
    if raw_pairs is None:
        raw_pairs = _match(pool, allow_repeats=True) or []

    def _assign_colors(a: str, b: str, idx: int) -> tuple[str, str]:
        ba, bb = color_bal[a], color_bal[b]
        if ba < bb:
            return a, b
        if bb < ba:
            return b, a
        la, lb = last_color[a], last_color[b]
        if la == "b" and lb != "b":
            return a, b
        if lb == "b" and la != "b":
            return b, a
        if la == "w" and lb != "w":
            return b, a
        if lb == "w" and la != "w":
            return a, b
        return (a, b) if idx % 2 == 0 else (b, a)

    result: list[tuple[str, str | None]] = []
    for idx, (a, b) in enumerate(raw_pairs):
        w, bl = _assign_colors(a, b, idx)
        result.append((w, bl))
    if bye_uid is not None:
        result.append((bye_uid, None))
    return result


# ---------------------------------------------------------------------------
# Tiebreak & Performance Calculators (exact deterministic formulas)
# ---------------------------------------------------------------------------


def recompute_swiss_tiebreaks(
    players: list[IcsTournamentPlayer],
    pairings: list[IcsTournamentPairing],
) -> None:
    """Recompute exact Buchholz and Sonneborn-Berger tiebreaks across all finished pairings."""
    scores: dict[str, float] = {str(p.user_id): float(p.score) for p in players}
    buchholz: dict[str, float] = {str(p.user_id): 0.0 for p in players}
    sb: dict[str, float] = {str(p.user_id): 0.0 for p in players}

    for pr in pairings:
        if pr.black_id is None or pr.result not in ("1-0", "0-1", "1/2-1/2"):
            continue
        w_id = str(pr.white_id)
        b_id = str(pr.black_id)
        w_opp_score = scores.get(b_id, 0.0)
        b_opp_score = scores.get(w_id, 0.0)
        if w_id in buchholz:
            buchholz[w_id] += w_opp_score
        if b_id in buchholz:
            buchholz[b_id] += b_opp_score
        if pr.result == "1-0":
            if w_id in sb:
                sb[w_id] += w_opp_score
        elif pr.result == "0-1":
            if b_id in sb:
                sb[b_id] += b_opp_score
        elif pr.result == "1/2-1/2":
            if w_id in sb:
                sb[w_id] += 0.5 * w_opp_score
            if b_id in sb:
                sb[b_id] += 0.5 * b_opp_score

    for p in players:
        uid = str(p.user_id)
        p.tiebreak_buchholz = round(buchholz.get(uid, 0.0), 2)
        p.tiebreak_sb = round(sb.get(uid, 0.0), 2)


def recompute_performances(
    players: list[IcsTournamentPlayer],
    pairings: list[IcsTournamentPairing],
) -> None:
    """Compute FIDE-style linear performance rating (`avg_opp + 400*(W - L)/N`)."""
    rating_by_uid: dict[str, int] = {str(p.user_id): int(p.rating or 1500) for p in players}
    opp_sum: dict[str, int] = {}
    diff: dict[str, int] = {}
    cnt: dict[str, int] = {}

    for pr in pairings:
        if pr.black_id is None or pr.result not in ("1-0", "0-1", "1/2-1/2"):
            continue
        w_id = str(pr.white_id)
        b_id = str(pr.black_id)
        w_rat = rating_by_uid.get(w_id, 1500)
        b_rat = rating_by_uid.get(b_id, 1500)
        cnt[w_id] = cnt.get(w_id, 0) + 1
        cnt[b_id] = cnt.get(b_id, 0) + 1
        opp_sum[w_id] = opp_sum.get(w_id, 0) + b_rat
        opp_sum[b_id] = opp_sum.get(b_id, 0) + w_rat
        if pr.result == "1-0":
            diff[w_id] = diff.get(w_id, 0) + 1
            diff[b_id] = diff.get(b_id, 0) - 1
        elif pr.result == "0-1":
            diff[w_id] = diff.get(w_id, 0) - 1
            diff[b_id] = diff.get(b_id, 0) + 1

    for p in players:
        uid = str(p.user_id)
        n = cnt.get(uid, 0)
        if n > 0:
            p.performance = max(100, int(round((opp_sum[uid] + 400 * diff.get(uid, 0)) / n)))


# ---------------------------------------------------------------------------
# Tournament Service
# ---------------------------------------------------------------------------


class TournamentService:
    """Thread-safe Arena & Swiss tournament manager backed by SQLAlchemy."""

    def __init__(self) -> None:
        self._lock = threading.RLock()
        self.play_service: Any = None
        self.account_service: Any = None
        self._session_factory: sessionmaker[Session] | None = None
        self._fallback_engine: Any = None
        self._finish_unsub: Callable[[], None] | None = None

    def attach(
        self,
        *,
        play_service: Any = None,
        account_service: Any = None,
        session_factory: sessionmaker[Session] | None = None,
    ) -> None:
        with self._lock:
            if play_service is not None:
                if self._finish_unsub is not None:
                    try:
                        self._finish_unsub()
                    except Exception:
                        pass
                    self._finish_unsub = None
                self.play_service = play_service
                if hasattr(play_service, "register_finish_hook"):
                    self._finish_unsub = play_service.register_finish_hook(self.on_match_finished)
            if account_service is not None:
                self.account_service = account_service
            if session_factory is not None:
                self._session_factory = session_factory
            else:
                sf = getattr(self.account_service, "_session_factory", None)
                if sf is None and self.play_service is not None:
                    store = getattr(self.play_service, "store", None)
                    sf = getattr(store, "session_factory", None)
                if sf is not None:
                    self._session_factory = sf
            self._ensure_tables()

    def _ensure_tables(self) -> None:
        if self._session_factory is None or config.is_production():
            return
        bind = getattr(self._session_factory, "kw", {}).get("bind")
        if bind is None:
            return
        Base.metadata.create_all(
            bind,
            tables=[
                IcsTournament.__table__,
                IcsTournamentPlayer.__table__,
                IcsTournamentPairing.__table__,
            ],
        )

    def _ensure_session_factory(self) -> sessionmaker[Session]:
        if self._session_factory is not None:
            return self._session_factory
        sf = getattr(self.account_service, "_session_factory", None)
        if sf is None and self.play_service is not None:
            store = getattr(self.play_service, "store", None)
            sf = getattr(store, "session_factory", None)
        if sf is not None:
            self._session_factory = sf
            self._ensure_tables()
            return sf
        # Standalone fallback for isolated unit tests
        if self._fallback_engine is None:
            self._fallback_engine = create_engine("sqlite:///:memory:", future=True)
            Base.metadata.create_all(self._fallback_engine)
        self._session_factory = sessionmaker(self._fallback_engine, expire_on_commit=False)
        return self._session_factory

    def reset(self) -> None:
        """Clear all tournament rows (used by test suites)."""
        with self._lock:
            if self._session_factory is None:
                return
            try:
                with self._session_factory.begin() as session:
                    session.execute(delete(IcsTournamentPairing))
                    session.execute(delete(IcsTournamentPlayer))
                    session.execute(delete(IcsTournament))
            except Exception:
                pass

    # ---- serialization helpers ----

    def _username_for_id(self, user_id: str) -> str | None:
        if self.account_service is not None and hasattr(self.account_service, "get_user_by_id"):
            try:
                u = self.account_service.get_user_by_id(user_id)
                if isinstance(u, dict):
                    return str(u.get("username") or u.get("displayName") or user_id)
            except Exception:
                pass
        return None

    def _serialize_summary(
        self,
        t: IcsTournament,
        nb_players: int,
        creator_username: str | None = None,
    ) -> dict[str, Any]:
        try:
            tc = json.loads(t.time_control_json or "{}")
        except Exception:
            tc = {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}
        return {
            "id": str(t.id),
            "name": str(t.name),
            "system": str(t.system),
            "variant": str(t.variant),
            "timeControl": tc,
            "rated": bool(t.rated),
            "durationMinutes": int(t.duration_minutes) if t.duration_minutes is not None else None,
            "nbRounds": int(t.nb_rounds) if t.nb_rounds is not None else None,
            "currentRound": int(t.current_round or 0),
            "status": str(t.status),
            "berserkable": bool(t.berserkable),
            "createdBy": str(t.created_by),
            "createdByUsername": creator_username or self._username_for_id(str(t.created_by)) or str(t.created_by),
            "startsAt": int(t.starts_at) if t.starts_at is not None else None,
            "endsAt": int(t.ends_at) if t.ends_at is not None else None,
            "createdAt": int(t.created_at),
            "nbPlayers": int(nb_players),
        }

    def _sort_standings(
        self,
        system: str,
        players: list[IcsTournamentPlayer],
    ) -> list[IcsTournamentPlayer]:
        if system == "swiss":
            return sorted(
                players,
                key=lambda p: (
                    -float(p.score),
                    -float(p.tiebreak_sb),
                    -float(p.tiebreak_buchholz),
                    -int(p.rating),
                    int(p.joined_at),
                    str(p.user_id),
                ),
            )
        return sorted(
            players,
            key=lambda p: (
                -float(p.score),
                -(int(p.performance) if p.performance is not None else 0),
                -int(p.wins),
                -int(p.rating),
                int(p.joined_at),
                str(p.user_id),
            ),
        )

    def _build_detail(
        self,
        session: Session,
        t: IcsTournament,
        viewer_id: str | None = None,
    ) -> dict[str, Any]:
        players = session.execute(
            select(IcsTournamentPlayer).where(IcsTournamentPlayer.tournament_id == t.id)
        ).scalars().all()
        pairings = session.execute(
            select(IcsTournamentPairing)
            .where(IcsTournamentPairing.tournament_id == t.id)
            .order_by(IcsTournamentPairing.round_number.desc(), IcsTournamentPairing.created_at.desc())
        ).scalars().all()

        uname_by_id = {str(p.user_id): str(p.username) for p in players}
        sorted_players = self._sort_standings(str(t.system), list(players))

        standings_out: list[dict[str, Any]] = []
        my_joined = False
        for rank, p in enumerate(sorted_players, start=1):
            uid = str(p.user_id)
            if viewer_id and uid == viewer_id and not p.withdrawn:
                my_joined = True
            standings_out.append({
                "rank": rank,
                "userId": uid,
                "username": str(p.username),
                "rating": int(p.rating),
                "score": round(float(p.score), 2),
                "performance": int(p.performance) if p.performance is not None else None,
                "streak": int(p.streak),
                "gamesPlayed": int(p.games_played),
                "wins": int(p.wins),
                "draws": int(p.draws),
                "losses": int(p.losses),
                "berserkCount": int(p.berserk_count),
                "tiebreakBuchholz": round(float(p.tiebreak_buchholz), 2),
                "tiebreakSb": round(float(p.tiebreak_sb), 2),
                "withdrawn": bool(p.withdrawn),
                "joinedAt": int(p.joined_at),
            })

        pairings_out: list[dict[str, Any]] = []
        for pr in pairings:
            w_id = str(pr.white_id)
            b_id = str(pr.black_id) if pr.black_id else None
            pairings_out.append({
                "id": str(pr.id),
                "tournamentId": str(pr.tournament_id),
                "roundNumber": int(pr.round_number),
                "matchId": str(pr.match_id) if pr.match_id else None,
                "whiteId": w_id,
                "blackId": b_id,
                "whiteUsername": uname_by_id.get(w_id, w_id),
                "blackUsername": uname_by_id.get(b_id, b_id) if b_id else None,
                "whiteBerserk": bool(pr.white_berserk),
                "blackBerserk": bool(pr.black_berserk),
                "result": str(pr.result) if pr.result is not None else None,
                "createdAt": int(pr.created_at),
            })

        active_count = sum(1 for p in players if not p.withdrawn)
        return {
            "tournament": self._serialize_summary(t, active_count, uname_by_id.get(str(t.created_by))),
            "standings": standings_out,
            "pairings": pairings_out,
            "myJoined": my_joined,
        }

    def _expire_arena_if_ended(self, t: IcsTournament, now: int) -> bool:
        if str(t.system) == "arena" and str(t.status) == "started" and t.ends_at is not None and now >= int(t.ends_at):
            t.status = "finished"
            return True
        return False

    def check_expiries(self) -> int:
        """Auto-finish any Arena tournaments past `ends_at`."""
        sf = self._ensure_session_factory()
        now = _now_ms()
        finished = 0
        with self._lock:
            with sf.begin() as session:
                rows = session.execute(
                    select(IcsTournament).where(
                        (IcsTournament.system == "arena")
                        & (IcsTournament.status == "started")
                        & (IcsTournament.ends_at.is_not(None))
                        & (IcsTournament.ends_at <= now)
                    )
                ).scalars().all()
                for t in rows:
                    t.status = "finished"
                    finished += 1
        return finished

    # ---- CRUD & lifecycle ----

    def list_tournaments(
        self,
        *,
        status: str | None = None,
        system: str | None = None,
    ) -> list[dict[str, Any]]:
        sf = self._ensure_session_factory()
        now = _now_ms()
        with self._lock:
            with sf.begin() as session:
                all_rows = session.execute(
                    select(IcsTournament).order_by(IcsTournament.created_at.desc())
                ).scalars().all()
                for t in all_rows:
                    self._expire_arena_if_ended(t, now)
                filtered = []
                for t in all_rows:
                    if status and str(t.status) != status:
                        continue
                    if system and str(t.system) != system:
                        continue
                    filtered.append(t)
                out: list[dict[str, Any]] = []
                for t in filtered:
                    players = session.execute(
                        select(IcsTournamentPlayer).where(
                            (IcsTournamentPlayer.tournament_id == t.id)
                            & (IcsTournamentPlayer.withdrawn == False)  # noqa: E712
                        )
                    ).scalars().all()
                    out.append(self._serialize_summary(t, len(players)))
                return out

    def create_tournament(
        self,
        user: dict[str, Any],
        *,
        name: str,
        system: str,
        variant: str = "standard",
        time_control: dict[str, Any] | None = None,
        rated: bool = True,
        duration_minutes: int | None = None,
        nb_rounds: int | None = None,
        berserkable: bool | None = None,
    ) -> dict[str, Any]:
        clean_name = " ".join(str(name or "").split()).strip()
        if not clean_name or len(clean_name) > 120:
            raise ValueError("Tournament name must be 1-120 characters")
        sys_norm = str(system or "").strip().lower()
        if sys_norm not in _VALID_SYSTEMS:
            raise ValueError("system must be 'arena' or 'swiss'")
        if variant not in play_rules.VALID_VARIANTS_SET:
            raise ValueError(f"unsupported variant: {variant}")

        tc_raw = time_control if isinstance(time_control, dict) else {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}
        base_s = int(tc_raw.get("baseSeconds", 180))
        inc_s = int(tc_raw.get("incrementSeconds", 0))
        if base_s < 15 or base_s > 7200 or inc_s < 0 or inc_s > 180:
            raise ValueError("Invalid tournament timeControl bounds")
        tc_kind = str(tc_raw.get("kind") or rating.perf_for_match("standard", {"baseSeconds": base_s, "incrementSeconds": inc_s}))
        tc = {"kind": tc_kind, "baseSeconds": base_s, "incrementSeconds": inc_s}

        if sys_norm == "arena":
            dur = int(duration_minutes if duration_minutes is not None else 30)
            if dur < 1 or dur > 720:
                raise ValueError("durationMinutes must be between 1 and 720")
            rounds_val = None
            berserk_val = True if berserkable is None else bool(berserkable)
        else:
            dur = None
            rounds_val = int(nb_rounds if nb_rounds is not None else 5)
            if rounds_val < 1 or rounds_val > 20:
                raise ValueError("nbRounds must be between 1 and 20")
            berserk_val = False if berserkable is None else bool(berserkable)

        now = _now_ms()
        tid = _new_id()
        sf = self._ensure_session_factory()
        with self._lock:
            with sf.begin() as session:
                t = IcsTournament(
                    id=tid,
                    name=clean_name,
                    system=sys_norm,
                    variant=variant,
                    time_control_json=json.dumps(tc),
                    rated=bool(rated),
                    duration_minutes=dur,
                    nb_rounds=rounds_val,
                    current_round=0,
                    status="created",
                    berserkable=berserk_val,
                    created_by=str(user["id"]),
                    starts_at=None,
                    ends_at=None,
                    created_at=now,
                )
                session.add(t)
                session.flush()
                return self._build_detail(session, t, viewer_id=str(user["id"]))

    def get_tournament(self, tournament_id: str, *, viewer_id: str | None = None) -> dict[str, Any] | None:
        sf = self._ensure_session_factory()
        now = _now_ms()
        with self._lock:
            with sf.begin() as session:
                t = session.get(IcsTournament, tournament_id)
                if t is None:
                    return None
                self._expire_arena_if_ended(t, now)
                return self._build_detail(session, t, viewer_id=viewer_id)

    def _player_rating_for_tournament(self, user: dict[str, Any], t: IcsTournament) -> int:
        try:
            tc = json.loads(t.time_control_json or "{}")
        except Exception:
            tc = {}
        perf = rating.perf_for_match(str(t.variant), tc)
        uid = str(user["id"])
        if self.account_service is not None and hasattr(self.account_service, "get_perf_rating_value"):
            try:
                return int(self.account_service.get_perf_rating_value(uid, perf))
            except Exception:
                pass
        return int(user.get("rating") or 1500)

    def join_tournament(self, user: dict[str, Any], tournament_id: str) -> dict[str, Any]:
        sf = self._ensure_session_factory()
        now = _now_ms()
        uid = str(user["id"])
        username = str(user.get("username") or user.get("displayName") or user.get("name") or uid)
        planned: list[dict[str, Any]] = []
        with self._lock:
            with sf.begin() as session:
                t = session.get(IcsTournament, tournament_id)
                if t is None:
                    raise KeyError("tournament not found")
                self._expire_arena_if_ended(t, now)
                if str(t.status) == "finished":
                    raise ValueError("tournament has already finished")
                if str(t.system) == "swiss" and str(t.status) == "started":
                    raise ValueError("cannot join a Swiss tournament after it has started")
                existing = session.get(IcsTournamentPlayer, (tournament_id, uid))
                if existing is not None:
                    existing.withdrawn = False
                    existing.username = username
                else:
                    rat = self._player_rating_for_tournament(user, t)
                    session.add(
                        IcsTournamentPlayer(
                            tournament_id=tournament_id,
                            user_id=uid,
                            username=username,
                            rating=rat,
                            score=0.0,
                            performance=None,
                            streak=0,
                            games_played=0,
                            wins=0,
                            draws=0,
                            losses=0,
                            berserk_count=0,
                            tiebreak_buchholz=0.0,
                            tiebreak_sb=0.0,
                            withdrawn=False,
                            joined_at=now,
                        )
                    )
                session.flush()
                if str(t.system) == "arena" and str(t.status) == "started":
                    planned = self._plan_arena_pairs_locked(session, t, now)
            events = self._materialize_planned_matches_locked(sf, planned)
            with sf() as session:
                t = session.get(IcsTournament, tournament_id)
                assert t is not None
                detail = self._build_detail(session, t, viewer_id=uid)
        self._emit_events(events)
        return detail

    def withdraw_tournament(self, user: dict[str, Any], tournament_id: str) -> dict[str, Any]:
        sf = self._ensure_session_factory()
        now = _now_ms()
        uid = str(user["id"])
        with self._lock:
            with sf.begin() as session:
                t = session.get(IcsTournament, tournament_id)
                if t is None:
                    raise KeyError("tournament not found")
                self._expire_arena_if_ended(t, now)
                player = session.get(IcsTournamentPlayer, (tournament_id, uid))
                if player is None:
                    raise ValueError("not registered in this tournament")
                if str(t.status) == "created":
                    session.delete(player)
                else:
                    player.withdrawn = True
                session.flush()
                return self._build_detail(session, t, viewer_id=uid)

    def start_tournament(self, user: dict[str, Any], tournament_id: str) -> dict[str, Any]:
        sf = self._ensure_session_factory()
        now = _now_ms()
        uid = str(user["id"])
        planned: list[dict[str, Any]] = []
        with self._lock:
            with sf.begin() as session:
                t = session.get(IcsTournament, tournament_id)
                if t is None:
                    raise KeyError("tournament not found")
                if str(t.created_by) != uid:
                    raise PermissionError("only the tournament creator can start it")
                if str(t.status) != "created":
                    raise ValueError(f"tournament is already {t.status}")
                active_players = session.execute(
                    select(IcsTournamentPlayer).where(
                        (IcsTournamentPlayer.tournament_id == tournament_id)
                        & (IcsTournamentPlayer.withdrawn == False)  # noqa: E712
                    )
                ).scalars().all()
                if len(active_players) < 2:
                    raise ValueError("at least 2 players are required to start")

                t.status = "started"
                t.starts_at = now
                if str(t.system) == "arena":
                    dur = int(t.duration_minutes or 30)
                    t.ends_at = now + dur * 60_000
                    planned = self._plan_arena_pairs_locked(session, t, now)
                else:
                    t.current_round = 1
                    planned = self._plan_swiss_round_locked(session, t, 1, now)
            events = self._materialize_planned_matches_locked(sf, planned)
            with sf() as session:
                t = session.get(IcsTournament, tournament_id)
                assert t is not None
                detail = self._build_detail(session, t, viewer_id=uid)
        self._emit_events(events)
        return detail

    def next_swiss_round(self, user: dict[str, Any], tournament_id: str) -> dict[str, Any]:
        sf = self._ensure_session_factory()
        now = _now_ms()
        uid = str(user["id"])
        planned: list[dict[str, Any]] = []
        with self._lock:
            with sf.begin() as session:
                t = session.get(IcsTournament, tournament_id)
                if t is None:
                    raise KeyError("tournament not found")
                if str(t.created_by) != uid:
                    raise PermissionError("only the tournament creator can advance rounds")
                if str(t.system) != "swiss":
                    raise ValueError("next-round is only supported for Swiss tournaments")
                if str(t.status) != "started":
                    raise ValueError(f"tournament is {t.status}")
                cur_round = int(t.current_round or 0)
                if cur_round > 0:
                    cur_pairings = session.execute(
                        select(IcsTournamentPairing).where(
                            (IcsTournamentPairing.tournament_id == tournament_id)
                            & (IcsTournamentPairing.round_number == cur_round)
                        )
                    ).scalars().all()
                    if any(pr.result is None for pr in cur_pairings):
                        raise ValueError("current round still has unfinished games")
                nb_rounds = int(t.nb_rounds or 5)
                if cur_round >= nb_rounds:
                    t.status = "finished"
                    t.ends_at = now
                else:
                    nxt = cur_round + 1
                    t.current_round = nxt
                    planned = self._plan_swiss_round_locked(session, t, nxt, now)
            events = self._materialize_planned_matches_locked(sf, planned)
            with sf() as session:
                t = session.get(IcsTournament, tournament_id)
                assert t is not None
                detail = self._build_detail(session, t, viewer_id=uid)
        self._emit_events(events)
        return detail

    def finish_tournament(self, user: dict[str, Any], tournament_id: str) -> dict[str, Any]:
        sf = self._ensure_session_factory()
        now = _now_ms()
        uid = str(user["id"])
        with self._lock:
            with sf.begin() as session:
                t = session.get(IcsTournament, tournament_id)
                if t is None:
                    raise KeyError("tournament not found")
                if str(t.created_by) != uid:
                    raise PermissionError("only the tournament creator can finish it")
                if str(t.status) != "finished":
                    t.status = "finished"
                    t.ends_at = now
                session.flush()
                return self._build_detail(session, t, viewer_id=uid)

    # ---- Pairing engines ----

    def _build_match_plan(
        self,
        pairing_id: str,
        t: IcsTournament,
        white_player: IcsTournamentPlayer,
        black_player: IcsTournamentPlayer,
    ) -> dict[str, Any]:
        try:
            tc = json.loads(t.time_control_json or "{}")
        except Exception:
            tc = {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0}
        variant = str(t.variant or "standard")
        return {
            "pairingId": pairing_id,
            "tournamentId": str(t.id),
            "variant": variant,
            "timeControl": tc,
            "rated": bool(t.rated),
            "berserkable": bool(t.berserkable),
            "white": {
                "id": str(white_player.user_id),
                "name": str(white_player.username),
                "username": str(white_player.username),
                "rating": int(white_player.rating),
            },
            "black": {
                "id": str(black_player.user_id),
                "name": str(black_player.username),
                "username": str(black_player.username),
                "rating": int(black_player.rating),
            },
        }

    def _materialize_planned_matches_locked(
        self,
        sf: sessionmaker[Session],
        planned: list[dict[str, Any]],
    ) -> list[dict[str, Any]]:
        """Create PlayMatches OUTSIDE any open SQLite write tx, then attach match_ids."""
        if not planned:
            return []
        if self.play_service is None:
            raise RuntimeError("play_service not attached to TournamentService")
        spawned: list[tuple[str, str, dict[str, Any]]] = []
        for item in planned:
            variant = item["variant"]
            start_fen = _scharnagl_chess960_fen() if variant == "chess960" else play_rules.start_fen_for_variant(variant)
            match = self.play_service.create_custom_match(
                item["white"],
                item["black"],
                variant=variant,
                time_control=item["timeControl"],
                rated=item["rated"],
                start_fen=start_fen,
                variant_state=play_rules.initial_variant_state(variant),
                tournament_id=item["tournamentId"],
                berserkable=item["berserkable"],
                emit_type="tournament.paired",
                emit=False,
            )
            spawned.append((item["pairingId"], item["tournamentId"], match))

        with sf.begin() as session:
            for pairing_id, _tid, match in spawned:
                pr = session.get(IcsTournamentPairing, pairing_id)
                if pr is not None:
                    pr.match_id = str(match["id"])

        return [
            {"type": "tournament.paired", "tournamentId": tid, "match": match}
            for _pid, tid, match in spawned
        ]

    def _emit_events(self, events: list[dict[str, Any]]) -> None:
        if not events or self.play_service is None:
            return
        for evt in events:
            self.play_service.emit_external_event(evt)

    def _plan_arena_pairs_locked(
        self,
        session: Session,
        t: IcsTournament,
        now: int,
    ) -> list[dict[str, Any]]:
        if str(t.status) != "started" or (t.ends_at is not None and now >= int(t.ends_at)):
            return []
        players = session.execute(
            select(IcsTournamentPlayer).where(
                (IcsTournamentPlayer.tournament_id == t.id)
                & (IcsTournamentPlayer.withdrawn == False)  # noqa: E712
            )
        ).scalars().all()
        if len(players) < 2:
            return []

        all_pairings = session.execute(
            select(IcsTournamentPairing)
            .where(IcsTournamentPairing.tournament_id == t.id)
            .order_by(IcsTournamentPairing.created_at.asc())
        ).scalars().all()

        busy_ids: set[str] = set()
        last_opp: dict[str, str] = {}
        color_bal: dict[str, int] = {str(p.user_id): 0 for p in players}
        for pr in all_pairings:
            w_id = str(pr.white_id)
            b_id = str(pr.black_id) if pr.black_id else None
            if pr.result is None and b_id is not None:
                busy_ids.add(w_id)
                busy_ids.add(b_id)
            if b_id:
                last_opp[w_id] = b_id
                last_opp[b_id] = w_id
                if w_id in color_bal:
                    color_bal[w_id] += 1
                if b_id in color_bal:
                    color_bal[b_id] -= 1

        idle = [p for p in players if str(p.user_id) not in busy_ids]
        idle.sort(key=lambda p: (-float(p.score), -int(p.rating), int(p.joined_at), str(p.user_id)))
        if len(idle) < 2:
            return []

        total_active = len(players)
        used: set[str] = set()
        pairs: list[tuple[IcsTournamentPlayer, IcsTournamentPlayer]] = []
        for idx, p1 in enumerate(idle):
            u1 = str(p1.user_id)
            if u1 in used:
                continue
            candidates = [p2 for p2 in idle[idx + 1 :] if str(p2.user_id) not in used]
            if not candidates:
                break
            chosen: IcsTournamentPlayer | None = None
            if total_active >= 3:
                for cand in candidates:
                    u2 = str(cand.user_id)
                    if last_opp.get(u1) != u2 and last_opp.get(u2) != u1:
                        chosen = cand
                        break
            if chosen is None:
                chosen = candidates[0]
            used.add(u1)
            used.add(str(chosen.user_id))
            if color_bal.get(u1, 0) <= color_bal.get(str(chosen.user_id), 0):
                pairs.append((p1, chosen))
            else:
                pairs.append((chosen, p1))

        planned: list[dict[str, Any]] = []
        for wp, bp in pairs:
            pid = _new_id()
            session.add(
                IcsTournamentPairing(
                    id=pid,
                    tournament_id=str(t.id),
                    round_number=0,
                    match_id=None,
                    white_id=str(wp.user_id),
                    black_id=str(bp.user_id),
                    white_berserk=False,
                    black_berserk=False,
                    result=None,
                    created_at=now,
                )
            )
            planned.append(self._build_match_plan(pid, t, wp, bp))
        return planned

    def _plan_swiss_round_locked(
        self,
        session: Session,
        t: IcsTournament,
        round_number: int,
        now: int,
    ) -> list[dict[str, Any]]:
        players = session.execute(
            select(IcsTournamentPlayer).where(IcsTournamentPlayer.tournament_id == t.id)
        ).scalars().all()
        players_ordered = sorted(
            players,
            key=lambda p: (-int(p.rating), int(p.joined_at), str(p.user_id)),
        )
        player_by_uid = {str(p.user_id): p for p in players_ordered}
        prior_pairings = session.execute(
            select(IcsTournamentPairing)
            .where(IcsTournamentPairing.tournament_id == t.id)
            .order_by(IcsTournamentPairing.round_number.asc(), IcsTournamentPairing.created_at.asc())
        ).scalars().all()

        nb_rounds = int(t.nb_rounds or 5)
        paired = pair_swiss_with_bbp(
            str(t.name),
            nb_rounds,
            players_ordered,
            list(prior_pairings),
            completed_rounds=max(0, round_number - 1),
            next_round=round_number,
        )
        if paired is None:
            paired = pair_swiss_python_dutch(players_ordered, list(prior_pairings))

        planned: list[dict[str, Any]] = []
        for w_id, b_id in paired:
            wp = player_by_uid[w_id]
            if b_id is None:
                wp.score = round(float(wp.score) + 1.0, 2)
                wp.wins = int(wp.wins) + 1
                wp.games_played = int(wp.games_played) + 1
                session.add(
                    IcsTournamentPairing(
                        id=_new_id(),
                        tournament_id=str(t.id),
                        round_number=round_number,
                        match_id=None,
                        white_id=w_id,
                        black_id=None,
                        white_berserk=False,
                        black_berserk=False,
                        result="bye",
                        created_at=now,
                    )
                )
            else:
                bp = player_by_uid[b_id]
                pid = _new_id()
                session.add(
                    IcsTournamentPairing(
                        id=pid,
                        tournament_id=str(t.id),
                        round_number=round_number,
                        match_id=None,
                        white_id=w_id,
                        black_id=b_id,
                        white_berserk=False,
                        black_berserk=False,
                        result=None,
                        created_at=now,
                    )
                )
                planned.append(self._build_match_plan(pid, t, wp, bp))

        session.flush()
        all_pairings = session.execute(
            select(IcsTournamentPairing).where(IcsTournamentPairing.tournament_id == t.id)
        ).scalars().all()
        recompute_swiss_tiebreaks(players_ordered, list(all_pairings))
        return planned

    # ---- Berserk & Match completion hooks ----

    def record_berserk(self, match_id: str, side: str) -> None:
        """Persist `white_berserk` / `black_berserk` onto the tournament pairing row."""
        if not match_id or side not in ("w", "b"):
            return
        sf = self._ensure_session_factory()
        with self._lock:
            with sf.begin() as session:
                pr = session.execute(
                    select(IcsTournamentPairing).where(IcsTournamentPairing.match_id == match_id)
                ).scalar_one_or_none()
                if pr is None:
                    return
                if side == "w":
                    pr.white_berserk = True
                else:
                    pr.black_berserk = True

    def on_match_finished(self, match: dict[str, Any]) -> None:
        """Hook invoked by PlayService whenever a match finishes."""
        tid = match.get("tournamentId")
        match_id = str(match.get("id") or "")
        if not tid or not match_id:
            return
        result_obj = match.get("result") or {}
        kind = str(result_obj.get("kind") or "")
        winner = result_obj.get("winner")
        if kind in ("mate", "resign", "timeout", "variant") and winner in ("w", "b"):
            result_str = "1-0" if winner == "w" else "0-1"
        elif kind == "draw":
            result_str = "1/2-1/2"
        else:
            result_str = "aborted"

        plies = int(match.get("ply") or 0)
        now = _now_ms()
        sf = self._ensure_session_factory()
        planned: list[dict[str, Any]] = []
        events: list[dict[str, Any]] = []

        with self._lock:
            with sf.begin() as session:
                t = session.get(IcsTournament, str(tid))
                if t is None:
                    return
                pr = session.execute(
                    select(IcsTournamentPairing).where(IcsTournamentPairing.match_id == match_id)
                ).scalar_one_or_none()
                if pr is None or pr.result is not None:
                    return

                # Sync berserk flags from match payload as authoritative fallback.
                if match.get("whiteBerserk"):
                    pr.white_berserk = True
                if match.get("blackBerserk"):
                    pr.black_berserk = True
                pr.result = result_str

                wp = session.get(IcsTournamentPlayer, (str(t.id), str(pr.white_id)))
                bp = session.get(IcsTournamentPlayer, (str(t.id), str(pr.black_id))) if pr.black_id else None

                if result_str != "aborted" and wp is not None and bp is not None:
                    if pr.white_berserk:
                        wp.berserk_count = int(wp.berserk_count) + 1
                    if pr.black_berserk:
                        bp.berserk_count = int(bp.berserk_count) + 1

                    if str(t.system) == "arena":
                        self._apply_arena_result(wp, bp, result_str, bool(pr.white_berserk), bool(pr.black_berserk), plies)
                    else:
                        self._apply_swiss_result(wp, bp, result_str)

                session.flush()
                all_players = session.execute(
                    select(IcsTournamentPlayer).where(IcsTournamentPlayer.tournament_id == t.id)
                ).scalars().all()
                all_pairings = session.execute(
                    select(IcsTournamentPairing).where(IcsTournamentPairing.tournament_id == t.id)
                ).scalars().all()

                recompute_performances(list(all_players), list(all_pairings))
                if str(t.system) == "swiss":
                    recompute_swiss_tiebreaks(list(all_players), list(all_pairings))

                self._expire_arena_if_ended(t, now)
                if str(t.status) == "started":
                    if str(t.system) == "arena":
                        planned = self._plan_arena_pairs_locked(session, t, now)
                    elif str(t.system) == "swiss":
                        cur_r = int(t.current_round or 0)
                        cur_pairings = [p for p in all_pairings if int(p.round_number) == cur_r]
                        if cur_pairings and all(p.result is not None for p in cur_pairings):
                            nb_rounds = int(t.nb_rounds or 5)
                            if cur_r >= nb_rounds:
                                t.status = "finished"
                                t.ends_at = now
                            else:
                                nxt = cur_r + 1
                                t.current_round = nxt
                                planned = self._plan_swiss_round_locked(session, t, nxt, now)
            events = self._materialize_planned_matches_locked(sf, planned)

        self._emit_events(events)

    @staticmethod
    def _apply_arena_result(
        wp: IcsTournamentPlayer,
        bp: IcsTournamentPlayer,
        result_str: str,
        w_berserk: bool,
        b_berserk: bool,
        plies: int,
    ) -> None:
        w_on_fire = int(wp.streak) >= 2
        b_on_fire = int(bp.streak) >= 2
        berserk_eligible = plies >= _MIN_BERSERK_PLIES

        wp.games_played = int(wp.games_played) + 1
        bp.games_played = int(bp.games_played) + 1

        if result_str == "1-0":
            w_pts = (4.0 if w_on_fire else 2.0) + (1.0 if (w_berserk and berserk_eligible) else 0.0)
            wp.score = round(float(wp.score) + w_pts, 2)
            wp.wins = int(wp.wins) + 1
            wp.streak = int(wp.streak) + 1

            bp.losses = int(bp.losses) + 1
            bp.streak = 0
        elif result_str == "0-1":
            b_pts = (4.0 if b_on_fire else 2.0) + (1.0 if (b_berserk and berserk_eligible) else 0.0)
            bp.score = round(float(bp.score) + b_pts, 2)
            bp.wins = int(bp.wins) + 1
            bp.streak = int(bp.streak) + 1

            wp.losses = int(wp.losses) + 1
            wp.streak = 0
        elif result_str == "1/2-1/2":
            wp.score = round(float(wp.score) + (2.0 if w_on_fire else 1.0), 2)
            bp.score = round(float(bp.score) + (2.0 if b_on_fire else 1.0), 2)
            wp.draws = int(wp.draws) + 1
            bp.draws = int(bp.draws) + 1
            wp.streak = 0
            bp.streak = 0

    @staticmethod
    def _apply_swiss_result(
        wp: IcsTournamentPlayer,
        bp: IcsTournamentPlayer,
        result_str: str,
    ) -> None:
        wp.games_played = int(wp.games_played) + 1
        bp.games_played = int(bp.games_played) + 1
        if result_str == "1-0":
            wp.score = round(float(wp.score) + 1.0, 2)
            wp.wins = int(wp.wins) + 1
            bp.losses = int(bp.losses) + 1
        elif result_str == "0-1":
            bp.score = round(float(bp.score) + 1.0, 2)
            bp.wins = int(bp.wins) + 1
            wp.losses = int(wp.losses) + 1
        elif result_str == "1/2-1/2":
            wp.score = round(float(wp.score) + 0.5, 2)
            bp.score = round(float(bp.score) + 0.5, 2)
            wp.draws = int(wp.draws) + 1
            bp.draws = int(bp.draws) + 1


tournament_service = TournamentService()


def attach_tournament_services(
    *,
    play_service: Any = None,
    account_service: Any = None,
    session_factory: sessionmaker[Session] | None = None,
) -> None:
    tournament_service.attach(
        play_service=play_service,
        account_service=account_service,
        session_factory=session_factory,
    )


# ---------------------------------------------------------------------------
# FastAPI Auth & CSRF Helpers (matching accounts.py / puzzles.py)
# ---------------------------------------------------------------------------


def _verify_cookie_csrf_if_needed(request: Request, expected_csrf: str | None) -> None:
    if getattr(request.state, "user", None) is not None:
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


async def _resolve_user(
    request: Request,
    authorization: str | None,
    *,
    require_auth: bool = False,
    require_csrf: bool = False,
) -> dict[str, Any] | None:
    state_user = getattr(request.state, "user", None)
    if isinstance(state_user, dict) and not state_user.get("isGuest"):
        uid = str(state_user.get("id") or state_user.get("sub") or "")
        if uid:
            return {
                "id": uid,
                "username": str(state_user.get("username") or state_user.get("displayName") or state_user.get("name") or uid),
                "displayName": str(state_user.get("displayName") or state_user.get("name") or uid),
                "rating": int(state_user.get("rating") or 1500),
            }

    if authorization:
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
                    uname = str(payload.get("username") or payload.get("preferred_username") or payload.get("name") or uid)
                    return {"id": uid, "username": uname, "displayName": uname, "rating": 1500}

    raw_session = (request.cookies.get("cw_session") or "").strip()
    acct_svc = tournament_service.account_service
    if raw_session and acct_svc is not None and hasattr(acct_svc, "get_session"):
        resolved = await asyncio.to_thread(acct_svc.get_session, raw_session)
        if resolved is not None:
            user_obj, csrf_token, _ = resolved
            if require_csrf:
                _verify_cookie_csrf_if_needed(request, csrf_token)
            uid = str(user_obj.get("id") or "")
            if uid:
                return {
                    "id": uid,
                    "username": str(user_obj.get("username") or user_obj.get("displayName") or uid),
                    "displayName": str(user_obj.get("displayName") or user_obj.get("username") or uid),
                    "rating": int(user_obj.get("rating") or 1500),
                }

    if require_auth:
        raise HTTPException(
            status_code=401,
            detail={"code": "auth_required", "message": "Sign in required"},
        )
    return None


# ---------------------------------------------------------------------------
# FastAPI Routes (`#147` §3)
# ---------------------------------------------------------------------------


class CreateTournamentPayload(BaseModel):
    name: str = Field(..., min_length=1, max_length=120)
    system: str = Field("arena")
    variant: str = Field("standard")
    timeControl: dict[str, Any] = Field(default_factory=lambda: {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0})
    rated: bool = True
    durationMinutes: int | None = None
    nbRounds: int | None = None
    berserkable: bool | None = None


@router.get("")
async def list_tournaments(
    status: str | None = Query(default=None),
    system: str | None = Query(default=None),
) -> dict[str, Any]:
    if status is not None and status not in _VALID_STATUSES:
        raise HTTPException(status_code=400, detail="invalid status filter")
    if system is not None and system not in _VALID_SYSTEMS:
        raise HTTPException(status_code=400, detail="invalid system filter")
    items = await asyncio.to_thread(tournament_service.list_tournaments, status=status, system=system)
    return {"tournaments": items}


@router.post("")
async def create_tournament(
    body: CreateTournamentPayload,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await _resolve_user(request, authorization, require_auth=True, require_csrf=True)
    assert user is not None
    try:
        return await asyncio.to_thread(
            tournament_service.create_tournament,
            user,
            name=body.name,
            system=body.system,
            variant=body.variant,
            time_control=body.timeControl,
            rated=body.rated,
            duration_minutes=body.durationMinutes,
            nb_rounds=body.nbRounds,
            berserkable=body.berserkable,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.get("/{tournament_id}")
async def get_tournament(
    tournament_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    viewer = await _resolve_user(request, authorization, require_auth=False, require_csrf=False)
    detail = await asyncio.to_thread(
        tournament_service.get_tournament,
        tournament_id,
        viewer_id=viewer["id"] if viewer else None,
    )
    if detail is None:
        raise HTTPException(status_code=404, detail="tournament not found")
    return detail


@router.post("/{tournament_id}/join")
async def join_tournament(
    tournament_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await _resolve_user(request, authorization, require_auth=True, require_csrf=True)
    assert user is not None
    try:
        return await asyncio.to_thread(tournament_service.join_tournament, user, tournament_id)
    except KeyError as exc:
        raise HTTPException(status_code=404, detail="tournament not found") from exc
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.post("/{tournament_id}/withdraw")
async def withdraw_tournament(
    tournament_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await _resolve_user(request, authorization, require_auth=True, require_csrf=True)
    assert user is not None
    try:
        return await asyncio.to_thread(tournament_service.withdraw_tournament, user, tournament_id)
    except KeyError as exc:
        raise HTTPException(status_code=404, detail="tournament not found") from exc
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.post("/{tournament_id}/start")
async def start_tournament(
    tournament_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await _resolve_user(request, authorization, require_auth=True, require_csrf=True)
    assert user is not None
    try:
        return await asyncio.to_thread(tournament_service.start_tournament, user, tournament_id)
    except KeyError as exc:
        raise HTTPException(status_code=404, detail="tournament not found") from exc
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.post("/{tournament_id}/next-round")
async def next_round(
    tournament_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await _resolve_user(request, authorization, require_auth=True, require_csrf=True)
    assert user is not None
    try:
        return await asyncio.to_thread(tournament_service.next_swiss_round, user, tournament_id)
    except KeyError as exc:
        raise HTTPException(status_code=404, detail="tournament not found") from exc
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.post("/{tournament_id}/finish")
async def finish_tournament(
    tournament_id: str,
    request: Request,
    authorization: str | None = Header(default=None),
) -> dict[str, Any]:
    user = await _resolve_user(request, authorization, require_auth=True, require_csrf=True)
    assert user is not None
    try:
        return await asyncio.to_thread(tournament_service.finish_tournament, user, tournament_id)
    except KeyError as exc:
        raise HTTPException(status_code=404, detail="tournament not found") from exc
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
