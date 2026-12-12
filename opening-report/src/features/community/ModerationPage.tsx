/**
 * ModerationPage — `/mod` Fair-Play Moderator Console.
 *
 * Fetches `GET /api/mod/queue` (gracefully rendering "Moderator access required"
 * on 401/403). Displays reports prioritized by Jev/fallback fair-play triage
 * verdict, confidence %, source (`jev` / `fallback`), structured numeric stats,
 * clickable user & match links, and human resolution buttons (`Dismiss`, `Warn`,
 * `Mark Fair-Play`) calling `POST /api/mod/reports/{id}/resolve`.
 *
 * Frontend renders advisory triage results only — humans decide every action.
 */

import { useCallback, useEffect, useState } from 'react';
import {
  CommunityApiError,
  errorMessage,
  formatDate,
  getModQueue,
  resolveModReport,
  TRIAGE_LABEL,
  type CommunityPageBaseProps,
  type ModDecision,
  type ModReport,
} from './communityApi';
import {
  CommunityError,
  CommunityLoading,
  CommunityNotice,
  CommunityPage,
  RouteLink,
  UserLink,
} from './CommunityUi';

export type ModerationPageProps = CommunityPageBaseProps;

type QueueFilter = 'open' | 'resolved' | 'all';

const DECISION_LABELS: Record<ModDecision, string> = {
  dismiss: 'Dismiss',
  warn: 'Warn',
  mark_fair_play: 'Mark Fair-Play',
};

function formatConfidence(conf: number | null): string | null {
  if (conf === null) return null;
  const pct = Math.round(Math.max(0, Math.min(1, conf)) * 100);
  return `${pct}%`;
}

