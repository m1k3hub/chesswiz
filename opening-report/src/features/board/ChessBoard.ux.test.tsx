import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createRef, createElement } from 'react';
import ChessBoard, {
  type ChessBoardHandle,
  type ChessBoardProps,
  type ReviewPly,
} from '@/features/board/ChessBoard';
import {
  BOARD_PREFS_STORAGE_KEY,
  resetBoardPrefs,
} from '@/features/board/boardPrefs';
import {
  __resetSoundEngineForTests,
  classifyMoveSound,
  playBoardSound,
  unlockBoardAudio,
} from '@/features/board/soundEngine';

interface RenderResult {
  container: HTMLDivElement;
  root: Root;
  ref: ReturnType<typeof createRef<ChessBoardHandle>>;
  rerender: (nextProps: ChessBoardProps) => void;
}

const mounted: Array<{ root: Root; container: HTMLDivElement }> = [];

function renderBoard(props: ChessBoardProps = {}): RenderResult {
  const ref = createRef<ChessBoardHandle>();
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  mounted.push({ root, container });
  const render = (p: ChessBoardProps) => {
    act(() => {
      root.render(createElement(ChessBoard, { ref, ...p }));
    });
    act(() => {});
  };
  render(props);
  return { container, root, ref, rerender: render };
}

function getSquare(container: HTMLElement, square: string): HTMLElement {
  const el = container.querySelector(`[data-square="${square}"]`) as HTMLElement | null;
  expect(el).toBeTruthy();
  return el!;
}

function clickSquare(container: HTMLElement, square: string): void {
  const el = getSquare(container, square);
  act(() => {
    el.click();
  });
  act(() => {});
}

function makePointerEvent(
  type: string,
  init: {
    button?: number;
    clientX?: number;
    clientY?: number;
    pointerId?: number;
    shiftKey?: boolean;
    altKey?: boolean;
    ctrlKey?: boolean;
    metaKey?: boolean;
  } = {},
): Event {
  // jsdom may not expose PointerEvent constructor; MouseEvent carries all needed fields.
  const Ctor = typeof PointerEvent !== 'undefined' ? PointerEvent : MouseEvent;
  return new Ctor(type, {
    bubbles: true,
    cancelable: true,
    button: init.button ?? 0,
    clientX: init.clientX ?? 0,
    clientY: init.clientY ?? 0,
    shiftKey: init.shiftKey ?? false,
    altKey: init.altKey ?? false,
    ctrlKey: init.ctrlKey ?? false,
    metaKey: init.metaKey ?? false,
    ...(typeof PointerEvent !== 'undefined' ? { pointerId: init.pointerId ?? 1 } : {}),
  } as PointerEventInit);
}

beforeEach(() => {
  window.localStorage.clear();
  resetBoardPrefs();
  __resetSoundEngineForTests();
});

afterEach(() => {
  while (mounted.length > 0) {
    const entry = mounted.pop()!;
    act(() => {
      entry.root.unmount();
    });
    entry.container.remove();
  }
  __resetSoundEngineForTests();
});

