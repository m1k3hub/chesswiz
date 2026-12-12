import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement } from 'react';
import { useWorkspaceStore } from '@/state/workspace';
import { __resetPlayIdentity, setAuthoritativePlayUserId } from './playIdentity';
import {
  formatTimeControlLabel,
  formatTimeControlShort,
  getProfileUsername,
  navigateToPath,
  parseAppRoute,
  routeToPath,
} from './playRouting';
import { formatClockMs, formatCorrespondenceMs } from './ClockWidget';
import type { AccountUser, PlayChallenge, PlayMatch } from '@/types';

const mockApi = vi.hoisted(() => ({
  getAuthMe: vi.fn(),
  loginAccount: vi.fn(),
  registerAccount: vi.fn(),
  logoutAccount: vi.fn().mockResolvedValue({ ok: true }),
  updateAccountProfile: vi.fn(),
  changeAccountPassword: vi.fn(),
  joinPool: vi.fn(),
  leavePool: vi.fn().mockResolvedValue({ ok: true }),
  createSeek: vi.fn(),
  listSeeks: vi.fn().mockResolvedValue([]),
  listMySeeks: vi.fn().mockResolvedValue([]),
  listMyGames: vi.fn().mockResolvedValue([]),
  getMyGamesOverview: vi.fn().mockResolvedValue({ active: [], recent: [] }),
  listDatabases: vi.fn().mockResolvedValue([]),
  acceptSeek: vi.fn(),
  cancelSeek: vi.fn(),
  archiveMatch: vi.fn().mockResolvedValue({ jobId: 'job-1' }),
  createChallenge: vi.fn(),
  getChallenge: vi.fn(),
  acceptChallenge: vi.fn(),
  cancelChallenge: vi.fn().mockResolvedValue({ ok: true }),
  declineChallenge: vi.fn().mockResolvedValue({ ok: true }),
  listIncomingChallenges: vi.fn().mockResolvedValue({ challenges: [] }),
  getConditionalPremoves: vi.fn().mockResolvedValue({ conditions: {} }),
  setConditionalPremoves: vi.fn(),
  clearConditionalPremoves: vi.fn().mockResolvedValue({ ok: true }),
  submitMove: vi.fn(),
  offerMatch: vi.fn().mockResolvedValue(undefined),
  respondOffer: vi.fn().mockResolvedValue(undefined),
  abortMatch: vi.fn(),
  resignMatch: vi.fn(),
  addTime: vi.fn(),
  chatMatch: vi.fn(),
  getGameReview: vi.fn().mockResolvedValue({ status: 'none', matchId: 'm1' }),
  startGameReview: vi.fn(),
  listLiveGames: vi.fn().mockResolvedValue({ matches: [], count: 0 }),
  getTvGame: vi.fn().mockResolvedValue({ match: null, moves: [], spectators: 0 }),
  createAiMatch: vi.fn(),
}));

vi.mock('@/api/client', () => ({
  createApiClient: () => mockApi,
  getMatchPgnUrl: (matchId: string) => `/api/play/match/${encodeURIComponent(matchId)}/pgn`,
}));

import { AccountProvider } from '@/features/auth/AccountProvider';
import Header from '@/components/Header';
import QuickPairingGrid from './QuickPairingGrid';
import CustomSeekModal from './CustomSeekModal';
import SeekLobby from './SeekLobby';
import ClockWidget from './ClockWidget';
import PlayBoardPanel from './PlayBoardPanel';
import PlayCenter from './PlayCenter';
import { closeSharedPlaySocket } from './playSocket';

const ACCOUNT_ALICE: AccountUser = {
  id: 'user-alice',
  username: 'AliceGM',
  displayName: 'AliceGM',
  bio: 'Tactical player',
  country: 'US',
  title: null,
  createdAt: 1700000000000,
  lastSeenAt: 1700000100000,
};

const mounted: Array<{ root: Root; container: HTMLDivElement }> = [];

async function mount(element: ReturnType<typeof createElement>): Promise<HTMLDivElement> {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  mounted.push({ root, container });
  await act(async () => {
    root.render(element);
  });
  await act(async () => {});
  return container;
}

function setInputValue(input: HTMLInputElement, value: string): void {
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, value);
  input.dispatchEvent(new Event('input', { bubbles: true }));
}

