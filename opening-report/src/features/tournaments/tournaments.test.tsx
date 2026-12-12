import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement } from 'react';
import { useWorkspaceStore } from '@/state/workspace';
import {
  __resetPlayIdentity,
  setAccountSession,
  setAuthoritativePlayUserId,
} from '@/features/play/playIdentity';
import { createPlaySocket, closeSharedPlaySocket } from '@/features/play/playSocket';
import { usePlaySocket } from '@/features/play/usePlaySocket';
import MatchControls from '@/features/play/MatchControls';
import PlayBoardPanel from '@/features/play/PlayBoardPanel';
import { TournamentsPage } from './TournamentsPage';
import type {
  AccountUser,
  PlayEvent,
  PlayMatch,
  TournamentDetailResponse,
  TournamentSummary,
} from '@/types';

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

async function flush(ticks = 4): Promise<void> {
  for (let i = 0; i < ticks; i++) {
    await act(async () => {
      await Promise.resolve();
    });
  }
}

const currentUser: AccountUser = {
  id: 'u-alice',
  username: 'alice',
  displayName: 'Alice',
  bio: '',
  country: 'US',
  title: null,
  createdAt: 1_700_000_000_000,
  lastSeenAt: 1_700_000_000_000,
};

function makeTournamentSummary(overrides: Partial<TournamentSummary> = {}): TournamentSummary {
  return {
    id: 't-arena-1',
    name: 'Friday Blitz Arena',
    system: 'arena',
    variant: 'crazyhouse',
    timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
    rated: true,
    durationMinutes: 30,
    nbRounds: null,
    currentRound: null,
    status: 'started',
    berserkable: true,
    createdBy: 'u-alice',
    createdByUsername: 'alice',
    startsAt: Date.now() - 60_000,
    endsAt: Date.now() + 1_200_000,
    nbPlayers: 12,
    ...overrides,
  };
}

function makeArenaDetail(overrides: Partial<TournamentDetailResponse> = {}): TournamentDetailResponse {
  return {
    tournament: makeTournamentSummary(),
    standings: [
      {
        userId: 'u-alice',
        username: 'alice',
        rating: 1920,
        score: 14,
        performance: 2050,
        streak: 3,
        gamesPlayed: 5,
        wins: 4,
        draws: 0,
        losses: 1,
        berserkCount: 2,
        withdrawn: false,
        rank: 1,
      },
      {
        userId: 'u-bob',
        username: 'bob',
        rating: 1810,
        score: 6,
        performance: 1790,
        streak: 0,
        gamesPlayed: 4,
        wins: 3,
        draws: 0,
        losses: 1,
        berserkCount: 0,
        withdrawn: false,
        rank: 2,
      },
    ],
    pairings: [
      {
        id: 'p-1',
        roundNumber: 1,
        matchId: 'match-live-99',
        whiteId: 'u-alice',
        blackId: 'u-bob',
        whiteUsername: 'alice',
        blackUsername: 'bob',
        whiteBerserk: true,
        blackBerserk: false,
        result: null,
      },
    ],
    myJoined: true,
    ...overrides,
  };
}

function makeSwissDetail(): TournamentDetailResponse {
  return {
    tournament: makeTournamentSummary({
      id: 't-swiss-1',
      name: 'Sunday Classical Swiss',
      system: 'swiss',
      variant: 'standard',
      durationMinutes: null,
      nbRounds: 5,
      currentRound: 2,
      berserkable: false,
      endsAt: null,
    }),
    standings: [
      {
        userId: 'u-alice',
        username: 'alice',
        rating: 2010,
        score: 2,
        performance: 2150,
        streak: 2,
        gamesPlayed: 2,
        wins: 2,
        draws: 0,
        losses: 0,
        berserkCount: 0,
        tiebreakBuchholz: 3.5,
        tiebreakSb: 2.75,
        withdrawn: false,
        rank: 1,
      },
    ],
    pairings: [
      {
        id: 'sp-1',
        roundNumber: 2,
        matchId: 'match-swiss-2',
        whiteId: 'u-alice',
        blackId: 'u-carol',
        whiteUsername: 'alice',
        blackUsername: 'carol',
        whiteBerserk: false,
        blackBerserk: false,
        result: '1-0',
      },
    ],
    myJoined: true,
  };
}

