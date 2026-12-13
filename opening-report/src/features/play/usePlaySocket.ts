import { useCallback, useEffect } from 'react';
import { useWorkspaceStore } from '@/state/workspace';
import { useAuth } from '@/features/auth/AuthProvider';
import { useAccount } from '@/features/auth/AccountProvider';
import { createApiClient } from '@/api/client';
import { mockPlay } from './mockPlayBackend';
import {
  acquireSharedPlaySocket,
  closeSharedPlaySocket,
  dispatchPhase5DomEvent,
  getSharedPlaySocket,
  isPhase5SocketEvent,
} from './playSocket';
import { isLocalPlayer } from './playIdentity';
import { formatTimeControlLabel, navigateToRoute } from './playRouting';
import type { PlayChatMessage, PlayMatch, PlayMove } from '@/types';

const api = createApiClient();

function mergeMovesByPly(existing: PlayMove[], incoming: PlayMove[]): PlayMove[] {
  const byPly = new Map<number, PlayMove>();
  for (const mv of incoming) byPly.set(mv.ply, mv);
  for (const mv of existing) byPly.set(mv.ply, mv);
  return [...byPly.values()].sort((a, b) => a.ply - b.ply);
}

function resolveChatSenderName(
  match: PlayMatch | null,
  event: { from?: string; side?: 'w' | 'b'; name?: string },
): string {
  if (event.name && event.name.trim()) return event.name.trim();
  if (match) {
    if (event.side === 'w' || (event.from && event.from === match.white.id)) return match.white.name;
    if (event.side === 'b' || (event.from && event.from === match.black.id)) return match.black.name;
  }
  if (event.side === 'w') return 'White';
  if (event.side === 'b') return 'Black';
  return 'Spectator';
}

export function watchPlayMatch(matchId: string): void {
  if (!matchId) return;
  useWorkspaceStore.getState().setWatchedMatchId(matchId);
  getSharedPlaySocket().watchMatch(matchId);
}

export function unwatchPlayMatch(matchId: string): void {
  if (!matchId) return;
  const store = useWorkspaceStore.getState();
  if (store.watchedMatchId === matchId) {
    store.setWatchedMatchId(null);
  }
  getSharedPlaySocket().unwatchMatch(matchId);
}

export function watchRacer(raceId: string): void {
  if (!raceId) return;
  getSharedPlaySocket().watchRacer(raceId);
}

export function unwatchRacer(raceId: string): void {
  if (!raceId) return;
  getSharedPlaySocket().unwatchRacer(raceId);
}

/**
 * usePlaySocket — subscribes to the active PlaySocket (real ticket-auth WS or
 * in-process mock) and mirrors seeks, active match state, moves, offers,
 * takebacks, +15s clock grants, spectators, live chat, game review progress,
 * resyncs, Phase 5 Puzzle Racer / Inbox events, and connection status into the
 * workspace store and DOM custom events.
 */
