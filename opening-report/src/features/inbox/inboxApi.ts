/**
 * inboxApi — Typed fetch client for Phase 5 Direct Inbox DMs (`/api/inbox/*`).
 *
 * - Always sends `credentials: 'include'`.
 * - Sends `X-CW-CSRF` (from `cw_csrf` cookie or memory fallback) on mutations.
 * - Parses FastAPI `detail.message` / `detail` / `detail.code` into `InboxApiError`.
 */

import { getApiBaseUrl } from '@/config';
import { getCsrfToken } from '@/features/play/playIdentity';

export const MAX_INBOX_BODY_LENGTH = 2000;

export interface InboxMessage {
  id: string;
  senderId: string;
  senderUsername: string;
  recipientId: string;
  recipientUsername: string;
  body: string;
  readAt: number | null;
  createdAt: number;
}

export interface InboxThreadSummary {
  username: string;
  userId: string;
  displayName: string;
  lastBody: string;
  lastAt: number;
  unread: number;
  online: boolean;
}

export interface InboxPeer {
  id: string;
  username: string;
  displayName: string;
  online: boolean;
}

export interface InboxUnreadCountResponse {
  unread: number;
}

export interface InboxThreadsResponse {
  threads: InboxThreadSummary[];
}

export interface InboxThreadDetailResponse {
  peer: InboxPeer;
  messages: InboxMessage[];
}

export interface InboxSendResponse {
  message: InboxMessage;
}

export class InboxApiError extends Error {
  readonly status: number;
  readonly detail: string;
  readonly code?: string;

  constructor(status: number, message: string, code?: string) {
    super(message);
    this.name = 'InboxApiError';
    this.status = status;
    this.detail = message;
    this.code = code;
  }
}

const MUTATION_METHODS = new Set(['POST', 'PUT', 'PATCH', 'DELETE']);

export function readInboxCsrfCookie(): string | null {
  if (typeof document !== 'undefined' && document.cookie) {
    const pairs = document.cookie.split(';');
    for (const raw of pairs) {
      const idx = raw.indexOf('=');
      if (idx === -1) continue;
      const key = raw.slice(0, idx).trim();
      if (key === 'cw_csrf') {
        const val = raw.slice(idx + 1).trim();
        if (!val) return null;
        try {
          return decodeURIComponent(val);
        } catch {
          return val;
        }
      }
    }
  }
  return getCsrfToken();
}

function apiBase(): string {
  return getApiBaseUrl().replace(/\/+$/, '') || '/api';
}

async function parseErrorResponse(res: Response): Promise<{ message: string; code?: string }> {
  const fallback = `Request failed (${res.status})`;
  try {
    const contentType = res.headers.get('content-type') || '';
    if (contentType.includes('application/json')) {
      const payload = (await res.json()) as Record<string, unknown>;
      if (payload.detail && typeof payload.detail === 'object' && !Array.isArray(payload.detail)) {
        const detailObj = payload.detail as Record<string, unknown>;
        const code = typeof detailObj.code === 'string' ? detailObj.code : undefined;
        if (typeof detailObj.message === 'string' && detailObj.message.trim()) {
          return { message: detailObj.message.trim(), code };
        }
        if (typeof detailObj.detail === 'string' && detailObj.detail.trim()) {
          return { message: detailObj.detail.trim(), code };
        }
        if (typeof detailObj.error === 'string' && detailObj.error.trim()) {
          return { message: detailObj.error.trim(), code };
        }
        if (code) return { message: code, code };
      }
      if (typeof payload.detail === 'string' && payload.detail.trim()) {
        return { message: payload.detail.trim() };
      }
      if (Array.isArray(payload.detail) && payload.detail.length > 0) {
        const first = payload.detail[0] as Record<string, unknown> | string;
        if (typeof first === 'string' && first.trim()) return { message: first.trim() };
        if (first && typeof first === 'object' && typeof first.msg === 'string' && first.msg.trim()) {
          return { message: first.msg.trim() };
        }
      }
      if (typeof payload.message === 'string' && payload.message.trim()) {
        const code = typeof payload.code === 'string' ? payload.code : undefined;
        return { message: payload.message.trim(), code };
      }
      if (typeof payload.error === 'string' && payload.error.trim()) {
        return { message: payload.error.trim() };
      }
      return { message: fallback };
    }
    const text = (await res.text()).trim();
    return { message: text || fallback };
  } catch {
    return { message: fallback };
  }
}

async function inboxFetchJson<T>(
  path: string,
  options: {
    method?: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE';
    body?: unknown;
    signal?: AbortSignal;
  } = {},
): Promise<T> {
  const method = options.method ?? 'GET';
  const headers: Record<string, string> = {
    Accept: 'application/json',
  };
  if (options.body !== undefined) {
    headers['Content-Type'] = 'application/json';
  }
  if (MUTATION_METHODS.has(method)) {
    const csrf = readInboxCsrfCookie();
    if (csrf) {
      headers['X-CW-CSRF'] = csrf;
    }
  }

  const res = await fetch(`${apiBase()}${path}`, {
    method,
    credentials: 'include',
    headers,
    body: options.body !== undefined ? JSON.stringify(options.body) : undefined,
    signal: options.signal,
  });

  if (!res.ok) {
    const parsed = await parseErrorResponse(res);
    throw new InboxApiError(res.status, parsed.message, parsed.code);
  }

  return (await res.json()) as T;
}

