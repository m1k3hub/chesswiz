/**
 * socialApi — Typed fetch client for Phase 2 Social / Profile / Leaderboard /
 * Following endpoints.
 *
 * Uses `credentials: 'include'` on all requests and reads the `cw_csrf` cookie
 * into `X-CW-CSRF` on state-changing requests (`POST`, `DELETE`, `PATCH`, `PUT`).
 * Intentionally independent of `src/api/client.ts` to avoid circular imports.
 */

import { getApiBaseUrl } from '@/config';

export type PerfKey =
  | 'bullet'
  | 'blitz'
  | 'rapid'
  | 'classical'
  | 'correspondence'
  | 'chess960'
  | 'puzzle';

export const PERF_ORDER: readonly PerfKey[] = [
  'bullet',
  'blitz',
  'rapid',
  'classical',
  'correspondence',
  'chess960',
  'puzzle',
] as const;

export interface PerfMeta {
  key: PerfKey;
  label: string;
  shortLabel: string;
  icon: string;
  color: string;
  description: string;
}

export const PERF_META: Record<PerfKey, PerfMeta> = {
  bullet: {
    key: 'bullet',
    label: 'Bullet',
    shortLabel: 'Bullet',
    icon: '⚡',
    color: '#f59e0b',
    description: '< 3 min',
  },
  blitz: {
    key: 'blitz',
    label: 'Blitz',
    shortLabel: 'Blitz',
    icon: '🔥',
    color: '#d6a85b',
    description: '3–8 min',
  },
  rapid: {
    key: 'rapid',
    label: 'Rapid',
    shortLabel: 'Rapid',
    icon: '⏱',
    color: '#4ade80',
    description: '8–25 min',
  },
  classical: {
    key: 'classical',
    label: 'Classical',
    shortLabel: 'Classical',
    icon: '🏛',
    color: '#7ca6d8',
    description: '25+ min',
  },
  correspondence: {
    key: 'correspondence',
    label: 'Correspondence',
    shortLabel: 'Corresp.',
    icon: '✉',
    color: '#a78bfa',
    description: 'Days / move',
  },
  chess960: {
    key: 'chess960',
    label: 'Chess960',
    shortLabel: '960',
    icon: '🎲',
    color: '#f472b6',
    description: 'Fischer Random',
  },
  puzzle: {
    key: 'puzzle',
    label: 'Puzzles',
    shortLabel: 'Puzzles',
    icon: '🧩',
    color: '#38bdf8',
    description: 'Tactical puzzles',
  },
};

export interface SocialCurrentUser {
  id: string;
  username: string;
  displayName?: string;
  bio?: string;
  country?: string | null;
  title?: string | null;
  createdAt?: number;
  lastSeenAt?: number;
}

export interface PerfRating {
  rating: number;
  rd: number;
  vol?: number;
  games: number;
  wins: number;
  losses: number;
  draws: number;
  provisional: boolean;
  updatedAt?: number;
}

export interface UserProfileCounts {
  all: number;
  rated: number;
  win: number;
  loss: number;
  draw: number;
}

export interface UserProfile {
  id: string;
  username: string;
  displayName: string;
  bio: string;
  country: string | null;
  title: string | null;
  createdAt: number;
  lastSeenAt: number;
  online: boolean;
  currentMatchId: string | null;
  perfs: Record<PerfKey, PerfRating>;
  counts: UserProfileCounts;
  followersCount: number;
  followingCount: number;
  isFollowing: boolean;
}

export interface RatingHistoryPoint {
  ts: number;
  rating: number;
  matchId: string | null;
}

export interface RatingHistoryResponse {
  username: string;
  perfs: Record<PerfKey, RatingHistoryPoint[]>;
}

export type GameOutcome = 'win' | 'loss' | 'draw';

export interface UserGameRecord {
  matchId: string;
  opponentId: string | null;
  opponentName: string;
  perf: PerfKey | string;
  variant: 'standard' | 'chess960' | string;
  rated: boolean;
  color: 'w' | 'b';
  result: string;
  outcome: GameOutcome;
  movesCount: number;
  eco: string | null;
  opening: string | null;
  whiteRating: number | null;
  blackRating: number | null;
  createdAt: number;
  finishedAt: number | null;
}

