import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement, createRef } from 'react';
import ChessBoard, { type ChessBoardHandle } from './ChessBoard';
import CustomSeekModal from '@/features/play/CustomSeekModal';
import SeekLobby from '@/features/play/SeekLobby';

const mounted: Array<{ root: Root; container: HTMLDivElement }> = [];

function mount(element: ReturnType<typeof createElement>): HTMLDivElement {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  mounted.push({ root, container });
  act(() => {
    root.render(element);
  });
  return container;
}

beforeEach(() => {
  localStorage.clear();
  sessionStorage.clear();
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

describe('ChessBoard Phase 4 Extra Variants', () => {
  it('renders Crazyhouse pockets, excludes ranks 1 & 8 for pawn drops, and submits P@e4', () => {
    const onPlayMove = vi.fn();
    const container = mount(
      createElement(ChessBoard, {
        mode: 'play',
        myColor: 'w',
        variant: 'crazyhouse',
        startFen: 'rnbq1bnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQ1BNR w - - 0 1',
        variantState: {
          pockets: {
            w: { P: 2, N: 1, B: 0, R: 0, Q: 0 },
            b: { P: 1, N: 0, B: 1, R: 0, Q: 0 },
          },
        },
        onPlayMove,
      }),
    );

    const whitePocket = container.querySelector('[data-pocket-color="w"]') as HTMLElement;
    const blackPocket = container.querySelector('[data-pocket-color="b"]') as HTMLElement;
    expect(whitePocket).toBeTruthy();
    expect(blackPocket).toBeTruthy();

    const whitePawnBtn = whitePocket.querySelector('[data-pocket-piece="P"]') as HTMLButtonElement;
    const whiteKnightBtn = whitePocket.querySelector('[data-pocket-piece="N"]') as HTMLButtonElement;
    const blackPawnBtn = blackPocket.querySelector('[data-pocket-piece="P"]') as HTMLButtonElement;

    expect(whitePawnBtn.disabled).toBe(false);
    expect(whitePawnBtn.querySelector('.scidb-pocket-count')?.textContent).toBe('2');
    // Opponent pocket cannot be clicked on White's turn.
    expect(blackPawnBtn.disabled).toBe(true);

    // Click White's pocket pawn -> empty ranks 2-7 highlighted, empty rank 1/8 squares (e1, e8) excluded!
    act(() => {
      whitePawnBtn.click();
    });
    const e4 = container.querySelector('[data-square="e4"]') as HTMLElement;
    const e1 = container.querySelector('[data-square="e1"]') as HTMLElement;
    const e8 = container.querySelector('[data-square="e8"]') as HTMLElement;
    const e2 = container.querySelector('[data-square="e2"]') as HTMLElement;
    expect(e4.classList.contains('valid-target')).toBe(true);
    expect(e4.classList.contains('drop-target')).toBe(true);
    expect(e1.classList.contains('valid-target')).toBe(false);
    expect(e8.classList.contains('valid-target')).toBe(false);
    expect(e2.classList.contains('valid-target')).toBe(false);

    // Clicking e4 submits P@e4 drop UCI!
    act(() => {
      e4.click();
    });
    expect(onPlayMove).toHaveBeenCalledWith('P@e4');

    // Knight drop IS allowed on rank 1 empty square (e1).
    act(() => {
      whiteKnightBtn.click();
    });
    expect(e1.classList.contains('valid-target')).toBe(true);
    act(() => {
      e1.click();
    });
    expect(onPlayMove).toHaveBeenCalledWith('N@e1');
  });

  it('renders Three-Check progress badges for both White and Black', () => {
    const container = mount(
      createElement(ChessBoard, {
        mode: 'play',
        myColor: 'w',
        variant: 'threeCheck',
        variantState: { checks: { w: 2, b: 1 } },
      }),
    );

    const hud = container.querySelector('[data-testid="three-check-hud"]');
    expect(hud).toBeTruthy();
    const wBadge = container.querySelector('[data-check-color="w"]') as HTMLElement;
    const bBadge = container.querySelector('[data-check-color="b"]') as HTMLElement;
    expect(wBadge.textContent).toContain('++');
    expect(wBadge.textContent).toContain('Checks: 2/3');
    expect(wBadge.classList.contains('hot')).toBe(true);
    expect(bBadge.textContent).toContain('+');
    expect(bBadge.textContent).toContain('Checks: 1/3');
  });

  it('highlights center 4 squares (d4, e4, d5, e5) with gold inner border class in King of the Hill', () => {
    const container = mount(
      createElement(ChessBoard, {
        mode: 'play',
        myColor: 'w',
        variant: 'kingOfTheHill',
      }),
    );

    for (const sq of ['d4', 'e4', 'd5', 'e5']) {
      const el = container.querySelector(`[data-square="${sq}"]`) as HTMLElement;
      expect(el.classList.contains('koth-center')).toBe(true);
      expect(el.dataset.koth).toBe('true');
    }
    for (const sq of ['c4', 'f4', 'd3', 'e6']) {
      const el = container.querySelector(`[data-square="${sq}"]`) as HTMLElement;
      expect(el.classList.contains('koth-center')).toBe(false);
    }
  });

  it('does not block Antichess king capture or king-less FEN sync via chess.js client rules', () => {
    const onPlayMove = vi.fn();
    const boardRef = createRef<ChessBoardHandle>();
    // White Queen on e4 can capture Black King on e8 in Antichess (illegal in standard chess.js).
    const container = mount(
      createElement(ChessBoard, {
        ref: boardRef,
        mode: 'play',
        myColor: 'w',
        variant: 'antichess',
        startFen: '4k3/8/8/8/4Q3/8/8/4K3 w - - 0 1',
        onPlayMove,
      }),
    );

    act(() => {
      (container.querySelector('[data-square="e4"]') as HTMLElement).click();
    });
    act(() => {
      (container.querySelector('[data-square="e8"]') as HTMLElement).click();
    });
    expect(onPlayMove).toHaveBeenCalledWith('e4e8');

    // Authoritative server returns king-less FEN -> board applies cleanly without throwing!
    let applied = false;
    act(() => {
      applied = boardRef.current!.applyExternalMove('e4e8', '4Q3/8/8/8/8/8/8/4K3 b - - 0 1', 'Qxe8');
    });
    expect(applied).toBe(true);
    expect(container.querySelector('[data-square="e8"] [data-piece="wQ"]')).toBeTruthy();
  });

  it('exposes all 7 variants in CustomSeekModal and SeekLobby pickers with standard default', () => {
    const expected = [
      'standard',
      'chess960',
      'threeCheck',
      'kingOfTheHill',
      'crazyhouse',
      'antichess',
      'losers',
    ];

    const modalContainer = mount(
      createElement(CustomSeekModal, {
        open: true,
        onClose: () => {},
      }),
    );
    const modalSelect = modalContainer.querySelector('#custom-variant') as HTMLSelectElement;
    expect(modalSelect.value).toBe('standard');
    expect(Array.from(modalSelect.options).map((o) => o.value)).toEqual(expected);

    const lobbyContainer = mount(createElement(SeekLobby));
    const lobbySelect = lobbyContainer.querySelector('select[aria-label="Variant"]') as HTMLSelectElement;
    expect(lobbySelect.value).toBe('standard');
    expect(Array.from(lobbySelect.options).map((o) => o.value)).toEqual(expected);
  });
});
