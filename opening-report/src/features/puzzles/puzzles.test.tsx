import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement } from 'react';
import { __resetPlayIdentity } from '@/features/play/playIdentity';
import { PuzzlesPage } from './PuzzlesPage';
import { PuzzleTrainer } from './PuzzleTrainer';
import { PuzzleStreak } from './PuzzleStreak';
import { PuzzleStorm } from './PuzzleStorm';
import { PuzzleRacer } from './PuzzleRacer';
import { PuzzleDashboard } from './PuzzleDashboard';
import { RACER_WS_DOM_EVENT } from '@/features/play/playSocket';
import {
  PuzzleApiError,
  getNextPuzzle,
  getPuzzleHint,
  readPuzzleCsrfCookie,
  submitPuzzleStep,
  type PuzzleCurrentUser,
  type PuzzlePayload,
  type RaceSummary,
} from './puzzleApi';

const mounted: Array<{ root: Root; container: HTMLDivElement }> = [];

async function mount(element: ReturnType<typeof createElement>): Promise<HTMLDivElement> {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  mounted.push({ root, container });
  await act(async () => {
    root.render(element);
  });
  await flushMicrotasks();
  return container;
}

async function flushMicrotasks(rounds = 4): Promise<void> {
  for (let i = 0; i < rounds; i++) {
    await act(async () => {
      await Promise.resolve();
    });
  }
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function clickEl(el: Element | null): void {
  expect(el).toBeTruthy();
  act(() => {
    (el as HTMLElement).click();
  });
}

async function playBoardMove(container: HTMLElement, from: string, to: string): Promise<void> {
  const fromEl = container.querySelector(`[data-square="${from}"]`) as HTMLElement | null;
  const toEl = container.querySelector(`[data-square="${to}"]`) as HTMLElement | null;
  expect(fromEl).toBeTruthy();
  expect(toEl).toBeTruthy();
  await act(async () => {
    fromEl!.click();
  });
  await act(async () => {
    toEl!.click();
  });
  await flushMicrotasks();
}

const signedInUser: PuzzleCurrentUser = {
  id: 'u-alice',
  username: 'AliceTactician',
  displayName: 'Alice Tactician',
};

// Multi-ply Mate-in-2 (White to move): 1. Qe8 Rxe8 2. Rxe8#
const MULTI_PLY_PUZZLE: PuzzlePayload = {
  id: 'cw-m2-001',
  fen: '5rk1/5ppp/8/8/8/8/4QPPP/4R1K1 b - - 0 1',
  setupMove: 'f7f6',
  fenAfterSetup: '5rk1/5ppp/8/8/8/8/4QPPP/4R1K1 w - - 0 1',
  toMove: 'w',
  rating: 1540,
  themes: ['mateIn2', 'backRankMate', 'sacrifice'],
  solutionPlies: 3,
  openingTags: 'Sicilian_Defense',
  gameUrl: null,
};

const MULTI_PLY_AFTER_REPLY_FEN = '4r1k1/5ppp/8/8/8/8/5PPP/4R1K1 w - - 0 2';

// Black-to-move Mate-in-1: 1... Ra1#
const BLACK_PUZZLE: PuzzlePayload = {
  id: 'cw-b1-002',
  fen: 'r5k1/5ppp/8/8/8/8/5PPP/6K1 w - - 0 1',
  setupMove: 'h2h3',
  fenAfterSetup: 'r5k1/5ppp/8/8/8/8/5PPP/6K1 b - - 0 1',
  toMove: 'b',
  rating: 1120,
  themes: ['mateIn1', 'backRankMate'],
  solutionPlies: 1,
  openingTags: null,
  gameUrl: null,
};

// Simple White Mate-in-1: 1. Re8#
const WHITE_M1_PUZZLE: PuzzlePayload = {
  id: 'cw-w1-003',
  fen: '6k1/5ppp/8/8/8/8/5PPP/4R1K1 b - - 0 1',
  setupMove: 'h7h6',
  fenAfterSetup: '6k1/5ppp/8/8/8/8/5PPP/4R1K1 w - - 0 1',
  toMove: 'w',
  rating: 980,
  themes: ['mateIn1', 'backRankMate'],
  solutionPlies: 1,
  openingTags: null,
  gameUrl: null,
};

const THEMES_PAYLOAD = {
  themes: [
    { id: 'mateIn1', label: 'Mate in 1', count: 40 },
    { id: 'mateIn2', label: 'Mate in 2', count: 35 },
    { id: 'fork', label: 'Fork', count: 28 },
    { id: 'pin', label: 'Pin', count: 22 },
  ],
  total: 160,
};

beforeEach(() => {
  vi.clearAllMocks();
  __resetPlayIdentity();
  sessionStorage.clear();
  localStorage.clear();
  document.cookie = 'cw_csrf=puzzle-csrf-token-99; path=/';
});

afterEach(() => {
  while (mounted.length > 0) {
    const entry = mounted.pop()!;
    act(() => {
      entry.root.unmount();
    });
    entry.container.remove();
  }
  sessionStorage.clear();
  localStorage.clear();
  document.cookie = 'cw_csrf=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/';
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

describe('puzzleApi helpers, headers & FastAPI error parsing', () => {
  it('sends credentials: include, X-CW-CSRF on POST, and X-Play-Guest-Token for guests only', async () => {
    expect(readPuzzleCsrfCookie()).toBe('puzzle-csrf-token-99');
    sessionStorage.setItem('scidb-play-guest-token', 'guest-signed-tok-123');

    const fetchMock = vi
      .fn()
      .mockResolvedValueOnce(
        jsonResponse({
          correct: true,
          complete: true,
          failed: false,
          replyUci: null,
          replySan: null,
          fenAfter: null,
          nextPlyIndex: 1,
        }),
      )
      .mockResolvedValueOnce(
        jsonResponse({
          correct: true,
          complete: true,
          failed: false,
          replyUci: null,
          replySan: null,
          fenAfter: null,
          nextPlyIndex: 1,
        }),
      );
    vi.stubGlobal('fetch', fetchMock);

    // Guest POST includes BOTH X-CW-CSRF and X-Play-Guest-Token.
    await submitPuzzleStep('cw-w1-003', { uci: 'e1e8', plyIndex: 0, mode: 'casual' }, { isGuest: true });
    const [guestUrl, guestInit] = fetchMock.mock.calls[0] as [string, RequestInit];
    expect(guestUrl).toContain('/api/puzzles/cw-w1-003/step');
    expect(guestInit.credentials).toBe('include');
    const guestHeaders = guestInit.headers as Record<string, string>;
    expect(guestHeaders['X-CW-CSRF']).toBe('puzzle-csrf-token-99');
    expect(guestHeaders['X-Play-Guest-Token']).toBe('guest-signed-tok-123');

    // Signed-in POST includes X-CW-CSRF and omits X-Play-Guest-Token.
    await submitPuzzleStep('cw-w1-003', { uci: 'e1e8', plyIndex: 0, mode: 'rated' }, { isGuest: false });
    const [, userInit] = fetchMock.mock.calls[1] as [string, RequestInit];
    const userHeaders = userInit.headers as Record<string, string>;
    expect(userHeaders['X-CW-CSRF']).toBe('puzzle-csrf-token-99');
    expect(userHeaders['X-Play-Guest-Token']).toBeUndefined();
  });

  it('parses FastAPI detail.message cleanly into PuzzleApiError and builds query params', async () => {
    const fetchMock = vi
      .fn()
      .mockResolvedValueOnce(
        jsonResponse({ detail: { code: 'puzzle_not_found', message: 'Puzzle does not exist' } }, 404),
      )
      .mockResolvedValueOnce(jsonResponse({ puzzle: WHITE_M1_PUZZLE, userRating: null }))
      .mockResolvedValueOnce(jsonResponse({ fromSquare: 'e1' }));
    vi.stubGlobal('fetch', fetchMock);

    await expect(getPuzzleHint('missing-id', 0)).rejects.toMatchObject({
      name: 'PuzzleApiError',
      status: 404,
      message: 'Puzzle does not exist',
      detail: 'Puzzle does not exist',
      code: 'puzzle_not_found',
    });

    await getNextPuzzle({ theme: 'fork', mode: 'rated', minRating: 1200, maxRating: 1700, exclude: ['a', 'b'] });
    const nextUrl = String(fetchMock.mock.calls[1][0]);
    expect(nextUrl).toContain('/api/puzzles/next?');
    expect(nextUrl).toContain('theme=fork');
    expect(nextUrl).toContain('mode=rated');
    expect(nextUrl).toContain('minRating=1200');
    expect(nextUrl).toContain('maxRating=1700');
    expect(nextUrl).toContain('exclude=a%2Cb');

    const hint = await getPuzzleHint('cw-w1-003', 2);
    expect(hint.fromSquare).toBe('e1');
    expect(String(fetchMock.mock.calls[2][0])).toContain('/api/puzzles/cw-w1-003/hint?plyIndex=2');

    // Verify instanceof error class
    expect(new PuzzleApiError(400, 'Bad move')).toBeInstanceOf(Error);
  });
});

describe('PuzzleTrainer — multi-ply solve, auto-reply, rating delta, hint, fail, solution & analyze', () => {
  it('solves a multi-ply puzzle with opponent auto-reply and displays rated Elo delta', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.endsWith('/api/puzzles/themes')) return jsonResponse(THEMES_PAYLOAD);
      if (url.includes('/api/puzzles/next')) {
        return jsonResponse({
          puzzle: MULTI_PLY_PUZZLE,
          userRating: { rating: 1520, rd: 65, games: 18 },
        });
      }
      if (url.endsWith('/api/puzzles/cw-m2-001/step')) {
        const body = JSON.parse(String(init?.body || '{}')) as { uci: string; plyIndex: number };
        expect((init?.headers as Record<string, string>)['X-CW-CSRF']).toBe('puzzle-csrf-token-99');
        expect(init?.credentials).toBe('include');

        if (body.plyIndex === 0 && body.uci === 'e2e8') {
          return jsonResponse({
            correct: true,
            complete: false,
            failed: false,
            replyUci: 'f8e8',
            replySan: 'Rxe8',
            fenAfter: MULTI_PLY_AFTER_REPLY_FEN,
            nextPlyIndex: 2,
          });
        }
        if (body.plyIndex === 2 && body.uci === 'e1e8') {
          return jsonResponse({
            correct: true,
            complete: true,
            failed: false,
            replyUci: null,
            replySan: null,
            fenAfter: '4R1k1/5ppp/8/8/8/8/5PPP/6K1 b - - 0 2',
            nextPlyIndex: 3,
            solution: ['e2e8', 'f8e8', 'e1e8'],
            ratingChange: { before: 1520, after: 1534, delta: 14 },
          });
        }
      }
      return jsonResponse({ detail: `Unexpected URL ${url}` }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const onAnalyzeFen = vi.fn();
    const onOpenAuth = vi.fn();

    const container = await mount(
      createElement(PuzzleTrainer, {
        currentUser: signedInUser,
        onNavigate,
        onAnalyzeFen,
        onOpenAuth,
      }),
    );

    expect(container.textContent).toContain('Find the best move for White');
    expect(container.textContent).toContain('1520');
    // Theme tags must stay hidden before solve/fail so tactic isn't spoiled.
    expect(container.querySelector('[data-testid="puzzle-theme-tags"]')).toBeNull();

    // Move 1: Qe8 (e2 -> e8)
    await playBoardMove(container, 'e2', 'e8');
    expect(container.textContent).toContain('Good move! Keep going…');

    // Move 2: Rxe8# (e1 -> e8), now legal after opponent's f8e8 auto-reply was applied!
    await playBoardMove(container, 'e1', 'e8');
    expect(container.textContent).toContain('Solved!');
    expect(container.querySelector('[data-testid="puzzle-rating-delta"]')?.textContent).toBe('+14');
    expect(container.querySelector('[data-testid="puzzle-rating-card"]')?.textContent).toContain('1534');
    // Theme tags now revealed after solve.
    expect(container.querySelector('[data-testid="puzzle-theme-tags"]')?.textContent).toContain('Mate in 2');
  });

  it('supports guest CTA, Black auto-flip, Hint, wrong move fail + View Solution + Analyze callback', async () => {
    sessionStorage.setItem('scidb-play-guest-token', 'guest-tok-xyz');

    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.endsWith('/api/puzzles/themes')) return jsonResponse(THEMES_PAYLOAD);
      if (url.includes('/api/puzzles/next')) {
        return jsonResponse({ puzzle: BLACK_PUZZLE, userRating: null });
      }
      if (url.includes('/api/puzzles/cw-b1-002/hint')) {
        return jsonResponse({ fromSquare: 'a8' });
      }
      if (url.endsWith('/api/puzzles/cw-b1-002/step')) {
        const body = JSON.parse(String(init?.body || '{}')) as { uci: string; hintUsed?: boolean };
        expect(body.hintUsed).toBe(true);
        return jsonResponse({
          correct: false,
          complete: false,
          failed: true,
          replyUci: null,
          replySan: null,
          fenAfter: null,
          nextPlyIndex: 0,
          expectedUci: 'a8a1',
          solution: ['a8a1'],
        });
      }
      return jsonResponse({ detail: `Unexpected URL ${url}` }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const onAnalyzeFen = vi.fn();
    const onOpenAuth = vi.fn();

    const container = await mount(
      createElement(PuzzleTrainer, {
        currentUser: null,
        onNavigate,
        onAnalyzeFen,
        onOpenAuth,
      }),
    );

    // Board auto-flips to Black (top-left square is h1 when flipped).
    const firstSquare = container.querySelector('.scidb-square')?.getAttribute('data-square');
    expect(firstSquare).toBe('h1');
    expect(container.textContent).toContain('Find the best move for Black');

    // Guest CTA triggers register auth modal.
    const guestBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Sign in to track rated puzzle Elo'),
    );
    expect(guestBtn).toBeTruthy();
    clickEl(guestBtn ?? null);
    expect(onOpenAuth).toHaveBeenCalledWith('register');

    // Hint button fetches /hint and displays target square message.
    const hintBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Hint'),
    );
    clickEl(hintBtn ?? null);
    await flushMicrotasks();
    expect(container.querySelector('[data-testid="puzzle-hint-banner"]')?.textContent).toContain(
      'Try moving the piece on a8',
    );

    // Wrong move g7 -> g6 triggers failed state + rolls back board.
    await playBoardMove(container, 'g7', 'g6');
    expect(container.textContent).toContain('Not quite — try again or view solution');

    // View Solution plays Ra1# onto board and displays SAN solution.
    const solBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('View Solution'),
    );
    clickEl(solBtn ?? null);
    await flushMicrotasks();
    expect(container.querySelector('[data-testid="puzzle-solution-box"]')?.textContent).toContain('Ra1#');

    // Analyze Position passes the live FEN (with Ra1# applied) to onAnalyzeFen.
    const analyzeBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Analyze Position'),
    );
    clickEl(analyzeBtn ?? null);
    expect(onAnalyzeFen).toHaveBeenCalledTimes(1);
    expect(onAnalyzeFen.mock.calls[0][0]).toContain('r5K1');
  });

  it('loads Daily Puzzle via PuzzlesPage subRoute="daily" and navigates sub-tabs cleanly', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.endsWith('/api/puzzles/themes')) return jsonResponse(THEMES_PAYLOAD);
      if (url.endsWith('/api/puzzles/daily')) {
        return jsonResponse({
          puzzle: WHITE_M1_PUZZLE,
          date: '2026-12-12',
          alreadySolved: true,
        });
      }
      return jsonResponse({ detail: 'Not found' }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const container = await mount(
      createElement(PuzzlesPage, {
        subRoute: 'daily',
        currentUser: signedInUser,
        onNavigate,
        onAnalyzeFen: vi.fn(),
        onOpenAuth: vi.fn(),
      }),
    );

    expect(container.textContent).toContain('Daily Puzzle · 2026-12-12');
    expect(container.textContent).toContain('Solved today');

    const activeTab = container.querySelector('.puzzles-subnav-item[aria-current="page"]');
    expect(activeTab?.textContent).toContain('Daily Puzzle');

    const stormTab = Array.from(container.querySelectorAll('.puzzles-subnav-item')).find((el) =>
      el.textContent?.includes('Puzzle Storm'),
    );
    clickEl(stormTab ?? null);
    expect(onNavigate).toHaveBeenCalledWith('/puzzles/storm');
  });
});