export interface UserGamesQuery {
  perf?: PerfKey | '';
  rated?: boolean | null;
  outcome?: GameOutcome | '';
  variant?: 'standard' | 'chess960' | '';
  limit?: number;
  offset?: number;
}

export interface UserGamesResponse {
  games: UserGameRecord[];
  total: number;
}

export interface UserSearchEntry {
  id: string;
  username: string;
  displayName: string;
  online: boolean;
  blitzRating: number | null;
}

export interface FollowResponse {
  following: boolean;
  followersCount: number;
}

export interface FollowingEntry {
  id: string;
  username: string;
  displayName: string;
  online: boolean;
  currentMatchId: string | null;
  blitzRating: number | null;
}

export interface LeaderboardEntry {
  rank: number;
  userId: string;
  username: string;
  displayName: string;
  rating: number;
  rd: number;
  games: number;
  provisional: boolean;
  online: boolean;
}

export interface LeaderboardOverviewResponse {
  perfs: Record<PerfKey, LeaderboardEntry[]>;
}

export interface LeaderboardPerfResponse {
  perf: PerfKey;
  players: LeaderboardEntry[];
}

export class SocialApiError extends Error {
  readonly status: number;
  readonly detail: string;

  constructor(status: number, message: string) {
    super(message);
    this.name = 'SocialApiError';
    this.status = status;
    this.detail = message;
  }
}

const MUTATION_METHODS = new Set(['POST', 'DELETE', 'PATCH', 'PUT']);
const USERNAME_PATTERN = /^[A-Za-z][A-Za-z0-9_-]{2,23}$/;

export function isPerfKey(value: string): value is PerfKey {
  return (PERF_ORDER as readonly string[]).includes(value);
}

export function readCsrfCookie(): string | null {
  if (typeof document === 'undefined' || !document.cookie) return null;
  const pairs = document.cookie.split(';');
  for (const raw of pairs) {
    const trimmed = raw.trim();
    if (trimmed.startsWith('cw_csrf=')) {
      const val = trimmed.slice('cw_csrf='.length).trim();
      if (!val) return null;
      try {
        return decodeURIComponent(val);
      } catch {
        return val;
      }
    }
  }
  return null;
}

function apiBase(): string {
  return getApiBaseUrl().replace(/\/+$/, '') || '/api';
}

async function extractErrorDetail(res: Response): Promise<string> {
  const fallback = `Request failed (${res.status})`;
  try {
    const contentType = res.headers.get('content-type') || '';
    if (contentType.includes('application/json')) {
      const payload = (await res.json()) as Record<string, unknown>;
      if (typeof payload.detail === 'string' && payload.detail.trim()) {
        return payload.detail.trim();
      }
      if (Array.isArray(payload.detail) && payload.detail.length > 0) {
        const first = payload.detail[0] as Record<string, unknown> | string;
        if (typeof first === 'string' && first.trim()) return first.trim();
        if (first && typeof first === 'object' && typeof first.msg === 'string' && first.msg.trim()) {
          return first.msg.trim();
        }
      }
      if (payload.detail && typeof payload.detail === 'object' && !Array.isArray(payload.detail)) {
        const detailObj = payload.detail as Record<string, unknown>;
        if (typeof detailObj.message === 'string' && detailObj.message.trim()) {
          return detailObj.message.trim();
        }
        if (typeof detailObj.detail === 'string' && detailObj.detail.trim()) {
          return detailObj.detail.trim();
        }
        if (typeof detailObj.error === 'string' && detailObj.error.trim()) {
          return detailObj.error.trim();
        }
        if (typeof detailObj.code === 'string' && detailObj.code.trim()) {
          return detailObj.code.trim();
        }
      }
      if (typeof payload.error === 'string' && payload.error.trim()) {
        return payload.error.trim();
      }
      if (typeof payload.message === 'string' && payload.message.trim()) {
        return payload.message.trim();
      }
      return fallback;
    }
    const text = (await res.text()).trim();
    return text || fallback;
  } catch {
    return fallback;
  }
}

