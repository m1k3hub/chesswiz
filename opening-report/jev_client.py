"""jev_client — Cloud-only TypeSafe Jev (System One) helper for Calabar Phase 1.

Follows ~/.config/jev-kb/JEV-REQUIRED-READING.md strictly:
  - Cloud only: https://api.typesafe.ai/v1/systemone, model `jev-latest`,
    key from `$TYPESAFE_API_KEY`. Never probes or connects to local Jev servers
    or GPUs.
  - Code & Stockfish own chess rules, legality, evaluations, clocks, ratings,
    and move classifications. Jev is used ONLY for bounded non-chess semantic
    judgements:
      1. `moderate_chat(text)`: classify match chat into
         `ok | mild | harassment_hate | spam_scam`.
      2. `pick_key_moments(summary, candidates, max_moments=3)`: select the
         most instructive coaching turning points from Stockfish-computed
         mistake/blunder candidates.
      3. `triage_fair_play(stats)`: ADVISORY prioritisation of a fair-play
         report for human moderators from bounded numeric signals only
         (`likely_clean | review_low | review_high_engine | sandbagging`).
         Never receives FEN/PGN/moves/usernames and never triggers any
         automatic sanction.
  - Every call uses bounded state, explicit criteria, a confidence threshold
    (>= 0.70 by default), strict response validation, and a deterministic
    fallback whenever `$TYPESAFE_API_KEY` is unset, Jev abstains, errors, or
    times out. Tests stub `http_post` with zero network traffic.
"""

from __future__ import annotations

import logging
import math
import os
import re
from typing import Any, Awaitable, Callable

import httpx2 as httpx

log = logging.getLogger(__name__)

JEV_ENDPOINT = "https://api.typesafe.ai/v1/systemone"
JEV_MODEL = "jev-latest"
DEFAULT_MIN_CONFIDENCE = 0.70
MAX_STATE_CHARS = 2000
DEFAULT_TIMEOUT_SECONDS = 3.0

CHAT_CATEGORIES = ("ok", "mild", "harassment_hate", "spam_scam")

_URL_OR_SCAM_RE = re.compile(
    r"(?:"
    r"https?://\S+"
    r"|www\.\S+"
    r"|(?:t\.me|discord\.gg|bit\.ly|tinyurl\.com)/\S+"
    r"|\b[a-z0-9-]{2,}\.(?:com|net|org|io|xyz|gg|ru|vip|shop|biz|info)/\S+"
    r"|\b(?:free\s+crypto|double\s+your\s+(?:btc|bitcoin|eth)|buy\s+followers"
    r"|whatsapp\s+me|click\s+my\s+link|earn\s+\$?\d+\s*(?:daily|a\s+day|per\s+hour))\b"
    r")",
    re.IGNORECASE,
)

_REPEATED_CHAR_SPAM_RE = re.compile(r"(.)\1{11,}")

_SEVERE_ABUSE_RE = re.compile(
    r"(?:"
    r"\b(?:kill\s+yourself|go\s+kill\s+yourself|kys|go\s+die|hope\s+you\s+die"
    r"|nigger|nigga|faggot|fag|retard|retarded|kike|spic|chink|cunt)\b"
    r")",
    re.IGNORECASE,
)

_MILD_TRASH_TALK_RE = re.compile(
    r"\b(?:idiot|stupid|moron|noob|loser|trash|shut\s+up|suck|sucks|dumb)\b",
    re.IGNORECASE,
)

HttpPostFn = Callable[[str, dict[str, Any], float], Awaitable[dict[str, Any]]]


def _api_key() -> str:
    if os.environ.get("PYTEST_CURRENT_TEST") and os.environ.get("SCIDB_JEV_ALLOW_LIVE_IN_TESTS") != "1":
        return ""
    return os.environ.get("TYPESAFE_API_KEY", "").strip()


def _extract_valid_choice(
    answer: Any,
    allowed_choices: set[str],
    min_confidence: float,
) -> tuple[str, float, dict[str, float]] | None:
    """Validate a System One `choice` answer and enforce confidence threshold."""
    if not isinstance(answer, dict):
        return None
    choice = answer.get("choice")
    if not isinstance(choice, str) or choice not in allowed_choices:
        return None
    raw_conf = answer.get("confidence")
    if isinstance(raw_conf, bool) or not isinstance(raw_conf, (int, float)):
        return None
    conf = float(raw_conf)
    if not math.isfinite(conf) or conf < 0.0 or conf > 1.0:
        return None
    if conf < min_confidence:
        return None
    probs: dict[str, float] = {}
    raw_probs = answer.get("probabilities")
    if isinstance(raw_probs, dict):
        for k, v in raw_probs.items():
            if (
                isinstance(k, str)
                and k in allowed_choices
                and not isinstance(v, bool)
                and isinstance(v, (int, float))
                and math.isfinite(float(v))
            ):
                probs[k] = float(v)
    return choice, conf, probs


