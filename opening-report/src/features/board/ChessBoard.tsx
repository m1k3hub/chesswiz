/*
 * ChessBoard — React chessboard with chess.js move validation and a simple
 * CSS/SVG renderer. No chessboard.js or jQuery dependency.
 *
 * Ports the board + move-list logic from public/js/app.js.
 */

import {
  useState,
  useCallback,
  useRef,
  useEffect,
  forwardRef,
  useImperativeHandle,
  type ChangeEvent,
  type KeyboardEvent,
} from 'react';
import { Chess, type Square } from 'chess.js';
import { useWorkspaceStore } from '@/state/workspace';
import { isValidFen } from '@/lib/validation';
import type { PlayMode } from '@/types';
import PromotionPicker, { type PromoPiece } from './PromotionPicker';
import './ChessBoard.css';

/* ---------- types ---------- */

export interface GameMove {
  san: string;
  uci: string;
  fen: string;
  color: 'w' | 'b';
  /** Original FEN castling field (preserving Shredder-FEN letters when present). */
  rawCastling?: string;
}

export interface ChessBoardHandle {
  getMoves: () => GameMove[];
  getCurrentFen: () => string;
  /** Apply a move by UCI (e.g. "e2e4", "e7e8q") programmatically — used by the
   * hotseat controller and the live WebSocket play channel. Returns false on
   * illegal move. When the server supplies FEN/SAN, that authoritative result
   * is applied directly so native Chess960 moves need no chess.js equivalent. */
  applyExternalMove: (uci: string, fen?: string, san?: string) => boolean;
  /** Replace the tail optimistic move's position/SAN with the authoritative server snapshot. */
  reconcileLastMove: (uci: string, fen: string, san?: string) => boolean;
  /** Roll back an optimistic local move after authoritative server rejection. */
  rollbackLastMove: () => void;
}

interface ChessBoardProps {
  onPositionChange?: (fen: string) => void;
  /** 'analysis' (default) = free move, takeback, FEN load. 'play' = legal-only,
   *  no takeback, no FEN load, opponent-side rejection when myColor is set. */
  mode?: PlayMode;
  /** When set in play mode, only this colour's pieces are selectable by click
   *  — prevents moving the opponent's pieces on their turn. Undefined = hotseat
   *  (both sides playable on their turn). */
  myColor?: 'w' | 'b';
  /** Optional start position seed (FEN). Respected at mount only; this is a
   *  match seed, not a mid-game load, so it is allowed in play mode. Used for
   *  Chess960/custom starts and for tests. */
  startFen?: string;
  /** Native play variant. Chess960 enables king-to-own-rook castling intents. */
  variant?: 'standard' | 'chess960';
  /** Disables board interaction (used for finished matches and lobby preview). */
  readOnly?: boolean;
  /** Sync FEN and __scidbGameMoves to the global analysis workspace store.
   *  Defaults to true in analysis mode and false in play mode. */
  syncGlobalState?: boolean;
}

/* ---------- constants ---------- */

/** Filled glyph set — coloured via CSS for contrast on both square shades. */
const PIECE_GLYPH: Record<string, string> = {
  k: '♚', q: '♛', r: '♜', b: '♝', n: '♞', p: '♟',
};

const FILES = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'] as const;
const RANKS = [8, 7, 6, 5, 4, 3, 2, 1] as const;

/* ---------- FEN / Chess960 helpers ---------- */

function expandFenRank(rankStr: string): string[] {
  const squares: string[] = [];
  for (const ch of rankStr) {
    if (ch >= '1' && ch <= '8') {
      for (let i = 0; i < Number(ch); i++) squares.push('');
    } else {
      squares.push(ch);
    }
  }
  return squares;
}

/**
 * Convert Shredder-FEN castling rook-file letters (e.g. `HAha`, `CGcg`) into
 * X-FEN `KQkq` flags so `chess.js` can parse the position without throwing,
 * while returning the original `rawRights` string for exact Chess960 validation.
 */
