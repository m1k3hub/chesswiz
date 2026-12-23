import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement } from 'react';
import { useWorkspaceStore } from '@/state/workspace';
import { __resetPlayIdentity, setAuthoritativePlayUserId } from './playIdentity';
import { formatClockMs } from './ClockWidget';
import type { PlayMatch, PlayMove, PlaySeek } from '@/types';

const mockApi = vi.hoisted(() => ({
  submitMove: vi.fn(),
  listSeeks: vi.fn().mockResolvedValue([]),
  listMySeeks: vi.fn().mockResolvedValue([]),
  listMyGames: vi.fn().mockResolvedValue([]),
  listDatabases: vi.fn().mockResolvedValue([]),
  acceptSeek: vi.fn(),
  createSeek: vi.fn(),
  cancelSeek: vi.fn(),
  archiveMatch: vi.fn(),
  offerMatch: vi.fn().mockResolvedValue(undefined),
  respondOffer: vi.fn().mockResolvedValue(undefined),
  abortMatch: vi.fn(),
  resignMatch: vi.fn(),
  addTime: vi.fn().mockResolvedValue({ clocks: { whiteMs: 180_000, blackMs: 195_000 } }),
  chatMatch: vi.fn().mockResolvedValue({ side: 'w', name: 'Me', text: 'gg', ts: Date.now() }),
  getGameReview: vi.fn().mockResolvedValue({ status: 'none', matchId: 'm1' }),
  startGameReview: vi.fn().mockResolvedValue({ status: 'running', matchId: 'm1', completed: 0, total: 2 }),
  createAiMatch: vi.fn(),
}));

vi.mock('@/api/client', () => ({
  createApiClient: () => mockApi,
  getMatchPgnUrl: (matchId: string) => `/api/play/match/${encodeURIComponent(matchId)}/pgn`,
}));

import PlayBoardPanel from './PlayBoardPanel';
import ClockWidget from './ClockWidget';
import SeekLobby from './SeekLobby';

const mounted: Array<{ root: Root; container: HTMLDivElement }> = [];

function mount(element: ReturnType<typeof createElement>): HTMLDivElement {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  mounted.push({ root, container });
  act(() => { root.render(element); });
  act(() => {});
  return container;
}

function makeMatch(overrides: Partial<PlayMatch> = {}): PlayMatch {
  return {
    id: 'm1',
    variant: 'standard',
    timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
    rated: false,
    white: { id: 'user-me', name: 'Me', rating: 1500 },
    black: { id: 'user-opp', name: 'Opp', rating: 1500 },
    startFen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
    ply: 0,
    status: 'playing',
    result: null,
    clocks: { whiteMs: 180_000, blackMs: 180_000 },
    clockUpdatedAt: Date.now(),
    drawOfferSide: null,
    rematchOfferSide: null,
    ...overrides,
  };
}

beforeEach(() => {
  vi.clearAllMocks();
  sessionStorage.clear();
  __resetPlayIdentity();
  setAuthoritativePlayUserId('user-me');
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
  vi.useRealTimers();
  __resetPlayIdentity();
  sessionStorage.clear();
});

