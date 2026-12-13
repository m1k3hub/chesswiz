import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { createRoot, type Root } from 'react-dom/client';
import { act, createElement } from 'react';
import { StudiesPage } from './StudiesPage';
import { TeamsPage } from './TeamsPage';
import { SimulsPage } from './SimulsPage';
import { BroadcastsPage } from './BroadcastsPage';
import { ModerationPage } from './ModerationPage';
import { buildChapterPgn, readCommunityCsrfCookie, type CommunityUser } from './communityApi';
import Header from '@/components/Header';
import { AccountProvider } from '@/features/auth/AccountProvider';

const mounted: Array<{ root: Root; container: HTMLDivElement }> = [];

async function mount(element: ReturnType<typeof createElement>): Promise<HTMLDivElement> {
  const container = document.createElement('div');
  document.body.appendChild(container);
  const root = createRoot(container);
  mounted.push({ root, container });
  await act(async () => {
    root.render(element);
  });
  await flush();
  return container;
}

async function flush(rounds = 6): Promise<void> {
  for (let i = 0; i < rounds; i++) {
    await act(async () => {
      await Promise.resolve();
    });
  }
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function setFieldValue(el: HTMLInputElement | HTMLTextAreaElement | HTMLSelectElement, value: string): void {
  const proto =
    el instanceof HTMLTextAreaElement
      ? HTMLTextAreaElement.prototype
      : el instanceof HTMLSelectElement
        ? HTMLSelectElement.prototype
        : HTMLInputElement.prototype;
  const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
  act(() => {
    setter?.call(el, value);
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  });
}

function clickButtonByText(container: HTMLElement, text: string): HTMLButtonElement {
  const btn = Array.from(container.querySelectorAll('button')).find((b) =>
    (b.textContent || '').trim().includes(text),
  );
  expect(btn, `Expected button containing "${text}"`).toBeTruthy();
  act(() => {
    btn!.click();
  });
  return btn!;
}

const alice: CommunityUser = { id: 'u-alice', username: 'AliceGM', displayName: 'Alice GM', title: 'GM' };
const bob: CommunityUser = { id: 'u-bob', username: 'BobIM', displayName: 'Bob IM', title: 'IM' };
const modUser: CommunityUser = { id: 'u-mod', username: 'ChiefArbiter', displayName: 'Chief Arbiter', title: 'MOD' };

beforeEach(() => {
  vi.clearAllMocks();
  document.cookie = 'cw_csrf=phase4-csrf-token-77; path=/';
});

afterEach(() => {
  while (mounted.length > 0) {
    const entry = mounted.pop()!;
    act(() => {
      entry.root.unmount();
    });
    entry.container.remove();
  }
  vi.unstubAllGlobals();
});

describe('Phase 4 Community API helpers & CSRF', () => {
  it('reads cw_csrf cookie and builds annotated chapter PGN', () => {
    expect(readCommunityCsrfCookie()).toBe('phase4-csrf-token-77');
    const pgn = buildChapterPgn(
      { name: 'Sicilian Najdorf', initialFen: null },
      [
        { ply: 1, san: 'e4', uci: 'e2e4', fen: '', nags: ['!'], comment: 'Best by test' },
        { ply: 2, san: 'c5', uci: 'c7c5', fen: '', nags: ['!?'], comment: '' },
      ],
      'Openings',
    );
    expect(pgn).toContain('[Event "Openings"]');
    expect(pgn).toContain('[ChapterName "Sicilian Najdorf"]');
    expect(pgn).toContain('1. e4 $1 {Best by test} 1... c5 $5 *');
  });
});

describe('StudiesPage & StudyEditor', () => {
  it('browses studies, creates a new study with CSRF, and navigates to it', async () => {
    const onNavigate = vi.fn();
    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.endsWith('/api/studies') && (!init?.method || init.method === 'GET')) {
        return Promise.resolve(
          jsonResponse({
            studies: [
              {
                id: 'st-1',
                name: 'Ruy Lopez Marshall',
                description: 'Sharp gambit lines',
                ownerId: alice.id,
                ownerUsername: alice.username,
                visibility: 'public',
                chapterCount: 3,
                updatedAt: 1765000000000,
              },
            ],
          }),
        );
      }
      if (url.endsWith('/api/studies') && init?.method === 'POST') {
        return Promise.resolve(
          jsonResponse({
            study: {
              id: 'st-new',
              name: 'Endgame Drills',
              description: 'Rook endings',
              ownerId: alice.id,
              ownerUsername: alice.username,
              visibility: 'unlisted',
              chapters: [{ id: 'ch-1', name: 'Chapter 1', initialFen: null, orientation: 'white', nodes: [], pgn: '' }],
            },
          }),
        );
      }
      return Promise.resolve(jsonResponse({}));
    });
    vi.stubGlobal('fetch', fetchMock);

    const container = await mount(
      createElement(StudiesPage, { studyId: null, currentUser: alice, onNavigate, onOpenAuth: vi.fn() }),
    );
    expect(container.textContent).toContain('Ruy Lopez Marshall');
    expect(container.textContent).toContain('3 chapters');

    clickButtonByText(container, '+ Create Study');
    await flush();

    const modal = container.querySelector('[data-testid="create-study-modal"]') as HTMLElement;
    expect(modal).toBeTruthy();
    setFieldValue(modal.querySelector('input[name="name"]') as HTMLInputElement, 'Endgame Drills');
    setFieldValue(modal.querySelector('textarea[name="description"]') as HTMLTextAreaElement, 'Rook endings');
    setFieldValue(modal.querySelector('select[name="visibility"]') as HTMLSelectElement, 'unlisted');

    clickButtonByText(modal, 'Create Study');
    await flush();

    const postCall = fetchMock.mock.calls.find(([, init]) => init?.method === 'POST');
    expect(postCall).toBeTruthy();
    const postInit = postCall![1] as RequestInit;
    expect(postInit.credentials).toBe('include');
    expect((postInit.headers as Record<string, string>)['X-CW-CSRF']).toBe('phase4-csrf-token-77');
    expect(JSON.parse(String(postInit.body))).toEqual({
      name: 'Endgame Drills',
      description: 'Rook endings',
      visibility: 'unlisted',
    });
    expect(onNavigate).toHaveBeenCalledWith('/studies/st-new');
  });

  it('adds a chapter, toggles NAG + comment, saves chapter via PATCH with CSRF, and links PGN export', async () => {
    let chapters = [
      {
        id: 'ch-1',
        studyId: 'st-1',
        orderIndex: 0,
        name: 'Mainline',
        initialFen: null,
        orientation: 'white',
        pgn: '1. e4 e5 *',
        nodes: [
          { ply: 1, san: 'e4', uci: 'e2e4', fen: '', nags: [], comment: '' },
          { ply: 2, san: 'e5', uci: 'e7e5', fen: '', nags: [], comment: '' },
        ],
      },
    ];

    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.endsWith('/api/studies/st-1') && (!init?.method || init.method === 'GET')) {
        return Promise.resolve(
          jsonResponse({
            study: {
              id: 'st-1',
              name: 'Opening Lab',
              description: 'Prep',
              ownerId: alice.id,
              ownerUsername: alice.username,
              visibility: 'public',
              isOwner: true,
              chapters,
            },
          }),
        );
      }
      if (url.endsWith('/api/studies/st-1/chapters') && init?.method === 'POST') {
        const added = {
          id: 'ch-2',
          studyId: 'st-1',
          orderIndex: 1,
          name: 'Sicilian',
          initialFen: null,
          orientation: 'black',
          pgn: '1. e4 c5 *',
          nodes: [
            { ply: 1, san: 'e4', uci: 'e2e4', fen: '', nags: [], comment: '' },
            { ply: 2, san: 'c5', uci: 'c7c5', fen: '', nags: [], comment: '' },
          ],
        };
        chapters = [...chapters, added];
        return Promise.resolve(jsonResponse({ chapter: added }));
      }
      if (url.endsWith('/api/studies/st-1/chapters/ch-1') && init?.method === 'PATCH') {
        const body = JSON.parse(String(init.body));
        chapters = chapters.map((c) => (c.id === 'ch-1' ? { ...c, ...body } : c));
        return Promise.resolve(jsonResponse({ chapter: chapters[0] }));
      }
      return Promise.resolve(jsonResponse({}));
    });
    vi.stubGlobal('fetch', fetchMock);

    const container = await mount(
      createElement(StudiesPage, { studyId: 'st-1', currentUser: alice, onNavigate: vi.fn(), onOpenAuth: vi.fn() }),
    );
    expect(container.textContent).toContain('Opening Lab');
    const pgnLink = container.querySelector('a[download]') as HTMLAnchorElement;
    expect(pgnLink).toBeTruthy();
    expect(pgnLink.getAttribute('href')).toContain('/api/studies/st-1/pgn');

    // Select ply 1 (e4), add !! glyph and comment, then Save Chapter
    const ply1Btn = container.querySelector('button[data-ply="1"]') as HTMLButtonElement;
    expect(ply1Btn).toBeTruthy();
    act(() => {
      ply1Btn.click();
    });
    const brilliantBtn = container.querySelector('button[aria-label="Brilliant move (!!)"]') as HTMLButtonElement;
    act(() => {
      brilliantBtn.click();
    });
    setFieldValue(container.querySelector('textarea[aria-label="Move comment"]') as HTMLTextAreaElement, 'Strong center');
    clickButtonByText(container, 'Save Chapter');
    await flush();

    const patchCall = fetchMock.mock.calls.find(([, init]) => init?.method === 'PATCH');
    expect(patchCall).toBeTruthy();
    const patchInit = patchCall![1] as RequestInit;
    expect((patchInit.headers as Record<string, string>)['X-CW-CSRF']).toBe('phase4-csrf-token-77');
    const patchBody = JSON.parse(String(patchInit.body));
    expect(patchBody.nodes[0].nags).toEqual([3]);
    expect(patchBody.nodes[0].comment).toBe('Strong center');
    expect(patchBody.pgn).toContain('{Strong center}');

    // Add Chapter modal
    clickButtonByText(container, '+ Add Chapter');
    await flush();
    const addModal = container.querySelector('[data-testid="add-chapter-modal"]') as HTMLElement;
    setFieldValue(addModal.querySelector('input[name="name"]') as HTMLInputElement, 'Sicilian');
    setFieldValue(addModal.querySelector('textarea[name="pgn"]') as HTMLTextAreaElement, '1. e4 c5 *');
    clickButtonByText(addModal, 'Add Chapter');
    await flush();

    const addCall = fetchMock.mock.calls.find(([u, init]) => String(u).endsWith('/chapters') && init?.method === 'POST');
    expect(addCall).toBeTruthy();
    expect(container.textContent).toContain('Sicilian');
  });

  it('renders StudyEditor board as read-only for non-owner viewers', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue(
        jsonResponse({
          study: {
            id: 'st-ro',
            name: 'Public Lecture',
            description: '',
            ownerId: alice.id,
            ownerUsername: alice.username,
            visibility: 'public',
            isOwner: false,
            chapters: [{ id: 'ch-1', name: 'Intro', initialFen: null, orientation: 'white', nodes: [], pgn: '' }],
          },
        }),
      ),
    );
    const container = await mount(
      createElement(StudiesPage, { studyId: 'st-ro', currentUser: bob, onNavigate: vi.fn(), onOpenAuth: vi.fn() }),
    );
    expect(container.querySelector('[data-readonly="true"]')).toBeTruthy();
    expect(container.textContent).not.toContain('Save Chapter');
  });
});

