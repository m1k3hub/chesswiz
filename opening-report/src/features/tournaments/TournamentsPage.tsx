import { useCallback, useEffect, useState } from 'react';
import { classifyTimeControlKind, formatTimeControlLabel } from '@/features/play/playRouting';
import type { AuthModalTab } from '@/features/auth/AuthModal';
import {
  CHESS_VARIANT_OPTIONS,
  formatChessVariant,
  type AccountUser,
  type ChessVariant,
  type TournamentStatus,
  type TournamentSummary,
  type TournamentSystem,
} from '@/types';
import { createTournament, joinTournament, listTournaments } from './tournamentApi';
import TournamentDetail from './TournamentDetail';
import './tournaments.css';

export interface TournamentsPageProps {
  tournamentId?: string | null;
  currentUser: AccountUser | null;
  onNavigate: (path: string) => void;
  onWatchMatch: (matchId: string) => void;
  onOpenAuth: (tab: AuthModalTab) => void;
}

type StatusFilter = 'all' | TournamentStatus;
type SystemFilter = 'all' | TournamentSystem;

const TC_PRESETS = [
  { label: '1+0', minutes: 1, increment: 0 },
  { label: '3+0', minutes: 3, increment: 0 },
  { label: '3+2', minutes: 3, increment: 2 },
  { label: '5+0', minutes: 5, increment: 0 },
  { label: '5+3', minutes: 5, increment: 3 },
  { label: '10+0', minutes: 10, increment: 0 },
  { label: '10+5', minutes: 10, increment: 5 },
] as const;

const STATUS_TABS: ReadonlyArray<{ value: StatusFilter; label: string }> = [
  { value: 'all', label: 'All' },
  { value: 'started', label: 'Live' },
  { value: 'created', label: 'Upcoming' },
  { value: 'finished', label: 'Finished' },
];

function statusBadgeLabel(status: TournamentStatus): string {
  if (status === 'started') return 'Live';
  if (status === 'created') return 'Upcoming';
  return 'Finished';
}

