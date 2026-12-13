import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement, createRef } from 'react';
import ChessBoard, { type ChessBoardHandle } from '@/features/board/ChessBoard';
import EvalBar, { winPercent, formatEvalLabel } from '@/features/board/EvalBar';
import KeyboardMoveInput from '@/features/board/KeyboardMoveInput';
import BoardEditorPage, {
  EDITOR_START_FEN,
  validateEditorFen,
} from '@/features/board/BoardEditorPage';
import {
  BOARD_PREFS_STORAGE_KEY,
  getBoardPrefs,
  resetBoardPrefs,
  updateBoardPref,
} from '@/features/board/boardPrefs';
import BoardPanel from '@/components/BoardPanel';
import { useWorkspaceStore } from '@/state/workspace';

const mounted: Array<{ root: Root; container: HTMLDivElement }> = [];

function mountEl(element: ReturnType<typeof createElement>): {
  container: HTMLDivElement;
  root: Root;
} {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  mounted.push({ root, container });
  act(() => {
    root.render(element);
  });
  act(() => {});
  return { container, root };
}

function setInputValue(input: HTMLInputElement, value: string): void {
  const nativeSetter = Object.getOwnPropertyDescriptor(
    window.HTMLInputElement.prototype,
    'value',
  )?.set;
  act(() => {
    nativeSetter?.call(input, value);
    input.dispatchEvent(new Event('input', { bubbles: true }));
    input.dispatchEvent(new Event('change', { bubbles: true }));
  });
}

function pressKey(target: EventTarget, key: string): void {
  act(() => {
    target.dispatchEvent(
      new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }),
    );
  });
  act(() => {});
}

function makePointerEvent(
  type: string,
  init: { button?: number; clientX?: number; clientY?: number; pointerId?: number } = {},
): Event {
  const Ctor = typeof PointerEvent !== 'undefined' ? PointerEvent : MouseEvent;
  return new Ctor(type, {
    bubbles: true,
    cancelable: true,
    button: init.button ?? 0,
    clientX: init.clientX ?? 0,
    clientY: init.clientY ?? 0,
    ...(typeof PointerEvent !== 'undefined' ? { pointerId: init.pointerId ?? 1 } : {}),
  } as PointerEventInit);
}

beforeEach(() => {
  window.localStorage.clear();
  resetBoardPrefs();
  useWorkspaceStore.getState().setCurrentFen(EDITOR_START_FEN);
  useWorkspaceStore.getState().setActiveEngineJobId(null);
});

afterEach(() => {
  while (mounted.length > 0) {
    const entry = mounted.pop()!;
    act(() => {
      entry.root.unmount();
    });
    entry.container.remove();
  }
  vi.restoreAllMocks();
});

