import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import ChessBoard, { type ChessBoardHandle } from '@/features/board/ChessBoard';
import {
  STORM_COMBO_MILESTONES,
  finishPuzzleRun,
  formatCountdown,
  formatSetupMove,
  getNextStormMilestone,
  getRunLeaderboard,
  nextRunPuzzle,
  startPuzzleRun,
  submitPuzzleStep,
  type PuzzleCurrentUser,
  type PuzzlePayload,
  type PuzzleRunState,
  type RunLeaderboardEntry,
} from './puzzleApi';
import './puzzles.css';

export interface PuzzleStormProps {
  currentUser: PuzzleCurrentUser | null;
  onNavigate: (path: string) => void;
  onAnalyzeFen: (fen: string) => void;
  onOpenAuth: (mode: 'login' | 'register') => void;
}

type StormPhase = 'idle' | 'active' | 'finished';

interface StormHistoryItem {
  id: string;
  rating: number;
  fen: string;
  solved: boolean;
  expectedUci?: string;
}

interface StormFlashEvent {
  id: number;
  kind: 'bonus' | 'penalty';
  text: string;
}

const DEFAULT_STORM_MS = 180_000;
const MISS_PENALTY_MS = 10_000;

export function PuzzleStorm({
  currentUser,
  onNavigate,
  onAnalyzeFen,
  onOpenAuth,
}: PuzzleStormProps) {
  const isGuest = !currentUser;

  const [phase, setPhase] = useState<StormPhase>('idle');
  const [run, setRun] = useState<PuzzleRunState | null>(null);
  const [puzzle, setPuzzle] = useState<PuzzlePayload | null>(null);
  const [plyIndex, setPlyIndex] = useState<number>(0);
  const [boardKey, setBoardKey] = useState<number>(0);
  const [remainingMs, setRemainingMs] = useState<number>(DEFAULT_STORM_MS);
  const [submitting, setSubmitting] = useState<boolean>(false);
  const [starting, setStarting] = useState<boolean>(false);
  const [statusMessage, setStatusMessage] = useState<string>('');
  const [flashEvent, setFlashEvent] = useState<StormFlashEvent | null>(null);
  const [history, setHistory] = useState<StormHistoryItem[]>([]);
  const [personalBest, setPersonalBest] = useState<number>(0);
  const [error, setError] = useState<string | null>(null);

  const [leaderboard, setLeaderboard] = useState<RunLeaderboardEntry[]>([]);
  const [leaderboardLoading, setLeaderboardLoading] = useState<boolean>(true);

  const boardApiRef = useRef<ChessBoardHandle | null>(null);
  const deadlineRef = useRef<number>(0);
  const finishingRef = useRef<boolean>(false);
  const flashTimerRef = useRef<number | null>(null);
  const flashSeqRef = useRef<number>(0);
  const puzzleStartedAtRef = useRef<number>(Date.now());
  const mountedRef = useRef<boolean>(true);
  const runRef = useRef<PuzzleRunState | null>(null);
  runRef.current = run;
  const personalBestRef = useRef<number>(0);
  personalBestRef.current = personalBest;

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
      if (flashTimerRef.current !== null) {
        window.clearTimeout(flashTimerRef.current);
        flashTimerRef.current = null;
      }
    };
  }, []);

  const triggerFlash = useCallback((kind: 'bonus' | 'penalty', text: string) => {
    if (flashTimerRef.current !== null) {
      window.clearTimeout(flashTimerRef.current);
    }
    const id = ++flashSeqRef.current;
    setFlashEvent({ id, kind, text });
    flashTimerRef.current = window.setTimeout(() => {
      if (mountedRef.current) {
        setFlashEvent((prev) => (prev && prev.id === id ? null : prev));
      }
      flashTimerRef.current = null;
    }, 1400);
  }, []);

  const refreshLeaderboard = useCallback(
    async (signal?: AbortSignal) => {
      setLeaderboardLoading(true);
      try {
        const res = await getRunLeaderboard('storm', 20, { isGuest, signal });
        if (signal?.aborted || !mountedRef.current) return;
        const entries = Array.isArray(res.entries) ? res.entries : [];
        setLeaderboard(entries);
        if (currentUser) {
          const own = entries.find((e) => e.userId === currentUser.id);
          if (own && own.score > personalBestRef.current) {
            setPersonalBest(own.score);
          }
        }
      } catch {
        // Non-fatal.
      } finally {
        if (!signal?.aborted && mountedRef.current) {
          setLeaderboardLoading(false);
        }
      }
    },
    [isGuest, currentUser],
  );

  useEffect(() => {
    const controller = new AbortController();
    void refreshLeaderboard(controller.signal);
    return () => controller.abort();
  }, [refreshLeaderboard]);

  const finalizeStormRun = useCallback(
    async (runId: string) => {
      if (finishingRef.current) return;
      finishingRef.current = true;
      setRemainingMs(0);

      try {
        const fin = await finishPuzzleRun(runId, { isGuest });
        if (!mountedRef.current) return;
        setRun({ ...fin.run, active: false });
        if (typeof fin.personalBest === 'number') {
          setPersonalBest((prev) => Math.max(prev, fin.personalBest));
        } else {
          setPersonalBest((prev) => Math.max(prev, fin.run.score));
        }
      } catch {
        if (!mountedRef.current) return;
        const latest = runRef.current;
        if (latest) {
          setRun({ ...latest, active: false });
          setPersonalBest((prev) => Math.max(prev, latest.score));
        }
      }

      if (!mountedRef.current) return;
      setPhase('finished');
      void refreshLeaderboard();
    },
    [isGuest, refreshLeaderboard],
  );

  // Live 100ms countdown interval cleanly cleared on finish or unmount.
  useEffect(() => {
    if (phase !== 'active' || !run?.id) return;
    const activeRunId = run.id;
    const intervalId = window.setInterval(() => {
      const left = Math.max(0, deadlineRef.current - Date.now());
      setRemainingMs(left);
      if (left <= 0) {
        window.clearInterval(intervalId);
        void finalizeStormRun(activeRunId);
      }
    }, 100);

    return () => {
      window.clearInterval(intervalId);
    };
  }, [phase, run?.id, finalizeStormRun]);

  const handleBoardReady = useCallback((api: ChessBoardHandle) => {
    boardApiRef.current = api;
  }, []);

  const handleStart = useCallback(() => {
    if (starting) return;
    setStarting(true);
    setError(null);
    setHistory([]);
    setFlashEvent(null);
    finishingRef.current = false;

    void startPuzzleRun('storm', { isGuest })
      .then((res) => {
        if (!mountedRef.current) return;
        const durationMs =
          typeof res.run.durationSec === 'number' && res.run.durationSec > 0
            ? res.run.durationSec * 1000
            : DEFAULT_STORM_MS;
        deadlineRef.current = Date.now() + durationMs;
        setRemainingMs(durationMs);
        setRun(res.run);
        setPuzzle(res.puzzle);
        setPlyIndex(0);
        setBoardKey((k) => k + 1);
        setStatusMessage(`Find the best move for ${res.puzzle.toMove === 'b' ? 'Black' : 'White'}`);
        setPhase('active');
        puzzleStartedAtRef.current = Date.now();
      })
      .catch((err: unknown) => {
        if (!mountedRef.current) return;
        setError(err instanceof Error ? err.message : 'Failed to start Puzzle Storm');
      })
      .finally(() => {
        if (mountedRef.current) setStarting(false);
      });
  }, [starting, isGuest]);

  const advanceNextPuzzle = useCallback(
    async (runId: string) => {
      if (finishingRef.current) return;
      try {
        const nextRes = await nextRunPuzzle(runId, { isGuest });
        if (!mountedRef.current || finishingRef.current) return;
        if (nextRes.finished || !nextRes.puzzle) {
          await finalizeStormRun(runId);
          return;
        }
        setRun(nextRes.run);
        setPuzzle(nextRes.puzzle);
        setPlyIndex(0);
        setBoardKey((k) => k + 1);
        setStatusMessage(
          `Find the best move for ${nextRes.puzzle.toMove === 'b' ? 'Black' : 'White'}`,
        );
        puzzleStartedAtRef.current = Date.now();
      } catch (err: unknown) {
        if (!mountedRef.current) return;
        setError(err instanceof Error ? err.message : 'Failed to advance storm puzzle');
      }
    },
    [isGuest, finalizeStormRun],
  );

  const handleMove = useCallback(
    (uci: string) => {
      if (phase !== 'active' || !run || !puzzle || submitting || finishingRef.current) {
        boardApiRef.current?.rollbackLastMove();
        return;
      }

      const activeRun = run;
      const activePuzzle = puzzle;
      const activePly = plyIndex;
      const elapsedMs = Math.max(0, Date.now() - puzzleStartedAtRef.current);

      setSubmitting(true);
      setError(null);

      void submitPuzzleStep(
        activePuzzle.id,
        {
          uci,
          plyIndex: activePly,
          mode: 'storm',
          runId: activeRun.id,
          timeMs: elapsedMs,
        },
        { isGuest },
      )
        .then(async (res) => {
          if (!mountedRef.current || finishingRef.current) return;

          if (res.correct) {
            if (res.complete) {
              const nextCombo = res.run?.combo ?? activeRun.combo + 1;
              const updatedRun: PuzzleRunState = res.run ?? {
                ...activeRun,
                score: activeRun.score + 1,
                combo: nextCombo,
                bestCombo: Math.max(activeRun.bestCombo, nextCombo),
                solvedCount: activeRun.solvedCount + 1,
              };
              setRun(updatedRun);

              if (typeof res.timeBonusSec === 'number' && res.timeBonusSec > 0) {
                deadlineRef.current += res.timeBonusSec * 1000;
                setRemainingMs(Math.max(0, deadlineRef.current - Date.now()));
                triggerFlash('bonus', `+${res.timeBonusSec}s`);
              }

              setHistory((prev) => [
                ...prev,
                {
                  id: activePuzzle.id,
                  rating: activePuzzle.rating,
                  fen: activePuzzle.fenAfterSetup,
                  solved: true,
                },
              ]);

              if (res.run && !res.run.active) {
                await finalizeStormRun(activeRun.id);
              } else {
                await advanceNextPuzzle(activeRun.id);
              }
            } else {
              setPlyIndex(res.nextPlyIndex);
              setStatusMessage('Good move! Keep going…');
              if (res.replyUci && boardApiRef.current) {
                const applied = boardApiRef.current.applyExternalMove(
                  res.replyUci,
                  res.fenAfter ?? undefined,
                  res.replySan ?? undefined,
                );
                if (!applied) {
                  boardApiRef.current.applyExternalMove(res.replyUci);
                }
              }
            }
          } else {
            // Miss in Storm: -10s penalty, reset combo, advance to next puzzle unless time ran out.
            boardApiRef.current?.rollbackLastMove();
            deadlineRef.current = Math.max(Date.now(), deadlineRef.current - MISS_PENALTY_MS);
            const left = Math.max(0, deadlineRef.current - Date.now());
            setRemainingMs(left);
            triggerFlash('penalty', '-10s');

            const updatedRun: PuzzleRunState = res.run ?? {
              ...activeRun,
              combo: 0,
              mistakes: activeRun.mistakes + 1,
            };
            setRun(updatedRun);

            setHistory((prev) => [
              ...prev,
              {
                id: activePuzzle.id,
                rating: activePuzzle.rating,
                fen: activePuzzle.fenAfterSetup,
                solved: false,
                expectedUci: res.expectedUci,
              },
            ]);

            if (left <= 0 || (res.run && !res.run.active)) {
              await finalizeStormRun(activeRun.id);
            } else {
              await advanceNextPuzzle(activeRun.id);
            }
          }
        })
        .catch((err: unknown) => {
          if (!mountedRef.current) return;
          boardApiRef.current?.rollbackLastMove();
          setError(err instanceof Error ? err.message : 'Failed to submit storm move');
        })
        .finally(() => {
          if (mountedRef.current) setSubmitting(false);
        });
    },
    [phase, run, puzzle, plyIndex, submitting, isGuest, triggerFlash, finalizeStormRun, advanceNextPuzzle],
  );

  const accuracyPct = useMemo(() => {
    const solved = run?.solvedCount ?? history.filter((h) => h.solved).length;
    const mistakes = run?.mistakes ?? history.filter((h) => !h.solved).length;
    const total = solved + mistakes;
    if (total === 0) return 0;
    return Math.round((solved / total) * 100);
  }, [run, history]);

  const comboInfo = useMemo(() => getNextStormMilestone(run?.combo ?? 0), [run?.combo]);

  const renderLeaderboard = () => (
    <section className="puzzle-card" aria-label="Puzzle Storm leaderboard" data-testid="storm-leaderboard">
      <div className="puzzle-section-heading">
        <h3>⚡ Storm Leaderboard</h3>
      </div>
      {leaderboardLoading && leaderboard.length === 0 ? (
        <div className="puzzle-empty">Loading leaderboard…</div>
      ) : leaderboard.length === 0 ? (
        <div className="puzzle-empty">No storm runs recorded yet. Start a 3:00 run!</div>
      ) : (
        <div className="puzzle-table-wrap">
          <table className="puzzle-table">
            <thead>
              <tr>
                <th>#</th>
                <th>Player</th>
                <th>Score</th>
                <th>Best Combo</th>
              </tr>
            </thead>
            <tbody>
              {leaderboard.map((entry) => (
                <tr key={`${entry.rank}-${entry.userId}`}>
                  <td data-label="#">{entry.rank}</td>
                  <td data-label="Player">
                    {entry.username && !entry.userId.startsWith('guest-') ? (
                      <button
                        type="button"
                        className="puzzle-link-btn"
                        onClick={() => onNavigate(`/@/${encodeURIComponent(entry.username)}`)}
                      >
                        {entry.username}
                      </button>
                    ) : (
                      <span>{entry.username || 'Guest'}</span>
                    )}
                  </td>
                  <td data-label="Score">
                    <strong>⚡ {entry.score}</strong>
                  </td>
                  <td data-label="Best Combo">{entry.bestCombo}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );

  if (phase === 'idle') {
    return (
      <div className="puzzles-workspace" data-testid="puzzle-storm-idle">
        <div className="puzzle-card puzzle-run-hero">
          <h2>⚡ Puzzle Storm</h2>
          <p>
            Solve as many puzzles as you can in 3 minutes! Build combos for time bonuses
            (+3s at 5, +5s at 12, +7s at 20, +10s at 30). Mistakes cost -10 seconds and reset your combo.
          </p>
          <div className="puzzle-kpi-row">
            <div className="puzzle-kpi-tile">
              <span className="puzzle-kpi-label">Clock</span>
              <span className="puzzle-kpi-value">3:00</span>
            </div>
            <div className="puzzle-kpi-tile">
              <span className="puzzle-kpi-label">Personal Best</span>
              <span className="puzzle-kpi-value accent">⚡ {personalBest}</span>
            </div>
          </div>
          {error && (
            <div className="puzzle-error-banner" role="alert">
              <span>{error}</span>
            </div>
          )}
          <div className="puzzle-guest-cta-actions">
            <button
              type="button"
              className="puzzle-btn puzzle-btn-primary puzzle-btn-lg"
              disabled={starting}
              onClick={handleStart}
            >
              {starting ? 'Starting Storm…' : '⚡ Start 3:00 Storm'}
            </button>
            {!currentUser && (
              <button
                type="button"
                className="puzzle-btn"
                onClick={() => onOpenAuth('register')}
              >
                Sign in to save personal best
              </button>
            )}
          </div>
        </div>
        <div className="puzzles-sidebar">{renderLeaderboard()}</div>
      </div>
    );
  }

  if (phase === 'finished' && run) {
    return (
      <div className="puzzles-workspace" data-testid="puzzle-storm-summary">
        <div className="puzzles-board-col">
          <div className="puzzle-card puzzle-run-hero">
            <h2>⚡ Storm Finished!</h2>
            <div className="puzzle-kpi-row">
              <div className="puzzle-kpi-tile">
                <span className="puzzle-kpi-label">Score</span>
                <span className="puzzle-kpi-value accent" data-testid="storm-final-score">
                  {run.score}
                </span>
              </div>
              <div className="puzzle-kpi-tile">
                <span className="puzzle-kpi-label">Accuracy</span>
                <span className="puzzle-kpi-value good" data-testid="storm-final-accuracy">
                  {accuracyPct}%
                </span>
              </div>
              <div className="puzzle-kpi-tile">
                <span className="puzzle-kpi-label">Best Combo</span>
                <span className="puzzle-kpi-value" data-testid="storm-final-combo">
                  {run.bestCombo}
                </span>
              </div>
              <div className="puzzle-kpi-tile">
                <span className="puzzle-kpi-label">Personal Best</span>
                <span className="puzzle-kpi-value">{personalBest}</span>
              </div>
            </div>

            {history.length > 0 && (
              <div>
                <h3 className="puzzle-card-title">
                  Puzzles Played ({history.length})
                </h3>
                <div className="puzzle-run-history" data-testid="storm-solved-list">
                  {history.map((item, idx) => (
                    <button
                      key={`${item.id}-${idx}`}
                      type="button"
                      className={`puzzle-run-chip ${item.solved ? 'solved' : 'missed'}`}
                      onClick={() => onNavigate(`/puzzles/${encodeURIComponent(item.id)}`)}
                    >
                      {item.solved ? '✓' : '✕'} #{item.id} ({item.rating})
                    </button>
                  ))}
                </div>
              </div>
            )}

            <div className="puzzle-guest-cta-actions">
              <button
                type="button"
                className="puzzle-btn puzzle-btn-primary puzzle-btn-lg"
                disabled={starting}
                onClick={handleStart}
              >
                ⚡ Play Again (3:00)
              </button>
              {history.length > 0 && (
                <button
                  type="button"
                  className="puzzle-btn"
                  onClick={() => onAnalyzeFen(history[history.length - 1].fen)}
                >
                  🔬 Analyze Last Position
                </button>
              )}
            </div>
          </div>
        </div>
        <div className="puzzles-sidebar">{renderLeaderboard()}</div>
      </div>
    );
  }

  return (
    <div className="puzzles-workspace" data-testid="puzzle-storm-active">
      <div className="puzzles-board-col">
        {puzzle && (
          <ChessBoard
            key={`${puzzle.id}-${boardKey}`}
            mode="play"
            myColor={puzzle.toMove}
            startFen={puzzle.fenAfterSetup}
            readOnly={submitting}
            syncGlobalState={false}
            onPlayMove={handleMove}
            onBoardReady={handleBoardReady}
          />
        )}
      </div>

      <aside className="puzzles-sidebar" aria-label="Puzzle Storm HUD">
        {/* Live Countdown Clock & Bonus/Penalty Flash */}
        <section className="puzzle-card storm-timer-card" aria-label="Storm countdown timer">
          <div>
            <div className="puzzle-kpi-label">Time Left</div>
            <div
              className={`storm-timer-readout ${remainingMs <= 15_000 ? 'low-time' : ''}`}
              data-testid="storm-timer"
            >
              {formatCountdown(remainingMs)}
            </div>
          </div>
          {flashEvent && (
            <span
              key={flashEvent.id}
              className={`storm-flash-badge ${flashEvent.kind}`}
              data-testid="storm-flash"
              role="status"
            >
              {flashEvent.text}
            </span>
          )}
          <div style={{ textAlign: 'right' }}>
            <div className="puzzle-kpi-label">Score</div>
            <div className="puzzle-kpi-value accent" data-testid="storm-score">
              {run?.score ?? 0}
            </div>
          </div>
        </section>

        {/* Combo Bar */}
        <section className="puzzle-card" aria-label="Storm combo bar">
          <div className="storm-combo-header">
            <strong>Combo: {run?.combo ?? 0}</strong>
            <span>
              Next +{comboInfo.bonusSec}s at {comboInfo.nextTarget}
            </span>
          </div>
          <progress
            className="puzzle-progress good"
            value={comboInfo.progressPct}
            max={100}
            aria-label={`Combo progress toward ${comboInfo.nextTarget} for +${comboInfo.bonusSec} seconds`}
            data-testid="storm-combo-bar"
          />
          <div className="storm-combo-milestones">
            {STORM_COMBO_MILESTONES.map((m) => (
              <span
                key={m.target}
                className={`storm-milestone-chip ${(run?.combo ?? 0) >= m.target ? 'reached' : ''}`}
              >
                {m.target} → +{m.bonusSec}s
              </span>
            ))}
          </div>
        </section>

        {puzzle && (
          <div className="puzzle-turn-banner" role="status" aria-live="polite">
            <div className={`puzzle-turn-swatch side-${puzzle.toMove}`} aria-hidden="true">
              {puzzle.toMove === 'w' ? '♔' : '♚'}
            </div>
            <div className="puzzle-turn-copy">
              <p className="puzzle-turn-title">
                {statusMessage ||
                  `Find the best move for ${puzzle.toMove === 'b' ? 'Black' : 'White'}`}
              </p>
              <div className="puzzle-turn-sub">
                {puzzle.setupMove && (
                  <span className="puzzle-setup-chip">
                    Setup: {formatSetupMove(puzzle.setupMove)}
                  </span>
                )}
                <span className="puzzle-setup-chip">Rating {puzzle.rating}</span>
              </div>
            </div>
          </div>
        )}

        {error && (
          <div className="puzzle-error-banner" role="alert">
            <span>{error}</span>
          </div>
        )}

        <div className="puzzle-card">
          <button
            type="button"
            className="puzzle-btn puzzle-btn-full"
            onClick={() => run && void finalizeStormRun(run.id)}
          >
            Finish Storm Early
          </button>
        </div>
      </aside>
    </div>
  );
}

export default PuzzleStorm;
