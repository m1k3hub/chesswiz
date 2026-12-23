import { Chess } from 'chess.js';
import openings from './spotlight.json';
import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement } from 'react';
import PlayCenter from './PlayCenter';
import { useWorkspaceStore } from '@/state/workspace';
import { closeSharedPlaySocket } from './playSocket';

const mounted: Array<{ root: Root; container: HTMLDivElement }> = [];

async function renderToDiv(element: ReturnType<typeof createElement>): Promise<{ container: HTMLDivElement; root: Root }> {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  mounted.push({ root, container });
  await act(async () => { root.render(element); });
  await act(async () => {});
  return { container, root };
}

describe('PlayCenter', () => {
  beforeEach(() => {
    window.history.replaceState({}, '', '/');
    useWorkspaceStore.getState().reset();
    useWorkspaceStore.getState().setPlayMode('analysis');
    useWorkspaceStore.getState().setActiveMatch(null);
    useWorkspaceStore.getState().setActiveMatchMoves([]);
    useWorkspaceStore.getState().setSeeks([]);
  });

  afterEach(() => {
    while (mounted.length > 0) {
      const entry = mounted.pop()!;
      act(() => { entry.root.unmount(); });
      entry.container.remove();
    }
    closeSharedPlaySocket();
  });

  it('is hidden until the scidb:open-play event fires', async () => {
    const { container } = await renderToDiv(createElement(PlayCenter));
    expect(container.textContent).not.toContain('Quick pairing');
    await act(async () => {
      window.dispatchEvent(new CustomEvent('scidb:open-play'));
    });
    expect(container.textContent).toContain('Quick pairing');
  });

  it('verifies all four opening positions and opens the selected position for analysis', async () => {
    const seen: string[] = [];
    const { container } = await renderToDiv(createElement(PlayCenter, { onAnalyzeFen: (fen: string) => seen.push(fen) }));
    await act(async () => {
      window.dispatchEvent(new CustomEvent('scidb:open-play'));
    });
    for (const { line, name } of openings) {
      const chess = new Chess();
      chess.loadPgn(line + ' *');
      expect(container.querySelector('.opening-link')?.textContent).toContain(name);
      act(() => container.querySelector<HTMLButtonElement>('.opening-link')!.click());
      expect(seen.pop()).toBe(chess.fen());
      act(() => container.querySelector<HTMLButtonElement>('[aria-label="Next opening"]')!.click());
    }
    expect(container.querySelector('.opening-link')?.textContent).toContain('Italian Game');
  });

  it('renders the Lichess-style Play Lobby with 12-tile Quick Pairing grid, preview board, action sidebar, and Lobby tab', async () => {
    const savedFen = 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1';
    useWorkspaceStore.getState().setCurrentFen(savedFen);

    const { container } = await renderToDiv(createElement(PlayCenter));
    await act(async () => {
      window.dispatchEvent(new CustomEvent('scidb:open-play'));
    });
    await act(async () => {});
    expect(container.querySelector('.modal')).toBeNull();
    expect(container.querySelector('.play-workspace')).toBeTruthy();

    // 12-tile Quick Pairing grid is the default tab.
    expect(container.querySelectorAll('.quick-pairing-grid .qp-tile')).toHaveLength(12);
    expect(container.textContent).toContain('Create a game');
    expect(container.textContent).toContain('Play with a friend');
    expect(container.textContent).toContain('Play with the computer');

    // Read-only lobby preview board renders without touching global analysis FEN.
    const board = container.querySelector('.play-board-side .scidb-board') as HTMLElement;
    expect(board).toBeTruthy();
    expect(board.dataset.readonly).toBe('true');

    // Clicking squares on the lobby preview board must not make moves or overwrite global analysis FEN.
    const e2 = container.querySelector('[data-square="e2"]') as HTMLElement;
    const e4 = container.querySelector('[data-square="e4"]') as HTMLElement;
    await act(async () => { e2.click(); e4.click(); });
    expect(container.querySelectorAll('.move-cell')).toHaveLength(0);
    expect(useWorkspaceStore.getState().currentFen).toBe(savedFen);

    // Switching to Lobby tab displays SeekLobby (lazy-loaded).
    const lobbyTabBtn = Array.from(container.querySelectorAll('.lobby-tab')).find((b) =>
      b.textContent?.includes('Lobby'),
    ) as HTMLButtonElement;
    expect(lobbyTabBtn).toBeTruthy();
    await act(async () => { lobbyTabBtn.click(); });
    for (let i = 0; i < 10 && !container.querySelector('.seek-lobby'); i++) {
      await act(async () => { await new Promise((r) => setTimeout(r, 15)); });
    }
    expect(container.querySelector('.seek-lobby')).toBeTruthy();
  });

  it('opens in play mode and the opening link switches to analysis', async () => {
    const { container } = await renderToDiv(createElement(PlayCenter));
    await act(async () => {
      window.dispatchEvent(new CustomEvent('scidb:open-play'));
    });
    await act(async () => {});
    expect(useWorkspaceStore.getState().activePlayMode).toBe('play');
    expect(container.querySelector('.opening-link')).toBeTruthy();

    const analysisBtn = container.querySelector('.opening-link') as HTMLButtonElement;
    await act(async () => { analysisBtn.click(); });
    await act(async () => {});
    expect(useWorkspaceStore.getState().activePlayMode).toBe('analysis');
    expect(container.textContent).not.toContain('Quick pairing');

    await act(async () => {
      window.dispatchEvent(new CustomEvent('scidb:open-play'));
    });
    await act(async () => {});
    expect(useWorkspaceStore.getState().activePlayMode).toBe('play');
  });
});
