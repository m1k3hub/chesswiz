import { useEffect, useState, useCallback, useMemo, useRef } from 'react';
import { isAuthEnabled } from '@/config';
import { useAuth } from '@/features/auth/AuthProvider';
import { useAccount } from '@/features/auth/AccountProvider';
import { createApiClient } from '@/api/client';
import { useWorkspaceStore } from '@/state/workspace';
import {
  CHESS_VARIANT_OPTIONS,
  formatChessVariant,
  type PlaySeek,
  type PlayMatch,
  type PlayTimeControl,
  type PlayVariant,
} from '@/types';
import { isLocalPlayer } from './playIdentity';
import { formatTimeControlLabel, getProfileUsername, navigateToRoute } from './playRouting';

const api = createApiClient();

/**
 * SeekLobby — sortable Open Seeks table + quick seek creator + My Seeks + My Games.
 */
const TIME_CONTROLS = [
  { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2, label: 'Blitz 3+2' },
  { kind: 'rapid', baseSeconds: 600, incrementSeconds: 0, label: 'Rapid 10+0' },
  { kind: 'bullet', baseSeconds: 60, incrementSeconds: 0, label: 'Bullet 1+0' },
  { kind: 'classical', baseSeconds: 1800, incrementSeconds: 0, label: 'Classical 30+0' },
  { kind: 'correspondence', baseSeconds: 3 * 86400, incrementSeconds: 0, label: 'Correspondence' },
  { kind: 'unlimited', baseSeconds: 0, incrementSeconds: 0, label: 'Unlimited' },
] as const;

const CORRESPONDENCE_DAYS = [1, 2, 3, 5, 7, 14] as const;

type SeekSortField = 'player' | 'rating' | 'time' | 'variant' | 'mode';

