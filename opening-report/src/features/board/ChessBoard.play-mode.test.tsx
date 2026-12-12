import { describe, it, expect, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createRef, createElement } from 'react';
import ChessBoard, { type ChessBoardHandle, normalizeFenForChessJs } from '@/features/board/ChessBoard';
import { useWorkspaceStore } from '@/state/workspace';

interface RenderResult {
  container: HTMLDivElement;
  root: Root;
  ref: ReturnType<typeof createRef<ChessBoardHandle>>;
}

const mounted: Array<{ root: Root; container: HTMLDivElement }> = [];

function renderBoard(props: Record<string, unknown> = {}): RenderResult {
  const ref = createRef<ChessBoardHandle>();
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  mounted.push({ root, container });
  act(() => {
    root.render(createElement(ChessBoard, { ref, ...props } as never));
  });
  act(() => {});
  return { container, root, ref };
}

function clickSquare(container: HTMLElement, square: string) {
  const el = container.querySelector(`[data-square="${square}"]`) as HTMLElement;
  expect(el).toBeTruthy();
  act(() => {
    el.click();
  });
  act(() => {});
}

function isSquareSelected(container: HTMLElement, square: string): boolean {
  const el = container.querySelector(`[data-square="${square}"]`);
  return !!el?.classList.contains('selected');
}

function isValidTarget(container: HTMLElement, square: string): boolean {
  const el = container.querySelector(`[data-square="${square}"]`);
  return !!el?.classList.contains('valid-target');
}

afterEach(() => {
  while (mounted.length > 0) {
    const entry = mounted.pop()!;
    act(() => {
      entry.root.unmount();
    });
    entry.container.remove();
  }
  useWorkspaceStore.getState().setCurrentFen('rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1');
});

