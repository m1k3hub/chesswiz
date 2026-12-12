import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement } from 'react';
import { AccountProvider, useAccount, type AccountContextValue } from './AccountProvider';
import AuthModal from './AuthModal';
import {
  __resetPlayIdentity,
  getCsrfToken,
  getPlayGuestToken,
  hasAccountSession,
  isLocalPlayer,
  setStoredGuestSession,
} from '@/features/play/playIdentity';
import { acquireSharedPlaySocket, closeSharedPlaySocket } from '@/features/play/playSocket';
import type { AccountUser } from '@/types';

class StubWebSocket {
  static instances: StubWebSocket[] = [];
  static readonly OPEN = 1;
  readyState = 1;
  onopen: (() => void) | null = null;
  onclose: (() => void) | null = null;
  onerror: (() => void) | null = null;
  onmessage: ((ev: { data: string }) => void) | null = null;
  closed = false;
  url: string;
  constructor(url: string) {
    this.url = url;
    StubWebSocket.instances.push(this);
    queueMicrotask(() => {
      if (!this.closed) this.onopen?.();
    });
  }
  send() {}
  close() {
    this.closed = true;
    this.readyState = 3;
    this.onclose?.();
  }
}

const SAMPLE_USER: AccountUser = {
  id: 'usr-alice',
  username: 'AliceChess',
  displayName: 'Alice',
  bio: 'Sicilian player',
  country: 'NO',
  title: null,
  createdAt: 1700000000000,
  lastSeenAt: 1700000100000,
};

const mounted: Array<{ root: Root; container: HTMLDivElement }> = [];

async function mount(element: ReturnType<typeof createElement>): Promise<HTMLDivElement> {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  mounted.push({ root, container });
  await act(async () => {
    root.render(element);
  });
  await act(async () => {});
  return container;
}

function setInputValue(input: HTMLInputElement | HTMLTextAreaElement, value: string): void {
  const proto = input instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
  Object.getOwnPropertyDescriptor(proto, 'value')!.set!.call(input, value);
  input.dispatchEvent(new Event('input', { bubbles: true }));
}

beforeEach(() => {
  vi.clearAllMocks();
  sessionStorage.clear();
  __resetPlayIdentity();
  closeSharedPlaySocket();
  StubWebSocket.instances = [];
  document.cookie = 'cw_csrf=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/';
});

afterEach(() => {
  while (mounted.length > 0) {
    const entry = mounted.pop()!;
    act(() => {
      entry.root.unmount();
    });
    entry.container.remove();
  }
  closeSharedPlaySocket();
  delete (window as unknown as { SCIDB_PLAY_WS?: unknown }).SCIDB_PLAY_WS;
  vi.unstubAllGlobals();
  __resetPlayIdentity();
  sessionStorage.clear();
  document.cookie = 'cw_csrf=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/';
});

