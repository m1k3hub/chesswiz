import { useState } from 'react';
import { createApiClient, getMatchPgnUrl } from '@/api/client';
import { useWorkspaceStore } from '@/state/workspace';
import type { PlayMatch } from '@/types';
import { isLocalPlayer } from './playIdentity';
import { navigateToRoute } from './playRouting';

const api = createApiClient();

/**
 * MatchControls — active in-game controls AND post-game Rematch/Analysis/PGN bar.
 *
 * In-game: Offer/Accept/Decline Takeback (casual), Give +15s (timed), Offer Draw,
 * Abort (<2 plies), Resign, Flip Board, Chat toggle, Zen Mode toggle.
 * Post-game (stays mounted when finished === true!): Rematch (offer + incoming
 * accept/decline banner, or instant swapped-color AI rematch), New Opponent,
 * Request Computer Analysis, and Download PGN.
 */
export interface MatchControlsProps {
  match: PlayMatch;
  isSpectator?: boolean;
  onFlipBoard?: () => void;
  onNewOpponent?: () => void;
  onRequestReview?: () => void;
  zenMode?: boolean;
  onToggleZen?: () => void;
  chatOpen?: boolean;
  onToggleChat?: () => void;
}

function resolveMyColor(match: PlayMatch): 'w' | 'b' {
  return isLocalPlayer(match.white.id) ? 'w' : 'b';
}

