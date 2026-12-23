import Icon from './Icon';
import { useEffect, useRef, useState } from 'react';
import * as appConfig from '@/config';
import { createApiClient } from '@/api/client';
import BillingControl from '@/features/billing/BillingControl';
import { useAuth } from '@/features/auth/AuthProvider';
import { useAccount } from '@/features/auth/AccountProvider';
import type { AuthModalTab } from '@/features/auth/AuthModal';
import LoginButton from '@/features/auth/LoginButton';
import LogoutButton from '@/features/auth/LogoutButton';
import { useWorkspaceStore } from '@/state/workspace';
import {
  formatTimeControlLabel,
  getProfileUsername,
  navigateToRoute,
} from '@/features/play/playRouting';
import { isLocalPlayer } from '@/features/play/playIdentity';
import type { PlayChallenge } from '@/types';

const api = createApiClient();

function resolveApiBase(): string {
  const fn = (appConfig as { getApiBaseUrl?: () => string }).getApiBaseUrl;
  if (typeof fn === 'function') {
    const base = fn().replace(/\/+$/, '');
    if (base) return base;
  }
  return '/api';
}

export type HeaderPhase4Section =
  | 'tournaments'
  | 'studies'
  | 'teams'
  | 'simuls'
  | 'broadcasts'
  | 'mod'
  | 'editor'
  | 'inbox';

export interface InboxUnreadSync {
  count: number;
  seq: number;
}

export interface HeaderProps {
  onOpenAuth?: (tab: AuthModalTab) => void;
  puzzlesActive?: boolean;
  onNavigatePuzzles?: () => void;
  onLeavePuzzles?: () => void;
  activePhase4Section?: HeaderPhase4Section | null;
  onNavigatePath?: (path: string) => void;
  inboxUnreadSync?: InboxUnreadSync | null;
  onUnreadChange?: (count: number) => void;
}

/**
 * Header — Lichess-inspired top navigation bar for Chesswiz Play, Puzzles,
 * Tournaments, Studies, Learn (Board Editor / Studies / Analysis / Puzzle Racer),
 * Community (Teams / Simuls / Broadcasts), Inbox DMs, Incoming Challenges,
 * Profiles, Friends, Moderation, Account Auth, and Analysis.
 */
