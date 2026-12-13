/**
 * BoardPanel — React shell around the chessboard and report controls.
 *
 * The board, move list, navigation controls, and FEN loading are owned by
 * the React ChessBoard component. Report controls (data source, time control,
 * rating, generate button) remain here; the generate button dispatches a
 * `scidb:generate-report` custom event that the OpeningReport component
 * listens for.
 */

import { useRef, useCallback, useEffect, useState, type CSSProperties } from 'react';
import { createApiClient } from '@/api/client';
import { subscribeToAnalysis } from '@/api/websocket';
import { isAuthEnabled } from '@/config';
import { isValidFen } from '@/lib/validation';
import { useWorkspaceStore } from '@/state/workspace';
import type { AnalysisJob } from '@/types';
import ChessBoard, {
  normalizeFenForChessJs,
  type ChessBoardHandle,
  type GameMove,
} from '@/features/board/ChessBoard';
import EvalBar from '@/features/board/EvalBar';
import KeyboardMoveInput from '@/features/board/KeyboardMoveInput';

const DEFAULT_START_FEN = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

const api = createApiClient();

interface LiveEvalState {
  evalCp: number | null;
  mate: number | null;
}

function parseEngineEvalString(raw: string | undefined | null): LiveEvalState {
  const trimmed = (raw || '').trim();
  if (!trimmed) return { evalCp: null, mate: null };

  const mateMatch = /^([+-])?(?:M|#)\s*([+-])?(\d+)$/i.exec(trimmed);
  if (mateMatch) {
    const n = Number.parseInt(mateMatch[3], 10);
    if (!Number.isFinite(n) || n === 0) return { evalCp: null, mate: null };
    const neg = mateMatch[1] === '-' || mateMatch[2] === '-';
    return { evalCp: null, mate: neg ? -n : n };
  }

  const pawns = Number.parseFloat(trimmed);
  if (Number.isFinite(pawns)) {
    return { evalCp: Math.round(pawns * 100), mate: null };
  }
  return { evalCp: null, mate: null };
}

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
  const boardRowRef = useRef<HTMLDivElement>(null);
  const authEnabled = isAuthEnabled();
  const [loadedFen, setLoadedFen] = useState<string | undefined>(() => readInitialPersistedFen());
  const [boardNonce, setBoardNonce] = useState(0);
  const [boardFlipped, setBoardFlipped] = useState(false);
  const [liveEval, setLiveEval] = useState<LiveEvalState>({ evalCp: null, mate: null });
  const [evalBarHeight, setEvalBarHeight] = useState<number | null>(null);

  const activeEngineJobId = useWorkspaceStore((s) => s.activeEngineJobId);
  const currentFen = useWorkspaceStore((s) => s.currentFen);

  // Keep workspace store FEN aligned with the rendered board if a stale/invalid
  // persisted FEN was ignored on mount (e.g. corrupted localStorage).
  useEffect(() => {
    const actualFen = boardRef.current?.getCurrentFen();
    if (actualFen && useWorkspaceStore.getState().currentFen !== actualFen) {
      useWorkspaceStore.getState().setCurrentFen(actualFen);
    }
  }, []);

  // Reset live eval when navigating to a new position without an active analysis job.
  useEffect(() => {
    if (!activeEngineJobId) {
      setLiveEval({ evalCp: null, mate: null });
    }
  }, [currentFen, activeEngineJobId]);

  // Subscribe to live Stockfish analysis updates for the active engine job.
  useEffect(() => {
    if (!activeEngineJobId) return;
    let cancelled = false;
    let gotStreamUpdate = false;
    let pollTimer: ReturnType<typeof setInterval> | null = null;

    const applyJob = (data: AnalysisJob | null | undefined) => {
      if (cancelled || !data) return;
      const topLine = Array.isArray(data.lines) ? data.lines[0] : undefined;
      if (topLine?.eval != null) {
        setLiveEval(parseEngineEvalString(topLine.eval));
      }
      if (data.status === 'complete' || data.status === 'stopped' || data.status === 'unknown') {
        if (pollTimer !== null) {
          clearInterval(pollTimer);
          pollTimer = null;
        }
      }
    };

    let unsubscribe: (() => void) | null = null;
    try {
      unsubscribe = subscribeToAnalysis(activeEngineJobId, (msg) => {
        gotStreamUpdate = true;
        applyJob(msg as AnalysisJob);
      });
    } catch {
      // Fall back to HTTP polling when WebSocket is unavailable.
    }

    const fetchOnce = () => {
      if (cancelled) return;
      api
        .getAnalysis(activeEngineJobId)
        .then((job) => applyJob(job))
        .catch(() => {
          // Ignore transient network errors while engine warms up.
        });
    };

    fetchOnce();
    pollTimer = setInterval(() => {
      if (!gotStreamUpdate) fetchOnce();
    }, 900);

    return () => {
      cancelled = true;
      unsubscribe?.();
      if (pollTimer !== null) clearInterval(pollTimer);
    };
  }, [activeEngineJobId]);

  // Allow direct eval push events (e.g., from analysis overlays or tests).
  useEffect(() => {
    const onDirectEval = (ev: Event) => {
      const detail = (ev as CustomEvent<{ evalCp?: number | null; mate?: number | null }>).detail;
      if (!detail) return;
      setLiveEval({
        evalCp: detail.evalCp ?? null,
        mate: detail.mate ?? null,
      });
    };
    window.addEventListener('scidb:engine-eval', onDirectEval);
    return () => window.removeEventListener('scidb:engine-eval', onDirectEval);
  }, []);

  // Keep the vertical EvalBar matched to the exact rendered board wrapper height.
  useEffect(() => {
    const rowEl = boardRowRef.current;
    if (!rowEl || typeof ResizeObserver !== 'function') return;
    const wrapperEl = rowEl.querySelector('.scidb-board-wrapper') as HTMLElement | null;
    if (!wrapperEl) return;

    const syncHeight = () => {
      const h = Math.round(wrapperEl.getBoundingClientRect().height);
      if (h > 0) setEvalBarHeight(h);
    };
    syncHeight();
    const ro = new ResizeObserver(syncHeight);
    ro.observe(wrapperEl);
    return () => ro.disconnect();
  }, [boardNonce]);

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
      setBoardFlipped(false);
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

  const handleKeyboardMove = useCallback(
    (input: string): boolean => boardRef.current?.submitTextMove(input) ?? false,
    [],
  );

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

      <div
        className="scidb-analysis-board-row"
        ref={boardRowRef}
        style={
          evalBarHeight
            ? ({ '--eval-bar-height': `${evalBarHeight}px` } as CSSProperties)
            : undefined
        }
      >
        <EvalBar
          evalCp={liveEval.evalCp}
          mate={liveEval.mate}
          flipped={boardFlipped}
        />
        <div className="scidb-analysis-board-main">
          <ChessBoard
            key={boardNonce}
            ref={boardRef}
            startFen={loadedFen}
            onPositionChange={(fen) => window.ScidbWorkspace?.setCurrentFen(fen)}
            onFlipChange={setBoardFlipped}
          />
          <div className="scidb-analysis-kbd-wrap">
            <KeyboardMoveInput onSubmitMove={handleKeyboardMove} />
          </div>
        </div>
      </div>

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