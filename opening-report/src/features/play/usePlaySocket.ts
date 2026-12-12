import { useEffect } from 'react';
import { useWorkspaceStore } from '@/state/workspace';
import { useAuth } from '@/features/auth/AuthProvider';
import { createApiClient } from '@/api/client';
import { mockPlay } from './mockPlayBackend';
import { acquireSharedPlaySocket, closeSharedPlaySocket } from './playSocket';
import { isLocalPlayer } from './playIdentity';
import type { PlayMove } from '@/types';

const api = createApiClient();

function mergeMovesByPly(existing: PlayMove[], incoming: PlayMove[]): PlayMove[] {
  const byPly = new Map<number, PlayMove>();
  for (const mv of incoming) byPly.set(mv.ply, mv);
  for (const mv of existing) byPly.set(mv.ply, mv);
  return [...byPly.values()].sort((a, b) => a.ply - b.ply);
}

/**
 * usePlaySocket — subscribes to the active PlaySocket (real ticket-auth WS or
 * in-process mock) and mirrors seeks, active match state, moves, offers,
 * resyncs, and real connection status into the workspace store.
 */
export function usePlaySocket(): void {
  const { isAuthenticated, user } = useAuth();
  const authKey = isAuthenticated ? (user?.profile?.sub || 'auth') : 'guest';

  useEffect(() => {
    let cancelled = false;
    const { socket, release } = acquireSharedPlaySocket();

    const unsubEvents = socket.subscribe((event) => {
      if (cancelled) return;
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
        case 'match.paired': {
          const m = event.match;
          if (m && (isLocalPlayer(m.white.id) || isLocalPlayer(m.black.id))) {
            if (store.activeMatchId !== m.id) {
              store.setActiveMatch(m);
            } else {
              store.patchMatch(m);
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
          if (m && (isLocalPlayer(m.white.id) || isLocalPlayer(m.black.id))) {
            const moves = Array.isArray(event.moves)
              ? [...event.moves].sort((a, b) => a.ply - b.ply)
              : [];
            store.setActiveMatch(m);
            store.setActiveMatchMoves(moves);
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
            });
          }
          break;
        }
        case 'match.finish': {
          if (event.matchId === useWorkspaceStore.getState().activeMatchId) {
            store.patchMatch({
              status: 'finished',
              result: event.result,
              clocks: event.clocks,
              drawOfferSide: null,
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
                : {};
            useWorkspaceStore.getState().patchMatch(patch);
          }
          break;
        }
        case 'match.offer.response': {
          if (event.matchId === useWorkspaceStore.getState().activeMatchId && !event.accepted) {
            useWorkspaceStore.getState().patchMatch(
              event.offer === 'draw' ? { drawOfferSide: null } : { rematchOfferSide: null },
            );
          }
          break;
        }
        case 'match.error': {
          window.ScidbWorkspace?.toast?.(event.message || event.code || 'Match error', 'warning');
          break;
        }
        case 'match.chat':
          // Chat UI is deferred; ignored when received.
          break;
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
  }, [authKey]);
}
