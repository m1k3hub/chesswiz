import { useCallback, useEffect, useMemo, useState } from 'react';
import {
  fetchFollowing,
  followUser,
  searchUsers,
  unfollowUser,
  type FollowingEntry,
  type SocialCurrentUser,
  type UserSearchEntry,
} from './socialApi';
import './social.css';

export interface FriendsPanelProps {
  currentUser: SocialCurrentUser | null;
  onNavigate: (path: string) => void;
  onWatchMatch: (matchId: string) => void;
  onChallengeUser: (username: string) => void;
  onOpenAuth: (mode: 'login' | 'register') => void;
}

export function FriendsPanel({
  currentUser,
  onNavigate,
  onWatchMatch,
  onChallengeUser,
  onOpenAuth,
}: FriendsPanelProps) {
  const [following, setFollowing] = useState<FollowingEntry[]>([]);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [busyUsernames, setBusyUsernames] = useState<Record<string, boolean>>({});
  const [actionError, setActionError] = useState<string | null>(null);
  const [reloadNonce, setReloadNonce] = useState(0);

  const [searchQuery, setSearchQuery] = useState('');
  const [searchResults, setSearchResults] = useState<UserSearchEntry[]>([]);
  const [searchLoading, setSearchLoading] = useState(false);
  const [searchError, setSearchError] = useState<string | null>(null);

  const currentUserId = currentUser?.id ?? null;

  useEffect(() => {
    if (!currentUserId) {
      setFollowing([]);
      setLoading(false);
      setError(null);
      return;
    }

    const controller = new AbortController();
    setLoading(true);
    setError(null);

    fetchFollowing(controller.signal)
      .then((list) => {
        if (controller.signal.aborted) return;
        setFollowing(list);
        setLoading(false);
      })
      .catch((err: unknown) => {
        if (controller.signal.aborted) return;
        setError(err instanceof Error ? err.message : 'Failed to load following list');
        setFollowing([]);
        setLoading(false);
      });

    return () => controller.abort();
  }, [currentUserId, reloadNonce]);

  useEffect(() => {
    if (!currentUserId) return;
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
        })
        .catch((err: unknown) => {
          if (controller.signal.aborted) return;
          setSearchError(err instanceof Error ? err.message : 'Search failed');
          setSearchResults([]);
          setSearchLoading(false);
        });
    }, 250);

    return () => {
      window.clearTimeout(timer);
      controller.abort();
    };
  }, [currentUserId, searchQuery]);

  const followingSet = useMemo(() => {
    const set = new Set<string>();
    for (const item of following) {
      set.add(item.username.toLowerCase());
    }
    return set;
  }, [following]);

  const onlineCount = useMemo(
    () => following.filter((entry) => entry.online).length,
    [following],
  );

  const handleFollowFromSearch = useCallback(
    async (user: UserSearchEntry) => {
      const key = user.username.toLowerCase();
      if (busyUsernames[key]) return;
      setBusyUsernames((prev) => ({ ...prev, [key]: true }));
      setActionError(null);
      try {
        await followUser(user.username);
        // Refresh full following list so live currentMatchId & sorting stay authoritative.
        setReloadNonce((n) => n + 1);
      } catch (err: unknown) {
        setActionError(err instanceof Error ? err.message : `Could not follow @${user.username}`);
      } finally {
        setBusyUsernames((prev) => {
          const next = { ...prev };
          delete next[key];
          return next;
        });
      }
    },
    [busyUsernames],
  );

  const handleUnfollow = useCallback(
    async (username: string) => {
      const key = username.toLowerCase();
      if (busyUsernames[key]) return;
      setBusyUsernames((prev) => ({ ...prev, [key]: true }));
      setActionError(null);
      try {
        await unfollowUser(username);
        setFollowing((prev) => prev.filter((item) => item.username.toLowerCase() !== key));
      } catch (err: unknown) {
        setActionError(err instanceof Error ? err.message : `Could not unfollow @${username}`);
      } finally {
        setBusyUsernames((prev) => {
          const next = { ...prev };
          delete next[key];
          return next;
        });
      }
    },
    [busyUsernames],
  );

  if (!currentUser) {
    return (
      <div className="social-page social-friends-page" data-testid="friends-auth-gate">
        <div className="social-page-inner">
          <div className="social-card social-auth-gate-card">
            <div className="social-auth-gate-icon" aria-hidden="true">
              ♟
            </div>
            <h1>Friends &amp; Following</h1>
            <p>
              Sign in to follow players, see who is online or playing live right now, and send
              direct rated or correspondence challenges.
            </p>
            <div className="social-auth-gate-actions">
              <button
                type="button"
                className="social-btn social-btn-primary"
                data-testid="friends-signin-btn"
                onClick={() => onOpenAuth('login')}
              >
                Sign In
              </button>
              <button
                type="button"
                className="social-btn social-btn-secondary"
                data-testid="friends-register-btn"
                onClick={() => onOpenAuth('register')}
              >
                Create Account
              </button>
              <button
                type="button"
                className="social-btn social-btn-ghost"
                onClick={() => onNavigate('/players')}
              >
                Browse Players
              </button>
            </div>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="social-page social-friends-page" data-testid="friends-panel">
      <div className="social-page-inner">
      <header className="social-card social-page-hero">
        <div className="social-hero-copy">
          <h1 className="social-page-title">Friends &amp; Following</h1>
          <p className="social-section-subtitle">
            {following.length} following · {onlineCount} online now
          </p>
        </div>
        <button
          type="button"
          className="social-btn social-btn-ghost"
          onClick={() => setReloadNonce((n) => n + 1)}
        >
          ↻ Refresh
        </button>
      </header>

      {actionError && (
        <div className="social-error-banner" role="alert">
          {actionError}
        </div>
      )}

      <section className="social-card social-find-players" aria-label="Find players to follow">
        <h2 className="social-section-title">Find Players</h2>
        <div className="social-find-input-row">
          <label htmlFor="friends-search-input" className="social-sr-only">
            Search players to follow
          </label>
          <input
            id="friends-search-input"
            data-testid="friends-search-input"
            type="search"
            className="social-search-input"
            placeholder="Search by @username to follow…"
            value={searchQuery}
            onChange={(e) => setSearchQuery(e.target.value)}
          />
        </div>

        {searchQuery.trim().length > 0 && (
          <div className="social-find-results" data-testid="friends-search-results">
            {searchLoading ? (
              <div className="social-empty-inline">Searching players…</div>
            ) : searchError ? (
              <div className="social-error-banner" role="alert">
                {searchError}
              </div>
            ) : searchResults.length === 0 ? (
              <div className="social-empty-inline">
                No players found for &ldquo;{searchQuery.trim()}&rdquo;.
              </div>
            ) : (
              <ul className="social-friend-list">
                {searchResults.map((user) => {
                  const lower = user.username.toLowerCase();
                  const isSelf =
                    user.id === currentUser.id ||
                    lower === currentUser.username.toLowerCase();
                  const alreadyFollowing = followingSet.has(lower);
                  const busy = Boolean(busyUsernames[lower]);
                  return (
                    <li key={user.id} className="social-friend-row">
                      <div className="social-friend-info">
                        <span
                          className={`social-presence-dot ${user.online ? 'online' : 'offline'}`}
                          title={user.online ? 'Online' : 'Offline'}
                          aria-label={user.online ? 'Online' : 'Offline'}
                        />
                        <a
                          href={`/@/${encodeURIComponent(user.username)}`}
                          className="social-user-link"
                          onClick={(e) => {
                            e.preventDefault();
                            onNavigate(`/@/${encodeURIComponent(user.username)}`);
                          }}
                        >
                          @{user.username}
                        </a>
                        <span className="social-rating-pill">
                          {user.blitzRating !== null ? `🔥 ${user.blitzRating}` : 'Unrated'}
                        </span>
                      </div>

                      <div className="social-friend-actions">
                        {isSelf ? (
                          <span className="social-rating-muted">You</span>
                        ) : (
                          <>
                            <button
                              type="button"
                              className="social-btn social-btn-secondary"
                              data-testid={`message-search-${user.username}`}
                              onClick={() =>
                                onNavigate(`/inbox/${encodeURIComponent(user.username)}`)
                              }
                            >
                              ✉ Message
                            </button>
                            {alreadyFollowing ? (
                              <button
                                type="button"
                                className="social-btn social-btn-ghost"
                                disabled={busy}
                                onClick={() => void handleUnfollow(user.username)}
                              >
                                Following ✓
                              </button>
                            ) : (
                              <button
                                type="button"
                                className="social-btn social-btn-primary"
                                data-testid={`follow-search-${user.username}`}
                                disabled={busy}
                                onClick={() => void handleFollowFromSearch(user)}
                              >
                                {busy ? 'Following…' : '+ Follow'}
                              </button>
                            )}
                          </>
                        )}
                      </div>
                    </li>
                  );
                })}
              </ul>
            )}
          </div>
        )}
      </section>

      <section className="social-card social-following-section" aria-label="Following list">
        <div className="social-card-header">
          <h2 className="social-section-title">Following</h2>
          <span className="social-section-subtitle">
            {onlineCount} of {following.length} online
          </span>
        </div>

        {loading ? (
          <div className="social-empty-state" role="status">
            Loading friends…
          </div>
        ) : error ? (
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
        ) : following.length === 0 ? (
          <div className="social-empty-state" data-testid="friends-empty">
            <p>You aren&rsquo;t following anyone yet.</p>
            <button
              type="button"
              className="social-btn social-btn-secondary"
              onClick={() => onNavigate('/players')}
            >
              Discover Players on Leaderboards
            </button>
          </div>
        ) : (
          <ul className="social-friend-list" data-testid="following-list">
            {following.map((entry) => {
              const lower = entry.username.toLowerCase();
              const busy = Boolean(busyUsernames[lower]);
              return (
                <li
                  key={entry.id}
                  className="social-friend-row"
                  data-testid={`following-row-${entry.username}`}
                >
                  <div className="social-friend-info">
                    <span
                      className={`social-presence-dot ${entry.online ? 'online' : 'offline'}`}
                      title={entry.online ? 'Online' : 'Offline'}
                      aria-label={entry.online ? 'Online' : 'Offline'}
                    />
                    <div className="social-friend-names">
                      <a
                        href={`/@/${encodeURIComponent(entry.username)}`}
                        className="social-user-link"
                        onClick={(e) => {
                          e.preventDefault();
                          onNavigate(`/@/${encodeURIComponent(entry.username)}`);
                        }}
                      >
                        @{entry.username}
                      </a>
                      {entry.displayName &&
                        entry.displayName.toLowerCase() !== entry.username.toLowerCase() && (
                          <span className="social-rating-muted">{entry.displayName}</span>
                        )}
                    </div>
                    <span className="social-rating-pill">
                      {entry.blitzRating !== null ? `🔥 ${entry.blitzRating}` : 'Unrated'}
                    </span>
                  </div>

                  <div className="social-friend-actions">
                    {entry.currentMatchId && (
                      <button
                        type="button"
                        className="social-btn social-btn-live"
                        data-testid={`watch-friend-${entry.username}`}
                        onClick={() => onWatchMatch(entry.currentMatchId!)}
                      >
                        ● Watch
                      </button>
                    )}
                    <button
                      type="button"
                      className="social-btn social-btn-primary"
                      data-testid={`challenge-friend-${entry.username}`}
                      onClick={() => onChallengeUser(entry.username)}
                    >
                      ⚔ Challenge
                    </button>
                    <button
                      type="button"
                      className="social-btn social-btn-secondary"
                      data-testid={`message-friend-${entry.username}`}
                      onClick={() => onNavigate(`/inbox/${encodeURIComponent(entry.username)}`)}
                    >
                      ✉ Message
                    </button>
                    <button
                      type="button"
                      className="social-btn social-btn-ghost"
                      data-testid={`unfollow-friend-${entry.username}`}
                      disabled={busy}
                      onClick={() => void handleUnfollow(entry.username)}
                    >
                      {busy ? 'Removing…' : 'Unfollow'}
                    </button>
                  </div>
                </li>
              );
            })}
          </ul>
        )}
      </section>
      </div>
    </div>
  );
}

export default FriendsPanel;