describe('PuzzleStreak — start, solve auto-advance, 1-miss-ends-run & leaderboard', () => {
  it('starts a streak, advances on solve, ends immediately on 1 mistake with clickable missed puzzle', async () => {
    let leaderboardCalls = 0;
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.includes('/api/puzzles/runs/leaderboard?mode=streak')) {
        leaderboardCalls += 1;
        return jsonResponse({
          mode: 'streak',
          entries: [
            {
              rank: 1,
              userId: 'u-bob',
              username: 'StreakKing',
              score: 24,
              bestCombo: 24,
              solvedCount: 24,
              finishedAt: 1765000000000,
            },
          ],
        });
      }
      if (url.endsWith('/api/puzzles/runs') && init?.method === 'POST') {
        expect((init.headers as Record<string, string>)['X-CW-CSRF']).toBe('puzzle-csrf-token-99');
        return jsonResponse({
          run: {
            id: 'run-streak-1',
            mode: 'streak',
            score: 0,
            combo: 0,
            bestCombo: 0,
            solvedCount: 0,
            mistakes: 0,
            durationSec: null,
            startedAt: Date.now(),
            active: true,
          },
          puzzle: WHITE_M1_PUZZLE,
        });
      }
      if (url.endsWith('/api/puzzles/cw-w1-003/step')) {
        return jsonResponse({
          correct: true,
          complete: true,
          failed: false,
          replyUci: null,
          replySan: null,
          fenAfter: '4R1k1/5ppp/8/8/8/8/5PPP/6K1 b - - 1 1',
          nextPlyIndex: 1,
          run: {
            id: 'run-streak-1',
            mode: 'streak',
            score: 1,
            combo: 1,
            bestCombo: 1,
            solvedCount: 1,
            mistakes: 0,
            durationSec: null,
            startedAt: Date.now(),
            active: true,
          },
        });
      }
      if (url.endsWith('/api/puzzles/runs/run-streak-1/next')) {
        return jsonResponse({
          run: {
            id: 'run-streak-1',
            mode: 'streak',
            score: 1,
            combo: 1,
            bestCombo: 1,
            solvedCount: 1,
            mistakes: 0,
            durationSec: null,
            startedAt: Date.now(),
            active: true,
          },
          puzzle: BLACK_PUZZLE,
        });
      }
      if (url.endsWith('/api/puzzles/cw-b1-002/step')) {
        return jsonResponse({
          correct: false,
          complete: false,
          failed: true,
          replyUci: null,
          replySan: null,
          fenAfter: null,
          nextPlyIndex: 0,
          expectedUci: 'a8a1',
          solution: ['a8a1'],
          run: {
            id: 'run-streak-1',
            mode: 'streak',
            score: 1,
            combo: 0,
            bestCombo: 1,
            solvedCount: 1,
            mistakes: 1,
            durationSec: null,
            startedAt: Date.now(),
            finishedAt: Date.now(),
            active: false,
          },
        });
      }
      return jsonResponse({ detail: `Unexpected ${url}` }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const container = await mount(
      createElement(PuzzleStreak, {
        currentUser: signedInUser,
        onNavigate,
        onAnalyzeFen: vi.fn(),
        onOpenAuth: vi.fn(),
      }),
    );

    expect(container.querySelector('[data-testid="streak-leaderboard"]')?.textContent).toContain(
      'StreakKing',
    );

    // Start Streak
    const startBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Start Streak'),
    );
    clickEl(startBtn ?? null);
    await flushMicrotasks();

    expect(container.querySelector('[data-testid="streak-counter"]')?.textContent).toContain('0');

    // Solve puzzle 1 (Re8#) -> auto-advances to BLACK_PUZZLE with streak 1.
    await playBoardMove(container, 'e1', 'e8');
    expect(container.querySelector('[data-testid="streak-counter"]')?.textContent).toContain('1');
    expect(container.textContent).toContain('Find the best move for Black');

    // Miss puzzle 2 (g7 -> g6) -> immediately ends streak and shows missed puzzle link!
    await playBoardMove(container, 'g7', 'g6');
    expect(container.querySelector('[data-testid="puzzle-streak-summary"]')).toBeTruthy();
    expect(container.querySelector('[data-testid="streak-final-score"]')?.textContent).toContain('1');

    const missedLink = container.querySelector('[data-testid="streak-missed-puzzle"] .puzzle-link-btn');
    clickEl(missedLink);
    expect(onNavigate).toHaveBeenCalledWith('/puzzles/cw-b1-002');
    expect(leaderboardCalls).toBeGreaterThanOrEqual(2);
  });
});

