/**
 * workspace.e2e.test.tsx — Vitest + jsdom end-to-end test.
 *
 * Renders the Shell component and verifies that clicking the database rail
 * buttons dispatches the correct custom events. This test does NOT use
 * Playwright — it runs entirely in jsdom via Vitest.
 */

import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act } from 'react';

// Mock the API client so no network calls happen.
vi.mock('@/api/client', () => ({
  createApiClient: () => ({
    listDatabases: vi.fn().mockResolvedValue([
      { id: 'masters', name: 'Master Games', format: 'SCI', games: 100, readOnly: true },
    ]),
    getEngines: vi.fn().mockResolvedValue([]),
    getWorkspace: vi.fn().mockResolvedValue({}),
  }),
}));

import { useEffect } from 'react';

const lifecycle = { boardMounts: 0, boardUnmounts: 0, playMounts: 0, playUnmounts: 0 };
const configMock = { auth: false, billing: false };

// Mock BoardPanel, ReportPanel, and PlayCenter to verify lifecycle preservation.
vi.mock('@/components/BoardPanel', () => ({
  default: function MockBoardPanel() {
    useEffect(() => {
      lifecycle.boardMounts += 1;
      return () => { lifecycle.boardUnmounts += 1; };
    }, []);
    return <div id="board-panel" />;
  },
}));
vi.mock('@/components/ReportPanel', () => ({ default: () => <div id="report-panel" /> }));
vi.mock('@/components/ShellFallback', () => ({ default: () => null }));
vi.mock('@/features/play/PlayCenter', () => ({
  default: function MockPlayCenter() {
    useEffect(() => {
      lifecycle.playMounts += 1;
      return () => { lifecycle.playUnmounts += 1; };
    }, []);
    return <section id="play-center" />;
  },
}));

// Mock the auth provider to avoid OIDC initialization in jsdom.
vi.mock('@/features/auth/AuthProvider', () => ({
  AuthProvider: ({ children }: { children: React.ReactNode }) => children,
  useAuth: () => ({ user: null, isAuthenticated: false, isLoading: false, signinRedirect: async () => {}, signoutRedirect: async () => {}, signinCallback: async () => {} }),
}));

// Mock auth buttons.
vi.mock('@/features/auth/LoginButton', () => ({ default: () => null }));
vi.mock('@/features/auth/LogoutButton', () => ({ default: () => null }));

// Mock config with controllable auth/billing flags.
vi.mock('@/config', () => ({
  isAuthEnabled: () => configMock.auth,
  isBillingEnabled: () => configMock.billing,
  getBillingAllowedOrigin: () => null,
  getOidcConfig: () => null,
}));

// Mock all lazy-loaded modal components so Shell renders without dynamic imports.
vi.mock('@/features/database/DatabaseModal', () => ({ default: () => null }));
vi.mock('@/features/games/GameSwitcherModal', () => ({ default: () => null }));
vi.mock('@/features/search/SearchCenterModal', () => ({ default: () => null }));
vi.mock('@/features/tree/OpeningTreeModal', () => ({ default: () => null }));
vi.mock('@/features/working-sets/WorkingSetsModal', () => ({ default: () => null }));
vi.mock('@/features/indexes/IndexBrowserModal', () => ({ default: () => null }));
vi.mock('@/features/repertoire/RepertoireStudio', () => ({ default: () => null }));
vi.mock('@/features/players/PlayerCenter', () => ({ default: () => null }));
vi.mock('@/features/maintenance/MaintenanceCenter', () => ({ default: () => null }));
vi.mock('@/features/crosstable/CrosstableModal', () => ({ default: () => null }));
vi.mock('@/features/games/GameEditorModal', () => ({ default: () => null }));
vi.mock('@/features/tactics/TacticsModal', () => ({ default: () => null }));
vi.mock('@/features/games/GameViewerModal', () => ({ default: () => null }));
vi.mock('@/features/jobs/JobCenter', () => ({ default: () => null }));

