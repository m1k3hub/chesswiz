/**
 * playSocket — transport-agnostic event stream for online play.
 *
 * Real transport (`/api/ws/play`) is used when `VITE_SCIDB_PLAY_WS === '1'`
 * (or `window.SCIDB_PLAY_WS`); otherwise the in-process mock backend provides
 * the event stream. Real connections request a single-use short-lived WS
 * ticket via `POST /api/play/ws-ticket` (using `Authorization: Bearer ...`
 * when signed in, or `X-Play-Guest-Token` for signed guests) and connect with
 * `?ticket=<ticket>` so raw OIDC JWTs never appear in WebSocket URLs.
 */

import type { PlayEvent, PlayWsTicket } from '@/types';
import { createApiClient } from '@/api/client';
import { mockPlay } from './mockPlayBackend';
import { setAuthoritativePlayUserId } from './playIdentity';

export interface PlaySocket {
  /** Subscribe to play events. Returns an unsubscribe function. */
  subscribe(handler: (event: PlayEvent) => void): () => void;
  /** Subscribe to connection-state transitions; invoked immediately with current state. */
  onStatusChange(handler: (connected: boolean) => void): () => void;
  /** Current connection state. */
  readonly connected: boolean;
  /** Real (WebSocket) transport vs in-process mock. */
  readonly isRealTransport: boolean;
  /** Anti-cheat v1 signal (Phase 7): report focus-out during opponent's turn. */
  sendBlur(matchId: string): void;
  /** Subscribe to live spectator updates for a match (`match.watch`). */
  watchMatch(matchId: string): void;
  /** Unsubscribe from spectator updates for a match (`match.unwatch`). */
  unwatchMatch(matchId: string): void;
  /** Re-request a ticket and reconnect (used after login/register/logout identity transitions). */
  reconnect(): void;
  /** Close the connection and cancel any pending reconnect timers. */
  close(): void;
}

const FORWARDED_EVENT_TYPES = new Set<PlayEvent['type']>([
  'seek.list',
  'seek.created',
  'seek.cancelled',
  'match.paired',
  'match.resync',
  'match.move',
  'match.finish',
  'match.clock',
  'match.takeback',
  'match.spectators',
  'match.offer',
  'match.offer.response',
  'match.chat',
  'match.review.progress',
  'match.review.done',
  'challenge.received',
  'challenge.declined',
  'match.error',
  'tournament.paired',
  'match.berserk',
]);

const BASE_RECONNECT_MS = 1000;
const MAX_RECONNECT_MS = 30_000;
const MAX_RECONNECT_ATTEMPTS = 10;

export function wsBase(): string {
  const apiBase =
    import.meta.env?.VITE_SCIDB_API_BASE ||
    (typeof window !== 'undefined' ? window.SCIDB_API_BASE || '' : '');
  if (apiBase.startsWith('http://') || apiBase.startsWith('https://')) {
    const parsed = new URL(apiBase);
    const protocol = parsed.protocol === 'https:' ? 'wss:' : 'ws:';
    const path = parsed.pathname.replace(/\/+$/, '').replace(/\/api$/, '');
    return `${protocol}//${parsed.host}${path}`;
  }
  if (typeof window === 'undefined') {
    return 'ws://localhost';
  }
  const protocol = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
  const relPath = apiBase
    ? apiBase.replace(/\/+$/, '').replace(/\/api$/, '')
    : '';
  const normalizedRel = relPath ? (relPath.startsWith('/') ? relPath : `/${relPath}`) : '';
  return `${protocol}//${window.location.host}${normalizedRel}`;
}

export interface WsPlaySocketOptions {
  requestTicket?: () => Promise<PlayWsTicket>;
  maxReconnectAttempts?: number;
  baseReconnectMs?: number;
}

class WsPlaySocket implements PlaySocket {
  readonly isRealTransport = true;
  private socket: WebSocket | null = null;
  private handlers: Array<(e: PlayEvent) => void> = [];
  private statusHandlers: Array<(connected: boolean) => void> = [];
  private _connected = false;
  private closed = false;
  private reconnectAttempts = 0;
  private reconnectTimer: ReturnType<typeof setTimeout> | null = null;
  private connectSeq = 0;
  private watchedMatches = new Set<string>();
  private readonly requestTicket: () => Promise<PlayWsTicket>;
  private readonly maxReconnectAttempts: number;
  private readonly baseReconnectMs: number;