// eslint-disable-next-line react-refresh/only-export-components
export function normalizeFenForChessJs(fen: string): { normalizedFen: string; rawRights: string } {
  const trimmed = fen.trim();
  const parts = trimmed.split(/\s+/);
  if (parts.length < 4) {
    return { normalizedFen: trimmed, rawRights: '-' };
  }
  const rawRights = parts[2] || '-';
  if (rawRights === '-' || /^[KQkq]+$/.test(rawRights)) {
    return { normalizedFen: parts.join(' '), rawRights };
  }

  const ranks = parts[0].split('/');
  const rank8 = ranks.length === 8 ? expandFenRank(ranks[0]) : [];
  const rank1 = ranks.length === 8 ? expandFenRank(ranks[7]) : [];
  const wKingFile = rank1.indexOf('K');
  const bKingFile = rank8.indexOf('k');

  let hasWK = false;
  let hasWQ = false;
  let hasBK = false;
  let hasBQ = false;

  for (const ch of rawRights) {
    if (ch === 'K') hasWK = true;
    else if (ch === 'Q') hasWQ = true;
    else if (ch === 'k') hasBK = true;
    else if (ch === 'q') hasBQ = true;
    else if (ch >= 'A' && ch <= 'H') {
      const file = ch.charCodeAt(0) - 65;
      if (wKingFile >= 0 && file > wKingFile) hasWK = true;
      else if (wKingFile >= 0 && file < wKingFile) hasWQ = true;
    } else if (ch >= 'a' && ch <= 'h') {
      const file = ch.charCodeAt(0) - 97;
      if (bKingFile >= 0 && file > bKingFile) hasBK = true;
      else if (bKingFile >= 0 && file < bKingFile) hasBQ = true;
    }
  }

  const canonical =
    (hasWK ? 'K' : '') +
    (hasWQ ? 'Q' : '') +
    (hasBK ? 'k' : '') +
    (hasBQ ? 'q' : '');
  parts[2] = canonical || '-';
  return { normalizedFen: parts.join(' '), rawRights };
}

function createChessSafe(fen?: string): { chess: Chess; rawRights: string } {
  if (!fen) {
    return { chess: new Chess(), rawRights: 'KQkq' };
  }
  const { normalizedFen, rawRights } = normalizeFenForChessJs(fen);
  try {
    return { chess: new Chess(normalizedFen), rawRights };
  } catch {
    return { chess: new Chess(), rawRights: 'KQkq' };
  }
}

function hasCastlingRightForRook(
  chess: Chess,
  rawRights: string,
  color: 'w' | 'b',
  kingFile: number,
  rookFile: number,
  homeRank: '1' | '8',
): boolean {
  if (!rawRights || rawRights === '-') return false;
  const kingside = rookFile > kingFile;
  const sideRights = rawRights
    .split('')
    .filter((ch) => (color === 'w' ? ch >= 'A' && ch <= 'Z' : ch >= 'a' && ch <= 'z'));
  if (sideRights.length === 0) return false;

  const shredderLetters = sideRights.filter((ch) =>
    color === 'w' ? ch >= 'A' && ch <= 'H' : ch >= 'a' && ch <= 'h',
  );
  if (shredderLetters.length > 0) {
    const rookChar = color === 'w' ? FILES[rookFile].toUpperCase() : FILES[rookFile];
    return shredderLetters.includes(rookChar);
  }

  const needed = color === 'w' ? (kingside ? 'K' : 'Q') : (kingside ? 'k' : 'q');
  if (!sideRights.includes(needed)) return false;

  // Under X-FEN (`KQkq`), castling applies to the outermost rook on that side.
  if (kingside) {
    for (let f = 7; f > kingFile; f--) {
      const p = chess.get(`${FILES[f]}${homeRank}` as Square);
      if (p?.type === 'r' && p.color === color) return f === rookFile;
    }
    return false;
  }
  for (let f = 0; f < kingFile; f++) {
    const p = chess.get(`${FILES[f]}${homeRank}` as Square);
    if (p?.type === 'r' && p.color === color) return f === rookFile;
  }
  return false;
}

function stripColorRights(rawRights: string, color: 'w' | 'b'): string {
  if (!rawRights || rawRights === '-') return '-';
  const kept = rawRights
    .split('')
    .filter((ch) => (color === 'w' ? ch >= 'a' && ch <= 'z' : ch >= 'A' && ch <= 'Z'))
    .join('');
  return kept || '-';
}

