import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement } from 'react';
import {
  ExplorerTablebasePanel,
  countFenPieces,
  type AnalysisExplorerResponse,
  type TablebaseResponse,
} from './ExplorerTablebasePanel';
import BoardPanel from '@/components/BoardPanel';
import Header from '@/components/Header';
import { useWorkspaceStore } from '@/state/workspace';

const START_FEN = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';
const SICILIAN_FEN = 'rnbqkbnr/pp1ppppp/8/2p5/4P3/8/PPPP1PPP/RNBQKBNR w KQkq c6 0 2';
const KPK_ENDGAME_FEN = '8/8/8/8/8/5k2/4P3/4K3 w - - 0 1';
const SEVEN_MEN_FEN = '8/8/3k4/3p4/3P4/3K4/2R3n1/6B1 w - - 0 1';

const mounted: Array<{ root: Root; container: HTMLDivElement }> = [];

async function mount(
  element: ReturnType<typeof createElement>,
): Promise<{ root: Root; container: HTMLDivElement }> {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  const entry = { root, container };
  mounted.push(entry);
  await act(async () => {
    root.render(element);
  });
  return entry;
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function makeExplorerPayload(
  overrides: Partial<AnalysisExplorerResponse> = {},
): AnalysisExplorerResponse {
  return {
    fen: SICILIAN_FEN,
    source: 'masters',
    eco: 'B20',
    opening: 'Sicilian Defence',
    pieceCount: 32,
    tablebaseEligible: false,
    white: 184200,
    draws: 162100,
    black: 153700,
    moves: [
      {
        uci: 'g1f3',
        san: 'Nf3',
        white: 145000,
        draws: 128000,
        black: 112000,
        averageRating: 2435,
      },
      {
        uci: 'b1c3',
        san: 'Nc3',
        white: 22100,
        draws: 19400,
        black: 20500,
        averageRating: 2390,
      },
      {
        uci: 'c2c3',
        san: 'c3',
        white: 17100,
        draws: 14700,
        black: 21200,
        averageRating: 2382,
      },
    ],
    topGames: [
      {
        id: 'gm-2024-1',
        white: 'Carlsen, M.',
        black: 'Caruana, F.',
        winner: 'white',
        year: 2024,
      },
      {
        id: 'gm-2023-2',
        white: 'Nepomniachtchi, I.',
        black: 'Ding, L.',
        winner: null,
        year: 2023,
      },
    ],
    ...overrides,
  };
}

function makeTablebasePayload(
  overrides: Partial<TablebaseResponse> = {},
): TablebaseResponse {
  return {
    available: true,
    source: 'syzygy_local',
    fen: KPK_ENDGAME_FEN,
    pieceCount: 3,
    category: 'win',
    dtz: 3,
    dtm: 17,
    checkmate: false,
    stalemate: false,
    insufficientMaterial: false,
    moves: [
      { uci: 'e1f1', san: 'Kf1', category: 'win', dtz: 2, dtm: 16, zeroing: false },
      { uci: 'e2e4', san: 'e4', category: 'draw', dtz: 0, dtm: null, zeroing: true },
      { uci: 'e1d2', san: 'Kd2', category: 'loss', dtz: -4, dtm: null, zeroing: false },
    ],
    ...overrides,
  };
}

beforeEach(() => {
  vi.clearAllMocks();
  useWorkspaceStore.getState().reset();
  delete (window as unknown as Record<string, unknown>).__scidbGameMoves;
  delete (window as unknown as Record<string, unknown>).__scidbApplyMove;
});

afterEach(() => {
  while (mounted.length > 0) {
    const entry = mounted.pop()!;
    act(() => {
      entry.root.unmount();
    });
    entry.container.remove();
  }
  delete (window as unknown as Record<string, unknown>).__scidbGameMoves;
  delete (window as unknown as Record<string, unknown>).__scidbApplyMove;
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

describe('countFenPieces', () => {
  it('accurately counts pieces from FEN board placement', () => {
    expect(countFenPieces(START_FEN)).toBe(32);
    expect(countFenPieces(SICILIAN_FEN)).toBe(32);
    expect(countFenPieces(SEVEN_MEN_FEN)).toBe(7);
    expect(countFenPieces(KPK_ENDGAME_FEN)).toBe(3);
    expect(countFenPieces('')).toBe(0);
    expect(countFenPieces(null)).toBe(0);
  });
});

describe('ExplorerTablebasePanel — Opening Explorer', () => {
  it('debounces 200ms, displays ECO badge, move W/D/B bars, notable games, toggles Masters/Lichess, and plays clicked moves', async () => {
    vi.useFakeTimers();

    const fetchMock = vi.fn((input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes('source=lichess')) {
        return Promise.resolve(
          jsonResponse(
            makeExplorerPayload({
              source: 'lichess',
              moves: [
                {
                  uci: 'd2d4',
                  san: 'd4',
                  white: 510000,
                  draws: 60000,
                  black: 430000,
                  averageRating: 1820,
                },
              ],
            }),
          ),
        );
      }
      return Promise.resolve(jsonResponse(makeExplorerPayload()));
    });
    vi.stubGlobal('fetch', fetchMock);

    const onPlayUci = vi.fn();
    const { container } = await mount(
      createElement(ExplorerTablebasePanel, {
        fen: SICILIAN_FEN,
        movesSan: ['e4', 'c5'],
        onPlayUci,
      }),
    );

    // Must wait for the 200ms debounce before issuing the request.
    expect(fetchMock).not.toHaveBeenCalled();

    await act(async () => {
      vi.advanceTimersByTime(210);
      await Promise.resolve();
      await Promise.resolve();
    });

    expect(fetchMock).toHaveBeenCalledTimes(1);
    const firstUrl = String(fetchMock.mock.calls[0][0]);
    expect(firstUrl).toContain('/api/analysis/explorer?');
    expect(firstUrl).toContain('source=masters');
    expect(firstUrl).toContain('moves=e4%2Cc5');

    // ECO badge, candidate moves, and notable games rendered.
    const ecoBadge = container.querySelector('[data-testid="etb-eco-badge"]');
    expect(ecoBadge?.textContent).toContain('B20');
    expect(ecoBadge?.textContent).toContain('Sicilian Defence');

    const nf3Btn = container.querySelector('[data-testid="etb-move-g1f3"]') as HTMLButtonElement;
    expect(nf3Btn).not.toBeNull();
    expect(nf3Btn.textContent).toContain('Nf3');
    expect(nf3Btn.querySelector('.etb-wdl-w')).not.toBeNull();
    expect(nf3Btn.querySelector('.etb-wdl-d')).not.toBeNull();
    expect(nf3Btn.querySelector('.etb-wdl-b')).not.toBeNull();

    const topGames = container.querySelector('[data-testid="etb-top-games"]');
    expect(topGames?.textContent).toContain('Carlsen, M.');
    expect(topGames?.textContent).toContain('Caruana, F.');
    expect(topGames?.textContent).toContain('2024');
    expect(topGames?.textContent).toContain('1-0');

    // Clicking a candidate move invokes onPlayUci.
    await act(async () => {
      nf3Btn.click();
    });
    expect(onPlayUci).toHaveBeenCalledWith('g1f3');

    // Switching source to Lichess queries source=lichess after debounce.
    const lichessBtn = container.querySelector(
      '[data-testid="etb-source-lichess"]',
    ) as HTMLButtonElement;
    await act(async () => {
      lichessBtn.click();
    });
    await act(async () => {
      vi.advanceTimersByTime(210);
      await Promise.resolve();
      await Promise.resolve();
    });

    expect(fetchMock).toHaveBeenCalledTimes(2);
    expect(String(fetchMock.mock.calls[1][0])).toContain('source=lichess');
    expect(container.querySelector('[data-testid="etb-move-d2d4"]')).not.toBeNull();
  });

  it('aborts in-flight explorer fetches when FEN changes rapidly so stale responses are ignored', async () => {
    vi.useFakeTimers();

    const signals: AbortSignal[] = [];
    let resolveFirst!: (res: Response) => void;

    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.signal) signals.push(init.signal);
      const parsed = new URL(String(input), 'http://localhost');
      if (parsed.searchParams.get('fen') === START_FEN) {
        return new Promise<Response>((resolve) => {
          resolveFirst = resolve;
        });
      }
      return Promise.resolve(
        jsonResponse(
          makeExplorerPayload({
            eco: 'B20',
            opening: 'Sicilian Defence',
          }),
        ),
      );
    });
    vi.stubGlobal('fetch', fetchMock);

    const { root, container } = await mount(
      createElement(ExplorerTablebasePanel, { fen: START_FEN }),
    );

    await act(async () => {
      vi.advanceTimersByTime(210);
      await Promise.resolve();
    });
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(signals[0].aborted).toBe(false);

    // Update FEN before the first request finishes -> first AbortController must abort.
    await act(async () => {
      root.render(createElement(ExplorerTablebasePanel, { fen: SICILIAN_FEN }));
    });
    expect(signals[0].aborted).toBe(true);

    await act(async () => {
      vi.advanceTimersByTime(210);
      await Promise.resolve();
      await Promise.resolve();
    });

    // Resolving stale first response must not overwrite fresh Sicilian data.
    await act(async () => {
      resolveFirst(
        jsonResponse(
          makeExplorerPayload({
            fen: START_FEN,
            eco: 'A00',
            opening: 'Stale Opening',
          }),
        ),
      );
      await Promise.resolve();
    });

    expect(container.querySelector('[data-testid="etb-eco-badge"]')?.textContent).toContain(
      'Sicilian Defence',
    );
    expect(container.textContent).not.toContain('Stale Opening');
  });

  it('falls back to window.__scidbApplyMove when onPlayUci is omitted and skips fetches when active=false', async () => {
    vi.useFakeTimers();

    const applySpy = vi.fn().mockReturnValue(true);
    (window as unknown as { __scidbApplyMove?: (u: string) => boolean }).__scidbApplyMove =
      applySpy;

    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(makeExplorerPayload()));
    vi.stubGlobal('fetch', fetchMock);

    // active=false must issue zero network requests.
    const { root, container } = await mount(
      createElement(ExplorerTablebasePanel, { fen: SICILIAN_FEN, active: false }),
    );
    await act(async () => {
      vi.advanceTimersByTime(300);
      await Promise.resolve();
    });
    expect(fetchMock).not.toHaveBeenCalled();

    // Turning active=true fetches and enables fallback click-to-play.
    await act(async () => {
      root.render(createElement(ExplorerTablebasePanel, { fen: SICILIAN_FEN, active: true }));
    });
    await act(async () => {
      vi.advanceTimersByTime(210);
      await Promise.resolve();
      await Promise.resolve();
    });

    const moveBtn = container.querySelector('[data-testid="etb-move-g1f3"]') as HTMLButtonElement;
    expect(moveBtn).not.toBeNull();
    await act(async () => {
      moveBtn.click();
    });
    expect(applySpy).toHaveBeenCalledWith('g1f3');
  });
});

