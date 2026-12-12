/**
 * TeamsPage — `/teams` directory + Create Team modal, and `/teams/:slug` team
 * banner, Join/Leave button, and clickable member roster with Leader badges.
 */

import { useCallback, useEffect, useState } from 'react';
import {
  createTeam,
  errorMessage,
  formatDate,
  getTeam,
  joinTeam,
  leaveTeam,
  listTeams,
  slugify,
  TEAM_SLUG_RE,
  type CommunityPageBaseProps,
  type TeamDetail,
  type TeamSummary,
} from './communityApi';
import {
  CommunityError,
  CommunityLoading,
  CommunityModal,
  CommunityNotice,
  CommunityPage,
  RouteLink,
  SignInPrompt,
  UserLink,
} from './CommunityUi';

export interface TeamsPageProps extends CommunityPageBaseProps {
  slug: string | null;
}

export function TeamsPage({ slug, currentUser, onNavigate, onOpenAuth }: TeamsPageProps) {
  if (slug) {
    return (
      <TeamDetailView
        key={slug}
        slug={slug}
        currentUser={currentUser}
        onNavigate={onNavigate}
        onOpenAuth={onOpenAuth}
      />
    );
  }
  return <TeamsBrowser currentUser={currentUser} onNavigate={onNavigate} onOpenAuth={onOpenAuth} />;
}

