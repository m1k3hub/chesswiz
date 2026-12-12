import { useCallback, useEffect, useState } from 'react';
import {
  PERF_META,
  PERF_ORDER,
  fetchUserGames,
  formatShortDate,
  getUserGamesPgnUrl,
  isAccountUsername,
  isPerfKey,
  type GameOutcome,
  type PerfKey,
  type UserGameRecord,
} from './socialApi';
import './social.css';

export interface GameArchiveListProps {
  username: string;
  selectedPerf?: PerfKey | '';
  onSelectPerf?: (perf: PerfKey | '') => void;
  onNavigate: (path: string) => void;
  pageSize?: number;
}

type RatedFilter = 'all' | 'rated' | 'casual';
type VariantFilter = '' | 'standard' | 'chess960';

function perfLabel(perf: string): { icon: string; label: string } {
  if (isPerfKey(perf)) {
    return { icon: PERF_META[perf].icon, label: PERF_META[perf].label };
  }
  return { icon: '♟', label: perf || 'Game' };
}

function outcomeLabel(outcome: GameOutcome): string {
  if (outcome === 'win') return 'Win';
  if (outcome === 'loss') return 'Loss';
  return 'Draw';
}

export function GameArchiveList({
  username,
  selectedPerf,
  onSelectPerf,
  onNavigate,
  pageSize = 20,
}: GameArchiveListProps) {
  const [localPerf, setLocalPerf] = useState<PerfKey | ''>(selectedPerf ?? '');
  const [ratedFilter, setRatedFilter] = useState<RatedFilter>('all');
  const [outcomeFilter, setOutcomeFilter] = useState<GameOutcome | ''>('');
  const [variantFilter, setVariantFilter] = useState<VariantFilter>('');
  const [offset, setOffset] = useState(0);
  const [games, setGames] = useState<UserGameRecord[]>([]);
  const [total, setTotal] = useState(0);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reloadNonce, setReloadNonce] = useState(0);

  const effectivePerf: PerfKey | '' =
    selectedPerf !== undefined ? selectedPerf : localPerf;

  // Reset to page 0 whenever user or filter criteria change.
  useEffect(() => {
    setOffset(0);
  }, [username, effectivePerf, ratedFilter, outcomeFilter, variantFilter]);

  useEffect(() => {
    const controller = new AbortController();
    setLoading(true);
    setError(null);

    const ratedParam =
      ratedFilter === 'rated' ? true : ratedFilter === 'casual' ? false : null;

    fetchUserGames(
      username,
      {
        perf: effectivePerf || undefined,
        rated: ratedParam,
        outcome: outcomeFilter || undefined,
        variant: variantFilter || undefined,
        limit: pageSize,
        offset,
      },
      controller.signal,
    )
      .then((res) => {
        if (controller.signal.aborted) return;
        setGames(res.games);
        setTotal(res.total);
        setLoading(false);
      })
      .catch((err: unknown) => {
        if (controller.signal.aborted) return;
        setError(err instanceof Error ? err.message : 'Failed to load games');
        setGames([]);
        setTotal(0);
        setLoading(false);
      });

    return () => controller.abort();
  }, [username, effectivePerf, ratedFilter, outcomeFilter, variantFilter, pageSize, offset, reloadNonce]);

  const handlePerfChange = useCallback(
    (next: PerfKey | '') => {
      if (onSelectPerf) {
        onSelectPerf(next);
      } else {
        setLocalPerf(next);
      }
      setOffset(0);
    },
    [onSelectPerf],
  );

  const handleResetFilters = useCallback(() => {
    handlePerfChange('');
    setRatedFilter('all');
    setOutcomeFilter('');
    setVariantFilter('');
    setOffset(0);
  }, [handlePerfChange]);

  const hasActiveFilter =
    Boolean(effectivePerf) ||
    ratedFilter !== 'all' ||
    Boolean(outcomeFilter) ||
    Boolean(variantFilter);

  const currentPage = Math.floor(offset / pageSize) + 1;
  const totalPages = Math.max(1, Math.ceil(total / pageSize));
  const rangeStart = total === 0 ? 0 : offset + 1;
  const rangeEnd = Math.min(offset + games.length, total);
  const pgnUrl = getUserGamesPgnUrl(username, 50);
  const safeFilename = `${username.replace(/[^A-Za-z0-9_-]/g, '_') || 'player'}-games.pgn`;

  return (
    <section className="social-card social-archive-section" aria-label="Game archive">
      <div className="social-card-header">
        <div>
          <h2 className="social-section-title">Game Archive</h2>
          <p className="social-section-subtitle">
            {total} {total === 1 ? 'game' : 'games'} matching filters
          </p>
        </div>
        <a
          className="social-btn social-btn-secondary"
          href={pgnUrl}
          download={safeFilename}
          data-testid="download-pgn-link"
        >
          ⬇ Download PGN
        </a>
      </div>

      <div className="social-filter-bar" role="group" aria-label="Game archive filters">
        <label className="social-filter-field">
          <span>Speed</span>
          <select
            aria-label="Filter by speed"
            value={effectivePerf}
            onChange={(e) => {
              const val = e.target.value;
              handlePerfChange(isPerfKey(val) ? val : '');
            }}
          >
            <option value="">All speeds</option>
            {PERF_ORDER.map((key) => (
              <option key={key} value={key}>
                {PERF_META[key].label}
              </option>
            ))}
          </select>
        </label>

        <label className="social-filter-field">
          <span>Mode</span>
          <select
            aria-label="Filter by rated mode"
            value={ratedFilter}
            onChange={(e) => setRatedFilter(e.target.value as RatedFilter)}
          >
            <option value="all">Rated &amp; Casual</option>
            <option value="rated">Rated only</option>
            <option value="casual">Casual only</option>
          </select>
        </label>

        <label className="social-filter-field">
          <span>Result</span>
          <select
            aria-label="Filter by result"
            value={outcomeFilter}
            onChange={(e) => setOutcomeFilter(e.target.value as GameOutcome | '')}
          >
            <option value="">All results</option>
            <option value="win">Wins</option>
            <option value="loss">Losses</option>
            <option value="draw">Draws</option>
          </select>
        </label>

        <label className="social-filter-field">
          <span>Variant</span>
          <select
            aria-label="Filter by variant"
            value={variantFilter}
            onChange={(e) => setVariantFilter(e.target.value as VariantFilter)}
          >
            <option value="">All variants</option>
            <option value="standard">Standard</option>
            <option value="chess960">Chess960</option>
          </select>
        </label>

        {hasActiveFilter && (
          <button
            type="button"
            className="social-btn social-btn-ghost social-filter-reset"
            onClick={handleResetFilters}
          >
            Clear filters
          </button>
        )}
      </div>

      {error ? (
        <div className="social-error-banner" role="alert">
          <span>{error}</span>
          <button
            type="button"
            className="social-btn social-btn-ghost"
            onClick={() => setReloadNonce((n) => n + 1)}
          >
            Retry
          </button>
        </div>
      ) : loading ? (
        <div className="social-empty-state" role="status">
          Loading games…
        </div>
      ) : games.length === 0 ? (
        <div className="social-empty-state" data-testid="game-archive-empty">
          {hasActiveFilter
            ? 'No games match the current filters.'
            : 'No completed games recorded yet.'}
        </div>
      ) : (
        <>
          <div
            className="social-table-wrapper"
            tabIndex={0}
            role="region"
            aria-label={`${username} game archive table`}
          >
            <table className="social-table social-archive-table">
              <thead>
                <tr>
                  <th scope="col">Perf</th>
                  <th scope="col">Opponent</th>
                  <th scope="col">Result</th>
                  <th scope="col">Opening</th>
                  <th scope="col">Moves</th>
                  <th scope="col">Date</th>
                  <th scope="col">Review</th>
                </tr>
              </thead>
              <tbody>
                {games.map((game) => {
                  const pInfo = perfLabel(game.perf);
                  const oppClickable = isAccountUsername(game.opponentName, game.opponentId);
                  const oppRating = game.color === 'w' ? game.blackRating : game.whiteRating;
                  const dateTs = game.finishedAt ?? game.createdAt;
                  const gamePath = `/game/${encodeURIComponent(game.matchId)}`;
                  return (
                    <tr key={game.matchId} data-testid={`archive-row-${game.matchId}`}>
                      <td data-label="Perf">
                        <div className="social-perf-cell">
                          <span className="social-perf-badge">
                            <span aria-hidden="true">{pInfo.icon}</span> {pInfo.label}
                          </span>
                          <span className={`social-mode-tag${game.rated ? ' rated' : ''}`}>
                            {game.rated ? 'Rated' : 'Casual'}
                          </span>
                          {game.variant === 'chess960' && (
                            <span className="social-variant-tag">960</span>
                          )}
                        </div>
                      </td>

                      <td data-label="Opponent">
                        <div className="social-opponent-cell">
                          <span
                            className={`social-color-chip ${game.color === 'w' ? 'white' : 'black'}`}
                            title={game.color === 'w' ? 'Played White' : 'Played Black'}
                            aria-label={game.color === 'w' ? 'Played White' : 'Played Black'}
                          />
                          {oppClickable ? (
                            <a
                              href={`/@/${encodeURIComponent(game.opponentName)}`}
                              className="social-user-link"
                              onClick={(e) => {
                                e.preventDefault();
                                onNavigate(`/@/${encodeURIComponent(game.opponentName)}`);
                              }}
                            >
                              @{game.opponentName}
                            </a>
                          ) : (
                            <span className="social-opponent-plain">{game.opponentName}</span>
                          )}
                          {oppRating !== null && (
                            <span className="social-rating-muted">({oppRating})</span>
                          )}
                        </div>
                      </td>

                      <td data-label="Result">
                        <span className={`social-outcome-badge outcome-${game.outcome}`}>
                          {outcomeLabel(game.outcome)}
                        </span>
                        <span className="social-result-score">{game.result}</span>
                      </td>

                      <td data-label="Opening">
                        <div
                          className="social-opening-cell"
                          title={
                            [game.eco, game.opening].filter(Boolean).join(' ') || undefined
                          }
                        >
                          {game.eco && <span className="social-eco-badge">{game.eco}</span>}
                          <span className="social-opening-name">
                            {game.opening || (game.variant === 'chess960' ? 'Chess960' : '—')}
                          </span>
                        </div>
                      </td>

                      <td data-label="Moves" className="social-num-cell">
                        {game.movesCount > 0 ? game.movesCount : '—'}
                      </td>

                      <td data-label="Date" className="social-date-cell">
                        {formatShortDate(dateTs)}
                      </td>

                      <td data-label="Review">
                        <a
                          href={gamePath}
                          className="social-action-link"
                          onClick={(e) => {
                            e.preventDefault();
                            onNavigate(gamePath);
                          }}
                        >
                          View / Analyze
                        </a>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>

          <div className="social-pagination" aria-label="Game archive pagination">
            <span className="social-pagination-info">
              Showing {rangeStart}–{rangeEnd} of {total} (Page {currentPage} of {totalPages})
            </span>
            <div className="social-pagination-controls">
              <button
                type="button"
                className="social-btn social-btn-ghost"
                disabled={offset <= 0}
                onClick={() => setOffset((prev) => Math.max(0, prev - pageSize))}
              >
                ← Previous
              </button>
              <button
                type="button"
                className="social-btn social-btn-ghost"
                disabled={offset + pageSize >= total}
                onClick={() => setOffset((prev) => prev + pageSize)}
              >
                Next →
              </button>
            </div>
          </div>
        </>
      )}
    </section>
  );
}

export default GameArchiveList;