async function socialFetchJson<T>(
  path: string,
  options: {
    method?: 'GET' | 'POST' | 'DELETE' | 'PATCH' | 'PUT';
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
    const csrf = readCsrfCookie();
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
    const detail = await extractErrorDetail(res);
    throw new SocialApiError(res.status, detail);
  }

  return (await res.json()) as T;
}

function defaultPerfRating(): PerfRating {
  return {
    rating: 1500,
    rd: 350,
    games: 0,
    wins: 0,
    losses: 0,
    draws: 0,
    provisional: true,
  };
}

function normalizePerfRating(raw: Record<string, unknown> | undefined): PerfRating {
  if (!raw || typeof raw !== 'object') return defaultPerfRating();
  const games = Number(raw.games ?? 0);
  const rd = Number(raw.rd ?? 350);
  const rating = Math.round(Number(raw.rating ?? 1500));
  const wins = Number(raw.wins ?? raw.win ?? 0);
  const losses = Number(raw.losses ?? raw.loss ?? 0);
  const draws = Number(raw.draws ?? raw.draw ?? 0);
  const provisional =
    typeof raw.provisional === 'boolean' ? raw.provisional : games < 5 || rd >= 110;
  return {
    rating,
    rd: Math.round(rd),
    vol: typeof raw.vol === 'number' ? raw.vol : undefined,
    games,
    wins,
    losses,
    draws,
    provisional,
    updatedAt: typeof raw.updatedAt === 'number' ? raw.updatedAt : undefined,
  };
}

function normalizePerfsMap(
  rawPerfs: Record<string, Record<string, unknown>> | undefined,
): Record<PerfKey, PerfRating> {
  const result = {} as Record<PerfKey, PerfRating>;
  for (const key of PERF_ORDER) {
    result[key] = normalizePerfRating(rawPerfs?.[key]);
  }
  return result;
}

function normalizeColor(raw: unknown): 'w' | 'b' {
  const val = String(raw ?? 'w').toLowerCase();
  return val === 'b' || val === 'black' ? 'b' : 'w';
}

function normalizeOutcome(raw: unknown): GameOutcome {
  const val = String(raw ?? '').toLowerCase();
  if (val === 'win' || val === 'w') return 'win';
  if (val === 'loss' || val === 'l') return 'loss';
  return 'draw';
}

function normalizeGameRecord(raw: Record<string, unknown>): UserGameRecord {
  const matchId = String(raw.matchId ?? raw.match_id ?? '');
  const opponentIdRaw = raw.opponentId ?? raw.opponent_id ?? null;
  const opponentName = String(raw.opponentName ?? raw.opponent_name ?? 'Unknown');
  const movesCount = Number(raw.movesCount ?? raw.moves_count ?? 0);
  const whiteRatingRaw = raw.whiteRating ?? raw.white_rating;
  const blackRatingRaw = raw.blackRating ?? raw.black_rating;
  const createdAt = Number(raw.createdAt ?? raw.created_at ?? 0);
  const finishedAtRaw = raw.finishedAt ?? raw.finished_at;

  return {
    matchId,
    opponentId: opponentIdRaw !== null ? String(opponentIdRaw) : null,
    opponentName,
    perf: String(raw.perf ?? 'blitz'),
    variant: String(raw.variant ?? 'standard'),
    rated: Boolean(raw.rated),
    color: normalizeColor(raw.color),
    result: String(raw.result ?? '*'),
    outcome: normalizeOutcome(raw.outcome),
    movesCount,
    eco: raw.eco ? String(raw.eco) : null,
    opening: raw.opening ? String(raw.opening) : null,
    whiteRating:
      typeof whiteRatingRaw === 'number' && Number.isFinite(whiteRatingRaw)
        ? Math.round(whiteRatingRaw)
        : null,
    blackRating:
      typeof blackRatingRaw === 'number' && Number.isFinite(blackRatingRaw)
        ? Math.round(blackRatingRaw)
        : null,
    createdAt,
    finishedAt:
      typeof finishedAtRaw === 'number' && Number.isFinite(finishedAtRaw) ? finishedAtRaw : null,
  };
}

