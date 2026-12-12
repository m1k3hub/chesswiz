"""play_rules — pure-Python standard-chess rules engine (Phase 4 fallback).

Per docs/plans/ONLINE_PLAY_PLAN.md decision 1, the canonical server-side move validator is
the scidb C++ rules engine via a stateless `position/legal` Tcl bridge command.
That bridge requires the scidb interpreter, which is not wired in every
deployment (health reports `tclBridge: disabled`). This module is the
**documented fallback** active for v1: a self-contained standard-chess engine
(no python-chess dependency) used by play_service when the bridge is unavailable.

Scope: standard chess with castling, en passant, promotion, and terminal
detection (checkmate / stalemate / insufficient material / threefold repetition
/ fifty-move). Chess960 castling is NOT implemented here — Chess960 matches
must route through the scidb C++ bridge (Phase 4.5). The parity test
(tests/test_play_rules.py) pins standard-chess outcomes.

Board representation: dict mapping (file, rank) -> piece char, where file/rank
are 0-7 (file 0 = 'a', rank 0 = '1'). Pieces are one of 'PNBRQK' (white) /
'pnbrqk' (black). Empty squares are absent from the dict.
"""

from __future__ import annotations

from dataclasses import dataclass, field
import re
from typing import Any

FILES = "abcdefgh"

WHITE = "w"
BLACK = "b"

VALID_VARIANTS: tuple[str, ...] = (
    "standard",
    "chess960",
    "threeCheck",
    "kingOfTheHill",
    "crazyhouse",
    "antichess",
    "losers",
)
VALID_VARIANTS_SET: frozenset[str] = frozenset(VALID_VARIANTS)

KOTH_CENTER_SQUARES: frozenset[tuple[int, int]] = frozenset({
    (3, 3),  # d4
    (4, 3),  # e4
    (3, 4),  # d5
    (4, 4),  # e5
})
_POCKET_PIECES: tuple[str, ...] = ("P", "N", "B", "R", "Q")
_DROP_UCI_RE = re.compile(r"^([PNBRQ])@([a-h][1-8])$")
_CHECKS_FIELD_RE = re.compile(r"^\+(\d+)\+(\d+)$")


def sq(file: int, rank: int) -> str:
    return FILES[file] + str(rank + 1)


def parse_square(name: str) -> tuple[int, int]:
    return (FILES.index(name[0]), int(name[1]) - 1)


@dataclass
class Position:
    board: dict[tuple[int, int], str]
    turn: str  # 'w' | 'b'
    castling: set[str]  # subset of {'K','Q','k','q'}
    ep: tuple[int, int] | None  # en-passant target square
    halfmove: int  # 50-move rule half-move clock
    fullmove: int
    history: list[str] = field(default_factory=list)  # position keys for repetition

    def key(self) -> str:
        # Repetition key: board + turn + castling + ep (ignore clocks).
        rows = []
        for r in range(7, -1, -1):
            row = ""
            for f in range(8):
                row += self.board.get((f, r), ".")
            rows.append(row)
        return "/".join(rows) + "|" + self.turn + "|" + "".join(sorted(self.castling)) + "|" + (sq(*self.ep) if self.ep else "-")


def parse_fen(fen: str) -> Position:
    parts = fen.strip().split()
    rows = parts[0].split("/")
    if len(rows) != 8:
        raise ValueError("bad FEN ranks")
    board: dict[tuple[int, int], str] = {}
    for i, row in enumerate(rows):
        rank = 7 - i
        file = 0
        for ch in row:
            if ch.isdigit():
                file += int(ch)
            else:
                board[(file, rank)] = ch
                file += 1
    turn = parts[1] if len(parts) > 1 else "w"
    castling = set(c for c in (parts[2] if len(parts) > 2 else "-") if c in "KQkq")
    ep = parse_square(parts[3]) if len(parts) > 3 and parts[3] != "-" else None
    halfmove = int(parts[4]) if len(parts) > 4 and parts[4].isdigit() else 0
    fullmove = int(parts[5]) if len(parts) > 5 and parts[5].isdigit() else 1
    return Position(board, turn, castling, ep, halfmove, fullmove)


def to_fen(pos: Position) -> str:
    rows = []
    for r in range(7, -1, -1):
        row = ""
        empty = 0
        for f in range(8):
            p = pos.board.get((f, r))
            if p is None:
                empty += 1
            else:
                if empty:
                    row += str(empty)
                    empty = 0
                row += p
        if empty:
            row += str(empty)
        rows.append(row)
    return (
        "/".join(rows)
        + " " + pos.turn
        + " " + ("".join(sorted(pos.castling, key=lambda c: "KQkq".index(c))) or "-")
        + " " + (sq(*pos.ep) if pos.ep else "-")
        + " " + str(pos.halfmove)
        + " " + str(pos.fullmove)
    )