function TeamsBrowser({ currentUser, onNavigate, onOpenAuth }: CommunityPageBaseProps) {
  const [teams, setTeams] = useState<TeamSummary[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [query, setQuery] = useState('');
  const [submittedQuery, setSubmittedQuery] = useState('');
  const [createOpen, setCreateOpen] = useState(false);
  const [reloadKey, setReloadKey] = useState(0);

  useEffect(() => {
    const ctrl = new AbortController();
    setError(null);
    setTeams(null);
    listTeams(submittedQuery, ctrl.signal)
      .then((list) => {
        if (!ctrl.signal.aborted) setTeams(list);
      })
      .catch((e) => {
        if (!ctrl.signal.aborted) {
          setError(errorMessage(e));
          setTeams([]);
        }
      });
    return () => ctrl.abort();
  }, [submittedQuery, reloadKey]);

  return (
    <CommunityPage
      testId="teams-page"
      title="Teams & Clubs"
      subtitle="Join chess clubs, connect with teammates, and track your roster."
      actions={
        currentUser ? (
          <button type="button" className="primary-btn" onClick={() => setCreateOpen(true)}>
            + Create Team
          </button>
        ) : (
          <button type="button" className="ghost-btn" onClick={() => onOpenAuth('login')}>
            Sign in to create
          </button>
        )
      }
    >
      <form
        className="cm-toolbar"
        role="search"
        onSubmit={(e) => {
          e.preventDefault();
          setSubmittedQuery(query.trim());
        }}
      >
        <input
          type="search"
          className="cm-input"
          placeholder="Search teams…"
          aria-label="Search teams"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
        />
        <button type="submit" className="ghost-btn">
          Search
        </button>
      </form>

      <CommunityError message={error} onRetry={() => setReloadKey((k) => k + 1)} />

      {teams === null ? (
        <CommunityLoading label="Loading teams…" />
      ) : teams.length === 0 ? (
        <div className="cm-empty">
          <p>No teams found.</p>
          {!currentUser && <SignInPrompt what="create a team" onOpenAuth={onOpenAuth} />}
        </div>
      ) : (
        <ul className="cm-card-grid" aria-label="Teams">
          {teams.map((t) => (
            <li key={t.slug} className="cm-card team-card" data-team-slug={t.slug}>
              <RouteLink to={`/teams/${encodeURIComponent(t.slug)}`} onNavigate={onNavigate} className="cm-card-title">
                {t.name}
              </RouteLink>
              {t.description && <p className="cm-card-desc">{t.description}</p>}
              <div className="cm-card-meta">
                <span className="cm-pill">
                  {t.memberCount} member{t.memberCount === 1 ? '' : 's'}
                </span>
                {t.leaderUsername && (
                  <span>
                    Leader: <UserLink username={t.leaderUsername} onNavigate={onNavigate} />
                  </span>
                )}
              </div>
            </li>
          ))}
        </ul>
      )}

      {createOpen && (
        <CreateTeamModal
          onClose={() => setCreateOpen(false)}
          onCreated={(createdSlug) => {
            setCreateOpen(false);
            if (createdSlug) onNavigate(`/teams/${encodeURIComponent(createdSlug)}`);
            else setReloadKey((k) => k + 1);
          }}
        />
      )}
    </CommunityPage>
  );
}

function CreateTeamModal({ onClose, onCreated }: { onClose: () => void; onCreated: (slug: string) => void }) {
  const [name, setName] = useState('');
  const [slug, setSlug] = useState('');
  const [slugTouched, setSlugTouched] = useState(false);
  const [description, setDescription] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const handleNameChange = (value: string) => {
    setName(value);
    if (!slugTouched) setSlug(slugify(value));
  };

  const submit = async () => {
    const trimmedName = name.trim();
    const trimmedSlug = slug.trim().toLowerCase();
    if (!trimmedName) {
      setError('Team name is required.');
      return;
    }
    if (!TEAM_SLUG_RE.test(trimmedSlug)) {
      setError('Slug must be 3–32 lowercase letters, numbers, or hyphens.');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const detail = await createTeam({
        name: trimmedName.slice(0, 80),
        slug: trimmedSlug,
        description: description.trim().slice(0, 1000),
      });
      onCreated(detail.team.slug || trimmedSlug);
    } catch (e) {
      setError(errorMessage(e));
      setBusy(false);
    }
  };

  return (
    <CommunityModal
      title="Create Team"
      onClose={onClose}
      testId="create-team-modal"
      footer={
        <>
          <button type="button" className="ghost-btn" onClick={onClose} disabled={busy}>
            Cancel
          </button>
          <button type="submit" form="create-team-form" className="primary-btn" disabled={busy}>
            {busy ? 'Creating…' : 'Create Team'}
          </button>
        </>
      }
    >
      <form
        id="create-team-form"
        className="cm-form"
        onSubmit={(e) => {
          e.preventDefault();
          void submit();
        }}
      >
        <label className="cm-field">
          <span>Team name</span>
          <input
            className="cm-input"
            name="name"
            maxLength={80}
            required
            value={name}
            onChange={(e) => handleNameChange(e.target.value)}
          />
        </label>
        <label className="cm-field">
          <span>URL slug</span>
          <input
            className="cm-input"
            name="slug"
            maxLength={32}
            required
            placeholder="my-chess-club"
            value={slug}
            onChange={(e) => {
              setSlugTouched(true);
              setSlug(e.target.value.toLowerCase());
            }}
          />
          <small className="cm-muted">Lowercase letters, digits, and hyphens (3–32 chars).</small>
        </label>
        <label className="cm-field">
          <span>Description</span>
          <textarea
            className="cm-input"
            name="description"
            rows={3}
            maxLength={1000}
            value={description}
            onChange={(e) => setDescription(e.target.value)}
          />
        </label>
        <CommunityError message={error} />
      </form>
    </CommunityModal>
  );
}

function TeamDetailView({
  slug,
  currentUser,
  onNavigate,
  onOpenAuth,
}: CommunityPageBaseProps & { slug: string }) {
  const [detail, setDetail] = useState<TeamDetail | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const load = useCallback(
    async (signal?: AbortSignal) => {
      try {
        const res = await getTeam(slug, currentUser?.id, signal);
        if (signal?.aborted) return;
        setDetail(res);
        setError(null);
      } catch (e) {
        if (signal?.aborted) return;
        setError(errorMessage(e));
      }
    },
    [slug, currentUser?.id],
  );

  useEffect(() => {
    const ctrl = new AbortController();
    void load(ctrl.signal);
    return () => ctrl.abort();
  }, [load]);

  const handleJoinLeave = async () => {
    if (!detail) return;
    if (!currentUser) {
      onOpenAuth('login');
      return;
    }
    setBusy(true);
    setError(null);
    setNotice(null);
    try {
      if (detail.isMember) {
        await leaveTeam(detail.team.slug);
        setNotice('You left the team.');
      } else {
        await joinTeam(detail.team.slug);
        setNotice('Welcome to the team!');
      }
      await load();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setBusy(false);
    }
  };

  if (!detail) {
    return (
      <CommunityPage testId="team-detail-page" title="Team">
        {error ? (
          <>
            <CommunityError message={error} onRetry={() => void load()} />
            <p>
              <RouteLink to="/teams" onNavigate={onNavigate}>
                ← Back to teams
              </RouteLink>
            </p>
          </>
        ) : (
          <CommunityLoading label="Loading team…" />
        )}
      </CommunityPage>
    );
  }

  const { team, members, isMember } = detail;

  return (
    <CommunityPage
      testId="team-detail-page"
      title={team.name}
      subtitle={
        <>
          <RouteLink to="/teams" onNavigate={onNavigate}>
            Teams
          </RouteLink>{' '}
          · <code>/teams/{team.slug}</code>
          {team.createdAt && <> · Created {formatDate(team.createdAt)}</>}
        </>
      }
      actions={
        currentUser ? (
          <button
            type="button"
            className={isMember ? 'ghost-btn' : 'primary-btn'}
            disabled={busy}
            onClick={() => void handleJoinLeave()}
          >
            {busy ? 'Working…' : isMember ? 'Leave Team' : 'Join Team'}
          </button>
        ) : (
          <button type="button" className="primary-btn" onClick={() => onOpenAuth('login')}>
            Sign in to Join
          </button>
        )
      }
    >
      <CommunityError message={error} />
      <CommunityNotice message={notice} />

      <section className="cm-card team-banner">
        <div className="team-banner-stats">
          <div className="cm-stat">
            <span className="cm-stat-value">{team.memberCount}</span>
            <span className="cm-stat-label">Members</span>
          </div>
          {team.leaderUsername && (
            <div className="cm-stat">
              <span className="cm-stat-value">
                <UserLink username={team.leaderUsername} onNavigate={onNavigate} />
              </span>
              <span className="cm-stat-label">Team Leader</span>
            </div>
          )}
        </div>
        {team.description ? (
          <p className="team-description">{team.description}</p>
        ) : (
          <p className="cm-muted">No team description yet.</p>
        )}
      </section>

      <section className="cm-card">
        <div className="cm-section-head">
          <h2>Member Roster ({members.length})</h2>
        </div>
        {members.length === 0 ? (
          <p className="cm-muted">No members listed.</p>
        ) : (
          <ul className="cm-roster" aria-label="Team members">
            {members.map((m) => (
              <li key={m.userId || m.username} className="cm-roster-row">
                <div className="cm-row">
                  <UserLink username={m.username} onNavigate={onNavigate} />
                  {m.role === 'leader' && <span className="cm-pill cm-pill-leader">Leader</span>}
                </div>
                {m.joinedAt && <span className="cm-muted">Joined {formatDate(m.joinedAt)}</span>}
              </li>
            ))}
          </ul>
        )}
      </section>
    </CommunityPage>
  );
}

export default TeamsPage;