export async function fetchUserProfile(
  username: string,
  signal?: AbortSignal,
): Promise<UserProfile> {
  const raw = await socialFetchJson<Record<string, unknown>>(
    `/users/${encodeURIComponent(username)}`,
    { signal },
  );
  const countsRaw = (raw.counts ?? {}) as Record<string, unknown>;
  return {
    id: String(raw.id ?? ''),
    username: String(raw.username ?? username),
    displayName: String(raw.displayName ?? raw.username ?? username),
    bio: String(raw.bio ?? ''),
    country: raw.country ? String(raw.country) : null,
    title: raw.title ? String(raw.title) : null,
    createdAt: Number(raw.createdAt ?? 0),
    lastSeenAt: Number(raw.lastSeenAt ?? 0),
    online: Boolean(raw.online),
    currentMatchId: raw.currentMatchId ? String(raw.currentMatchId) : null,
    perfs: normalizePerfsMap(raw.perfs as Record<string, Record<string, unknown>> | undefined),
    counts: {
      all: Number(countsRaw.all ?? 0),
      rated: Number(countsRaw.rated ?? 0),
      win: Number(countsRaw.win ?? 0),
      loss: Number(countsRaw.loss ?? 0),
      draw: Number(countsRaw.draw ?? 0),
    },
    followersCount: Number(raw.followersCount ?? 0),
    followingCount: Number(raw.followingCount ?? 0),
    isFollowing: Boolean(raw.isFollowing),
  };
}

export async function fetchRatingHistory(
  username: string,
  signal?: AbortSignal,
): Promise<RatingHistoryResponse> {
  const raw = await socialFetchJson<{
    username?: string;
    perfs?: Record<string, RatingHistoryPoint[]>;
  }>(`/users/${encodeURIComponent(username)}/rating-history`, { signal });

  const perfs = {} as Record<PerfKey, RatingHistoryPoint[]>;
  for (const key of PERF_ORDER) {
    const pts = Array.isArray(raw.perfs?.[key]) ? raw.perfs![key] : [];
    perfs[key] = pts.map((p) => ({
      ts: Number(p.ts ?? 0),
      rating: Math.round(Number(p.rating ?? 1500)),
      matchId: p.matchId ?? null,
    }));
  }
  return {
    username: raw.username ?? username,
    perfs,
  };
}

export async function fetchUserGames(
  username: string,
  query: UserGamesQuery = {},
  signal?: AbortSignal,
): Promise<UserGamesResponse> {
  const params = new URLSearchParams();
  if (query.perf) params.set('perf', query.perf);
  if (query.rated !== undefined && query.rated !== null) {
    params.set('rated', query.rated ? 'true' : 'false');
  }
  if (query.outcome) params.set('outcome', query.outcome);
  if (query.variant) params.set('variant', query.variant);
  if (query.limit !== undefined) params.set('limit', String(query.limit));
  if (query.offset !== undefined) params.set('offset', String(query.offset));

  const qs = params.toString();
  const path = `/users/${encodeURIComponent(username)}/games${qs ? `?${qs}` : ''}`;
  const raw = await socialFetchJson<{
    games?: Record<string, unknown>[];
    total?: number;
  }>(path, { signal });

  const games = Array.isArray(raw.games) ? raw.games.map(normalizeGameRecord) : [];
  return {
    games,
    total: Number(raw.total ?? games.length),
  };
}

export function getUserGamesPgnUrl(username: string, limit = 50): string {
  const safeLimit = Math.max(1, Math.min(100, Math.round(limit)));
  return `${apiBase()}/users/${encodeURIComponent(username)}/games/pgn?limit=${safeLimit}`;
}

export async function fetchUserGamesPgn(
  username: string,
  limit = 50,
  signal?: AbortSignal,
): Promise<string> {
  const url = getUserGamesPgnUrl(username, limit);
  const res = await fetch(url, {
    method: 'GET',
    credentials: 'include',
    headers: { Accept: 'text/plain, application/x-chess-pgn' },
    signal,
  });
  if (!res.ok) {
    const detail = await extractErrorDetail(res);
    throw new SocialApiError(res.status, detail);
  }
  return await res.text();
}

