import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Chart, registerables, type ChartEvent, type ActiveElement } from 'chart.js';
import { createApiClient } from '@/api/client';
import { useWorkspaceStore } from '@/state/workspace';
import type { GameReviewResult, PlayMatch, PlayMove, ReviewKeyMoment, ReviewPly } from '@/types';

Chart.register(...registerables);

const api = createApiClient();

export interface GameReviewPanelProps {
  match: PlayMatch;
  moves: PlayMove[];
  viewPly: number | null;
  onSelectPly: (ply: number) => void;
  autoTriggerSignal?: number;
}

function clampEvalPawns(ply: ReviewPly): number {
  if (ply.mate !== null && ply.mate !== undefined) {
    return ply.mate > 0 ? 10 : -10;
  }
  const pawns = (ply.evalCp ?? 0) / 100;
  return Math.max(-10, Math.min(10, pawns));
}

function formatEvalLabel(ply: ReviewPly): string {
  if (ply.mate !== null && ply.mate !== undefined) {
    return ply.mate > 0 ? `M${ply.mate}` : `-M${Math.abs(ply.mate)}`;
  }
  const pawns = (ply.evalCp ?? 0) / 100;
  return `${pawns >= 0 ? '+' : ''}${pawns.toFixed(2)}`;
}

function formatMoveLabel(ply: number, san: string): string {
  const moveNum = Math.ceil(ply / 2);
  return ply % 2 === 1 ? `${moveNum}. ${san}` : `${moveNum}… ${san}`;
}

/**
 * GameReviewPanel — Post-game Stockfish 19 Computer Analysis panel:
 * - "Request Computer Analysis" button (`POST /api/play/match/{id}/review`)
 * - Live progress bar via WS `match.review.progress` + polling fallback
 * - White & Black Accuracy %, ACPL, Inaccuracies / Mistakes / Blunders
 * - Interactive clickable `chart.js` evaluation graph (±10 pawns)
 * - "Learn from your mistakes" / Key Moments list jumping directly to each ply
 */
