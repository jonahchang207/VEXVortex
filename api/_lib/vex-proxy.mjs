// VEX Vortex — same-origin proxy for the VEX Events API (events.vex.com).
//
// Why it exists: the VEX API sends no CORS headers, so a browser cannot call
// it, and a browser must never hold a VEX key. The web app calls /api/v2/*
// on its own origin; this injects a bearer key server-side and forwards.
//
// The lesson this file is built around (see CLAUDE.md, "MacServer backend"):
// events.vex.com sits behind Cloudflare, which rate-limits by SOURCE IP
// ("error code: 1015", an HTTP 429). Rotating keys does nothing against
// that, and Vercel's egress IPs are shared. So:
//   * a Cloudflare block is detected and answered with a clean 503 +
//     Retry-After — no key is burned on it, no retry storm follows;
//   * every proxied response carries `s-maxage` + `stale-while-revalidate`
//     so Vercel's CDN absorbs repeat traffic (hours for slow-moving data,
//     ~25 s for live event data);
//   * identical in-flight requests inside one instance share one upstream
//     call.
// A 429 that IS from the API (a JSON body) is per-key: that key cools for
// Retry-After (else 90 s) and the request retries on the next key. A 401
// drops the key for the instance's life. Keys are never logged — indices only.
//
// Pure logic, no Vercel imports: `createVexProxy` takes its dependencies
// (fetch, clock, randomness, logger) so `node --test` can drive it against a
// mocked upstream without touching the network.

export const UPSTREAM = 'https://events.vex.com/api/v2';
const PREFIX = '/api/v2';

/** Only these resource families, only GET. Anything else is a 404. */
const ALLOWED = /^\/(events|teams|seasons|programs)(\/|$)/;
/** Path characters a VEX API path can contain. No dots, no encodings. */
const SAFE_PATH = /^[A-Za-z0-9/_-]+$/;

/**
 * Parse the key pool from the `VEX_API_KEYS` env var. Accepts a JSON array,
 * one token per line, a comma-separated list, or the keys sheet's export
 * (`Key_1,<token>` rows, optional `key` header). Never logs a token.
 */
export function parseKeys(raw) {
  const text = String(raw ?? '').trim();
  if (!text) return [];
  let candidates;
  if (text.startsWith('[')) {
    try {
      candidates = JSON.parse(text).map((k) => String(k));
    } catch {
      candidates = [];
    }
  } else {
    candidates = [];
    for (const line of text.split(/\r?\n/)) {
      const parts = line.split(',').map((p) => p.trim().replace(/"/g, ''));
      // `Key_N,<token>` → just the token; otherwise every cell is a token.
      if (parts.length > 1 && /^key[_ -]?\d+$/i.test(parts[0])) {
        candidates.push(parts[parts.length - 1]);
      } else {
        candidates.push(...parts);
      }
    }
  }
  const seen = new Set();
  const keys = [];
  for (const c of candidates) {
    const k = c.trim();
    if (!k || k.toLowerCase() === 'key' || k.startsWith('REPLACE_ME')) continue;
    if (!seen.has(k)) {
      seen.add(k);
      keys.push(k);
    }
  }
  return keys;
}

/**
 * How long Vercel's CDN may keep a response, by what it describes.
 * Returns `[sMaxAge, staleWhileRevalidate]` in seconds.
 */
export function cachePolicy(path) {
  // Live event data: an event in progress changes minute to minute.
  if (/^\/events\/\d+\/(divisions\/\d+\/(matches|rankings|finalistRankings)|skills|awards|teams)\b/.test(path)) {
    return [25, 30];
  }
  // A single event's metadata (dates, divisions).
  if (/^\/events\/\d+\/?$/.test(path)) return [300, 3600];
  // Season-wide event lists — the slow-moving bulk of the traffic.
  if (/^\/events\/?$/.test(path)) return [1800, 86400];
  // A team's season (its events, skills, awards) changes at most daily.
  if (/^\/teams\/\d+\/(events|matches|rankings|skills|awards)\b/.test(path)) {
    return [300, 3600];
  }
  if (/^\/teams\b/.test(path)) return [3600, 86400];
  // Seasons and programs: effectively static.
  if (/^\/(seasons|programs)\b/.test(path)) return [21600, 86400];
  return [60, 300];
}

function json(status, body, headers = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8', ...headers },
  });
}

/** True for Cloudflare's IP-level rate limit rather than a per-key 429. */
export function isCloudflareBlock(status, bodyText) {
  if (status !== 429 && status !== 403) return false;
  const t = (bodyText ?? '').trimStart();
  return (
    !t.startsWith('{') ||
    /error code:\s*1015/i.test(t) ||
    /cloudflare/i.test(t)
  );
}

