/**
 * playIdentity — single source of truth for the local online-play identity.
 *
 * Supports both OIDC-authenticated users (keyed by server-authoritative OIDC
 * `sub`) and server-signed guest sessions (`POST /api/play/guest` returning
 * `{ guestId, guestToken, name }`, sent back via `X-Play-Guest-Token`).
 *
 * When the backend is unreachable (mock / offline dev / unit tests), falls
 * back to a session-scoped local guest id stored under `scidb-play-guest-id`
 * so the mock backend and UI still agree on the local player.
 */

import type { PlayGuestSession } from '@/types';

const GUEST_ID_KEY = 'scidb-play-guest-id';
const GUEST_TOKEN_KEY = 'scidb-play-guest-token';
const GUEST_NAME_KEY = 'scidb-play-guest-name';

let authenticatedUserId: string | null = null;
let accountUserId: string | null = null;
let authoritativeUserId: string | null = null;
let csrfTokenMem: string | null = null;
let guestMintPromise: Promise<PlayGuestSession> | null = null;

/** Read a named cookie value from document.cookie safely. */
export function readCsrfCookie(): string | null {
  if (typeof document === 'undefined' || !document.cookie) return null;
  const parts = document.cookie.split(';');
  for (const part of parts) {
    const idx = part.indexOf('=');
    if (idx === -1) continue;
    const key = part.slice(0, idx).trim();
    if (key === 'cw_csrf') {
      const raw = part.slice(idx + 1).trim();
      if (!raw) return null;
      try {
        return decodeURIComponent(raw);
      } catch {
        return raw;
      }
    }
  }
  return null;
}

/** Return the active CSRF double-submit token (prefers live cw_csrf cookie, falls back to memory). */
export function getCsrfToken(): string | null {
  const fromCookie = readCsrfCookie();
  if (fromCookie) return fromCookie;
  return csrfTokenMem && csrfTokenMem.trim() ? csrfTokenMem : null;
}

/** Record the active first-party account session (called by AccountProvider). */
export function setAccountSession(userId: string | null, csrfToken?: string | null): void {
  const normalizedId = userId && userId.trim() ? userId.trim() : null;
  accountUserId = normalizedId;
  if (csrfToken !== undefined) {
    csrfTokenMem = csrfToken && csrfToken.trim() ? csrfToken.trim() : null;
  } else if (!normalizedId) {
    csrfTokenMem = null;
  }
  // Keep authoritative play user id synchronized with account session transitions.
  authoritativeUserId = normalizedId;
}

/** Return the signed-in first-party account user id, or null when not signed in. */
export function getAccountUserId(): string | null {
  return accountUserId;
}

/** True when a first-party account cookie session is active. */
export function hasAccountSession(): boolean {
  return Boolean(accountUserId);
}

function generateFallbackGuestId(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return 'guest-' + crypto.randomUUID().replace(/-/g, '').slice(0, 12);
  }
  return 'guest-' + Math.random().toString(36).slice(2, 10);
}

function readStorage(key: string): string | null {
  if (typeof sessionStorage === 'undefined') return null;
  try {
    return sessionStorage.getItem(key);
  } catch {
    return null;
  }
}

function writeStorage(key: string, value: string | null): void {
  if (typeof sessionStorage === 'undefined') return;
  try {
    if (value === null) sessionStorage.removeItem(key);
    else sessionStorage.setItem(key, value);
  } catch {
    // Ignore storage quota/security errors.
  }
}

/** Stable local guest id for this browsing session (created lazily for mock/offline). */
export function getPlayGuestId(): string {
  if (typeof sessionStorage === 'undefined') return '';
  let id = readStorage(GUEST_ID_KEY);
  if (!id) {
    id = generateFallbackGuestId();
    writeStorage(GUEST_ID_KEY, id);
  }
  return id;
}

/** Returns the cached server-signed guest token, if present. */
export function getPlayGuestToken(): string | null {
  const token = readStorage(GUEST_TOKEN_KEY);
  return token && token.trim() ? token : null;
}