describe('ExplorerTablebasePanel — Syzygy Tablebase', () => {
  it('shows inactive note when >7 pieces and issues zero /api/tablebase requests', async () => {
    vi.useFakeTimers();
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(makeExplorerPayload()));
    vi.stubGlobal('fetch', fetchMock);

    const { container } = await mount(
      createElement(ExplorerTablebasePanel, { fen: START_FEN }),
    );

    const tbTab = container.querySelector('[data-testid="etb-tab-tablebase"]') as HTMLButtonElement;
    expect(container.querySelector('[data-testid="etb-tb-badge"]')).toBeNull();

    await act(async () => {
      tbTab.click();
    });

    const inactiveBox = container.querySelector('[data-testid="etb-tb-inactive"]');
    expect(inactiveBox).not.toBeNull();
    expect(inactiveBox?.textContent).toContain(
      'Syzygy tablebase activates automatically at 7 pieces or fewer',
    );
    expect(inactiveBox?.textContent).toContain('32 pieces');
    expect(
      fetchMock.mock.calls.some(([u]) => String(u).includes('/api/tablebase')),
    ).toBe(false);
  });

  it('auto-activates Tablebase at <=7 pieces, renders Win/DTZ/DTM/source badges, plays clicked moves, and switches back above 7 pieces', async () => {
    const fetchMock = vi.fn((input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes('/api/tablebase')) {
        return Promise.resolve(jsonResponse(makeTablebasePayload()));
      }
      return Promise.resolve(jsonResponse(makeExplorerPayload()));
    });
    vi.stubGlobal('fetch', fetchMock);

    const onPlayUci = vi.fn();
    const { root, container } = await mount(
      createElement(ExplorerTablebasePanel, {
        fen: START_FEN,
        onPlayUci,
        debounceMs: 10,
      }),
    );

    // Initially on Opening Explorer tab (32 pieces).
    const explorerTab = container.querySelector(
      '[data-testid="etb-tab-explorer"]',
    ) as HTMLButtonElement;
    const tbTab = container.querySelector(
      '[data-testid="etb-tab-tablebase"]',
    ) as HTMLButtonElement;
    expect(explorerTab.getAttribute('aria-selected')).toBe('true');
    expect(tbTab.getAttribute('aria-selected')).toBe('false');

    // Transition to a 3-piece endgame FEN -> auto-activates Tablebase!
    await act(async () => {
      root.render(
        createElement(ExplorerTablebasePanel, {
          fen: KPK_ENDGAME_FEN,
          onPlayUci,
          debounceMs: 10,
        }),
      );
    });
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
    });

    expect(tbTab.getAttribute('aria-selected')).toBe('true');
    expect(container.querySelector('[data-testid="etb-tb-badge"]')?.textContent).toBe('3-men');

    const tbCall = fetchMock.mock.calls.find(([u]) => String(u).includes('/api/tablebase'));
    expect(tbCall).toBeDefined();
    const parsedTbUrl = new URL(String(tbCall![0]), 'http://localhost');
    expect(parsedTbUrl.searchParams.get('fen')).toBe(KPK_ENDGAME_FEN);

    // Verdict pill, DTZ, DTM, source badge, and grouped moves.
    const verdict = container.querySelector('[data-testid="etb-tb-verdict"]');
    expect(verdict?.textContent).toContain('Win');
    expect(container.querySelector('[data-testid="etb-tb-dtz"]')?.textContent).toBe('DTZ 3');
    expect(container.querySelector('[data-testid="etb-tb-dtm"]')?.textContent).toBe('DTM 17');
    expect(container.querySelector('[data-testid="etb-tb-source"]')?.textContent).toBe(
      'Local Syzygy',
    );

    const kf1Btn = container.querySelector('[data-testid="etb-tb-move-e1f1"]') as HTMLButtonElement;
    expect(kf1Btn).not.toBeNull();
    expect(kf1Btn.textContent).toContain('Kf1');
    expect(kf1Btn.textContent).toContain('DTZ 2');
    expect(kf1Btn.className).toContain('tone-win');

    const e4Btn = container.querySelector('[data-testid="etb-tb-move-e2e4"]') as HTMLButtonElement;
    expect(e4Btn?.className).toContain('tone-draw');

    const kd2Btn = container.querySelector('[data-testid="etb-tb-move-e1d2"]') as HTMLButtonElement;
    expect(kd2Btn?.className).toContain('tone-loss');

    await act(async () => {
      kf1Btn.click();
    });
    expect(onPlayUci).toHaveBeenCalledWith('e1f1');

    // Moving back to a >7-piece position auto-returns to Opening Explorer.
    await act(async () => {
      root.render(
        createElement(ExplorerTablebasePanel, {
          fen: SICILIAN_FEN,
          onPlayUci,
          debounceMs: 10,
        }),
      );
    });
    expect(explorerTab.getAttribute('aria-selected')).toBe('true');
    expect(container.querySelector('[data-testid="etb-tb-badge"]')).toBeNull();
  });

  it('handles Explorer errors, Tablebase unavailable responses, and Retry cleanly', async () => {
    vi.useFakeTimers();

    let explorerAttempts = 0;
    let tbAttempts = 0;
    const fetchMock = vi.fn((input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes('/api/analysis/explorer')) {
        explorerAttempts += 1;
        if (explorerAttempts === 1) {
          return Promise.resolve(jsonResponse({ detail: 'Explorer rate limited' }, 503));
        }
        return Promise.resolve(jsonResponse(makeExplorerPayload()));
      }
      if (url.includes('/api/tablebase')) {
        tbAttempts += 1;
        if (tbAttempts === 1) {
          return Promise.resolve(
            jsonResponse({
              available: false,
              reason: 'upstream_unavailable',
              fen: KPK_ENDGAME_FEN,
              pieceCount: 3,
              moves: [],
            }),
          );
        }
        return Promise.resolve(
          jsonResponse(makeTablebasePayload({ source: 'lichess_tb' })),
        );
      }
      return Promise.resolve(jsonResponse({}, 404));
    });
    vi.stubGlobal('fetch', fetchMock);

    // 1. Explorer error + Retry recovery
    const { root, container } = await mount(
      createElement(ExplorerTablebasePanel, { fen: SICILIAN_FEN }),
    );
    await act(async () => {
      vi.advanceTimersByTime(210);
      await Promise.resolve();
      await Promise.resolve();
    });

    const errBox = container.querySelector('[data-testid="etb-explorer-error"]');
    expect(errBox?.textContent).toContain('Explorer rate limited');

    const retryBtn = errBox!.querySelector('.etb-retry-btn') as HTMLButtonElement;
    await act(async () => {
      retryBtn.click();
    });
    await act(async () => {
      vi.advanceTimersByTime(210);
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(container.querySelector('[data-testid="etb-explorer-error"]')).toBeNull();
    expect(container.querySelector('[data-testid="etb-move-g1f3"]')).not.toBeNull();

    // 2. Tablebase upstream_unavailable + Retry recovery with Lichess Syzygy badge
    await act(async () => {
      root.render(createElement(ExplorerTablebasePanel, { fen: KPK_ENDGAME_FEN }));
      await Promise.resolve();
      await Promise.resolve();
    });
    const unavail = container.querySelector('[data-testid="etb-tb-unavailable"]');
    expect(unavail?.textContent).toContain('temporarily unavailable');

    const tbRetryBtn = unavail!.querySelector('.etb-retry-btn') as HTMLButtonElement;
    await act(async () => {
      tbRetryBtn.click();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(container.querySelector('[data-testid="etb-tb-source"]')?.textContent).toBe(
      'Lichess Syzygy',
    );
    expect(container.querySelector('[data-testid="etb-tb-move-e1f1"]')).not.toBeNull();
  });
});

describe('Phase 3 BoardPanel FEN/Move Sync & Header Puzzles Nav', () => {
  it('BoardPanel loads FEN via scidb:load-fen and applies UCI moves via window.__scidbApplyMove and scidb:apply-move', async () => {
    const { container } = await mount(createElement(BoardPanel));

    // Dispatch scidb:load-fen with 3-piece endgame FEN (simulating "Analyze Position" from Puzzles)
    await act(async () => {
      window.dispatchEvent(
        new CustomEvent('scidb:load-fen', { detail: { fen: KPK_ENDGAME_FEN } }),
      );
    });
    expect(useWorkspaceStore.getState().currentFen).toBe(KPK_ENDGAME_FEN);
    expect(container.querySelector('[data-square="e2"] [data-piece="wP"]')).not.toBeNull();
    expect(container.querySelector('[data-square="e1"] [data-piece="wK"]')).not.toBeNull();
    expect(container.querySelector('[data-square="f3"] [data-piece="bK"]')).not.toBeNull();

    // Apply candidate tablebase move e1f1 via scidb:apply-move event -> board + store update
    await act(async () => {
      window.dispatchEvent(
        new CustomEvent('scidb:apply-move', { detail: { uci: 'e1f1' } }),
      );
    });
    expect(container.querySelector('[data-square="f1"] [data-piece="wK"]')).not.toBeNull();
    expect(useWorkspaceStore.getState().currentFen).toContain('5K2 b');
  });

  it('BoardPanel hydrates a persisted non-start FEN on mount so board and ExplorerTablebasePanel stay in sync across hard reload', async () => {
    // Simulate persisted puzzle/endgame FEN present in workspace store before BoardPanel mounts.
    useWorkspaceStore.getState().setCurrentFen(KPK_ENDGAME_FEN);

    const { container } = await mount(createElement(BoardPanel));

    // Board immediately renders the persisted 3-piece endgame instead of the 32-piece start position.
    expect(container.querySelector('[data-square="e2"] [data-piece="wP"]')).not.toBeNull();
    expect(container.querySelector('[data-square="e1"] [data-piece="wK"]')).not.toBeNull();
    expect(container.querySelector('[data-square="f3"] [data-piece="bK"]')).not.toBeNull();
    expect(container.querySelector('[data-square="a1"] [data-piece]')).toBeNull();
    expect(useWorkspaceStore.getState().currentFen).toBe(KPK_ENDGAME_FEN);
  });

  it('BoardPanel falls back to start position and re-syncs workspace store if persisted FEN is invalid', async () => {
    useWorkspaceStore.getState().setCurrentFen('not-a-valid-fen');

    const { container } = await mount(createElement(BoardPanel));

    expect(container.querySelector('[data-square="a1"] [data-piece="wR"]')).not.toBeNull();
    expect(useWorkspaceStore.getState().currentFen).toBe(START_FEN);
  });

  it('Header renders Puzzles nav button with active state and invokes onNavigatePuzzles / onLeavePuzzles', async () => {
    const onNavigatePuzzles = vi.fn();
    const onLeavePuzzles = vi.fn();

    const { root, container } = await mount(
      createElement(Header, {
        puzzlesActive: false,
        onNavigatePuzzles,
        onLeavePuzzles,
      }),
    );

    const puzzlesBtn = Array.from(container.querySelectorAll('.top-nav-item')).find(
      (b) => b.textContent?.trim() === 'Puzzles',
    ) as HTMLButtonElement;
    expect(puzzlesBtn).toBeTruthy();
    expect(puzzlesBtn.className).not.toContain('active');

    await act(async () => {
      puzzlesBtn.click();
    });
    expect(onNavigatePuzzles).toHaveBeenCalledTimes(1);

    await act(async () => {
      root.render(
        createElement(Header, {
          puzzlesActive: true,
          onNavigatePuzzles,
          onLeavePuzzles,
        }),
      );
    });
    expect(puzzlesBtn.className).toContain('active');
    expect(puzzlesBtn.getAttribute('aria-current')).toBe('page');

    const analysisBtn = Array.from(container.querySelectorAll('.top-nav-item')).find(
      (b) => b.textContent?.trim() === 'Analysis',
    ) as HTMLButtonElement;
    await act(async () => {
      analysisBtn.click();
    });
    expect(onLeavePuzzles).toHaveBeenCalledTimes(1);
  });
});
