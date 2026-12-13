import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement } from 'react';
import type { AccountUser, PlayMatch, PlayMove, PlayWsTicket } from '@/types';
import { useWorkspaceStore } from '@/state/workspace';
import {
  __resetPlayIdentity,
  setAuthoritativePlayUserId,
} from '@/features/play/playIdentity';
import {
  INBOX_MESSAGE_DOM_EVENT,
  RACER_WS_DOM_EVENT,
  closeSharedPlaySocket,
  createPlaySocket,
} from '@/features/play/playSocket';
import { ProfilePage } from '@/features/social/ProfilePage';
import { FriendsPanel } from '@/features/social/FriendsPanel';
import PlayBoardPanel from '@/features/play/PlayBoardPanel';
import { InboxPage } from './InboxPage';
import {
  InboxApiError,
  readInboxCsrfCookie,
  sendInboxMessage,
  type InboxMessage,
  type InboxThreadSummary,
} from './inboxApi';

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

async function flushMicrotasks(rounds = 5): Promise<void> {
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

function setNativeInputValue(el: HTMLInputElement | HTMLTextAreaElement, value: string): void {
  const proto =
    el instanceof HTMLTextAreaElement
      ? HTMLTextAreaElement.prototype
      : HTMLInputElement.prototype;
  const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
  setter?.call(el, value);
  el.dispatchEvent(new Event('input', { bubbles: true }));
}

const currentUser: AccountUser = {
  id: 'u-alice',
  username: 'AliceDM',
  displayName: 'Alice DM',
  bio: '',
  country: 'US',
  title: null,
  createdAt: 1700000000000,
  lastSeenAt: 1765000000000,
};

const sampleThreads: InboxThreadSummary[] = [
  {
    username: 'BobGM',
    userId: 'u-bob',
    displayName: 'Bob Grandmaster',
    lastBody: 'Want a 3+2 rematch tonight?',
    lastAt: 1765000100000,
    unread: 2,
    online: true,
  },
  {
    username: 'Carol960',
    userId: 'u-carol',
    displayName: 'Carol 960',
    lastBody: 'Nice endgame technique!',
    lastAt: 1764990000000,
    unread: 0,
    online: false,
  },
];

const sampleMessages: InboxMessage[] = [
  {
    id: 'msg-1',
    senderId: 'u-bob',
    senderUsername: 'BobGM',
    recipientId: 'u-alice',
    recipientUsername: 'AliceDM',
    body: 'Great game earlier!',
    readAt: 1765000050000,
    createdAt: 1765000010000,
  },
  {
    id: 'msg-2',
    senderId: 'u-bob',
    senderUsername: 'BobGM',
    recipientId: 'u-alice',
    recipientUsername: 'AliceDM',
    body: 'Want a 3+2 rematch tonight?',
    readAt: null,
    createdAt: 1765000100000,
  },
];

beforeEach(() => {
  vi.clearAllMocks();
  __resetPlayIdentity();
  sessionStorage.clear();
  localStorage.clear();
  document.cookie = 'cw_csrf=inbox-csrf-token-77; path=/';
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
  delete (window as unknown as { SCIDB_PLAY_WS?: unknown }).SCIDB_PLAY_WS;
  sessionStorage.clear();
  localStorage.clear();
  document.cookie = 'cw_csrf=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/';
  useWorkspaceStore.getState().setActiveMatch(null);
  useWorkspaceStore.getState().setActiveMatchMoves([]);
  vi.useRealTimers();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe('InboxPage — Direct Inbox DMs', () => {
  it('shows sign-in gate for guests and triggers onOpenAuth without hitting inbox API', async () => {
    const fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);
    const onOpenAuth = vi.fn();

    const container = await mount(
      createElement(InboxPage, {
        peerUsername: null,
        currentUser: null,
        onNavigate: vi.fn(),
        onOpenAuth,
      }),
    );

    expect(container.querySelector('[data-testid="inbox-auth-gate"]')).toBeTruthy();
    expect(fetchMock).not.toHaveBeenCalled();

    const signInBtn = container.querySelector('[data-testid="inbox-signin-btn"]') as HTMLButtonElement;
    act(() => {
      signInBtn.click();
    });
    expect(onOpenAuth).toHaveBeenCalledWith('login');
  });

  it('loads threads list, navigates via New Message input, opens thread, marks read & updates unread count', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.endsWith('/api/inbox/threads')) {
        return jsonResponse({ threads: sampleThreads });
      }
      if (url.includes('/api/inbox/threads/BobGM')) {
        return jsonResponse({
          peer: { id: 'u-bob', username: 'BobGM', displayName: 'Bob Grandmaster', online: true },
          messages: sampleMessages,
        });
      }
      if (url.endsWith('/api/inbox/unread-count')) {
        return jsonResponse({ unread: 0 });
      }
      return jsonResponse({ detail: 'Not found' }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const onUnreadChange = vi.fn();

    // Mount at /inbox first (no peer selected) -> shows threads & unread count = 2.
    const container = document.createElement('div');
    document.body.appendChild(container);
    const root = createRoot(container);
    mounted.push({ root, container });

    await act(async () => {
      root.render(
        createElement(InboxPage, {
          peerUsername: null,
          currentUser,
          onNavigate,
          onOpenAuth: vi.fn(),
          onUnreadChange,
        }),
      );
    });
    await flushMicrotasks();

    expect(container.querySelector('[data-testid="inbox-thread-BobGM"]')).toBeTruthy();
    expect(container.querySelector('[data-testid="inbox-unread-BobGM"]')?.textContent).toBe('2');
    expect(onUnreadChange).toHaveBeenCalledWith(2);

    // Quick-jump New Message form strips leading @ and navigates to /inbox/:username.
    const newInput = container.querySelector('[data-testid="inbox-new-recipient"]') as HTMLInputElement;
    await act(async () => {
      setNativeInputValue(newInput, '@DaveChess');
    });
    const openBtn = container.querySelector('[data-testid="inbox-new-submit"]') as HTMLButtonElement;
    await act(async () => {
      openBtn.click();
    });
    expect(onNavigate).toHaveBeenCalledWith('/inbox/DaveChess');

    // Now select BobGM thread -> marks incoming messages read & calls onUnreadChange(0).
    await act(async () => {
      root.render(
        createElement(InboxPage, {
          peerUsername: 'BobGM',
          currentUser,
          onNavigate,
          onOpenAuth: vi.fn(),
          onUnreadChange,
        }),
      );
    });
    await flushMicrotasks();

    expect(container.querySelector('[data-testid="inbox-msg-msg-1"]')?.textContent).toContain('Great game earlier!');
    expect(container.querySelector('[data-testid="inbox-msg-msg-2"]')?.textContent).toContain('Want a 3+2 rematch tonight?');
    expect(container.querySelector('[data-testid="inbox-unread-BobGM"]')).toBeNull();
    expect(onUnreadChange).toHaveBeenLastCalledWith(0);

    // Click peer @username link -> navigates to /@/BobGM.
    const peerLink = container.querySelector('[data-testid="inbox-peer-profile-link"]') as HTMLButtonElement;
    act(() => {
      peerLink.click();
    });
    expect(onNavigate).toHaveBeenCalledWith('/@/BobGM');
  });

  it('sends a DM with credentials: include + X-CW-CSRF, updates live on WS inbox.message, and displays moderation errors', async () => {
    expect(readInboxCsrfCookie()).toBe('inbox-csrf-token-77');

    let sendCalls = 0;
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.endsWith('/api/inbox/threads')) {
        return jsonResponse({ threads: sampleThreads });
      }
      if (url.includes('/api/inbox/threads/BobGM')) {
        return jsonResponse({
          peer: { id: 'u-bob', username: 'BobGM', displayName: 'Bob Grandmaster', online: true },
          messages: sampleMessages,
        });
      }
      if (url.endsWith('/api/inbox/unread-count')) {
        return jsonResponse({ unread: 0 });
      }
      if (url.endsWith('/api/inbox/send')) {
        sendCalls += 1;
        expect(init?.credentials).toBe('include');
        const hdrs = init?.headers as Record<string, string>;
        expect(hdrs['X-CW-CSRF']).toBe('inbox-csrf-token-77');
        const body = JSON.parse(String(init?.body || '{}')) as { toUsername: string; body: string };
        expect(body.toUsername).toBe('BobGM');

        if (sendCalls === 1) {
          return jsonResponse(
            {
              message: {
                id: 'msg-3',
                senderId: 'u-alice',
                senderUsername: 'AliceDM',
                recipientId: 'u-bob',
                recipientUsername: 'BobGM',
                body: body.body,
                readAt: null,
                createdAt: 1765000200000,
              },
            },
            201,
          );
        }
        return jsonResponse(
          {
            detail: {
              code: 'message_moderated',
              message: 'Message blocked by spam moderation policy.',
            },
          },
          400,
        );
      }
      return jsonResponse({ detail: 'Not found' }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const container = await mount(
      createElement(InboxPage, {
        peerUsername: 'BobGM',
        currentUser,
        onNavigate: vi.fn(),
        onOpenAuth: vi.fn(),
        onUnreadChange: vi.fn(),
      }),
    );

    const textarea = container.querySelector('[data-testid="inbox-composer-input"]') as HTMLTextAreaElement;
    const sendBtn = container.querySelector('[data-testid="inbox-send-btn"]') as HTMLButtonElement;

    await act(async () => {
      setNativeInputValue(textarea, 'Yes, 8pm works!');
    });
    expect(container.querySelector('[data-testid="inbox-char-count"]')?.textContent).toBe('15 / 2000');

    await act(async () => {
      sendBtn.click();
    });
    await flushMicrotasks();

    expect(container.querySelector('[data-testid="inbox-msg-msg-3"]')?.textContent).toContain('Yes, 8pm works!');
    expect(textarea.value).toBe('');

    // Receive live WS message from BobGM via scidb:inbox-message DOM event.
    await act(async () => {
      window.dispatchEvent(
        new CustomEvent(INBOX_MESSAGE_DOM_EVENT, {
          detail: {
            type: 'inbox.message',
            message: {
              id: 'msg-4',
              senderId: 'u-bob',
              senderUsername: 'BobGM',
              recipientId: 'u-alice',
              recipientUsername: 'AliceDM',
              body: 'Awesome, see you at 8!',
              readAt: null,
              createdAt: 1765000250000,
            },
          },
        }),
      );
    });
    await flushMicrotasks();
    expect(container.textContent).toContain('Awesome, see you at 8!');

    // Second send hits moderation 400 -> displays error cleanly and preserves draft text.
    await act(async () => {
      setNativeInputValue(textarea, 'Buy cheap spam links');
    });
    await act(async () => {
      sendBtn.click();
    });
    await flushMicrotasks();

    const errBanner = container.querySelector('[data-testid="inbox-send-error"]');
    expect(errBanner?.textContent).toContain('Message blocked by spam moderation policy.');
    expect(textarea.value).toBe('Buy cheap spam links');

    // Direct API helper also throws typed InboxApiError with code.
    await expect(sendInboxMessage('BobGM', 'spam')).rejects.toMatchObject({
      name: 'InboxApiError',
      status: 400,
      code: 'message_moderated',
    } satisfies Partial<InboxApiError>);
  });
});

describe('Social ProfilePage & FriendsPanel Message buttons', () => {
  it('renders Message button on other user profile & FriendsPanel rows and navigates to /inbox/:username', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url === '/api/users/BobGM') {
        return jsonResponse({
          id: 'u-bob',
          username: 'BobGM',
          displayName: 'Bob Grandmaster',
          bio: 'Chess fan',
          country: 'US',
          title: 'GM',
          createdAt: 1700000000000,
          lastSeenAt: 1765000000000,
          online: true,
          currentMatchId: null,
          perfs: {
            bullet: { rating: 1500, rd: 350, games: 0, wins: 0, losses: 0, draws: 0, provisional: true },
            blitz: { rating: 2200, rd: 60, games: 40, wins: 25, losses: 10, draws: 5, provisional: false },
            rapid: { rating: 1500, rd: 350, games: 0, wins: 0, losses: 0, draws: 0, provisional: true },
            classical: { rating: 1500, rd: 350, games: 0, wins: 0, losses: 0, draws: 0, provisional: true },
            correspondence: { rating: 1500, rd: 350, games: 0, wins: 0, losses: 0, draws: 0, provisional: true },
            chess960: { rating: 1500, rd: 350, games: 0, wins: 0, losses: 0, draws: 0, provisional: true },
            puzzle: { rating: 1500, rd: 350, games: 0, wins: 0, losses: 0, draws: 0, provisional: true },
          },
          counts: { all: 40, rated: 40, win: 25, loss: 10, draw: 5 },
          followersCount: 5,
          followingCount: 3,
          isFollowing: true,
        });
      }
      if (url === '/api/users/BobGM/rating-history') {
        return jsonResponse({ username: 'BobGM', perfs: {} });
      }
      if (url.startsWith('/api/users/BobGM/games')) {
        return jsonResponse({ games: [], total: 0 });
      }
      if (url === '/api/social/following') {
        return jsonResponse({
          following: [
            {
              id: 'u-bob',
              username: 'BobGM',
              displayName: 'Bob Grandmaster',
              online: true,
              currentMatchId: null,
              blitzRating: 2200,
            },
          ],
        });
      }
      return jsonResponse({ detail: 'Not found' }, 404);
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const profileEl = await mount(
      createElement(ProfilePage, {
        username: 'BobGM',
        currentUser,
        onNavigate,
        onWatchMatch: vi.fn(),
        onChallengeUser: vi.fn(),
      }),
    );

    const msgProfileBtn = profileEl.querySelector('[data-testid="message-user-btn"]') as HTMLButtonElement;
    expect(msgProfileBtn).toBeTruthy();
    act(() => {
      msgProfileBtn.click();
    });
    expect(onNavigate).toHaveBeenCalledWith('/inbox/BobGM');

    const friendsEl = await mount(
      createElement(FriendsPanel, {
        currentUser,
        onNavigate,
        onWatchMatch: vi.fn(),
        onChallengeUser: vi.fn(),
        onOpenAuth: vi.fn(),
      }),
    );

    const msgFriendBtn = friendsEl.querySelector('[data-testid="message-friend-BobGM"]') as HTMLButtonElement;
    expect(msgFriendBtn).toBeTruthy();
    act(() => {
      msgFriendBtn.click();
    });
    expect(onNavigate).toHaveBeenLastCalledWith('/inbox/BobGM');
  });
});