export function TournamentsPage({
  tournamentId = null,
  currentUser,
  onNavigate,
  onWatchMatch,
  onOpenAuth,
}: TournamentsPageProps) {
  const [tournaments, setTournaments] = useState<TournamentSummary[]>([]);
  const [statusFilter, setStatusFilter] = useState<StatusFilter>('all');
  const [systemFilter, setSystemFilter] = useState<SystemFilter>('all');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [joiningId, setJoiningId] = useState<string | null>(null);

  // Create Tournament modal state
  const [modalOpen, setModalOpen] = useState(false);
  const [name, setName] = useState('');
  const [system, setSystem] = useState<TournamentSystem>('arena');
  const [variant, setVariant] = useState<ChessVariant>('standard');
  const [minutes, setMinutes] = useState(3);
  const [increment, setIncrement] = useState(2);
  const [rated, setRated] = useState(true);
  const [durationMinutes, setDurationMinutes] = useState(30);
  const [nbRounds, setNbRounds] = useState(5);
  const [berserkable, setBerserkable] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [formError, setFormError] = useState<string | null>(null);

  const loadList = useCallback(async () => {
    setLoading(true);
    setError(null);
    try {
      const list = await listTournaments({
        status: statusFilter,
        system: systemFilter,
      });
      setTournaments(list);
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setLoading(false);
    }
  }, [statusFilter, systemFilter]);

  useEffect(() => {
    if (tournamentId) return;
    void loadList();
  }, [tournamentId, loadList]);

  if (tournamentId) {
    return (
      <TournamentDetail
        tournamentId={tournamentId}
        currentUser={currentUser}
        onNavigate={onNavigate}
        onWatchMatch={onWatchMatch}
        onOpenAuth={onOpenAuth}
      />
    );
  }

  const handleOpenCreate = () => {
    if (!currentUser) {
      onOpenAuth('login');
      return;
    }
    setFormError(null);
    setModalOpen(true);
  };

  const handleJoinCard = async (id: string) => {
    if (!currentUser) {
      onOpenAuth('login');
      return;
    }
    setJoiningId(id);
    setError(null);
    try {
      await joinTournament(id);
      onNavigate(`/tournaments/${encodeURIComponent(id)}`);
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setJoiningId(null);
    }
  };

  const handleCreateSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (submitting) return;
    const trimmed = name.trim();
    if (!trimmed) {
      setFormError('Tournament name is required.');
      return;
    }
    const baseSeconds = Math.max(30, Math.round(minutes * 60));
    const incSeconds = Math.max(0, Math.round(increment));
    setSubmitting(true);
    setFormError(null);
    try {
      const created = await createTournament({
        name: trimmed,
        system,
        variant,
        timeControl: {
          kind: classifyTimeControlKind(baseSeconds, incSeconds),
          baseSeconds,
          incrementSeconds: incSeconds,
        },
        rated,
        ...(system === 'arena'
          ? { durationMinutes: Math.max(5, Math.min(360, durationMinutes)), berserkable }
          : { nbRounds: Math.max(2, Math.min(15, nbRounds)), berserkable: false }),
      });
      setModalOpen(false);
      setName('');
      onNavigate(`/tournaments/${encodeURIComponent(created.tournament.id)}`);
    } catch (err) {
      setFormError(err instanceof Error ? err.message : String(err));
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <div className="tournaments-page">
      <div className="tournaments-header">
        <div>
          <h2>Tournaments</h2>
          <p className="tournaments-subtitle">
            Join live Arena and Swiss events or launch your own tournament across 7 chess variants.
          </p>
        </div>
        <button type="button" className="primary-btn" onClick={handleOpenCreate}>
          ＋ Create Tournament
        </button>
      </div>

      <div className="tournaments-filters">
        <div className="tournaments-tab-row" role="tablist" aria-label="Tournament status filter">
          {STATUS_TABS.map((tab) => (
            <button
              key={tab.value}
              type="button"
              role="tab"
              aria-selected={statusFilter === tab.value}
              className={`tournaments-tab${statusFilter === tab.value ? ' active' : ''}`}
              onClick={() => setStatusFilter(tab.value)}
            >
              {tab.label}
            </button>
          ))}
        </div>

        <div className="tournaments-system-pills" role="group" aria-label="Tournament system filter">
          {(['all', 'arena', 'swiss'] as const).map((sys) => (
            <button
              key={sys}
              type="button"
              className={`tournaments-pill${systemFilter === sys ? ' active' : ''}`}
              onClick={() => setSystemFilter(sys)}
            >
              {sys === 'all' ? 'All Systems' : sys === 'arena' ? 'Arena' : 'Swiss'}
            </button>
          ))}
        </div>
      </div>

      {error && (
        <div className="tournaments-error" role="alert">
          {error}
        </div>
      )}

      {loading && tournaments.length === 0 ? (
        <div className="tournaments-empty">Loading tournaments…</div>
      ) : tournaments.length === 0 ? (
        <div className="tournaments-empty">
          No tournaments match this filter yet. Create one to start an Arena or Swiss event!
        </div>
      ) : (
        <div className="tournaments-grid">
          {tournaments.map((t) => (
            <article key={t.id} className="tournament-card" data-tournament-card={t.id}>
              <div className="tournament-card-top">
                <button
                  type="button"
                  className="tournament-card-title"
                  onClick={() => onNavigate(`/tournaments/${encodeURIComponent(t.id)}`)}
                >
                  {t.name}
                </button>
                <span className={`tournament-badge status-${t.status}`}>
                  {statusBadgeLabel(t.status)}
                </span>
              </div>

              <div className="tournament-badges">
                <span className={`tournament-badge system-${t.system}`}>
                  {t.system === 'arena' ? 'Arena' : 'Swiss'}
                </span>
                <span className="tournament-badge">{formatChessVariant(t.variant)}</span>
                <span className="tournament-badge">{formatTimeControlLabel(t.timeControl)}</span>
                <span className="tournament-badge">{t.rated ? 'Rated' : 'Casual'}</span>
                {t.system === 'arena' && t.berserkable && (
                  <span className="tournament-badge">⚡ Berserk</span>
                )}
              </div>

              <div className="tournament-card-meta">
                <span>{t.nbPlayers ?? 0} players</span>
                {t.system === 'arena' && t.durationMinutes && <span>{t.durationMinutes} min</span>}
                {t.system === 'swiss' && (
                  <span>
                    Rd {t.currentRound ?? 0}/{t.nbRounds ?? 0}
                  </span>
                )}
              </div>

              <div className="tournament-card-actions">
                <button
                  type="button"
                  className="ghost-btn small-action"
                  onClick={() => onNavigate(`/tournaments/${encodeURIComponent(t.id)}`)}
                >
                  View
                </button>
                {t.status !== 'finished' && (
                  <button
                    type="button"
                    className="primary-btn small-action"
                    disabled={joiningId === t.id}
                    onClick={() => void handleJoinCard(t.id)}
                  >
                    {joiningId === t.id ? 'Joining…' : 'Join'}
                  </button>
                )}
              </div>
            </article>
          ))}
        </div>
      )}

      {modalOpen && (
        <div
          className="tournament-modal-backdrop"
          role="dialog"
          aria-modal="true"
          aria-labelledby="create-tournament-title"
        >
          <div className="tournament-modal">
            <div className="tournament-modal-head">
              <h3 id="create-tournament-title">Create Tournament</h3>
              <button
                type="button"
                className="ghost-btn small-action"
                aria-label="Close modal"
                onClick={() => setModalOpen(false)}
              >
                ✕
              </button>
            </div>

            <form className="tournament-form" onSubmit={(e) => void handleCreateSubmit(e)}>
              <div className="tournament-field">
                <label htmlFor="t-name">Tournament Name</label>
                <input
                  id="t-name"
                  type="text"
                  required
                  maxLength={80}
                  placeholder="Friday Night Blitz Arena"
                  value={name}
                  onChange={(e) => setName(e.target.value)}
                />
              </div>

              <div className="tournament-field">
                <label>System</label>
                <div className="tournament-segmented" role="group" aria-label="Tournament system">
                  <button
                    type="button"
                    className={system === 'arena' ? 'active' : ''}
                    aria-pressed={system === 'arena'}
                    onClick={() => setSystem('arena')}
                  >
                    Arena
                  </button>
                  <button
                    type="button"
                    className={system === 'swiss' ? 'active' : ''}
                    aria-pressed={system === 'swiss'}
                    onClick={() => setSystem('swiss')}
                  >
                    Swiss
                  </button>
                </div>
              </div>

              <div className="tournament-field">
                <label htmlFor="t-variant">Variant</label>
                <select
                  id="t-variant"
                  value={variant}
                  onChange={(e) => setVariant(e.target.value as ChessVariant)}
                >
                  {CHESS_VARIANT_OPTIONS.map((opt) => (
                    <option key={opt.value} value={opt.value}>
                      {opt.label}
                    </option>
                  ))}
                </select>
              </div>

              <div className="tournament-field">
                <label>Time Control</label>
                <div className="tournament-tc-presets">
                  {TC_PRESETS.map((p) => (
                    <button
                      key={p.label}
                      type="button"
                      className={`tournament-tc-chip${
                        minutes === p.minutes && increment === p.increment ? ' active' : ''
                      }`}
                      onClick={() => {
                        setMinutes(p.minutes);
                        setIncrement(p.increment);
                      }}
                    >
                      {p.label}
                    </button>
                  ))}
                </div>
                <div className="tournament-field-row">
                  <div className="tournament-field">
                    <label htmlFor="t-minutes">Minutes</label>
                    <input
                      id="t-minutes"
                      type="number"
                      min={0.5}
                      max={60}
                      step={0.5}
                      value={minutes}
                      onChange={(e) => setMinutes(Number(e.target.value))}
                    />
                  </div>
                  <div className="tournament-field">
                    <label htmlFor="t-increment">Increment (sec)</label>
                    <input
                      id="t-increment"
                      type="number"
                      min={0}
                      max={60}
                      step={1}
                      value={increment}
                      onChange={(e) => setIncrement(Number(e.target.value))}
                    />
                  </div>
                </div>
              </div>

              {system === 'arena' ? (
                <div className="tournament-field">
                  <label htmlFor="t-duration">Duration (minutes)</label>
                  <input
                    id="t-duration"
                    type="number"
                    min={5}
                    max={360}
                    step={5}
                    value={durationMinutes}
                    onChange={(e) => setDurationMinutes(Number(e.target.value))}
                  />
                </div>
              ) : (
                <div className="tournament-field">
                  <label htmlFor="t-rounds">Rounds</label>
                  <input
                    id="t-rounds"
                    type="number"
                    min={2}
                    max={15}
                    step={1}
                    value={nbRounds}
                    onChange={(e) => setNbRounds(Number(e.target.value))}
                  />
                </div>
              )}

              <div className="tournament-checks">
                <label className="tournament-check">
                  <input
                    type="checkbox"
                    checked={rated}
                    onChange={(e) => setRated(e.target.checked)}
                  />
                  Rated
                </label>
                {system === 'arena' && (
                  <label className="tournament-check">
                    <input
                      type="checkbox"
                      checked={berserkable}
                      onChange={(e) => setBerserkable(e.target.checked)}
                    />
                    Allow Berserk
                  </label>
                )}
              </div>

              {formError && (
                <div className="tournaments-error" role="alert">
                  {formError}
                </div>
              )}

              <div className="tournament-modal-footer">
                <button type="button" className="ghost-btn" onClick={() => setModalOpen(false)}>
                  Cancel
                </button>
                <button type="submit" className="primary-btn" disabled={submitting}>
                  {submitting ? 'Creating…' : 'Create Tournament'}
                </button>
              </div>
            </form>
          </div>
        </div>
      )}
    </div>
  );
}

export default TournamentsPage;
