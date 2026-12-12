"""play_service — in-process online-play state (Phase 3 seeks + Phase 4 moves).

Server-side counterpart of the Phase 2 mock backend. Holds seeks and matches
in memory (single-process v1; horizontal scale is Phase 7+ via Redis). Move
validation uses play_rules (pure-Python standard-chess engine), which is the
documented fallback for the scidb C++ `position/legal` bridge command when the
bridge is unavailable (decision 1).

Clocks are server-authoritative: the clock snapshot is updated on each move
and the clock loop (driven by play_ws) flags timeouts. Events (match.move,
match.finish) are emitted to sync subscribers that play_ws fans out to sockets.

Identity model (docs/plans/ONLINE_PLAY_PLAN.md §5.3): authenticated user (OIDC subject)
or ephemeral guest. Rated games require authentication (enforced in play_routes).
"""

from __future__ import annotations

import inspect
import logging
import random
import re
import threading
import time
import uuid
from typing import Any, Callable

import play_rules
import rating
import metrics
from db.play_state import DEFAULT_MAX_FINISHED_CACHE, PlayStateStore

log = logging.getLogger(__name__)

START_FEN = play_rules.START_FEN

# Anti-cheat v1 heuristics (docs/plans/ONLINE_PLAY_PLAN.md Phase 7). Thresholds are not
# calibrated against a play-test dataset yet (plan §"Open questions") — these
# are conservative placeholders that flag for review, never auto-ban.
_INSTANT_MOVE_MS = 200
_INSTANT_MOVE_FLAG_COUNT = 3
_BLUR_FLAG_COUNT = 3

_MAX_BASE_SECONDS = 86400
_MAX_INCREMENT_SECONDS = 300
_CORRESPONDENCE_DAYS = frozenset({1, 2, 3, 5, 7, 14})
_MAX_CONDITIONAL_PREMOVES = 12
_MAX_AUTO_PREMOVE_CHAIN = 12
_UCI_MOVE_RE = re.compile(r"^([a-h][1-8][a-h][1-8][qrbnk]?|[PNBRQ]@[a-h][1-8])$")
_MAX_CHAT_MESSAGES = 100
_CHALLENGE_TTL_MS = 15 * 60 * 1000  # 15 minutes
_ADD_TIME_MS = 15_000
_MAX_ADD_TIME_GRANTS = 10
_AI_RATINGS = (800, 1100, 1400, 1700, 2000, 2300, 2600, 3000)
_VALID_VARIANTS = play_rules.VALID_VARIANTS_SET
_VALID_COLORS = frozenset({"w", "b", "white", "black", "random"})
_FEN_TURN_RE = re.compile(r"^[wb]$")
_FEN_STD_CASTLING_RE = re.compile(r"^(K?Q?k?q?|-)$")
_FEN_960_CASTLING_RE = re.compile(r"^([A-HKQ]{1,2}[a-hkq]{0,2}|[a-hkq]{1,2}|-)$")
_FEN_EP_RE = re.compile(r"^([a-h][36]|-)$")
_FEN_CHECKS_RE = re.compile(r"^\+(\d+)\+(\d+)$")
_FEN_POCKET_RE = re.compile(r"^[PNBRQpnbrq]*$")


def _infer_tc_kind(base_seconds: int, inc_seconds: int) -> str:
    if base_seconds <= 0:
        return "unlimited"
    estimated = base_seconds + 40 * inc_seconds
    if estimated < 180:
        return "bullet"
    if estimated < 480:
        return "blitz"
    if estimated < 1500:
        return "rapid"
    return "classical"


def _normalize_time_control(tc: dict[str, Any], *, default_base: int = 300) -> dict[str, Any]:
    if not isinstance(tc, dict):
        raise ValueError("invalid timeControl")
    raw_kind = str(tc.get("kind") or "").strip().lower()
    if raw_kind == "correspondence" or tc.get("daysPerMove") is not None:
        days = _parse_int_bound(tc.get("daysPerMove", 3), "daysPerMove", 1, 14)
        if days not in _CORRESPONDENCE_DAYS:
            raise ValueError("daysPerMove must be one of 1, 2, 3, 5, 7, 14")
        return {
            "kind": "correspondence",
            "daysPerMove": days,
            "baseSeconds": days * 86400,
            "incrementSeconds": 0,
        }
    base_seconds = _parse_int_bound(tc.get("baseSeconds", default_base), "baseSeconds", 0, _MAX_BASE_SECONDS)
    inc_seconds = _parse_int_bound(tc.get("incrementSeconds", 0), "incrementSeconds", 0, _MAX_INCREMENT_SECONDS)
    inferred = _infer_tc_kind(base_seconds, inc_seconds)
    tc_kind = str(tc.get("kind") or inferred).strip()[:24] or inferred
    return {
        "kind": tc_kind,
        "baseSeconds": base_seconds,
        "incrementSeconds": inc_seconds,
    }