async def evaluate(
    state: str,
    questions: dict[str, Any],
    *,
    timeout: float = DEFAULT_TIMEOUT_SECONDS,
    http_post: HttpPostFn | None = None,
) -> dict[str, Any] | None:
    """Send a bounded System One request to hosted TypeSafe Jev.

    Returns the `answers` dict on a valid 200 response, or `None` when
    `$TYPESAFE_API_KEY` is unset (unless `http_post` is injected for tests),
    or on any timeout, HTTP error, or malformed response.
    """
    bounded_state = str(state or "").strip()[:MAX_STATE_CHARS]
    payload: dict[str, Any] = {
        "model": JEV_MODEL,
        "state": bounded_state,
        "questions": questions,
    }

    if http_post is not None:
        try:
            data = await http_post(JEV_ENDPOINT, payload, timeout)
        except Exception as exc:
            log.debug("jev stub call failed: %s", exc)
            return None
        if isinstance(data, dict) and isinstance(data.get("answers"), dict):
            return data["answers"]
        return None

    api_key = _api_key()
    if not api_key:
        return None

    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
        "Accept": "application/json",
    }
    try:
        async with httpx.AsyncClient(timeout=httpx.Timeout(timeout)) as client:
            resp = await client.post(JEV_ENDPOINT, json=payload, headers=headers)
        if resp.status_code != 200:
            log.warning("jev cloud returned HTTP %d; falling back to rules", resp.status_code)
            return None
        data = resp.json()
        if isinstance(data, dict) and isinstance(data.get("answers"), dict):
            return data["answers"]
        return None
    except Exception as exc:
        log.warning("jev cloud request failed (%s); falling back to rules", type(exc).__name__)
        return None


# ---------------------------------------------------------------------------
# Fair-play report triage (advisory only; NEVER auto-bans)
# ---------------------------------------------------------------------------

FAIR_PLAY_VERDICTS = ("likely_clean", "review_low", "review_high_engine", "sandbagging")
FAIR_PLAY_SEVERITY: dict[str, int] = {
    "review_high_engine": 3,
    "sandbagging": 2,
    "review_low": 1,
    "likely_clean": 0,
}
FAIR_PLAY_CATEGORIES = ("cheat", "abuse", "sandbagging", "stall")

# Whitelisted numeric signals: key -> (min, max, is_integer).
_FAIR_PLAY_NUMERIC_FIELDS: dict[str, tuple[float, float, bool]] = {
    "acpl": (0.0, 1000.0, False),
    "accuracy": (0.0, 100.0, False),
    "instantMoves": (0.0, 500.0, True),
    "blurCount": (0.0, 500.0, True),
    "moveTimeStdMs": (0.0, 86_400_000.0, False),
    "movesCount": (0.0, 1000.0, True),
    "earlyResigns": (0.0, 100.0, True),
}


def sanitize_fair_play_stats(stats: Any) -> dict[str, Any]:
    """Reduce arbitrary input to the bounded numeric whitelist + category label.

    Any non-whitelisted key (FEN, PGN, moves, usernames, free text...) is
    dropped. Numeric values are clamped; non-finite / non-numeric become None.
    """
    src = stats if isinstance(stats, dict) else {}
    out: dict[str, Any] = {}
    for key, (lo, hi, is_int) in _FAIR_PLAY_NUMERIC_FIELDS.items():
        raw = src.get(key)
        val: float | None = None
        if raw is not None and not isinstance(raw, bool):
            try:
                val = float(raw)
            except (TypeError, ValueError):
                val = None
        if val is None or not math.isfinite(val):
            out[key] = None
            continue
        val = min(hi, max(lo, val))
        out[key] = int(round(val)) if is_int else round(val, 1)
    category = str(src.get("category") or "").strip().lower()
    out["category"] = category if category in FAIR_PLAY_CATEGORIES else "other"
    return out


def _fmt_signal(value: Any) -> str:
    return "unknown" if value is None else str(value)


