import DatabaseRail from './DatabaseRail';
import BoardPanel from './BoardPanel';
import ReportPanel from './ReportPanel';
import DatabaseModal from '@/features/database/DatabaseModal';
import GameSwitcherModal from '@/features/games/GameSwitcherModal';
import SearchCenterModal from '@/features/search/SearchCenterModal';
import OpeningTreeModal from '@/features/tree/OpeningTreeModal';
import WorkingSetsModal from '@/features/working-sets/WorkingSetsModal';
import IndexBrowserModal from '@/features/indexes/IndexBrowserModal';
import RepertoireStudio from '@/features/repertoire/RepertoireStudio';
import PlayerCenter from '@/features/players/PlayerCenter';
import MaintenanceCenter from '@/features/maintenance/MaintenanceCenter';
import CrosstableModal from '@/features/crosstable/CrosstableModal';
import GameEditorModal from '@/features/games/GameEditorModal';
import TacticsModal from '@/features/tactics/TacticsModal';
import GameViewerModal from '@/features/games/GameViewerModal';
import JobCenter from '@/features/jobs/JobCenter';

// Mount the rail and its event listeners together. A fast first click must
// never dispatch a modal event before the matching listener is ready.
export default function AnalysisWorkspace({ active }: { active: boolean }) {
  return (
    <>
      <DatabaseRail />
      <BoardPanel />
      <ReportPanel active={active} />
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
    </>
  );
}