function stripRookRight(
  rawRights: string,
  color: 'w' | 'b',
  rookSquare: string,
  chessBefore: Chess,
): string {
  if (!rawRights || rawRights === '-') return '-';
  const homeRank = color === 'w' ? '1' : '8';
  if (rookSquare[1] !== homeRank) return rawRights;
  const rookFile = FILES.indexOf(rookSquare[0] as (typeof FILES)[number]);
  if (rookFile < 0) return rawRights;

  const fileChar = color === 'w' ? FILES[rookFile].toUpperCase() : FILES[rookFile];
  if (rawRights.includes(fileChar)) {
    const next = rawRights.replace(fileChar, '');
    return next || '-';
  }

  // Standard X-FEN (`KQkq`): find king on homeRank to see whether this was outermost K or Q rook.
  let kingFile = -1;
  for (let f = 0; f < 8; f++) {
    const p = chessBefore.get(`${FILES[f]}${homeRank}` as Square);
    if (p?.type === 'k' && p.color === color) {
      kingFile = f;
      break;
    }
  }
  if (kingFile < 0) return rawRights;
  if (rookFile > kingFile) {
    let outermost = -1;
    for (let f = 7; f > kingFile; f--) {
      const p = chessBefore.get(`${FILES[f]}${homeRank}` as Square);
      if (p?.type === 'r' && p.color === color) { outermost = f; break; }
    }
    if (outermost === rookFile) {
      const next = rawRights.replace(color === 'w' ? 'K' : 'k', '');
      return next || '-';
    }
  } else if (rookFile < kingFile) {
    let outermost = -1;
    for (let f = 0; f < kingFile; f++) {
      const p = chessBefore.get(`${FILES[f]}${homeRank}` as Square);
      if (p?.type === 'r' && p.color === color) { outermost = f; break; }
    }
    if (outermost === rookFile) {
      const next = rawRights.replace(color === 'w' ? 'Q' : 'q', '');
      return next || '-';
    }
  }
  return rawRights;
}

/* ---------- component ---------- */