/** Returns the cached signed guest session if both guestId and guestToken exist. */
export function getStoredGuestSession(): PlayGuestSession | null {
  const guestId = readStorage(GUEST_ID_KEY);
  const guestToken = readStorage(GUEST_TOKEN_KEY);
  if (!guestId || !guestToken) return null;
  const name = readStorage(GUEST_NAME_KEY) || `Guest-${guestId.slice(-4).toUpperCase()}`;
  return { guestId, guestToken, name };
}

/** Persist or clear a server-signed guest session in sessionStorage. */
export function setStoredGuestSession(session: PlayGuestSession | null): void {
  if (!session) {
    writeStorage(GUEST_TOKEN_KEY, null);
    writeStorage(GUEST_NAME_KEY, null);
    return;
  }
  writeStorage(GUEST_ID_KEY, session.guestId);
  writeStorage(GUEST_TOKEN_KEY, session.guestToken);
  writeStorage(GUEST_NAME_KEY, session.name);
  if (!authenticatedUserId && !accountUserId) {
    authoritativeUserId = session.guestId;
  }
}

/** Invalidate a stale or rejected server-signed guest token so the next request re-mints one. */
export function clearStoredGuestToken(): void {
  const previousGuestId = readStorage(GUEST_ID_KEY);
  writeStorage(GUEST_TOKEN_KEY, null);
  writeStorage(GUEST_ID_KEY, null);
  writeStorage(GUEST_NAME_KEY, null);
  guestMintPromise = null;
  if (authoritativeUserId && authoritativeUserId === previousGuestId) {
    authoritativeUserId = null;
  }
}

/** Record the signed-in OIDC subject (called by AuthProvider on sign-in/out). */
export function setAuthenticatedUserId(userId: string | null): void {
  authenticatedUserId = userId && userId.trim() ? userId.trim() : null;
  // Clear cached authoritative id so identity transitions take effect immediately.
  authoritativeUserId = null;
}

/** Record the server-authoritative play user id (from POST /api/play/ws-ticket or GET /api/play/me). */
export function setAuthoritativePlayUserId(userId: string | null): void {
  authoritativeUserId = userId && userId.trim() ? userId.trim() : null;
}

/** Return the best known local player id (authoritative > OIDC sub > account id > session guest id). */
export function getLocalPlayUserId(): string {
  if (authoritativeUserId) return authoritativeUserId;
  if (authenticatedUserId) return authenticatedUserId;
  if (accountUserId) return accountUserId;
  return getPlayGuestId();
}

/** True when the given player id belongs to the local player (OIDC, account, or guest). */
export function isLocalPlayer(playerId: string | undefined | null): boolean {
  if (!playerId) return false;
  if (authoritativeUserId) return playerId === authoritativeUserId;
  if (authenticatedUserId) return playerId === authenticatedUserId;
  if (accountUserId) return playerId === accountUserId;
  return playerId === getPlayGuestId();
}

/**
 * Ensure a server-signed guest session exists, coalescing concurrent mints.
 * Calls `mintFn` (typically `POST /api/play/guest`) only when no signed token
 * is cached in sessionStorage.
 */
export async function ensureGuestSession(
  mintFn: () => Promise<PlayGuestSession>,
): Promise<PlayGuestSession> {
  const existing = getStoredGuestSession();
  if (existing) {
    if (!authenticatedUserId && !accountUserId) authoritativeUserId = existing.guestId;
    return existing;
  }
  if (guestMintPromise) return guestMintPromise;
  guestMintPromise = (async () => {
    try {
      const minted = await mintFn();
      if (!minted || typeof minted.guestId !== 'string' || typeof minted.guestToken !== 'string' || !minted.guestToken) {
        throw new Error('Server returned an invalid guest session');
      }
      setStoredGuestSession(minted);
      return minted;
    } finally {
      guestMintPromise = null;
    }
  })();
  return guestMintPromise;
}

/** Reset in-memory identity state (for tests). */
export function __resetPlayIdentity(): void {
  authenticatedUserId = null;
  accountUserId = null;
  authoritativeUserId = null;
  csrfTokenMem = null;
  guestMintPromise = null;
}
