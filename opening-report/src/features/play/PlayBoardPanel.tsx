import { useCallback, useEffect, useRef, useState } from 'react';
import ChessBoard, { type ChessBoardHandle } from '@/features/board/ChessBoard';
import { createApiClient } from '@/api/client';
import { useWorkspaceStore } from '@/state/workspace';
import { getSharedPlaySocket } from './playSocket';
import { isLocalPlayer } from './playIdentity';
import { formatTimeControlLabel, navigateToRoute } from './playRouting';
import ClockWidget from './ClockWidget';
import MatchControls from './MatchControls';
import MatchChat from './MatchChat';
import GameReviewPanel from './GameReviewPanel';

const api = createApiClient();

export interface PlayBoardPanelProps {
  isSpectator?: boolean;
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

  const submittedRef = useRef(0);
  const lastTakebackVersionRef = useRef(takebackVersion);

  // Keep fresh references so handlePositionChange has a stable callback identity.
  const activeMatchRef = useRef(activeMatch);
  activeMatchRef.current = activeMatch;
  const movesRef = useRef(activeMatchMoves);
  movesRef.current = activeMatchMoves;

  const activeMatchId = activeMatch?.id ?? null;

  // Reset optimistic submission counter & review ply cursor whenever a new match starts.
  useEffect(() => {
    submittedRef.current = 0;
    setViewPly(null);
  }, [activeMatchId]);

  const isLocalWhite = Boolean(activeMatch && isLocalPlayer(activeMatch.white.id));
  const isLocalBlack = Boolean(activeMatch && isLocalPlayer(activeMatch.black.id));
  const isSpectator = Boolean(isSpectatorProp) || (!isLocalWhite && !isLocalBlack);
  const myColor: 'w' | 'b' = isLocalBlack ? 'b' : 'w';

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

  if (!activeMatch) return null;
  const finished = activeMatch.status === 'finished';
  const spectatorCount = matchSpectators[activeMatch.id] ?? activeMatch.spectators ?? 0;
  const review = gameReviews[activeMatch.id];
  const reviewPlies = review?.status === 'complete' ? review.plies : undefined;

  const opponent = myColor === 'w' ? activeMatch.black : activeMatch.white;
  const selfPlayer = myColor === 'w' ? activeMatch.white : activeMatch.black;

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
              <span>{myColor === 'w' ? '♚' : '♔'} {opponent.name}</span>
              <small>
                {opponent.isAi ? '🤖 AI' : ''} {opponent.rating} ({activeMatch.timeControl.kind})
              </small>
            </div>
            <div className="play-self">
              <span>{myColor === 'w' ? '♔' : '♚'} {selfPlayer.name}</span>
              <small>{selfPlayer.rating}</small>
            </div>
          </div>
        )}

        {finished && resultText && <div className="play-result">{resultText}</div>}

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