describe('PuzzleStorm — live countdown, combo bonus, miss penalty, auto-finish & unmount cleanup', () => {
  it('runs 3:00 timer, applies +3s bonus and -10s penalty, and calls /finish at 0:00', async () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date('2026-12-12T12:00:00Z'));

    let finishCalls = 0;
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.includes('/api/puzzles/runs/leaderboard?mode=storm')) {
        return jsonResponse({
          mode: 'storm',
          entries: [
            {
              rank: 1,
              userId: 'u-storm',
              username: 'BoltMaster',
              score: 48,
              bestCombo: 22,
              solvedCount: 48,
              finishedAt: 1765000000000,
            },
          ],
        });
      }
      if (url.endsWith('/api/puzzles/runs') && init?.method === 'POST') {
        return jsonResponse({
          run: {
            id: 'run-storm-7',
            mode: 'storm',
            score: 0,
            combo: 0,
            bestCombo: 0,
            solvedCount: 0,
            mistakes: 0,
            durationSec: 180,
            startedAt: Date.now(),
            active: true,
          },
          puzzle: WHITE_M1_PUZZLE,
        });
      }
      if (url.endsWith('/api/puzzles/cw-w1-003/step')) {
        return jsonResponse({
          correct: true,
          complete: true,
          failed: false,
          replyUci: null,
          replySan: null,
          fenAfter: '4R1k1/5ppp/8/8/8/8/5PPP/6K1 b - - 1 1',
          nextPlyIndex: 1,
          timeBonusSec: 3,
          run: {
            id: 'run-storm-7',
            mode: 'storm',
            score: 5,
            combo: 5,
            bestCombo: 5,
            solvedCount: 5,
            mistakes: 0,
            durationSec: 180,
            startedAt: Date.now(),
            active: true,
          },
        });
      }
      if (url.endsWith('/api/puzzles/runs/run-storm-7/next')) {
        return jsonResponse({
          run: {
            id: 'run-storm-7',
            mode: 'storm',
            score: 5,
            combo: 5,
            bestCombo: 5,
            solvedCount: 5,
            mistakes: 0,
            durationSec: 180,
            startedAt: Date.now(),
            active: true,
          },
          puzzle: BLACK_PUZZLE,
        });
      }
      if (url.endsWith('/api/puzzles/cw-b1-002/step')) {
        return jsonResponse({
          correct: false,
          complete: false,
          failed: true,
          replyUci: null,
          replySan: null,
          fenAfter: null,
          nextPlyIndex: 0,
          expectedUci: 'a8a1',
          run: {
            id: 'run-storm-7',
            mode: 'storm',
            score: 5,
            combo: 0,
            bestCombo: 5,
            solvedCount: 5,
            mistakes: 1,
            durationSec: 180,
            startedAt: Date.now(),
            active: true,
          },
        });
      }
      if (url.endsWith('/api/puzzles/runs/run-storm-7/finish')) {
        finishCalls += 1;
        expect((init?.headers as Record<string, string>)['X-CW-CSRF']).toBe('puzzle-csrf-token-99');
        return jsonResponse({
          run: {
            id: 'run-storm-7',
            mode: 'storm',
            score: 5,
            combo: 0,
            bestCombo: 5,
            solvedCount: 5,
            mistakes: 1,
            durationSec: 180,
            startedAt: Date.now() - 180_000,
            finishedAt: Date.now(),
            active: false,
          },
          personalBest: 12,
        });
      }
      return jsonResponse({ detail: `Unexpected ${url}` }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const container = await mount(
      createElement(PuzzleStorm, {
        currentUser: signedInUser,
        onNavigate: vi.fn(),
        onAnalyzeFen: vi.fn(),
        onOpenAuth: vi.fn(),
      }),
    );

    expect(container.querySelector('[data-testid="storm-leaderboard"]')?.textContent).toContain(
      'BoltMaster',
    );

    // Start 3:00 Storm
    const startBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Start 3:00 Storm'),
    );
    clickEl(startBtn ?? null);
    await flushMicrotasks();

    expect(container.querySelector('[data-testid="storm-timer"]')?.textContent).toBe('3:00');

    // Advance 5 seconds -> 2:55
    await act(async () => {
      vi.advanceTimersByTime(5000);
    });
    expect(container.querySelector('[data-testid="storm-timer"]')?.textContent).toBe('2:55');

    // Solve puzzle -> +3s bonus flash -> 2:58
    await playBoardMove(container, 'e1', 'e8');
    expect(container.querySelector('[data-testid="storm-flash"]')?.textContent).toBe('+3s');
    expect(container.querySelector('[data-testid="storm-timer"]')?.textContent).toBe('2:58');

    // Wrong move -> -10s red flash -> 2:48
    await playBoardMove(container, 'g7', 'g6');
    expect(container.querySelector('[data-testid="storm-flash"]')?.textContent).toBe('-10s');
    expect(container.querySelector('[data-testid="storm-timer"]')?.textContent).toBe('2:48');

    // Advance remaining 168 seconds -> timer hits 0:00 and automatically calls /finish once!
    await act(async () => {
      vi.advanceTimersByTime(169_000);
    });
    await flushMicrotasks();

    expect(finishCalls).toBe(1);
    expect(container.querySelector('[data-testid="puzzle-storm-summary"]')).toBeTruthy();
    expect(container.querySelector('[data-testid="storm-final-score"]')?.textContent).toBe('5');
    expect(container.querySelector('[data-testid="storm-final-accuracy"]')?.textContent).toBe('83%');
    expect(container.querySelector('[data-testid="storm-final-combo"]')?.textContent).toBe('5');
    expect(container.querySelector('[data-testid="storm-solved-list"]')?.textContent).toContain(
      '#cw-w1-003',
    );
  });

  it('clears countdown interval cleanly on unmount without calling /finish afterwards', async () => {
    vi.useFakeTimers();
    let finishCalls = 0;
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.includes('/api/puzzles/runs/leaderboard')) {
        return jsonResponse({ mode: 'storm', entries: [] });
      }
      if (url.endsWith('/api/puzzles/runs') && init?.method === 'POST') {
        return jsonResponse({
          run: {
            id: 'run-storm-unmount',
            mode: 'storm',
            score: 0,
            combo: 0,
            bestCombo: 0,
            solvedCount: 0,
            mistakes: 0,
            durationSec: 180,
            startedAt: Date.now(),
            active: true,
          },
          puzzle: WHITE_M1_PUZZLE,
        });
      }
      if (url.endsWith('/finish')) {
        finishCalls += 1;
        return jsonResponse({ run: { active: false }, personalBest: 0 });
      }
      return jsonResponse({}, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const container = await mount(
      createElement(PuzzleStorm, {
        currentUser: signedInUser,
        onNavigate: vi.fn(),
        onAnalyzeFen: vi.fn(),
        onOpenAuth: vi.fn(),
      }),
    );

    const startBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Start 3:00 Storm'),
    );
    clickEl(startBtn ?? null);
    await flushMicrotasks();

    // Unmount immediately while Storm timer is active.
    const entry = mounted.pop()!;
    act(() => {
      entry.root.unmount();
    });
    entry.container.remove();

    await act(async () => {
      vi.advanceTimersByTime(200_000);
    });
    expect(finishCalls).toBe(0);
  });
});

