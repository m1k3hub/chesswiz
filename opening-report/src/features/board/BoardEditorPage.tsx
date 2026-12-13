/*
 * BoardEditorPage — Lichess-style visual chess position composer (`/editor`).
 *
 * Features:
 * - Interactive 8x8 SVG board using active boardPrefs (piece set, board theme, coordinates)
 * - Spare piece palettes above (Black) and below (White), plus Pointer (drag-to-move,
 *   drop off-board to delete) and Trash (click-to-erase) modes, and right-click erase
 * - Quick actions: Starting Position, Clear Board, Flip Board
 * - Side to move, castling rights checkboxes, live editable FEN with instant legality
 *   validation (exact king counts, no edge pawns, non-adjacent kings, side-not-to-move
 *   not in check), and Copy FEN
 * - "Continue from here" actions: Analysis Board, Play vs Stockfish, Challenge a Friend
 */

import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type CSSProperties,
  type PointerEvent as ReactPointerEvent,
} from 'react';
import { Chess } from 'chess.js';
import { getBoardTheme, getPieceSvgUrl } from './boardThemes';
import { useBoardPrefs } from './boardPrefs';
import './board.css';

export interface BoardEditorPageProps {
  onAnalyzeFen: (fen: string) => void;
  onPlayAiFen: (fen: string) => void;
  onChallengeFen: (fen: string) => void;
}

type PieceColor = 'w' | 'b';
type PieceType = 'k' | 'q' | 'r' | 'b' | 'n' | 'p';

interface EditorPiece {
  color: PieceColor;
  type: PieceType;
}

interface CastlingRights {
  K: boolean;
  Q: boolean;
  k: boolean;
  q: boolean;
}

type EditorTool =
  | { kind: 'pointer' }
  | { kind: 'trash' }
  | { kind: 'piece'; color: PieceColor; type: PieceType };

interface DragState {
  origin: { kind: 'board'; square: string } | { kind: 'palette' };
  piece: EditorPiece;
  startX: number;
  startY: number;
  x: number;
  y: number;
  size: number;
  moved: boolean;
  hoverSquare: string | null;
  pointerId: number;
  captureEl: HTMLElement | null;
}

export interface EditorValidationResult {
  valid: boolean;
  reason: string | null;
}

const FILES = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'] as const;
const RANKS = [8, 7, 6, 5, 4, 3, 2, 1] as const;
const PALETTE_TYPES: readonly PieceType[] = ['k', 'q', 'r', 'b', 'n', 'p'];

const PIECE_NAME: Record<PieceType, string> = {
  k: 'King',
  q: 'Queen',
  r: 'Rook',
  b: 'Bishop',
  n: 'Knight',
  p: 'Pawn',
};

const PIECE_GLYPH: Record<PieceType, string> = {
  k: '♚',
  q: '♛',
  r: '♜',
  b: '♝',
  n: '♞',
  p: '♟',
};

export const EDITOR_START_FEN = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

function pieceToFenChar(piece: EditorPiece): string {
  return piece.color === 'w' ? piece.type.toUpperCase() : piece.type;
}

function fenCharToPiece(ch: string): EditorPiece | null {
  const lower = ch.toLowerCase();
  if (lower !== 'k' && lower !== 'q' && lower !== 'r' && lower !== 'b' && lower !== 'n' && lower !== 'p') {
    return null;
  }
  return {
    color: ch === ch.toUpperCase() ? 'w' : 'b',
    type: lower,
  };
}

function parsePlacementToMap(placement: string): Record<string, EditorPiece> | null {
  const ranks = placement.split('/');
  if (ranks.length !== 8) return null;
  const map: Record<string, EditorPiece> = {};
  for (let r = 0; r < 8; r++) {
    let fileIdx = 0;
    for (const ch of ranks[r]) {
      if (ch >= '1' && ch <= '8') {
        fileIdx += Number(ch);
      } else {
        const piece = fenCharToPiece(ch);
        if (!piece || fileIdx >= 8) return null;
        map[`${FILES[fileIdx]}${8 - r}`] = piece;
        fileIdx += 1;
      }
    }
    if (fileIdx !== 8) return null;
  }
  return map;
}

function buildPlacementFromMap(map: Record<string, EditorPiece>): string {
  const ranks: string[] = [];
  for (let r = 0; r < 8; r++) {
    const rankNum = 8 - r;
    let rowStr = '';
    let empty = 0;
    for (let f = 0; f < 8; f++) {
      const piece = map[`${FILES[f]}${rankNum}`];
      if (!piece) {
        empty += 1;
      } else {
        if (empty > 0) {
          rowStr += String(empty);
          empty = 0;
        }
        rowStr += pieceToFenChar(piece);
      }
    }
    if (empty > 0) rowStr += String(empty);
    ranks.push(rowStr);
  }
  return ranks.join('/');
}

