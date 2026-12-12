import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement } from 'react';
import { useWorkspaceStore } from '@/state/workspace';
import { __resetPlayIdentity, setAuthoritativePlayUserId } from './playIdentity';
import { parseAppRoute, routeToPath, classifyTimeControlKind, formatTimeControlLabel } from './playRouting';
import type { GameReviewResult, PlayChallenge, PlayMatch, PlayMove } from '@/types';

const mockApi = vi.hoisted(() => ({
  joinPool: vi.fn(),
  leavePool: vi.fn().mockResolvedValue({ ok: true }),
  createSeek: vi.fn(),
  createChallenge: vi.fn(),
  getChallenge: vi.fn(),
  acceptChallenge: vi.fn(),
  cancelChallenge: vi.fn().mockResolvedValue({ ok: true }),
  createAiMatch: vi.fn(),
  listLiveGames: vi.fn().mockResolvedValue({ matches: [], count: 0 }),
  getTvGame: vi.fn().mockResolvedValue({ match: null, moves: [], spectators: 0 }),
  chatMatch: vi.fn(),
  startGameReview: vi.fn(),
  getGameReview: vi.fn().mockResolvedValue({ status: 'none', matchId: 'm1' }),
}));

vi.mock('@/api/client', () => ({
  createApiClient: () => mockApi,
  getMatchPgnUrl: (matchId: string) => `/api/play/match/${encodeURIComponent(matchId)}/pgn`,
}));

import QuickPairingGrid from './QuickPairingGrid';
import CustomSeekModal from './CustomSeekModal';
import PlayAiModal from './PlayAiModal';
import ChallengePage from './ChallengePage';
import LiveGamesPanel from './LiveGamesPanel';
import MatchChat from './MatchChat';
import GameReviewPanel from './GameReviewPanel';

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

function makeMatch(overrides: Partial<PlayMatch> = {}): PlayMatch {
  return {
    id: 'm1',
    variant: 'standard',
    timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
    rated: false,
    white: { id: 'user-me', name: 'Me', rating: 1500 },
    black: { id: 'user-opp', name: 'Opp', rating: 1550 },
    startFen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
    ply: 2,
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
  setAuthoritativePlayUserId('user-me');
  window.history.replaceState({}, '', '/');
  useWorkspaceStore.getState().reset();
});

afterEach(() => {
  while (mounted.length > 0) {
    const entry = mounted.pop()!;
    act(() => {
      entry.root.unmount();
    });
    entry.container.remove();
  }
  __resetPlayIdentity();
  sessionStorage.clear();
});

describe('playRouting SPA URL parsing & time control formatting', () => {
  it('parses all Phase 1 SPA paths and backwards-compatible ?mode=play / #play URLs', () => {
    expect(parseAppRoute('/', '', '')).toEqual({ kind: 'play' });
    expect(parseAppRoute('/play', '', '')).toEqual({ kind: 'play' });
    expect(parseAppRoute('/', '?mode=play', '')).toEqual({ kind: 'play' });
    expect(parseAppRoute('/', '', '#play')).toEqual({ kind: 'play' });
    expect(parseAppRoute('/analysis', '', '')).toEqual({ kind: 'analysis' });
    expect(parseAppRoute('/workspace', '', '')).toEqual({ kind: 'analysis' });
    expect(parseAppRoute('/', '?mode=analysis', '')).toEqual({ kind: 'analysis' });
    expect(parseAppRoute('/tv', '', '')).toEqual({ kind: 'tv' });
    expect(parseAppRoute('/game/m-123', '', '')).toEqual({ kind: 'game', matchId: 'm-123' });
    expect(parseAppRoute('/challenge/ch-xyz', '', '')).toEqual({ kind: 'challenge', challengeId: 'ch-xyz' });

    expect(routeToPath({ kind: 'play' })).toBe('/');
    expect(routeToPath({ kind: 'tv' })).toBe('/tv');
    expect(routeToPath({ kind: 'analysis' })).toBe('/analysis');
    expect(routeToPath({ kind: 'game', matchId: 'm-1' })).toBe('/game/m-1');
    expect(routeToPath({ kind: 'challenge', challengeId: 'c-1' })).toBe('/challenge/c-1');
  });

  it('classifies and formats bullet, blitz, rapid, classical, and unlimited time controls', () => {
    expect(classifyTimeControlKind(60, 0)).toBe('bullet');
    expect(classifyTimeControlKind(180, 2)).toBe('blitz');
    expect(classifyTimeControlKind(600, 0)).toBe('rapid');
    expect(classifyTimeControlKind(1800, 0)).toBe('classical');
    expect(classifyTimeControlKind(0, 0)).toBe('unlimited');
    expect(formatTimeControlLabel({ kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 })).toBe('3+2 Blitz');
    expect(formatTimeControlLabel({ kind: 'unlimited', baseSeconds: 0, incrementSeconds: 0 })).toBe('Unlimited');
  });
});