describe('Phase 5 — EvalBar', () => {
  it('computes sigmoid fill and displays +150cp, -300cp, M3, -M2, and flipped edges cleanly', () => {
    expect(winPercent(0)).toBeCloseTo(50, 2);
    expect(winPercent(150)).toBeGreaterThan(62);
    expect(winPercent(150)).toBeLessThan(65);
    expect(winPercent(-300)).toBeGreaterThan(23);
    expect(winPercent(-300)).toBeLessThan(26);
    expect(winPercent(5000)).toBe(96);
    expect(winPercent(-5000)).toBe(4);
    expect(formatEvalLabel(0, null)).toBe('0.0');

    // +150cp (White winning, normal orientation -> bottom edge)
    const { container, root } = mountEl(createElement(EvalBar, { evalCp: 150, flipped: false }));
    let bar = container.querySelector('[data-testid="eval-bar"]') as HTMLElement;
    let fill = container.querySelector('.scidb-eval-fill-white') as HTMLElement;
    let score = container.querySelector('[data-testid="eval-bar-score"]') as HTMLElement;
    expect(score.textContent).toBe('+1.5');
    expect(score.dataset.edge).toBe('bottom');
    expect(bar.dataset.flipped).toBe('false');
    expect(Number(fill.dataset.whitePct)).toBeCloseTo(winPercent(150), 1);

    // -300cp (Black winning, normal orientation -> top edge)
    act(() => {
      root.render(createElement(EvalBar, { evalCp: -300, flipped: false }));
    });
    fill = container.querySelector('.scidb-eval-fill-white') as HTMLElement;
    score = container.querySelector('[data-testid="eval-bar-score"]') as HTMLElement;
    expect(score.textContent).toBe('-3.0');
    expect(score.dataset.edge).toBe('top');
    expect(Number(fill.dataset.whitePct)).toBeCloseTo(winPercent(-300), 1);

    // Forced mate for White (M3 -> 100%, bottom edge)
    act(() => {
      root.render(createElement(EvalBar, { mate: 3, flipped: false }));
    });
    fill = container.querySelector('.scidb-eval-fill-white') as HTMLElement;
    score = container.querySelector('[data-testid="eval-bar-score"]') as HTMLElement;
    expect(score.textContent).toBe('M3');
    expect(parseFloat(fill.style.height)).toBe(100);
    expect(score.dataset.edge).toBe('bottom');

    // Forced mate for Black (-M2 -> 0%, top edge)
    act(() => {
      root.render(createElement(EvalBar, { mate: -2, flipped: false }));
    });
    fill = container.querySelector('.scidb-eval-fill-white') as HTMLElement;
    score = container.querySelector('[data-testid="eval-bar-score"]') as HTMLElement;
    expect(score.textContent).toBe('-M2');
    expect(parseFloat(fill.style.height)).toBe(0);
    expect(score.dataset.edge).toBe('top');

    // Flipped orientation: +150cp puts score at TOP edge; -M2 puts score at BOTTOM edge; compact flag works
    act(() => {
      root.render(createElement(EvalBar, { evalCp: 150, flipped: true, compact: true }));
    });
    bar = container.querySelector('[data-testid="eval-bar"]') as HTMLElement;
    score = container.querySelector('[data-testid="eval-bar-score"]') as HTMLElement;
    expect(bar.dataset.flipped).toBe('true');
    expect(bar.classList.contains('flipped')).toBe(true);
    expect(bar.classList.contains('compact')).toBe(true);
    expect(score.dataset.edge).toBe('top');

    act(() => {
      root.render(createElement(EvalBar, { mate: -2, flipped: true }));
    });
    score = container.querySelector('[data-testid="eval-bar-score"]') as HTMLElement;
    expect(score.dataset.edge).toBe('bottom');
  });
});

