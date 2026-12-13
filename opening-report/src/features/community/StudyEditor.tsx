/**
 * StudyEditor — `/studies/:id` collaborative multi-chapter study editor with
 * full recursive variation tree, NAG glyphs, per-node comments, board shapes
 * (arrows & square circles), variation promotion/deletion, and recursive PGN
 * export.
 *
 * Layout: left chapter list (+ Add Chapter modal with name / optional FEN / PGN
 * import), center `<ChessBoard syncGlobalState={false}>` (interactive move entry
 * for the owner, read-only for viewers), right annotation panel (recursive move
 * tree, NAG glyphs, per-node comment, arrows/circles editor, Share Link, Save
 * Chapter, Export Study PGN).
 *
 * Chess legality is decided deterministically by chess.js / `<ChessBoard>`.
 * No Jev or LLM calls are made here.
 */

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Chess, validateFen } from 'chess.js';
import ChessBoard, { type ChessBoardHandle } from '@/features/board/ChessBoard';
import {
  addStudyChapter,
  deleteStudy,
  errorMessage,
  getStudy,
  NAG_GLYPHS,
  nagToNumber,
  normalizeNag,
  patchStudyChapter,
  studyPgnUrl,
  type CommunityPageBaseProps,
  type NagGlyph,
  type StudyChapter,
  type StudyDetail,
  type StudyNode,
} from './communityApi';
import {
  CommunityError,
  CommunityLoading,
  CommunityModal,
  CommunityNotice,
  CommunityPage,
  RouteLink,
  UserLink,
} from './CommunityUi';

export interface StudyEditorProps extends CommunityPageBaseProps {
  studyId: string;
}

export type ShapeBrush = 'green' | 'red' | 'blue' | 'yellow';

export interface StudyShape {
  brush: ShapeBrush;
  orig: string;
  dest?: string;
}

export interface StudyTreeNode {
  id: string;
  ply: number;
  san: string;
  uci: string;
  fen: string;
  nags: NagGlyph[];
  comment: string;
  shapes: StudyShape[];
  variations: StudyTreeNode[][];
}

export interface VarStep {
  anchorIndex: number;
  varIndex: number;
}

/**
 * Active cursor inside the recursive move tree:
 * - `null`: starting position before move 1
 * - `{ linePath, index }`: 0-based `index` inside the line addressed by `linePath`
 */
export type NodeCursor = null | {
  linePath: VarStep[];
  index: number;
};

const MAX_VARIATION_DEPTH = 6;
const MAX_STUDY_NODES = 1500;
const SQUARE_RE = /^[a-h][1-8]$/;

const SHAPE_BRUSH_OPTIONS: ReadonlyArray<{ value: ShapeBrush; label: string; code: string }> = [
  { value: 'green', label: 'Green', code: 'G' },
  { value: 'red', label: 'Red', code: 'R' },
  { value: 'blue', label: 'Blue', code: 'B' },
  { value: 'yellow', label: 'Yellow', code: 'Y' },
];

const SHAPE_BRUSH_TO_CODE: Record<ShapeBrush, string> = {
  green: 'G',
  red: 'R',
  blue: 'B',
  yellow: 'Y',
};

const NAG_TITLES: Record<NagGlyph, string> = {
  '!!': 'Brilliant move',
  '!': 'Good move',
  '!?': 'Interesting move',
  '?!': 'Dubious move',
  '?': 'Mistake',
  '??': 'Blunder',
};

/* ------------------------------------------------------------------ */
/* Pure recursive tree helpers (exported for deterministic unit tests) */
/* ------------------------------------------------------------------ */

let localNodeSeq = 1;
function makeNodeId(): string {
  localNodeSeq += 1;
  return `n_${Date.now().toString(36)}_${localNodeSeq}`;
}

function startPlyFromFen(initialFen: string | null): number {
  if (!initialFen) return 1;
  const parts = initialFen.trim().split(/\s+/);
  const blackFirst = parts[1] === 'b';
  const full = Number(parts[5]);
  const moveNo = Number.isInteger(full) && full > 0 ? full : 1;
  return (moveNo - 1) * 2 + (blackFirst ? 2 : 1);
}

function plyLabel(ply: number): { number: string; pgnNumber: string; black: boolean } {
  const safePly = Math.max(1, ply);
  const moveNo = Math.floor((safePly + 1) / 2);
  const black = safePly % 2 === 0;
  return {
    number: black ? `${moveNo}…` : `${moveNo}.`,
    pgnNumber: black ? `${moveNo}...` : `${moveNo}.`,
    black,
  };
}

function normalizeBrush(raw: unknown): ShapeBrush {
  if (raw === 'red' || raw === 'blue' || raw === 'yellow' || raw === 'green') return raw;
  if (raw === 'paleRed') return 'red';
  if (raw === 'paleBlue') return 'blue';
  return 'green';
}

function normalizeShapes(raw: unknown): StudyShape[] {
  if (!Array.isArray(raw)) return [];
  const out: StudyShape[] = [];
  for (const item of raw) {
    if (!item || typeof item !== 'object') continue;
    const obj = item as Record<string, unknown>;
    const orig = typeof obj.orig === 'string' ? obj.orig.trim().toLowerCase() : '';
    if (!SQUARE_RE.test(orig)) continue;
    const rawDest = typeof obj.dest === 'string' ? obj.dest.trim().toLowerCase() : '';
    const dest = SQUARE_RE.test(rawDest) && rawDest !== orig ? rawDest : undefined;
    const brush = normalizeBrush(obj.brush);
    if (!out.some((s) => s.orig === orig && s.dest === dest && s.brush === brush)) {
      out.push(dest ? { brush, orig, dest } : { brush, orig });
    }
    if (out.length >= 64) break;
  }
  return out;
}

function extractRawField(item: Record<string, unknown>, key: string): unknown {
  if (item[key] !== undefined) return item[key];
  const extra = item.extra;
  if (extra && typeof extra === 'object' && !Array.isArray(extra)) {
    return (extra as Record<string, unknown>)[key];
  }
  return undefined;
}

function parseNags(raw: unknown): NagGlyph[] {
  const list = Array.isArray(raw) ? raw : raw !== undefined ? [raw] : [];
  const out: NagGlyph[] = [];
  for (const entry of list) {
    const g = normalizeNag(entry);
    if (g && !out.includes(g)) out.push(g);
  }
  return out.slice(0, 1);
}

/**
 * Hydrate a chapter's raw/normalized node array into a full recursive
 * `StudyTreeNode[]`, deterministically resolving missing UCI/FEN values with
 * `chess.js` across mainline AND every nested variation.
 */