describe('QuickPairingGrid', () => {
  it('renders 12 tiles, joins pool with waiting/cancel state, and launches match when paired immediately', async () => {
    const onOpenCustom = vi.fn();
    mockApi.joinPool.mockResolvedValueOnce({ status: 'waiting', poolKey: '180+2:standard:casual', entryId: 'e1' });

    const container = await mount(createElement(QuickPairingGrid, { onOpenCustom }));
    const tiles = container.querySelectorAll('.qp-tile');
    expect(tiles).toHaveLength(12);

    // Click 3+2 Blitz -> waiting state
    const tile32 = container.querySelector('[data-preset="3+2"]') as HTMLButtonElement;
    await act(async () => { tile32.click(); });
    expect(mockApi.joinPool).toHaveBeenCalledWith({
      baseSeconds: 180,
      incrementSeconds: 2,
      rated: false,
      variant: 'standard',
    });
    expect(container.querySelector('.pool-searching-banner')?.textContent).toContain('Searching for opponent');

    // Click Cancel -> leaves pool
    const cancelBtn = container.querySelector('.pool-cancel-btn') as HTMLButtonElement;
    await act(async () => { cancelBtn.click(); });
    expect(mockApi.leavePool).toHaveBeenCalledTimes(1);
    expect(container.querySelector('.pool-searching-banner')).toBeNull();

    // Instant pair response launches match and updates route
    const pairedMatch = makeMatch({ id: 'm-paired', status: 'playing', result: null });
    mockApi.joinPool.mockResolvedValueOnce({ status: 'paired', match: pairedMatch });
    const tile10 = container.querySelector('[data-preset="1+0"]') as HTMLButtonElement;
    await act(async () => { tile10.click(); });
    expect(useWorkspaceStore.getState().activeMatchId).toBe('m-paired');
    expect(window.location.pathname).toBe('/game/m-paired');

    // Custom tile invokes callback
    useWorkspaceStore.getState().setPoolSearch(null);
    const customTile = container.querySelector('[data-preset="custom"]') as HTMLButtonElement;
    await act(async () => { customTile.click(); });
    expect(onOpenCustom).toHaveBeenCalledTimes(1);
  });
});

