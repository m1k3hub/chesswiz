import { lazy, Suspense, useCallback, useEffect, useRef, useState } from 'react';
import Header, { type HeaderPhase4Section } from './Header';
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
const TournamentsPage = lazy(() => import('@/features/tournaments/TournamentsPage'));
const StudiesPage = lazy(() => import('@/features/community/StudiesPage'));
const TeamsPage = lazy(() => import('@/features/community/TeamsPage'));
const SimulsPage = lazy(() => import('@/features/community/SimulsPage'));
const BroadcastsPage = lazy(() => import('@/features/community/BroadcastsPage'));
const ModerationPage = lazy(() => import('@/features/community/ModerationPage'));

type Phase4Route =
  | { kind: 'tournaments'; tournamentId: string | null }
  | { kind: 'studies'; studyId: string | null }
  | { kind: 'teams'; slug: string | null }
  | { kind: 'simuls'; simulId: string | null }
  | { kind: 'broadcasts'; broadcastId: string | null }
  | { kind: 'mod' };

function decodeRouteSegment(raw: string): string {
  try {
    return decodeURIComponent(raw);
  } catch {
    return raw;
  }
}

function parsePhase4Route(pathname: string): Phase4Route | null {
  const clean = (pathname || '/').replace(/\/+$/, '') || '/';
  if (clean === '/tournaments') return { kind: 'tournaments', tournamentId: null };
  const tMatch = clean.match(/^\/tournaments\/([^/]+)$/);
  if (tMatch) return { kind: 'tournaments', tournamentId: decodeRouteSegment(tMatch[1]) };
  if (clean === '/studies') return { kind: 'studies', studyId: null };
  const sMatch = clean.match(/^\/studies\/([^/]+)$/);
  if (sMatch) return { kind: 'studies', studyId: decodeRouteSegment(sMatch[1]) };
  if (clean === '/teams') return { kind: 'teams', slug: null };
  const tmMatch = clean.match(/^\/teams\/([^/]+)$/);
  if (tmMatch) return { kind: 'teams', slug: decodeRouteSegment(tmMatch[1]) };
  if (clean === '/simuls') return { kind: 'simuls', simulId: null };
  const smMatch = clean.match(/^\/simuls\/([^/]+)$/);
  if (smMatch) return { kind: 'simuls', simulId: decodeRouteSegment(smMatch[1]) };
  if (clean === '/broadcasts') return { kind: 'broadcasts', broadcastId: null };
  const bMatch = clean.match(/^\/broadcasts\/([^/]+)$/);
  if (bMatch) return { kind: 'broadcasts', broadcastId: decodeRouteSegment(bMatch[1]) };
  if (clean === '/mod' || clean.startsWith('/mod/')) return { kind: 'mod' };
  return null;
}

