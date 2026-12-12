/**
 * communityApi — Typed fetch client for Phase 4 Community & Tools endpoints:
 * Collaborative Studies, Teams/Clubs, Simuls, Live PGN Broadcasts, and the
 * Fair-Play Moderator Queue.
 *
 * Uses `credentials: 'include'` on every request and copies the `cw_csrf`
 * cookie into `X-CW-CSRF` on state-changing requests (POST/PUT/PATCH/DELETE).
 * Intentionally independent of `src/api/client.ts` (no shared mutable state).
 *
 * Normalizers are tolerant of camelCase or snake_case payloads and of either a
 * `{ study: {...} }` wrapper or a bare object, so UI code stays deterministic
 * regardless of minor backend serialization differences.
 */

import { getApiBaseUrl } from '@/config';
import type { AccountUser } from '@/types';
import type { AuthModalTab } from '@/features/auth/AuthModal';

/* ------------------------------------------------------------------ */
/* Shared page props                                                   */
/* ------------------------------------------------------------------ */

export type CommunityUser = Pick<AccountUser, 'id' | 'username'> &
  Partial<Pick<AccountUser, 'displayName' | 'title'>>;

export interface CommunityPageBaseProps {
  currentUser: CommunityUser | null;
  onNavigate: (path: string) => void;
  onOpenAuth: (tab: AuthModalTab) => void;
}

/* ------------------------------------------------------------------ */
/* Errors + transport                                                  */
/* ------------------------------------------------------------------ */

export class CommunityApiError extends Error {
  status: number;
  constructor(status: number, message: string) {
    super(message);
    this.name = 'CommunityApiError';
    this.status = status;
  }
}

const MUTATION_METHODS = new Set(['POST', 'PUT', 'PATCH', 'DELETE']);