describe('Phase 5 — KeyboardMoveInput & ChessBoard.submitTextMove', () => {
  it('accepts SAN (e4, Nf3, O-O) and UCI (e2e4), rejects illegal moves with error+shake, and blocks ArrowLeft/ArrowRight propagation', () => {
    const boardRef = createRef<ChessBoardHandle>();
    const parentKeySpy = vi.fn();
    const { container } = mountEl(
      createElement(
        'div',
        { onKeyDown: parentKeySpy },
        createElement(ChessBoard, { ref: boardRef, mode: 'analysis' }),
        createElement(KeyboardMoveInput, {
          onSubmitMove: (txt: string) => boardRef.current?.submitTextMove(txt) ?? false,
        }),
      ),
    );

    const input = container.querySelector('.scidb-kbd-move-field') as HTMLInputElement;
    expect(input).toBeTruthy();

    // UCI move e2e4 -> accepted, input clears
    setInputValue(input, 'e2e4');
    pressKey(input, 'Enter');
    expect(input.value).toBe('');
    expect(boardRef.current!.getMoves().map((m) => m.san)).toEqual(['e4']);

    // SAN moves: e5, Nf3
    setInputValue(input, 'e5');
    pressKey(input, 'Enter');
    setInputValue(input, 'Nf3');
    pressKey(input, 'Enter');
    expect(boardRef.current!.getMoves().map((m) => m.san)).toEqual(['e4', 'e5', 'Nf3']);
    expect(container.querySelector('[data-square="f3"] [data-piece="wN"]')).toBeTruthy();

    // Illegal move -> error alert & shake class, input preserved
    setInputValue(input, 'Ke5');
    pressKey(input, 'Enter');
    expect(input.value).toBe('Ke5');
    expect(container.querySelector('[data-testid="keyboard-move-error"]')?.textContent).toContain(
      'Illegal move',
    );
    expect(
      container.querySelector('[data-testid="keyboard-move-input"]')?.classList.contains('scidb-kbd-move-shake'),
    ).toBe(true);

    // ArrowLeft / ArrowRight inside input MUST NOT bubble or step board history
    const windowKeySpy = vi.fn();
    window.addEventListener('keydown', windowKeySpy);
    try {
      pressKey(input, 'ArrowLeft');
      pressKey(input, 'ArrowRight');
      expect(parentKeySpy).not.toHaveBeenCalled();
      expect(windowKeySpy).not.toHaveBeenCalled();
      // Board stays on ply 3 (wN still on f3)
      expect(container.querySelector('[data-square="f3"] [data-piece="wN"]')).toBeTruthy();
    } finally {
      window.removeEventListener('keydown', windowKeySpy);
    }
  });

  it('supports SAN castling (O-O) and promotion (e8=Q / e7e8q) via submitTextMove', () => {
    const castleRef = createRef<ChessBoardHandle>();
    mountEl(
      createElement(ChessBoard, {
        ref: castleRef,
        mode: 'analysis',
        startFen: 'r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1',
      }),
    );
    let ok = false;
    act(() => {
      ok = castleRef.current!.submitTextMove('O-O');
    });
    expect(ok).toBe(true);
    expect(castleRef.current!.getMoves()[0].san).toBe('O-O');

    const promoRef = createRef<ChessBoardHandle>();
    mountEl(
      createElement(ChessBoard, {
        ref: promoRef,
        mode: 'analysis',
        startFen: '7k/4P3/8/8/8/8/8/4K3 w - - 0 1',
      }),
    );
    act(() => {
      ok = promoRef.current!.submitTextMove('e8=Q');
    });
    expect(ok).toBe(true);
    expect(promoRef.current!.getMoves()[0].uci).toBe('e7e8q');
  });
});

