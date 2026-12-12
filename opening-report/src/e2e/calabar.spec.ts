import { test, expect, type Page } from '@playwright/test';

const BASE_URL = process.env.PLAYWRIGHT_BASE_URL || 'http://localhost:8765';
const API_URL = process.env.CALABAR_API_URL || 'http://127.0.0.1:5001';

interface SignedGuest {
  guestId: string;
  guestToken: string;
  name: string;
}

async function openPlay(page: Page): Promise<void> {
  await page.goto(BASE_URL);
  await page.waitForSelector('#app-header');
  await page.locator('.top-nav-item', { hasText: 'Play' }).click();
  await page.waitForSelector('#play-center.play-workspace');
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

test.describe('Calabar board-first workspace', () => {
  test('Play is a full board-centered mode at desktop and narrow widths (including <=720px nav)', async ({ page }, testInfo) => {
    const errors: string[] = [];
    page.on('pageerror', (e) => errors.push(String(e)));
    await openPlay(page);
    await expect(page.locator('#play-center.play-workspace')).toBeVisible();
    await expect(page.locator('.modal')).toHaveCount(0);
    await expect(page.locator('#play-center .play-board-side .scidb-board')).toBeVisible();
    await expect(page.locator('#play-center .play-board-aside .seek-lobby')).toBeVisible();
    const desktopCreate = await page.locator('#play-center .primary-btn:has-text("Create seek")').boundingBox();
    expect(desktopCreate).not.toBeNull();
    expect(desktopCreate!.x + desktopCreate!.width).toBeLessThanOrEqual(page.viewportSize()!.width);
    await page.screenshot({ path: testInfo.outputPath('calabar-play-workspace.png'), fullPage: true });

    await page.setViewportSize({ width: 640, height: 1000 });
    await expect(page.locator('.top-nav-item', { hasText: 'Play' })).toBeVisible();
    await expect(page.locator('#play-center .play-board-side .scidb-board')).toBeVisible();
    await expect(page.locator('#play-center .primary-btn:has-text("Create seek")')).toBeVisible();
    const narrowBoard = await page.locator('#play-center .play-board-side .scidb-board').boundingBox();
    expect(narrowBoard).not.toBeNull();
    expect(narrowBoard!.y).toBeLessThan(320);
    const createButton = await page.locator('#play-center .primary-btn:has-text("Create seek")').boundingBox();
    expect(createButton).not.toBeNull();
    expect(createButton!.x + createButton!.width).toBeLessThanOrEqual(640);
    await page.screenshot({ path: testInfo.outputPath('calabar-play-narrow.png'), fullPage: true });
    expect(errors).toEqual([]);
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

      await openPlay(pageA);
      await openPlay(pageB);
      const acceptResponse = pageB.waitForResponse((r) => r.url().endsWith(`/api/play/seek/${seek.id}/accept`));
      await pageB.locator(`#play-center .seek-row:has-text("${seek.owner.name}") .small-btn`).click();
      const match = await (await acceptResponse).json();
      await pageA.waitForSelector('#play-center .play-board-panel .scidb-board');
      await pageB.waitForSelector('#play-center .play-board-panel .scidb-board');

      await clickSquare(pageA, 'd1');
      await clickSquare(pageA, 'h1');
      for (const page of [pageA, pageB]) {
        await expect(page.locator('#play-center .scidb-move-list')).toContainText('O-O', { timeout: 10_000 });
        await expect(page.locator('#play-center [data-square="g1"] .scidb-piece.white')).toHaveText('♚');
        await expect(page.locator('#play-center [data-square="f1"] .scidb-piece.white')).toHaveText('♜');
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
      await openPlay(pageA);
      await openPlay(pageB);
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
      await expect(pageA.locator('#play-center [data-square="d1"] .scidb-piece.white')).toHaveText('♚');
      await expect(pageA.locator('#play-center [data-square="h1"] .scidb-piece.white')).toHaveText('♜');
    } finally {
      await contextA.close();
      await contextB.close();
    }
  });
});