describe('TeamsPage', () => {
  it('creates a team, joins, and leaves with CSRF + displays leader badge and clickable roster', async () => {
    const onNavigate = vi.fn();
    let isMember = false;
    let members = [{ userId: alice.id, username: alice.username, role: 'leader', joinedAt: 1765000000000 }];

    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.endsWith('/api/teams') && (!init?.method || init.method === 'GET')) {
        return Promise.resolve(jsonResponse({ teams: [] }));
      }
      if (url.endsWith('/api/teams') && init?.method === 'POST') {
        return Promise.resolve(
          jsonResponse({
            team: { id: 'tm-1', slug: 'chess-knights', name: 'Chess Knights', description: 'Blitz club', leaderUsername: bob.username, memberCount: 1 },
            members: [{ userId: bob.id, username: bob.username, role: 'leader' }],
            isMember: true,
          }),
        );
      }
      if (url.endsWith('/api/teams/chess-knights') && (!init?.method || init.method === 'GET')) {
        return Promise.resolve(
          jsonResponse({
            team: {
              id: 'tm-1',
              slug: 'chess-knights',
              name: 'Chess Knights',
              description: 'Blitz club',
              leaderUsername: alice.username,
              memberCount: members.length,
            },
            members,
            isMember,
          }),
        );
      }
      if (url.endsWith('/api/teams/chess-knights/join') && init?.method === 'POST') {
        isMember = true;
        members = [...members, { userId: bob.id, username: bob.username, role: 'member', joinedAt: 1765000100000 }];
        return Promise.resolve(jsonResponse({ ok: true }));
      }
      if (url.endsWith('/api/teams/chess-knights/leave') && init?.method === 'POST') {
        isMember = false;
        members = members.filter((m) => m.userId !== bob.id);
        return Promise.resolve(jsonResponse({ ok: true }));
      }
      return Promise.resolve(jsonResponse({}));
    });
    vi.stubGlobal('fetch', fetchMock);

    // 1. Create Team modal on directory
    const dir = await mount(
      createElement(TeamsPage, { slug: null, currentUser: bob, onNavigate, onOpenAuth: vi.fn() }),
    );
    clickButtonByText(dir, '+ Create Team');
    await flush();
    const modal = dir.querySelector('[data-testid="create-team-modal"]') as HTMLElement;
    setFieldValue(modal.querySelector('input[name="name"]') as HTMLInputElement, 'Chess Knights');
    expect((modal.querySelector('input[name="slug"]') as HTMLInputElement).value).toBe('chess-knights');
    setFieldValue(modal.querySelector('textarea[name="description"]') as HTMLTextAreaElement, 'Blitz club');
    clickButtonByText(modal, 'Create Team');
    await flush();
    expect(onNavigate).toHaveBeenCalledWith('/teams/chess-knights');

    // 2. Detail page: join -> leave -> profile link
    const detail = await mount(
      createElement(TeamsPage, { slug: 'chess-knights', currentUser: bob, onNavigate, onOpenAuth: vi.fn() }),
    );
    expect(detail.textContent).toContain('Leader');
    expect(detail.textContent).toContain('@AliceGM');

    clickButtonByText(detail, 'Join Team');
    await flush();
    expect(detail.textContent).toContain('Leave Team');
    expect(detail.textContent).toContain('@BobIM');

    const joinCall = fetchMock.mock.calls.find(([u]) => String(u).endsWith('/join'));
    expect(((joinCall![1] as RequestInit).headers as Record<string, string>)['X-CW-CSRF']).toBe('phase4-csrf-token-77');

    clickButtonByText(detail, 'Leave Team');
    await flush();
    expect(detail.textContent).toContain('Join Team');

    const leaderLink = detail.querySelector('a[href="/@/AliceGM"]') as HTMLAnchorElement;
    expect(leaderLink).toBeTruthy();
    act(() => {
      leaderLink.click();
    });
    expect(onNavigate).toHaveBeenCalledWith('/@/AliceGM');
  });
});