export function normalizeInboxMessage(raw: Record<string, unknown>): InboxMessage {
  const readAtRaw = raw.readAt ?? raw.read_at;
  return {
    id: String(raw.id ?? ''),
    senderId: String(raw.senderId ?? raw.sender_id ?? ''),
    senderUsername: String(raw.senderUsername ?? raw.sender_username ?? ''),
    recipientId: String(raw.recipientId ?? raw.recipient_id ?? ''),
    recipientUsername: String(raw.recipientUsername ?? raw.recipient_username ?? ''),
    body: String(raw.body ?? ''),
    readAt: typeof readAtRaw === 'number' && Number.isFinite(readAtRaw) ? readAtRaw : null,
    createdAt: Number(raw.createdAt ?? raw.created_at ?? Date.now()),
  };
}

function normalizeThreadSummary(raw: Record<string, unknown>): InboxThreadSummary {
  const username = String(raw.username ?? '');
  return {
    username,
    userId: String(raw.userId ?? raw.user_id ?? ''),
    displayName: String(raw.displayName ?? raw.display_name ?? username),
    lastBody: String(raw.lastBody ?? raw.last_body ?? ''),
    lastAt: Number(raw.lastAt ?? raw.last_at ?? 0),
    unread: Math.max(0, Number(raw.unread ?? 0)),
    online: Boolean(raw.online),
  };
}

export async function fetchInboxUnreadCount(
  signal?: AbortSignal,
): Promise<InboxUnreadCountResponse> {
  const raw = await inboxFetchJson<{ unread?: number }>('/inbox/unread-count', { signal });
  return { unread: Math.max(0, Number(raw.unread ?? 0)) };
}

export async function fetchInboxThreads(
  signal?: AbortSignal,
): Promise<InboxThreadsResponse> {
  const raw = await inboxFetchJson<{ threads?: Array<Record<string, unknown>> }>(
    '/inbox/threads',
    { signal },
  );
  const threads = Array.isArray(raw.threads) ? raw.threads.map(normalizeThreadSummary) : [];
  return { threads };
}

export async function fetchInboxThread(
  username: string,
  limit = 50,
  signal?: AbortSignal,
): Promise<InboxThreadDetailResponse> {
  const safeLimit = Math.max(1, Math.min(200, Math.round(limit)));
  const raw = await inboxFetchJson<{
    peer?: Record<string, unknown>;
    messages?: Array<Record<string, unknown>>;
  }>(`/inbox/threads/${encodeURIComponent(username)}?limit=${safeLimit}`, { signal });
  const peerRaw = raw.peer ?? {};
  const peerUsername = String(peerRaw.username ?? username);
  const peer: InboxPeer = {
    id: String(peerRaw.id ?? ''),
    username: peerUsername,
    displayName: String(peerRaw.displayName ?? peerRaw.display_name ?? peerUsername),
    online: Boolean(peerRaw.online),
  };
  const messages = Array.isArray(raw.messages) ? raw.messages.map(normalizeInboxMessage) : [];
  return { peer, messages };
}

export async function sendInboxMessage(
  toUsername: string,
  body: string,
  signal?: AbortSignal,
): Promise<InboxSendResponse> {
  const raw = await inboxFetchJson<{ message?: Record<string, unknown> }>('/inbox/send', {
    method: 'POST',
    body: { toUsername, body },
    signal,
  });
  const msg = normalizeInboxMessage((raw.message ?? raw) as Record<string, unknown>);
  return { message: msg };
}

export function toInboxEpochMs(ts: number | null | undefined): number | null {
  if (typeof ts !== 'number' || !Number.isFinite(ts) || ts <= 0) return null;
  return ts < 1_000_000_000_000 ? ts * 1000 : ts;
}

export function formatInboxTime(ts: number | null | undefined): string {
  const ms = toInboxEpochMs(ts);
  if (!ms) return '';
  try {
    const date = new Date(ms);
    const now = new Date();
    const sameDay =
      date.getFullYear() === now.getFullYear() &&
      date.getMonth() === now.getMonth() &&
      date.getDate() === now.getDate();
    if (sameDay) {
      return date.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
    }
    return date.toLocaleDateString([], { month: 'short', day: 'numeric' });
  } catch {
    return '';
  }
}

export function sumUnreadThreads(threads: readonly InboxThreadSummary[]): number {
  let total = 0;
  for (const t of threads) {
    total += Math.max(0, t.unread || 0);
  }
  return total;
}
