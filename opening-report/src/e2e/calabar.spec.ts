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

test.describe('Calabar play and analysis', () => {
  test('default / landing renders the play lobby with 12-tile Quick Pairing grid at desktop & mobile <=720px', async ({ page }, testInfo) => {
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
    await expect(page.getByRole('button', { name: 'Play', exact: true })).toBeVisible();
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

test('lobby defers analysis and preserves the board, theme and workspace through navigation', async ({ page }) => {
  const errors: string[] = [];
  page.on('pageerror', e => errors.push(e.message));
  const requests: string[] = [];
  page.on('request', req => requests.push(req.url()));
  await openPlayLobby(page);
  await expect(page.locator('#board-panel')).toHaveCount(0);
  expect(requests.filter(url => /\/api\/databases$|\/assets\/(chart|AnalysisWorkspace)-/.test(url))).toEqual([]);
  await page.locator('#theme-toggle').click();
  await page.getByRole('button', { name: 'Board preferences' }).click();
  await page.locator('[data-theme-option="blue"]').click();
  await page.keyboard.press('Escape');
  await page.reload();
  await expect(page.locator('body')).toHaveAttribute('data-theme', 'light');
  await expect(page.locator('.scidb-board')).toHaveAttribute('data-board-theme', 'blue');
  await page.getByTitle('Flip board').click();
  await page.getByRole('button', { name: 'Next opening' }).click();
  await expect(page.locator('.scidb-board')).toHaveAttribute('data-flipped', 'true');
  await page.getByRole('button', { name: /Analyze Sicilian Defense/ }).click();
  await expect(page.locator('#board-panel [data-square="g5"] [data-piece="wB"]')).toBeVisible();
  await page.getByRole('button', { name: 'Play', exact: true }).click();
  await expect(page.locator('.opening-strip')).toBeVisible();
  await page.getByRole('button', { name: 'Analysis', exact: true }).click();
  await expect(page.locator('#board-panel [data-square="g5"] [data-piece="wB"]')).toBeVisible();
  expect(errors).toEqual([]);
});

test('a drag follows the pointer, cancels on Escape and commits on drop', async ({ page }) => {
  await page.goto(BASE_URL + '/analysis');
  const from = page.locator('#board-panel [data-square="e2"]');
  const to = page.locator('#board-panel [data-square="e4"]');
  await from.waitFor();
  const a = (await from.boundingBox())!;
  const b = (await to.boundingBox())!;
  for (const cancel of [true, false]) {
    await page.mouse.move(a.x + a.width / 2, a.y + a.height / 2);
    await page.mouse.down();
    await page.mouse.move(b.x + b.width / 2, b.y + b.height / 2, { steps: 15 });
    await expect(page.locator('[data-drag-ghost="wP"]')).toBeVisible();
    await expect(to).toHaveClass(/drag-over/);
    if (cancel) await page.keyboard.press('Escape');
    await page.mouse.up();
    await expect(page.locator('[data-drag-ghost], .drag-over, .dragging-origin')).toHaveCount(0);
    await expect((cancel ? from : to).locator('[data-piece="wP"]')).toBeVisible();
  }
});

test('phone pairing fits and both clocks stay above the board', async ({ page }) => {
  for (const width of [320, 390, 640, 1024, 1440]) {
    await page.setViewportSize({width, height: 844});
    if (width === 320) await openPlayLobby(page);
    const clipped = await page.evaluate(() => Array.from(document.querySelectorAll(
      '#app-header, .top-nav, .play-workspace, .quick-pairing-grid',
    )).filter(el => el.scrollWidth > el.clientWidth + 1).map(el => el.className || el.id));
    expect(clipped, String(width)).toEqual([]);
  }
  await page.setViewportSize({width: 390, height: 844});
  await page.getByRole('button', { name: 'Play with the computer' }).click();
  await page.getByRole('button', { name: 'Real time' }).click();
  await page.locator('dialog.play-dialog button[type="submit"]').click();
  await expect(page.locator('.clock-row')).toHaveCount(2);
  const board = (await page.locator('.play-board-panel .scidb-board').boundingBox())!;
  for (const clock of await page.locator('.clock-row').all()) {
    const box = (await clock.boundingBox())!;
    expect(box.y + box.height).toBeLessThanOrEqual(board.y);
    await expect(clock.locator('.play-player-name-cell')).toBeVisible();
  }
  expect(board.y + board.height).toBeLessThan(844);
});

test('touch drag moves the pawn and preserves scroll outside the playing board', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
  try {
    const page = await context.newPage();
    await page.goto(BASE_URL + '/analysis');
    const board = page.locator('#board-panel .scidb-board');
    await board.waitFor();
    const a = (await board.locator('[data-square="e2"]').boundingBox())!;
    const b = (await board.locator('[data-square="e4"]').boundingBox())!;
    const cdp = await context.newCDPSession(page);
    await cdp.send('Input.dispatchTouchEvent', {
      type: 'touchStart', touchPoints: [{ x: a.x + a.width / 2, y: a.y + a.height / 2 }],
    });
    await cdp.send('Input.dispatchTouchEvent', {
      type: 'touchMove', touchPoints: [{ x: b.x + b.width / 2, y: b.y + b.height / 2 }],
    });
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await expect(board.locator('[data-square="e4"] [data-piece="wP"]')).toBeVisible();
    await page.getByRole('button', { name: 'Play', exact: true }).click();
    await expect(page.locator('.opening-strip')).toBeVisible();
    await expect(page.locator('.lobby-board-preview [data-square="e2"]')).toHaveCSS('touch-action', 'pan-y');
  } finally {
    await context.close();
  }
});
