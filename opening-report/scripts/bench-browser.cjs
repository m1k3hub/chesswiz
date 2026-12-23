// Run against a local production preview with a disposable adapter.
// Optional CHESSGROUND_DIR points at a separately installed @lichess-org/chessground package.
const { chromium } = require('playwright');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const url = process.argv[2] || 'http://127.0.0.1:4173';
const reference = process.env.CHESSGROUND_DIR;
const viewport = { width: 1440, height: 900 };
const runs = 5;
const median = values => values.slice().sort((a,b) => a-b)[Math.floor(values.length/2)];

async function lobby(browser) {
  const page = await browser.newPage({ viewport });
  try {
    await page.addInitScript(() => {
      window.lastPaint = 0;
      window.shift = 0;
      new PerformanceObserver(list => {
        for (const e of list.getEntries()) window.lastPaint = e.startTime;
      }).observe({ type: 'largest-contentful-paint', buffered: true });
      new PerformanceObserver(list => {
        for (const e of list.getEntries()) if (!e.hadRecentInput) window.shift += e.value;
      }).observe({ type: 'layout-shift', buffered: true });
    });
    await page.goto(url);
    await page.waitForSelector('.qp-tile');
    await page.waitForTimeout(1000);
    return await page.evaluate(() => {
      const js = performance.getEntriesByType('resource').filter(e => e.name.endsWith('.js'));
      return {
        scripts: js.length,
        jsBytes: js.reduce((sum,e) => sum + e.decodedBodySize, 0),
        fcpMs: performance.getEntriesByName('first-contentful-paint')[0]?.startTime,
        lcpMs: window.lastPaint, cls: window.shift,
      };
    });
  } finally { await page.close(); }
}

async function drag(browser, dir) {
  const page = await browser.newPage({ viewport });
  try {
    if (dir) {
      await page.setContent('<div id="board" style="width:520px;height:520px"></div>');
      for (const file of ['base', 'brown', 'cburnett']) {
        await page.addStyleTag({path: join(dir, 'assets/chessground.' + file + '.css')});
      }
      const js = readFileSync(join(dir, 'dist/chessground.min.js'), 'utf8');
      await page.addScriptTag({ type: 'module', content: 'import {Chessground as init} from "data:text/javascript;base64,' +
        Buffer.from(js).toString('base64') + '"; init(document.getElementById("board"));' });
    } else {
      await page.goto(url + '/analysis');
      await page.addStyleTag({ content: '#board-panel .scidb-board-stage { width:520px!important; max-width:none!important; }' });
    }
    const board = page.locator(dir ? 'cg-board' : '#board-panel .scidb-board').first();
    await board.waitFor({state:'visible'});
    await board.scrollIntoViewIfNeeded();
    await page.waitForTimeout(450);
    const box = await board.boundingBox();
    const x = box.x + box.width * 4.5 / 8;
    const y = box.y + box.height * 6.5 / 8;
    const cdp = await page.context().newCDPSession(page);
    await cdp.send('Performance.enable');
    async function taskMs() {
      const {metrics} = await cdp.send('Performance.getMetrics');
      return metrics.find(m => m.name === 'TaskDuration').value * 1000;
    }
    await page.mouse.move(x, y);
    await page.mouse.down();
    await page.mouse.move(x, y - 9);
    await page.waitForTimeout(100);
    await page.waitForSelector(dir ? 'cg-board .dragging' : '[data-drag-ghost]', {timeout:3000});
    await page.evaluate(() => {
      window.framesDuringDrag = [];
      function sample(t) {
        window.framesDuringDrag.push(t);
        window.frameRequest = requestAnimationFrame(sample);
      }
      window.frameRequest = requestAnimationFrame(sample);
    });
    const start = await taskMs();
    await page.mouse.move(x, y - box.height / 4, {steps:60});
    const elapsed = await taskMs() - start;
    const stamps = await page.evaluate(() => {
      cancelAnimationFrame(window.frameRequest);
      return window.framesDuringDrag;
    });
    const gaps = stamps.slice(1).map((t,i) => t - stamps[i]).sort((a,b) => a-b);
    if (gaps.length < 2) throw new Error('Insufficient frames during drag');
    const p95FrameMs = +gaps[Math.ceil(.95 * gaps.length)-1].toFixed(1);
    await page.mouse.up();
    if (!dir) await page.locator('#board-panel [data-square="e4"] [data-piece="wP"]').waitFor({timeout:2000});
    return {boardPx:box.width, dragTaskMs: +elapsed.toFixed(2), p95FrameMs};
  } finally { await page.close(); }
}

(async () => {
  const browser = await chromium.launch();
  try {
    console.log('Chromium',browser.version());
    const results = [];
    for (let i=0; i<runs; i++) {
      const result = {...await lobby(browser), ...await drag(browser)};
      if (reference) {
        const ref = await drag(browser, reference);
        if (Math.abs(ref.boardPx - result.boardPx) > 1) throw new Error('Different board sizes');
        result.referenceTaskMs = ref.dragTaskMs;
        result.referenceP95FrameMs = ref.p95FrameMs;
      }
      results.push(result);
      console.log(result);
    }
    console.log('Median', Object.fromEntries(Object.keys(results[0]).map(k => [k, median(results.map(r => r[k]))])));
  } finally { await browser.close(); }
})();
