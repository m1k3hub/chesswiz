import { lazy, Suspense, useCallback, useEffect, useRef, useState } from 'react';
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
const PuzzlesPage = lazy(() => import('@/features/puzzles/PuzzlesPage'));

/**
 * Parse `/puzzles`, `/puzzles/daily`, `/puzzles/streak`, `/puzzles/storm`,
 * `/puzzles/dashboard`, and `/puzzles/:id` (preserving optional `?query`) into
 * the `subRoute` prop consumed by `PuzzlesPage`, or `null` for non-puzzle paths.
 */
function parsePuzzlesSubRoute(pathname: string, search = ''): string | null {
  const clean = (pathname || '/').replace(/\/+$/, '') || '/';
  const query = search ? (search.startsWith('?') ? search : `?${search}`) : '';
  if (clean === '/puzzles') {
    return query;
  }
  if (clean.startsWith('/puzzles/')) {
    const rest = clean.slice('/puzzles/'.length);
    let decoded = rest;
    try {
      decoded = decodeURIComponent(rest);
    } catch {
      decoded = rest;
    }
    return `${decoded}${query}`;
  }
  return null;
}

function buildPuzzlesPath(subRoute: string): string {
  const [pathPart, queryPart] = (subRoute || '').split('?');
  const cleaned = pathPart.replace(/^\/+|\/+$/g, '');
  const encodedPath = cleaned
    ? `/puzzles/${cleaned.split('/').map(encodeURIComponent).join('/')}`
    : '/puzzles';
  return queryPart ? `${encodedPath}?${queryPart}` : encodedPath;
}

/**
 * Shell — full workspace layout rendered by React with clean SPA path routing.
 *
 * Default `/` landing is the Lichess-style Play Lobby (`activePlayMode = 'play'`).
 * Supported SPA routes: `/`, `/play`, `/game/:id`, `/challenge/:id`, `/tv`,
 * `/puzzles`, `/puzzles/daily`, `/puzzles/streak`, `/puzzles/storm`,
 * `/puzzles/dashboard`, `/puzzles/:id`, `/@/:username`, `/players`, `/friends`,
 * `/analysis`, `/workspace` (plus backwards-compatible `?mode=play` / `#play`).
 *
 * PlayCenter stays mounted once entered so its WebSocket subscription and live
 * match/seek/challenge state survive temporary switches to Puzzles/Profile/
 * Players/Friends/Analysis; similarly, DatabaseRail, BoardPanel, and ReportPanel
 * stay mounted (hidden via CSS in play/puzzles mode) so unsaved analysis state
 * is preserved.
 */
