import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act } from 'react';
import { createElement } from 'react';
import { usePlaySocket } from './usePlaySocket';
import { mockPlay, __resetMockPlay } from './mockPlayBackend';
import { useWorkspaceStore } from '@/state/workspace';
import type { PlaySeek, PlayUser, PlayMatch, PlayMove } from '@/types';

const userA: PlayUser = { id: 'userA', name: 'Alice', rating: 1500 };
const userB: PlayUser = { id: 'userB', name: 'Bob', rating: 1500 };

let currentRoot: Root | null = null;

function mountSocket() {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  currentRoot = root;
  act(() => {
    root.render(createElement(() => {
      usePlaySocket();
      return null;
    }));
  });
  act(() => {});
}

afterEach(() => {
  const root = currentRoot;
  if (root) act(() => { root.unmount(); });
  currentRoot = null;
  document.body.innerHTML = '';
  sessionStorage.clear();
});

function foreignSeek(id: string, owner: PlayUser, color: 'w' | 'b' = 'w'): PlaySeek {
  return {
    id, owner,
    timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
    variant: 'standard', rated: false, color, ratingRange: null, createdAt: Date.now(),
  };
}

describe('usePlaySocket (Phase 2 mock event stream)', () => {
  beforeEach(() => {
    __resetMockPlay();
    // Seed the shared session identity so the mock's local user (mockPlay.me)
    // and the real-transport isLocalPlayer()/getPlayGuestId() agree. This
    // mirrors production, where the play UI uses one identity across REST/WS.
    sessionStorage.setItem('scidb-play-guest-id', 'userA');
    mockPlay.__setMe(userA);
    useWorkspaceStore.getState().setActiveMatch(null);
    useWorkspaceStore.getState().setActiveMatchMoves([]);
    useWorkspaceStore.getState().setSeeks([]);
  });

  it('marks connected and reflects open seeks on mount', () => {
    mockPlay.__injectSeek(foreignSeek('s1', userB));
    mountSocket();
    expect(useWorkspaceStore.getState().connected).toBe(true);
    expect(useWorkspaceStore.getState().seeks.some((s) => s.id === 's1')).toBe(true);
  });

  it('sets activeMatch on match.paired for the local user', () => {
    mockPlay.__injectSeek(foreignSeek('s1', userB, 'w')); // userB white, me black
    mountSocket();
    mockPlay.acceptSeek('s1');
    const store = useWorkspaceStore.getState();
    expect(store.activeMatchId).toBeTruthy();
    expect(store.activeMatch?.white.id).toBe('userB');
    expect(store.activeMatch?.black.id).toBe('userA');
  });

  it('appends moves and patches the match on match.move for the active match', () => {
    mockPlay.__injectSeek(foreignSeek('s1', userB, 'w'));
    mountSocket();
    mockPlay.acceptSeek('s1');
    const matchId = useWorkspaceStore.getState().activeMatchId!;

    const move: PlayMove = {
      ply: 1, san: 'e4', uci: 'e2e4',
      fen: 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1',
      clockMsAfter: 178000, latencyMs: 5,
    };
    act(() => {
      mockPlay.__emit({ type: 'match.move', matchId, move, clocks: { whiteMs: 178000, blackMs: 180000 }, clockUpdatedAt: Date.now() });
    });
    act(() => {});
    const store = useWorkspaceStore.getState();
    expect(store.activeMatchMoves).toHaveLength(1);
    expect(store.activeMatchMoves[0].uci).toBe('e2e4');
    expect(store.activeMatch?.ply).toBe(1);
  });

  it('patches finish and result on match.finish', () => {
    mockPlay.__injectSeek(foreignSeek('s1', userB, 'w'));
    mountSocket();
    mockPlay.acceptSeek('s1');
    const matchId = useWorkspaceStore.getState().activeMatchId!;
    act(() => {
      mockPlay.__emit({ type: 'match.finish', matchId, result: { kind: 'resign', winner: 'b' }, clocks: { whiteMs: 120000, blackMs: 90000 } });
    });
    act(() => {});
    const store = useWorkspaceStore.getState();
    expect(store.activeMatch?.status).toBe('finished');
    expect(store.activeMatch?.result).toEqual({ kind: 'resign', winner: 'b' });
  });

  it('ignores events for matches it is not part of', () => {
    mountSocket();
    const other: PlayMatch = {
      id: 'other', variant: 'standard',
      timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
      rated: false, white: userB, black: { id: 'userC', name: 'Carol', rating: 1500 },
      startFen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
      ply: 0, status: 'playing', result: null,
      clocks: { whiteMs: 180000, blackMs: 180000 }, clockUpdatedAt: Date.now(),
      drawOfferSide: null, rematchOfferSide: null,
    };
    act(() => { mockPlay.__emit({ type: 'match.paired', match: other }); });
    act(() => {});
    expect(useWorkspaceStore.getState().activeMatchId).toBeNull();
  });

  it('handles match.resync, seek.list direct consumption, and deduplicates duplicate match.move plies', () => {
    mountSocket();
    act(() => {
      mockPlay.__emit({ type: 'seek.list', seeks: [foreignSeek('s-list-1', userB)] });
    });
    expect(useWorkspaceStore.getState().seeks.map((s) => s.id)).toEqual(['s-list-1']);

    const resyncMatch: PlayMatch = {
      id: 'm-resync', variant: 'standard',
      timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
      rated: false, white: userB, black: userA,
      startFen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
      ply: 1, status: 'playing', result: null,
      clocks: { whiteMs: 178000, blackMs: 180000 }, clockUpdatedAt: Date.now(),
      drawOfferSide: null, rematchOfferSide: null,
    };
    const move1: PlayMove = {
      ply: 1, san: 'e4', uci: 'e2e4',
      fen: 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1',
      clockMsAfter: 178000, latencyMs: 2,
    };
    act(() => {
      mockPlay.__emit({ type: 'match.resync', match: resyncMatch, moves: [move1] });
    });
    expect(useWorkspaceStore.getState().activeMatchId).toBe('m-resync');
    expect(useWorkspaceStore.getState().activeMatchMoves).toHaveLength(1);

    // Re-emitting ply 1 must not duplicate activeMatchMoves.
    act(() => {
      mockPlay.__emit({
        type: 'match.move',
        matchId: 'm-resync',
        move: move1,
        clocks: { whiteMs: 178000, blackMs: 180000 },
        clockUpdatedAt: Date.now(),
      });
    });
    expect(useWorkspaceStore.getState().activeMatchMoves).toHaveLength(1);
  });

  it('handles Phase 1 clock grants, takeback, spectators, chat, and review progress/done events', () => {
    mockPlay.__injectSeek(foreignSeek('s1', userB, 'w'));
    mountSocket();
    mockPlay.acceptSeek('s1');
    const matchId = useWorkspaceStore.getState().activeMatchId!;
    const currentMatch = useWorkspaceStore.getState().activeMatch!;

    act(() => {
      mockPlay.__emit({
        type: 'match.clock',
        matchId,
        clocks: { whiteMs: 195_000, blackMs: 180_000 },
        clockUpdatedAt: Date.now(),
        addedBy: 'b',
        addedMs: 15_000,
      });
      mockPlay.__emit({ type: 'match.spectators', matchId, count: 9 });
      mockPlay.__emit({ type: 'match.chat', matchId, from: userB.id, name: 'Bob', text: 'Good luck!', ts: 5000 });
      mockPlay.__emit({ type: 'match.review.progress', matchId, completed: 3, total: 10 });
    });

    const state = useWorkspaceStore.getState();
    expect(state.activeMatch?.clocks.whiteMs).toBe(195_000);
    expect(state.matchSpectators[matchId]).toBe(9);
    expect(state.matchChat[matchId]).toHaveLength(1);
    expect(state.matchChat[matchId][0].text).toBe('Good luck!');
    expect(state.gameReviews[matchId]).toMatchObject({ status: 'running', completed: 3, total: 10 });

    act(() => {
      mockPlay.__emit({
        type: 'match.takeback',
        matchId,
        match: { ...currentMatch, ply: 0, clocks: { whiteMs: 180_000, blackMs: 180_000 } },
        moves: [],
      });
      mockPlay.__emit({
        type: 'match.review.done',
        matchId,
        review: { status: 'complete', matchId, whiteAccuracy: 91.2, blackAccuracy: 87.5 },
      });
    });
    expect(useWorkspaceStore.getState().activeMatch?.clocks.whiteMs).toBe(180_000);
    expect(useWorkspaceStore.getState().takebackVersion).toBeGreaterThan(0);
    expect(useWorkspaceStore.getState().gameReviews[matchId]).toMatchObject({
      status: 'complete',
      whiteAccuracy: 91.2,
    });
  });

  it('handles Phase 2 challenge.received, challenge.declined, and match.finish ratingChanges', () => {
    mockPlay.__injectSeek(foreignSeek('s1', userB, 'w'));
    mountSocket();
    mockPlay.acceptSeek('s1');
    const matchId = useWorkspaceStore.getState().activeMatchId!;

    act(() => {
      mockPlay.__emit({
        type: 'challenge.received',
        challenge: {
          id: 'ch-direct-9',
          url: '/challenge/ch-direct-9',
          challenger: userB,
          targetUserId: userA.id,
          timeControl: { kind: 'blitz', baseSeconds: 300, incrementSeconds: 0 },
          variant: 'standard',
          color: 'random',
          rated: true,
          status: 'open',
          createdAt: Date.now(),
          expiresAt: Date.now() + 900_000,
        },
      });
    });
    expect(useWorkspaceStore.getState().incomingChallenges.map((c) => c.id)).toEqual(['ch-direct-9']);

    act(() => {
      mockPlay.__emit({ type: 'challenge.declined', challengeId: 'ch-direct-9' });
      mockPlay.__emit({
        type: 'match.finish',
        matchId,
        result: { kind: 'resign', winner: 'b' },
        clocks: { whiteMs: 120_000, blackMs: 130_000 },
        ratingChanges: {
          white: { perf: 'blitz', before: 1500, after: 1486, delta: -14 },
          black: { perf: 'blitz', before: 1500, after: 1514, delta: 14 },
        },
      });
    });
    expect(useWorkspaceStore.getState().incomingChallenges).toEqual([]);
    expect(useWorkspaceStore.getState().activeMatch?.ratingChanges?.black?.delta).toBe(14);
  });
});