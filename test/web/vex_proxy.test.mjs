// node --test test/web
//
// Drives the Vercel proxy's logic against a mocked upstream — never the
// real events.vex.com (its Cloudflare IP budget is shared with the resync).
import { test } from 'node:test';
import assert from 'node:assert/strict';

import {
  cachePolicy,
  createVexProxy,
  isCloudflareBlock,
  parseKeys,
} from '../../api/_lib/vex-proxy.mjs';

const BASE = 'https://vex-vortex.example';

function upstream(script) {
  // script: (url, key) => {status, body, headers}
  const calls = [];
  const fetchImpl = async (url, init) => {
    const key = init.headers.authorization.replace('Bearer ', '');
    calls.push({ url, key });
    const r = script(url, key, calls.length);
    return new Response(r.body ?? '{"data":[]}', {
      status: r.status ?? 200,
      headers: r.headers ?? { 'content-type': 'application/json' },
    });
  };
  return { fetchImpl, calls };
}

const get = (proxy, path) =>
  proxy.handle(new Request(`${BASE}${path}`, { method: 'GET' }));

test('parseKeys accepts the sheet export, plain lines, CSV and JSON', () => {
  assert.deepEqual(parseKeys('key\nAAA\nBBB\n'), ['AAA', 'BBB']);
  assert.deepEqual(parseKeys('Key_1,AAA\r\nKey_2,BBB\r\nKey_3,AAA'), ['AAA', 'BBB']);
  assert.deepEqual(parseKeys('AAA, BBB,CCC'), ['AAA', 'BBB', 'CCC']);
  assert.deepEqual(parseKeys('["AAA","BBB"]'), ['AAA', 'BBB']);
  assert.deepEqual(parseKeys('REPLACE_ME_WITH_REAL_KEY\n\n'), []);
  assert.deepEqual(parseKeys(undefined), []);
});

test('forwards GET with a bearer key, query intact, JSON + CDN cache headers', async () => {
  const up = upstream(() => ({ status: 200, body: '{"data":[{"id":1}]}' }));
  const proxy = createVexProxy({ keys: ['K0'], fetchImpl: up.fetchImpl, log: () => {} });
  const res = await get(proxy, '/api/v2/seasons?program%5B%5D=1&per_page=250');
  assert.equal(res.status, 200);
  assert.equal(await res.text(), '{"data":[{"id":1}]}');
  assert.equal(up.calls[0].url, 'https://events.vex.com/api/v2/seasons?program%5B%5D=1&per_page=250');
  assert.equal(up.calls[0].key, 'K0');
  assert.match(res.headers.get('content-type'), /application\/json/);
  assert.equal(res.headers.get('cache-control'), 'public, max-age=0, s-maxage=21600, stale-while-revalidate=86400');
  // The key never comes back to the client.
  for (const [, v] of res.headers) assert.ok(!v.includes('K0'));
});

test('accepts the vercel.json rewrite form /api/vex?__path=…', async () => {
  const up = upstream(() => ({ status: 200 }));
  const proxy = createVexProxy({ keys: ['K0'], fetchImpl: up.fetchImpl, log: () => {} });
  const res = await get(proxy, '/api/vex?__path=events/64244/divisions/1/matches&per_page=250&page=2');
  assert.equal(res.status, 200);
  assert.equal(
    up.calls[0].url,
    'https://events.vex.com/api/v2/events/64244/divisions/1/matches?per_page=250&page=2',
  );
  assert.equal(res.headers.get('cache-control'), 'public, max-age=0, s-maxage=25, stale-while-revalidate=30');
  for (const bad of ['users', '../users', 'events/..%2Fusers', '']) {
    const r = await get(proxy, `/api/vex?__path=${bad}`);
    assert.equal(r.status, 404, bad);
  }
  assert.equal(up.calls.length, 1);
});

