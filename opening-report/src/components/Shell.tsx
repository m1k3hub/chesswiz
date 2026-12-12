import { lazy, Suspense, useEffect, useState } from 'react';
import Header from './Header';
import DatabaseRail from './DatabaseRail';
import BoardPanel from './BoardPanel';
import ReportPanel from './ReportPanel';
import ShellFallback from './ShellFallback';
import { useWorkspaceStore } from '@/state/workspace';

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
 * Shell — full workspace layout rendered by React.
 *
 * Header, DatabaseRail, BoardPanel, and ReportPanel are eagerly loaded because
 * they are visible on first paint. PlayCenter is lazy-loaded on first entry
 * into Play mode and then kept mounted so its WebSocket subscription and live
 * match/seek state survive temporary switches back to Analysis mode; similarly,
 * BoardPanel and ReportPanel stay mounted (hidden via CSS in play mode) so
 * unsaved analysis state is preserved when toggling to Play and back.
 */
export default function Shell() {
  const activePlayMode = useWorkspaceStore((s) => s.activePlayMode);
  const setPlayMode = useWorkspaceStore((s) => s.setPlayMode);
  const [playMounted, setPlayMounted] = useState(activePlayMode === 'play');

  useEffect(() => {
    if (typeof window === 'undefined') return;
    const params = new URLSearchParams(window.location.search);
    if (params.get('mode') === 'play' || window.location.hash === '#play') {
      setPlayMounted(true);
      setPlayMode('play');
    }
  }, [setPlayMode]);

  useEffect(() => {
    if (activePlayMode === 'play') setPlayMounted(true);
  }, [activePlayMode]);

  useEffect(() => {
    const open = () => {
      setPlayMounted(true);
      setPlayMode('play');
    };
    window.addEventListener('scidb:open-play', open);
    return () => window.removeEventListener('scidb:open-play', open);
  }, [setPlayMode]);

  return (
    <>
      <Header />
      <div id="main-layout" className={activePlayMode === 'play' ? 'play-mode' : ''}>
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
