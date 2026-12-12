import { useEffect, useState } from 'react';
import { isAuthEnabled, isBillingEnabled } from '@/config';
import BillingControl from '@/features/billing/BillingControl';
import { useAuth } from '@/features/auth/AuthProvider';
import LoginButton from '@/features/auth/LoginButton';
import LogoutButton from '@/features/auth/LogoutButton';
import { useWorkspaceStore } from '@/state/workspace';

/**
 * Header — top navigation bar for the scidb-beta workspace.
 */
export default function Header() {
  const { isAuthenticated } = useAuth();
  const authEnabled = isAuthEnabled();
  const billingEnabled = isBillingEnabled();
  const activePlayMode = useWorkspaceStore((s) => s.activePlayMode);
  const setPlayMode = useWorkspaceStore((s) => s.setPlayMode);
  const [theme, setTheme] = useState(() => {
    if (typeof document === 'undefined') return 'dark';
    return document.body.getAttribute('data-theme') === 'light' ? 'light' : 'dark';
  });

  useEffect(() => {
    document.body.setAttribute('data-theme', theme);
    localStorage.setItem('scidb-beta.theme', theme);
  }, [theme]);

  useEffect(() => {
    const saved = localStorage.getItem('scidb-beta.theme');
    if (saved === 'light' || saved === 'dark') {
      setTheme(saved);
    }
  }, []);

  return (
    <header id="app-header">
      <div className="header-left">
        <span className="brand-mark">♞</span>
        <div>
          <h1>
            Chesswiz<span> Play</span>
          </h1>
          <small>online chess &amp; analysis</small>
        </div>
      </div>
      <nav className="top-nav" aria-label="Primary navigation">
        <button
          className={`top-nav-item ${activePlayMode !== 'play' ? 'active' : ''}`}
          onClick={() => setPlayMode('analysis')}
        >
          Workspace
        </button>
        <button className="top-nav-item top-nav-secondary">Databases</button>
        <button className="top-nav-item top-nav-secondary">Reports</button>
        <button
          className={`top-nav-item ${activePlayMode === 'play' ? 'active' : ''}`}
          title="Online play"
          onClick={() => window.dispatchEvent(new CustomEvent('scidb:open-play'))}
        >
          Play
        </button>
      </nav>
      <div className="header-right">
        <span className="sync-status">
          <i></i> {authEnabled ? 'Online workspace' : 'Public beta'}
        </span>
        <button
          id="theme-toggle"
          className="btn-icon"
          title="Toggle dark/light"
          onClick={() => setTheme((t) => (t === 'light' ? 'dark' : 'light'))}
        >
          {theme === 'light' ? '☀️' : '☾'}
        </button>
        {billingEnabled && authEnabled && <BillingControl />}
        {authEnabled ? (
          isAuthenticated ? (
            <LogoutButton />
          ) : (
            <LoginButton />
          )
        ) : (
          <span
            className="beta-badge"
            title="Free public beta — play casual games and analyze without an account"
          >
            Guest beta
          </span>
        )}
      </div>
    </header>
  );
}