export default function GameReviewPanel({
  match,
  moves,
  viewPly,
  onSelectPly,
  autoTriggerSignal = 0,
}: GameReviewPanelProps) {
  const review = useWorkspaceStore((s) => s.gameReviews[match.id] ?? null);
  const setGameReview = useWorkspaceStore((s) => s.setGameReview);
  const [requesting, setRequesting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const chartRef = useRef<Chart | null>(null);
  const mountedRef = useRef(true);
  const lastTriggerRef = useRef(autoTriggerSignal);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  // Hydrate any cached/existing review on mount.
  useEffect(() => {
    if (match.status !== 'finished') return;
    let cancelled = false;
    api
      .getGameReview(match.id)
      .then((res) => {
        if (!cancelled && res && res.status && res.status !== 'none') {
          setGameReview(match.id, res);
        }
      })
      .catch(() => {
        // Ignore initial lookup errors; user can still click Request Computer Analysis.
      });
    return () => {
      cancelled = true;
    };
  }, [match.id, match.status, setGameReview]);

  const handleRequestReview = useCallback(async () => {
    if (requesting) return;
    setRequesting(true);
    setError(null);
    try {
      const res: GameReviewResult = await api.startGameReview(match.id);
      if (!mountedRef.current) return;
      setGameReview(match.id, res);
    } catch (e) {
      if (!mountedRef.current) return;
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      if (mountedRef.current) setRequesting(false);
    }
  }, [match.id, requesting, setGameReview]);

  // Allow external trigger (e.g., MatchControls "Computer Analysis" button).
  useEffect(() => {
    if (autoTriggerSignal > lastTriggerRef.current) {
      lastTriggerRef.current = autoTriggerSignal;
      if (!review || review.status === 'none' || review.status === 'error') {
        void handleRequestReview();
      }
    }
  }, [autoTriggerSignal, review, handleRequestReview]);

  // Polling fallback while analysis is running in case WS progress/done drops.
  const isRunning = review?.status === 'running';
  useEffect(() => {
    if (!isRunning) return;
    const timer = window.setInterval(() => {
      api
        .getGameReview(match.id)
        .then((res) => {
          if (mountedRef.current && res && res.status !== 'none') {
            setGameReview(match.id, res);
          }
        })
        .catch(() => {});
    }, 1500);
    return () => window.clearInterval(timer);
  }, [isRunning, match.id, setGameReview]);

  const plies = useMemo(() => review?.plies ?? [], [review?.plies]);

  const keyMoments: ReviewKeyMoment[] = useMemo(() => {
    if (review?.keyMoments && review.keyMoments.length > 0) {
      return review.keyMoments;
    }
    return plies
      .filter((p) => ['blunder', 'mistake', 'inaccuracy'].includes(p.classification.toLowerCase()))
      .sort((a, b) => (b.cpLoss ?? 0) - (a.cpLoss ?? 0))
      .slice(0, 5)
      .map((p) => ({
        ply: p.ply,
        san: p.san,
        reason: `${p.classification} (${p.cpLoss} cp loss)`,
        bestMove: p.bestMove,
      }));
  }, [review?.keyMoments, plies]);

  // Render interactive chart.js evaluation graph when review is complete.
  useEffect(() => {
    if (chartRef.current) {
      chartRef.current.destroy();
      chartRef.current = null;
    }
    if (review?.status !== 'complete' || plies.length === 0) return;
    const canvas = canvasRef.current;
    if (!canvas) return;
    let ctx: CanvasRenderingContext2D | null = null;
    try {
      ctx = canvas.getContext('2d');
    } catch {
      ctx = null;
    }
    if (!ctx) return;

    const labels = plies.map((p) => formatMoveLabel(p.ply, p.san));
    const values = plies.map((p) => clampEvalPawns(p));
    const pointRadii = plies.map((p) => {
      if (viewPly === p.ply) return 5;
      const cls = p.classification.toLowerCase();
      if (cls === 'blunder') return 4;
      if (cls === 'mistake') return 3;
      return 0;
    });
    const pointColors = plies.map((p) => {
      if (viewPly === p.ply) return '#d6a85b';
      const cls = p.classification.toLowerCase();
      if (cls === 'blunder') return '#f87171';
      if (cls === 'mistake') return '#fbbf24';
      return '#7ca6d8';
    });

    chartRef.current = new Chart(ctx, {
      type: 'line',
      data: {
        labels,
        datasets: [
          {
            label: 'Evaluation (pawns)',
            data: values,
            borderColor: '#d6a85b',
            backgroundColor: 'rgba(214, 168, 91, 0.22)',
            fill: { target: 'origin', above: 'rgba(236, 233, 225, 0.28)', below: 'rgba(20, 22, 24, 0.55)' },
            tension: 0.2,
            borderWidth: 2,
            pointRadius: pointRadii,
            pointHoverRadius: 5,
            pointBackgroundColor: pointColors,
          },
        ],
      },
      options: {
        responsive: true,
        maintainAspectRatio: false,
        animation: false,
        interaction: { mode: 'index', intersect: false },
        onClick: (_event: ChartEvent, elements: ActiveElement[]) => {
          if (elements.length > 0) {
            const idx = elements[0].index;
            const target = plies[idx];
            if (target) onSelectPly(target.ply);
          }
        },
        plugins: {
          legend: { display: false },
          tooltip: {
            callbacks: {
              label: (item) => {
                const p = plies[item.dataIndex];
                if (!p) return '';
                return `${formatEvalLabel(p)} (${p.classification})`;
              },
            },
          },
        },
        scales: {
          x: {
            display: false,
          },
          y: {
            min: -10,
            max: 10,
            grid: {
              color: 'rgba(142, 148, 155, 0.16)',
            },
            ticks: {
              stepSize: 5,
              color: '#8e949b',
              font: { size: 10 },
            },
          },
        },
      },
    });

    return () => {
      if (chartRef.current) {
        chartRef.current.destroy();
        chartRef.current = null;
      }
    };
  }, [review?.status, plies, viewPly, onSelectPly]);

  if (match.status !== 'finished') return null;

  const status = review?.status ?? 'none';
  const totalPlies = review?.total || moves.length || 1;
  const completedPlies = review?.completed ?? 0;
  const progressPct = Math.min(100, Math.round((completedPlies / Math.max(1, totalPlies)) * 100));

  const activePlyObj = viewPly !== null ? plies.find((p) => p.ply === viewPly) : null;

  return (
    <section className="game-review-panel" aria-label="Computer analysis">
      <div className="game-review-header">
        <h4>Computer Analysis</h4>
        {status === 'complete' && (
          <span className="review-complete-badge">Stockfish 19</span>
        )}
      </div>

      {error && (
        <div className="play-inline-error" role="alert">
          {error}
        </div>
      )}

      {(status === 'none' || status === 'error') && (
        <div className="game-review-cta">
          {status === 'error' && review?.error && (
            <p className="review-error-msg">{review.error}</p>
          )}
          <p className="review-hint">
            Run full-game Stockfish evaluation for accuracy %, eval graph, and key mistake drill.
          </p>
          <button
            type="button"
            className="primary-btn request-review-btn"
            onClick={() => void handleRequestReview()}
            disabled={requesting || moves.length === 0}
          >
            {requesting
              ? 'Starting analysis…'
              : status === 'error'
                ? 'Retry Computer Analysis'
                : 'Request Computer Analysis'}
          </button>
        </div>
      )}

      {status === 'running' && (
        <div className="game-review-progress" role="status" aria-live="polite">
          <div className="review-progress-meta">
            <span>Analyzing game with Stockfish…</span>
            <strong>
              {completedPlies} / {totalPlies} ({progressPct}%)
            </strong>
          </div>
          <div className="review-progress-bar">
            <div className="review-progress-fill" style={{ width: `${progressPct}%` }} />
          </div>
        </div>
      )}

      {status === 'complete' && review && (
        <div className="game-review-results">
          <div className="review-accuracy-grid">
            <div className="review-side-card white">
              <span className="review-side-label">♔ {match.white.name}</span>
              <strong className="review-accuracy-val">
                {typeof review.whiteAccuracy === 'number' ? `${review.whiteAccuracy.toFixed(1)}%` : '—'}
              </strong>
              <small>ACPL: {review.whiteAcpl ?? '—'}</small>
              {review.summary?.white && (
                <div className="review-counts">
                  <span className="cnt-inacc" title="Inaccuracies">
                    ?! {review.summary.white.inaccuracies}
                  </span>
                  <span className="cnt-mistake" title="Mistakes">
                    ? {review.summary.white.mistakes}
                  </span>
                  <span className="cnt-blunder" title="Blunders">
                    ?? {review.summary.white.blunders}
                  </span>
                </div>
              )}
            </div>

            <div className="review-side-card black">
              <span className="review-side-label">♚ {match.black.name}</span>
              <strong className="review-accuracy-val">
                {typeof review.blackAccuracy === 'number' ? `${review.blackAccuracy.toFixed(1)}%` : '—'}
              </strong>
              <small>ACPL: {review.blackAcpl ?? '—'}</small>
              {review.summary?.black && (
                <div className="review-counts">
                  <span className="cnt-inacc" title="Inaccuracies">
                    ?! {review.summary.black.inaccuracies}
                  </span>
                  <span className="cnt-mistake" title="Mistakes">
                    ? {review.summary.black.mistakes}
                  </span>
                  <span className="cnt-blunder" title="Blunders">
                    ?? {review.summary.black.blunders}
                  </span>
                </div>
              )}
            </div>
          </div>

          {plies.length > 0 && (
            <div className="review-chart-block">
              <div className="review-chart-head">
                <span>Evaluation graph</span>
                {activePlyObj && (
                  <span className="review-active-eval">
                    {formatMoveLabel(activePlyObj.ply, activePlyObj.san)} ·{' '}
                    <strong>{formatEvalLabel(activePlyObj)}</strong>
                    {activePlyObj.bestMove ? ` · Best ${activePlyObj.bestMove}` : ''}
                  </span>
                )}
              </div>
              <div className="review-chart-wrap">
                <canvas
                  ref={canvasRef}
                  className="review-eval-canvas"
                  aria-label="Evaluation graph"
                />
              </div>
              <div className="review-ply-strip" aria-label="Jump to move evaluation">
                {plies.map((p) => (
                  <button
                    key={p.ply}
                    type="button"
                    className={`review-ply-chip cls-${p.classification.toLowerCase()} ${viewPly === p.ply ? 'active' : ''}`}
                    title={`${formatMoveLabel(p.ply, p.san)} (${formatEvalLabel(p)}, ${p.classification})`}
                    onClick={() => onSelectPly(p.ply)}
                  >
                    {formatMoveLabel(p.ply, p.san)}
                  </button>
                ))}
              </div>
            </div>
          )}

          <div className="review-mistakes-section">
            <h5>Learn from your mistakes</h5>
            {keyMoments.length === 0 ? (
              <p className="review-clean-game">Clean game — no major mistakes detected!</p>
            ) : (
              <ul className="review-moments-list">
                {keyMoments.map((moment) => {
                  const plyInfo = plies.find((p) => p.ply === moment.ply);
                  const cls = plyInfo?.classification?.toLowerCase() ?? 'mistake';
                  return (
                    <li key={`${moment.ply}-${moment.san}`}>
                      <button
                        type="button"
                        className={`review-moment-btn cls-${cls} ${viewPly === moment.ply ? 'active' : ''}`}
                        onClick={() => onSelectPly(moment.ply)}
                      >
                        <div className="moment-top">
                          <strong>{formatMoveLabel(moment.ply, moment.san)}</strong>
                          {moment.bestMove && (
                            <span className="moment-best">Best: {moment.bestMove}</span>
                          )}
                        </div>
                        <small className="moment-reason">{moment.reason}</small>
                      </button>
                    </li>
                  );
                })}
              </ul>
            )}
          </div>
        </div>
      )}
    </section>
  );
}
