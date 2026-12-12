import { lazy, Suspense, useCallback, useEffect, useRef, useState } from 'react';
import { createApiClient } from '@/api/client';
import { useAccount } from '@/features/auth/AccountProvider';
import { useWorkspaceStore } from '@/state/workspace';
import ShellFallback from '@/components/ShellFallback';
import ChessBoard from '@/features/board/ChessBoard';
import { usePlaySocket } from './usePlaySocket';
import { isLocalPlayer } from './playIdentity';
import { formatTimeControlLabel, formatTimeControlShort, navigateToRoute } from './playRouting';
import type { PlayMatchSummary } from '@/types';
import QuickPairingGrid from './QuickPairingGrid';
import CustomSeekModal from './CustomSeekModal';
import PlayAiModal from './PlayAiModal';
import LiveGamesPanel from './LiveGamesPanel';
import ChallengePage from './ChallengePage';

const SeekLobby = lazy(() => import('./SeekLobby'));
const PlayBoardPanel = lazy(() => import('./PlayBoardPanel'));

const api = createApiClient();

type LobbyTab = 'quick' | 'lobby' | 'live';

/**
 * PlayCenter — Lichess-style Online Play Lobby, TV, Friend Challenge, and Live
 * Match host.
 *
 * Shell keeps PlayCenter mounted once opened so the WebSocket subscription and
 * active match/seek state stay alive across temporary switches to Analysis mode.
 */
