import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Chess } from 'chess.js';
import ChessBoard, { type ChessBoardHandle } from '@/features/board/ChessBoard';
import {
  QUICK_THEME_PILLS,
  formatRatingDelta,
  formatSetupMove,
  formatThemeLabel,
  getDailyPuzzle,
  getNextPuzzle,
  getPuzzleById,
  getPuzzleHint,
  getThemes,
  submitPuzzleStep,
  type PuzzleCurrentUser,
  type PuzzlePayload,
  type PuzzleRatingChange,
  type PuzzleStepMode,
  type PuzzleTheme,
  type PuzzleUserRating,
} from './puzzleApi';
import './puzzles.css';

export interface PuzzleTrainerProps {
  daily?: boolean;
  puzzleId?: string;
  initialTheme?: string;
  onThemeApplied?: () => void;
  currentUser: PuzzleCurrentUser | null;
  onNavigate: (path: string) => void;
  onAnalyzeFen: (fen: string) => void;
  onOpenAuth: (mode: 'login' | 'register') => void;
}

type TrainerStatus = 'playing' | 'continuing' | 'solved' | 'failed';

function normalizeSolutionMoves(fenAfterSetup: string, rawSolution: string[], setupMove: string): string[] {
  if (!rawSolution.length) return [];
  try {
    const chess = new Chess(fenAfterSetup);
    const first = rawSolution[0];
    if (first === setupMove && first.length >= 4) {
      const legalFirst = chess.moves({ verbose: true }).some(
        (m) => m.from + m.to + (m.promotion || '') === first,
      );
      if (!legalFirst) {
        return rawSolution.slice(1);
      }
    }
  } catch {
    // Fall back to raw solution array.
  }
  return rawSolution;
}

function formatSolutionLine(fenAfterSetup: string, uciMoves: string[]): string {
  if (!uciMoves.length) return '';
  try {
    const chess = new Chess(fenAfterSetup);
    const tokens: string[] = [];
    for (const uci of uciMoves) {
      if (uci.length < 4) {
        tokens.push(uci);
        continue;
      }
      const from = uci.slice(0, 2);
      const to = uci.slice(2, 4);
      const promotion = uci[4] as 'q' | 'r' | 'b' | 'n' | undefined;
      const move = chess.move({ from, to, promotion: promotion || 'q' });
      if (!move) {
        tokens.push(uci);
        break;
      }
      tokens.push(move.san);
    }
    return tokens.join(' ');
  } catch {
    return uciMoves.join(' ');
  }
}

function pickGiveUpMoveUci(fen: string, avoidFromSquare: string | null): string | null {
  try {
    const chess = new Chess(fen);
    const moves = chess.moves({ verbose: true });
    if (!moves.length) return null;

    const scored = moves.map((m) => {
      const probe = new Chess(fen);
      const played = probe.move({ from: m.from, to: m.to, promotion: m.promotion });
      const isMate = Boolean(played && probe.isCheckmate());
      const isCheck = Boolean(played && probe.isCheck());
      const isCapture = Boolean(m.captured);
      const matchesHint = Boolean(avoidFromSquare && m.from === avoidFromSquare);
      // Lower score = less likely to accidentally match the tactical solution.
      const score =
        (isMate ? 1000 : 0) +
        (matchesHint ? 100 : 0) +
        (isCheck ? 20 : 0) +
        (isCapture ? 10 : 0);
      return {
        uci: m.from + m.to + (m.promotion || ''),
        score,
      };
    });
    scored.sort((a, b) => a.score - b.score);
    return scored[0]?.uci ?? null;
  } catch {
    return null;
  }
}