def _deterministic_fair_play(clean: dict[str, Any]) -> tuple[str, list[str]]:
    """Explainable threshold rules used whenever Jev is unavailable or abstains."""
    acc = clean.get("accuracy")
    acpl = clean.get("acpl")
    moves = clean.get("movesCount") or 0
    instant = clean.get("instantMoves") or 0
    blur = clean.get("blurCount") or 0
    early_resigns = clean.get("earlyResigns") or 0
    category = clean.get("category")

    reasons: list[str] = []
    engine_like = acc is not None and acpl is not None and acc >= 96 and acpl <= 15 and moves >= 15
    timing_like = instant >= 8 and blur >= 3
    if engine_like:
        reasons.append(
            f"Engine-like precision: {acc}% accuracy with {acpl} average centipawn loss over {moves} moves"
        )
    if timing_like:
        reasons.append(f"Suspicious timing: {instant} instant moves combined with {blur} tab-blur events")
    if engine_like or timing_like:
        return "review_high_engine", reasons

    if category == "sandbagging" or early_resigns >= 3:
        if category == "sandbagging":
            reasons.append("Reported as sandbagging (deliberate rating manipulation)")
        if early_resigns >= 3:
            reasons.append(f"Rapid resign pattern: {early_resigns} early resignations in recent games")
        return "sandbagging", reasons

    if blur >= 3 or instant >= 5:
        if blur >= 3:
            reasons.append(f"{blur} tab-blur events during opponent's turn")
        if instant >= 5:
            reasons.append(f"{instant} instant moves (<200 ms)")
        return "review_low", reasons

    reasons.append("No strong fair-play signals in the available statistics")
    return "likely_clean", reasons


def _fair_play_state(clean: dict[str, Any]) -> str:
    lines = [
        "Online chess fair-play report. Advisory triage to prioritise a human moderator queue; "
        "no automatic action is ever taken.",
        f"report_category={clean['category']}",
        f"moves_by_reported_player={_fmt_signal(clean.get('movesCount'))}",
        f"average_centipawn_loss={_fmt_signal(clean.get('acpl'))}",
        f"accuracy_percent={_fmt_signal(clean.get('accuracy'))}",
        f"instant_moves_under_200ms={_fmt_signal(clean.get('instantMoves'))}",
        f"tab_blur_events_on_opponent_turn={_fmt_signal(clean.get('blurCount'))}",
        f"move_time_std_dev_ms={_fmt_signal(clean.get('moveTimeStdMs'))}",
        f"early_resignations_recent_games={_fmt_signal(clean.get('earlyResigns'))}",
    ]
    return "\n".join(lines)[:MAX_STATE_CHARS]


async def triage_fair_play(
    stats: dict[str, Any],
    *,
    min_confidence: float = DEFAULT_MIN_CONFIDENCE,
    http_post: HttpPostFn | None = None,
) -> dict[str, Any]:
    """Advisory fair-play triage for the human moderator queue.

    Input is reduced to bounded numeric signals (`acpl`, `accuracy`,
    `instantMoves`, `blurCount`, `moveTimeStdMs`, `movesCount`,
    `earlyResigns`) plus the report `category`; FEN/PGN/moves/usernames are
    never forwarded. Uses cloud Jev (`jev-latest`) when `$TYPESAFE_API_KEY`
    is configured (or `http_post` is injected in tests), accepting the answer
    only at confidence >= `min_confidence` (0.70). Otherwise falls back to
    deterministic threshold rules. The result is ADVISORY ONLY: this function
    never bans, warns, or otherwise sanctions anyone.
    """
    clean = sanitize_fair_play_stats(stats)
    rule_verdict, rule_reasons = _deterministic_fair_play(clean)
    base: dict[str, Any] = {
        "ruleVerdict": rule_verdict,
        "advisoryOnly": True,
        "autoAction": None,
        "signals": {k: v for k, v in clean.items()},
    }

    if http_post is not None or _api_key():
        questions = {
            "triage": {
                "type": "choice",
                "instructions": (
                    "Prioritise this player fair-play report for a human moderator using only the "
                    "numeric signals. This is advisory triage, not a verdict."
                ),
                "criteria": {
                    "likely_clean": "Signals look like normal human play; low priority.",
                    "review_low": "Some weak or ambiguous signals (a few instant moves or tab blurs); routine review.",
                    "review_high_engine": (
                        "Strong signs of engine assistance: near-perfect accuracy with very low centipawn loss "
                        "over many moves, or many instant moves combined with repeated tab blurs; urgent review."
                    ),
                    "sandbagging": "Signs of deliberate losing or rating manipulation, e.g. repeated early resignations.",
                },
            }
        }
        answers = await evaluate(_fair_play_state(clean), questions, timeout=3.0, http_post=http_post)
        if answers is not None:
            parsed = _extract_valid_choice(answers.get("triage"), set(FAIR_PLAY_VERDICTS), min_confidence)
            if parsed is not None:
                choice, conf, probs = parsed
                reasons = [f"Jev triage: {choice.replace('_', ' ')} ({conf * 100:.0f}% confidence)"]
                reasons.extend(r for r in rule_reasons if r not in reasons)
                return {
                    **base,
                    "verdict": choice,
                    "confidence": round(conf, 4),
                    "source": "jev",
                    "reasons": reasons,
                    "probabilities": probs,
                }

    return {
        **base,
        "verdict": rule_verdict,
        "confidence": None,
        "source": "fallback",
        "reasons": rule_reasons,
        "probabilities": {},
    }


