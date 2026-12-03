// Sealed VEX key pool for the proxy function.
//
// Why: the 20-key pool is ~20 KB (each VEX key is a ~990-char JWT), and a
// Vercel Function only receives about 4 KB of environment variables (the
// AWS Lambda limit). Verified the hard way: with the whole pool in
// VEX_API_KEYS the function parsed FIVE keys — four intact and a truncated
// fifth that the API answered with 401.
//
// So the pool ships *encrypted* next to the function (api/_lib/keys.enc,
// written by tool/build_web.ps1 into the git-ignored web_deploy/ only — never
// committed) and the 32-byte AES-256-GCM key lives in the env var
// VEX_KEYS_SECRET (44 chars, sensitive). Neither half alone reveals a token:
// the ciphertext is useless without the env secret, and the secret is useless
// without the file. Files under api/ are not served statically (verified:
// /api/_lib/*.mjs → 404).
//
// Format of keys.enc: base64( iv[12] | tag[16] | ciphertext ).
import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';

function secretBytes(secretB64) {
  const key = Buffer.from(String(secretB64 ?? '').trim(), 'base64');
  if (key.length !== 32) throw new Error('VEX_KEYS_SECRET must be 32 bytes, base64');
  return key;
}

/** Encrypt the raw key-pool text (any format parseKeys accepts). */
export function sealKeys(plainText, secretB64) {
  const iv = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', secretBytes(secretB64), iv);
  const ct = Buffer.concat([cipher.update(String(plainText), 'utf8'), cipher.final()]);
  return Buffer.concat([iv, cipher.getAuthTag(), ct]).toString('base64');
}

/** Decrypt [sealed]; throws on a wrong secret or a tampered file. */
export function unsealKeys(sealed, secretB64) {
  const buf = Buffer.from(String(sealed ?? '').trim(), 'base64');
  if (buf.length < 29) throw new Error('sealed key file is empty or truncated');
  const decipher = createDecipheriv('aes-256-gcm', secretBytes(secretB64), buf.subarray(0, 12));
  decipher.setAuthTag(buf.subarray(12, 28));
  return Buffer.concat([decipher.update(buf.subarray(28)), decipher.final()]).toString('utf8');
}

/** A fresh random secret, base64 — for first-time setup. */
export function newSecret() {
  return randomBytes(32).toString('base64');
}