export function readCommunityCsrfCookie(): string | null {
  if (typeof document === 'undefined' || !document.cookie) return null;
  for (const raw of document.cookie.split(';')) {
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

/** Absolute (base-prefixed) URL for a community API path such as `/studies/x/pgn`. */
export function communityUrl(path: string): string {
  return `${apiBase()}${path}`;
}

async function extractErrorDetail(res: Response): Promise<string> {
  const fallback = `Request failed (${res.status})`;
  try {
    const contentType = res.headers.get('content-type') || '';
    if (contentType.includes('application/json')) {
      const payload = (await res.json()) as Record<string, unknown>;
      const detail = payload.detail;
      if (typeof detail === 'string' && detail.trim()) return detail.trim();
      if (detail && typeof detail === 'object') {
        const d = detail as Record<string, unknown>;
        for (const key of ['message', 'error', 'code']) {
          const v = d[key];
          if (typeof v === 'string' && v.trim()) return v.trim();
        }
      }
      for (const key of ['error', 'message']) {
        const v = payload[key];
        if (typeof v === 'string' && v.trim()) return v.trim();
      }
      return fallback;
    }
    const text = (await res.text()).trim();
    return text ? text.slice(0, 300) : fallback;
  } catch {
    return fallback;
  }
}

type Method = 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE';

async function requestRaw(
  path: string,
  options: { method?: Method; body?: unknown; signal?: AbortSignal; accept?: string } = {},
): Promise<Response> {
  const method = options.method ?? 'GET';
  const headers: Record<string, string> = { Accept: options.accept ?? 'application/json' };
  if (options.body !== undefined) headers['Content-Type'] = 'application/json';
  if (MUTATION_METHODS.has(method)) {
    const csrf = readCommunityCsrfCookie();
    if (csrf) headers['X-CW-CSRF'] = csrf;
  }
  const res = await fetch(communityUrl(path), {
    method,
    credentials: 'include',
    headers,
    body: options.body !== undefined ? JSON.stringify(options.body) : undefined,
    signal: options.signal,
  });
  if (!res.ok) {
    throw new CommunityApiError(res.status, await extractErrorDetail(res));
  }
  return res;
}

async function requestJson(
  path: string,
  options: { method?: Method; body?: unknown; signal?: AbortSignal } = {},
): Promise<Record<string, unknown>> {
  const res = await requestRaw(path, options);
  if (res.status === 204) return {};
  try {
    const data = (await res.json()) as unknown;
    return data && typeof data === 'object' ? (data as Record<string, unknown>) : {};
  } catch {
    return {};
  }
}

/* ------------------------------------------------------------------ */
/* Normalization helpers                                               */
/* ------------------------------------------------------------------ */

type Raw = Record<string, unknown>;

function asObj(v: unknown): Raw {
  return v && typeof v === 'object' && !Array.isArray(v) ? (v as Raw) : {};
}

function pick(raw: Raw, ...keys: string[]): unknown {
  for (const k of keys) {
    if (raw[k] !== undefined && raw[k] !== null) return raw[k];
  }
  return undefined;
}

function str(raw: Raw, ...keys: string[]): string {
  const v = pick(raw, ...keys);
  if (typeof v === 'string') return v;
  if (typeof v === 'number') return String(v);
  return '';
}

function strOrNull(raw: Raw, ...keys: string[]): string | null {
  const v = str(raw, ...keys);
  return v ? v : null;
}

function num(raw: Raw, fallback: number, ...keys: string[]): number {
  const v = pick(raw, ...keys);
  const n = typeof v === 'number' ? v : typeof v === 'string' ? Number(v) : NaN;
  return Number.isFinite(n) ? n : fallback;
}

function numOrNull(raw: Raw, ...keys: string[]): number | null {
  const v = pick(raw, ...keys);
  const n = typeof v === 'number' ? v : typeof v === 'string' && v.trim() ? Number(v) : NaN;
  return Number.isFinite(n) ? n : null;
}

function arr(v: unknown): unknown[] {
  return Array.isArray(v) ? v : [];
}

/** Server timestamps may be epoch seconds, epoch ms, or ISO strings. */
function timestamp(raw: Raw, ...keys: string[]): number | null {
  const v = pick(raw, ...keys);
  if (typeof v === 'number' && Number.isFinite(v)) return v < 1e12 ? v * 1000 : v;
  if (typeof v === 'string' && v.trim()) {
    const n = Number(v);
    if (Number.isFinite(n)) return n < 1e12 ? n * 1000 : n;
    const parsed = Date.parse(v);
    return Number.isFinite(parsed) ? parsed : null;
  }
  return null;
}

export function errorMessage(e: unknown): string {
  return e instanceof Error ? e.message : String(e);
}

export function formatDate(ts: number | null): string {
  if (!ts) return '';
  try {
    return new Date(ts).toLocaleDateString(undefined, { year: 'numeric', month: 'short', day: 'numeric' });
  } catch {
    return '';
  }
}

/* ------------------------------------------------------------------ */
/* Studies                                                             */
/* ------------------------------------------------------------------ */

export type StudyVisibility = 'public' | 'unlisted' | 'private';
export const NAG_GLYPHS = ['!!', '!', '!?', '?!', '?', '??'] as const;
export type NagGlyph = (typeof NAG_GLYPHS)[number];

const NAG_NUMBER_TO_GLYPH: Record<number, NagGlyph> = { 1: '!', 2: '?', 3: '!!', 4: '??', 5: '!?', 6: '?!' };
const NAG_GLYPH_TO_NUMBER: Record<NagGlyph, number> = { '!': 1, '?': 2, '!!': 3, '??': 4, '!?': 5, '?!': 6 };

export interface StudyNode {
  ply: number;
  san: string;
  uci: string;
  fen: string;
  nags: NagGlyph[];
  comment: string;
  /** Unknown server fields (id, shapes, variations, ...) preserved verbatim on save. */
  extra?: Record<string, unknown>;
}

const NODE_KNOWN_KEYS = new Set(['ply', 'san', 'move', 'uci', 'fen', 'nags', 'glyphs', 'nag', 'glyph', 'comment', 'text']);

/** Serialize nodes for `PATCH .../chapters/{id}` (preserving unknown server fields). */
export function serializeNodes(nodes: StudyNode[]): Record<string, unknown>[] {
  return nodes.map((n, idx) => ({
    ...(n.extra ?? {}),
    ply: idx + 1,
    san: n.san,
    uci: n.uci,
    fen: n.fen,
    nags: n.nags.map(nagToNumber),
    comment: n.comment,
  }));
}

export interface StudyChapter {
  id: string;
  studyId: string;
  orderIndex: number;
  name: string;
  initialFen: string | null;
  orientation: 'white' | 'black';
  pgn: string;
  nodes: StudyNode[];
  updatedAt: number | null;
}

export interface StudySummary {
  id: string;
  name: string;
  description: string;
  ownerId: string;
  ownerUsername: string;
  visibility: StudyVisibility;
  chapterCount: number;
  createdAt: number | null;
  updatedAt: number | null;
}

export interface StudyDetail extends StudySummary {
  chapters: StudyChapter[];
  /** Server-computed ownership flag (null when not supplied). */
  isOwner: boolean | null;
}

function normalizeVisibility(v: string): StudyVisibility {
  return v === 'private' || v === 'unlisted' ? v : 'public';
}

export function normalizeNag(v: unknown): NagGlyph | null {
  if (typeof v === 'number') return NAG_NUMBER_TO_GLYPH[v] ?? null;
  if (typeof v === 'string') {
    const s = v.trim().replace(/^\$/, '');
    if ((NAG_GLYPHS as readonly string[]).includes(s)) return s as NagGlyph;
    const n = Number(s);
    if (Number.isInteger(n)) return NAG_NUMBER_TO_GLYPH[n] ?? null;
  }
  return null;
}

export function nagToNumber(glyph: NagGlyph): number {
  return NAG_GLYPH_TO_NUMBER[glyph];
}

function normalizeNodes(raw: unknown): StudyNode[] {
  let list: unknown[] = [];
  if (Array.isArray(raw)) list = raw;
  else {
    const o = asObj(raw);
    list = arr(pick(o, 'mainline', 'moves', 'nodes', 'children'));
  }
  const out: StudyNode[] = [];
  list.forEach((item, idx) => {
    const n = asObj(item);
    const san = str(n, 'san', 'move');
    if (!san) return;
    const rawNags = pick(n, 'nags', 'glyphs');
    const nags = (Array.isArray(rawNags) ? rawNags : rawNags !== undefined ? [rawNags] : [pick(n, 'nag', 'glyph')])
      .map(normalizeNag)
      .filter((g): g is NagGlyph => g !== null);
    const extra: Record<string, unknown> = {};
    Object.keys(n).forEach((k) => {
      if (!NODE_KNOWN_KEYS.has(k)) extra[k] = n[k];
    });
    out.push({
      ply: num(n, idx + 1, 'ply'),
      san,
      uci: str(n, 'uci'),
      fen: str(n, 'fen'),
      nags: Array.from(new Set(nags)).slice(0, 1),
      comment: str(n, 'comment', 'text'),
      ...(Object.keys(extra).length ? { extra } : {}),
    });
  });
  return out;
}

export function normalizeChapter(raw: unknown, studyId = ''): StudyChapter {
  const c = asObj(raw);
  const orientation = str(c, 'orientation') === 'black' ? 'black' : 'white';
  return {
    id: str(c, 'id', 'chapterId', 'chapter_id'),
    studyId: str(c, 'studyId', 'study_id') || studyId,
    orderIndex: num(c, 0, 'orderIndex', 'order_index', 'order'),
    name: str(c, 'name') || 'Chapter',
    initialFen: strOrNull(c, 'initialFen', 'initial_fen', 'fen'),
    orientation,
    pgn: str(c, 'pgn'),
    nodes: normalizeNodes(pick(c, 'nodes', 'nodesJson', 'nodes_json', 'moves')),
    updatedAt: timestamp(c, 'updatedAt', 'updated_at'),
  };
}

function normalizeStudySummary(raw: unknown): StudySummary {
  const s = asObj(raw);
  const chapters = arr(pick(s, 'chapters'));
  return {
    id: str(s, 'id', 'studyId', 'study_id'),
    name: str(s, 'name') || 'Untitled study',
    description: str(s, 'description'),
    ownerId: str(s, 'ownerId', 'owner_id'),
    ownerUsername: str(s, 'ownerUsername', 'owner_username', 'owner'),
    visibility: normalizeVisibility(str(s, 'visibility')),
    chapterCount: num(s, chapters.length, 'chapterCount', 'chapter_count', 'nbChapters'),
    createdAt: timestamp(s, 'createdAt', 'created_at'),
    updatedAt: timestamp(s, 'updatedAt', 'updated_at'),
  };
}

export function normalizeStudyDetail(payload: unknown): StudyDetail {
  const root = asObj(payload);
  const s = asObj(pick(root, 'study') ?? root);
  const summary = normalizeStudySummary(s);
  const chapters = arr(pick(s, 'chapters') ?? pick(root, 'chapters'))
    .map((c) => normalizeChapter(c, summary.id))
    .sort((a, b) => a.orderIndex - b.orderIndex);
  const ownerFlag = pick(root, 'isOwner', 'is_owner') ?? pick(s, 'isOwner', 'is_owner');
  return {
    ...summary,
    chapterCount: Math.max(summary.chapterCount, chapters.length),
    chapters,
    isOwner: ownerFlag === undefined ? null : ownerFlag === true,
  };
}

export async function listStudies(params: { q?: string; owner?: string } = {}, signal?: AbortSignal): Promise<StudySummary[]> {
  const qs = new URLSearchParams();
  if (params.q) qs.set('q', params.q);
  if (params.owner) qs.set('owner', params.owner);
  const suffix = qs.toString() ? `?${qs}` : '';
  const data = await requestJson(`/studies${suffix}`, { signal });
  return arr(pick(data, 'studies', 'items')).map(normalizeStudySummary).filter((s) => s.id);
}

export async function createStudy(body: { name: string; description: string; visibility: StudyVisibility }): Promise<StudyDetail> {
  return normalizeStudyDetail(await requestJson('/studies', { method: 'POST', body }));
}

export async function getStudy(id: string, signal?: AbortSignal): Promise<StudyDetail> {
  return normalizeStudyDetail(await requestJson(`/studies/${encodeURIComponent(id)}`, { signal }));
}

export async function deleteStudy(id: string): Promise<void> {
  await requestJson(`/studies/${encodeURIComponent(id)}`, { method: 'DELETE' });
}

export async function addStudyChapter(
  studyId: string,
  body: { name: string; initialFen?: string; orientation?: 'white' | 'black'; pgn?: string },
): Promise<Raw> {
  return requestJson(`/studies/${encodeURIComponent(studyId)}/chapters`, { method: 'POST', body });
}

export interface ChapterPatch {
  name?: string;
  orientation?: 'white' | 'black';
  pgn?: string;
  nodes?: Record<string, unknown>[];
}

export async function patchStudyChapter(studyId: string, chapterId: string, body: ChapterPatch): Promise<Raw> {
  return requestJson(`/studies/${encodeURIComponent(studyId)}/chapters/${encodeURIComponent(chapterId)}`, {
    method: 'PATCH',
    body,
  });
}

export function studyPgnUrl(studyId: string): string {
  return communityUrl(`/studies/${encodeURIComponent(studyId)}/pgn`);
}

export async function downloadStudyPgn(studyId: string): Promise<string> {
  const res = await requestRaw(`/studies/${encodeURIComponent(studyId)}/pgn`, { accept: 'text/plain' });
  return res.text();
}

/** Serialize a mainline (with NAGs + comments) to PGN movetext + headers. */
export function buildChapterPgn(chapter: Pick<StudyChapter, 'name' | 'initialFen'>, nodes: StudyNode[], studyName = ''): string {
  const esc = (s: string) => s.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
  const headers = [
    `[Event "${esc(studyName || 'Chesswiz Study')}"]`,
    `[Site "Chesswiz"]`,
    `[White "?"]`,
    `[Black "?"]`,
    `[Result "*"]`,
    `[Annotator "Chesswiz Study"]`,
    `[ChapterName "${esc(chapter.name)}"]`,
  ];
  let startMove = 1;
  let blackFirst = false;
  if (chapter.initialFen) {
    headers.push(`[SetUp "1"]`, `[FEN "${esc(chapter.initialFen)}"]`);
    const parts = chapter.initialFen.trim().split(/\s+/);
    blackFirst = parts[1] === 'b';
    const mv = Number(parts[5]);
    if (Number.isInteger(mv) && mv > 0) startMove = mv;
  }
  const tokens: string[] = [];
  nodes.forEach((node, idx) => {
    const isBlack = blackFirst ? idx % 2 === 0 : idx % 2 === 1;
    const moveNo = startMove + Math.floor((idx + (blackFirst ? 1 : 0)) / 2);
    if (!isBlack) tokens.push(`${moveNo}.`);
    else if (idx === 0) tokens.push(`${moveNo}...`);
    tokens.push(node.san);
    node.nags.forEach((g) => tokens.push(`$${nagToNumber(g)}`));
    const comment = node.comment.replace(/[{}]/g, '').trim();
    if (comment) {
      tokens.push(`{${comment}}`);
      if (!isBlack && idx < nodes.length - 1) tokens.push(`${moveNo}...`);
    }
  });
  tokens.push('*');
  return `${headers.join('\n')}\n\n${tokens.join(' ')}\n`;
}

/* ------------------------------------------------------------------ */
/* Teams                                                               */
/* ------------------------------------------------------------------ */

export interface TeamSummary {
  id: string;
  slug: string;
  name: string;
  description: string;
  leaderId: string;
  leaderUsername: string;
  memberCount: number;
  createdAt: number | null;
}

export interface TeamMember {
  userId: string;
  username: string;
  role: 'leader' | 'member';
  joinedAt: number | null;
}

export interface TeamDetail {
  team: TeamSummary;
  members: TeamMember[];
  isMember: boolean;
}

function normalizeTeam(raw: unknown): TeamSummary {
  const t = asObj(raw);
  return {
    id: str(t, 'id', 'teamId', 'team_id'),
    slug: str(t, 'slug'),
    name: str(t, 'name') || str(t, 'slug'),
    description: str(t, 'description'),
    leaderId: str(t, 'leaderId', 'leader_id'),
    leaderUsername: str(t, 'leaderUsername', 'leader_username', 'leader'),
    memberCount: num(t, 0, 'memberCount', 'member_count', 'nbMembers'),
    createdAt: timestamp(t, 'createdAt', 'created_at'),
  };
}

function normalizeMember(raw: unknown): TeamMember {
  const m = asObj(raw);
  return {
    userId: str(m, 'userId', 'user_id', 'id'),
    username: str(m, 'username', 'name'),
    role: str(m, 'role') === 'leader' ? 'leader' : 'member',
    joinedAt: timestamp(m, 'joinedAt', 'joined_at'),
  };
}

export function normalizeTeamDetail(payload: unknown, currentUserId?: string | null): TeamDetail {
  const root = asObj(payload);
  const teamRaw = asObj(pick(root, 'team') ?? root);
  const team = normalizeTeam(teamRaw);
  const members = arr(pick(root, 'members') ?? pick(teamRaw, 'members')).map(normalizeMember);
  if (!team.leaderUsername) {
    const leader = members.find((m) => m.role === 'leader');
    if (leader) team.leaderUsername = leader.username;
  }
  if (members.length > team.memberCount) team.memberCount = members.length;
  const explicit = pick(root, 'isMember', 'is_member', 'myMember') ?? pick(teamRaw, 'isMember', 'is_member');
  const isMember =
    explicit !== undefined ? explicit === true : Boolean(currentUserId && members.some((m) => m.userId === currentUserId));
  return { team, members, isMember };
}

export async function listTeams(q = '', signal?: AbortSignal): Promise<TeamSummary[]> {
  const suffix = q ? `?q=${encodeURIComponent(q)}` : '';
  const data = await requestJson(`/teams${suffix}`, { signal });
  return arr(pick(data, 'teams', 'items')).map(normalizeTeam).filter((t) => t.slug);
}

export async function createTeam(body: { name: string; slug: string; description: string }): Promise<TeamDetail> {
  return normalizeTeamDetail(await requestJson('/teams', { method: 'POST', body }));
}

export async function getTeam(slug: string, currentUserId?: string | null, signal?: AbortSignal): Promise<TeamDetail> {
  return normalizeTeamDetail(await requestJson(`/teams/${encodeURIComponent(slug)}`, { signal }), currentUserId);
}

export async function joinTeam(slug: string): Promise<void> {
  await requestJson(`/teams/${encodeURIComponent(slug)}/join`, { method: 'POST' });
}

export async function leaveTeam(slug: string): Promise<void> {
  await requestJson(`/teams/${encodeURIComponent(slug)}/leave`, { method: 'POST' });
}

export const TEAM_SLUG_RE = /^[a-z0-9-]{3,32}$/;

export function slugify(name: string): string {
  return name
    .toLowerCase()
    .normalize('NFKD')
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 32);
}

/* ------------------------------------------------------------------ */
/* Simuls                                                              */
/* ------------------------------------------------------------------ */

export const COMMUNITY_VARIANTS = [
  { id: 'standard', label: 'Standard' },
  { id: 'chess960', label: 'Chess960' },
  { id: 'threeCheck', label: 'Three-check' },
  { id: 'kingOfTheHill', label: 'King of the Hill' },
  { id: 'crazyhouse', label: 'Crazyhouse' },
  { id: 'antichess', label: 'Antichess' },
  { id: 'losers', label: 'Losers' },
] as const;

export function variantLabel(id: string): string {
  return COMMUNITY_VARIANTS.find((v) => v.id === id)?.label ?? (id || 'Standard');
}

export interface SimulTimeControl {
  kind: string;
  baseSeconds: number;
  incrementSeconds: number;
}

export type SimulPhase = 'open' | 'live' | 'finished';

export interface SimulSummary {
  id: string;
  name: string;
  hostId: string;
  hostUsername: string;
  variant: string;
  timeControl: SimulTimeControl;
  clockExtraMinutes: number;
  status: SimulPhase;
  applicantCount: number;
  createdAt: number | null;
}

export interface SimulApplicant {
  userId: string;
  username: string;
  rating: number | null;
  status: 'pending' | 'accepted' | 'rejected';
  matchId: string | null;
}

export interface SimulDetail {
  simul: SimulSummary;
  applicants: SimulApplicant[];
  isHost: boolean | null;
}

export function classifyTimeKind(baseSeconds: number, incrementSeconds: number): string {
  if (baseSeconds <= 0) return 'unlimited';
  const est = baseSeconds + 40 * Math.max(0, incrementSeconds);
  if (est < 180) return 'bullet';
  if (est < 480) return 'blitz';
  if (est < 1500) return 'rapid';
  return 'classical';
}

export function formatClock(tc: SimulTimeControl): string {
  if (!tc || tc.baseSeconds <= 0) return '∞';
  const mins = tc.baseSeconds / 60;
  const minStr = Number.isInteger(mins) ? String(mins) : mins.toFixed(1).replace(/\.0$/, '');
  return `${minStr}+${tc.incrementSeconds}`;
}

function normalizeSimulPhase(v: string): SimulPhase {
  const s = v.toLowerCase();
  if (s === 'started' || s === 'live' || s === 'playing' || s === 'running') return 'live';
  if (s === 'finished' || s === 'ended' || s === 'done' || s === 'closed') return 'finished';
  return 'open';
}

function normalizeTimeControl(raw: unknown): SimulTimeControl {
  const tc = asObj(raw);
  const baseSeconds = num(tc, 0, 'baseSeconds', 'base_seconds', 'limit');
  const incrementSeconds = num(tc, 0, 'incrementSeconds', 'increment_seconds', 'increment');
  return { kind: str(tc, 'kind') || classifyTimeKind(baseSeconds, incrementSeconds), baseSeconds, incrementSeconds };
}

function normalizeSimul(raw: unknown): SimulSummary {
  const s = asObj(raw);
  const applicants = arr(pick(s, 'applicants'));
  return {
    id: str(s, 'id', 'simulId', 'simul_id'),
    name: str(s, 'name') || 'Simul',
    hostId: str(s, 'hostId', 'host_id'),
    hostUsername: str(s, 'hostUsername', 'host_username', 'host'),
    variant: str(s, 'variant') || 'standard',
    timeControl: normalizeTimeControl(pick(s, 'timeControl', 'time_control', 'timeControlJson', 'time_control_json')),
    clockExtraMinutes: num(s, 0, 'clockExtraMinutes', 'clock_extra_minutes'),
    status: normalizeSimulPhase(str(s, 'status')),
    applicantCount: num(s, applicants.length, 'applicantCount', 'applicant_count', 'nbApplicants'),
    createdAt: timestamp(s, 'createdAt', 'created_at'),
  };
}

function normalizeApplicant(raw: unknown): SimulApplicant {
  const a = asObj(raw);
  const status = str(a, 'status');
  return {
    userId: str(a, 'userId', 'user_id', 'id'),
    username: str(a, 'username', 'name'),
    rating: numOrNull(a, 'rating'),
    status: status === 'accepted' || status === 'rejected' ? status : 'pending',
    matchId: strOrNull(a, 'matchId', 'match_id'),
  };
}

export function normalizeSimulDetail(payload: unknown): SimulDetail {
  const root = asObj(payload);
  const simulRaw = asObj(pick(root, 'simul') ?? root);
  const simul = normalizeSimul(simulRaw);
  const applicants = arr(pick(root, 'applicants') ?? pick(simulRaw, 'applicants')).map(normalizeApplicant);
  if (applicants.length > simul.applicantCount) simul.applicantCount = applicants.length;
  const hostFlag = pick(root, 'isHost', 'is_host');
  return { simul, applicants, isHost: hostFlag === undefined ? null : hostFlag === true };
}

export async function listSimuls(status = '', signal?: AbortSignal): Promise<SimulSummary[]> {
  const suffix = status ? `?status=${encodeURIComponent(status)}` : '';
  const data = await requestJson(`/simuls${suffix}`, { signal });
  return arr(pick(data, 'simuls', 'items')).map(normalizeSimul).filter((s) => s.id);
}

export async function createSimul(body: {
  name: string;
  variant: string;
  timeControl: SimulTimeControl;
  clockExtraMinutes: number;
}): Promise<SimulDetail> {
  return normalizeSimulDetail(await requestJson('/simuls', { method: 'POST', body }));
}

export async function getSimul(id: string, signal?: AbortSignal): Promise<SimulDetail> {
  return normalizeSimulDetail(await requestJson(`/simuls/${encodeURIComponent(id)}`, { signal }));
}

export async function joinSimul(id: string): Promise<void> {
  await requestJson(`/simuls/${encodeURIComponent(id)}/join`, { method: 'POST' });
}

export async function acceptSimulApplicant(id: string, userId: string): Promise<void> {
  await requestJson(`/simuls/${encodeURIComponent(id)}/accept/${encodeURIComponent(userId)}`, { method: 'POST' });
}

export async function startSimul(id: string): Promise<void> {
  await requestJson(`/simuls/${encodeURIComponent(id)}/start`, { method: 'POST' });
}

/* ------------------------------------------------------------------ */
/* Broadcasts                                                          */
/* ------------------------------------------------------------------ */

export interface BroadcastGame {
  index: number;
  white: string;
  black: string;
  result: string;
  eco: string;
  event: string;
  round: string;
  initialFen: string;
  fen: string;
  moves: string[];
  pgn: string;
}

export interface BroadcastSummary {
  id: string;
  name: string;
  description: string;
  ownerId: string;
  ownerUsername: string;
  status: 'live' | 'finished';
  gameCount: number;
  createdAt: number | null;
  updatedAt: number | null;
}

export interface BroadcastDetail extends BroadcastSummary {
  pgn: string;
  games: BroadcastGame[];
  isOwner: boolean | null;
}

function normalizeBroadcastStatus(v: string): 'live' | 'finished' {
  const s = v.toLowerCase();
  return s === 'finished' || s === 'ended' || s === 'closed' ? 'finished' : 'live';
}

function normalizeMovesList(raw: unknown): string[] {
  if (Array.isArray(raw)) {
    return raw
      .map((m) => (typeof m === 'string' ? m : str(asObj(m), 'san', 'move')))
      .filter((m) => Boolean(m));
  }
  if (typeof raw === 'string') {
    return raw
      .replace(/\{[^}]*\}/g, ' ')
      .split(/\s+/)
      .filter((t) => t && !/^\d+\.+$/.test(t) && !/^(1-0|0-1|1\/2-1\/2|\*)$/.test(t) && !t.startsWith('$'))
      .map((t) => t.replace(/^\d+\.+/, ''))
      .filter(Boolean);
  }
  return [];
}

