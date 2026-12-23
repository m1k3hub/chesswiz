/*
 * ChessBoard — Lichess-grade React chessboard with static SVG piece sets,
 * board themes, pointer drag-and-drop & click-to-move, premoves, right-click
 * arrows & square highlights, Web Audio API sounds, live/finished history
 * navigation, post-game review overlay, and Zen mode.
 *
 * 100% backwards-compatible with existing analysis, play, and Chess960 callers.
 */

import {
  useState,
  useCallback,
  useRef,
  useEffect,
  useLayoutEffect,
  useMemo,
  forwardRef,
  useImperativeHandle,
  type ChangeEvent,
  type CSSProperties,
  type KeyboardEvent as ReactKeyboardEvent,
  type PointerEvent as ReactPointerEvent,
} from 'react';
import { Chess, type Square } from 'chess.js';
import { useWorkspaceStore } from '@/state/workspace';
import { isValidFen } from '@/lib/validation';
import { NATIVE_SERVER_VARIANTS, type ChessVariant, type PlayMode, type PocketPiece, type VariantState } from '@/types';
import PromotionPicker, { type PromoPiece } from './PromotionPicker';
import BoardPreferencesPopover from './BoardPreferencesPopover';
import {
  ARROW_COLORS,
  REVIEW_BEST_ARROW_COLOR,
  getBoardTheme,
  getPieceSvgUrl,
  type ArrowColorKey,
} from './boardThemes';
import { useBoardPrefs } from './boardPrefs';
import {
  classifyMoveSound,
  installAudioGestureListeners,
  playBoardSound,
  unlockBoardAudio,
} from './soundEngine';
import Icon from '@/components/Icon';
import './board.css';

/* ---------- types ---------- */

export interface GameMove {
  san: string;
  uci: string;
  fen: string;
  color: 'w' | 'b';
  /** Original FEN castling field (preserving Shredder-FEN letters when present). */
  rawCastling?: string;
}

export interface ReviewPly {
  ply: number;
  san: string;
  uci: string;
  fenBefore?: string;
  evalCp?: number;
  mate?: number | null;
  winPct?: number;
  bestMove?: string | null;
  classification: string;
  cpLoss?: number;
}

export interface ChessBoardHandle {
  getMoves: () => GameMove[];
  getPly: () => number;
  getCurrentFen: () => string;
  /** Apply a move by UCI (e.g. "e2e4", "e7e8q") programmatically — used by the
   * hotseat controller and the live WebSocket play channel. Returns false on
   * illegal move. When the server supplies FEN/SAN, that authoritative result
   * is applied directly so native Chess960 moves need no chess.js equivalent. */
  applyExternalMove: (uci: string, fen?: string, san?: string) => boolean;
  /** Replace the tail optimistic move's position/SAN with the authoritative server snapshot. */
  reconcileLastMove: (uci: string, fen: string, san?: string) => boolean;
  /** Roll back an optimistic local move (or takeback ply) cleanly. */
  rollbackLastMove: () => void;
  /** Jump the displayed board position to a specific ply (`null` = live tip in play mode). */
  jumpToPly: (ply: number | null) => void;
  /** Flip board orientation between White and Black perspective. */
  toggleFlip: () => void;
  /** Submit a move by SAN (`Nf3`, `O-O`, `e8=Q`), UCI (`e2e4`, `e7e8q`), or Crazyhouse drop (`P@e4`). */
  submitTextMove: (text: string) => boolean;
  /** Current board flip orientation (`true` = Black at bottom). */
  isFlipped: () => boolean;
}

export interface ChessBoardProps {
  onPositionChange?: (fen: string) => void;
  /** Optional callback invoked with the UCI string whenever a local move
   *  (click, drag-drop, or executed premove) is played. */
  onPlayMove?: (uci: string) => void;
  /** 'analysis' (default) = free move, takeback, FEN load. 'play' = legal-only,
   *  no history truncation, no FEN load, opponent-side rejection when myColor is set. */
  mode?: PlayMode;
  /** When set in play mode, only this colour's pieces are selectable by click/drag
   *  — prevents moving the opponent's pieces on their turn. Undefined = hotseat. */
  myColor?: 'w' | 'b';
  /** Optional start position seed (FEN). Respected at mount only. */
  startFen?: string;
  /** Play variant. Chess960 enables king-to-own-rook castling intents; native
   *  server variants (threeCheck, crazyhouse, antichess, losers) submit candidate
   *  moves to the authoritative server instead of applying chess.js legality. */
  variant?: ChessVariant;
  /** Server-authoritative extras: Three-Check counters and Crazyhouse pockets. */
  variantState?: VariantState | null;
  /** Disables making new moves (used for finished matches, spectators, and lobby preview). */
  readOnly?: boolean;
  /** Sync FEN and __scidbGameMoves to the global analysis workspace store.
   *  Defaults to true in analysis mode and false in play mode. */
  syncGlobalState?: boolean;
  /** Allow queuing 1 premove during opponent's turn in play mode. */
  canPremove?: boolean;
  /** Post-game computer review annotations per ply (1-based). */
  reviewPlies?: ReviewPly[];
  /** Controlled viewed ply (`null` = live tip). Omit for uncontrolled browsing. */
  viewPly?: number | null;
  /** Notified whenever the viewed ply changes via buttons, move list, or keyboard. */
  onViewPlyChange?: (ply: number | null) => void;
  /** Strip visual chrome around the board for distraction-free play. */
  zenMode?: boolean;
  /** Optional callback when user toggles Zen mode inside board preferences. */
  onZenModeChange?: (zen: boolean) => void;
  /** Optional callback receiving the imperative board API on mount. */
  onBoardReady?: (api: ChessBoardHandle) => void;
  /** Optional callback notified whenever board orientation flips. */
  onFlipChange?: (flipped: boolean) => void;
}

interface SquareHighlight {
  square: string;
  color: ArrowColorKey;
}

interface BoardArrow {
  from: string;
  to: string;
  color: ArrowColorKey;
}

interface QueuedPremove {
  from: string;
  to: string;
}

interface DragCandidate {
  from: string;
  pieceCode: string;
  color: 'w' | 'b';
  pieceType: string;
  isPremove: boolean;
  startX: number;
  startY: number;
  pointerId: number;
  moved: boolean;
  radius: number;
  captureEl: HTMLElement | null;
}

interface PendingConfirm {
  from: string;
  to: string;
  promotion?: PromoPiece;
  label: string;
}

/* ---------- constants ---------- */

const PIECE_GLYPH: Record<string, string> = {
  k: '♚',
  q: '♛',
  r: '♜',
  b: '♝',
  n: '♞',
  p: '♟',
};

const PIECE_NAME: Record<string, string> = {
  k: 'King',
  q: 'Queen',
  r: 'Rook',
  b: 'Bishop',
  n: 'Knight',
  p: 'Pawn',
};

const FILES = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'] as const;
const RANKS = [8, 7, 6, 5, 4, 3, 2, 1] as const;
const VALID_SQUARE_RE = /^[a-h][1-8]$/;
const VALID_UCI_RE = /^[a-h][1-8][a-h][1-8][qrbnk]?$/;
const VALID_DROP_RE = /^[PNBRQ]@[a-h][1-8]$/;
const POCKET_ORDER: readonly PocketPiece[] = ['P', 'N', 'B', 'R', 'Q'];
const KOTH_CENTER = new Set(['d4', 'e4', 'd5', 'e5']);

/* ---------- FEN / Chess960 / Premove / Geometry helpers ---------- */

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
 * Strip variant-only FEN decorations that chess.js cannot parse: Crazyhouse
 * pockets (`.../RNBQKBNR[Pp]` or a 9th pocket "rank"), promoted-piece `~`
 * markers, and Three-Check counters (`3+3` / `+1+0`). Standard FENs are
 * returned unchanged.
 */
// eslint-disable-next-line react-refresh/only-export-components
export function stripVariantFenDecorations(fen: string): string {
  const trimmed = fen.trim();
  if (!/[[\]~+]/.test(trimmed) && trimmed.split('/').length <= 8) return trimmed;
  const parts = trimmed.split(/\s+/);
  let placement = parts[0] || '';
  placement = placement.replace(/\[[^\]]*\]$/, '');
  const ranks = placement.split('/');
  if (ranks.length === 9 && /^[PNBRQKpnbrqk]*$/.test(ranks[8])) {
    placement = ranks.slice(0, 8).join('/');
  }
  placement = placement.replace(/~/g, '');
  const rest = parts.slice(1).filter((tok) => !/^\+?\d+\+\d+$/.test(tok));
  return [placement, ...rest].slice(0, 6).join(' ');
}

/**
 * Convert Shredder-FEN castling rook-file letters (e.g. `HAha`, `CGcg`) into
 * X-FEN `KQkq` flags so `chess.js` can parse the position without throwing,
 * while returning the original `rawRights` string for exact Chess960 validation.
 */
// eslint-disable-next-line react-refresh/only-export-components
export function normalizeFenForChessJs(fen: string): { normalizedFen: string; rawRights: string } {
  const trimmed = stripVariantFenDecorations(fen);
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

/** Load a (normalized) FEN; lenient mode accepts king-less / variant positions. */
function loadChessFen(normalizedFen: string, lenient = false): Chess {
  try {
    return new Chess(normalizedFen);
  } catch (err) {
    if (!lenient) throw err;
    return new Chess(normalizedFen, { skipValidation: true });
  }
}

function safeIsCheck(chess: Chess): boolean {
  try {
    return chess.isCheck();
  } catch {
    return false;
  }
}

function createChessSafe(fen?: string, lenient = false): { chess: Chess; rawRights: string } {
  if (!fen) {
    return { chess: new Chess(), rawRights: 'KQkq' };
  }
  const { normalizedFen, rawRights } = normalizeFenForChessJs(fen);
  try {
    return { chess: loadChessFen(normalizedFen, lenient), rawRights };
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
      if (p?.type === 'r' && p.color === color) {
        outermost = f;
        break;
      }
    }
    if (outermost === rookFile) {
      const next = rawRights.replace(color === 'w' ? 'K' : 'k', '');
      return next || '-';
    }
  } else if (rookFile < kingFile) {
    let outermost = -1;
    for (let f = 0; f < kingFile; f++) {
      const p = chessBefore.get(`${FILES[f]}${homeRank}` as Square);
      if (p?.type === 'r' && p.color === color) {
        outermost = f;
        break;
      }
    }
    if (outermost === rookFile) {
      const next = rawRights.replace(color === 'w' ? 'Q' : 'q', '');
      return next || '-';
    }
  }
  return rawRights;
}

/**
 * Compute pseudo-legal premove destination squares for a piece (Lichess-style,
 * allowing recaptures on squares that may become occupied on opponent's turn).
 */
