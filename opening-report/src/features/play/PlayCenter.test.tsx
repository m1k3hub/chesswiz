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
    expect(container.textContent).not.toContain('Online play');
    await act(async () => {
      window.dispatchEvent(new CustomEvent('scidb:open-play'));
    });
    expect(container.textContent).toContain('Online play');
  });

  it('closes on the close button', async () => {
    const { container } = await renderToDiv(createElement(PlayCenter));
    await act(async () => {
      window.dispatchEvent(new CustomEvent('scidb:open-play'));
    });
    const closeBtn = container.querySelector('.play-close') as HTMLButtonElement;
    expect(closeBtn).toBeTruthy();
    await act(async () => { closeBtn.click(); });
    expect(useWorkspaceStore.getState().activePlayMode).toBe('analysis');
  });

  it('renders a full board-centered workspace, not a modal, with read-only lobby preview board beside SeekLobby', async () => {
    const savedFen = 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1';
    useWorkspaceStore.getState().setCurrentFen(savedFen);

    const { container } = await renderToDiv(createElement(PlayCenter));
    await act(async () => {
      window.dispatchEvent(new CustomEvent('scidb:open-play'));
    });
    await act(async () => {});
    expect(container.querySelector('.modal')).toBeNull();
    expect(container.querySelector('.play-workspace')).toBeTruthy();
    const board = container.querySelector('.play-board-side .scidb-board') as HTMLElement;
    expect(board).toBeTruthy();
    expect(board.dataset.readonly).toBe('true');
    expect(container.querySelector('.play-board-aside .seek-lobby')).toBeTruthy();

    // Clicking squares on the lobby preview board must not make moves or overwrite global analysis FEN.
    const e2 = container.querySelector('[data-square="e2"]') as HTMLElement;
    const e4 = container.querySelector('[data-square="e4"]') as HTMLElement;
    await act(async () => { e2.click(); e4.click(); });
    expect(container.querySelectorAll('.move-cell')).toHaveLength(0);
    expect(useWorkspaceStore.getState().currentFen).toBe(savedFen);
  });

  it('opens in play mode and the toolbar toggles the board-mode flag', async () => {
    const { container } = await renderToDiv(createElement(PlayCenter));
    await act(async () => {
      window.dispatchEvent(new CustomEvent('scidb:open-play'));
    });
    await act(async () => {});
    expect(useWorkspaceStore.getState().activePlayMode).toBe('play');
    expect(container.textContent).toContain('Board mode: play');

    const analysisBtn = container.querySelector('.play-close') as HTMLButtonElement;
    await act(async () => { analysisBtn.click(); });
    await act(async () => {});
    expect(useWorkspaceStore.getState().activePlayMode).toBe('analysis');
    expect(container.textContent).not.toContain('Online play');

    await act(async () => {
      window.dispatchEvent(new CustomEvent('scidb:open-play'));
    });
    await act(async () => {});
    expect(useWorkspaceStore.getState().activePlayMode).toBe('play');
  });
});
