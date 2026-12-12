/**
 * SimulsPage — `/simuls` browser (Open/Live/Finished filter + Host a Simul
 * modal) and `/simuls/:id` lobby (host info, applicants table, Join Simul,
 * host Accept & Start Simul controls, and active game Watch links).
 */

import { useCallback, useEffect, useMemo, useState } from 'react';
import {
  acceptSimulApplicant,
  classifyTimeKind,
  COMMUNITY_VARIANTS,
  createSimul,
  errorMessage,
  formatClock,
  getSimul,
  joinSimul,
  listSimuls,
  startSimul,
  variantLabel,
  type CommunityPageBaseProps,
  type SimulDetail,
  type SimulPhase,
  type SimulSummary,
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

export interface SimulsPageProps extends CommunityPageBaseProps {
  simulId: string | null;
}

export function SimulsPage({ simulId, currentUser, onNavigate, onOpenAuth }: SimulsPageProps) {
  if (simulId) {
    return (
      <SimulDetailView
        key={simulId}
        simulId={simulId}
        currentUser={currentUser}
        onNavigate={onNavigate}
        onOpenAuth={onOpenAuth}
      />
    );
  }
  return <SimulsBrowser currentUser={currentUser} onNavigate={onNavigate} onOpenAuth={onOpenAuth} />;
}

type SimulFilter = 'all' | SimulPhase;

function phaseLabel(p: SimulPhase): string {
  if (p === 'live') return 'Live';
  if (p === 'finished') return 'Finished';
  return 'Open';
}

function SimulsBrowser({ currentUser, onNavigate, onOpenAuth }: CommunityPageBaseProps) {
  const [simuls, setSimuls] = useState<SimulSummary[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [filter, setFilter] = useState<SimulFilter>('all');
  const [hostOpen, setHostOpen] = useState(false);
  const [reloadKey, setReloadKey] = useState(0);

  useEffect(() => {
    const ctrl = new AbortController();
    setError(null);
    setSimuls(null);
    const apiStatus = filter === 'live' ? 'started' : filter === 'all' ? '' : filter;
    listSimuls(apiStatus, ctrl.signal)
      .then((list) => {
        if (!ctrl.signal.aborted) setSimuls(list);
      })
      .catch((e) => {
        if (!ctrl.signal.aborted) {
          setError(errorMessage(e));
          setSimuls([]);
        }
      });
    return () => ctrl.abort();
  }, [filter, reloadKey]);

  const visible = useMemo(() => {
    if (!simuls) return null;
    if (filter === 'all') return simuls;
    return simuls.filter((s) => s.status === filter);
  }, [simuls, filter]);

  return (
    <CommunityPage
      testId="simuls-page"
      title="Simultaneous Exhibitions"
      subtitle="One host plays multiple challengers at once with configurable extra host clock."
      actions={
        currentUser ? (
          <button type="button" className="primary-btn" onClick={() => setHostOpen(true)}>
            + Host a Simul
          </button>
        ) : (
          <button type="button" className="ghost-btn" onClick={() => onOpenAuth('login')}>
            Sign in to host
          </button>
        )
      }
    >
      <div className="cm-toolbar">
        <div className="cm-tabs" role="tablist" aria-label="Simul status filter">
          {(['all', 'open', 'live', 'finished'] as const).map((tab) => (
            <button
              key={tab}
              type="button"
              role="tab"
              aria-selected={filter === tab}
              className={`cm-tab ${filter === tab ? 'active' : ''}`}
              onClick={() => setFilter(tab)}
            >
              {tab === 'all' ? 'All' : phaseLabel(tab)}
            </button>
          ))}
        </div>
      </div>

      <CommunityError message={error} onRetry={() => setReloadKey((k) => k + 1)} />

      {visible === null ? (
        <CommunityLoading label="Loading simuls…" />
      ) : visible.length === 0 ? (
        <div className="cm-empty">
          <p>No simuls match this filter.</p>
          {!currentUser && <SignInPrompt what="host or join a simul" onOpenAuth={onOpenAuth} />}
        </div>
      ) : (
        <ul className="cm-card-grid" aria-label="Simuls">
          {visible.map((s) => (
            <li key={s.id} className="cm-card simul-card" data-simul-id={s.id}>
              <div className="cm-card-top">
                <RouteLink to={`/simuls/${encodeURIComponent(s.id)}`} onNavigate={onNavigate} className="cm-card-title">
                  {s.name}
                </RouteLink>
                <span className={`cm-pill cm-pill-status-${s.status}`}>{phaseLabel(s.status)}</span>
              </div>
              <div className="cm-card-meta">
                <span>
                  Host: <UserLink username={s.hostUsername} onNavigate={onNavigate} />
                </span>
                <span>{variantLabel(s.variant)}</span>
                <span>
                  {formatClock(s.timeControl)}
                  {s.clockExtraMinutes > 0 ? ` (+${s.clockExtraMinutes}m host)` : ''}
                </span>
                <span>
                  {s.applicantCount} challenger{s.applicantCount === 1 ? '' : 's'}
                </span>
              </div>
            </li>
          ))}
        </ul>
      )}

      {hostOpen && (
        <HostSimulModal
          onClose={() => setHostOpen(false)}
          onCreated={(id) => {
            setHostOpen(false);
            if (id) onNavigate(`/simuls/${encodeURIComponent(id)}`);
            else setReloadKey((k) => k + 1);
          }}
        />
      )}
    </CommunityPage>
  );
}

function HostSimulModal({ onClose, onCreated }: { onClose: () => void; onCreated: (id: string) => void }) {
  const [name, setName] = useState('');
  const [variant, setVariant] = useState('standard');
  const [baseMinutes, setBaseMinutes] = useState(10);
  const [incrementSeconds, setIncrementSeconds] = useState(5);
  const [clockExtraMinutes, setClockExtraMinutes] = useState(15);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const submit = async () => {
    const trimmed = name.trim();
    if (!trimmed) {
      setError('Simul name is required.');
      return;
    }
    const baseSeconds = Math.max(60, Math.round(baseMinutes * 60));
    const inc = Math.max(0, Math.round(incrementSeconds));
    const extra = Math.max(0, Math.min(60, Math.round(clockExtraMinutes)));
    setBusy(true);
    setError(null);
    try {
      const detail = await createSimul({
        name: trimmed.slice(0, 100),
        variant,
        timeControl: { kind: classifyTimeKind(baseSeconds, inc), baseSeconds, incrementSeconds: inc },
        clockExtraMinutes: extra,
      });
      onCreated(detail.simul.id);
    } catch (e) {
      setError(errorMessage(e));
      setBusy(false);
    }
  };

  return (
    <CommunityModal
      title="Host a Simul"
      onClose={onClose}
      testId="host-simul-modal"
      footer={
        <>
          <button type="button" className="ghost-btn" onClick={onClose} disabled={busy}>
            Cancel
          </button>
          <button type="submit" form="host-simul-form" className="primary-btn" disabled={busy}>
            {busy ? 'Creating…' : 'Create Simul'}
          </button>
        </>
      }
    >
      <form
        id="host-simul-form"
        className="cm-form"
        onSubmit={(e) => {
          e.preventDefault();
          void submit();
        }}
      >
        <label className="cm-field">
          <span>Simul name</span>
          <input
            className="cm-input"
            name="name"
            maxLength={100}
            required
            placeholder="Friday Night Blitz Simul"
            value={name}
            onChange={(e) => setName(e.target.value)}
          />
        </label>
        <label className="cm-field">
          <span>Variant</span>
          <select className="cm-input" name="variant" value={variant} onChange={(e) => setVariant(e.target.value)}>
            {COMMUNITY_VARIANTS.map((v) => (
              <option key={v.id} value={v.id}>
                {v.label}
              </option>
            ))}
          </select>
        </label>
        <div className="cm-form-grid">
          <label className="cm-field">
            <span>Minutes per side</span>
            <input
              type="number"
              className="cm-input"
              name="baseMinutes"
              min={1}
              max={120}
              value={baseMinutes}
              onChange={(e) => setBaseMinutes(Number(e.target.value))}
            />
          </label>
          <label className="cm-field">
            <span>Increment (sec)</span>
            <input
              type="number"
              className="cm-input"
              name="incrementSeconds"
              min={0}
              max={60}
              value={incrementSeconds}
              onChange={(e) => setIncrementSeconds(Number(e.target.value))}
            />
          </label>
          <label className="cm-field">
            <span>Host extra time (min)</span>
            <input
              type="number"
              className="cm-input"
              name="clockExtraMinutes"
              min={0}
              max={60}
              value={clockExtraMinutes}
              onChange={(e) => setClockExtraMinutes(Number(e.target.value))}
            />
          </label>
        </div>
        <CommunityError message={error} />
      </form>
    </CommunityModal>
  );
}

function SimulDetailView({
  simulId,
  currentUser,
  onNavigate,
  onOpenAuth,
}: CommunityPageBaseProps & { simulId: string }) {
  const [detail, setDetail] = useState<SimulDetail | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [busyKey, setBusyKey] = useState<string | null>(null);

  const load = useCallback(
    async (signal?: AbortSignal) => {
      try {
        const res = await getSimul(simulId, signal);
        if (signal?.aborted) return;
        setDetail(res);
        setError(null);
      } catch (e) {
        if (signal?.aborted) return;
        setError(errorMessage(e));
      }
    },
    [simulId],
  );

  useEffect(() => {
    const ctrl = new AbortController();
    void load(ctrl.signal);
    return () => ctrl.abort();
  }, [load]);

  if (!detail) {
    return (
      <CommunityPage testId="simul-detail-page" title="Simul">
        {error ? (
          <>
            <CommunityError message={error} onRetry={() => void load()} />
            <p>
              <RouteLink to="/simuls" onNavigate={onNavigate}>
                ← Back to simuls
              </RouteLink>
            </p>
          </>
        ) : (
          <CommunityLoading label="Loading simul…" />
        )}
      </CommunityPage>
    );
  }

  const { simul, applicants } = detail;
  const isHost =
    detail.isHost !== null
      ? detail.isHost
      : Boolean(
          currentUser &&
            ((simul.hostId && simul.hostId === currentUser.id) ||
              (simul.hostUsername && simul.hostUsername.toLowerCase() === currentUser.username.toLowerCase())),
        );
  const myApplication = currentUser
    ? applicants.find(
        (a) =>
          (a.userId && a.userId === currentUser.id) ||
          (a.username && a.username.toLowerCase() === currentUser.username.toLowerCase()),
      )
    : undefined;
  const acceptedCount = applicants.filter((a) => a.status === 'accepted').length;

  const runAction = async (key: string, fn: () => Promise<void>, okMessage: string) => {
    setBusyKey(key);
    setError(null);
    setNotice(null);
    try {
      await fn();
      setNotice(okMessage);
      await load();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setBusyKey(null);
    }
  };

  return (
    <CommunityPage
      testId="simul-detail-page"
      title={simul.name}
      subtitle={
        <>
          <RouteLink to="/simuls" onNavigate={onNavigate}>
            Simuls
          </RouteLink>{' '}
          · Host: <UserLink username={simul.hostUsername} onNavigate={onNavigate} /> · {variantLabel(simul.variant)} ·{' '}
          {formatClock(simul.timeControl)}
          {simul.clockExtraMinutes > 0 && ` (+${simul.clockExtraMinutes}m host extra)`}
        </>
      }
      actions={
        <>
          <span className={`cm-pill cm-pill-status-${simul.status}`}>{phaseLabel(simul.status)}</span>
          {simul.status === 'open' && isHost && (
            <button
              type="button"
              className="primary-btn"
              disabled={busyKey !== null || acceptedCount < 1}
              title={acceptedCount < 1 ? 'Accept at least one challenger before starting' : 'Start all accepted games'}
              onClick={() => void runAction('start', () => startSimul(simul.id), 'Simul started! Games are live.')}
            >
              {busyKey === 'start' ? 'Starting…' : `Start Simul (${acceptedCount})`}
            </button>
          )}
          {simul.status === 'open' && !isHost && (
            currentUser ? (
              myApplication ? (
                <span className={`cm-pill cm-pill-${myApplication.status}`}>Applied: {myApplication.status}</span>
              ) : (
                <button
                  type="button"
                  className="primary-btn"
                  disabled={busyKey !== null}
                  onClick={() => void runAction('join', () => joinSimul(simul.id), 'Applied to join the simul.')}
                >
                  {busyKey === 'join' ? 'Joining…' : 'Join Simul'}
                </button>
              )
            ) : (
              <button type="button" className="primary-btn" onClick={() => onOpenAuth('login')}>
                Sign in to Join
              </button>
            )
          )}
        </>
      }
    >
      <CommunityError message={error} />
      <CommunityNotice message={notice} />

      <section className="cm-card">
        <div className="cm-section-head">
          <h2>Challengers ({applicants.length})</h2>
          <span className="cm-muted">{acceptedCount} accepted</span>
        </div>

        {applicants.length === 0 ? (
          <p className="cm-muted">No challengers have applied yet.</p>
        ) : (
          <div className="cm-table-wrap">
            <table className="cm-table" aria-label="Simul applicants">
              <thead>
                <tr>
                  <th>Player</th>
                  <th>Rating</th>
                  <th>Status</th>
                  <th>Action</th>
                </tr>
              </thead>
              <tbody>
                {applicants.map((a) => (
                  <tr key={a.userId || a.username}>
                    <td>
                      <UserLink username={a.username} onNavigate={onNavigate} />
                    </td>
                    <td>{a.rating ?? '—'}</td>
                    <td>
                      <span className={`cm-pill cm-pill-${a.status}`}>{a.status}</span>
                    </td>
                    <td>
                      {a.matchId ? (
                        <RouteLink
                          to={`/game/${encodeURIComponent(a.matchId)}`}
                          onNavigate={onNavigate}
                          className="primary-btn small-action cm-link-btn"
                        >
                          {isHost || (currentUser && currentUser.id === a.userId) ? 'Open Game' : 'Watch'}
                        </RouteLink>
                      ) : isHost && simul.status === 'open' && a.status === 'pending' ? (
                        <button
                          type="button"
                          className="primary-btn small-action"
                          disabled={busyKey !== null}
                          onClick={() =>
                            void runAction(
                              `accept-${a.userId}`,
                              () => acceptSimulApplicant(simul.id, a.userId),
                              `Accepted @${a.username}.`,
                            )
                          }
                        >
                          {busyKey === `accept-${a.userId}` ? 'Accepting…' : 'Accept'}
                        </button>
                      ) : (
                        <span className="cm-muted">—</span>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </CommunityPage>
  );
}

export default SimulsPage;
