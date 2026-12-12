import { useCallback, useEffect, useRef } from 'react';
import ChessBoard, { type ChessBoardHandle } from '@/features/board/ChessBoard';
import { createApiClient } from '@/api/client';
import { useWorkspaceStore } from '@/state/workspace';
import { getSharedPlaySocket } from './playSocket';
import { isLocalPlayer } from './playIdentity';
import ClockWidget from './ClockWidget';
import MatchControls from './MatchControls';

const api = createApiClient();

/**
 * PlayBoardPanel — the live match surface: board (play mode, myColor) + clocks
 * + controls. Local clicks are submitted via api.submitMove; opponent moves
 * arriving on the event stream are applied with applyExternalMove. The board and
 * the synced move list are reconciled by length: a local move puts the board one
 * ahead of the store (→ submit); an opponent move puts the store ahead of the
 * board (→ catch-up loop via applyExternalMove).
 */
export default function PlayBoardPanel() {
  const boardRef = useRef<ChessBoardHandle>(null);
  const activeMatch = useWorkspaceStore((s) => s.activeMatch);
  const activeMatchMoves = useWorkspaceStore((s) => s.activeMatchMoves);
  const submittedRef = useRef(0);

  // Keep fresh references so handlePositionChange has a stable callback identity.
  const activeMatchRef = useRef(activeMatch);
  activeMatchRef.current = activeMatch;
  const movesRef = useRef(activeMatchMoves);
  movesRef.current = activeMatchMoves;

  const activeMatchId = activeMatch?.id ?? null;

  // Reset optimistic submission counter whenever a new match (e.g. rematch) starts.
  useEffect(() => {
    submittedRef.current = 0;
  }, [activeMatchId]);

  const myColor = (() => {
    if (!activeMatch) return 'w' as const;
    if (isLocalPlayer(activeMatch.white.id)) return 'w' as const;
    if (isLocalPlayer(activeMatch.black.id)) return 'b' as const;
    return 'w' as const; // spectator fallback
  })();

  // Anti-cheat v1 signal (Phase 7): report focus-out while it's the
  // opponent's turn. `ply` is the number of moves played; even → white to move.
  useEffect(() => {
    if (!activeMatch || activeMatch.status !== 'playing') return;
    const sideToMove = activeMatch.ply % 2 === 0 ? 'w' : 'b';
    if (sideToMove === myColor) return; // only my own blur matters, and only during opponent's turn
    const onBlur = () => getSharedPlaySocket().sendBlur(activeMatch.id);
    window.addEventListener('blur', onBlur);
    return () => window.removeEventListener('blur', onBlur);
  }, [activeMatch, myColor]);

  // Apply ALL missing server moves in a loop (catches up on reconnect/remount/batch)
  // and reconcile the tail optimistic move against the authoritative server FEN.
  useEffect(() => {
    if (!activeMatch) return;
    const board = boardRef.current;
    if (!board) return;
    let boardMoves = board.getMoves().length;
    while (boardMoves < activeMatchMoves.length) {
      const next = activeMatchMoves[boardMoves];
      if (!next) break;
      const applied = board.applyExternalMove(next.uci, next.fen, next.san);
      if (!applied) break;
      boardMoves = board.getMoves().length;
    }
    if (boardMoves > 0 && boardMoves === activeMatchMoves.length) {
      const lastServer = activeMatchMoves[boardMoves - 1];
      if (lastServer?.fen && board.getCurrentFen() !== lastServer.fen) {
        board.reconcileLastMove(lastServer.uci, lastServer.fen, lastServer.san);
      }
    }
  }, [activeMatchMoves, activeMatch]);

  const handlePositionChange = useCallback((_fen: string) => {
    const match = activeMatchRef.current;
    if (!match || match.status !== 'playing') return;
    const board = boardRef.current;
    if (!board) return;
    const boardMoves = board.getMoves().length;
    const storeMoves = movesRef.current.length;
    if (boardMoves === storeMoves + 1) {
      // Local move just made — submit it. submittedRef guards against re-entry.
      if (submittedRef.current >= boardMoves) return;
      submittedRef.current = boardMoves;
      const matchId = match.id;
      const lastMove = board.getMoves()[boardMoves - 1];
      api
        .submitMove(matchId, lastMove.uci)
        .catch((e) => {
          // Ignore stale rejections from a previous match.
          if (activeMatchRef.current?.id !== matchId) return;
          // Never roll back a ply already confirmed by the server over WS.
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

  if (!activeMatch) return null;
  const finished = activeMatch.status === 'finished';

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
    <div className="play-board-panel">
      <div className="play-board-side">
        <ChessBoard
          key={activeMatch.id}
          ref={boardRef}
          mode="play"
          myColor={myColor}
          startFen={activeMatch.startFen}
          variant={activeMatch.variant}
          readOnly={finished}
          syncGlobalState={false}
          onPositionChange={handlePositionChange}
        />
      </div>
      <div className="play-board-aside">
        <ClockWidget match={activeMatch} myColor={myColor} />
        <div className="play-opponent">
          {myColor === 'w' ? activeMatch.black.name : activeMatch.white.name} ({activeMatch.timeControl.kind})
        </div>
        {finished ? (
          <div className="play-result">{resultText}</div>
        ) : (
          <MatchControls match={activeMatch} />
        )}
      </div>
    </div>
  );
}