function normalizeBroadcastGame(raw: unknown, idx: number): BroadcastGame {
  const g = asObj(raw);
  const tags = asObj(pick(g, 'tags', 'headers'));
  const tag = (...keys: string[]) => str(g, ...keys) || str(tags, ...keys.map((k) => k.charAt(0).toUpperCase() + k.slice(1)));
  return {
    index: num(g, idx, 'index'),
    white: tag('white') || '?',
    black: tag('black') || '?',
    result: tag('result') || '*',
    eco: tag('eco') || str(tags, 'ECO'),
    event: tag('event'),
    round: tag('round'),
    initialFen: str(g, 'initialFen', 'initial_fen') || str(tags, 'FEN'),
    fen: str(g, 'fen', 'currentFen', 'current_fen'),
    moves: normalizeMovesList(pick(g, 'moves', 'sanMoves', 'san_moves')),
    pgn: str(g, 'pgn'),
  };
}

function normalizeBroadcastSummary(raw: unknown): BroadcastSummary {
  const b = asObj(raw);
  const games = arr(pick(b, 'games'));
  return {
    id: str(b, 'id', 'broadcastId', 'broadcast_id'),
    name: str(b, 'name') || 'Broadcast',
    description: str(b, 'description'),
    ownerId: str(b, 'ownerId', 'owner_id'),
    ownerUsername: str(b, 'ownerUsername', 'owner_username', 'owner'),
    status: normalizeBroadcastStatus(str(b, 'status')),
    gameCount: num(b, games.length, 'gameCount', 'game_count', 'nbGames'),
    createdAt: timestamp(b, 'createdAt', 'created_at'),
    updatedAt: timestamp(b, 'updatedAt', 'updated_at'),
  };
}