export async function searchUsers(
  q: string,
  signal?: AbortSignal,
): Promise<UserSearchEntry[]> {
  const trimmed = q.trim();
  if (!trimmed) return [];
  const params = new URLSearchParams({ q: trimmed });
  const raw = await socialFetchJson<{ users?: UserSearchEntry[] }>(
    `/users/search?${params.toString()}`,
    { signal },
  );
  return Array.isArray(raw.users) ? raw.users : [];
}

export async function followUser(username: string): Promise<FollowResponse> {
  return await socialFetchJson<FollowResponse>(
    `/users/${encodeURIComponent(username)}/follow`,
    { method: 'POST' },
  );
}

export async function unfollowUser(username: string): Promise<FollowResponse> {
  return await socialFetchJson<FollowResponse>(
    `/users/${encodeURIComponent(username)}/follow`,
    { method: 'DELETE' },
  );
}

export async function fetchFollowing(signal?: AbortSignal): Promise<FollowingEntry[]> {
  const raw = await socialFetchJson<{ following?: FollowingEntry[] }>(
    '/social/following',
    { signal },
  );
  return Array.isArray(raw.following) ? raw.following : [];
}

export async function fetchLeaderboardOverview(
  signal?: AbortSignal,
): Promise<LeaderboardOverviewResponse> {
  const raw = await socialFetchJson<{
    perfs?: Record<string, LeaderboardEntry[]>;
  }>('/leaderboard', { signal });

  const perfs = {} as Record<PerfKey, LeaderboardEntry[]>;
  for (const key of PERF_ORDER) {
    perfs[key] = Array.isArray(raw.perfs?.[key]) ? raw.perfs![key] : [];
  }
  return { perfs };
}

export async function fetchPerfLeaderboard(
  perf: PerfKey,
  limit = 50,
  signal?: AbortSignal,
): Promise<LeaderboardPerfResponse> {
  const safeLimit = Math.max(1, Math.min(100, Math.round(limit)));
  const raw = await socialFetchJson<{
    perf?: PerfKey;
    players?: LeaderboardEntry[];
  }>(`/leaderboard/${encodeURIComponent(perf)}?limit=${safeLimit}`, { signal });

  return {
    perf: raw.perf && isPerfKey(raw.perf) ? raw.perf : perf,
    players: Array.isArray(raw.players) ? raw.players : [],
  };
}

export async function updateMyProfile(patch: {
  bio?: string;
  country?: string;
  displayName?: string;
}): Promise<{ user: SocialCurrentUser }> {
  return await socialFetchJson<{ user: SocialCurrentUser }>('/auth/me', {
    method: 'PATCH',
    body: patch,
  });
}

/** Converts Unix epoch seconds or milliseconds into milliseconds. */
export function toEpochMs(ts: number | null | undefined): number | null {
  if (typeof ts !== 'number' || !Number.isFinite(ts) || ts <= 0) return null;
  return ts < 1e12 ? ts * 1000 : ts;
}

export function formatMemberDate(ts: number | null | undefined): string {
  const ms = toEpochMs(ts);
  if (!ms) return '—';
  try {
    return new Date(ms).toLocaleDateString('en-US', {
      year: 'numeric',
      month: 'short',
      day: 'numeric',
    });
  } catch {
    return '—';
  }
}

export function formatShortDate(ts: number | null | undefined): string {
  const ms = toEpochMs(ts);
  if (!ms) return '—';
  try {
    return new Date(ms).toLocaleDateString('en-US', {
      month: 'short',
      day: 'numeric',
      year: '2-digit',
    });
  } catch {
    return '—';
  }
}

export function formatRating(
  rating: number | null | undefined,
  provisional?: boolean,
): string {
  if (typeof rating !== 'number' || !Number.isFinite(rating)) return '—';
  return `${Math.round(rating)}${provisional ? '?' : ''}`;
}

export function isAccountUsername(
  username: string | null | undefined,
  userId?: string | null,
): boolean {
  if (!username || !USERNAME_PATTERN.test(username)) return false;
  if (username.toLowerCase().startsWith('guest')) return false;
  if (userId) {
    const lowerId = userId.toLowerCase();
    if (
      lowerId.startsWith('ai:') ||
      lowerId.startsWith('ai-') ||
      lowerId.startsWith('guest:') ||
      lowerId.startsWith('guest-')
    ) {
      return false;
    }
  }
  return true;
}
