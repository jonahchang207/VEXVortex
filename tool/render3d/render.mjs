// Path-traces the logo in headless Chrome, into out/.
//   node render.mjs [--only mark,icon] [--size 1024] [--samples 160]
// Then `node export.mjs` cuts out/ into the files that ship.
import http from 'node:http'; import fs from 'node:fs'; import path from 'node:path';
import { fileURLToPath } from 'node:url';
import puppeteer from 'puppeteer-core';

export const here = path.dirname(fileURLToPath(import.meta.url));
export const CHROME = process.env.CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const types = { '.html': 'text/html', '.js': 'text/javascript', '.json': 'application/json' };
export async function openStudio() {
  const server = http.createServer((q, r) => {
    const p = path.join(here, decodeURIComponent(q.url.split('?')[0]));
    if (!p.startsWith(here) || !fs.existsSync(p)) return r.writeHead(404).end();
    r.writeHead(200, { 'content-type': types[path.extname(p)] ?? 'application/octet-stream' });
    fs.createReadStream(p).pipe(r);
  }).listen(0, '127.0.0.1');
  await new Promise((s) => server.once('listening', s));
  const browser = await puppeteer.launch({
    executablePath: CHROME,
    headless: true, protocolTimeout: 200000,
    args: ['--no-first-run', '--enable-unsafe-webgpu', '--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist'],
  });
  const page = await browser.newPage();
  page.on('pageerror', (e) => console.error('page:', e.message));
  page.on('console', (m) => m.type() === 'error' && console.error('console:', m.text().slice(0, 600)));
  await page.goto(`http://127.0.0.1:${server.address().port}/studio.html`);
  await page.waitForFunction('window.ready', { timeout: 12000 });
  return {
    names: await page.evaluate('names'),
    async shoot(o) {
      const { url, samples, ms } = await page.evaluate((x) => shoot(x), o);
      console.log(`${o.name}: ${samples} samples, ${ms} ms`);
      return Buffer.from(url.split(',')[1], 'base64');
    },
    async close() { await browser.close(); server.close(); },
  };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const arg = (k, d) => { const i = process.argv.indexOf(`--${k}`); return i < 0 ? d : process.argv[i + 1]; };
  const out = path.join(here, 'out'); fs.mkdirSync(out, { recursive: true });
  const studio = await openStudio();
  try {
    for (const name of arg('only')?.split(',') ?? studio.names) {
      fs.writeFileSync(`${out}/${name}.png`, await studio.shoot({ name, size: +arg('size', 512), samples: +arg('samples', 160) }));
    }
  } finally { await studio.close(); }
}