export function normalizeBroadcastDetail(payload: unknown): BroadcastDetail {
  const root = asObj(payload);
  const b = asObj(pick(root, 'broadcast') ?? root);
  const summary = normalizeBroadcastSummary(b);
  const games = arr(pick(b, 'games', 'gamesJson', 'games_json') ?? pick(root, 'games')).map(normalizeBroadcastGame);
  const ownerFlag = pick(root, 'isOwner', 'is_owner') ?? pick(b, 'isOwner', 'is_owner');
  return {
    ...summary,
    gameCount: Math.max(summary.gameCount, games.length),
    pgn: str(b, 'pgn'),
    games,
    isOwner: ownerFlag === undefined ? null : ownerFlag === true,
  };
}

export async function listBroadcasts(status = '', signal?: AbortSignal): Promise<BroadcastSummary[]> {
  const suffix = status ? `?status=${encodeURIComponent(status)}` : '';
  const data = await requestJson(`/broadcasts${suffix}`, { signal });
  return arr(pick(data, 'broadcasts', 'items')).map(normalizeBroadcastSummary).filter((b) => b.id);
}

export async function createBroadcast(body: { name: string; description: string }): Promise<BroadcastDetail> {
  return normalizeBroadcastDetail(await requestJson('/broadcasts', { method: 'POST', body }));
}