export default function SeekLobby() {
  const seeks = useWorkspaceStore((s) => s.seeks);
  const setSeeks = useWorkspaceStore((s) => s.setSeeks);
  const [mySeeks, setMySeeks] = useState<PlaySeek[]>([]);
  const [myGames, setMyGames] = useState<PlayMatch[]>([]);
  const [databases, setDatabases] = useState<{ id: string; name: string }[]>([]);
  const [tcIndex, setTcIndex] = useState(0);
  const [corrDays, setCorrDays] = useState<number>(3);
  const [rated, setRated] = useState(false);
  const [variant, setVariant] = useState<PlayVariant>('standard');
  const [sortBy, setSortBy] = useState<SeekSortField>('time');
  const [sortDir, setSortDir] = useState<'asc' | 'desc'>('asc');
  const [busy, setBusy] = useState(false);
  const { isAuthenticated } = useAuth();
  const account = useAccount();
  const canRate = Boolean(account.user) || (isAuthEnabled() && isAuthenticated);
  const mountedRef = useRef(true);
  const toast = window.ScidbWorkspace?.toast || console.log;

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  const refresh = useCallback(async () => {
    const [seeksRes, mySeeksRes, myGamesRes, dbsRes] = await Promise.allSettled([
      api.listSeeks(),
      api.listMySeeks(),
      api.listMyGames(),
      api.listDatabases(),
    ]);
    if (!mountedRef.current) return;
    if (seeksRes.status === 'fulfilled') setSeeks(seeksRes.value);
    if (mySeeksRes.status === 'fulfilled') setMySeeks(mySeeksRes.value);
    if (myGamesRes.status === 'fulfilled') setMyGames(myGamesRes.value);
    if (dbsRes.status === 'fulfilled') {
      setDatabases(dbsRes.value.map((d) => ({ id: d.id, name: d.name })));
    }
  }, [setSeeks]);

  useEffect(() => {
    void refresh();
  }, [refresh]);

  const toggleSort = (field: SeekSortField) => {
    if (sortBy === field) {
      setSortDir((d) => (d === 'asc' ? 'desc' : 'asc'));
    } else {
      setSortBy(field);
      setSortDir('asc');
    }
  };

  const sortedSeeks = useMemo(() => {
    const dir = sortDir === 'asc' ? 1 : -1;
    return [...seeks].sort((a, b) => {
      switch (sortBy) {
        case 'player':
          return a.owner.name.localeCompare(b.owner.name) * dir;
        case 'rating':
          return ((a.owner.rating ?? 1500) - (b.owner.rating ?? 1500)) * dir;
        case 'time': {
          const at = a.timeControl.baseSeconds + a.timeControl.incrementSeconds * 40;
          const bt = b.timeControl.baseSeconds + b.timeControl.incrementSeconds * 40;
          return (at - bt) * dir;
        }
        case 'variant':
          return a.variant.localeCompare(b.variant) * dir;
        case 'mode':
          return (Number(a.rated) - Number(b.rated)) * dir;
      }
    });
  }, [seeks, sortBy, sortDir]);

  const handleCreate = () => {
    if (busy) return;
    const tc = TIME_CONTROLS[tcIndex];
    const timeControl: PlayTimeControl =
      tc.kind === 'correspondence'
        ? {
            kind: 'correspondence',
            daysPerMove: corrDays,
            baseSeconds: corrDays * 86400,
            incrementSeconds: 0,
          }
        : {
            kind: tc.kind,
            baseSeconds: tc.baseSeconds,
            incrementSeconds: tc.incrementSeconds,
          };
    setBusy(true);
    api
      .createSeek({
        timeControl,
        variant,
        rated: canRate ? rated : false,
        color: 'random',
        ratingRange: null,
      })
      .then(() => refresh())
      .then(() => toast('Seek created — waiting for an opponent', 'accent'))
      .catch((e) => toast(`Create seek failed: ${e instanceof Error ? e.message : String(e)}`, 'warning'))
      .finally(() => { if (mountedRef.current) setBusy(false); });
  };

  const handleCancel = (id: string) => {
    api
      .cancelSeek(id)
      .then(() => refresh())
      .catch((e) => toast(`Cancel seek failed: ${e instanceof Error ? e.message : String(e)}`, 'warning'));
  };

  const handleArchive = (g: PlayMatch) => {
    if (!canRate) {
      toast('Sign in required to archive games to a database', 'accent');
      return;
    }
    const dbId = databases[0]?.id;
    if (!dbId) { toast('Open or create a database first', 'warning'); return; }
    api.archiveMatch(g.id, dbId)
      .then((r) => toast(`Archiving as PGN… (job ${r.jobId})`, 'accent'))
      .catch((e) => toast(`Archive failed: ${e instanceof Error ? e.message : String(e)}`, 'warning'));
  };

  const handleAccept = (seek: PlaySeek) => {
    if (busy) return;
    setBusy(true);
    api
      .acceptSeek(seek.id)
      .then((match) => {
        if (match && match.id) {
          const store = useWorkspaceStore.getState();
          if (store.activeMatchId !== match.id) {
            store.setActiveMatch(match);
            store.setActiveMatchMoves([]);
          }
          navigateToRoute({ kind: 'game', matchId: match.id });
        }
        toast('Match starting…', 'success');
      })
      .catch((e) => toast(`Accept failed: ${e instanceof Error ? e.message : String(e)}`, 'warning'))
      .finally(() => { if (mountedRef.current) setBusy(false); });
  };

  const sortArrow = (field: SeekSortField) =>
    sortBy === field ? (sortDir === 'asc' ? ' ▲' : ' ▼') : '';

  return (
    <div className="seek-lobby">
      <div className="lobby-section">
        <h4>New seek</h4>
        <div className="lobby-row">
          <select aria-label="Variant" value={variant} onChange={(e) => setVariant(e.target.value as PlayVariant)}>
            {CHESS_VARIANT_OPTIONS.map((opt) => (
              <option key={opt.value} value={opt.value}>
                {opt.value === 'standard' ? 'Standard chess' : opt.label}
              </option>
            ))}
          </select>
          <select aria-label="Time control" value={tcIndex} onChange={(e) => setTcIndex(Number(e.target.value))}>
            {TIME_CONTROLS.map((tc, i) => (
              <option key={tc.label} value={i}>{tc.label}</option>
            ))}
          </select>
          {TIME_CONTROLS[tcIndex]?.kind === 'correspondence' && (
            <select
              aria-label="Days per move"
              value={corrDays}
              onChange={(e) => setCorrDays(Number(e.target.value))}
            >
              {CORRESPONDENCE_DAYS.map((d) => (
                <option key={d} value={d}>{d} {d === 1 ? 'day' : 'days'}/move</option>
              ))}
            </select>
          )}
          <label
            className={`lobby-check${canRate ? '' : ' lobby-check-disabled'}`}
            title={canRate ? 'Play a rated game' : 'Sign in for rated games'}
          >
            <input
              type="checkbox"
              checked={canRate ? rated : false}
              disabled={!canRate}
              onChange={(e) => setRated(e.target.checked)}
            />
            Rated{!canRate && <small className="lobby-auth-note">(sign in required)</small>}
          </label>
          <button type="button" className="primary-btn" onClick={handleCreate} disabled={busy}>
            ＋ Create seek
          </button>
        </div>
      </div>

      <div className="lobby-section">
        <div className="lobby-section-head">
          <h4>Open seeks ({seeks.length})</h4>
          <button type="button" className="ghost-btn small-action" onClick={() => void refresh()}>
            Refresh
          </button>
        </div>
        {sortedSeeks.length === 0 ? (
          <p className="lobby-empty">No open seeks yet. Create one to start a casual game or invite a friend.</p>
        ) : (
          <div className="seek-table-wrap">
            <table className="seek-table">
              <thead>
                <tr>
                  <th>
                    <button type="button" className="sort-th" onClick={() => toggleSort('player')}>
                      Player{sortArrow('player')}
                    </button>
                  </th>
                  <th>
                    <button type="button" className="sort-th" onClick={() => toggleSort('rating')}>
                      Rating{sortArrow('rating')}
                    </button>
                  </th>
                  <th>
                    <button type="button" className="sort-th" onClick={() => toggleSort('time')}>
                      Time{sortArrow('time')}
                    </button>
                  </th>
                  <th>
                    <button type="button" className="sort-th" onClick={() => toggleSort('variant')}>
                      Variant{sortArrow('variant')}
                    </button>
                  </th>
                  <th>
                    <button type="button" className="sort-th" onClick={() => toggleSort('mode')}>
                      Mode{sortArrow('mode')}
                    </button>
                  </th>
                  <th aria-label="Action" />
                </tr>
              </thead>
              <tbody>
                {sortedSeeks.map((s) => {
                  const ownerHandle = getProfileUsername(s.owner);
                  return (
                    <tr key={s.id} className="seek-row">
                      <td className="seek-owner">
                        {ownerHandle ? (
                          <button
                            type="button"
                            className="player-profile-link"
                            onClick={() => navigateToRoute({ kind: 'profile', username: ownerHandle })}
                          >
                            {s.owner.name}
                          </button>
                        ) : (
                          s.owner.name
                        )}
                      </td>
                      <td className="seek-rating">{s.owner.rating ?? 1500}</td>
                      <td className="seek-tc">{formatTimeControlLabel(s.timeControl)}</td>
                      <td>{formatChessVariant(s.variant)}</td>
                      <td>
                        {s.rated ? <span className="seek-rated">Rated</span> : <span className="seek-casual">Casual</span>}
                      </td>
                      <td className="seek-action-cell">
                        <button
                          type="button"
                          className="small-btn"
                          onClick={() => handleAccept(s)}
                          disabled={busy}
                        >
                          Accept
                        </button>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </div>

      {mySeeks.length > 0 && (
        <div className="lobby-section">
          <h4>My seeks ({mySeeks.length})</h4>
          <ul className="seek-list">
            {mySeeks.map((s) => (
              <li key={s.id} className="seek-row">
                <span className="seek-owner">waiting…</span>
                <span className="seek-tc">
                  {formatTimeControlLabel(s.timeControl)} · {s.variant}
                </span>
                <button type="button" className="small-btn" onClick={() => handleCancel(s.id)}>
                  Cancel
                </button>
              </li>
            ))}
          </ul>
        </div>
      )}

      {myGames.length > 0 && (
        <div className="lobby-section">
          <h4>My games ({myGames.length})</h4>
          <ul className="seek-list">
            {myGames.map((g) => {
              const r = g.result;
              const mine = isLocalPlayer(g.white.id) ? 'w' : 'b';
              let outcome = '';
              if (
                r?.kind === 'mate' ||
                r?.kind === 'resign' ||
                r?.kind === 'timeout' ||
                r?.kind === 'variant'
              ) {
                outcome = r.winner === mine ? 'Win' : 'Loss';
              }
              else if (r?.kind === 'draw') outcome = 'Draw';
              return (
                <li key={g.id} className="seek-row">
                  <span className="seek-owner">{g.white.name} vs {g.black.name}</span>
                  <span className="seek-tc">{formatTimeControlLabel(g.timeControl)}</span>
                  <span className={`seek-outcome ${outcome.toLowerCase()}`}>{outcome}</span>
                  <button
                    type="button"
                    className="ghost-btn small-action"
                    onClick={() => navigateToRoute({ kind: 'game', matchId: g.id })}
                  >
                    Review
                  </button>
                  <button
                    type="button"
                    className="small-btn"
                    disabled={!canRate}
                    title={canRate ? 'Archive PGN to database' : 'Sign in required to archive games to a database'}
                    onClick={() => handleArchive(g)}
                  >
                    Archive
                  </button>
                </li>
              );
            })}
          </ul>
        </div>
      )}
    </div>
  );
}
