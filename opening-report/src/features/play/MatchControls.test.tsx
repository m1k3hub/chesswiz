import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act } from 'react';
import { createElement } from 'react';
import MatchControls from './MatchControls';
import { mockPlay, __resetMockPlay } from './mockPlayBackend';
import { __resetPlayIdentity, setAuthoritativePlayUserId } from './playIdentity';
import type { PlayMatch, PlayUser } from '@/types';

const userA: PlayUser = { id: 'userA', name: 'Alice', rating: 1500 };
const userB: PlayUser = { id: 'userB', name: 'Bob', rating: 1500 };

let currentRoot: Root | null = null;

function render(elt: ReturnType<typeof createElement>): HTMLDivElement {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  currentRoot = root;
  act(() => { root.render(elt); });
  act(() => {});
  return container;
}

async function click(container: HTMLElement, text: string) {
  const btn = Array.from(container.querySelectorAll('button')).find((b) => b.textContent === text) as HTMLButtonElement;
  expect(btn).toBeTruthy();
  await act(async () => { btn.click(); });
  // The api proxy tries HTTP (fails in jsdom) then falls back to the mock;
  // flush a few microtask ticks so the fallback resolves before asserting.
  for (let i = 0; i < 3; i++) await act(async () => {});
}

let origConfirm: typeof window.confirm;
beforeEach(() => {
  __resetMockPlay();
  __resetPlayIdentity();
  setAuthoritativePlayUserId(userA.id);
  mockPlay.__setMe(userA);
  origConfirm = window.confirm;
  window.confirm = () => true;
});
afterEach(() => {
  if (currentRoot) act(() => { currentRoot!.unmount(); });
  currentRoot = null;
  document.body.innerHTML = '';
  __resetPlayIdentity();
  window.confirm = origConfirm;
});

function setupMatch(): PlayMatch {
  mockPlay.__injectSeek({
    id: 's1', owner: userB,
    timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
    variant: 'standard', rated: false, color: 'w', ratingRange: null, createdAt: 0,
  });
  return mockPlay.acceptSeek('s1'); // me is black
}

describe('MatchControls (Phase 5)', () => {
  it('offers a draw via the API (mock backend)', async () => {
    const match = setupMatch();
    const container = render(createElement(MatchControls, { match }));
    await click(container, 'Draw');
    expect(mockPlay.getMatch(match.id)?.drawOfferSide).toBe('b');
  });

  it('shows Accept/Decline for an opponent draw offer and accepting finishes the game', async () => {
    const match = setupMatch();
    mockPlay.getMatch(match.id)!.drawOfferSide = 'w';
    const container = render(createElement(MatchControls, { match: { ...match, drawOfferSide: 'w' } }));
    expect(container.textContent).toContain('Opponent offers draw');
    await click(container, 'Accept');
    expect(mockPlay.getMatch(match.id)?.status).toBe('finished');
    expect(mockPlay.getMatch(match.id)?.result).toEqual({ kind: 'draw', reason: 'agreement' });
  });

  it('declining clears the offer', async () => {
    const match = setupMatch();
    mockPlay.getMatch(match.id)!.drawOfferSide = 'w';
    const container = render(createElement(MatchControls, { match: { ...match, drawOfferSide: 'w' } }));
    await click(container, 'Decline');
    expect(mockPlay.getMatch(match.id)?.drawOfferSide).toBeNull();
    expect(mockPlay.getMatch(match.id)?.status).toBe('playing');
  });

  it('resigns via the API', async () => {
    const match = setupMatch();
    const container = render(createElement(MatchControls, { match }));
    await click(container, 'Resign');
    expect(mockPlay.getMatch(match.id)?.status).toBe('finished');
    expect(mockPlay.getMatch(match.id)?.result).toEqual({ kind: 'resign', winner: 'w' });
  });

  it('keeps post-game Rematch, New Opponent, Computer Analysis, and Download PGN mounted when finished', async () => {
    const match = setupMatch();
    mockPlay.resign(match.id);
    const finishedMatch = { ...mockPlay.getMatch(match.id)! };
    const container = render(createElement(MatchControls, {
      match: finishedMatch,
      onRequestReview: () => {},
    }));
    expect(container.querySelector('.match-controls.post-game')).toBeTruthy();
    expect(container.textContent).toContain('Rematch');
    expect(container.textContent).toContain('New Opponent');
    expect(container.textContent).toContain('Computer Analysis');
    const pgnLink = container.querySelector('a.pgn-download-btn') as HTMLAnchorElement;
    expect(pgnLink).toBeTruthy();
    expect(pgnLink.getAttribute('href')).toContain(`/play/match/${match.id}/pgn`);

    await click(container, 'Rematch');
    expect(mockPlay.getMatch(match.id)?.rematchOfferSide).toBe('b');
  });

  it('shows Accept/Decline banner when opponent offers rematch on finished match', async () => {
    const match = setupMatch();
    mockPlay.resign(match.id);
    mockPlay.getMatch(match.id)!.rematchOfferSide = 'w';
    const container = render(createElement(MatchControls, {
      match: { ...mockPlay.getMatch(match.id)!, rematchOfferSide: 'w' },
    }));
    expect(container.textContent).toContain('Opponent offers rematch');
    await click(container, 'Decline');
    expect(mockPlay.getMatch(match.id)?.rematchOfferSide).toBeNull();
  });

  it('gives +15s to opponent clock and proposes/accepts casual takeback', async () => {
    const match = setupMatch();
    // White plays 1. e4 so ply >= 1 for takeback.
    mockPlay.__setMe(userB);
    mockPlay.submitMove(match.id, 'e2e4');
    mockPlay.__setMe(userA);
    const whiteBefore = mockPlay.getMatch(match.id)!.clocks.whiteMs;

    const container = render(createElement(MatchControls, { match: { ...mockPlay.getMatch(match.id)! } }));
    await click(container, '+15s');
    expect(mockPlay.getMatch(match.id)!.clocks.whiteMs).toBeGreaterThanOrEqual(whiteBefore + 15_000);

    await click(container, 'Takeback');
    expect(mockPlay.getMatch(match.id)?.takebackOfferSide).toBe('b');

    // Opponent (White) sees the takeback prompt and accepts -> rolls back 1 ply.
    setAuthoritativePlayUserId(userB.id);
    mockPlay.__setMe(userB);
    const oppContainer = render(createElement(MatchControls, {
      match: { ...mockPlay.getMatch(match.id)!, takebackOfferSide: 'b' },
    }));
    expect(oppContainer.textContent).toContain('Opponent offers takeback');
    await click(oppContainer, 'Accept');
    expect(mockPlay.getMatch(match.id)?.ply).toBe(0);
    expect(mockPlay.getMatchMoves(match.id)).toHaveLength(0);
  });
});