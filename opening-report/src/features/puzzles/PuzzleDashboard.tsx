import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  PuzzleApiError,
  formatRatingDelta,
  formatShortTimestamp,
  formatThemeLabel,
  getPuzzleDashboard,
  type PuzzleCurrentUser,
  type PuzzleDashboardResponse,
} from './puzzleApi';
import './puzzles.css';

export interface PuzzleDashboardProps {
  currentUser: PuzzleCurrentUser | null;
  onNavigate: (path: string) => void;
  onDrillTheme: (themeId: string) => void;
  onOpenAuth: (mode: 'login' | 'register') => void;
}

function progressTone(pct: number): 'good' | 'warn' | 'bad' {
  if (pct >= 70) return 'good';
  if (pct >= 45) return 'warn';
  return 'bad';
}

export function PuzzleDashboard({
  currentUser,
  onNavigate,
  onDrillTheme,
  onOpenAuth,
}: PuzzleDashboardProps) {
  const isGuest = !currentUser;
  const [data, setData] = useState<PuzzleDashboardResponse | null>(null);
  const [loading, setLoading] = useState<boolean>(true);
  const [error, setError] = useState<string | null>(null);
  const [authRequired, setAuthRequired] = useState<boolean>(false);
  const mountedRef = useRef<boolean>(true);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  const fetchDashboard = useCallback(
    async (signal?: AbortSignal) => {
      setLoading(true);
      setError(null);
      setAuthRequired(false);
      try {
        const res = await getPuzzleDashboard({ isGuest, signal });
        if (signal?.aborted || !mountedRef.current) return;
        setData(res);
      } catch (err: unknown) {
        if (signal?.aborted || !mountedRef.current) return;
        if (err instanceof PuzzleApiError && err.status === 401) {
          setAuthRequired(true);
          setData(null);
        } else {
          setError(err instanceof Error ? err.message : 'Failed to load puzzle dashboard');
        }
      } finally {
        if (!signal?.aborted && mountedRef.current) {
          setLoading(false);
        }
      }
    },
    [isGuest],
  );

  useEffect(() => {
    const controller = new AbortController();
    void fetchDashboard(controller.signal);
    return () => controller.abort();
  }, [fetchDashboard, currentUser?.id]);

  const winRatePct = useMemo(() => {
    if (!data) return 0;
    const total = data.rating.wins + data.rating.losses;
    if (total === 0) return 0;
    return Math.round((data.rating.wins / total) * 100);
  }, [data]);

  if (loading && !data) {
    return (
      <div className="puzzle-card puzzle-loading" role="status">
        Loading puzzle dashboard…
      </div>
    );
  }

  if (authRequired) {
    return (
      <div className="puzzle-card puzzle-run-hero" data-testid="puzzle-dashboard-auth">
        <h2>📊 Puzzle Dashboard</h2>
        <p>Sign in to track your Glicko-2 puzzle rating, theme accuracy, and recent puzzle history.</p>
        <div className="puzzle-guest-cta-actions">
          <button
            type="button"
            className="puzzle-btn puzzle-btn-primary"
            onClick={() => onOpenAuth('register')}
          >
            Create Account
          </button>
          <button
            type="button"
            className="puzzle-btn"
            onClick={() => onOpenAuth('login')}
          >
            Sign In
          </button>
        </div>
      </div>
    );
  }

  if (error && !data) {
    return (
      <div className="puzzle-card">
        <div className="puzzle-error-banner" role="alert">
          <span>{error}</span>
          <button
            type="button"
            className="puzzle-btn puzzle-btn-primary"
            onClick={() => void fetchDashboard()}
          >
            Retry
          </button>
        </div>
      </div>
    );
  }

  if (!data) {
    return (
      <div className="puzzle-card puzzle-empty">
        No puzzle statistics available yet.
      </div>
    );
  }

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: '16px' }} data-testid="puzzle-dashboard">
      {!currentUser && (
        <div className="puzzle-card puzzle-guest-cta">
          <p>
            Playing as guest — sign in to save your rated puzzle Elo and sync progress across devices.
          </p>
          <div className="puzzle-guest-cta-actions">
            <button
              type="button"
              className="puzzle-btn puzzle-btn-primary"
              onClick={() => onOpenAuth('register')}
            >
              Sign in to track rated puzzle Elo
            </button>
          </div>
        </div>
      )}

      {/* Top Grid: Rating Summary + Best Streak / Storm Badges */}
      <div className="puzzle-dashboard-grid">
        <section className="puzzle-card" aria-label="Puzzle rating summary" data-testid="dashboard-rating-card">
          <div className="puzzle-section-heading">
            <h2>Puzzle Rating</h2>
            <button
              type="button"
              className="puzzle-btn puzzle-btn-primary"
              onClick={() => onNavigate('/puzzles')}
            >
              Train Puzzles →
            </button>
          </div>
          <div className="puzzle-rating-main" style={{ marginBottom: '14px' }}>
            <span className="puzzle-rating-value" data-testid="dashboard-rating-value">
              {data.rating.rating}
              {data.rating.provisional ? '?' : ''}
            </span>
            <span className="puzzle-rating-rd">
              RD ±{data.rating.rd} · {data.rating.games} rated{' '}
              {data.rating.games === 1 ? 'puzzle' : 'puzzles'}
            </span>
          </div>
          <div className="puzzle-kpi-row">
            <div className="puzzle-kpi-tile">
              <span className="puzzle-kpi-label">Solved</span>
              <span className="puzzle-kpi-value good">{data.rating.wins}</span>
            </div>
            <div className="puzzle-kpi-tile">
              <span className="puzzle-kpi-label">Failed</span>
              <span className="puzzle-kpi-value">{data.rating.losses}</span>
            </div>
            <div className="puzzle-kpi-tile">
              <span className="puzzle-kpi-label">Accuracy</span>
              <span className="puzzle-kpi-value accent">{winRatePct}%</span>
            </div>
          </div>
        </section>

        <section className="puzzle-card" aria-label="Personal best badges">
          <div className="puzzle-section-heading">
            <h2>Personal Bests</h2>
            <button
              type="button"
              className="puzzle-btn"
              onClick={() => onNavigate('/puzzles/daily')}
            >
              ☀ Daily Puzzle
            </button>
          </div>
          <div className="puzzle-badges-grid">
            <div className="puzzle-badge-card" data-testid="dashboard-best-streak">
              <div className="puzzle-badge-card-top">
                <span aria-hidden="true">🔥</span>
                <span>Best Streak</span>
              </div>
              <div className="puzzle-badge-score">{data.bestStreak}</div>
              <button
                type="button"
                className="puzzle-btn"
                onClick={() => onNavigate('/puzzles/streak')}
              >
                Play Streak →
              </button>
            </div>

            <div className="puzzle-badge-card" data-testid="dashboard-best-storm">
              <div className="puzzle-badge-card-top">
                <span aria-hidden="true">⚡</span>
                <span>Best Storm</span>
              </div>
              <div className="puzzle-badge-score">{data.bestStorm}</div>
              <button
                type="button"
                className="puzzle-btn"
                onClick={() => onNavigate('/puzzles/storm')}
              >
                Play Storm →
              </button>
            </div>
          </div>
        </section>
      </div>

      {/* Theme Performance Progress Bars */}
      <section className="puzzle-card" aria-label="Theme performance" data-testid="dashboard-themes">
        <div className="puzzle-section-heading">
          <h2>Theme Performance</h2>
          <span className="puzzle-meta-label">Click any theme to drill it</span>
        </div>
        {data.byTheme.length === 0 ? (
          <div className="puzzle-empty">
            Solve puzzles to unlock your theme breakdown and pinpoint tactical weaknesses.
          </div>
        ) : (
          <div className="puzzle-themes-list">
            {data.byTheme.map((item) => (
              <button
                key={item.theme}
                type="button"
                className="puzzle-theme-row"
                onClick={() => onDrillTheme(item.theme)}
                data-testid={`dashboard-theme-${item.theme}`}
              >
                <div className="puzzle-theme-row-top">
                  <span>{formatThemeLabel(item.theme)}</span>
                  <span className="puzzle-theme-row-stats">
                    <strong>{item.pct}%</strong>
                    <span>
                      ({item.solved}✓ / {item.failed}✕)
                    </span>
                    <span>Drill →</span>
                  </span>
                </div>
                <progress
                  className={`puzzle-progress ${progressTone(item.pct)}`}
                  value={item.pct}
                  max={100}
                  aria-label={`${formatThemeLabel(item.theme)} accuracy ${item.pct}%`}
                />
              </button>
            ))}
          </div>
        )}
      </section>

      {/* Recent Puzzles Table */}
      <section className="puzzle-card" aria-label="Recent puzzles" data-testid="dashboard-recent">
        <div className="puzzle-section-heading">
          <h2>Recent Puzzles</h2>
        </div>
        {data.recent.length === 0 ? (
          <div className="puzzle-empty">No recent puzzle attempts yet.</div>
        ) : (
          <div className="puzzle-table-wrap">
            <table className="puzzle-table">
              <thead>
                <tr>
                  <th>Puzzle</th>
                  <th>Result</th>
                  <th>Rating</th>
                  <th>Delta</th>
                  <th>Themes</th>
                  <th>Mode</th>
                  <th>Date</th>
                </tr>
              </thead>
              <tbody>
                {data.recent.map((row, idx) => (
                  <tr key={`${row.puzzleId}-${row.createdAt}-${idx}`}>
                    <td data-label="Puzzle">
                      <button
                        type="button"
                        className="puzzle-link-btn"
                        onClick={() => onNavigate(`/puzzles/${encodeURIComponent(row.puzzleId)}`)}
                      >
                        #{row.puzzleId}
                      </button>
                    </td>
                    <td data-label="Result">
                      <span className={`puzzle-result-pill ${row.solved ? 'solved' : 'failed'}`}>
                        {row.solved ? 'Solved' : 'Failed'}
                      </span>
                    </td>
                    <td data-label="Rating">{row.rating}</td>
                    <td data-label="Delta">
                      {row.ratingDelta !== null && row.ratingDelta !== undefined ? (
                        <span
                          className={`puzzle-rating-delta ${
                            row.ratingDelta > 0
                              ? 'delta-pos'
                              : row.ratingDelta < 0
                                ? 'delta-neg'
                                : 'delta-zero'
                          }`}
                        >
                          {formatRatingDelta(row.ratingDelta)}
                        </span>
                      ) : (
                        '—'
                      )}
                    </td>
                    <td data-label="Themes">
                      <div className="puzzle-tags">
                        {row.themes.slice(0, 3).map((t) => (
                          <span key={t} className="puzzle-tag">
                            {formatThemeLabel(t)}
                          </span>
                        ))}
                      </div>
                    </td>
                    <td data-label="Mode">{row.mode}</td>
                    <td data-label="Date">{formatShortTimestamp(row.createdAt)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}

export default PuzzleDashboard;