describe('SimulsPage', () => {
  it('hosts a simul, lets a player join, and lets the host accept & start with live match Watch links', async () => {
    const onNavigate = vi.fn();
    let simulStatus: 'open' | 'started' = 'open';
    let applicants: Array<{ userId: string; username: string; rating: number; status: string; matchId: string | null }> = [];

    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.includes('/api/simuls') && !url.includes('/sim-1') && (!init?.method || init.method === 'GET')) {
        return Promise.resolve(jsonResponse({ simuls: [] }));
      }
      if (url.endsWith('/api/simuls') && init?.method === 'POST') {
        return Promise.resolve(
          jsonResponse({
            simul: {
              id: 'sim-1',
              name: 'GM Exhibition',
              hostId: alice.id,
              hostUsername: alice.username,
              variant: 'kingOfTheHill',
              timeControl: { kind: 'rapid', baseSeconds: 600, incrementSeconds: 5 },
              clockExtraMinutes: 20,
              status: 'open',
            },
            applicants: [],
          }),
        );
      }
      if (url.endsWith('/api/simuls/sim-1') && (!init?.method || init.method === 'GET')) {
        return Promise.resolve(
          jsonResponse({
            simul: {
              id: 'sim-1',
              name: 'GM Exhibition',
              hostId: alice.id,
              hostUsername: alice.username,
              variant: 'kingOfTheHill',
              timeControl: { kind: 'rapid', baseSeconds: 600, incrementSeconds: 5 },
              clockExtraMinutes: 20,
              status: simulStatus,
            },
            applicants,
          }),
        );
      }
      if (url.endsWith('/api/simuls/sim-1/join') && init?.method === 'POST') {
        applicants = [{ userId: bob.id, username: bob.username, rating: 1920, status: 'pending', matchId: null }];
        return Promise.resolve(jsonResponse({ ok: true }));
      }
      if (url.endsWith(`/api/simuls/sim-1/accept/${bob.id}`) && init?.method === 'POST') {
        applicants = applicants.map((a) => (a.userId === bob.id ? { ...a, status: 'accepted' } : a));
        return Promise.resolve(jsonResponse({ ok: true }));
      }
      if (url.endsWith('/api/simuls/sim-1/start') && init?.method === 'POST') {
        simulStatus = 'started';
        applicants = applicants.map((a) => ({ ...a, matchId: 'match-sim-42' }));
        return Promise.resolve(jsonResponse({ ok: true }));
      }
      return Promise.resolve(jsonResponse({}));
    });
    vi.stubGlobal('fetch', fetchMock);

    // 1. Host creates simul
    const listView = await mount(
      createElement(SimulsPage, { simulId: null, currentUser: alice, onNavigate, onOpenAuth: vi.fn() }),
    );
    clickButtonByText(listView, '+ Host a Simul');
    await flush();
    const modal = listView.querySelector('[data-testid="host-simul-modal"]') as HTMLElement;
    setFieldValue(modal.querySelector('input[name="name"]') as HTMLInputElement, 'GM Exhibition');
    setFieldValue(modal.querySelector('select[name="variant"]') as HTMLSelectElement, 'kingOfTheHill');
    setFieldValue(modal.querySelector('input[name="clockExtraMinutes"]') as HTMLInputElement, '20');
    clickButtonByText(modal, 'Create Simul');
    await flush();
    expect(onNavigate).toHaveBeenCalledWith('/simuls/sim-1');

    // 2. Challenger joins simul
    const bobView = await mount(
      createElement(SimulsPage, { simulId: 'sim-1', currentUser: bob, onNavigate, onOpenAuth: vi.fn() }),
    );
    clickButtonByText(bobView, 'Join Simul');
    await flush();
    expect(bobView.textContent).toContain('Applied: pending');

    // 3. Host accepts & starts simul -> Watch/Open Game link appears
    const hostView = await mount(
      createElement(SimulsPage, { simulId: 'sim-1', currentUser: alice, onNavigate, onOpenAuth: vi.fn() }),
    );
    clickButtonByText(hostView, 'Accept');
    await flush();
    clickButtonByText(hostView, 'Start Simul (1)');
    await flush();

    const startCall = fetchMock.mock.calls.find(([u]) => String(u).endsWith('/start'));
    expect(((startCall![1] as RequestInit).headers as Record<string, string>)['X-CW-CSRF']).toBe('phase4-csrf-token-77');
    const gameLink = hostView.querySelector('a[href="/game/match-sim-42"]') as HTMLAnchorElement;
    expect(gameLink).toBeTruthy();
  });
});