const ChessBoard = forwardRef<ChessBoardHandle, ChessBoardProps>(
  ({ onPositionChange, mode = 'analysis', myColor, startFen, variant = 'standard', readOnly = false, syncGlobalState }, ref) => {
    const chessRef = useRef<Chess | null>(null);
    const rawRightsRef = useRef<string>('KQkq');
    if (chessRef.current === null) {
      const init = createChessSafe(startFen);
      chessRef.current = init.chess;
      rawRightsRef.current = init.rawRights;
    }

    const [gameHistory, setGameHistory] = useState<GameMove[]>([]);
    const [currentPly, setCurrentPly] = useState(0);
    const [flipped, setFlipped] = useState(myColor === 'b');
    const [selectedSquare, setSelectedSquare] = useState<string | null>(null);
    const [validTargets, setValidTargets] = useState<Set<string>>(new Set());
    const [fenInput, setFenInput] = useState('');
    const [pendingPromotion, setPendingPromotion] = useState<{ from: string; to: string } | null>(null);

    const isPlay = mode === 'play';
    const shouldSyncGlobal = syncGlobalState ?? !isPlay;

    const setCurrentFen = useWorkspaceStore((s) => s.setCurrentFen);

    useEffect(() => {
      if (myColor) setFlipped(myColor === 'b');
    }, [myColor]);

    useEffect(() => {
      if (readOnly) {
        setSelectedSquare(null);
        setValidTargets(new Set());
        setPendingPromotion(null);
      }
    }, [readOnly]);

    // Refs to avoid stale closures inside callbacks.
    const gameHistoryRef = useRef(gameHistory);
    const currentPlyRef = useRef(currentPly);
    gameHistoryRef.current = gameHistory;
    currentPlyRef.current = currentPly;

    /* ----- position sync ----- */

    const syncPosition = useCallback(
      (newFen: string, notify = true) => {
        setFenInput(newFen);
        if (shouldSyncGlobal) {
          setCurrentFen(newFen);
        }
        if (notify) onPositionChange?.(newFen);
      },
      [setCurrentFen, onPositionChange, shouldSyncGlobal],
    );

    /* ----- authoritative result and Chess960 move construction ----- */

    const applyMoveWithFen = useCallback(
      (uci: string, fen: string, san: string, external = true): boolean => {
        try {
          const { normalizedFen, rawRights } = normalizeFenForChessJs(fen);
          const next = new Chess(normalizedFen);
          if (!isPlay && currentPlyRef.current < gameHistoryRef.current.length) {
            gameHistoryRef.current = gameHistoryRef.current.slice(0, currentPlyRef.current);
          }
          const entry: GameMove = {
            san: san || uci,
            uci,
            fen: next.fen(),
            color: chessRef.current!.turn(),
            rawCastling: rawRights,
          };
          chessRef.current = next;
          rawRightsRef.current = rawRights;
          const nextHistory = [...gameHistoryRef.current, entry];
          gameHistoryRef.current = nextHistory;
          currentPlyRef.current = nextHistory.length;
          setGameHistory(nextHistory);
          setCurrentPly(nextHistory.length);
          syncPosition(next.fen(), !external);
          return true;
        } catch {
          return false;
        }
      },
      [isPlay, syncPosition],
    );

    const chess960Castle = useCallback(
      (from: string, to: string): { uci: string; fen: string; san: string } | null => {
        if (variant !== 'chess960') return null;
        const chess = chessRef.current!;
        const king = chess.get(from as Square);
        const rook = chess.get(to as Square);
        if (!king || !rook || king.type !== 'k' || rook.type !== 'r') return null;
        if (king.color !== rook.color || king.color !== chess.turn()) return null;

        // Castling is only legal on the moving side's own back rank.
        const homeRank: '1' | '8' = king.color === 'w' ? '1' : '8';
        if (from[1] !== homeRank || to[1] !== homeRank) return null;

        const kingFile = FILES.indexOf(from[0] as (typeof FILES)[number]);
        const rookFile = FILES.indexOf(to[0] as (typeof FILES)[number]);
        if (kingFile < 0 || rookFile < 0 || kingFile === rookFile) return null;

        // Read castling rights BEFORE any board mutation so chess.js remove() never wipes them.
        const prevParts = chess.fen().split(' ');
        const prevRights = rawRightsRef.current || prevParts[2] || '-';
        if (!hasCastlingRightForRook(chess, prevRights, king.color, kingFile, rookFile, homeRank)) {
          return null;
        }

        const kingside = rookFile > kingFile;
        const kingDestFile = kingside ? 6 : 2; // g or c
        const rookDestFile = kingside ? 5 : 3; // f or d

        // Verify ALL squares on both king path and rook path (excluding king and rook start squares) are empty.
        const kingLo = Math.min(kingFile, kingDestFile);
        const kingHi = Math.max(kingFile, kingDestFile);
        for (let file = kingLo; file <= kingHi; file++) {
          if (file === kingFile || file === rookFile) continue;
          if (chess.get(`${FILES[file]}${homeRank}` as Square)) return null;
        }
        const rookLo = Math.min(rookFile, rookDestFile);
        const rookHi = Math.max(rookFile, rookDestFile);
        for (let file = rookLo; file <= rookHi; file++) {
          if (file === kingFile || file === rookFile) continue;
          if (chess.get(`${FILES[file]}${homeRank}` as Square)) return null;
        }

        const next = new Chess(chess.fen());
        next.remove(from as Square);
        next.remove(to as Square);
        next.put({ type: 'k', color: king.color }, `${FILES[kingDestFile]}${homeRank}` as Square);
        next.put({ type: 'r', color: rook.color }, `${FILES[rookDestFile]}${homeRank}` as Square);

        const nextPlacement = next.fen().split(' ')[0];
        const nextTurn = king.color === 'w' ? 'b' : 'w';
        const nextRights = stripColorRights(prevRights, king.color);
        const nextHalfmove = String(Number(prevParts[4]) + 1);
        const nextFullmove = king.color === 'b' ? String(Number(prevParts[5]) + 1) : prevParts[5];

        return {
          uci: from + to,
          fen: `${nextPlacement} ${nextTurn} ${nextRights} - ${nextHalfmove} ${nextFullmove}`,
          san: kingside ? 'O-O' : 'O-O-O',
        };
      },
      [variant],
    );

    /* ----- imperative handle ----- */

    useImperativeHandle(ref, () => ({
      getMoves: () => gameHistoryRef.current.slice(0, currentPlyRef.current),
      getCurrentFen: () => chessRef.current!.fen(),
      applyExternalMove: (uci: string, fen?: string, san?: string) => {
        if (fen) return applyMoveWithFen(uci, fen, san || uci, true);
        if (uci.length < 4) return false;
        const from = uci.slice(0, 2);
        const to = uci.slice(2, 4);
        const promo = (uci[4] as PromoPiece | undefined) || 'q';
        return makeMove(from, to, promo, { external: true });
      },
      reconcileLastMove: (uci: string, fen: string, san?: string) => {
        if (gameHistoryRef.current.length === 0) return false;
        try {
          const { normalizedFen, rawRights } = normalizeFenForChessJs(fen);
          const next = new Chess(normalizedFen);
          const prev = gameHistoryRef.current[gameHistoryRef.current.length - 1];
          const updated: GameMove = {
            san: san || prev.san || uci,
            uci: uci || prev.uci,
            fen: next.fen(),
            color: prev.color,
            rawCastling: rawRights,
          };
          chessRef.current = next;
          rawRightsRef.current = rawRights;
          const nextHistory = [...gameHistoryRef.current.slice(0, -1), updated];
          gameHistoryRef.current = nextHistory;
          currentPlyRef.current = nextHistory.length;
          setGameHistory(nextHistory);
          setCurrentPly(nextHistory.length);
          syncPosition(next.fen(), false);
          return true;
        } catch {
          return false;
        }
      },
      rollbackLastMove: () => {
        const history = gameHistoryRef.current.slice(0, -1);
        const previousEntry = history.length ? history[history.length - 1] : null;
        const previousFen = previousEntry ? previousEntry.fen : (startFen || new Chess().fen());
        try {
          const { normalizedFen, rawRights } = normalizeFenForChessJs(previousFen);
          chessRef.current = new Chess(normalizedFen);
          rawRightsRef.current = previousEntry?.rawCastling ?? rawRights;
          gameHistoryRef.current = history;
          currentPlyRef.current = history.length;
          setGameHistory(history);
          setCurrentPly(history.length);
          setSelectedSquare(null);
          setValidTargets(new Set());
          setPendingPromotion(null);
          syncPosition(chessRef.current.fen(), false);
        } catch {
          // Keep the current position if the saved history is somehow invalid.
        }
      },
    }));

    // Expose game state for legacy modules (report.js generateReport) in analysis mode only.
    useEffect(() => {
      if (!shouldSyncGlobal) return;
      (window as unknown as Record<string, unknown>).__scidbGameMoves =
        gameHistory.slice(0, currentPly);
    }, [gameHistory, currentPly, shouldSyncGlobal]);

    /* ----- move making ----- */

    const makeMove = useCallback(
      (from: string, to: string, promotion: PromoPiece = 'q', opts?: { external?: boolean }): boolean => {
        const chess = chessRef.current!;

        // In play mode there is no takeback, so the cursor is always at the
        // tail of history; never truncate. In analysis mode, truncate when
        // navigating from a non-final ply (legacy behaviour, unchanged).
        if (!isPlay && currentPlyRef.current < gameHistoryRef.current.length) {
          gameHistoryRef.current = gameHistoryRef.current.slice(
            0,
            currentPlyRef.current,
          );
        }

        try {
          if (variant === 'chess960') {
            const castle = chess960Castle(from, to);
            if (castle) return applyMoveWithFen(castle.uci, castle.fen, castle.san, opts?.external ?? false);
          }

          const chessBefore = variant === 'chess960' ? new Chess(chess.fen()) : null;
          const move = chess.move({ from, to, promotion });
          if (!move) return false;

          let nextRawRights = chess.fen().split(' ')[2] || '-';
          if (variant === 'chess960' && chessBefore) {
            nextRawRights = rawRightsRef.current;
            if (move.piece === 'k') {
              nextRawRights = stripColorRights(nextRawRights, move.color);
            } else if (move.piece === 'r') {
              nextRawRights = stripRookRight(nextRawRights, move.color, move.from, chessBefore);
            }
            if (move.captured === 'r') {
              const oppColor = move.color === 'w' ? 'b' : 'w';
              nextRawRights = stripRookRight(nextRawRights, oppColor, move.to, chessBefore);
            }
          }
          rawRightsRef.current = nextRawRights;

          const entry: GameMove = {
            san: move.san,
            uci: move.from + move.to + (move.promotion || ''),
            fen: chess.fen(),
            color: move.color,
            rawCastling: nextRawRights,
          };

          const nextHistory = [...gameHistoryRef.current, entry];
          gameHistoryRef.current = nextHistory;
          currentPlyRef.current = nextHistory.length;
          setGameHistory(nextHistory);
          setCurrentPly(nextHistory.length);
          syncPosition(chess.fen(), !opts?.external);
          return true;
        } catch {
          return false;
        }
      },
      [syncPosition, isPlay, applyMoveWithFen, chess960Castle, variant],
    );

    /* ----- click interaction ----- */

    const handleSquareClick = useCallback(
      (square: string) => {
        if (readOnly) return;
        const chess = chessRef.current!;

        // Attempt a move if a piece is selected and the target is valid.
        if (selectedSquare && validTargets.has(square)) {
          // In play mode, surface a promotion picker instead of auto-queening.
          if (isPlay) {
            const moves = chess.moves({ square: selectedSquare as Square, verbose: true });
            const targetMoves = moves.filter((m) => m.to === square);
            const isPromotion = targetMoves.some((m) => m.promotion);
            if (isPromotion) {
              setPendingPromotion({ from: selectedSquare, to: square });
              setSelectedSquare(null);
              setValidTargets(new Set());
              return;
            }
          }
          makeMove(selectedSquare, square);
          setSelectedSquare(null);
          setValidTargets(new Set());
          return;
        }

        // Click the same square — deselect.
        if (square === selectedSquare) {
          setSelectedSquare(null);
          setValidTargets(new Set());
          return;
        }

        // Select a piece if it belongs to the side to move. In play mode with
        // myColor set, additionally require the piece to be the user's own colour
        // so the opponent's pieces can't be moved on the opponent's turn.
        const piece = chess.get(square as Square);
        if (
          piece &&
          piece.color === chess.turn() &&
          (!isPlay || !myColor || piece.color === myColor)
        ) {
          setSelectedSquare(square);
          const moves = chess.moves({ square: square as Square, verbose: true });
          const targets = new Set(moves.map((m) => m.to));
          if (variant === 'chess960') {
            for (const row of chess.board()) {
              for (const candidate of row) {
                if (candidate?.type === 'r' && candidate.color === piece.color
                  && chess960Castle(square, candidate.square)) {
                  targets.add(candidate.square);
                }
              }
            }
          }
          setValidTargets(targets);
        } else {
          setSelectedSquare(null);
          setValidTargets(new Set());
        }
      },
      [readOnly, selectedSquare, validTargets, makeMove, isPlay, myColor, variant, chess960Castle],
    );

    /* ----- navigation ----- */

    const goToPly = useCallback(
      (ply: number) => {
        const clamped = Math.max(0, Math.min(ply, gameHistoryRef.current.length));
        const target = clamped === 0 ? null : gameHistoryRef.current[clamped - 1];
        const { chess, rawRights } = createChessSafe(target ? target.fen : startFen);
        chessRef.current = chess;
        rawRightsRef.current = target?.rawCastling ?? rawRights;
        setCurrentPly(clamped);
        setSelectedSquare(null);
        setValidTargets(new Set());
        syncPosition(chess.fen());
      },
      [syncPosition, startFen],
    );

    const goStart = useCallback(() => goToPly(0), [goToPly]);
    const goPrev = useCallback(() => goToPly(currentPlyRef.current - 1), [goToPly]);
    const goNext = useCallback(() => goToPly(currentPlyRef.current + 1), [goToPly]);
    const goEnd = useCallback(() => goToPly(gameHistoryRef.current.length), [goToPly]);
    const toggleFlip = useCallback(() => setFlipped((f) => !f), []);

    /* ----- FEN loading ----- */

    const handleLoadFen = useCallback(() => {
      const trimmed = fenInput.trim();
      if (!trimmed) return;
      const { normalizedFen, rawRights } = normalizeFenForChessJs(trimmed);
      if (!isValidFen(normalizedFen)) {
        window.ScidbWorkspace?.toast('Invalid FEN: malformed or illegal position', 'warning');
        return;
      }
      try {
        const newChess = new Chess(normalizedFen);
        chessRef.current = newChess;
        rawRightsRef.current = rawRights;
        setGameHistory([]);
        setCurrentPly(0);
        setSelectedSquare(null);
        setValidTargets(new Set());
        syncPosition(newChess.fen());
      } catch (e) {
        window.ScidbWorkspace?.toast(
          'Invalid FEN: ' + (e instanceof Error ? e.message : String(e)),
          'warning',
        );
      }
    }, [fenInput, syncPosition]);

    const handleFenKeyDown = useCallback(
      (e: KeyboardEvent<HTMLInputElement>) => {
        if (e.key === 'Enter') handleLoadFen();
      },
      [handleLoadFen],
    );

    const handleFenInputChange = useCallback(
      (e: ChangeEvent<HTMLInputElement>) => setFenInput(e.target.value),
      [],
    );

    /* ----- board rendering ----- */

    const board = chessRef.current!.board();
    const displayRanks = flipped ? [...RANKS].reverse() : RANKS;
    const displayFiles = flipped ? [...FILES].reverse() : FILES;

    const squares: JSX.Element[] = [];
    for (let r = 0; r < 8; r++) {
      for (let c = 0; c < 8; c++) {
        const rank = displayRanks[r];
        const file = displayFiles[c];
        const square = `${file}${rank}`;
        // chess.js board[0] = rank 8, board[0][0] = a8
        const boardRow = 8 - rank;
        const boardCol = FILES.indexOf(file);
        const piece = board[boardRow][boardCol];
        const isLight = (boardRow + boardCol) % 2 === 0;
        const isSelected = selectedSquare === square;
        const isValidTarget = validTargets.has(square);
        const hasPiece = piece !== null && piece !== undefined;

        squares.push(
          <div
            key={square}
            className={[
              'scidb-square',
              isLight ? 'light' : 'dark',
              isSelected ? 'selected' : '',
              isValidTarget ? 'valid-target' : '',
              isValidTarget && hasPiece ? 'valid-capture' : '',
            ]
              .filter(Boolean)
              .join(' ')}
            onClick={() => handleSquareClick(square)}
            data-square={square}
          >
            {c === 0 && (
              <span className="scidb-coord rank-coord">{rank}</span>
            )}
            {r === 7 && (
              <span className="scidb-coord file-coord">{file}</span>
            )}
            {hasPiece && (
              <span
                className={`scidb-piece ${piece!.color === 'w' ? 'white' : 'black'}`}
              >
                {PIECE_GLYPH[piece!.type]}
              </span>
            )}
          </div>,
        );
      }
    }

    /* ----- move list rendering ----- */

    const renderMoveList = () => {
      if (gameHistory.length === 0) {
        return (
          <span className="scidb-move-list-empty">
            Start position — make moves on the board
          </span>
        );
      }
      return gameHistory.map((m, i) => {
        const moveNum = Math.floor(i / 2) + 1;
        const isWhite = m.color === 'w';
        const isActive = i === currentPly - 1;
        return (
          <span
            key={i}
            className={`move-cell${isActive ? ' active' : ''}`}
            onClick={mode === 'analysis' ? () => goToPly(i + 1) : undefined}
            style={mode === 'play' ? { cursor: 'default' } : undefined}
          >
            {isWhite && <span className="move-num">{moveNum}.</span>}
            <span className="move-text">{m.san}</span>
          </span>
        );
      });
    };

    /* ----- render ----- */

    return (
      <div className="scidb-board-section">
        <div className="scidb-board-wrapper">
          <div className="scidb-board" data-readonly={readOnly ? 'true' : undefined}>{squares}</div>
        </div>

        <div className="scidb-controls">
          <button className="ctrl-btn" title="Start position" onClick={goStart} disabled={isPlay}>
            ⏮
          </button>
          <button className="ctrl-btn" title="Previous move" onClick={goPrev} disabled={isPlay}>
            ◀
          </button>
          <button className="ctrl-btn" title="Next move" onClick={goNext} disabled={isPlay}>
            ▶
          </button>
          <button className="ctrl-btn" title="Last move" onClick={goEnd} disabled={isPlay}>
            ⏭
          </button>
          <button className="ctrl-btn" title="Flip board" onClick={toggleFlip}>
            ⇅
          </button>
        </div>

        <div className="scidb-notation">
          <div className="scidb-move-list">
            {renderMoveList()}
          </div>
        </div>

        {mode === 'analysis' && (
          <div className="scidb-fen-bar">
            <input
              type="text"
              placeholder="Paste FEN or make moves on board…"
              value={fenInput}
              onChange={handleFenInputChange}
              onKeyDown={handleFenKeyDown}
            />
            <button className="small-btn" onClick={handleLoadFen}>
              Load FEN
            </button>
          </div>
        )}

        {pendingPromotion && !readOnly && (
          <PromotionPicker
            color={chessRef.current!.turn()}
            onSelect={(piece) => {
              const { from, to } = pendingPromotion;
              setPendingPromotion(null);
              makeMove(from, to, piece);
            }}
            onCancel={() => {
              setPendingPromotion(null);
              setSelectedSquare(null);
              setValidTargets(new Set());
            }}
          />
        )}
      </div>
    );
  },
);

ChessBoard.displayName = 'ChessBoard';

export default ChessBoard;