  constructor(options: WsPlaySocketOptions = {}) {
    this.requestTicket = options.requestTicket ?? (() => createApiClient().createPlayWsTicket());
    this.maxReconnectAttempts = options.maxReconnectAttempts ?? MAX_RECONNECT_ATTEMPTS;
    this.baseReconnectMs = options.baseReconnectMs ?? BASE_RECONNECT_MS;
    void this.connect();
  }

  private setConnected(next: boolean): void {
    if (this._connected === next) return;
    this._connected = next;
    for (const h of [...this.statusHandlers]) {
      try {
        h(next);
      } catch {
        // Isolate subscriber errors.
      }
    }
  }

  private clearReconnectTimer(): void {
    if (this.reconnectTimer !== null) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }
  }

  private scheduleReconnect(): void {
    if (this.closed) return;
    if (this.reconnectAttempts >= this.maxReconnectAttempts) return;
    this.clearReconnectTimer();
    const delay = Math.min(this.baseReconnectMs * 2 ** this.reconnectAttempts, MAX_RECONNECT_MS);
    this.reconnectAttempts += 1;
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = null;
      void this.connect();
    }, delay);
  }

  private async connect(): Promise<void> {
    if (this.closed) return;
    const seq = ++this.connectSeq;
    this.clearReconnectTimer();

    let ticketRes: PlayWsTicket;
    try {
      ticketRes = await this.requestTicket();
    } catch {
      if (this.closed || seq !== this.connectSeq) return;
      this.setConnected(false);
      this.scheduleReconnect();
      return;
    }

    if (this.closed || seq !== this.connectSeq) return;
    if (!ticketRes || typeof ticketRes.ticket !== 'string' || !ticketRes.ticket) {
      this.setConnected(false);
      this.scheduleReconnect();
      return;
    }

    if (ticketRes.userId) {
      setAuthoritativePlayUserId(ticketRes.userId);
    }

    const url = `${wsBase()}/api/ws/play?ticket=${encodeURIComponent(ticketRes.ticket)}`;
    try {
      const ws = new WebSocket(url);
      this.socket = ws;

      ws.onopen = () => {
        if (this.closed || this.socket !== ws) {
          ws.close();
          return;
        }
        this.reconnectAttempts = 0;
        this.setConnected(true);
        // Replay any pending spectator subscriptions across initial connect or reconnect.
        for (const matchId of this.watchedMatches) {
          try {
            ws.send(JSON.stringify({ type: 'match.watch', matchId }));
          } catch {
            // Ignore transient send errors.
          }
        }
      };

      ws.onerror = () => {
        if (this.socket === ws) {
          this.setConnected(false);
        }
      };

      ws.onclose = () => {
        if (this.socket === ws) {
          this.socket = null;
        }
        this.setConnected(false);
        if (!this.closed && seq === this.connectSeq) {
          this.scheduleReconnect();
        }
      };

      ws.onmessage = (ev) => {
        if (this.closed || this.socket !== ws) return;
        let data: unknown;
        try {
          data = JSON.parse(String(ev.data));
        } catch {
          return;
        }
        if (!data || typeof data !== 'object' || !('type' in data)) return;
        const t = (data as { type: unknown }).type;
        if (typeof t === 'string' && FORWARDED_EVENT_TYPES.has(t as PlayEvent['type'])) {
          for (const h of [...this.handlers]) {
            try {
              h(data as PlayEvent);
            } catch {
              // Isolate subscriber errors.
            }
          }
        }
      };
    } catch {
      this.setConnected(false);
      this.scheduleReconnect();
    }
  }

  get connected(): boolean {
    return this._connected;
  }

  subscribe(handler: (e: PlayEvent) => void): () => void {
    this.handlers.push(handler);
    return () => {
      this.handlers = this.handlers.filter((h) => h !== handler);
    };
  }

  onStatusChange(handler: (connected: boolean) => void): () => void {
    this.statusHandlers.push(handler);
    try {
      handler(this._connected);
    } catch {
      // Ignore initial callback errors.
    }
    return () => {
      this.statusHandlers = this.statusHandlers.filter((h) => h !== handler);
    };
  }

  sendBlur(matchId: string): void {
    if (this.socket && this.socket.readyState === WebSocket.OPEN) {
      this.socket.send(JSON.stringify({ type: 'blur', matchId }));
    }
  }

  watchMatch(matchId: string): void {
    if (!matchId) return;
    this.watchedMatches.add(matchId);
    if (this.socket && this.socket.readyState === WebSocket.OPEN) {
      this.socket.send(JSON.stringify({ type: 'match.watch', matchId }));
    }
  }

  unwatchMatch(matchId: string): void {
    if (!matchId) return;
    this.watchedMatches.delete(matchId);
    if (this.socket && this.socket.readyState === WebSocket.OPEN) {
      this.socket.send(JSON.stringify({ type: 'match.unwatch', matchId }));
    }
  }

  reconnect(): void {
    if (this.closed) return;
    this.clearReconnectTimer();
    this.reconnectAttempts = 0;
    const prev = this.socket;
    this.socket = null;
    if (prev) {
      prev.onopen = null;
      prev.onmessage = null;
      prev.onerror = null;
      prev.onclose = null;
      try {
        prev.close();
      } catch {
        // Ignore close errors.
      }
    }
    this.setConnected(false);
    void this.connect();
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    this.connectSeq += 1;
    this.watchedMatches.clear();
    this.clearReconnectTimer();
    const ws = this.socket;
    this.socket = null;
    if (ws) {
      ws.onopen = null;
      ws.onmessage = null;
      ws.onerror = null;
      ws.onclose = null;
      try {
        ws.close();
      } catch {
        // Ignore close errors.
      }
    }
    this.setConnected(false);
    this.handlers = [];
    this.statusHandlers = [];
  }
}