describe('BroadcastsPage', () => {
  it('renders live parsed PGN boards on read-only ChessBoard and pushes owner PGN updates with CSRF', async () => {
    let games = [
      {
        index: 0,
        white: 'Carlsen',
        black: 'Nakamura',
        result: '*',
        eco: 'C65',
        event: 'Super GM',
        round: '1',
        initialFen: '',
        fen: '',
        moves: ['e4', 'e5', 'Nf3', 'Nc6'],
        pgn: '1. e4 e5 2. Nf3 Nc6 *',
      },
    ];
    let pgn = '[White "Carlsen"]\n[Black "Nakamura"]\n\n1. e4 e5 2. Nf3 Nc6 *';

    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.endsWith('/api/broadcasts/bc-1') && (!init?.method || init.method === 'GET')) {
        return Promise.resolve(
          jsonResponse({
            broadcast: {
              id: 'bc-1',
              name: 'World Rapid Relay',
              description: 'Top boards',
              ownerId: alice.id,
              ownerUsername: alice.username,
              status: 'live',
              pgn,
              games,
            },
            games,
            isOwner: true,
          }),
        );
      }
      if (url.endsWith('/api/broadcasts/bc-1/pgn') && init?.method === 'PUT') {
        const body = JSON.parse(String(init.body));
        pgn = body.pgn;
        games = [
          ...games,
          {
            index: 1,
            white: 'Firouzja',
            black: 'Caruana',
            result: '1-0',
            eco: 'B90',
            event: 'Super GM',
            round: '1',
            initialFen: '',
            fen: '',
            moves: ['e4', 'c5'],
            pgn: '1. e4 c5 1-0',
          },
        ];
        return Promise.resolve(jsonResponse({ ok: true }));
      }
      return Promise.resolve(jsonResponse({}));
    });
    vi.stubGlobal('fetch', fetchMock);

    const container = await mount(
      createElement(BroadcastsPage, { broadcastId: 'bc-1', currentUser: alice, onNavigate: vi.fn(), onOpenAuth: vi.fn() }),
    );
    expect(container.textContent).toContain('Carlsen');
    expect(container.querySelector('[data-readonly="true"]')).toBeTruthy();

    setFieldValue(
      container.querySelector('textarea[name="pgn"]') as HTMLTextAreaElement,
      '[White "Firouzja"]\n[Black "Caruana"]\n\n1. e4 c5 1-0',
    );
    clickButtonByText(container, 'Push PGN Update');
    await flush();

    const putCall = fetchMock.mock.calls.find(([, init]) => init?.method === 'PUT');
    expect(putCall).toBeTruthy();
    expect(((putCall![1] as RequestInit).headers as Record<string, string>)['X-CW-CSRF']).toBe('phase4-csrf-token-77');
    expect(container.textContent).toContain('Firouzja');
  });
});