export default function Header({
  onOpenAuth,
  puzzlesActive = false,
  onNavigatePuzzles,
  onLeavePuzzles,
  activePhase4Section = null,
  onNavigatePath,
  inboxUnreadSync = null,
  onUnreadChange,
}: HeaderProps) {
  const { isAuthenticated } = useAuth();
  const account = useAccount();
  const authEnabled = appConfig.isAuthEnabled();
  const billingEnabled = appConfig.isBillingEnabled();
  const activePlayMode = useWorkspaceStore((s) => s.activePlayMode);
  const appRoute = useWorkspaceStore((s) => s.appRoute);
  const activeMatch = useWorkspaceStore((s) => s.activeMatch);
  const incomingChallenges = useWorkspaceStore((s) => s.incomingChallenges);
  const connected = useWorkspaceStore((s) => s.connected);
  const zenMode = useWorkspaceStore((s) => s.zenMode);
  const setZenMode = useWorkspaceStore((s) => s.setZenMode);

  const [challengesOpen, setChallengesOpen] = useState(false);
  const [accountMenuOpen, setAccountMenuOpen] = useState(false);
  const [communityOpen, setCommunityOpen] = useState(false);
  const [learnOpen, setLearnOpen] = useState(false);
  const [challengeBusyId, setChallengeBusyId] = useState<string | null>(null);
  const [inboxUnread, setInboxUnread] = useState(0);

  const challengesRef = useRef<HTMLDivElement>(null);
  const accountMenuRef = useRef<HTMLDivElement>(null);
  const communityRef = useRef<HTMLDivElement>(null);
  const learnRef = useRef<HTMLDivElement>(null);
  const onUnreadChangeRef = useRef(onUnreadChange);
  onUnreadChangeRef.current = onUnreadChange;

  const [theme, setTheme] = useState(() => {
    if (typeof document === 'undefined') return 'dark';
    try {
      const saved = localStorage.getItem('scidb-beta.theme');
      if (saved === 'light' || saved === 'dark') return saved;
    } catch { /* Storage may be disabled. */ }
    return document.body.getAttribute('data-theme') === 'light' ? 'light' : 'dark';
  });

  useEffect(() => {
    document.body.setAttribute('data-theme', theme);
    try {
      localStorage.setItem('scidb-beta.theme', theme);
    } catch { /* Still allow theme switching for this visit. */ }
  }, [theme]);

  // Hydrate pending direct challenges whenever an account user signs in.
  useEffect(() => {
    if (!account.user) {
      return;
    }
    let cancelled = false;
    api
      .listIncomingChallenges()
      .then((res) => {
        if (!cancelled && Array.isArray(res?.challenges)) {
          useWorkspaceStore.getState().setIncomingChallenges(res.challenges);
        }
      })
      .catch(() => {
        // Ignore offline/unavailable errors silently.
      });
    return () => {
      cancelled = true;
    };
  }, [account.user]);

  // Sync unread inbox count from Shell / InboxPage `onUnreadChange`.
  useEffect(() => {
    if (inboxUnreadSync && typeof inboxUnreadSync.count === 'number' && Number.isFinite(inboxUnreadSync.count)) {
      setInboxUnread(Math.max(0, Math.floor(inboxUnreadSync.count)));
    }
  }, [inboxUnreadSync]);

  // Fetch unread Inbox DM count on sign-in / mount, and reset on sign-out.
  const accountUserId = account.user?.id ?? null;
  useEffect(() => {
    if (!accountUserId) {
      setInboxUnread(0);
      return;
    }
    if (typeof fetch !== 'function') return;
    let cancelled = false;
    fetch(`${resolveApiBase()}/inbox/unread-count`, {
      credentials: 'include',
      headers: { Accept: 'application/json' },
    })
      .then((res) => (res.ok ? res.json() : null))
      .then((data: { unread?: unknown } | null) => {
        if (!cancelled && data && typeof data.unread === 'number' && Number.isFinite(data.unread)) {
          const next = Math.max(0, Math.floor(data.unread));
          setInboxUnread(next);
          onUnreadChangeRef.current?.(next);
        }
      })
      .catch(() => {
        // Ignore offline/unavailable errors silently.
      });
    return () => {
      cancelled = true;
    };
  }, [accountUserId]);

  // Update unread Inbox count live on incoming WS `scidb:inbox-message` / `scidb:inbox-unread`.
  useEffect(() => {
    if (!account.user) return;
    const myId = account.user.id;
    const myUsername = account.user.username.toLowerCase();

    const handleInboxMessage = (ev: Event) => {
      const detail = (ev as CustomEvent<Record<string, unknown> | undefined>).detail;
      const msg = (
        detail && typeof detail.message === 'object' && detail.message !== null
          ? detail.message
          : detail
      ) as Record<string, unknown> | undefined;
      const senderId = typeof msg?.senderId === 'string' ? msg.senderId : '';
      const senderUsername = typeof msg?.senderUsername === 'string' ? msg.senderUsername.toLowerCase() : '';
      if (senderId && senderId === myId) return;
      if (!senderId && senderUsername && senderUsername === myUsername) return;
      setInboxUnread((prev) => {
        const next = prev + 1;
        onUnreadChangeRef.current?.(next);
        return next;
      });
    };

    const handleInboxUnread = (ev: Event) => {
      const detail = (ev as CustomEvent<{ unread?: number; count?: number } | undefined>).detail;
      const raw = typeof detail?.unread === 'number' ? detail.unread : detail?.count;
      if (typeof raw === 'number' && Number.isFinite(raw)) {
        const next = Math.max(0, Math.floor(raw));
        setInboxUnread(next);
        onUnreadChangeRef.current?.(next);
      }
    };

    window.addEventListener('scidb:inbox-message', handleInboxMessage);
    window.addEventListener('scidb:inbox-unread', handleInboxUnread);
    return () => {
      window.removeEventListener('scidb:inbox-message', handleInboxMessage);
      window.removeEventListener('scidb:inbox-unread', handleInboxUnread);
    };
  }, [account.user]);

  // Close popovers on outside click or Escape.
  useEffect(() => {
    if (!challengesOpen && !accountMenuOpen && !communityOpen && !learnOpen) return;
    const onPointerDown = (e: MouseEvent) => {
      const target = e.target as Node | null;
      if (challengesOpen && challengesRef.current && target && !challengesRef.current.contains(target)) {
        setChallengesOpen(false);
      }
      if (accountMenuOpen && accountMenuRef.current && target && !accountMenuRef.current.contains(target)) {
        setAccountMenuOpen(false);
      }
      if (communityOpen && communityRef.current && target && !communityRef.current.contains(target)) {
        setCommunityOpen(false);
      }
      if (learnOpen && learnRef.current && target && !learnRef.current.contains(target)) {
        setLearnOpen(false);
      }
    };
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        setChallengesOpen(false);
        setAccountMenuOpen(false);
        setCommunityOpen(false);
        setLearnOpen(false);
      }
    };
    document.addEventListener('mousedown', onPointerDown);
    document.addEventListener('keydown', onKeyDown);
    return () => {
      document.removeEventListener('mousedown', onPointerDown);
      document.removeEventListener('keydown', onKeyDown);
    };
  }, [challengesOpen, accountMenuOpen, communityOpen, learnOpen]);

  const closeAllMenus = () => {
    setChallengesOpen(false);
    setAccountMenuOpen(false);
    setCommunityOpen(false);
    setLearnOpen(false);
  };

  const isPlayingMyGame =
    Boolean(activeMatch) &&
    activeMatch!.status === 'playing' &&
    (isLocalPlayer(activeMatch!.white.id) || isLocalPlayer(activeMatch!.black.id));

  const openAuth = (tab: AuthModalTab) => {
    closeAllMenus();
    if (onOpenAuth) {
      onOpenAuth(tab);
    } else {
      window.dispatchEvent(new CustomEvent('scidb:open-auth', { detail: { tab } }));
    }
  };

  const handleOpenPlay = () => {
    closeAllMenus();
    onLeavePuzzles?.();
    const store = useWorkspaceStore.getState();
    // If temporarily away while in an active game, jump straight back to it.
    if (
      (puzzlesActive ||
        activePhase4Section !== null ||
        appRoute.kind === 'analysis' ||
        appRoute.kind === 'tv' ||
        appRoute.kind === 'players' ||
        appRoute.kind === 'friends' ||
        appRoute.kind === 'profile') &&
      isPlayingMyGame &&
      activeMatch
    ) {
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

  const navigatePhase4Path = (path: string) => {
    closeAllMenus();
    if (onNavigatePath) {
      onNavigatePath(path);
      return;
    }
    if (typeof window !== 'undefined' && window.history) {
      try {
        window.history.pushState({ path }, '', path);
      } catch {
        // Ignore history restrictions in non-HTTP test environments.
      }
    }
    window.dispatchEvent(new CustomEvent('scidb:navigate-path', { detail: { path } }));
  };

  const handleOpenPuzzles = () => {
    closeAllMenus();
    if (onNavigatePuzzles) {
      onNavigatePuzzles();
      return;
    }
    if (typeof window !== 'undefined' && window.history) {
      try {
        window.history.pushState({ puzzlesSubRoute: '' }, '', '/puzzles');
      } catch {
        // Ignore history restrictions in non-HTTP test environments.
      }
    }
    window.dispatchEvent(
      new CustomEvent('scidb:navigate-puzzles', { detail: { subRoute: '' } }),
    );
  };

  const handleAcceptChallenge = async (ch: PlayChallenge) => {
    if (challengeBusyId) return;
    setChallengeBusyId(ch.id);
    const toast = window.ScidbWorkspace?.toast || console.log;
    try {
      const match = await api.acceptChallenge(ch.id);
      const store = useWorkspaceStore.getState();
      store.removeIncomingChallenge(ch.id);
      store.setActiveChallenge(null);
      store.setActiveMatch(match);
      store.setActiveMatchMoves([]);
      setChallengesOpen(false);
      onLeavePuzzles?.();
      navigateToRoute({ kind: 'game', matchId: match.id });
      toast('Challenge accepted — game starting!', 'success');
    } catch (e) {
      toast(`Could not accept challenge: ${e instanceof Error ? e.message : String(e)}`, 'warning');
    } finally {
      setChallengeBusyId(null);
    }
  };

  const handleDeclineChallenge = async (ch: PlayChallenge) => {
    if (challengeBusyId) return;
    setChallengeBusyId(ch.id);
    const toast = window.ScidbWorkspace?.toast || console.log;
    try {
      await api.declineChallenge(ch.id);
      useWorkspaceStore.getState().removeIncomingChallenge(ch.id);
      toast('Challenge declined', 'neutral');
    } catch (e) {
      toast(`Could not decline challenge: ${e instanceof Error ? e.message : String(e)}`, 'warning');
    } finally {
      setChallengeBusyId(null);
    }
  };

  const handleSignOut = async () => {
    setAccountMenuOpen(false);
    const toast = window.ScidbWorkspace?.toast || console.log;
    await account.logout();
    toast('Signed out', 'neutral');
  };

  const noOverlay = !puzzlesActive && activePhase4Section === null;
  const playNavActive =
    noOverlay &&
    activePlayMode === 'play' &&
    (appRoute.kind === 'play' || appRoute.kind === 'game' || appRoute.kind === 'challenge');
  const puzzlesNavActive = puzzlesActive;
  const tournamentsNavActive = !puzzlesActive && activePhase4Section === 'tournaments';
  const studiesNavActive = !puzzlesActive && activePhase4Section === 'studies';
  const learnNavActive = !puzzlesActive && activePhase4Section === 'editor';
  const inboxNavActive = !puzzlesActive && activePhase4Section === 'inbox';
  const communityNavActive =
    !puzzlesActive &&
    (activePhase4Section === 'teams' ||
      activePhase4Section === 'simuls' ||
      activePhase4Section === 'broadcasts');
  const tvNavActive = noOverlay && appRoute.kind === 'tv';
  const playersNavActive = noOverlay && appRoute.kind === 'players';
  const friendsNavActive = noOverlay && appRoute.kind === 'friends';
  const analysisNavActive = noOverlay && activePlayMode === 'analysis';
  const isModUser = Boolean(account.user && (account.user.title || '').toUpperCase() === 'MOD');
  const showZenToggle =
    noOverlay &&
    activePlayMode === 'play' &&
    (appRoute.kind === 'play' || appRoute.kind === 'game' || appRoute.kind === 'tv') &&
    Boolean(activeMatch);
  const showChallengesBell = Boolean(account.user) || incomingChallenges.length > 0;

  return (
    <header id="app-header">
      <button
        type="button"
        className="header-left header-brand-btn"
        onClick={handleOpenPlay}
        title="Calabar Play Lobby"
        aria-label="Calabar Play Lobby"
      >
        <img className="brand-mark" src="/calabar.svg" alt="" width="38" height="38" />
        <h1>Calabar</h1>
      </button>
      <nav className="top-nav" aria-label="Primary navigation">
        <button
          type="button"
          className={`top-nav-item ${playNavActive ? 'active' : ''}`}
          aria-current={playNavActive ? 'page' : undefined}
          title="Play Lobby"
          onClick={handleOpenPlay}
        >
          Play
          {isPlayingMyGame && !playNavActive && <span className="nav-live-pill" aria-label="Active game">●</span>}
        </button>
        <button
          type="button"
          className={`top-nav-item ${puzzlesNavActive ? 'active' : ''}`}
          aria-current={puzzlesNavActive ? 'page' : undefined}
          title="Tactical Puzzles, Daily, Streak, Storm & Racer"
          onClick={handleOpenPuzzles}
        >
          Puzzles
        </button>
        <button
          type="button"
          className={`top-nav-item wide-nav ${tournamentsNavActive ? 'active' : ''}`}
          aria-current={tournamentsNavActive ? 'page' : undefined}
          title="Arena & Swiss Tournaments"
          onClick={() => navigatePhase4Path('/tournaments')}
        >
          Tournaments
        </button>
        <button
          type="button"
          className={`top-nav-item wide-nav ${studiesNavActive ? 'active' : ''}`}
          aria-current={studiesNavActive ? 'page' : undefined}
          title="Collaborative Studies & Annotations"
          onClick={() => navigatePhase4Path('/studies')}
        >
          Studies
        </button>
        <button
          type="button"
          className={`top-nav-item ${tvNavActive ? 'active' : ''}`}
          aria-current={tvNavActive ? 'page' : undefined}
          title="Featured Live Games & TV"
          onClick={() => {
            closeAllMenus();
            onLeavePuzzles?.();
            navigateToRoute({ kind: 'tv' });
          }}
        >
          TV
        </button>
        <button
          type="button"
          className={`top-nav-item wide-nav ${playersNavActive ? 'active' : ''}`}
          aria-current={playersNavActive ? 'page' : undefined}
          title="Leaderboards & Player Search"
          onClick={() => {
            closeAllMenus();
            onLeavePuzzles?.();
            navigateToRoute({ kind: 'players' });
          }}
        >
          Players
        </button>
        {account.user && (
          <button
            type="button"
            className={`top-nav-item wide-nav ${friendsNavActive ? 'active' : ''}`}
            aria-current={friendsNavActive ? 'page' : undefined}
            title="Friends & Following"
            onClick={() => {
              closeAllMenus();
              onLeavePuzzles?.();
              navigateToRoute({ kind: 'friends' });
            }}
          >
            Friends
          </button>
        )}
        <button
          type="button"
          className={`top-nav-item ${analysisNavActive ? 'active' : ''}`}
          aria-current={analysisNavActive ? 'page' : undefined}
          title="Analysis Board, Opening Explorer, Tablebase & Databases"
          onClick={() => {
            closeAllMenus();
            onLeavePuzzles?.();
            navigateToRoute({ kind: 'analysis' });
          }}
        >
          Analysis
        </button>
      </nav>
      <div className="header-dropdowns">
        <div className="header-popover-wrap header-learn-wrap" ref={learnRef}>
          <button
            type="button"
            className={`top-nav-item header-learn-btn ${learnNavActive ? 'active' : ''}`}
            aria-expanded={learnOpen}
            aria-haspopup="menu"
            title="Board Editor, Studies, Analysis & Puzzle Racer"
            onClick={() => {
              setLearnOpen((open) => !open);
              setCommunityOpen(false);
              setChallengesOpen(false);
              setAccountMenuOpen(false);
            }}
          >
            Learn <span aria-hidden="true">▾</span>
          </button>
          {learnOpen && (
            <div className="header-popover learn-menu-popover" role="menu" aria-label="Learn menu">
              <button
                type="button"
                role="menuitem"
                className="header-menu-item"
                onClick={() => navigatePhase4Path('/editor')}
              >
                Board Editor
              </button>
              <button
                type="button"
                role="menuitem"
                className="header-menu-item"
                onClick={() => navigatePhase4Path('/studies')}
              >
                Studies
              </button>
              <button
                type="button"
                role="menuitem"
                className="header-menu-item"
                onClick={() => {
                  closeAllMenus();
                  onLeavePuzzles?.();
                  navigateToRoute({ kind: 'analysis' });
                }}
              >
                Analysis Board
              </button>
              <div className="header-menu-divider" />
              <button
                type="button"
                role="menuitem"
                className="header-menu-item"
                onClick={() => navigatePhase4Path('/puzzles/racer')}
              >
                Puzzle Racer
              </button>
            </div>
          )}
        </div>
        <div className="header-popover-wrap header-community-wrap" ref={communityRef}>
          <button
            type="button"
            className={`top-nav-item header-community-btn ${communityNavActive ? 'active' : ''}`}
            aria-expanded={communityOpen}
            aria-haspopup="menu"
            title="Teams, Simuls & Live Broadcasts"
            onClick={() => {
              setCommunityOpen((open) => !open);
              setLearnOpen(false);
              setChallengesOpen(false);
              setAccountMenuOpen(false);
            }}
          >
            Community <span aria-hidden="true">▾</span>
          </button>
          {communityOpen && (
            <div className="header-popover community-menu-popover" role="menu" aria-label="Community menu">
              <button type="button" role="menuitem" className="header-menu-item narrow-nav"
                onClick={() => navigatePhase4Path('/players')}>Players</button>
              {account.user && (
                <button type="button" role="menuitem" className="header-menu-item narrow-nav"
                  onClick={() => navigatePhase4Path('/friends')}>Friends</button>
              )}
              <button
                type="button"
                role="menuitem"
                className="header-menu-item"
                onClick={() => navigatePhase4Path('/teams')}
              >
                Teams
              </button>
              <button
                type="button"
                role="menuitem"
                className="header-menu-item"
                onClick={() => navigatePhase4Path('/simuls')}
              >
                Simuls
              </button>
              <button
                type="button"
                role="menuitem"
                className="header-menu-item"
                onClick={() => navigatePhase4Path('/broadcasts')}
              >
                Broadcasts
              </button>
              <div className="header-menu-divider" />
              <button
                type="button"
                role="menuitem"
                className="header-menu-item"
                onClick={() => navigatePhase4Path('/studies')}
              >
                Studies
              </button>
              <button
                type="button"
                role="menuitem"
                className="header-menu-item"
                onClick={() => navigatePhase4Path('/tournaments')}
              >
                Tournaments
              </button>
            </div>
          )}
        </div>
      </div>
      <div className="header-right">
        <span className="sync-status" title={connected ? 'Play WebSocket connected' : 'Connecting…'}>
          <i className={connected ? 'sync-on' : 'sync-idle'}></i>{' '}
          {connected ? 'Connected' : 'Connecting…'}
        </span>

        {showChallengesBell && (
          <div className="header-popover-wrap" ref={challengesRef}>
            <button
              type="button"
              className={`btn-icon header-challenges-btn ${incomingChallenges.length > 0 ? 'has-pending' : ''}`}
              aria-label={`Incoming challenges (${incomingChallenges.length})`}
              aria-expanded={challengesOpen}
              aria-haspopup="true"
              title="Incoming Challenges"
              onClick={() => {
                setChallengesOpen((open) => !open);
                setAccountMenuOpen(false);
                setCommunityOpen(false);
                setLearnOpen(false);
              }}
            >
              <span aria-hidden="true">⚔</span>
              {incomingChallenges.length > 0 && (
                <span className="header-badge-count">{incomingChallenges.length}</span>
              )}
            </button>
            {challengesOpen && (
              <div className="header-popover challenges-popover" role="region" aria-label="Incoming challenges">
                <div className="header-popover-head">
                  <strong>Challenges ({incomingChallenges.length})</strong>
                </div>
                {incomingChallenges.length === 0 ? (
                  <p className="header-popover-empty">No incoming challenges right now.</p>
                ) : (
                  <ul className="header-challenges-list">
                    {incomingChallenges.map((ch) => {
                      const handle = getProfileUsername(ch.challenger);
                      const busy = challengeBusyId === ch.id;
                      return (
                        <li key={ch.id} className="header-challenge-item">
                          <div className="header-challenge-info">
                            {handle ? (
                              <button
                                type="button"
                                className="player-profile-link"
                                onClick={() => {
                                  setChallengesOpen(false);
                                  onLeavePuzzles?.();
                                  navigateToRoute({ kind: 'profile', username: handle });
                                }}
                              >
                                @{handle}
                              </button>
                            ) : (
                              <strong>{ch.challenger.name}</strong>
                            )}
                            <small>
                              {formatTimeControlLabel(ch.timeControl)} ·{' '}
                              {ch.variant === 'chess960' ? 'Chess960' : 'Standard'} ·{' '}
                              {ch.rated ? 'Rated' : 'Casual'}
                            </small>
                          </div>
                          <div className="header-challenge-actions">
                            <button
                              type="button"
                              className="primary-btn small-action challenge-accept-btn"
                              disabled={busy}
                              onClick={() => void handleAcceptChallenge(ch)}
                            >
                              Accept
                            </button>
                            <button
                              type="button"
                              className="ghost-btn small-action challenge-decline-btn"
                              disabled={busy}
                              onClick={() => void handleDeclineChallenge(ch)}
                            >
                              Decline
                            </button>
                          </div>
                        </li>
                      );
                    })}
                  </ul>
                )}
              </div>
            )}
          </div>
        )}

        {account.user && (
          <button
            type="button"
            className={`btn-icon header-inbox-btn ${inboxNavActive ? 'active' : ''} ${inboxUnread > 0 ? 'has-unread' : ''}`}
            aria-label={inboxUnread > 0 ? `Inbox (${inboxUnread} unread)` : 'Inbox'}
            aria-current={inboxNavActive ? 'page' : undefined}
            title="Inbox Messages"
            data-testid="header-inbox-btn"
            onClick={() => navigatePhase4Path('/inbox')}
          >
            <span aria-hidden="true">✉</span>
            {inboxUnread > 0 && (
              <span className="header-badge-count header-inbox-badge" data-testid="header-inbox-badge">
                {inboxUnread > 99 ? '99+' : inboxUnread}
              </span>
            )}
          </button>
        )}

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
          <Icon name={theme === 'light' ? 'moon' : 'sun'} />
        </button>

        {billingEnabled && authEnabled && <BillingControl />}

        {account.user ? (
          <div className="header-popover-wrap" ref={accountMenuRef}>
            <button
              type="button"
              className="header-user-btn"
              aria-expanded={accountMenuOpen}
              aria-haspopup="menu"
              onClick={() => {
                setAccountMenuOpen((open) => !open);
                setChallengesOpen(false);
                setCommunityOpen(false);
                setLearnOpen(false);
              }}
            >
              <span className="header-user-dot" aria-hidden="true" />
              <span className="header-user-handle">@{account.user.username}</span>
              <span className="header-user-caret" aria-hidden="true">▾</span>
            </button>
            {accountMenuOpen && (
              <div className="header-popover account-menu-popover" role="menu" aria-label="Account menu">
                <button
                  type="button"
                  role="menuitem"
                  className="header-menu-item"
                  onClick={() => {
                    setAccountMenuOpen(false);
                    onLeavePuzzles?.();
                    navigateToRoute({ kind: 'profile', username: account.user!.username });
                  }}
                >
                  Profile
                </button>
                <button
                  type="button"
                  role="menuitem"
                  className="header-menu-item"
                  onClick={() => navigatePhase4Path('/inbox')}
                >
                  Inbox{inboxUnread > 0 ? ` (${inboxUnread})` : ''}
                </button>
                <button
                  type="button"
                  role="menuitem"
                  className="header-menu-item"
                  onClick={() => {
                    setAccountMenuOpen(false);
                    onLeavePuzzles?.();
                    navigateToRoute({ kind: 'friends' });
                  }}
                >
                  Friends
                </button>
                {isModUser && (
                  <button
                    type="button"
                    role="menuitem"
                    className="header-menu-item"
                    onClick={() => navigatePhase4Path('/mod')}
                  >
                    Moderation
                  </button>
                )}
                <button
                  type="button"
                  role="menuitem"
                  className="header-menu-item"
                  onClick={() => openAuth('settings')}
                >
                  Account Settings
                </button>
                <div className="header-menu-divider" />
                <button
                  type="button"
                  role="menuitem"
                  className="header-menu-item danger"
                  onClick={() => void handleSignOut()}
                >
                  Sign Out
                </button>
              </div>
            )}
          </div>
        ) : authEnabled ? (
          isAuthenticated ? (
            <LogoutButton />
          ) : (
            <LoginButton />
          )
        ) : (
          <>
            <button
              type="button"
              className="ghost-btn header-auth-btn header-signin-btn"
              onClick={() => openAuth('login')}
            >
              Sign In
            </button>
            <button
              type="button"
              className="primary-btn header-auth-btn header-signup-btn"
              onClick={() => openAuth('register')}
            >
              Sign Up
            </button>
          </>
        )}
      </div>
    </header>
  );
}