def _color(piece: str) -> str:
    return WHITE if piece.isupper() else BLACK


def _opposite(color: str) -> str:
    return BLACK if color == WHITE else WHITE


KNIGHT_DELTAS = [(1, 2), (2, 1), (2, -1), (1, -2), (-1, -2), (-2, -1), (-2, 1), (-1, 2)]
KING_DELTAS = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)]
BISHOP_DIRS = [(1, 1), (1, -1), (-1, 1), (-1, -1)]
ROOK_DIRS = [(1, 0), (-1, 0), (0, 1), (0, -1)]
QUEEN_DIRS = BISHOP_DIRS + ROOK_DIRS


def _on_board(f: int, r: int) -> bool:
    return 0 <= f < 8 and 0 <= r < 8


def _find_king(pos: Position, color: str) -> tuple[int, int] | None:
    target = "K" if color == WHITE else "k"
    for (f, r), p in pos.board.items():
        if p == target:
            return (f, r)
    return None


def _attacked_by(pos: Position, file: int, rank: int, by_color: str) -> bool:
    """Is square (file,rank) attacked by `by_color`?"""
    # Pawn attacks: a pawn of by_color on (pf, pr) attacks (file,rank) if diagonal.
    pawn = "P" if by_color == WHITE else "p"
    # White pawns attack upward (rank+1); they sit on rank-1 relative to target.
    pr = rank - 1 if by_color == WHITE else rank + 1
    for pf in (file - 1, file + 1):
        if _on_board(pf, pr) and pos.board.get((pf, pr)) == pawn:
            return True
    # Knight
    knight = "N" if by_color == WHITE else "n"
    for df, dr in KNIGHT_DELTAS:
        if _on_board(file + df, rank + dr) and pos.board.get((file + df, rank + dr)) == knight:
            return True
    # King
    king = "K" if by_color == WHITE else "k"
    for df, dr in KING_DELTAS:
        if _on_board(file + df, rank + dr) and pos.board.get((file + df, rank + dr)) == king:
            return True
    # Sliding: bishop/queen on diagonals, rook/queen on lines.
    bishop = "B" if by_color == WHITE else "b"
    queen = "Q" if by_color == WHITE else "q"
    rook = "R" if by_color == WHITE else "r"
    for df, dr in BISHOP_DIRS:
        f, r = file + df, rank + dr
        while _on_board(f, r):
            p = pos.board.get((f, r))
            if p is not None:
                if _color(p) == by_color and p.lower() in ("b", "q"):
                    return True
                break
            f, r = f + df, r + dr
    for df, dr in ROOK_DIRS:
        f, r = file + df, rank + dr
        while _on_board(f, r):
            p = pos.board.get((f, r))
            if p is not None:
                if _color(p) == by_color and p.lower() in ("r", "q"):
                    return True
                break
            f, r = f + df, r + dr
    return False


def _in_check(pos: Position, color: str) -> bool:
    king = _find_king(pos, color)
    if king is None:
        return False
    return _attacked_by(pos, king[0], king[1], _opposite(color))


@dataclass
class Move:
    from_sq: tuple[int, int]
    to_sq: tuple[int, int]
    promo: str | None = None  # 'q','r','b','n' (lowercase)
    is_castle: str | None = None  # 'K' | 'Q' | None (side)
    is_ep: bool = False