function makeMatch(overrides: Partial<PlayMatch> = {}): PlayMatch {
  return {
    id: 'm-p2-1',
    variant: 'standard',
    timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
    rated: true,
    white: { id: 'user-alice', name: 'AliceGM', username: 'AliceGM', rating: 1500, isGuest: false },
    black: { id: 'user-bob', name: 'BobIM', username: 'BobIM', rating: 1520, isGuest: false },
    startFen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
    ply: 4,
    status: 'finished',
    result: { kind: 'resign', winner: 'w' },
    clocks: { whiteMs: 170_000, blackMs: 165_000 },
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
  setAuthoritativePlayUserId('user-alice');
  window.history.replaceState({}, '', '/');
  useWorkspaceStore.getState().reset();
  mockApi.getAuthMe.mockResolvedValue({
    authenticated: true,
    user: ACCOUNT_ALICE,
    csrfToken: 'csrf-p2',
  });
});

afterEach(() => {
  while (mounted.length > 0) {
    const entry = mounted.pop()!;
    act(() => {
      entry.root.unmount();
    });
    entry.container.remove();
  }
  closeSharedPlaySocket();
  __resetPlayIdentity();
  sessionStorage.clear();
});

describe('Phase 2 SPA routing, correspondence formatting, and profile handle helpers', () => {
  it('parses and serializes /@/:username, /players, /friends, and formats correspondence time controls', () => {
    expect(parseAppRoute('/@/Magnus_Carlsen', '', '')).toEqual({ kind: 'profile', username: 'Magnus_Carlsen' });
    expect(parseAppRoute('/@Magnus_Carlsen', '', '')).toEqual({ kind: 'profile', username: 'Magnus_Carlsen' });
    expect(parseAppRoute('/players', '', '')).toEqual({ kind: 'players' });
    expect(parseAppRoute('/friends', '', '')).toEqual({ kind: 'friends' });

    expect(routeToPath({ kind: 'profile', username: 'AliceGM' })).toBe('/@/AliceGM');
    expect(routeToPath({ kind: 'players' })).toBe('/players');
    expect(routeToPath({ kind: 'friends' })).toBe('/friends');

    navigateToPath('/@/BobIM');
    expect(useWorkspaceStore.getState().appRoute).toEqual({ kind: 'profile', username: 'BobIM' });
    expect(window.location.pathname).toBe('/@/BobIM');

    const corrTc = { kind: 'correspondence' as const, daysPerMove: 3, baseSeconds: 259200, incrementSeconds: 0 };
    expect(formatTimeControlShort(corrTc)).toBe('3d');
    expect(formatTimeControlLabel(corrTc)).toBe('3d/move Correspondence');

    expect(getProfileUsername({ id: 'u1', name: 'AliceGM', rating: 1500 })).toBe('AliceGM');
    expect(getProfileUsername({ id: 'guest-abc', name: 'Guest-ABCD', rating: 1500, isGuest: true })).toBeNull();
    expect(getProfileUsername({ id: 'ai-stockfish-L3', name: 'Stockfish Level 3', rating: 1400, isAi: true })).toBeNull();
  });

  it('ClockWidget formats correspondence clocks cleanly (2d 14h, 5h 12m, 12m 30s, 45s) instead of minutes', async () => {
    expect(formatCorrespondenceMs((2 * 86400 + 14 * 3600) * 1000)).toBe('2d 14h');
    expect(formatCorrespondenceMs((5 * 3600 + 12 * 60) * 1000)).toBe('5h 12m');
    expect(formatCorrespondenceMs((12 * 60 + 30) * 1000)).toBe('12m 30s');
    expect(formatCorrespondenceMs(45_000)).toBe('45s');
    expect(formatCorrespondenceMs(0)).toBe('0s');
    expect(formatClockMs((2 * 86400 + 14 * 3600) * 1000, true)).toBe('2d 14h');

    const corrMatch = makeMatch({
      status: 'playing',
      result: null,
      timeControl: { kind: 'correspondence', daysPerMove: 3, baseSeconds: 3 * 86400, incrementSeconds: 0 },
      clocks: {
        whiteMs: (2 * 86400 + 14 * 3600 + 30) * 1000,
        blackMs: (5 * 3600 + 12 * 60 + 10) * 1000,
      },
      clockUpdatedAt: Date.now(),
    });
    const container = await mount(createElement(ClockWidget, { match: corrMatch, myColor: 'w' }));
    expect(container.textContent).toContain('2d 14h');
    expect(container.textContent).toContain('5h 12m');
    expect(container.textContent).not.toContain('3720:');
  });
});

