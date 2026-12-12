import { lazy, Suspense, useEffect } from 'react';
import { useWorkspaceStore } from '@/state/workspace';
import ShellFallback from '@/components/ShellFallback';
import ChessBoard from '@/features/board/ChessBoard';
import { usePlaySocket } from './usePlaySocket';

const SeekLobby = lazy(() => import('./SeekLobby'));
const PlayBoardPanel = lazy(() => import('./PlayBoardPanel'));

/**
 * PlayCenter — the board-centered online-play workspace.
 *
 * Analysis and Play are alternative central modes, never two boards stacked
 * over one another. The lobby uses the same board-plus-aside geometry as a
 * live match, so creating or accepting a seek does not move the board.
 * Shell keeps PlayCenter mounted once opened so the live WebSocket subscription
 * continues receiving match/seek events even while temporarily viewing Analysis.
 */
export default function PlayCenter() {
  const activePlayMode = useWorkspaceStore((s) => s.activePlayMode);
  const setPlayMode = useWorkspaceStore((s) => s.setPlayMode);
  const activeMatch = useWorkspaceStore((s) => s.activeMatch);
  const connected = useWorkspaceStore((s) => s.connected);

  // Keep the event subscription alive while PlayCenter stays mounted.
  usePlaySocket();

  useEffect(() => {
    const open = () => setPlayMode('play');
    window.addEventListener('scidb:open-play', open);
    return () => window.removeEventListener('scidb:open-play', open);
  }, [setPlayMode]);

  if (activePlayMode !== 'play') return null;

  return (
    <section id="play-center" className="play-workspace" aria-label="Online play">
      <div className="play-workspace-header">
        <div>
          <span className="eyebrow">PLAY</span>
          <h2>Online play</h2>
        </div>
        <div className="play-workspace-actions">
          <span className="play-mode-indicator">
            <i className={connected ? 'dot dot-on' : 'dot dot-off'} /> Board mode: <code>{activePlayMode}</code>
          </span>
          <button className="ghost-btn play-close" onClick={() => setPlayMode('analysis')}>
            × <span>Analysis mode</span>
          </button>
        </div>
      </div>

      <div className="play-workspace-body">
        {activeMatch ? (
          <Suspense fallback={<ShellFallback />}>
            <PlayBoardPanel />
          </Suspense>
        ) : (
          <div className="play-board-panel">
            <div className="play-board-side">
              <ChessBoard mode="play" myColor="w" readOnly syncGlobalState={false} />
            </div>
            <aside className="play-board-aside" aria-label="Play lobby">
              <Suspense fallback={<ShellFallback />}>
                <SeekLobby />
              </Suspense>
            </aside>
          </div>
        )}
      </div>
    </section>
  );
}
