import { useEffect, useState, useCallback, useRef } from 'react';
import { isAuthEnabled } from '@/config';
import { createApiClient } from '@/api/client';
import { useWorkspaceStore } from '@/state/workspace';
import type { PlaySeek, PlayMatch } from '@/types';
import { isLocalPlayer } from './playIdentity';

const api = createApiClient();

/**
 * SeekLobby — the pre-match lobby: create a seek, see open seeks from other
 * players, accept one to start a match, and review finished games. Shown when
 * there is no active match.
 */
const TIME_CONTROLS = [
  { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2, label: 'Blitz 3+2' },
  { kind: 'rapid', baseSeconds: 600, incrementSeconds: 0, label: 'Rapid 10+0' },
  { kind: 'bullet', baseSeconds: 60, incrementSeconds: 0, label: 'Bullet 1+0' },
  { kind: 'unlimited', baseSeconds: 0, incrementSeconds: 0, label: 'Unlimited' },
] as const;

export default function SeekLobby() {
  const seeks = useWorkspaceStore((s) => s.seeks);
  const setSeeks = useWorkspaceStore((s) => s.setSeeks);
  const [mySeeks, setMySeeks] = useState<PlaySeek[]>([]);
  const [myGames, setMyGames] = useState<PlayMatch[]>([]);
  const [databases, setDatabases] = useState<{ id: string; name: string }[]>([]);
  const [tcIndex, setTcIndex] = useState(0);
  const [rated, setRated] = useState(false);
  const [variant, setVariant] = useState<'standard' | 'chess960'>('standard');
  const [busy, setBusy] = useState(false);
  const authEnabled = isAuthEnabled();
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

  const handleCreate = () => {
    if (busy) return;
    const tc = TIME_CONTROLS[tcIndex];
    setBusy(true);
    api
      .createSeek({
        timeControl: { kind: tc.kind, baseSeconds: tc.baseSeconds, incrementSeconds: tc.incrementSeconds },
        variant,
        rated: authEnabled ? rated : false,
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
    if (!authEnabled) {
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
        }
        toast('Match starting…', 'success');
      })
      .catch((e) => toast(`Accept failed: ${e instanceof Error ? e.message : String(e)}`, 'warning'))
      .finally(() => { if (mountedRef.current) setBusy(false); });
  };

  return (
    <div className="seek-lobby">
      <div className="lobby-section">
        <h4>New seek</h4>
        <div className="lobby-row">
          <select aria-label="Variant" value={variant} onChange={(e) => setVariant(e.target.value as 'standard' | 'chess960')}>
            <option value="standard">Standard chess</option>
            <option value="chess960">Chess960</option>
          </select>
          <select aria-label="Time control" value={tcIndex} onChange={(e) => setTcIndex(Number(e.target.value))}>
            {TIME_CONTROLS.map((tc, i) => (
              <option key={tc.label} value={i}>{tc.label}</option>
            ))}
          </select>
          <label
            className={`lobby-check${authEnabled ? '' : ' lobby-check-disabled'}`}
            title={authEnabled ? 'Play a rated game' : 'Sign in required for rated games'}
          >
            <input
              type="checkbox"
              checked={authEnabled ? rated : false}
              disabled={!authEnabled}
              onChange={(e) => setRated(e.target.checked)}
            />
            Rated{!authEnabled && <small className="lobby-auth-note">(sign in required)</small>}
          </label>
          <button className="primary-btn" onClick={handleCreate} disabled={busy}>＋ Create seek</button>
        </div>
      </div>

      <div className="lobby-section">
        <h4>Open seeks ({seeks.length})</h4>
        {seeks.length === 0 ? (
          <p className="lobby-empty">No open seeks yet. Create one to start a casual game or invite a friend.</p>
        ) : (
          <ul className="seek-list">
            {seeks.map((s) => (
              <li key={s.id} className="seek-row">
                <span className="seek-owner">{s.owner.name}</span>
                <span className="seek-tc">{s.timeControl.kind} · {s.variant}</span>
                {s.rated && <span className="seek-rated">rated</span>}
                <button className="small-btn" onClick={() => handleAccept(s)} disabled={busy}>Accept</button>
              </li>
            ))}
          </ul>
        )}
      </div>

      {mySeeks.length > 0 && (
        <div className="lobby-section">
          <h4>My seeks ({mySeeks.length})</h4>
          <ul className="seek-list">
            {mySeeks.map((s) => (
              <li key={s.id} className="seek-row">
                <span className="seek-owner">waiting…</span>
                <span className="seek-tc">{s.timeControl.kind} · {s.variant}</span>
                <button className="small-btn" onClick={() => handleCancel(s.id)}>Cancel</button>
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
              if (r?.kind === 'mate' || r?.kind === 'resign' || r?.kind === 'timeout') outcome = r.winner === mine ? 'Win' : 'Loss';
              else if (r?.kind === 'draw') outcome = 'Draw';
              return (
                <li key={g.id} className="seek-row">
                  <span className="seek-owner">{g.white.name} vs {g.black.name}</span>
                  <span className="seek-tc">{g.timeControl.kind}</span>
                  <span className={`seek-outcome ${outcome.toLowerCase()}`}>{outcome}</span>
                  <button
                    className="small-btn"
                    disabled={!authEnabled}
                    title={authEnabled ? 'Archive PGN to database' : 'Sign in required to archive games to a database'}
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