export default function PlayCenter() {
  const account = useAccount();
  const activePlayMode = useWorkspaceStore((s) => s.activePlayMode);
  const appRoute = useWorkspaceStore((s) => s.appRoute);
  const setPlayMode = useWorkspaceStore((s) => s.setPlayMode);
  const activeMatch = useWorkspaceStore((s) => s.activeMatch);
  const seeks = useWorkspaceStore((s) => s.seeks);
  const connected = useWorkspaceStore((s) => s.connected);
  const activeChallenge = useWorkspaceStore((s) => s.activeChallenge);
  const zenMode = useWorkspaceStore((s) => s.zenMode);

  const [lobbyTab, setLobbyTab] = useState<LobbyTab>('quick');
  const [customModalMode, setCustomModalMode] = useState<'seek' | 'friend' | null>(null);
  const [aiModalOpen, setAiModalOpen] = useState(false);
  const [routeLoading, setRouteLoading] = useState(false);
  const [routeError, setRouteError] = useState<string | null>(null);
  const [tvEmpty, setTvEmpty] = useState(false);
  const [activeGames, setActiveGames] = useState<PlayMatchSummary[]>([]);
  const watchedRef = useRef<string | null>(null);

  // Keep the event subscription alive while PlayCenter stays mounted.
  const { watchMatch, unwatchMatch } = usePlaySocket();

  const stopWatching = useCallback(() => {
    if (watchedRef.current) {
      unwatchMatch(watchedRef.current);
      watchedRef.current = null;
    }
  }, [unwatchMatch]);

  useEffect(() => {
    const open = () => {
      setPlayMode('play');
    };
    window.addEventListener('scidb:open-play', open);
    return () => window.removeEventListener('scidb:open-play', open);
  }, [setPlayMode]);

  // Load direct `/game/:id` route (player reconnect or live spectator).
  useEffect(() => {
    if (activePlayMode !== 'play') return;
    if (appRoute.kind !== 'game') return;

    let cancelled = false;
    const targetId = appRoute.matchId;

    const loadGame = async () => {
      const store = useWorkspaceStore.getState();
      const existing = store.activeMatch;
      if (existing && existing.id === targetId) {
        const isParticipant = isLocalPlayer(existing.white.id) || isLocalPlayer(existing.black.id);
        if (!isParticipant && watchedRef.current !== targetId) {
          stopWatching();
          watchedRef.current = targetId;
          watchMatch(targetId);
        }
        setRouteError(null);
        setRouteLoading(false);
        return;
      }

      setRouteLoading(true);
      setRouteError(null);
      try {
        const [match, moves] = await Promise.all([
          api.getMatch(targetId),
          api.getMatchMoves(targetId).catch(() => []),
        ]);
        if (cancelled) return;
        if (!match) {
          setRouteError('Game not found.');
          setRouteLoading(false);
          return;
        }
        const cur = useWorkspaceStore.getState();
        cur.setActiveMatch(match);
        cur.setActiveMatchMoves(Array.isArray(moves) ? moves : []);
        const isParticipant = isLocalPlayer(match.white.id) || isLocalPlayer(match.black.id);
        if (!isParticipant || match.status === 'playing') {
          stopWatching();
          watchedRef.current = match.id;
          watchMatch(match.id);
        }
      } catch (e) {
        if (!cancelled) {
          setRouteError(e instanceof Error ? e.message : 'Could not load game');
        }
      } finally {
        if (!cancelled) setRouteLoading(false);
      }
    };

    void loadGame();
    return () => {
      cancelled = true;
    };
  }, [activePlayMode, appRoute, watchMatch, stopWatching]);

  // Load `/tv` featured live game.
  useEffect(() => {
    if (activePlayMode !== 'play') return;
    if (appRoute.kind !== 'tv') {
      setTvEmpty(false);
      return;
    }

    let cancelled = false;
    setRouteLoading(true);
    setRouteError(null);
    setTvEmpty(false);

    api
      .getTvGame()
      .then((tv) => {
        if (cancelled) return;
        if (!tv || !tv.match) {
          setTvEmpty(true);
          stopWatching();
          return;
        }
        const cur = useWorkspaceStore.getState();
        cur.setActiveMatch({ ...tv.match, spectators: tv.spectators });
        cur.setActiveMatchMoves(Array.isArray(tv.moves) ? tv.moves : []);
        cur.setMatchSpectators(tv.match.id, tv.spectators ?? 0);
        stopWatching();
        watchedRef.current = tv.match.id;
        watchMatch(tv.match.id);
      })
      .catch((e) => {
        if (!cancelled) {
          setRouteError(e instanceof Error ? e.message : 'Could not load Chesswiz TV');
        }
      })
      .finally(() => {
        if (!cancelled) setRouteLoading(false);
      });

    return () => {
      cancelled = true;
    };
  }, [activePlayMode, appRoute, watchMatch, stopWatching]);

  // Load caller's active games (including correspondence games) while on the Play Lobby.
  useEffect(() => {
    if (activePlayMode !== 'play' || appRoute.kind !== 'play' || Boolean(activeMatch)) return;
    let cancelled = false;
    api
      .getMyGamesOverview()
      .then((res) => {
        if (!cancelled && Array.isArray(res?.active)) {
          setActiveGames(res.active);
        }
      })
      .catch(() => {
        // Ignore offline/unavailable errors silently.
      });
    return () => {
      cancelled = true;
    };
  }, [activePlayMode, appRoute.kind, activeMatch, account.user?.id]);

  // Stop watching when leaving `/game/:id` and `/tv`.
  useEffect(() => {
    if (appRoute.kind !== 'game' && appRoute.kind !== 'tv') {
      stopWatching();
    }
  }, [appRoute.kind, stopWatching]);

  useEffect(() => () => stopWatching(), [stopWatching]);

  const isSocialRoute =
    appRoute.kind === 'profile' || appRoute.kind === 'players' || appRoute.kind === 'friends';

  if (activePlayMode !== 'play' || isSocialRoute) return null;

  const isGameView =
    appRoute.kind === 'game' ||
    (appRoute.kind === 'play' && Boolean(activeMatch));
  const isTvView = appRoute.kind === 'tv';
  const isChallengeView = appRoute.kind === 'challenge';

  const handleCloseToAnalysis = () => {
    navigateToRoute({ kind: 'analysis' });
  };

  const handleCancelActiveChallenge = async () => {
    if (!activeChallenge) return;
    try {
      await api.cancelChallenge(activeChallenge.id);
    } catch {
      // Ignore already-cancelled challenges.
    }
    useWorkspaceStore.getState().setActiveChallenge(null);
  };

  const handleRefreshTv = () => {
    setRouteLoading(true);
    setRouteError(null);
    setTvEmpty(false);
    api
      .getTvGame()
      .then((tv) => {
        if (!tv || !tv.match) {
          setTvEmpty(true);
          return;
        }
        const cur = useWorkspaceStore.getState();
        cur.setActiveMatch({ ...tv.match, spectators: tv.spectators });
        cur.setActiveMatchMoves(Array.isArray(tv.moves) ? tv.moves : []);
        cur.setMatchSpectators(tv.match.id, tv.spectators ?? 0);
        stopWatching();
        watchedRef.current = tv.match.id;
        watchMatch(tv.match.id);
      })
      .catch((e) => setRouteError(e instanceof Error ? e.message : String(e)))
      .finally(() => setRouteLoading(false));
  };

  return (
    <section
      id="play-center"
      className={`play-workspace ${zenMode && activeMatch ? 'play-zen' : ''}`}
      aria-label="Online play"
    >
      {!(zenMode && activeMatch) && (
        <div className="play-workspace-header">
          <div>
            <span className="eyebrow">
              {isTvView ? 'CHESSWIZ TV' : isChallengeView ? 'CHALLENGE' : 'PLAY'}
            </span>
            <h2>
              {isTvView
                ? 'Live Featured Games'
                : isChallengeView
                  ? 'Friend Challenge'
                  : 'Online play'}
            </h2>
          </div>
          <div className="play-workspace-actions">
            <span className="play-mode-indicator">
              <i className={connected ? 'dot dot-on' : 'dot dot-off'} /> Board mode:{' '}
              <code>{activePlayMode}</code>
            </span>
            <button
              type="button"
              className="ghost-btn play-close"
              onClick={handleCloseToAnalysis}
            >
              × <span>Analysis mode</span>
            </button>
          </div>
        </div>
      )}

      <div className="play-workspace-body">
        {isChallengeView ? (
          <ChallengePage challengeId={appRoute.challengeId} />
        ) : isTvView ? (
          <div className="tv-view">
            {routeError && (
              <div className="play-inline-error" role="alert">
                {routeError}
              </div>
            )}
            {routeLoading ? (
              <div className="tv-empty-card">
                <p>Loading Chesswiz TV…</p>
              </div>
            ) : tvEmpty || !activeMatch ? (
              <div className="tv-empty-card">
                <h3>No live games on TV right now</h3>
                <p>Start a Quick Pairing game or challenge Stockfish to appear live.</p>
                <div className="tv-empty-actions">
                  <button
                    type="button"
                    className="primary-btn"
                    onClick={() => navigateToRoute({ kind: 'play' })}
                  >
                    Quick Pairing
                  </button>
                  <button
                    type="button"
                    className="ghost-btn"
                    onClick={() => setAiModalOpen(true)}
                  >
                    Play Stockfish
                  </button>
                  <button type="button" className="ghost-btn" onClick={handleRefreshTv}>
                    Refresh TV
                  </button>
                </div>
              </div>
            ) : (
              <Suspense fallback={<ShellFallback />}>
                <PlayBoardPanel isSpectator />
              </Suspense>
            )}
            <div className="tv-directory-section">
              <LiveGamesPanel
                compact
                activeGameId={activeMatch?.id ?? null}
                onWatchGame={(matchId) => navigateToRoute({ kind: 'game', matchId })}
              />
            </div>
          </div>
        ) : isGameView ? (
          routeLoading ? (
            <div className="tv-empty-card">
              <p>Loading game…</p>
            </div>
          ) : routeError ? (
            <div className="tv-empty-card">
              <h3>{routeError}</h3>
              <button
                type="button"
                className="primary-btn"
                onClick={() => {
                  useWorkspaceStore.getState().setActiveMatch(null);
                  navigateToRoute({ kind: 'play' });
                }}
              >
                Back to Play Lobby
              </button>
            </div>
          ) : (
            <Suspense fallback={<ShellFallback />}>
              <PlayBoardPanel />
            </Suspense>
          )
        ) : (
          <div className="lichess-lobby-layout">
            <div className="play-board-side lobby-board-preview">
              <ChessBoard mode="play" myColor="w" readOnly syncGlobalState={false} />
            </div>

            <div className="lobby-main-column">
              {activeGames.length > 0 && (
                <section className="your-games-bar" aria-label="Your active games">
                  <div className="your-games-bar-head">
                    <strong>Your Games ({activeGames.length})</strong>
                    {activeGames.some((g) => g.myTurn) && (
                      <span className="your-turn-summary-pill">
                        {activeGames.filter((g) => g.myTurn).length} your turn
                      </span>
                    )}
                  </div>
                  <div className="your-games-strip">
                    {activeGames.map((g) => {
                      const amWhite = isLocalPlayer(g.white.id);
                      const opp = amWhite ? g.black : g.white;
                      const isCorr = g.timeControl.kind === 'correspondence';
                      return (
                        <button
                          key={g.id}
                          type="button"
                          className={`your-game-chip ${g.myTurn ? 'my-turn' : ''}`}
                          onClick={() => navigateToRoute({ kind: 'game', matchId: g.id })}
                        >
                          <span className="your-game-opp">
                            {amWhite ? '♔' : '♚'} vs {opp.name}
                          </span>
                          <span className="your-game-meta">
                            <span>{formatTimeControlShort(g.timeControl)}</span>
                            {isCorr && <span className="corr-mini-tag">Corr</span>}
                            {g.myTurn ? (
                              <span className="my-turn-pill">Your turn</span>
                            ) : (
                              <span className="waiting-turn-pill">Waiting</span>
                            )}
                          </span>
                        </button>
                      );
                    })}
                  </div>
                </section>
              )}

              <div className="lobby-tabs" role="tablist" aria-label="Play lobby views">
                <button
                  type="button"
                  role="tab"
                  aria-selected={lobbyTab === 'quick'}
                  className={`lobby-tab ${lobbyTab === 'quick' ? 'active' : ''}`}
                  onClick={() => setLobbyTab('quick')}
                >
                  Quick pairing
                </button>
                <button
                  type="button"
                  role="tab"
                  aria-selected={lobbyTab === 'lobby'}
                  className={`lobby-tab ${lobbyTab === 'lobby' ? 'active' : ''}`}
                  onClick={() => setLobbyTab('lobby')}
                >
                  Lobby {seeks.length > 0 && <span className="lobby-tab-badge">{seeks.length}</span>}
                </button>
                <button
                  type="button"
                  role="tab"
                  aria-selected={lobbyTab === 'live'}
                  className={`lobby-tab ${lobbyTab === 'live' ? 'active' : ''}`}
                  onClick={() => setLobbyTab('live')}
                >
                  Live games
                </button>
              </div>

              <div className="lobby-tab-panel">
                {lobbyTab === 'quick' && (
                  <QuickPairingGrid onOpenCustom={() => setCustomModalMode('seek')} />
                )}
                {lobbyTab === 'lobby' && (
                  <Suspense fallback={<ShellFallback />}>
                    <SeekLobby />
                  </Suspense>
                )}
                {lobbyTab === 'live' && (
                  <LiveGamesPanel
                    onStartQuickPairing={() => setLobbyTab('quick')}
                    onStartAi={() => setAiModalOpen(true)}
                  />
                )}
              </div>
            </div>

            <aside className="play-lobby-sidebar" aria-label="Game creation actions">
              <button
                type="button"
                className="lobby-cta-btn"
                onClick={() => setCustomModalMode('seek')}
              >
                <span className="cta-icon" aria-hidden="true">⚔</span>
                <span>
                  <strong>Create a game</strong>
                  <small>Custom time, variant &amp; color</small>
                </span>
              </button>

              <button
                type="button"
                className="lobby-cta-btn"
                onClick={() => setCustomModalMode('friend')}
              >
                <span className="cta-icon" aria-hidden="true">🔗</span>
                <span>
                  <strong>Play with a friend</strong>
                  <small>Instant shareable invite link</small>
                </span>
              </button>

              <button
                type="button"
                className="lobby-cta-btn"
                onClick={() => setAiModalOpen(true)}
              >
                <span className="cta-icon" aria-hidden="true">🤖</span>
                <span>
                  <strong>Play with the computer</strong>
                  <small>Stockfish 19 · Levels 1–8</small>
                </span>
              </button>

              {activeChallenge && activeChallenge.status === 'open' && (
                <div className="active-challenge-card">
                  <div className="active-challenge-head">
                    <span className="pool-pulse-dot" aria-hidden="true" />
                    <strong>Open friend invite</strong>
                  </div>
                  <small>{formatTimeControlLabel(activeChallenge.timeControl)}</small>
                  <div className="active-challenge-btns">
                    <button
                      type="button"
                      className="small-btn"
                      onClick={() =>
                        navigateToRoute({ kind: 'challenge', challengeId: activeChallenge.id })
                      }
                    >
                      Open link
                    </button>
                    <button
                      type="button"
                      className="ghost-btn small-action"
                      onClick={() => void handleCancelActiveChallenge()}
                    >
                      Cancel
                    </button>
                  </div>
                </div>
              )}

              <div className="lobby-tv-promo">
                <button
                  type="button"
                  className="ghost-btn lobby-tv-btn"
                  onClick={() => navigateToRoute({ kind: 'tv' })}
                >
                  📺 Watch Chesswiz TV
                </button>
              </div>
            </aside>
          </div>
        )}
      </div>

      <CustomSeekModal
        open={customModalMode !== null}
        initialMode={customModalMode ?? 'seek'}
        onClose={() => setCustomModalMode(null)}
        onSeekCreated={() => setLobbyTab('lobby')}
      />
      <PlayAiModal open={aiModalOpen} onClose={() => setAiModalOpen(false)} />
    </section>
  );
}