export async function getBroadcast(id: string, signal?: AbortSignal): Promise<BroadcastDetail> {
  return normalizeBroadcastDetail(await requestJson(`/broadcasts/${encodeURIComponent(id)}`, { signal }));
}

export async function pushBroadcastPgn(id: string, pgn: string, status?: 'live' | 'finished'): Promise<void> {
  await requestJson(`/broadcasts/${encodeURIComponent(id)}/pgn`, {
    method: 'PUT',
    body: status ? { pgn, status } : { pgn },
  });
}

/* ------------------------------------------------------------------ */
/* Moderation                                                          */
/* ------------------------------------------------------------------ */

export type TriageVerdict = 'review_high_engine' | 'sandbagging' | 'review_low' | 'likely_clean';
export type ModDecision = 'dismiss' | 'warn' | 'mark_fair_play';

export const TRIAGE_PRIORITY: Record<TriageVerdict, number> = {
  review_high_engine: 0,
  sandbagging: 1,
  review_low: 2,
  likely_clean: 3,
};

export const TRIAGE_LABEL: Record<TriageVerdict, string> = {
  review_high_engine: 'High: engine review',
  sandbagging: 'Sandbagging',
  review_low: 'Low: review',
  likely_clean: 'Likely clean',
};

export interface ModReportStats {
  acpl: number | null;
  accuracy: number | null;
  instantMoves: number | null;
  blurCount: number | null;
  moveTimeStdMs: number | null;
  movesCount: number | null;
}