function hydrateChapterTree(
  initialFen: string | null,
  rawNodes: ReadonlyArray<StudyNode | Record<string, unknown>>,
): StudyTreeNode[] {
  let idCounter = 0;
  const nextId = (rawId: unknown): string => {
    if (typeof rawId === 'string' && rawId.trim()) return rawId.trim().slice(0, 32);
    idCounter += 1;
    return `n${idCounter}`;
  };

  const walk = (startFen: string | null, items: unknown, startPly: number, depth: number): StudyTreeNode[] => {
    if (!Array.isArray(items) || depth > MAX_VARIATION_DEPTH) return [];
    let chess: Chess | null = null;
    try {
      chess = startFen ? new Chess(startFen) : new Chess();
    } catch {
      chess = null;
    }
    const out: StudyTreeNode[] = [];
    for (let i = 0; i < items.length; i += 1) {
      const raw = items[i];
      if (!raw || typeof raw !== 'object') continue;
      const obj = raw as Record<string, unknown>;
      const rawSan = typeof obj.san === 'string' ? obj.san.trim() : typeof obj.move === 'string' ? obj.move.trim() : '';
      if (!rawSan) continue;
      const nodePly = startPly + out.length;
      const fenBefore = chess ? chess.fen() : startFen;
      let resolvedSan = rawSan;
      let resolvedUci = typeof obj.uci === 'string' ? obj.uci : '';
      let resolvedFen = typeof obj.fen === 'string' ? obj.fen : '';

      if (chess) {
        try {
          const mv = chess.move(rawSan);
          if (mv) {
            resolvedSan = mv.san;
            resolvedUci = `${mv.from}${mv.to}${mv.promotion ?? ''}`;
            resolvedFen = chess.fen();
          }
        } catch {
          // Try UCI fallback if SAN did not parse directly.
          if (resolvedUci.length >= 4) {
            try {
              const mv = chess.move({
                from: resolvedUci.slice(0, 2),
                to: resolvedUci.slice(2, 4),
                promotion: resolvedUci[4] as 'q' | 'r' | 'b' | 'n' | undefined,
              });
              if (mv) {
                resolvedSan = mv.san;
                resolvedUci = `${mv.from}${mv.to}${mv.promotion ?? ''}`;
                resolvedFen = chess.fen();
              }
            } catch {
              chess = null;
            }
          } else {
            chess = null;
          }
        }
      }

      const rawVars = extractRawField(obj, 'variations');
      const variations: StudyTreeNode[][] = [];
      if (Array.isArray(rawVars) && depth < MAX_VARIATION_DEPTH) {
        for (const v of rawVars) {
          const sub = walk(fenBefore, v, nodePly, depth + 1);
          if (sub.length > 0) variations.push(sub);
        }
      }

      out.push({
        id: nextId(extractRawField(obj, 'id')),
        ply: nodePly,
        san: resolvedSan,
        uci: resolvedUci,
        fen: resolvedFen,
        nags: parseNags(obj.nags ?? extractRawField(obj, 'glyphs')),
        comment: typeof obj.comment === 'string' ? obj.comment : typeof obj.text === 'string' ? obj.text : '',
        shapes: normalizeShapes(extractRawField(obj, 'shapes')),
        variations,
      });
    }
    return out;
  };

  return walk(initialFen, rawNodes, startPlyFromFen(initialFen), 0);
}

function countTreeNodes(line: StudyTreeNode[]): number {
  let total = 0;
  for (const node of line) {
    total += 1;
    for (const v of node.variations) {
      total += countTreeNodes(v);
    }
  }
  return total;
}

function getLineAtPath(root: StudyTreeNode[], linePath: VarStep[]): StudyTreeNode[] | null {
  let line = root;
  for (const step of linePath) {
    const anchor = line[step.anchorIndex];
    if (!anchor || !anchor.variations[step.varIndex]) return null;
    line = anchor.variations[step.varIndex];
  }
  return line;
}

function getNodeAtCursor(root: StudyTreeNode[], cursor: NodeCursor): StudyTreeNode | null {
  if (!cursor) return null;
  const line = getLineAtPath(root, cursor.linePath);
  return line ? line[cursor.index] ?? null : null;
}

function cursorsEqual(a: NodeCursor, b: NodeCursor): boolean {
  if (a === null || b === null) return a === b;
  if (a.index !== b.index || a.linePath.length !== b.linePath.length) return false;
  return a.linePath.every(
    (s, i) => s.anchorIndex === b.linePath[i].anchorIndex && s.varIndex === b.linePath[i].varIndex,
  );
}

function linePathsEqual(a: VarStep[], b: VarStep[]): boolean {
  if (a.length !== b.length) return false;
  return a.every((s, i) => s.anchorIndex === b[i].anchorIndex && s.varIndex === b[i].varIndex);
}

/** Return an updated copy of `root` where the line at `linePath` is transformed by `updater`. */
function updateLineAtPath(
  root: StudyTreeNode[],
  linePath: VarStep[],
  updater: (line: StudyTreeNode[]) => StudyTreeNode[],
): StudyTreeNode[] {
  if (linePath.length === 0) return updater(root);
  const [head, ...rest] = linePath;
  return root.map((node, idx) => {
    if (idx !== head.anchorIndex) return node;
    return {
      ...node,
      variations: node.variations.map((v, vIdx) =>
        vIdx === head.varIndex ? updateLineAtPath(v, rest, updater) : v,
      ),
    };
  });
}

/** Return an updated copy of `root` where the single node at `cursor` is transformed by `updater`. */
function updateNodeAtCursor(
  root: StudyTreeNode[],
  cursor: Exclude<NodeCursor, null>,
  updater: (node: StudyTreeNode) => StudyTreeNode,
): StudyTreeNode[] {
  return updateLineAtPath(root, cursor.linePath, (line) =>
    line.map((node, idx) => (idx === cursor.index ? updater(node) : node)),
  );
}

/**
 * Compute the full linear branch running through `cursor`:
 * all prefix moves leading up to `cursor`, followed by the rest of `cursor`'s
 * own line (or full mainline when `cursor === null`), together with the exact
 * `NodeCursor` for every ply `0..moves.length` on `<ChessBoard>`.
 */
function buildLinearBranch(
  root: StudyTreeNode[],
  cursor: NodeCursor,
): { moves: StudyTreeNode[]; cursors: NodeCursor[]; targetPly: number } {
  const moves: StudyTreeNode[] = [];
  const cursors: NodeCursor[] = [null];

  if (cursor === null) {
    root.forEach((n, idx) => {
      moves.push(n);
      cursors.push({ linePath: [], index: idx });
    });
    return { moves, cursors, targetPly: 0 };
  }

  let line = root;
  const walkedPath: VarStep[] = [];
  for (const step of cursor.linePath) {
    for (let i = 0; i < step.anchorIndex && i < line.length; i += 1) {
      moves.push(line[i]);
      cursors.push({ linePath: walkedPath.slice(), index: i });
    }
    const anchor = line[step.anchorIndex];
    if (!anchor || !anchor.variations[step.varIndex]) {
      return { moves, cursors, targetPly: moves.length };
    }
    walkedPath.push(step);
    line = anchor.variations[step.varIndex];
  }

  const targetPly = moves.length + Math.min(cursor.index + 1, line.length);
  for (let i = 0; i < line.length; i += 1) {
    moves.push(line[i]);
    cursors.push({ linePath: walkedPath.slice(), index: i });
  }
  return { moves, cursors, targetPly };
}

/**
 * Insert or advance a move played from `cursor`.
 * - If at the end of the current line: appends the move.
 * - If the next move already matches: advances cursor without mutating tree.
 * - If an existing variation on the next move starts with this move: enters it.
 * - Otherwise: creates a new sub-variation on `nextNode.variations`.
 */