describe('PuzzleDashboard — rating summary, badges, theme drill & recent puzzles', () => {
  it('renders rating, Best Streak/Storm, theme progress bars, and recent puzzles with clickable links', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.endsWith('/api/puzzles/dashboard')) {
        return jsonResponse({
          rating: {
            rating: 1685,
            rd: 58,
            games: 42,
            wins: 31,
            losses: 11,
            provisional: false,
          },
          bestStreak: 18,
          bestStorm: 34,
          byTheme: [
            { theme: 'fork', solved: 12, failed: 3, pct: 80 },
            { theme: 'mateIn2', solved: 7, failed: 5, pct: 58 },
          ],
          recent: [
            {
              puzzleId: 'cw0101',
              solved: true,
              rating: 1710,
              ratingDelta: 15,
              themes: ['fork', 'middlegame'],
              mode: 'rated',
              createdAt: 1765000000000,
            },
            {
              puzzleId: 'cw0099',
              solved: false,
              rating: 1740,
              ratingDelta: -11,
              themes: ['pin'],
              mode: 'rated',
              createdAt: 1764900000000,
            },
          ],
        });
      }
      return jsonResponse({ detail: 'Not found' }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const onDrillTheme = vi.fn();

    const container = await mount(
      createElement(PuzzleDashboard, {
        currentUser: signedInUser,
        onNavigate,
        onDrillTheme,
        onOpenAuth: vi.fn(),
      }),
    );

    expect(container.querySelector('[data-testid="dashboard-rating-value"]')?.textContent).toBe('1685');
    expect(container.querySelector('[data-testid="dashboard-best-streak"]')?.textContent).toContain('18');
    expect(container.querySelector('[data-testid="dashboard-best-storm"]')?.textContent).toContain('34');

    // Theme performance progress bar click drills that theme.
    const forkRow = container.querySelector('[data-testid="dashboard-theme-fork"]');
    expect(forkRow?.textContent).toContain('Fork');
    expect(forkRow?.textContent).toContain('80%');
    expect(forkRow?.querySelector('progress')?.getAttribute('value')).toBe('80');
    clickEl(forkRow);
    expect(onDrillTheme).toHaveBeenCalledWith('fork');

    // Recent puzzles link navigates to /puzzles/:id.
    const recentBtn = Array.from(
      container.querySelectorAll('[data-testid="dashboard-recent"] .puzzle-link-btn'),
    ).find((b) => b.textContent?.includes('#cw0101'));
    clickEl(recentBtn ?? null);
    expect(onNavigate).toHaveBeenCalledWith('/puzzles/cw0101');
  });

  it('drills a clicked Dashboard theme into PuzzleTrainer and loads direct /puzzles/:id routes', async () => {
    const requestedUrls: string[] = [];
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      requestedUrls.push(url);
      if (url.endsWith('/api/puzzles/dashboard')) {
        return jsonResponse({
          rating: { rating: 1550, rd: 70, games: 10, wins: 7, losses: 3, provisional: false },
          bestStreak: 6,
          bestStorm: 14,
          byTheme: [{ theme: 'fork', solved: 5, failed: 2, pct: 71 }],
          recent: [],
        });
      }
      if (url.endsWith('/api/puzzles/themes')) return jsonResponse(THEMES_PAYLOAD);
      if (url.includes('/api/puzzles/next')) {
        return jsonResponse({ puzzle: WHITE_M1_PUZZLE, userRating: { rating: 1550, rd: 70, games: 10 } });
      }
      if (url.endsWith('/api/puzzles/cw0042')) {
        return jsonResponse({ puzzle: { ...WHITE_M1_PUZZLE, id: 'cw0042' } });
      }
      return jsonResponse({ detail: 'Not found' }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    let currentSubRoute = 'dashboard';
    const onNavigate = vi.fn((path: string) => {
      currentSubRoute = path.replace(/^\/puzzles\/?/, '');
    });

    const container = document.createElement('div');
    document.body.appendChild(container);
    const root = createRoot(container);
    mounted.push({ root, container });

    const renderPage = async () => {
      await act(async () => {
        root.render(
          createElement(PuzzlesPage, {
            subRoute: currentSubRoute,
            currentUser: signedInUser,
            onNavigate,
            onAnalyzeFen: vi.fn(),
            onOpenAuth: vi.fn(),
          }),
        );
      });
      await flushMicrotasks();
    };

    await renderPage();
    clickEl(container.querySelector('[data-testid="dashboard-theme-fork"]'));
    expect(onNavigate).toHaveBeenCalledWith('/puzzles');
    await renderPage();

    expect(requestedUrls.some((u) => u.includes('/api/puzzles/next') && u.includes('theme=fork'))).toBe(true);

    // Direct puzzle ID route
    currentSubRoute = 'cw0042';
    await renderPage();
    expect(requestedUrls.some((u) => u.endsWith('/api/puzzles/cw0042'))).toBe(true);
    expect(container.querySelector('[data-testid="puzzle-metadata-card"]')?.textContent).toContain('#cw0042');
  });

  it('supports Retry, quick theme filter pills, and Rated/Casual toggle without reloading active puzzle', async () => {
    const stepModes: string[] = [];
    const nextUrls: string[] = [];
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.endsWith('/api/puzzles/themes')) return jsonResponse(THEMES_PAYLOAD);
      if (url.includes('/api/puzzles/next')) {
        nextUrls.push(url);
        return jsonResponse({
          puzzle: WHITE_M1_PUZZLE,
          userRating: { rating: 1500, rd: 80, games: 10 },
        });
      }
      if (url.endsWith('/api/puzzles/cw-w1-003/step')) {
        const body = JSON.parse(String(init?.body || '{}')) as { uci: string; mode?: string };
        stepModes.push(String(body.mode));
        if (body.uci === 'g2g3') {
          return jsonResponse({
            correct: false,
            complete: false,
            failed: true,
            replyUci: null,
            replySan: null,
            fenAfter: null,
            nextPlyIndex: 0,
            expectedUci: 'e1e8',
            solution: ['e1e8'],
          });
        }
        return jsonResponse({
          correct: true,
          complete: true,
          failed: false,
          replyUci: null,
          replySan: null,
          fenAfter: '4R1k1/5ppp/8/8/8/8/5PPP/6K1 b - - 1 1',
          nextPlyIndex: 1,
        });
      }
      return jsonResponse({ detail: 'Not found' }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const container = await mount(
      createElement(PuzzleTrainer, {
        currentUser: signedInUser,
        onNavigate: vi.fn(),
        onAnalyzeFen: vi.fn(),
        onOpenAuth: vi.fn(),
      }),
    );

    expect(nextUrls).toHaveLength(1);

    // Toggling Casual does NOT wipe/reload the active puzzle.
    const casualBtn = Array.from(container.querySelectorAll('.puzzle-toggle-btn')).find(
      (b) => b.textContent?.trim() === 'Casual',
    );
    clickEl(casualBtn ?? null);
    await flushMicrotasks();
    expect(nextUrls).toHaveLength(1);

    // Wrong move -> fails in casual mode.
    await playBoardMove(container, 'g2', 'g3');
    expect(stepModes[0]).toBe('casual');
    expect(container.textContent).toContain('Not quite — try again or view solution');

    // Click Retry -> resets board so winning move e1e8 succeeds!
    const retryBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Retry'),
    );
    clickEl(retryBtn ?? null);
    await flushMicrotasks();
    await playBoardMove(container, 'e1', 'e8');
    expect(container.textContent).toContain('Solved!');
    expect(stepModes[1]).toBe('casual');

    // Clicking Fork theme pill fetches filtered next puzzle.
    const forkPill = Array.from(container.querySelectorAll('.puzzle-pill')).find(
      (b) => b.textContent?.trim() === 'Fork',
    );
    clickEl(forkPill ?? null);
    await flushMicrotasks();
    expect(nextUrls.some((u) => u.includes('theme=fork'))).toBe(true);
  });
});

