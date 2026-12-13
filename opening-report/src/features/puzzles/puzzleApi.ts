/**
 * puzzleApi — Typed fetch client & helpers for the Phase 3 Lichess-style
 * Puzzles Suite (`/api/puzzles/*`).
 *
 * - Always sends `credentials: 'include'`.
 * - Reads `cw_csrf` cookie into `X-CW-CSRF` on state-changing requests (`POST`, etc.).
 * - Sends `X-Play-Guest-Token` from `sessionStorage`/`localStorage` when guest
 *   (i.e. `!currentUser`) without mutating `src/api/client.ts`.
 * - Parses FastAPI `detail.message` (and string/array `detail`) cleanly on errors.
 */

import { getApiBaseUrl } from '@/config';
import {
  getCsrfToken,
  hasAccountSession,
  setStoredGuestSession,
} from '@/features/play/playIdentity';

/* ---------- Shared Types (matching #127 Section 1 & 3) ---------- */

export interface PuzzleCurrentUser {
  id: string;
  username: string;
  displayName?: string;
  bio?: string;
  country?: string | null;
  title?: string | null;
  createdAt?: number;
  lastSeenAt?: number;
}

export interface PuzzlePayload {
  id: string;
  fen: string;
  setupMove: string;
  fenAfterSetup: string;
  toMove: 'w' | 'b';
  rating: number;
  themes: string[];
  solutionPlies: number;
  openingTags: string | null;
  gameUrl: string | null;
}

export interface PuzzleTheme {
  id: string;
  label: string;
  count: number;
}

export interface PuzzleThemesResponse {
  themes: PuzzleTheme[];
  total: number;
}

export interface DailyPuzzleResponse {
  puzzle: PuzzlePayload;
  date: string;
  alreadySolved: boolean;
}

export interface PuzzleUserRating {
  rating: number;
  rd: number;
  games: number;
}

export interface NextPuzzleQuery {
  theme?: string;
  minRating?: number;
  maxRating?: number;
  mode?: 'rated' | 'casual';
  exclude?: string | string[];
}

export interface NextPuzzleResponse {
  puzzle: PuzzlePayload;
  userRating: PuzzleUserRating | null;
}

export interface PuzzleByIdResponse {
  puzzle: PuzzlePayload;
}

export interface PuzzleHintResponse {
  fromSquare: string;
}

export type PuzzleStepMode = 'rated' | 'casual' | 'daily' | 'streak' | 'storm';
export type PuzzleRunMode = 'streak' | 'storm';

export interface PuzzleStepRequest {
  uci: string;
  plyIndex: number;
  mode?: PuzzleStepMode;
  runId?: string;
  hintUsed?: boolean;
  timeMs?: number;
}

export interface PuzzleRatingChange {
  before: number;
  after: number;
  delta: number;
}

export interface PuzzleRunState {
  id: string;
  mode: PuzzleRunMode;
  score: number;
  combo: number;
  bestCombo: number;
  solvedCount: number;
  mistakes: number;
  durationSec: number | null;
  startedAt: number;
  finishedAt?: number | null;
  active: boolean;
}

export interface PuzzleStepResponse {
  correct: boolean;
  complete: boolean;
  failed: boolean;
  replyUci: string | null;
  replySan: string | null;
  fenAfter: string | null;
  nextPlyIndex: number;
  expectedUci?: string;
  solution?: string[];
  ratingChange?: PuzzleRatingChange | null;
  run?: PuzzleRunState | null;
  timeBonusSec?: number;
}

export interface PuzzleDashboardRating {
  rating: number;
  rd: number;
  games: number;
  wins: number;
  losses: number;
  provisional: boolean;
}

export interface PuzzleRecentAttempt {
  puzzleId: string;
  solved: boolean;
  rating: number;
  ratingDelta: number | null;
  themes: string[];
  mode: string;
  createdAt: number;
}

export interface PuzzleThemeStat {
  theme: string;
  solved: number;
  failed: number;
  pct: number;
}

export interface PuzzleDashboardResponse {
  rating: PuzzleDashboardRating;
  recent: PuzzleRecentAttempt[];
  byTheme: PuzzleThemeStat[];
  bestStreak: number;
  bestStorm: number;
}