function applyMoveToTree(
  root: StudyTreeNode[],
  cursor: NodeCursor,
  move: { san: string; uci: string; fen: string },
  initialFen: string | null,
): { tree: StudyTreeNode[]; cursor: NodeCursor; blockedReason?: string } {
  const targetLinePath = cursor ? cursor.linePath : [];
  const nextIndex = cursor ? cursor.index + 1 : 0;
  const line = getLineAtPath(root, targetLinePath);
  if (!line) return { tree: root, cursor };

  const expectedPly =
    nextIndex > 0 && line[nextIndex - 1]
      ? line[nextIndex - 1].ply + 1
      : cursor === null
        ? startPlyFromFen(initialFen)
        : line[0]?.ply ?? startPlyFromFen(initialFen);

  const newNode: StudyTreeNode = {
    id: makeNodeId(),
    ply: expectedPly,
    san: move.san,
    uci: move.uci,
    fen: move.fen,
    nags: [],
    comment: '',
    shapes: [],
    variations: [],
  };

  // End of line -> append directly.
  if (nextIndex >= line.length) {
    if (countTreeNodes(root) >= MAX_STUDY_NODES) {
      return { tree: root, cursor, blockedReason: `Chapter limit reached (${MAX_STUDY_NODES} moves).` };
    }
    const nextTree = updateLineAtPath(root, targetLinePath, (l) => [...l, newNode]);
    return { tree: nextTree, cursor: { linePath: targetLinePath, index: nextIndex } };
  }

  const existingNext = line[nextIndex];
  // Matches existing continuation -> simply advance!
  if (
    (existingNext.uci && existingNext.uci === move.uci) ||
    existingNext.san === move.san
  ) {
    return { tree: root, cursor: { linePath: targetLinePath, index: nextIndex } };
  }

  // Matches an existing sub-variation's opening move -> enter that variation!
  const matchVarIdx = existingNext.variations.findIndex(
    (v) => v[0] && ((v[0].uci && v[0].uci === move.uci) || v[0].san === move.san),
  );
  if (matchVarIdx >= 0) {
    return {
      tree: root,
      cursor: {
        linePath: [...targetLinePath, { anchorIndex: nextIndex, varIndex: matchVarIdx }],
        index: 0,
      },
    };
  }

  // Create a brand-new sub-variation on `existingNext.variations`.
  if (targetLinePath.length >= MAX_VARIATION_DEPTH) {
    return {
      tree: root,
      cursor,
      blockedReason: `Maximum variation nesting depth (${MAX_VARIATION_DEPTH}) reached.`,
    };
  }
  if (countTreeNodes(root) >= MAX_STUDY_NODES) {
    return { tree: root, cursor, blockedReason: `Chapter limit reached (${MAX_STUDY_NODES} moves).` };
  }

  const newVarIndex = existingNext.variations.length;
  const nextTree = updateLineAtPath(root, targetLinePath, (l) =>
    l.map((n, idx) =>
      idx === nextIndex
        ? { ...n, variations: [...n.variations, [{ ...newNode, ply: existingNext.ply }]] }
        : n,
    ),
  );
  return {
    tree: nextTree,
    cursor: {
      linePath: [...targetLinePath, { anchorIndex: nextIndex, varIndex: newVarIndex }],
      index: 0,
    },
  };
}

/**
 * Promote the variation at `varLinePath` all the way to the root mainline,
 * folding from innermost to outermost so zero moves or sibling variations are lost.
 */
function promoteVariationToMainline(
  root: StudyTreeNode[],
  varLinePath: VarStep[],
): { tree: StudyTreeNode[]; cursor: NodeCursor } {
  if (varLinePath.length === 0) return { tree: root, cursor: root.length ? { linePath: [], index: 0 } : null };

  let tree = root;
  let promotedIndex = 0;

  for (let depth = varLinePath.length - 1; depth >= 0; depth -= 1) {
    const parentPath = varLinePath.slice(0, depth);
    const { anchorIndex, varIndex } = varLinePath[depth];
    promotedIndex = anchorIndex;
    tree = updateLineAtPath(tree, parentPath, (parentLine) => {
      const anchor = parentLine[anchorIndex];
      if (!anchor || !anchor.variations[varIndex]) return parentLine;
      const chosen = anchor.variations[varIndex];
      if (chosen.length === 0) return parentLine;
      const otherVars = anchor.variations.filter((_, i) => i !== varIndex);
      const oldTail: StudyTreeNode[] = [
        { ...anchor, variations: [] },
        ...parentLine.slice(anchorIndex + 1),
      ];
      const [chosenHead, ...chosenRest] = chosen;
      const promotedHead: StudyTreeNode = {
        ...chosenHead,
        variations: [oldTail, ...otherVars, ...chosenHead.variations],
      };
      return [...parentLine.slice(0, anchorIndex), promotedHead, ...chosenRest];
    });
  }

  return { tree, cursor: { linePath: [], index: promotedIndex } };
}

/** Delete the variation at `varLinePath` and adjust `cursor` cleanly if affected. */
function deleteVariationAtPath(
  root: StudyTreeNode[],
  varLinePath: VarStep[],
  cursor: NodeCursor,
): { tree: StudyTreeNode[]; cursor: NodeCursor } {
  if (varLinePath.length === 0) return { tree: root, cursor };
  const parentPath = varLinePath.slice(0, -1);
  const { anchorIndex, varIndex } = varLinePath[varLinePath.length - 1];

  const tree = updateLineAtPath(root, parentPath, (parentLine) =>
    parentLine.map((node, idx) =>
      idx === anchorIndex
        ? { ...node, variations: node.variations.filter((_, vIdx) => vIdx !== varIndex) }
        : node,
    ),
  );

  let nextCursor = cursor;
  if (cursor && cursor.linePath.length >= varLinePath.length) {
    const sameParent = linePathsEqual(cursor.linePath.slice(0, parentPath.length), parentPath);
    const stepAtDepth = cursor.linePath[parentPath.length];
    if (sameParent && stepAtDepth && stepAtDepth.anchorIndex === anchorIndex) {
      if (stepAtDepth.varIndex === varIndex) {
        // Cursor was inside the deleted variation -> move to the anchor move in the parent line.
        nextCursor = { linePath: parentPath, index: anchorIndex };
      } else if (stepAtDepth.varIndex > varIndex) {
        // Shift later sibling variation index down by 1.
        const adjusted = cursor.linePath.map((s, i) =>
          i === parentPath.length ? { ...s, varIndex: s.varIndex - 1 } : s,
        );
        nextCursor = { linePath: adjusted, index: cursor.index };
      }
    }
  }

  return { tree, cursor: nextCursor };
}

function shapesEqual(a: StudyShape[], b: StudyShape[]): boolean {
  if (a.length !== b.length) return false;
  return a.every((s, i) => s.brush === b[i].brush && s.orig === b[i].orig && (s.dest ?? '') === (b[i].dest ?? ''));
}

function treesEqual(a: StudyTreeNode[], b: StudyTreeNode[]): boolean {
  if (a.length !== b.length) return false;
  return a.every(
    (n, i) =>
      n.san === b[i].san &&
      n.comment === b[i].comment &&
      n.nags.join(',') === b[i].nags.join(',') &&
      shapesEqual(n.shapes, b[i].shapes) &&
      n.variations.length === b[i].variations.length &&
      n.variations.every((v, vIdx) => treesEqual(v, b[i].variations[vIdx])),
  );
}

