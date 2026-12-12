import { lazy, Suspense, useCallback, useEffect, useState } from 'react';
import Header from './Header';
import DatabaseRail from './DatabaseRail';
import BoardPanel from './BoardPanel';
import ReportPanel from './ReportPanel';
import ShellFallback from './ShellFallback';
import { useAccount } from '@/features/auth/AccountProvider';
import type { AuthModalTab } from '@/features/auth/AuthModal';
import { useWorkspaceStore } from '@/state/workspace';
import { navigateToPath, navigateToRoute, parseAppRoute } from '@/features/play/playRouting';

// Feature modals & views are lazy-loaded so they only enter the bundle when first opened.
const DatabaseModal = lazy(() => import('@/features/database/DatabaseModal'));
const GameSwitcherModal = lazy(() => import('@/features/games/GameSwitcherModal'));
const SearchCenterModal = lazy(() => import('@/features/search/SearchCenterModal'));
const OpeningTreeModal = lazy(() => import('@/features/tree/OpeningTreeModal'));
const WorkingSetsModal = lazy(() => import('@/features/working-sets/WorkingSetsModal'));
const IndexBrowserModal = lazy(() => import('@/features/indexes/IndexBrowserModal'));
const RepertoireStudio = lazy(() => import('@/features/repertoire/RepertoireStudio'));
const PlayerCenter = lazy(() => import('@/features/players/PlayerCenter'));
const MaintenanceCenter = lazy(() => import('@/features/maintenance/MaintenanceCenter'));
const CrosstableModal = lazy(() => import('@/features/crosstable/CrosstableModal'));
const GameEditorModal = lazy(() => import('@/features/games/GameEditorModal'));
const TacticsModal = lazy(() => import('@/features/tactics/TacticsModal'));
const GameViewerModal = lazy(() => import('@/features/games/GameViewerModal'));
const JobCenter = lazy(() => import('@/features/jobs/JobCenter'));
const PlayCenter = lazy(() => import('@/features/play/PlayCenter'));
const CustomSeekModal = lazy(() => import('@/features/play/CustomSeekModal'));
const AuthModal = lazy(() => import('@/features/auth/AuthModal'));
const ProfilePage = lazy(() => import('@/features/social/ProfilePage'));
const LeaderboardPage = lazy(() => import('@/features/social/LeaderboardPage'));
const FriendsPanel = lazy(() => import('@/features/social/FriendsPanel'));

/**
 * Shell — full workspace layout rendered by React with clean SPA path routing.
 *
 * Default `/` landing is the Lichess-style Play Lobby (`activePlayMode = 'play'`).
 * Supported SPA routes: `/`, `/play`, `/game/:id`, `/challenge/:id`, `/tv`,
 * `/@/:username`, `/players`, `/friends`, `/analysis`, `/workspace`
 * (plus backwards-compatible `?mode=play` / `#play`).
 *
 * PlayCenter stays mounted once entered so its WebSocket subscription and live
 * match/seek/challenge state survive temporary switches to Profile/Players/
 * Friends/Analysis; similarly, DatabaseRail, BoardPanel, and ReportPanel stay
 * mounted (hidden via CSS in play mode) so unsaved analysis state is preserved.
 */