function makeArenaMatch(overrides: Partial<PlayMatch> = {}): PlayMatch {
  return {
    id: 'm-arena-1',
    variant: 'standard',
    timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
    rated: true,
    white: { id: 'u-alice', name: 'Alice', username: 'alice', rating: 1900 },
    black: { id: 'u-bob', name: 'Bob', username: 'bob', rating: 1850 },
    startFen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
    ply: 0,
    status: 'playing',
    result: null,
    clocks: { whiteMs: 180_000, blackMs: 180_000 },
    clockUpdatedAt: Date.now(),
    drawOfferSide: null,
    rematchOfferSide: null,
    tournamentId: 't-arena-1',
    berserkable: true,
    whiteBerserk: false,
    blackBerserk: false,
    ...overrides,
  };
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

let origFetch: typeof globalThis.fetch;

beforeEach(() => {
  origFetch = globalThis.fetch;
  localStorage.clear();
  sessionStorage.clear();
  __resetPlayIdentity();
  setAccountSession('u-alice', 'csrf-test-token');
  setAuthoritativePlayUserId('u-alice');
  useWorkspaceStore.getState().setActiveMatch(null);
  useWorkspaceStore.getState().setActiveMatchMoves([]);
  closeSharedPlaySocket();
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
  globalThis.fetch = origFetch;
  vi.useRealTimers();
  vi.restoreAllMocks();
  __resetPlayIdentity();
  delete (window as { SCIDB_PLAY_WS?: unknown }).SCIDB_PLAY_WS;
});

describe('Tournaments UI & API (Phase 4)', () => {
  it('lists tournaments, filters tabs, creates a tournament with X-CW-CSRF, and navigates to detail', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = (init?.method || 'GET').toUpperCase();
      if (method === 'GET' && url.includes('/tournaments')) {
        return jsonResponse({ tournaments: [makeTournamentSummary()] });
      }
      if (method === 'POST' && url.endsWith('/tournaments')) {
        return jsonResponse(
          makeArenaDetail({
            tournament: makeTournamentSummary({ id: 't-new-42', name: 'Crazyhouse Cup', status: 'created' }),
          }),
        );
      }
      return jsonResponse({}, 404);
    });
    globalThis.fetch = fetchMock as unknown as typeof fetch;

    const onNavigate = vi.fn();
    const container = mount(
      createElement(TournamentsPage, {
        tournamentId: null,
        currentUser,
        onNavigate,
        onWatchMatch: vi.fn(),
        onOpenAuth: vi.fn(),
      }),
    );
    await flush();

    expect(container.textContent).toContain('Friday Blitz Arena');
    expect(container.textContent).toContain('Crazyhouse');
    expect(container.textContent).toContain('12 players');

    // Open Create Tournament modal.
    const createBtn = Array.from(container.querySelectorAll('button')).find((b) =>
      b.textContent?.includes('Create Tournament'),
    ) as HTMLButtonElement;
    act(() => {
      createBtn.click();
    });

    const nameInput = container.querySelector('#t-name') as HTMLInputElement;
    const variantSelect = container.querySelector('#t-variant') as HTMLSelectElement;
    expect(nameInput).toBeTruthy();
    expect(Array.from(variantSelect.options)).toHaveLength(7);

    // Toggle Swiss -> Rounds field appears and Berserk hides; toggle back to Arena -> Duration & Berserk appear.
    const swissBtn = Array.from(container.querySelectorAll('.tournament-segmented button')).find(
      (b) => b.textContent === 'Swiss',
    ) as HTMLButtonElement;
    act(() => {
      swissBtn.click();
    });
    expect(container.querySelector('#t-rounds')).toBeTruthy();
    expect(container.querySelector('#t-duration')).toBeNull();

    const arenaBtn = Array.from(container.querySelectorAll('.tournament-segmented button')).find(
      (b) => b.textContent === 'Arena',
    ) as HTMLButtonElement;
    act(() => {
      arenaBtn.click();
    });
    expect(container.querySelector('#t-duration')).toBeTruthy();

    // Fill name & submit.
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')!.set!;
    act(() => {
      setter.call(nameInput, 'Crazyhouse Cup');
      nameInput.dispatchEvent(new Event('input', { bubbles: true }));
    });
    const form = container.querySelector('.tournament-form') as HTMLFormElement;
    await act(async () => {
      form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });
    await flush();

    const postCall = fetchMock.mock.calls.find(([, init]) => (init?.method || 'GET').toUpperCase() === 'POST');
    expect(postCall).toBeTruthy();
    expect((postCall![1] as RequestInit).credentials).toBe('include');
    const headers = (postCall![1] as RequestInit).headers as Record<string, string>;
    expect(headers['X-CW-CSRF']).toBe('csrf-test-token');
    expect(onNavigate).toHaveBeenCalledWith('/tournaments/t-new-42');
  });

  it('renders Arena detail with fire streak, clickable @username, Watch button, Join/Start actions & 5s refresh cleared on unmount', async () => {
    vi.useFakeTimers();
    let detailCalls = 0;
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = (init?.method || 'GET').toUpperCase();
      if (method === 'GET' && url.includes('/tournaments/t-arena-1')) {
        detailCalls += 1;
        return jsonResponse(makeArenaDetail());
      }
      if (method === 'POST' && url.includes('/tournaments/t-arena-1/finish')) {
        return jsonResponse(
          makeArenaDetail({
            tournament: makeTournamentSummary({ status: 'finished' }),
          }),
        );
      }
      return jsonResponse({}, 404);
    });
    globalThis.fetch = fetchMock as unknown as typeof fetch;

    const onNavigate = vi.fn();
    const onWatchMatch = vi.fn();
    const container = mount(
      createElement(TournamentsPage, {
        tournamentId: 't-arena-1',
        currentUser,
        onNavigate,
        onWatchMatch,
        onOpenAuth: vi.fn(),
      }),
    );
    await flush();

    expect(container.textContent).toContain('Friday Blitz Arena');
    expect(container.querySelector('.tournament-fire-streak')?.textContent).toContain('🔥 3');
    expect(container.querySelector('[data-testid="arena-countdown"]')).toBeTruthy();

    // Clicking @alice navigates to player profile.
    const aliceBtn = Array.from(container.querySelectorAll('.tournament-user-link')).find(
      (b) => b.textContent === '@alice',
    ) as HTMLButtonElement;
    act(() => {
      aliceBtn.click();
    });
    expect(onNavigate).toHaveBeenCalledWith('/@/alice');

    // Clicking Watch invokes onWatchMatch with matchId.
    const watchBtn = Array.from(container.querySelectorAll('button')).find(
      (b) => b.textContent === 'Watch',
    ) as HTMLButtonElement;
    act(() => {
      watchBtn.click();
    });
    expect(onWatchMatch).toHaveBeenCalledWith('match-live-99');

    // 5s polling triggers automatic standings refresh.
    const callsBefore = detailCalls;
    await act(async () => {
      vi.advanceTimersByTime(5100);
    });
    await flush();
    expect(detailCalls).toBeGreaterThan(callsBefore);

    // Clicking Finish sends POST with X-CW-CSRF.
    const finishBtn = Array.from(container.querySelectorAll('button')).find(
      (b) => b.textContent === 'Finish',
    ) as HTMLButtonElement;
    await act(async () => {
      finishBtn.click();
    });
    await flush();
    const finishCall = fetchMock.mock.calls.find(([u]) => String(u).endsWith('/finish'));
    expect(finishCall).toBeTruthy();
    expect(((finishCall![1] as RequestInit).headers as Record<string, string>)['X-CW-CSRF']).toBe(
      'csrf-test-token',
    );

    // Once finished (or unmounted), no further polling fires.
    const callsAfterFinish = detailCalls;
    await act(async () => {
      vi.advanceTimersByTime(10_500);
    });
    await flush();
    expect(detailCalls).toBe(callsAfterFinish);
  });

  it('renders Swiss tiebreaks (Buchholz & SB) and creator Next Round action', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = (init?.method || 'GET').toUpperCase();
      if (method === 'GET' && url.includes('/tournaments/t-swiss-1')) {
        return jsonResponse(makeSwissDetail());
      }
      if (method === 'POST' && url.includes('/next-round')) {
        const next = makeSwissDetail();
        next.tournament.currentRound = 3;
        return jsonResponse(next);
      }
      return jsonResponse({}, 404);
    });
    globalThis.fetch = fetchMock as unknown as typeof fetch;

    const container = mount(
      createElement(TournamentsPage, {
        tournamentId: 't-swiss-1',
        currentUser,
        onNavigate: vi.fn(),
        onWatchMatch: vi.fn(),
        onOpenAuth: vi.fn(),
      }),
    );
    await flush();

    expect(container.querySelector('[data-testid="swiss-round-status"]')?.textContent).toContain('Round 2 / 5');
    expect(container.textContent).toContain('Buchholz');
    expect(container.textContent).toContain('3.5');
    expect(container.textContent).toContain('2.8'); // 2.75.toFixed(1)

    const nextRoundBtn = Array.from(container.querySelectorAll('button')).find(
      (b) => b.textContent === 'Next Round',
    ) as HTMLButtonElement;
    expect(nextRoundBtn).toBeTruthy();
    await act(async () => {
      nextRoundBtn.click();
    });
    await flush();

    expect(container.querySelector('[data-testid="swiss-round-status"]')?.textContent).toContain('Round 3 / 5');
  });

  it('renders Berserk button before first move, calls /berserk, and handles match.berserk + tournament.paired WS events + Report popover', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = (init?.method || 'GET').toUpperCase();
      if (method === 'POST' && url.includes('/berserk')) {
        return jsonResponse({
          side: 'w',
          clocks: { whiteMs: 90_000, blackMs: 180_000 },
        });
      }
      if (method === 'POST' && url.endsWith('/reports')) {
        return jsonResponse({ report: { id: 'rep-1', status: 'open' } });
      }
      if (method === 'GET' && url.includes('/moves')) {
        return jsonResponse([]);
      }
      if (method === 'GET' && url.includes('/review')) {
        return jsonResponse({ status: 'none', matchId: 'm-arena-1' });
      }
      return jsonResponse({}, 200);
    });
    globalThis.fetch = fetchMock as unknown as typeof fetch;

    const match = makeArenaMatch();
    useWorkspaceStore.getState().setActiveMatch(match);

    // 1. Berserk button visible at ply 0 for White in berserkable match.
    const ctrlContainer = mount(createElement(MatchControls, { match }));
    const berserkBtn = ctrlContainer.querySelector('.berserk-btn') as HTMLButtonElement;
    expect(berserkBtn).toBeTruthy();
    expect(berserkBtn.textContent).toContain('Berserk');

    await act(async () => {
      berserkBtn.click();
    });
    await flush();

    const berserkCall = fetchMock.mock.calls.find(([u]) => String(u).includes('/berserk'));
    expect(berserkCall).toBeTruthy();
    expect(useWorkspaceStore.getState().activeMatch?.whiteBerserk).toBe(true);
    expect(useWorkspaceStore.getState().activeMatch?.clocks.whiteMs).toBe(90_000);

    // 2. PlayBoardPanel renders 🔥⚡ Berserk badge and Report popover submits POST /api/reports.
    const boardContainer = mount(createElement(PlayBoardPanel));
    expect(boardContainer.querySelector('.berserk-badge')?.textContent).toContain('Berserk');

    const reportBtn = boardContainer.querySelector('.report-match-btn') as HTMLButtonElement;
    expect(reportBtn).toBeTruthy();
    act(() => {
      reportBtn.click();
    });
    const reportForm = boardContainer.querySelector('.match-report-popover') as HTMLFormElement;
    expect(reportForm).toBeTruthy();
    await act(async () => {
      reportForm.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });
    await flush();
    const reportCall = fetchMock.mock.calls.find(([u]) => String(u).endsWith('/reports'));
    expect(reportCall).toBeTruthy();
    expect(JSON.parse(String((reportCall![1] as RequestInit).body))).toMatchObject({
      targetUsername: 'bob',
      matchId: 'm-arena-1',
      category: 'cheat',
    });

    // 3. playSocket forwards tournament.paired & match.berserk via real WS transport.
    const sockets: Array<{ onopen?: () => void; onmessage?: (ev: { data: string }) => void; close: () => void }> = [];
    class FakeWebSocket {
      static OPEN = 1;
      readyState = 1;
      onopen?: () => void;
      onmessage?: (ev: { data: string }) => void;
      onerror?: () => void;
      onclose?: () => void;
      send = vi.fn();
      close = vi.fn();
      constructor() {
        sockets.push(this);
      }
    }
    vi.stubGlobal('WebSocket', FakeWebSocket);
    (window as { SCIDB_PLAY_WS?: unknown }).SCIDB_PLAY_WS = true;

    const received: PlayEvent[] = [];
    const sock = createPlaySocket({
      requestTicket: async () => ({
        ticket: 'tk1',
        userId: 'u-alice',
        name: 'Alice',
        isGuest: false,
        expiresIn: 60,
      }),
    });
    sock.subscribe((e) => received.push(e));
    await flush();

    sockets[0].onopen?.();
    const pairedMatch = makeArenaMatch({ id: 'm-tourney-7' });
    sockets[0].onmessage?.({
      data: JSON.stringify({ type: 'tournament.paired', tournamentId: 't-arena-1', match: pairedMatch }),
    });
    sockets[0].onmessage?.({
      data: JSON.stringify({
        type: 'match.berserk',
        matchId: 'm-tourney-7',
        side: 'b',
        clocks: { whiteMs: 180_000, blackMs: 90_000 },
      }),
    });

    expect(received.map((e) => e.type)).toEqual(['tournament.paired', 'match.berserk']);
    sock.close();

    // Verify usePlaySocket wires tournament.paired + match.berserk into workspace store cleanly.
    const HookHost = () => {
      usePlaySocket();
      return null;
    };
    const origSockCount = sockets.length;
    mount(createElement(HookHost));
    await flush();
    if (sockets.length > origSockCount) {
      const ws = sockets[sockets.length - 1];
      ws.onopen?.();
      act(() => {
        ws.onmessage?.({
          data: JSON.stringify({
            type: 'tournament.paired',
            tournamentId: 't-arena-1',
            match: makeArenaMatch({ id: 'm-auto-1' }),
          }),
        });
      });
      expect(useWorkspaceStore.getState().activeMatchId).toBe('m-auto-1');

      act(() => {
        ws.onmessage?.({
          data: JSON.stringify({
            type: 'match.berserk',
            matchId: 'm-auto-1',
            side: 'b',
            clocks: { whiteMs: 180_000, blackMs: 90_000 },
          }),
        });
      });
      expect(useWorkspaceStore.getState().activeMatch?.blackBerserk).toBe(true);
      expect(useWorkspaceStore.getState().activeMatch?.clocks.blackMs).toBe(90_000);
    }
  });
});