test('rejects anything outside the allow-list with 404 — no open relay', async () => {
  const up = upstream(() => ({ status: 200 }));
  const proxy = createVexProxy({ keys: ['K0'], fetchImpl: up.fetchImpl, log: () => {} });
  for (const path of [
    '/api/v2/users',
    '/api/v2/',
    '/api/v2/eventsX',
    '/api/v2/events/../users',
    '/api/v2/events/%2e%2e/users',
    '/api/v2//events',
    '/api/v1/events',
    '/api/v2/events.json',
  ]) {
    const res = await get(proxy, path);
    assert.equal(res.status, 404, path);
  }
  const post = await proxy.handle(new Request(`${BASE}/api/v2/events`, { method: 'POST', body: '{}' }));
  assert.equal(post.status, 404);
  assert.equal(up.calls.length, 0, 'nothing disallowed may reach upstream');
});

test('round-robins keys from a random starting offset, logging indices only', async () => {
  const up = upstream(() => ({ status: 200 }));
  const logs = [];
  const proxy = createVexProxy({
    keys: ['K0', 'K1', 'K2', 'K3'],
    fetchImpl: up.fetchImpl,
    random: () => 0.5, // → start at index 2
    log: (e) => logs.push(e),
  });
  for (let i = 0; i < 5; i++) await get(proxy, `/api/v2/teams/${i}`);
  assert.deepEqual(up.calls.map((c) => c.key), ['K2', 'K3', 'K0', 'K1', 'K2']);
  assert.deepEqual(logs.map((l) => l.key), [2, 3, 0, 1, 2]);
  assert.ok(logs.every((l) => !JSON.stringify(l).includes('K')), 'no key text in logs');
});

test('a JSON 429 cools that key (Retry-After) and retries on the next key', async () => {
  let t = 1_000_000;
  const up = upstream((url, key) =>
    key === 'K0'
      ? { status: 429, body: '{"message":"Too Many Attempts."}', headers: { 'retry-after': '30', 'content-type': 'application/json' } }
      : { status: 200, body: '{"ok":1}' },
  );
  const proxy = createVexProxy({ keys: ['K0', 'K1'], fetchImpl: up.fetchImpl, now: () => t, random: () => 0, log: () => {} });
  const res = await get(proxy, '/api/v2/teams/1');
  assert.equal(res.status, 200);
  assert.deepEqual(up.calls.map((c) => c.key), ['K0', 'K1']);
  assert.equal(proxy.stats()[0].cooledUntil, t + 30_000);
  // While K0 cools, it is skipped.
  await get(proxy, '/api/v2/teams/2');
  await get(proxy, '/api/v2/teams/3');
  assert.deepEqual(up.calls.slice(2).map((c) => c.key), ['K1', 'K1']);
  // After the cooldown it rejoins rotation (and, still limited here, is
  // cooled again and the request moves on to K1).
  t += 31_000;
  await get(proxy, '/api/v2/teams/4');
  assert.deepEqual(up.calls.slice(-2).map((c) => c.key), ['K0', 'K1']);
});

test('a 401 drops the key for the instance life', async () => {
  const up = upstream((url, key) => (key === 'K0' ? { status: 401, body: '{"message":"Unauthenticated."}' } : { status: 200 }));
  const proxy = createVexProxy({ keys: ['K0', 'K1'], fetchImpl: up.fetchImpl, random: () => 0, log: () => {} });
  assert.equal((await get(proxy, '/api/v2/teams/1')).status, 200);
  for (let i = 0; i < 4; i++) await get(proxy, `/api/v2/teams/${10 + i}`);
  assert.equal(up.calls.filter((c) => c.key === 'K0').length, 1);
  assert.equal(proxy.stats()[0].revoked, true);
});

