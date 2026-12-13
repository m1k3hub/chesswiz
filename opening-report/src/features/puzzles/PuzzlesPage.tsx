import { useCallback, useMemo, useState } from 'react';
import type { PuzzleCurrentUser } from './puzzleApi';
import { PuzzleTrainer } from './PuzzleTrainer';
import { PuzzleStreak } from './PuzzleStreak';
import { PuzzleStorm } from './PuzzleStorm';
import { PuzzleRacer } from './PuzzleRacer';
import { PuzzleDashboard } from './PuzzleDashboard';
import './puzzles.css';

export interface PuzzlesPageProps {
  subRoute: string;
  currentUser: PuzzleCurrentUser | null;
  onNavigate: (path: string) => void;
  onAnalyzeFen: (fen: string) => void;
  onOpenAuth: (mode: 'login' | 'register') => void;
}

type PuzzleNavKey = 'trainer' | 'daily' | 'streak' | 'storm' | 'racer' | 'dashboard';

interface NavTab {
  key: PuzzleNavKey;
  label: string;
  icon: string;
  path: string;
}

const NAV_TABS: readonly NavTab[] = [
  { key: 'trainer', label: 'Puzzles', icon: '🧩', path: '/puzzles' },
  { key: 'daily', label: 'Daily Puzzle', icon: '☀', path: '/puzzles/daily' },
  { key: 'streak', label: 'Puzzle Streak', icon: '🔥', path: '/puzzles/streak' },
  { key: 'storm', label: 'Puzzle Storm', icon: '⚡', path: '/puzzles/storm' },
  { key: 'racer', label: 'Racer', icon: '🏁', path: '/puzzles/racer' },
  { key: 'dashboard', label: 'Dashboard', icon: '📊', path: '/puzzles/dashboard' },
] as const;

function parseSubRoute(raw: string): {
  activeNav: PuzzleNavKey;
  puzzleId?: string;
  raceId?: string;
  queryTheme?: string;
} {
  const [pathPart, queryPart] = (raw || '').split('?');
  const cleaned = pathPart.replace(/^\/+|\/+$/g, '');
  let queryTheme: string | undefined;
  if (queryPart) {
    const params = new URLSearchParams(queryPart);
    const t = params.get('theme');
    if (t) queryTheme = t;
  }

  if (!cleaned) {
    return { activeNav: 'trainer', queryTheme };
  }
  const lower = cleaned.toLowerCase();
  if (lower === 'daily') return { activeNav: 'daily' };
  if (lower === 'streak') return { activeNav: 'streak' };
  if (lower === 'storm') return { activeNav: 'storm' };
  if (lower === 'racer') return { activeNav: 'racer' };
  if (lower.startsWith('racer/')) {
    const rawRaceId = cleaned.slice('racer/'.length);
    let decodedRaceId = rawRaceId;
    try {
      decodedRaceId = decodeURIComponent(rawRaceId);
    } catch {
      decodedRaceId = rawRaceId;
    }
    return { activeNav: 'racer', raceId: decodedRaceId || undefined };
  }
  if (lower === 'dashboard') return { activeNav: 'dashboard' };

  let decoded = cleaned;
  try {
    decoded = decodeURIComponent(cleaned);
  } catch {
    decoded = cleaned;
  }
  return { activeNav: 'trainer', puzzleId: decoded };
}

export function PuzzlesPage({
  subRoute,
  currentUser,
  onNavigate,
  onAnalyzeFen,
  onOpenAuth,
}: PuzzlesPageProps) {
  const parsed = useMemo(() => parseSubRoute(subRoute), [subRoute]);
  const [drillTheme, setDrillTheme] = useState<string>('');

  const handleDrillTheme = useCallback(
    (themeId: string) => {
      setDrillTheme(themeId);
      onNavigate('/puzzles');
    },
    [onNavigate],
  );

  const handleThemeApplied = useCallback(() => {
    setDrillTheme('');
  }, []);

  const initialTheme = drillTheme || parsed.queryTheme || '';

  return (
    <div className="puzzles-page" data-testid="puzzles-page">
      <div className="puzzles-subnav-bar">
        <nav className="puzzles-subnav" aria-label="Puzzles navigation">
          {NAV_TABS.map((tab) => {
            const isActive = parsed.activeNav === tab.key;
            return (
              <button
                key={tab.key}
                type="button"
                className="puzzles-subnav-item"
                aria-current={isActive ? 'page' : undefined}
                onClick={() => onNavigate(tab.path)}
              >
                <span className="puzzles-subnav-icon" aria-hidden="true">
                  {tab.icon}
                </span>
                <span>{tab.label}</span>
              </button>
            );
          })}
        </nav>
      </div>

      <div className="puzzles-shell">
        {parsed.activeNav === 'trainer' && (
          <PuzzleTrainer
            puzzleId={parsed.puzzleId}
            initialTheme={initialTheme}
            onThemeApplied={handleThemeApplied}
            currentUser={currentUser}
            onNavigate={onNavigate}
            onAnalyzeFen={onAnalyzeFen}
            onOpenAuth={onOpenAuth}
          />
        )}

        {parsed.activeNav === 'daily' && (
          <PuzzleTrainer
            daily
            currentUser={currentUser}
            onNavigate={onNavigate}
            onAnalyzeFen={onAnalyzeFen}
            onOpenAuth={onOpenAuth}
          />
        )}

        {parsed.activeNav === 'streak' && (
          <PuzzleStreak
            currentUser={currentUser}
            onNavigate={onNavigate}
            onAnalyzeFen={onAnalyzeFen}
            onOpenAuth={onOpenAuth}
          />
        )}

        {parsed.activeNav === 'storm' && (
          <PuzzleStorm
            currentUser={currentUser}
            onNavigate={onNavigate}
            onAnalyzeFen={onAnalyzeFen}
            onOpenAuth={onOpenAuth}
          />
        )}

        {parsed.activeNav === 'racer' && (
          <PuzzleRacer
            raceId={parsed.raceId}
            currentUser={currentUser}
            onNavigate={onNavigate}
            onAnalyzeFen={onAnalyzeFen}
            onOpenAuth={onOpenAuth}
          />
        )}

        {parsed.activeNav === 'dashboard' && (
          <PuzzleDashboard
            currentUser={currentUser}
            onNavigate={onNavigate}
            onDrillTheme={handleDrillTheme}
            onOpenAuth={onOpenAuth}
          />
        )}
      </div>
    </div>
  );
}

export default PuzzlesPage;