export default function MatchControls({
  match,
  isSpectator = false,
  onFlipBoard,
  onNewOpponent,
  onRequestReview,
  zenMode = false,
  onToggleZen,
  chatOpen = true,
  onToggleChat,
}: MatchControlsProps) {
  const [busy, setBusy] = useState(false);
  const toast = window.ScidbWorkspace?.toast || console.log;
  const color = resolveMyColor(match);
  const finished = match.status === 'finished';
  const opponent = color === 'w' ? match.black : match.white;
  const isAiMatch = Boolean(opponent?.isAi || match.white.isAi || match.black.isAi);
  const isTimed = match.timeControl.baseSeconds > 0;
  const canTakeback = !finished && !isSpectator && !match.rated && match.ply >= 1;
  const canAbort = !finished && !isSpectator && match.ply < 2;
  const beforeMyFirstMove = color === 'w' ? match.ply === 0 : match.ply <= 1;
  const myBerserk = color === 'w' ? Boolean(match.whiteBerserk) : Boolean(match.blackBerserk);
  const canBerserk =
    !finished &&
    !isSpectator &&
    Boolean(match.berserkable) &&
    isTimed &&
    beforeMyFirstMove &&
    !myBerserk;

  // Opponent's pending offer (the side != mine).
  const oppTakeback = !finished && match.takebackOfferSide && match.takebackOfferSide !== color ? 'takeback' : null;
  const oppDraw = !finished && match.drawOfferSide && match.drawOfferSide !== color ? 'draw' : null;
  const oppRematch = finished && match.rematchOfferSide && match.rematchOfferSide !== color ? 'rematch' : null;
  const pendingOffer = oppTakeback || oppDraw || oppRematch;

  const myDrawOffered = !finished && match.drawOfferSide === color;
  const myTakebackOffered = !finished && match.takebackOfferSide === color;
  const myRematchOffered = finished && match.rematchOfferSide === color;

  const run = async (fn: () => Promise<unknown>, msg?: string) => {
    if (busy) return;
    setBusy(true);
    try {
      await fn();
      if (msg) toast(msg, 'accent');
    } catch (e) {
      toast(`${e instanceof Error ? e.message : String(e)}`, 'warning');
    } finally {
      setBusy(false);
    }
  };

  const handleOffer = (kind: 'draw' | 'rematch' | 'takeback') => {
    const label =
      kind === 'draw'
        ? 'Draw offered'
        : kind === 'takeback'
          ? isAiMatch
            ? 'Takeback applied'
            : 'Takeback requested'
          : 'Rematch offered';
    void run(() => api.offerMatch(match.id, kind), label);
  };

  const handleRematch = () => {
    if (isAiMatch) {
      const nextColor = color === 'w' ? 'black' : 'white';
      const aiPlayer = match.white.isAi ? match.white : match.black;
      const aiLevel = aiPlayer.aiLevel ?? 3;
      void run(async () => {
        const nextMatch = await api.createAiMatch({
          level: aiLevel,
          color: nextColor,
          variant: match.variant,
          timeControl: match.timeControl,
        });
        const store = useWorkspaceStore.getState();
        store.setActiveMatch(nextMatch);
        store.setActiveMatchMoves([]);
        navigateToRoute({ kind: 'game', matchId: nextMatch.id });
      }, `Rematch vs Stockfish Level ${aiLevel}`);
      return;
    }
    handleOffer('rematch');
  };

  const handleRespond = (accept: boolean) => {
    if (!pendingOffer) return;
    void run(
      () => api.respondOffer(match.id, accept, pendingOffer),
      accept ? `${pendingOffer} accepted` : `${pendingOffer} declined`,
    );
  };

  const handleAddTime = () => {
    void run(async () => {
      const res = await api.addTime(match.id);
      if (res?.clocks) {
        useWorkspaceStore.getState().patchMatch({
          clocks: res.clocks,
          clockUpdatedAt: Date.now(),
        });
      }
    }, '+15s given to opponent');
  };

  const handleBerserk = () => {
    void run(async () => {
      const res = await api.berserkMatch(match.id);
      const patchSide = res?.side ?? color;
      useWorkspaceStore.getState().patchMatch({
        ...(res?.match ?? {}),
        ...(patchSide === 'w' ? { whiteBerserk: true } : { blackBerserk: true }),
        ...(res?.clocks ? { clocks: res.clocks, clockUpdatedAt: Date.now() } : {}),
      });
    }, '🔥 Berserk activated — half clock, +1 bonus point on win!');
  };

  const handleAbort = () => {
    if (!window.confirm('Abort this game? (only before the second move; no rated effect)')) return;
    void run(() => api.abortMatch(match.id), 'Game aborted');
  };

  const handleResign = () => {
    if (finished || busy) return;
    if (!window.confirm('Resign this game?')) return;
    void run(() => api.resignMatch(match.id), 'Resigned');
  };

  const handleNewOpponent = () => {
    if (onNewOpponent) {
      onNewOpponent();
    } else {
      const store = useWorkspaceStore.getState();
      store.setActiveMatch(null);
      store.setWatchedMatchId(null);
      navigateToRoute({ kind: 'play' });
    }
  };

  const pgnUrl = getMatchPgnUrl(match.id);

  // Spectator utility strip
  if (isSpectator) {
    return (
      <div className={`match-controls spectator-controls ${finished ? 'post-game' : ''}`}>
        <div className="match-controls-row">
          {onFlipBoard && (
            <button type="button" className="ghost-btn" onClick={onFlipBoard} title="Flip board">
              ⇅ Flip
            </button>
          )}
          {onToggleChat && (
            <button type="button" className="ghost-btn" onClick={onToggleChat}>
              {chatOpen ? 'Hide Chat' : 'Chat'}
            </button>
          )}
          {onToggleZen && (
            <button type="button" className="ghost-btn" onClick={onToggleZen}>
              {zenMode ? 'Exit Zen' : 'Zen'}
            </button>
          )}
        </div>
        {finished && (
          <div className="match-controls-row post-game-row">
            {onRequestReview && (
              <button type="button" className="primary-btn" onClick={onRequestReview}>
                Computer Analysis
              </button>
            )}
            <a
              className="ghost-btn pgn-download-btn"
              href={pgnUrl}
              download={`${match.id}.pgn`}
            >
              Download PGN
            </a>
          </div>
        )}
        <button type="button" className="ghost-btn back-lobby-btn" onClick={handleNewOpponent}>
          Back to Lobby
        </button>
      </div>
    );
  }

  // Post-game bar (FIXED: remains mounted when finished === true!)
  if (finished) {
    return (
      <div className="match-controls post-game">
        {oppRematch && (
          <div className="offer-banner rematch-banner" role="alert">
            <span className="offer-prompt">Opponent offers rematch</span>
            <div className="offer-banner-actions">
              <button
                type="button"
                className="primary-btn"
                onClick={() => handleRespond(true)}
                disabled={busy}
              >
                Accept
              </button>
              <button
                type="button"
                className="ghost-btn"
                onClick={() => handleRespond(false)}
                disabled={busy}
              >
                Decline
              </button>
            </div>
          </div>
        )}

        <div className="match-controls-row post-game-primary">
          {!oppRematch && (
            <button
              type="button"
              className="primary-btn rematch-btn"
              onClick={handleRematch}
              disabled={busy || myRematchOffered}
            >
              {myRematchOffered ? 'Rematch offered…' : 'Rematch'}
            </button>
          )}
          <button
            type="button"
            className="ghost-btn new-opponent-btn"
            onClick={handleNewOpponent}
            disabled={busy}
          >
            New Opponent
          </button>
        </div>

        <div className="match-controls-row post-game-secondary">
          {onRequestReview && (
            <button
              type="button"
              className="ghost-btn review-shortcut-btn"
              onClick={onRequestReview}
              disabled={busy}
            >
              Computer Analysis
            </button>
          )}
          <a
            className="ghost-btn pgn-download-btn"
            href={pgnUrl}
            download={`${match.id}.pgn`}
          >
            Download PGN
          </a>
        </div>

        <div className="match-controls-row utility-row">
          {onFlipBoard && (
            <button type="button" className="ghost-btn" onClick={onFlipBoard} title="Flip board">
              ⇅ Flip
            </button>
          )}
          {onToggleChat && (
            <button type="button" className="ghost-btn" onClick={onToggleChat}>
              {chatOpen ? 'Hide Chat' : 'Chat'}
            </button>
          )}
        </div>
      </div>
    );
  }

  // Active in-game controls
  return (
    <div className="match-controls in-game">
      {pendingOffer ? (
        <div className="offer-banner" role="alert">
          <span className="offer-prompt">Opponent offers {pendingOffer}</span>
          <div className="offer-banner-actions">
            <button type="button" className="primary-btn" onClick={() => handleRespond(true)} disabled={busy}>
              Accept
            </button>
            <button type="button" className="ghost-btn" onClick={() => handleRespond(false)} disabled={busy}>
              Decline
            </button>
          </div>
        </div>
      ) : (
        <>
          <div className="match-controls-row">
            {canBerserk && (
              <button
                type="button"
                className="ghost-btn berserk-btn"
                onClick={handleBerserk}
                disabled={busy}
                title="Halve your clock and drop increment for +1 bonus point on win"
              >
                ⚡ Berserk
              </button>
            )}
            {!match.rated && (
              <button
                type="button"
                className="ghost-btn takeback-btn"
                onClick={() => handleOffer('takeback')}
                disabled={busy || !canTakeback || myTakebackOffered}
                title={
                  canTakeback
                    ? isAiMatch
                      ? 'Take back your last move'
                      : 'Propose a takeback'
                    : 'Takeback available after a move is played'
                }
              >
                {myTakebackOffered ? 'Takeback…' : 'Takeback'}
              </button>
            )}
            {isTimed && (
              <button
                type="button"
                className="ghost-btn add-time-btn"
                onClick={handleAddTime}
                disabled={busy}
                title="Give +15 seconds to opponent"
              >
                +15s
              </button>
            )}
            {!isAiMatch && (
              <button
                type="button"
                className="ghost-btn"
                onClick={() => handleOffer('draw')}
                disabled={busy || myDrawOffered}
                title="Offer a draw"
              >
                {myDrawOffered ? 'Draw…' : 'Draw'}
              </button>
            )}
          </div>

          <div className="match-controls-row">
            {canAbort && (
              <button
                type="button"
                className="ghost-btn"
                onClick={handleAbort}
                disabled={busy}
                title="Abort (only before the 2nd move)"
              >
                Abort
              </button>
            )}
            <button
              type="button"
              className="ghost-btn resign-btn"
              onClick={handleResign}
              disabled={busy}
            >
              Resign
            </button>
          </div>
        </>
      )}

      <div className="match-controls-row utility-row">
        {onFlipBoard && (
          <button type="button" className="ghost-btn" onClick={onFlipBoard} title="Flip board">
            ⇅ Flip
          </button>
        )}
        {onToggleChat && (
          <button type="button" className="ghost-btn" onClick={onToggleChat}>
            {chatOpen ? 'Hide Chat' : 'Chat'}
          </button>
        )}
        {onToggleZen && (
          <button type="button" className="ghost-btn" onClick={onToggleZen}>
            {zenMode ? 'Exit Zen' : 'Zen'}
          </button>
        )}
      </div>
    </div>
  );
}