export function ModerationPage({ currentUser, onNavigate, onOpenAuth }: ModerationPageProps) {
  const [filter, setFilter] = useState<QueueFilter>('open');
  const [reports, setReports] = useState<ModReport[] | null>(null);
  const [accessDenied, setAccessDenied] = useState<401 | 403 | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [notes, setNotes] = useState<Record<string, string>>({});
  const [busyId, setBusyId] = useState<string | null>(null);
  const [reloadKey, setReloadKey] = useState(0);

  const load = useCallback(
    async (signal?: AbortSignal) => {
      setError(null);
      setAccessDenied(null);
      setReports(null);
      try {
        const list = await getModQueue(filter, signal);
        if (!signal?.aborted) setReports(list);
      } catch (e) {
        if (signal?.aborted) return;
        if (e instanceof CommunityApiError && (e.status === 401 || e.status === 403)) {
          setAccessDenied(e.status);
          setReports([]);
        } else {
          setError(errorMessage(e));
          setReports([]);
        }
      }
    },
    [filter],
  );

  useEffect(() => {
    const ctrl = new AbortController();
    void load(ctrl.signal);
    return () => ctrl.abort();
  }, [load, reloadKey, currentUser?.id, currentUser?.title]);

  const handleResolve = async (report: ModReport, decision: ModDecision) => {
    setBusyId(report.id);
    setError(null);
    setNotice(null);
    try {
      const note = (notes[report.id] || '').trim() || undefined;
      await resolveModReport(report.id, decision, note);
      setNotice(`Report against @${report.targetUsername} resolved: ${DECISION_LABELS[decision]}.`);
      setNotes((prev) => {
        const next = { ...prev };
        delete next[report.id];
        return next;
      });
      await load();
    } catch (e) {
      setError(`Could not resolve report: ${errorMessage(e)}`);
    } finally {
      setBusyId(null);
    }
  };

  if (accessDenied) {
    return (
      <CommunityPage
        testId="moderation-page"
        title="Fair-Play Moderator Console"
        subtitle="Advisory fair-play triage queue for human moderators."
      >
        <div className="cm-card cm-access-gate" role="alert" data-testid="mod-access-denied">
          <h2>Moderator access required</h2>
          <p className="cm-muted">
            {accessDenied === 401
              ? 'Sign in with a moderator account to review fair-play reports.'
              : 'Your account does not have moderator privileges to view this queue.'}
          </p>
          <div className="cm-row">
            {accessDenied === 401 && (
              <button type="button" className="primary-btn" onClick={() => onOpenAuth('login')}>
                Sign In
              </button>
            )}
            <button type="button" className="ghost-btn" onClick={() => onNavigate('/')}>
              Return to Lobby
            </button>
          </div>
        </div>
      </CommunityPage>
    );
  }

  return (
    <CommunityPage
      testId="moderation-page"
      title="Fair-Play Moderator Console"
      subtitle="Prioritized reports with advisory Jev / heuristic triage. Every decision is made by a human moderator."
      actions={
        <button type="button" className="ghost-btn" onClick={() => setReloadKey((k) => k + 1)}>
          Refresh Queue
        </button>
      }
    >
      <div className="cm-toolbar">
        <div className="cm-tabs" role="tablist" aria-label="Report queue filter">
          {(['open', 'resolved', 'all'] as const).map((tab) => (
            <button
              key={tab}
              type="button"
              role="tab"
              aria-selected={filter === tab}
              className={`cm-tab ${filter === tab ? 'active' : ''}`}
              onClick={() => setFilter(tab)}
            >
              {tab === 'open' ? 'Open' : tab === 'resolved' ? 'Resolved' : 'All'}
            </button>
          ))}
        </div>
      </div>

      <CommunityError message={error} onRetry={() => setReloadKey((k) => k + 1)} />
      <CommunityNotice message={notice} />

      {reports === null ? (
        <CommunityLoading label="Loading moderation queue…" />
      ) : reports.length === 0 ? (
        <div className="cm-empty">
          <p>No {filter === 'all' ? '' : `${filter} `}fair-play reports in the queue.</p>
        </div>
      ) : (
        <ul className="mod-report-list" aria-label="Moderation reports">
          {reports.map((r) => {
            const conf = formatConfidence(r.confidence);
            const busy = busyId === r.id;
            return (
              <li
                key={r.id}
                className={`cm-card mod-report-card verdict-${r.verdict}`}
                data-report-id={r.id}
                data-verdict={r.verdict}
              >
                <div className="mod-report-head">
                  <div className="cm-row">
                    <span className={`mod-verdict-badge verdict-${r.verdict}`}>
                      {TRIAGE_LABEL[r.verdict]}
                    </span>
                    {conf && <span className="cm-pill mod-confidence">{conf}</span>}
                    <span className={`cm-pill mod-source source-${r.source}`}>{r.source}</span>
                    <span className="cm-pill">{r.category}</span>
                    {r.status === 'resolved' && (
                      <span className="cm-pill cm-pill-resolved">
                        Resolved{r.decision ? `: ${r.decision}` : ''}
                      </span>
                    )}
                  </div>
                  {r.createdAt && <span className="cm-muted">{formatDate(r.createdAt)}</span>}
                </div>

                <div className="mod-report-meta">
                  <span>
                    Target: <UserLink username={r.targetUsername} onNavigate={onNavigate} />
                  </span>
                  {r.reporterUsername && (
                    <span>
                      Reporter: <UserLink username={r.reporterUsername} onNavigate={onNavigate} />
                    </span>
                  )}
                  {r.matchId && (
                    <span>
                      Game:{' '}
                      <RouteLink to={`/game/${encodeURIComponent(r.matchId)}`} onNavigate={onNavigate}>
                        {r.matchId}
                      </RouteLink>
                    </span>
                  )}
                </div>

                {r.note && <p className="mod-report-note">“{r.note}”</p>}

                <dl className="mod-stats-grid" aria-label="Structured fair-play metrics">
                  <div>
                    <dt>ACPL</dt>
                    <dd>{r.stats.acpl !== null ? r.stats.acpl.toFixed(1) : '—'}</dd>
                  </div>
                  <div>
                    <dt>Accuracy</dt>
                    <dd>{r.stats.accuracy !== null ? `${r.stats.accuracy.toFixed(1)}%` : '—'}</dd>
                  </div>
                  <div>
                    <dt>Instant moves</dt>
                    <dd>{r.stats.instantMoves !== null ? r.stats.instantMoves : '—'}</dd>
                  </div>
                  <div>
                    <dt>Blur count</dt>
                    <dd>{r.stats.blurCount !== null ? r.stats.blurCount : '—'}</dd>
                  </div>
                  {r.stats.movesCount !== null && (
                    <div>
                      <dt>Moves</dt>
                      <dd>{r.stats.movesCount}</dd>
                    </div>
                  )}
                  {r.stats.moveTimeStdMs !== null && (
                    <div>
                      <dt>Move time σ</dt>
                      <dd>{Math.round(r.stats.moveTimeStdMs)} ms</dd>
                    </div>
                  )}
                </dl>

                {r.reasons.length > 0 && (
                  <ul className="mod-reasons" aria-label="Triage signals">
                    {r.reasons.map((reason, idx) => (
                      <li key={idx}>{reason}</li>
                    ))}
                  </ul>
                )}

                {r.status === 'open' ? (
                  <div className="mod-resolve-bar">
                    <input
                      type="text"
                      className="cm-input mod-note-input"
                      placeholder="Optional moderator note…"
                      aria-label={`Moderator note for ${r.targetUsername}`}
                      maxLength={300}
                      value={notes[r.id] ?? ''}
                      onChange={(e) => setNotes((prev) => ({ ...prev, [r.id]: e.target.value }))}
                    />
                    <div className="mod-resolve-actions">
                      <button
                        type="button"
                        className="ghost-btn small-action"
                        disabled={busy}
                        onClick={() => void handleResolve(r, 'dismiss')}
                      >
                        Dismiss
                      </button>
                      <button
                        type="button"
                        className="ghost-btn small-action mod-btn-warn"
                        disabled={busy}
                        onClick={() => void handleResolve(r, 'warn')}
                      >
                        Warn
                      </button>
                      <button
                        type="button"
                        className="primary-btn small-action mod-btn-fp"
                        disabled={busy}
                        onClick={() => void handleResolve(r, 'mark_fair_play')}
                      >
                        Mark Fair-Play
                      </button>
                    </div>
                  </div>
                ) : (
                  r.moderatorNote && <p className="cm-muted">Moderator note: {r.moderatorNote}</p>
                )}
              </li>
            );
          })}
        </ul>
      )}
    </CommunityPage>
  );
}

export default ModerationPage;
