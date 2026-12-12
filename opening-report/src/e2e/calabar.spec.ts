import { test, expect, type Page } from '@playwright/test';

const BASE_URL = process.env.PLAYWRIGHT_BASE_URL || 'http://localhost:8765';
const API_URL = process.env.CALABAR_API_URL || 'http://127.0.0.1:5001';

interface SignedGuest {
  guestId: string;
  guestToken: string;
  name: string;
}

async function openPlayLobby(page: Page): Promise<void> {
  await page.goto(BASE_URL);
  await page.waitForSelector('#app-header');
  await page.waitForSelector('#play-center.play-workspace');
}

async function openLobbyTab(page: Page): Promise<void> {
  await page.locator('#play-center .lobby-tab', { hasText: 'Lobby' }).click();
  await page.waitForSelector('#play-center .seek-lobby');
}

async function clickSquare(page: Page, square: string): Promise<void> {
  await page.locator(`#play-center [data-square="${square}"]`).click();
}

async function mintSignedGuest(page: Page): Promise<SignedGuest> {
  const resp = await page.request.post(`${API_URL}/api/play/guest`);
  expect(resp.ok()).toBeTruthy();
  const guest = (await resp.json()) as SignedGuest;
  await page.addInitScript((g) => {
    sessionStorage.setItem('scidb-play-guest-id', g.guestId);
    sessionStorage.setItem('scidb-play-guest-token', g.guestToken);
    if (g.name) sessionStorage.setItem('scidb-play-guest-name', g.name);
  }, guest);
  return guest;
}