/** Serialize recursive tree nodes into backend `PATCH /chapters/{id}` format. */
function serializeTreeNodes(nodes: StudyTreeNode[]): Record<string, unknown>[] {
  return nodes.map((n) => ({
    id: n.id,
    ply: n.ply,
    san: n.san,
    uci: n.uci,
    fen: n.fen,
    nags: n.nags.map(nagToNumber),
    comment: n.comment,
    shapes: n.shapes.map((s) =>
      s.dest ? { brush: s.brush, orig: s.orig, dest: s.dest } : { brush: s.brush, orig: s.orig },
    ),
    variations: n.variations.map((v) => serializeTreeNodes(v)),
  }));
}

function formatPgnComment(comment: string, shapes: StudyShape[]): string {
  const parts: string[] = [];
  const csl = shapes
    .filter((s) => !s.dest)
    .map((s) => `${SHAPE_BRUSH_TO_CODE[s.brush] ?? 'G'}${s.orig}`);
  const cal = shapes
    .filter((s) => Boolean(s.dest))
    .map((s) => `${SHAPE_BRUSH_TO_CODE[s.brush] ?? 'G'}${s.orig}${s.dest}`);
  if (csl.length > 0) parts.push(`[%csl ${csl.join(',')}]`);
  if (cal.length > 0) parts.push(`[%cal ${cal.join(',')}]`);
  const cleanComment = comment.replace(/\{/g, '(').replace(/\}/g, ')').trim();
  if (cleanComment) parts.push(cleanComment);
  return parts.join(' ');
}

/** Build valid recursive PGN (with `( ... )`, `$n`, `{comment}`, `[%cal]`/`[%csl]`). */
function buildRecursiveChapterPgn(
  chapter: Pick<StudyChapter, 'name' | 'initialFen'>,
  nodes: StudyTreeNode[],
  studyName = '',
): string {
  const esc = (s: string) => s.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
  const headers = [
    `[Event "${esc(studyName || 'Chesswiz Study')}"]`,
    `[Site "Chesswiz"]`,
    `[White "?"]`,
    `[Black "?"]`,
    `[Result "*"]`,
    `[Annotator "Chesswiz Study"]`,
    `[ChapterName "${esc(chapter.name)}"]`,
  ];
  if (chapter.initialFen) {
    headers.push(`[SetUp "1"]`, `[FEN "${esc(chapter.initialFen)}"]`);
  }

  const tokens: string[] = [];
  const emitLine = (line: StudyTreeNode[]) => {
    let needNumber = true;
    for (const node of line) {
      const lbl = plyLabel(node.ply);
      if (!lbl.black) {
        tokens.push(lbl.pgnNumber);
      } else if (needNumber) {
        tokens.push(lbl.pgnNumber);
      }
      tokens.push(node.san);
      for (const g of node.nags) {
        tokens.push(`$${nagToNumber(g)}`);
      }
      const commentBody = formatPgnComment(node.comment, node.shapes);
      needNumber = false;
      if (commentBody) {
        tokens.push(`{${commentBody}}`);
        needNumber = true;
      }
      for (const variation of node.variations) {
        if (variation.length === 0) continue;
        tokens.push('(');
        emitLine(variation);
        tokens.push(')');
        needNumber = true;
      }
    }
  };

  emitLine(nodes);
  tokens.push('*');
  return `${headers.join('\n')}\n\n${tokens.join(' ')}\n`;
}

/* ------------------------------------------------------------------ */
/* StudyEditor component                                               */
/* ------------------------------------------------------------------ */