function computePremoveTargets(
  square: string,
  pieceType: string,
  color: 'w' | 'b',
  variant: 'standard' | 'chess960',
  chess: Chess,
): Set<string> {
  const targets = new Set<string>();
  const f = FILES.indexOf(square[0] as (typeof FILES)[number]);
  const r = Number(square[1]);
  if (f < 0 || r < 1 || r > 8) return targets;

  const add = (nf: number, nr: number) => {
    if (nf >= 0 && nf < 8 && nr >= 1 && nr <= 8) {
      targets.add(`${FILES[nf]}${nr}`);
    }
  };

  if (pieceType === 'p') {
    const dir = color === 'w' ? 1 : -1;
    add(f, r + dir);
    if ((color === 'w' && r === 2) || (color === 'b' && r === 7)) {
      add(f, r + 2 * dir);
    }
    add(f - 1, r + dir);
    add(f + 1, r + dir);
  } else if (pieceType === 'n') {
    const jumps = [
      [-2, -1], [-2, 1], [-1, -2], [-1, 2],
      [1, -2], [1, 2], [2, -1], [2, 1],
    ];
    for (const [df, dr] of jumps) add(f + df, r + dr);
  } else if (pieceType === 'b' || pieceType === 'r' || pieceType === 'q') {
    const dirs: Array<[number, number]> = [];
    if (pieceType === 'b' || pieceType === 'q') {
      dirs.push([-1, -1], [-1, 1], [1, -1], [1, 1]);
    }
    if (pieceType === 'r' || pieceType === 'q') {
      dirs.push([-1, 0], [1, 0], [0, -1], [0, 1]);
    }
    for (const [df, dr] of dirs) {
      for (let step = 1; step < 8; step++) {
        const nf = f + df * step;
        const nr = r + dr * step;
        if (nf < 0 || nf >= 8 || nr < 1 || nr > 8) break;
        add(nf, nr);
      }
    }
  } else if (pieceType === 'k') {
    for (let df = -1; df <= 1; df++) {
      for (let dr = -1; dr <= 1; dr++) {
        if (df === 0 && dr === 0) continue;
        add(f + df, r + dr);
      }
    }
    const homeRank = color === 'w' ? 1 : 8;
    if (r === homeRank) {
      if (variant === 'chess960') {
        for (let rf = 0; rf < 8; rf++) {
          if (rf === f) continue;
          const p = chess.get(`${FILES[rf]}${homeRank}` as Square);
          if (p?.type === 'r' && p.color === color) {
            targets.add(`${FILES[rf]}${homeRank}`);
          }
        }
      } else if (f === 4) {
        targets.add(`g${homeRank}`);
        targets.add(`c${homeRank}`);
        targets.add(`h${homeRank}`);
        targets.add(`a${homeRank}`);
      }
    }
  }

  targets.delete(square);
  return targets;
}

function squareToDisplayGrid(square: string, flipped: boolean): { col: number; row: number } | null {
  if (!VALID_SQUARE_RE.test(square)) return null;
  const fileIdx = FILES.indexOf(square[0] as (typeof FILES)[number]);
  const rankNum = Number(square[1]);
  const col = flipped ? 7 - fileIdx : fileIdx;
  const row = flipped ? rankNum - 1 : 8 - rankNum;
  return { col, row };
}

function squareToSvgCenter(square: string, flipped: boolean): { x: number; y: number } | null {
  const grid = squareToDisplayGrid(square, flipped);
  if (!grid) return null;
  return { x: grid.col * 100 + 50, y: grid.row * 100 + 50 };
}

function snapshotBoardMap(chess: Chess): Record<string, string> {
  const map: Record<string, string> = {};
  const board = chess.board();
  for (let br = 0; br < 8; br++) {
    for (let bc = 0; bc < 8; bc++) {
      const piece = board[br][bc];
      if (piece) {
        map[`${FILES[bc]}${8 - br}`] = `${piece.color}${piece.type.toUpperCase()}`;
      }
    }
  }
  return map;
}

function squareManhattan(a: string, b: string): number {
  return Math.abs(a.charCodeAt(0) - b.charCodeAt(0)) + Math.abs(Number(a[1]) - Number(b[1]));
}

function isPromotionPair(fromSq: string, fromPiece: string, toSq: string, toPiece: string): boolean {
  if (fromPiece[0] !== toPiece[0]) return false;
  const color = fromPiece[0];
  const fileDiff = Math.abs(fromSq.charCodeAt(0) - toSq.charCodeAt(0));
  if (fileDiff > 1) return false;
  const promoRank = color === 'w' ? '8' : '1';
  const preRank = color === 'w' ? '7' : '2';
  // Forward promotion: pawn on 7th/2nd -> promoted piece on 8th/1st.
  if (fromPiece[1] === 'P' && /[QRBN]/.test(toPiece[1]) && fromSq[1] === preRank && toSq[1] === promoRank) {
    return true;
  }
  // Backward history step across promotion: promoted piece on 8th/1st -> pawn on 7th/2nd.
  if (/[QRBN]/.test(fromPiece[1]) && toPiece[1] === 'P' && fromSq[1] === promoRank && toSq[1] === preRank) {
    return true;
  }
  return false;
}

function diffSingleMoveSlides(
  prev: Record<string, string>,
  next: Record<string, string>,
): Array<{ from: string; to: string }> {
  const disappeared: Array<{ sq: string; piece: string }> = [];
  const appeared: Array<{ sq: string; piece: string }> = [];

  for (const sq of Object.keys(prev)) {
    if (next[sq] !== prev[sq]) {
      disappeared.push({ sq, piece: prev[sq] });
    }
  }
  for (const sq of Object.keys(next)) {
    if (prev[sq] !== next[sq]) {
      appeared.push({ sq, piece: next[sq] });
    }
  }

  // Whole-board FEN load / multi-ply jump — do not animate.
  if (appeared.length === 0 || appeared.length > 2 || disappeared.length === 0 || disappeared.length > 3) {
    return [];
  }

  const usedDis = new Set<number>();
  const matchedApp = new Set<number>();
  const slides: Array<{ from: string; to: string; piece: string }> = [];

  // Pass 1: exact same piece type + color (handles normal moves, captures, en passant, castling, history step).
  for (let ai = 0; ai < appeared.length; ai++) {
    const app = appeared[ai];
    let bestIdx = -1;
    let bestDist = Infinity;
    for (let di = 0; di < disappeared.length; di++) {
      if (usedDis.has(di)) continue;
      if (disappeared[di].piece !== app.piece) continue;
      const dist = squareManhattan(disappeared[di].sq, app.sq);
      if (dist < bestDist) {
        bestDist = dist;
        bestIdx = di;
      }
    }
    if (bestIdx >= 0) {
      usedDis.add(bestIdx);
      matchedApp.add(ai);
      slides.push({ from: disappeared[bestIdx].sq, to: app.sq, piece: app.piece });
    }
  }

  // Pass 2: promotion forward / backward.
  for (let ai = 0; ai < appeared.length; ai++) {
    if (matchedApp.has(ai)) continue;
    const app = appeared[ai];
    for (let di = 0; di < disappeared.length; di++) {
      if (usedDis.has(di)) continue;
      if (isPromotionPair(disappeared[di].sq, disappeared[di].piece, app.sq, app.piece)) {
        usedDis.add(di);
        matchedApp.add(ai);
        slides.push({ from: disappeared[di].sq, to: app.sq, piece: app.piece });
        break;
      }
    }
  }

  if (slides.length === 0 || slides.length > 2) return [];

  // Two simultaneous slides are valid only for castling (King + Rook of same color).
  if (slides.length === 2) {
    const [a, b] = slides;
    const sameColor = a.piece[0] === b.piece[0];
    const types = new Set([a.piece[1], b.piece[1]]);
    if (!sameColor || !types.has('K') || !types.has('R')) {
      return [];
    }
  }

  return slides.map(({ from, to }) => ({ from, to }));
}

function prefersReducedMotion(): boolean {
  if (typeof window === 'undefined' || typeof window.matchMedia !== 'function') return false;
  try {
    return window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  } catch {
    return false;
  }
}

function buildArrowPolygonPath(
  from: string,
  to: string,
  flipped: boolean,
  shaftHalfWidth = 8.5,
  headHalfWidth = 21,
  headLength = 30,
): string | null {
  const start = squareToSvgCenter(from, flipped);
  const end = squareToSvgCenter(to, flipped);
  if (!start || !end) return null;

  const dx = end.x - start.x;
  const dy = end.y - start.y;
  const len = Math.hypot(dx, dy);
  if (len < 10) return null;

  const ux = dx / len;
  const uy = dy / len;
  const px = -uy;
  const py = ux;

  const startOffset = 16;
  const endOffset = 10;
  const sx = start.x + ux * startOffset;
  const sy = start.y + uy * startOffset;
  const tipX = end.x - ux * endOffset;
  const tipY = end.y - uy * endOffset;
  const baseX = tipX - ux * headLength;
  const baseY = tipY - uy * headLength;

  const p1x = sx + px * shaftHalfWidth;
  const p1y = sy + py * shaftHalfWidth;
  const p2x = baseX + px * shaftHalfWidth;
  const p2y = baseY + py * shaftHalfWidth;
  const p3x = baseX + px * headHalfWidth;
  const p3y = baseY + py * headHalfWidth;
  const p5x = baseX - px * headHalfWidth;
  const p5y = baseY - py * headHalfWidth;
  const p6x = baseX - px * shaftHalfWidth;
  const p6y = baseY - py * shaftHalfWidth;
  const p7x = sx - px * shaftHalfWidth;
  const p7y = sy - py * shaftHalfWidth;

  return (
    `M ${p1x.toFixed(1)} ${p1y.toFixed(1)} ` +
    `L ${p2x.toFixed(1)} ${p2y.toFixed(1)} ` +
    `L ${p3x.toFixed(1)} ${p3y.toFixed(1)} ` +
    `L ${tipX.toFixed(1)} ${tipY.toFixed(1)} ` +
    `L ${p5x.toFixed(1)} ${p5y.toFixed(1)} ` +
    `L ${p6x.toFixed(1)} ${p6y.toFixed(1)} ` +
    `L ${p7x.toFixed(1)} ${p7y.toFixed(1)} Z`
  );
}

function getModifierArrowColor(e: { shiftKey?: boolean; altKey?: boolean; ctrlKey?: boolean; metaKey?: boolean }): ArrowColorKey {
  if (e.shiftKey) return 'red';
  if (e.altKey) return 'blue';
  if (e.ctrlKey || e.metaKey) return 'yellow';
  return 'green';
}

function getReviewBadgeInfo(classification: string): { symbol: string; key: string; label: string } {
  const norm = classification.trim().toLowerCase();
  switch (norm) {
    case 'brilliant':
      return { symbol: '!!', key: 'brilliant', label: 'Brilliant' };
    case 'great':
      return { symbol: '!', key: 'great', label: 'Great' };
    case 'best':
      return { symbol: '★', key: 'best', label: 'Best' };
    case 'excellent':
      return { symbol: '✓', key: 'excellent', label: 'Excellent' };
    case 'good':
      return { symbol: '✓', key: 'good', label: 'Good' };
    case 'book':
      return { symbol: 'B', key: 'book', label: 'Book' };
    case 'inaccuracy':
      return { symbol: '?!', key: 'inaccuracy', label: 'Inaccuracy' };
    case 'mistake':
      return { symbol: '?', key: 'mistake', label: 'Mistake' };
    case 'blunder':
      return { symbol: '??', key: 'blunder', label: 'Blunder' };
    default:
      return { symbol: '•', key: 'good', label: classification };
  }
}