describe('ModerationPage', () => {
  it('shows graceful Moderator access required gate on 403 and 401', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(jsonResponse({ detail: 'Forbidden' }, 403)));
    const forbidden = await mount(
      createElement(ModerationPage, { currentUser: bob, onNavigate: vi.fn(), onOpenAuth: vi.fn() }),
    );
    expect(forbidden.querySelector('[data-testid="mod-access-denied"]')?.textContent).toContain(
      'Moderator access required',
    );

    const onOpenAuth = vi.fn();
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(jsonResponse({ detail: 'Unauthorized' }, 401)));
    const unauth = await mount(
      createElement(ModerationPage, { currentUser: null, onNavigate: vi.fn(), onOpenAuth }),
    );
    expect(unauth.textContent).toContain('Moderator access required');
    clickButtonByText(unauth, 'Sign In');
    expect(onOpenAuth).toHaveBeenCalledWith('login');
  });

  it('orders fair-play queue by triage severity, renders stats/source, and resolves reports with CSRF', async () => {
    let reports = [
      {
        id: 'rep-low',
        reporterUsername: 'AliceGM',
        targetUserId: 'u-3',
        targetUsername: 'CleanPlayer',
        matchId: 'm-1',
        category: 'cheat',
        note: 'Suspect opening',
        status: 'open',
        triage: { verdict: 'likely_clean', confidence: 0.91, source: 'jev', reasons: ['Normal timing variance'] },
        stats: { acpl: 42.3, accuracy: 81.2, instantMoves: 0, blurCount: 0, movesCount: 38 },
        createdAt: 1765000001000,
      },
      {
        id: 'rep-high',
        reporterUsername: 'BobIM',
        targetUserId: 'u-9',
        targetUsername: 'EngineSuspect',
        matchId: 'm-99',
        category: 'cheat',
        note: 'Zero mistakes with constant 2s moves',
        status: 'open',
        triage: {
          verdict: 'review_high_engine',
          confidence: 0.88,
          source: 'jev',
          reasons: ['Very low ACPL (7.4)', 'High blur count (6)'],
        },
        stats: { acpl: 7.4, accuracy: 98.5, instantMoves: 11, blurCount: 6, movesCount: 34 },
        createdAt: 1765000000000,
      },
      {
        id: 'rep-sand',
        reporterUsername: 'AliceGM',
        targetUserId: 'u-5',
        targetUsername: 'Tanker99',
        matchId: null,
        category: 'sandbagging',
        note: 'Resigned 5 games on move 2',
        status: 'open',
        triage: { verdict: 'sandbagging', confidence: 0.76, source: 'fallback', reasons: ['Rapid resign pattern'] },
        stats: { acpl: null, accuracy: null, instantMoves: 2, blurCount: 0 },
        createdAt: 1765000002000,
      },
    ];

    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.includes('/api/mod/queue')) {
        return Promise.resolve(jsonResponse({ reports }));
      }
      if (url.endsWith('/api/mod/reports/rep-high/resolve') && init?.method === 'POST') {
        reports = reports.filter((r) => r.id !== 'rep-high');
        return Promise.resolve(jsonResponse({ report: { id: 'rep-high', status: 'resolved', decision: 'mark_fair_play' } }));
      }
      return Promise.resolve(jsonResponse({}));
    });
    vi.stubGlobal('fetch', fetchMock);

    const onNavigate = vi.fn();
    const container = await mount(
      createElement(ModerationPage, { currentUser: modUser, onNavigate, onOpenAuth: vi.fn() }),
    );

    const cards = Array.from(container.querySelectorAll('.mod-report-card'));
    expect(cards.map((c) => c.getAttribute('data-verdict'))).toEqual([
      'review_high_engine',
      'sandbagging',
      'likely_clean',
    ]);
    expect(cards[0].textContent).toContain('88%');
    expect(cards[0].textContent).toContain('jev');
    expect(cards[0].textContent).toContain('7.4');
    expect(cards[0].textContent).toContain('98.5%');
    expect(cards[1].textContent).toContain('fallback');

    // Add note and click Mark Fair-Play on top report
    const noteInput = cards[0].querySelector('input[type="text"]') as HTMLInputElement;
    setFieldValue(noteInput, 'Confirmed via manual review');
    clickButtonByText(cards[0] as HTMLElement, 'Mark Fair-Play');
    await flush();

    const resolveCall = fetchMock.mock.calls.find(([u]) => String(u).endsWith('/rep-high/resolve'));
    expect(resolveCall).toBeTruthy();
    const resolveInit = resolveCall![1] as RequestInit;
    expect((resolveInit.headers as Record<string, string>)['X-CW-CSRF']).toBe('phase4-csrf-token-77');
    expect(JSON.parse(String(resolveInit.body))).toEqual({
      decision: 'mark_fair_play',
      note: 'Confirmed via manual review',
    });
  });
});