export default function Shell() {
  const account = useAccount();
  const activePlayMode = useWorkspaceStore((s) => s.activePlayMode);
  const appRoute = useWorkspaceStore((s) => s.appRoute);
  const setAppRoute = useWorkspaceStore((s) => s.setAppRoute);
  const zenMode = useWorkspaceStore((s) => s.zenMode);
  const activeMatch = useWorkspaceStore((s) => s.activeMatch);
  const [puzzlesSubRoute, setPuzzlesSubRoute] = useState<string | null>(() =>
    typeof window !== 'undefined'
      ? parsePuzzlesSubRoute(window.location.pathname, window.location.search)
      : null,
  );
  const [playMounted, setPlayMounted] = useState(
    activePlayMode === 'play' && puzzlesSubRoute === null,
  );
  const [authModalTab, setAuthModalTab] = useState<AuthModalTab | null>(null);
  const [challengeTargetUser, setChallengeTargetUser] = useState<string | null>(null);

  // Synchronize SPA route from initial URL and browser back/forward navigation.
  useEffect(() => {
    if (typeof window === 'undefined') return;
    const syncFromLocation = () => {
      const pz = parsePuzzlesSubRoute(window.location.pathname, window.location.search);
      if (pz !== null) {
        setPuzzlesSubRoute(pz);
        return;
      }
      setPuzzlesSubRoute(null);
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

    syncFromLocation();
    window.addEventListener('popstate', syncFromLocation);
    return () => window.removeEventListener('popstate', syncFromLocation);
  }, [setAppRoute]);

  useEffect(() => {
    if (activePlayMode === 'play' && puzzlesSubRoute === null) setPlayMounted(true);
  }, [activePlayMode, puzzlesSubRoute]);

  // If another subsystem (e.g. live match pairing WS) navigates away from `/puzzles*`,
  // leave puzzles mode automatically so the destination route renders immediately.
  const prevAppRouteRef = useRef(appRoute);
  useEffect(() => {
    if (prevAppRouteRef.current === appRoute) return;
    prevAppRouteRef.current = appRoute;
    if (typeof window === 'undefined') return;
    if (parsePuzzlesSubRoute(window.location.pathname, window.location.search) === null) {
      setPuzzlesSubRoute(null);
    }
  }, [appRoute]);

  useEffect(() => {
    const openPlay = () => {
      setPuzzlesSubRoute(null);
      setPlayMounted(true);
      navigateToRoute({ kind: 'play' });
    };
    const openAuth = (ev: Event) => {
      const detail = (ev as CustomEvent<{ tab?: AuthModalTab }>).detail;
      setAuthModalTab(detail?.tab ?? 'login');
    };
    const navigatePuzzles = (ev: Event) => {
      const detail = (ev as CustomEvent<{ subRoute?: string }>).detail;
      const sub = detail?.subRoute ?? '';
      const targetPath = buildPuzzlesPath(sub);
      setPuzzlesSubRoute(sub);
      if (typeof window !== 'undefined' && window.history) {
        try {
          window.history.pushState({ puzzlesSubRoute: sub }, '', targetPath);
        } catch {
          // Ignore history restrictions in non-HTTP test environments.
        }
      }
    };
    window.addEventListener('scidb:open-play', openPlay);
    window.addEventListener('scidb:open-auth', openAuth);
    window.addEventListener('scidb:navigate-puzzles', navigatePuzzles);
    return () => {
      window.removeEventListener('scidb:open-play', openPlay);
      window.removeEventListener('scidb:open-auth', openAuth);
      window.removeEventListener('scidb:navigate-puzzles', navigatePuzzles);
    };
  }, []);

  const handleNavigatePath = useCallback((path: string) => {
    const raw = path || '/';
    const [withoutHash] = raw.split('#');
    const [pathname, searchPart] = (withoutHash || '/').split('?');
    const pz = parsePuzzlesSubRoute(pathname || '/', searchPart ? `?${searchPart}` : '');
    if (pz !== null) {
      const targetPath = buildPuzzlesPath(pz);
      setPuzzlesSubRoute(pz);
      if (typeof window !== 'undefined' && window.history) {
        const currentFull = `${window.location.pathname || '/'}${window.location.search || ''}`;
        try {
          if (currentFull === targetPath) {
            window.history.replaceState({ puzzlesSubRoute: pz }, '', targetPath);
          } else {
            window.history.pushState({ puzzlesSubRoute: pz }, '', targetPath);
          }
        } catch {
          // Ignore history restrictions in non-HTTP test environments.
        }
      }
      return;
    }
    setPuzzlesSubRoute(null);
    navigateToPath(raw);
  }, []);

  const handleAnalyzeFen = useCallback((fen: string) => {
    const trimmed = (fen || '').trim();
    setPuzzlesSubRoute(null);
    if (trimmed) {
      useWorkspaceStore.getState().setCurrentFen(trimmed);
      window.dispatchEvent(new CustomEvent('scidb:load-fen', { detail: { fen: trimmed } }));
    }
    navigateToRoute({ kind: 'analysis' });
  }, []);

  const handleWatchMatch = useCallback((matchId: string) => {
    setPuzzlesSubRoute(null);
    navigateToRoute({ kind: 'game', matchId });
  }, []);

  const handleOpenAuth = useCallback((tab: AuthModalTab) => {
    setAuthModalTab(tab);
  }, []);

  const handleLeavePuzzles = useCallback(() => {
    setPuzzlesSubRoute(null);
  }, []);

  const handleNavigatePuzzlesRoot = useCallback(() => {
    handleNavigatePath('/puzzles');
  }, [handleNavigatePath]);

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

  const isPuzzlesRoute = puzzlesSubRoute !== null;
  const isSocialRoute =
    !isPuzzlesRoute &&
    (appRoute.kind === 'profile' || appRoute.kind === 'players' || appRoute.kind === 'friends');
  const isAnalysisVisible = !isPuzzlesRoute && activePlayMode === 'analysis';

  const layoutClass = [
    isPuzzlesRoute ? 'puzzles-mode' : activePlayMode === 'play' ? 'play-mode' : '',
    !isPuzzlesRoute && activePlayMode === 'play' && !isSocialRoute && zenMode && activeMatch
      ? 'zen-active'
      : '',
  ]
    .filter(Boolean)
    .join(' ');

  return (
    <>
      <Header
        onOpenAuth={handleOpenAuth}
        puzzlesActive={isPuzzlesRoute}
        onNavigatePuzzles={handleNavigatePuzzlesRoot}
        onLeavePuzzles={handleLeavePuzzles}
      />
      <div id="main-layout" className={layoutClass}>
        <DatabaseRail />
        <BoardPanel />
        <ReportPanel active={isAnalysisVisible} />
        {playMounted && (
          <Suspense fallback={<ShellFallback />}>
            <PlayCenter />
          </Suspense>
        )}
        {isPuzzlesRoute && (
          <main className="puzzles-route-shell" aria-label="Chess puzzles">
            <Suspense fallback={<ShellFallback />}>
              <PuzzlesPage
                subRoute={puzzlesSubRoute}
                currentUser={account.user}
                onNavigate={handleNavigatePath}
                onAnalyzeFen={handleAnalyzeFen}
                onOpenAuth={(mode) => handleOpenAuth(mode)}
              />
            </Suspense>
          </main>
        )}
        {!isPuzzlesRoute && appRoute.kind === 'profile' && (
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
        {!isPuzzlesRoute && appRoute.kind === 'players' && (
          <main className="social-route-shell" aria-label="Leaderboards and player search">
            <Suspense fallback={<ShellFallback />}>
              <LeaderboardPage onNavigate={handleNavigatePath} />
            </Suspense>
          </main>
        )}
        {!isPuzzlesRoute && appRoute.kind === 'friends' && (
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