function isEditableTarget(target: EventTarget | null): boolean {
  if (!(target instanceof HTMLElement)) return false;
  const tag = target.tagName;
  if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return true;
  return target.isContentEditable;
}

/* ---------- component ---------- */

const ChessBoard = forwardRef<ChessBoardHandle, ChessBoardProps>(
  (
    {
      onPositionChange,
      onPlayMove,
      mode = 'analysis',
      myColor,
      startFen,
      variant = 'standard',
      variantState,
      readOnly = false,
      syncGlobalState,
      canPremove = false,
      reviewPlies,
      viewPly,
      onViewPlyChange,
      zenMode,
      onZenModeChange,
      onBoardReady,
      onFlipChange,
    },
    ref,
  ) => {
    const { prefs, setPref } = useBoardPrefs();
    const prefsRef = useRef(prefs);
    prefsRef.current = prefs;

    /** Native server variants: no client-side chess.js legality gate in play mode. */
    const isNativeVariant = NATIVE_SERVER_VARIANTS.has(variant);
    const legalityVariant: 'standard' | 'chess960' = variant === 'chess960' ? 'chess960' : 'standard';

    const chessRef = useRef<Chess | null>(null);
    const rawRightsRef = useRef<string>('KQkq');
    if (chessRef.current === null) {
      const init = createChessSafe(startFen, isNativeVariant);
      chessRef.current = init.chess;
      rawRightsRef.current = init.rawRights;
    }

    const boardElRef = useRef<HTMLDivElement>(null);

    const [gameHistory, setGameHistory] = useState<GameMove[]>([]);
    const [currentPly, setCurrentPly] = useState(0);
    const [internalViewPly, setInternalViewPly] = useState<number | null>(null);
    const [flipped, setFlipped] = useState(myColor === 'b');
    const [selectedSquare, setSelectedSquare] = useState<string | null>(null);
    const [validTargets, setValidTargets] = useState<Set<string>>(new Set());
    const [premoveTargets, setPremoveTargets] = useState<Set<string>>(new Set());
    const [queuedPremove, setQueuedPremove] = useState<QueuedPremove | null>(null);
    const [fenInput, setFenInput] = useState('');
    const [pendingPromotion, setPendingPromotion] = useState<{ from: string; to: string } | null>(null);
    const [pendingConfirm, setPendingConfirm] = useState<PendingConfirm | null>(null);
    const [highlights, setHighlights] = useState<SquareHighlight[]>([]);
    const [arrows, setArrows] = useState<BoardArrow[]>([]);
    const ghostRef = useRef<HTMLDivElement>(null);
    const hoverRef = useRef<HTMLElement | null>(null);
    const dragCandidateRef = useRef<DragCandidate | null>(null);
    const clearDrag = useCallback(() => {
      const drag = dragCandidateRef.current;
      dragCandidateRef.current = null;
      drag?.captureEl?.querySelector('.scidb-piece')?.classList.remove('dragging-origin');
      hoverRef.current?.classList.remove('drag-over');
      hoverRef.current = null;
      if (ghostRef.current) {
        ghostRef.current.hidden = true;
        delete ghostRef.current.dataset.dragGhost;
      }
    }, []);
    const [failedPieces, setFailedPieces] = useState<Record<string, boolean>>({});
    const [localZen, setLocalZen] = useState<boolean>(zenMode ?? prefs.zenMode);
    const [selectedDrop, setSelectedDrop] = useState<PocketPiece | null>(null);

    const isPlay = mode === 'play';
    /** In play mode, native variants submit candidate moves and wait for the server. */
    const submitsToServer = isPlay && isNativeVariant;
    const shouldSyncGlobal = syncGlobalState ?? !isPlay;

    const setCurrentFen = useWorkspaceStore((s) => s.setCurrentFen);

    // Sync controlled zenMode prop changes while allowing popover toggling.
    useEffect(() => {
      if (zenMode !== undefined) {
        setLocalZen(zenMode);
      } else {
        setLocalZen(prefs.zenMode);
      }
    }, [zenMode, prefs.zenMode]);

    // Install once-per-session browser audio unlock listeners.
    useEffect(() => {
      installAudioGestureListeners();
    }, []);

    // Clear piece-image error cache whenever user switches piece sets.
    useEffect(() => {
      setFailedPieces({});
    }, [prefs.pieceSet]);

    const onFlipChangeRef = useRef(onFlipChange);
    onFlipChangeRef.current = onFlipChange;

    useEffect(() => {
      if (myColor) {
        const nextFlipped = myColor === 'b';
        setFlipped(nextFlipped);
        onFlipChangeRef.current?.(nextFlipped);
      }
    }, [myColor]);

    useEffect(() => {
      if (readOnly) {
        setSelectedSquare(null);
        setValidTargets(new Set());
        setPremoveTargets(new Set());
        setQueuedPremove(null);
        setPendingPromotion(null);
        setPendingConfirm(null);
        clearDrag();
        setSelectedDrop(null);
      }
    }, [readOnly, clearDrag]);

    // Refs to prevent stale closures inside imperative handle / event handlers.
    const gameHistoryRef = useRef(gameHistory);
    const currentPlyRef = useRef(currentPly);
    const internalViewPlyRef = useRef(internalViewPly);
    const viewPlyPropRef = useRef(viewPly);
    const onViewPlyChangeRef = useRef(onViewPlyChange);
    const onPlayMoveRef = useRef(onPlayMove);
    const queuedPremoveRef = useRef(queuedPremove);
    const flippedRef = useRef(flipped);

    gameHistoryRef.current = gameHistory;
    currentPlyRef.current = currentPly;
    internalViewPlyRef.current = internalViewPly;
    viewPlyPropRef.current = viewPly;
    onViewPlyChangeRef.current = onViewPlyChange;
    onPlayMoveRef.current = onPlayMove;
    queuedPremoveRef.current = queuedPremove;
    flippedRef.current = flipped;

    // Pointer interaction refs.
    const rightDragRef = useRef<{ from: string; color: ArrowColorKey; captureEl: HTMLElement | null; pointerId: number } | null>(null);
    const selectedOnPointerDownRef = useRef<string | null>(null);
    const suppressClickUntilRef = useRef<number>(0);

    // Effective displayed ply & live/past calculation.
    const rawViewPly = isPlay
      ? (viewPly !== undefined ? viewPly : internalViewPly)
      : (viewPly !== undefined ? viewPly : currentPly);

    const displayedPly =
      rawViewPly === null
        ? gameHistory.length
        : Math.max(0, Math.min(rawViewPly, gameHistory.length));

    const isViewingPast = isPlay && displayedPly < gameHistory.length;
    const canPremoveEffective =
      Boolean(canPremove) &&
      isPlay &&
      !readOnly &&
      Boolean(myColor) &&
      prefs.premoveEnabled &&
      !isViewingPast &&
      !isNativeVariant;

    const displayedChess = useMemo(() => {
      if (!isPlay || !isViewingPast) {
        return chessRef.current!;
      }
      const target = displayedPly === 0 ? null : gameHistory[displayedPly - 1];
      return createChessSafe(target ? target.fen : startFen, isNativeVariant).chess;
    }, [isPlay, isViewingPast, displayedPly, gameHistory, startFen, isNativeVariant]);

    const clearAnnotations = useCallback(() => {
      setHighlights((prev) => (prev.length > 0 ? [] : prev));
      setArrows((prev) => (prev.length > 0 ? [] : prev));
    }, []);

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
          const prevLen = gameHistoryRef.current.length;
          const prevRawView =
            viewPlyPropRef.current !== undefined
              ? viewPlyPropRef.current
              : internalViewPlyRef.current;
          const wasAtLiveTip = prevRawView === null || prevRawView >= prevLen;

          const { normalizedFen, rawRights } = normalizeFenForChessJs(fen);
          const next = loadChessFen(normalizedFen, isNativeVariant);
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
          clearAnnotations();

          if (isPlay && wasAtLiveTip) {
            internalViewPlyRef.current = null;
            setInternalViewPly(null);
            if (viewPlyPropRef.current !== undefined && viewPlyPropRef.current !== null) {
              onViewPlyChangeRef.current?.(null);
            }
          }

          playBoardSound(
            classifyMoveSound({
              san: entry.san,
              isCastle: entry.san.startsWith('O-O'),
              isCheck: safeIsCheck(next),
              isPromotion: entry.uci.length >= 5,
            }),
            prefsRef.current.soundEnabled,
          );

          syncPosition(next.fen(), !external);
          if (!external) {
            onPlayMoveRef.current?.(entry.uci);
          }
          return true;
        } catch {
          return false;
        }
      },
      [isPlay, syncPosition, clearAnnotations, isNativeVariant],
    );

    const chess960Castle = useCallback(
      (from: string, to: string): { uci: string; fen: string; san: string } | null => {
        if (variant !== 'chess960') return null;
        const chess = chessRef.current!;
        const king = chess.get(from as Square);
        const rook = chess.get(to as Square);
        if (!king || !rook || king.type !== 'k' || rook.type !== 'r') return null;
        if (king.color !== rook.color || king.color !== chess.turn()) return null;

        const homeRank: '1' | '8' = king.color === 'w' ? '1' : '8';
        if (from[1] !== homeRank || to[1] !== homeRank) return null;

        const kingFile = FILES.indexOf(from[0] as (typeof FILES)[number]);
        const rookFile = FILES.indexOf(to[0] as (typeof FILES)[number]);
        if (kingFile < 0 || rookFile < 0 || kingFile === rookFile) return null;

        const prevParts = chess.fen().split(' ');
        const prevRights = rawRightsRef.current || prevParts[2] || '-';
        if (!hasCastlingRightForRook(chess, prevRights, king.color, kingFile, rookFile, homeRank)) {
          return null;
        }

        const kingside = rookFile > kingFile;
        const kingDestFile = kingside ? 6 : 2;
        const rookDestFile = kingside ? 5 : 3;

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

    /* ----- move making ----- */

    const makeMove = useCallback(
      (from: string, to: string, promotion: PromoPiece = 'q', opts?: { external?: boolean }): boolean => {
        const chess = chessRef.current!;
        const prevLen = gameHistoryRef.current.length;
        const prevRawView =
          viewPlyPropRef.current !== undefined
            ? viewPlyPropRef.current
            : internalViewPlyRef.current;
        const wasAtLiveTip = prevRawView === null || prevRawView >= prevLen;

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
          clearAnnotations();

          if (isPlay && wasAtLiveTip) {
            internalViewPlyRef.current = null;
            setInternalViewPly(null);
            if (viewPlyPropRef.current !== undefined && viewPlyPropRef.current !== null) {
              onViewPlyChangeRef.current?.(null);
            }
          }

          playBoardSound(
            classifyMoveSound({
              san: move.san,
              captured: Boolean(move.captured),
              isCastle: move.flags.includes('k') || move.flags.includes('q'),
              isCheck: chess.isCheck(),
              isPromotion: Boolean(move.promotion),
            }),
            prefsRef.current.soundEnabled,
          );

          syncPosition(chess.fen(), !opts?.external);
          if (!opts?.external) {
            onPlayMoveRef.current?.(entry.uci);
          }
          return true;
        } catch {
          return false;
        }
      },
      [syncPosition, isPlay, applyMoveWithFen, chess960Castle, variant, clearAnnotations],
    );

    /* ----- navigation ----- */

    const goToPlyAnalysis = useCallback(
      (ply: number) => {
        const clamped = Math.max(0, Math.min(ply, gameHistoryRef.current.length));
        const target = clamped === 0 ? null : gameHistoryRef.current[clamped - 1];
        const { chess, rawRights } = createChessSafe(target ? target.fen : startFen, isNativeVariant);
        chessRef.current = chess;
        rawRightsRef.current = target?.rawCastling ?? rawRights;
        currentPlyRef.current = clamped;
        setCurrentPly(clamped);
        setSelectedSquare(null);
        setValidTargets(new Set());
        setPremoveTargets(new Set());
        setPendingConfirm(null);
        clearAnnotations();
        onViewPlyChangeRef.current?.(clamped);
        syncPosition(chess.fen());
      },
      [syncPosition, startFen, clearAnnotations, isNativeVariant],
    );

    const jumpToPly = useCallback(
      (ply: number | null) => {
        const len = gameHistoryRef.current.length;
        if (!isPlay) {
          goToPlyAnalysis(ply === null ? len : ply);
          return;
        }
        const next: number | null =
          ply === null ? null : Math.max(0, Math.min(ply, len));
        internalViewPlyRef.current = next;
        setInternalViewPly(next);
        setSelectedSquare(null);
        setValidTargets(new Set());
        setPremoveTargets(new Set());
        setPendingConfirm(null);
        clearAnnotations();
        onViewPlyChangeRef.current?.(next);
      },
      [isPlay, goToPlyAnalysis, clearAnnotations],
    );

    const goStart = useCallback(() => jumpToPly(0), [jumpToPly]);
    const goPrev = useCallback(() => {
      const len = gameHistoryRef.current.length;
      const cur = isPlay
        ? (viewPlyPropRef.current !== undefined
            ? (viewPlyPropRef.current ?? len)
            : (internalViewPlyRef.current ?? len))
        : currentPlyRef.current;
      jumpToPly(Math.max(0, cur - 1));
    }, [isPlay, jumpToPly]);

    const goNext = useCallback(() => {
      const len = gameHistoryRef.current.length;
      const cur = isPlay
        ? (viewPlyPropRef.current !== undefined
            ? (viewPlyPropRef.current ?? len)
            : (internalViewPlyRef.current ?? len))
        : currentPlyRef.current;
      const next = Math.min(len, cur + 1);
      jumpToPly(isPlay && next >= len ? null : next);
    }, [isPlay, jumpToPly]);

    const goEnd = useCallback(
      () => jumpToPly(isPlay ? null : gameHistoryRef.current.length),
      [isPlay, jumpToPly],
    );

    const toggleFlip = useCallback(() => {
      const next = !flippedRef.current;
      flippedRef.current = next;
      setFlipped(next);
      onFlipChangeRef.current?.(next);
    }, []);

    const submitTextMoveRef = useRef<(text: string) => boolean>(() => false);

    /* ----- imperative handle & onBoardReady ----- */

    const boardApi = useMemo<ChessBoardHandle>(
      () => ({
        getPly: () => isPlay ? gameHistoryRef.current.length : currentPlyRef.current,
        getMoves: () =>
          isPlay
            ? gameHistoryRef.current.slice()
            : gameHistoryRef.current.slice(0, currentPlyRef.current),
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
            const next = loadChessFen(normalizedFen, isNativeVariant);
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
            chessRef.current = loadChessFen(normalizedFen, isNativeVariant);
            rawRightsRef.current = previousEntry?.rawCastling ?? rawRights;
            gameHistoryRef.current = history;
            currentPlyRef.current = history.length;
            setGameHistory(history);
            setCurrentPly(history.length);
            if (internalViewPlyRef.current !== null && internalViewPlyRef.current > history.length) {
              internalViewPlyRef.current = null;
              setInternalViewPly(null);
            }
            setSelectedSquare(null);
            setValidTargets(new Set());
            setPremoveTargets(new Set());
            setQueuedPremove(null);
            setPendingPromotion(null);
            setPendingConfirm(null);
            clearAnnotations();
            syncPosition(chessRef.current.fen(), false);
          } catch {
            // Keep current position if saved history cannot be restored.
          }
        },
        jumpToPly,
        toggleFlip,
        submitTextMove: (text: string) => submitTextMoveRef.current(text),
        isFlipped: () => flippedRef.current,
      }),
      [
        isPlay,
        applyMoveWithFen,
        makeMove,
        syncPosition,
        startFen,
        jumpToPly,
        toggleFlip,
        clearAnnotations,
        isNativeVariant,
      ],
    );

    useImperativeHandle(ref, () => boardApi, [boardApi]);

    const onBoardReadyRef = useRef(onBoardReady);
    onBoardReadyRef.current = onBoardReady;
    useEffect(() => {
      onBoardReadyRef.current?.(boardApi);
    }, [boardApi]);

    // Expose game state for legacy modules (report.js generateReport) in analysis mode only.
    useEffect(() => {
      if (!shouldSyncGlobal) return;
      (window as unknown as Record<string, unknown>).__scidbGameMoves =
        gameHistory.slice(0, currentPly);
    }, [gameHistory, currentPly, shouldSyncGlobal]);

    /* ----- automatic premove execution when turn switches to myColor ----- */

    useEffect(() => {
      const pm = queuedPremoveRef.current;
      if (!pm) return;
      if (!canPremoveEffective || !myColor) {
        if (!canPremove || readOnly || !prefs.premoveEnabled) {
          queuedPremoveRef.current = null;
          setQueuedPremove(null);
        }
        return;
      }
      const chess = chessRef.current!;
      if (chess.turn() !== myColor) return;

      // Opponent just moved and it is now our turn — consume & attempt premove.
      queuedPremoveRef.current = null;
      setQueuedPremove(null);

      // Chess960 castling premove.
      if (variant === 'chess960') {
        const castle = chess960Castle(pm.from, pm.to);
        if (castle) {
          makeMove(pm.from, pm.to, 'q');
          return;
        }
      }

      // Standard chess: allow Lichess king-onto-rook premove castling shortcut.
      let targetTo = pm.to;
      const originPiece = chess.get(pm.from as Square);
      if (variant === 'standard' && originPiece?.type === 'k' && originPiece.color === myColor) {
        if (pm.from === 'e1' && pm.to === 'h1') targetTo = 'g1';
        else if (pm.from === 'e1' && pm.to === 'a1') targetTo = 'c1';
        else if (pm.from === 'e8' && pm.to === 'h8') targetTo = 'g8';
        else if (pm.from === 'e8' && pm.to === 'a8') targetTo = 'c8';
      }

      const legalMoves = chess.moves({ square: pm.from as Square, verbose: true });
      const matched = legalMoves.find((m) => m.to === targetTo);
      if (matched) {
        makeMove(pm.from, targetTo, 'q');
      }
      // If illegal in the new position, silently stays cleared.
    }, [
      gameHistory.length,
      canPremoveEffective,
      canPremove,
      prefs.premoveEnabled,
      myColor,
      readOnly,
      variant,
      chess960Castle,
      makeMove,
    ]);

    /* ----- keyboard history shortcuts ----- */

    useEffect(() => {
      const onKeyDown = (e: KeyboardEvent) => {
        if (e.altKey || e.ctrlKey || e.metaKey) return;
        // Background workspaces stay mounted to preserve their history.
        if (boardElRef.current?.closest('#board-panel') && useWorkspaceStore.getState().activePlayMode !== 'analysis') return;
        if (isEditableTarget(e.target)) return;

        if (e.key === 'Escape') {
          setSelectedSquare(null);
          setValidTargets(new Set());
          setPremoveTargets(new Set());
          setQueuedPremove(null);
          setPendingPromotion(null);
          setPendingConfirm(null);
          clearDrag();
          setSelectedDrop(null);
          clearAnnotations();
          return;
        }

        if (gameHistoryRef.current.length === 0) return;

        if (e.key === 'ArrowLeft') {
          e.preventDefault();
          goPrev();
        } else if (e.key === 'ArrowRight') {
          e.preventDefault();
          goNext();
        } else if (e.key === 'ArrowUp' || e.key === 'Home') {
          e.preventDefault();
          goStart();
        } else if (e.key === 'ArrowDown' || e.key === 'End') {
          e.preventDefault();
          goEnd();
        }
      };
      window.addEventListener('keydown', onKeyDown);
      return () => window.removeEventListener('keydown', onKeyDown);
    }, [goPrev, goNext, goStart, goEnd, clearAnnotations, clearDrag]);

    /* ----- legal targets & move commit helpers ----- */

    const computeLegalTargets = useCallback(
      (square: string): Set<string> => {
        const chess = chessRef.current!;
        const piece = chess.get(square as Square);
        if (!piece) return new Set();
        let moves: Array<{ to: string }> = [];
        try {
          moves = chess.moves({ square: square as Square, verbose: true });
        } catch {
          moves = [];
        }
        const targets = new Set(moves.map((m) => m.to));
        if (variant === 'chess960') {
          for (const row of chess.board()) {
            for (const candidate of row) {
              if (
                candidate?.type === 'r' &&
                candidate.color === piece.color &&
                chess960Castle(square, candidate.square)
              ) {
                targets.add(candidate.square);
              }
            }
          }
        }
        return targets;
      },
      [variant, chess960Castle],
    );

    /** Native server variants: hand the candidate UCI (incl. drops `P@e4`) to the server. */
    const submitCandidate = useCallback(
      (uci: string): boolean => {
        setSelectedSquare(null);
        setValidTargets(new Set());
        setSelectedDrop(null);
        clearAnnotations();
        onPlayMoveRef.current?.(uci);
        return true;
      },
      [clearAnnotations],
    );

    /** Commit a from/to move: authoritative-server candidate for native variants, local otherwise. */
    const commitMove = useCallback(
      (from: string, to: string, promotion: PromoPiece = 'q'): boolean => {
        if (submitsToServer) {
          const chess = chessRef.current!;
          const piece = chess.get(from as Square);
          const isPromo =
            piece?.type === 'p' &&
            ((piece.color === 'w' && to[1] === '8') || (piece.color === 'b' && to[1] === '1'));
          return submitCandidate(from + to + (isPromo ? promotion : ''));
        }
        return makeMove(from, to, promotion);
      },
      [submitsToServer, submitCandidate, makeMove],
    );

    /** Whether `to` is a plausible native-variant destination for the piece on `from`. */
    const isNativeCandidate = useCallback(
      (from: string, to: string): boolean => {
        if (!submitsToServer || from === to) return false;
        if (!VALID_SQUARE_RE.test(from) || !VALID_SQUARE_RE.test(to)) return false;
        const chess = chessRef.current!;
        const piece = chess.get(from as Square);
        if (!piece) return false;
        const target = chess.get(to as Square);
        return !target || target.color !== piece.color;
      },
      [submitsToServer],
    );

    const attemptLocalMove = useCallback(
      (from: string, to: string): boolean => {
        const chess = chessRef.current!;
        if (submitsToServer) {
          if (!isNativeCandidate(from, to)) return false;
          const piece = chess.get(from as Square);
          const isPromo =
            piece?.type === 'p' &&
            ((piece.color === 'w' && to[1] === '8') || (piece.color === 'b' && to[1] === '1'));
          if (isPromo) {
            setPendingPromotion({ from, to });
            setSelectedSquare(null);
            setValidTargets(new Set());
            return true;
          }
          if (prefsRef.current.confirmMove) {
            setPendingConfirm({ from, to, label: `${from}-${to}` });
            setSelectedSquare(null);
            setValidTargets(new Set());
            return true;
          }
          return submitCandidate(from + to);
        }
        const legal = computeLegalTargets(from);
        if (!legal.has(to)) return false;

        if (isPlay) {
          const moves = chess.moves({ square: from as Square, verbose: true });
          const targetMoves = moves.filter((m) => m.to === to);
          const isPromotion = targetMoves.some((m) => m.promotion);
          if (isPromotion) {
            setPendingPromotion({ from, to });
            setSelectedSquare(null);
            setValidTargets(new Set());
            return true;
          }
          if (prefsRef.current.confirmMove) {
            const label = targetMoves[0]?.san || `${from}-${to}`;
            setPendingConfirm({ from, to, label });
            setSelectedSquare(null);
            setValidTargets(new Set());
            return true;
          }
        }

        const ok = makeMove(from, to);
        setSelectedSquare(null);
        setValidTargets(new Set());
        return ok;
      },
      [computeLegalTargets, isPlay, makeMove, submitsToServer, isNativeCandidate, submitCandidate],
    );

    /* ----- Crazyhouse pocket drops ----- */

    const pockets = variant === 'crazyhouse' ? variantState?.pockets ?? null : null;

    const canDropFor = useCallback(
      (color: 'w' | 'b'): boolean => {
        if (variant !== 'crazyhouse' || readOnly || isViewingPast) return false;
        const chess = chessRef.current!;
        if (chess.turn() !== color) return false;
        if (isPlay && myColor && myColor !== color) return false;
        return true;
      },
      [variant, readOnly, isViewingPast, isPlay, myColor],
    );

    const computeDropTargets = useCallback((piece: PocketPiece): Set<string> => {
      const chess = chessRef.current!;
      const targets = new Set<string>();
      for (const file of FILES) {
        for (const rank of RANKS) {
          if (piece === 'P' && (rank === 1 || rank === 8)) continue;
          const sq = `${file}${rank}`;
          if (!chess.get(sq as Square)) targets.add(sq);
        }
      }
      return targets;
    }, []);

    /* ----- typed SAN / UCI / drop move submission ----- */

    const submitTextMove = useCallback(
      (text: string): boolean => {
        if (readOnly || isViewingPast) return false;
        const raw = (text || '').trim();
        if (!raw) return false;

        const chess = chessRef.current!;
        const turn = chess.turn();
        if (isPlay && myColor && turn !== myColor) return false;

        const clearSelection = () => {
          setSelectedSquare(null);
          setValidTargets(new Set());
          setPremoveTargets(new Set());
          setPendingPromotion(null);
          setPendingConfirm(null);
          setSelectedDrop(null);
        };

        // 1. Crazyhouse drop notation (e.g. "P@e4", "N@f3")
        const dropMatch = /^([PNBRQ])@([a-h][1-8])$/i.exec(raw);
        if (dropMatch) {
          if (variant !== 'crazyhouse' || !canDropFor(turn)) return false;
          const pieceUpper = dropMatch[1].toUpperCase() as PocketPiece;
          const sq = dropMatch[2].toLowerCase();
          if ((pockets?.[turn]?.[pieceUpper] ?? 0) <= 0) return false;
          if (!computeDropTargets(pieceUpper).has(sq)) return false;
          clearSelection();
          return submitCandidate(`${pieceUpper}@${sq}`);
        }

        // 2. UCI coordinate notation (e.g. "e2e4", "e7e8q", "e2-e4", "e7e8=Q")
        const uciClean = raw.replace(/[-=+\s#!?]/g, '').toLowerCase();
        if (/^[a-h][1-8][a-h][1-8][qrbn]?$/.test(uciClean)) {
          const from = uciClean.slice(0, 2);
          const to = uciClean.slice(2, 4);
          const promo = (uciClean[4] as PromoPiece | undefined);
          const originPiece = chess.get(from as Square);
          if (originPiece && originPiece.color === turn) {
            if (submitsToServer) {
              if (isNativeCandidate(from, to)) {
                clearSelection();
                return commitMove(from, to, promo ?? 'q');
              }
            } else {
              if (variant === 'chess960' && chess960Castle(from, to)) {
                clearSelection();
                return makeMove(from, to, promo ?? 'q');
              }
              let fromMoves: Array<{ to: string; promotion?: string }> = [];
              try {
                fromMoves = chess.moves({ square: from as Square, verbose: true });
              } catch {
                fromMoves = [];
              }
              const matched = fromMoves.find(
                (m) => m.to === to && (!m.promotion || m.promotion === (promo ?? 'q')),
              );
              if (matched) {
                clearSelection();
                return makeMove(
                  from,
                  to,
                  (matched.promotion as PromoPiece | undefined) ?? promo ?? 'q',
                );
              }
            }
          }
        }

        // 3. SAN notation (e.g. "Nf3", "e4", "exd5", "O-O", "0-0-0", "e8=Q", "e8Q")
        let san = raw.replace(/[!?]+$/g, '');
        if (/^[0oO]-[0oO]-[0oO][+#]?$/.test(san)) {
          san = 'O-O-O';
        } else if (/^[0oO]-[0oO][+#]?$/.test(san)) {
          san = 'O-O';
        } else {
          san = san.replace(
            /([a-h][18])=?([qrbnQRBN])([+#]?)$/,
            (_, sq: string, p: string, chk: string) => `${sq}=${p.toUpperCase()}${chk}`,
          );
        }

        const stripCheck = (s: string) => s.replace(/[+#]+$/g, '');
        const targetStripped = stripCheck(san);

        if (variant === 'chess960' && (targetStripped === 'O-O' || targetStripped === 'O-O-O')) {
          const homeRank = turn === 'w' ? '1' : '8';
          const wantKingside = targetStripped === 'O-O';
          let kingFile = -1;
          for (let f = 0; f < 8; f++) {
            const p = chess.get(`${FILES[f]}${homeRank}` as Square);
            if (p?.type === 'k' && p.color === turn) {
              kingFile = f;
              break;
            }
          }
          if (kingFile >= 0) {
            const kingSq = `${FILES[kingFile]}${homeRank}`;
            for (let f = 0; f < 8; f++) {
              if (wantKingside ? f <= kingFile : f >= kingFile) continue;
              const rookSq = `${FILES[f]}${homeRank}`;
              if (chess960Castle(kingSq, rookSq)) {
                clearSelection();
                return makeMove(kingSq, rookSq);
              }
            }
          }
        }

        let allMoves: Array<{ from: string; to: string; san: string; promotion?: string }> = [];
        try {
          allMoves = chess.moves({ verbose: true });
        } catch {
          allMoves = [];
        }

        let matched =
          allMoves.find((m) => m.san === san) ??
          allMoves.find((m) => stripCheck(m.san) === targetStripped);

        // Allow convenient lowercase knight/rook/queen/king SAN (e.g. "nf3", "qd4") without
        // colliding with b-file pawn moves like "b4" or "bxc3".
        if (!matched && /^[nrqk][a-h1-8x]/.test(targetStripped)) {
          const cap = targetStripped[0].toUpperCase() + targetStripped.slice(1);
          matched = allMoves.find((m) => stripCheck(m.san) === cap);
        }

        if (matched) {
          clearSelection();
          return commitMove(
            matched.from,
            matched.to,
            (matched.promotion as PromoPiece | undefined) ?? 'q',
          );
        }

        return false;
      },
      [
        readOnly,
        isViewingPast,
        isPlay,
        myColor,
        variant,
        canDropFor,
        pockets,
        computeDropTargets,
        submitCandidate,
        submitsToServer,
        isNativeCandidate,
        commitMove,
        chess960Castle,
        makeMove,
      ],
    );

    submitTextMoveRef.current = submitTextMove;

    const handlePocketClick = useCallback(
      (color: 'w' | 'b', piece: PocketPiece) => {
        unlockBoardAudio();
        if (!canDropFor(color)) return;
        const count = pockets?.[color]?.[piece] ?? 0;
        if (count <= 0) return;
        clearAnnotations();
        setPremoveTargets(new Set());
        setQueuedPremove(null);
        setSelectedSquare(null);
        if (selectedDrop === piece) {
          setSelectedDrop(null);
          setValidTargets(new Set());
          return;
        }
        setSelectedDrop(piece);
        setValidTargets(computeDropTargets(piece));
      },
      [canDropFor, pockets, selectedDrop, computeDropTargets, clearAnnotations],
    );

    const attemptQueuePremove = useCallback(
      (from: string, to: string): boolean => {
        if (!canPremoveEffective || !myColor) return false;
        const chess = chessRef.current!;
        const piece = chess.get(from as Square);
        if (!piece || piece.color !== myColor) return false;
        const targets = computePremoveTargets(from, piece.type, myColor, legalityVariant, chess);
        if (!targets.has(to)) return false;
        setQueuedPremove({ from, to });
        setSelectedSquare(null);
        setPremoveTargets(new Set());
        playBoardSound('premove', prefsRef.current.soundEnabled);
        return true;
      },
      [canPremoveEffective, myColor, legalityVariant],
    );

    /* ----- click interaction ----- */

    const handleSquareClick = useCallback(
      (square: string) => {
        unlockBoardAudio();
        if (Date.now() < suppressClickUntilRef.current) return;
        if (selectedOnPointerDownRef.current === square) {
          selectedOnPointerDownRef.current = null;
          return;
        }
        selectedOnPointerDownRef.current = null;

        clearAnnotations();

        if (readOnly || isViewingPast) return;
        const chess = chessRef.current!;

        // 0. Crazyhouse: drop the selected pocket piece onto a valid empty square.
        if (selectedDrop) {
          if (validTargets.has(square)) {
            const dropUci = `${selectedDrop}@${square}`;
            if (VALID_DROP_RE.test(dropUci)) submitCandidate(dropUci);
            return;
          }
          setSelectedDrop(null);
          setValidTargets(new Set());
        }

        // 1. Attempt a normal legal move if a piece is selected and target is valid
        //    (native server variants accept any non-own destination as a candidate).
        if (selectedSquare && (validTargets.has(square) || isNativeCandidate(selectedSquare, square))) {
          attemptLocalMove(selectedSquare, square);
          return;
        }

        // 2. Attempt to queue a premove if a premove origin is selected.
        if (canPremoveEffective && selectedSquare && premoveTargets.has(square)) {
          attemptQueuePremove(selectedSquare, square);
          return;
        }

        // 3. Click the same square — deselect (and cancel queued premove if clicking it).
        if (square === selectedSquare) {
          setSelectedSquare(null);
          setValidTargets(new Set());
          setPremoveTargets(new Set());
          return;
        }

        // 4. Select a piece belonging to side to move (normal turn).
        const piece = chess.get(square as Square);
        if (
          piece &&
          piece.color === chess.turn() &&
          (!isPlay || !myColor || piece.color === myColor)
        ) {
          setQueuedPremove(null);
          setPremoveTargets(new Set());
          setSelectedDrop(null);
          setSelectedSquare(square);
          setValidTargets(computeLegalTargets(square));
          return;
        }

        // 5. During opponent's turn in play mode with premove enabled: select own piece for premove.
        if (
          canPremoveEffective &&
          piece &&
          myColor &&
          piece.color === myColor &&
          chess.turn() !== myColor
        ) {
          setSelectedSquare(square);
          setValidTargets(new Set());
          setPremoveTargets(computePremoveTargets(square, piece.type, myColor, legalityVariant, chess));
          return;
        }

        // 6. Clicked a non-premove / empty / opponent square -> deselect & cancel queued premove.
        setSelectedSquare(null);
        setValidTargets(new Set());
        setPremoveTargets(new Set());
        setQueuedPremove(null);
      },
      [
        clearAnnotations,
        readOnly,
        isViewingPast,
        selectedSquare,
        validTargets,
        premoveTargets,
        canPremoveEffective,
        attemptLocalMove,
        attemptQueuePremove,
        isPlay,
        myColor,
        computeLegalTargets,
        legalityVariant,
        selectedDrop,
        submitCandidate,
        isNativeCandidate,
      ],
    );

    /* ----- coordinate hit-testing for pointer drag-and-drop & right-drag ----- */

    const resolveSquareFromPoint = useCallback(
      (clientX: number, clientY: number, eventTarget: EventTarget | null, bounds?: DOMRect): string | null => {
        const boardEl = boardElRef.current;
        if (boardEl) {
          const rect = bounds ?? boardEl.getBoundingClientRect();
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

        // Fallback for headless/jsdom environments where bounding rects are 0x0.
        if (eventTarget instanceof HTMLElement) {
          const sqEl = eventTarget.closest('[data-square]') as HTMLElement | null;
          if (sqEl?.dataset.square) return sqEl.dataset.square;
        }
        if (typeof document !== 'undefined' && typeof document.elementFromPoint === 'function') {
          const el = document.elementFromPoint(clientX, clientY);
          const sqEl = el?.closest?.('[data-square]') as HTMLElement | null;
          if (sqEl?.dataset.square) return sqEl.dataset.square;
        }
        return null;
      },
      [],
    );

    const toggleHighlight = useCallback((square: string, color: ArrowColorKey) => {
      setHighlights((prev) => {
        const idx = prev.findIndex((h) => h.square === square);
        if (idx >= 0) {
          if (prev[idx].color === color) {
            return [...prev.slice(0, idx), ...prev.slice(idx + 1)];
          }
          const copy = [...prev];
          copy[idx] = { square, color };
          return copy;
        }
        return [...prev, { square, color }];
      });
    }, []);

    const toggleArrow = useCallback((from: string, to: string, color: ArrowColorKey) => {
      setArrows((prev) => {
        const idx = prev.findIndex((a) => a.from === from && a.to === to);
        if (idx >= 0) {
          if (prev[idx].color === color) {
            return [...prev.slice(0, idx), ...prev.slice(idx + 1)];
          }
          const copy = [...prev];
          copy[idx] = { from, to, color };
          return copy;
        }
        return [...prev, { from, to, color }];
      });
    }, []);

    /* ----- smooth FLIP piece-sliding animation ----- */

    const skipNextAnimRef = useRef(false);
    const prevBoardMapRef = useRef<Record<string, string> | null>(null);
    const prevAnimFlippedRef = useRef(flipped);
    const activeAnimCleanupsRef = useRef<Array<() => void>>([]);

    const clearActiveSlideAnimations = useCallback(() => {
      const cleanups = activeAnimCleanupsRef.current;
      if (cleanups.length === 0) return;
      activeAnimCleanupsRef.current = [];
      for (const fn of cleanups) {
        try {
          fn();
        } catch {
          // Ignore cleanup errors on detached nodes.
        }
      }
    }, []);

    useEffect(() => () => clearActiveSlideAnimations(), [clearActiveSlideAnimations]);

    const displayedFen = displayedChess.fen();

    useLayoutEffect(() => {
      const nextMap = snapshotBoardMap(displayedChess);
      const prevMap = prevBoardMapRef.current;
      const prevFlipped = prevAnimFlippedRef.current;
      prevBoardMapRef.current = nextMap;
      prevAnimFlippedRef.current = flipped;

      const skip = skipNextAnimRef.current;
      skipNextAnimRef.current = false;

      clearActiveSlideAnimations();

      if (!prevMap || prevFlipped !== flipped || skip) return;
      if (!prefsRef.current.animatePieces || prefersReducedMotion()) return;

      const boardEl = boardElRef.current;
      if (!boardEl) return;

      const slides = diffSingleMoveSlides(prevMap, nextMap);
      if (slides.length === 0) return;

      const boardRect = boardEl.getBoundingClientRect();
      const usePixelDelta = boardRect.width > 0 && boardRect.height > 0;

      for (const { from, to } of slides) {
        const toPieceEl = boardEl.querySelector(
          `[data-square="${to}"] .scidb-piece`,
        ) as HTMLElement | null;
        if (!toPieceEl) continue;

        let dxCss: string;
        let dyCss: string;
        if (usePixelDelta) {
          const fromSqEl = boardEl.querySelector(`[data-square="${from}"]`) as HTMLElement | null;
          const toSqEl = boardEl.querySelector(`[data-square="${to}"]`) as HTMLElement | null;
          if (!fromSqEl || !toSqEl) continue;
          const fromRect = fromSqEl.getBoundingClientRect();
          const toRect = toSqEl.getBoundingClientRect();
          dxCss = `${(fromRect.left - toRect.left).toFixed(2)}px`;
          dyCss = `${(fromRect.top - toRect.top).toFixed(2)}px`;
        } else {
          const fromGrid = squareToDisplayGrid(from, flipped);
          const toGrid = squareToDisplayGrid(to, flipped);
          if (!fromGrid || !toGrid) continue;
          dxCss = `${(((fromGrid.col - toGrid.col) * 100) / 0.9).toFixed(2)}%`;
          dyCss = `${(((fromGrid.row - toGrid.row) * 100) / 0.9).toFixed(2)}%`;
        }

        toPieceEl.style.setProperty('--cb-slide-x', dxCss);
        toPieceEl.style.setProperty('--cb-slide-y', dyCss);
        toPieceEl.dataset.animating = 'true';
        toPieceEl.classList.remove('scidb-piece-sliding');
        toPieceEl.classList.add('scidb-piece-sliding');

        let cleaned = false;
        let timerId: ReturnType<typeof setTimeout> | null = null;
        const finish = () => {
          if (cleaned) return;
          cleaned = true;
          if (timerId !== null) {
            clearTimeout(timerId);
            timerId = null;
          }
          toPieceEl.removeEventListener('animationend', finish);
          toPieceEl.removeEventListener('animationcancel', finish);
          toPieceEl.classList.remove('scidb-piece-sliding');
          delete toPieceEl.dataset.animating;
          toPieceEl.style.removeProperty('--cb-slide-x');
          toPieceEl.style.removeProperty('--cb-slide-y');
        };

        toPieceEl.addEventListener('animationend', finish, { once: true });
        toPieceEl.addEventListener('animationcancel', finish, { once: true });
        timerId = setTimeout(finish, 200);
        activeAnimCleanupsRef.current.push(finish);
      }
    }, [displayedFen, displayedChess, flipped, clearActiveSlideAnimations]);

    /* ----- global pointermove / pointerup listeners for active drags ----- */

    const finishLeftDrag = useCallback(
      (e: PointerEvent) => {
        const drag = dragCandidateRef.current;
        if (!drag) return;
        try {
          drag.captureEl?.releasePointerCapture?.(drag.pointerId);
        } catch {
          // Ignore if pointer capture wasn't set.
        }
        clearDrag();

        const targetSq = resolveSquareFromPoint(e.clientX, e.clientY, e.target);
        if (drag.moved || (targetSq && targetSq !== drag.from)) {
          suppressClickUntilRef.current = Date.now() + 80;
          selectedOnPointerDownRef.current = null;
          if (targetSq && targetSq !== drag.from) {
            if (drag.isPremove) {
              const queued = attemptQueuePremove(drag.from, targetSq);
              if (!queued) {
                setSelectedSquare(null);
                setPremoveTargets(new Set());
              }
            } else {
              skipNextAnimRef.current = true;
              const moved = attemptLocalMove(drag.from, targetSq);
              if (!moved) {
                skipNextAnimRef.current = false;
                setSelectedSquare(null);
                setValidTargets(new Set());
              }
            }
          }
        }
      },
      [resolveSquareFromPoint, attemptQueuePremove, attemptLocalMove, clearDrag],
    );

    const finishRightDrag = useCallback(
      (e: PointerEvent) => {
        const rd = rightDragRef.current;
        if (!rd) return;
        rightDragRef.current = null;
        try {
          rd.captureEl?.releasePointerCapture?.(rd.pointerId);
        } catch {
          // Ignore if pointer capture wasn't set.
        }
        const toSq = resolveSquareFromPoint(e.clientX, e.clientY, e.target) || rd.from;
        if (toSq === rd.from) {
          toggleHighlight(rd.from, rd.color);
        } else {
          toggleArrow(rd.from, toSq, rd.color);
        }
      },
      [resolveSquareFromPoint, toggleHighlight, toggleArrow],
    );

    useEffect(() => {
      const onPointerMove = (e: PointerEvent) => {
        const drag = dragCandidateRef.current;
        const board = boardElRef.current;
        const ghost = ghostRef.current;
        if (!drag || drag.pointerId !== e.pointerId || !board || !ghost) return;
        if (!drag.moved && Math.hypot(e.clientX - drag.startX, e.clientY - drag.startY) < 3) return;

        // The pointer can move faster than the display refreshes. Translate
        // one composited image without rebuilding the board and move list.
        const rect = board.getBoundingClientRect();
        if (!drag.moved) {
          drag.moved = true;
          ghost.dataset.dragGhost = drag.pieceCode;
          drag.radius = Math.round((rect.width / 8 || 56) * 0.53);
          ghost.style.width = ghost.style.height = drag.radius * 2 + 'px';
          const image = ghost.firstElementChild as HTMLImageElement;
          image.src = getPieceSvgUrl(prefsRef.current.pieceSet, drag.color, drag.pieceType);
          ghost.hidden = false;
          drag.captureEl?.querySelector('.scidb-piece')?.classList.add('dragging-origin');
        }
        ghost.style.transform = `translate3d(${e.clientX - drag.radius}px,${e.clientY - drag.radius}px,0)`;
        const square = resolveSquareFromPoint(e.clientX, e.clientY, e.target, rect);
        if ((hoverRef.current?.dataset.square ?? null) !== square) {
          hoverRef.current?.classList.remove('drag-over');
          hoverRef.current = square ? board.querySelector(`[data-square="${square}"]`) : null;
          hoverRef.current?.classList.add('drag-over');
        }
      };

      const onPointerUp = (e: PointerEvent) => {
        if (rightDragRef.current && rightDragRef.current.pointerId === e.pointerId && (e.button === 2 || e.button === 0)) {
          finishRightDrag(e);
          return;
        }
        if (dragCandidateRef.current && dragCandidateRef.current.pointerId === e.pointerId) {
          finishLeftDrag(e);
        }
      };

      const onPointerCancel = (event: Event) => {
        if ('pointerId' in event && dragCandidateRef.current && event.pointerId !== dragCandidateRef.current.pointerId) return;
        rightDragRef.current = null;
        clearDrag();
      };

      window.addEventListener('pointermove', onPointerMove);
      window.addEventListener('pointerup', onPointerUp);
      window.addEventListener('pointercancel', onPointerCancel);
      window.addEventListener('blur', onPointerCancel);
      return () => {
        window.removeEventListener('pointermove', onPointerMove);
        window.removeEventListener('pointerup', onPointerUp);
        window.removeEventListener('pointercancel', onPointerCancel);
        window.removeEventListener('blur', onPointerCancel);
      };
    }, [resolveSquareFromPoint, finishLeftDrag, finishRightDrag, clearDrag]);

    const handleSquarePointerDown = useCallback(
      (square: string, e: ReactPointerEvent<HTMLDivElement>) => {
        if (dragCandidateRef.current || rightDragRef.current) return;
        unlockBoardAudio();

        // Right-click: cancel queued premove & start highlight/arrow gesture.
        if (e.button === 2) {
          setQueuedPremove(null);
          setSelectedSquare(null);
          setValidTargets(new Set());
          setPremoveTargets(new Set());
          const color = getModifierArrowColor(e);
          const el = e.currentTarget;
          try {
            el.setPointerCapture?.(e.pointerId);
          } catch {
            // Pointer capture unsupported in jsdom.
          }
          rightDragRef.current = { from: square, color, captureEl: el, pointerId: e.pointerId };
          return;
        }

        if (e.button !== 0) return;

        // Left button clears right-click annotations immediately.
        clearAnnotations();

        if (readOnly || isViewingPast) return;

        // If clicking a valid move / premove destination of an already-selected square
        // (including Chess960 own-rook castling!), let click handle the move cleanly.
        if (selectedSquare && (validTargets.has(square) || premoveTargets.has(square))) {
          return;
        }

        const chess = chessRef.current!;
        const piece = chess.get(square as Square);
        if (!piece) return;

        const isNormalTurnPiece =
          piece.color === chess.turn() && (!isPlay || !myColor || piece.color === myColor);
        const isPremovePiece =
          canPremoveEffective && myColor !== undefined && piece.color === myColor && chess.turn() !== myColor;

        if (!isNormalTurnPiece && !isPremovePiece) return;

        const wasAlreadySelected = selectedSquare === square;
        if (!wasAlreadySelected) {
          setSelectedDrop(null);
          selectedOnPointerDownRef.current = square;
          setSelectedSquare(square);
          if (isNormalTurnPiece) {
            setQueuedPremove(null);
            setPremoveTargets(new Set());
            setValidTargets(computeLegalTargets(square));
          } else {
            setValidTargets(new Set());
            setPremoveTargets(computePremoveTargets(square, piece.type, myColor!, legalityVariant, chess));
          }
        }

        const el = e.currentTarget;
        try {
          el.setPointerCapture?.(e.pointerId);
        } catch {
          // Pointer capture unsupported in jsdom.
        }

        dragCandidateRef.current = {
          from: square,
          color: piece.color,
          pieceType: piece.type,
          pieceCode: `${piece.color}${piece.type.toUpperCase()}`,
          isPremove: isPremovePiece,
          startX: e.clientX,
          startY: e.clientY,
          pointerId: e.pointerId,
          moved: false,
          radius: 0,
          captureEl: el,
        };
      },
      [
        clearAnnotations,
        readOnly,
        isViewingPast,
        selectedSquare,
        validTargets,
        premoveTargets,
        isPlay,
        myColor,
        canPremoveEffective,
        computeLegalTargets,
        legalityVariant,
      ],
    );

    /* ----- FEN loading (analysis mode) ----- */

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
        gameHistoryRef.current = [];
        currentPlyRef.current = 0;
        setGameHistory([]);
        setCurrentPly(0);
        setSelectedSquare(null);
        setValidTargets(new Set());
        setPremoveTargets(new Set());
        clearAnnotations();
        syncPosition(newChess.fen());
      } catch (e) {
        window.ScidbWorkspace?.toast(
          'Invalid FEN: ' + (e instanceof Error ? e.message : String(e)),
          'warning',
        );
      }
    }, [fenInput, syncPosition, clearAnnotations]);

    const handleFenKeyDown = useCallback(
      (e: ReactKeyboardEvent<HTMLInputElement>) => {
        if (e.key === 'Enter') handleLoadFen();
      },
      [handleLoadFen],
    );

    const handleFenInputChange = useCallback(
      (e: ChangeEvent<HTMLInputElement>) => setFenInput(e.target.value),
      [],
    );

    const handleToggleZen = useCallback(() => {
      const next = !localZen;
      setLocalZen(next);
      setPref('zenMode', next);
      onZenModeChange?.(next);
    }, [localZen, setPref, onZenModeChange]);

    /* ----- derived visual state for rendering ----- */

    const theme = getBoardTheme(prefs.boardTheme);
    const themeVars = useMemo<CSSProperties>(
      () =>
        ({
          '--cb-light': theme.light,
          '--cb-dark': theme.dark,
          '--cb-coord-light': theme.coordLight,
          '--cb-coord-dark': theme.coordDark,
          '--cb-selected': theme.selected,
          '--cb-last-light': theme.lastMoveLight,
          '--cb-last-dark': theme.lastMoveDark,
          '--cb-legal-dot': theme.legalDot,
          '--cb-legal-ring': theme.legalRing,
          '--cb-premove-light': theme.premoveLight,
          '--cb-premove-dark': theme.premoveDark,
          '--cb-frame-border': theme.frameBorder,
        }) as CSSProperties,
      [theme],
    );

    const board = displayedChess.board();
    const displayRanks = flipped ? [...RANKS].reverse() : RANKS;
    const displayFiles = flipped ? [...FILES].reverse() : FILES;

    // Last-move highlight squares for displayed ply.
    const displayedMove = displayedPly > 0 ? gameHistory[displayedPly - 1] ?? null : null;
    const lastFrom =
      displayedMove && VALID_UCI_RE.test(displayedMove.uci)
        ? displayedMove.uci.slice(0, 2)
        : null;
    const lastTo =
      displayedMove && VALID_UCI_RE.test(displayedMove.uci)
        ? displayedMove.uci.slice(2, 4)
        : displayedMove && VALID_DROP_RE.test(displayedMove.uci)
          ? displayedMove.uci.slice(2, 4)
          : null;

    // King-in-check square.
    let checkSquare: string | null = null;
    if (safeIsCheck(displayedChess)) {
      const turnColor = displayedChess.turn();
      for (let br = 0; br < 8; br++) {
        for (let bc = 0; bc < 8; bc++) {
          const p = board[br][bc];
          if (p && p.type === 'k' && p.color === turnColor) {
            checkSquare = `${FILES[bc]}${8 - br}`;
          }
        }
      }
    }

    // Active review ply overlay (best-move arrow + classification badge).
    const reviewByPly = useMemo(() => {
      const map = new Map<number, ReviewPly>();
      if (!reviewPlies) return map;
      for (const rp of reviewPlies) {
        map.set(rp.ply, rp);
      }
      return map;
    }, [reviewPlies]);

    const activeReviewPly = displayedPly > 0 ? reviewByPly.get(displayedPly) ?? null : null;
    const reviewBadgeSquare =
      activeReviewPly && VALID_UCI_RE.test(activeReviewPly.uci)
        ? activeReviewPly.uci.slice(2, 4)
        : activeReviewPly
          ? lastTo
          : null;
    const reviewBadgeInfo = activeReviewPly ? getReviewBadgeInfo(activeReviewPly.classification) : null;
    const reviewBestMoveUci =
      activeReviewPly?.bestMove && VALID_UCI_RE.test(activeReviewPly.bestMove)
        ? activeReviewPly.bestMove
        : null;

    // Build 64 squares.
    const squares: JSX.Element[] = [];
    for (let r = 0; r < 8; r++) {
      for (let c = 0; c < 8; c++) {
        const rank = displayRanks[r];
        const file = displayFiles[c];
        const square = `${file}${rank}`;
        const boardRow = 8 - rank;
        const boardCol = FILES.indexOf(file);
        const piece = board[boardRow][boardCol];
        const isLight = (boardRow + boardCol) % 2 === 0;
        const isSelected = selectedSquare === square;
        const isValidTarget = validTargets.has(square);
        const isPremoveTarget = premoveTargets.has(square);
        const isLastMove = square === lastFrom || square === lastTo;
        const isPremoveFrom = !isViewingPast && queuedPremove?.from === square;
        const isPremoveTo = !isViewingPast && queuedPremove?.to === square;
        const isInCheck = checkSquare === square;
        const hasPiece = piece !== null && piece !== undefined;
        const pieceCode = hasPiece ? `${piece.color}${piece.type.toUpperCase()}` : '';
        const pieceImgKey = `${prefs.pieceSet}:${pieceCode}`;
        const showReviewBadge = reviewBadgeInfo !== null && reviewBadgeSquare === square;
        const isKothCenter = variant === 'kingOfTheHill' && KOTH_CENTER.has(square);
        const isDropTarget = selectedDrop !== null && isValidTarget;

        squares.push(
          <div
            key={square}
            className={[
              'scidb-square',
              isLight ? 'light' : 'dark',
              hasPiece ? 'has-piece' : '',
              isLastMove ? 'last-move' : '',
              isPremoveFrom ? 'premove-from' : '',
              isPremoveTo ? 'premove-to' : '',
              isSelected ? 'selected' : '',
              isValidTarget ? 'valid-target' : '',
              isValidTarget && hasPiece ? 'valid-capture' : '',
              isPremoveTarget ? 'premove-target' : '',
              isInCheck ? 'in-check' : '',
              isKothCenter ? 'koth-center' : '',
              isDropTarget ? 'drop-target' : '',
            ]
              .filter(Boolean)
              .join(' ')}
            onClick={() => handleSquareClick(square)}
            onPointerDown={(e) => handleSquarePointerDown(square, e)}
            data-square={square}
            data-in-check={isInCheck ? 'true' : undefined}
            data-last-move={isLastMove ? 'true' : undefined}
            data-premove={isPremoveFrom ? 'from' : isPremoveTo ? 'to' : undefined}
            data-koth={isKothCenter ? 'true' : undefined}
          >
            {prefs.showCoordinates && c === 0 && (
              <span className="scidb-coord rank-coord">{rank}</span>
            )}
            {prefs.showCoordinates && r === 7 && (
              <span className="scidb-coord file-coord">{file}</span>
            )}
            {hasPiece && (
              <span
                className={`scidb-piece ${piece.color === 'w' ? 'white' : 'black'}`}
                data-piece={pieceCode}
              >
                {!failedPieces[pieceImgKey] ? (
                  <img
                    className="scidb-piece-img"
                    src={getPieceSvgUrl(prefs.pieceSet, piece.color, piece.type)}
                    alt={`${piece.color === 'w' ? 'White' : 'Black'} ${PIECE_NAME[piece.type]}`}
                    draggable={false}
                    onError={() =>
                      setFailedPieces((prev) => ({ ...prev, [pieceImgKey]: true }))
                    }
                  />
                ) : (
                  <span className="scidb-piece-fallback">{PIECE_GLYPH[piece.type]}</span>
                )}
              </span>
            )}
            {showReviewBadge && reviewBadgeInfo && activeReviewPly && (
              <span
                className={`scidb-review-badge classification-${reviewBadgeInfo.key}`}
                data-review-classification={activeReviewPly.classification}
                title={
                  `${reviewBadgeInfo.label}` +
                  (activeReviewPly.cpLoss != null ? ` (-${activeReviewPly.cpLoss} cp)` : '')
                }
              >
                {reviewBadgeInfo.symbol}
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
        const isActive = i === displayedPly - 1;
        const rp = reviewByPly.get(i + 1);
        const badge = rp ? getReviewBadgeInfo(rp.classification) : null;
        return (
          <span
            key={i}
            className={`move-cell${isActive ? ' active' : ''}`}
            data-ply={i + 1}
            onClick={() => jumpToPly(i + 1)}
          >
            {isWhite && <span className="move-num">{moveNum}.</span>}
            <span className="move-text">{m.san}</span>
            {badge && (badge.key === 'inaccuracy' || badge.key === 'mistake' || badge.key === 'blunder' || badge.key === 'brilliant') && (
              <span className={`move-badge-dot classification-${badge.key}`}>
                {badge.symbol}
              </span>
            )}
          </span>
        );
      });
    };

    /* ----- navigation disabled rules (preserving 100% play-mode test compatibility) ----- */

    const disableBackNav = isPlay ? gameHistory.length === 0 || displayedPly <= 0 : false;
    const disableForwardNav = isPlay
      ? gameHistory.length === 0 || displayedPly >= gameHistory.length
      : false;

    /* ----- SVG overlay elements ----- */

    const bestMovePath = reviewBestMoveUci
      ? buildArrowPolygonPath(
          reviewBestMoveUci.slice(0, 2),
          reviewBestMoveUci.slice(2, 4),
          flipped,
          7,
          18,
          26,
        )
      : null;

    /* ----- variant chrome: Crazyhouse pockets & Three-Check counters ----- */

    const topColor: 'w' | 'b' = flipped ? 'w' : 'b';
    const bottomColor: 'w' | 'b' = flipped ? 'b' : 'w';

    const renderPocket = (color: 'w' | 'b', position: 'top' | 'bottom') => {
      if (!pockets) return null;
      const interactive = canDropFor(color);
      const side = color === 'w' ? 'White' : 'Black';
      return (
        <div
          className={`scidb-pocket scidb-pocket-${position}${interactive ? ' interactive' : ''}`}
          data-pocket-color={color}
          role="group"
          aria-label={`${side} pocket`}
        >
          {POCKET_ORDER.map((p) => {
            const count = Math.max(0, Number(pockets[color]?.[p] ?? 0) || 0);
            const isSel = interactive && selectedDrop === p;
            const pieceType = p.toLowerCase();
            return (
              <button
                key={p}
                type="button"
                className={`scidb-pocket-piece${count === 0 ? ' empty' : ''}${isSel ? ' selected' : ''}`}
                data-pocket-piece={p}
                data-count={count}
                aria-pressed={isSel}
                aria-label={`${side} ${PIECE_NAME[pieceType]} in pocket: ${count}`}
                disabled={!interactive || count === 0}
                onClick={() => handlePocketClick(color, p)}
              >
                <img
                  className="scidb-pocket-img"
                  src={getPieceSvgUrl(prefs.pieceSet, color, pieceType)}
                  alt=""
                  draggable={false}
                />
                {count > 0 && <span className="scidb-pocket-count">{count}</span>}
              </button>
            );
          })}
        </div>
      );
    };

    const threeCheck = variant === 'threeCheck'
      ? { w: Math.max(0, Math.min(3, variantState?.checks?.w ?? 0)), b: Math.max(0, Math.min(3, variantState?.checks?.b ?? 0)) }
      : null;

    const renderCheckBadge = (color: 'w' | 'b') => {
      if (!threeCheck) return null;
      const n = threeCheck[color];
      return (
        <span
          className={`scidb-check-badge${n >= 2 ? ' hot' : ''}`}
          data-check-color={color}
          data-checks={n}
          title={`${color === 'w' ? 'White' : 'Black'} has given ${n} of 3 checks`}
        >
          <span className="scidb-check-side">{color === 'w' ? 'White' : 'Black'}</span>
          <span className="scidb-check-pluses" aria-hidden="true">{n > 0 ? '+'.repeat(n) : '·'}</span>
          <span className="scidb-check-count">Checks: {n}/3</span>
        </span>
      );
    };

    /* ----- render ----- */

    return (
      <div
        className={`scidb-board-section${localZen ? ' zen-mode' : ''}`}
        data-zen-mode={localZen ? 'true' : undefined}
        style={themeVars}
      >
        <div className="scidb-board-wrapper">
          {isPlay && !readOnly && isViewingPast && (
            <div className="scidb-live-banner" role="status">
              <span>
                Viewing move {displayedPly} of {gameHistory.length}
              </span>
              <button
                type="button"
                className="scidb-jump-live-btn"
                onClick={() => jumpToPly(null)}
              >
                Jump to live
              </button>
            </div>
          )}

          {pendingConfirm && !readOnly && (
            <div className="scidb-confirm-bar" role="status">
              <span>Confirm move {pendingConfirm.label}?</span>
              <div className="scidb-confirm-actions">
                <button
                  type="button"
                  className="scidb-confirm-yes"
                  onClick={() => {
                    const { from, to, promotion } = pendingConfirm;
                    setPendingConfirm(null);
                    commitMove(from, to, promotion ?? 'q');
                  }}
                >
                  Confirm
                </button>
                <button
                  type="button"
                  className="scidb-confirm-no"
                  onClick={() => setPendingConfirm(null)}
                >
                  Cancel
                </button>
              </div>
            </div>
          )}

          {threeCheck && (
            <div className="scidb-variant-hud scidb-three-check" data-testid="three-check-hud">
              {renderCheckBadge(topColor)}
              {renderCheckBadge(bottomColor)}
            </div>
          )}

          {renderPocket(topColor, 'top')}

          <div
            className="scidb-board-stage"
            data-variant={variant !== 'standard' ? variant : undefined}
            onContextMenu={(e) => e.preventDefault()}
          >
            <div
              ref={boardElRef}
              className="scidb-board"
              data-readonly={readOnly ? 'true' : undefined}
              data-board-theme={prefs.boardTheme}
              data-piece-set={prefs.pieceSet}
              data-flipped={flipped ? 'true' : 'false'}
              data-animate-pieces={prefs.animatePieces ? 'true' : 'false'}
            >
              {squares}
            </div>

            <svg
              className="scidb-board-overlay"
              viewBox="0 0 800 800"
              aria-hidden="true"
            >
              {highlights.map((h) => {
                const center = squareToSvgCenter(h.square, flipped);
                if (!center) return null;
                return (
                  <circle
                    key={`hl-${h.square}`}
                    cx={center.x}
                    cy={center.y}
                    r={43}
                    fill="none"
                    stroke={ARROW_COLORS[h.color]}
                    strokeWidth={7}
                    opacity={0.82}
                    data-highlight-square={h.square}
                    data-highlight-color={h.color}
                  />
                );
              })}

              {bestMovePath && reviewBestMoveUci && (
                <path
                  d={bestMovePath}
                  fill={REVIEW_BEST_ARROW_COLOR}
                  opacity={0.74}
                  data-review-best-move={reviewBestMoveUci}
                />
              )}

              {arrows.map((a) => {
                const d = buildArrowPolygonPath(a.from, a.to, flipped);
                if (!d) return null;
                return (
                  <path
                    key={`arr-${a.from}-${a.to}`}
                    d={d}
                    fill={ARROW_COLORS[a.color]}
                    opacity={0.82}
                    data-arrow={`${a.from}-${a.to}`}
                    data-arrow-color={a.color}
                  />
                );
              })}
            </svg>
          </div>

          {renderPocket(bottomColor, 'bottom')}
        </div>

        <div className="scidb-controls">
          <button
            type="button"
            className="ctrl-btn"
            title="Start position"
            onClick={goStart}
            disabled={disableBackNav}
          >
            ⏮
          </button>
          <button
            type="button"
            className="ctrl-btn"
            title="Previous move"
            onClick={goPrev}
            disabled={disableBackNav}
          >
            ◀
          </button>
          <button
            type="button"
            className="ctrl-btn"
            title="Next move"
            onClick={goNext}
            disabled={disableForwardNav}
          >
            ▶
          </button>
          <button
            type="button"
            className="ctrl-btn"
            title="Last move"
            onClick={goEnd}
            disabled={disableForwardNav}
          >
            ⏭
          </button>
          <button
            type="button"
            className="ctrl-btn"
            title="Flip board"
            onClick={toggleFlip}
          >
            <Icon name="flip" size={17} />
          </button>
          <BoardPreferencesPopover
            prefs={prefs}
            zenActive={localZen}
            onUpdatePref={setPref}
            onToggleZen={handleToggleZen}
          />
        </div>

        <div className="scidb-notation">
          <div className="scidb-move-list">{renderMoveList()}</div>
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
            <button type="button" className="small-btn" onClick={handleLoadFen}>
              Load FEN
            </button>
          </div>
        )}

        <div ref={ghostRef} className="scidb-drag-ghost" hidden aria-hidden="true">
          <img alt="" draggable={false} />
        </div>

        {pendingPromotion && !readOnly && (
          <PromotionPicker
            color={chessRef.current!.turn()}
            pieceSet={prefs.pieceSet}
            onSelect={(piece) => {
              const { from, to } = pendingPromotion;
              setPendingPromotion(null);
              commitMove(from, to, piece);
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
