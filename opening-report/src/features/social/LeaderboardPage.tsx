import { useEffect, useRef, useState } from 'react';
import {
  PERF_META,
  PERF_ORDER,
  fetchLeaderboardOverview,
  fetchPerfLeaderboard,
  formatRating,
  searchUsers,
  type LeaderboardEntry,
  type PerfKey,
  type UserSearchEntry,
} from './socialApi';
import './social.css';

export interface LeaderboardPageProps {
  onNavigate: (path: string) => void;
}

type LeaderboardTab = 'all' | PerfKey;

export function LeaderboardPage({ onNavigate }: LeaderboardPageProps) {
  const [activeTab, setActiveTab] = useState<LeaderboardTab>('all');

  const [overview, setOverview] = useState<Record<PerfKey, LeaderboardEntry[]> | null>(null);
  const [overviewLoading, setOverviewLoading] = useState(true);
  const [overviewError, setOverviewError] = useState<string | null>(null);

  const [perfPlayers, setPerfPlayers] = useState<LeaderboardEntry[]>([]);
  const [perfLoading, setPerfLoading] = useState(false);
  const [perfError, setPerfError] = useState<string | null>(null);
  const [reloadNonce, setReloadNonce] = useState(0);

  const [searchQuery, setSearchQuery] = useState('');
  const [searchResults, setSearchResults] = useState<UserSearchEntry[]>([]);
  const [searchLoading, setSearchLoading] = useState(false);
  const [searchError, setSearchError] = useState<string | null>(null);
  const [searchOpen, setSearchOpen] = useState(false);
  const searchBoxRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    if (!searchOpen) return;
    const onPointerDown = (event: MouseEvent) => {
      if (searchBoxRef.current && !searchBoxRef.current.contains(event.target as Node)) {
        setSearchOpen(false);
      }
    };
    document.addEventListener('mousedown', onPointerDown);
    return () => document.removeEventListener('mousedown', onPointerDown);
  }, [searchOpen]);

  // Load All Top 10 overview or specific Top 50 perf table.
  useEffect(() => {
    const controller = new AbortController();

    if (activeTab === 'all') {
      setOverviewLoading(true);
      setOverviewError(null);
      fetchLeaderboardOverview(controller.signal)
        .then((res) => {
          if (controller.signal.aborted) return;
          setOverview(res.perfs);
          setOverviewLoading(false);
        })
        .catch((err: unknown) => {
          if (controller.signal.aborted) return;
          setOverviewError(err instanceof Error ? err.message : 'Failed to load leaderboards');
          setOverviewLoading(false);
        });
    } else {
      setPerfLoading(true);
      setPerfError(null);
      fetchPerfLeaderboard(activeTab, 50, controller.signal)
        .then((res) => {
          if (controller.signal.aborted) return;
          setPerfPlayers(res.players);
          setPerfLoading(false);
        })
        .catch((err: unknown) => {
          if (controller.signal.aborted) return;
          setPerfError(err instanceof Error ? err.message : 'Failed to load leaderboard');
          setPerfPlayers([]);
          setPerfLoading(false);
        });
    }

    return () => controller.abort();
  }, [activeTab, reloadNonce]);

  // Debounced player search (250ms).
  useEffect(() => {
    const trimmed = searchQuery.trim();
    if (!trimmed) {
      setSearchResults([]);
      setSearchLoading(false);
      setSearchError(null);
      return;
    }

    const controller = new AbortController();
    setSearchLoading(true);
    setSearchError(null);

    const timer = window.setTimeout(() => {
      searchUsers(trimmed, controller.signal)
        .then((users) => {
          if (controller.signal.aborted) return;
          setSearchResults(users);
          setSearchLoading(false);
          setSearchOpen(true);
        })
        .catch((err: unknown) => {
          if (controller.signal.aborted) return;
          setSearchError(err instanceof Error ? err.message : 'Search failed');
          setSearchResults([]);
          setSearchLoading(false);
          setSearchOpen(true);
        });
    }, 250);

    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [searchQuery]);

  const handleVisitPlayer = (username: string) => {
    setSearchOpen(false);
    onNavigate(`/@/${encodeURIComponent(username)}`);
  };

  return (
    <div className="social-page social-leaderboard-page" data-testid="leaderboard-page">
      <div className="social-page-inner">
      <header className="social-card social-page-hero">
        <div className="social-hero-copy">
          <h1 className="social-page-title">Players &amp; Leaderboards</h1>
          <p className="social-section-subtitle">
            Top rated Chesswiz players across every speed, variant, and puzzles
          </p>
        </div>

        <div className="social-search-box" ref={searchBoxRef}>
          <label htmlFor="leaderboard-player-search" className="social-sr-only">
            Search players by username
          </label>
          <input
            id="leaderboard-player-search"
            data-testid="leaderboard-search-input"
            type="search"
            className="social-search-input"
            placeholder="Search players by @username…"
            value={searchQuery}
            onFocus={() => {
              if (searchQuery.trim()) setSearchOpen(true);
            }}
            onKeyDown={(e) => {
              if (e.key === 'Escape') {
                setSearchOpen(false);
              }
            }}
            onChange={(e) => {
              setSearchQuery(e.target.value);
              if (e.target.value.trim()) setSearchOpen(true);
            }}
          />

          {searchOpen && searchQuery.trim().length > 0 && (
            <div
              className="social-search-dropdown"
              role="region"
              aria-label="Player search results"
              data-testid="leaderboard-search-results"
            >
              {searchLoading ? (
                <div className="social-search-status">Searching…</div>
              ) : searchError ? (
                <div className="social-search-status error">{searchError}</div>
              ) : searchResults.length === 0 ? (
                <div className="social-search-status">
                  No players matching &ldquo;{searchQuery.trim()}&rdquo;
                </div>
              ) : (
                <ul className="social-search-list">
                  {searchResults.map((user) => (
                    <li key={user.id}>
                      <button
                        type="button"
                        className="social-search-item"
                        onClick={() => handleVisitPlayer(user.username)}
                      >
                        <span
                          className={`social-presence-dot ${user.online ? 'online' : 'offline'}`}
                          aria-label={user.online ? 'Online' : 'Offline'}
                        />
                        <span className="social-search-name">
                          <strong>@{user.username}</strong>
                          {user.displayName &&
                            user.displayName.toLowerCase() !== user.username.toLowerCase() && (
                              <small>{user.displayName}</small>
                            )}
                        </span>
                        <span className="social-search-rating">
                          {user.blitzRating !== null ? `${user.blitzRating} Blitz` : 'Unrated'}
                        </span>
                      </button>
                    </li>
                  ))}
                </ul>
              )}
            </div>
          )}
        </div>
      </header>

      <div
        className="social-perf-tabs social-leaderboard-tabs"
        role="tablist"
        aria-label="Leaderboard category"
      >
        <button
          type="button"
          role="tab"
          aria-selected={activeTab === 'all'}
          data-testid="lb-tab-all"
          className={`social-perf-tab${activeTab === 'all' ? ' active' : ''}`}
          onClick={() => setActiveTab('all')}
        >
          <span className="social-perf-icon" aria-hidden="true">
            🏆
          </span>
          <span>All Top 10</span>
        </button>

        {PERF_ORDER.map((perf) => {
          const meta = PERF_META[perf];
          const active = activeTab === perf;
          return (
            <button
              key={perf}
              type="button"
              role="tab"
              aria-selected={active}
              data-testid={`lb-tab-${perf}`}
              className={`social-perf-tab${active ? ' active' : ''}`}
              onClick={() => setActiveTab(perf)}
            >
              <span className="social-perf-icon" aria-hidden="true">
                {meta.icon}
              </span>
              <span>{meta.label}</span>
            </button>
          );
        })}
      </div>

      {activeTab === 'all' ? (
        overviewLoading ? (
          <div className="social-card social-empty-state" role="status">
            Loading leaderboards…
          </div>
        ) : overviewError ? (
          <div className="social-error-banner" role="alert">
            <span>{overviewError}</span>
            <button
              type="button"
              className="social-btn social-btn-ghost"
              onClick={() => setReloadNonce((n) => n + 1)}
            >
              Retry
            </button>
          </div>
        ) : (
          <div className="social-lb-overview-grid" data-testid="lb-overview-grid">
            {PERF_ORDER.map((perf) => {
              const meta = PERF_META[perf];
              const list = overview?.[perf] ?? [];
              return (
                <section
                  key={perf}
                  className="social-card social-lb-mini-card"
                  aria-label={`${meta.label} top 10`}
                >
                  <div className="social-lb-mini-header">
                    <h2>
                      <span className="social-perf-icon" aria-hidden="true">
                        {meta.icon}
                      </span>{' '}
                      {meta.label}
                    </h2>
                    <button
                      type="button"
                      className="social-link-btn"
                      onClick={() => setActiveTab(perf)}
                    >
                      Top 50 →
                    </button>
                  </div>

                  {list.length === 0 ? (
                    <div className="social-empty-inline">No ranked players yet.</div>
                  ) : (
                    <ol className="social-lb-mini-list">
                      {list.map((entry) => (
                        <li key={entry.userId} className="social-lb-mini-row">
                          <span className="social-rank-num">#{entry.rank}</span>
                          <span
                            className={`social-presence-dot ${entry.online ? 'online' : 'offline'}`}
                            title={entry.online ? 'Online' : 'Offline'}
                            aria-label={entry.online ? 'Online' : 'Offline'}
                          />
                          <a
                            href={`/@/${encodeURIComponent(entry.username)}`}
                            className="social-user-link social-lb-user"
                            onClick={(e) => {
                              e.preventDefault();
                              handleVisitPlayer(entry.username);
                            }}
                          >
                            @{entry.username}
                          </a>
                          <span className="social-lb-rating">
                            {formatRating(entry.rating, entry.provisional)}
                          </span>
                          <span className="social-lb-games">
                            {entry.games}
                            {perf === 'puzzle' ? 'p' : 'g'}
                          </span>
                        </li>
                      ))}
                    </ol>
                  )}
                </section>
              );
            })}
          </div>
        )
      ) : (
        <section
          className="social-card social-lb-detail-card"
          aria-label={`${PERF_META[activeTab].label} top 50 leaderboard`}
          data-testid={`lb-detail-${activeTab}`}
        >
          <div className="social-card-header">
            <div>
              <h2 className="social-section-title">
                <span aria-hidden="true">{PERF_META[activeTab].icon}</span>{' '}
                {PERF_META[activeTab].label} Top 50
              </h2>
              <p className="social-section-subtitle">
                {PERF_META[activeTab].description} · Glicko-2 leaderboard
              </p>
            </div>
          </div>

          {perfLoading ? (
            <div className="social-empty-state" role="status">
              Loading {PERF_META[activeTab].label} standings…
            </div>
          ) : perfError ? (
            <div className="social-error-banner" role="alert">
              <span>{perfError}</span>
              <button
                type="button"
                className="social-btn social-btn-ghost"
                onClick={() => setReloadNonce((n) => n + 1)}
              >
                Retry
              </button>
            </div>
          ) : perfPlayers.length === 0 ? (
            <div className="social-empty-state">
              No ranked {PERF_META[activeTab].label} players yet.
            </div>
          ) : (
            <div
              className="social-table-wrapper"
              tabIndex={0}
              role="region"
              aria-label={`${PERF_META[activeTab].label} top 50 table`}
            >
              <table className="social-table social-lb-table">
                <thead>
                  <tr>
                    <th scope="col">Rank</th>
                    <th scope="col">Player</th>
                    <th scope="col">Rating</th>
                    <th scope="col">RD</th>
                    <th scope="col">{activeTab === 'puzzle' ? 'Puzzles' : 'Games'}</th>
                  </tr>
                </thead>
                <tbody>
                  {perfPlayers.map((entry) => (
                    <tr key={entry.userId}>
                      <td data-label="Rank" className="social-rank-cell">
                        #{entry.rank}
                      </td>
                      <td data-label="Player">
                        <div className="social-player-cell">
                          <span
                            className={`social-presence-dot ${entry.online ? 'online' : 'offline'}`}
                            title={entry.online ? 'Online' : 'Offline'}
                            aria-label={entry.online ? 'Online' : 'Offline'}
                          />
                          <a
                            href={`/@/${encodeURIComponent(entry.username)}`}
                            className="social-user-link"
                            onClick={(e) => {
                              e.preventDefault();
                              handleVisitPlayer(entry.username);
                            }}
                          >
                            @{entry.username}
                          </a>
                          {entry.displayName &&
                            entry.displayName.toLowerCase() !== entry.username.toLowerCase() && (
                              <span className="social-rating-muted">{entry.displayName}</span>
                            )}
                        </div>
                      </td>
                      <td data-label="Rating" className="social-rating-cell">
                        {formatRating(entry.rating, entry.provisional)}
                      </td>
                      <td data-label="RD" className="social-num-cell">
                        ±{entry.rd}
                      </td>
                      <td
                        data-label={activeTab === 'puzzle' ? 'Puzzles' : 'Games'}
                        className="social-num-cell"
                      >
                        {entry.games}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>
      )}
      </div>
    </div>
  );
}

export default LeaderboardPage;
