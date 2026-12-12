import { useCallback, useEffect, useRef, useState } from 'react';
import ChessBoard, { type ChessBoardHandle } from '@/features/board/ChessBoard';
import {
  formatSetupMove,
  finishPuzzleRun,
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

export interface PuzzleStreakProps {
  currentUser: PuzzleCurrentUser | null;
  onNavigate: (path: string) => void;
  onAnalyzeFen: (fen: string) => void;
  onOpenAuth: (mode: 'login' | 'register') => void;
}

type StreakPhase = 'idle' | 'active' | 'ended';

interface StreakPuzzleRecord {
  id: string;
  rating: number;
  fen: string;
  solved: boolean;
  expectedUci?: string;
  solution?: string[];
}

export function PuzzleStreak({
  currentUser,
  onNavigate,
  onAnalyzeFen,
  onOpenAuth,
}: PuzzleStreakProps) {
  const isGuest = !currentUser;

  const [phase, setPhase] = useState<StreakPhase>('idle');
  const [run, setRun] = useState<PuzzleRunState | null>(null);
  const [puzzle, setPuzzle] = useState<PuzzlePayload | null>(null);
  const [plyIndex, setPlyIndex] = useState<number>(0);
  const [boardKey, setBoardKey] = useState<number>(0);
  const [submitting, setSubmitting] = useState<boolean>(false);
  const [statusMessage, setStatusMessage] = useState<string>('');
  const [solvedHistory, setSolvedHistory] = useState<StreakPuzzleRecord[]>([]);
  const [missedPuzzle, setMissedPuzzle] = useState<StreakPuzzleRecord | null>(null);
  const [personalBest, setPersonalBest] = useState<number>(0);
  const [isNewBest, setIsNewBest] = useState<boolean>(false);
  const [error, setError] = useState<string | null>(null);
  const [starting, setStarting] = useState<boolean>(false);

  const [leaderboard, setLeaderboard] = useState<RunLeaderboardEntry[]>([]);
  const [leaderboardLoading, setLeaderboardLoading] = useState<boolean>(true);

  const boardApiRef = useRef<ChessBoardHandle | null>(null);
  const puzzleStartedAtRef = useRef<number>(Date.now());
  const mountedRef = useRef<boolean>(true);
  const personalBestRef = useRef<number>(0);
  personalBestRef.current = personalBest;

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  const refreshLeaderboard = useCallback(
    async (signal?: AbortSignal) => {
      setLeaderboardLoading(true);
      try {
        const res = await getRunLeaderboard('streak', 20, { isGuest, signal });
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
        // Non-fatal: keep existing leaderboard state.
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

  const handleBoardReady = useCallback((api: ChessBoardHandle) => {
    boardApiRef.current = api;
  }, []);

  const handleStart = useCallback(() => {
    if (starting) return;
    setStarting(true);
    setError(null);
    setMissedPuzzle(null);
    setSolvedHistory([]);
    setIsNewBest(false);

    void startPuzzleRun('streak', { isGuest })
      .then((res) => {
        if (!mountedRef.current) return;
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
        setError(err instanceof Error ? err.message : 'Failed to start Puzzle Streak');
      })
      .finally(() => {
        if (mountedRef.current) setStarting(false);
      });
  }, [starting, isGuest]);

  const endRunWithSummary = useCallback(
    async (finalRun: PuzzleRunState, shouldCallFinish: boolean) => {
      let resolvedRun = { ...finalRun, active: false };
      let best = Math.max(personalBestRef.current, finalRun.score);

      if (shouldCallFinish) {
        try {
          const fin = await finishPuzzleRun(finalRun.id, { isGuest });
          if (!mountedRef.current) return;
          resolvedRun = { ...fin.run, active: false };
          if (typeof fin.personalBest === 'number') {
            best = Math.max(best, fin.personalBest);
          }
        } catch {
          // Run may already be closed server-side.
        }
      }

      if (!mountedRef.current) return;
      const beatBest = resolvedRun.score > personalBestRef.current && resolvedRun.score > 0;
      setRun(resolvedRun);
      setPersonalBest(best);
      setIsNewBest(beatBest);
      setPhase('ended');
      void refreshLeaderboard();
    },
    [isGuest, refreshLeaderboard],
  );

  const handleMove = useCallback(
    (uci: string) => {
      if (phase !== 'active' || !run || !puzzle || submitting) {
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
          mode: 'streak',
          runId: activeRun.id,
          timeMs: elapsedMs,
        },
        { isGuest },
      )
        .then(async (res) => {
          if (!mountedRef.current) return;

          if (res.correct) {
            if (res.complete) {
              const updatedRun: PuzzleRunState = res.run ?? {
                ...activeRun,
                score: activeRun.score + 1,
                combo: activeRun.combo + 1,
                bestCombo: Math.max(activeRun.bestCombo, activeRun.combo + 1),
                solvedCount: activeRun.solvedCount + 1,
              };
              setRun(updatedRun);
              if (updatedRun.score > personalBestRef.current) {
                setPersonalBest(updatedRun.score);
              }
              setSolvedHistory((prev) => [
                ...prev,
                {
                  id: activePuzzle.id,
                  rating: activePuzzle.rating,
                  fen: activePuzzle.fenAfterSetup,
                  solved: true,
                },
              ]);
              setStatusMessage('Solved! Loading next puzzle…');

              try {
                const nextRes = await nextRunPuzzle(activeRun.id, { isGuest });
                if (!mountedRef.current) return;
                if (nextRes.finished || !nextRes.puzzle) {
                  await endRunWithSummary(nextRes.run ?? updatedRun, false);
                } else {
                  setRun(nextRes.run);
                  setPuzzle(nextRes.puzzle);
                  setPlyIndex(0);
                  setBoardKey((k) => k + 1);
                  setStatusMessage(
                    `Find the best move for ${nextRes.puzzle.toMove === 'b' ? 'Black' : 'White'}`,
                  );
                  puzzleStartedAtRef.current = Date.now();
                }
              } catch (err: unknown) {
                if (!mountedRef.current) return;
                setError(err instanceof Error ? err.message : 'Failed to load next streak puzzle');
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
            // 1 mistake immediately ends Puzzle Streak!
            boardApiRef.current?.rollbackLastMove();
            const finalRun: PuzzleRunState = res.run ?? {
              ...activeRun,
              mistakes: activeRun.mistakes + 1,
              combo: 0,
              active: false,
            };
            setMissedPuzzle({
              id: activePuzzle.id,
              rating: activePuzzle.rating,
              fen: activePuzzle.fenAfterSetup,
              solved: false,
              expectedUci: res.expectedUci,
              solution: res.solution,
            });
            setStatusMessage('Streak ended — 1 mistake finishes the run.');
            const needsExplicitFinish = Boolean(res.run ? res.run.active : false);
            await endRunWithSummary(finalRun, needsExplicitFinish);
          }
        })
        .catch((err: unknown) => {
          if (!mountedRef.current) return;
          boardApiRef.current?.rollbackLastMove();
          setError(err instanceof Error ? err.message : 'Failed to submit streak move');
        })
        .finally(() => {
          if (mountedRef.current) setSubmitting(false);
        });
    },
    [phase, run, puzzle, plyIndex, submitting, isGuest, endRunWithSummary],
  );

  const handleEndEarly = useCallback(() => {
    if (!run || phase !== 'active') return;
    void endRunWithSummary(run, true);
  }, [run, phase, endRunWithSummary]);

  const renderLeaderboard = () => (
    <section className="puzzle-card" aria-label="Puzzle Streak leaderboard" data-testid="streak-leaderboard">
      <div className="puzzle-section-heading">
        <h3>🔥 Streak Leaderboard</h3>
      </div>
      {leaderboardLoading && leaderboard.length === 0 ? (
        <div className="puzzle-empty">Loading leaderboard…</div>
      ) : leaderboard.length === 0 ? (
        <div className="puzzle-empty">No streak runs recorded yet. Be the first!</div>
      ) : (
        <div className="puzzle-table-wrap">
          <table className="puzzle-table">
            <thead>
              <tr>
                <th>#</th>
                <th>Player</th>
                <th>Streak</th>
                <th>Solved</th>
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
                  <td data-label="Streak">
                    <strong>🔥 {entry.score}</strong>
                  </td>
                  <td data-label="Solved">{entry.solvedCount}</td>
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
      <div className="puzzles-workspace" data-testid="puzzle-streak-idle">
        <div className="puzzle-card puzzle-run-hero">
          <h2>🔥 Puzzle Streak</h2>
          <p>
            Solve increasingly difficult chess puzzles without making a single mistake.
            There is no clock — take your time and calculate carefully. One wrong move ends the run!
          </p>
          <div className="puzzle-kpi-row">
            <div className="puzzle-kpi-tile">
              <span className="puzzle-kpi-label">Personal Best</span>
              <span className="puzzle-kpi-value accent">🔥 {personalBest}</span>
            </div>
            <div className="puzzle-kpi-tile">
              <span className="puzzle-kpi-label">Lives</span>
              <span className="puzzle-kpi-value">1</span>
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
              {starting ? 'Starting Streak…' : '🔥 Start Streak'}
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

  if (phase === 'ended' && run) {
    return (
      <div className="puzzles-workspace" data-testid="puzzle-streak-summary">
        <div className="puzzles-board-col">
          <div className="puzzle-card puzzle-run-hero">
            <h2>Streak Complete!</h2>
            <div className="puzzle-kpi-row">
              <div className="puzzle-kpi-tile">
                <span className="puzzle-kpi-label">Final Streak</span>
                <span className="puzzle-kpi-value accent" data-testid="streak-final-score">
                  🔥 {run.score}
                </span>
              </div>
              <div className="puzzle-kpi-tile">
                <span className="puzzle-kpi-label">Personal Best</span>
                <span className="puzzle-kpi-value good" data-testid="streak-personal-best">
                  {personalBest}
                  {isNewBest ? ' ★' : ''}
                </span>
              </div>
            </div>

            {missedPuzzle && (
              <div className="puzzle-solution-box" data-testid="streak-missed-puzzle">
                <span className="puzzle-solution-label">Missed Puzzle</span>
                <div className="puzzle-meta-row">
                  <button
                    type="button"
                    className="puzzle-link-btn"
                    onClick={() => onNavigate(`/puzzles/${encodeURIComponent(missedPuzzle.id)}`)}
                  >
                    Review Puzzle #{missedPuzzle.id} (Rating {missedPuzzle.rating})
                  </button>
                  <button
                    type="button"
                    className="puzzle-btn"
                    onClick={() => onAnalyzeFen(missedPuzzle.fen)}
                  >
                    🔬 Analyze
                  </button>
                </div>
                {(missedPuzzle.solution?.length || missedPuzzle.expectedUci) && (
                  <span className="puzzle-solution-moves">
                    Best line:{' '}
                    {missedPuzzle.solution?.length
                      ? missedPuzzle.solution.join(' ')
                      : missedPuzzle.expectedUci}
                  </span>
                )}
              </div>
            )}

            {solvedHistory.length > 0 && (
              <div>
                <h3 className="puzzle-card-title">Solved This Run ({solvedHistory.length})</h3>
                <div className="puzzle-run-history">
                  {solvedHistory.map((item) => (
                    <button
                      key={item.id}
                      type="button"
                      className="puzzle-run-chip solved"
                      onClick={() => onNavigate(`/puzzles/${encodeURIComponent(item.id)}`)}
                    >
                      ✓ #{item.id} ({item.rating})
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
                🔥 New Streak
              </button>
              <button
                type="button"
                className="puzzle-btn"
                onClick={() => onNavigate('/puzzles')}
              >
                Back to Puzzles
              </button>
            </div>
          </div>
        </div>
        <div className="puzzles-sidebar">{renderLeaderboard()}</div>
      </div>
    );
  }

  return (
    <div className="puzzles-workspace" data-testid="puzzle-streak-active">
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

      <aside className="puzzles-sidebar" aria-label="Puzzle Streak status">
        <div className="puzzle-card">
          <div className="puzzle-kpi-row">
            <div className="puzzle-kpi-tile">
              <span className="puzzle-kpi-label">Streak</span>
              <span className="puzzle-kpi-value accent" data-testid="streak-counter">
                🔥 {run?.score ?? 0}
              </span>
            </div>
            <div className="puzzle-kpi-tile">
              <span className="puzzle-kpi-label">Personal Best</span>
              <span className="puzzle-kpi-value" data-testid="streak-best-live">
                {personalBest}
              </span>
            </div>
          </div>
        </div>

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

        {solvedHistory.length > 0 && (
          <section className="puzzle-card">
            <h3 className="puzzle-card-title">Solved ({solvedHistory.length})</h3>
            <div className="puzzle-run-history">
              {solvedHistory.slice(-12).map((item) => (
                <span key={item.id} className="puzzle-run-chip solved">
                  ✓ {item.rating}
                </span>
              ))}
            </div>
          </section>
        )}

        <div className="puzzle-card">
          <button type="button" className="puzzle-btn puzzle-btn-full" onClick={handleEndEarly}>
            End Streak
          </button>
        </div>
      </aside>
    </div>
  );
}

export default PuzzleStreak;