describe('ChessBoard — play mode & Chess960', () => {
  it('disables navigation buttons and hides the FEN bar in play mode', () => {
    const { container } = renderBoard({ mode: 'play' });
    const nav = container.querySelectorAll('.scidb-controls .ctrl-btn');
    // First four are ⏮ ◀ ▶ ⏭ (flip is the 5th and stays enabled).
    expect((nav[0] as HTMLButtonElement).disabled).toBe(true);
    expect((nav[1] as HTMLButtonElement).disabled).toBe(true);
    expect((nav[2] as HTMLButtonElement).disabled).toBe(true);
    expect((nav[3] as HTMLButtonElement).disabled).toBe(true);
    expect((nav[4] as HTMLButtonElement).disabled).toBe(false);
    expect(container.querySelector('.scidb-fen-bar')).toBeNull();
  });

  it('applyExternalMove applies a legal move and rejects an illegal one', () => {
    const { ref } = renderBoard({ mode: 'play' });
    expect(ref.current).toBeTruthy();
    let ok = false;
    act(() => { ok = ref.current!.applyExternalMove('e2e4'); });
    expect(ok).toBe(true);
    expect(ref.current!.getMoves()).toHaveLength(1);
    expect(ref.current!.getMoves()[0].uci).toBe('e2e4');
    act(() => { ok = ref.current!.applyExternalMove('e2e5'); });
    expect(ok).toBe(false);
    expect(ref.current!.getMoves()).toHaveLength(1);
  });

  it('in play mode with myColor=w, the opponent (black) pieces cannot be selected on black turn', () => {
    const { container, ref } = renderBoard({ mode: 'play', myColor: 'w' });
    act(() => { ref.current!.applyExternalMove('e2e4'); });
    clickSquare(container, 'e7');
    expect(isSquareSelected(container, 'e7')).toBe(false);
  });

  it('in hotseat play mode (no myColor), either side may be selected on its turn', () => {
    const { container, ref } = renderBoard({ mode: 'play' });
    act(() => { ref.current!.applyExternalMove('e2e4'); });
    clickSquare(container, 'e7');
    expect(isSquareSelected(container, 'e7')).toBe(true);
  });

  it('shows the promotion picker in play mode and applies the chosen piece', () => {
    const fen = '7k/4P3/8/8/8/8/8/4K2Q w - - 0 1';
    const { container, ref } = renderBoard({ mode: 'play', startFen: fen });
    clickSquare(container, 'e7');
    expect(isSquareSelected(container, 'e7')).toBe(true);
    clickSquare(container, 'e8');
    const choices = container.querySelectorAll('.promotion-choice');
    expect(choices.length).toBe(4);
    act(() => { (choices[0] as HTMLButtonElement).click(); });
    act(() => {});
    const moves = ref.current!.getMoves();
    expect(moves).toHaveLength(1);
    expect(moves[0].uci).toBe('e7e8q');
    expect(ref.current!.getCurrentFen()).toContain('Q');
  });

  it('supports Chess960 castling while preserving opponent castling rights and rolling back cleanly', () => {
    const fen = 'r4k1r/8/8/8/8/8/8/R2K3R w KQkq - 0 1';
    const { container, ref } = renderBoard({ mode: 'play', myColor: 'w', startFen: fen, variant: 'chess960' });
    clickSquare(container, 'd1');
    expect(isValidTarget(container, 'h1')).toBe(true);
    clickSquare(container, 'h1');
    const moves = ref.current!.getMoves();
    expect(moves).toHaveLength(1);
    expect(moves[0].san).toBe('O-O');
    // Must preserve Black's `kq` castling rights (not wipe them to `-`).
    expect(ref.current!.getCurrentFen()).toBe('r4k1r/8/8/8/8/8/8/R4RK1 b kq - 1 1');

    const external = renderBoard({ mode: 'play', startFen: fen, variant: 'chess960' });
    let ok = false;
    act(() => { ok = external.ref.current!.applyExternalMove('O-O', 'r4k1r/8/8/8/8/8/8/R4RK1 b kq - 1 1', 'O-O'); });
    expect(ok).toBe(true);
    expect(external.ref.current!.getMoves()[0].san).toBe('O-O');
    expect(external.ref.current!.getCurrentFen()).toBe('r4k1r/8/8/8/8/8/8/R4RK1 b kq - 1 1');

    act(() => { external.ref.current!.rollbackLastMove(); });
    expect(external.ref.current!.getMoves()).toHaveLength(0);
    expect(external.ref.current!.getCurrentFen()).toBe(fen);
  });

  it('blocks Chess960 castling when destination or travel-path squares are occupied (adjacent K+R start RKRQBBNN)', () => {
    const fen = 'rkrqbbnn/pppppppp/8/8/8/8/PPPPPPPP/RKRQBBNN w KQkq - 0 1';
    const { container, ref } = renderBoard({ mode: 'play', myColor: 'w', startFen: fen, variant: 'chess960' });
    clickSquare(container, 'b1');
    expect(isValidTarget(container, 'a1')).toBe(false);
    expect(isValidTarget(container, 'c1')).toBe(false);
    clickSquare(container, 'c1');
    expect(ref.current!.getMoves()).toHaveLength(0);
    expect(ref.current!.getCurrentFen()).toBe(fen);
  });

  it('blocks Chess960 castling when castling rights are absent or on opponent back rank', () => {
    const noRights = 'r4k1r/8/8/8/8/8/8/R2K3R w - - 0 1';
    const b1 = renderBoard({ mode: 'play', myColor: 'w', startFen: noRights, variant: 'chess960' });
    clickSquare(b1.container, 'd1');
    expect(isValidTarget(b1.container, 'h1')).toBe(false);
    expect(isValidTarget(b1.container, 'a1')).toBe(false);

    const wrongRank = 'R2K3R/8/8/8/8/8/8/4k3 w KQ - 0 1';
    const b2 = renderBoard({ mode: 'play', myColor: 'w', startFen: wrongRank, variant: 'chess960' });
    clickSquare(b2.container, 'd8');
    expect(isValidTarget(b2.container, 'h8')).toBe(false);
    expect(isValidTarget(b2.container, 'a8')).toBe(false);
  });

  it('safely loads Shredder-FEN castling strings without crashing and supports Chess960 castling', () => {
    const shredder = 'r4k1r/8/8/8/8/8/8/R2K3R w HAha - 0 1';
    expect(normalizeFenForChessJs(shredder)).toEqual({
      normalizedFen: 'r4k1r/8/8/8/8/8/8/R2K3R w KQkq - 0 1',
      rawRights: 'HAha',
    });
    const { container, ref } = renderBoard({ mode: 'play', myColor: 'w', startFen: shredder, variant: 'chess960' });
    clickSquare(container, 'd1');
    expect(isValidTarget(container, 'h1')).toBe(true);
    clickSquare(container, 'h1');
    expect(ref.current!.getMoves()).toHaveLength(1);
    expect(ref.current!.getCurrentFen()).toBe('r4k1r/8/8/8/8/8/8/R4RK1 b kq - 1 1');
  });

  it('respects readOnly, orients flipped for myColor=b, and does not pollute global store in play mode', () => {
    const startAnalysisFen = 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1';
    useWorkspaceStore.getState().setCurrentFen(startAnalysisFen);

    const { container: blackBoard } = renderBoard({ mode: 'play', myColor: 'b' });
    const firstSquare = blackBoard.querySelector('.scidb-square') as HTMLElement;
    expect(firstSquare.dataset.square).toBe('h1');

    const { container: roBoard, ref: roRef } = renderBoard({ mode: 'play', myColor: 'w', readOnly: true });
    clickSquare(roBoard, 'e2');
    expect(isSquareSelected(roBoard, 'e2')).toBe(false);
    clickSquare(roBoard, 'e4');
    expect(roRef.current!.getMoves()).toHaveLength(0);

    // Making a move in play mode must not overwrite global analysis currentFen.
    const { container: playBoard, ref: playRef } = renderBoard({ mode: 'play', myColor: 'w' });
    clickSquare(playBoard, 'e2');
    clickSquare(playBoard, 'e4');
    expect(playRef.current!.getMoves()).toHaveLength(1);
    expect(useWorkspaceStore.getState().currentFen).toBe(startAnalysisFen);
  });

  it('reconcileLastMove updates optimistic tail entry to authoritative server FEN/SAN', () => {
    const { container, ref } = renderBoard({ mode: 'play', myColor: 'w' });
    clickSquare(container, 'e2');
    clickSquare(container, 'e4');
    let ok = false;
    act(() => {
      ok = ref.current!.reconcileLastMove(
        'e2e4',
        'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1',
        'e4!',
      );
    });
    expect(ok).toBe(true);
    expect(ref.current!.getMoves()[0].san).toBe('e4!');
  });

  it('analysis mode is unchanged: FEN bar present, nav enabled, auto-queen (no picker)', () => {
    const { container, ref } = renderBoard({
      mode: 'analysis',
      startFen: '7k/4P3/8/8/8/8/8/4K2Q w - - 0 1',
    });
    expect(container.querySelector('.scidb-fen-bar')).toBeTruthy();
    const nav = container.querySelectorAll('.scidb-controls .ctrl-btn');
    expect((nav[0] as HTMLButtonElement).disabled).toBe(false);
    let ok = false;
    act(() => { ok = ref.current!.applyExternalMove('e7e8q'); });
    expect(ok).toBe(true);
    expect(container.querySelector('.promotion-picker')).toBeNull();
    expect(ref.current!.getMoves()[0].uci).toBe('e7e8q');
  });
});
