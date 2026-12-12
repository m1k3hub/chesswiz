import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { createPlaySocket, closeSharedPlaySocket, wsBase } from './playSocket';
import { __resetPlayIdentity, isLocalPlayer } from './playIdentity';
import type { PlayEvent, PlayWsTicket } from '@/types';

// Stub the browser WebSocket so WsPlaySocket can be exercised in jsdom.
class StubWebSocket {
  static instances: StubWebSocket[] = [];
  static get last(): StubWebSocket | null {
    return StubWebSocket.instances[StubWebSocket.instances.length - 1] ?? null;
  }
  static readonly OPEN = 1;
  readyState = 1;
  onopen: (() => void) | null = null;
  onclose: (() => void) | null = null;
  onerror: (() => void) | null = null;
  onmessage: ((ev: { data: string }) => void) | null = null;
  closed = false;
  url: string;
  sent: string[] = [];
  constructor(url: string) {
    this.url = url;
    StubWebSocket.instances.push(this);
    queueMicrotask(() => {
      if (!this.closed) this.onopen?.();
    });
  }
  send(data: string) {
    this.sent.push(data);
  }
  close() {
    this.closed = true;
    this.readyState = 3;
    this.onclose?.();
  }
  emit(data: unknown) {
    this.onmessage?.({ data: JSON.stringify(data) });
  }
}

const makeTicket = (overrides: Partial<PlayWsTicket> = {}): PlayWsTicket => ({
  ticket: 'ticket-abc123',
  userId: 'oidc-user-99',
  name: 'Alice',
  isGuest: false,
  expiresIn: 30,
  ...overrides,
});

const flushMicrotasks = async (n = 4) => {
  for (let i = 0; i < n; i++) await Promise.resolve();
};

beforeEach(() => {
  (window as unknown as { SCIDB_PLAY_WS: unknown }).SCIDB_PLAY_WS = 1;
  (globalThis as unknown as { WebSocket: unknown }).WebSocket = StubWebSocket;
  StubWebSocket.instances = [];
  sessionStorage.clear();
  __resetPlayIdentity();
});

afterEach(() => {
  closeSharedPlaySocket();
  delete (window as unknown as { SCIDB_PLAY_WS?: unknown }).SCIDB_PLAY_WS;
  delete (window as unknown as { SCIDB_API_BASE?: unknown }).SCIDB_API_BASE;
  vi.useRealTimers();
  vi.restoreAllMocks();
  sessionStorage.clear();
  __resetPlayIdentity();
});

