import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from 'react';
import { createApiClient } from '@/api/client';
import {
  clearStoredGuestToken,
  setAccountSession,
  setAuthoritativePlayUserId,
} from '@/features/play/playIdentity';
import { reconnectSharedPlaySocket } from '@/features/play/playSocket';
import { useWorkspaceStore } from '@/state/workspace';
import type { AccountProfilePatch, AccountUser } from '@/types';

export interface AccountContextValue {
  user: AccountUser | null;
  csrfToken: string | null;
  loading: boolean;
  login: (username: string, password: string) => Promise<AccountUser>;
  register: (
    username: string,
    password: string,
    email?: string,
    upgradeGuest?: boolean,
  ) => Promise<AccountUser>;
  logout: () => Promise<void>;
  updateProfile: (patch: AccountProfilePatch) => Promise<AccountUser>;
  changePassword: (currentPassword: string, newPassword: string) => Promise<void>;
  refresh: () => Promise<AccountUser | null>;
}

const DefaultAccountContext: AccountContextValue = {
  user: null,
  csrfToken: null,
  loading: false,
  login: async () => {
    throw new Error('AccountProvider is not mounted');
  },
  register: async () => {
    throw new Error('AccountProvider is not mounted');
  },
  logout: async () => {},
  updateProfile: async () => {
    throw new Error('AccountProvider is not mounted');
  },
  changePassword: async () => {
    throw new Error('AccountProvider is not mounted');
  },
  refresh: async () => null,
};

const AccountContext = createContext<AccountContextValue>(DefaultAccountContext);

/**
 * AccountProvider — manages first-party cookie+CSRF account authentication
 * (`cw_session` + `cw_csrf` / `X-CW-CSRF`) against `/api/auth/*`.
 *
 * Syncs the active user id & CSRF token into `playIdentity.ts` so HTTP requests
 * omit `X-Play-Guest-Token` when signed in and attach `X-CW-CSRF` on mutations,
 * and triggers a live `WsPlaySocket` reconnect on login/register/logout.
 */
export function AccountProvider({ children }: { children: ReactNode }) {
  const api = useMemo(() => createApiClient(), []);
  const [user, setUser] = useState<AccountUser | null>(null);
  const [csrfToken, setCsrfToken] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const mountedRef = useRef(true);

  const applySession = useCallback((nextUser: AccountUser | null, nextCsrf: string | null) => {
    setAccountSession(nextUser?.id ?? null, nextCsrf);
    setAuthoritativePlayUserId(nextUser?.id ?? null);
    if (mountedRef.current) {
      setUser(nextUser);
      setCsrfToken(nextCsrf);
    }
  }, []);

  const refresh = useCallback(async (): Promise<AccountUser | null> => {
    try {
      const me = await api.getAuthMe();
      const nextUser = me?.authenticated && me.user ? me.user : null;
      const nextCsrf = me?.csrfToken ?? null;
      applySession(nextUser, nextCsrf);
      return nextUser;
    } catch {
      // Gracefully tolerate offline / jsdom / mock environments without throwing.
      applySession(null, null);
      return null;
    }
  }, [api, applySession]);

  useEffect(() => {
    mountedRef.current = true;
    let active = true;
    void (async () => {
      try {
        const me = await api.getAuthMe();
        if (!active) return;
        const nextUser = me?.authenticated && me.user ? me.user : null;
        const nextCsrf = me?.csrfToken ?? null;
        setAccountSession(nextUser?.id ?? null, nextCsrf);
        setAuthoritativePlayUserId(nextUser?.id ?? null);
        setUser(nextUser);
        setCsrfToken(nextCsrf);
      } catch {
        if (!active) return;
        setAccountSession(null, null);
        setUser(null);
        setCsrfToken(null);
      } finally {
        if (active) setLoading(false);
      }
    })();
    return () => {
      active = false;
      mountedRef.current = false;
    };
  }, [api]);

  const login = useCallback(
    async (username: string, password: string): Promise<AccountUser> => {
      const res = await api.loginAccount({ username, password });
      applySession(res.user, res.csrfToken ?? null);
      reconnectSharedPlaySocket();
      return res.user;
    },
    [api, applySession],
  );

  const register = useCallback(
    async (
      username: string,
      password: string,
      email?: string,
      upgradeGuest?: boolean,
    ): Promise<AccountUser> => {
      const payload: {
        username: string;
        password: string;
        email?: string;
        upgradeGuest?: boolean;
      } = { username, password };
      if (email && email.trim()) payload.email = email.trim();
      if (upgradeGuest !== undefined) payload.upgradeGuest = upgradeGuest;

      const res = await api.registerAccount(payload);
      if (upgradeGuest) {
        clearStoredGuestToken();
      }
      applySession(res.user, res.csrfToken ?? null);
      reconnectSharedPlaySocket();
      return res.user;
    },
    [api, applySession],
  );

  const logout = useCallback(async (): Promise<void> => {
    try {
      await api.logoutAccount();
    } finally {
      applySession(null, null);
      useWorkspaceStore.getState().setIncomingChallenges([]);
      reconnectSharedPlaySocket();
    }
  }, [api, applySession]);

  const updateProfile = useCallback(
    async (patch: AccountProfilePatch): Promise<AccountUser> => {
      const res = await api.updateAccountProfile(patch);
      if (mountedRef.current) {
        setUser(res.user);
      }
      return res.user;
    },
    [api],
  );

  const changePassword = useCallback(
    async (currentPassword: string, newPassword: string): Promise<void> => {
      await api.changeAccountPassword({ currentPassword, newPassword });
    },
    [api],
  );

  const value = useMemo<AccountContextValue>(
    () => ({
      user,
      csrfToken,
      loading,
      login,
      register,
      logout,
      updateProfile,
      changePassword,
      refresh,
    }),
    [user, csrfToken, loading, login, register, logout, updateProfile, changePassword, refresh],
  );

  return <AccountContext.Provider value={value}>{children}</AccountContext.Provider>;
}

/**
 * useAccount — access first-party Chesswiz account auth state & actions.
 * Safe to call even in tests that don't mount AccountProvider.
 */
// eslint-disable-next-line react-refresh/only-export-components
export function useAccount(): AccountContextValue {
  return useContext(AccountContext);
}
