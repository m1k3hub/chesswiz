import { useCallback, useEffect, useState } from 'react';
import { formatTimeControlLabel } from '@/features/play/playRouting';
import type { AuthModalTab } from '@/features/auth/AuthModal';
import {
  formatChessVariant,
  type AccountUser,
  type TournamentDetailResponse,
  type TournamentStanding,
} from '@/types';
import {
  finishTournament,
  getTournament,
  joinTournament,
  nextSwissRound,
  startTournament,
  withdrawTournament,
} from './tournamentApi';

export interface TournamentDetailProps {
  tournamentId: string;
  currentUser: AccountUser | null;
  onNavigate: (path: string) => void;
  onWatchMatch: (matchId: string) => void;
  onOpenAuth: (tab: AuthModalTab) => void;
}

function formatCountdown(endsAtMs: number | null | undefined, nowMs: number): string | null {
  if (!endsAtMs) return null;
  const remainingSec = Math.max(0, Math.floor((endsAtMs - nowMs) / 1000));
  const hrs = Math.floor(remainingSec / 3600);
  const mins = Math.floor((remainingSec % 3600) / 60);
  const secs = remainingSec % 60;
  const pad = (n: number) => String(n).padStart(2, '0');
  return hrs > 0 ? `${hrs}:${pad(mins)}:${pad(secs)}` : `${pad(mins)}:${pad(secs)}`;
}

function formatScore(score: number): string {
  return Number.isInteger(score) ? String(score) : score.toFixed(1);
}

function formatTiebreak(val: number | null | undefined): string {
  if (val === null || val === undefined || Number.isNaN(val)) return '0.0';
  return val.toFixed(1);
}

function formatStatusLabel(status: string): string {
  if (status === 'started') return 'Live';
  if (status === 'created') return 'Upcoming';
  if (status === 'finished') return 'Finished';
  return status;
}

function renderPlayerHandle(
  username: string | null | undefined,
  fallbackId: string | null | undefined,
  onNavigate: (path: string) => void,
) {
  const label = username || fallbackId || 'BYE';
  if (!username) return <span>{label}</span>;
  return (
    <button
      type="button"
      className="tournament-user-link"
      onClick={() => onNavigate(`/@/${encodeURIComponent(username)}`)}
    >
      @{username}
    </button>
  );
}

