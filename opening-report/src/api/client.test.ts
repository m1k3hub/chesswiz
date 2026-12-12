import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { MockScidbApiClient, ApiError, createApiClient, mergeHeaders } from './client';
import { setAccessToken } from './auth';
import { __resetPlayIdentity, getPlayGuestToken, isLocalPlayer } from '@/features/play/playIdentity';
import type { SearchPayload } from '@/types';

describe('MockScidbApiClient', () => {
  const client = new MockScidbApiClient();

  it('lists built-in databases', async () => {
    const databases = await client.listDatabases();
    expect(databases).toHaveLength(2);
    expect(databases[0].id).toBe('masters');
  });

  it('returns mock games', async () => {
    const games = await client.listGames();
    expect(games.length).toBeGreaterThan(0);
    expect(games[0]).toHaveProperty('white');
  });

  it('filters games by advanced query', async () => {
    const payload: SearchPayload = {
      type: 'advanced',
      query: { white: 'carlsen' },
    };
    const result = await client.search(payload);
    expect(result.status).toBe('complete');

    const full = await client.getSearchResults(result.jobId);
    const game = full.games?.[0];
    expect(game).toBeDefined();
    expect(game!.white).toContain('Carlsen');
  });

  it('returns an opening tree', async () => {
    const tree = await client.getOpeningTree({ moves: [] });
    expect(tree.length).toBeGreaterThan(0);
    expect(tree[0]).toHaveProperty('san');
    expect(tree[0]).toHaveProperty('games');
  });

  it('starts and polls a mock analysis', async () => {
    const { jobId } = await client.startAnalysis({ fen: 'start', multiPv: 3 });
    const job = await client.getAnalysis(jobId);
    expect(job.status).toBe('running');
    expect(job.lines.length).toBe(3);
  });
});

