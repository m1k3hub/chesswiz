import { ApiError, getApiBaseUrl } from '@/api/client';
import { getCsrfToken } from '@/features/play/playIdentity';
import type {
  TournamentCreatePayload,
  TournamentDetailResponse,
  TournamentStatus,
  TournamentSummary,
  TournamentSystem,
} from '@/types';

const MUTATING_METHODS = new Set(['POST', 'PUT', 'PATCH', 'DELETE']);

async function parseError(res: Response): Promise<ApiError> {
  const fallback = `Tournament API ${res.status}`;
  let text = '';
  try {
    text = await res.text();
  } catch {
    return new ApiError(res.status, fallback);
  }
  if (!text) return new ApiError(res.status, fallback);
  try {
    const parsed = JSON.parse(text) as Record<string, unknown>;
    const detail = parsed?.detail ?? parsed?.error ?? parsed?.message;
    if (typeof detail === 'string' && detail.trim()) {
      return new ApiError(res.status, detail.trim(), { detail });
    }
    if (detail && typeof detail === 'object') {
      const obj = detail as Record<string, unknown>;
      const code = typeof obj.code === 'string' ? obj.code : undefined;
      const msg = typeof obj.message === 'string' && obj.message.trim() ? obj.message.trim() : fallback;
      return new ApiError(res.status, msg, { code, detail });
    }
  } catch {
    const trimmed = text.trim();
    if (trimmed && trimmed.length <= 240 && !trimmed.startsWith('<')) {
      return new ApiError(res.status, trimmed, { detail: trimmed });
    }
  }
  return new ApiError(res.status, fallback);
}

async function request<T>(path: string, init: RequestInit = {}): Promise<T> {
  const method = (init.method || 'GET').toUpperCase();
  const csrf = MUTATING_METHODS.has(method) ? getCsrfToken() : null;
  const headers: Record<string, string> = {
    Accept: 'application/json',
    ...(csrf ? { 'X-CW-CSRF': csrf } : {}),
    ...(init.body !== undefined && init.body !== null ? { 'Content-Type': 'application/json' } : {}),
  };

  const res = await fetch(`${getApiBaseUrl()}${path}`, {
    ...init,
    method,
    credentials: 'include',
    headers,
  });

  if (!res.ok) {
    throw await parseError(res);
  }
  if (res.status === 204) return null as T;
  return res.json() as Promise<T>;
}

export interface ListTournamentsParams {
  status?: TournamentStatus | '' | 'all';
  system?: TournamentSystem | '' | 'all';
}

export async function listTournaments(params: ListTournamentsParams = {}): Promise<TournamentSummary[]> {
  const qs = new URLSearchParams();
  if (params.status && params.status !== 'all') qs.set('status', params.status);
  if (params.system && params.system !== 'all') qs.set('system', params.system);
  const suffix = qs.toString() ? `?${qs.toString()}` : '';
  const data = await request<{ tournaments?: TournamentSummary[] } | TournamentSummary[]>(`/tournaments${suffix}`);
  if (Array.isArray(data)) return data;
  return Array.isArray(data?.tournaments) ? data.tournaments : [];
}

export function createTournament(payload: TournamentCreatePayload): Promise<TournamentDetailResponse> {
  return request<TournamentDetailResponse>('/tournaments', {
    method: 'POST',
    body: JSON.stringify(payload),
  });
}

export function getTournament(id: string): Promise<TournamentDetailResponse> {
  return request<TournamentDetailResponse>(`/tournaments/${encodeURIComponent(id)}`);
}

export function joinTournament(id: string): Promise<TournamentDetailResponse> {
  return request<TournamentDetailResponse>(`/tournaments/${encodeURIComponent(id)}/join`, {
    method: 'POST',
  });
}

export function withdrawTournament(id: string): Promise<TournamentDetailResponse> {
  return request<TournamentDetailResponse>(`/tournaments/${encodeURIComponent(id)}/withdraw`, {
    method: 'POST',
  });
}

export function startTournament(id: string): Promise<TournamentDetailResponse> {
  return request<TournamentDetailResponse>(`/tournaments/${encodeURIComponent(id)}/start`, {
    method: 'POST',
  });
}

export function nextSwissRound(id: string): Promise<TournamentDetailResponse> {
  return request<TournamentDetailResponse>(`/tournaments/${encodeURIComponent(id)}/next-round`, {
    method: 'POST',
  });
}

export function finishTournament(id: string): Promise<TournamentDetailResponse> {
  return request<TournamentDetailResponse>(`/tournaments/${encodeURIComponent(id)}/finish`, {
    method: 'POST',
  });
}