test('Cloudflare 1015 → clean 503 + Retry-After, no key burned, no retry storm', async () => {
  const up = upstream(() => ({
    status: 429,
    body: 'error code: 1015',
    headers: { 'content-type': 'text/plain', 'retry-after': '120' },
  }));
  const proxy = createVexProxy({ keys: ['K0', 'K1', 'K2'], fetchImpl: up.fetchImpl, log: () => {} });
  const res = await get(proxy, '/api/v2/events/1/skills');
  assert.equal(res.status, 503);
  assert.equal(res.headers.get('retry-after'), '120');
  assert.equal(res.headers.get('cache-control'), 'no-store');
  assert.equal(up.calls.length, 1, 'one upstream call, not one per key');
  assert.ok(proxy.stats().every((s) => s.cooledUntil === 0 && !s.revoked), 'no key penalised');
});

test('isCloudflareBlock tells an IP block from a per-key 429', () => {
  assert.equal(isCloudflareBlock(429, 'error code: 1015'), true);
  assert.equal(isCloudflareBlock(429, '<html>Cloudflare</html>'), true);
  assert.equal(isCloudflareBlock(429, '{"type":"https://developers.cloudflare.com/1015"}'), true);
  assert.equal(isCloudflareBlock(429, '{"message":"Too Many Attempts."}'), false);
  assert.equal(isCloudflareBlock(404, 'error code: 1015'), false);
});

test('identical in-flight requests share one upstream call', async () => {
  let release;
  const gate = new Promise((r) => (release = r));
  const calls = [];
  const fetchImpl = async (url) => {
    calls.push(url);
    await gate;
    return new Response('{"data":[1]}', { status: 200 });
  };
  const proxy = createVexProxy({ keys: ['K0', 'K1'], fetchImpl, log: () => {} });
  const a = get(proxy, '/api/v2/events/9/awards');
  const b = get(proxy, '/api/v2/events/9/awards');
  const c = get(proxy, '/api/v2/events/9/skills');
  release();
  const [ra, rb, rc] = await Promise.all([a, b, c]);
  assert.equal(calls.length, 2);
  assert.equal(await ra.text(), '{"data":[1]}');
  assert.equal(await rb.text(), '{"data":[1]}');
  assert.equal(rc.status, 200);
});

test('upstream answers pass through; network failure is a 502', async () => {
  const notFound = createVexProxy({
    keys: ['K0'],
    fetchImpl: async () => new Response('{"message":"Not found"}', { status: 404 }),
    log: () => {},
  });
  const r404 = await get(notFound, '/api/v2/events/123456789');
  assert.equal(r404.status, 404);
  assert.match(r404.headers.get('cache-control'), /s-maxage=60/);

  const down = createVexProxy({
    keys: ['K0'],
    fetchImpl: async () => {
      throw new TypeError('fetch failed');
    },
    log: () => {},
  });
  const r502 = await get(down, '/api/v2/events/1');
  assert.equal(r502.status, 502);
  assert.equal(r502.headers.get('cache-control'), 'no-store');
});

test('no keys configured → 503, never an unauthenticated upstream call', async () => {
  let called = false;
  const proxy = createVexProxy({ keys: [], fetchImpl: async () => { called = true; }, log: () => {} });
  const res = await get(proxy, '/api/v2/seasons');
  assert.equal(res.status, 503);
  assert.equal(called, false);
});

test('cache policy: live event data short, history long', () => {
  assert.deepEqual(cachePolicy('/events/5/divisions/1/matches'), [25, 30]);
  assert.deepEqual(cachePolicy('/events/5/divisions/1/rankings'), [25, 30]);
  assert.deepEqual(cachePolicy('/events/5/skills'), [25, 30]);
  assert.deepEqual(cachePolicy('/events/5'), [300, 3600]);
  assert.deepEqual(cachePolicy('/events'), [1800, 86400]);
  assert.deepEqual(cachePolicy('/seasons'), [21600, 86400]);
  assert.deepEqual(cachePolicy('/teams'), [3600, 86400]);
  assert.deepEqual(cachePolicy('/teams/7/skills'), [300, 3600]);
});