test.describe('Phase 1 Lichess ICS Play & Analysis Workspace', () => {
  test('default / landing renders Lichess Play Lobby with 12-tile Quick Pairing grid at desktop & mobile <=720px', async ({ page }, testInfo) => {
    const errors: string[] = [];
    page.on('pageerror', (e) => errors.push(String(e)));

    await openPlayLobby(page);
    await expect(page.locator('#play-center.play-workspace')).toBeVisible();
    await expect(page.locator('.modal')).toHaveCount(0);
    await expect(page.locator('#play-center .quick-pairing-grid .qp-tile')).toHaveCount(12);
    await expect(page.locator('#play-center .play-board-side .scidb-board')).toBeVisible();
    await expect(page.locator('#play-center .lobby-cta-btn', { hasText: 'Create a game' })).toBeVisible();
    await expect(page.locator('#play-center .lobby-cta-btn', { hasText: 'Play with a friend' })).toBeVisible();
    await expect(page.locator('#play-center .lobby-cta-btn', { hasText: 'Play with the computer' })).toBeVisible();

    await page.screenshot({ path: testInfo.outputPath('calabar-play-lobby-desktop.png'), fullPage: true });

    await page.setViewportSize({ width: 640, height: 1000 });
    await expect(page.locator('.top-nav-item', { hasText: 'Play' })).toBeVisible();
    await expect(page.locator('.top-nav-item', { hasText: 'TV' })).toBeVisible();
    await expect(page.locator('.top-nav-item', { hasText: 'Analysis' })).toBeVisible();
    await expect(page.locator('#play-center .quick-pairing-grid .qp-tile')).toHaveCount(12);
    const gridBox = await page.locator('#play-center .quick-pairing-grid').boundingBox();
    expect(gridBox).not.toBeNull();
    expect(gridBox!.x + gridBox!.width).toBeLessThanOrEqual(640);
    await page.screenshot({ path: testInfo.outputPath('calabar-play-narrow.png'), fullPage: true });
    expect(errors).toEqual([]);
  });

  test('Quick Pairing auto-matches two players, supports +15s, Takeback, Chat, Resign, Rematch, PGN, and Computer Analysis', async ({ browser }) => {
    const contextA = await browser.newContext();
    const contextB = await browser.newContext();
    try {
      const pageA = await contextA.newPage();
      const pageB = await contextB.newPage();
      await openPlayLobby(pageA);
      await openPlayLobby(pageB);

      // Player A joins 5+3 Blitz pool, Player B joins 5+3 Blitz pool -> auto-paired!
      await pageA.locator('#play-center [data-preset="5+3"]').click();
      await expect(pageA.locator('.pool-searching-banner')).toBeVisible({ timeout: 5_000 });

      await pageB.locator('#play-center [data-preset="5+3"]').click();
      await pageA.waitForSelector('#play-center .play-board-panel .clock-widget', { timeout: 10_000 });
      await pageB.waitForSelector('#play-center .play-board-panel .clock-widget', { timeout: 10_000 });

      // Identify White and Black.
      const colorA = (await pageA.locator('#play-center .clock-row.mine .clock-side').textContent())?.trim();
      const white = colorA === 'White' ? pageA : pageB;
      const black = colorA === 'White' ? pageB : pageA;

      // White plays 1. e4, Black plays 1... e5.
      await clickSquare(white, 'e2');
      await clickSquare(white, 'e4');
      await expect(black.locator('#play-center .scidb-move-list')).toContainText('e4', { timeout: 10_000 });

      // Give +15s and send a live chat message.
      await white.locator('#play-center .add-time-btn').click();
      await white.locator('#play-center input[aria-label="Chat message"]').fill('glhf!');
      await white.locator('#play-center .match-chat-form button[type="submit"]').click();
      await expect(black.locator('#play-center .match-chat-messages')).toContainText('glhf!', { timeout: 10_000 });

      // Casual Takeback: White proposes, Black accepts -> move list empties.
      await white.locator('#play-center .takeback-btn').click();
      await expect(black.locator('#play-center .offer-prompt')).toContainText('takeback', { timeout: 10_000 });
      await black.locator('#play-center .offer-banner button', { hasText: 'Accept' }).click();
      await expect(white.locator('#play-center .scidb-move-list .move-cell')).toHaveCount(0, { timeout: 10_000 });

      // Play 1. e4 e5, then White resigns -> post-game bar stays visible with Rematch, PGN, Computer Analysis!
      await clickSquare(white, 'e2');
      await clickSquare(white, 'e4');
      await expect(black.locator('#play-center .scidb-move-list')).toContainText('e4', { timeout: 10_000 });
      await clickSquare(black, 'e7');
      await clickSquare(black, 'e5');
      await expect(white.locator('#play-center .scidb-move-list')).toContainText('e5', { timeout: 10_000 });

      white.once('dialog', (d) => d.accept());
      await white.locator('#play-center .resign-btn').click();
      await expect(white.locator('#play-center .play-result')).toContainText('resignation', { timeout: 10_000 });
      await expect(white.locator('#play-center .match-controls.post-game .rematch-btn')).toBeVisible();
      await expect(white.locator('#play-center .pgn-download-btn')).toBeVisible();

      // Request Post-Game Computer Analysis and wait for results.
      await white.locator('#play-center .request-review-btn').click();
      await expect(white.locator('#play-center .review-accuracy-grid')).toBeVisible({ timeout: 30_000 });
    } finally {
      await contextA.close();
      await contextB.close();
    }
  });

  test('Direct Friend Challenge (/challenge/:id) pairs two players and launches game', async ({ browser }) => {
    const contextA = await browser.newContext();
    const contextB = await browser.newContext();
    try {
      const pageA = await contextA.newPage();
      const pageB = await contextB.newPage();
      await openPlayLobby(pageA);

      await pageA.locator('#play-center .lobby-cta-btn', { hasText: 'Play with a friend' }).click();
      await pageA.locator('dialog.play-dialog button[type="submit"]').click();
      await pageA.waitForURL(/\/challenge\/.+/, { timeout: 10_000 });
      const challengeUrl = pageA.url();

      await pageB.goto(challengeUrl);
      await pageB.locator('.accept-challenge-btn').click();
      await pageA.waitForURL(/\/game\/.+/, { timeout: 10_000 });
      await pageB.waitForURL(/\/game\/.+/, { timeout: 10_000 });
      await expect(pageA.locator('#play-center .play-board-panel .scidb-board')).toBeVisible();
      await expect(pageB.locator('#play-center .play-board-panel .scidb-board')).toBeVisible();
    } finally {
      await contextA.close();
      await contextB.close();
    }
  });

  test('Play vs Stockfish AI replies automatically to 1. e4', async ({ page }) => {
    await openPlayLobby(page);
    await page.locator('#play-center .lobby-cta-btn', { hasText: 'Play with the computer' }).click();
    await page.locator('dialog.play-dialog [data-level="1"]').click();
    await page.locator('dialog.play-dialog button[type="submit"]').click();
    await page.waitForURL(/\/game\/.+/, { timeout: 10_000 });
    await page.waitForSelector('#play-center .play-board-panel .scidb-board');

    await clickSquare(page, 'e2');
    await clickSquare(page, 'e4');
    // Wait for Stockfish Level 1 reply (2 plies in move list).
    await expect(page.locator('#play-center .scidb-move-list .move-cell')).toHaveCount(2, { timeout: 15_000 });
  });

  test('Chess960 native castling round-trips to both boards', async ({ browser }, testInfo) => {
    const contextA = await browser.newContext();
    const contextB = await browser.newContext();
    try {
      const pageA = await contextA.newPage();
      const pageB = await contextB.newPage();
      const guestA = await mintSignedGuest(pageA);

      const created = await pageA.request.post(`${API_URL}/api/play/seek`, {
        headers: { 'X-Play-Guest-Token': guestA.guestToken },
        data: {
          timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
          rated: false,
          variant: 'chess960',
          color: 'w',
          startFen: 'r4k1r/8/8/8/8/8/8/R2K3R w KQkq - 0 1',
        },
      });
      expect(created.ok()).toBeTruthy();
      const seek = await created.json();

      await openPlayLobby(pageA);
      await openPlayLobby(pageB);
      await openLobbyTab(pageB);
      const acceptResponse = pageB.waitForResponse((r) => r.url().endsWith(`/api/play/seek/${seek.id}/accept`));
      await pageB.locator(`#play-center .seek-row:has-text("${seek.owner.name}") .small-btn`).click();
      const match = await (await acceptResponse).json();
      await pageA.waitForSelector('#play-center .play-board-panel .scidb-board');
      await pageB.waitForSelector('#play-center .play-board-panel .scidb-board');

      await clickSquare(pageA, 'd1');
      await clickSquare(pageA, 'h1');
      for (const page of [pageA, pageB]) {
        await expect(page.locator('#play-center .scidb-move-list')).toContainText('O-O', { timeout: 10_000 });
        await expect(page.locator('#play-center [data-square="g1"] .scidb-piece.white')).toBeVisible();
        await expect(page.locator('#play-center [data-square="f1"] .scidb-piece.white')).toBeVisible();
        await expect(page.locator('#play-center [data-square="d1"] .scidb-piece')).toHaveCount(0);
        await expect(page.locator('#play-center [data-square="h1"] .scidb-piece')).toHaveCount(0);
      }

      const movesResponse = await pageA.request.get(`${API_URL}/api/play/match/${match.id}/moves`, {
        headers: { 'X-Play-Guest-Token': guestA.guestToken },
      });
      expect(movesResponse.ok()).toBeTruthy();
      const moves = await movesResponse.json();
      expect(moves).toHaveLength(1);
      expect(moves[0].san).toBe('O-O');
      expect(moves[0].fen).toContain('R4RK1 b kq');
      await pageA.screenshot({ path: testInfo.outputPath('calabar-chess960-castled.png'), fullPage: true });
    } finally {
      await contextA.close();
      await contextB.close();
    }
  });

  test('native rejection rolls back an optimistic Chess960 castle without falling back to mock', async ({ browser }) => {
    const contextA = await browser.newContext();
    const contextB = await browser.newContext();
    try {
      const pageA = await contextA.newPage();
      const pageB = await contextB.newPage();
      const guestA = await mintSignedGuest(pageA);

      const created = await pageA.request.post(`${API_URL}/api/play/seek`, {
        headers: { 'X-Play-Guest-Token': guestA.guestToken },
        data: {
          timeControl: { kind: 'blitz', baseSeconds: 180, incrementSeconds: 2 },
          rated: false,
          variant: 'chess960',
          color: 'w',
          startFen: 'r4k1r/5r2/8/8/8/8/8/R2K3R w KQkq - 0 1',
        },
      });
      expect(created.ok()).toBeTruthy();
      const seek = await created.json();
      await openPlayLobby(pageA);
      await openPlayLobby(pageB);
      await openLobbyTab(pageB);
      const acceptResponse = pageB.waitForResponse((r) => r.url().endsWith(`/api/play/seek/${seek.id}/accept`));
      await pageB.locator(`#play-center .seek-row:has-text("${seek.owner.name}") .small-btn`).click();
      const match = await (await acceptResponse).json();
      await pageA.waitForSelector('#play-center .play-board-panel .scidb-board');

      const rejected = pageA.waitForResponse((r) => r.url().endsWith(`/api/play/match/${match.id}/move`));
      await clickSquare(pageA, 'd1');
      await clickSquare(pageA, 'h1');
      expect((await rejected).status()).toBe(400);
      await expect(pageA.locator('#workspace-toast')).toContainText('Move rejected');
      await expect(pageA.locator('#workspace-toast')).not.toContainText('match not found');
      await expect(pageA.locator('#play-center .scidb-move-list')).toContainText('Start position');
      await expect(pageA.locator('#play-center [data-square="d1"] .scidb-piece.white')).toBeVisible();
      await expect(pageA.locator('#play-center [data-square="h1"] .scidb-piece.white')).toBeVisible();
    } finally {
      await contextA.close();
      await contextB.close();
    }
  });

  test('Phase 2 Account registration unlocks Rated Quick Pairing, Profile, and Players routes', async ({ page }) => {
    const handle = `pw_e2e_${Date.now().toString(36).slice(-6)}`;
    await openPlayLobby(page);

    await page.locator('#app-header .header-signup-btn').click();
    await page.locator('dialog.auth-dialog #auth-reg-username').fill(handle);
    await page.locator('dialog.auth-dialog #auth-reg-password').fill('chesswiz1234');
    await page.locator('dialog.auth-dialog button[type="submit"]').click();

    await expect(page.locator('#app-header .header-user-handle')).toContainText(`@${handle}`, { timeout: 10_000 });
    const ratedPill = page.locator('#play-center .qp-pill', { hasText: 'Rated' });
    await expect(ratedPill).toBeEnabled();

    await page.locator('.top-nav-item', { hasText: 'Players' }).click();
    await expect(page).toHaveURL(/\/players$/);

    await page.locator('#app-header .header-user-btn').click();
    await page.locator('.account-menu-popover button', { hasText: 'Profile' }).click();
    await expect(page).toHaveURL(new RegExp(`/@/${handle}$`));
  });
});