def _deterministic_moderate_chat(text: str) -> dict[str, Any]:
    cleaned = str(text or "").strip()
    if _URL_OR_SCAM_RE.search(cleaned) or _REPEATED_CHAR_SPAM_RE.search(cleaned):
        return {
            "allowed": False,
            "choice": "spam_scam",
            "confidence": None,
            "source": "rules",
            "reason": "Spam or external links are not allowed in match chat",
        }
    if _SEVERE_ABUSE_RE.search(cleaned):
        return {
            "allowed": False,
            "choice": "harassment_hate",
            "confidence": None,
            "source": "rules",
            "reason": "Message blocked by chat moderation",
        }
    if _MILD_TRASH_TALK_RE.search(cleaned):
        return {
            "allowed": True,
            "choice": "mild",
            "confidence": None,
            "source": "rules",
            "reason": None,
        }
    return {
        "allowed": True,
        "choice": "ok",
        "confidence": None,
        "source": "rules",
        "reason": None,
    }


async def moderate_chat(
    text: str,
    *,
    min_confidence: float = DEFAULT_MIN_CONFIDENCE,
    http_post: HttpPostFn | None = None,
) -> dict[str, Any]:
    """Classify a match chat message into ok | mild | harassment_hate | spam_scam.

    Uses cloud TypeSafe Jev when `$TYPESAFE_API_KEY` is configured (or `http_post`
    is provided in tests), gated by `min_confidence` (default 0.70). Falls back
    deterministically to keyword/URL/spam rules on unset key, timeout, error,
    or low confidence.
    """
    cleaned = str(text or "").strip()
    if not cleaned:
        return {
            "allowed": True,
            "choice": "ok",
            "confidence": None,
            "source": "rules",
            "reason": None,
        }

    if http_post is not None or _api_key():
        state = f"Online chess match chat message:\n{cleaned[:300]}"
        questions = {
            "moderation": {
                "type": "choice",
                "instructions": "Classify the safety of this online chess match chat message.",
                "criteria": {
                    "ok": "Normal chess chat, greetings (gg, glhf), sportsmanship, or neutral conversation.",
                    "mild": "Mild frustration, light banter, or minor rudeness without hate speech or threats.",
                    "harassment_hate": "Personal harassment, slurs, hate speech, threats, or self-harm encouragement.",
                    "spam_scam": "Spam, advertising, phishing links, scams, or repetitive gibberish.",
                },
            }
        }
        answers = await evaluate(state, questions, timeout=2.5, http_post=http_post)
        if answers is not None:
            parsed = _extract_valid_choice(
                answers.get("moderation"),
                set(CHAT_CATEGORIES),
                min_confidence,
            )
            if parsed is not None:
                choice, conf, _ = parsed
                allowed = choice in ("ok", "mild")
                reason = None
                if choice == "spam_scam":
                    reason = "Spam or promotional content is not allowed in match chat"
                elif choice == "harassment_hate":
                    reason = "Message blocked by chat moderation"
                return {
                    "allowed": allowed,
                    "choice": choice,
                    "confidence": conf,
                    "source": "jev",
                    "reason": reason,
                }

    return _deterministic_moderate_chat(cleaned)


def _candidate_wp_drop(cand: dict[str, Any]) -> float:
    for key in ("wpLoss", "winDrop", "win_drop", "winPctDrop"):
        val = cand.get(key)
        if val is not None and not isinstance(val, bool):
            try:
                return abs(float(val))
            except (TypeError, ValueError):
                pass
    return 0.0