function buildPhase4Path(route: Phase4Route): string {
  switch (route.kind) {
    case 'tournaments':
      return route.tournamentId ? `/tournaments/${encodeURIComponent(route.tournamentId)}` : '/tournaments';
    case 'studies':
      return route.studyId ? `/studies/${encodeURIComponent(route.studyId)}` : '/studies';
    case 'teams':
      return route.slug ? `/teams/${encodeURIComponent(route.slug)}` : '/teams';
    case 'simuls':
      return route.simulId ? `/simuls/${encodeURIComponent(route.simulId)}` : '/simuls';
    case 'broadcasts':
      return route.broadcastId ? `/broadcasts/${encodeURIComponent(route.broadcastId)}` : '/broadcasts';
    case 'mod':
      return '/mod';
  }
}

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
  const [phase4Route, setPhase4Route] = useState<Phase4Route | null>(() =>
    typeof window !== 'undefined' ? parsePhase4Route(window.location.pathname) : null,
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
        setPhase4Route(null);
        setPuzzlesSubRoute(pz);
        return;
      }
      setPuzzlesSubRoute(null);
      const p4 = parsePhase4Route(window.location.pathname);
      if (p4 !== null) {
        setPhase4Route(p4);
        return;
      }
      setPhase4Route(null);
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

  // If another subsystem (e.g. live match or tournament pairing WS) navigates away from
  // `/puzzles*` or Phase 4 overlay paths, leave that overlay immediately.
  const prevAppRouteRef = useRef(appRoute);
  useEffect(() => {
    if (prevAppRouteRef.current === appRoute) return;
    prevAppRouteRef.current = appRoute;
    if (typeof window === 'undefined') return;
    if (parsePuzzlesSubRoute(window.location.pathname, window.location.search) === null) {
      setPuzzlesSubRoute(null);
    }
    if (parsePhase4Route(window.location.pathname) === null) {
      setPhase4Route(null);
    }
  }, [appRoute]);

  const handleNavigatePath = useCallback((path: string) => {
    const raw = path || '/';
    const [withoutHash] = raw.split('#');
    const [pathname, searchPart] = (withoutHash || '/').split('?');
    const pz = parsePuzzlesSubRoute(pathname || '/', searchPart ? `?${searchPart}` : '');
    if (pz !== null) {
      const targetPath = buildPuzzlesPath(pz);
      setPhase4Route(null);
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
    const p4 = parsePhase4Route(pathname || '/');
    if (p4 !== null) {
      const targetPath = buildPhase4Path(p4);
      setPuzzlesSubRoute(null);
      setPhase4Route(p4);
      if (typeof window !== 'undefined' && window.history) {
        const currentPath = window.location.pathname || '/';
        try {
          if (currentPath === targetPath) {
            window.history.replaceState({ phase4Route: p4 }, '', targetPath);
          } else {
            window.history.pushState({ phase4Route: p4 }, '', targetPath);
          }
        } catch {
          // Ignore history restrictions in non-HTTP test environments.
        }
      }
      return;
    }
    setPuzzlesSubRoute(null);
    setPhase4Route(null);
    navigateToPath(raw);
  }, []);

  useEffect(() => {
    const openPlay = () => {
      setPuzzlesSubRoute(null);
      setPhase4Route(null);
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
      setPhase4Route(null);
      setPuzzlesSubRoute(sub);
      if (typeof window !== 'undefined' && window.history) {
        try {
          window.history.pushState({ puzzlesSubRoute: sub }, '', targetPath);
        } catch {
          // Ignore history restrictions in non-HTTP test environments.
        }
      }
    };
    const navigateCustomPath = (ev: Event) => {
      const detail = (ev as CustomEvent<{ path?: string }>).detail;
      if (detail?.path) handleNavigatePath(detail.path);
    };
    window.addEventListener('scidb:open-play', openPlay);
    window.addEventListener('scidb:open-auth', openAuth);
    window.addEventListener('scidb:navigate-puzzles', navigatePuzzles);
    window.addEventListener('scidb:navigate-path', navigateCustomPath);
    return () => {
      window.removeEventListener('scidb:open-play', openPlay);
      window.removeEventListener('scidb:open-auth', openAuth);
      window.removeEventListener('scidb:navigate-puzzles', navigatePuzzles);
      window.removeEventListener('scidb:navigate-path', navigateCustomPath);
    };
  }, [handleNavigatePath]);

  const handleAnalyzeFen = useCallback((fen: string) => {
    const trimmed = (fen || '').trim();
    setPuzzlesSubRoute(null);
    setPhase4Route(null);
    if (trimmed) {
      useWorkspaceStore.getState().setCurrentFen(trimmed);
      window.dispatchEvent(new CustomEvent('scidb:load-fen', { detail: { fen: trimmed } }));
    }
    navigateToRoute({ kind: 'analysis' });
  }, []);

  const handleWatchMatch = useCallback((matchId: string) => {
    setPuzzlesSubRoute(null);
    setPhase4Route(null);
    navigateToRoute({ kind: 'game', matchId });
  }, []);

  const handleOpenAuth = useCallback((tab: AuthModalTab) => {
    setAuthModalTab(tab);
  }, []);

  const handleLeavePuzzles = useCallback(() => {
    setPuzzlesSubRoute(null);
    setPhase4Route(null);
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
  const isPhase4Route = !isPuzzlesRoute && phase4Route !== null;
  const isOverlayRoute = isPuzzlesRoute || isPhase4Route;
  const activePhase4Section: HeaderPhase4Section | null = isPhase4Route ? phase4Route.kind : null;
  const isSocialRoute =
    !isOverlayRoute &&
    (appRoute.kind === 'profile' || appRoute.kind === 'players' || appRoute.kind === 'friends');
  const isAnalysisVisible = !isOverlayRoute && activePlayMode === 'analysis';

  const layoutClass = [
    isPuzzlesRoute
      ? 'puzzles-mode'
      : isPhase4Route
        ? 'community-mode'
        : activePlayMode === 'play'
          ? 'play-mode'
          : '',
    !isOverlayRoute && activePlayMode === 'play' && !isSocialRoute && zenMode && activeMatch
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
        activePhase4Section={activePhase4Section}
        onNavigatePath={handleNavigatePath}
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
        {isPhase4Route && phase4Route && (
          <main className="community-route-shell" aria-label="Community and tournaments">
            <Suspense fallback={<ShellFallback />}>
              {phase4Route.kind === 'tournaments' && (
                <TournamentsPage
                  tournamentId={phase4Route.tournamentId}
                  currentUser={account.user}
                  onNavigate={handleNavigatePath}
                  onWatchMatch={handleWatchMatch}
                  onOpenAuth={handleOpenAuth}
                />
              )}
              {phase4Route.kind === 'studies' && (
                <StudiesPage
                  studyId={phase4Route.studyId}
                  currentUser={account.user}
                  onNavigate={handleNavigatePath}
                  onOpenAuth={handleOpenAuth}
                />
              )}
              {phase4Route.kind === 'teams' && (
                <TeamsPage
                  slug={phase4Route.slug}
                  currentUser={account.user}
                  onNavigate={handleNavigatePath}
                  onOpenAuth={handleOpenAuth}
                />
              )}
              {phase4Route.kind === 'simuls' && (
                <SimulsPage
                  simulId={phase4Route.simulId}
                  currentUser={account.user}
                  onNavigate={handleNavigatePath}
                  onOpenAuth={handleOpenAuth}
                />
              )}
              {phase4Route.kind === 'broadcasts' && (
                <BroadcastsPage
                  broadcastId={phase4Route.broadcastId}
                  currentUser={account.user}
                  onNavigate={handleNavigatePath}
                  onOpenAuth={handleOpenAuth}
                />
              )}
              {phase4Route.kind === 'mod' && (
                <ModerationPage
                  currentUser={account.user}
                  onNavigate={handleNavigatePath}
                  onOpenAuth={handleOpenAuth}
                />
              )}
            </Suspense>
          </main>
        )}
        {!isOverlayRoute && appRoute.kind === 'profile' && (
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
        {!isOverlayRoute && appRoute.kind === 'players' && (
          <main className="social-route-shell" aria-label="Leaderboards and player search">
            <Suspense fallback={<ShellFallback />}>
              <LeaderboardPage onNavigate={handleNavigatePath} />
            </Suspense>
          </main>
        )}
        {!isOverlayRoute && appRoute.kind === 'friends' && (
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
