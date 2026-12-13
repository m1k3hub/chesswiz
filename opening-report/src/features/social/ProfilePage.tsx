import { useCallback, useEffect, useMemo, useState, type FormEvent } from 'react';
import {
  PERF_META,
  PERF_ORDER,
  SocialApiError,
  fetchRatingHistory,
  fetchUserProfile,
  followUser,
  formatMemberDate,
  formatRating,
  unfollowUser,
  updateMyProfile,
  type PerfKey,
  type RatingHistoryPoint,
  type SocialCurrentUser,
  type UserProfile,
} from './socialApi';
import { RatingHistoryChart } from './RatingHistoryChart';
import { GameArchiveList } from './GameArchiveList';
import './social.css';

export interface ProfilePageProps {
  username: string;
  currentUser: SocialCurrentUser | null;
  onNavigate: (path: string) => void;
  onWatchMatch: (matchId: string) => void;
  onChallengeUser: (username: string) => void;
  onEditBio?: (bio: string) => void | Promise<unknown>;
}

const MAX_BIO_LENGTH = 400;

function pickPrimaryPerf(profile: UserProfile): PerfKey {
  let best: PerfKey = 'blitz';
  let bestGames = -1;
  for (const key of PERF_ORDER) {
    const games = profile.perfs[key]?.games ?? 0;
    if (games > bestGames) {
      bestGames = games;
      best = key;
    }
  }
  return bestGames > 0 ? best : 'blitz';
}