describe('ChessBoard — Lichess-grade Phase 1 UX', () => {
  it('renders static SVG piece images with data-piece attributes and crisp fallback on load error', () => {
    const { container } = renderBoard({ mode: 'play', myColor: 'w' });
    const e2 = getSquare(container, 'e2');
    const pieceSpan = e2.querySelector('[data-piece="wP"]') as HTMLElement;
    expect(pieceSpan).toBeTruthy();
    const img = pieceSpan.querySelector('img') as HTMLImageElement;
    expect(img).toBeTruthy();
    expect(img.getAttribute('src')).toBe('/pieces/burnett/wP.svg');
    expect(img.getAttribute('draggable')).toBe('false');

    // Simulate broken SVG load -> gracefully falls back to Unicode glyph.
    act(() => {
      img.dispatchEvent(new Event('error'));
    });
    expect(e2.querySelector('.scidb-piece-fallback')?.textContent).toBe('♟');
  });

  it('supports pointer drag-and-drop (with drag ghost) and coordinate hit-testing in normal and flipped views', () => {
    const onPlayMove = vi.fn();
    const { container, ref } = renderBoard({ mode: 'play', myColor: 'w', onPlayMove });

    // Mock board bounding rect: 800x800 starting at (0, 0) => 100px per square.
    // White perspective: e2 is col=4, row=6 => (450, 650); e4 is col=4, row=4 => (450, 450).
    const boardEl = container.querySelector('.scidb-board') as HTMLElement;
    vi.spyOn(boardEl, 'getBoundingClientRect').mockReturnValue({
      left: 0,
      top: 0,
      right: 800,
      bottom: 800,
      width: 800,
      height: 800,
      x: 0,
      y: 0,
      toJSON: () => ({}),
    });

    const e2 = getSquare(container, 'e2');
    act(() => {
      e2.dispatchEvent(makePointerEvent('pointerdown', { button: 0, clientX: 450, clientY: 650 }));
    });
    act(() => {
      window.dispatchEvent(makePointerEvent('pointermove', { button: 0, clientX: 450, clientY: 450 }));
    });

    const ghost = container.querySelector('[data-drag-ghost="wP"]');
    expect(ghost).toBeTruthy();
    expect(getSquare(container, 'e4').classList.contains('drag-over')).toBe(true);

    act(() => {
      window.dispatchEvent(makePointerEvent('pointerup', { button: 0, clientX: 450, clientY: 450 }));
    });

    expect(container.querySelector('[data-drag-ghost]')).toBeNull();
    expect(ref.current!.getMoves()).toHaveLength(1);
    expect(ref.current!.getMoves()[0].uci).toBe('e2e4');
    expect(onPlayMove).toHaveBeenCalledWith('e2e4');

    // Last-move highlight applies to e2 and e4.
    expect(getSquare(container, 'e2').classList.contains('last-move')).toBe(true);
    expect(getSquare(container, 'e4').classList.contains('last-move')).toBe(true);

    // Flipped perspective drag test (Black plays e7->e5).
    const bOnPlay = vi.fn();
    const { container: bContainer, ref: bRef } = renderBoard({
      mode: 'play',
      myColor: 'b',
      startFen: 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1',
      onPlayMove: bOnPlay,
    });
    const bBoardEl = bContainer.querySelector('.scidb-board') as HTMLElement;
    vi.spyOn(bBoardEl, 'getBoundingClientRect').mockReturnValue({
      left: 0,
      top: 0,
      right: 800,
      bottom: 800,
      width: 800,
      height: 800,
      x: 0,
      y: 0,
      toJSON: () => ({}),
    });
    // Flipped: e7 is col=7-4=3, row=7-1=6 => (350, 650); e5 is col=3, row=5-1=4 => (350, 450).
    const e7 = getSquare(bContainer, 'e7');
    act(() => {
      e7.dispatchEvent(makePointerEvent('pointerdown', { button: 0, clientX: 350, clientY: 650 }));
    });
    act(() => {
      window.dispatchEvent(makePointerEvent('pointermove', { button: 0, clientX: 350, clientY: 450 }));
    });
    act(() => {
      window.dispatchEvent(makePointerEvent('pointerup', { button: 0, clientX: 350, clientY: 450 }));
    });
    expect(bRef.current!.getMoves()).toHaveLength(1);
    expect(bRef.current!.getMoves()[0].uci).toBe('e7e5');
    expect(bOnPlay).toHaveBeenCalledWith('e7e5');
  });

  it('queues a premove during opponent turn, auto-executes when legal, clears when illegal, and cancels on right-click', () => {
    const onPlayMove = vi.fn();
    const { container, ref } = renderBoard({
      mode: 'play',
      myColor: 'w',
      canPremove: true,
      onPlayMove,
    });

    // White plays 1. e4 -> now Black's turn.
    clickSquare(container, 'e2');
    clickSquare(container, 'e4');
    expect(onPlayMove).toHaveBeenCalledTimes(1);
    expect(onPlayMove).toHaveBeenLastCalledWith('e2e4');

    // Queue premove d2 -> d4 during Black's turn.
    clickSquare(container, 'd2');
    expect(getSquare(container, 'd4').classList.contains('premove-target')).toBe(true);
    clickSquare(container, 'd4');
    expect(getSquare(container, 'd2').dataset.premove).toBe('from');
    expect(getSquare(container, 'd4').dataset.premove).toBe('to');

    // Right-click cancels queued premove.
    act(() => {
      getSquare(container, 'a1').dispatchEvent(makePointerEvent('pointerdown', { button: 2 }));
      window.dispatchEvent(makePointerEvent('pointerup', { button: 2 }));
    });
    expect(getSquare(container, 'd2').dataset.premove).toBeUndefined();
    expect(getSquare(container, 'd4').dataset.premove).toBeUndefined();

    // Queue premove d2 -> d4 again and receive Black's 1...e5 -> premove executes automatically!
    clickSquare(container, 'd2');
    clickSquare(container, 'd4');
    expect(getSquare(container, 'd2').dataset.premove).toBe('from');

    act(() => {
      ref.current!.applyExternalMove('e7e5');
    });
    act(() => {});

    expect(ref.current!.getMoves().map((m) => m.uci)).toEqual(['e2e4', 'e7e5', 'd2d4']);
    expect(onPlayMove).toHaveBeenCalledWith('d2d4');
    expect(getSquare(container, 'd2').dataset.premove).toBeUndefined();

    // Now Black's turn again: queue premove e4 -> e5 (blocked by Black pawn on e5)
    // and have Black play Nf6 (keeping e5 occupied) -> premove is illegal and silently clears!
    clickSquare(container, 'e4');
    clickSquare(container, 'e5');
    expect(getSquare(container, 'e4').dataset.premove).toBe('from');
    const callsBefore = onPlayMove.mock.calls.length;
    act(() => {
      ref.current!.applyExternalMove('g8f6');
    });
    act(() => {});
    expect(onPlayMove.mock.calls.length).toBe(callsBefore);
    expect(getSquare(container, 'e4').dataset.premove).toBeUndefined();
  });

  it('auto-queens a legal promotion premove when opponent moves', () => {
    const onPlayMove = vi.fn();
    const { container, ref } = renderBoard({
      mode: 'play',
      myColor: 'w',
      canPremove: true,
      startFen: '7k/4P3/8/8/8/8/8/4K3 b - - 0 1',
      onPlayMove,
    });

    clickSquare(container, 'e7');
    clickSquare(container, 'e8');
    expect(getSquare(container, 'e7').dataset.premove).toBe('from');

    act(() => {
      ref.current!.applyExternalMove('h8g7');
    });
    act(() => {});

    expect(ref.current!.getMoves().map((m) => m.uci)).toEqual(['h8g7', 'e7e8q']);
    expect(onPlayMove).toHaveBeenCalledWith('e7e8q');
  });

  it('toggles right-click square highlights and SVG arrows with modifier colors and clears on left-click', () => {
    const { container, ref } = renderBoard({ mode: 'analysis' });

    // Right-click e4 -> green circle highlight.
    const e4 = getSquare(container, 'e4');
    act(() => {
      e4.dispatchEvent(makePointerEvent('pointerdown', { button: 2 }));
      e4.dispatchEvent(makePointerEvent('pointerup', { button: 2 }));
    });
    expect(container.querySelector('[data-highlight-square="e4"][data-highlight-color="green"]')).toBeTruthy();

    // Shift + right-click d4 -> red highlight.
    const d4 = getSquare(container, 'd4');
    act(() => {
      d4.dispatchEvent(makePointerEvent('pointerdown', { button: 2, shiftKey: true }));
      d4.dispatchEvent(makePointerEvent('pointerup', { button: 2, shiftKey: true }));
    });
    expect(container.querySelector('[data-highlight-square="d4"][data-highlight-color="red"]')).toBeTruthy();

    // Alt + right-drag g1 -> f3 -> blue SVG arrow.
    const g1 = getSquare(container, 'g1');
    const f3 = getSquare(container, 'f3');
    act(() => {
      g1.dispatchEvent(makePointerEvent('pointerdown', { button: 2, altKey: true }));
      f3.dispatchEvent(makePointerEvent('pointerup', { button: 2, altKey: true }));
    });
    const arrow = container.querySelector('[data-arrow="g1-f3"][data-arrow-color="blue"]') as SVGPathElement;
    expect(arrow).toBeTruthy();
    const pathNormal = arrow.getAttribute('d');

    // Flipping board updates SVG arrow geometry to stay synced with orientation.
    act(() => {
      ref.current!.toggleFlip();
    });
    const pathFlipped = container.querySelector('[data-arrow="g1-f3"]')?.getAttribute('d');
    expect(pathFlipped).toBeTruthy();
    expect(pathFlipped).not.toBe(pathNormal);

    // Ctrl + right-drag e2 -> e4 -> yellow SVG arrow.
    const e2 = getSquare(container, 'e2');
    act(() => {
      e2.dispatchEvent(makePointerEvent('pointerdown', { button: 2, ctrlKey: true }));
      e4.dispatchEvent(makePointerEvent('pointerup', { button: 2, ctrlKey: true }));
    });
    expect(container.querySelector('[data-arrow="e2-e4"][data-arrow-color="yellow"]')).toBeTruthy();

    // Right-clicking same square/color again toggles it off.
    act(() => {
      e4.dispatchEvent(makePointerEvent('pointerdown', { button: 2 }));
      e4.dispatchEvent(makePointerEvent('pointerup', { button: 2 }));
    });
    expect(container.querySelector('[data-highlight-square="e4"]')).toBeNull();

    // Left-click clears all remaining highlights & arrows.
    clickSquare(container, 'a3');
    expect(container.querySelector('[data-highlight-square]')).toBeNull();
    expect(container.querySelector('[data-arrow]')).toBeNull();
  });

  it('highlights the checked king with radial glow', () => {
    const { container, ref } = renderBoard({ mode: 'play' });
    act(() => {
      ref.current!.applyExternalMove('e2e4');
      ref.current!.applyExternalMove('e7e5');
      ref.current!.applyExternalMove('d1h5');
      ref.current!.applyExternalMove('g7g6');
      ref.current!.applyExternalMove('h5e5');
    });
    act(() => {});
    expect(getSquare(container, 'e8').classList.contains('in-check')).toBe(true);
    expect(getSquare(container, 'e8').dataset.inCheck).toBe('true');
  });

  it('switches piece set, board theme, coordinates, and Zen mode live via BoardPreferencesPopover', () => {
    const onZenModeChange = vi.fn();
    const { container } = renderBoard({ mode: 'play', onZenModeChange });

    const trigger = container.querySelector('.scidb-prefs-trigger') as HTMLButtonElement;
    expect(trigger).toBeTruthy();
    act(() => {
      trigger.click();
    });

    const dialog = container.querySelector('[role="dialog"][aria-label="Board preferences"]');
    expect(dialog).toBeTruthy();

    // Switch piece set to Wizard.
    const wizardBtn = container.querySelector('[data-piece-set-option="wizard"]') as HTMLButtonElement;
    act(() => {
      wizardBtn.click();
    });
    const board = container.querySelector('.scidb-board') as HTMLElement;
    expect(board.dataset.pieceSet).toBe('wizard');
    expect(
      (getSquare(container, 'e1').querySelector('img') as HTMLImageElement).getAttribute('src'),
    ).toBe('/pieces/wizard/wK.svg');

    // Switch board theme to Slate Blue.
    const blueBtn = container.querySelector('[data-theme-option="blue"]') as HTMLButtonElement;
    act(() => {
      blueBtn.click();
    });
    expect(board.dataset.boardTheme).toBe('blue');

    // Persist check in localStorage.
    const stored = JSON.parse(window.localStorage.getItem(BOARD_PREFS_STORAGE_KEY) || '{}');
    expect(stored.pieceSet).toBe('wizard');
    expect(stored.boardTheme).toBe('blue');

    // Toggle coordinates off.
    const checkboxes = container.querySelectorAll('.scidb-pref-toggle input[type="checkbox"]');
    // Order: Sound, Coordinates, Premoves, Confirm moves, Zen mode.
    expect(container.querySelectorAll('.scidb-coord').length).toBeGreaterThan(0);
    act(() => {
      (checkboxes[1] as HTMLInputElement).click();
    });
    expect(container.querySelectorAll('.scidb-coord').length).toBe(0);

    // Toggle Zen mode on.
    act(() => {
      (checkboxes[4] as HTMLInputElement).click();
    });
    expect(container.querySelector('.scidb-board-section')?.classList.contains('zen-mode')).toBe(true);
    expect(onZenModeChange).toHaveBeenCalledWith(true);
  });

  it('navigates move history with keyboard arrows, move clicks, and boardApi.jumpToPly in live and finished play modes', () => {
    const onViewPlyChange = vi.fn();
    let readyApi: ChessBoardHandle | null = null;
    const { container, ref, rerender } = renderBoard({
      mode: 'play',
      myColor: 'w',
      onViewPlyChange,
      onBoardReady: (api) => {
        readyApi = api;
      },
    });
    expect(readyApi).toBeTruthy();

    act(() => {
      ref.current!.applyExternalMove('e2e4');
      ref.current!.applyExternalMove('e7e5');
      ref.current!.applyExternalMove('g1f3');
    });
    act(() => {});

    // At live tip: knight is on f3, no live-banner.
    expect(getSquare(container, 'f3').querySelector('[data-piece="wN"]')).toBeTruthy();
    expect(container.querySelector('.scidb-live-banner')).toBeNull();

    // ArrowLeft steps back to ply 2 -> knight back on g1, banner visible, getMoves() still returns 3!
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }));
    });
    expect(onViewPlyChange).toHaveBeenLastCalledWith(2);
    expect(getSquare(container, 'f3').querySelector('[data-piece]')).toBeNull();
    expect(getSquare(container, 'g1').querySelector('[data-piece="wN"]')).toBeTruthy();
    expect(container.querySelector('.scidb-live-banner')?.textContent).toContain('Viewing move 2 of 3');
    expect(ref.current!.getMoves()).toHaveLength(3);

    // Jump to start via Home key.
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true }));
    });
    expect(onViewPlyChange).toHaveBeenLastCalledWith(0);
    expect(getSquare(container, 'e2').querySelector('[data-piece="wP"]')).toBeTruthy();

    // Jump to ply 1 via boardApi.jumpToPly(1).
    act(() => {
      readyApi!.jumpToPly(1);
    });
    expect(getSquare(container, 'e4').querySelector('[data-piece="wP"]')).toBeTruthy();
    expect(getSquare(container, 'e5').querySelector('[data-piece]')).toBeNull();

    // Click "Jump to live" returns to ply 3.
    const jumpBtn = container.querySelector('.scidb-jump-live-btn') as HTMLButtonElement;
    expect(jumpBtn).toBeTruthy();
    act(() => {
      jumpBtn.click();
    });
    expect(onViewPlyChange).toHaveBeenLastCalledWith(null);
    expect(container.querySelector('.scidb-live-banner')).toBeNull();
    expect(getSquare(container, 'f3').querySelector('[data-piece="wN"]')).toBeTruthy();

    // When at live tip and a new move arrives, auto-follows live tip.
    act(() => {
      ref.current!.applyExternalMove('b8c6');
    });
    act(() => {});
    expect(getSquare(container, 'c6').querySelector('[data-piece="bN"]')).toBeTruthy();

    // In finished (readOnly) play mode, clicking move list & ArrowLeft still browses cleanly (no live banner).
    rerender({ mode: 'play', myColor: 'w', readOnly: true, onViewPlyChange });
    const moveCells = container.querySelectorAll('.scidb-move-list .move-cell');
    expect(moveCells).toHaveLength(4);
    act(() => {
      (moveCells[1] as HTMLElement).click();
    });
    expect(getSquare(container, 'e5').querySelector('[data-piece="bP"]')).toBeTruthy();
    expect(getSquare(container, 'f3').querySelector('[data-piece]')).toBeNull();
    expect(container.querySelector('.scidb-live-banner')).toBeNull();
  });

  it('displays best-move arrow and move classification badge when reviewPlies is provided', () => {
    const reviewPlies: ReviewPly[] = [
      {
        ply: 1,
        san: 'e4',
        uci: 'e2e4',
        bestMove: 'e2e4',
        classification: 'Best',
        cpLoss: 0,
      },
      {
        ply: 2,
        san: 'f6',
        uci: 'f7f6',
        bestMove: 'e7e5',
        classification: 'Blunder',
        cpLoss: 230,
      },
    ];

    const { container, ref } = renderBoard({
      mode: 'play',
      readOnly: true,
      reviewPlies,
    });
    act(() => {
      ref.current!.applyExternalMove('e2e4');
      ref.current!.applyExternalMove('f7f6');
    });
    act(() => {});

    // At ply 2: Blunder badge on f6 + best-move arrow e7e5.
    const f6 = getSquare(container, 'f6');
    const badge = f6.querySelector('[data-review-classification="Blunder"]');
    expect(badge).toBeTruthy();
    expect(badge?.textContent).toBe('??');
    expect(container.querySelector('[data-review-best-move="e7e5"]')).toBeTruthy();

    // Step back to ply 1 -> Best badge on e4 + best-move arrow e2e4.
    act(() => {
      ref.current!.jumpToPly(1);
    });
    const e4 = getSquare(container, 'e4');
    expect(e4.querySelector('[data-review-classification="Best"]')?.textContent).toBe('★');
    expect(container.querySelector('[data-review-best-move="e2e4"]')).toBeTruthy();
  });

  it('supports move confirmation bar when confirmMove preference is enabled and rolls back multi-ply takebacks cleanly', () => {
    const onPlayMove = vi.fn();
    const { container, ref } = renderBoard({ mode: 'play', myColor: 'w', onPlayMove });

    // Enable Confirm moves via preferences popover.
    act(() => {
      (container.querySelector('.scidb-prefs-trigger') as HTMLButtonElement).click();
    });
    const checkboxes = container.querySelectorAll('.scidb-pref-toggle input[type="checkbox"]');
    act(() => {
      (checkboxes[3] as HTMLInputElement).click();
    });

    clickSquare(container, 'e2');
    clickSquare(container, 'e4');
    // Move is staged, not committed yet.
    expect(ref.current!.getMoves()).toHaveLength(0);
    expect(container.querySelector('.scidb-confirm-bar')).toBeTruthy();

    // Cancel clears staged move.
    act(() => {
      (container.querySelector('.scidb-confirm-no') as HTMLButtonElement).click();
    });
    expect(ref.current!.getMoves()).toHaveLength(0);

    // Confirm commits move.
    clickSquare(container, 'e2');
    clickSquare(container, 'e4');
    act(() => {
      (container.querySelector('.scidb-confirm-yes') as HTMLButtonElement).click();
    });
    expect(ref.current!.getMoves()).toHaveLength(1);
    expect(onPlayMove).toHaveBeenCalledWith('e2e4');

    // Apply opponent reply and verify 2-ply takeback via consecutive rollbackLastMove calls.
    act(() => {
      ref.current!.applyExternalMove('e7e5');
    });
    expect(ref.current!.getMoves()).toHaveLength(2);
    act(() => {
      ref.current!.rollbackLastMove();
      ref.current!.rollbackLastMove();
    });
    expect(ref.current!.getMoves()).toHaveLength(0);
  });

  it('synthesizes Web Audio cues safely when mocked, respects mute & gesture gate, and classifies moves', () => {
    // Classify helper.
    expect(classifyMoveSound({ san: 'e4' })).toBe('move');
    expect(classifyMoveSound({ san: 'exd5', captured: true })).toBe('capture');
    expect(classifyMoveSound({ san: 'O-O', isCastle: true })).toBe('castle');
    expect(classifyMoveSound({ san: 'e8=Q', isPromotion: true })).toBe('promote');
    expect(classifyMoveSound({ san: 'Qh5+', isCheck: true })).toBe('check');

    // Without AudioContext in jsdom, gracefully no-ops.
    expect(playBoardSound('move', true)).toBe(false);

    // Mock AudioContext to verify zero construction before gesture, and clean node scheduling after.
    const startMock = vi.fn();
    const stopMock = vi.fn();
    const connectMock = vi.fn();
    const ctorSpy = vi.fn();

    class MockAudioContext {
      state = 'running';
      currentTime = 0;
      sampleRate = 44100;
      destination = {};
      constructor() {
        ctorSpy();
      }
      resume = vi.fn().mockResolvedValue(undefined);
      close = vi.fn().mockResolvedValue(undefined);
      createOscillator() {
        return {
          type: 'sine',
          frequency: {
            setValueAtTime: vi.fn(),
            exponentialRampToValueAtTime: vi.fn(),
          },
          connect: connectMock,
          start: startMock,
          stop: stopMock,
        };
      }
      createGain() {
        return {
          gain: {
            setValueAtTime: vi.fn(),
            linearRampToValueAtTime: vi.fn(),
            exponentialRampToValueAtTime: vi.fn(),
          },
          connect: connectMock,
        };
      }
      createBuffer(_channels: number, length: number) {
        return {
          getChannelData: () => new Float32Array(length),
        };
      }
      createBufferSource() {
        return {
          buffer: null,
          connect: connectMock,
          start: startMock,
          stop: stopMock,
        };
      }
      createBiquadFilter() {
        return {
          type: 'bandpass',
          frequency: { setValueAtTime: vi.fn() },
          Q: { setValueAtTime: vi.fn() },
          connect: connectMock,
        };
      }
    }

    const prevAudio = (window as unknown as { AudioContext?: unknown }).AudioContext;
    (window as unknown as { AudioContext?: unknown }).AudioContext = MockAudioContext;

    try {
      // Before first user gesture -> MUST NOT construct AudioContext!
      expect(playBoardSound('move', true)).toBe(false);
      expect(ctorSpy).not.toHaveBeenCalled();

      // After unlock -> plays all sound kinds cleanly.
      unlockBoardAudio();
      expect(playBoardSound('move', false)).toBe(false);
      expect(ctorSpy).not.toHaveBeenCalled();

      for (const kind of [
        'move',
        'capture',
        'castle',
        'check',
        'promote',
        'lowTime',
        'gameStart',
        'gameEnd',
        'premove',
      ] as const) {
        expect(playBoardSound(kind, true)).toBe(true);
      }
      expect(ctorSpy).toHaveBeenCalledTimes(1);
      expect(startMock).toHaveBeenCalled();
      expect(stopMock).toHaveBeenCalled();
    } finally {
      __resetSoundEngineForTests();
      (window as unknown as { AudioContext?: unknown }).AudioContext = prevAudio;
    }
  });
});