describe('Header Phase 4 navigation & MOD link', () => {
  it('exposes Tournaments, Studies, Community menu (Teams/Simuls/Broadcasts) and MOD Moderation link', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes('/auth/me')) {
          return Promise.resolve(
            jsonResponse({
              authenticated: true,
              user: { ...modUser, bio: '', country: null, createdAt: 1, lastSeenAt: 1 },
              csrfToken: 'phase4-csrf-token-77',
            }),
          );
        }
        return Promise.resolve(jsonResponse({ challenges: [] }));
      }),
    );

    const onNavigatePath = vi.fn();
    const container = await mount(
      createElement(
        AccountProvider,
        null,
        createElement(Header, { onOpenAuth: vi.fn(), onNavigatePath, activePhase4Section: 'teams' }),
      ),
    );

    const navLabels = Array.from(container.querySelectorAll('.top-nav-item')).map((el) => el.textContent?.trim());
    expect(navLabels).toEqual(expect.arrayContaining(['Play', 'Puzzles', 'Tournaments', 'Studies', 'TV', 'Players', 'Analysis']));

    clickButtonByText(container, 'Tournaments');
    expect(onNavigatePath).toHaveBeenCalledWith('/tournaments');

    clickButtonByText(container, 'Community');
    await flush();
    expect(container.textContent).toContain('Teams');
    expect(container.textContent).toContain('Simuls');
    expect(container.textContent).toContain('Broadcasts');
    clickButtonByText(container, 'Simuls');
    expect(onNavigatePath).toHaveBeenCalledWith('/simuls');

    // MOD user menu includes Moderation -> /mod
    const userBtn = container.querySelector('.header-user-btn') as HTMLButtonElement;
    expect(userBtn).toBeTruthy();
    act(() => {
      userBtn.click();
    });
    await flush();
    clickButtonByText(container, 'Moderation');
    expect(onNavigatePath).toHaveBeenCalledWith('/mod');
  });

  it('exposes Learn menu (Board Editor -> /editor, Puzzle Racer -> /puzzles/racer) and live Inbox unread badge', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn((input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes('/auth/me')) {
          return Promise.resolve(
            jsonResponse({
              authenticated: true,
              user: { ...alice, bio: '', country: null, createdAt: 1, lastSeenAt: 1 },
              csrfToken: 'phase5-csrf-token-88',
            }),
          );
        }
        if (url.includes('/inbox/unread-count')) {
          return Promise.resolve(jsonResponse({ unread: 2 }));
        }
        return Promise.resolve(jsonResponse({ challenges: [] }));
      }),
    );

    const onNavigatePath = vi.fn();
    const container = document.createElement('div');
    document.body.appendChild(container);
    const root = createRoot(container);
    mounted.push({ root, container });

    await act(async () => {
      root.render(
        createElement(
          AccountProvider,
          null,
          createElement(Header, { onOpenAuth: vi.fn(), onNavigatePath }),
        ),
      );
    });
    await flush(10);

    // Live unread badge hydrated from GET /api/inbox/unread-count
    const inboxBtn = container.querySelector('[data-testid="header-inbox-btn"]') as HTMLButtonElement;
    expect(inboxBtn).toBeTruthy();
    expect(container.querySelector('[data-testid="header-inbox-badge"]')?.textContent).toBe('2');

    // Incoming WS `scidb:inbox-message` increments unread count live
    act(() => {
      window.dispatchEvent(
        new CustomEvent('scidb:inbox-message', {
          detail: { message: { id: 'dm-1', senderId: bob.id, senderUsername: bob.username, body: 'Rematch?' } },
        }),
      );
    });
    await flush();
    expect(container.querySelector('[data-testid="header-inbox-badge"]')?.textContent).toBe('3');

    // Clicking Inbox navigates to /inbox
    act(() => {
      inboxBtn.click();
    });
    expect(onNavigatePath).toHaveBeenCalledWith('/inbox');

    // Syncing unread count back to 0 hides the badge
    await act(async () => {
      root.render(
        createElement(
          AccountProvider,
          null,
          createElement(Header, {
            onOpenAuth: vi.fn(),
            onNavigatePath,
            inboxUnreadSync: { count: 0, seq: 1 },
          }),
        ),
      );
    });
    await flush();
    expect(container.querySelector('[data-testid="header-inbox-badge"]')).toBeNull();

    // Learn dropdown includes Board Editor (/editor) and Puzzle Racer (/puzzles/racer)
    clickButtonByText(container, 'Learn');
    await flush();
    expect(container.textContent).toContain('Board Editor');
    expect(container.textContent).toContain('Puzzle Racer');
    clickButtonByText(container, 'Board Editor');
    expect(onNavigatePath).toHaveBeenCalledWith('/editor');

    clickButtonByText(container, 'Learn');
    await flush();
    clickButtonByText(container, 'Puzzle Racer');
    expect(onNavigatePath).toHaveBeenCalledWith('/puzzles/racer');
  });
});

