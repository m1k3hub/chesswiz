import { useEffect, useRef, useState } from 'react';
import { useAccount } from './AccountProvider';
import { getPlayGuestToken } from '@/features/play/playIdentity';
import type { AccountUser } from '@/types';

export type AuthModalTab = 'login' | 'register' | 'settings';
type SettingsSubTab = 'profile' | 'password';

export interface AuthModalProps {
  open: boolean;
  initialTab?: AuthModalTab;
  onClose: () => void;
  onSuccess?: (user: AccountUser) => void;
}

const USERNAME_RE = /^[A-Za-z][A-Za-z0-9_-]{2,23}$/;

/**
 * AuthModal — First-party Sign In / Create Account dialog, plus Account Settings
 * (profile bio/country/displayName) and Change Password when signed in.
 *
 * Uses native `<dialog>` with `showModal()`, `closedby="any"` + pointer-outside
 * light-dismiss fallback, and graceful jsdom support.
 */
export default function AuthModal({
  open,
  initialTab = 'login',
  onClose,
  onSuccess,
}: AuthModalProps) {
  const dialogRef = useRef<HTMLDialogElement>(null);
  const pressedOutsideRef = useRef(false);
  const account = useAccount();
  const toast = window.ScidbWorkspace?.toast || console.log;

  const isSignedIn = Boolean(account.user);
  const [tab, setTab] = useState<'login' | 'register'>(
    initialTab === 'register' ? 'register' : 'login',
  );
  const [settingsTab, setSettingsTab] = useState<SettingsSubTab>('profile');

  // Login form state
  const [loginUsername, setLoginUsername] = useState('');
  const [loginPassword, setLoginPassword] = useState('');

  // Register form state
  const [regUsername, setRegUsername] = useState('');
  const [regPassword, setRegPassword] = useState('');
  const [regEmail, setRegEmail] = useState('');
  const [hasGuestToken, setHasGuestToken] = useState(false);
  const [upgradeGuest, setUpgradeGuest] = useState(true);

  // Settings form state
  const [displayName, setDisplayName] = useState('');
  const [country, setCountry] = useState('');
  const [bio, setBio] = useState('');

  // Change password state
  const [currentPassword, setCurrentPassword] = useState('');
  const [newPassword, setNewPassword] = useState('');
  const [confirmPassword, setConfirmPassword] = useState('');

  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);

  const accountUserId = account.user?.id ?? null;
  const accountUserRef = useRef(account.user);
  accountUserRef.current = account.user;

  useEffect(() => {
    if (!open) return;
    setError(null);
    setNotice(null);
    const curUser = accountUserRef.current;
    if (!curUser) {
      setTab(initialTab === 'register' ? 'register' : 'login');
      const guestPresent = Boolean(getPlayGuestToken());
      setHasGuestToken(guestPresent);
      setUpgradeGuest(guestPresent);
    } else {
      setSettingsTab('profile');
      setDisplayName(curUser.displayName || curUser.username);
      setCountry(curUser.country || '');
      setBio(curUser.bio || '');
      setCurrentPassword('');
      setNewPassword('');
      setConfirmPassword('');
    }
  }, [open, initialTab, accountUserId]);

  useEffect(() => {
    const dialog = dialogRef.current;
    if (!dialog || !open) return;
    dialog.setAttribute('closedby', 'any');
    if (typeof dialog.showModal === 'function') {
      if (!dialog.open) dialog.showModal();
    } else {
      dialog.setAttribute('open', '');
    }
    const handleCancel = (ev: Event) => {
      ev.preventDefault();
      onClose();
    };
    dialog.addEventListener('cancel', handleCancel);
    return () => {
      dialog.removeEventListener('cancel', handleCancel);
      if (typeof dialog.close === 'function' && dialog.open) {
        dialog.close();
      } else {
        dialog.removeAttribute('open');
      }
    };
  }, [open, onClose]);

  if (!open) return null;

  const isOutside = (e: React.PointerEvent<HTMLDialogElement>): boolean => {
    const dialog = dialogRef.current;
    if (!dialog) return false;
    const rect = dialog.getBoundingClientRect();
    if (rect.width === 0 && rect.height === 0) return false;
    return (
      e.clientX < rect.left ||
      e.clientX > rect.right ||
      e.clientY < rect.top ||
      e.clientY > rect.bottom
    );
  };

  const handleLogin = async (e: React.FormEvent) => {
    e.preventDefault();
    if (busy) return;
    const trimmed = loginUsername.trim();
    if (!trimmed || !loginPassword) {
      setError('Enter both username and password.');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const signedIn = await account.login(trimmed, loginPassword);
      setLoginPassword('');
      toast(`Signed in as @${signedIn.username}`, 'success');
      onSuccess?.(signedIn);
      onClose();
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(false);
    }
  };

  const handleRegister = async (e: React.FormEvent) => {
    e.preventDefault();
    if (busy) return;
    const trimmed = regUsername.trim();
    if (!USERNAME_RE.test(trimmed)) {
      setError('Username must be 3–24 characters, start with a letter, and use only letters, numbers, _ or -.');
      return;
    }
    if (regPassword.length < 8) {
      setError('Password must be at least 8 characters.');
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const created = await account.register(
        trimmed,
        regPassword,
        regEmail.trim() || undefined,
        hasGuestToken ? upgradeGuest : false,
      );
      setRegPassword('');
      toast(`Welcome to Chesswiz, @${created.username}!`, 'success');
      onSuccess?.(created);
      onClose();
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(false);
    }
  };

  const handleSaveProfile = async (e: React.FormEvent) => {
    e.preventDefault();
    if (busy) return;
    if (bio.length > 400) {
      setError('Bio must be 400 characters or fewer.');
      return;
    }
    setBusy(true);
    setError(null);
    setNotice(null);
    try {
      await account.updateProfile({
        displayName: displayName.trim() || account.user?.username || '',
        country: country.trim() || null,
        bio: bio.trim(),
      });
      setNotice('Profile saved.');
      toast('Profile updated', 'success');
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(false);
    }
  };

  const handleChangePassword = async (e: React.FormEvent) => {
    e.preventDefault();
    if (busy) return;
    if (!currentPassword) {
      setError('Enter your current password.');
      return;
    }
    if (newPassword.length < 8) {
      setError('New password must be at least 8 characters.');
      return;
    }
    if (newPassword !== confirmPassword) {
      setError('New password and confirmation do not match.');
      return;
    }
    setBusy(true);
    setError(null);
    setNotice(null);
    try {
      await account.changePassword(currentPassword, newPassword);
      setCurrentPassword('');
      setNewPassword('');
      setConfirmPassword('');
      setNotice('Password updated. Other sessions were signed out.');
      toast('Password updated', 'success');
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(false);
    }
  };

  const handleLogout = async () => {
    if (busy) return;
    setBusy(true);
    try {
      await account.logout();
      toast('Signed out', 'neutral');
      onClose();
    } finally {
      setBusy(false);
    }
  };

  return (
    <dialog
      ref={dialogRef}
      className="play-dialog auth-dialog"
      aria-labelledby="auth-dialog-title"
      onPointerDown={(e) => {
        pressedOutsideRef.current = isOutside(e);
      }}
      onPointerUp={(e) => {
        if (pressedOutsideRef.current && isOutside(e)) {
          onClose();
        }
        pressedOutsideRef.current = false;
      }}
    >
      <div className="play-dialog-inner">
        <div className="play-dialog-header">
          <h1 id="auth-dialog-title">
            {isSignedIn
              ? `Account · @${account.user?.username}`
              : tab === 'login'
                ? 'Sign in to Chesswiz'
                : 'Create a Chesswiz account'}
          </h1>
          <button
            type="button"
            className="modal-close"
            aria-label="Close dialog"
            onClick={onClose}
          >
            ✕
          </button>
        </div>

        {!isSignedIn ? (
          <>
            <div className="play-dialog-mode-tabs" role="tablist">
              <button
                type="button"
                role="tab"
                aria-selected={tab === 'login'}
                className={`play-dialog-tab ${tab === 'login' ? 'active' : ''}`}
                onClick={() => {
                  setTab('login');
                  setError(null);
                }}
              >
                Sign In
              </button>
              <button
                type="button"
                role="tab"
                aria-selected={tab === 'register'}
                className={`play-dialog-tab ${tab === 'register' ? 'active' : ''}`}
                onClick={() => {
                  setTab('register');
                  setError(null);
                }}
              >
                Create Account
              </button>
            </div>

            {tab === 'login' ? (
              <form className="play-dialog-form auth-form" onSubmit={(e) => void handleLogin(e)}>
                <div className="play-field">
                  <label htmlFor="auth-login-username">Username</label>
                  <input
                    id="auth-login-username"
                    type="text"
                    className="auth-input"
                    autoComplete="username"
                    value={loginUsername}
                    onChange={(e) => setLoginUsername(e.target.value)}
                    placeholder="Your username"
                    autoFocus
                    required
                  />
                </div>
                <div className="play-field">
                  <label htmlFor="auth-login-password">Password</label>
                  <input
                    id="auth-login-password"
                    type="password"
                    className="auth-input"
                    autoComplete="current-password"
                    value={loginPassword}
                    onChange={(e) => setLoginPassword(e.target.value)}
                    placeholder="••••••••"
                    required
                  />
                </div>

                {error && (
                  <div className="play-inline-error" role="alert">
                    {error}
                  </div>
                )}

                <div className="play-dialog-footer">
                  <button type="button" className="ghost-btn" onClick={onClose}>
                    Cancel
                  </button>
                  <button type="submit" className="primary-btn auth-submit-btn" disabled={busy}>
                    {busy ? 'Signing in…' : 'Sign In'}
                  </button>
                </div>
              </form>
            ) : (
              <form className="play-dialog-form auth-form" onSubmit={(e) => void handleRegister(e)}>
                <div className="play-field">
                  <label htmlFor="auth-reg-username">Username</label>
                  <input
                    id="auth-reg-username"
                    type="text"
                    className="auth-input"
                    autoComplete="username"
                    value={regUsername}
                    onChange={(e) => setRegUsername(e.target.value)}
                    placeholder="e.g. knight_rider"
                    minLength={3}
                    maxLength={24}
                    autoFocus
                    required
                  />
                  <small className="auth-field-hint">
                    3–24 chars, starts with a letter, letters / numbers / _ / -
                  </small>
                </div>

                <div className="play-field">
                  <label htmlFor="auth-reg-password">Password</label>
                  <input
                    id="auth-reg-password"
                    type="password"
                    className="auth-input"
                    autoComplete="new-password"
                    value={regPassword}
                    onChange={(e) => setRegPassword(e.target.value)}
                    placeholder="At least 8 characters"
                    minLength={8}
                    maxLength={128}
                    required
                  />
                  <small className="auth-field-hint">Minimum 8 characters</small>
                </div>

                <div className="play-field">
                  <label htmlFor="auth-reg-email">Email (optional)</label>
                  <input
                    id="auth-reg-email"
                    type="email"
                    className="auth-input"
                    autoComplete="email"
                    value={regEmail}
                    onChange={(e) => setRegEmail(e.target.value)}
                    placeholder="you@example.com"
                  />
                </div>

                {hasGuestToken && (
                  <label className="auth-checkbox-row" htmlFor="auth-upgrade-guest">
                    <input
                      id="auth-upgrade-guest"
                      type="checkbox"
                      checked={upgradeGuest}
                      onChange={(e) => setUpgradeGuest(e.target.checked)}
                    />
                    <span>Keep my guest games</span>
                  </label>
                )}

                {error && (
                  <div className="play-inline-error" role="alert">
                    {error}
                  </div>
                )}

                <div className="play-dialog-footer">
                  <button type="button" className="ghost-btn" onClick={onClose}>
                    Cancel
                  </button>
                  <button type="submit" className="primary-btn auth-submit-btn" disabled={busy}>
                    {busy ? 'Creating…' : 'Create Account'}
                  </button>
                </div>
              </form>
            )}
          </>
        ) : (
          <>
            <div className="play-dialog-mode-tabs" role="tablist">
              <button
                type="button"
                role="tab"
                aria-selected={settingsTab === 'profile'}
                className={`play-dialog-tab ${settingsTab === 'profile' ? 'active' : ''}`}
                onClick={() => {
                  setSettingsTab('profile');
                  setError(null);
                  setNotice(null);
                }}
              >
                Account Settings
              </button>
              <button
                type="button"
                role="tab"
                aria-selected={settingsTab === 'password'}
                className={`play-dialog-tab ${settingsTab === 'password' ? 'active' : ''}`}
                onClick={() => {
                  setSettingsTab('password');
                  setError(null);
                  setNotice(null);
                }}
              >
                Change Password
              </button>
            </div>

            {settingsTab === 'profile' ? (
              <form className="play-dialog-form auth-form" onSubmit={(e) => void handleSaveProfile(e)}>
                <div className="play-field">
                  <label htmlFor="auth-settings-display">Display name</label>
                  <input
                    id="auth-settings-display"
                    type="text"
                    className="auth-input"
                    value={displayName}
                    onChange={(e) => setDisplayName(e.target.value)}
                    maxLength={40}
                  />
                </div>
                <div className="play-field">
                  <label htmlFor="auth-settings-country">Country (optional)</label>
                  <input
                    id="auth-settings-country"
                    type="text"
                    className="auth-input"
                    value={country}
                    onChange={(e) => setCountry(e.target.value)}
                    placeholder="e.g. US, NO, IN"
                    maxLength={64}
                  />
                </div>
                <div className="play-field">
                  <label htmlFor="auth-settings-bio">
                    Bio <small>({bio.length}/400)</small>
                  </label>
                  <textarea
                    id="auth-settings-bio"
                    className="auth-textarea"
                    rows={3}
                    maxLength={400}
                    value={bio}
                    onChange={(e) => setBio(e.target.value)}
                    placeholder="Tell other players about your chess style…"
                  />
                </div>

                {error && (
                  <div className="play-inline-error" role="alert">
                    {error}
                  </div>
                )}
                {notice && (
                  <div className="auth-inline-notice" role="status">
                    {notice}
                  </div>
                )}

                <div className="play-dialog-footer auth-settings-footer">
                  <button
                    type="button"
                    className="ghost-btn"
                    onClick={() => void handleLogout()}
                    disabled={busy}
                  >
                    Sign Out
                  </button>
                  <div className="auth-footer-right">
                    <button type="button" className="ghost-btn" onClick={onClose}>
                      Close
                    </button>
                    <button type="submit" className="primary-btn" disabled={busy}>
                      {busy ? 'Saving…' : 'Save Settings'}
                    </button>
                  </div>
                </div>
              </form>
            ) : (
              <form className="play-dialog-form auth-form" onSubmit={(e) => void handleChangePassword(e)}>
                <div className="play-field">
                  <label htmlFor="auth-cur-pw">Current password</label>
                  <input
                    id="auth-cur-pw"
                    type="password"
                    className="auth-input"
                    autoComplete="current-password"
                    value={currentPassword}
                    onChange={(e) => setCurrentPassword(e.target.value)}
                    required
                  />
                </div>
                <div className="play-field">
                  <label htmlFor="auth-new-pw">New password</label>
                  <input
                    id="auth-new-pw"
                    type="password"
                    className="auth-input"
                    autoComplete="new-password"
                    value={newPassword}
                    onChange={(e) => setNewPassword(e.target.value)}
                    minLength={8}
                    maxLength={128}
                    required
                  />
                  <small className="auth-field-hint">Minimum 8 characters</small>
                </div>
                <div className="play-field">
                  <label htmlFor="auth-confirm-pw">Confirm new password</label>
                  <input
                    id="auth-confirm-pw"
                    type="password"
                    className="auth-input"
                    autoComplete="new-password"
                    value={confirmPassword}
                    onChange={(e) => setConfirmPassword(e.target.value)}
                    minLength={8}
                    maxLength={128}
                    required
                  />
                </div>

                {error && (
                  <div className="play-inline-error" role="alert">
                    {error}
                  </div>
                )}
                {notice && (
                  <div className="auth-inline-notice" role="status">
                    {notice}
                  </div>
                )}

                <div className="play-dialog-footer">
                  <button type="button" className="ghost-btn" onClick={onClose}>
                    Close
                  </button>
                  <button type="submit" className="primary-btn" disabled={busy}>
                    {busy ? 'Updating…' : 'Change Password'}
                  </button>
                </div>
              </form>
            )}
          </>
        )}
      </div>
    </dialog>
  );
}