def _correspondence_full_ms(tc: dict[str, Any]) -> int:
    days = int(tc.get("daysPerMove") or max(1, int(tc.get("baseSeconds", 86400)) // 86400))
    return days * 86400 * 1000


def _finish_event(
    match_id: str,
    result: dict[str, Any],
    clocks: dict[str, int],
    rating_changes: dict[str, Any] | None = None,
) -> dict[str, Any]:
    evt: dict[str, Any] = {
        "type": "match.finish",
        "matchId": match_id,
        "result": result,
        "clocks": clocks,
    }
    if rating_changes is not None:
        evt["ratingChanges"] = rating_changes
    return evt


def _normalize_color(raw: Any) -> str:
    val = str(raw if raw is not None else "random").strip().lower()
    if val in ("w", "white"):
        return "white"
    if val in ("b", "black"):
        return "black"
    if val == "random":
        return "random"
    raise ValueError("invalid color")


def _is_ai_player(player: Any) -> bool:
    return isinstance(player, dict) and bool(player.get("isAi"))


def _is_ai_match(match: dict[str, Any]) -> bool:
    return bool(match.get("isAi")) or _is_ai_player(match.get("white")) or _is_ai_player(match.get("black"))


def _build_match_record(
    *,
    variant: str,
    time_control: dict[str, Any],
    rated: bool,
    white: dict[str, Any],
    black: dict[str, Any],
    start_fen: str,
    variant_state: dict[str, Any] | None = None,
    white_extra_ms: int = 0,
    black_extra_ms: int = 0,
    tournament_id: str | None = None,
    berserkable: bool = False,
) -> tuple[dict[str, Any], dict[str, Any]]:
    now = _now_ms()
    if time_control.get("kind") == "correspondence":
        base_ms = _correspondence_full_ms(time_control)
    else:
        base_ms = int(time_control["baseSeconds"]) * 1000
    white_ms = base_ms + max(0, int(white_extra_ms))
    black_ms = base_ms + max(0, int(black_extra_ms))
    is_ai = _is_ai_player(white) or _is_ai_player(black)
    ai_level = white.get("aiLevel") if _is_ai_player(white) else (black.get("aiLevel") if _is_ai_player(black) else None)
    perf = rating.perf_for_match(variant, time_control)
    resolved_vstate = variant_state if variant_state is not None else play_rules.extract_variant_state(variant, start_fen)
    match: dict[str, Any] = {
        "id": _gen_id("match"),
        "variant": variant,
        "perf": perf,
        "timeControl": dict(time_control),
        "rated": False if is_ai else bool(rated),
        "white": dict(white),
        "black": dict(black),
        "startFen": start_fen,
        "ply": 0,
        "status": "playing",
        "result": None,
        "clocks": {"whiteMs": white_ms, "blackMs": black_ms},
        "createdAt": now,
        "clockUpdatedAt": now,
        "drawOfferSide": None,
        "rematchOfferSide": None,
        "takebackOfferSide": None,
        "arbiterId": white["id"],
    }
    if resolved_vstate is not None:
        match["variantState"] = resolved_vstate
    if tournament_id:
        match["tournamentId"] = str(tournament_id)
        match["berserkable"] = bool(berserkable)
        match["whiteBerserk"] = False
        match["blackBerserk"] = False
    if is_ai:
        match["isAi"] = True
        if ai_level is not None:
            match["aiLevel"] = int(ai_level)
    rec: dict[str, Any] = {
        "match": match,
        "fen": start_fen,
        "moves": [],
        "pos_keys": [_position_key(start_fen)],
        "chat": [],
        "addTimeCount": 0,
        "conditionalPremoves": {"w": {}, "b": {}},
        "anticheat": {"w": {"times": [], "instant": 0}, "b": {"times": [], "instant": 0}, "blur": {"w": 0, "b": 0}},
    }
    return match, rec


def _now_ms() -> int:
    return int(time.time() * 1000)


def _gen_id(prefix: str) -> str:
    return f"{prefix}-{uuid.uuid4().hex[:8]}"


def _validate_start_fen(fen: str, variant: str) -> str:
    """Strictly validate a FEN string (6 fields, 8x8 ranks; variant-aware for Phase 4)."""
    if not isinstance(fen, str) or len(fen) > 256:
        raise ValueError("invalid startFen")
    parts = fen.strip().split()
    checks_suffix: str | None = None
    if variant == "threeCheck" and len(parts) == 7 and _FEN_CHECKS_RE.match(parts[6]):
        checks_suffix = parts.pop()
    if len(parts) != 6:
        raise ValueError("invalid startFen")
    placement, turn, castling, ep, halfmove, fullmove = parts
    pocket_suffix: str | None = None
    if variant == "crazyhouse":
        bracket = re.search(r"\[([PNBRQpnbrq]*)\]$", placement)
        if bracket:
            pocket_suffix = f"[{bracket.group(1)}]"
            placement_board = placement[: bracket.start()]
        else:
            raw_ranks = placement.split("/")
            if len(raw_ranks) == 9 and _FEN_POCKET_RE.match(raw_ranks[8]):
                pocket_suffix = f"/{raw_ranks[8]}"
                placement_board = "/".join(raw_ranks[:8])
            else:
                placement_board = placement
    else:
        placement_board = placement

    ranks = placement_board.split("/")
    if len(ranks) != 8:
        raise ValueError("invalid startFen")
    white_kings = 0
    black_kings = 0
    for rank in ranks:
        squares = 0
        for ch in rank:
            if ch == "~" and variant == "crazyhouse":
                continue
            if ch in "12345678":
                squares += int(ch)
            elif ch in "pnbrqkPNBRQK":
                squares += 1
                if ch == "K":
                    white_kings += 1
                elif ch == "k":
                    black_kings += 1
            else:
                raise ValueError("invalid startFen")
        if squares != 8:
            raise ValueError("invalid startFen")
    if variant != "antichess" and (white_kings != 1 or black_kings != 1):
        raise ValueError("invalid startFen: exactly one king per side required")
    if not _FEN_TURN_RE.match(turn):
        raise ValueError("invalid startFen")
    castling_re = _FEN_960_CASTLING_RE if variant == "chess960" else _FEN_STD_CASTLING_RE
    if not castling_re.match(castling):
        raise ValueError("invalid startFen")
    if not _FEN_EP_RE.match(ep):
        raise ValueError("invalid startFen")
    if not halfmove.isdigit() or not fullmove.isdigit() or int(fullmove) == 0:
        raise ValueError("invalid startFen")
    canonical_placement = placement_board + (pocket_suffix or "")
    out_parts = [canonical_placement, turn, castling, ep, halfmove, fullmove]
    if checks_suffix:
        out_parts.append(checks_suffix)
    return " ".join(out_parts)


def _position_key(fen: str) -> str:
    """Canonical repetition key preserving variant castling letters."""
    parts = fen.strip().split()
    if len(parts) < 4:
        return fen.strip()
    return f"{parts[0]}|{parts[1]}|{parts[2]}|{parts[3]}"


def _pgn_escape(value: Any) -> str:
    """Sanitize a PGN header tag value against quote/newline tag injection."""
    text = str(value if value is not None else "")
    cleaned = "".join(" " if ch in "\r\n\t" else ch for ch in text if ord(ch) >= 32 or ch in "\r\n\t")
    cleaned = cleaned.replace("\\", "\\\\").replace('"', '\\"')
    return cleaned[:128]


def _parse_int_bound(raw: Any, name: str, minimum: int, maximum: int) -> int:
    if isinstance(raw, bool):
        raise ValueError(f"invalid {name}")
    try:
        value = int(raw)
    except (TypeError, ValueError) as exc:
        raise ValueError(f"invalid {name}") from exc
    if value < minimum or value > maximum:
        raise ValueError(f"{name} must be between {minimum} and {maximum}")
    return value


class PlayService:
    """Thread-safe play service with write-through restart-safe state."""

    def __init__(
        self,
        store: PlayStateStore | None = None,
        ratings: rating.RatingStore | None = None,
        *,
        account_service: Any = None,
        max_finished_cache: int = DEFAULT_MAX_FINISHED_CACHE,
    ) -> None:
        self.store = store if store is not None else PlayStateStore()
        self.ratings = ratings if ratings is not None else rating.RatingStore(self.store)
        self.account_service = account_service
        self._max_finished_cache = max(1, int(max_finished_cache))
        self._seeks: dict[str, dict[str, Any]] = {}
        self._records: dict[str, dict[str, Any]] = {}  # matchId -> record
        self._finished_order: list[str] = []  # oldest -> newest cached finished matchIds
        self._my_games: dict[str, list[dict[str, Any]]] = {}  # userId -> finished
        self._pool: dict[tuple[int, int, bool, str], list[dict[str, Any]]] = {}
        self._challenges: dict[str, dict[str, Any]] = {}
        self._lock = threading.Lock()
        self._subscribers: list[Callable[[dict[str, Any]], None]] = []
        self._ai_hooks: list[Callable[..., Any]] = []
        self._finish_hooks: list[Callable[..., Any]] = []
        self._review_queue: list[dict[str, Any]] = []
        self._restore_from_store()

    def attach_account_service(self, account_service: Any) -> None:
        with self._lock:
            self.account_service = account_service

    def _enrich_player(self, player: dict[str, Any], perf: str) -> dict[str, Any]:
        out = dict(player)
        if _is_ai_player(out):
            return out
        uid = str(out.get("id") or "")
        if self.account_service is not None and uid and not uid.startswith("guest-"):
            try:
                out["rating"] = self.account_service.get_perf_rating_value(uid, perf)
            except Exception:
                pass
        return out

    def _restore_from_store(self) -> None:
        data = self.store.load(max_finished=self._max_finished_cache)
        self._seeks = data["seeks"]
        self._records = data["records"]
        self._review_queue = data["review_queue"]
        self._challenges = dict(data.get("challenges") or {})
        self._my_games = {}
        self._finished_order = []
        for mid, rec in self._records.items():
            match = rec["match"]
            match.setdefault("takebackOfferSide", None)
            match.setdefault("createdAt", match.get("clockUpdatedAt", _now_ms()))
            match.setdefault("perf", rating.perf_for_match(match.get("variant"), match.get("timeControl")))
            rec.setdefault("addTimeCount", 0)
            rec.setdefault("conditionalPremoves", {"w": {}, "b": {}})
            if match["status"] == "finished":
                self._record_my_game(match)
                self._finished_order.append(mid)
        self._evict_finished_locked()
        self.ratings.load_from_dict(data["ratings"])

    def _evict_finished_locked(self) -> None:
        while len(self._finished_order) > self._max_finished_cache:
            oldest = self._finished_order.pop(0)
            rec = self._records.get(oldest)
            if rec is not None and rec["match"].get("status") == "finished":
                self._records.pop(oldest, None)

    def _track_finished_locked(self, match: dict[str, Any]) -> None:
        self._record_my_game(match)
        mid = match["id"]
        if mid not in self._finished_order:
            self._finished_order.append(mid)
        self._evict_finished_locked()

    def _commit(self, **kwargs) -> None:
        """Commit before any public event; recover memory if the write fails.

        Must always be called while ``self._lock`` is held.
        """
        try:
            self.store.commit(**kwargs)
        except Exception:
            self._restore_from_store()
            raise

    # ---- event subscription (for play_ws) ----

    def subscribe(self, cb: Callable[[dict[str, Any]], None]) -> Callable[[], None]:
        with self._lock:
            self._subscribers.append(cb)
        def unsub() -> None:
            with self._lock:
                if cb in self._subscribers:
                    self._subscribers.remove(cb)
        return unsub

    def _emit(self, event: dict[str, Any]) -> None:
        with self._lock:
            subs = list(self._subscribers)
        for cb in subs:
            try:
                cb(event)
            except Exception:
                pass

    def emit_external_event(self, event: dict[str, Any]) -> None:
        """Publish an external match event (e.g. game review progress/done) to WS subscribers."""
        self._emit(event)

    def register_ai_hook(self, callback: Callable[..., Any]) -> Callable[[], None]:
        """Register a callback invoked when an AI player is on move.

        Hooks survive `reset()` so startup wiring remains intact across tests;
        call the returned unsubscriber to remove a hook explicitly.
        """
        with self._lock:
            if callback not in self._ai_hooks:
                self._ai_hooks.append(callback)

        def unsub() -> None:
            with self._lock:
                if callback in self._ai_hooks:
                    self._ai_hooks.remove(callback)

        return unsub

    def _trigger_ai_hooks(self, match_id: str, record_snapshot: dict[str, Any]) -> None:
        with self._lock:
            hooks = list(self._ai_hooks)
        for cb in hooks:
            try:
                sig = inspect.signature(cb)
                params = [
                    p for p in sig.parameters.values()
                    if p.kind in (inspect.Parameter.POSITIONAL_ONLY, inspect.Parameter.POSITIONAL_OR_KEYWORD)
                ]
                has_varargs = any(p.kind == inspect.Parameter.VAR_POSITIONAL for p in sig.parameters.values())
                if has_varargs or len(params) >= 2:
                    cb(match_id, record_snapshot)
                else:
                    cb(match_id)
            except Exception as exc:
                log.warning("AI hook error for match %s: %s", match_id, exc)

    def register_finish_hook(self, callback: Callable[[dict[str, Any]], None]) -> Callable[[], None]:
        """Register a callback invoked after any match finishes (survives `reset()`)."""
        with self._lock:
            if callback not in self._finish_hooks:
                self._finish_hooks.append(callback)

        def unsub() -> None:
            with self._lock:
                if callback in self._finish_hooks:
                    self._finish_hooks.remove(callback)

        return unsub

    def _trigger_finish_hooks(self, match_snapshot: dict[str, Any]) -> None:
        with self._lock:
            hooks = list(self._finish_hooks)
        for cb in hooks:
            try:
                cb(dict(match_snapshot))
            except Exception as exc:
                log.warning("Finish hook error for match %s: %s", match_snapshot.get("id"), exc)

    def create_custom_match(
        self,
        white: dict[str, Any],
        black: dict[str, Any],
        *,
        variant: str = "standard",
        time_control: dict[str, Any] | None = None,
        rated: bool = False,
        start_fen: str | None = None,
        variant_state: dict[str, Any] | None = None,
        white_extra_ms: int = 0,
        black_extra_ms: int = 0,
        tournament_id: str | None = None,
        berserkable: bool = False,
        emit_type: str = "match.paired",
        emit: bool = True,
    ) -> dict[str, Any]:
        """Create and persist a match directly (used by tournaments & simuls)."""
        if variant not in _VALID_VARIANTS:
            raise ValueError("unsupported variant")
        tc = _normalize_time_control(
            time_control if isinstance(time_control, dict) else {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 0},
            default_base=180,
        )
        if start_fen:
            resolved_fen = _validate_start_fen(start_fen, variant)
        elif variant == "chess960":
            raise RuntimeError("native start position required for chess960")
        else:
            resolved_fen = play_rules.start_fen_for_variant(variant)

        perf = rating.perf_for_match(variant, tc)
        w_enriched = self._enrich_player(white, perf)
        b_enriched = self._enrich_player(black, perf)
        match, rec = _build_match_record(
            variant=variant,
            time_control=tc,
            rated=bool(rated),
            white=w_enriched,
            black=b_enriched,
            start_fen=resolved_fen,
            variant_state=variant_state,
            white_extra_ms=white_extra_ms,
            black_extra_ms=black_extra_ms,
            tournament_id=tournament_id,
            berserkable=berserkable,
        )
        with self._lock:
            self._records[match["id"]] = rec
            self._commit(matches={match["id"]: rec})
            match_copy = dict(match)
        metrics.play_match_started()
        if emit:
            evt: dict[str, Any] = {"type": emit_type, "match": match_copy}
            if tournament_id:
                evt["tournamentId"] = str(tournament_id)
            self._emit(evt)
        return match_copy

    def berserk_match(self, user: dict[str, Any], match_id: str) -> dict[str, Any]:
        """Activate Berserk for a participant before their 1st move in a berserkable tournament match."""
        with self._lock:
            rec = self._records.get(match_id)
            if rec is None:
                raise KeyError("match not found")
            match = rec["match"]
            if match["status"] != "playing":
                raise ValueError("match finished")
            color = self._user_color(match, user["id"])
            if color is None:
                raise PermissionError("not a participant")
            if not match.get("tournamentId") or not match.get("berserkable"):
                raise ValueError("match is not berserkable")
            tc = match.get("timeControl") or {}
            base_s = int(tc.get("baseSeconds") or 0)
            if base_s <= 0 or tc.get("kind") == "correspondence":
                raise ValueError("cannot berserk this time control")
            plies = len(rec["moves"])
            if (color == "w" and plies >= 1) or (color == "b" and plies >= 2):
                raise ValueError("berserk only allowed before your first move")
            berserk_key = "whiteBerserk" if color == "w" else "blackBerserk"
            if match.get(berserk_key):
                raise ValueError("already berserked")
            clock_key = "whiteMs" if color == "w" else "blackMs"
            half_base_ms = max(1000, (base_s * 1000) // 2)
            match["clocks"][clock_key] = min(int(match["clocks"][clock_key]), half_base_ms)
            match[berserk_key] = True
            match["clockUpdatedAt"] = _now_ms()
            self._commit(matches={match_id: rec})
            clocks_copy = dict(match["clocks"])
            w_b = bool(match.get("whiteBerserk"))
            b_b = bool(match.get("blackBerserk"))
        self._emit({"type": "match.berserk", "matchId": match_id, "side": color, "clocks": clocks_copy})
        self._emit({"type": "match.clock", "matchId": match_id, "clocks": clocks_copy, "berserkBy": color})
        return {
            "ok": True,
            "matchId": match_id,
            "side": color,
            "clocks": clocks_copy,
            "whiteBerserk": w_b,
            "blackBerserk": b_b,
        }

    # ---- quick pairing pool ----

    def join_pool(
        self,
        user: dict[str, Any],
        *,
        base_seconds: int,
        increment_seconds: int,
        rated: bool = False,
        variant: str = "standard",
        is_guest: bool = False,
        start_fen: str | None = None,
    ) -> dict[str, Any]:
        base_s = _parse_int_bound(base_seconds, "baseSeconds", 0, _MAX_BASE_SECONDS)
        inc_s = _parse_int_bound(increment_seconds, "incrementSeconds", 0, _MAX_INCREMENT_SECONDS)
        if variant not in _VALID_VARIANTS:
            raise ValueError("unsupported variant")
        rated_flag = bool(rated)
        if rated_flag and (is_guest or str(user["id"]).startswith("guest-")):
            raise PermissionError("rated_requires_auth")
        if start_fen is not None:
            validated_fen: str | None = _validate_start_fen(start_fen, variant)
        elif variant == "chess960":
            validated_fen = None
        else:
            validated_fen = play_rules.start_fen_for_variant(variant)

        bucket_key = (base_s, inc_s, rated_flag, variant)
        pool_key = f"{base_s}+{inc_s}:{'rated' if rated_flag else 'casual'}:{variant}"
        tc = {
            "kind": _infer_tc_kind(base_s, inc_s),
            "baseSeconds": base_s,
            "incrementSeconds": inc_s,
        }

        paired_match: dict[str, Any] | None = None
        with self._lock:
            # A player may wait in at most one quick-pairing bucket at a time.
            self._remove_from_pool_locked(user["id"])
            queue = self._pool.get(bucket_key, [])
            opponent_idx = next(
                (i for i, e in enumerate(queue) if e["user"]["id"] != user["id"]),
                None,
            )
            if opponent_idx is not None:
                opponent_entry = queue.pop(opponent_idx)
                if not queue:
                    self._pool.pop(bucket_key, None)
                match_start_fen = validated_fen or opponent_entry.get("startFen")
                if not match_start_fen:
                    if variant != "standard":
                        raise RuntimeError(f"native start position required for {variant}")
                    match_start_fen = START_FEN
                opponent_user = opponent_entry["user"]
                perf = rating.perf_for_match(variant, tc)
                u_enriched = self._enrich_player(user, perf)
                opp_enriched = self._enrich_player(opponent_user, perf)
                if random.random() < 0.5:
                    white, black = u_enriched, opp_enriched
                else:
                    white, black = opp_enriched, u_enriched
                match, rec = _build_match_record(
                    variant=variant,
                    time_control=tc,
                    rated=rated_flag,
                    white=white,
                    black=black,
                    start_fen=match_start_fen,
                )
                self._records[match["id"]] = rec
                self._commit(matches={match["id"]: rec})
                paired_match = dict(match)
            else:
                entry = {
                    "entryId": _gen_id("pool"),
                    "poolKey": pool_key,
                    "user": dict(user),
                    "isGuest": is_guest,
                    "startFen": validated_fen,
                    "joinedAt": _now_ms(),
                }
                self._pool.setdefault(bucket_key, []).append(entry)
                return {
                    "status": "waiting",
                    "poolKey": pool_key,
                    "entryId": entry["entryId"],
                }

        metrics.play_match_started()
        self._emit({"type": "match.paired", "match": paired_match})
        return {"status": "paired", "match": paired_match}

    def _remove_from_pool_locked(self, user_id: str) -> bool:
        removed = False
        empty_keys: list[tuple[int, int, bool, str]] = []
        for k, queue in self._pool.items():
            before = len(queue)
            queue[:] = [e for e in queue if e["user"]["id"] != user_id]
            if len(queue) != before:
                removed = True
            if not queue:
                empty_keys.append(k)
        for k in empty_keys:
            self._pool.pop(k, None)
        return removed

    def leave_pool(self, user_id: str) -> bool:
        with self._lock:
            return self._remove_from_pool_locked(user_id)

    # ---- friend challenge links & direct user challenges ----

    def _challenge_view(self, ch: dict[str, Any], now: int | None = None) -> dict[str, Any]:
        ts = _now_ms() if now is None else now
        status = ch["status"]
        if status == "open" and ts >= ch["expiresAt"]:
            status = "expired"
        view = {
            "id": ch["id"],
            "url": f"/challenge/{ch['id']}",
            "challenger": dict(ch["challenger"]),
            "timeControl": dict(ch["timeControl"]),
            "variant": ch["variant"],
            "color": ch["color"],
            "rated": bool(ch["rated"]),
            "startFen": ch["startFen"],
            "status": status,
            "matchId": ch.get("matchId"),
            "createdAt": ch["createdAt"],
            "expiresAt": ch["expiresAt"],
        }
        if ch.get("targetUserId"):
            view["targetUserId"] = ch["targetUserId"]
        if ch.get("targetUsername"):
            view["targetUsername"] = ch["targetUsername"]
        return view

    def create_challenge(
        self,
        user: dict[str, Any],
        payload: dict[str, Any],
        *,
        is_guest: bool = False,
        target_user: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        tc = _normalize_time_control(payload.get("timeControl") or {}, default_base=300)
        variant = payload.get("variant", "standard")
        if variant not in _VALID_VARIANTS:
            raise ValueError("unsupported variant")
        rated = bool(payload.get("rated", False))
        if rated and (is_guest or str(user["id"]).startswith("guest-")):
            raise PermissionError("rated_requires_auth")
        if target_user is not None:
            if is_guest or str(user["id"]).startswith("guest-"):
                raise PermissionError("auth_required")
            if target_user["id"] == user["id"]:
                raise ValueError("cannot challenge yourself")
        color = _normalize_color(payload.get("color", "random"))

        raw_start_fen = payload.get("startFen")
        if variant == "chess960" and not raw_start_fen:
            raise RuntimeError(f"native start position required for {variant}")
        if raw_start_fen:
            start_fen = _validate_start_fen(raw_start_fen, variant)
            if rated and variant == "standard" and start_fen != START_FEN:
                raise ValueError("custom startFen is not allowed for rated challenges")
        else:
            start_fen = play_rules.start_fen_for_variant(variant)

        perf = rating.perf_for_match(variant, tc)
        challenger_enriched = self._enrich_player(user, perf)
        now = _now_ms()
        challenge: dict[str, Any] = {
            "id": _gen_id("chal"),
            "challenger": challenger_enriched,
            "timeControl": tc,
            "variant": variant,
            "color": color,
            "rated": rated,
            "startFen": start_fen,
            "status": "open",
            "matchId": None,
            "createdAt": now,
            "expiresAt": now + _CHALLENGE_TTL_MS,
        }
        if target_user is not None:
            challenge["targetUserId"] = str(target_user["id"])
            challenge["targetUsername"] = str(target_user["username"])
        with self._lock:
            self._challenges[challenge["id"]] = challenge
            self._commit(challenges={challenge["id"]: challenge})
            view = self._challenge_view(challenge, now)
        if target_user is not None:
            self._emit({"type": "challenge.received", "challenge": view})
        return view

    def list_incoming_challenges(self, user_id: str) -> list[dict[str, Any]]:
        now = _now_ms()
        with self._lock:
            items: list[dict[str, Any]] = []
            expired_dirty: dict[str, dict[str, Any]] = {}
            for cid, ch in self._challenges.items():
                if ch.get("targetUserId") != user_id:
                    continue
                if ch["status"] == "open" and now >= ch["expiresAt"]:
                    ch["status"] = "expired"
                    expired_dirty[cid] = ch
                    continue
                if ch["status"] == "open":
                    items.append(self._challenge_view(ch, now))
            if expired_dirty:
                self._commit(challenges=expired_dirty)
        items.sort(key=lambda c: -int(c.get("createdAt") or 0))
        return items

    def list_outgoing_challenges(self, user_id: str) -> list[dict[str, Any]]:
        now = _now_ms()
        with self._lock:
            items: list[dict[str, Any]] = []
            expired_dirty: dict[str, dict[str, Any]] = {}
            for cid, ch in self._challenges.items():
                if ch["challenger"]["id"] != user_id:
                    continue
                if ch["status"] == "open" and now >= ch["expiresAt"]:
                    ch["status"] = "expired"
                    expired_dirty[cid] = ch
                    continue
                if ch["status"] == "open":
                    items.append(self._challenge_view(ch, now))
            if expired_dirty:
                self._commit(challenges=expired_dirty)
        items.sort(key=lambda c: -int(c.get("createdAt") or 0))
        return items

    def get_challenge(self, challenge_id: str) -> dict[str, Any] | None:
        with self._lock:
            ch = self._challenges.get(challenge_id)
            if ch is None:
                return None
            now = _now_ms()
            if ch["status"] == "open" and now >= ch["expiresAt"]:
                ch["status"] = "expired"
                self._commit(challenges={challenge_id: ch})
            return self._challenge_view(ch, now)

    def accept_challenge(
        self,
        user: dict[str, Any],
        challenge_id: str,
        *,
        is_guest: bool = False,
    ) -> dict[str, Any]:
        with self._lock:
            ch = self._challenges.get(challenge_id)
            if ch is None:
                raise KeyError("challenge not found")
            now = _now_ms()
            if ch["status"] == "open" and now >= ch["expiresAt"]:
                ch["status"] = "expired"
                self._commit(challenges={challenge_id: ch})
                raise ValueError("challenge expired")
            if ch["status"] != "open":
                raise ValueError(f"challenge is {ch['status']}")
            if ch["challenger"]["id"] == user["id"]:
                raise ValueError("cannot accept own challenge")
            if ch.get("targetUserId") and ch["targetUserId"] != user["id"]:
                raise PermissionError("challenge_wrong_target")
            if ch.get("rated") and (is_guest or str(user["id"]).startswith("guest-")):
                raise PermissionError("rated_requires_auth")

            perf = rating.perf_for_match(ch["variant"], ch["timeControl"])
            challenger = self._enrich_player(ch["challenger"], perf)
            accepter = self._enrich_player(user, perf)
            if ch["color"] == "white":
                white, black = challenger, accepter
            elif ch["color"] == "black":
                white, black = accepter, challenger
            else:
                if random.random() < 0.5:
                    white, black = challenger, accepter
                else:
                    white, black = accepter, challenger

            match, rec = _build_match_record(
                variant=ch["variant"],
                time_control=ch["timeControl"],
                rated=bool(ch["rated"]),
                white=white,
                black=black,
                start_fen=ch["startFen"],
            )
            ch["status"] = "accepted"
            ch["matchId"] = match["id"]
            self._records[match["id"]] = rec
            self._commit(matches={match["id"]: rec}, challenges={challenge_id: ch})
            match_copy = dict(match)

        metrics.play_match_started()
        self._emit({"type": "match.paired", "match": match_copy})
        return match_copy

    def decline_challenge(self, user_id: str, challenge_id: str) -> dict[str, Any]:
        with self._lock:
            ch = self._challenges.get(challenge_id)
            if ch is None:
                raise KeyError("challenge not found")
            if not ch.get("targetUserId") or ch["targetUserId"] != user_id:
                raise PermissionError("not your challenge")
            now = _now_ms()
            if ch["status"] == "open" and now >= ch["expiresAt"]:
                ch["status"] = "expired"
                self._commit(challenges={challenge_id: ch})
                raise ValueError("challenge expired")
            if ch["status"] != "open":
                raise ValueError(f"challenge is {ch['status']}")
            ch["status"] = "declined"
            challenger_id = str(ch["challenger"]["id"])
            self._commit(challenges={challenge_id: ch})
        self._emit({
            "type": "challenge.declined",
            "challengeId": challenge_id,
            "challengerId": challenger_id,
            "targetUserId": user_id,
        })
        return {"ok": True, "challengeId": challenge_id, "status": "declined"}

    def cancel_challenge(self, user_id: str, challenge_id: str) -> None:
        with self._lock:
            ch = self._challenges.get(challenge_id)
            if ch is None:
                raise KeyError("challenge not found")
            if ch["challenger"]["id"] != user_id:
                raise PermissionError("not your challenge")
            if ch["status"] != "open":
                raise ValueError(f"challenge is {ch['status']}")
            ch["status"] = "cancelled"
            self._commit(challenges={challenge_id: ch})

    # ---- AI matches ----

    def create_ai_match(
        self,
        user: dict[str, Any],
        *,
        level: int,
        color: str = "random",
        variant: str = "standard",
        time_control: dict[str, Any] | None = None,
        start_fen: str | None = None,
    ) -> dict[str, Any]:
        lvl = _parse_int_bound(level, "level", 1, 8)
        if variant not in _VALID_VARIANTS:
            raise ValueError("unsupported variant")
        norm_color = _normalize_color(color)
        tc_raw = time_control if isinstance(time_control, dict) else {"kind": "unlimited", "baseSeconds": 0, "incrementSeconds": 0}
        base_seconds = _parse_int_bound(tc_raw.get("baseSeconds", 0), "baseSeconds", 0, _MAX_BASE_SECONDS)
        inc_seconds = _parse_int_bound(tc_raw.get("incrementSeconds", 0), "incrementSeconds", 0, _MAX_INCREMENT_SECONDS)
        tc_kind = str(tc_raw.get("kind") or _infer_tc_kind(base_seconds, inc_seconds)).strip()[:24] or _infer_tc_kind(base_seconds, inc_seconds)
        tc = {"kind": tc_kind, "baseSeconds": base_seconds, "incrementSeconds": inc_seconds}

        if variant == "chess960" and not start_fen:
            raise RuntimeError(f"native start position required for {variant}")
        if start_fen:
            validated_fen = _validate_start_fen(start_fen, variant)
        else:
            validated_fen = play_rules.start_fen_for_variant(variant)

        ai_player = {
            "id": f"ai-stockfish-L{lvl}",
            "name": f"Stockfish Level {lvl}",
            "rating": _AI_RATINGS[lvl - 1],
            "isGuest": False,
            "isAi": True,
            "aiLevel": lvl,
        }
        if norm_color == "white":
            white, black = user, ai_player
        elif norm_color == "black":
            white, black = ai_player, user
        else:
            if random.random() < 0.5:
                white, black = user, ai_player
            else:
                white, black = ai_player, user

        match, rec = _build_match_record(
            variant=variant,
            time_control=tc,
            rated=False,
            white=white,
            black=black,
            start_fen=validated_fen,
        )
        with self._lock:
            self._records[match["id"]] = rec
            self._commit(matches={match["id"]: rec})
            match_copy = dict(match)
            rec_snapshot = self._snapshot_record_locked(rec)

        metrics.play_match_started()
        self._emit({"type": "match.paired", "match": match_copy})

        parts = validated_fen.split()
        side_to_move = "w" if (len(parts) > 1 and parts[1] == "w") else "b"
        mover = match_copy["white"] if side_to_move == "w" else match_copy["black"]
        if _is_ai_player(mover):
            self._trigger_ai_hooks(match_copy["id"], rec_snapshot)
        return match_copy

    def _snapshot_record_locked(self, rec: dict[str, Any]) -> dict[str, Any]:
        return {
            "match": dict(rec["match"]),
            "fen": rec["fen"],
            "moves": [dict(m) for m in rec["moves"]],
            "pos_keys": list(rec.get("pos_keys", [])),
            "addTimeCount": int(rec.get("addTimeCount", 0)),
        }

    def get_match_record(self, match_id: str) -> dict[str, Any] | None:
        with self._lock:
            rec = self._get_record_locked(match_id)
            return self._snapshot_record_locked(rec) if rec else None

    # ---- live games & TV ----

    def list_live_matches(
        self,
        spectator_counts: dict[str, int] | None = None,
        *,
        limit: int = 50,
    ) -> list[dict[str, Any]]:
        counts = spectator_counts or {}
        with self._lock:
            items: list[tuple[float, int, dict[str, Any]]] = []
            for mid, rec in self._records.items():
                m = rec["match"]
                if m["status"] != "playing":
                    continue
                w_rating = int(m["white"].get("rating") or 1500)
                b_rating = int(m["black"].get("rating") or 1500)
                avg_rating = (w_rating + b_rating) / 2.0
                updated = int(m.get("clockUpdatedAt") or 0)
                summary = {
                    **dict(m),
                    "movesCount": len(rec["moves"]),
                    "spectators": int(counts.get(mid, 0)),
                }
                items.append((avg_rating, updated, summary))
        items.sort(key=lambda t: (-t[0], -t[1]))
        return [t[2] for t in items[: max(1, limit)]]

    def get_tv_match(self, spectator_counts: dict[str, int] | None = None) -> dict[str, Any]:
        live = self.list_live_matches(spectator_counts, limit=1)
        if not live:
            return {"match": None, "moves": [], "spectators": 0}
        featured = live[0]
        moves = self.get_match_moves(featured["id"])
        return {
            "match": featured,
            "moves": moves,
            "spectators": int(featured.get("spectators", 0)),
        }

    # ---- seeks ----

    def list_seeks(self, exclude_user_id: str) -> list[dict[str, Any]]:
        with self._lock:
            return [
                dict(s)
                for s in self._seeks.values()
                if s["owner"]["id"] != exclude_user_id and not s.get("accepted")
            ]

    def list_my_seeks(self, user_id: str) -> list[dict[str, Any]]:
        with self._lock:
            return [
                dict(s)
                for s in self._seeks.values()
                if s["owner"]["id"] == user_id and not s.get("accepted")
            ]

    def create_seek(self, user: dict[str, Any], payload: dict[str, Any]) -> dict[str, Any]:
        tc = _normalize_time_control(payload.get("timeControl") or {}, default_base=180)
        variant = payload.get("variant", "standard")
        if variant not in _VALID_VARIANTS:
            raise ValueError("unsupported variant")
        rated = bool(payload.get("rated", False))
        color = payload.get("color", "random")
        if color not in _VALID_COLORS:
            raise ValueError("invalid color")

        rating_range = payload.get("ratingRange")
        validated_range: list[int] | None = None
        if rating_range is not None:
            if not isinstance(rating_range, (list, tuple)) or len(rating_range) != 2:
                raise ValueError("invalid ratingRange")
            lo = _parse_int_bound(rating_range[0], "ratingRange[0]", 0, 4000)
            hi = _parse_int_bound(rating_range[1], "ratingRange[1]", 0, 4000)
            if lo > hi:
                raise ValueError("ratingRange min must not exceed max")
            validated_range = [lo, hi]

        raw_start_fen = payload.get("startFen")
        if variant == "chess960" and not raw_start_fen:
            raise RuntimeError(f"native start position required for {variant}")
        if raw_start_fen:
            start_fen = _validate_start_fen(raw_start_fen, variant)
            if rated and variant == "standard" and start_fen != START_FEN:
                raise ValueError("custom startFen is not allowed for rated standard seeks")
        else:
            start_fen = play_rules.start_fen_for_variant(variant)

        perf = rating.perf_for_match(variant, tc)
        owner_enriched = self._enrich_player(user, perf)
        seek = {
            "id": _gen_id("seek"),
            "owner": owner_enriched,
            "timeControl": tc,
            "variant": variant,
            "rated": rated,
            "color": color,
            "ratingRange": validated_range,
            "startFen": start_fen,
            "createdAt": _now_ms(),
            "accepted": False,
        }
        with self._lock:
            self._seeks[seek["id"]] = seek
            self._commit(seeks={seek["id"]: seek})
        public = dict(seek)
        public.pop("accepted", None)
        metrics.play_seek_opened()
        self._emit({"type": "seek.created", "seek": public})
        return public

    def cancel_seek(self, user_id: str, seek_id: str) -> None:
        with self._lock:
            s = self._seeks.get(seek_id)
            if s is None:
                raise KeyError("seek not found")
            if s["owner"]["id"] != user_id:
                raise PermissionError("not your seek")
            del self._seeks[seek_id]
            self._commit(delete_seeks=[seek_id])
        metrics.play_seek_closed()
        self._emit({"type": "seek.cancelled", "seekId": seek_id})

    # ---- pairing ----

    def accept_seek(self, user: dict[str, Any], seek_id: str, *, is_guest: bool = False) -> dict[str, Any]:
        with self._lock:
            s = self._seeks.get(seek_id)
            if s is None:
                raise KeyError("seek not found")
            if s["owner"]["id"] == user["id"]:
                raise ValueError("cannot accept own seek")
            if s.get("accepted"):
                raise ValueError("seek already accepted")
            if s.get("rated") and (is_guest or str(user["id"]).startswith("guest-")):
                raise PermissionError("rated_requires_auth")
            perf = rating.perf_for_match(s["variant"], s["timeControl"])
            rating_range = s.get("ratingRange")
            if isinstance(rating_range, (list, tuple)) and len(rating_range) == 2:
                if self.account_service is not None and not str(user["id"]).startswith("guest-"):
                    accepter_rating = float(self.account_service.get_perf_rating_value(user["id"], perf))
                else:
                    accepter_rating = self.ratings.get_rating_value(
                        user["id"], s["variant"], s["timeControl"]["kind"]
                    )
                if accepter_rating < rating_range[0] or accepter_rating > rating_range[1]:
                    raise ValueError("rating outside seek range")
            owner = self._enrich_player(s["owner"], perf)
            accepter = self._enrich_player(user, perf)
            if s["color"] in ("b", "black"):
                white, black = accepter, owner
            elif s["color"] in ("w", "white"):
                white, black = owner, accepter
            else:
                if random.random() < 0.5:
                    white, black = accepter, owner
                else:
                    white, black = owner, accepter
            match, rec = _build_match_record(
                variant=s["variant"],
                time_control=s["timeControl"],
                rated=bool(s["rated"]),
                white=white,
                black=black,
                start_fen=s["startFen"],
            )
            self._records[match["id"]] = rec
            self._remove_from_pool_locked(user["id"])
            self._remove_from_pool_locked(owner["id"])
            s["accepted"] = True
            del self._seeks[seek_id]
            self._commit(matches={match["id"]: self._records[match["id"]]}, delete_seeks=[seek_id])
            match_copy = dict(match)
        metrics.play_seek_closed()
        metrics.play_match_started()
        self._emit({"type": "seek.cancelled", "seekId": seek_id})
        self._emit({"type": "match.paired", "match": match_copy})
        return match_copy

    # ---- matches ----

    def _get_record_locked(self, match_id: str) -> dict[str, Any] | None:
        rec = self._records.get(match_id)
        if rec is None and self.store.enabled:
            rec = self.store.load_match(match_id)
        return rec

    def find_active_match_for_user(self, user_id: str) -> str | None:
        with self._lock:
            correspondence_mid: str | None = None
            for mid, rec in self._records.items():
                m = rec["match"]
                if m["status"] == "playing" and user_id in (m["white"]["id"], m["black"]["id"]):
                    if m.get("timeControl", {}).get("kind") == "correspondence":
                        if correspondence_mid is None:
                            correspondence_mid = mid
                    else:
                        return mid
            return correspondence_mid

    def get_match(self, match_id: str) -> dict[str, Any] | None:
        with self._lock:
            rec = self._get_record_locked(match_id)
            return dict(rec["match"]) if rec else None

    def get_match_moves(self, match_id: str) -> list[dict[str, Any]]:
        with self._lock:
            rec = self._get_record_locked(match_id)
            return list(rec["moves"]) if rec else []

    def get_match_fen(self, match_id: str) -> tuple[str, str]:
        with self._lock:
            rec = self._records.get(match_id)
            if rec is None:
                raise KeyError("match not found")
            return rec["fen"], rec["match"]["variant"]

    def _expire_if_flagged_locked(
        self, rec: dict[str, Any], side: str, now: int
    ) -> tuple[dict[str, Any], dict[str, int], dict[str, Any] | None] | None:
        match = rec["match"]
        if match["timeControl"]["baseSeconds"] <= 0:
            return None
        elapsed = max(0, now - match["clockUpdatedAt"])
        remaining = (match["clocks"]["whiteMs"] if side == "w" else match["clocks"]["blackMs"]) - elapsed
        if remaining > 0:
            return None
        result = {"kind": "timeout", "winner": "b" if side == "w" else "w"}
        match["status"] = "finished"
        match["result"] = result
        match["drawOfferSide"] = None
        match["takebackOfferSide"] = None
        if side == "w":
            match["clocks"]["whiteMs"] = 0
        else:
            match["clocks"]["blackMs"] = 0
        match["clockUpdatedAt"] = now
        rating_changes = self._finish_match_effects_locked(rec, result, now)
        self._track_finished_locked(match)
        self._commit(matches={match["id"]: rec}, ratings=rating_changes)
        rc_copy = dict(match["ratingChanges"]) if match.get("ratingChanges") else None
        return dict(result), dict(match["clocks"]), rc_copy

    def prepare_move(self, user: dict[str, Any], match_id: str) -> tuple[str, str]:
        """Authorize a move attempt before invoking external native validation."""
        timeout_emit: tuple[dict[str, Any], dict[str, int], dict[str, Any] | None] | None = None
        with self._lock:
            rec = self._records.get(match_id)
            if rec is None:
                raise KeyError("match not found")
            match = rec["match"]
            if match["status"] != "playing":
                raise ValueError("match finished")
            color = self._user_color(match, user["id"])
            if color is None:
                raise PermissionError("not a participant")
            parts = rec["fen"].split()
            side = "w" if (len(parts) > 1 and parts[1] == "w") else "b"
            if color != side:
                raise ValueError("not your turn")
            timeout_emit = self._expire_if_flagged_locked(rec, side, _now_ms())
            if timeout_emit is None:
                return rec["fen"], match["variant"]
            match_snap = dict(match)
        result_copy, clocks_copy, rc_copy = timeout_emit
        metrics.play_match_finished()
        metrics.play_timeout()
        self._emit(_finish_event(match_id, result_copy, clocks_copy, rc_copy))
        self._trigger_finish_hooks(match_snap)
        raise ValueError("match finished (timeout)")

    def _user_color(self, match: dict[str, Any], user_id: str) -> str | None:
        if match["white"]["id"] == user_id:
            return "w"
        if match["black"]["id"] == user_id:
            return "b"
        return None

    # ---- correspondence conditional premoves ----

    def set_conditional_premoves(
        self,
        user: dict[str, Any],
        match_id: str,
        conditions: dict[str, Any],
    ) -> dict[str, Any]:
        if not isinstance(conditions, dict):
            raise ValueError("conditions must be an object")
        if len(conditions) > _MAX_CONDITIONAL_PREMOVES:
            raise ValueError(f"at most {_MAX_CONDITIONAL_PREMOVES} conditional premoves allowed")
        cleaned: dict[str, str] = {}
        for k, v in conditions.items():
            if not isinstance(k, str) or not isinstance(v, str):
                raise ValueError("conditional premove entries must be UCI move strings")
            ek = k.strip().lower()
            ev = v.strip().lower()
            if not _UCI_MOVE_RE.fullmatch(ek) or not _UCI_MOVE_RE.fullmatch(ev):
                raise ValueError(f"invalid UCI move in conditional premoves: {k!r} -> {v!r}")
            cleaned[ek] = ev
        with self._lock:
            rec = self._records.get(match_id)
            if rec is None:
                raise KeyError("match not found")
            match = rec["match"]
            color = self._user_color(match, user["id"])
            if color is None:
                raise PermissionError("not a participant")
            if match["status"] != "playing":
                raise ValueError("match finished")
            if match["timeControl"].get("kind") != "correspondence":
                raise ValueError("conditional premoves are only supported in correspondence matches")
            rec.setdefault("conditionalPremoves", {"w": {}, "b": {}})[color] = cleaned
            self._commit(matches={match_id: rec})
        return {"conditions": dict(cleaned)}

    def clear_conditional_premoves(self, user: dict[str, Any], match_id: str) -> dict[str, Any]:
        with self._lock:
            rec = self._records.get(match_id)
            if rec is None:
                raise KeyError("match not found")
            match = rec["match"]
            color = self._user_color(match, user["id"])
            if color is None:
                raise PermissionError("not a participant")
            rec.setdefault("conditionalPremoves", {"w": {}, "b": {}})[color] = {}
            self._commit(matches={match_id: rec})
        return {"ok": True}

    def get_conditional_premoves(self, user: dict[str, Any], match_id: str) -> dict[str, Any]:
        with self._lock:
            rec = self._records.get(match_id)
            if rec is None:
                raise KeyError("match not found")
            match = rec["match"]
            color = self._user_color(match, user["id"])
            if color is None:
                raise PermissionError("not a participant")
            conds = rec.get("conditionalPremoves", {}).get(color, {})
            return {"conditions": dict(conds)}

    def submit_move(
        self,
        user: dict[str, Any],
        match_id: str,
        uci: str,
        *,
        validated=None,
        expected_fen: str | None = None,
        _chain_depth: int = 0,
    ) -> dict[str, Any]:
        # Defensive support if an external caller passes (match_id, user, uci).
        if isinstance(user, str) and isinstance(match_id, dict):
            user, match_id = match_id, user  # type: ignore[assignment]
        with self._lock:
            rec = self._records.get(match_id)
            if rec is None:
                raise KeyError("match not found")
            match = rec["match"]
            if match["status"] != "playing":
                raise ValueError("match finished")
            color = self._user_color(match, user["id"])
            if color is None:
                raise PermissionError("not a participant")
            parts = rec["fen"].split()
            side = "w" if (len(parts) > 1 and parts[1] == "w") else "b"
            if color != side:
                raise ValueError("not your turn")
            if expected_fen is not None and rec["fen"] != expected_fen:
                raise ValueError("position changed")
            fen = rec["fen"]
            variant = match["variant"]

        if validated is None:
            if variant == "standard":
                result = play_rules.make_move(fen, uci)
            elif variant == "kingOfTheHill":
                result = play_rules.make_koth_move(fen, uci)
            else:
                raise RuntimeError(f"native rules required for {variant}")
        else:
            result = validated
        if not result.legal:
            raise ValueError("illegal move")

        timeout_emit: tuple[dict[str, Any], dict[str, int], dict[str, Any] | None] | None = None
        timeout_match_snap: dict[str, Any] | None = None
        ai_trigger_snapshot: dict[str, Any] | None = None
        pending_conditional: dict[str, Any] | None = None
        rc_copy: dict[str, Any] | None = None
        variant_state_copy: dict[str, Any] | None = None
        with self._lock:
            rec = self._records.get(match_id)
            if rec is None or rec["match"]["status"] != "playing":
                raise ValueError("match no longer active")
            # A concurrent request may have validated the same position (or an
            # async Chess960 validation may have completed after plies advanced).
            if rec["fen"] != fen or (expected_fen is not None and rec["fen"] != expected_fen):
                raise ValueError("position changed")
            match = rec["match"]
            # Server-authoritative clock check & update.
            now = _now_ms()
            timeout_emit = self._expire_if_flagged_locked(rec, side, now)
            if timeout_emit is not None:
                timeout_match_snap = dict(match)
            if timeout_emit is None:
                white_ms_before = int(match["clocks"]["whiteMs"])
                black_ms_before = int(match["clocks"]["blackMs"])
                elapsed = max(0, now - match["clockUpdatedAt"])
                if match["timeControl"].get("kind") == "correspondence":
                    full_ms = _correspondence_full_ms(match["timeControl"])
                    if side == "w":
                        match["clocks"]["whiteMs"] = full_ms
                    else:
                        match["clocks"]["blackMs"] = full_ms
                elif match["timeControl"]["baseSeconds"] > 0:
                    berserked = bool(match.get("whiteBerserk") if side == "w" else match.get("blackBerserk"))
                    inc_ms = 0 if berserked else int(match["timeControl"]["incrementSeconds"]) * 1000
                    if side == "w":
                        match["clocks"]["whiteMs"] = max(0, match["clocks"]["whiteMs"] - elapsed + inc_ms)
                    else:
                        match["clocks"]["blackMs"] = max(0, match["clocks"]["blackMs"] - elapsed + inc_ms)
                match["clockUpdatedAt"] = now
                match["takebackOfferSide"] = None
                next_vstate = getattr(result, "variant_state", None)
                if next_vstate is None and result.fen:
                    next_vstate = play_rules.extract_variant_state(variant, result.fen)
                if next_vstate is not None:
                    match["variantState"] = next_vstate
                    variant_state_copy = dict(next_vstate)
                move = {
                    "ply": len(rec["moves"]) + 1,
                    "san": result.san,
                    "uci": uci,
                    "fen": result.fen,
                    "fenBefore": fen,
                    "whiteMsBefore": white_ms_before,
                    "blackMsBefore": black_ms_before,
                    "clockMsAfter": match["clocks"]["whiteMs"] if side == "w" else match["clocks"]["blackMs"],
                    "latencyMs": elapsed,
                }
                rec["moves"].append(move)
                rec["fen"] = result.fen
                pos_keys = rec.setdefault("pos_keys", [])
                pos_key = _position_key(result.fen)
                pos_keys.append(pos_key)
                match["ply"] = len(rec["moves"])
                flag_reason = self._track_anticheat(rec, side, elapsed)
                finish = None
                res_winner = getattr(result, "winner", None)
                res_term = getattr(result, "termination", None)
                res_vstatus = getattr(result, "variant_status", None)
                if res_winner in ("w", "b") and not result.checkmate:
                    finish = {
                        "kind": "variant",
                        "winner": res_winner,
                        "reason": res_term or res_vstatus or variant,
                    }
                elif result.checkmate:
                    finish = {"kind": "mate", "winner": res_winner or side}
                elif result.stalemate:
                    finish = {"kind": "draw", "reason": "stalemate"}
                elif result.draw:
                    finish = {"kind": "draw", "reason": result.draw}
                elif pos_keys.count(pos_key) >= 3:
                    finish = {"kind": "draw", "reason": "threefold"}
                if finish:
                    match["status"] = "finished"
                    match["result"] = finish
                    match["drawOfferSide"] = None
                    match["takebackOfferSide"] = None
                    rating_changes = self._finish_match_effects_locked(rec, finish, now)
                    self._track_finished_locked(match)
                    rc_copy = dict(match["ratingChanges"]) if match.get("ratingChanges") else None
                else:
                    rating_changes = {}
                    if match["timeControl"].get("kind") == "correspondence":
                        next_side_cond = "b" if side == "w" else "w"
                        cond_map = rec.setdefault("conditionalPremoves", {"w": {}, "b": {}})
                        next_conds = cond_map.get(next_side_cond) or {}
                        matched_reply = next_conds.get(str(uci).strip().lower())
                        cond_map[next_side_cond] = {}
                        cond_map[side] = {}
                        if matched_reply and _chain_depth < _MAX_AUTO_PREMOVE_CHAIN:
                            next_player = match["white"] if next_side_cond == "w" else match["black"]
                            pending_conditional = {
                                "user": dict(next_player),
                                "uci": matched_reply,
                                "fen": result.fen,
                                "variant": match["variant"],
                                "chainDepth": _chain_depth + 1,
                            }
                self._commit(matches={match_id: rec}, ratings=rating_changes)
                match_copy = dict(match)
                move_copy = dict(move)
                clocks_copy = dict(match["clocks"])
                finish_copy = dict(finish) if finish else None
                if finish is None and pending_conditional is None:
                    next_side = "w" if result.fen.split()[1] == "w" else "b"
                    mover_player = match["white"] if side == "w" else match["black"]
                    next_player = match["white"] if next_side == "w" else match["black"]
                    if not _is_ai_player(mover_player) and _is_ai_player(next_player):
                        ai_trigger_snapshot = self._snapshot_record_locked(rec)

        if timeout_emit is not None:
            result_copy, clocks_copy, timeout_rc = timeout_emit
            metrics.play_match_finished()
            metrics.play_timeout()
            self._emit(_finish_event(match_id, result_copy, clocks_copy, timeout_rc))
            if timeout_match_snap is not None:
                self._trigger_finish_hooks(timeout_match_snap)
            raise ValueError("match finished (timeout)")

        metrics.play_move_latency(elapsed / 1000.0)
        if flag_reason:
            self._flag_match(match_id, user["id"], flag_reason)
        if finish_copy:
            metrics.play_match_finished()
        move_event: dict[str, Any] = {
            "type": "match.move",
            "matchId": match_id,
            "move": move_copy,
            "clocks": clocks_copy,
            "clockUpdatedAt": now,
        }
        if variant_state_copy is not None:
            move_event["variantState"] = variant_state_copy
        self._emit(move_event)
        if finish_copy:
            self._emit(_finish_event(match_id, finish_copy, clocks_copy, rc_copy))
            self._trigger_finish_hooks(match_copy)
        elif pending_conditional is not None:
            if pending_conditional["variant"] == "standard":
                try:
                    auto_res = self.submit_move(
                        pending_conditional["user"],
                        match_id,
                        pending_conditional["uci"],
                        expected_fen=pending_conditional["fen"],
                        _chain_depth=pending_conditional["chainDepth"],
                    )
                    auto_moves = [auto_res["move"], *auto_res.get("autoMoves", [])]
                    return {
                        "move": move_copy,
                        "autoMoves": auto_moves,
                        "match": auto_res["match"],
                        "result": auto_res["result"],
                    }
                except ValueError:
                    # Conditional reply was illegal in the resulting position; leave turn to replier.
                    pass
            else:
                return {
                    "move": move_copy,
                    "match": match_copy,
                    "result": finish_copy,
                    "pendingConditionalPremove": pending_conditional,
                }
        elif ai_trigger_snapshot is not None:
            self._trigger_ai_hooks(match_id, ai_trigger_snapshot)
        return {"move": move_copy, "match": match_copy, "result": finish_copy}

    def resign(self, user: dict[str, Any], match_id: str) -> dict[str, Any]:
        with self._lock:
            rec = self._records.get(match_id)
            if rec is None:
                raise KeyError("match not found")
            match = rec["match"]
            if match["status"] != "playing":
                raise ValueError("match finished")
            color = self._user_color(match, user["id"])
            if color is None:
                raise PermissionError("not a participant")
            now = _now_ms()
            result = {"kind": "resign", "winner": "b" if color == "w" else "w"}
            match["status"] = "finished"
            match["result"] = result
            match["drawOfferSide"] = None
            match["takebackOfferSide"] = None
            rating_changes = self._finish_match_effects_locked(rec, result, now)
            self._track_finished_locked(match)
            self._commit(matches={match_id: rec}, ratings=rating_changes)
            clocks_copy = dict(match["clocks"])
            result_copy = dict(result)
            rc_copy = dict(match["ratingChanges"]) if match.get("ratingChanges") else None
            match_snap = dict(match)
        metrics.play_match_finished()
        self._emit(_finish_event(match_id, result_copy, clocks_copy, rc_copy))
        self._trigger_finish_hooks(match_snap)
        return result_copy

    def list_my_games(self, user_id: str) -> list[dict[str, Any]]:
        with self._lock:
            return list(self._my_games.get(user_id, []))

    def get_my_games_summary(self, user_id: str) -> dict[str, list[dict[str, Any]]]:
        """Return ``{"active": [...], "recent": [...]}`` highlighting ``myTurn: bool``."""
        with self._lock:
            active: list[dict[str, Any]] = []
            for rec in self._records.values():
                m = rec["match"]
                if m["status"] != "playing":
                    continue
                color = self._user_color(m, user_id)
                if color is None:
                    continue
                parts = str(rec.get("fen", START_FEN)).split()
                side_to_move = "w" if (len(parts) > 1 and parts[1] == "w") else "b"
                active.append({
                    **dict(m),
                    "perf": m.get("perf") or rating.perf_for_match(m.get("variant"), m.get("timeControl")),
                    "movesCount": len(rec.get("moves", [])),
                    "myColor": color,
                    "myTurn": color == side_to_move,
                })
            active.sort(key=lambda g: (not g["myTurn"], -(int(g.get("clockUpdatedAt") or 0))))

            recent: list[dict[str, Any]] = []
            for g in self._my_games.get(user_id, [])[:20]:
                color = self._user_color(g, user_id) or "w"
                recent.append({
                    **dict(g),
                    "perf": g.get("perf") or rating.perf_for_match(g.get("variant"), g.get("timeControl")),
                    "movesCount": int(g.get("ply", 0)),
                    "myColor": color,
                    "myTurn": False,
                })
        return {"active": active, "recent": recent}

    def get_my_rating(self, user_id: str) -> list[dict[str, Any]]:
        return self.ratings.get(user_id)

    def get_my_rating_summary(self, user_id: str) -> dict[str, Any]:
        """Return legacy top-level ``rating``/``rd`` plus ``perfs`` across all 6 speeds."""
        if self.account_service is not None:
            return self.account_service.get_primary_rating_summary(user_id)
        perfs: dict[str, dict[str, Any]] = {
            p: {
                "rating": 1500,
                "rd": 350,
                "vol": 0.06,
                "games": 0,
                "wins": 0,
                "losses": 0,
                "draws": 0,
                "provisional": True,
            }
            for p in rating.PERFS
        }
        for row in self.ratings.get(user_id):
            v = str(row.get("variant") or "standard")
            p = rating.perf_for_match(v, {"kind": row.get("timeControl") or "blitz"})
            if p in perfs:
                perfs[p]["rating"] = int(round(float(row["rating"])))
                perfs[p]["rd"] = int(round(float(row["rd"])))
                perfs[p]["vol"] = float(row["vol"])
        primary = perfs["blitz"]
        return {"rating": primary["rating"], "rd": primary["rd"], "perf": "blitz", "perfs": perfs}

    # ---- clock arbiter (driven by lifespan background loop) ----

    def check_timeouts(self) -> None:
        """Flag any active match whose side-to-move clock has run out."""
        with self._lock:
            now = _now_ms()
            to_finish: list[tuple[str, dict, dict, dict | None]] = []
            batch_matches: dict[str, dict[str, Any]] = {}
            batch_ratings: dict[tuple[str, str], dict[str, float]] = {}
            for rec in list(self._records.values()):
                match = rec["match"]
                if match["status"] != "playing" or match["timeControl"]["baseSeconds"] <= 0:
                    continue
                parts = str(rec.get("fen", "")).split()
                if len(parts) < 2:
                    continue
                side = "w" if parts[1] == "w" else "b"
                remaining = (match["clocks"]["whiteMs"] if side == "w" else match["clocks"]["blackMs"]) - (now - match["clockUpdatedAt"])
                if remaining <= 0:
                    result = {"kind": "timeout", "winner": "b" if side == "w" else "w"}
                    match["status"] = "finished"
                    match["result"] = result
                    match["drawOfferSide"] = None
                    match["takebackOfferSide"] = None
                    if side == "w":
                        match["clocks"]["whiteMs"] = 0
                    else:
                        match["clocks"]["blackMs"] = 0
                    match["clockUpdatedAt"] = now
                    rating_changes = self._finish_match_effects_locked(rec, result, now)
                    self._track_finished_locked(match)
                    batch_matches[match["id"]] = rec
                    batch_ratings.update(rating_changes)
                    rc_copy = dict(match["ratingChanges"]) if match.get("ratingChanges") else None
                    to_finish.append((match["id"], dict(result), dict(match["clocks"]), rc_copy, dict(match)))
            if batch_matches:
                self._commit(matches=batch_matches, ratings=batch_ratings)
        for match_id, result, clocks, rc_copy, match_snap in to_finish:
            metrics.play_match_finished()
            metrics.play_timeout()
            self._emit(_finish_event(match_id, result, clocks, rc_copy))
            self._trigger_finish_hooks(match_snap)

    # ---- helpers ----

    def _record_my_game(self, match: dict[str, Any]) -> None:
        for u in (match["white"]["id"], match["black"]["id"]):
            lst = self._my_games.setdefault(u, [])
            if not any(g["id"] == match["id"] for g in lst):
                lst.insert(0, dict(match))

    def _track_anticheat(self, rec: dict[str, Any], side: str, elapsed_ms: int) -> str | None:
        """Update move-time stats for `side`; return a flag reason, if any.

        Called with `self._lock` held. Heuristic only — never auto-bans, just
        queues the match for human review (docs/plans/ONLINE_PLAY_PLAN.md Phase 7).
        """
        meta = rec["anticheat"][side]
        meta["times"].append(elapsed_ms)
        if len(meta["times"]) > 1 and elapsed_ms < _INSTANT_MOVE_MS:
            meta["instant"] += 1
            if meta["instant"] == _INSTANT_MOVE_FLAG_COUNT:
                return "instant_moves"
        return None

    def record_blur(self, user: dict[str, Any], match_id: str) -> None:
        """Record a focus-out event from `user` while it is not their turn.

        A blur during the opponent's think time is a weak signal (looking up
        moves elsewhere); repeated occurrences queue the match for review.
        """
        flag_reason = None
        with self._lock:
            rec = self._records.get(match_id)
            if rec is None:
                return
            match = rec["match"]
            if match["status"] != "playing":
                return
            color = self._user_color(match, user["id"])
            if color is None:
                return
            side_to_move = "w" if rec["fen"].split()[1] == "w" else "b"
            if color == side_to_move:
                return  # blur while it's your own turn is not suspicious
            blur = rec["anticheat"]["blur"]
            blur[color] += 1
            self._commit(matches={match_id: rec})
            if blur[color] == _BLUR_FLAG_COUNT:
                flag_reason = "blur_loss"
        if flag_reason:
            self._flag_match(match_id, user["id"], flag_reason)

    def _flag_match(self, match_id: str, user_id: str, reason: str) -> None:
        entry = {"matchId": match_id, "userId": user_id, "reason": reason, "at": _now_ms()}
        with self._lock:
            self._review_queue.append(entry)
            self._commit(reviews=[entry])
        metrics.play_flagged(reason)

    def get_review_queue(self) -> list[dict[str, Any]]:
        with self._lock:
            return list(self._review_queue)

    def is_user_in_rated_match(self, user_id: str) -> bool:
        with self._lock:
            for rec in self._records.values():
                match = rec["match"]
                if match["status"] != "playing" or not match["rated"]:
                    continue
                if user_id in (match["white"]["id"], match["black"]["id"]):
                    return True
        return False

    def _apply_rating(self, match: dict[str, Any], result: dict[str, Any]) -> dict[tuple[str, str], dict[str, float]]:
        if not match.get("rated"):
            return {}
        wa, wb = match["white"]["id"], match["black"]["id"]
        kind = result.get("kind")
        if kind in ("mate", "resign", "timeout", "variant") and result.get("winner") in ("w", "b"):
            score = 1.0 if result["winner"] == "w" else 0.0
        elif kind == "draw":
            score = 0.5
        else:  # aborted — no rated effect
            return {}
        return self.ratings.update(wa, wb, score, match["variant"], match["timeControl"]["kind"], persist=False)

    def _finish_match_effects_locked(
        self,
        rec: dict[str, Any],
        result: dict[str, Any],
        now: int,
    ) -> dict[tuple[str, str], dict[str, float]]:
        """Apply per-speed Glicko-2 rating updates, history rows, and game archive indexing."""
        match = rec["match"]
        kind = result.get("kind")
        rec["conditionalPremoves"] = {"w": {}, "b": {}}
        if kind in ("mate", "resign", "timeout", "variant") and result.get("winner") in ("w", "b"):
            score_w = 1.0 if result.get("winner") == "w" else 0.0
        elif kind == "draw":
            score_w = 0.5
        else:
            return {}

        perf = rating.perf_for_match(match.get("variant"), match.get("timeControl"))
        match["perf"] = perf
        match["finishedAt"] = now

        # Legacy RatingStore update (kept in sync for backwards compatibility).
        wa, wb = match["white"]["id"], match["black"]["id"]
        w_before_legacy = self.ratings.get_rating_value(wa, match["variant"], match["timeControl"]["kind"])
        b_before_legacy = self.ratings.get_rating_value(wb, match["variant"], match["timeControl"]["kind"])
        legacy_changes = self._apply_rating(match, result)

        # Phase 2 per-perf Glicko-2 + rating history (for rated non-AI matches).
        if match.get("rated") and not _is_ai_match(match):
            if self.account_service is not None:
                match["ratingChanges"] = self.account_service.record_rated_match(
                    white_id=wa,
                    black_id=wb,
                    score_white=score_w,
                    perf=perf,
                    match_id=match["id"],
                    recorded_at=now,
                )
            elif legacy_changes:
                key = f"{match['variant']}:{match['timeControl']['kind']}"
                w_after = legacy_changes.get((wa, key), {}).get("r", w_before_legacy)
                b_after = legacy_changes.get((wb, key), {}).get("r", b_before_legacy)
                w_b, w_a = int(round(w_before_legacy)), int(round(w_after))
                b_b, b_a = int(round(b_before_legacy)), int(round(b_after))
                match["ratingChanges"] = {
                    "white": {"perf": perf, "before": w_b, "after": w_a, "delta": w_a - w_b},
                    "black": {"perf": perf, "before": b_b, "after": b_a, "delta": b_a - b_b},
                }

        # ECO / opening classification for standard games starting from initial FEN.
        eco_code, opening_name = "", ""
        moves = rec.get("moves") or []
        if match.get("variant") == "standard" and match.get("startFen", START_FEN) == START_FEN and moves:
            try:
                import eco_lookup  # noqa: WPS433

                sans = [str(mv.get("san", "")) for mv in moves if mv.get("san")]
                if sans:
                    eco_code, opening_name = eco_lookup.lookup_eco(sans)
            except Exception:
                eco_code, opening_name = "", ""
        if eco_code:
            match["eco"] = eco_code
        if opening_name:
            match["opening"] = opening_name

        # Index finished games (rated and casual) into play_user_games.
        if self.account_service is not None:
            result_pgn = self._result_pgn(match)
            w_outcome = "win" if score_w == 1.0 else ("loss" if score_w == 0.0 else "draw")
            b_outcome = "win" if score_w == 0.0 else ("loss" if score_w == 1.0 else "draw")
            rc = match.get("ratingChanges")
            w_rating = rc["white"]["before"] if isinstance(rc, dict) and "white" in rc else match["white"].get("rating")
            b_rating = rc["black"]["before"] if isinstance(rc, dict) and "black" in rc else match["black"].get("rating")
            created_at = int(match.get("createdAt") or match.get("clockUpdatedAt") or now)
            entries: list[dict[str, Any]] = []
            if not _is_ai_player(match["white"]):
                entries.append({
                    "matchId": match["id"],
                    "userId": wa,
                    "opponentId": wb,
                    "opponentName": match["black"].get("username") or match["black"]["name"],
                    "perf": perf,
                    "variant": match["variant"],
                    "rated": bool(match.get("rated")),
                    "color": "white",
                    "result": result_pgn,
                    "outcome": w_outcome,
                    "movesCount": len(moves),
                    "eco": eco_code,
                    "opening": opening_name,
                    "whiteRating": w_rating,
                    "blackRating": b_rating,
                    "createdAt": created_at,
                    "finishedAt": now,
                })
            if not _is_ai_player(match["black"]):
                entries.append({
                    "matchId": match["id"],
                    "userId": wb,
                    "opponentId": wa,
                    "opponentName": match["white"].get("username") or match["white"]["name"],
                    "perf": perf,
                    "variant": match["variant"],
                    "rated": bool(match.get("rated")),
                    "color": "black",
                    "result": result_pgn,
                    "outcome": b_outcome,
                    "movesCount": len(moves),
                    "eco": eco_code,
                    "opening": opening_name,
                    "whiteRating": w_rating,
                    "blackRating": b_rating,
                    "createdAt": created_at,
                    "finishedAt": now,
                })
            if entries:
                self.account_service.record_user_games(entries)

        return legacy_changes

    def match_to_pgn(self, match_id: str) -> str | None:
        with self._lock:
            rec = self._get_record_locked(match_id)
            if rec is None:
                return None
            match = rec["match"]
            moves = list(rec["moves"])
        result_str = {"1-0": "1-0", "0-1": "0-1", "1/2-1/2": "1/2-1/2"}.get(self._result_pgn(match), "*")
        tc = match["timeControl"]
        tc_str = f"{tc['baseSeconds']}+{tc['incrementSeconds']}" if tc["baseSeconds"] else "unlimited"
        headers = [
            '[Event "scidb-beta online play"]',
            '[Site "scidb-beta"]',
            f'[Date "{time.strftime("%Y.%m.%d", time.gmtime())}"]',
            f'[White "{_pgn_escape(match["white"]["name"])}"]',
            f'[Black "{_pgn_escape(match["black"]["name"])}"]',
            f'[Result "{result_str}"]',
            f'[TimeControl "{_pgn_escape(tc_str)}"]',
            f'[Variant "{_pgn_escape(match["variant"])}"]',
        ]
        if match.get("startFen") and match["startFen"] != START_FEN:
            headers.append('[SetUp "1"]')
            headers.append(f'[FEN "{_pgn_escape(match["startFen"])}"]')
        elif match["variant"] == "standard" and moves:
            try:
                import eco_lookup  # noqa: WPS433
                sans = [str(mv.get("san", "")) for mv in moves if mv.get("san")]
                eco_code, opening_name = eco_lookup.lookup_eco(sans)
                if eco_code:
                    headers.append(f'[ECO "{_pgn_escape(eco_code)}"]')
                if opening_name:
                    headers.append(f'[Opening "{_pgn_escape(opening_name)}"]')
            except Exception:
                pass
        movetext_parts = []
        for i, mv in enumerate(moves):
            if i % 2 == 0:
                movetext_parts.append(f"{i // 2 + 1}.")
            movetext_parts.append(mv["san"])
        movetext = " ".join(movetext_parts)
        body = movetext + f" {result_str}" if movetext else result_str
        return "\n".join(headers) + "\n\n" + body + "\n"

    def _result_pgn(self, match: dict[str, Any]) -> str:
        r = match.get("result")
        if not r:
            return "*"
        if r["kind"] in ("mate", "resign", "timeout", "variant") and r.get("winner") in ("w", "b"):
            return "1-0" if r["winner"] == "w" else "0-1"
        if r["kind"] == "draw":
            return "1/2-1/2"
        return "*"

    def reset(self) -> None:
        with self._lock:
            self._seeks.clear()
            self._records.clear()
            self._finished_order.clear()
            self._my_games.clear()
            self._pool.clear()
            self._challenges.clear()
            self._subscribers.clear()
            self._review_queue.clear()
            self.store.reset()
            self.ratings.reset()
            if self.account_service is not None and hasattr(self.account_service, "reset_play_data"):
                self.account_service.reset_play_data()


# Module singleton used by play_routes + play_ws. Tests call reset() between cases.
play_service = PlayService()

# ---- Phase 5: offers, rematch, abort, chat ----

_ABORT_MAX_PLY = 1  # abort only allowed before the second move (no rated effect)

def _sanitize_chat(text: str) -> str:
    # Strip angle brackets to prevent any markup injection; cap length.
    import html
    return html.escape(text)[:280]


class PlayServiceOffersMixin:
    """Offer / rematch / abort / chat methods (mixed into PlayService)."""


def _build_rematch_record(old: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    """Build a rematch match + record with swapped colours from finished `old`."""
    white, black = old["black"], old["white"]  # swap
    return _build_match_record(
        variant=old["variant"],
        time_control=old["timeControl"],
        rated=bool(old["rated"]),
        white=white,
        black=black,
        start_fen=old["startFen"],
    )


def _apply_takeback_locked(rec: dict[str, Any], plies: int) -> None:
    """Roll back `plies` moves on `rec`, restoring FEN, pos_keys, and clocks."""
    moves = rec["moves"]
    if plies < 1 or len(moves) < plies:
        raise ValueError("not enough moves to take back")
    popped = moves[-plies:]
    del moves[-plies:]
    pos_keys = rec.setdefault("pos_keys", [])
    if len(pos_keys) > plies:
        del pos_keys[-plies:]
    else:
        rec["pos_keys"] = [_position_key(rec["match"]["startFen"])] + [
            _position_key(m["fen"]) for m in moves
        ]
    oldest = popped[0]
    if oldest.get("fenBefore"):
        restored_fen = oldest["fenBefore"]
    elif moves:
        restored_fen = moves[-1]["fen"]
    else:
        restored_fen = rec["match"]["startFen"]
    rec["fen"] = restored_fen
    match = rec["match"]
    if "whiteMsBefore" in oldest:
        match["clocks"]["whiteMs"] = int(oldest["whiteMsBefore"])
    if "blackMsBefore" in oldest:
        match["clocks"]["blackMs"] = int(oldest["blackMsBefore"])
    match["clockUpdatedAt"] = _now_ms()
    match["ply"] = len(moves)
    match["takebackOfferSide"] = None
    match["drawOfferSide"] = None


def offer(self: "PlayService", user: dict[str, Any], match_id: str, kind: str) -> None:
    if kind not in ("draw", "rematch", "takeback"):
        raise ValueError("unknown offer")
    auto_takeback_payload: tuple[dict[str, Any], list[dict[str, Any]]] | None = None
    auto_rematch_payload: tuple[dict[str, Any], dict[str, Any] | None] | None = None
    with self._lock:
        rec = self._records.get(match_id)
        if rec is None:
            raise KeyError("match not found")
        match = rec["match"]
        color = self._user_color(match, user["id"])
        if color is None:
            raise PermissionError("not a participant")
        if kind == "rematch":
            if match["status"] != "finished":
                raise ValueError("rematch only after game over")
            if _is_ai_match(match):
                match["rematchOfferSide"] = None
                new_match, new_rec = _build_rematch_record(match)
                self._records[new_match["id"]] = new_rec
                self._commit(matches={match_id: rec, new_match["id"]: new_rec})
                new_match_copy = dict(new_match)
                parts = new_rec["fen"].split()
                side_to_move = "w" if (len(parts) > 1 and parts[1] == "w") else "b"
                mover = new_match["white"] if side_to_move == "w" else new_match["black"]
                ai_snap = self._snapshot_record_locked(new_rec) if _is_ai_player(mover) else None
                auto_rematch_payload = (new_match_copy, ai_snap)
            else:
                match["rematchOfferSide"] = color
                self._commit(matches={match_id: rec})
        else:
            if match["status"] != "playing":
                raise ValueError("match finished")
            if kind == "draw":
                match["drawOfferSide"] = color
                self._commit(matches={match_id: rec})
            elif kind == "takeback":
                if match.get("rated"):
                    raise ValueError("takeback is only allowed in casual games")
                if len(rec["moves"]) < 1:
                    raise ValueError("no moves to take back")
                parts = rec["fen"].split()
                side_to_move = "w" if (len(parts) > 1 and parts[1] == "w") else "b"
                plies = 1 if color != side_to_move else 2
                if len(rec["moves"]) < plies:
                    raise ValueError("not enough moves to take back")
                if _is_ai_match(match):
                    _apply_takeback_locked(rec, plies)
                    self._commit(matches={match_id: rec})
                    auto_takeback_payload = (dict(match), [dict(m) for m in rec["moves"]])
                else:
                    match["takebackOfferSide"] = color
                    self._commit(matches={match_id: rec})
        match_copy_color = color

    if auto_rematch_payload is not None:
        new_match_copy, ai_snap = auto_rematch_payload
        metrics.play_match_started()
        self._emit({"type": "match.paired", "match": new_match_copy})
        if ai_snap is not None:
            self._trigger_ai_hooks(new_match_copy["id"], ai_snap)
        return

    if auto_takeback_payload is not None:
        match_copy, moves_copy = auto_takeback_payload
        self._emit({
            "type": "match.takeback",
            "matchId": match_id,
            "match": match_copy,
            "moves": moves_copy,
        })
        return

    self._emit({"type": "match.offer", "matchId": match_id, "offer": kind, "side": match_copy_color})


def respond_offer(
    self: "PlayService",
    user: dict[str, Any],
    match_id: str,
    accept: bool,
    kind: str | None = None,
) -> None:
    if kind is not None and kind not in ("draw", "rematch", "takeback"):
        raise ValueError("unknown offer")
    new_match_copy: dict[str, Any] | None = None
    takeback_payload: tuple[dict[str, Any], list[dict[str, Any]]] | None = None
    clocks_copy = {"whiteMs": 0, "blackMs": 0}
    rc_copy: dict[str, Any] | None = None
    draw_match_snap: dict[str, Any] | None = None
    with self._lock:
        rec = self._records.get(match_id)
        if rec is None:
            raise KeyError("match not found")
        match = rec["match"]
        color = self._user_color(match, user["id"])
        if color is None:
            raise PermissionError("not a participant")

        # Determine the pending offer from the opponent's side.
        pending = None
        if (kind is None or kind == "draw") and match.get("drawOfferSide") and match["drawOfferSide"] != color:
            if match["status"] != "playing":
                match["drawOfferSide"] = None
                raise ValueError("match finished")
            pending = "draw"
        elif (kind is None or kind == "takeback") and match.get("takebackOfferSide") and match["takebackOfferSide"] != color:
            if match["status"] != "playing":
                match["takebackOfferSide"] = None
                raise ValueError("match finished")
            pending = "takeback"
        elif (kind is None or kind == "rematch") and match.get("rematchOfferSide") and match["rematchOfferSide"] != color:
            if match["status"] != "finished":
                raise ValueError("rematch only after game over")
            pending = "rematch"
        if pending is None:
            raise ValueError("no pending offer")

        offer_kind = pending
        side = color
        rating_changes: dict[tuple[str, str], dict[str, float]] = {}
        commit_matches: dict[str, dict[str, Any]] = {match_id: rec}
        if not accept:
            if offer_kind == "draw":
                match["drawOfferSide"] = None
            elif offer_kind == "takeback":
                match["takebackOfferSide"] = None
            elif offer_kind == "rematch":
                match["rematchOfferSide"] = None
        else:
            if offer_kind == "draw":
                now = _now_ms()
                draw_result = {"kind": "draw", "reason": "agreement"}
                match["status"] = "finished"
                match["result"] = draw_result
                match["drawOfferSide"] = None
                match["takebackOfferSide"] = None
                rating_changes = self._finish_match_effects_locked(rec, draw_result, now)
                self._track_finished_locked(match)
                clocks_copy = dict(match["clocks"])
                rc_copy = dict(match["ratingChanges"]) if match.get("ratingChanges") else None
                draw_match_snap = dict(match)
            elif offer_kind == "takeback":
                offerer_side = match["takebackOfferSide"]
                parts = rec["fen"].split()
                side_to_move = "w" if (len(parts) > 1 and parts[1] == "w") else "b"
                plies = 1 if offerer_side != side_to_move else 2
                _apply_takeback_locked(rec, plies)
                takeback_payload = (dict(match), [dict(m) for m in rec["moves"]])
            elif offer_kind == "rematch":
                match["rematchOfferSide"] = None
                perf = rating.perf_for_match(match["variant"], match["timeControl"])
                swapped = {
                    **match,
                    "white": self._enrich_player(match["white"], perf),
                    "black": self._enrich_player(match["black"], perf),
                }
                new_match, new_rec = _build_rematch_record(swapped)
                self._records[new_match["id"]] = new_rec
                commit_matches[new_match["id"]] = new_rec
                new_match_copy = dict(new_match)
        self._commit(matches=commit_matches, ratings=rating_changes)
    # Emit events only after the atomic SQL commit succeeds.
    self._emit({"type": "match.offer.response", "matchId": match_id, "offer": offer_kind, "accepted": accept, "side": side})
    if offer_kind == "draw" and accept:
        metrics.play_match_finished()
        self._emit(_finish_event(match_id, {"kind": "draw", "reason": "agreement"}, clocks_copy, rc_copy))
        if draw_match_snap is not None:
            self._trigger_finish_hooks(draw_match_snap)
    if takeback_payload is not None:
        match_copy, moves_copy = takeback_payload
        self._emit({
            "type": "match.takeback",
            "matchId": match_id,
            "match": match_copy,
            "moves": moves_copy,
        })
    if new_match_copy is not None:
        metrics.play_match_started()
        self._emit({"type": "match.paired", "match": new_match_copy})


def add_time(
    self: "PlayService",
    user: dict[str, Any],
    match_id: str,
    ms: int = _ADD_TIME_MS,
) -> dict[str, Any]:
    grant_ms = _parse_int_bound(ms, "ms", 1000, 60_000)
    with self._lock:
        rec = self._records.get(match_id)
        if rec is None:
            raise KeyError("match not found")
        match = rec["match"]
        color = self._user_color(match, user["id"])
        if color is None:
            raise PermissionError("not a participant")
        if match["status"] != "playing":
            raise ValueError("match finished")
        if match["timeControl"]["baseSeconds"] <= 0:
            raise ValueError("cannot add time to an untimed match")
        grants = int(rec.get("addTimeCount", 0))
        if grants >= _MAX_ADD_TIME_GRANTS:
            raise ValueError("maximum time grants reached")
        if color == "w":
            match["clocks"]["blackMs"] = int(match["clocks"]["blackMs"]) + grant_ms
        else:
            match["clocks"]["whiteMs"] = int(match["clocks"]["whiteMs"]) + grant_ms
        rec["addTimeCount"] = grants + 1
        self._commit(matches={match_id: rec})
        clocks_copy = dict(match["clocks"])
        remaining = _MAX_ADD_TIME_GRANTS - rec["addTimeCount"]
    self._emit({
        "type": "match.clock",
        "matchId": match_id,
        "clocks": clocks_copy,
        "addedBy": color,
        "addedMs": grant_ms,
    })
    return {
        "clocks": clocks_copy,
        "addedBy": color,
        "addedMs": grant_ms,
        "grantsRemaining": remaining,
    }


def abort(self: "PlayService", user: dict[str, Any], match_id: str) -> dict[str, Any]:
    with self._lock:
        rec = self._records.get(match_id)
        if rec is None:
            raise KeyError("match not found")
        match = rec["match"]
        color = self._user_color(match, user["id"])
        if color is None:
            raise PermissionError("not a participant")
        if match["status"] != "playing":
            raise ValueError("match finished")
        if len(rec["moves"]) > _ABORT_MAX_PLY:
            raise ValueError("too many moves to abort")
        result = {"kind": "aborted"}
        match["status"] = "finished"
        match["result"] = result
        match["drawOfferSide"] = None
        match["takebackOfferSide"] = None
        match["takebackOfferSide"] = None
        # Aborted games have no rated effect; still record for history.
        self._track_finished_locked(match)
        self._commit(matches={match_id: rec})
        clocks_copy = dict(match["clocks"])
        result_copy = dict(result)
        match_snap = dict(match)
    metrics.play_match_finished()
    self._emit({"type": "match.finish", "matchId": match_id, "result": result_copy, "clocks": clocks_copy})
    self._trigger_finish_hooks(match_snap)
    return result_copy


def chat(self: "PlayService", user: dict[str, Any], match_id: str, text: str) -> dict[str, Any]:
    with self._lock:
        rec = self._records.get(match_id)
        if rec is None:
            raise KeyError("match not found")
        match = rec["match"]
        color = self._user_color(match, user["id"])
        if color is None:
            raise PermissionError("not a participant")
        clean = _sanitize_chat(text)
        if not clean.strip():
            raise ValueError("empty message")
        if len(rec.get("chat", [])) >= _MAX_CHAT_MESSAGES:
            raise ValueError("chat message limit reached")
        side = color
        now = _now_ms()
        sender_id = user["id"]
        sender_name = user.get("name") or sender_id
        message = {"side": side, "from": sender_id, "name": sender_name, "text": clean, "at": now, "ts": now}
        rec.setdefault("chat", []).append(message)
        self._commit(matches={match_id: rec})
    self._emit({
        "type": "match.chat",
        "matchId": match_id,
        "side": side,
        "from": sender_id,
        "name": sender_name,
        "text": clean,
        "ts": now,
    })
    return {"side": side, "from": sender_id, "name": sender_name, "text": clean, "ts": now}


# Bind mixin-style methods onto PlayService.
PlayService.offer = offer  # type: ignore[attr-defined]
PlayService.respond_offer = respond_offer  # type: ignore[attr-defined]
PlayService.add_time = add_time  # type: ignore[attr-defined]
PlayService.abort = abort  # type: ignore[attr-defined]
PlayService.chat = chat  # type: ignore[attr-defined]