function formatCastling(c: CastlingRights): string {
  const s = (c.K ? 'K' : '') + (c.Q ? 'Q' : '') + (c.k ? 'k' : '') + (c.q ? 'q' : '');
  return s || '-';
}

function parseCastling(raw: string): CastlingRights | null {
  if (raw === '-') return { K: false, Q: false, k: false, q: false };
  if (!/^[KQkq]+$/.test(raw)) return null;
  const seen = new Set<string>();
  for (const ch of raw) {
    if (seen.has(ch)) return null;
    seen.add(ch);
  }
  return {
    K: seen.has('K'),
    Q: seen.has('Q'),
    k: seen.has('k'),
    q: seen.has('q'),
  };
}

function buildFullFen(
  map: Record<string, EditorPiece>,
  turn: PieceColor,
  castling: CastlingRights,
  enPassant: string,
  halfmove: number,
  fullmove: number,
): string {
  return `${buildPlacementFromMap(map)} ${turn} ${formatCastling(castling)} ${enPassant || '-'} ${halfmove} ${fullmove}`;
}

function isSquareAttacked(
  grid: Array<Array<EditorPiece | null>>,
  targetR: number,
  targetF: number,
  attacker: PieceColor,
): boolean {
  const inBounds = (r: number, f: number) => r >= 0 && r < 8 && f >= 0 && f < 8;

  // Pawn attacks: white pawns move upward (r-1), black pawns move downward (r+1).
  const pawnSourceR = attacker === 'w' ? targetR + 1 : targetR - 1;
  if (inBounds(pawnSourceR, targetF - 1)) {
    const p = grid[pawnSourceR][targetF - 1];
    if (p && p.color === attacker && p.type === 'p') return true;
  }
  if (inBounds(pawnSourceR, targetF + 1)) {
    const p = grid[pawnSourceR][targetF + 1];
    if (p && p.color === attacker && p.type === 'p') return true;
  }

  // Knight attacks.
  const knightSteps = [
    [-2, -1], [-2, 1], [-1, -2], [-1, 2],
    [1, -2], [1, 2], [2, -1], [2, 1],
  ];
  for (const [dr, df] of knightSteps) {
    const nr = targetR + dr;
    const nf = targetF + df;
    if (!inBounds(nr, nf)) continue;
    const p = grid[nr][nf];
    if (p && p.color === attacker && p.type === 'n') return true;
  }

  // King adjacency attacks.
  for (let dr = -1; dr <= 1; dr++) {
    for (let df = -1; df <= 1; df++) {
      if (dr === 0 && df === 0) continue;
      const nr = targetR + dr;
      const nf = targetF + df;
      if (!inBounds(nr, nf)) continue;
      const p = grid[nr][nf];
      if (p && p.color === attacker && p.type === 'k') return true;
    }
  }

  // Diagonal rays (bishop / queen).
  const diagDirs = [[-1, -1], [-1, 1], [1, -1], [1, 1]];
  for (const [dr, df] of diagDirs) {
    let nr = targetR + dr;
    let nf = targetF + df;
    while (inBounds(nr, nf)) {
      const p = grid[nr][nf];
      if (p) {
        if (p.color === attacker && (p.type === 'b' || p.type === 'q')) return true;
        break;
      }
      nr += dr;
      nf += df;
    }
  }

  // Orthogonal rays (rook / queen).
  const orthoDirs = [[-1, 0], [1, 0], [0, -1], [0, 1]];
  for (const [dr, df] of orthoDirs) {
    let nr = targetR + dr;
    let nf = targetF + df;
    while (inBounds(nr, nf)) {
      const p = grid[nr][nf];
      if (p) {
        if (p.color === attacker && (p.type === 'r' || p.type === 'q')) return true;
        break;
      }
      nr += dr;
      nf += df;
    }
  }

  return false;
}

/**
 * Instant legality validator for the visual Board Editor:
 * - Syntactically valid 6-field FEN
 * - Exactly 1 White King and 1 Black King
 * - No pawns on 1st or 8th rank
 * - Kings not adjacent
 * - Side NOT to move must not be in check
 */