describe('PuzzleRacer — Lobby, Join/Start, Live Track, Solve Step, Skip & Finish', () => {
  function makeRace(overrides: Partial<RaceSummary> = {}): RaceSummary {
    return {
      id: 'race-001',
      hostId: 'u-alice',
      hostUsername: 'AliceTactician',
      status: 'lobby',
      durationSec: 90,
      startsAt: null,
      endsAt: null,
      totalPuzzles: 60,
      players: [
        {
          userId: 'u-alice',
          username: 'AliceTactician',
          score: 0,
          combo: 0,
          puzzleIndex: 0,
          solvedCount: 0,
          mistakes: 0,
          skipped: false,
          isHost: true,
        },
      ],
      myPlayer: {
        userId: 'u-alice',
        username: 'AliceTactician',
        score: 0,
        combo: 0,
        puzzleIndex: 0,
        solvedCount: 0,
        mistakes: 0,
        skipped: false,
        isHost: true,
      },
      currentPuzzle: null,
      ...overrides,
    };
  }

  it('routes /puzzles/racer and /puzzles/racer/:id via PuzzlesPage and creates a race from the lobby', async () => {
    const openRace = makeRace({
      id: 'race-open-9',
      hostId: 'u-bob',
      hostUsername: 'BobSpeed',
      myPlayer: null,
    });
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = (init?.method || 'GET').toUpperCase();
      if (url.endsWith('/api/puzzles/racer') && method === 'GET') {
        return jsonResponse({ races: [openRace] });
      }
      if (url.endsWith('/api/puzzles/racer') && method === 'POST') {
        expect(init?.credentials).toBe('include');
        expect((init?.headers as Record<string, string>)['X-CW-CSRF']).toBe('puzzle-csrf-token-99');
        return jsonResponse({ race: makeRace({ id: 'race-new-55' }) }, 201);
      }
      if (url.endsWith('/api/puzzles/racer/race-new-55') && method === 'GET') {
        return jsonResponse({ race: makeRace({ id: 'race-new-55' }) });
      }
      return jsonResponse({ detail: 'Not found' }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const container = await mount(
      createElement(PuzzlesPage, {
        subRoute: 'racer',
        currentUser: signedInUser,
        onNavigate,
        onAnalyzeFen: vi.fn(),
        onOpenAuth: vi.fn(),
      }),
    );

    expect(container.querySelector('[data-testid="puzzle-racer-lobby"]')).toBeTruthy();
    expect(container.querySelector('[data-testid="racer-open-race-open-9"]')).toBeTruthy();

    clickEl(container.querySelector('[data-testid="racer-create-btn"]'));
    await flushMicrotasks();
    expect(onNavigate).toHaveBeenCalledWith('/puzzles/racer/race-new-55');

    // Direct race room subRoute mounts PuzzleRacer room lobby.
    const roomEl = await mount(
      createElement(PuzzlesPage, {
        subRoute: 'racer/race-new-55',
        currentUser: signedInUser,
        onNavigate,
        onAnalyzeFen: vi.fn(),
        onOpenAuth: vi.fn(),
      }),
    );
    expect(roomEl.querySelector('[data-testid="puzzle-racer-room-lobby"]')).toBeTruthy();
    expect(
      (roomEl.querySelector('[data-testid="racer-invite-input"]') as HTMLInputElement)?.value,
    ).toContain('/puzzles/racer/race-new-55');
  });

  it('supports join, host start, live WS track progress, multi-ply solve, skip (1 free), and finish podium', async () => {
    const now = Date.now();
    let currentRace = makeRace({
      id: 'race-live-1',
      hostId: 'u-alice',
      hostUsername: 'AliceTactician',
      players: [
        {
          userId: 'u-alice',
          username: 'AliceTactician',
          score: 0,
          combo: 0,
          puzzleIndex: 0,
          solvedCount: 0,
          mistakes: 0,
          skipped: false,
          isHost: true,
        },
      ],
      myPlayer: null, // Start unjoined to test Join button first
    });

    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = (init?.method || 'GET').toUpperCase();

      if (url.endsWith('/api/puzzles/racer/race-live-1') && method === 'GET') {
        return jsonResponse({ race: currentRace });
      }
      if (url.endsWith('/api/puzzles/racer/race-live-1/join') && method === 'POST') {
        currentRace = {
          ...currentRace,
          myPlayer: currentRace.players[0],
        };
        return jsonResponse({ race: currentRace });
      }
      if (url.endsWith('/api/puzzles/racer/race-live-1/start') && method === 'POST') {
        currentRace = {
          ...currentRace,
          status: 'racing',
          startsAt: now - 1000,
          endsAt: now + 89_000,
          players: [
            currentRace.players[0],
            {
              userId: 'u-bob',
              username: 'BobRacer',
              score: 1,
              combo: 1,
              puzzleIndex: 1,
              solvedCount: 1,
              mistakes: 0,
              skipped: false,
              isHost: false,
            },
          ],
          myPlayer: currentRace.players[0],
          currentPuzzle: MULTI_PLY_PUZZLE,
        };
        return jsonResponse({ race: currentRace });
      }
      if (url.endsWith('/api/puzzles/racer/race-live-1/step') && method === 'POST') {
        const body = JSON.parse(String(init?.body || '{}')) as { uci: string; plyIndex: number };
        if (body.plyIndex === 0 && body.uci === 'e2e8') {
          return jsonResponse({
            correct: true,
            complete: false,
            failed: false,
            replyUci: 'f8e8',
            replySan: 'Rxe8',
            fenAfter: MULTI_PLY_AFTER_REPLY_FEN,
            nextPlyIndex: 2,
            race: currentRace,
          });
        }
        if (body.plyIndex === 2 && body.uci === 'e1e8') {
          const updatedAlice = {
            ...currentRace.players[0],
            score: 2,
            combo: 2,
            puzzleIndex: 1,
            solvedCount: 1,
          };
          currentRace = {
            ...currentRace,
            players: [updatedAlice, currentRace.players[1]],
            myPlayer: updatedAlice,
            currentPuzzle: WHITE_M1_PUZZLE,
          };
          return jsonResponse({
            correct: true,
            complete: true,
            failed: false,
            replyUci: null,
            fenAfter: null,
            nextPlyIndex: 3,
            nextPuzzle: WHITE_M1_PUZZLE,
            race: currentRace,
          });
        }
        return jsonResponse({ detail: `Unexpected move ${body.uci}` }, 400);
      }
      if (url.endsWith('/api/puzzles/racer/race-live-1/skip') && method === 'POST') {
        const skippedAlice = {
          ...currentRace.players[0],
          skipped: true,
          puzzleIndex: 2,
        };
        currentRace = {
          ...currentRace,
          players: [skippedAlice, currentRace.players[1]],
          myPlayer: skippedAlice,
          currentPuzzle: BLACK_PUZZLE,
        };
        return jsonResponse({
          race: currentRace,
          nextPuzzle: BLACK_PUZZLE,
        });
      }
      if (url.endsWith('/api/puzzles/racer/race-live-1/finish') && method === 'POST') {
        currentRace = {
          ...currentRace,
          status: 'finished',
        };
        return jsonResponse({ race: currentRace });
      }
      return jsonResponse({ detail: `Unexpected ${method} ${url}` }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const container = await mount(
      createElement(PuzzleRacer, {
        raceId: 'race-live-1',
        currentUser: { id: 'u-viewer-nonhost', username: 'GuestJoiner' },
        onNavigate,
      }),
    );

    // Non-joined user sees Join Race button.
    const joinBtn = container.querySelector('[data-testid="racer-join-btn"]');
    expect(joinBtn).toBeTruthy();
    clickEl(joinBtn);
    await flushMicrotasks();

    // After joining as host player in payload, Start Race appears.
    const startBtn = container.querySelector('[data-testid="racer-start-btn"]');
    expect(startBtn).toBeTruthy();
    clickEl(startBtn);
    await flushMicrotasks();

    expect(container.querySelector('[data-testid="puzzle-racer-active"]')).toBeTruthy();
    expect(container.querySelector('[data-testid="racer-track"]')).toBeTruthy();
    expect(container.querySelector('[data-testid="racer-timer"]')).toBeTruthy();

    // Multi-ply solve: 1. Qe8 Rxe8 (auto-reply) 2. Rxe8#
    await playBoardMove(container, 'e2', 'e8');
    expect(container.textContent).toContain('Good move! Keep going');
    await playBoardMove(container, 'e1', 'e8');
    expect(container.querySelector('[data-testid="racer-my-score"]')?.textContent).toBe('2');
    expect(container.querySelector('[data-testid="racer-combo-u-alice"]')?.textContent).toContain('2');

    // WS racer.progress updates BobRacer's score live on the track.
    await act(async () => {
      window.dispatchEvent(
        new CustomEvent(RACER_WS_DOM_EVENT, {
          detail: {
            type: 'racer.progress',
            raceId: 'race-live-1',
            race: {
              ...currentRace,
              players: [
                currentRace.players[0],
                { ...currentRace.players[1], score: 5, combo: 5, solvedCount: 4 },
              ],
            },
          },
        }),
      );
    });
    expect(container.querySelector('[data-testid="racer-score-u-bob"]')?.textContent).toBe('5');
    expect(container.querySelector('[data-testid="racer-combo-u-bob"]')?.textContent).toContain('×2');

    // Use 1 free skip -> advances puzzle and disables Skip button.
    const skipBtn = container.querySelector('[data-testid="racer-skip-btn"]') as HTMLButtonElement;
    expect(skipBtn.disabled).toBe(false);
    clickEl(skipBtn);
    await flushMicrotasks();
    expect((container.querySelector('[data-testid="racer-skip-btn"]') as HTMLButtonElement).disabled).toBe(true);
    expect(container.querySelector('[data-testid="racer-skip-btn"]')?.textContent).toContain('Skip Used');

    // Finish race -> shows Podium Standings & Race Again button.
    clickEl(container.querySelector('[data-testid="racer-finish-btn"]'));
    await flushMicrotasks();
    expect(container.querySelector('[data-testid="puzzle-racer-finished"]')).toBeTruthy();
    expect(container.querySelector('[data-testid="racer-podium"]')?.textContent).toContain('🥇');
    expect(container.querySelector('[data-testid="racer-again-btn"]')).toBeTruthy();
  });

  it('fetches currentPuzzle and renders the board when WS racer.state transitions countdown -> racing without currentPuzzle', async () => {
    const now = Date.now();
    const countdownRace = makeRace({
      id: 'race-cd-1',
      status: 'countdown',
      startsAt: now + 3000,
      endsAt: now + 93_000,
      currentPuzzle: null,
    });
    const racingRaceWithPuzzle = makeRace({
      id: 'race-cd-1',
      status: 'racing',
      startsAt: now - 500,
      endsAt: now + 89_500,
      currentPuzzle: WHITE_M1_PUZZLE,
    });

    let getCount = 0;
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = (init?.method || 'GET').toUpperCase();
      if (url.endsWith('/api/puzzles/racer/race-cd-1') && method === 'GET') {
        getCount += 1;
        return jsonResponse({
          race: getCount === 1 ? countdownRace : racingRaceWithPuzzle,
        });
      }
      return jsonResponse({ detail: `Unexpected ${method} ${url}` }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const container = await mount(
      createElement(PuzzleRacer, {
        raceId: 'race-cd-1',
        currentUser: signedInUser,
        onNavigate: vi.fn(),
      }),
    );

    // Initially in countdown overlay with no board yet.
    expect(container.querySelector('[data-testid="racer-countdown-overlay"]')).toBeTruthy();
    expect(container.querySelector('.scidb-board')).toBeNull();
    expect(getCount).toBe(1);

    // Server broadcasts public WS racer.state (countdown -> racing) WITHOUT currentPuzzle.
    await act(async () => {
      window.dispatchEvent(
        new CustomEvent(RACER_WS_DOM_EVENT, {
          detail: {
            type: 'racer.state',
            raceId: 'race-cd-1',
            race: {
              id: 'race-cd-1',
              hostId: 'u-alice',
              hostUsername: 'AliceTactician',
              status: 'racing',
              durationSec: 90,
              startsAt: now - 500,
              endsAt: now + 89_500,
              totalPuzzles: 60,
              players: countdownRace.players,
            },
          },
        }),
      );
    });
    await flushMicrotasks();

    // Must have re-fetched GET /api/puzzles/racer/race-cd-1 and mounted the active ChessBoard!
    expect(getCount).toBeGreaterThanOrEqual(2);
    expect(container.querySelector('[data-testid="racer-countdown-overlay"]')).toBeNull();
    expect(container.querySelector('.scidb-board')).toBeTruthy();
    expect(container.querySelector('[data-square="e1"]')).toBeTruthy();
  });
});