describe('Phase 2 Rated unlock, Correspondence creation & Direct User Challenges', () => {
  it('unlocks Rated toggle in QuickPairingGrid when signed in via AccountProvider even with OIDC disabled', async () => {
    mockApi.joinPool.mockResolvedValueOnce({ status: 'waiting', poolKey: '180+2:standard:rated', entryId: 'e-r1' });

    const container = await mount(
      createElement(
        AccountProvider,
        null,
        createElement(QuickPairingGrid, { onOpenCustom: vi.fn() }),
      ),
    );

    const ratedBtn = Array.from(container.querySelectorAll('.qp-pill')).find((b) =>
      b.textContent?.trim() === 'Rated',
    ) as HTMLButtonElement;
    expect(ratedBtn).toBeTruthy();
    expect(ratedBtn.disabled).toBe(false);

    await act(async () => { ratedBtn.click(); });
    const tile = container.querySelector('[data-preset="3+2"]') as HTMLButtonElement;
    await act(async () => { tile.click(); });

    expect(mockApi.joinPool).toHaveBeenCalledWith({
      baseSeconds: 180,
      incrementSeconds: 2,
      rated: true,
      variant: 'standard',
    });
  });

  it('CustomSeekModal supports Correspondence daysPerMove and direct user targetUsername challenges', async () => {
    const onClose = vi.fn();
    mockApi.createChallenge.mockResolvedValue({
      id: 'ch-corr-bob',
      url: '/challenge/ch-corr-bob',
      challenger: { id: 'user-alice', name: 'AliceGM', rating: 1500 },
      targetUsername: 'BobIM',
      timeControl: { kind: 'correspondence', daysPerMove: 5, baseSeconds: 5 * 86400, incrementSeconds: 0 },
      variant: 'standard',
      color: 'random',
      rated: true,
      status: 'open',
      createdAt: Date.now(),
      expiresAt: Date.now() + 900_000,
    });

    const container = await mount(
      createElement(
        AccountProvider,
        null,
        createElement(CustomSeekModal, {
          open: true,
          initialMode: 'friend',
          initialTargetUsername: 'BobIM',
          onClose,
        }),
      ),
    );

    // Switch to Correspondence & select 5 days/move
    const corrBtn = Array.from(container.querySelectorAll('.play-segmented button')).find((b) =>
      b.textContent?.includes('Correspondence'),
    ) as HTMLButtonElement;
    await act(async () => { corrBtn.click(); });
    const day5Btn = container.querySelector('[data-days="5"]') as HTMLButtonElement;
    expect(day5Btn).toBeTruthy();
    await act(async () => { day5Btn.click(); });

    // Enable Rated
    const ratedBtn = Array.from(container.querySelectorAll('.play-segmented button')).find((b) =>
      b.textContent?.trim() === 'Rated',
    ) as HTMLButtonElement;
    expect(ratedBtn.disabled).toBe(false);
    await act(async () => { ratedBtn.click(); });

    const submitBtn = container.querySelector('button[type="submit"]') as HTMLButtonElement;
    expect(submitBtn.textContent).toContain('Challenge @BobIM');
    await act(async () => { submitBtn.click(); });

    expect(mockApi.createChallenge).toHaveBeenCalledWith({
      timeControl: { kind: 'correspondence', daysPerMove: 5, baseSeconds: 5 * 86400, incrementSeconds: 0 },
      variant: 'standard',
      color: 'random',
      rated: true,
      targetUsername: 'BobIM',
    });
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it('SeekLobby unlocks Rated when signed in, supports Correspondence days/move, and links non-guest seek owners', async () => {
    mockApi.listSeeks.mockResolvedValue([
      {
        id: 'seek-bob',
        owner: { id: 'user-bob', name: 'BobIM', rating: 1740, isGuest: false },
        timeControl: { kind: 'correspondence', daysPerMove: 3, baseSeconds: 259200, incrementSeconds: 0 },
        variant: 'standard',
        rated: true,
        color: 'random',
        ratingRange: null,
        createdAt: Date.now(),
      },
    ]);
    mockApi.createSeek.mockResolvedValue({ id: 's-corr' });

    const container = await mount(
      createElement(AccountProvider, null, createElement(SeekLobby)),
    );

    // Rated checkbox unlocked!
    const ratedCheck = container.querySelector('.lobby-check input[type="checkbox"]') as HTMLInputElement;
    expect(ratedCheck.disabled).toBe(false);
    await act(async () => { ratedCheck.click(); });

    // Select Correspondence time control & 7 days/move
    const tcSelect = container.querySelector('select[aria-label="Time control"]') as HTMLSelectElement;
    const corrOpt = Array.from(tcSelect.options).find((o) => o.text.includes('Correspondence'));
    expect(corrOpt).toBeTruthy();
    await act(async () => {
      tcSelect.value = corrOpt!.value;
      tcSelect.dispatchEvent(new Event('change', { bubbles: true }));
    });
    const daysSelect = container.querySelector('select[aria-label="Days per move"]') as HTMLSelectElement;
    expect(daysSelect).toBeTruthy();
    await act(async () => {
      daysSelect.value = '7';
      daysSelect.dispatchEvent(new Event('change', { bubbles: true }));
    });

    const createBtn = container.querySelector('.primary-btn') as HTMLButtonElement;
    await act(async () => { createBtn.click(); });
    expect(mockApi.createSeek).toHaveBeenCalledWith(
      expect.objectContaining({
        rated: true,
        timeControl: { kind: 'correspondence', daysPerMove: 7, baseSeconds: 7 * 86400, incrementSeconds: 0 },
      }),
    );

    // Clicking seek owner profile link navigates to /@/BobIM
    const ownerLink = container.querySelector('.seek-owner .player-profile-link') as HTMLButtonElement;
    expect(ownerLink).toBeTruthy();
    await act(async () => { ownerLink.click(); });
    expect(window.location.pathname).toBe('/@/BobIM');
  });
});

describe('Phase 2 Rating Delta Display, Conditional Premoves, Active Games Bar & Header Challenges', () => {
  it('PlayBoardPanel renders post-game Rating Delta badges (+14 green / -12 red) and clickable profile links', async () => {
    const finished = makeMatch({
      status: 'finished',
      result: { kind: 'mate', winner: 'w' },
      ratingChanges: {
        white: { perf: 'blitz', before: 1500, after: 1514, delta: 14 },
        black: { perf: 'blitz', before: 1520, after: 1508, delta: -12 },
      },
    });
    useWorkspaceStore.getState().setActiveMatch(finished);

    const container = await mount(createElement(PlayBoardPanel));
    const badge = container.querySelector('.rating-delta-badge.delta-pos');
    expect(badge?.textContent).toContain('Blitz 1514 (+14)');
    expect(container.querySelector('.rating-delta-inline.delta-neg')?.textContent).toContain('(-12)');

    // Clicking opponent name navigates to /@/BobIM
    const oppLink = container.querySelector('.play-opponent .player-profile-link') as HTMLButtonElement;
    expect(oppLink?.textContent).toBe('BobIM');
    await act(async () => { oppLink.click(); });
    expect(window.location.pathname).toBe('/@/BobIM');
  });

  it('PlayBoardPanel Conditional Premoves drawer hydrates via GET, adds/clears entries, and clears on +1 ply move', async () => {
    mockApi.getConditionalPremoves.mockResolvedValueOnce({ conditions: { d7d5: 'e4d5' } });
    mockApi.setConditionalPremoves.mockImplementation(async (_id: string, conds: Record<string, string>) => ({
      conditions: conds,
    }));
    const corrMatch = makeMatch({
      id: 'm-corr-77',
      ply: 1,
      status: 'playing',
      result: null,
      timeControl: { kind: 'correspondence', daysPerMove: 3, baseSeconds: 259200, incrementSeconds: 0 },
      clocks: { whiteMs: 259200_000, blackMs: 259200_000 },
    });
    useWorkspaceStore.getState().setActiveMatch(corrMatch);

    const container = await mount(createElement(PlayBoardPanel));
    expect(mockApi.getConditionalPremoves).toHaveBeenCalledWith('m-corr-77');
    const toggle = container.querySelector('.cond-drawer-toggle') as HTMLButtonElement;
    expect(toggle).toBeTruthy();
    expect(toggle.textContent).toContain('(1)');
    await act(async () => { toggle.click(); });
    expect(container.textContent).toContain('d7d5');

    const oppInput = container.querySelector('input[aria-label="Expected opponent UCI move"]') as HTMLInputElement;
    const replyInput = container.querySelector('input[aria-label="Planned reply UCI move"]') as HTMLInputElement;
    const form = container.querySelector('form.cond-premove-form') as HTMLFormElement;

    await act(async () => {
      setInputValue(oppInput, 'e7e5');
      setInputValue(replyInput, 'g1f3');
    });
    await act(async () => {
      form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });
    expect(mockApi.setConditionalPremoves).toHaveBeenCalledWith('m-corr-77', { d7d5: 'e4d5', e7e5: 'g1f3' });
    expect(container.textContent).toContain('e7e5');
    expect(container.textContent).toContain('g1f3');

    // A +1 ply WS move clears local conditions immediately (matching server behavior)
    await act(async () => {
      useWorkspaceStore.getState().patchMatch({ ply: 2 });
    });
    expect(container.querySelectorAll('.cond-premove-item')).toHaveLength(0);

    // Re-add then Clear all calls DELETE endpoint
    await act(async () => {
      setInputValue(oppInput, 'c7c5');
      setInputValue(replyInput, 'g1f3');
    });
    await act(async () => {
      form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });
    expect(container.querySelectorAll('.cond-premove-item')).toHaveLength(1);

    const clearBtn = container.querySelector('.cond-clear-btn') as HTMLButtonElement;
    await act(async () => { clearBtn.click(); });
    expect(mockApi.clearConditionalPremoves).toHaveBeenCalledWith('m-corr-77');
    expect(container.querySelectorAll('.cond-premove-item')).toHaveLength(0);
  });

  it('PlayCenter shows Your Games / Active Correspondence bar highlighting myTurn games', async () => {
    mockApi.getMyGamesOverview.mockResolvedValue({
      active: [
        {
          id: 'm-active-corr',
          variant: 'standard',
          timeControl: { kind: 'correspondence', daysPerMove: 3, baseSeconds: 259200, incrementSeconds: 0 },
          rated: true,
          white: { id: 'user-alice', name: 'AliceGM', rating: 1500 },
          black: { id: 'user-bob', name: 'BobIM', rating: 1520 },
          status: 'playing',
          myTurn: true,
        },
      ],
      recent: [],
    });

    const container = await mount(createElement(AccountProvider, null, createElement(PlayCenter)));
    const bar = container.querySelector('.your-games-bar');
    expect(bar).toBeTruthy();
    expect(bar?.textContent).toContain('Your Games (1)');
    expect(bar?.textContent).toContain('BobIM');
    expect(bar?.textContent).toContain('Your turn');

    const chip = container.querySelector('.your-game-chip.my-turn') as HTMLButtonElement;
    await act(async () => { chip.click(); });
    expect(window.location.pathname).toBe('/game/m-active-corr');
  });

  it('Header shows Players/Friends nav, @username menu, and incoming direct Challenge Accept & Decline', async () => {
    const incoming: PlayChallenge[] = [
      {
        id: 'ch-in-1',
        url: '/challenge/ch-in-1',
        challenger: { id: 'user-bob', name: 'BobIM', username: 'BobIM', rating: 1620, isGuest: false },
        targetUserId: 'user-alice',
        targetUsername: 'AliceGM',
        timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
        variant: 'standard',
        color: 'random',
        rated: true,
        status: 'open',
        createdAt: Date.now(),
        expiresAt: Date.now() + 900_000,
      },
      {
        id: 'ch-in-2',
        url: '/challenge/ch-in-2',
        challenger: { id: 'user-carol', name: 'CarolFM', username: 'CarolFM', rating: 1800, isGuest: false },
        targetUserId: 'user-alice',
        targetUsername: 'AliceGM',
        timeControl: { kind: 'correspondence', daysPerMove: 2, baseSeconds: 172800, incrementSeconds: 0 },
        variant: 'standard',
        color: 'white',
        rated: false,
        status: 'open',
        createdAt: Date.now(),
        expiresAt: Date.now() + 900_000,
      },
    ];
    mockApi.listIncomingChallenges.mockResolvedValue({ challenges: incoming });
    mockApi.acceptChallenge.mockResolvedValue(makeMatch({ id: 'm-accepted-1', status: 'playing', result: null }));

    const container = await mount(
      createElement(AccountProvider, null, createElement(Header, { onOpenAuth: vi.fn() })),
    );

    expect(container.textContent).toContain('Players');
    expect(container.textContent).toContain('Friends');
    expect(container.querySelector('.header-user-handle')?.textContent).toBe('@AliceGM');
    expect(container.querySelector('.header-badge-count')?.textContent).toBe('2');

    // Open Challenges popover
    const bell = container.querySelector('.header-challenges-btn') as HTMLButtonElement;
    await act(async () => { bell.click(); });
    expect(container.querySelectorAll('.header-challenge-item')).toHaveLength(2);

    // Decline second challenge
    const declineBtns = container.querySelectorAll('.challenge-decline-btn');
    await act(async () => { (declineBtns[1] as HTMLButtonElement).click(); });
    expect(mockApi.declineChallenge).toHaveBeenCalledWith('ch-in-2');
    expect(container.querySelectorAll('.header-challenge-item')).toHaveLength(1);

    // Accept first challenge -> navigates to /game/m-accepted-1
    const acceptBtn = container.querySelector('.challenge-accept-btn') as HTMLButtonElement;
    await act(async () => { acceptBtn.click(); });
    expect(mockApi.acceptChallenge).toHaveBeenCalledWith('ch-in-1');
    expect(window.location.pathname).toBe('/game/m-accepted-1');
    expect(useWorkspaceStore.getState().activeMatchId).toBe('m-accepted-1');
  });
});