// eslint-disable-next-line react-refresh/only-export-components
export function validateEditorFen(fen: string): EditorValidationResult {
  const trimmed = (fen || '').trim();
  if (!trimmed) return { valid: false, reason: 'FEN is empty' };

  const parts = trimmed.split(/\s+/);
  if (parts.length !== 6) {
    return { valid: false, reason: 'FEN must have 6 space-separated fields' };
  }

  const [placement, turn, castlingRaw, enPassant, halfmove, fullmove] = parts;
  if (turn !== 'w' && turn !== 'b') {
    return { valid: false, reason: 'Side to move must be "w" or "b"' };
  }
  if (!parseCastling(castlingRaw)) {
    return { valid: false, reason: 'Invalid castling rights field' };
  }
  if (enPassant !== '-' && !/^[a-h][36]$/.test(enPassant)) {
    return { valid: false, reason: 'Invalid en passant square' };
  }
  if (!/^\d+$/.test(halfmove)) {
    return { valid: false, reason: 'Halfmove clock must be a non-negative integer' };
  }
  if (!/^[1-9]\d*$/.test(fullmove)) {
    return { valid: false, reason: 'Fullmove number must be a positive integer' };
  }

  const map = parsePlacementToMap(placement);
  if (!map) {
    return { valid: false, reason: 'Invalid board piece placement' };
  }

  const grid: Array<Array<EditorPiece | null>> = Array.from({ length: 8 }, () =>
    Array.from({ length: 8 }, () => null),
  );
  const wKings: Array<{ r: number; f: number }> = [];
  const bKings: Array<{ r: number; f: number }> = [];

  for (let r = 0; r < 8; r++) {
    const rankNum = 8 - r;
    for (let f = 0; f < 8; f++) {
      const piece = map[`${FILES[f]}${rankNum}`] ?? null;
      grid[r][f] = piece;
      if (!piece) continue;
      if (piece.type === 'p' && (r === 0 || r === 7)) {
        return { valid: false, reason: 'Pawns cannot be placed on the 1st or 8th rank' };
      }
      if (piece.type === 'k') {
        if (piece.color === 'w') wKings.push({ r, f });
        else bKings.push({ r, f });
      }
    }
  }

  if (wKings.length !== 1) {
    return {
      valid: false,
      reason:
        wKings.length === 0
          ? 'Position must contain a White king'
          : 'Position cannot have more than one White king',
    };
  }
  if (bKings.length !== 1) {
    return {
      valid: false,
      reason:
        bKings.length === 0
          ? 'Position must contain a Black king'
          : 'Position cannot have more than one Black king',
    };
  }

  const wk = wKings[0];
  const bk = bKings[0];
  if (Math.abs(wk.r - bk.r) <= 1 && Math.abs(wk.f - bk.f) <= 1) {
    return { valid: false, reason: 'Kings cannot be adjacent' };
  }

  const sideNotToMoveKing = turn === 'w' ? bk : wk;
  if (isSquareAttacked(grid, sideNotToMoveKing.r, sideNotToMoveKing.f, turn)) {
    return {
      valid: false,
      reason: `${turn === 'w' ? 'Black' : 'White'} king cannot be in check when it is ${turn === 'w' ? 'White' : 'Black'} to move`,
    };
  }

  // Final semantic check with chess.js so downstream engine & play rules accept it cleanly.
  try {
    new Chess(trimmed);
  } catch (err) {
    return {
      valid: false,
      reason: err instanceof Error ? err.message : 'Illegal FEN position',
    };
  }

  return { valid: true, reason: null };
}

function createInitialMap(): Record<string, EditorPiece> {
  return parsePlacementToMap(EDITOR_START_FEN.split(' ')[0]) ?? {};
}