describe('Phase 5 Branching Variation-Tree StudyEditor', () => {
  it('hydrates nested variations & shapes, advances matching existing move without truncating mainline, and saves recursive PGN with [%csl]/[%cal]', async () => {
    let savedChapter: Record<string, unknown> = {
      id: 'ch-hyd',
      studyId: 'st-hyd',
      orderIndex: 0,
      name: 'Openings',
      initialFen: null,
      orientation: 'white',
      pgn: '1. e4 e5 (1... c5 2. Nf3) 2. Nf3 *',
      nodes: [
        { id: 'n1', ply: 1, san: 'e4', uci: 'e2e4', fen: '', nags: [], comment: '', shapes: [], variations: [] },
        {
          id: 'n2',
          ply: 2,
          san: 'e5',
          uci: 'e7e5',
          fen: '',
          nags: [],
          comment: '',
          shapes: [{ brush: 'green', orig: 'e5' }],
          variations: [
            [
              {
                id: 'v1',
                ply: 2,
                san: 'c5',
                comment: 'Sicilian',
                nags: [5],
                shapes: [{ brush: 'red', orig: 'c7', dest: 'c5' }],
                variations: [],
              },
              { id: 'v2', ply: 3, san: 'Nf3', comment: '', nags: [], shapes: [], variations: [] },
            ],
          ],
        },
        { id: 'n3', ply: 3, san: 'Nf3', uci: 'g1f3', fen: '', nags: [], comment: '', shapes: [], variations: [] },
      ],
    };

    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.endsWith('/api/studies/st-hyd') && (!init?.method || init.method === 'GET')) {
        return Promise.resolve(
          jsonResponse({
            study: {
              id: 'st-hyd',
              name: 'Prep',
              description: '',
              ownerId: alice.id,
              ownerUsername: alice.username,
              visibility: 'public',
              isOwner: true,
              chapters: [savedChapter],
            },
          }),
        );
      }
      if (url.endsWith('/api/studies/st-hyd/chapters/ch-hyd') && init?.method === 'PATCH') {
        const body = JSON.parse(String(init.body));
        savedChapter = { ...savedChapter, ...body };
        return Promise.resolve(jsonResponse({ chapter: savedChapter }));
      }
      return Promise.resolve(jsonResponse({}));
    });
    vi.stubGlobal('fetch', fetchMock);

    const container = await mount(
      createElement(StudiesPage, { studyId: 'st-hyd', currentUser: alice, onNavigate: vi.fn(), onOpenAuth: vi.fn() }),
    );

    // Hydrated variation renders cleanly with ( 1… c5!? Sicilian 2. Nf3 )
    const varBlock = container.querySelector('.study-variation-line') as HTMLElement;
    expect(varBlock).toBeTruthy();
    expect(varBlock.textContent).toContain('c5');
    expect(varBlock.textContent).toContain('!?');
    expect(varBlock.textContent).toContain('Sicilian');
    expect(varBlock.textContent).toContain('Nf3');

    // Jump back to ply 1 (1. e4) and play the EXISTING mainline move 1... e5 -> must advance without losing 2. Nf3
    act(() => {
      (container.querySelector('button[data-ply="1"]') as HTMLButtonElement).click();
    });
    await flush();
    act(() => {
      (container.querySelector('[data-square="e7"]') as HTMLElement).click();
    });
    act(() => {
      (container.querySelector('[data-square="e5"]') as HTMLElement).click();
    });
    await flush();

    // Mainline still has ply 3 (Nf3) and selected ply 2 shows its hydrated green circle on e5
    expect(container.querySelector('button[data-ply="3"]')?.textContent).toContain('Nf3');
    expect(container.textContent).toContain('● e5');

    // Add a blue circle on d4, then Save Chapter and inspect recursive PGN + shapes payload
    setFieldValue(container.querySelector('select[aria-label="Shape color"]') as HTMLSelectElement, 'blue');
    setFieldValue(container.querySelector('input[aria-label="Shape from square"]') as HTMLInputElement, 'd4');
    clickButtonByText(container, '+ Shape');
    await flush();
    expect(container.textContent).toContain('● d4');

    clickButtonByText(container, 'Save Chapter');
    await flush();

    const patchCall = fetchMock.mock.calls.find(([, init]) => init?.method === 'PATCH');
    expect(patchCall).toBeTruthy();
    const patchBody = JSON.parse(String((patchCall![1] as RequestInit).body));
    expect(patchBody.pgn).toContain('[%csl Ge5,Bd4]');
    expect(patchBody.pgn).toContain('( 1... c5 $5 {[%cal Rc7c5] Sicilian} 2. Nf3 )');
    expect(patchBody.pgn).toContain('2. Nf3 *');
  });

  it('branches an alternative move into a sub-variation, appends inside it, saves recursive nodes/shapes, promotes to mainline, and deletes variations', async () => {
    let savedChapter: Record<string, unknown> = {
      id: 'ch-1',
      studyId: 'st-var',
      orderIndex: 0,
      name: 'King Pawn',
      initialFen: null,
      orientation: 'white',
      pgn: '1. e4 e5 2. Nf3 *',
      nodes: [
        { id: 'n1', ply: 1, san: 'e4', uci: 'e2e4', fen: '', nags: [], comment: '', shapes: [], variations: [] },
        { id: 'n2', ply: 2, san: 'e5', uci: 'e7e5', fen: '', nags: [], comment: '', shapes: [], variations: [] },
        { id: 'n3', ply: 3, san: 'Nf3', uci: 'g1f3', fen: '', nags: [], comment: '', shapes: [], variations: [] },
      ],
    };

    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.endsWith('/api/studies/st-var') && (!init?.method || init.method === 'GET')) {
        return Promise.resolve(
          jsonResponse({
            study: {
              id: 'st-var',
              name: 'Branching Lab',
              description: 'Variations test',
              ownerId: alice.id,
              ownerUsername: alice.username,
              visibility: 'public',
              isOwner: true,
              chapters: [savedChapter],
            },
          }),
        );
      }
      if (url.endsWith('/api/studies/st-var/chapters/ch-1') && init?.method === 'PATCH') {
        const body = JSON.parse(String(init.body));
        savedChapter = { ...savedChapter, ...body };
        return Promise.resolve(jsonResponse({ chapter: savedChapter }));
      }
      return Promise.resolve(jsonResponse({}));
    });
    vi.stubGlobal('fetch', fetchMock);

    const container = await mount(
      createElement(StudiesPage, { studyId: 'st-var', currentUser: alice, onNavigate: vi.fn(), onOpenAuth: vi.fn() }),
    );

    const clickSquare = (sq: string) => {
      const el = container.querySelector(`[data-square="${sq}"]`) as HTMLElement;
      expect(el, `Expected square ${sq}`).toBeTruthy();
      act(() => {
        el.click();
      });
    };

    // Jump back to ply 1 (1. e4), where mainline next move is 1... e5
    const ply1Btn = container.querySelector('button[data-ply="1"]') as HTMLButtonElement;
    expect(ply1Btn).toBeTruthy();
    act(() => {
      ply1Btn.click();
    });
    await flush();

    // Play alternative move 1... c5 on the real ChessBoard -> creates sub-variation ( 1... c5 )
    clickSquare('c7');
    clickSquare('c5');
    await flush();

    const varBlock = container.querySelector('.study-variation-line') as HTMLElement;
    expect(varBlock).toBeTruthy();
    expect(varBlock.textContent).toContain('(');
    expect(varBlock.textContent).toContain('c5');
    expect(varBlock.textContent).toContain(')');

    // Add comment and green arrow e2->e4 on 1... c5
    setFieldValue(container.querySelector('textarea[aria-label="Move comment"]') as HTMLTextAreaElement, 'Sicilian sideline');
    setFieldValue(container.querySelector('input[aria-label="Shape from square"]') as HTMLInputElement, 'e2');
    setFieldValue(container.querySelector('input[aria-label="Shape to square"]') as HTMLInputElement, 'e4');
    clickButtonByText(container, '+ Shape');
    await flush();
    expect(container.textContent).toContain('e2→e4');

    // Play continuation 2. Nf3 inside the variation!
    clickSquare('g1');
    clickSquare('f3');
    await flush();
    expect(container.querySelector('.study-variation-line')?.textContent).toContain('Nf3');

    // Save Chapter -> verifies recursive nodes + shapes + recursive PGN are sent in PATCH
    clickButtonByText(container, 'Save Chapter');
    await flush();

    const patchCall = fetchMock.mock.calls.find(([, init]) => init?.method === 'PATCH');
    expect(patchCall).toBeTruthy();
    const patchBody = JSON.parse(String((patchCall![1] as RequestInit).body));
    expect(patchBody.nodes).toHaveLength(3);
    expect(patchBody.nodes[1].san).toBe('e5');
    expect(patchBody.nodes[1].variations).toHaveLength(1);
    expect(patchBody.nodes[1].variations[0][0].san).toBe('c5');
    expect(patchBody.nodes[1].variations[0][0].comment).toBe('Sicilian sideline');
    expect(patchBody.nodes[1].variations[0][0].shapes).toEqual([{ brush: 'green', orig: 'e2', dest: 'e4' }]);
    expect(patchBody.nodes[1].variations[0][1].san).toBe('Nf3');
    expect(patchBody.pgn).toContain('( 1... c5 {[%cal Ge2e4] Sicilian sideline} 2. Nf3 )');

    // Promote variation (c5) to mainline -> c5 becomes mainline ply 2, e5 becomes variation
    const promoteBtn = container.querySelector('button[aria-label="Promote variation c5 to mainline"]') as HTMLButtonElement;
    expect(promoteBtn).toBeTruthy();
    act(() => {
      promoteBtn.click();
    });
    await flush();

    const mainlinePly2 = container.querySelector('button[data-ply="2"]') as HTMLButtonElement;
    expect(mainlinePly2?.textContent).toContain('c5');
    expect(container.querySelector('.study-variation-line')?.textContent).toContain('e5');

    // Delete the e5 variation -> no variations remain
    const deleteBtn = container.querySelector('button[aria-label="Delete variation e5"]') as HTMLButtonElement;
    expect(deleteBtn).toBeTruthy();
    act(() => {
      deleteBtn.click();
    });
    await flush();
    expect(container.querySelector('.study-variation-line')).toBeNull();
  });
});