export default function TournamentDetail({
  tournamentId,
  currentUser,
  onNavigate,
  onWatchMatch,
  onOpenAuth,
}: TournamentDetailProps) {
  const [detail, setDetail] = useState<TournamentDetailResponse | null>(null);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [nowMs, setNowMs] = useState(() => Date.now());

  const loadDetail = useCallback(
    async (silent = false) => {
      if (!silent) setLoading(true);
      try {
        const res = await getTournament(tournamentId);
        setDetail(res);
        setError(null);
      } catch (err) {
        setError(err instanceof Error ? err.message : String(err));
      } finally {
        if (!silent) setLoading(false);
      }
    },
    [tournamentId],
  );

  useEffect(() => {
    void loadDetail(false);
  }, [loadDetail]);

  const status = detail?.tournament.status;
  const endsAt = detail?.tournament.endsAt;

  // Auto-refresh standings & pairings every 5s while live (`started`).
  useEffect(() => {
    if (status !== 'started') return;
    const id = window.setInterval(() => {
      void loadDetail(true);
    }, 5000);
    return () => window.clearInterval(id);
  }, [status, loadDetail]);

  // Lightweight 1s clock tick for Arena countdown while live.
  useEffect(() => {
    if (status !== 'started' || !endsAt) return;
    setNowMs(Date.now());
    const id = window.setInterval(() => setNowMs(Date.now()), 1000);
    return () => window.clearInterval(id);
  }, [status, endsAt]);

  const runAction = async (fn: () => Promise<TournamentDetailResponse>) => {
    if (busy) return;
    setBusy(true);
    setError(null);
    try {
      const updated = await fn();
      setDetail(updated);
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(false);
    }
  };

  if (loading && !detail) {
    return (
      <div className="tournaments-page">
        <div>
          <button type="button" className="ghost-btn" onClick={() => onNavigate('/tournaments')}>
            ← All Tournaments
          </button>
        </div>
        <div className="tournaments-empty">Loading tournament…</div>
      </div>
    );
  }

  if (!detail) {
    return (
      <div className="tournaments-page">
        <div>
          <button type="button" className="ghost-btn" onClick={() => onNavigate('/tournaments')}>
            ← All Tournaments
          </button>
        </div>
        <div className="tournaments-error" role="alert">
          {error || 'Tournament not found.'}
        </div>
      </div>
    );
  }

  const { tournament, standings, pairings, myJoined } = detail;
  const isArena = tournament.system === 'arena';
  const isSwiss = tournament.system === 'swiss';
  const isCreator = Boolean(
    currentUser &&
      ((tournament.createdBy && currentUser.id === tournament.createdBy) ||
        (tournament.createdByUsername && currentUser.username === tournament.createdByUsername)),
  );
  const countdown = isArena && tournament.status === 'started' ? formatCountdown(tournament.endsAt, nowMs) : null;

  return (
    <div className="tournaments-page" data-tournament-id={tournament.id}>
      <div>
        <button type="button" className="ghost-btn" onClick={() => onNavigate('/tournaments')}>
          ← All Tournaments
        </button>
      </div>

      <div className="tournament-detail-header">
        <div className="tournament-detail-title-col">
          <div className="tournament-badges">
            <span className={`tournament-badge system-${tournament.system}`}>
              {isArena ? 'Arena' : 'Swiss'}
            </span>
            <span className={`tournament-badge status-${tournament.status}`}>
              {formatStatusLabel(tournament.status)}
            </span>
            <span className="tournament-badge">{formatChessVariant(tournament.variant)}</span>
            <span className="tournament-badge">{formatTimeControlLabel(tournament.timeControl)}</span>
            <span className="tournament-badge">{tournament.rated ? 'Rated' : 'Casual'}</span>
            {isArena && tournament.berserkable && (
              <span className="tournament-badge">⚡ Berserk</span>
            )}
          </div>
          <h2>{tournament.name}</h2>
          <div className="tournament-card-meta">
            <span>{standings.length} players</span>
            {isArena && tournament.durationMinutes && <span>{tournament.durationMinutes} min</span>}
            {isSwiss && (
              <span data-testid="swiss-round-status">
                Round {tournament.currentRound ?? 0} / {tournament.nbRounds ?? 0}
              </span>
            )}
            {countdown && (
              <span className="tournament-countdown" data-testid="arena-countdown">
                ⏱ {countdown} remaining
              </span>
            )}
          </div>
        </div>

        <div className="tournament-detail-actions">
          {tournament.status !== 'finished' && !myJoined && (
            <button
              type="button"
              className="primary-btn"
              disabled={busy}
              onClick={() => {
                if (!currentUser) {
                  onOpenAuth('login');
                  return;
                }
                void runAction(() => joinTournament(tournament.id));
              }}
            >
              Join
            </button>
          )}
          {tournament.status !== 'finished' && myJoined && (
            <button
              type="button"
              className="ghost-btn"
              disabled={busy}
              onClick={() => void runAction(() => withdrawTournament(tournament.id))}
            >
              Withdraw
            </button>
          )}
          {isCreator && tournament.status === 'created' && (
            <button
              type="button"
              className="primary-btn"
              disabled={busy}
              onClick={() => void runAction(() => startTournament(tournament.id))}
            >
              Start
            </button>
          )}
          {isCreator && isSwiss && tournament.status === 'started' && (
            <button
              type="button"
              className="primary-btn"
              disabled={busy}
              onClick={() => void runAction(() => nextSwissRound(tournament.id))}
            >
              Next Round
            </button>
          )}
          {isCreator && tournament.status === 'started' && (
            <button
              type="button"
              className="ghost-btn"
              disabled={busy}
              onClick={() => void runAction(() => finishTournament(tournament.id))}
            >
              Finish
            </button>
          )}
        </div>
      </div>

      {error && (
        <div className="tournaments-error" role="alert">
          {error}
        </div>
      )}

      <div className="tournament-detail-layout">
        <section className="tournament-section" aria-label="Standings">
          <h3>Standings</h3>
          {standings.length === 0 ? (
            <div className="tournaments-empty">No players joined yet.</div>
          ) : (
            <div className="tournament-table-wrap">
              <table className="tournament-standings-table">
                <thead>
                  <tr>
                    <th>#</th>
                    <th>Player</th>
                    <th>Rating</th>
                    <th>Score</th>
                    {isSwiss && (
                      <>
                        <th title="Buchholz tiebreak">Buchholz</th>
                        <th title="Sonneborn-Berger tiebreak">SB</th>
                      </>
                    )}
                    <th>W / D / L</th>
                    {isArena && <th title="Berserk games">⚡</th>}
                    <th>Perf</th>
                  </tr>
                </thead>
                <tbody>
                  {standings.map((row: TournamentStanding, idx: number) => {
                    const isMe = Boolean(currentUser && row.userId === currentUser.id);
                    const onFire = isArena && (row.streak ?? 0) >= 2;
                    return (
                      <tr
                        key={row.userId}
                        className={[isMe ? 'is-me' : '', row.withdrawn ? 'is-withdrawn' : '']
                          .filter(Boolean)
                          .join(' ')}
                      >
                        <td>{row.rank ?? idx + 1}</td>
                        <td>
                          {renderPlayerHandle(row.username, row.userId, onNavigate)}
                          {row.withdrawn && <small> (withdrawn)</small>}
                        </td>
                        <td>{row.rating}</td>
                        <td>
                          <span className="tournament-score-cell">
                            <span>{formatScore(row.score)}</span>
                            {onFire && (
                              <span
                                className="tournament-fire-streak"
                                title={`Fire streak (${row.streak} wins in a row — double points on next win)`}
                              >
                                🔥 {row.streak}
                              </span>
                            )}
                          </span>
                        </td>
                        {isSwiss && (
                          <>
                            <td>{formatTiebreak(row.tiebreakBuchholz)}</td>
                            <td>{formatTiebreak(row.tiebreakSb)}</td>
                          </>
                        )}
                        <td>
                          {row.wins ?? 0}/{row.draws ?? 0}/{row.losses ?? 0}
                          <small> ({row.gamesPlayed ?? 0})</small>
                        </td>
                        {isArena && <td>{row.berserkCount ?? 0}</td>}
                        <td>{row.performance ? Math.round(row.performance) : '—'}</td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </section>

        <section className="tournament-section" aria-label="Pairings">
          <h3>Active &amp; Recent Pairings ({pairings.length})</h3>
          {pairings.length === 0 ? (
            <div className="tournaments-empty">
              {tournament.status === 'created'
                ? 'Pairings will appear once the tournament starts.'
                : 'No pairings recorded yet.'}
            </div>
          ) : (
            <ul className="tournament-pairings-list">
              {pairings.map((p) => {
                const isLive = !p.result && Boolean(p.matchId);
                return (
                  <li key={p.id} className="tournament-pairing-row">
                    <div className="tournament-pairing-players">
                      {isSwiss && <span className="tournament-pairing-round">Rd {p.roundNumber}</span>}
                      <span>
                        ♔ {renderPlayerHandle(p.whiteUsername, p.whiteId, onNavigate)}
                        {p.whiteBerserk && <span title="White berserk"> ⚡</span>}
                      </span>
                      <span>vs</span>
                      <span>
                        {p.blackId ? (
                          <>
                            ♚ {renderPlayerHandle(p.blackUsername, p.blackId, onNavigate)}
                            {p.blackBerserk && <span title="Black berserk"> ⚡</span>}
                          </>
                        ) : (
                          <em>BYE</em>
                        )}
                      </span>
                    </div>
                    <div className="tournament-pairing-right">
                      <span className={`tournament-pairing-result${isLive ? ' live' : ''}`}>
                        {p.result || (isLive ? 'Live' : '—')}
                      </span>
                      {p.matchId && (
                        <button
                          type="button"
                          className="small-btn"
                          onClick={() => onWatchMatch(p.matchId!)}
                        >
                          Watch
                        </button>
                      )}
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