def _pseudo_moves(pos: Position) -> list[Move]:
    color = pos.turn
    moves: list[Move] = []
    for (f, r), p in list(pos.board.items()):
        if _color(p) != color:
            continue
        pt = p.lower()
        if pt == "p":
            direction = 1 if color == WHITE else -1
            start_rank = 1 if color == WHITE else 6
            promo_rank = 7 if color == WHITE else 0
            # forward one
            if _on_board(f, r + direction) and (f, r + direction) not in pos.board:
                if r + direction == promo_rank:
                    for pr in ("q", "r", "b", "n"):
                        moves.append(Move((f, r), (f, r + direction), promo=pr))
                else:
                    moves.append(Move((f, r), (f, r + direction)))
                # forward two
                if r == start_rank and (f, r + 2 * direction) not in pos.board:
                    moves.append(Move((f, r), (f, r + 2 * direction)))
            # captures
            for cf in (f - 1, f + 1):
                if _on_board(cf, r + direction):
                    target = (cf, r + direction)
                    enemy = pos.board.get(target)
                    if enemy is not None and _color(enemy) == _opposite(color):
                        if r + direction == promo_rank:
                            for pr in ("q", "r", "b", "n"):
                                moves.append(Move((f, r), target, promo=pr))
                        else:
                            moves.append(Move((f, r), target))
                    elif pos.ep == target:
                        moves.append(Move((f, r), target, is_ep=True))
        elif pt == "n":
            for df, dr in KNIGHT_DELTAS:
                tf, tr = f + df, r + dr
                if _on_board(tf, tr):
                    enemy = pos.board.get((tf, tr))
                    if enemy is None or _color(enemy) == _opposite(color):
                        moves.append(Move((f, r), (tf, tr)))
        elif pt == "k":
            for df, dr in KING_DELTAS:
                tf, tr = f + df, r + dr
                if _on_board(tf, tr):
                    enemy = pos.board.get((tf, tr))
                    if enemy is None or _color(enemy) == _opposite(color):
                        moves.append(Move((f, r), (tf, tr)))
            # castling (standard)
            home_rank = 0 if color == WHITE else 6 + 1  # white rank 0, black rank 7
            home_rank = 0 if color == WHITE else 7
            if r == home_rank and f == 4:
                # kingside
                right = "K" if color == WHITE else "k"
                if right in pos.castling and pos.board.get((5, home_rank)) is None and pos.board.get((6, home_rank)) is None:
                    if not _attacked_by(pos, 4, home_rank, _opposite(color)) and not _attacked_by(pos, 5, home_rank, _opposite(color)) and not _attacked_by(pos, 6, home_rank, _opposite(color)):
                        moves.append(Move((4, home_rank), (6, home_rank), is_castle="K"))
                # queenside
                right = "Q" if color == WHITE else "q"
                if right in pos.castling and pos.board.get((3, home_rank)) is None and pos.board.get((2, home_rank)) is None and pos.board.get((1, home_rank)) is None:
                    if not _attacked_by(pos, 4, home_rank, _opposite(color)) and not _attacked_by(pos, 3, home_rank, _opposite(color)) and not _attacked_by(pos, 2, home_rank, _opposite(color)):
                        moves.append(Move((4, home_rank), (2, home_rank), is_castle="Q"))
        else:
            dirs = {"b": BISHOP_DIRS, "r": ROOK_DIRS, "q": QUEEN_DIRS}[pt]
            for df, dr in dirs:
                tf, tr = f + df, r + dr
                while _on_board(tf, tr):
                    enemy = pos.board.get((tf, tr))
                    if enemy is None:
                        moves.append(Move((f, r), (tf, tr)))
                    else:
                        if _color(enemy) == _opposite(color):
                            moves.append(Move((f, r), (tf, tr)))
                        break
                    tf, tr = tf + df, tr + dr
    return moves