export function BoardEditorPage({
  onAnalyzeFen,
  onPlayAiFen,
  onChallengeFen,
}: BoardEditorPageProps) {
  const { prefs } = useBoardPrefs();

  const [boardMap, setBoardMap] = useState<Record<string, EditorPiece>>(() => createInitialMap());
  const [turn, setTurn] = useState<PieceColor>('w');
  const [castling, setCastling] = useState<CastlingRights>({ K: true, Q: true, k: true, q: true });
  const [enPassant, setEnPassant] = useState('-');
  const [halfmove, setHalfmove] = useState(0);
  const [fullmove, setFullmove] = useState(1);
  const [fenText, setFenText] = useState(EDITOR_START_FEN);
  const [flipped, setFlipped] = useState(false);
  const [activeTool, setActiveTool] = useState<EditorTool>({ kind: 'pointer' });
  const [selectedSquare, setSelectedSquare] = useState<string | null>(null);
  const [dragState, setDragState] = useState<DragState | null>(null);
  const [failedPieces, setFailedPieces] = useState<Record<string, boolean>>({});
  const [copied, setCopied] = useState(false);

  const boardElRef = useRef<HTMLDivElement>(null);
  const dragRef = useRef<DragState | null>(null);
  const flippedRef = useRef(flipped);
  flippedRef.current = flipped;
  const suppressClickUntilRef = useRef(0);
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  useEffect(() => {
    setFailedPieces({});
  }, [prefs.pieceSet]);

  useEffect(() => {
    return () => {
      if (copyTimerRef.current !== null) {
        clearTimeout(copyTimerRef.current);
        copyTimerRef.current = null;
      }
    };
  }, []);

  const syncPositionState = useCallback(
    (
      nextMap: Record<string, EditorPiece>,
      nextTurn: PieceColor,
      nextCastling: CastlingRights,
      nextEp = '-',
      nextHalf = 0,
      nextFull = 1,
    ) => {
      setBoardMap(nextMap);
      setTurn(nextTurn);
      setCastling(nextCastling);
      setEnPassant(nextEp);
      setHalfmove(nextHalf);
      setFullmove(nextFull);
      setFenText(buildFullFen(nextMap, nextTurn, nextCastling, nextEp, nextHalf, nextFull));
    },
    [],
  );

  const updateBoardMap = useCallback(
    (updater: (prev: Record<string, EditorPiece>) => Record<string, EditorPiece>) => {
      setBoardMap((prev) => {
        const next = updater(prev);
        setEnPassant('-');
        setFenText(buildFullFen(next, turn, castling, '-', halfmove, fullmove));
        return next;
      });
    },
    [turn, castling, halfmove, fullmove],
  );

  const handleSetTurn = useCallback(
    (nextTurn: PieceColor) => {
      setTurn(nextTurn);
      setFenText(buildFullFen(boardMap, nextTurn, castling, enPassant, halfmove, fullmove));
    },
    [boardMap, castling, enPassant, halfmove, fullmove],
  );

  const handleToggleCastling = useCallback(
    (key: keyof CastlingRights, checked: boolean) => {
      setCastling((prev) => {
        const next = { ...prev, [key]: checked };
        setFenText(buildFullFen(boardMap, turn, next, enPassant, halfmove, fullmove));
        return next;
      });
    },
    [boardMap, turn, enPassant, halfmove, fullmove],
  );

  const handleStartingPosition = useCallback(() => {
    setSelectedSquare(null);
    syncPositionState(createInitialMap(), 'w', { K: true, Q: true, k: true, q: true }, '-', 0, 1);
  }, [syncPositionState]);

  const handleClearBoard = useCallback(() => {
    setSelectedSquare(null);
    syncPositionState({}, 'w', { K: false, Q: false, k: false, q: false }, '-', 0, 1);
  }, [syncPositionState]);

  const handleFlipBoard = useCallback(() => {
    setFlipped((f) => !f);
  }, []);

  const handleFenInputChange = useCallback((raw: string) => {
    setFenText(raw);
    const trimmed = raw.trim();
    if (!trimmed) return;
    const parts = trimmed.split(/\s+/);
    const parsedMap = parsePlacementToMap(parts[0]);
    if (parsedMap) {
      setBoardMap(parsedMap);
      setSelectedSquare(null);
    }
    if (parts[1] === 'w' || parts[1] === 'b') {
      setTurn(parts[1]);
    }
    if (parts[2]) {
      const parsedCastling = parseCastling(parts[2]);
      if (parsedCastling) setCastling(parsedCastling);
    }
    if (parts[3] && (parts[3] === '-' || /^[a-h][36]$/.test(parts[3]))) {
      setEnPassant(parts[3]);
    }
    if (parts[4] && /^\d+$/.test(parts[4])) {
      setHalfmove(Number(parts[4]));
    }
    if (parts[5] && /^[1-9]\d*$/.test(parts[5])) {
      setFullmove(Number(parts[5]));
    }
  }, []);

  const handleCopyFen = useCallback(() => {
    const text = fenText.trim();
    if (!text) return;
    const markCopied = () => {
      setCopied(true);
      if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current);
      copyTimerRef.current = setTimeout(() => {
        copyTimerRef.current = null;
        setCopied(false);
      }, 1800);
    };
    if (typeof navigator !== 'undefined' && navigator.clipboard?.writeText) {
      navigator.clipboard
        .writeText(text)
        .then(markCopied)
        .catch(() => {
          markCopied();
        });
    } else {
      markCopied();
    }
  }, [fenText]);

  /* ----- coordinate hit-testing for pointer drag-and-drop ----- */

  const resolveSquareFromPoint = useCallback(
    (clientX: number, clientY: number, eventTarget: EventTarget | null): string | null => {
      const boardEl = boardElRef.current;
      if (boardEl) {
        const rect = boardEl.getBoundingClientRect();
        if (rect.width > 0 && rect.height > 0) {
          if (
            clientX < rect.left ||
            clientX > rect.right ||
            clientY < rect.top ||
            clientY > rect.bottom
          ) {
            return null;
          }
          const col = Math.floor(((clientX - rect.left) / rect.width) * 8);
          const row = Math.floor(((clientY - rect.top) / rect.height) * 8);
          if (col < 0 || col > 7 || row < 0 || row > 7) return null;
          const isFlipped = flippedRef.current;
          const file = isFlipped ? FILES[7 - col] : FILES[col];
          const rank = isFlipped ? RANKS[7 - row] : RANKS[row];
          return `${file}${rank}`;
        }
      }
      if (eventTarget instanceof HTMLElement) {
        const sqEl = eventTarget.closest('[data-square]') as HTMLElement | null;
        if (sqEl?.dataset.square) return sqEl.dataset.square;
      }
      return null;
    },
    [],
  );

  useEffect(() => {
    const onPointerMove = (e: PointerEvent) => {
      const drag = dragRef.current;
      if (!drag) return;
      const dist = Math.hypot(e.clientX - drag.startX, e.clientY - drag.startY);
      if (!drag.moved && dist >= 3) {
        drag.moved = true;
      }
      if (drag.moved) {
        const rect = boardElRef.current?.getBoundingClientRect();
        const sqSize = rect && rect.width > 0 ? rect.width / 8 : 56;
        const hoverSquare = resolveSquareFromPoint(e.clientX, e.clientY, e.target);
        drag.x = e.clientX;
        drag.y = e.clientY;
        drag.size = sqSize;
        drag.hoverSquare = hoverSquare;
        setDragState({ ...drag });
      }
    };

    const onPointerUp = (e: PointerEvent) => {
      const drag = dragRef.current;
      if (!drag) return;
      dragRef.current = null;
      try {
        drag.captureEl?.releasePointerCapture?.(drag.pointerId);
      } catch {
        // Ignore if pointer capture wasn't active.
      }
      setDragState(null);

      if (!drag.moved) return;

      suppressClickUntilRef.current = Date.now() + 80;
      const targetSq = resolveSquareFromPoint(e.clientX, e.clientY, e.target);

      if (drag.origin.kind === 'board') {
        const fromSq = drag.origin.square;
        setSelectedSquare(null);
        if (!targetSq) {
          // Dropped off-board -> delete piece!
          updateBoardMap((prev) => {
            if (!prev[fromSq]) return prev;
            const next = { ...prev };
            delete next[fromSq];
            return next;
          });
        } else if (targetSq !== fromSq) {
          updateBoardMap((prev) => {
            const next = { ...prev };
            delete next[fromSq];
            next[targetSq] = drag.piece;
            return next;
          });
        }
      } else if (targetSq) {
        // Dragged from spare piece palette onto a board square.
        updateBoardMap((prev) => ({ ...prev, [targetSq]: drag.piece }));
      }
    };

    const onPointerCancel = () => {
      dragRef.current = null;
      setDragState(null);
    };

    window.addEventListener('pointermove', onPointerMove);
    window.addEventListener('pointerup', onPointerUp);
    window.addEventListener('pointercancel', onPointerCancel);
    return () => {
      window.removeEventListener('pointermove', onPointerMove);
      window.removeEventListener('pointerup', onPointerUp);
      window.removeEventListener('pointercancel', onPointerCancel);
    };
  }, [resolveSquareFromPoint, updateBoardMap]);

  const handleSquareClick = useCallback(
    (square: string) => {
      if (Date.now() < suppressClickUntilRef.current) return;

      if (activeTool.kind === 'trash') {
        setSelectedSquare(null);
        updateBoardMap((prev) => {
          if (!prev[square]) return prev;
          const next = { ...prev };
          delete next[square];
          return next;
        });
        return;
      }

      if (activeTool.kind === 'piece') {
        setSelectedSquare(null);
        const placed: EditorPiece = { color: activeTool.color, type: activeTool.type };
        updateBoardMap((prev) => ({ ...prev, [square]: placed }));
        return;
      }

      // Pointer mode: click-to-move existing pieces (accessible fallback to drag-and-drop).
      if (selectedSquare) {
        if (selectedSquare === square) {
          setSelectedSquare(null);
          return;
        }
        const fromSq = selectedSquare;
        setSelectedSquare(null);
        updateBoardMap((prev) => {
          const moving = prev[fromSq];
          if (!moving) return prev;
          const next = { ...prev };
          delete next[fromSq];
          next[square] = moving;
          return next;
        });
        return;
      }

      if (boardMap[square]) {
        setSelectedSquare(square);
      }
    },
    [activeTool, selectedSquare, boardMap, updateBoardMap],
  );

  const handleSquarePointerDown = useCallback(
    (square: string, e: ReactPointerEvent<HTMLDivElement>) => {
      if (e.button === 2) {
        e.preventDefault();
        setSelectedSquare(null);
        updateBoardMap((prev) => {
          if (!prev[square]) return prev;
          const next = { ...prev };
          delete next[square];
          return next;
        });
        return;
      }

      if (e.button !== 0 || activeTool.kind !== 'pointer') return;
      const piece = boardMap[square];
      if (!piece) return;

      const el = e.currentTarget;
      try {
        el.setPointerCapture?.(e.pointerId);
      } catch {
        // Unsupported in jsdom.
      }

      const rect = boardElRef.current?.getBoundingClientRect();
      const sqSize = rect && rect.width > 0 ? rect.width / 8 : 56;
      dragRef.current = {
        origin: { kind: 'board', square },
        piece,
        startX: e.clientX,
        startY: e.clientY,
        x: e.clientX,
        y: e.clientY,
        size: sqSize,
        moved: false,
        hoverSquare: square,
        pointerId: e.pointerId,
        captureEl: el,
      };
    },
    [activeTool.kind, boardMap, updateBoardMap],
  );

  const handlePalettePointerDown = useCallback(
    (color: PieceColor, type: PieceType, e: ReactPointerEvent<HTMLButtonElement>) => {
      if (e.button !== 0) return;
      setActiveTool({ kind: 'piece', color, type });
      setSelectedSquare(null);
      const rect = boardElRef.current?.getBoundingClientRect();
      const sqSize = rect && rect.width > 0 ? rect.width / 8 : 56;
      dragRef.current = {
        origin: { kind: 'palette' },
        piece: { color, type },
        startX: e.clientX,
        startY: e.clientY,
        x: e.clientX,
        y: e.clientY,
        size: sqSize,
        moved: false,
        hoverSquare: null,
        pointerId: e.pointerId,
        captureEl: null,
      };
    },
    [],
  );

  const validation = useMemo(() => validateEditorFen(fenText), [fenText]);

  const theme = getBoardTheme(prefs.boardTheme);
  const themeVars = useMemo<CSSProperties>(
    () =>
      ({
        '--cb-light': theme.light,
        '--cb-dark': theme.dark,
        '--cb-coord-light': theme.coordLight,
        '--cb-coord-dark': theme.coordDark,
        '--cb-selected': theme.selected,
        '--cb-frame-border': theme.frameBorder,
      }) as CSSProperties,
    [theme],
  );

  const displayRanks = flipped ? [...RANKS].reverse() : RANKS;
  const displayFiles = flipped ? [...FILES].reverse() : FILES;

  const renderPieceVisual = (color: PieceColor, type: PieceType) => {
    const code = `${color}${type.toUpperCase()}`;
    const imgKey = `${prefs.pieceSet}:${code}`;
    if (failedPieces[imgKey]) {
      return <span className="scidb-piece-fallback">{PIECE_GLYPH[type]}</span>;
    }
    return (
      <img
        className="scidb-piece-img"
        src={getPieceSvgUrl(prefs.pieceSet, color, type)}
        alt={`${color === 'w' ? 'White' : 'Black'} ${PIECE_NAME[type]}`}
        draggable={false}
        onError={() => setFailedPieces((prev) => ({ ...prev, [imgKey]: true }))}
      />
    );
  };

  const renderPalette = (color: PieceColor) => {
    const sideLabel = color === 'w' ? 'White' : 'Black';
    return (
      <div
        className="scidb-editor-palette"
        data-palette-color={color}
        role="group"
        aria-label={`${sideLabel} spare pieces`}
      >
        {PALETTE_TYPES.map((type) => {
          const code = `${color}${type.toUpperCase()}`;
          const isSelected =
            activeTool.kind === 'piece' && activeTool.color === color && activeTool.type === type;
          return (
            <button
              key={code}
              type="button"
              className={`scidb-editor-spare-btn${isSelected ? ' active' : ''}`}
              data-editor-piece={code}
              aria-pressed={isSelected}
              aria-label={`${sideLabel} ${PIECE_NAME[type]}`}
              title={`Place ${sideLabel} ${PIECE_NAME[type]}`}
              onClick={() => {
                setActiveTool({ kind: 'piece', color, type });
                setSelectedSquare(null);
              }}
              onPointerDown={(e) => handlePalettePointerDown(color, type, e)}
            >
              {renderPieceVisual(color, type)}
            </button>
          );
        })}
      </div>
    );
  };

  const disabledTooltip = !validation.valid
    ? (validation.reason ?? 'Position is not legal')
    : undefined;

  return (
    <section
      className="scidb-editor-page"
      data-testid="board-editor-page"
      style={themeVars}
    >
      <div className="scidb-editor-header">
        <div>
          <span className="eyebrow">POSITION COMPOSER</span>
          <h1>Board Editor</h1>
        </div>
        <p className="scidb-editor-subtitle">
          Compose custom positions, validate FEN legality, and launch directly into analysis or play.
        </p>
      </div>

      <div className="scidb-editor-layout">
        <div className="scidb-editor-board-col">
          <div className="scidb-editor-tools-row" role="toolbar" aria-label="Editor tools">
            <button
              type="button"
              className={`scidb-editor-tool-btn${activeTool.kind === 'pointer' ? ' active' : ''}`}
              data-editor-tool="pointer"
              aria-pressed={activeTool.kind === 'pointer'}
              onClick={() => {
                setActiveTool({ kind: 'pointer' });
                setSelectedSquare(null);
              }}
              title="Drag pieces on the board; drop off-board to delete"
            >
              <span aria-hidden="true">↖</span> Pointer
            </button>
            <button
              type="button"
              className={`scidb-editor-tool-btn${activeTool.kind === 'trash' ? ' active' : ''}`}
              data-editor-tool="trash"
              aria-pressed={activeTool.kind === 'trash'}
              onClick={() => {
                setActiveTool({ kind: 'trash' });
                setSelectedSquare(null);
              }}
              title="Click any square to erase its piece"
            >
              <span aria-hidden="true">🗑</span> Trash
            </button>
          </div>

          {renderPalette('b')}

          <div
            className="scidb-editor-board-wrap"
            onContextMenu={(e) => e.preventDefault()}
          >
            <div className="scidb-board-stage scidb-editor-stage">
              <div
                ref={boardElRef}
                className={`scidb-board scidb-editor-board tool-${activeTool.kind}`}
                data-board-theme={prefs.boardTheme}
                data-piece-set={prefs.pieceSet}
                data-flipped={flipped ? 'true' : 'false'}
              >
                {displayRanks.map((rank, r) =>
                  displayFiles.map((file, c) => {
                    const square = `${file}${rank}`;
                    const boardRow = 8 - rank;
                    const boardCol = FILES.indexOf(file);
                    const isLight = (boardRow + boardCol) % 2 === 0;
                    const piece = boardMap[square] ?? null;
                    const pieceCode = piece ? `${piece.color}${piece.type.toUpperCase()}` : '';
                    const isSelected = selectedSquare === square;
                    const isDragOver = dragState?.hoverSquare === square;
                    const isDraggingOrigin =
                      dragState?.origin.kind === 'board' && dragState.origin.square === square;

                    return (
                      <div
                        key={square}
                        className={[
                          'scidb-square',
                          isLight ? 'light' : 'dark',
                          piece ? 'has-piece' : '',
                          isSelected ? 'selected' : '',
                          isDragOver ? 'drag-over' : '',
                        ]
                          .filter(Boolean)
                          .join(' ')}
                        data-square={square}
                        onClick={() => handleSquareClick(square)}
                        onPointerDown={(e) => handleSquarePointerDown(square, e)}
                      >
                        {prefs.showCoordinates && c === 0 && (
                          <span className="scidb-coord rank-coord">{rank}</span>
                        )}
                        {prefs.showCoordinates && r === 7 && (
                          <span className="scidb-coord file-coord">{file}</span>
                        )}
                        {piece && (
                          <span
                            className={`scidb-piece ${piece.color === 'w' ? 'white' : 'black'}${isDraggingOrigin ? ' dragging-origin' : ''}`}
                            data-piece={pieceCode}
                          >
                            {renderPieceVisual(piece.color, piece.type)}
                          </span>
                        )}
                      </div>
                    );
                  }),
                )}
              </div>
            </div>
          </div>

          {renderPalette('w')}
        </div>

        <aside className="scidb-editor-sidebar" aria-label="Position controls">
          <div className="scidb-editor-card">
            <h2 className="scidb-editor-card-title">Board actions</h2>
            <div className="scidb-editor-quick-actions">
              <button
                type="button"
                className="scidb-editor-btn"
                onClick={handleStartingPosition}
              >
                Starting Position
              </button>
              <button
                type="button"
                className="scidb-editor-btn"
                onClick={handleClearBoard}
              >
                Clear Board
              </button>
              <button
                type="button"
                className="scidb-editor-btn"
                onClick={handleFlipBoard}
              >
                Flip Board
              </button>
            </div>
          </div>

          <div className="scidb-editor-card">
            <h2 className="scidb-editor-card-title">Side to move</h2>
            <div className="scidb-editor-turn-toggle" role="radiogroup" aria-label="Side to move">
              <label className={`scidb-editor-radio${turn === 'w' ? ' active' : ''}`}>
                <input
                  type="radio"
                  name="editor-turn"
                  value="w"
                  checked={turn === 'w'}
                  onChange={() => handleSetTurn('w')}
                />
                <span>White</span>
              </label>
              <label className={`scidb-editor-radio${turn === 'b' ? ' active' : ''}`}>
                <input
                  type="radio"
                  name="editor-turn"
                  value="b"
                  checked={turn === 'b'}
                  onChange={() => handleSetTurn('b')}
                />
                <span>Black</span>
              </label>
            </div>
          </div>

          <div className="scidb-editor-card">
            <h2 className="scidb-editor-card-title">Castling rights</h2>
            <div className="scidb-editor-castling-grid">
              <label className="scidb-editor-check">
                <input
                  type="checkbox"
                  checked={castling.K}
                  data-castling="K"
                  onChange={(e) => handleToggleCastling('K', e.target.checked)}
                />
                <span>White O-O</span>
              </label>
              <label className="scidb-editor-check">
                <input
                  type="checkbox"
                  checked={castling.Q}
                  data-castling="Q"
                  onChange={(e) => handleToggleCastling('Q', e.target.checked)}
                />
                <span>White O-O-O</span>
              </label>
              <label className="scidb-editor-check">
                <input
                  type="checkbox"
                  checked={castling.k}
                  data-castling="k"
                  onChange={(e) => handleToggleCastling('k', e.target.checked)}
                />
                <span>Black O-O</span>
              </label>
              <label className="scidb-editor-check">
                <input
                  type="checkbox"
                  checked={castling.q}
                  data-castling="q"
                  onChange={(e) => handleToggleCastling('q', e.target.checked)}
                />
                <span>Black O-O-O</span>
              </label>
            </div>
          </div>

          <div className="scidb-editor-card">
            <div className="scidb-editor-fen-head">
              <label htmlFor="scidb-editor-fen-input" className="scidb-editor-card-title">
                FEN
              </label>
              <button
                type="button"
                className="scidb-editor-copy-btn"
                onClick={handleCopyFen}
              >
                {copied ? 'Copied!' : 'Copy FEN'}
              </button>
            </div>
            <input
              id="scidb-editor-fen-input"
              type="text"
              className={`scidb-editor-fen-input${validation.valid ? '' : ' invalid'}`}
              value={fenText}
              aria-label="FEN"
              aria-invalid={!validation.valid}
              spellCheck={false}
              autoComplete="off"
              onChange={(e) => handleFenInputChange(e.target.value)}
            />
            <div
              className={`scidb-editor-status ${validation.valid ? 'valid' : 'invalid'}`}
              role="status"
              data-fen-valid={validation.valid ? 'true' : 'false'}
              data-testid="editor-fen-status"
            >
              {validation.valid ? 'Valid position' : `Illegal position: ${validation.reason}`}
            </div>
          </div>

          <div className="scidb-editor-card scidb-editor-continue-card">
            <h2 className="scidb-editor-card-title">Continue from here</h2>
            <div className="scidb-editor-continue-actions">
              <button
                type="button"
                className="scidb-editor-cta primary"
                disabled={!validation.valid}
                title={disabledTooltip}
                onClick={() => validation.valid && onAnalyzeFen(fenText.trim())}
              >
                Analysis Board
              </button>
              <button
                type="button"
                className="scidb-editor-cta"
                disabled={!validation.valid}
                title={disabledTooltip}
                onClick={() => validation.valid && onPlayAiFen(fenText.trim())}
              >
                Play vs Stockfish
              </button>
              <button
                type="button"
                className="scidb-editor-cta"
                disabled={!validation.valid}
                title={disabledTooltip}
                onClick={() => validation.valid && onChallengeFen(fenText.trim())}
              >
                Challenge a Friend
              </button>
            </div>
          </div>
        </aside>
      </div>

      {dragState && (
        <div
          className="scidb-drag-ghost"
          data-drag-ghost={`${dragState.piece.color}${dragState.piece.type.toUpperCase()}`}
          style={{
            left: `${dragState.x}px`,
            top: `${dragState.y}px`,
            width: `${dragState.size}px`,
            height: `${dragState.size}px`,
          }}
        >
          <img
            src={getPieceSvgUrl(prefs.pieceSet, dragState.piece.color, dragState.piece.type)}
            alt=""
            draggable={false}
          />
        </div>
      )}
    </section>
  );
}

export default BoardEditorPage;