describe('Phase 5 — Smooth Piece-Sliding Animations & animatePieces Preference', () => {
  it('defaults animatePieces to true, persists toggle in BoardPreferencesPopover, and applies/skips FLIP sliding', () => {
    expect(getBoardPrefs().animatePieces).toBe(true);

    const boardRef = createRef<ChessBoardHandle>();
    const { container } = mountEl(createElement(ChessBoard, { ref: boardRef, mode: 'analysis' }));

    const boardEl = container.querySelector('.scidb-board') as HTMLElement;
    expect(boardEl.dataset.animatePieces).toBe('true');

    // Make move e2->e4 -> destination piece slides with FLIP custom properties
    act(() => {
      boardRef.current!.submitTextMove('e4');
    });
    const movedPawn = container.querySelector('[data-square="e4"] .scidb-piece') as HTMLElement;
    expect(movedPawn).toBeTruthy();
    expect(movedPawn.classList.contains('scidb-piece-sliding')).toBe(true);
    expect(movedPawn.dataset.animating).toBe('true');
    expect(movedPawn.style.getPropertyValue('--cb-slide-y')).not.toBe('');

    // Open preferences popover and toggle "Animate pieces" off
    act(() => {
      (container.querySelector('.scidb-prefs-trigger') as HTMLButtonElement).click();
    });
    const animCheckbox = container.querySelector(
      '[data-pref-toggle="animatePieces"]',
    ) as HTMLInputElement;
    expect(animCheckbox).toBeTruthy();
    expect(animCheckbox.checked).toBe(true);

    act(() => {
      animCheckbox.click();
    });
    expect(getBoardPrefs().animatePieces).toBe(false);
    expect(boardEl.dataset.animatePieces).toBe('false');
    const stored = JSON.parse(window.localStorage.getItem(BOARD_PREFS_STORAGE_KEY) || '{}');
    expect(stored.animatePieces).toBe(false);

    // Next move with animatePieces=false MUST NOT add sliding class
    act(() => {
      boardRef.current!.submitTextMove('e5');
    });
    const blackPawn = container.querySelector('[data-square="e5"] .scidb-piece') as HTMLElement;
    expect(blackPawn).toBeTruthy();
    expect(blackPawn.classList.contains('scidb-piece-sliding')).toBe(false);

    // Re-enable animatePieces, simulate prefers-reduced-motion: reduce -> MUST NOT animate
    act(() => {
      updateBoardPref('animatePieces', true);
    });
    const prevMatchMedia = window.matchMedia;
    Object.defineProperty(window, 'matchMedia', {
      writable: true,
      configurable: true,
      value: vi.fn().mockReturnValue({ matches: true }),
    });
    try {
      act(() => {
        boardRef.current!.submitTextMove('Nf3');
      });
      const knight = container.querySelector('[data-square="f3"] .scidb-piece') as HTMLElement;
      expect(knight.classList.contains('scidb-piece-sliding')).toBe(false);
    } finally {
      Object.defineProperty(window, 'matchMedia', {
        writable: true,
        configurable: true,
        value: prevMatchMedia,
      });
    }
  });

  it('animates both king and rook on castling, history step back, and flipped orientation cleanly', () => {
    const boardRef = createRef<ChessBoardHandle>();
    const { container } = mountEl(
      createElement(ChessBoard, {
        ref: boardRef,
        mode: 'analysis',
        startFen: 'r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1',
      }),
    );

    // Castling slides BOTH white king (e1->g1) and rook (h1->f1).
    act(() => {
      boardRef.current!.submitTextMove('O-O');
    });
    const king = container.querySelector('[data-square="g1"] .scidb-piece') as HTMLElement;
    const rook = container.querySelector('[data-square="f1"] .scidb-piece') as HTMLElement;
    expect(king.classList.contains('scidb-piece-sliding')).toBe(true);
    expect(rook.classList.contains('scidb-piece-sliding')).toBe(true);

    // Flip board and make a Black move -> slides cleanly with inverted display deltas.
    act(() => {
      boardRef.current!.toggleFlip();
    });
    act(() => {
      boardRef.current!.submitTextMove('O-O-O');
    });
    const bKing = container.querySelector('[data-square="c8"] .scidb-piece') as HTMLElement;
    const bRook = container.querySelector('[data-square="d8"] .scidb-piece') as HTMLElement;
    expect(bKing.classList.contains('scidb-piece-sliding')).toBe(true);
    expect(bRook.classList.contains('scidb-piece-sliding')).toBe(true);
    // In flipped view, e8->c8 moves right (+col), so origin delta --cb-slide-x is negative.
    expect(parseFloat(bKing.style.getPropertyValue('--cb-slide-x'))).toBeLessThan(0);

    // History step backward animates pieces back smoothly.
    act(() => {
      boardRef.current!.jumpToPly(1);
    });
    const bKingBack = container.querySelector('[data-square="e8"] .scidb-piece') as HTMLElement;
    expect(bKingBack.classList.contains('scidb-piece-sliding')).toBe(true);
  });
});