export function ProfilePage({
  username,
  currentUser,
  onNavigate,
  onWatchMatch,
  onChallengeUser,
  onEditBio,
}: ProfilePageProps) {
  const [profile, setProfile] = useState<UserProfile | null>(null);
  const [profileLoading, setProfileLoading] = useState(true);
  const [profileError, setProfileError] = useState<{ status: number; message: string } | null>(
    null,
  );

  const [history, setHistory] = useState<Record<PerfKey, RatingHistoryPoint[]> | null>(null);
  const [historyLoading, setHistoryLoading] = useState(true);
  const [historyError, setHistoryError] = useState<string | null>(null);

  const [selectedChartPerf, setSelectedChartPerf] = useState<PerfKey>('blitz');
  const [archivePerfFilter, setArchivePerfFilter] = useState<PerfKey | ''>('');

  const [followBusy, setFollowBusy] = useState(false);
  const [followError, setFollowError] = useState<string | null>(null);

  const [editingBio, setEditingBio] = useState(false);
  const [bioDraft, setBioDraft] = useState('');
  const [bioBusy, setBioBusy] = useState(false);
  const [bioError, setBioError] = useState<string | null>(null);

  useEffect(() => {
    const controller = new AbortController();
    setProfileLoading(true);
    setProfileError(null);
    setHistoryLoading(true);
    setHistoryError(null);
    setArchivePerfFilter('');
    setFollowError(null);
    setEditingBio(false);
    setBioError(null);

    fetchUserProfile(username, controller.signal)
      .then((data) => {
        if (controller.signal.aborted) return;
        setProfile(data);
        setSelectedChartPerf(pickPrimaryPerf(data));
        setBioDraft(data.bio || '');
        setProfileLoading(false);
      })
      .catch((err: unknown) => {
        if (controller.signal.aborted) return;
        const status = err instanceof SocialApiError ? err.status : 500;
        const message = err instanceof Error ? err.message : 'Failed to load profile';
        setProfile(null);
        setProfileError({ status, message });
        setProfileLoading(false);
      });

    fetchRatingHistory(username, controller.signal)
      .then((data) => {
        if (controller.signal.aborted) return;
        setHistory(data.perfs);
        setHistoryLoading(false);
      })
      .catch((err: unknown) => {
        if (controller.signal.aborted) return;
        setHistory(null);
        setHistoryError(err instanceof Error ? err.message : 'Failed to load rating history');
        setHistoryLoading(false);
      });

    return () => controller.abort();
  }, [username]);

  const isOwnProfile = useMemo(() => {
    if (!currentUser || !profile) return false;
    return (
      currentUser.id === profile.id ||
      currentUser.username.toLowerCase() === profile.username.toLowerCase()
    );
  }, [currentUser, profile]);

  const handleToggleFollow = useCallback(async () => {
    if (!profile || !currentUser || isOwnProfile || followBusy) return;
    setFollowBusy(true);
    setFollowError(null);
    try {
      const res = profile.isFollowing
        ? await unfollowUser(profile.username)
        : await followUser(profile.username);
      setProfile((prev) =>
        prev
          ? {
              ...prev,
              isFollowing: res.following,
              followersCount: res.followersCount,
            }
          : prev,
      );
    } catch (err: unknown) {
      setFollowError(err instanceof Error ? err.message : 'Could not update follow status');
    } finally {
      setFollowBusy(false);
    }
  }, [profile, currentUser, isOwnProfile, followBusy]);

  const handleStartEditBio = useCallback(() => {
    if (!profile) return;
    setBioDraft(profile.bio || '');
    setBioError(null);
    setEditingBio(true);
  }, [profile]);

  const handleSaveBio = useCallback(
    async (e: FormEvent) => {
      e.preventDefault();
      if (!profile || bioBusy) return;
      const trimmed = bioDraft.trim();
      if (trimmed.length > MAX_BIO_LENGTH) {
        setBioError(`Bio must be at most ${MAX_BIO_LENGTH} characters.`);
        return;
      }
      setBioBusy(true);
      setBioError(null);
      try {
        const res = await updateMyProfile({ bio: trimmed });
        const savedBio = typeof res.user?.bio === 'string' ? res.user.bio : trimmed;
        setProfile((prev) => (prev ? { ...prev, bio: savedBio } : prev));
        setBioDraft(savedBio);
        setEditingBio(false);
        if (onEditBio) {
          await onEditBio(savedBio);
        }
      } catch (err: unknown) {
        setBioError(err instanceof Error ? err.message : 'Could not update bio');
      } finally {
        setBioBusy(false);
      }
    },
    [profile, bioBusy, bioDraft, onEditBio],
  );

  const handleSelectPerfCard = useCallback((perf: PerfKey) => {
    setSelectedChartPerf(perf);
    if (perf !== 'puzzle') {
      setArchivePerfFilter(perf);
    }
  }, []);

  const handleOpenMatchFromChart = useCallback(
    (matchId: string) => {
      onNavigate(`/game/${encodeURIComponent(matchId)}`);
    },
    [onNavigate],
  );

  if (profileLoading) {
    return (
      <div className="social-page social-profile-page" data-testid="profile-loading">
        <div className="social-page-inner">
          <div className="social-card social-empty-state" role="status">
            Loading @{username}…
          </div>
        </div>
      </div>
    );
  }

  if (profileError || !profile) {
    const isNotFound = profileError?.status === 404;
    return (
      <div className="social-page social-profile-page" data-testid="profile-error">
        <div className="social-page-inner">
          <div className="social-card social-error-card" role="alert">
            <h2>{isNotFound ? `Player @${username} not found` : 'Unable to load profile'}</h2>
            <p>{profileError?.message || 'The requested player profile could not be loaded.'}</p>
            <div className="social-error-actions">
              <button
                type="button"
                className="social-btn social-btn-primary"
                onClick={() => onNavigate('/players')}
              >
                Browse Leaderboards
              </button>
              <button
                type="button"
                className="social-btn social-btn-ghost"
                onClick={() => onNavigate('/')}
              >
                Back to Play Lobby
              </button>
            </div>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="social-page social-profile-page" data-testid="profile-page">
      <div className="social-page-inner">
      <header className="social-card social-profile-header">
        <div className="social-profile-identity">
          <div className="social-profile-title-row">
            <span
              className={`social-presence-dot ${profile.online ? 'online' : 'offline'}`}
              title={profile.online ? 'Online now' : 'Offline'}
              aria-label={profile.online ? 'Online' : 'Offline'}
              data-testid="profile-online-dot"
            />
            {profile.title && (
              <span className="social-title-badge" data-testid="profile-title">
                {profile.title}
              </span>
            )}
            <h1 className="social-profile-username">@{profile.username}</h1>
            {profile.country && (
              <span className="social-country-badge" data-testid="profile-country">
                {profile.country}
              </span>
            )}
          </div>

          {profile.displayName &&
            profile.displayName.toLowerCase() !== profile.username.toLowerCase() && (
              <p className="social-display-name">{profile.displayName}</p>
            )}

          <div className="social-profile-meta">
            <span>Member since {formatMemberDate(profile.createdAt)}</span>
            <span aria-hidden="true">·</span>
            <span>
              <strong data-testid="followers-count">{profile.followersCount}</strong>{' '}
              {profile.followersCount === 1 ? 'follower' : 'followers'}
            </span>
            <span aria-hidden="true">·</span>
            <span>
              <strong>{profile.followingCount}</strong> following
            </span>
            <span aria-hidden="true">·</span>
            <span>
              <strong>{profile.counts.all}</strong>{' '}
              {profile.counts.all === 1 ? 'game' : 'games'} ({profile.counts.win}W /{' '}
              {profile.counts.draw}D / {profile.counts.loss}L)
            </span>
          </div>
        </div>

        <div className="social-profile-actions">
          {profile.currentMatchId && (
            <button
              type="button"
              className="social-btn social-btn-live"
              data-testid="watch-live-btn"
              onClick={() => onWatchMatch(profile.currentMatchId!)}
            >
              ● Watch Live
            </button>
          )}

          {!isOwnProfile && (
            <button
              type="button"
              className="social-btn social-btn-primary"
              data-testid="challenge-user-btn"
              onClick={() => onChallengeUser(profile.username)}
            >
              ⚔ Challenge
            </button>
          )}

          {currentUser && !isOwnProfile && (
            <button
              type="button"
              className="social-btn social-btn-secondary"
              data-testid="message-user-btn"
              onClick={() => onNavigate(`/inbox/${encodeURIComponent(profile.username)}`)}
            >
              ✉ Message
            </button>
          )}

          {currentUser && !isOwnProfile && (
            <button
              type="button"
              className={`social-btn ${profile.isFollowing ? 'social-btn-secondary' : 'social-btn-ghost'}`}
              data-testid="follow-toggle-btn"
              disabled={followBusy}
              onClick={() => void handleToggleFollow()}
            >
              {followBusy
                ? 'Updating…'
                : profile.isFollowing
                  ? 'Following ✓'
                  : '+ Follow'}
            </button>
          )}

          {isOwnProfile && !editingBio && (
            <button
              type="button"
              className="social-btn social-btn-secondary"
              data-testid="edit-bio-btn"
              onClick={handleStartEditBio}
            >
              ✎ Edit Bio
            </button>
          )}
        </div>
      </header>

      {followError && (
        <div className="social-error-banner" role="alert">
          {followError}
        </div>
      )}

      {(profile.bio || isOwnProfile) && (
        <section className="social-card social-bio-card" aria-label="Player bio">
          {editingBio ? (
            <form className="social-bio-form" onSubmit={(e) => void handleSaveBio(e)}>
              <label htmlFor="profile-bio-input" className="social-bio-label">
                Bio (max {MAX_BIO_LENGTH} characters)
              </label>
              <textarea
                id="profile-bio-input"
                data-testid="bio-textarea"
                className="social-bio-textarea"
                value={bioDraft}
                maxLength={MAX_BIO_LENGTH}
                rows={3}
                placeholder="Tell other players about your favorite openings, clubs, or chess goals…"
                onChange={(e) => setBioDraft(e.target.value)}
                disabled={bioBusy}
              />
              {bioError && (
                <div className="social-error-banner" role="alert">
                  {bioError}
                </div>
              )}
              <div className="social-bio-form-footer">
                <span className="social-char-count">
                  {bioDraft.length} / {MAX_BIO_LENGTH}
                </span>
                <div className="social-bio-form-actions">
                  <button
                    type="button"
                    className="social-btn social-btn-ghost"
                    disabled={bioBusy}
                    onClick={() => {
                      setEditingBio(false);
                      setBioError(null);
                    }}
                  >
                    Cancel
                  </button>
                  <button
                    type="submit"
                    className="social-btn social-btn-primary"
                    data-testid="save-bio-btn"
                    disabled={bioBusy}
                  >
                    {bioBusy ? 'Saving…' : 'Save Bio'}
                  </button>
                </div>
              </div>
            </form>
          ) : (
            <p className={`social-bio-text${profile.bio ? '' : ' muted'}`} data-testid="profile-bio">
              {profile.bio || 'No bio yet. Click "Edit Bio" to introduce yourself.'}
            </p>
          )}
        </section>
      )}

      <div className="social-profile-grid">
        <aside className="social-perfs-sidebar" aria-label="Ratings by speed">
          <div className="social-perfs-heading">
            <h2 className="social-section-title">Ratings</h2>
            {archivePerfFilter && (
              <button
                type="button"
                className="social-link-btn"
                onClick={() => setArchivePerfFilter('')}
              >
                Show all games
              </button>
            )}
          </div>
          <div className="social-perf-cards">
            {PERF_ORDER.map((perf) => {
              const meta = PERF_META[perf];
              const stat = profile.perfs[perf];
              const isSelected = selectedChartPerf === perf;
              const isFiltered = archivePerfFilter === perf;
              return (
                <button
                  key={perf}
                  type="button"
                  data-testid={`perf-card-${perf}`}
                  className={`social-perf-card${isSelected ? ' active' : ''}${isFiltered ? ' filtered' : ''}`}
                  aria-pressed={isSelected}
                  onClick={() => handleSelectPerfCard(perf)}
                >
                  <div className="social-perf-card-top">
                    <span className="social-perf-card-name">
                      <span className="social-perf-icon" aria-hidden="true">
                        {meta.icon}
                      </span>
                      {meta.label}
                    </span>
                    <span className="social-perf-card-rating">
                      {stat.games > 0 ? formatRating(stat.rating, stat.provisional) : '—'}
                    </span>
                  </div>
                  <div className="social-perf-card-bottom">
                    <span>
                      {perf === 'puzzle'
                        ? `${stat.games} ${stat.games === 1 ? 'puzzle' : 'puzzles'}`
                        : `${stat.games} ${stat.games === 1 ? 'game' : 'games'}`}
                    </span>
                    <span className="social-perf-rd">RD ±{stat.rd}</span>
                  </div>
                  <div className="social-perf-wdl">
                    {perf === 'puzzle' ? (
                      <>
                        <span className="wdl-w">{stat.wins}✓</span>
                        <span className="wdl-l">{stat.losses}✗</span>
                      </>
                    ) : (
                      <>
                        <span className="wdl-w">{stat.wins}W</span>
                        <span className="wdl-d">{stat.draws}D</span>
                        <span className="wdl-l">{stat.losses}L</span>
                      </>
                    )}
                  </div>
                </button>
              );
            })}
          </div>
        </aside>

        <div className="social-profile-main">
          <RatingHistoryChart
            history={history}
            selectedPerf={selectedChartPerf}
            onSelectPerf={setSelectedChartPerf}
            loading={historyLoading}
            error={historyError}
            onOpenMatch={handleOpenMatchFromChart}
          />
          <GameArchiveList
            username={profile.username}
            selectedPerf={archivePerfFilter}
            onSelectPerf={setArchivePerfFilter}
            onNavigate={onNavigate}
          />
        </div>
      </div>
      </div>
    </div>
  );
}

export default ProfilePage;
