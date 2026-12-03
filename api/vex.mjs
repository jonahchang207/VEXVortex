// Vercel Function behind GET /api/v2/* -> https://events.vex.com/api/v2/*
// (vercel.json rewrites /api/v2/<path> to /api/vex?__path=<path>: plain
// Vercel functions have no multi-segment catch-all route.)
// All the logic (key rotation, Cloudflare handling, caching, allow-list)
// lives in ./_lib/vex-proxy.mjs, which is unit-tested with `node --test`.
import { readFileSync } from 'node:fs';

import { unsealKeys } from './_lib/key-vault.mjs';
import { createVexProxy, parseKeys } from './_lib/vex-proxy.mjs';

export const maxDuration = 20;

/**
 * The key pool: the sealed file (the full pool — see _lib/key-vault.mjs for
 * why it can't be an env var) plus anything in VEX_API_KEYS (a small manual
 * override). Duplicates are dropped by parseKeys. Never logs a key.
 */
function loadKeys() {
  const parts = [process.env.VEX_API_KEYS ?? ''];
  const secret = process.env.VEX_KEYS_SECRET;
  if (secret) {
    try {
      const sealed = readFileSync(new URL('./_lib/keys.enc', import.meta.url), 'utf8');
      parts.push(unsealKeys(sealed, secret));
    } catch (err) {
      console.log(JSON.stringify({ vault: 'unavailable', error: String(err?.message ?? err) }));
    }
  }
  const keys = parseKeys(parts.join('\n'));
  console.log(JSON.stringify({ pool: keys.length }));
  return keys;
}

// One proxy per warm instance: its key cursor, cooldowns and in-flight
// coalescing map live as long as the instance does.
const proxy = createVexProxy({ keys: loadKeys() });

const handle = (request) => proxy.handle(request);

export const GET = handle;
export const HEAD = handle;
export const POST = handle;
export const PUT = handle;
export const PATCH = handle;
export const DELETE = handle;
export const OPTIONS = handle;