import Shell from '@/components/Shell';
import { installGlobalWorkspaceBridge, useWorkspaceStore } from '@/state/workspace';

// Install the global workspace bridge so DatabaseRail's toast calls work.
installGlobalWorkspaceBridge();

/** Rail button label → expected custom event name. */
const RAIL_EVENT_MAP: Record<string, string> = {
  'My databases': 'scidb:open-database-manager',
  'Search games': 'scidb:open-game-switcher',
  'Search center': 'scidb:open-search-center',
  'Opening explorer': 'scidb:open-opening-tree',
  'Job center': 'scidb:open-job-center',
  'Working sets': 'scidb:open-working-sets',
  'Maintenance': 'scidb:open-maintenance',
  'Crosstable': 'scidb:open-crosstable',
  'Index browser': 'scidb:open-index-browser',
  'Repertoire': 'scidb:open-repertoire-studio',
  'Player center': 'scidb:open-player-center',
};

function findButtonByText(container: HTMLElement, text: string): HTMLButtonElement | null {
  const buttons = container.querySelectorAll('button.rail-item');
  for (const btn of buttons) {
    if (btn.textContent && btn.textContent.includes(text)) {
      return btn as HTMLButtonElement;
    }
  }
  return null;
}

describe('Shell workspace e2e (jsdom)', () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    lifecycle.boardMounts = 0;
    lifecycle.boardUnmounts = 0;
    lifecycle.playMounts = 0;
    lifecycle.playUnmounts = 0;
    configMock.auth = false;
    configMock.billing = false;
    window.history.replaceState({}, '', '/');
    useWorkspaceStore.getState().reset();
    container = document.createElement('div');
    document.body.appendChild(container);
    root = createRoot(container);
  });

  afterEach(() => {
    act(() => {
      root.unmount();
    });
    if (container.parentNode) {
      container.parentNode.removeChild(container);
    }
  });

  /** Render Shell and flush all pending async effects (DatabaseRail API call, etc.). */
  async function renderShell(analysis = false) {
    if (analysis) window.history.replaceState({}, '', '/analysis');
    await act(async () => {
      root.render(<Shell />);
    });
    if (analysis) {
      await act(async () => { await import('@/components/AnalysisWorkspace'); });
    }
    await act(async () => {});
  }

  it('renders the header and main layout', async () => {
    await renderShell(true);

    const header = container.querySelector('#app-header');
    expect(header).toBeTruthy();

    const layout = container.querySelector('#main-layout');
    expect(layout).toBeTruthy();

    const rail = container.querySelector('.side-rail');
    expect(rail).toBeTruthy();
  });

  it('renders all expected rail buttons', async () => {
    await renderShell(true);

    for (const label of Object.keys(RAIL_EVENT_MAP)) {
      const btn = findButtonByText(container, label);
      expect(btn, `Expected rail button "${label}" to be rendered`).toBeTruthy();
    }
  });

  // Test each rail button individually to keep tests focused.
  for (const [label, expectedEvent] of Object.entries(RAIL_EVENT_MAP)) {
    it(`clicking "${label}" dispatches ${expectedEvent}`, async () => {
      let received = false;
      const handler = () => { received = true; };
      window.addEventListener(expectedEvent, handler);

      await renderShell(true);

      const btn = findButtonByText(container, label);
      expect(btn).toBeTruthy();

      act(() => {
        btn!.click();
      });

      expect(received, `Expected ${expectedEvent} to fire when clicking "${label}"`).toBe(true);
      window.removeEventListener(expectedEvent, handler);
    });
  }

  it('clicking "Reports" does not dispatch a custom event (toast only)', async () => {
    const events = ['scidb:open-database-manager', 'scidb:open-game-switcher'];
    const seen: string[] = [];
    const handlers = events.map((evt) => {
      const h = () => { seen.push(evt); };
      window.addEventListener(evt, h);
      return { evt, h };
    });

    await renderShell(true);

    const btn = findButtonByText(container, 'Reports');
    expect(btn).toBeTruthy();

    act(() => {
      btn!.click();
    });

    expect(seen.length).toBe(0);
    handlers.forEach(({ evt, h }) => window.removeEventListener(evt, h));
  });

  it('defaults to Play Lobby at / and preserves BoardPanel and PlayCenter mounts across Play <-> TV <-> Analysis toggles', async () => {
    await renderShell();
    expect(container.querySelector('#main-layout.play-mode')).toBeTruthy();
    expect(lifecycle.boardMounts).toBe(0);
    expect(container.querySelector('.side-rail')).toBeNull();
    expect(lifecycle.playMounts).toBe(1);

    const playBtn = Array.from(container.querySelectorAll('.top-nav-item')).find((b) => b.textContent?.trim() === 'Play') as HTMLButtonElement;
    const tvBtn = Array.from(container.querySelectorAll('.top-nav-item')).find((b) => b.textContent?.trim() === 'TV') as HTMLButtonElement;
    const analysisBtn = Array.from(container.querySelectorAll('.top-nav-item')).find((b) => b.textContent?.trim() === 'Analysis') as HTMLButtonElement;
    expect(playBtn).toBeTruthy();
    expect(tvBtn).toBeTruthy();
    expect(analysisBtn).toBeTruthy();

    await act(async () => { analysisBtn.click(); });
    await act(async () => {});
    expect(window.location.pathname).toBe('/analysis');
    expect(lifecycle.boardMounts).toBe(1);
    expect(container.querySelector('#main-layout.play-mode')).toBeNull();
    expect(lifecycle.boardUnmounts).toBe(0);
    expect(lifecycle.playUnmounts).toBe(0);

    await act(async () => { tvBtn.click(); });
    await act(async () => {});
    expect(window.location.pathname).toBe('/tv');
    expect(useWorkspaceStore.getState().appRoute).toEqual({ kind: 'tv' });
    expect(container.querySelector('#main-layout.play-mode')).toBeTruthy();

    await act(async () => { playBtn.click(); });
    await act(async () => {});
    expect(window.location.pathname).toBe('/');
    expect(useWorkspaceStore.getState().appRoute).toEqual({ kind: 'play' });
    expect(lifecycle.boardUnmounts).toBe(0);
    expect(lifecycle.playUnmounts).toBe(0);
  });

  it('respects direct SPA paths /analysis, /challenge/:id, and /game/:id on mount and popstate', async () => {
    window.history.replaceState({}, '', '/analysis');
    await renderShell();
    expect(container.querySelector('#main-layout.play-mode')).toBeNull();
    expect(useWorkspaceStore.getState().appRoute).toEqual({ kind: 'analysis' });

    window.history.pushState({}, '', '/challenge/ch-abc');
    await act(async () => { window.dispatchEvent(new PopStateEvent('popstate')); });
    expect(useWorkspaceStore.getState().appRoute).toEqual({ kind: 'challenge', challengeId: 'ch-abc' });
    expect(container.querySelector('#main-layout.play-mode')).toBeTruthy();

    window.history.pushState({}, '', '/game/match-42');
    await act(async () => { window.dispatchEvent(new PopStateEvent('popstate')); });
    expect(useWorkspaceStore.getState().appRoute).toEqual({ kind: 'game', matchId: 'match-42' });
  });

  it('hides BillingControl when billing is enabled without auth enabled and displays Calabar guest controls', async () => {
    configMock.billing = true;
    configMock.auth = false;
    await renderShell();
    expect(container.querySelector('.billing-control')).toBeNull();
    expect(container.querySelector('#app-header h1')?.textContent).toContain('Calabar');
    expect(container.querySelector('.header-signup-btn')?.textContent).toBe('Sign Up');
  });
});