describe('PlayBoardPanel, ClockWidget, and SeekLobby regression tests', () => {
  it('catches up ALL missing plies in one render (reconnect / remount)', () => {
    const moves: PlayMove[] = [
      { ply: 1, san: 'e4', uci: 'e2e4', fen: 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1', clockMsAfter: 179000, latencyMs: 0 },
      { ply: 2, san: 'e5', uci: 'e7e5', fen: 'rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2', clockMsAfter: 179000, latencyMs: 0 },
      { ply: 3, san: 'Nf3', uci: 'g1f3', fen: 'rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq - 1 2', clockMsAfter: 178000, latencyMs: 0 },
      { ply: 4, san: 'Nc6', uci: 'b8c6', fen: 'r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3', clockMsAfter: 178000, latencyMs: 0 },
    ];
    useWorkspaceStore.getState().setActiveMatch(makeMatch({ ply: 4 }));
    useWorkspaceStore.getState().setActiveMatchMoves(moves);

    const container = mount(createElement(PlayBoardPanel));
    const cells = container.querySelectorAll('.scidb-move-list .move-cell');
    expect(cells).toHaveLength(4);
    expect(cells[3].textContent).toContain('Nc6');
  });

  it('remounts board cleanly on rematch with new startFen, reset submission counter, and flipped Black orientation', () => {
    mockApi.submitMove.mockResolvedValue({});
    useWorkspaceStore.getState().setActiveMatch(makeMatch({ id: 'm1' }));
    const container = mount(createElement(PlayBoardPanel));

    // White plays 1. e4 in match 1.
    act(() => { (container.querySelector('[data-square="e2"]') as HTMLElement).click(); });
    act(() => { (container.querySelector('[data-square="e4"]') as HTMLElement).click(); });
    expect(container.querySelectorAll('.move-cell')).toHaveLength(1);
    expect(mockApi.submitMove).toHaveBeenCalledWith('m1', 'e2e4');

    // Rematch m2 starts with swapped colors (local player is now Black) and custom Chess960 FEN.
    act(() => {
      useWorkspaceStore.getState().setActiveMatch(
        makeMatch({
          id: 'm2',
          variant: 'chess960',
          white: { id: 'user-opp', name: 'Opp', rating: 1500 },
          black: { id: 'user-me', name: 'Me', rating: 1500 },
          startFen: 'r4k1r/8/8/8/8/8/8/R2K3R w KQkq - 0 1',
        }),
      );
    });
    act(() => {});

    // Board should be reset (0 moves), flipped for Black (h1 top-left), and show new startFen pieces.
    expect(container.querySelectorAll('.move-cell')).toHaveLength(0);
    expect((container.querySelector('.scidb-square') as HTMLElement).dataset.square).toBe('h1');
    const whiteKingOnD1 = container.querySelector('[data-square="d1"] [data-piece="wK"], [data-square="d1"] .scidb-piece.white');
    expect(whiteKingOnD1).toBeTruthy();
  });

  it('prevents interaction on finished match boards and keeps post-game Rematch/PGN/Review controls visible', async () => {
    useWorkspaceStore.getState().setActiveMatch(
      makeMatch({ status: 'finished', result: { kind: 'resign', winner: 'b' } }),
    );
    const container = mount(createElement(PlayBoardPanel));
    act(() => { (container.querySelector('[data-square="e2"]') as HTMLElement).click(); });
    act(() => { (container.querySelector('[data-square="e4"]') as HTMLElement).click(); });
    expect(container.querySelectorAll('.move-cell')).toHaveLength(0);
    expect(container.querySelector('.play-result')?.textContent).toContain('resignation');
    expect(container.querySelector('.match-controls.post-game')).toBeTruthy();
    expect(container.querySelector('.rematch-btn')).toBeTruthy();
    expect(container.querySelector('.pgn-download-btn')).toBeTruthy();
    await act(async () => { await import('./GameReviewPanel'); });
    expect(container.querySelector('.game-review-panel')).toBeTruthy();
  });

  it('rolls back board moves cleanly when server emits match.takeback', () => {
    const moves: PlayMove[] = [
      { ply: 1, san: 'e4', uci: 'e2e4', fen: 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1', clockMsAfter: 179000, latencyMs: 0 },
      { ply: 2, san: 'e5', uci: 'e7e5', fen: 'rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2', clockMsAfter: 179000, latencyMs: 0 },
    ];
    const m = makeMatch({ ply: 2 });
    useWorkspaceStore.getState().setActiveMatch(m);
    useWorkspaceStore.getState().setActiveMatchMoves(moves);

    const container = mount(createElement(PlayBoardPanel));
    expect(container.querySelectorAll('.scidb-move-list .move-cell')).toHaveLength(2);

    act(() => {
      useWorkspaceStore.getState().applyMatchTakeback({ ...m, ply: 0 }, []);
    });
    act(() => {});
    expect(container.querySelectorAll('.scidb-move-list .move-cell')).toHaveLength(0);
  });

  it('renders spectator badge and read-only chat for spectators', () => {
    setAuthoritativePlayUserId('spectator-99');
    useWorkspaceStore.getState().setActiveMatch(makeMatch({ spectators: 5 }));
    const container = mount(createElement(PlayBoardPanel));
    expect(container.querySelector('.spectating-pill')?.textContent).toContain('Spectating');
    expect(container.querySelector('.spectator-badge')?.textContent).toContain('5');
    expect(container.querySelector('.match-chat-readonly')).toBeTruthy();
  });

  it('does not roll back a local move when WS already confirmed that ply before HTTP error arrived', async () => {
    let rejectMove!: (err: Error) => void;
    mockApi.submitMove.mockReturnValue(new Promise((_, rej) => { rejectMove = rej; }));
    useWorkspaceStore.getState().setActiveMatch(makeMatch({ id: 'm-race' }));
    const container = mount(createElement(PlayBoardPanel));

    act(() => { (container.querySelector('[data-square="e2"]') as HTMLElement).click(); });
    act(() => { (container.querySelector('[data-square="e4"]') as HTMLElement).click(); });
    expect(container.querySelectorAll('.move-cell')).toHaveLength(1);

    // Server confirms ply 1 over WS before HTTP promise rejects with timeout.
    act(() => {
      useWorkspaceStore.getState().appendActiveMatchMove({
        ply: 1, san: 'e4', uci: 'e2e4',
        fen: 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1',
        clockMsAfter: 179000, latencyMs: 0,
      });
    });

    await act(async () => {
      rejectMove(new Error('proxy timeout'));
      await Promise.resolve();
    });
    expect(container.querySelectorAll('.move-cell')).toHaveLength(1);
  });

  it('ClockWidget formats sub-60s times monotonically and stops ticking on finished/unlimited matches', () => {
    expect(formatClockMs(60_100)).toBe('1:01');
    expect(formatClockMs(60_000)).toBe('1:00');
    expect(formatClockMs(59_900)).toBe('59.9s');
    expect(formatClockMs(10_100)).toBe('10.1s');
    expect(formatClockMs(10_000)).toBe('10.0s');
    expect(formatClockMs(9_900)).toBe('9.9s');
    expect(formatClockMs(100)).toBe('0.1s');
    expect(formatClockMs(0)).toBe('0.0s');
    expect(formatClockMs(-200)).toBe('0.0s');

    vi.useFakeTimers();
    const timerSpy = vi.spyOn(globalThis, 'setTimeout');
    mount(createElement(ClockWidget, {
      match: makeMatch({ status: 'finished', result: { kind: 'resign', winner: 'w' } }),
      myColor: 'w',
    }));
    expect(timerSpy).not.toHaveBeenCalled();

    mount(createElement(ClockWidget, {
      match: makeMatch({ timeControl: { kind: 'unlimited', baseSeconds: 0, incrementSeconds: 0 } }),
      myColor: 'w',
    }));
    expect(timerSpy).not.toHaveBeenCalled();
  });

  it('wakes on visible clock boundaries and switches to tenths at one minute', () => {
    vi.useFakeTimers();
    const timer = vi.spyOn(globalThis, 'setTimeout');
    const container = mount(createElement(ClockWidget, {
      match: makeMatch({ clocks: { whiteMs: 61_000, blackMs: 61_000 }, clockUpdatedAt: Date.now() }),
      myColor: 'w',
    }));
    const time = () => container.querySelector('.clock-row.mine .clock-time')?.textContent;
    expect(time()).toBe('1:01');
    expect(timer).toHaveBeenLastCalledWith(expect.any(Function), 1000);
    act(() => { vi.advanceTimersByTime(1000); });
    expect(time()).toBe('1:00');
    act(() => { vi.advanceTimersByTime(1); });
    expect(time()).toBe('59.9s');
    act(() => { vi.advanceTimersByTime(100); });
    expect(time()).toBe('59.8s');
  });

  it('SeekLobby.handleAccept immediately enters the returned PlayMatch even without WS match.paired', async () => {
    const seek: PlaySeek = {
      id: 'seek-1',
      owner: { id: 'user-opp', name: 'Opp', rating: 1500 },
      timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
      variant: 'chess960',
      rated: false,
      color: 'w',
      ratingRange: null,
      createdAt: Date.now(),
    };
    const returnedMatch = makeMatch({ id: 'match-direct', variant: 'chess960' });
    mockApi.listSeeks.mockResolvedValue([seek]);
    mockApi.acceptSeek.mockResolvedValue(returnedMatch);

    const container = mount(createElement(SeekLobby));
    await act(async () => {});
    const acceptBtn = container.querySelector('.seek-row .small-btn') as HTMLButtonElement;
    expect(acceptBtn).toBeTruthy();
    await act(async () => { acceptBtn.click(); });
    await act(async () => {});

    expect(useWorkspaceStore.getState().activeMatchId).toBe('match-direct');
    expect(useWorkspaceStore.getState().activeMatch?.variant).toBe('chess960');
  });

  it('SeekLobby disables Rated and Archive controls when auth is disabled (public beta)', async () => {
    mockApi.listSeeks.mockResolvedValue([]);
    mockApi.listMyGames.mockResolvedValue([
      makeMatch({ id: 'm-fin', status: 'finished', result: { kind: 'resign', winner: 'w' } }),
    ]);
    mockApi.createSeek.mockResolvedValue({
      id: 's-new',
      owner: { id: 'user-me', name: 'Me', rating: 1500 },
      timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
      variant: 'standard',
      rated: false,
      color: 'random',
      ratingRange: null,
      createdAt: Date.now(),
    });

    const container = mount(createElement(SeekLobby));
    await act(async () => {});

    const ratedInput = container.querySelector('.lobby-check input[type="checkbox"]') as HTMLInputElement;
    expect(ratedInput).toBeTruthy();
    expect(ratedInput.disabled).toBe(true);
    expect(ratedInput.checked).toBe(false);
    expect(container.textContent).toContain('sign in required');

    const archiveBtn = Array.from(container.querySelectorAll('button')).find((b) => b.textContent === 'Archive') as HTMLButtonElement;
    expect(archiveBtn).toBeTruthy();
    expect(archiveBtn.disabled).toBe(true);

    const createBtn = container.querySelector('.primary-btn') as HTMLButtonElement;
    await act(async () => { createBtn.click(); });
    expect(mockApi.createSeek).toHaveBeenCalledWith(expect.objectContaining({ rated: false }));
  });
});