export interface ModReport {
  id: string;
  reporterUsername: string;
  targetUserId: string;
  targetUsername: string;
  matchId: string | null;
  category: string;
  note: string;
  status: 'open' | 'resolved';
  verdict: TriageVerdict;
  confidence: number | null;
  source: string;
  reasons: string[];
  stats: ModReportStats;
  decision: string | null;
  moderatorNote: string;
  createdAt: number | null;
  resolvedAt: number | null;
}

function normalizeVerdict(v: string): TriageVerdict {
  return v in TRIAGE_PRIORITY ? (v as TriageVerdict) : 'review_low';
}

export function normalizeModReport(raw: unknown): ModReport {
  const r = asObj(raw);
  const triage = asObj(pick(r, 'triage'));
  const statsRaw = asObj(pick(r, 'stats', 'statsJson', 'stats_json'));
  const reasonsRaw = pick(triage, 'reasons') ?? pick(r, 'triageReasons', 'triage_reasons', 'triageReasonsJson', 'triage_reasons_json');
  let confidence = numOrNull(triage, 'confidence') ?? numOrNull(r, 'triageConfidence', 'triage_confidence');
  if (confidence !== null && confidence > 1) confidence = confidence / 100;
  return {
    id: str(r, 'id', 'reportId', 'report_id'),
    reporterUsername: str(r, 'reporterUsername', 'reporter_username'),
    targetUserId: str(r, 'targetUserId', 'target_user_id'),
    targetUsername: str(r, 'targetUsername', 'target_username'),
    matchId: strOrNull(r, 'matchId', 'match_id'),
    category: str(r, 'category') || 'cheat',
    note: str(r, 'note'),
    status: str(r, 'status') === 'resolved' ? 'resolved' : 'open',
    verdict: normalizeVerdict(str(triage, 'verdict', 'choice') || str(r, 'triageVerdict', 'triage_verdict', 'verdict')),
    confidence,
    source: str(triage, 'source') || str(r, 'triageSource', 'triage_source') || 'fallback',
    reasons: arr(reasonsRaw).map((x) => String(x)).filter(Boolean),
    stats: {
      acpl: numOrNull(statsRaw, 'acpl'),
      accuracy: numOrNull(statsRaw, 'accuracy'),
      instantMoves: numOrNull(statsRaw, 'instantMoves', 'instant_moves'),
      blurCount: numOrNull(statsRaw, 'blurCount', 'blur_count'),
      moveTimeStdMs: numOrNull(statsRaw, 'moveTimeStdMs', 'move_time_std_ms'),
      movesCount: numOrNull(statsRaw, 'movesCount', 'moves_count'),
    },
    decision: strOrNull(r, 'decision'),
    moderatorNote: str(r, 'moderatorNote', 'moderator_note'),
    createdAt: timestamp(r, 'createdAt', 'created_at'),
    resolvedAt: timestamp(r, 'resolvedAt', 'resolved_at'),
  };
}