export interface StartRunResponse {
  run: PuzzleRunState;
  puzzle: PuzzlePayload;
}

export interface NextRunPuzzleResponse {
  run: PuzzleRunState;
  puzzle: PuzzlePayload | null;
  finished?: boolean;
}

export interface FinishRunResponse {
  run: PuzzleRunState;
  personalBest: number;
}

export interface RunLeaderboardEntry {
  rank: number;
  userId: string;
  username: string;
  score: number;
  bestCombo: number;
  solvedCount: number;
  finishedAt: number;
}

export interface RunLeaderboardResponse {
  mode: PuzzleRunMode;
  entries: RunLeaderboardEntry[];
}

/* ---------- Phase 5: Multiplayer Puzzle Racer Types ---------- */

export type RaceStatus = 'lobby' | 'countdown' | 'racing' | 'finished';

export interface RacePlayer {
  userId: string;
  username: string;
  score: number;
  combo: number;
  puzzleIndex: number;
  solvedCount: number;
  mistakes: number;
  skipped: boolean;
  isHost: boolean;
}

export interface RaceSummary {
  id: string;
  hostId: string;
  hostUsername: string;
  status: RaceStatus;
  durationSec: number;
  startsAt: number | null;
  endsAt: number | null;
  totalPuzzles: number;
  players: RacePlayer[];
  myPlayer?: RacePlayer | null;
  currentPuzzle?: PuzzlePayload | null;
  createdAt?: number;
  isPublic?: boolean;
}

export interface RaceListResponse {
  races: RaceSummary[];
}

export interface RaceDetailResponse {
  race: RaceSummary;
  myPlayer?: RacePlayer | null;
  currentPuzzle?: PuzzlePayload | null;
}

export interface CreateRaceRequest {
  durationSec?: number;
  isPublic?: boolean;
}

export interface RaceStepRequest {
  uci: string;
  plyIndex: number;
}

export interface RaceStepResponse {
  correct: boolean;
  complete: boolean;
  failed: boolean;
  replyUci: string | null;
  replySan?: string | null;
  fenAfter: string | null;
  nextPlyIndex: number;
  nextPuzzle?: PuzzlePayload | null;
  race: RaceSummary;
}

export interface RaceSkipResponse {
  race: RaceSummary;
  nextPuzzle: PuzzlePayload | null;
}

export interface PuzzleRequestOptions {
  /** Pass `true` for guests (`!currentUser`), `false` for signed-in users. */
  isGuest?: boolean;
  signal?: AbortSignal;
}

/* ---------- Error Class ---------- */

export class PuzzleApiError extends Error {
  readonly status: number;
  readonly detail: string;
  readonly code?: string;

  constructor(status: number, message: string, code?: string) {
    super(message);
    this.name = 'PuzzleApiError';
    this.status = status;
    this.detail = message;
    this.code = code;
  }
}

/* ---------- Auth / Cookie / Storage Helpers ---------- */

const GUEST_TOKEN_KEY = 'scidb-play-guest-token';
const MUTATION_METHODS = new Set(['POST', 'PUT', 'PATCH', 'DELETE']);