describe('AccountProvider & AuthModal', () => {
  it('hydrates /api/auth/me on mount, syncs playIdentity & CSRF, and reconnects WsPlaySocket on login/logout', async () => {
    (window as unknown as { SCIDB_PLAY_WS: unknown }).SCIDB_PLAY_WS = 1;
    (globalThis as unknown as { WebSocket: unknown }).WebSocket = StubWebSocket;

    let ticketCalls = 0;
    const seenAuthCalls: Array<{ url: string; method: string; headers: Record<string, string> }> = [];

    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = init?.method || 'GET';
      const headers = (init?.headers ?? {}) as Record<string, string>;
      seenAuthCalls.push({ url, method, headers });

      if (url.endsWith('/auth/me') && method === 'GET') {
        return new Response(
          JSON.stringify({ authenticated: false, user: null, csrfToken: null }),
          { status: 200 },
        );
      }
      if (url.endsWith('/play/guest')) {
        return new Response(
          JSON.stringify({ guestId: 'guest-ws000001', guestToken: 'guest-ws000001.sig', name: 'Guest 0001' }),
          { status: 200 },
        );
      }
      if (url.endsWith('/play/ws-ticket')) {
        ticketCalls += 1;
        return new Response(
          JSON.stringify({
            ticket: `tkt-${ticketCalls}`,
            userId: hasAccountSession() ? SAMPLE_USER.id : 'guest-ws000001',
            name: hasAccountSession() ? SAMPLE_USER.username : 'Guest 0001',
            isGuest: !hasAccountSession(),
            expiresIn: 30,
          }),
          { status: 200 },
        );
      }
      if (url.endsWith('/auth/login')) {
        return new Response(
          JSON.stringify({ user: SAMPLE_USER, csrfToken: 'csrf-login-abc' }),
          { status: 200 },
        );
      }
      if (url.endsWith('/auth/logout')) {
        return new Response(JSON.stringify({ ok: true }), { status: 200 });
      }
      return new Response('{}', { status: 200 });
    });
    vi.stubGlobal('fetch', fetchMock);

    let captured!: AccountContextValue;
    function Probe() {
      captured = useAccount();
      return null;
    }

    await mount(createElement(AccountProvider, null, createElement(Probe)));
    expect(captured.loading).toBe(false);
    expect(captured.user).toBeNull();

    // Start shared WS as guest
    const handle = acquireSharedPlaySocket();
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(ticketCalls).toBe(1);
    expect(StubWebSocket.instances).toHaveLength(1);

    // Login -> sets account session, updates playIdentity, and reconnects WS with fresh ticket (without guest token!)
    await act(async () => {
      await captured.login('AliceChess', 'supersecret1');
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(captured.user?.username).toBe('AliceChess');
    expect(captured.csrfToken).toBe('csrf-login-abc');
    expect(getCsrfToken()).toBe('csrf-login-abc');
    expect(isLocalPlayer('usr-alice')).toBe(true);
    expect(ticketCalls).toBe(2);
    expect(StubWebSocket.instances).toHaveLength(2);
    const secondTicketCall = seenAuthCalls.filter((c) => c.url.endsWith('/play/ws-ticket'))[1];
    expect(secondTicketCall.headers['X-CW-CSRF']).toBe('csrf-login-abc');
    expect(secondTicketCall.headers['X-Play-Guest-Token']).toBeUndefined();

    // Logout -> sends X-CW-CSRF, clears identity, reconnects WS as guest
    await act(async () => {
      await captured.logout();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(captured.user).toBeNull();
    expect(hasAccountSession()).toBe(false);
    const logoutCall = seenAuthCalls.find((c) => c.url.endsWith('/auth/logout'));
    expect(logoutCall?.headers['X-CW-CSRF']).toBe('csrf-login-abc');
    expect(ticketCalls).toBe(3);

    handle.release();
  });

  it('AccountProvider gracefully handles /api/auth/me unavailable without throwing', async () => {
    vi.stubGlobal('fetch', vi.fn().mockRejectedValue(new TypeError('network down')));
    let captured!: AccountContextValue;
    function Probe() {
      captured = useAccount();
      return null;
    }
    await mount(createElement(AccountProvider, null, createElement(Probe)));
    expect(captured.loading).toBe(false);
    expect(captured.user).toBeNull();
  });

  it('AuthModal supports registration with guest upgrade checkbox, client validation, and server error display', async () => {
    setStoredGuestSession({
      guestId: 'guest-keep99',
      guestToken: 'guest-keep99.sig',
      name: 'Guest 99',
    });

    const registerBodies: Array<Record<string, unknown>> = [];
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input);
        if (url.endsWith('/auth/me')) {
          return new Response(JSON.stringify({ authenticated: false, user: null, csrfToken: null }), { status: 200 });
        }
        if (url.endsWith('/auth/register')) {
          const body = JSON.parse(String(init?.body || '{}')) as Record<string, unknown>;
          registerBodies.push(body);
          if (body.username === 'TakenUser') {
            return new Response(JSON.stringify({ detail: 'Username is already taken' }), { status: 409 });
          }
          return new Response(
            JSON.stringify({ user: { ...SAMPLE_USER, username: String(body.username) }, csrfToken: 'csrf-reg' }),
            { status: 201 },
          );
        }
        return new Response('{}', { status: 200 });
      }),
    );

    const onClose = vi.fn();
    const container = await mount(
      createElement(
        AccountProvider,
        null,
        createElement(AuthModal, { open: true, initialTab: 'register', onClose }),
      ),
    );

    // "Keep my guest games" checkbox is visible because a guest token exists
    const keepGuest = container.querySelector('#auth-upgrade-guest') as HTMLInputElement;
    expect(keepGuest).toBeTruthy();
    expect(keepGuest.checked).toBe(true);

    // Short password fails client-side validation
    const userInput = container.querySelector('#auth-reg-username') as HTMLInputElement;
    const passInput = container.querySelector('#auth-reg-password') as HTMLInputElement;
    const form = container.querySelector('form.auth-form') as HTMLFormElement;
    await act(async () => {
      setInputValue(userInput, 'TakenUser');
      setInputValue(passInput, 'short');
    });
    await act(async () => {
      form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });
    expect(container.querySelector('.play-inline-error')?.textContent).toContain('at least 8 characters');
    expect(registerBodies).toHaveLength(0);

    // Server 409 error is displayed clearly
    await act(async () => {
      setInputValue(passInput, 'strongpass123');
    });
    await act(async () => {
      form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });
    expect(container.querySelector('.play-inline-error')?.textContent).toContain('already taken');

    // Valid username registers, clears guest token, and closes modal
    await act(async () => {
      setInputValue(userInput, 'FreshKnight');
    });
    await act(async () => {
      form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });
    expect(registerBodies[1]).toMatchObject({ username: 'FreshKnight', upgradeGuest: true });
    expect(getPlayGuestToken()).toBeNull();
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it('AuthModal renders Account Settings and Change Password tabs when signed in', async () => {
    const calls: Array<{ url: string; method: string; body?: unknown }> = [];
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input);
        const method = init?.method || 'GET';
        const body = typeof init?.body === 'string' ? JSON.parse(init.body) : undefined;
        calls.push({ url, method, body });
        if (url.endsWith('/auth/me') && method === 'GET') {
          return new Response(
            JSON.stringify({ authenticated: true, user: SAMPLE_USER, csrfToken: 'csrf-settings' }),
            { status: 200 },
          );
        }
        if (url.endsWith('/auth/me') && method === 'PATCH') {
          return new Response(
            JSON.stringify({ user: { ...SAMPLE_USER, ...(body as Record<string, unknown>) } }),
            { status: 200 },
          );
        }
        if (url.endsWith('/auth/change-password')) {
          return new Response(JSON.stringify({ ok: true }), { status: 200 });
        }
        return new Response('{}', { status: 200 });
      }),
    );

    const container = await mount(
      createElement(
        AccountProvider,
        null,
        createElement(AuthModal, { open: true, initialTab: 'settings', onClose: vi.fn() }),
      ),
    );
    expect(container.textContent).toContain('@AliceChess');

    const bioArea = container.querySelector('#auth-settings-bio') as HTMLTextAreaElement;
    expect(bioArea.value).toBe('Sicilian player');
    await act(async () => {
      setInputValue(bioArea, 'Najdorf enthusiast');
    });
    await act(async () => {
      container.querySelector('form.auth-form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });
    expect(calls.some((c) => c.url.endsWith('/auth/me') && c.method === 'PATCH')).toBe(true);
    expect(container.querySelector('.auth-inline-notice')?.textContent).toContain('Profile saved');

    // Switch to Change Password tab
    const pwTab = Array.from(container.querySelectorAll('[role="tab"]')).find((b) =>
      b.textContent?.includes('Change Password'),
    ) as HTMLButtonElement;
    await act(async () => { pwTab.click(); });

    await act(async () => {
      setInputValue(container.querySelector('#auth-cur-pw') as HTMLInputElement, 'oldpass123');
      setInputValue(container.querySelector('#auth-new-pw') as HTMLInputElement, 'newpass456');
      setInputValue(container.querySelector('#auth-confirm-pw') as HTMLInputElement, 'newpass456');
    });
    await act(async () => {
      container.querySelector('form.auth-form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    });
    expect(calls.some((c) => c.url.endsWith('/auth/change-password') && c.method === 'POST')).toBe(true);
    expect(container.querySelector('.auth-inline-notice')?.textContent).toContain('Password updated');
  });
});
