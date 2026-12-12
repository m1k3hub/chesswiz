import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { getBillingAllowedOrigin } from '@/config';
import { useAuth } from '@/features/auth/AuthProvider';
import { createApiClient } from '@/api/client';
import type { BillingStatus } from '@/types';

const ALLOWED_BILLING_HOSTS = new Set([
  'checkout.stripe.com',
  'billing.stripe.com',
]);

/**
 * Strictly validate a billing provider redirect URL before navigating.
 * Allows only credential-free HTTPS URLs targeting Stripe's hosted checkout /
 * billing portal hosts, the app's own HTTPS origin, or an explicitly configured
 * `VITE_BILLING_ALLOWED_ORIGIN`.
 */
// eslint-disable-next-line react-refresh/only-export-components
export function validateBillingRedirectUrl(raw: unknown, allowedOrigin?: string | null): string {
  if (typeof raw !== 'string' || !raw.trim()) {
    throw new Error('Billing provider returned an invalid URL');
  }
  let parsed: URL;
  try {
    parsed = new URL(raw);
  } catch {
    throw new Error('Billing provider returned a malformed URL');
  }
  if (parsed.protocol !== 'https:' || parsed.username || parsed.password) {
    throw new Error('Billing provider returned an unsafe URL');
  }
  const host = parsed.hostname.toLowerCase();
  const configured = allowedOrigin !== undefined ? allowedOrigin : getBillingAllowedOrigin();
  const isSameHttpsOrigin =
    typeof window !== 'undefined' &&
    window.location.protocol === 'https:' &&
    parsed.origin === window.location.origin;
  const isConfiguredOrigin = !!configured && parsed.origin === configured;

  if (!ALLOWED_BILLING_HOSTS.has(host) && !isSameHttpsOrigin && !isConfiguredOrigin) {
    throw new Error('Billing provider returned an untrusted host');
  }
  return parsed.toString();
}

export interface BillingControlProps {
  /** Override navigation (for tests); defaults to `window.location.assign`. */
  navigate?: (url: string) => void;
}

const defaultNavigate = (url: string) => {
  window.location.assign(url);
};

/** Hosted subscription entry point; no payment details are rendered locally. */
export default function BillingControl({ navigate = defaultNavigate }: BillingControlProps) {
  const { isAuthenticated, isLoading: authLoading, signinRedirect } = useAuth();
  const [status, setStatus] = useState<BillingStatus | null>(null);
  const [statusState, setStatusState] = useState<'idle' | 'loading' | 'ready' | 'error'>('idle');
  const [busy, setBusy] = useState(false);
  const mountedRef = useRef(true);
  const api = useMemo(() => createApiClient(), []);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  useEffect(() => {
    if (!isAuthenticated) {
      setStatus(null);
      setStatusState('idle');
      return;
    }
    let cancelled = false;
    setStatus(null);
    setStatusState('loading');
    api.getBillingStatus()
      .then((value) => {
        if (!cancelled) {
          setStatus(value);
          setStatusState('ready');
        }
      })
      .catch(() => {
        if (!cancelled) {
          setStatus(null);
          setStatusState('error');
        }
      });
    return () => { cancelled = true; };
  }, [isAuthenticated, api]);

  const loadingStatus = authLoading || (isAuthenticated && statusState === 'loading');

  const activate = useCallback(async () => {
    if (busy || loadingStatus) return;
    if (!isAuthenticated) {
      setBusy(true);
      try {
        await signinRedirect();
      } catch (error) {
        window.ScidbWorkspace?.toast?.(
          error instanceof Error ? error.message : 'Sign-in is unavailable',
          'warning',
        );
      } finally {
        if (mountedRef.current) setBusy(false);
      }
      return;
    }

    setBusy(true);
    try {
      let currentStatus = status;
      // If initial status load failed (or was never completed), re-check before
      // deciding portal vs checkout so active subscribers are never sent to duplicate checkout.
      if (statusState !== 'ready' || !currentStatus) {
        currentStatus = await api.getBillingStatus();
        if (mountedRef.current) {
          setStatus(currentStatus);
          setStatusState('ready');
        }
      }
      const response = currentStatus.active
        ? await api.createBillingPortal()
        : await api.createBillingCheckout();
      const safeUrl = validateBillingRedirectUrl(response?.url);
      navigate(safeUrl);
    } catch (error) {
      window.ScidbWorkspace?.toast?.(
        error instanceof Error ? error.message : 'Billing is unavailable',
        'warning',
      );
    } finally {
      if (mountedRef.current) setBusy(false);
    }
  }, [api, busy, isAuthenticated, loadingStatus, navigate, signinRedirect, status, statusState]);

  const disabled = busy || loadingStatus;

  return (
    <button
      className="billing-control"
      disabled={disabled}
      onClick={() => void activate()}
      title="Subscription and billing"
    >
      {disabled ? '…' : status?.active ? 'Manage subscription' : 'Subscribe'}
    </button>
  );
}