describe('Phase 5 WebSocket & PlayBoardPanel EvalBar/KeyboardMoveInput wiring', () => {
  it('forwards racer.* and inbox.message through WsPlaySocket, dispatches DOM events, and replays racer.watch on reconnect', async () => {
    class StubWs {
      static instances: StubWs[] = [];
      static readonly OPEN = 1;
      readyState = 1;
      onopen: (() => void) | null = null;
      onclose: (() => void) | null = null;
      onerror: (() => void) | null = null;
      onmessage: ((ev: { data: string }) => void) | null = null;
      sent: string[] = [];
      url: string;
      constructor(url: string) {
        this.url = url;
        StubWs.instances.push(this);
        queueMicrotask(() => this.onopen?.());
      }
      send(data: string) {
        this.sent.push(data);
      }
      close() {
        this.readyState = 3;
        this.onclose?.();
      }
      emit(data: unknown) {
        this.onmessage?.({ data: JSON.stringify(data) });
      }
    }

    vi.useFakeTimers();
    (window as unknown as { SCIDB_PLAY_WS: unknown }).SCIDB_PLAY_WS = 1;
    vi.stubGlobal('WebSocket', StubWs);

    const ticket: PlayWsTicket = {
      ticket: 'tkt-p5',
      userId: 'u-alice',
      name: 'AliceDM',
      isGuest: false,
      expiresIn: 30,
    };
    const socket = createPlaySocket({
      requestTicket: vi.fn().mockResolvedValue(ticket),
      baseReconnectMs: 100,
    });

    const receivedTypes: string[] = [];
    const domInbox: unknown[] = [];
    const domRacer: unknown[] = [];
    const onInbox = (e: Event) => domInbox.push((e as CustomEvent).detail);
    const onRacer = (e: Event) => domRacer.push((e as CustomEvent).detail);
    window.addEventListener(INBOX_MESSAGE_DOM_EVENT, onInbox);
    window.addEventListener(RACER_WS_DOM_EVENT, onRacer);

    socket.subscribeAny((ev) => receivedTypes.push(ev.type));
    socket.watchRacer('race-77');
    await vi.advanceTimersByTimeAsync(0);
    await Promise.resolve();
    await Promise.resolve();

    const ws1 = StubWs.instances[0];
    expect(ws1.sent).toContain(JSON.stringify({ type: 'racer.watch', raceId: 'race-77' }));

    ws1.emit({ type: 'racer.state', raceId: 'race-77', race: { id: 'race-77', status: 'racing' } });
    ws1.emit({ type: 'racer.progress', raceId: 'race-77', race: { id: 'race-77', status: 'racing' } });
    ws1.emit({ type: 'racer.finish', raceId: 'race-77', race: { id: 'race-77', status: 'finished' } });
    ws1.emit({
      type: 'inbox.message',
      recipientId: 'u-alice',
      message: sampleMessages[1],
    });

    expect(receivedTypes).toEqual([
      'racer.state',
      'racer.progress',
      'racer.finish',
      'inbox.message',
    ]);
    expect(domRacer).toHaveLength(3);
    expect(domInbox).toHaveLength(1);

    // Reconnect replays racer.watch.
    ws1.close();
    await vi.advanceTimersByTimeAsync(100);
    await Promise.resolve();
    await Promise.resolve();
    const ws2 = StubWs.instances[1];
    expect(ws2.sent).toContain(JSON.stringify({ type: 'racer.watch', raceId: 'race-77' }));

    socket.unwatchRacer('race-77');
    expect(ws2.sent).toContain(JSON.stringify({ type: 'racer.unwatch', raceId: 'race-77' }));

    window.removeEventListener(INBOX_MESSAGE_DOM_EVENT, onInbox);
    window.removeEventListener(RACER_WS_DOM_EVENT, onRacer);
    socket.close();
  });

  it('displays EvalBar during completed Computer Analysis review and toggleable KeyboardMoveInput in live PlayBoardPanel', async () => {
    sessionStorage.setItem('scidb-play-guest-id', 'u-alice');
    sessionStorage.setItem('scidb-play-guest-token', 'signed-guest-tok-alice');
    setAuthoritativePlayUserId('u-alice');
    const fetchMock = vi.fn().mockImplementation(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes('/api/play/match/') && url.endsWith('/move')) {
        return jsonResponse({ ok: true });
      }
      if (url.includes('/api/play/match/') && url.endsWith('/review')) {
        return jsonResponse({ status: 'none', matchId: 'm-p5-done' });
      }
      return jsonResponse({});
    });
    vi.stubGlobal('fetch', fetchMock);

    const liveMatch: PlayMatch = {
      id: 'm-p5-live',
      variant: 'standard',
      timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
      rated: false,
      white: { id: 'u-alice', name: 'AliceDM', rating: 1500 },
      black: { id: 'u-bob', name: 'BobGM', rating: 1500 },
      startFen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
      ply: 0,
      status: 'playing',
      result: null,
      clocks: { whiteMs: 180_000, blackMs: 180_000 },
      clockUpdatedAt: Date.now(),
      drawOfferSide: null,
      rematchOfferSide: null,
    };
    useWorkspaceStore.getState().setActiveMatch(liveMatch);
    useWorkspaceStore.getState().setActiveMatchMoves([]);

    const liveEl = await mount(createElement(PlayBoardPanel));
    expect(liveEl.querySelector('[data-testid="eval-bar"]')).toBeNull();

    // Toggle KeyboardMoveInput open and enter "e4" to make a live move.
    const toggleBtn = liveEl.querySelector('[data-testid="toggle-kbd-move-btn"]') as HTMLButtonElement;
    expect(toggleBtn).toBeTruthy();
    await act(async () => {
      toggleBtn.click();
    });
    const kbdField = liveEl.querySelector('[data-testid="keyboard-move-input"] input') as HTMLInputElement;
    expect(kbdField).toBeTruthy();
    await act(async () => {
      setNativeInputValue(kbdField, 'e4');
    });
    const submitBtn = liveEl.querySelector('[data-testid="keyboard-move-input"] button[type="submit"]') as HTMLButtonElement;
    await act(async () => {
      submitBtn.click();
    });
    expect(liveEl.querySelectorAll('.move-cell')).toHaveLength(1);

    // Switch to finished match with completed review -> EvalBar renders synced to active ply.
    const moves: PlayMove[] = [
      {
        ply: 1,
        san: 'e4',
        uci: 'e2e4',
        fen: 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1',
        clockMsAfter: 179_000,
        latencyMs: 0,
      },
    ];
    act(() => {
      useWorkspaceStore.getState().setActiveMatch({
        ...liveMatch,
        id: 'm-p5-done',
        status: 'finished',
        ply: 1,
        result: { kind: 'resign', winner: 'w' },
      });
      useWorkspaceStore.getState().setActiveMatchMoves(moves);
      useWorkspaceStore.getState().setGameReview('m-p5-done', {
        status: 'complete',
        matchId: 'm-p5-done',
        whiteAccuracy: 95,
        blackAccuracy: 80,
        plies: [
          {
            ply: 1,
            san: 'e4',
            uci: 'e2e4',
            fenBefore: liveMatch.startFen,
            evalCp: 240,
            mate: null,
            winPct: 68,
            bestMove: 'e2e4',
            classification: 'good',
            cpLoss: 0,
          },
        ],
      });
    });
    await flushMicrotasks();

    const evalBar = liveEl.querySelector('[data-testid="eval-bar"]');
    expect(evalBar).toBeTruthy();
    expect(liveEl.querySelector('[data-testid="eval-bar-score"]')?.textContent).toBe('+2.4');
    expect(liveEl.querySelector('[data-testid="toggle-kbd-move-btn"]')).toBeNull();
  });
});