describe('createApiClient HTTP error handling & signed play identity', () => {
  beforeEach(() => {
    sessionStorage.clear();
    __resetPlayIdentity();
    setAccessToken(null);
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    sessionStorage.clear();
    __resetPlayIdentity();
    setAccessToken(null);
  });

  it('does not turn a 402 subscription response into mock analysis', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue(
        new Response(JSON.stringify({ detail: 'an active subscription is required' }), { status: 402 }),
      ),
    );
    await expect(createApiClient().startAnalysis({ engineId: 'mock' })).rejects.toMatchObject({
      status: 402,
      message: 'an active subscription is required',
    });
  });

  it('does not mock a billing endpoint failure', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response('{}', { status: 503 })));
    await expect(createApiClient().createBillingCheckout()).rejects.toMatchObject({ status: 503 });
  });

  it('never falls back to MockScidbApiClient on HTTP 400/401/403/429/500 responses and surfaces FastAPI detail', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.endsWith('/play/guest')) {
        return new Response(
          JSON.stringify({ guestId: 'guest-aabbccddeeff', guestToken: 'guest-aabbccddeeff.sig1', name: 'Guest EEFF' }),
          { status: 200 },
        );
      }
      if (url.endsWith('/play/seek')) {
        return new Response(
          JSON.stringify({ detail: { code: 'rated_requires_auth', message: 'Rated games require sign-in' } }),
          { status: 403 },
        );
      }
      if (url.includes('/play/match/m1/move')) {
        return new Response(JSON.stringify({ detail: 'illegal move' }), { status: 400 });
      }
      if (url.includes('/analysis/start')) {
        return new Response(JSON.stringify({ detail: 'authentication required' }), { status: 401 });
      }
      if (url.includes('/archive')) {
        return new Response(JSON.stringify({ detail: 'match not finished' }), { status: 400 });
      }
      return new Response('{}', { status: 500 });
    });
    vi.stubGlobal('fetch', fetchMock);

    const api = createApiClient();
    await expect(
      api.createSeek({
        timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
        variant: 'standard',
        rated: true,
        color: 'random',
        ratingRange: null,
      }),
    ).rejects.toMatchObject({
      status: 403,
      code: 'rated_requires_auth',
      message: 'Rated games require sign-in',
    });

    await expect(api.submitMove('m1', 'd1h1')).rejects.toMatchObject({
      status: 400,
      message: 'illegal move',
    });

    await expect(api.startAnalysis({ engineId: 'stockfish' })).rejects.toMatchObject({
      status: 401,
      message: 'authentication required',
    });

    await expect(api.archiveMatch('m1', 'masters')).rejects.toBeInstanceOf(ApiError);
  });

  it('mints a signed guest session via POST /play/guest, sends X-Play-Guest-Token, and re-mints once on 401', async () => {
    let mintCount = 0;
    const seenHeaders: Array<Record<string, string>> = [];
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const headers = (init?.headers ?? {}) as Record<string, string>;
      if (url.endsWith('/play/guest')) {
        mintCount += 1;
        return new Response(
          JSON.stringify({
            guestId: `guest-00000000000${mintCount}`,
            guestToken: `guest-00000000000${mintCount}.sig${mintCount}`,
            name: `Guest 000${mintCount}`,
          }),
          { status: 200 },
        );
      }
      seenHeaders.push(headers);
      // Reject first token with 401 invalid_guest_token to exercise transparent re-mint.
      if (headers['X-Play-Guest-Token'] === 'guest-000000000001.sig1') {
        return new Response(
          JSON.stringify({ detail: { code: 'invalid_guest_token', message: 'Invalid or expired guest token' } }),
          { status: 401 },
        );
      }
      return new Response(JSON.stringify([]), { status: 200 });
    });
    vi.stubGlobal('fetch', fetchMock);

    const api = createApiClient();
    const seeks = await api.listSeeks();
    expect(seeks).toEqual([]);
    expect(mintCount).toBe(2);
    expect(seenHeaders[0]['X-Play-Guest-Token']).toBe('guest-000000000001.sig1');
    expect(seenHeaders[0]['X-Play-Guest-Id']).toBeUndefined();
    expect(seenHeaders[1]['X-Play-Guest-Token']).toBe('guest-000000000002.sig2');
    expect(isLocalPlayer('guest-000000000002')).toBe(true);
  });

  it('does NOT clear or re-mint a valid guest token on HTTP 401 auth_required (e.g. archiveMatch as guest)', async () => {
    let mintCount = 0;
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.endsWith('/play/guest')) {
        mintCount += 1;
        return new Response(
          JSON.stringify({
            guestId: 'guest-keep00000001',
            guestToken: 'guest-keep00000001.validsig',
            name: 'Guest 0001',
          }),
          { status: 200 },
        );
      }
      if (url.includes('/archive')) {
        return new Response(
          JSON.stringify({ detail: { code: 'auth_required', message: 'Sign in to archive matches to a database' } }),
          { status: 401 },
        );
      }
      return new Response(JSON.stringify([]), { status: 200 });
    });
    vi.stubGlobal('fetch', fetchMock);

    const api = createApiClient();
    await api.listSeeks();
    expect(mintCount).toBe(1);

    await expect(api.archiveMatch('m1', 'masters')).rejects.toMatchObject({
      status: 401,
      code: 'auth_required',
      message: 'Sign in to archive matches to a database',
    });
    expect(mintCount).toBe(1);
    expect(getPlayGuestToken()).toBe('guest-keep00000001.validsig');
    expect(isLocalPlayer('guest-keep00000001')).toBe(true);
  });

  it('uses Bearer Authorization instead of guest token when OIDC signed in and updates authoritative userId on ws-ticket', async () => {
    setAccessToken('oidc-jwt-token');
    const seenUrls: string[] = [];
    const seenHeaders: Array<Record<string, string>> = [];
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      seenUrls.push(String(input));
      seenHeaders.push((init?.headers ?? {}) as Record<string, string>);
      return new Response(
        JSON.stringify({
          ticket: 'opaque-ticket-123',
          userId: 'oidc-sub-42',
          name: 'Alice',
          isGuest: false,
          expiresIn: 30,
        }),
        { status: 200 },
      );
    });
    vi.stubGlobal('fetch', fetchMock);

    const ticket = await createApiClient().createPlayWsTicket();
    expect(ticket.ticket).toBe('opaque-ticket-123');
    expect(seenUrls).toEqual(['/api/play/ws-ticket']);
    expect(seenHeaders[0]['Authorization']).toBe('Bearer oidc-jwt-token');
    expect(seenHeaders[0]['X-Play-Guest-Token']).toBeUndefined();
    expect(isLocalPlayer('oidc-sub-42')).toBe(true);
  });

  it('mergeHeaders preserves Authorization and default headers when custom options headers are passed', () => {
    const merged = mergeHeaders(
      { Accept: 'application/json', Authorization: 'Bearer tok', 'X-Play-Guest-Token': 'g.sig' },
      { 'X-Custom': 'yes', accept: 'text/plain' },
    );
    expect(merged['Authorization']).toBe('Bearer tok');
    expect(merged['X-Play-Guest-Token']).toBe('g.sig');
    expect(merged['X-Custom']).toBe('yes');
    expect(merged['accept']).toBe('text/plain');
    expect(merged['Accept']).toBeUndefined();
  });
});