/** Stable priority sort: severity first, then newest first. */
export function sortReportsByPriority(reports: ModReport[]): ModReport[] {
  return [...reports].sort((a, b) => {
    const p = TRIAGE_PRIORITY[a.verdict] - TRIAGE_PRIORITY[b.verdict];
    if (p !== 0) return p;
    return (b.createdAt ?? 0) - (a.createdAt ?? 0);
  });
}

export async function getModQueue(status: 'open' | 'resolved' | 'all' = 'open', signal?: AbortSignal): Promise<ModReport[]> {
  const data = await requestJson(`/mod/queue?status=${encodeURIComponent(status)}`, { signal });
  return sortReportsByPriority(arr(pick(data, 'reports', 'items')).map(normalizeModReport).filter((r) => r.id));
}

export async function resolveModReport(id: string, decision: ModDecision, note?: string): Promise<ModReport | null> {
  const data = await requestJson(`/mod/reports/${encodeURIComponent(id)}/resolve`, {
    method: 'POST',
    body: note ? { decision, note } : { decision },
  });
  const report = pick(data, 'report');
  return report ? normalizeModReport(report) : null;
}

export function isModerator(user: CommunityUser | null | undefined): boolean {
  return Boolean(user && (user.title || '').toUpperCase() === 'MOD');
}