describe('Phase 5 — BoardEditorPage', () => {
  it('places pieces, clears board, restores starting position, updates FEN on castling/turn, blocks illegal FENs, and fires Continue actions', () => {
    const onAnalyzeFen = vi.fn();
    const onPlayAiFen = vi.fn();
    const onChallengeFen = vi.fn();

    const { container } = mountEl(
      createElement(BoardEditorPage, {
        onAnalyzeFen,
        onPlayAiFen,
        onChallengeFen,
      }),
    );

    const fenInput = container.querySelector('#scidb-editor-fen-input') as HTMLInputElement;
    const statusEl = container.querySelector('[data-testid="editor-fen-status"]') as HTMLElement;
    const getCta = (label: string) =>
      Array.from(container.querySelectorAll('.scidb-editor-cta')).find(
        (b) => b.textContent?.trim() === label,
      ) as HTMLButtonElement;
    const getActionBtn = (label: string) =>
      Array.from(container.querySelectorAll('.scidb-editor-btn')).find(
        (b) => b.textContent?.trim() === label,
      ) as HTMLButtonElement;

    // Initial state: valid starting position, all Continue buttons enabled
    expect(fenInput.value).toBe(EDITOR_START_FEN);
    expect(statusEl.dataset.fenValid).toBe('true');
    expect(getCta('Analysis Board').disabled).toBe(false);
    expect(getCta('Play vs Stockfish').disabled).toBe(false);
    expect(getCta('Challenge a Friend').disabled).toBe(false);

    // Toggle castling checkboxes -> FEN updates immediately
    const wkCastle = container.querySelector('[data-castling="K"]') as HTMLInputElement;
    const bqCastle = container.querySelector('[data-castling="q"]') as HTMLInputElement;
    act(() => {
      wkCastle.click();
    });
    expect(fenInput.value).toBe('rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w Qkq - 0 1');
    act(() => {
      bqCastle.click();
    });
    expect(fenInput.value).toBe('rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w Qk - 0 1');

    // Clear Board -> 0 pieces, illegal FEN, all 3 Continue buttons disabled with tooltip
    act(() => {
      getActionBtn('Clear Board').click();
    });
    expect(fenInput.value).toBe('8/8/8/8/8/8/8/8 w - - 0 1');
    expect(statusEl.dataset.fenValid).toBe('false');
    expect(getCta('Analysis Board').disabled).toBe(true);
    expect(getCta('Play vs Stockfish').disabled).toBe(true);
    expect(getCta('Challenge a Friend').disabled).toBe(true);
    expect(getCta('Analysis Board').title).toContain('White king');

    // Place White King on e1, Black King on e8, White Queen on d4 -> valid!
    act(() => {
      (container.querySelector('[data-editor-piece="wK"]') as HTMLButtonElement).click();
    });
    act(() => {
      (container.querySelector('[data-square="e1"]') as HTMLElement).click();
    });
    act(() => {
      (container.querySelector('[data-editor-piece="bK"]') as HTMLButtonElement).click();
    });
    act(() => {
      (container.querySelector('[data-square="e8"]') as HTMLElement).click();
    });
    act(() => {
      (container.querySelector('[data-editor-piece="wQ"]') as HTMLButtonElement).click();
    });
    act(() => {
      (container.querySelector('[data-square="d4"]') as HTMLElement).click();
    });

    const customFen = '4k3/8/8/8/3Q4/8/8/4K3 w - - 0 1';
    expect(fenInput.value).toBe(customFen);
    expect(statusEl.dataset.fenValid).toBe('true');
    expect(getCta('Analysis Board').disabled).toBe(false);

    // Click all 3 Continue actions with valid custom FEN
    act(() => {
      getCta('Analysis Board').click();
      getCta('Play vs Stockfish').click();
      getCta('Challenge a Friend').click();
    });
    expect(onAnalyzeFen).toHaveBeenCalledWith(customFen);
    expect(onPlayAiFen).toHaveBeenCalledWith(customFen);
    expect(onChallengeFen).toHaveBeenCalledWith(customFen);

    // Trash tool erases Queen on d4
    act(() => {
      (container.querySelector('[data-editor-tool="trash"]') as HTMLButtonElement).click();
    });
    act(() => {
      (container.querySelector('[data-square="d4"]') as HTMLElement).click();
    });
    expect(fenInput.value).toBe('4k3/8/8/8/8/8/8/4K3 w - - 0 1');

    // Pointer tool drag off-board deletes piece
    const boardEl = container.querySelector('.scidb-editor-board') as HTMLElement;
    vi.spyOn(boardEl, 'getBoundingClientRect').mockReturnValue({
      left: 0,
      top: 0,
      right: 400,
      bottom: 400,
      width: 400,
      height: 400,
      x: 0,
      y: 0,
      toJSON: () => ({}),
    });
    act(() => {
      (container.querySelector('[data-editor-tool="pointer"]') as HTMLButtonElement).click();
    });
    const e1Sq = container.querySelector('[data-square="e1"]') as HTMLElement;
    act(() => {
      e1Sq.dispatchEvent(makePointerEvent('pointerdown', { button: 0, clientX: 225, clientY: 375 }));
    });
    act(() => {
      window.dispatchEvent(makePointerEvent('pointermove', { button: 0, clientX: 480, clientY: 375 }));
    });
    act(() => {
      window.dispatchEvent(makePointerEvent('pointerup', { button: 0, clientX: 480, clientY: 375 }));
    });
    expect(container.querySelector('[data-square="e1"] [data-piece]')).toBeNull();
    expect(statusEl.dataset.fenValid).toBe('false');

    // Starting Position restores full setup & Flip Board flips orientation
    act(() => {
      getActionBtn('Starting Position').click();
    });
    expect(fenInput.value).toBe(EDITOR_START_FEN);
    expect(statusEl.dataset.fenValid).toBe('true');

    act(() => {
      getActionBtn('Flip Board').click();
    });
    expect(boardEl.dataset.flipped).toBe('true');
  });

  it('validates illegal positions accurately (adjacent kings, edge pawns, side-not-to-move in check)', () => {
    expect(validateEditorFen('4k3/4K3/8/8/8/8/8/8 w - - 0 1').valid).toBe(false);
    expect(validateEditorFen('4k3/8/8/8/8/8/8/4KP2 w - - 0 1').valid).toBe(false);
    expect(validateEditorFen('4k3/8/8/8/8/8/4R3/4K3 w - - 0 1').valid).toBe(false);
    expect(validateEditorFen('4k3/8/8/8/8/8/4R3/4K3 b - - 0 1').valid).toBe(true);
  });
});