export function PuzzleTrainer({
  daily = false,
  puzzleId,
  initialTheme = '',
  onThemeApplied,
  currentUser,
  onNavigate,
  onAnalyzeFen,
  onOpenAuth,
}: PuzzleTrainerProps) {
  const isGuest = !currentUser;

  const [themes, setThemes] = useState<PuzzleTheme[]>([]);
  const [themesTotal, setThemesTotal] = useState<number>(0);
  const [selectedTheme, setSelectedTheme] = useState<string>(initialTheme);
  const [ratedMode, setRatedMode] = useState<'rated' | 'casual'>(
    currentUser && !puzzleId ? 'rated' : 'casual',
  );

  const [puzzle, setPuzzle] = useState<PuzzlePayload | null>(null);
  const [dailyMeta, setDailyMeta] = useState<{ date: string; alreadySolved: boolean } | null>(null);
  const [userRating, setUserRating] = useState<PuzzleUserRating | null>(null);
  const [ratingChange, setRatingChange] = useState<PuzzleRatingChange | null>(null);

  const [loading, setLoading] = useState<boolean>(true);
  const [error, setError] = useState<string | null>(null);
  const [status, setStatus] = useState<TrainerStatus>('playing');
  const [plyIndex, setPlyIndex] = useState<number>(0);
  const [submitting, setSubmitting] = useState<boolean>(false);
  const [hintSquare, setHintSquare] = useState<string | null>(null);
  const [hintUsed, setHintUsed] = useState<boolean>(false);
  const [hintLoading, setHintLoading] = useState<boolean>(false);
  const [revealedSolution, setRevealedSolution] = useState<string[] | null>(null);
  const [solutionShown, setSolutionShown] = useState<boolean>(false);
  const [isRetry, setIsRetry] = useState<boolean>(false);
  const [boardAttemptKey, setBoardAttemptKey] = useState<number>(0);
  const [currentFen, setCurrentFen] = useState<string>('');

  const boardApiRef = useRef<ChessBoardHandle | null>(null);
  const seenIdsRef = useRef<string[]>([]);
  const loadRequestIdRef = useRef<number>(0);
  const puzzleStartedAtRef = useRef<number>(Date.now());
  const solutionAppliedRef = useRef<boolean>(false);
  const mountedRef = useRef<boolean>(true);
  const ratedModeRef = useRef<'rated' | 'casual'>(ratedMode);
  ratedModeRef.current = ratedMode;
  const currentUserRef = useRef<PuzzleCurrentUser | null>(currentUser);
  currentUserRef.current = currentUser;

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  // Sync rated/casual default when auth state changes.
  useEffect(() => {
    if (!currentUser) {
      setRatedMode('casual');
    } else if (!puzzleId) {
      setRatedMode('rated');
    }
  }, [currentUser, puzzleId]);

  // Apply external drill-down theme passed from Dashboard.
  useEffect(() => {
    if (initialTheme) {
      setSelectedTheme(initialTheme);
      onThemeApplied?.();
    }
  }, [initialTheme, onThemeApplied]);

  // Fetch theme catalog once.
  useEffect(() => {
    const controller = new AbortController();
    getThemes({ isGuest, signal: controller.signal })
      .then((res) => {
        if (controller.signal.aborted || !mountedRef.current) return;
        setThemes(Array.isArray(res.themes) ? res.themes : []);
        setThemesTotal(typeof res.total === 'number' ? res.total : 0);
      })
      .catch(() => {
        // Non-fatal: quick pills remain usable even if themes list fails.
      });
    return () => controller.abort();
  }, [isGuest]);

  const resetPuzzleState = useCallback((nextPuzzle: PuzzlePayload) => {
    setPuzzle(nextPuzzle);
    setCurrentFen(nextPuzzle.fenAfterSetup);
    setStatus('playing');
    setPlyIndex(0);
    setSubmitting(false);
    setHintSquare(null);
    setHintUsed(false);
    setHintLoading(false);
    setRevealedSolution(null);
    setSolutionShown(false);
    setRatingChange(null);
    setIsRetry(false);
    solutionAppliedRef.current = false;
    puzzleStartedAtRef.current = Date.now();
    setBoardAttemptKey((k) => k + 1);
    if (!seenIdsRef.current.includes(nextPuzzle.id)) {
      seenIdsRef.current = [...seenIdsRef.current.slice(-24), nextPuzzle.id];
    }
  }, []);

  const loadPuzzle = useCallback(
    async (opts?: {
      themeOverride?: string;
      modeOverride?: 'rated' | 'casual';
      forceNext?: boolean;
      signal?: AbortSignal;
    }) => {
      const reqId = ++loadRequestIdRef.current;
      setLoading(true);
      setError(null);

      const themeToUse = opts?.themeOverride !== undefined ? opts.themeOverride : selectedTheme;
      const modeToUse = opts?.modeOverride !== undefined ? opts.modeOverride : ratedModeRef.current;

      try {
        if (daily && !opts?.forceNext) {
          const res = await getDailyPuzzle({ isGuest, signal: opts?.signal });
          if (reqId !== loadRequestIdRef.current || !mountedRef.current) return;
          setDailyMeta({ date: res.date, alreadySolved: Boolean(res.alreadySolved) });
          resetPuzzleState(res.puzzle);
        } else if (puzzleId && !opts?.forceNext) {
          const res = await getPuzzleById(puzzleId, { isGuest, signal: opts?.signal });
          if (reqId !== loadRequestIdRef.current || !mountedRef.current) return;
          setDailyMeta(null);
          resetPuzzleState(res.puzzle);
        } else {
          const res = await getNextPuzzle(
            {
              theme: themeToUse || undefined,
              mode: currentUserRef.current ? modeToUse : 'casual',
              exclude: seenIdsRef.current,
            },
            { isGuest, signal: opts?.signal },
          );
          if (reqId !== loadRequestIdRef.current || !mountedRef.current) return;
          setDailyMeta(null);
          if (res.userRating !== undefined) {
            setUserRating(res.userRating);
          }
          resetPuzzleState(res.puzzle);
        }
      } catch (err: unknown) {
        if (opts?.signal?.aborted || reqId !== loadRequestIdRef.current || !mountedRef.current) {
          return;
        }
        setError(err instanceof Error ? err.message : 'Failed to load puzzle');
      } finally {
        if (reqId === loadRequestIdRef.current && mountedRef.current) {
          setLoading(false);
        }
      }
    },
    [daily, puzzleId, selectedTheme, isGuest, resetPuzzleState],
  );

  // Reload whenever route mode (daily / puzzleId) or theme selection changes.
  useEffect(() => {
    const controller = new AbortController();
    void loadPuzzle({ signal: controller.signal });
    return () => controller.abort();
  }, [daily, puzzleId, selectedTheme, loadPuzzle]);

  const handleBoardReady = useCallback((api: ChessBoardHandle) => {
    boardApiRef.current = api;
  }, []);

  const effectiveStepMode: PuzzleStepMode = useMemo(() => {
    if (isRetry) return 'casual';
    if (daily) return 'daily';
    if (!currentUser) return 'casual';
    return ratedMode;
  }, [isRetry, daily, currentUser, ratedMode]);

  const applySolutionToBoard = useCallback(
    (solutionMoves: string[], startPly: number, activePuzzle: PuzzlePayload) => {
      if (solutionAppliedRef.current) return;
      const api = boardApiRef.current;
      if (!api) return;
      const normalized = normalizeSolutionMoves(
        activePuzzle.fenAfterSetup,
        solutionMoves,
        activePuzzle.setupMove,
      );
      const remaining = normalized.slice(startPly);
      for (const uci of remaining) {
        if (!api.applyExternalMove(uci)) {
          break;
        }
      }
      solutionAppliedRef.current = true;
      setCurrentFen(api.getCurrentFen());
    },
    [],
  );

  const handleMove = useCallback(
    (uci: string) => {
      if (!puzzle || submitting || status === 'solved' || status === 'failed') {
        boardApiRef.current?.rollbackLastMove();
        return;
      }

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
          mode: effectiveStepMode,
          hintUsed,
          timeMs: elapsedMs,
        },
        { isGuest },
      )
        .then((res) => {
          if (!mountedRef.current) return;

          if (res.ratingChange) {
            setRatingChange(res.ratingChange);
            setUserRating((prev) => ({
              rating: res.ratingChange!.after,
              rd: prev?.rd ?? 80,
              games: (prev?.games ?? 0) + 1,
            }));
          }

          if (res.correct) {
            setHintSquare(null);
            if (res.complete) {
              setStatus('solved');
              if (res.solution && res.solution.length > 0) {
                setRevealedSolution(
                  normalizeSolutionMoves(
                    activePuzzle.fenAfterSetup,
                    res.solution,
                    activePuzzle.setupMove,
                  ),
                );
              }
              if (daily) {
                setDailyMeta((prev) => (prev ? { ...prev, alreadySolved: true } : prev));
              }
              setCurrentFen(res.fenAfter || boardApiRef.current?.getCurrentFen() || activePuzzle.fenAfterSetup);
            } else {
              setStatus('continuing');
              setPlyIndex(res.nextPlyIndex);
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
              setCurrentFen(res.fenAfter || boardApiRef.current?.getCurrentFen() || activePuzzle.fenAfterSetup);
            }
          } else {
            // Wrong move: roll back optimistic move on board so position is clean for retry/solution.
            boardApiRef.current?.rollbackLastMove();
            setStatus('failed');
            const sol =
              res.solution && res.solution.length > 0
                ? normalizeSolutionMoves(
                    activePuzzle.fenAfterSetup,
                    res.solution,
                    activePuzzle.setupMove,
                  )
                : res.expectedUci
                  ? [res.expectedUci]
                  : null;
            if (sol) {
              setRevealedSolution(sol);
            }
            setCurrentFen(boardApiRef.current?.getCurrentFen() || activePuzzle.fenAfterSetup);
          }
        })
        .catch((err: unknown) => {
          if (!mountedRef.current) return;
          boardApiRef.current?.rollbackLastMove();
          setError(err instanceof Error ? err.message : 'Could not verify move');
        })
        .finally(() => {
          if (mountedRef.current) {
            setSubmitting(false);
          }
        });
    },
    [puzzle, submitting, status, plyIndex, effectiveStepMode, hintUsed, isGuest, daily],
  );

  const handleHint = useCallback(() => {
    if (!puzzle || hintLoading || status === 'solved' || status === 'failed') return;
    setHintLoading(true);
    setError(null);
    void getPuzzleHint(puzzle.id, plyIndex, { isGuest })
      .then((res) => {
        if (!mountedRef.current) return;
        setHintSquare(res.fromSquare);
        setHintUsed(true);
      })
      .catch((err: unknown) => {
        if (!mountedRef.current) return;
        setError(err instanceof Error ? err.message : 'Failed to fetch hint');
      })
      .finally(() => {
        if (mountedRef.current) setHintLoading(false);
      });
  }, [puzzle, plyIndex, hintLoading, status, isGuest]);

  const handleViewSolution = useCallback(() => {
    if (!puzzle || submitting) return;

    if (revealedSolution && revealedSolution.length > 0) {
      setSolutionShown(true);
      applySolutionToBoard(revealedSolution, plyIndex, puzzle);
      return;
    }

    // Giving up before making a wrong move: query server with a non-solution legal move to reveal solution.
    const boardFen = boardApiRef.current?.getCurrentFen() || currentFen || puzzle.fenAfterSetup;
    const giveUpUci = pickGiveUpMoveUci(boardFen, hintSquare) || '0000';
    setSubmitting(true);
    setError(null);

    void submitPuzzleStep(
      puzzle.id,
      {
        uci: giveUpUci,
        plyIndex,
        mode: effectiveStepMode,
        hintUsed: true,
        timeMs: Math.max(0, Date.now() - puzzleStartedAtRef.current),
      },
      { isGuest },
    )
      .then((res) => {
        if (!mountedRef.current) return;
        if (res.ratingChange) {
          setRatingChange(res.ratingChange);
          setUserRating((prev) => ({
            rating: res.ratingChange!.after,
            rd: prev?.rd ?? 80,
            games: (prev?.games ?? 0) + 1,
          }));
        }
        const sol =
          res.solution && res.solution.length > 0
            ? normalizeSolutionMoves(puzzle.fenAfterSetup, res.solution, puzzle.setupMove)
            : res.expectedUci
              ? [res.expectedUci]
              : [giveUpUci];
        setStatus('failed');
        setRevealedSolution(sol);
        setSolutionShown(true);
        applySolutionToBoard(sol, plyIndex, puzzle);
      })
      .catch((err: unknown) => {
        if (!mountedRef.current) return;
        setError(err instanceof Error ? err.message : 'Failed to load solution');
      })
      .finally(() => {
        if (mountedRef.current) setSubmitting(false);
      });
  }, [
    puzzle,
    submitting,
    revealedSolution,
    plyIndex,
    currentFen,
    hintSquare,
    effectiveStepMode,
    isGuest,
    applySolutionToBoard,
  ]);

  const handleRetry = useCallback(() => {
    if (!puzzle) return;
    setStatus('playing');
    setPlyIndex(0);
    setHintSquare(null);
    setSolutionShown(false);
    setIsRetry(true);
    setError(null);
    solutionAppliedRef.current = false;
    puzzleStartedAtRef.current = Date.now();
    setCurrentFen(puzzle.fenAfterSetup);
    setBoardAttemptKey((k) => k + 1);
  }, [puzzle]);

  const handleNextPuzzle = useCallback(() => {
    if (daily || puzzleId) {
      onNavigate('/puzzles');
      return;
    }
    void loadPuzzle({ forceNext: true });
  }, [daily, puzzleId, onNavigate, loadPuzzle]);

  const handleAnalyze = useCallback(() => {
    const fen = boardApiRef.current?.getCurrentFen() || currentFen || puzzle?.fenAfterSetup;
    if (fen) {
      onAnalyzeFen(fen);
    }
  }, [currentFen, puzzle, onAnalyzeFen]);

  const handleThemeChange = useCallback(
    (nextTheme: string) => {
      setSelectedTheme(nextTheme);
      if (daily || puzzleId) {
        onNavigate('/puzzles');
      }
    },
    [daily, puzzleId, onNavigate],
  );

  const handleModeToggle = useCallback(
    (nextMode: 'rated' | 'casual') => {
      if (nextMode === 'rated' && !currentUser) return;
      setRatedMode(nextMode);
    },
    [currentUser],
  );

  const sideLabel = puzzle?.toMove === 'b' ? 'Black' : 'White';
  const showPostSolveMetadata = status === 'solved' || status === 'failed';
  const formattedSolution = useMemo(() => {
    if (!puzzle || !revealedSolution || !revealedSolution.length) return '';
    return formatSolutionLine(puzzle.fenAfterSetup, revealedSolution);
  }, [puzzle, revealedSolution]);

  const statusHeading = useMemo(() => {
    if (status === 'solved') return 'Solved!';
    if (status === 'failed') return 'Not quite — try again or view solution';
    if (status === 'continuing') return 'Good move! Keep going…';
    return `Find the best move for ${sideLabel}`;
  }, [status, sideLabel]);

  if (loading && !puzzle) {
    return (
      <div className="puzzle-card puzzle-loading" role="status">
        Loading {daily ? 'daily puzzle' : puzzleId ? `puzzle #${puzzleId}` : 'puzzle'}…
      </div>
    );
  }

  if (error && !puzzle) {
    return (
      <div className="puzzle-card">
        <div className="puzzle-error-banner" role="alert">
          <span>{error}</span>
          <button
            type="button"
            className="puzzle-btn puzzle-btn-primary"
            onClick={() => void loadPuzzle()}
          >
            Try Again
          </button>
        </div>
      </div>
    );
  }

  if (!puzzle) {
    return (
      <div className="puzzle-card puzzle-empty">
        No puzzle available for this filter.
      </div>
    );
  }

  return (
    <div className="puzzles-workspace" data-testid="puzzle-trainer">
      <div className="puzzles-board-col">
        <ChessBoard
          key={`${puzzle.id}-${boardAttemptKey}`}
          mode="play"
          myColor={puzzle.toMove}
          startFen={puzzle.fenAfterSetup}
          readOnly={status === 'solved' || status === 'failed' || submitting}
          syncGlobalState={false}
          onPlayMove={handleMove}
          onBoardReady={handleBoardReady}
        />
      </div>

      <aside className="puzzles-sidebar" aria-label="Puzzle controls and details">
        {/* Turn & Status Banner */}
        <div
          className={`puzzle-turn-banner status-${status}`}
          role="status"
          aria-live="polite"
          data-testid="puzzle-status-banner"
        >
          <div className={`puzzle-turn-swatch side-${puzzle.toMove}`} aria-hidden="true">
            {puzzle.toMove === 'w' ? '♔' : '♚'}
          </div>
          <div className="puzzle-turn-copy">
            <p className="puzzle-turn-title">{statusHeading}</p>
            <div className="puzzle-turn-sub">
              {daily && dailyMeta && (
                <span className="puzzle-daily-badge">
                  Daily Puzzle · {dailyMeta.date}
                </span>
              )}
              {daily && dailyMeta?.alreadySolved && (
                <span className="puzzle-solved-pill">✓ Solved today</span>
              )}
              {puzzle.setupMove && (
                <span className="puzzle-setup-chip">
                  Setup: {formatSetupMove(puzzle.setupMove)}
                </span>
              )}
              {status !== 'playing' && (
                <span>Find the best move for {sideLabel}</span>
              )}
            </div>
          </div>
        </div>

        {hintSquare && (
          <div className="puzzle-hint-banner" data-testid="puzzle-hint-banner">
            <span aria-hidden="true">💡</span>
            <span>Try moving the piece on {hintSquare}</span>
          </div>
        )}

        {solutionShown && formattedSolution && (
          <div className="puzzle-solution-box" data-testid="puzzle-solution-box">
            <span className="puzzle-solution-label">Solution</span>
            <span className="puzzle-solution-moves">{formattedSolution}</span>
          </div>
        )}

        {error && (
          <div className="puzzle-error-banner" role="alert">
            <span>{error}</span>
          </div>
        )}

        {/* Live Puzzle Rating Card / Guest CTA */}
        <section className="puzzle-card" aria-label="Puzzle rating">
          <h3 className="puzzle-card-title">Puzzle Rating</h3>
          {currentUser ? (
            <div className="puzzle-rating-card" data-testid="puzzle-rating-card">
              <div className="puzzle-rating-main">
                <span className="puzzle-rating-value">
                  {userRating ? userRating.rating : '—'}
                  {userRating && (userRating.games < 5 || userRating.rd >= 110) ? '?' : ''}
                </span>
                {userRating && (
                  <span className="puzzle-rating-rd">RD ±{userRating.rd}</span>
                )}
              </div>
              {ratingChange && (
                <span
                  key={`${puzzle.id}-${ratingChange.after}-${ratingChange.delta}`}
                  className={`puzzle-rating-delta ${
                    ratingChange.delta > 0
                      ? 'delta-pos'
                      : ratingChange.delta < 0
                        ? 'delta-neg'
                        : 'delta-zero'
                  }`}
                  data-testid="puzzle-rating-delta"
                >
                  {formatRatingDelta(ratingChange.delta)}
                </span>
              )}
            </div>
          ) : (
            <div className="puzzle-guest-cta" data-testid="puzzle-guest-cta">
              <p>Sign in to track rated puzzle Elo, view theme stats, and climb the leaderboards.</p>
              <div className="puzzle-guest-cta-actions">
                <button
                  type="button"
                  className="puzzle-btn puzzle-btn-primary"
                  onClick={() => onOpenAuth('register')}
                >
                  Sign in to track rated puzzle Elo
                </button>
                <button
                  type="button"
                  className="puzzle-btn"
                  onClick={() => onOpenAuth('login')}
                >
                  Log in
                </button>
              </div>
            </div>
          )}
        </section>

        {/* Rated / Casual Toggle */}
        {!daily && (
          <section className="puzzle-card" aria-label="Scoring mode">
            <h3 className="puzzle-card-title">Mode</h3>
            <div className="puzzle-mode-toggle" role="group" aria-label="Rated or casual mode">
              <button
                type="button"
                className={`puzzle-toggle-btn ${ratedMode === 'rated' ? 'active' : ''}`}
                disabled={!currentUser}
                aria-pressed={ratedMode === 'rated'}
                title={!currentUser ? 'Sign in to play rated puzzles' : 'Rated puzzles update your puzzle Elo'}
                onClick={() => handleModeToggle('rated')}
              >
                Rated
              </button>
              <button
                type="button"
                className={`puzzle-toggle-btn ${ratedMode === 'casual' ? 'active' : ''}`}
                aria-pressed={ratedMode === 'casual'}
                onClick={() => handleModeToggle('casual')}
              >
                Casual
              </button>
            </div>
          </section>
        )}

        {/* Action Buttons */}
        <section className="puzzle-card" aria-label="Puzzle actions">
          <div className="puzzle-actions-grid">
            <button
              type="button"
              className="puzzle-btn"
              disabled={hintLoading || status === 'solved' || status === 'failed'}
              onClick={handleHint}
            >
              {hintLoading ? 'Hint…' : '💡 Hint'}
            </button>
            <button
              type="button"
              className="puzzle-btn"
              disabled={submitting || (status === 'solved' && !revealedSolution)}
              onClick={handleViewSolution}
            >
              👁 View Solution
            </button>
            <button
              type="button"
              className="puzzle-btn"
              disabled={submitting}
              onClick={handleRetry}
            >
              ↺ Retry
            </button>
            <button
              type="button"
              className="puzzle-btn"
              onClick={handleAnalyze}
            >
              🔬 Analyze Position
            </button>
            <button
              type="button"
              className="puzzle-btn puzzle-btn-primary puzzle-btn-full"
              disabled={loading}
              onClick={handleNextPuzzle}
            >
              {daily || puzzleId ? 'More Puzzles →' : 'Next Puzzle →'}
            </button>
          </div>
        </section>

        {/* Theme Selector */}
        <section className="puzzle-card" aria-label="Puzzle theme selector">
          <h3 className="puzzle-card-title">Theme</h3>
          <div className="puzzle-theme-controls">
            <select
              className="puzzle-select"
              aria-label="Puzzle theme"
              value={selectedTheme}
              onChange={(e) => handleThemeChange(e.target.value)}
            >
              <option value="">
                All Themes{themesTotal > 0 ? ` (${themesTotal})` : ''}
              </option>
              {themes.map((t) => (
                <option key={t.id} value={t.id}>
                  {t.label || formatThemeLabel(t.id)} ({t.count})
                </option>
              ))}
            </select>
            <div className="puzzle-pills" aria-label="Quick theme filters">
              {QUICK_THEME_PILLS.map((pill) => (
                <button
                  key={pill.id || 'all'}
                  type="button"
                  className={`puzzle-pill ${selectedTheme === pill.id ? 'active' : ''}`}
                  aria-pressed={selectedTheme === pill.id}
                  onClick={() => handleThemeChange(pill.id)}
                >
                  {pill.label}
                </button>
              ))}
            </div>
          </div>
        </section>

        {/* Puzzle Metadata Card */}
        <section className="puzzle-card" aria-label="Puzzle details" data-testid="puzzle-metadata-card">
          <h3 className="puzzle-card-title">Puzzle Details</h3>
          <div className="puzzle-meta-list">
            <div className="puzzle-meta-row">
              <span className="puzzle-meta-label">Puzzle ID</span>
              <button
                type="button"
                className="puzzle-link-btn"
                onClick={() => onNavigate(`/puzzles/${encodeURIComponent(puzzle.id)}`)}
              >
                #{puzzle.id}
              </button>
            </div>
            <div className="puzzle-meta-row">
              <span className="puzzle-meta-label">Rating</span>
              <span className="puzzle-meta-val">{puzzle.rating}</span>
            </div>
            <div className="puzzle-meta-row">
              <span className="puzzle-meta-label">Length</span>
              <span className="puzzle-meta-val">
                {Math.max(1, Math.ceil(puzzle.solutionPlies / 2))}{' '}
                {Math.ceil(puzzle.solutionPlies / 2) === 1 ? 'move' : 'moves'}
              </span>
            </div>
            {showPostSolveMetadata && puzzle.openingTags && (
              <div className="puzzle-meta-row">
                <span className="puzzle-meta-label">Opening</span>
                <span className="puzzle-meta-val">{puzzle.openingTags.replace(/_/g, ' ')}</span>
              </div>
            )}
            {showPostSolveMetadata && puzzle.themes.length > 0 && (
              <div>
                <span className="puzzle-meta-label">Themes</span>
                <div className="puzzle-tags" data-testid="puzzle-theme-tags">
                  {puzzle.themes.map((th) => (
                    <button
                      key={th}
                      type="button"
                      className="puzzle-tag"
                      onClick={() => handleThemeChange(th)}
                    >
                      {formatThemeLabel(th)}
                    </button>
                  ))}
                </div>
              </div>
            )}
          </div>
        </section>
      </aside>
    </div>
  );
}

export default PuzzleTrainer;
