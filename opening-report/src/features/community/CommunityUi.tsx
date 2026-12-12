/**
 * CommunityUi — small shared presentational building blocks for the Phase 4
 * Community & Tools pages (modal dialog, page shell, status banners, user links).
 */

import { useEffect, useId, useRef, type ReactNode } from 'react';
import './community.css';

export function CommunityModal({
  title,
  onClose,
  children,
  footer,
  testId,
}: {
  title: string;
  onClose: () => void;
  children: ReactNode;
  footer?: ReactNode;
  testId?: string;
}) {
  const headingId = useId();
  const dialogRef = useRef<HTMLDivElement>(null);
  const onCloseRef = useRef(onClose);
  onCloseRef.current = onClose;

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.stopPropagation();
        onCloseRef.current();
      }
    };
    document.addEventListener('keydown', onKey);
    const first = dialogRef.current?.querySelector<HTMLElement>('input, textarea, select, button');
    first?.focus();
    return () => document.removeEventListener('keydown', onKey);
  }, []);

  return (
    <div
      className="cm-modal-backdrop"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        ref={dialogRef}
        className="cm-modal"
        role="dialog"
        aria-modal="true"
        aria-labelledby={headingId}
        data-testid={testId}
      >
        <div className="cm-modal-head">
          <h2 id={headingId}>{title}</h2>
          <button type="button" className="cm-icon-btn" aria-label="Close dialog" onClick={onClose}>
            ×
          </button>
        </div>
        <div className="cm-modal-body">{children}</div>
        {footer && <div className="cm-modal-foot">{footer}</div>}
      </div>
    </div>
  );
}

export function CommunityPage({
  title,
  subtitle,
  actions,
  children,
  testId,
  wide,
}: {
  title: ReactNode;
  subtitle?: ReactNode;
  actions?: ReactNode;
  children: ReactNode;
  testId?: string;
  wide?: boolean;
}) {
  return (
    <div className="cm-page" data-testid={testId}>
      <div className={`cm-page-inner ${wide ? 'cm-wide' : ''}`}>
        <div className="cm-page-head">
          <div className="cm-page-titles">
            <h1 className="cm-page-title">{title}</h1>
            {subtitle && <p className="cm-page-subtitle">{subtitle}</p>}
          </div>
          {actions && <div className="cm-page-actions">{actions}</div>}
        </div>
        {children}
      </div>
    </div>
  );
}

export function CommunityError({ message, onRetry }: { message: string | null; onRetry?: () => void }) {
  if (!message) return null;
  return (
    <div className="cm-banner cm-banner-error" role="alert">
      <span>{message}</span>
      {onRetry && (
        <button type="button" className="ghost-btn small-action" onClick={onRetry}>
          Retry
        </button>
      )}
    </div>
  );
}

export function CommunityNotice({ message }: { message: string | null }) {
  if (!message) return null;
  return (
    <div className="cm-banner cm-banner-ok" role="status">
      {message}
    </div>
  );
}

export function CommunityLoading({ label = 'Loading…' }: { label?: string }) {
  return (
    <div className="cm-loading" role="status" aria-live="polite">
      {label}
    </div>
  );
}

export function UserLink({ username, onNavigate }: { username: string; onNavigate: (path: string) => void }) {
  if (!username) return <span className="cm-muted">?</span>;
  return (
    <a
      href={`/@/${encodeURIComponent(username)}`}
      className="cm-user-link player-profile-link"
      onClick={(e) => {
        e.preventDefault();
        onNavigate(`/@/${encodeURIComponent(username)}`);
      }}
    >
      @{username}
    </a>
  );
}

/** In-app link that routes through `onNavigate` while keeping a real href for a11y / new-tab. */
export function RouteLink({
  to,
  onNavigate,
  children,
  className,
}: {
  to: string;
  onNavigate: (path: string) => void;
  children: ReactNode;
  className?: string;
}) {
  return (
    <a
      href={to}
      className={className}
      onClick={(e) => {
        if (e.metaKey || e.ctrlKey || e.shiftKey || e.button !== 0) return;
        e.preventDefault();
        onNavigate(to);
      }}
    >
      {children}
    </a>
  );
}

export function SignInPrompt({ what, onOpenAuth }: { what: string; onOpenAuth: (tab: 'login' | 'register') => void }) {
  return (
    <div className="cm-banner cm-banner-info">
      <span>Sign in to {what}.</span>
      <button type="button" className="primary-btn small-action" onClick={() => onOpenAuth('login')}>
        Sign In
      </button>
    </div>
  );
}
