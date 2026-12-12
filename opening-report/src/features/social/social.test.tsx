import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement } from 'react';

const chartMocks = vi.hoisted(() => {
  const destroyFns: Array<ReturnType<typeof vi.fn>> = [];
  const ctorSpy = vi.fn();
  class MockChart {
    static register = vi.fn();
    destroy = vi.fn();
    constructor(ctx: unknown, config: unknown) {
      ctorSpy(ctx, config);
      destroyFns.push(this.destroy);
    }
  }
  return { MockChart, ctorSpy, destroyFns };
});

vi.mock('chart.js', () => ({
  Chart: chartMocks.MockChart,
  registerables: [],
}));

import { ProfilePage } from './ProfilePage';
import { RatingHistoryChart } from './RatingHistoryChart';
import { GameArchiveList } from './GameArchiveList';
import { LeaderboardPage } from './LeaderboardPage';
import { FriendsPanel } from './FriendsPanel';
import {
  SocialApiError,
  fetchUserProfile,
  isAccountUsername,
  readCsrfCookie,
  type PerfKey,
  type RatingHistoryPoint,
  type SocialCurrentUser,
} from './socialApi';

const mounted: Array<{ root: Root; container: HTMLDivElement }> = [];

async function mount(element: ReturnType<typeof createElement>): Promise<HTMLDivElement> {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  mounted.push({ root, container });
  await act(async () => {
    root.render(element);
  });
  await act(async () => {
    await Promise.resolve();
  });
  return container;
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function makeProfilePayload(overrides: Record<string, unknown> = {}) {
  return {
    id: 'u-alice',
    username: 'AliceGM',
    displayName: 'Alice Grandmaster',
    bio: 'Sicilian Najdorf enthusiast.',
    country: 'US',
    title: 'GM',
    createdAt: 1700000000000,
    lastSeenAt: 1765000000000,
    online: true,
    currentMatchId: 'match-live-99',
    perfs: {
      bullet: { rating: 2410, rd: 65, games: 40, wins: 25, losses: 10, draws: 5, provisional: false },
      blitz: { rating: 2520, rd: 52, games: 120, wins: 78, losses: 22, draws: 20, provisional: false },
      rapid: { rating: 2350, rd: 145, games: 3, wins: 2, losses: 1, draws: 0, provisional: true },
      classical: { rating: 1500, rd: 350, games: 0, wins: 0, losses: 0, draws: 0, provisional: true },
      correspondence: { rating: 2100, rd: 90, games: 8, wins: 6, losses: 1, draws: 1, provisional: false },
      chess960: { rating: 1980, rd: 120, games: 2, wins: 1, losses: 1, draws: 0, provisional: true },
      puzzle: { rating: 2150, rd: 70, games: 25, wins: 19, losses: 6, draws: 0, provisional: false },
    },
    counts: { all: 173, rated: 160, win: 112, loss: 35, draw: 26 },
    followersCount: 14,
    followingCount: 7,
    isFollowing: false,
    ...overrides,
  };
}

function makeHistoryPayload() {
  return {
    username: 'AliceGM',
    perfs: {
      bullet: [{ ts: 1760000000000, rating: 2390, matchId: 'm-b1' }],
      blitz: [
        { ts: 1760000000000, rating: 2480, matchId: 'm-1' },
        { ts: 1761000000000, rating: 2505, matchId: 'm-2' },
        { ts: 1762000000000, rating: 2520, matchId: 'm-3' },
      ],
      rapid: [{ ts: 1761500000000, rating: 2350, matchId: 'm-r1' }],
      classical: [],
      correspondence: [],
      chess960: [],
      puzzle: [{ ts: 1762100000000, rating: 2150, matchId: null }],
    } satisfies Record<PerfKey, RatingHistoryPoint[]>,
  };
}

function makeGamesPayload(total = 2) {
  return {
    games: [
      {
        matchId: 'match-101',
        opponentId: 'u-bob',
        opponentName: 'BobMaster',
        perf: 'blitz',
        variant: 'standard',
        rated: true,
        color: 'w',
        result: '1-0',
        outcome: 'win',
        movesCount: 38,
        eco: 'B90',
        opening: 'Sicilian Defense: Najdorf',
        whiteRating: 2520,
        blackRating: 2490,
        createdAt: 1762000000000,
        finishedAt: 1762000600000,
      },
      {
        matchId: 'match-102',
        opponentId: 'u-carol',
        opponentName: 'Carol960',
        perf: 'chess960',
        variant: 'chess960',
        rated: false,
        color: 'b',
        result: '1/2-1/2',
        outcome: 'draw',
        movesCount: 44,
        eco: null,
        opening: null,
        whiteRating: 1990,
        blackRating: 1980,
        createdAt: 1761900000000,
        finishedAt: 1761901200000,
      },
    ],
    total,
  };
}

const viewerUser: SocialCurrentUser = {
  id: 'u-viewer',
  username: 'ViewerOne',
  displayName: 'Viewer One',
  bio: 'Learning endgames',
  country: 'CA',
  createdAt: 1705000000000,
};

let originalGetContext: typeof HTMLCanvasElement.prototype.getContext;

beforeEach(() => {
  vi.clearAllMocks();
  chartMocks.destroyFns.length = 0;
  document.cookie = 'cw_csrf=csrf-secret-token-42; path=/';
  document.body.removeAttribute('data-theme');
  originalGetContext = HTMLCanvasElement.prototype.getContext;
  HTMLCanvasElement.prototype.getContext = vi.fn(
    () => ({}) as unknown as CanvasRenderingContext2D,
  ) as unknown as typeof HTMLCanvasElement.prototype.getContext;
});

afterEach(() => {
  while (mounted.length > 0) {
    const entry = mounted.pop()!;
    act(() => {
      entry.root.unmount();
    });
    entry.container.remove();
  }
  HTMLCanvasElement.prototype.getContext = originalGetContext;
  document.cookie = 'cw_csrf=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/';
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

describe('socialApi helpers', () => {
  it('reads cw_csrf cookie cleanly and throws SocialApiError on HTTP failure without mock fallback', async () => {
    document.cookie = 'other=1; path=/';
    document.cookie = 'cw_csrf=tok%2B123; path=/';
    expect(readCsrfCookie()).toBe('tok+123');

    const fetchMock = vi.fn().mockResolvedValueOnce(
      jsonResponse({ detail: 'User not found' }, 404),
    );
    vi.stubGlobal('fetch', fetchMock);

    await expect(fetchUserProfile('ghost_user')).rejects.toMatchObject({
      name: 'SocialApiError',
      status: 404,
      message: 'User not found',
    } satisfies Partial<SocialApiError>);
    expect(fetchMock).toHaveBeenCalledWith(
      '/api/users/ghost_user',
      expect.objectContaining({ credentials: 'include' }),
    );
  });

  it('rejects guest-/ai- IDs and guest-prefixed names in isAccountUsername', () => {
    expect(isAccountUsername('AliceGM', 'u-alice')).toBe(true);
    expect(isAccountUsername('Bob_99', 'usr_42')).toBe(true);
    expect(isAccountUsername('Guest_1234', 'u-99')).toBe(false);
    expect(isAccountUsername('guestplayer', 'u-99')).toBe(false);
    expect(isAccountUsername('OpponentOne', 'guest-abc123')).toBe(false);
    expect(isAccountUsername('OpponentOne', 'guest:abc123')).toBe(false);
    expect(isAccountUsername('StockfishL5', 'ai-stockfish-5')).toBe(false);
    expect(isAccountUsername('StockfishL5', 'ai:5')).toBe(false);
  });
});

describe('ProfilePage', () => {
  it('renders profile details, perfs with provisional ?, Watch Live, Challenge, and Follow/Unfollow with CSRF header', async () => {
    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = (init?.method || 'GET').toUpperCase();
      if (url === '/api/users/AliceGM' && method === 'GET') {
        return Promise.resolve(jsonResponse(makeProfilePayload()));
      }
      if (url === '/api/users/AliceGM/rating-history') {
        return Promise.resolve(jsonResponse(makeHistoryPayload()));
      }
      if (url.startsWith('/api/users/AliceGM/games')) {
        return Promise.resolve(jsonResponse(makeGamesPayload()));
      }
      if (url === '/api/users/AliceGM/follow' && method === 'POST') {
        return Promise.resolve(jsonResponse({ following: true, followersCount: 15 }));
      }
      if (url === '/api/users/AliceGM/follow' && method === 'DELETE') {
        return Promise.resolve(jsonResponse({ following: false, followersCount: 14 }));
      }
      return Promise.resolve(jsonResponse({ detail: `Unexpected ${method} ${url}` }, 404));
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const onWatchMatch = vi.fn();
    const onChallengeUser = vi.fn();

    const container = await mount(
      createElement(ProfilePage, {
        username: 'AliceGM',
        currentUser: viewerUser,
        onNavigate,
        onWatchMatch,
        onChallengeUser,
      }),
    );

    expect(container.textContent).toContain('@AliceGM');
    expect(container.textContent).toContain('GM');
    expect(container.textContent).toContain('US');
    expect(container.textContent).toContain('Sicilian Najdorf enthusiast.');
    expect(container.querySelector('[data-testid="profile-online-dot"]')?.className).toContain('online');

    // Provisional ? suffix on Rapid (3 games, provisional: true) and solid rating on Blitz.
    const blitzCard = container.querySelector('[data-testid="perf-card-blitz"]') as HTMLButtonElement;
    const rapidCard = container.querySelector('[data-testid="perf-card-rapid"]') as HTMLButtonElement;
    const puzzleCard = container.querySelector('[data-testid="perf-card-puzzle"]') as HTMLButtonElement;
    expect(blitzCard.textContent).toContain('2520');
    expect(blitzCard.textContent).not.toContain('2520?');
    expect(rapidCard.textContent).toContain('2350?');
    expect(rapidCard.textContent).toContain('RD ±145');
    expect(puzzleCard).not.toBeNull();
    expect(puzzleCard.textContent).toContain('Puzzles');
    expect(puzzleCard.textContent).toContain('2150');

    // Watch Live button calls onWatchMatch with currentMatchId.
    const watchBtn = container.querySelector('[data-testid="watch-live-btn"]') as HTMLButtonElement;
    await act(async () => {
      watchBtn.click();
    });
    expect(onWatchMatch).toHaveBeenCalledWith('match-live-99');

    // Challenge button calls onChallengeUser with username.
    const challengeBtn = container.querySelector(
      '[data-testid="challenge-user-btn"]',
    ) as HTMLButtonElement;
    await act(async () => {
      challengeBtn.click();
    });
    expect(onChallengeUser).toHaveBeenCalledWith('AliceGM');

    // Follow -> POST with credentials: 'include' and X-CW-CSRF header.
    const followBtn = container.querySelector(
      '[data-testid="follow-toggle-btn"]',
    ) as HTMLButtonElement;
    expect(followBtn.textContent).toContain('Follow');
    await act(async () => {
      followBtn.click();
    });

    const postFollowCall = fetchMock.mock.calls.find(
      ([u, opts]) =>
        String(u) === '/api/users/AliceGM/follow' &&
        (opts as RequestInit | undefined)?.method === 'POST',
    );
    expect(postFollowCall).toBeDefined();
    expect((postFollowCall![1] as RequestInit).credentials).toBe('include');
    expect((postFollowCall![1] as RequestInit).headers).toMatchObject({
      'X-CW-CSRF': 'csrf-secret-token-42',
    });
    expect(container.querySelector('[data-testid="followers-count"]')?.textContent).toBe('15');
    expect(followBtn.textContent).toContain('Following');

    // Unfollow -> DELETE with X-CW-CSRF header.
    await act(async () => {
      followBtn.click();
    });
    const deleteFollowCall = fetchMock.mock.calls.find(
      ([u, opts]) =>
        String(u) === '/api/users/AliceGM/follow' &&
        (opts as RequestInit | undefined)?.method === 'DELETE',
    );
    expect(deleteFollowCall).toBeDefined();
    expect((deleteFollowCall![1] as RequestInit).headers).toMatchObject({
      'X-CW-CSRF': 'csrf-secret-token-42',
    });
    expect(container.querySelector('[data-testid="followers-count"]')?.textContent).toBe('14');

    // Clicking Rapid perf card filters GameArchiveList with perf=rapid.
    await act(async () => {
      rapidCard.click();
    });
    expect(
      fetchMock.mock.calls.some(([u]) => String(u).includes('/api/users/AliceGM/games?perf=rapid')),
    ).toBe(true);
  });

  it('supports inline bio editing on own profile via PATCH /api/auth/me with CSRF', async () => {
    const ownProfile = makeProfilePayload({
      id: viewerUser.id,
      username: viewerUser.username,
      displayName: viewerUser.displayName,
      bio: 'Old bio',
      currentMatchId: null,
    });

    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = (init?.method || 'GET').toUpperCase();
      if (url === '/api/users/ViewerOne') return Promise.resolve(jsonResponse(ownProfile));
      if (url === '/api/users/ViewerOne/rating-history') {
        return Promise.resolve(jsonResponse({ username: 'ViewerOne', perfs: {} }));
      }
      if (url.startsWith('/api/users/ViewerOne/games')) {
        return Promise.resolve(jsonResponse({ games: [], total: 0 }));
      }
      if (url === '/api/auth/me' && method === 'PATCH') {
        const parsed = JSON.parse(String(init?.body || '{}')) as { bio: string };
        return Promise.resolve(
          jsonResponse({ user: { ...viewerUser, bio: parsed.bio } }),
        );
      }
      return Promise.resolve(jsonResponse({}, 404));
    });
    vi.stubGlobal('fetch', fetchMock);

    const onEditBio = vi.fn();
    const container = await mount(
      createElement(ProfilePage, {
        username: 'ViewerOne',
        currentUser: viewerUser,
        onNavigate: vi.fn(),
        onWatchMatch: vi.fn(),
        onChallengeUser: vi.fn(),
        onEditBio,
      }),
    );

    // Own profile hides Follow & Challenge and exposes Edit Bio.
    expect(container.querySelector('[data-testid="follow-toggle-btn"]')).toBeNull();
    expect(container.querySelector('[data-testid="challenge-user-btn"]')).toBeNull();

    const editBtn = container.querySelector('[data-testid="edit-bio-btn"]') as HTMLButtonElement;
    await act(async () => {
      editBtn.click();
    });

    const textarea = container.querySelector('[data-testid="bio-textarea"]') as HTMLTextAreaElement;
    const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')?.set;
    await act(async () => {
      setter?.call(textarea, 'Updated chess bio!');
      textarea.dispatchEvent(new Event('input', { bubbles: true }));
    });

    const form = textarea.closest('form') as HTMLFormElement;
    await act(async () => {
      form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });

    const patchCall = fetchMock.mock.calls.find(
      ([u, opts]) =>
        String(u) === '/api/auth/me' && (opts as RequestInit | undefined)?.method === 'PATCH',
    );
    expect(patchCall).toBeDefined();
    expect((patchCall![1] as RequestInit).credentials).toBe('include');
    expect((patchCall![1] as RequestInit).headers).toMatchObject({
      'X-CW-CSRF': 'csrf-secret-token-42',
    });
    expect(JSON.parse(String((patchCall![1] as RequestInit).body))).toEqual({
      bio: 'Updated chess bio!',
    });
    expect(container.querySelector('[data-testid="profile-bio"]')?.textContent).toBe(
      'Updated chess bio!',
    );
    expect(onEditBio).toHaveBeenCalledWith('Updated chess bio!');
  });

  it('renders 404 player-not-found card and surfaces bio moderation errors inline', async () => {
    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = (init?.method || 'GET').toUpperCase();
      if (url === '/api/users/NoSuchPlayer') {
        return Promise.resolve(jsonResponse({ detail: 'Player not found' }, 404));
      }
      if (url === '/api/users/NoSuchPlayer/rating-history') {
        return Promise.resolve(jsonResponse({ detail: 'Player not found' }, 404));
      }
      if (url === '/api/users/ViewerOne') {
        return Promise.resolve(
          jsonResponse(
            makeProfilePayload({
              id: viewerUser.id,
              username: viewerUser.username,
              bio: 'Clean bio',
              currentMatchId: null,
            }),
          ),
        );
      }
      if (url === '/api/users/ViewerOne/rating-history') {
        return Promise.resolve(jsonResponse({ username: 'ViewerOne', perfs: {} }));
      }
      if (url.startsWith('/api/users/ViewerOne/games')) {
        return Promise.resolve(jsonResponse({ games: [], total: 0 }));
      }
      if (url === '/api/auth/me' && method === 'PATCH') {
        return Promise.resolve(
          jsonResponse(
            { detail: { code: 'bio_moderated', message: 'Bio rejected by moderation' } },
            400,
          ),
        );
      }
      return Promise.resolve(jsonResponse({}, 404));
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const notFoundContainer = await mount(
      createElement(ProfilePage, {
        username: 'NoSuchPlayer',
        currentUser: null,
        onNavigate,
        onWatchMatch: vi.fn(),
        onChallengeUser: vi.fn(),
      }),
    );
    expect(notFoundContainer.querySelector('[data-testid="profile-error"]')).not.toBeNull();
    expect(notFoundContainer.textContent).toContain('Player @NoSuchPlayer not found');
    const browseBtn = notFoundContainer.querySelector('.social-btn-primary') as HTMLButtonElement;
    await act(async () => {
      browseBtn.click();
    });
    expect(onNavigate).toHaveBeenCalledWith('/players');

    // Bio save rejection keeps editor open and renders inline error.
    const ownContainer = await mount(
      createElement(ProfilePage, {
        username: 'ViewerOne',
        currentUser: viewerUser,
        onNavigate,
        onWatchMatch: vi.fn(),
        onChallengeUser: vi.fn(),
      }),
    );
    await act(async () => {
      (ownContainer.querySelector('[data-testid="edit-bio-btn"]') as HTMLButtonElement).click();
    });
    const form = ownContainer.querySelector('.social-bio-form') as HTMLFormElement;
    await act(async () => {
      form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });
    expect(ownContainer.textContent).toContain('Bio rejected by moderation');
    expect(ownContainer.querySelector('[data-testid="bio-textarea"]')).not.toBeNull();
  });
});

describe('RatingHistoryChart', () => {
  it('mounts Chart.js canvas, handles empty state, and destroys chart cleanly on unmount', async () => {
    const onSelectPerf = vi.fn();
    const history = makeHistoryPayload().perfs;

    const container = await mount(
      createElement(RatingHistoryChart, {
        history,
        selectedPerf: 'blitz',
        onSelectPerf,
      }),
    );

    expect(container.querySelector('[data-testid="rating-history-canvas"]')).not.toBeNull();
    expect(chartMocks.ctorSpy).toHaveBeenCalledTimes(1);
    const firstDestroy = chartMocks.destroyFns[0];
    expect(firstDestroy).not.toHaveBeenCalled();

    // Clicking Classical tab fires onSelectPerf('classical').
    const classicalTab = Array.from(container.querySelectorAll('[role="tab"]')).find((el) =>
      el.textContent?.includes('Classical'),
    ) as HTMLButtonElement;
    await act(async () => {
      classicalTab.click();
    });
    expect(onSelectPerf).toHaveBeenCalledWith('classical');

    // Unmounting destroys the Chart.js instance cleanly.
    const last = mounted.pop()!;
    act(() => {
      last.root.unmount();
    });
    last.container.remove();
    expect(firstDestroy).toHaveBeenCalledTimes(1);

    // Empty state for Classical (0 points).
    const emptyContainer = await mount(
      createElement(RatingHistoryChart, {
        history,
        selectedPerf: 'classical',
        onSelectPerf,
      }),
    );
    expect(emptyContainer.querySelector('[data-testid="rating-history-empty"]')).not.toBeNull();
    expect(emptyContainer.querySelector('[data-testid="rating-history-canvas"]')).toBeNull();
  });
});

describe('GameArchiveList', () => {
  it('filters games, paginates, navigates to opponent & game review, and exposes PGN download link', async () => {
    const fetchMock = vi.fn((input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes('offset=2')) {
        return Promise.resolve(
          jsonResponse({
            games: [makeGamesPayload(4).games[1]],
            total: 4,
          }),
        );
      }
      return Promise.resolve(jsonResponse(makeGamesPayload(4)));
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const container = await mount(
      createElement(GameArchiveList, {
        username: 'AliceGM',
        onNavigate,
        pageSize: 2,
      }),
    );

    // Download PGN link points to /api/users/AliceGM/games/pgn
    const pgnLink = container.querySelector(
      '[data-testid="download-pgn-link"]',
    ) as HTMLAnchorElement;
    expect(pgnLink.getAttribute('href')).toBe('/api/users/AliceGM/games/pgn?limit=50');

    // Renders opponent link and View / Analyze link.
    const row1 = container.querySelector('[data-testid="archive-row-match-101"]')!;
    expect(row1.textContent).toContain('B90');
    expect(row1.textContent).toContain('Sicilian Defense: Najdorf');
    expect(row1.textContent).toContain('38');

    const oppLink = row1.querySelector('.social-user-link') as HTMLAnchorElement;
    await act(async () => {
      oppLink.click();
    });
    expect(onNavigate).toHaveBeenCalledWith('/@/BobMaster');

    const analyzeLink = row1.querySelector('.social-action-link') as HTMLAnchorElement;
    await act(async () => {
      analyzeLink.click();
    });
    expect(onNavigate).toHaveBeenCalledWith('/game/match-101');

    // Apply Rated + Win filters.
    const modeSelect = container.querySelector(
      'select[aria-label="Filter by rated mode"]',
    ) as HTMLSelectElement;
    await act(async () => {
      modeSelect.value = 'rated';
      modeSelect.dispatchEvent(new Event('change', { bubbles: true }));
    });
    const outcomeSelect = container.querySelector(
      'select[aria-label="Filter by result"]',
    ) as HTMLSelectElement;
    await act(async () => {
      outcomeSelect.value = 'win';
      outcomeSelect.dispatchEvent(new Event('change', { bubbles: true }));
    });

    expect(
      fetchMock.mock.calls.some(
        ([u]) => String(u).includes('rated=true') && String(u).includes('outcome=win'),
      ),
    ).toBe(true);

    // Paginate to Next page (offset=2).
    const nextBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Next'),
    ) as HTMLButtonElement;
    expect(nextBtn.disabled).toBe(false);
    await act(async () => {
      nextBtn.click();
    });
    expect(fetchMock.mock.calls.some(([u]) => String(u).includes('offset=2'))).toBe(true);
  });
});

describe('LeaderboardPage', () => {
  it('renders All Top 10 grid, switches to Blitz Top 50 tab, and runs debounced player search', async () => {
    vi.useFakeTimers();

    const fetchMock = vi.fn((input: RequestInfo | URL) => {
      const url = String(input);
      if (url === '/api/leaderboard') {
        return Promise.resolve(
          jsonResponse({
            perfs: {
              bullet: [
                {
                  rank: 1,
                  userId: 'u-1',
                  username: 'BulletKing',
                  displayName: 'BulletKing',
                  rating: 2710,
                  rd: 48,
                  games: 200,
                  provisional: false,
                  online: true,
                },
              ],
              blitz: [
                {
                  rank: 1,
                  userId: 'u-2',
                  username: 'BlitzStar',
                  displayName: 'BlitzStar',
                  rating: 2650,
                  rd: 120,
                  games: 3,
                  provisional: true,
                  online: false,
                },
              ],
              rapid: [],
              classical: [],
              correspondence: [],
              chess960: [],
              puzzle: [],
            },
          }),
        );
      }
      if (url === '/api/leaderboard/blitz?limit=50') {
        return Promise.resolve(
          jsonResponse({
            perf: 'blitz',
            players: [
              {
                rank: 1,
                userId: 'u-2',
                username: 'BlitzStar',
                displayName: 'Blitz Star',
                rating: 2650,
                rd: 120,
                games: 3,
                provisional: true,
                online: true,
              },
            ],
          }),
        );
      }
      if (url === '/api/users/search?q=Ali') {
        return Promise.resolve(
          jsonResponse({
            users: [
              {
                id: 'u-alice',
                username: 'AliceGM',
                displayName: 'Alice GM',
                online: true,
                blitzRating: 2520,
              },
            ],
          }),
        );
      }
      return Promise.resolve(jsonResponse({}, 404));
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const container = await mount(createElement(LeaderboardPage, { onNavigate }));

    // Overview grid rendered with provisional ? on BlitzStar and Puzzles tab present.
    expect(container.querySelector('[data-testid="lb-overview-grid"]')).not.toBeNull();
    expect(container.querySelector('[data-testid="lb-tab-puzzle"]')).not.toBeNull();
    expect(container.textContent).toContain('@BulletKing');
    expect(container.textContent).toContain('2710');
    expect(container.textContent).toContain('@BlitzStar');
    expect(container.textContent).toContain('2650?');

    // Switch to Blitz Top 50 tab.
    const blitzTab = container.querySelector('[data-testid="lb-tab-blitz"]') as HTMLButtonElement;
    await act(async () => {
      blitzTab.click();
    });
    await act(async () => {
      await Promise.resolve();
    });
    expect(container.querySelector('[data-testid="lb-detail-blitz"]')).not.toBeNull();
    expect(fetchMock).toHaveBeenCalledWith('/api/leaderboard/blitz?limit=50', expect.any(Object));

    // Debounced 250ms player search -> click result navigates to /@/AliceGM.
    const searchInput = container.querySelector(
      '[data-testid="leaderboard-search-input"]',
    ) as HTMLInputElement;
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;
    await act(async () => {
      setter?.call(searchInput, 'Ali');
      searchInput.dispatchEvent(new Event('input', { bubbles: true }));
    });
    // Not fetched yet before 250ms debounce expires.
    expect(fetchMock).not.toHaveBeenCalledWith('/api/users/search?q=Ali', expect.any(Object));

    await act(async () => {
      vi.advanceTimersByTime(260);
      await Promise.resolve();
    });
    expect(fetchMock).toHaveBeenCalledWith('/api/users/search?q=Ali', expect.any(Object));

    const resultBtn = container.querySelector(
      '[data-testid="leaderboard-search-results"] .social-search-item',
    ) as HTMLButtonElement;
    expect(resultBtn).not.toBeNull();
    await act(async () => {
      resultBtn.click();
    });
    expect(onNavigate).toHaveBeenCalledWith('/@/AliceGM');
  });
});

describe('FriendsPanel', () => {
  it('shows sign-in auth gate when signed out and triggers onOpenAuth', async () => {
    const onOpenAuth = vi.fn();
    const container = await mount(
      createElement(FriendsPanel, {
        currentUser: null,
        onNavigate: vi.fn(),
        onWatchMatch: vi.fn(),
        onChallengeUser: vi.fn(),
        onOpenAuth,
      }),
    );

    expect(container.querySelector('[data-testid="friends-auth-gate"]')).not.toBeNull();
    const signInBtn = container.querySelector(
      '[data-testid="friends-signin-btn"]',
    ) as HTMLButtonElement;
    await act(async () => {
      signInBtn.click();
    });
    expect(onOpenAuth).toHaveBeenCalledWith('login');
  });

  it('lists following with Watch/Challenge/Unfollow actions and supports searching & following new players', async () => {
    vi.useFakeTimers();

    const followingState = [
      {
        id: 'u-alice',
        username: 'AliceGM',
        displayName: 'Alice GM',
        online: true,
        currentMatchId: 'live-77',
        blitzRating: 2520,
      },
      {
        id: 'u-dan',
        username: 'DanClub',
        displayName: 'DanClub',
        online: false,
        currentMatchId: null,
        blitzRating: 1640,
      },
    ];

    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = (init?.method || 'GET').toUpperCase();
      if (url === '/api/social/following') {
        return Promise.resolve(jsonResponse({ following: followingState }));
      }
      if (url === '/api/users/DanClub/follow' && method === 'DELETE') {
        return Promise.resolve(jsonResponse({ following: false, followersCount: 0 }));
      }
      if (url === '/api/users/search?q=Eva') {
        return Promise.resolve(
          jsonResponse({
            users: [
              {
                id: 'u-eva',
                username: 'EvaTactics',
                displayName: 'EvaTactics',
                online: true,
                blitzRating: 1910,
              },
            ],
          }),
        );
      }
      if (url === '/api/users/EvaTactics/follow' && method === 'POST') {
        followingState.push({
          id: 'u-eva',
          username: 'EvaTactics',
          displayName: 'EvaTactics',
          online: true,
          currentMatchId: null,
          blitzRating: 1910,
        });
        return Promise.resolve(jsonResponse({ following: true, followersCount: 1 }));
      }
      return Promise.resolve(jsonResponse({}, 404));
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const onWatchMatch = vi.fn();
    const onChallengeUser = vi.fn();

    const container = await mount(
      createElement(FriendsPanel, {
        currentUser: viewerUser,
        onNavigate,
        onWatchMatch,
        onChallengeUser,
        onOpenAuth: vi.fn(),
      }),
    );

    expect(container.querySelector('[data-testid="following-row-AliceGM"]')).not.toBeNull();
    expect(container.querySelector('[data-testid="following-row-DanClub"]')).not.toBeNull();

    // Watch AliceGM live match.
    const watchBtn = container.querySelector(
      '[data-testid="watch-friend-AliceGM"]',
    ) as HTMLButtonElement;
    await act(async () => {
      watchBtn.click();
    });
    expect(onWatchMatch).toHaveBeenCalledWith('live-77');

    // Challenge AliceGM.
    const challengeBtn = container.querySelector(
      '[data-testid="challenge-friend-AliceGM"]',
    ) as HTMLButtonElement;
    await act(async () => {
      challengeBtn.click();
    });
    expect(onChallengeUser).toHaveBeenCalledWith('AliceGM');

    // Unfollow DanClub -> sends DELETE with X-CW-CSRF and removes row.
    const unfollowBtn = container.querySelector(
      '[data-testid="unfollow-friend-DanClub"]',
    ) as HTMLButtonElement;
    await act(async () => {
      unfollowBtn.click();
    });
    expect(container.querySelector('[data-testid="following-row-DanClub"]')).toBeNull();
    const delCall = fetchMock.mock.calls.find(
      ([u, opts]) =>
        String(u) === '/api/users/DanClub/follow' &&
        (opts as RequestInit | undefined)?.method === 'DELETE',
    );
    expect(delCall).toBeDefined();
    expect((delCall![1] as RequestInit).headers).toMatchObject({
      'X-CW-CSRF': 'csrf-secret-token-42',
    });

    // Search for Eva and follow her.
    const searchInput = container.querySelector(
      '[data-testid="friends-search-input"]',
    ) as HTMLInputElement;
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;
    await act(async () => {
      setter?.call(searchInput, 'Eva');
      searchInput.dispatchEvent(new Event('input', { bubbles: true }));
    });
    await act(async () => {
      vi.advanceTimersByTime(260);
      await Promise.resolve();
    });

    const followEvaBtn = container.querySelector(
      '[data-testid="follow-search-EvaTactics"]',
    ) as HTMLButtonElement;
    expect(followEvaBtn).not.toBeNull();
    await act(async () => {
      followEvaBtn.click();
    });
    await act(async () => {
      await Promise.resolve();
    });
    const postEvaCall = fetchMock.mock.calls.find(
      ([u, opts]) =>
        String(u) === '/api/users/EvaTactics/follow' &&
        (opts as RequestInit | undefined)?.method === 'POST',
    );
    expect(postEvaCall).toBeDefined();
    expect((postEvaCall![1] as RequestInit).headers).toMatchObject({
      'X-CW-CSRF': 'csrf-secret-token-42',
    });
    expect(container.querySelector('[data-testid="following-row-EvaTactics"]')).not.toBeNull();
  });
});