def _candidate_cp_loss(cand: dict[str, Any]) -> int:
    for key in ("cpLoss", "cp_loss"):
        val = cand.get(key)
        if val is not None and not isinstance(val, bool):
            try:
                return abs(int(val))
            except (TypeError, ValueError):
                pass
    return 0


def _format_key_moment(cand: dict[str, Any]) -> dict[str, Any]:
    ply = int(cand.get("ply", 0))
    san = str(cand.get("san", ""))
    best_move = cand.get("bestMove") if "bestMove" in cand else cand.get("best_move")
    best_str = str(best_move) if best_move else None
    reason = cand.get("reason")
    if not isinstance(reason, str) or not reason.strip():
        cls = str(cand.get("classification") or "Mistake")
        wp_drop = _candidate_wp_drop(cand)
        cp_loss = _candidate_cp_loss(cand)
        if wp_drop > 0.0 and cp_loss > 0:
            reason = f"{cls}: {wp_drop:.1f}% win-chance swing ({cp_loss} cp loss)"
        elif wp_drop > 0.0:
            reason = f"{cls}: {wp_drop:.1f}% win-chance swing"
        elif cp_loss > 0:
            reason = f"{cls}: {cp_loss} cp loss"
        else:
            reason = cls
    return {
        "ply": ply,
        "san": san,
        "reason": reason,
        "bestMove": best_str,
    }


async def pick_key_moments(
    summary: dict[str, Any],
    candidates: list[dict[str, Any]],
    max_moments: int = 3,
    *,
    min_confidence: float = DEFAULT_MIN_CONFIDENCE,
    http_post: HttpPostFn | None = None,
) -> list[dict[str, Any]]:
    """Select up to `max_moments` key coaching moments from engine-computed candidates.

    Stockfish owns all evaluations, win-percentage drops, and best moves.
    Deterministic fallback ranks candidates by largest win-% drop (tie-broken
    by centipawn loss and ply). When `$TYPESAFE_API_KEY` is configured (or
    `http_post` is provided in tests) and there are more candidates than
    `max_moments`, Jev chooses the primary coaching focus among the top
    engine candidates above `min_confidence` (0.70).
    """
    if not candidates or max_moments <= 0:
        return []

    ranked = sorted(
        candidates,
        key=lambda c: (-_candidate_wp_drop(c), -_candidate_cp_loss(c), int(c.get("ply", 0))),
    )
    pool = ranked[:8]
    if len(pool) <= max_moments:
        return [_format_key_moment(c) for c in pool]

    if http_post is not None or _api_key():
        w_acc = summary.get("whiteAccuracy")
        b_acc = summary.get("blackAccuracy")
        lines = [
            f"Chess game review summary: whiteAccuracy={w_acc}, blackAccuracy={b_acc}, candidates={len(pool)}."
        ]
        criteria: dict[str, str] = {}
        for idx, cand in enumerate(pool):
            key = f"c{idx}"
            ply = int(cand.get("ply", 0))
            move_no = (ply + 1) // 2
            side = cand.get("side") or ("White" if ply % 2 == 1 else "Black")
            san = str(cand.get("san", ""))
            cls = str(cand.get("classification") or "Mistake")
            wp_drop = _candidate_wp_drop(cand)
            cp_loss = _candidate_cp_loss(cand)
            best = cand.get("bestMove") or cand.get("best_move") or "-"
            desc = f"Move {move_no} ({side}) {san}: {cls}, winDrop={wp_drop:.1f}%, cpLoss={cp_loss}, best={best}"
            lines.append(f"{key}: {desc}")
            criteria[key] = desc

        state = "\n".join(lines)[:MAX_STATE_CHARS]
        questions = {
            "primary_moment": {
                "type": "choice",
                "instructions": (
                    "Pick the single most instructive turning point for the player to study "
                    "from these Stockfish-verified candidate mistakes."
                ),
                "criteria": criteria,
            }
        }
        answers = await evaluate(state, questions, timeout=3.5, http_post=http_post)
        if answers is not None:
            parsed = _extract_valid_choice(
                answers.get("primary_moment"),
                set(criteria.keys()),
                min_confidence,
            )
            if parsed is not None:
                chosen_key, _, probs = parsed
                order = sorted(
                    range(len(pool)),
                    key=lambda i: (
                        0 if f"c{i}" == chosen_key else 1,
                        -probs.get(f"c{i}", 0.0),
                        i,
                    ),
                )
                return [_format_key_moment(pool[i]) for i in order[:max_moments]]

    return [_format_key_moment(c) for c in pool[:max_moments]]