export function usePlaySocket(): {
  watchMatch: (matchId: string) => void;
  unwatchMatch: (matchId: string) => void;
  watchRacer: (raceId: string) => void;
  unwatchRacer: (raceId: string) => void;
} {
  const { isAuthenticated, user } = useAuth();
  const { loading: accountLoading } = useAccount();
  const authKey = isAuthenticated ? (user?.profile?.sub || 'auth') : 'guest';

  const watchMatch = useCallback((matchId: string) => {
    watchPlayMatch(matchId);
  }, []);

  const unwatchMatch = useCallback((matchId: string) => {
    unwatchPlayMatch(matchId);
  }, []);

  const handleWatchRacer = useCallback((raceId: string) => {
    watchRacer(raceId);
  }, []);

  const handleUnwatchRacer = useCallback((raceId: string) => {
    unwatchRacer(raceId);
  }, []);

  useEffect(() => {
    if (accountLoading) return;
    let cancelled = false;
    const { socket, release } = acquireSharedPlaySocket();

    const unsubEvents = socket.subscribeAny((event) => {
      if (cancelled) return;
      if (isPhase5SocketEvent(event)) {
        // Real WS transport dispatches custom DOM events in WsPlaySocket.onmessage so
        // listeners work even when PlayCenter/usePlaySocket is not mounted. For mock
        // transport, forward them here so mock-based tests observe the same events.
        if (!socket.isRealTransport) {
          dispatchPhase5DomEvent(event);
        }
        return;
      }
      const store = useWorkspaceStore.getState();
      switch (event.type) {
        case 'seek.list': {
          const seeks = Array.isArray(event.seeks)
            ? event.seeks.filter((s) => !isLocalPlayer(s.owner?.id))
            : [];
          store.setSeeks(seeks);
          break;
        }
        case 'seek.created': {
          if (event.seek?.id && !isLocalPlayer(event.seek.owner?.id)) {
            store.upsertSeek(event.seek);
          }
          break;
        }
        case 'seek.cancelled':
          store.removeSeek(event.seekId);
          break;
        case 'tournament.paired':
        case 'match.paired': {
          const m = event.match;
          const isTournamentPairing = event.type === 'tournament.paired';
          if (m && (isLocalPlayer(m.white.id) || isLocalPlayer(m.black.id))) {
            store.setPoolSearch(null);
            store.setActiveChallenge(null);
            if (store.activeMatchId !== m.id) {
              store.setActiveMatch(m);
            } else {
              store.patchMatch(m);
            }
            if (isTournamentPairing) {
              // Arena / Swiss auto-pairing: always enter the freshly paired tournament game.
              navigateToRoute({ kind: 'game', matchId: m.id });
              window.ScidbWorkspace?.toast?.('Tournament game started — good luck!', 'accent');
            } else if (store.activePlayMode === 'play') {
              navigateToRoute({ kind: 'game', matchId: m.id });
            }
            const targetMatchId = m.id;
            api.getMatchMoves(targetMatchId).then((moves) => {
              if (cancelled || !Array.isArray(moves) || moves.length === 0) return;
              const current = useWorkspaceStore.getState();
              if (current.activeMatchId !== targetMatchId) return;
              current.setActiveMatchMoves(mergeMovesByPly(current.activeMatchMoves, moves));
            }).catch(() => {});
          }
          break;
        }
        case 'match.resync': {
          const m = event.match;
          const isParticipant = Boolean(m && (isLocalPlayer(m.white.id) || isLocalPlayer(m.black.id)));
          const isWatched = Boolean(m && (store.watchedMatchId === m.id || store.activeMatchId === m.id));
          if (m && (isParticipant || isWatched)) {
            const moves = Array.isArray(event.moves)
              ? [...event.moves].sort((a, b) => a.ply - b.ply)
              : [];
            const matchWithSpecs = typeof event.spectators === 'number'
              ? { ...m, spectators: event.spectators }
              : m;
            if (store.activeMatchId !== m.id) {
              store.setActiveMatch(matchWithSpecs);
            } else {
              store.patchMatch(matchWithSpecs);
            }
            store.setActiveMatchMoves(moves);
            if (typeof event.spectators === 'number') {
              store.setMatchSpectators(m.id, event.spectators);
            }
          }
          break;
        }
        case 'match.move': {
          const current = useWorkspaceStore.getState();
          if (event.matchId === current.activeMatchId) {
            const alreadyPresent = current.activeMatchMoves.some((m) => m.ply === event.move.ply);
            if (!alreadyPresent) {
              current.appendActiveMatchMove(event.move);
            }
            const totalMoves = useWorkspaceStore.getState().activeMatchMoves.length;
            current.patchMatch({
              ply: Math.max(event.move.ply, totalMoves),
              clocks: event.clocks,
              clockUpdatedAt: event.clockUpdatedAt,
              takebackOfferSide: null,
              ...(event.variantState !== undefined ? { variantState: event.variantState } : {}),
            });
          }
          break;
        }
        case 'match.clock': {
          const current = useWorkspaceStore.getState();
          if (event.matchId === current.activeMatchId) {
            current.patchMatch({
              clocks: event.clocks,
              clockUpdatedAt: event.clockUpdatedAt ?? Date.now(),
            });
            if (event.addedMs && event.addedBy) {
              const recipient = event.addedBy === 'w' ? 'Black' : 'White';
              const secs = Math.round(event.addedMs / 1000);
              window.ScidbWorkspace?.toast?.(`+${secs}s added to ${recipient}'s clock`, 'accent');
            }
          }
          break;
        }
        case 'match.takeback': {
          const current = useWorkspaceStore.getState();
          if (event.matchId === current.activeMatchId && event.match) {
            const moves = Array.isArray(event.moves) ? event.moves : [];
            current.applyMatchTakeback(event.match, moves);
            window.ScidbWorkspace?.toast?.('Takeback accepted', 'accent');
          }
          break;
        }
        case 'match.spectators': {
          useWorkspaceStore.getState().setMatchSpectators(event.matchId, event.count);
          break;
        }
        case 'match.finish': {
          if (event.matchId === useWorkspaceStore.getState().activeMatchId) {
            store.patchMatch({
              status: 'finished',
              result: event.result,
              clocks: event.clocks,
              drawOfferSide: null,
              takebackOfferSide: null,
              ...(event.ratingChanges !== undefined ? { ratingChanges: event.ratingChanges } : {}),
            });
          }
          break;
        }
        case 'match.offer': {
          if (event.matchId === useWorkspaceStore.getState().activeMatchId) {
            const patch = event.offer === 'draw'
              ? { drawOfferSide: event.side }
              : event.offer === 'rematch'
                ? { rematchOfferSide: event.side }
                : event.offer === 'takeback'
                  ? { takebackOfferSide: event.side }
                  : {};
            useWorkspaceStore.getState().patchMatch(patch);
          }
          break;
        }
        case 'match.offer.response': {
          if (event.matchId === useWorkspaceStore.getState().activeMatchId) {
            if (!event.accepted) {
              const patch = event.offer === 'draw'
                ? { drawOfferSide: null }
                : event.offer === 'takeback'
                  ? { takebackOfferSide: null }
                  : { rematchOfferSide: null };
              useWorkspaceStore.getState().patchMatch(patch);
            } else if (event.offer === 'takeback') {
              useWorkspaceStore.getState().patchMatch({ takebackOfferSide: null });
            }
          }
          break;
        }
        case 'match.chat': {
          const current = useWorkspaceStore.getState();
          if (!event.text) break;
          const matchForName = current.activeMatchId === event.matchId ? current.activeMatch : null;
          const ts = event.ts ?? Date.now();
          const msg: PlayChatMessage = {
            id: `${event.matchId}-${ts}-${event.from ?? event.side ?? 'u'}-${event.text.slice(0, 16)}`,
            matchId: event.matchId,
            from: event.from,
            side: event.side,
            name: resolveChatSenderName(matchForName, event),
            text: event.text,
            ts,
          };
          current.appendMatchChat(event.matchId, msg);
          break;
        }
        case 'match.review.progress': {
          const current = useWorkspaceStore.getState();
          const prev = current.gameReviews[event.matchId];
          if (prev?.status === 'complete') break;
          current.setGameReview(event.matchId, {
            ...(prev ?? { matchId: event.matchId }),
            status: 'running',
            matchId: event.matchId,
            completed: event.completed,
            total: event.total,
          });
          break;
        }
        case 'match.review.done': {
          if (event.review) {
            useWorkspaceStore.getState().setGameReview(event.matchId, event.review);
          }
          break;
        }
        case 'challenge.received': {
          if (event.challenge?.id) {
            useWorkspaceStore.getState().upsertIncomingChallenge(event.challenge);
            const from = event.challenge.challenger?.name || 'A player';
            const tc = formatTimeControlLabel(event.challenge.timeControl);
            window.ScidbWorkspace?.toast?.(`Challenge from ${from} (${tc})`, 'accent');
          }
          break;
        }
        case 'challenge.declined': {
          if (event.challengeId) {
            const cur = useWorkspaceStore.getState();
            cur.removeIncomingChallenge(event.challengeId);
            if (cur.activeChallenge?.id === event.challengeId) {
              cur.setActiveChallenge({ ...cur.activeChallenge, status: 'declined' });
            }
            window.ScidbWorkspace?.toast?.('Challenge was declined', 'neutral');
          }
          break;
        }
        case 'match.berserk': {
          const current = useWorkspaceStore.getState();
          if (event.matchId === current.activeMatchId && (event.side === 'w' || event.side === 'b')) {
            current.patchMatch({
              ...(event.side === 'w' ? { whiteBerserk: true } : { blackBerserk: true }),
              ...(event.clocks
                ? { clocks: event.clocks, clockUpdatedAt: event.clockUpdatedAt ?? Date.now() }
                : {}),
            });
            const m = current.activeMatch;
            const who = m ? (event.side === 'w' ? m.white.name : m.black.name) : event.side === 'w' ? 'White' : 'Black';
            window.ScidbWorkspace?.toast?.(`🔥 ${who} went berserk!`, 'accent');
          }
          break;
        }
        case 'match.error': {
          window.ScidbWorkspace?.toast?.(event.message || event.code || 'Match error', 'warning');
          break;
        }
        default:
          break;
      }
    });

    const unsubStatus = socket.onStatusChange((isConnected) => {
      if (!cancelled) useWorkspaceStore.getState().setPlayConnected(isConnected);
    });

    // On the mock transport, hydrate initial open seeks synchronously.
    // On the real WS, the server pushes `seek.list` immediately on connect.
    if (!socket.isRealTransport) {
      useWorkspaceStore.getState().setSeeks(mockPlay.listSeeks());
    }

    return () => {
      cancelled = true;
      unsubStatus();
      unsubEvents();
      release();
      // If auth identity changed, ensure a fresh socket is minted for the new identity.
      if (socket.isRealTransport) {
        closeSharedPlaySocket();
      }
      useWorkspaceStore.getState().setPlayConnected(false);
    };
  }, [authKey, accountLoading]);

  return {
    watchMatch,
    unwatchMatch,
    watchRacer: handleWatchRacer,
    unwatchRacer: handleUnwatchRacer,
  };
}
