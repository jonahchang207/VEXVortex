// node --test "test/web/*.test.mjs"
//
// The sealed key pool (api/_lib/key-vault.mjs): the full 20-key pool is too
// big for a Vercel Function's ~4 KB of env vars, so it ships AES-256-GCM
// encrypted with only the 32-byte secret in the env.
import { test } from 'node:test';
import assert from 'node:assert/strict';

import { newSecret, sealKeys, unsealKeys } from '../../api/_lib/key-vault.mjs';
import { parseKeys } from '../../api/_lib/vex-proxy.mjs';

// 20 fake ~990-char tokens: the real pool's shape, ~20 KB in all.
const fakePool = 'key\n' + Array.from({ length: 20 }, (_, i) =>
  `eyJ${String(i).padStart(2, '0')}${'x'.repeat(985)}`).join('\n') + '\n';

test('seal → unseal round-trips the whole pool', () => {
  const secret = newSecret();
  const sealed = sealKeys(fakePool, secret);
  assert.ok(fakePool.length > 4096, 'the pool really is over the env limit');
  assert.ok(!sealed.includes('eyJ'), 'ciphertext carries no token text');
  assert.equal(unsealKeys(sealed, secret), fakePool);
  assert.equal(parseKeys(unsealKeys(sealed, secret)).length, 20);
});

test('the env secret is small enough for the env (44 chars)', () => {
  assert.equal(newSecret().length, 44);
});

test('a wrong secret or a tampered file is rejected, not mis-decrypted', () => {
  const secret = newSecret();
  const sealed = sealKeys(fakePool, secret);
  assert.throws(() => unsealKeys(sealed, newSecret()));
  const buf = Buffer.from(sealed, 'base64');
  buf[buf.length - 1] ^= 1;
  assert.throws(() => unsealKeys(buf.toString('base64'), secret));
});

test('malformed secrets and empty files fail loudly', () => {
  assert.throws(() => sealKeys('x', 'short'));
  assert.throws(() => unsealKeys('', newSecret()));
});

test('each seal uses a fresh IV', () => {
  const secret = newSecret();
  assert.notEqual(sealKeys(fakePool, secret), sealKeys(fakePool, secret));
});