export function createVexProxy({
  keys,
  fetchImpl = globalThis.fetch,
  now = () => Date.now(),
  random = Math.random,
  log = (entry) => console.log(JSON.stringify(entry)),
  maxAttempts = 4,
  timeoutMs = 12000,
} = {}) {
  const slots = keys.map((key, index) => ({
    key,
    index,
    cooledUntil: 0,
    revoked: false,
  }));
  // Serverless instances share no memory: each keeps its own cursor, but a
  // cold instance starts at a random offset so load still spreads.
  let cursor = slots.length ? Math.floor(random() * slots.length) : 0;
  const inFlight = new Map();

  function nextSlot() {
    const t = now();
    for (let i = 0; i < slots.length; i++) {
      const s = slots[(cursor + i) % slots.length];
      if (!s.revoked && s.cooledUntil <= t) {
        cursor = (s.index + 1) % slots.length;
        return s;
      }
    }
    return null;
  }

  function soonestRetrySeconds() {
    const live = slots.filter((s) => !s.revoked);
    if (!live.length) return 300;
    const soonest = Math.min(...live.map((s) => s.cooledUntil));
    return Math.max(1, Math.ceil((soonest - now()) / 1000));
  }

  /** One upstream round, with key rotation. Resolves to a plain result. */
  async function forward(path, search) {
    const attempts = Math.min(maxAttempts, Math.max(slots.length, 1));
    let last = null;
    for (let attempt = 0; attempt < attempts; attempt++) {
      const slot = nextSlot();
      if (!slot) {
        return {
          status: 503,
          body: JSON.stringify({ error: 'all API keys are cooling down' }),
          retryAfter: soonestRetrySeconds(),
        };
      }
      let res;
      let text;
      try {
        res = await fetchImpl(`${UPSTREAM}${path}${search}`, {
          headers: {
            authorization: `Bearer ${slot.key}`,
            accept: 'application/json',
          },
          signal: AbortSignal.timeout(timeoutMs),
        });
        text = await res.text();
      } catch (err) {
        log({ key: slot.index, path, status: 'network', error: String(err?.name ?? err) });
        return {
          status: 502,
          body: JSON.stringify({ error: 'VEX API unreachable' }),
          retryAfter: 30,
        };
      }
      log({ key: slot.index, path, status: res.status });

      if (res.status === 200) {
        return { status: 200, body: text };
      }
      const retryHeader = Number.parseInt(res.headers.get('retry-after') ?? '', 10);
      if (isCloudflareBlock(res.status, text)) {
        // An IP-level block: not this key's fault, and every other key
        // would get the same answer. Stop and let the app fall back.
        return {
          status: 503,
          body: JSON.stringify({ error: 'VEX API rate limit (upstream IP)' }),
          retryAfter: Number.isFinite(retryHeader) ? retryHeader : 90,
        };
      }
      if (res.status === 429 || res.status === 403) {
        slot.cooledUntil = now() + (Number.isFinite(retryHeader) ? retryHeader : 90) * 1000;
        last = { status: 503, body: JSON.stringify({ error: 'API keys rate-limited' }), retryAfter: soonestRetrySeconds() };
        continue;
      }
      if (res.status === 401) {
        slot.revoked = true;
        log({ key: slot.index, revoked: true, live: slots.filter((s) => !s.revoked).length });
        last = { status: 503, body: JSON.stringify({ error: 'API key rejected' }), retryAfter: 60 };
        continue;
      }
      // Anything else (404, 422, 5xx) is the API's answer — pass it through.
      return { status: res.status, body: text };
    }
    if (last && last.retryAfter !== undefined) {
      last.retryAfter = Math.max(1, soonestRetrySeconds());
    }
    return last ?? { status: 503, body: JSON.stringify({ error: 'no API keys configured' }), retryAfter: 300 };
  }

  async function handle(request) {
    const url = new URL(request.url);
    if (request.method !== 'GET') return json(404, { error: 'not found' });
    // vercel.json rewrites /api/v2/<path> → /api/vex?__path=<path> (plain
    // Vercel functions have no multi-segment catch-all routes). Accept that
    // form, and the direct /api/v2/<path> form (tests, local servers).
    let pathname = url.pathname;
    const rewritten = url.searchParams.get('__path');
    if (rewritten !== null) {
      pathname = `${PREFIX}/${rewritten}`;
      url.searchParams.delete('__path');
      const rest = url.searchParams.toString();
      url.search = rest ? `?${rest}` : '';
    }
    if (!pathname.startsWith(PREFIX)) return json(404, { error: 'not found' });
    const path = pathname.slice(PREFIX.length) || '/';
    if (!SAFE_PATH.test(path) || path.includes('//') || !ALLOWED.test(path)) {
      return json(404, { error: 'not found' });
    }
    if (url.search.length > 4096) return json(414, { error: 'query too long' });
    if (!slots.length) {
      return json(503, { error: 'VEX_API_KEYS is not configured' }, { 'retry-after': '300', 'cache-control': 'no-store' });
    }

    // Coalesce identical concurrent requests into one upstream call.
    const id = `${path}${url.search}`;
    let pending = inFlight.get(id);
    if (!pending) {
      pending = forward(path, url.search).finally(() => inFlight.delete(id));
      inFlight.set(id, pending);
    }
    const result = await pending;

    const headers = { 'content-type': 'application/json; charset=utf-8' };
    if (result.status === 200) {
      const [sMax, swr] = cachePolicy(path);
      headers['cache-control'] = `public, max-age=0, s-maxage=${sMax}, stale-while-revalidate=${swr}`;
    } else if (result.status === 404) {
      headers['cache-control'] = 'public, max-age=0, s-maxage=60';
    } else {
      headers['cache-control'] = 'no-store';
    }
    if (result.retryAfter !== undefined) {
      headers['retry-after'] = String(result.retryAfter);
    }
    return new Response(result.body, { status: result.status, headers });
  }

  return {
    handle,
    /** For tests/diagnostics: per-key state without the keys themselves. */
    stats: () =>
      slots.map((s) => ({ index: s.index, revoked: s.revoked, cooledUntil: s.cooledUntil })),
  };
}