export function readPuzzleCsrfCookie(): string | null {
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

/**
 * Read the persisted guest session token from sessionStorage (primary,
 * matching `playIdentity.ts`) or localStorage (fallback).
 */
export function readStoredGuestToken(): string | null {
  if (typeof sessionStorage !== 'undefined') {
    try {
      const tok = sessionStorage.getItem(GUEST_TOKEN_KEY);
      if (tok && tok.trim()) return tok.trim();
    } catch {
      // Ignore storage access restrictions.
    }
  }
  if (typeof localStorage !== 'undefined') {
    try {
      const tok = localStorage.getItem(GUEST_TOKEN_KEY);
      if (tok && tok.trim()) return tok.trim();
    } catch {
      // Ignore storage access restrictions.
    }
  }
  return null;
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
        if (code) {
          return { message: code, code };
        }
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
        return { message: payload.message.trim() };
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

async function puzzleFetchJson<T>(
  path: string,
  options: {
    method?: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE';
    body?: unknown;
    isGuest?: boolean;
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
    const csrf = readPuzzleCsrfCookie();
    if (csrf) {
      headers['X-CW-CSRF'] = csrf;
    }
  }

  const shouldSendGuestToken =
    options.isGuest === true || (options.isGuest === undefined && !hasAccountSession());
  if (shouldSendGuestToken) {
    const guestToken = readStoredGuestToken();
    if (guestToken) {
      headers['X-Play-Guest-Token'] = guestToken;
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
    throw new PuzzleApiError(res.status, parsed.message, parsed.code);
  }

  // Persist server-minted guest session headers (e.g. POST /api/puzzles/racer or /join)
  // so fresh guests retain their host/player identity across subsequent race requests.
  if (shouldSendGuestToken) {
    const mintedGuestId = res.headers.get('x-play-guest-id')?.trim();
    const mintedGuestToken = res.headers.get('x-play-guest-token')?.trim();
    if (mintedGuestId && mintedGuestToken) {
      setStoredGuestSession({
        guestId: mintedGuestId,
        guestToken: mintedGuestToken,
        name: `Guest-${mintedGuestId.slice(-4).toUpperCase()}`,
      });
    }
  }

  return (await res.json()) as T;
}

/* ---------- API Functions ---------- */

export async function getThemes(opts: PuzzleRequestOptions = {}): Promise<PuzzleThemesResponse> {
  return puzzleFetchJson<PuzzleThemesResponse>('/puzzles/themes', {
    isGuest: opts.isGuest,
    signal: opts.signal,
  });
}

export async function getDailyPuzzle(opts: PuzzleRequestOptions = {}): Promise<DailyPuzzleResponse> {
  return puzzleFetchJson<DailyPuzzleResponse>('/puzzles/daily', {
    isGuest: opts.isGuest,
    signal: opts.signal,
  });
}

export async function getNextPuzzle(
  query: NextPuzzleQuery = {},
  opts: PuzzleRequestOptions = {},
): Promise<NextPuzzleResponse> {
  const params = new URLSearchParams();
  if (query.theme) params.set('theme', query.theme);
  if (typeof query.minRating === 'number' && Number.isFinite(query.minRating)) {
    params.set('minRating', String(Math.round(query.minRating)));
  }
  if (typeof query.maxRating === 'number' && Number.isFinite(query.maxRating)) {
    params.set('maxRating', String(Math.round(query.maxRating)));
  }
  if (query.mode) params.set('mode', query.mode);
  if (query.exclude) {
    const excludeValue = Array.isArray(query.exclude)
      ? query.exclude.filter(Boolean).join(',')
      : query.exclude;
    if (excludeValue) params.set('exclude', excludeValue);
  }
  const qs = params.toString();
  return puzzleFetchJson<NextPuzzleResponse>(`/puzzles/next${qs ? `?${qs}` : ''}`, {
    isGuest: opts.isGuest,
    signal: opts.signal,
  });
}

export async function getPuzzleById(
  puzzleId: string,
  opts: PuzzleRequestOptions = {},
): Promise<PuzzleByIdResponse> {
  return puzzleFetchJson<PuzzleByIdResponse>(`/puzzles/${encodeURIComponent(puzzleId)}`, {
    isGuest: opts.isGuest,
    signal: opts.signal,
  });
}

export async function getPuzzleHint(
  puzzleId: string,
  plyIndex = 0,
  opts: PuzzleRequestOptions = {},
): Promise<PuzzleHintResponse> {
  const qs = new URLSearchParams({ plyIndex: String(plyIndex) }).toString();
  return puzzleFetchJson<PuzzleHintResponse>(
    `/puzzles/${encodeURIComponent(puzzleId)}/hint?${qs}`,
    {
      isGuest: opts.isGuest,
      signal: opts.signal,
    },
  );
}

export async function submitPuzzleStep(
  puzzleId: string,
  payload: PuzzleStepRequest,
  opts: PuzzleRequestOptions = {},
): Promise<PuzzleStepResponse> {
  return puzzleFetchJson<PuzzleStepResponse>(`/puzzles/${encodeURIComponent(puzzleId)}/step`, {
    method: 'POST',
    body: payload,
    isGuest: opts.isGuest,
    signal: opts.signal,
  });
}

export async function getPuzzleDashboard(
  opts: PuzzleRequestOptions = {},
): Promise<PuzzleDashboardResponse> {
  return puzzleFetchJson<PuzzleDashboardResponse>('/puzzles/dashboard', {
    isGuest: opts.isGuest,
    signal: opts.signal,
  });
}

export async function startPuzzleRun(
  mode: PuzzleRunMode,
  opts: PuzzleRequestOptions = {},
): Promise<StartRunResponse> {
  return puzzleFetchJson<StartRunResponse>('/puzzles/runs', {
    method: 'POST',
    body: { mode },
    isGuest: opts.isGuest,
    signal: opts.signal,
  });
}

export async function nextRunPuzzle(
  runId: string,
  opts: PuzzleRequestOptions = {},
): Promise<NextRunPuzzleResponse> {
  return puzzleFetchJson<NextRunPuzzleResponse>(
    `/puzzles/runs/${encodeURIComponent(runId)}/next`,
    {
      method: 'POST',
      body: {},
      isGuest: opts.isGuest,
      signal: opts.signal,
    },
  );
}

export async function finishPuzzleRun(
  runId: string,
  opts: PuzzleRequestOptions = {},
): Promise<FinishRunResponse> {
  return puzzleFetchJson<FinishRunResponse>(
    `/puzzles/runs/${encodeURIComponent(runId)}/finish`,
    {
      method: 'POST',
      body: {},
      isGuest: opts.isGuest,
      signal: opts.signal,
    },
  );
}

export async function getRunLeaderboard(
  mode: PuzzleRunMode,
  limit = 20,
  opts: PuzzleRequestOptions = {},
): Promise<RunLeaderboardResponse> {
  const qs = new URLSearchParams({ mode, limit: String(limit) }).toString();
  return puzzleFetchJson<RunLeaderboardResponse>(`/puzzles/runs/leaderboard?${qs}`, {
    isGuest: opts.isGuest,
    signal: opts.signal,
  });
}

/* ---------- Phase 5: Multiplayer Puzzle Racer API ---------- */

function normalizeRacePlayer(raw: Record<string, unknown>): RacePlayer {
  return {
    userId: String(raw.userId ?? raw.user_id ?? ''),
    username: String(raw.username ?? raw.name ?? 'Player'),
    score: Number(raw.score ?? 0),
    combo: Number(raw.combo ?? 0),
    puzzleIndex: Number(raw.puzzleIndex ?? raw.puzzle_index ?? 0),
    solvedCount: Number(raw.solvedCount ?? raw.solved_count ?? 0),
    mistakes: Number(raw.mistakes ?? 0),
    skipped: Boolean(raw.skipped),
    isHost: Boolean(raw.isHost ?? raw.is_host),
  };
}

export function normalizeRaceSummary(raw: Record<string, unknown>): RaceSummary {
  const rawPlayers = raw.players;
  const playersArr: RacePlayer[] = Array.isArray(rawPlayers)
    ? rawPlayers
        .filter((p): p is Record<string, unknown> => Boolean(p && typeof p === 'object'))
        .map(normalizeRacePlayer)
    : rawPlayers && typeof rawPlayers === 'object'
      ? Object.values(rawPlayers as Record<string, unknown>)
          .filter((p): p is Record<string, unknown> => Boolean(p && typeof p === 'object'))
          .map(normalizeRacePlayer)
      : [];

  const statusRaw = String(raw.status ?? 'lobby');
  const status: RaceStatus =
    statusRaw === 'countdown' || statusRaw === 'racing' || statusRaw === 'finished'
      ? statusRaw
      : 'lobby';

  const myPlayerRaw = raw.myPlayer ?? raw.my_player;
  const myPlayer =
    myPlayerRaw && typeof myPlayerRaw === 'object'
      ? normalizeRacePlayer(myPlayerRaw as Record<string, unknown>)
      : myPlayerRaw === null
        ? null
        : undefined;

  const currentPuzzleRaw = raw.currentPuzzle ?? raw.current_puzzle;
  const currentPuzzle =
    currentPuzzleRaw && typeof currentPuzzleRaw === 'object'
      ? (currentPuzzleRaw as PuzzlePayload)
      : currentPuzzleRaw === null
        ? null
        : undefined;

  const startsAtRaw = raw.startsAt ?? raw.starts_at;
  const endsAtRaw = raw.endsAt ?? raw.ends_at;

  return {
    id: String(raw.id ?? ''),
    hostId: String(raw.hostId ?? raw.host_id ?? ''),
    hostUsername: String(raw.hostUsername ?? raw.host_username ?? 'Host'),
    status,
    durationSec: Number(raw.durationSec ?? raw.duration_sec ?? 90),
    startsAt: typeof startsAtRaw === 'number' && Number.isFinite(startsAtRaw) ? startsAtRaw : null,
    endsAt: typeof endsAtRaw === 'number' && Number.isFinite(endsAtRaw) ? endsAtRaw : null,
    totalPuzzles: Number(raw.totalPuzzles ?? raw.total_puzzles ?? 60),
    players: playersArr,
    ...(myPlayer !== undefined ? { myPlayer } : {}),
    ...(currentPuzzle !== undefined ? { currentPuzzle } : {}),
    ...(typeof raw.createdAt === 'number' ? { createdAt: raw.createdAt } : {}),
    ...(typeof raw.isPublic === 'boolean' ? { isPublic: raw.isPublic } : {}),
  };
}

function normalizeRaceDetail(raw: Record<string, unknown>): RaceDetailResponse {
  const raceRaw =
    raw.race && typeof raw.race === 'object'
      ? (raw.race as Record<string, unknown>)
      : raw;
  const race = normalizeRaceSummary(raceRaw);
  const topMyPlayer =
    raw.myPlayer && typeof raw.myPlayer === 'object'
      ? normalizeRacePlayer(raw.myPlayer as Record<string, unknown>)
      : null;
  const topPuzzle =
    raw.currentPuzzle && typeof raw.currentPuzzle === 'object'
      ? (raw.currentPuzzle as PuzzlePayload)
      : null;

  const myPlayer = race.myPlayer ?? topMyPlayer ?? null;
  const currentPuzzle =
    race.currentPuzzle !== undefined ? race.currentPuzzle : topPuzzle;

  race.myPlayer = myPlayer;
  race.currentPuzzle = currentPuzzle;

  return {
    race,
    myPlayer,
    currentPuzzle,
  };
}

export async function listRaces(opts: PuzzleRequestOptions = {}): Promise<RaceListResponse> {
  const raw = await puzzleFetchJson<{ races?: Array<Record<string, unknown>> }>('/puzzles/racer', {
    isGuest: opts.isGuest,
    signal: opts.signal,
  });
  const races = Array.isArray(raw.races) ? raw.races.map(normalizeRaceSummary) : [];
  return { races };
}

export async function createRace(
  payload: CreateRaceRequest = { durationSec: 90, isPublic: true },
  opts: PuzzleRequestOptions = {},
): Promise<RaceDetailResponse> {
  const raw = await puzzleFetchJson<Record<string, unknown>>('/puzzles/racer', {
    method: 'POST',
    body: payload,
    isGuest: opts.isGuest,
    signal: opts.signal,
  });
  return normalizeRaceDetail(raw);
}

export async function getRace(
  raceId: string,
  opts: PuzzleRequestOptions = {},
): Promise<RaceDetailResponse> {
  const raw = await puzzleFetchJson<Record<string, unknown>>(
    `/puzzles/racer/${encodeURIComponent(raceId)}`,
    {
      isGuest: opts.isGuest,
      signal: opts.signal,
    },
  );
  return normalizeRaceDetail(raw);
}

export async function joinRace(
  raceId: string,
  opts: PuzzleRequestOptions = {},
): Promise<RaceDetailResponse> {
  const raw = await puzzleFetchJson<Record<string, unknown>>(
    `/puzzles/racer/${encodeURIComponent(raceId)}/join`,
    {
      method: 'POST',
      body: {},
      isGuest: opts.isGuest,
      signal: opts.signal,
    },
  );
  return normalizeRaceDetail(raw);
}

export async function startRace(
  raceId: string,
  opts: PuzzleRequestOptions = {},
): Promise<RaceDetailResponse> {
  const raw = await puzzleFetchJson<Record<string, unknown>>(
    `/puzzles/racer/${encodeURIComponent(raceId)}/start`,
    {
      method: 'POST',
      body: {},
      isGuest: opts.isGuest,
      signal: opts.signal,
    },
  );
  return normalizeRaceDetail(raw);
}

export async function submitRaceStep(
  raceId: string,
  payload: RaceStepRequest,
  opts: PuzzleRequestOptions = {},
): Promise<RaceStepResponse> {
  const raw = await puzzleFetchJson<Record<string, unknown>>(
    `/puzzles/racer/${encodeURIComponent(raceId)}/step`,
    {
      method: 'POST',
      body: payload,
      isGuest: opts.isGuest,
      signal: opts.signal,
    },
  );
  const race = normalizeRaceSummary((raw.race as Record<string, unknown>) ?? {});
  const nextPuzzle =
    raw.nextPuzzle && typeof raw.nextPuzzle === 'object'
      ? (raw.nextPuzzle as PuzzlePayload)
      : raw.nextPuzzle === null
        ? null
        : undefined;
  return {
    correct: Boolean(raw.correct),
    complete: Boolean(raw.complete),
    failed: Boolean(raw.failed),
    replyUci: typeof raw.replyUci === 'string' ? raw.replyUci : null,
    replySan: typeof raw.replySan === 'string' ? raw.replySan : null,
    fenAfter: typeof raw.fenAfter === 'string' ? raw.fenAfter : null,
    nextPlyIndex: Number(raw.nextPlyIndex ?? 0),
    ...(nextPuzzle !== undefined ? { nextPuzzle } : {}),
    race,
  };
}

export async function skipRacePuzzle(
  raceId: string,
  opts: PuzzleRequestOptions = {},
): Promise<RaceSkipResponse> {
  const raw = await puzzleFetchJson<Record<string, unknown>>(
    `/puzzles/racer/${encodeURIComponent(raceId)}/skip`,
    {
      method: 'POST',
      body: {},
      isGuest: opts.isGuest,
      signal: opts.signal,
    },
  );
  const race = normalizeRaceSummary((raw.race as Record<string, unknown>) ?? {});
  const nextPuzzle =
    raw.nextPuzzle && typeof raw.nextPuzzle === 'object'
      ? (raw.nextPuzzle as PuzzlePayload)
      : null;
  return { race, nextPuzzle };
}

export async function finishRace(
  raceId: string,
  opts: PuzzleRequestOptions = {},
): Promise<RaceDetailResponse> {
  const raw = await puzzleFetchJson<Record<string, unknown>>(
    `/puzzles/racer/${encodeURIComponent(raceId)}/finish`,
    {
      method: 'POST',
      body: {},
      isGuest: opts.isGuest,
      signal: opts.signal,
    },
  );
  return normalizeRaceDetail(raw);
}

export function toRaceEpochMs(ts: number | null | undefined): number | null {
  if (typeof ts !== 'number' || !Number.isFinite(ts) || ts <= 0) return null;
  return ts < 1_000_000_000_000 ? ts * 1000 : ts;
}

export function sortRacePlayers(players: readonly RacePlayer[]): RacePlayer[] {
  return [...players].sort((a, b) => {
    if (b.score !== a.score) return b.score - a.score;
    if (b.solvedCount !== a.solvedCount) return b.solvedCount - a.solvedCount;
    if (b.combo !== a.combo) return b.combo - a.combo;
    if (a.mistakes !== b.mistakes) return a.mistakes - b.mistakes;
    return a.username.localeCompare(b.username);
  });
}

/* ---------- Display & Formatting Helpers ---------- */

const THEME_LABELS: Record<string, string> = {
  mateIn1: 'Mate in 1',
  mateIn2: 'Mate in 2',
  mateIn3: 'Mate in 3',
  mateIn4: 'Mate in 4',
  backRankMate: 'Back Rank Mate',
  smotheredMate: 'Smothered Mate',
  fork: 'Fork',
  pin: 'Pin',
  skewer: 'Skewer',
  discoveredAttack: 'Discovered Attack',
  deflection: 'Deflection',
  attraction: 'Attraction',
  sacrifice: 'Sacrifice',
  hangingPiece: 'Hanging Piece',
  promotion: 'Promotion',
  endgame: 'Endgame',
  opening: 'Opening',
  middlegame: 'Middlegame',
  trappedPiece: 'Trapped Piece',
  doubleCheck: 'Double Check',
  crushing: 'Crushing',
  advantage: 'Advantage',
  quietMove: 'Quiet Move',
  clearance: 'Clearance',
  interference: 'Interference',
  xRayAttack: 'X-Ray Attack',
  zugzwang: 'Zugzwang',
  anastasiaMate: "Anastasia's Mate",
  arabianMate: 'Arabian Mate',
  bodensMate: "Boden's Mate",
  hookMate: 'Hook Mate',
  kingsideAttack: 'Kingside Attack',
  queensideAttack: 'Queenside Attack',
  exposedKing: 'Exposed King',
};

export const QUICK_THEME_PILLS: ReadonlyArray<{ id: string; label: string }> = [
  { id: '', label: 'All' },
  { id: 'mateIn1', label: 'Mate in 1' },
  { id: 'mateIn2', label: 'Mate in 2' },
  { id: 'mateIn3', label: 'Mate in 3' },
  { id: 'fork', label: 'Fork' },
  { id: 'pin', label: 'Pin' },
  { id: 'sacrifice', label: 'Sacrifice' },
  { id: 'backRankMate', label: 'Back Rank' },
  { id: 'endgame', label: 'Endgame' },
];

export function formatThemeLabel(themeId: string): string {
  if (!themeId) return 'All Themes';
  const mapped = THEME_LABELS[themeId];
  if (mapped) return mapped;
  return themeId
    .replace(/([a-z])([A-Z0-9])/g, '$1 $2')
    .replace(/[_-]+/g, ' ')
    .replace(/^\w/, (ch) => ch.toUpperCase());
}

export function formatSetupMove(uci: string): string {
  if (!uci || uci.length < 4) return uci;
  const from = uci.slice(0, 2);
  const to = uci.slice(2, 4);
  const promo = uci.length >= 5 ? `=${uci[4].toUpperCase()}` : '';
  return `${from} → ${to}${promo}`;
}

export function formatRatingDelta(delta: number): string {
  if (delta > 0) return `+${delta}`;
  return String(delta);
}

export function formatCountdown(ms: number): string {
  const clamped = Math.max(0, ms);
  if (clamped === 0) return '0:00';
  if (clamped < 10_000) {
    const secs = Math.floor(clamped / 1000);
    const tenths = Math.floor((clamped % 1000) / 100);
    return `0:0${secs}.${tenths}`;
  }
  const totalSec = Math.ceil(clamped / 1000);
  const mins = Math.floor(totalSec / 60);
  const secs = totalSec % 60;
  return `${mins}:${secs < 10 ? '0' : ''}${secs}`;
}

export function formatShortTimestamp(ts: number): string {
  if (!ts || !Number.isFinite(ts)) return '—';
  const ms = ts < 1_000_000_000_000 ? ts * 1000 : ts;
  try {
    return new Date(ms).toLocaleDateString(undefined, {
      month: 'short',
      day: 'numeric',
    });
  } catch {
    return '—';
  }
}

/** Storm combo milestones matching backend (+3s @ 5, +5s @ 12, +7s @ 20, +10s @ 30). */
export const STORM_COMBO_MILESTONES: ReadonlyArray<{ target: number; bonusSec: number }> = [
  { target: 5, bonusSec: 3 },
  { target: 12, bonusSec: 5 },
  { target: 20, bonusSec: 7 },
  { target: 30, bonusSec: 10 },
];

export function getNextStormMilestone(combo: number): {
  prevTarget: number;
  nextTarget: number;
  bonusSec: number;
  progressPct: number;
} {
  let prevTarget = 0;
  for (const m of STORM_COMBO_MILESTONES) {
    if (combo < m.target) {
      const span = Math.max(1, m.target - prevTarget);
      const pct = Math.min(100, Math.max(0, Math.round(((combo - prevTarget) / span) * 100)));
      return {
        prevTarget,
        nextTarget: m.target,
        bonusSec: m.bonusSec,
        progressPct: pct,
      };
    }
    prevTarget = m.target;
  }
  return {
    prevTarget: 30,
    nextTarget: 30,
    bonusSec: 10,
    progressPct: 100,
  };
}
