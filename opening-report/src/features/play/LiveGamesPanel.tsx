import { useCallback, useEffect, useRef, useState } from 'react';
import { createApiClient } from '@/api/client';
import type { PlayMatchSummary } from '@/types';
import { formatTimeControlLabel, getProfileUsername, navigateToRoute } from './playRouting';

const api = createApiClient();

export interface LiveGamesPanelProps {
  compact?: boolean;
  activeGameId?: string | null;
  onWatchGame?: (matchId: string) => void;
  onStartQuickPairing?: () => void;
  onStartAi?: () => void;
}

/**
 * LiveGamesPanel — directory of currently playing live matches (`GET /api/play/live`)
 * with move counts, spectator counts, ratings, and one-click Watch (`/game/:id`).
 */
export default function LiveGamesPanel({
  compact = false,
  activeGameId = null,
  onWatchGame,
  onStartQuickPairing,
  onStartAi,
}: LiveGamesPanelProps) {
  const [matches, setMatches] = useState<PlayMatchSummary[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const mountedRef = useRef(true);

  const load = useCallback(async () => {
    setError(null);
    try {
      const res = await api.listLiveGames();
      if (!mountedRef.current) return;
      setMatches(Array.isArray(res?.matches) ? res.matches : []);
    } catch (e) {
      if (!mountedRef.current) return;
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      if (mountedRef.current) setLoading(false);
    }
  }, []);

  useEffect(() => {
    mountedRef.current = true;
    void load();
    const timer = window.setInterval(() => {
      void load();
    }, 10_000);
    return () => {
      mountedRef.current = false;
      window.clearInterval(timer);
    };
  }, [load]);

  const handleWatch = (matchId: string) => {
    if (onWatchGame) {
      onWatchGame(matchId);
    } else {
      navigateToRoute({ kind: 'game', matchId });
    }
  };

  return (
    <div className={`live-games-panel ${compact ? 'compact' : ''}`}>
      <div className="live-games-header">
        <h4>Live games ({matches.length})</h4>
        <div className="live-games-actions">
          {!compact && (
            <button
              type="button"
              className="ghost-btn small-action"
              onClick={() => navigateToRoute({ kind: 'tv' })}
            >
              Chesswiz TV
            </button>
          )}
          <button
            type="button"
            className="ghost-btn small-action"
            onClick={() => void load()}
            disabled={loading}
          >
            Refresh
          </button>
        </div>
      </div>

      {error && (
        <div className="play-inline-error" role="alert">
          {error}
        </div>
      )}

      {loading && matches.length === 0 ? (
        <p className="lobby-empty">Loading live games…</p>
      ) : matches.length === 0 ? (
        <div className="live-games-empty">
          <p className="lobby-empty">No live games in progress right now.</p>
          {(onStartQuickPairing || onStartAi) && (
            <div className="live-games-empty-cta">
              {onStartQuickPairing && (
                <button type="button" className="primary-btn" onClick={onStartQuickPairing}>
                  Quick Pairing
                </button>
              )}
              {onStartAi && (
                <button type="button" className="ghost-btn" onClick={onStartAi}>
                  Play Stockfish
                </button>
              )}
            </div>
          )}
        </div>
      ) : (
        <ul className="live-games-list">
          {matches.map((m) => {
            const movesCount = m.movesCount ?? m.ply ?? 0;
            const spectators = m.spectators ?? 0;
            const isActive = activeGameId === m.id;
            const whiteHandle = getProfileUsername(m.white);
            const blackHandle = getProfileUsername(m.black);
            return (
              <li key={m.id} className={`live-game-row ${isActive ? 'active' : ''}`}>
                <div className="live-game-players">
                  <span className="live-player">
                    ♔{' '}
                    {whiteHandle ? (
                      <button
                        type="button"
                        className="player-profile-link"
                        onClick={() => navigateToRoute({ kind: 'profile', username: whiteHandle })}
                      >
                        <strong>{m.white.name}</strong>
                      </button>
                    ) : (
                      <strong>{m.white.name}</strong>
                    )}
                    <small>{m.white.rating}</small>
                  </span>
                  <span className="live-vs">vs</span>
                  <span className="live-player">
                    ♚{' '}
                    {blackHandle ? (
                      <button
                        type="button"
                        className="player-profile-link"
                        onClick={() => navigateToRoute({ kind: 'profile', username: blackHandle })}
                      >
                        <strong>{m.black.name}</strong>
                      </button>
                    ) : (
                      <strong>{m.black.name}</strong>
                    )}
                    <small>{m.black.rating}</small>
                  </span>
                </div>
                <div className="live-game-meta">
                  <span className="live-tc">{formatTimeControlLabel(m.timeControl)}</span>
                  {m.variant === 'chess960' && <span className="variant-pill">960</span>}
                  <span className="live-moves">{Math.ceil(movesCount / 2)} moves</span>
                  <span className="spectator-count" title="Spectators watching">
                    👁 {spectators}
                  </span>
                </div>
                <button
                  type="button"
                  className="small-btn watch-game-btn"
                  onClick={() => handleWatch(m.id)}
                >
                  {isActive ? 'Watching' : 'Watch'}
                </button>
              </li>
            );
          })}
        </ul>
      )}
    </div>
  );
}
