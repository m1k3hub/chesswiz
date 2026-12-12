import { useCallback, useEffect, useRef, useState } from 'react';
import ChessBoard, { type ChessBoardHandle } from '@/features/board/ChessBoard';
import { createApiClient } from '@/api/client';
import { useWorkspaceStore } from '@/state/workspace';
import { getSharedPlaySocket } from './playSocket';
import { isLocalPlayer } from './playIdentity';
import { formatTimeControlLabel, getProfileUsername, navigateToRoute } from './playRouting';
import type { PlayRatingChange, PlayUser } from '@/types';
import ClockWidget from './ClockWidget';
import MatchControls from './MatchControls';
import MatchChat from './MatchChat';
import GameReviewPanel from './GameReviewPanel';

const api = createApiClient();

export interface PlayBoardPanelProps {
  isSpectator?: boolean;
}

const UCI_MOVE_RE = /^[a-h][1-8][a-h][1-8][qrbn]?$/i;

function formatPerfName(perf: string): string {
  if (!perf) return 'Rating';
  if (perf === 'chess960') return 'Chess960';
  return perf.charAt(0).toUpperCase() + perf.slice(1);
}

function formatDeltaText(delta: number): string {
  return delta >= 0 ? `+${delta}` : String(delta);
}

function deltaClass(delta: number): string {
  return delta > 0 ? 'delta-pos' : delta < 0 ? 'delta-neg' : 'delta-zero';
}

function renderPlayerName(player: PlayUser) {
  const handle = getProfileUsername(player);
  if (!handle) {
    return <span>{player.name}</span>;
  }
  return (
    <button
      type="button"
      className="player-profile-link"
      onClick={() => navigateToRoute({ kind: 'profile', username: handle })}
    >
      {player.name}
    </button>
  );
}

function renderRatingBadge(rc: PlayRatingChange | undefined, labelPrefix?: string) {
  if (!rc) return null;
  const text = `${formatPerfName(rc.perf)} ${rc.after} (${formatDeltaText(rc.delta)})`;
  return (
    <span className={`rating-delta-badge ${deltaClass(rc.delta)}`}>
      {labelPrefix ? `${labelPrefix}: ` : ''}
      {text}
    </span>
  );
}

type ExtendedBoardHandle = ChessBoardHandle & {
  jumpToPly?: (ply: number | null) => void;
  toggleFlip?: () => void;
};

/**
 * PlayBoardPanel — the live match & spectator surface:
 * board (play mode, premoves, history browsing, review overlay, Zen mode) +
 * clocks + live spectator badge + in-game & post-game controls + live chat +
 * Post-Game Computer Analysis panel.
 */