export default function Shell() {
  const account = useAccount();
  const activePlayMode = useWorkspaceStore((s) => s.activePlayMode);
  const appRoute = useWorkspaceStore((s) => s.appRoute);
  const setAppRoute = useWorkspaceStore((s) => s.setAppRoute);
  const zenMode = useWorkspaceStore((s) => s.zenMode);
  const activeMatch = useWorkspaceStore((s) => s.activeMatch);
  const [playMounted, setPlayMounted] = useState(activePlayMode === 'play');
  const [authModalTab, setAuthModalTab] = useState<AuthModalTab | null>(null);
  const [challengeTargetUser, setChallengeTargetUser] = useState<string | null>(null);

  // Synchronize SPA route from initial URL and browser back/forward navigation.
  useEffect(() => {
    if (typeof window === 'undefined') return;
    const initial = parseAppRoute(
      window.location.pathname,
      window.location.search,
      window.location.hash,
    );
    setAppRoute(initial);
    if (initial.kind !== 'analysis') {
      setPlayMounted(true);
    }

    const onPopState = () => {
      const next = parseAppRoute(
        window.location.pathname,
        window.location.search,
        window.location.hash,
      );
      setAppRoute(next);
      if (next.kind !== 'analysis') {
        setPlayMounted(true);
      }
    };
    window.addEventListener('popstate', onPopState);
    return () => window.removeEventListener('popstate', onPopState);
  }, [setAppRoute]);

  useEffect(() => {
    if (activePlayMode === 'play') setPlayMounted(true);
  }, [activePlayMode]);

  useEffect(() => {
    const openPlay = () => {
      setPlayMounted(true);
      navigateToRoute({ kind: 'play' });
    };
    const openAuth = (ev: Event) => {
      const detail = (ev as CustomEvent<{ tab?: AuthModalTab }>).detail;
      setAuthModalTab(detail?.tab ?? 'login');
    };
    window.addEventListener('scidb:open-play', openPlay);
    window.addEventListener('scidb:open-auth', openAuth);
    return () => {
      window.removeEventListener('scidb:open-play', openPlay);
      window.removeEventListener('scidb:open-auth', openAuth);
    };
  }, []);

  const handleNavigatePath = useCallback((path: string) => {
    navigateToPath(path);
  }, []);

  const handleWatchMatch = useCallback((matchId: string) => {
    navigateToRoute({ kind: 'game', matchId });
  }, []);

  const handleOpenAuth = useCallback((tab: AuthModalTab) => {
    setAuthModalTab(tab);
  }, []);

  const handleChallengeUser = useCallback(
    (username: string) => {
      if (!account.user) {
        window.ScidbWorkspace?.toast?.('Sign in to send a direct player challenge', 'accent');
        setAuthModalTab('login');
        return;
      }
      setChallengeTargetUser(username);
    },
    [account.user],
  );

  const handleEditBio = useCallback(() => {
    void account.refresh();
  }, [account]);

  const isSocialRoute =
    appRoute.kind === 'profile' || appRoute.kind === 'players' || appRoute.kind === 'friends';

  const layoutClass = [
    activePlayMode === 'play' ? 'play-mode' : '',
    activePlayMode === 'play' && !isSocialRoute && zenMode && activeMatch ? 'zen-active' : '',
  ]
    .filter(Boolean)
    .join(' ');

  return (
    <>
      <Header onOpenAuth={handleOpenAuth} />
      <div id="main-layout" className={layoutClass}>
        <DatabaseRail />
        <BoardPanel />
        <ReportPanel />
        {playMounted && (
          <Suspense fallback={<ShellFallback />}>
            <PlayCenter />
          </Suspense>
        )}
        {appRoute.kind === 'profile' && (
          <main className="social-route-shell" aria-label="Player profile">
            <Suspense fallback={<ShellFallback />}>
              <ProfilePage
                username={appRoute.username}
                currentUser={account.user}
                onNavigate={handleNavigatePath}
                onWatchMatch={handleWatchMatch}
                onChallengeUser={handleChallengeUser}
                onEditBio={handleEditBio}
              />
            </Suspense>
          </main>
        )}
        {appRoute.kind === 'players' && (
          <main className="social-route-shell" aria-label="Leaderboards and player search">
            <Suspense fallback={<ShellFallback />}>
              <LeaderboardPage onNavigate={handleNavigatePath} />
            </Suspense>
          </main>
        )}
        {appRoute.kind === 'friends' && (
          <main className="social-route-shell" aria-label="Friends and following">
            <Suspense fallback={<ShellFallback />}>
              <FriendsPanel
                currentUser={account.user}
                onNavigate={handleNavigatePath}
                onWatchMatch={handleWatchMatch}
                onChallengeUser={handleChallengeUser}
                onOpenAuth={(mode) => handleOpenAuth(mode)}
              />
            </Suspense>
          </main>
        )}
      </div>
      {authModalTab !== null && (
        <Suspense fallback={null}>
          <AuthModal
            open
            initialTab={authModalTab}
            onClose={() => setAuthModalTab(null)}
          />
        </Suspense>
      )}
      {challengeTargetUser !== null && (
        <Suspense fallback={null}>
          <CustomSeekModal
            open
            initialMode="friend"
            initialTargetUsername={challengeTargetUser}
            onClose={() => setChallengeTargetUser(null)}
          />
        </Suspense>
      )}
      <Suspense fallback={<ShellFallback />}>
        <DatabaseModal />
        <GameSwitcherModal />
        <SearchCenterModal />
        <OpeningTreeModal />
        <WorkingSetsModal />
        <IndexBrowserModal />
        <RepertoireStudio />
        <PlayerCenter />
        <MaintenanceCenter />
        <CrosstableModal />
        <GameEditorModal />
        <TacticsModal />
        <GameViewerModal />
        <JobCenter />
      </Suspense>
    </>
  );
}