def _make_move(pos: Position, move: Move) -> Position:
    """Return a new Position with `move` applied (no legality check)."""
    board = dict(pos.board)
    color = pos.turn
    piece = board.pop(move.from_sq)
    halfmove = pos.halfmove + 1
    ep = None
    # En passant capture removes the pawn behind the target.
    if move.is_ep:
        cap_rank = move.from_sq[1]
        board.pop((move.to_sq[0], cap_rank))
    # Castling: move the rook too.
    if move.is_castle == "K":
        home_rank = move.from_sq[1]
        rook = board.pop((7, home_rank))
        board[(5, home_rank)] = rook
    elif move.is_castle == "Q":
        home_rank = move.from_sq[1]
        rook = board.pop((0, home_rank))
        board[(3, home_rank)] = rook
    # Place piece (with promotion).
    if move.promo:
        board[move.to_sq] = move.promo.upper() if color == WHITE else move.promo.lower()
    else:
        board[move.to_sq] = piece
    # Pawn double sets ep square.
    if piece.lower() == "p":
        halfmove = 0
        if abs(move.to_sq[1] - move.from_sq[1]) == 2:
            ep = ((move.from_sq[0] + move.to_sq[0]) // 2, (move.from_sq[1] + move.to_sq[1]) // 2)
    # Capture resets halfmove.
    if pos.board.get(move.to_sq) is not None and not move.is_ep:
        halfmove = 0
    # Update castling rights.
    castling = set(pos.castling)
    if piece == "K":
        castling.discard("K")
        castling.discard("Q")
    elif piece == "k":
        castling.discard("k")
        castling.discard("q")
    # Rook moves from home squares.
    if move.from_sq == (0, 0):
        castling.discard("Q")
    elif move.from_sq == (7, 0):
        castling.discard("K")
    elif move.from_sq == (0, 7):
        castling.discard("q")
    elif move.from_sq == (7, 7):
        castling.discard("k")
    # Rook captured on home square.
    if move.to_sq == (0, 0):
        castling.discard("Q")
    elif move.to_sq == (7, 0):
        castling.discard("K")
    elif move.to_sq == (0, 7):
        castling.discard("q")
    elif move.to_sq == (7, 7):
        castling.discard("k")
    fullmove = pos.fullmove + (1 if color == BLACK else 0)
    new_pos = Position(board, _opposite(color), castling, ep, halfmove, fullmove)
    return new_pos


def legal_moves(pos: Position) -> list[Move]:
    """All legal moves for the side to move (king not left in check)."""
    out = []
    for mv in _pseudo_moves(pos):
        new_pos = _make_move(pos, mv)
        if not _in_check(new_pos, pos.turn):  # mover's king safe
            out.append(mv)
    return out


def _san(pos: Position, move: Move, gives_check: bool, gives_mate: bool) -> str:
    if move.is_castle == "K":
        san = "O-O"
    elif move.is_castle == "Q":
        san = "O-O-O"
    else:
        piece = pos.board[move.from_sq]
        pt = piece.lower()
        is_capture = move.to_sq in pos.board or move.is_ep
        if pt == "p":
            if is_capture:
                san = FILES[move.from_sq[0]] + "x" + sq(*move.to_sq)
            else:
                san = sq(*move.to_sq)
            if move.promo:
                san += "=" + move.promo.upper()
        else:
            san = pt.upper()
            # Disambiguation: if another same-type piece can also move to target.
            ambiguous = []
            for m in legal_moves(pos):
                if m.to_sq == move.to_sq and m.from_sq != move.from_sq:
                    if pos.board.get(m.from_sq, "").lower() == pt:
                        ambiguous.append(m.from_sq)
            if ambiguous:
                same_file = any(a[0] == move.from_sq[0] for a in ambiguous)
                same_rank = any(a[1] == move.from_sq[1] for a in ambiguous)
                if not same_file:
                    san += FILES[move.from_sq[0]]
                elif not same_rank:
                    san += str(move.from_sq[1] + 1)
                else:
                    san += sq(*move.from_sq)
            if is_capture:
                san += "x"
            san += sq(*move.to_sq)
    if gives_mate:
        san += "#"
    elif gives_check:
        san += "+"
    return san


@dataclass
class MoveResult:
    legal: bool
    san: str | None = None
    fen: str | None = None
    checkmate: bool = False
    stalemate: bool = False
    draw: str | None = None  # 'insufficient' | 'threefold' | 'fifty' | None
    winner: str | None = None  # 'w' | 'b' | None
    termination: str | None = None
    variant_status: str | None = None
    variant_state: dict[str, Any] | None = None


def empty_pockets() -> dict[str, dict[str, int]]:
    return {
        "w": {p: 0 for p in _POCKET_PIECES},
        "b": {p: 0 for p in _POCKET_PIECES},
    }


def parse_crazyhouse_pockets(fen: str) -> dict[str, dict[str, int]]:
    """Extract Crazyhouse pockets from either Scidb `/Pp` 9th rank or Lichess `[Pp]` syntax."""
    pockets = empty_pockets()
    parts = fen.strip().split()
    if not parts:
        return pockets
    placement = parts[0]
    pocket_str = ""
    bracket_match = re.search(r"\[([PNBRQpnbrq]*)\]$", placement)
    if bracket_match:
        pocket_str = bracket_match.group(1)
    else:
        ranks = placement.split("/")
        if len(ranks) >= 9:
            pocket_str = ranks[8]
    for ch in pocket_str:
        upper = ch.upper()
        if upper in _POCKET_PIECES:
            side = "w" if ch.isupper() else "b"
            pockets[side][upper] += 1
    return pockets


def format_crazyhouse_pocket(pockets: dict[str, dict[str, int]]) -> str:
    out: list[str] = []
    for p in ("Q", "R", "B", "N", "P"):
        out.append(p * max(0, int(pockets.get("w", {}).get(p, 0))))
    for p in ("Q", "R", "B", "N", "P"):
        out.append(p.lower() * max(0, int(pockets.get("b", {}).get(p, 0))))
    return "".join(out)


def parse_three_check_counts(fen: str) -> dict[str, int]:
    """Parse Three-Check `+w+b` suffix from FEN (defaults to `{w: 0, b: 0}`)."""
    for tok in reversed(fen.strip().split()):
        m = _CHECKS_FIELD_RE.match(tok)
        if m:
            return {"w": int(m.group(1)), "b": int(m.group(2))}
    return {"w": 0, "b": 0}


def strip_variant_fen(fen: str) -> str:
    """Return a clean 6-field standard FEN with Crazyhouse pockets/`~` and `+w+b` removed."""
    parts = fen.strip().split()
    if not parts:
        return fen
    placement = re.sub(r"\[[^\]]*\]$", "", parts[0])
    ranks = placement.split("/")[:8]
    placement_clean = "/".join(r.replace("~", "") for r in ranks)
    rest = [p for p in parts[1:] if not _CHECKS_FIELD_RE.match(p)]
    return " ".join([placement_clean, *rest[:5]])


def initial_variant_state(variant: str) -> dict[str, Any] | None:
    if variant == "threeCheck":
        return {"checks": {"w": 0, "b": 0}}
    if variant == "crazyhouse":
        return {"pockets": empty_pockets()}
    return None


def extract_variant_state(variant: str, fen: str) -> dict[str, Any] | None:
    if variant == "threeCheck":
        return {"checks": parse_three_check_counts(fen)}
    if variant == "crazyhouse":
        return {"pockets": parse_crazyhouse_pockets(fen)}
    return None


def start_fen_for_variant(variant: str) -> str:
    if variant == "antichess":
        return "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w - - 0 1"
    return START_FEN


def _insufficient_material(pos: Position) -> bool:
    non_king = [(sq_pos, p) for sq_pos, p in pos.board.items() if p.lower() != "k"]
    # K vs K
    if len(non_king) == 0:
        return True
    # K+minor vs K
    if len(non_king) == 1 and non_king[0][1].lower() in ("b", "n"):
        return True
    # K+B vs K+B (or any bishop-only material) where all bishops share one square color
    if all(p.lower() == "b" for _, p in non_king):
        square_colors = {(f + r) % 2 for (f, r), _ in non_king}
        if len(square_colors) == 1:
            return True
    return False


def make_move(fen: str, uci: str) -> MoveResult:
    """Validate `uci` (e.g. 'e2e4', 'e7e8q') from `fen`; return result.

    Returns MoveResult(legal=False) for illegal moves. On a legal move, returns
    the new FEN, SAN, and terminal flags.
    """
    if len(uci) < 4:
        return MoveResult(legal=False)
    try:
        pos = parse_fen(fen)
    except Exception:
        return MoveResult(legal=False)
    try:
        ff, fr = parse_square(uci[0:2])
        tf, tr = parse_square(uci[2:4])
    except Exception:
        return MoveResult(legal=False)
    promo = uci[4].lower() if len(uci) >= 5 and uci[4].lower() in "qrbn" else None

    target = None
    for mv in legal_moves(pos):
        if mv.from_sq == (ff, fr) and mv.to_sq == (tf, tr):
            if promo is None and mv.promo is None:
                target = mv
                break
            if promo is not None and mv.promo == promo:
                target = mv
                break
            # allow auto-queen when no promo specified but move is a promotion
            if promo is None and mv.promo == "q":
                target = mv
                break
    if target is None:
        return MoveResult(legal=False)

    new_pos = _make_move(pos, target)
    if _in_check(new_pos, pos.turn):  # mover left in check
        return MoveResult(legal=False)

    opp = new_pos.turn
    opp_in_check = _in_check(new_pos, opp)
    opp_has_moves = len(legal_moves(new_pos)) > 0
    checkmate = opp_in_check and not opp_has_moves
    stalemate = (not opp_in_check) and not opp_has_moves

    # repetition / fifty (based on history including the new position)
    new_pos.history = list(pos.history) + [pos.key()]
    new_pos.history.append(new_pos.key())
    threefold = new_pos.history.count(new_pos.key()) >= 3
    fifty = new_pos.halfmove >= 100
    insufficient = _insufficient_material(new_pos)

    draw = None
    if insufficient:
        draw = "insufficient"
    elif threefold:
        draw = "threefold"
    elif stalemate:
        draw = "stalemate"
    elif fifty:
        draw = "fifty"

    san = _san(pos, target, gives_check=opp_in_check and not checkmate, gives_mate=checkmate)
    return MoveResult(
        legal=True,
        san=san,
        fen=to_fen(new_pos),
        checkmate=checkmate,
        stalemate=stalemate,
        draw=draw,
    )


START_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"


def make_koth_move(fen: str, uci: str) -> MoveResult:
    """King of the Hill: standard chess legality + moving King to d4/e4/d5/e5 wins immediately."""
    base = make_move(fen, uci)
    if not base.legal:
        return base
    pos = parse_fen(fen)
    ff, fr = parse_square(uci[0:2])
    tf, tr = parse_square(uci[2:4])
    moved_piece = pos.board.get((ff, fr), "")
    if moved_piece.lower() == "k" and (tf, tr) in KOTH_CENTER_SQUARES:
        return MoveResult(
            legal=True,
            san=base.san,
            fen=base.fen,
            checkmate=False,
            stalemate=False,
            draw=None,
            winner=pos.turn,
            termination="king_of_the_hill",
            variant_status="king_of_the_hill",
            variant_state=None,
        )
    if base.checkmate:
        base.winner = pos.turn
        base.termination = "checkmate"
        base.variant_status = "checkmate"
    elif base.stalemate:
        base.termination = "stalemate"
        base.variant_status = "stalemate"
    elif base.draw:
        base.termination = base.draw
        base.variant_status = "draw"
    else:
        base.variant_status = "playing"
    return base


def _pseudo_moves_antichess(pos: Position, *, allow_castling: bool = False) -> list[Move]:
    """Pseudo-legal moves for Antichess (king is a normal capturable piece, pawns may promote to king)."""
    color = pos.turn
    moves: list[Move] = []
    for (f, r), p in list(pos.board.items()):
        if _color(p) != color:
            continue
        pt = p.lower()
        if pt == "p":
            direction = 1 if color == WHITE else -1
            start_rank = 1 if color == WHITE else 6
            promo_rank = 7 if color == WHITE else 0
            promos = ("q", "r", "b", "n") if allow_castling else ("q", "r", "b", "n", "k")
            if _on_board(f, r + direction) and (f, r + direction) not in pos.board:
                if r + direction == promo_rank:
                    for pr in promos:
                        moves.append(Move((f, r), (f, r + direction), promo=pr))
                else:
                    moves.append(Move((f, r), (f, r + direction)))
                if r == start_rank and (f, r + 2 * direction) not in pos.board:
                    moves.append(Move((f, r), (f, r + 2 * direction)))
            for cf in (f - 1, f + 1):
                if _on_board(cf, r + direction):
                    target = (cf, r + direction)
                    enemy = pos.board.get(target)
                    if enemy is not None and _color(enemy) == _opposite(color):
                        if r + direction == promo_rank:
                            for pr in promos:
                                moves.append(Move((f, r), target, promo=pr))
                        else:
                            moves.append(Move((f, r), target))
                    elif pos.ep == target:
                        moves.append(Move((f, r), target, is_ep=True))
        elif pt == "n":
            for df, dr in KNIGHT_DELTAS:
                tf, tr = f + df, r + dr
                if _on_board(tf, tr):
                    enemy = pos.board.get((tf, tr))
                    if enemy is None or _color(enemy) == _opposite(color):
                        moves.append(Move((f, r), (tf, tr)))
        elif pt == "k":
            for df, dr in KING_DELTAS:
                tf, tr = f + df, r + dr
                if _on_board(tf, tr):
                    enemy = pos.board.get((tf, tr))
                    if enemy is None or _color(enemy) == _opposite(color):
                        moves.append(Move((f, r), (tf, tr)))
            if allow_castling:
                home_rank = 0 if color == WHITE else 7
                if r == home_rank and f == 4:
                    right = "K" if color == WHITE else "k"
                    if right in pos.castling and pos.board.get((5, home_rank)) is None and pos.board.get((6, home_rank)) is None:
                        if not _attacked_by(pos, 4, home_rank, _opposite(color)) and not _attacked_by(pos, 5, home_rank, _opposite(color)) and not _attacked_by(pos, 6, home_rank, _opposite(color)):
                            moves.append(Move((4, home_rank), (6, home_rank), is_castle="K"))
                    right = "Q" if color == WHITE else "q"
                    if right in pos.castling and pos.board.get((3, home_rank)) is None and pos.board.get((2, home_rank)) is None and pos.board.get((1, home_rank)) is None:
                        if not _attacked_by(pos, 4, home_rank, _opposite(color)) and not _attacked_by(pos, 3, home_rank, _opposite(color)) and not _attacked_by(pos, 2, home_rank, _opposite(color)):
                            moves.append(Move((4, home_rank), (2, home_rank), is_castle="Q"))
        else:
            dirs = {"b": BISHOP_DIRS, "r": ROOK_DIRS, "q": QUEEN_DIRS}[pt]
            for df, dr in dirs:
                tf, tr = f + df, r + dr
                while _on_board(tf, tr):
                    enemy = pos.board.get((tf, tr))
                    if enemy is None:
                        moves.append(Move((f, r), (tf, tr)))
                    else:
                        if _color(enemy) == _opposite(color):
                            moves.append(Move((f, r), (tf, tr)))
                        break
                    tf, tr = tf + df, tr + dr
    return moves


def _legal_moves_antichess(pos: Position, *, losers: bool = False) -> list[Move]:
    pseudo = _pseudo_moves_antichess(pos, allow_castling=losers)
    if losers:
        legal = [mv for mv in pseudo if not _in_check(_make_move(pos, mv), pos.turn)]
    else:
        legal = pseudo
    captures = [mv for mv in legal if mv.is_ep or mv.to_sq in pos.board]
    return captures if captures else legal


def _make_three_check_fallback(fen: str, uci: str) -> MoveResult:
    checks = parse_three_check_counts(fen)
    clean_fen = strip_variant_fen(fen)
    base = make_move(clean_fen, uci)
    if not base.legal or not base.fen:
        return MoveResult(legal=False)
    pos_before = parse_fen(clean_fen)
    mover = pos_before.turn
    new_pos = parse_fen(base.fen)
    opp = new_pos.turn
    if _in_check(new_pos, opp):
        checks[mover] = checks.get(mover, 0) + 1
    next_fen = base.fen
    if checks["w"] or checks["b"]:
        next_fen = f"{base.fen} +{checks['w']}+{checks['b']}"
    vstate = {"checks": dict(checks)}
    if checks[mover] >= 3:
        return MoveResult(
            legal=True,
            san=base.san,
            fen=next_fen,
            checkmate=False,
            stalemate=False,
            draw=None,
            winner=mover,
            termination="three_check",
            variant_status="three_check",
            variant_state=vstate,
        )
    if base.checkmate:
        return MoveResult(
            legal=True, san=base.san, fen=next_fen, checkmate=True,
            winner=mover, termination="checkmate", variant_status="checkmate", variant_state=vstate,
        )
    if base.stalemate:
        return MoveResult(
            legal=True, san=base.san, fen=next_fen, stalemate=True, draw="stalemate",
            termination="stalemate", variant_status="stalemate", variant_state=vstate,
        )
    return MoveResult(
        legal=True, san=base.san, fen=next_fen, draw=base.draw,
        termination=base.draw, variant_status="draw" if base.draw else "playing", variant_state=vstate,
    )


def _make_crazyhouse_fallback(fen: str, uci: str) -> MoveResult:
    pockets = parse_crazyhouse_pockets(fen)
    clean_fen = strip_variant_fen(fen)
    try:
        pos = parse_fen(clean_fen)
    except Exception:
        return MoveResult(legal=False)

    drop_m = _DROP_UCI_RE.match(uci.strip())
    if drop_m:
        piece_letter = drop_m.group(1)
        tf, tr = parse_square(drop_m.group(2))
        if (tf, tr) in pos.board:
            return MoveResult(legal=False)
        if piece_letter == "P" and tr in (0, 7):
            return MoveResult(legal=False)
        if pockets[pos.turn].get(piece_letter, 0) <= 0:
            return MoveResult(legal=False)
        new_board = dict(pos.board)
        new_board[(tf, tr)] = piece_letter if pos.turn == WHITE else piece_letter.lower()
        new_pos = Position(
            board=new_board,
            turn=_opposite(pos.turn),
            castling=set(pos.castling),
            ep=None,
            halfmove=0 if piece_letter == "P" else pos.halfmove + 1,
            fullmove=pos.fullmove + (1 if pos.turn == BLACK else 0),
        )
        if _in_check(new_pos, pos.turn):
            return MoveResult(legal=False)
        pockets[pos.turn][piece_letter] -= 1
        opp = new_pos.turn
        opp_in_check = _in_check(new_pos, opp)
        opp_has_moves = len(legal_moves(new_pos)) > 0 or _crazyhouse_has_legal_drop(new_pos, pockets)
        checkmate = opp_in_check and not opp_has_moves
        stalemate = (not opp_in_check) and not opp_has_moves
        san = f"{piece_letter}@{sq(tf, tr)}" + ("#" if checkmate else ("+" if opp_in_check else ""))
        out_fen = _attach_crazyhouse_pocket(to_fen(new_pos), pockets)
        vstate = {"pockets": pockets}
        return MoveResult(
            legal=True,
            san=san,
            fen=out_fen,
            checkmate=checkmate,
            stalemate=stalemate,
            draw="stalemate" if stalemate else None,
            winner=pos.turn if checkmate else None,
            termination="checkmate" if checkmate else ("stalemate" if stalemate else None),
            variant_status="checkmate" if checkmate else ("stalemate" if stalemate else "playing"),
            variant_state=vstate,
        )

    base = make_move(clean_fen, uci)
    if not base.legal or not base.fen:
        return MoveResult(legal=False)
    ff, fr = parse_square(uci[0:2])
    tf, tr = parse_square(uci[2:4])
    captured = pos.board.get((tf, tr))
    if captured is None and pos.board.get((ff, fr), "").lower() == "p" and pos.ep == (tf, tr):
        captured = "p" if pos.turn == WHITE else "P"
    if captured is not None:
        cap_type = captured.upper()
        if cap_type in _POCKET_PIECES:
            pockets[pos.turn][cap_type] += 1
    new_pos = parse_fen(base.fen)
    opp = new_pos.turn
    opp_in_check = _in_check(new_pos, opp)
    opp_has_moves = len(legal_moves(new_pos)) > 0 or _crazyhouse_has_legal_drop(new_pos, pockets)
    checkmate = opp_in_check and not opp_has_moves
    stalemate = (not opp_in_check) and not opp_has_moves
    out_fen = _attach_crazyhouse_pocket(base.fen, pockets)
    vstate = {"pockets": pockets}
    return MoveResult(
        legal=True,
        san=base.san,
        fen=out_fen,
        checkmate=checkmate,
        stalemate=stalemate,
        draw="stalemate" if stalemate else None,
        winner=pos.turn if checkmate else None,
        termination="checkmate" if checkmate else ("stalemate" if stalemate else None),
        variant_status="checkmate" if checkmate else ("stalemate" if stalemate else "playing"),
        variant_state=vstate,
    )


def _attach_crazyhouse_pocket(fen: str, pockets: dict[str, dict[str, int]]) -> str:
    p_str = format_crazyhouse_pocket(pockets)
    parts = fen.split()
    if p_str:
        parts[0] = f"{parts[0]}/{p_str}"
    return " ".join(parts)


def _crazyhouse_has_legal_drop(pos: Position, pockets: dict[str, dict[str, int]]) -> bool:
    hand = pockets.get(pos.turn, {})
    available = [p for p in _POCKET_PIECES if hand.get(p, 0) > 0]
    if not available:
        return False
    for f in range(8):
        for r in range(8):
            if (f, r) in pos.board:
                continue
            for p in available:
                if p == "P" and r in (0, 7):
                    continue
                nb = dict(pos.board)
                nb[(f, r)] = p if pos.turn == WHITE else p.lower()
                if not _in_check(Position(nb, pos.turn, pos.castling, None, pos.halfmove, pos.fullmove), pos.turn):
                    return True
    return False


def _make_antichess_fallback(fen: str, uci: str, *, losers: bool = False) -> MoveResult:
    clean_fen = strip_variant_fen(fen)
    try:
        pos = parse_fen(clean_fen)
    except Exception:
        return MoveResult(legal=False)
    u = uci.strip()
    if losers and u in ("O-O", "O-O-O"):
        home_rank = 0 if pos.turn == WHITE else 7
        u = f"e{home_rank + 1}{'g' if u == 'O-O' else 'c'}{home_rank + 1}"
    if len(u) < 4:
        return MoveResult(legal=False)
    try:
        ff, fr = parse_square(u[0:2])
        tf, tr = parse_square(u[2:4])
    except Exception:
        return MoveResult(legal=False)
    valid_promos = "qrbn" if losers else "qrbnk"
    promo = u[4].lower() if len(u) >= 5 and u[4].lower() in valid_promos else None
    legal = _legal_moves_antichess(pos, losers=losers)
    target = None
    for mv in legal:
        if mv.from_sq == (ff, fr) and mv.to_sq == (tf, tr):
            if promo is None and mv.promo is None:
                target = mv
                break
            if promo is not None and mv.promo == promo:
                target = mv
                break
            if promo is None and mv.promo == "q":
                target = mv
                break
    if target is None:
        return MoveResult(legal=False)
    new_pos = _make_move(pos, target)
    if not losers:
        new_pos.castling = set()
    opp = new_pos.turn
    opp_pieces = [p for p in new_pos.board.values() if _color(p) == opp]
    opp_legal = _legal_moves_antichess(new_pos, losers=losers)
    if losers:
        opp_won = len(opp_pieces) <= 1 or len(opp_legal) == 0
        term = "losers"
    else:
        opp_won = len(opp_pieces) == 0 or len(opp_legal) == 0
        term = "antichess"
    piece = pos.board[target.from_sq]
    is_cap = target.to_sq in pos.board or target.is_ep
    if target.is_castle == "K":
        san = "O-O"
    elif target.is_castle == "Q":
        san = "O-O-O"
    elif piece.lower() == "p":
        san = (FILES[target.from_sq[0]] + "x" if is_cap else "") + sq(*target.to_sq) + (f"={target.promo.upper()}" if target.promo else "")
    else:
        san = piece.upper() + ("x" if is_cap else "") + sq(*target.to_sq)
    return MoveResult(
        legal=True,
        san=san,
        fen=to_fen(new_pos),
        checkmate=False,
        stalemate=False,
        draw=None,
        winner=opp if opp_won else None,
        termination=term if opp_won else None,
        variant_status=term if opp_won else "playing",
        variant_state=None,
    )


def make_variant_move(variant: str, fen: str, uci: str) -> MoveResult:
    """Pure-Python variant move validator (authoritative for standard & KOTH; fallback for native variants)."""
    if variant == "standard":
        res = make_move(fen, uci)
        if res.legal:
            pos = parse_fen(fen)
            if res.checkmate:
                res.winner = pos.turn
                res.termination = "checkmate"
                res.variant_status = "checkmate"
            elif res.stalemate:
                res.termination = "stalemate"
                res.variant_status = "stalemate"
            elif res.draw:
                res.termination = res.draw
                res.variant_status = "draw"
            else:
                res.variant_status = "playing"
        return res
    if variant == "kingOfTheHill":
        return make_koth_move(fen, uci)
    if variant == "threeCheck":
        return _make_three_check_fallback(fen, uci)
    if variant == "crazyhouse":
        return _make_crazyhouse_fallback(fen, uci)
    if variant == "antichess":
        return _make_antichess_fallback(fen, uci, losers=False)
    if variant == "losers":
        return _make_antichess_fallback(fen, uci, losers=True)
    raise ValueError(f"unsupported variant: {variant}")