describe('CustomSeekModal & PlayAiModal', () => {
  it('CustomSeekModal creates a friend challenge link and navigates to /challenge/:id', async () => {
    const onClose = vi.fn();
    const challenge: PlayChallenge = {
      id: 'ch-friend-1',
      url: '/challenge/ch-friend-1',
      challenger: { id: 'user-me', name: 'Me', rating: 1500 },
      timeControl: { kind: 'blitz', baseSeconds: 300, incrementSeconds: 3 },
      variant: 'standard',
      color: 'random',
      rated: false,
      status: 'open',
      createdAt: Date.now(),
      expiresAt: Date.now() + 900_000,
    };
    mockApi.createChallenge.mockResolvedValue(challenge);

    const container = await mount(
      createElement(CustomSeekModal, { open: true, initialMode: 'friend', onClose }),
    );
    const submitBtn = container.querySelector('button[type="submit"]') as HTMLButtonElement;
    expect(submitBtn.textContent).toContain('Create Challenge Link');

    await act(async () => { submitBtn.click(); });
    expect(mockApi.createChallenge).toHaveBeenCalledWith(
      expect.objectContaining({ variant: 'standard', rated: false, color: 'random' }),
    );
    expect(window.location.pathname).toBe('/challenge/ch-friend-1');
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it('PlayAiModal lets user select Stockfish Level 1-8 and launches an AI match', async () => {
    const onClose = vi.fn();
    const aiMatch = makeMatch({
      id: 'm-sf-6',
      status: 'playing',
      result: null,
      black: { id: 'ai-stockfish-L6', name: 'Stockfish Level 6', rating: 2300, isAi: true, aiLevel: 6 },
    });
    mockApi.createAiMatch.mockResolvedValue(aiMatch);

    const container = await mount(createElement(PlayAiModal, { open: true, onClose }));
    expect(container.querySelectorAll('.ai-level-btn')).toHaveLength(8);

    const lvl6 = container.querySelector('[data-level="6"]') as HTMLButtonElement;
    await act(async () => { lvl6.click(); });
    const submitBtn = container.querySelector('button[type="submit"]') as HTMLButtonElement;
    await act(async () => { submitBtn.click(); });

    expect(mockApi.createAiMatch).toHaveBeenCalledWith(
      expect.objectContaining({ level: 6, variant: 'standard', color: 'white' }),
    );
    expect(useWorkspaceStore.getState().activeMatchId).toBe('m-sf-6');
    expect(window.location.pathname).toBe('/game/m-sf-6');
    expect(onClose).toHaveBeenCalledTimes(1);
  });
});

describe('ChallengePage (/challenge/:id)', () => {
  it('shows Accept Challenge button for invitee and launches match on accept', async () => {
    const ch: PlayChallenge = {
      id: 'ch-99',
      url: '/challenge/ch-99',
      challenger: { id: 'user-friend', name: 'MagnusFriend', rating: 1850 },
      timeControl: { kind: 'rapid', baseSeconds: 600, incrementSeconds: 5 },
      variant: 'chess960',
      color: 'white',
      rated: false,
      status: 'open',
      createdAt: Date.now(),
      expiresAt: Date.now() + 900_000,
    };
    const match = makeMatch({ id: 'm-ch-99', status: 'playing', result: null, variant: 'chess960' });
    mockApi.getChallenge.mockResolvedValue(ch);
    mockApi.acceptChallenge.mockResolvedValue(match);

    const container = await mount(createElement(ChallengePage, { challengeId: 'ch-99' }));
    expect(container.textContent).toContain('MagnusFriend challenges you!');
    expect(container.textContent).toContain('10+5 Rapid');
    expect(container.textContent).toContain('Chess960');

    const acceptBtn = container.querySelector('.accept-challenge-btn') as HTMLButtonElement;
    expect(acceptBtn).toBeTruthy();
    await act(async () => { acceptBtn.click(); });
    expect(mockApi.acceptChallenge).toHaveBeenCalledWith('ch-99');
    expect(useWorkspaceStore.getState().activeMatchId).toBe('m-ch-99');
    expect(window.location.pathname).toBe('/game/m-ch-99');
  });

  it('shows Copy Link + Cancel for challenger owner, and Expired notice when expired', async () => {
    const owned: PlayChallenge = {
      id: 'ch-mine',
      url: '/challenge/ch-mine',
      challenger: { id: 'user-me', name: 'Me', rating: 1500 },
      timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
      variant: 'standard',
      color: 'random',
      rated: false,
      status: 'open',
      createdAt: Date.now(),
      expiresAt: Date.now() + 900_000,
    };
    mockApi.getChallenge.mockResolvedValueOnce(owned);
    const container = await mount(createElement(ChallengePage, { challengeId: 'ch-mine' }));
    expect(container.querySelector('.copy-link-btn')).toBeTruthy();
    const cancelBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Cancel challenge'),
    ) as HTMLButtonElement;
    await act(async () => { cancelBtn.click(); });
    expect(mockApi.cancelChallenge).toHaveBeenCalledWith('ch-mine');

    mockApi.getChallenge.mockResolvedValueOnce({ ...owned, id: 'ch-exp', status: 'expired' });
    const expContainer = await mount(createElement(ChallengePage, { challengeId: 'ch-exp' }));
    expect(expContainer.textContent).toContain('Challenge expired');
  });
});

describe('LiveGamesPanel, MatchChat & GameReviewPanel', () => {
  it('LiveGamesPanel renders active matches with spectator counts and Watch button', async () => {
    mockApi.listLiveGames.mockResolvedValue({
      count: 1,
      matches: [
        {
          id: 'm-live-1',
          variant: 'chess960',
          timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
          rated: false,
          white: { id: 'w1', name: 'Alice', rating: 1700 },
          black: { id: 'b1', name: 'Bob', rating: 1680 },
          movesCount: 14,
          spectators: 6,
        },
      ],
    });
    const onWatchGame = vi.fn();
    const container = await mount(createElement(LiveGamesPanel, { onWatchGame }));
    expect(container.textContent).toContain('Alice');
    expect(container.textContent).toContain('Bob');
    expect(container.textContent).toContain('👁 6');

    const watchBtn = container.querySelector('.watch-game-btn') as HTMLButtonElement;
    await act(async () => { watchBtn.click(); });
    expect(onWatchGame).toHaveBeenCalledWith('m-live-1');
  });

  it('MatchChat sends messages, renders incoming messages, surfaces moderation errors, and restricts spectators', async () => {
    mockApi.chatMatch.mockResolvedValueOnce({ side: 'w', name: 'Me', text: 'Good luck!', ts: Date.now() });
    const container = await mount(createElement(MatchChat, { matchId: 'm-chat', canSend: true, open: true }));
    const input = container.querySelector('input[aria-label="Chat message"]') as HTMLInputElement;
    const form = container.querySelector('form.match-chat-form') as HTMLFormElement;
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, 'Good luck!');
      input.dispatchEvent(new Event('input', { bubbles: true }));
    });
    await act(async () => {
      form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });
    expect(mockApi.chatMatch).toHaveBeenCalledWith('m-chat', 'Good luck!');
    expect(container.textContent).toContain('Good luck!');

    // Moderation rejection surfaces inline alert
    mockApi.chatMatch.mockRejectedValueOnce(new Error('Message blocked by chat moderation'));
    await act(async () => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!.call(input, 'spam link');
      input.dispatchEvent(new Event('input', { bubbles: true }));
    });
    await act(async () => {
      form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });
    expect(container.querySelector('.chat-error')?.textContent).toContain('Message blocked by chat moderation');

    // Spectator sees read-only chat
    const specContainer = await mount(createElement(MatchChat, { matchId: 'm-chat', canSend: false, open: true }));
    expect(specContainer.querySelector('form.match-chat-form')).toBeNull();
    expect(specContainer.textContent).toContain('read-only');
  });

  it('GameReviewPanel requests analysis, shows progress, renders complete accuracy/ACPL/mistakes, and jumps ply on click', async () => {
    const match = makeMatch({ id: 'm-rev' });
    const moves: PlayMove[] = [
      { ply: 1, san: 'e4', uci: 'e2e4', fen: 'f1', clockMsAfter: 179_000, latencyMs: 0 },
      { ply: 2, san: 'f6', uci: 'f7f6', fen: 'f2', clockMsAfter: 179_000, latencyMs: 0 },
    ];
    mockApi.getGameReview.mockResolvedValueOnce({ status: 'none', matchId: 'm-rev' });
    mockApi.startGameReview.mockResolvedValueOnce({ status: 'running', matchId: 'm-rev', completed: 1, total: 2 });

    const onSelectPly = vi.fn();
    const container = await mount(
      createElement(GameReviewPanel, { match, moves, viewPly: null, onSelectPly }),
    );
    const reqBtn = container.querySelector('.request-review-btn') as HTMLButtonElement;
    expect(reqBtn).toBeTruthy();
    await act(async () => { reqBtn.click(); });
    expect(mockApi.startGameReview).toHaveBeenCalledWith('m-rev');
    expect(container.querySelector('.game-review-progress')?.textContent).toContain('1 / 2');

    // Complete review arrives via store (WS match.review.done)
    const doneReview: GameReviewResult = {
      status: 'complete',
      matchId: 'm-rev',
      completed: 2,
      total: 2,
      whiteAccuracy: 94.6,
      blackAccuracy: 62.1,
      whiteAcpl: 12,
      blackAcpl: 140,
      summary: {
        white: { inaccuracies: 0, mistakes: 0, blunders: 0 },
        black: { inaccuracies: 0, mistakes: 0, blunders: 1 },
      },
      plies: [
        { ply: 1, san: 'e4', uci: 'e2e4', fenBefore: match.startFen, evalCp: 25, mate: null, winPct: 51, bestMove: 'e2e4', classification: 'best', cpLoss: 0 },
        { ply: 2, san: 'f6', uci: 'f7f6', fenBefore: 'f1', evalCp: 240, mate: null, winPct: 72, bestMove: 'e7e5', classification: 'blunder', cpLoss: 215 },
      ],
      keyMoments: [
        { ply: 2, san: 'f6', reason: 'Weakens kingside dark squares', bestMove: 'e7e5' },
      ],
    };
    await act(async () => {
      useWorkspaceStore.getState().setGameReview('m-rev', doneReview);
    });
    expect(container.textContent).toContain('94.6%');
    expect(container.textContent).toContain('62.1%');
    expect(container.textContent).toContain('ACPL: 12');
    expect(container.textContent).toContain('Weakens kingside dark squares');

    // Clicking a key moment jumps board to that ply
    const momentBtn = container.querySelector('.review-moment-btn') as HTMLButtonElement;
    expect(momentBtn).toBeTruthy();
    await act(async () => { momentBtn.click(); });
    expect(onSelectPly).toHaveBeenCalledWith(2);
  });
});