class MockPlaySocket implements PlaySocket {
  readonly isRealTransport = false;
  private _connected = false;
  private statusHandlers: Array<(connected: boolean) => void> = [];

  get connected(): boolean {
    return this._connected;
  }

  private setConnected(next: boolean): void {
    if (this._connected === next) return;
    this._connected = next;
    for (const h of [...this.statusHandlers]) {
      try {
        h(next);
      } catch {
        // Isolate subscriber errors.
      }
    }
  }

  subscribe(handler: (e: PlayEvent) => void): () => void {
    this.setConnected(true);
    return mockPlay.subscribe(handler);
  }

  onStatusChange(handler: (connected: boolean) => void): () => void {
    this.statusHandlers.push(handler);
    try {
      handler(this._connected);
    } catch {
      // Ignore initial callback errors.
    }
    return () => {
      this.statusHandlers = this.statusHandlers.filter((h) => h !== handler);
    };
  }

  sendBlur(): void {
    // No anti-cheat signal in the local mock backend.
  }

  watchMatch(matchId: string): void {
    if (matchId) mockPlay.watchMatch(matchId);
  }

  unwatchMatch(matchId: string): void {
    if (matchId) mockPlay.unwatchMatch(matchId);
  }

  reconnect(): void {
    // Mock socket has no network ticket to re-authenticate.
  }

  close(): void {
    this.setConnected(false);
    this.statusHandlers = [];
  }
}

export function createPlaySocket(options?: WsPlaySocketOptions): PlaySocket {
  const enabled =
    import.meta.env?.VITE_SCIDB_PLAY_WS === '1' ||
    (typeof window !== 'undefined' && (window as { SCIDB_PLAY_WS?: unknown }).SCIDB_PLAY_WS);
  return enabled ? new WsPlaySocket(options) : new MockPlaySocket();
}

let _sharedSocket: PlaySocket | null = null;
let _sharedRefs = 0;

/** Shared PlaySocket instance so both usePlaySocket and blur reporting reuse one connection. */
export function getSharedPlaySocket(): PlaySocket {
  if (!_sharedSocket) _sharedSocket = createPlaySocket();
  return _sharedSocket;
}

/** Acquire a ref-counted handle to the shared PlaySocket; releasing the last ref closes it. */
export function acquireSharedPlaySocket(): { socket: PlaySocket; release: () => void } {
  const socket = getSharedPlaySocket();
  _sharedRefs += 1;
  let released = false;
  return {
    socket,
    release: () => {
      if (released) return;
      released = true;
      _sharedRefs = Math.max(0, _sharedRefs - 1);
      if (_sharedRefs === 0 && _sharedSocket === socket) {
        _sharedSocket.close();
        _sharedSocket = null;
      }
    },
  };
}

/** Trigger an immediate ticket refresh & WS reconnect on the shared socket (e.g. login/logout). */
export function reconnectSharedPlaySocket(): void {
  if (_sharedSocket) {
    _sharedSocket.reconnect();
  }
}

/** Force-close and clear the shared PlaySocket (for auth changes and tests). */
export function closeSharedPlaySocket(): void {
  _sharedRefs = 0;
  if (_sharedSocket) {
    _sharedSocket.close();
    _sharedSocket = null;
  }
}
