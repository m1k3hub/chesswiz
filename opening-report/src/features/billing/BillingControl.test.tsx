import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { act, createElement } from 'react';
import { createRoot, type Root } from 'react-dom/client';

const api = {
  getBillingStatus: vi.fn(),
  createBillingCheckout: vi.fn(),
  createBillingPortal: vi.fn(),
};
const auth = {
  isAuthenticated: true,
  isLoading: false,
  signinRedirect: vi.fn(),
};

vi.mock('@/api/client', () => ({ createApiClient: () => api }));
vi.mock('@/features/auth/AuthProvider', () => ({ useAuth: () => auth }));

import BillingControl, { validateBillingRedirectUrl } from './BillingControl';

describe('BillingControl', () => {
  let root: Root;
  let container: HTMLDivElement;
  let navigate: ReturnType<typeof vi.fn>;
  let toast: ReturnType<typeof vi.fn>;

  beforeEach(() => {
    vi.clearAllMocks();
    auth.isAuthenticated = true;
    auth.isLoading = false;
    auth.signinRedirect.mockResolvedValue(undefined);
    api.getBillingStatus.mockResolvedValue({ active: false, status: 'none', plan: 'monthly', currentPeriodEnd: 0, cancelAtPeriodEnd: false });
    api.createBillingCheckout.mockResolvedValue({ url: 'https://checkout.stripe.com/c/pay/cs_test_123' });
    api.createBillingPortal.mockResolvedValue({ url: 'https://billing.stripe.com/p/session/bps_test_123' });
    navigate = vi.fn();
    toast = vi.fn();
    (window as unknown as { ScidbWorkspace?: { toast: typeof toast } }).ScidbWorkspace = { toast };
    container = document.createElement('div');
    document.body.appendChild(container);
    root = createRoot(container);
  });

  afterEach(() => {
    act(() => { root.unmount(); });
    container.remove();
    delete (window as unknown as { ScidbWorkspace?: unknown }).ScidbWorkspace;
    vi.restoreAllMocks();
  });

  it('uses hosted checkout and navigates via assign for an inactive authenticated user', async () => {
    await act(async () => { root.render(createElement(BillingControl, { navigate })); });
    await act(async () => {});
    const button = container.querySelector('button') as HTMLButtonElement;
    expect(button.textContent).toBe('Subscribe');
    await act(async () => { button.click(); });
    expect(api.createBillingCheckout).toHaveBeenCalledOnce();
    expect(api.createBillingPortal).not.toHaveBeenCalled();
    expect(navigate).toHaveBeenCalledWith('https://checkout.stripe.com/c/pay/cs_test_123');
  });

  it('uses the portal for an active subscriber', async () => {
    api.getBillingStatus.mockResolvedValue({ active: true, status: 'active', plan: 'monthly', currentPeriodEnd: 9999999999, cancelAtPeriodEnd: false });
    await act(async () => { root.render(createElement(BillingControl, { navigate })); });
    await act(async () => {});
    const button = container.querySelector('button') as HTMLButtonElement;
    expect(button.textContent).toBe('Manage subscription');
    await act(async () => { button.click(); });
    expect(api.createBillingPortal).toHaveBeenCalledOnce();
    expect(navigate).toHaveBeenCalledWith('https://billing.stripe.com/p/session/bps_test_123');
  });

  it('keeps button disabled while billing status is loading so active users cannot misroute to checkout', async () => {
    let resolveStatus!: (v: unknown) => void;
    api.getBillingStatus.mockReturnValue(new Promise((r) => { resolveStatus = r; }));
    await act(async () => { root.render(createElement(BillingControl, { navigate })); });
    const button = container.querySelector('button') as HTMLButtonElement;
    expect(button.disabled).toBe(true);
    await act(async () => { button.click(); });
    expect(api.createBillingCheckout).not.toHaveBeenCalled();

    await act(async () => {
      resolveStatus({ active: true, status: 'active', plan: 'monthly', currentPeriodEnd: 9999999999, cancelAtPeriodEnd: false });
    });
    expect(button.disabled).toBe(false);
    expect(button.textContent).toBe('Manage subscription');
  });

  it('re-checks billing status on click if initial fetch failed, preventing duplicate checkout', async () => {
    api.getBillingStatus
      .mockRejectedValueOnce(new Error('transient 503'))
      .mockResolvedValueOnce({ active: true, status: 'active', plan: 'monthly', currentPeriodEnd: 9999999999, cancelAtPeriodEnd: false });
    await act(async () => { root.render(createElement(BillingControl, { navigate })); });
    await act(async () => {});
    const button = container.querySelector('button') as HTMLButtonElement;
    await act(async () => { button.click(); });
    expect(api.getBillingStatus).toHaveBeenCalledTimes(2);
    expect(api.createBillingPortal).toHaveBeenCalledOnce();
    expect(api.createBillingCheckout).not.toHaveBeenCalled();
  });

  it('rejects untrusted, non-HTTPS, credentialed, or malformed redirect URLs without navigating', async () => {
    for (const bad of [
      'http://checkout.stripe.com/session',
      'javascript:alert(1)',
      'https://evil.example/checkout',
      'https://user:pass@checkout.stripe.com/session',
      '',
      null,
    ]) {
      expect(() => validateBillingRedirectUrl(bad, null)).toThrow();
    }

    api.createBillingCheckout.mockResolvedValue({ url: 'https://evil.example/phish' });
    await act(async () => { root.render(createElement(BillingControl, { navigate })); });
    await act(async () => {});
    const button = container.querySelector('button') as HTMLButtonElement;
    await act(async () => { button.click(); });
    expect(navigate).not.toHaveBeenCalled();
    expect(toast).toHaveBeenCalledWith('Billing provider returned an untrusted host', 'warning');
  });

  it('redirects an unauthenticated user to sign-in and surfaces redirect errors via toast', async () => {
    auth.isAuthenticated = false;
    auth.signinRedirect.mockRejectedValueOnce(new Error('OIDC unavailable'));
    await act(async () => { root.render(createElement(BillingControl, { navigate })); });
    await act(async () => { (container.querySelector('button') as HTMLButtonElement).click(); });
    expect(auth.signinRedirect).toHaveBeenCalledOnce();
    expect(api.createBillingCheckout).not.toHaveBeenCalled();
    expect(toast).toHaveBeenCalledWith('OIDC unavailable', 'warning');
  });
});
