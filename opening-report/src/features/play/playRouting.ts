/**
 * playRouting — clean SPA path routing + time-control helpers for Chesswiz Play.
 *
 * Supported SPA paths:
 *   / and /play           -> Play Lobby (default landing view)
 *   /game/:id             -> Direct live match or spectator view
 *   /challenge/:id        -> Direct Friend Challenge waiting/accept page
 *   /tv                   -> Featured Live Game / Live Games directory
 *   /analysis, /workspace -> Full Analysis Board / Opening Report workspace
 *
 * Backwards compatible with legacy ?mode=play / #play and ?mode=analysis / #analysis.
 */

import type { AppRoute, PlayTimeControl, PlayTimeControlKind } from '@/types';
import { useWorkspaceStore } from '@/state/workspace';

export function parseAppRoute(
  pathname: string = typeof window !== 'undefined' ? window.location.pathname : '/',
  search: string = typeof window !== 'undefined' ? window.location.search : '',
  hash: string = typeof window !== 'undefined' ? window.location.hash : '',
): AppRoute {
  const cleanPath = (pathname || '/').replace(/\/+$/, '') || '/';
  const params = new URLSearchParams(search || '');
  const modeParam = params.get('mode');
  const cleanHash = (hash || '').toLowerCase();

  if (cleanPath === '/analysis' || cleanPath.startsWith('/analysis/') || cleanPath === '/workspace' || cleanPath.startsWith('/workspace/')) {
    return { kind: 'analysis' };
  }
  const gameMatch = cleanPath.match(/^\/game\/([^/]+)$/);
  if (gameMatch) {
    try {
      return { kind: 'game', matchId: decodeURIComponent(gameMatch[1]) };
    } catch {
      return { kind: 'game', matchId: gameMatch[1] };
    }
  }
  const challengeMatch = cleanPath.match(/^\/challenge\/([^/]+)$/);
  if (challengeMatch) {
    try {
      return { kind: 'challenge', challengeId: decodeURIComponent(challengeMatch[1]) };
    } catch {
      return { kind: 'challenge', challengeId: challengeMatch[1] };
    }
  }
  if (cleanPath === '/tv') {
    return { kind: 'tv' };
  }
  if (cleanPath === '/play') {
    return { kind: 'play' };
  }

  // Root `/` or fallback: check legacy ?mode= / #hash overrides.
  if (modeParam === 'analysis' || cleanHash === '#analysis') {
    return { kind: 'analysis' };
  }
  if (modeParam === 'play' || cleanHash === '#play') {
    return { kind: 'play' };
  }

  return { kind: 'play' };
}

export function routeToPath(route: AppRoute): string {
  switch (route.kind) {
    case 'play':
      return '/';
    case 'game':
      return `/game/${encodeURIComponent(route.matchId)}`;
    case 'challenge':
      return `/challenge/${encodeURIComponent(route.challengeId)}`;
    case 'tv':
      return '/tv';
    case 'analysis':
      return '/analysis';
  }
}

export function routesEqual(a: AppRoute, b: AppRoute): boolean {
  if (a.kind !== b.kind) return false;
  if (a.kind === 'game' && b.kind === 'game') return a.matchId === b.matchId;
  if (a.kind === 'challenge' && b.kind === 'challenge') return a.challengeId === b.challengeId;
  return true;
}

export function navigateToRoute(route: AppRoute, opts?: { replace?: boolean }): void {
  const store = useWorkspaceStore.getState();
  store.setAppRoute(route);
  if (typeof window === 'undefined' || !window.history) return;
  const targetPath = routeToPath(route);
  const currentPath = window.location.pathname || '/';
  try {
    if (opts?.replace || currentPath === targetPath) {
      window.history.replaceState({ route }, '', targetPath);
    } else {
      window.history.pushState({ route }, '', targetPath);
    }
  } catch {
    // Ignore history restrictions in non-HTTP test environments.
  }
}

export function classifyTimeControlKind(
  baseSeconds: number,
  incrementSeconds: number,
): PlayTimeControlKind {
  if (baseSeconds <= 0) return 'unlimited';
  const estimated = baseSeconds + 40 * Math.max(0, incrementSeconds);
  if (estimated < 180) return 'bullet';
  if (estimated < 480) return 'blitz';
  if (estimated < 1500) return 'rapid';
  return 'classical';
}

export function formatTimeControlShort(tc: PlayTimeControl): string {
  if (!tc || tc.baseSeconds <= 0) return '∞';
  const mins = tc.baseSeconds / 60;
  const minStr = Number.isInteger(mins) ? String(mins) : mins.toFixed(1).replace(/\.0$/, '');
  return `${minStr}+${tc.incrementSeconds}`;
}

export function formatTimeControlLabel(tc: PlayTimeControl): string {
  if (!tc || tc.baseSeconds <= 0) return 'Unlimited';
  const kindLabel = tc.kind.charAt(0).toUpperCase() + tc.kind.slice(1);
  return `${formatTimeControlShort(tc)} ${kindLabel}`;
}
