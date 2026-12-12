/**
 * BoardPanel — React shell around the chessboard and report controls.
 *
 * The board, move list, navigation controls, and FEN loading are owned by
 * the React ChessBoard component. Report controls (data source, time control,
 * rating, generate button) remain here; the generate button dispatches a
 * `scidb:generate-report` custom event that the OpeningReport component
 * listens for.
 */

import { useRef, useCallback, useEffect, useState } from 'react';
import { isAuthEnabled } from '@/config';
import { isValidFen } from '@/lib/validation';
import { useWorkspaceStore } from '@/state/workspace';
import ChessBoard, {
  normalizeFenForChessJs,
  type ChessBoardHandle,
  type GameMove,
} from '@/features/board/ChessBoard';

const DEFAULT_START_FEN = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

function readInitialPersistedFen(): string | undefined {
  const persisted = (useWorkspaceStore.getState().currentFen || '').trim();
  if (!persisted || persisted === DEFAULT_START_FEN) return undefined;
  const { normalizedFen } = normalizeFenForChessJs(persisted);
  if (!isValidFen(normalizedFen)) return undefined;
  return persisted;
}

export interface GenerateReportDetail {
  moves: GameMove[];
  fen: string;
  source: string;
  speed: string;
  ratingRange: string;
}

export default function BoardPanel() {
  const boardRef = useRef<ChessBoardHandle>(null);
  const authEnabled = isAuthEnabled();
  const [loadedFen, setLoadedFen] = useState<string | undefined>(() => readInitialPersistedFen());
  const [boardNonce, setBoardNonce] = useState(0);

  // Keep workspace store FEN aligned with the rendered board if a stale/invalid
  // persisted FEN was ignored on mount (e.g. corrupted localStorage).
  useEffect(() => {
    const actualFen = boardRef.current?.getCurrentFen();
    if (actualFen && useWorkspaceStore.getState().currentFen !== actualFen) {
      useWorkspaceStore.getState().setCurrentFen(actualFen);
    }
  }, []);

  // Listen for programmatic FEN loads (e.g. "Analyze Position" from Puzzles) and
  // UCI move applications (e.g. clicking a candidate move in Opening Explorer / Tablebase).
  useEffect(() => {
    const win = window as unknown as {
      __scidbApplyMove?: (uci: string) => boolean;
    };
    const applyMove = (uci: string): boolean => {
      const cleaned = (uci || '').trim();
      if (!cleaned) return false;
      return boardRef.current?.applyExternalMove(cleaned) ?? false;
    };
    win.__scidbApplyMove = applyMove;

    const handleLoadFenEvent = (ev: Event) => {
      const fen = (ev as CustomEvent<{ fen?: string }>).detail?.fen?.trim();
      if (!fen) return;
      setLoadedFen(fen);
      setBoardNonce((n) => n + 1);
      useWorkspaceStore.getState().setCurrentFen(fen);
    };

    const handleApplyMoveEvent = (ev: Event) => {
      const uci = (ev as CustomEvent<{ uci?: string }>).detail?.uci?.trim();
      if (uci) applyMove(uci);
    };

    window.addEventListener('scidb:load-fen', handleLoadFenEvent);
    window.addEventListener('scidb:apply-move', handleApplyMoveEvent);
    return () => {
      window.removeEventListener('scidb:load-fen', handleLoadFenEvent);
      window.removeEventListener('scidb:apply-move', handleApplyMoveEvent);
      if (win.__scidbApplyMove === applyMove) {
        delete win.__scidbApplyMove;
      }
    };
  }, []);

  const handleGenerate = useCallback(() => {
    const moves = boardRef.current?.getMoves() ?? [];
    if (moves.length === 0) {
      alert('Please make at least one move on the board before generating a report.');
      return;
    }

    const fen = boardRef.current?.getCurrentFen() ?? '';
    const source = (document.getElementById('data-source') as HTMLSelectElement | null)?.value || 'masters';
    const speed = (document.getElementById('time-control') as HTMLSelectElement | null)?.value || 'blitz';
    const ratingRange = (document.getElementById('rating-range') as HTMLSelectElement | null)?.value || 'all';

    window.dispatchEvent(new CustomEvent<GenerateReportDetail>('scidb:generate-report', {
      detail: { moves, fen, source, speed, ratingRange },
    }));
  }, []);

  return (
    <div id="board-panel">
      <div className="workspace-toolbar">
        <div>
          <span className="eyebrow">DATABASE / MASTER GAMES</span>
          <h2>Opening laboratory</h2>
        </div>
        <div className="toolbar-actions">
          <button
            className="ghost-btn"
            disabled={!authEnabled}
            title={authEnabled ? 'Import PGN into a database' : 'Sign in required to import PGN databases'}
            onClick={() => window.dispatchEvent(new CustomEvent('scidb:open-database-manager'))}
          >
            Import PGN
          </button>
          <button
            className="primary-btn"
            disabled={!authEnabled}
            title={authEnabled ? 'Create a new database' : 'Sign in required to create databases'}
            onClick={() => {
              window.ScidbWorkspace?.setActivePanel('database-manager');
              window.dispatchEvent(new CustomEvent('scidb:open-database-manager'));
            }}
          >
            ＋ New database
          </button>
        </div>
      </div>

      <ChessBoard
        key={boardNonce}
        ref={boardRef}
        startFen={loadedFen}
        onPositionChange={(fen) => window.ScidbWorkspace?.setCurrentFen(fen)}
      />

      <div id="report-controls">
        <div className="section-heading">
          <div>
            <span className="eyebrow">POSITION ANALYSIS</span>
            <h3>Opening report</h3>
          </div>
          <span className="live-chip">● LIVE</span>
        </div>
        <div className="control-group">
          <label>Data Source</label>
          <select id="data-source" defaultValue="masters">
            <option value="masters">Masters (OTB)</option>
            <option value="lichess">Lichess (all players)</option>
          </select>
        </div>
        <div className="control-group" id="speed-group">
          <label>Time Control</label>
          <select id="time-control" defaultValue="blitz">
            <option value="blitz">Blitz</option>
            <option value="rapid">Rapid</option>
            <option value="classical">Classical</option>
            <option value="all">All</option>
          </select>
        </div>
        <div className="control-group" id="rating-group">
          <label>Rating Range</label>
          <select id="rating-range" defaultValue="all">
            <option value="all">All ratings</option>
            <option value="elo">Elo-segmented (all ranges)</option>
            <option value="low">Below 1600</option>
            <option value="club">1600–2200</option>
            <option value="high">2200–2500</option>
            <option value="top">2500+</option>
          </select>
        </div>
        <button id="btn-generate" className="generate-btn" onClick={handleGenerate}>
          Generate report <span>⌘ ↵</span>
        </button>
      </div>
    </div>
  );
}