export function StudyEditor({ studyId, currentUser, onNavigate, onOpenAuth }: StudyEditorProps) {
  const [study, setStudy] = useState<StudyDetail | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [activeChapterId, setActiveChapterId] = useState<string | null>(null);
  const [drafts, setDrafts] = useState<Record<string, StudyTreeNode[]>>({});
  const [nameDrafts, setNameDrafts] = useState<Record<string, string>>({});
  const [cursor, setCursor] = useState<NodeCursor>(null);
  const [saving, setSaving] = useState(false);
  const [addOpen, setAddOpen] = useState(false);
  const [shareUrl, setShareUrl] = useState<string | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [boardNonce, setBoardNonce] = useState(0);

  // Shape helper inputs
  const [shapeBrush, setShapeBrush] = useState<ShapeBrush>('green');
  const [shapeOrig, setShapeOrig] = useState('');
  const [shapeDest, setShapeDest] = useState('');

  const boardApiRef = useRef<ChessBoardHandle | null>(null);
  const loadedBoardKeyRef = useRef<string | null>(null);
  const boardCursorsRef = useRef<NodeCursor[]>([null]);
  const boardMovesRef = useRef<StudyTreeNode[]>([]);
  const isSyncingBoardRef = useRef(false);
  const rightClickOriginRef = useRef<{ square: string; brush: ShapeBrush } | null>(null);

  const load = useCallback(
    async (preferChapterId?: string | null, signal?: AbortSignal) => {
      try {
        const detail = await getStudy(studyId, signal);
        if (signal?.aborted) return;
        setStudy(detail);
        setError(null);
        setActiveChapterId((current) => {
          const wanted = preferChapterId ?? current;
          if (wanted && detail.chapters.some((c) => c.id === wanted)) return wanted;
          return detail.chapters[0]?.id ?? null;
        });
      } catch (e) {
        if (signal?.aborted) return;
        setError(errorMessage(e));
        setStudy((s) => s);
      }
    },
    [studyId],
  );

  useEffect(() => {
    const ctrl = new AbortController();
    void load(null, ctrl.signal);
    return () => ctrl.abort();
  }, [load]);

  const isOwner = useMemo(() => {
    if (!study || !currentUser) return false;
    if (study.isOwner !== null) return study.isOwner;
    return (
      (Boolean(study.ownerId) && study.ownerId === currentUser.id) ||
      (Boolean(study.ownerUsername) && study.ownerUsername.toLowerCase() === currentUser.username.toLowerCase())
    );
  }, [study, currentUser]);

  const chapter: StudyChapter | null = useMemo(
    () => study?.chapters.find((c) => c.id === activeChapterId) ?? null,
    [study, activeChapterId],
  );

  const savedTree = useMemo(
    () => (chapter ? hydrateChapterTree(chapter.initialFen, chapter.nodes) : []),
    [chapter],
  );
  const tree = chapter ? drafts[chapter.id] ?? savedTree : [];
  const chapterName = chapter ? nameDrafts[chapter.id] ?? chapter.name : '';
  const dirty = Boolean(chapter) && (!treesEqual(tree, savedTree) || chapterName !== chapter!.name);
  const boardKey = chapter ? `${chapter.id}:${boardNonce}` : 'none';

  const treeRef = useRef(tree);
  treeRef.current = tree;
  const cursorRef = useRef<NodeCursor>(cursor);
  cursorRef.current = cursor;

  /** Synchronize `<ChessBoard>` history in-place to the linear branch through `targetCursor`. */
  const syncBoardToCursor = useCallback((nextTree: StudyTreeNode[], targetCursor: NodeCursor) => {
    const api = boardApiRef.current;
    const { moves, cursors, targetPly } = buildLinearBranch(nextTree, targetCursor);
    if (!api) {
      boardMovesRef.current = moves;
      boardCursorsRef.current = cursors;
      return;
    }

    const currentBoardMoves = boardMovesRef.current;
    let commonLen = 0;
    while (
      commonLen < currentBoardMoves.length &&
      commonLen < moves.length &&
      currentBoardMoves[commonLen].uci === moves[commonLen].uci &&
      currentBoardMoves[commonLen].san === moves[commonLen].san
    ) {
      commonLen += 1;
    }

    isSyncingBoardRef.current = true;
    try {
      if (commonLen === moves.length && currentBoardMoves.length > moves.length) {
        api.jumpToPly(currentBoardMoves.length);
        for (let i = currentBoardMoves.length; i > moves.length; i -= 1) {
          api.rollbackLastMove();
        }
        api.jumpToPly(targetPly);
      } else if (commonLen < moves.length) {
        api.jumpToPly(commonLen);
        for (let i = commonLen; i < moves.length; i += 1) {
          const n = moves[i];
          if (!n.uci || !api.applyExternalMove(n.uci, n.fen || undefined, n.san)) break;
        }
        api.jumpToPly(targetPly);
      } else {
        api.jumpToPly(targetPly);
      }
      boardMovesRef.current = moves;
      boardCursorsRef.current = cursors;
    } finally {
      isSyncingBoardRef.current = false;
    }
  }, []);

  // Reset active cursor to the end of the mainline when switching/remounting a chapter.
  useEffect(() => {
    const initialCursor: NodeCursor =
      treeRef.current.length > 0 ? { linePath: [], index: treeRef.current.length - 1 } : null;
    setCursor(initialCursor);
    cursorRef.current = initialCursor;
  }, [boardKey]);

  const chapterOrientation = chapter?.orientation ?? 'white';

  const handleBoardReady = useCallback(
    (api: ChessBoardHandle) => {
      boardApiRef.current = api;
      if (loadedBoardKeyRef.current === boardKey) return;
      loadedBoardKeyRef.current = boardKey;
      isSyncingBoardRef.current = true;
      try {
        if (chapterOrientation === 'black') {
          api.toggleFlip();
        }
        const root = treeRef.current;
        const loaded: StudyTreeNode[] = [];
        const cursors: NodeCursor[] = [null];
        for (let i = 0; i < root.length; i += 1) {
          const node = root[i];
          if (!node.uci || !api.applyExternalMove(node.uci, node.fen || undefined, node.san)) break;
          loaded.push(node);
          cursors.push({ linePath: [], index: i });
        }
        boardMovesRef.current = loaded;
        boardCursorsRef.current = cursors;
      } finally {
        isSyncingBoardRef.current = false;
      }
    },
    [boardKey, chapterOrientation],
  );

  const setDraftTree = useCallback(
    (nextTree: StudyTreeNode[]) => {
      if (!chapter) return;
      const id = chapter.id;
      treeRef.current = nextTree;
      setDrafts((d) => ({ ...d, [id]: nextTree }));
    },
    [chapter],
  );

  const updateDraft = useCallback(
    (updater: (prev: StudyTreeNode[]) => StudyTreeNode[]) => {
      if (!chapter) return;
      const id = chapter.id;
      setDrafts((d) => {
        const nextTree = updater(d[id] ?? treeRef.current);
        treeRef.current = nextTree;
        return { ...d, [id]: nextTree };
      });
    },
    [chapter],
  );

  const handlePlayMove = useCallback(() => {
    const api = boardApiRef.current;
    if (!api || !isOwner || !chapter) return;
    const moves = api.getMoves();
    const last = moves[moves.length - 1];
    if (!last) return;

    // Reflect what the board currently holds after the user's move.
    const currentTree = treeRef.current;
    const currentCursor = cursorRef.current;
    const result = applyMoveToTree(
      currentTree,
      currentCursor,
      { san: last.san, uci: last.uci, fen: last.fen },
      chapter.initialFen,
    );

    if (result.blockedReason) {
      setNotice(result.blockedReason);
      // Roll board back to prior state.
      boardMovesRef.current = moves.map((m, idx) => ({
        id: `tmp_${idx}`,
        ply: idx + 1,
        san: m.san,
        uci: m.uci,
        fen: m.fen,
        nags: [],
        comment: '',
        shapes: [],
        variations: [],
      }));
      syncBoardToCursor(currentTree, currentCursor);
      return;
    }

    if (result.tree !== currentTree) {
      setDraftTree(result.tree);
    }
    cursorRef.current = result.cursor;
    setCursor(result.cursor);

    // Update our record of what is currently on `<ChessBoard>`, and if the entered
    // branch already has continuation moves after `result.cursor`, append them so
    // ArrowRight / forward stepping works seamlessly.
    const branch = buildLinearBranch(result.tree, result.cursor);
    boardMovesRef.current = branch.moves.slice(0, moves.length);
    boardCursorsRef.current = branch.cursors.slice(0, moves.length + 1);
    if (branch.moves.length > moves.length) {
      syncBoardToCursor(result.tree, result.cursor);
    }
  }, [chapter, isOwner, setDraftTree, syncBoardToCursor]);

  const handleViewPlyChange = useCallback((ply: number | null) => {
    if (isSyncingBoardRef.current) return;
    const cursors = boardCursorsRef.current;
    const resolvedPly = ply === null ? cursors.length - 1 : Math.max(0, Math.min(ply, cursors.length - 1));
    const nextCursor = cursors[resolvedPly] ?? null;
    cursorRef.current = nextCursor;
    setCursor(nextCursor);
  }, []);

  const selectCursor = useCallback(
    (targetCursor: NodeCursor) => {
      cursorRef.current = targetCursor;
      setCursor(targetCursor);
      syncBoardToCursor(treeRef.current, targetCursor);
    },
    [syncBoardToCursor],
  );

  const selectedNode = getNodeAtCursor(tree, cursor);

  const toggleNag = (glyph: NagGlyph) => {
    if (!cursor || !selectedNode) return;
    const target = cursor;
    updateDraft((prev) =>
      updateNodeAtCursor(prev, target, (n) => ({
        ...n,
        nags: n.nags.includes(glyph) ? [] : [glyph],
      })),
    );
  };

  const setComment = (text: string) => {
    if (!cursor || !selectedNode) return;
    const target = cursor;
    updateDraft((prev) =>
      updateNodeAtCursor(prev, target, (n) => ({ ...n, comment: text.slice(0, 2000) })),
    );
  };

  const toggleShapeOnSelected = useCallback(
    (shape: StudyShape) => {
      const target = cursorRef.current;
      if (!target || !isOwner) return;
      updateDraft((prev) =>
        updateNodeAtCursor(prev, target, (n) => {
          const exists = n.shapes.some(
            (s) => s.orig === shape.orig && (s.dest ?? '') === (shape.dest ?? '') && s.brush === shape.brush,
          );
          if (exists) {
            return {
              ...n,
              shapes: n.shapes.filter(
                (s) => !(s.orig === shape.orig && (s.dest ?? '') === (shape.dest ?? '') && s.brush === shape.brush),
              ),
            };
          }
          if (n.shapes.length >= 64) return n;
          return { ...n, shapes: [...n.shapes, shape] };
        }),
      );
    },
    [isOwner, updateDraft],
  );

  const handleAddShape = () => {
    if (!cursor || !selectedNode || !isOwner) return;
    const orig = shapeOrig.trim().toLowerCase();
    const dest = shapeDest.trim().toLowerCase();
    if (!SQUARE_RE.test(orig)) {
      setError('Enter a valid starting square (a1–h8) for the shape.');
      return;
    }
    if (dest && !SQUARE_RE.test(dest)) {
      setError('Enter a valid destination square (a1–h8), or leave blank for a circle.');
      return;
    }
    setError(null);
    const shape: StudyShape = dest && dest !== orig ? { brush: shapeBrush, orig, dest } : { brush: shapeBrush, orig };
    toggleShapeOnSelected(shape);
    setShapeOrig('');
    setShapeDest('');
  };

  const removeShape = (index: number) => {
    if (!cursor || !selectedNode || !isOwner) return;
    const target = cursor;
    updateDraft((prev) =>
      updateNodeAtCursor(prev, target, (n) => ({
        ...n,
        shapes: n.shapes.filter((_, i) => i !== index),
      })),
    );
  };

  const handlePromoteVariation = (varLinePath: VarStep[]) => {
    if (!isOwner) return;
    const { tree: nextTree, cursor: nextCursor } = promoteVariationToMainline(treeRef.current, varLinePath);
    setDraftTree(nextTree);
    cursorRef.current = nextCursor;
    setCursor(nextCursor);
    syncBoardToCursor(nextTree, nextCursor);
    setNotice('Variation promoted to mainline.');
  };

  const handleDeleteVariation = (varLinePath: VarStep[]) => {
    if (!isOwner) return;
    const { tree: nextTree, cursor: nextCursor } = deleteVariationAtPath(
      treeRef.current,
      varLinePath,
      cursorRef.current,
    );
    setDraftTree(nextTree);
    cursorRef.current = nextCursor;
    setCursor(nextCursor);
    syncBoardToCursor(nextTree, nextCursor);
  };

  // Capture right-click square circles / arrows drawn on the board when editing a selected move.
  const handleBoardPointerDown = (e: React.PointerEvent<HTMLElement>) => {
    if (e.button !== 2 || !isOwner || !cursorRef.current) return;
    const target = e.target as HTMLElement | null;
    const sq = target?.closest?.('[data-square]')?.getAttribute('data-square') ?? '';
    if (!SQUARE_RE.test(sq)) return;
    const brush: ShapeBrush =
      e.shiftKey && e.altKey ? 'yellow' : e.shiftKey ? 'red' : e.altKey ? 'blue' : 'green';
    rightClickOriginRef.current = { square: sq, brush };
  };

  const handleBoardPointerUp = (e: React.PointerEvent<HTMLElement>) => {
    const start = rightClickOriginRef.current;
    rightClickOriginRef.current = null;
    if (!start || !isOwner || !cursorRef.current) return;
    const target = e.target as HTMLElement | null;
    const sq = target?.closest?.('[data-square]')?.getAttribute('data-square') ?? '';
    if (!SQUARE_RE.test(sq)) return;
    const shape: StudyShape =
      sq !== start.square ? { brush: start.brush, orig: start.square, dest: sq } : { brush: start.brush, orig: start.square };
    toggleShapeOnSelected(shape);
  };

  const saveChapter = async () => {
    if (!study || !chapter) return;
    setSaving(true);
    setError(null);
    setNotice(null);
    try {
      const name = chapterName.trim() || chapter.name;
      await patchStudyChapter(study.id, chapter.id, {
        name,
        orientation: chapter.orientation,
        nodes: serializeTreeNodes(tree),
        pgn: buildRecursiveChapterPgn({ name, initialFen: chapter.initialFen }, tree, study.name),
      });
      const id = chapter.id;
      await load(id);
      setDrafts((d) => {
        const next = { ...d };
        delete next[id];
        return next;
      });
      setNameDrafts((d) => {
        const next = { ...d };
        delete next[id];
        return next;
      });
      setNotice('Chapter saved.');
    } catch (e) {
      setError(`Could not save chapter: ${errorMessage(e)}`);
    } finally {
      setSaving(false);
    }
  };

  const discardChanges = () => {
    if (!chapter) return;
    const id = chapter.id;
    setDrafts((d) => {
      const next = { ...d };
      delete next[id];
      return next;
    });
    setNameDrafts((d) => {
      const next = { ...d };
      delete next[id];
      return next;
    });
    loadedBoardKeyRef.current = null;
    setBoardNonce((n) => n + 1);
  };

  const copyShareLink = async () => {
    const origin = typeof window !== 'undefined' ? window.location.origin : '';
    const url = `${origin}/studies/${encodeURIComponent(studyId)}`;
    setShareUrl(url);
    try {
      await navigator.clipboard?.writeText(url);
      setNotice('Share link copied to clipboard.');
    } catch {
      setNotice('Copy the share link below.');
    }
  };

  const handleDelete = async () => {
    if (!study) return;
    try {
      await deleteStudy(study.id);
      onNavigate('/studies');
    } catch (e) {
      setError(`Could not delete study: ${errorMessage(e)}`);
      setConfirmDelete(false);
    }
  };

  /** Recursive renderer for the mainline and any nested variation branches. */
  const renderLine = (line: StudyTreeNode[], linePath: VarStep[], depth: number) => {
    let forceNumber = true;
    return line.map((node, idx) => {
      const lbl = plyLabel(node.ply);
      const showNumber = !lbl.black || forceNumber || idx === 0;
      const nodeCursor: Exclude<NodeCursor, null> = { linePath, index: idx };
      const isActive = cursorsEqual(cursor, nodeCursor);
      const hasVariations = node.variations.length > 0;
      const hasComment = Boolean(node.comment.trim());
      forceNumber = hasComment || hasVariations;

      return (
        <span
          key={`${linePath.map((s) => `${s.anchorIndex}-${s.varIndex}`).join('_')}_${idx}_${node.id}`}
          className={`study-move-item ${hasVariations ? 'has-variations' : ''}`}
          role={depth === 0 ? 'listitem' : undefined}
        >
          {showNumber && <span className="study-move-no">{lbl.number}</span>}
          <button
            type="button"
            className={`study-move ${isActive ? 'active' : ''}`}
            data-ply={depth === 0 ? node.ply : undefined}
            data-var-ply={depth > 0 ? node.ply : undefined}
            data-node-id={node.id}
            data-variation={depth > 0 ? 'true' : undefined}
            aria-current={isActive ? 'step' : undefined}
            onClick={() => selectCursor(nodeCursor)}
          >
            {node.san}
            {node.nags.length > 0 && <span className="study-nag">{node.nags.join('')}</span>}
            {node.shapes.length > 0 && (
              <span className="study-shape-dot" title={`${node.shapes.length} shape(s)`} aria-hidden="true">
                ↗
              </span>
            )}
          </button>
          {hasComment && <span className="study-move-comment">{node.comment}</span>}
          {hasVariations && (
            <div className="study-variations" data-testid={`variations-at-${node.id}`}>
              {node.variations.map((varNodes, varIdx) => {
                const varPath: VarStep[] = [...linePath, { anchorIndex: idx, varIndex: varIdx }];
                const firstSan = varNodes[0]?.san ?? 'line';
                return (
                  <div
                    key={`${node.id}-var-${varIdx}-${firstSan}`}
                    className="study-variation-line"
                    data-variation-depth={depth + 1}
                  >
                    <span className="study-var-paren" aria-hidden="true">
                      (
                    </span>
                    <span className="study-var-moves">{renderLine(varNodes, varPath, depth + 1)}</span>
                    <span className="study-var-paren" aria-hidden="true">
                      )
                    </span>
                    {isOwner && (
                      <span className="study-var-actions">
                        <button
                          type="button"
                          className="study-var-btn"
                          title="Promote variation to mainline"
                          aria-label={`Promote variation ${firstSan} to mainline`}
                          onClick={() => handlePromoteVariation(varPath)}
                        >
                          ↑
                        </button>
                        <button
                          type="button"
                          className="study-var-btn study-var-del"
                          title="Delete variation"
                          aria-label={`Delete variation ${firstSan}`}
                          onClick={() => handleDeleteVariation(varPath)}
                        >
                          ×
                        </button>
                      </span>
                    )}
                  </div>
                );
              })}
            </div>
          )}
        </span>
      );
    });
  };

  if (!study) {
    return (
      <CommunityPage testId="study-editor" title="Study" wide>
        {error ? (
          <>
            <CommunityError message={error} onRetry={() => void load()} />
            <p>
              <RouteLink to="/studies" onNavigate={onNavigate}>
                ← Back to studies
              </RouteLink>
            </p>
          </>
        ) : (
          <CommunityLoading label="Loading study…" />
        )}
      </CommunityPage>
    );
  }

  const pgnFilename = `${(study.name || 'study').replace(/[^A-Za-z0-9_-]+/g, '_').slice(0, 60) || 'study'}.pgn`;

  return (
    <CommunityPage
      testId="study-editor"
      wide
      title={study.name}
      subtitle={
        <>
          <RouteLink to="/studies" onNavigate={onNavigate}>
            Studies
          </RouteLink>{' '}
          · by <UserLink username={study.ownerUsername} onNavigate={onNavigate} />
          {study.visibility !== 'public' && <span className={`cm-pill cm-pill-${study.visibility}`}>{study.visibility}</span>}
          {study.description && <span className="cm-study-desc"> — {study.description}</span>}
        </>
      }
      actions={
        <>
          <button type="button" className="ghost-btn" onClick={() => void copyShareLink()}>
            Share Link
          </button>
          <a className="ghost-btn cm-link-btn" href={studyPgnUrl(study.id)} download={pgnFilename}>
            Export Study PGN
          </a>
          {isOwner &&
            (confirmDelete ? (
              <>
                <button type="button" className="ghost-btn danger" onClick={() => void handleDelete()}>
                  Confirm delete
                </button>
                <button type="button" className="ghost-btn" onClick={() => setConfirmDelete(false)}>
                  Keep
                </button>
              </>
            ) : (
              <button type="button" className="ghost-btn" onClick={() => setConfirmDelete(true)}>
                Delete
              </button>
            ))}
        </>
      }
    >
      <CommunityError message={error} />
      <CommunityNotice message={notice} />
      {shareUrl && (
        <label className="cm-share-row">
          <span>Share link</span>
          <input className="cm-input" readOnly value={shareUrl} aria-label="Study share link" onFocus={(e) => e.target.select()} />
        </label>
      )}
      {!currentUser && (
        <div className="cm-banner cm-banner-info">
          <span>Viewing as guest.</span>
          <button type="button" className="ghost-btn small-action" onClick={() => onOpenAuth('login')}>
            Sign in
          </button>
        </div>
      )}

      <div className="study-layout">
        <aside className="study-chapters cm-card" aria-label="Chapters">
          <div className="cm-section-head">
            <h2>Chapters</h2>
            {isOwner && (
              <button type="button" className="ghost-btn small-action" onClick={() => setAddOpen(true)}>
                + Add Chapter
              </button>
            )}
          </div>
          <ol className="study-chapter-list">
            {study.chapters.map((c, i) => (
              <li key={c.id}>
                <button
                  type="button"
                  className={`study-chapter-btn ${c.id === activeChapterId ? 'active' : ''}`}
                  aria-current={c.id === activeChapterId ? 'true' : undefined}
                  onClick={() => setActiveChapterId(c.id)}
                >
                  <span className="cm-muted">{i + 1}.</span> {c.name}
                  {drafts[c.id] && <span className="study-dirty-dot" title="Unsaved changes" aria-label="Unsaved changes" />}
                </button>
              </li>
            ))}
          </ol>
          {study.chapters.length === 0 && <p className="cm-muted">No chapters yet.</p>}
        </aside>

        <section
          className="study-board"
          aria-label="Study board"
          onPointerDown={handleBoardPointerDown}
          onPointerUp={handleBoardPointerUp}
        >
          {chapter ? (
            <ChessBoard
              key={boardKey}
              mode="analysis"
              startFen={chapter.initialFen || undefined}
              syncGlobalState={false}
              readOnly={!isOwner}
              onBoardReady={handleBoardReady}
              onPlayMove={handlePlayMove}
              onViewPlyChange={handleViewPlyChange}
            />
          ) : (
            <div className="cm-empty">Select or add a chapter.</div>
          )}
        </section>

        <aside className="study-annotations cm-card" aria-label="Annotations">
          {chapter && (
            <>
              {isOwner ? (
                <label className="cm-field">
                  <span>Chapter name</span>
                  <input
                    className="cm-input"
                    value={chapterName}
                    maxLength={100}
                    onChange={(e) => {
                      const id = chapter.id;
                      const v = e.target.value;
                      setNameDrafts((d) => ({ ...d, [id]: v }));
                    }}
                  />
                </label>
              ) : (
                <h2 className="study-chapter-title">{chapter.name}</h2>
              )}

              <div className="study-move-list" role="list" aria-label="Moves">
                <button
                  type="button"
                  className={`study-move study-move-start ${cursor === null ? 'active' : ''}`}
                  onClick={() => selectCursor(null)}
                >
                  Start
                </button>
                {renderLine(tree, [], 0)}
                {tree.length === 0 && (
                  <p className="cm-muted">
                    {isOwner
                      ? 'Play moves on the board to build the chapter. Jump back to any ply and play an alternative move to create a variation.'
                      : 'No moves yet.'}
                  </p>
                )}
              </div>

              <div className="study-nag-row" role="group" aria-label="Move glyphs">
                {NAG_GLYPHS.map((g) => (
                  <button
                    key={g}
                    type="button"
                    className={`study-nag-btn ${selectedNode?.nags.includes(g) ? 'active' : ''}`}
                    title={NAG_TITLES[g]}
                    aria-label={`${NAG_TITLES[g]} (${g})`}
                    aria-pressed={Boolean(selectedNode?.nags.includes(g))}
                    disabled={!isOwner || !selectedNode}
                    onClick={() => toggleNag(g)}
                  >
                    {g}
                  </button>
                ))}
              </div>

              <label className="cm-field">
                <span>
                  {selectedNode
                    ? `Comment on ${plyLabel(selectedNode.ply).number}${selectedNode.san}`
                    : 'Select a move to comment'}
                </span>
                <textarea
                  className="cm-input study-comment"
                  rows={3}
                  aria-label="Move comment"
                  value={selectedNode?.comment ?? ''}
                  disabled={!isOwner || !selectedNode}
                  onChange={(e) => setComment(e.target.value)}
                />
              </label>

              <div className="study-shapes-box" aria-label="Board shapes">
                <div className="study-shapes-head">
                  <span>Arrows &amp; Circles</span>
                  {selectedNode && selectedNode.shapes.length > 0 && (
                    <span className="cm-muted">{selectedNode.shapes.length}</span>
                  )}
                </div>
                {selectedNode && selectedNode.shapes.length > 0 && (
                  <ul className="study-shape-chips">
                    {selectedNode.shapes.map((sh, idx) => (
                      <li key={`${sh.brush}-${sh.orig}-${sh.dest ?? ''}-${idx}`} className={`study-shape-chip brush-${sh.brush}`}>
                        <span>{sh.dest ? `${sh.orig}→${sh.dest}` : `● ${sh.orig}`}</span>
                        {isOwner && (
                          <button
                            type="button"
                            className="study-shape-rm"
                            aria-label={`Remove shape ${sh.dest ? `${sh.orig} to ${sh.dest}` : sh.orig}`}
                            onClick={() => removeShape(idx)}
                          >
                            ×
                          </button>
                        )}
                      </li>
                    ))}
                  </ul>
                )}
                {isOwner && (
                  <div className="study-shape-form">
                    <select
                      className="cm-input study-shape-color"
                      aria-label="Shape color"
                      value={shapeBrush}
                      disabled={!selectedNode}
                      onChange={(e) => setShapeBrush(e.target.value as ShapeBrush)}
                    >
                      {SHAPE_BRUSH_OPTIONS.map((opt) => (
                        <option key={opt.value} value={opt.value}>
                          {opt.label}
                        </option>
                      ))}
                    </select>
                    <input
                      className="cm-input study-shape-sq"
                      aria-label="Shape from square"
                      placeholder="e2"
                      maxLength={2}
                      value={shapeOrig}
                      disabled={!selectedNode}
                      onChange={(e) => setShapeOrig(e.target.value)}
                    />
                    <input
                      className="cm-input study-shape-sq"
                      aria-label="Shape to square"
                      placeholder="e4"
                      maxLength={2}
                      value={shapeDest}
                      disabled={!selectedNode}
                      onChange={(e) => setShapeDest(e.target.value)}
                    />
                    <button
                      type="button"
                      className="ghost-btn small-action"
                      disabled={!selectedNode}
                      onClick={handleAddShape}
                    >
                      + Shape
                    </button>
                  </div>
                )}
              </div>

              {isOwner && (
                <div className="cm-row">
                  <button type="button" className="primary-btn" disabled={saving || !dirty} onClick={() => void saveChapter()}>
                    {saving ? 'Saving…' : 'Save Chapter'}
                  </button>
                  <button type="button" className="ghost-btn" disabled={saving || !dirty} onClick={discardChanges}>
                    Discard
                  </button>
                  {dirty && <span className="cm-muted">Unsaved changes</span>}
                </div>
              )}
            </>
          )}
        </aside>
      </div>

      {addOpen && (
        <AddChapterModal
          studyId={study.id}
          nextIndex={study.chapters.length + 1}
          onClose={() => setAddOpen(false)}
          onAdded={(newId) => {
            setAddOpen(false);
            setNotice('Chapter added.');
            void load(newId).then(() => {
              if (!newId) {
                setStudy((s) => {
                  const last = s?.chapters[s.chapters.length - 1];
                  if (last) setActiveChapterId(last.id);
                  return s;
                });
              }
            });
          }}
        />
      )}
    </CommunityPage>
  );
}