describe('Phase 5 — BoardPanel Analysis Integration', () => {
  it('mounts EvalBar alongside ChessBoard, syncs flip & eval updates, and plays typed moves via KeyboardMoveInput', () => {
    const { container } = mountEl(createElement(BoardPanel));

    const evalBar = container.querySelector('[data-testid="eval-bar"]') as HTMLElement;
    const kbdInput = container.querySelector('.scidb-kbd-move-field') as HTMLInputElement;
    expect(evalBar).toBeTruthy();
    expect(kbdInput).toBeTruthy();

    // Push live eval -> EvalBar reflects +1.4
    act(() => {
      window.dispatchEvent(
        new CustomEvent('scidb:engine-eval', { detail: { evalCp: 140, mate: null } }),
      );
    });
    expect(container.querySelector('[data-testid="eval-bar-score"]')?.textContent).toBe('+1.4');

    // Flip board via ChessBoard Flip button -> EvalBar flips too
    const flipBtn = container.querySelector('button[title="Flip board"]') as HTMLButtonElement;
    expect(flipBtn).toBeTruthy();
    act(() => {
      flipBtn.click();
    });
    expect(evalBar.dataset.flipped).toBe('true');

    // Type moves into KeyboardMoveInput -> board advances
    setInputValue(kbdInput, 'e4');
    pressKey(kbdInput, 'Enter');
    setInputValue(kbdInput, 'e5');
    pressKey(kbdInput, 'Enter');
    setInputValue(kbdInput, 'Nf3');
    pressKey(kbdInput, 'Enter');

    expect(container.querySelector('[data-square="f3"] [data-piece="wN"]')).toBeTruthy();
  });
});
