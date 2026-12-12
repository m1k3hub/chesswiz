import { lazy, Suspense, useEffect, useState } from 'react';
import Header from './Header';
import DatabaseRail from './DatabaseRail';
import BoardPanel from './BoardPanel';
import ReportPanel from './ReportPanel';
import ShellFallback from './ShellFallback';
import { useWorkspaceStore } from '@/state/workspace';
import { navigateToRoute, parseAppRoute } from '@/features/play/playRouting';

// Feature modals are lazy-loaded so they only enter the bundle when first opened.
// This keeps the initial JS payload small while the rarely-used panels stream in on demand.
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

/**
 * Shell — full workspace layout rendered by React with clean SPA path routing.
 *
 * Default `/` landing is the Lichess-style Play Lobby (`activePlayMode = 'play'`).
 * Supported SPA routes: `/`, `/play`, `/game/:id`, `/challenge/:id`, `/tv`,
 * `/analysis`, `/workspace` (plus backwards-compatible `?mode=play` / `#play`).
 *
 * PlayCenter stays mounted once entered so its WebSocket subscription and live
 * match/seek state survive temporary switches to Analysis mode; similarly,
 * DatabaseRail, BoardPanel, and ReportPanel stay mounted (hidden via CSS in
 * play mode) so unsaved analysis state is preserved when toggling back.
 */
export default function Shell() {
  const activePlayMode = useWorkspaceStore((s) => s.activePlayMode);
  const setAppRoute = useWorkspaceStore((s) => s.setAppRoute);
  const zenMode = useWorkspaceStore((s) => s.zenMode);
  const activeMatch = useWorkspaceStore((s) => s.activeMatch);
  const [playMounted, setPlayMounted] = useState(activePlayMode === 'play');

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
    window.addEventListener('scidb:open-play', openPlay);
    return () => window.removeEventListener('scidb:open-play', openPlay);
  }, []);

  const layoutClass = [
    activePlayMode === 'play' ? 'play-mode' : '',
    activePlayMode === 'play' && zenMode && activeMatch ? 'zen-active' : '',
  ]
    .filter(Boolean)
    .join(' ');

  return (
    <>
      <Header />
      <div id="main-layout" className={layoutClass}>
        <DatabaseRail />
        <BoardPanel />
        <ReportPanel />
        {playMounted && (
          <Suspense fallback={<ShellFallback />}>
            <PlayCenter />
          </Suspense>
        )}
      </div>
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