describe('playSocket — ticket-authenticated WS transport', () => {
  it('requests a short-lived ticket, connects with ?ticket= (never ?guest= or ?token=), and sets authoritative userId', async () => {
    const requestTicket = vi.fn().mockResolvedValue(makeTicket({ ticket: 'sec-tkt-1', userId: 'sub-42' }));
    const socket = createPlaySocket({ requestTicket });
    await flushMicrotasks();

    expect(requestTicket).toHaveBeenCalledOnce();
    expect(StubWebSocket.last).not.toBeNull();
    expect(StubWebSocket.last!.url).toContain('/api/ws/play?ticket=sec-tkt-1');
    expect(StubWebSocket.last!.url).not.toContain('guest=');
    expect(StubWebSocket.last!.url).not.toContain('token=');
    expect(isLocalPlayer('sub-42')).toBe(true);
    socket.close();
  });

  it('forwards match.move, seek.list, match.resync, match.offer, match.offer.response, match.chat, and match.error events directly', async () => {
    const socket = createPlaySocket({ requestTicket: vi.fn().mockResolvedValue(makeTicket()) });
    const events: PlayEvent[] = [];
    const unsub = socket.subscribe((e) => events.push(e));
    await flushMicrotasks();

    const ws = StubWebSocket.last!;
    ws.emit({
      type: 'seek.list',
      seeks: [
        {
          id: 's1',
          owner: { id: 'other', name: 'Other', rating: 1500 },
          timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
          variant: 'standard', rated: false, color: 'w', ratingRange: null, createdAt: 0,
        },
        {
          id: 's2',
          owner: { id: 'other2', name: 'Other2', rating: 1500 },
          timeControl: { kind: 'rapid', baseSeconds: 600, incrementSeconds: 0 },
          variant: 'chess960', rated: false, color: 'b', ratingRange: null, createdAt: 0,
        },
      ],
    });
    ws.emit({
      type: 'match.move',
      matchId: 'm1',
      move: { ply: 1, san: 'e4', uci: 'e2e4', fen: 'x', clockMsAfter: 0, latencyMs: 0 },
      clocks: { whiteMs: 178000, blackMs: 180000 },
      clockUpdatedAt: Date.now(),
    });
    ws.emit({ type: 'match.offer', matchId: 'm1', offer: 'draw', side: 'b' });
    ws.emit({ type: 'match.offer.response', matchId: 'm1', offer: 'draw', accepted: false, side: 'w' });
    ws.emit({
      type: 'match.resync',
      match: {
        id: 'm1', variant: 'standard',
        timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
        rated: false,
        white: { id: 'oidc-user-99', name: 'Alice', rating: 1500 },
        black: { id: 'other', name: 'Other', rating: 1500 },
        startFen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
        ply: 1, status: 'playing', result: null,
        clocks: { whiteMs: 178000, blackMs: 180000 }, clockUpdatedAt: 1,
        drawOfferSide: null, rematchOfferSide: null,
      },
      moves: [{ ply: 1, san: 'e4', uci: 'e2e4', fen: 'x', clockMsAfter: 178000, latencyMs: 0 }],
    });
    ws.emit({ type: 'match.error', code: 'illegal_move', message: 'Illegal move' });

    // seek.list must be forwarded as a single seek.list event (not exploded into N seek.created events).
    expect(events.filter((e) => e.type === 'seek.list')).toHaveLength(1);
    expect(events.filter((e) => e.type === 'seek.created')).toHaveLength(0);
    expect(events.some((e) => e.type === 'match.move')).toBe(true);
    expect(events.some((e) => e.type === 'match.offer' && e.offer === 'draw')).toBe(true);
    expect(events.some((e) => e.type === 'match.offer.response' && !e.accepted)).toBe(true);
    expect(events.some((e) => e.type === 'match.resync')).toBe(true);
    expect(events.some((e) => e.type === 'match.error' && e.code === 'illegal_move')).toBe(true);

    unsub();
    socket.close();
  });

  it('tracks accurate connection status and stops exponential backoff timers on close()', async () => {
    vi.useFakeTimers();
    const requestTicket = vi.fn().mockResolvedValue(makeTicket());
    const socket = createPlaySocket({ requestTicket, baseReconnectMs: 500, maxReconnectAttempts: 3 });
    const statuses: boolean[] = [];
    socket.onStatusChange((c) => statuses.push(c));

    await flushMicrotasks();
    expect(statuses).toEqual([false, true]);
    expect(socket.connected).toBe(true);

    // Simulate disconnect: status becomes false and reconnect is scheduled with backoff.
    StubWebSocket.last!.close();
    expect(socket.connected).toBe(false);
    expect(statuses).toEqual([false, true, false]);

    // First reconnect fires after 500ms.
    await vi.advanceTimersByTimeAsync(500);
    await flushMicrotasks();
    expect(requestTicket).toHaveBeenCalledTimes(2);
    expect(StubWebSocket.instances).toHaveLength(2);

    // Trigger another close, then explicitly close() the client before timer fires.
    StubWebSocket.last!.close();
    socket.close();
    await vi.advanceTimersByTimeAsync(60_000);
    expect(requestTicket).toHaveBeenCalledTimes(2);
    expect(StubWebSocket.instances).toHaveLength(2);
  });

  it('wsBase normalizes absolute and relative API origins without duplicating /api', async () => {
    (window as unknown as { SCIDB_API_BASE: string }).SCIDB_API_BASE = 'https://chess.example/api';
    expect(wsBase()).toBe('wss://chess.example');
    const socket = createPlaySocket({ requestTicket: vi.fn().mockResolvedValue(makeTicket({ ticket: 't1' })) });
    await flushMicrotasks();
    expect(StubWebSocket.last!.url).toBe('wss://chess.example/api/ws/play?ticket=t1');
    socket.close();

    (window as unknown as { SCIDB_API_BASE: string }).SCIDB_API_BASE = 'https://chess.example/subpath/api/';
    expect(wsBase()).toBe('wss://chess.example/subpath');

    (window as unknown as { SCIDB_API_BASE: string }).SCIDB_API_BASE = '/nested/api';
    expect(wsBase()).toMatch(/^wss?:\/\/.+\/nested$/);
  });

  it('forwards Phase 1 match.clock, match.takeback, match.spectators, match.review.progress, match.review.done, match.chat and replays match.watch on reconnect', async () => {
    vi.useFakeTimers();
    const requestTicket = vi.fn().mockResolvedValue(makeTicket());
    const socket = createPlaySocket({ requestTicket, baseReconnectMs: 200, maxReconnectAttempts: 3 });
    const events: PlayEvent[] = [];
    socket.subscribe((e) => events.push(e));

    // Watch BEFORE open -> queued and sent automatically on open!
    socket.watchMatch('m-live');
    await flushMicrotasks();

    const ws1 = StubWebSocket.last!;
    expect(ws1.sent).toContain(JSON.stringify({ type: 'match.watch', matchId: 'm-live' }));

    ws1.emit({ type: 'match.clock', matchId: 'm-live', clocks: { whiteMs: 195_000, blackMs: 180_000 }, addedBy: 'b', addedMs: 15_000 });
    ws1.emit({ type: 'match.spectators', matchId: 'm-live', count: 4 });
    ws1.emit({ type: 'match.takeback', matchId: 'm-live', match: { id: 'm-live' }, moves: [] });
    ws1.emit({ type: 'match.chat', matchId: 'm-live', from: 'u1', name: 'Alice', text: 'gl', ts: 123 });
    ws1.emit({ type: 'match.review.progress', matchId: 'm-live', completed: 5, total: 20 });
    ws1.emit({ type: 'match.review.done', matchId: 'm-live', review: { status: 'complete', matchId: 'm-live' } });

    expect(events.map((e) => e.type)).toEqual([
      'match.clock',
      'match.spectators',
      'match.takeback',
      'match.chat',
      'match.review.progress',
      'match.review.done',
    ]);

    // Disconnect and reconnect -> match.watch should replay automatically.
    ws1.close();
    await vi.advanceTimersByTimeAsync(200);
    await flushMicrotasks();
    const ws2 = StubWebSocket.last!;
    expect(ws2).not.toBe(ws1);
    expect(ws2.sent).toContain(JSON.stringify({ type: 'match.watch', matchId: 'm-live' }));

    socket.unwatchMatch('m-live');
    expect(ws2.sent).toContain(JSON.stringify({ type: 'match.unwatch', matchId: 'm-live' }));
    socket.close();
  });

  it('forwards Phase 2 challenge.received and challenge.declined events and reconnect() mints a fresh ticket while keeping subscribers', async () => {
    let n = 0;
    const requestTicket = vi.fn().mockImplementation(async () => {
      n += 1;
      return makeTicket({ ticket: `tkt-auth-${n}`, userId: n === 1 ? 'guest-1' : 'acct-42' });
    });
    const socket = createPlaySocket({ requestTicket });
    const events: PlayEvent[] = [];
    socket.subscribe((e) => events.push(e));
    await flushMicrotasks();

    const ws1 = StubWebSocket.last!;
    expect(ws1.url).toContain('ticket=tkt-auth-1');

    socket.reconnect();
    await flushMicrotasks();
    const ws2 = StubWebSocket.last!;
    expect(ws2).not.toBe(ws1);
    expect(ws2.url).toContain('ticket=tkt-auth-2');
    expect(isLocalPlayer('acct-42')).toBe(true);

    ws2.emit({
      type: 'challenge.received',
      challenge: {
        id: 'ch-ws-1',
        url: '/challenge/ch-ws-1',
        challenger: { id: 'u2', name: 'Bob', rating: 1500 },
        timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
        variant: 'standard',
        color: 'random',
        rated: true,
        status: 'open',
        createdAt: 1,
        expiresAt: 2,
      },
    });
    ws2.emit({ type: 'challenge.declined', challengeId: 'ch-ws-1' });
    expect(events.map((e) => e.type)).toEqual(['challenge.received', 'challenge.declined']);
    socket.close();
  });
});