export default function PlayBoardPanel({ isSpectator: isSpectatorProp }: PlayBoardPanelProps) {
  const boardRef = useRef<ExtendedBoardHandle>(null);
  const panelRef = useRef<HTMLDivElement>(null);
  const activeMatch = useWorkspaceStore((s) => s.activeMatch);
  const activeMatchMoves = useWorkspaceStore((s) => s.activeMatchMoves);
  const takebackVersion = useWorkspaceStore((s) => s.takebackVersion);
  const zenMode = useWorkspaceStore((s) => s.zenMode);
  const setZenMode = useWorkspaceStore((s) => s.setZenMode);
  const matchSpectators = useWorkspaceStore((s) => s.matchSpectators);
  const gameReviews = useWorkspaceStore((s) => s.gameReviews);

  const [viewPly, setViewPly] = useState<number | null>(null);
  const [chatOpen, setChatOpen] = useState(true);
  const [reviewTrigger, setReviewTrigger] = useState(0);
  const [condOpen, setCondOpen] = useState(false);
  const [conditions, setConditions] = useState<Record<string, string>>({});
  const [oppUciInput, setOppUciInput] = useState('');
  const [replyUciInput, setReplyUciInput] = useState('');
  const [condBusy, setCondBusy] = useState(false);
  const [condError, setCondError] = useState<string | null>(null);

  const submittedRef = useRef(0);
  const lastTakebackVersionRef = useRef(takebackVersion);
  const prevPlyRef = useRef(0);

  // Keep fresh references so handlePositionChange has a stable callback identity.
  const activeMatchRef = useRef(activeMatch);
  activeMatchRef.current = activeMatch;
  const movesRef = useRef(activeMatchMoves);
  movesRef.current = activeMatchMoves;

  const activeMatchId = activeMatch?.id ?? null;
  const isLocalWhite = Boolean(activeMatch && isLocalPlayer(activeMatch.white.id));
  const isLocalBlack = Boolean(activeMatch && isLocalPlayer(activeMatch.black.id));
  const isSpectator = Boolean(isSpectatorProp) || (!isLocalWhite && !isLocalBlack);
  const myColor: 'w' | 'b' = isLocalBlack ? 'b' : 'w';
  const isCorrespondence = activeMatch?.timeControl.kind === 'correspondence';
  const showConditionalPremoves = Boolean(
    activeMatch && isCorrespondence && activeMatch.status !== 'finished' && !isSpectator,
  );

  // Reset optimistic submission counter, review ply cursor & conditional premoves when match changes.
  useEffect(() => {
    submittedRef.current = 0;
    setViewPly(null);
    setConditions(activeMatchRef.current?.conditionalPremoves ?? {});
    setCondError(null);
    setOppUciInput('');
    setReplyUciInput('');
    prevPlyRef.current = activeMatchRef.current?.ply ?? 0;
  }, [activeMatchId]);

  // Hydrate private conditional premoves from GET /api/play/match/{id}/conditional-premoves
  // (GET /api/play/match/{id} intentionally omits private premoves).
  useEffect(() => {
    if (!activeMatchId || !showConditionalPremoves) return;
    if (typeof api.getConditionalPremoves !== 'function') return;
    let cancelled = false;
    api
      .getConditionalPremoves(activeMatchId)
      .then((res) => {
        if (!cancelled && res && typeof res.conditions === 'object' && res.conditions !== null) {
          setConditions({ ...res.conditions });
        }
      })
      .catch(() => {
        // Non-fatal if offline or unavailable.
      });
    return () => {
      cancelled = true;
    };
  }, [activeMatchId, showConditionalPremoves]);

  // Clear local conditional premoves whenever a move advances ply (play_service clears on every move,
  // and separate WS match.move frames increment ply by +1 each).
  const currentPly = activeMatch?.ply ?? 0;
  useEffect(() => {
    if (currentPly > prevPlyRef.current) {
      setConditions({});
    }
    prevPlyRef.current = currentPly;
  }, [currentPly]);

  // Anti-cheat v1 signal (Phase 7): report focus-out while it's the opponent's turn.
  useEffect(() => {
    if (!activeMatch || activeMatch.status !== 'playing' || isSpectator) return;
    const sideToMove = activeMatch.ply % 2 === 0 ? 'w' : 'b';
    if (sideToMove === myColor) return;
    const onBlur = () => getSharedPlaySocket().sendBlur(activeMatch.id);
    window.addEventListener('blur', onBlur);
    return () => window.removeEventListener('blur', onBlur);
  }, [activeMatch, myColor, isSpectator]);

  // Synchronize board moves with authoritative server moves (including takeback rollback!).
  useEffect(() => {
    if (!activeMatch) return;
    const board = boardRef.current;
    if (!board) return;

    const didTakeback = takebackVersion !== lastTakebackVersionRef.current;
    if (didTakeback) {
      lastTakebackVersionRef.current = takebackVersion;
      submittedRef.current = activeMatchMoves.length;
      setViewPly(null);
    }

    let boardMoves = board.getMoves().length;

    // Roll back extra moves if a server takeback reduced activeMatchMoves.
    const isOptimisticInFlight =
      !didTakeback &&
      boardMoves === activeMatchMoves.length + 1 &&
      submittedRef.current === boardMoves;

    if (!isOptimisticInFlight) {
      while (boardMoves > activeMatchMoves.length) {
        board.rollbackLastMove();
        const afterLen = board.getMoves().length;
        if (afterLen >= boardMoves) break;
        boardMoves = afterLen;
      }
      if (submittedRef.current > activeMatchMoves.length) {
        submittedRef.current = activeMatchMoves.length;
      }
    }

    // Apply ALL missing server moves in a loop (reconnect / remount / batch).
    while (boardMoves < activeMatchMoves.length) {
      const next = activeMatchMoves[boardMoves];
      if (!next) break;
      const applied = board.applyExternalMove(next.uci, next.fen, next.san);
      if (!applied) break;
      boardMoves = board.getMoves().length;
    }

    // Reconcile tail optimistic move against authoritative server FEN/SAN.
    if (boardMoves > 0 && boardMoves === activeMatchMoves.length) {
      const lastServer = activeMatchMoves[boardMoves - 1];
      if (lastServer?.fen && board.getCurrentFen() !== lastServer.fen) {
        board.reconcileLastMove(lastServer.uci, lastServer.fen, lastServer.san);
      }
    }
  }, [activeMatchMoves, activeMatch, takebackVersion]);

  const handlePositionChange = useCallback((_fen: string) => {
    const match = activeMatchRef.current;
    if (!match || match.status !== 'playing') return;
    if (!isLocalPlayer(match.white.id) && !isLocalPlayer(match.black.id)) return;
    const board = boardRef.current;
    if (!board) return;
    const boardMoves = board.getMoves().length;
    const storeMoves = movesRef.current.length;
    if (boardMoves === storeMoves + 1) {
      if (submittedRef.current >= boardMoves) return;
      submittedRef.current = boardMoves;
      const matchId = match.id;
      const lastMove = board.getMoves()[boardMoves - 1];
      api
        .submitMove(matchId, lastMove.uci)
        .catch((e) => {
          if (activeMatchRef.current?.id !== matchId) return;
          if (movesRef.current.length >= boardMoves) return;
          submittedRef.current = movesRef.current.length;
          const currentBoard = boardRef.current;
          const currentMoves = currentBoard?.getMoves() ?? [];
          if (
            currentBoard &&
            currentMoves.length === boardMoves &&
            currentMoves[currentMoves.length - 1]?.uci === lastMove.uci
          ) {
            currentBoard.rollbackLastMove();
          }
          window.ScidbWorkspace?.toast?.(
            `Move rejected: ${e instanceof Error ? e.message : String(e)}`,
            'warning',
          );
        });
    }
  }, []);

  const handleSelectPly = useCallback((ply: number) => {
    setViewPly(ply);
    boardRef.current?.jumpToPly?.(ply);
  }, []);

  const handleFlipBoard = useCallback(() => {
    if (boardRef.current?.toggleFlip) {
      boardRef.current.toggleFlip();
      return;
    }
    const flipBtn = panelRef.current?.querySelector('.scidb-controls [title="Flip board"]') as HTMLButtonElement | null;
    flipBtn?.click();
  }, []);

  const handleNewOpponent = useCallback(() => {
    const store = useWorkspaceStore.getState();
    store.setActiveMatch(null);
    store.setWatchedMatchId(null);
    setZenMode(false);
    navigateToRoute({ kind: 'play' });
  }, [setZenMode]);

  const handleRequestReview = useCallback(() => {
    setReviewTrigger((n) => n + 1);
  }, []);

  const handleAddConditionalPremove = useCallback(
    async (e: React.FormEvent) => {
      e.preventDefault();
      const match = activeMatchRef.current;
      if (!match || condBusy) return;
      const oppUci = oppUciInput.trim().toLowerCase();
      const replyUci = replyUciInput.trim().toLowerCase();
      if (!UCI_MOVE_RE.test(oppUci) || !UCI_MOVE_RE.test(replyUci)) {
        setCondError('Use UCI notation like e7e5 and g1f3.');
        return;
      }
      if (!Object.prototype.hasOwnProperty.call(conditions, oppUci) && Object.keys(conditions).length >= 12) {
        setCondError('Maximum of 12 conditional premoves reached.');
        return;
      }
      setCondBusy(true);
      setCondError(null);
      const next = { ...conditions, [oppUci]: replyUci };
      try {
        const res = await api.setConditionalPremoves(match.id, next);
        setConditions(res?.conditions ?? next);
        setOppUciInput('');
        setReplyUciInput('');
        window.ScidbWorkspace?.toast?.(`Saved conditional premove: ${oppUci} → ${replyUci}`, 'accent');
      } catch (err) {
        setCondError(err instanceof Error ? err.message : String(err));
      } finally {
        setCondBusy(false);
      }
    },
    [condBusy, conditions, oppUciInput, replyUciInput],
  );

  const handleRemoveConditionalPremove = useCallback(
    async (oppUci: string) => {
      const match = activeMatchRef.current;
      if (!match || condBusy) return;
      setCondBusy(true);
      setCondError(null);
      const next = { ...conditions };
      delete next[oppUci];
      try {
        if (Object.keys(next).length === 0) {
          await api.clearConditionalPremoves(match.id);
          setConditions({});
        } else {
          const res = await api.setConditionalPremoves(match.id, next);
          setConditions(res?.conditions ?? next);
        }
      } catch (err) {
        setCondError(err instanceof Error ? err.message : String(err));
      } finally {
        setCondBusy(false);
      }
    },
    [condBusy, conditions],
  );

  const handleClearConditionalPremoves = useCallback(async () => {
    const match = activeMatchRef.current;
    if (!match || condBusy) return;
    setCondBusy(true);
    setCondError(null);
    try {
      await api.clearConditionalPremoves(match.id);
      setConditions({});
      window.ScidbWorkspace?.toast?.('Conditional premoves cleared', 'neutral');
    } catch (err) {
      setCondError(err instanceof Error ? err.message : String(err));
    } finally {
      setCondBusy(false);
    }
  }, [condBusy]);

  if (!activeMatch) return null;
  const finished = activeMatch.status === 'finished';
  const spectatorCount = matchSpectators[activeMatch.id] ?? activeMatch.spectators ?? 0;
  const review = gameReviews[activeMatch.id];
  const reviewPlies = review?.status === 'complete' ? review.plies : undefined;

  const opponent = myColor === 'w' ? activeMatch.black : activeMatch.white;
  const selfPlayer = myColor === 'w' ? activeMatch.white : activeMatch.black;
  const selfRatingChange = myColor === 'w' ? activeMatch.ratingChanges?.white : activeMatch.ratingChanges?.black;
  const oppRatingChange = myColor === 'w' ? activeMatch.ratingChanges?.black : activeMatch.ratingChanges?.white;
  const condEntries = Object.entries(conditions);

  const resultText = (() => {
    if (!finished || !activeMatch.result) return null;
    const r = activeMatch.result;
    if (r.kind === 'mate') return `Checkmate — ${r.winner === 'w' ? 'White' : 'Black'} wins`;
    if (r.kind === 'resign') return `${r.winner === 'w' ? 'White' : 'Black'} wins by resignation`;
    if (r.kind === 'timeout') return `${r.winner === 'w' ? 'White' : 'Black'} wins on time`;
    if (r.kind === 'draw') return `Draw — ${r.reason}`;
    if (r.kind === 'aborted') return 'Game aborted';
    return 'Game finished';
  })();

  return (
    <div ref={panelRef} className={`play-board-panel ${zenMode ? 'zen' : ''}`}>
      <div className="play-board-side">
        <ChessBoard
          key={activeMatch.id}
          ref={boardRef}
          mode="play"
          myColor={myColor}
          startFen={activeMatch.startFen}
          variant={activeMatch.variant}
          readOnly={finished || isSpectator}
          syncGlobalState={false}
          onPositionChange={handlePositionChange}
          canPremove={!finished && !isSpectator}
          viewPly={viewPly}
          onViewPlyChange={setViewPly}
          reviewPlies={reviewPlies}
          zenMode={zenMode}
          onZenModeChange={setZenMode}
        />
      </div>
      <div className="play-board-aside">
        <div className="play-match-meta-bar">
          <span className="match-tc-badge">{formatTimeControlLabel(activeMatch.timeControl)}</span>
          {activeMatch.variant === 'chess960' && <span className="variant-pill">Chess960</span>}
          <span className="match-mode-pill">{activeMatch.rated ? 'Rated' : 'Casual'}</span>
          {isSpectator && <span className="spectating-pill">Spectating</span>}
          <span className="spectator-badge" title="Live spectators">
            👁 {spectatorCount}
          </span>
          {zenMode && (
            <button
              type="button"
              className="ghost-btn exit-zen-inline"
              onClick={() => setZenMode(false)}
            >
              Exit Zen
            </button>
          )}
        </div>

        <ClockWidget match={activeMatch} myColor={myColor} />

        {!zenMode && (
          <div className="play-players-card">
            <div className="play-opponent">
              <span className="play-player-name-cell">
                {myColor === 'w' ? '♚' : '♔'} {renderPlayerName(opponent)}
              </span>
              <small className="play-player-rating-cell">
                {opponent.isAi ? '🤖 AI' : ''} {oppRatingChange ? oppRatingChange.after : opponent.rating}{' '}
                {oppRatingChange && (
                  <span className={`rating-delta-inline ${deltaClass(oppRatingChange.delta)}`}>
                    ({formatDeltaText(oppRatingChange.delta)})
                  </span>
                )}{' '}
                ({activeMatch.timeControl.kind})
              </small>
            </div>
            <div className="play-self">
              <span className="play-player-name-cell">
                {myColor === 'w' ? '♔' : '♚'} {renderPlayerName(selfPlayer)}
              </span>
              <small className="play-player-rating-cell">
                {selfRatingChange ? selfRatingChange.after : selfPlayer.rating}{' '}
                {selfRatingChange && (
                  <span className={`rating-delta-inline ${deltaClass(selfRatingChange.delta)}`}>
                    ({formatDeltaText(selfRatingChange.delta)})
                  </span>
                )}
              </small>
            </div>
          </div>
        )}

        {finished && resultText && <div className="play-result">{resultText}</div>}

        {finished && (selfRatingChange || oppRatingChange) && (
          <div className="play-rating-delta-bar" aria-label="Rating changes">
            {!isSpectator
              ? renderRatingBadge(selfRatingChange)
              : (
                <>
                  {renderRatingBadge(activeMatch.ratingChanges?.white, activeMatch.white.name)}
                  {renderRatingBadge(activeMatch.ratingChanges?.black, activeMatch.black.name)}
                </>
              )}
          </div>
        )}

        {showConditionalPremoves && !zenMode && (
          <div className="conditional-premoves-drawer">
            <button
              type="button"
              className="cond-drawer-toggle"
              aria-expanded={condOpen}
              onClick={() => setCondOpen((o) => !o)}
            >
              <span>Conditional Premoves ({condEntries.length})</span>
              <span aria-hidden="true">{condOpen ? '▾' : '▸'}</span>
            </button>
            {condOpen && (
              <div className="cond-drawer-body">
                <form
                  className="cond-premove-form"
                  onSubmit={(e) => void handleAddConditionalPremove(e)}
                >
                  <input
                    type="text"
                    className="cond-uci-input"
                    aria-label="Expected opponent UCI move"
                    placeholder="If opp (e.g. e7e5)"
                    value={oppUciInput}
                    onChange={(e) => setOppUciInput(e.target.value)}
                    maxLength={5}
                  />
                  <span className="cond-arrow" aria-hidden="true">→</span>
                  <input
                    type="text"
                    className="cond-uci-input"
                    aria-label="Planned reply UCI move"
                    placeholder="I play (e.g. g1f3)"
                    value={replyUciInput}
                    onChange={(e) => setReplyUciInput(e.target.value)}
                    maxLength={5}
                  />
                  <button type="submit" className="small-btn" disabled={condBusy}>
                    Add
                  </button>
                </form>
                {condError && (
                  <div className="play-inline-error" role="alert">
                    {condError}
                  </div>
                )}
                {condEntries.length === 0 ? (
                  <p className="cond-empty-note">
                    No conditional premoves set. Queue automatic replies while waiting for your opponent.
                  </p>
                ) : (
                  <>
                    <ul className="cond-premove-list">
                      {condEntries.map(([oppUci, replyUci]) => (
                        <li key={oppUci} className="cond-premove-item">
                          <span>
                            If <code>{oppUci}</code> → play <code>{replyUci}</code>
                          </span>
                          <button
                            type="button"
                            className="ghost-btn small-action"
                            disabled={condBusy}
                            onClick={() => void handleRemoveConditionalPremove(oppUci)}
                          >
                            Remove
                          </button>
                        </li>
                      ))}
                    </ul>
                    <button
                      type="button"
                      className="ghost-btn small-action cond-clear-btn"
                      disabled={condBusy}
                      onClick={() => void handleClearConditionalPremoves()}
                    >
                      Clear all
                    </button>
                  </>
                )}
              </div>
            )}
          </div>
        )}

        <MatchControls
          match={activeMatch}
          isSpectator={isSpectator}
          onFlipBoard={handleFlipBoard}
          onNewOpponent={handleNewOpponent}
          onRequestReview={finished ? handleRequestReview : undefined}
          zenMode={zenMode}
          onToggleZen={() => setZenMode(!zenMode)}
          chatOpen={chatOpen && !zenMode}
          onToggleChat={() => setChatOpen((o) => !o)}
        />

        {!zenMode && (
          <MatchChat
            matchId={activeMatch.id}
            canSend={!isSpectator}
            open={chatOpen}
            onToggle={() => setChatOpen((o) => !o)}
          />
        )}

        {finished && (
          <GameReviewPanel
            match={activeMatch}
            moves={activeMatchMoves}
            viewPly={viewPly}
            onSelectPly={handleSelectPly}
            autoTriggerSignal={reviewTrigger}
          />
        )}
      </div>
    </div>
  );
}
