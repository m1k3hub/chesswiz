import { useEffect, useState } from 'react';
import { isAuthEnabled, isBillingEnabled } from '@/config';
import BillingControl from '@/features/billing/BillingControl';
import { useAuth } from '@/features/auth/AuthProvider';
import LoginButton from '@/features/auth/LoginButton';
import LogoutButton from '@/features/auth/LogoutButton';
import { useWorkspaceStore } from '@/state/workspace';
import { navigateToRoute } from '@/features/play/playRouting';
import { isLocalPlayer } from '@/features/play/playIdentity';

/**
 * Header — Lichess-inspired top navigation bar for Chesswiz Play & Analysis.
 */
export default function Header() {
  const { isAuthenticated } = useAuth();
  const authEnabled = isAuthEnabled();
  const billingEnabled = isBillingEnabled();
  const activePlayMode = useWorkspaceStore((s) => s.activePlayMode);
  const appRoute = useWorkspaceStore((s) => s.appRoute);
  const activeMatch = useWorkspaceStore((s) => s.activeMatch);
  const connected = useWorkspaceStore((s) => s.connected);
  const zenMode = useWorkspaceStore((s) => s.zenMode);
  const setZenMode = useWorkspaceStore((s) => s.setZenMode);

  const [theme, setTheme] = useState(() => {
    if (typeof document === 'undefined') return 'dark';
    return document.body.getAttribute('data-theme') === 'light' ? 'light' : 'dark';
  });

  useEffect(() => {
    document.body.setAttribute('data-theme', theme);
    localStorage.setItem('scidb-beta.theme', theme);
  }, [theme]);

  useEffect(() => {
    const saved = localStorage.getItem('scidb-beta.theme');
    if (saved === 'light' || saved === 'dark') {
      setTheme(saved);
    }
  }, []);

  const isPlayingMyGame =
    Boolean(activeMatch) &&
    activeMatch!.status === 'playing' &&
    (isLocalPlayer(activeMatch!.white.id) || isLocalPlayer(activeMatch!.black.id));

  const handleOpenPlay = () => {
    const store = useWorkspaceStore.getState();
    // If temporarily on Analysis or TV while in an active game, jump straight back to it.
    if ((appRoute.kind === 'analysis' || appRoute.kind === 'tv') && isPlayingMyGame && activeMatch) {
      navigateToRoute({ kind: 'game', matchId: activeMatch.id });
      return;
    }
    // Otherwise return to the Play Lobby (clearing finished or spectated matches).
    if (activeMatch && (!isPlayingMyGame || activeMatch.status === 'finished')) {
      store.setActiveMatch(null);
      store.setWatchedMatchId(null);
    }
    navigateToRoute({ kind: 'play' });
  };

  const handleOpenTv = () => {
    navigateToRoute({ kind: 'tv' });
  };

  const handleOpenAnalysis = () => {
    navigateToRoute({ kind: 'analysis' });
  };

  const playNavActive = activePlayMode === 'play' && appRoute.kind !== 'tv';
  const tvNavActive = activePlayMode === 'play' && appRoute.kind === 'tv';
  const analysisNavActive = activePlayMode === 'analysis';
  const showZenToggle = activePlayMode === 'play' && Boolean(activeMatch);

  return (
    <header id="app-header">
      <button
        type="button"
        className="header-left header-brand-btn"
        onClick={handleOpenPlay}
        title="Chesswiz Play Lobby"
      >
        <span className="brand-mark">♞</span>
        <div>
          <h1>
            Chesswiz<span> Play</span>
          </h1>
          <small>online chess &amp; analysis</small>
        </div>
      </button>
      <nav className="top-nav" aria-label="Primary navigation">
        <button
          type="button"
          className={`top-nav-item ${playNavActive ? 'active' : ''}`}
          title="Play Lobby"
          onClick={handleOpenPlay}
        >
          Play
          {isPlayingMyGame && !playNavActive && <span className="nav-live-pill" aria-label="Active game">●</span>}
        </button>
        <button
          type="button"
          className={`top-nav-item ${tvNavActive ? 'active' : ''}`}
          title="Featured Live Games & TV"
          onClick={handleOpenTv}
        >
          TV
        </button>
        <button
          type="button"
          className={`top-nav-item ${analysisNavActive ? 'active' : ''}`}
          title="Analysis Board, Opening Report & Databases"
          onClick={handleOpenAnalysis}
        >
          Analysis
        </button>
      </nav>
      <div className="header-right">
        <span className="sync-status" title={connected ? 'Play WebSocket connected' : 'Connecting…'}>
          <i className={connected ? 'sync-on' : 'sync-idle'}></i>{' '}
          {authEnabled ? 'Online workspace' : 'Public beta'}
        </span>
        {showZenToggle && (
          <button
            type="button"
            className={`btn-icon zen-toggle-btn ${zenMode ? 'active' : ''}`}
            title={zenMode ? 'Exit Zen mode' : 'Enter Zen mode'}
            aria-label={zenMode ? 'Exit Zen mode' : 'Enter Zen mode'}
            aria-pressed={zenMode}
            onClick={() => setZenMode(!zenMode)}
          >
            {zenMode ? 'Zen ✓' : 'Zen'}
          </button>
        )}
        <button
          type="button"
          id="theme-toggle"
          className="btn-icon"
          title="Toggle dark/light"
          aria-label="Toggle dark/light theme"
          onClick={() => setTheme((t) => (t === 'light' ? 'dark' : 'light'))}
        >
          {theme === 'light' ? '☀️' : '☾'}
        </button>
        {billingEnabled && authEnabled && <BillingControl />}
        {authEnabled ? (
          isAuthenticated ? (
            <LogoutButton />
          ) : (
            <LoginButton />
          )
        ) : (
          <span
            className="beta-badge"
            title="Free public beta — play casual games and analyze without an account"
          >
            Guest beta
          </span>
        )}
      </div>
    </header>
  );
}