function AddChapterModal({
  studyId,
  nextIndex,
  onClose,
  onAdded,
}: {
  studyId: string;
  nextIndex: number;
  onClose: () => void;
  onAdded: (chapterId: string | null) => void;
}) {
  const [name, setName] = useState(`Chapter ${nextIndex}`);
  const [fen, setFen] = useState('');
  const [pgn, setPgn] = useState('');
  const [orientation, setOrientation] = useState<'white' | 'black'>('white');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const submit = async () => {
    const trimmedName = name.trim();
    if (!trimmedName) {
      setError('Chapter name is required.');
      return;
    }
    const trimmedFen = fen.trim();
    if (trimmedFen) {
      const check = validateFen(trimmedFen);
      if (!check.ok) {
        setError(`Invalid FEN: ${check.error ?? 'unrecognized position'}`);
        return;
      }
    }
    if (pgn.length > 256 * 1024) {
      setError('PGN is too large (max 256 KiB).');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const res = await addStudyChapter(studyId, {
        name: trimmedName.slice(0, 100),
        orientation,
        ...(trimmedFen ? { initialFen: trimmedFen } : {}),
        ...(pgn.trim() ? { pgn: pgn.trim() } : {}),
      });
      const ch = (res.chapter && typeof res.chapter === 'object' ? res.chapter : null) as Record<string, unknown> | null;
      onAdded(ch && typeof ch.id === 'string' ? ch.id : null);
    } catch (e) {
      setError(errorMessage(e));
      setBusy(false);
    }
  };

  return (
    <CommunityModal
      title="Add Chapter"
      onClose={onClose}
      testId="add-chapter-modal"
      footer={
        <>
          <button type="button" className="ghost-btn" onClick={onClose} disabled={busy}>
            Cancel
          </button>
          <button type="submit" form="add-chapter-form" className="primary-btn" disabled={busy}>
            {busy ? 'Adding…' : 'Add Chapter'}
          </button>
        </>
      }
    >
      <form
        id="add-chapter-form"
        className="cm-form"
        onSubmit={(e) => {
          e.preventDefault();
          void submit();
        }}
      >
        <label className="cm-field">
          <span>Name</span>
          <input className="cm-input" name="name" maxLength={100} value={name} onChange={(e) => setName(e.target.value)} />
        </label>
        <label className="cm-field">
          <span>Starting FEN (optional)</span>
          <input
            className="cm-input"
            name="fen"
            placeholder="rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
            value={fen}
            onChange={(e) => setFen(e.target.value)}
          />
        </label>
        <label className="cm-field">
          <span>Import PGN (optional)</span>
          <textarea
            className="cm-input"
            name="pgn"
            rows={5}
            placeholder="1. e4 e5 (1... c5 2. Nf3) 2. Nf3 Nc6 *"
            value={pgn}
            onChange={(e) => setPgn(e.target.value)}
          />
        </label>
        <label className="cm-field">
          <span>Orientation</span>
          <select
            className="cm-input"
            name="orientation"
            value={orientation}
            onChange={(e) => setOrientation(e.target.value === 'black' ? 'black' : 'white')}
          >
            <option value="white">White</option>
            <option value="black">Black</option>
          </select>
        </label>
        <CommunityError message={error} />
      </form>
    </CommunityModal>
  );
}

export default StudyEditor;
