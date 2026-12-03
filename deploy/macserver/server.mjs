// VEX Vortex — the VEX API proxy as a plain Node server, for the MacServer.
//
// Same logic as the Vercel function (api/vex.mjs): ./vex-proxy.mjs is copied
// from api/_lib/ by tool/deploy_macserver.ps1. Runs in the `vexvortex-api`
// container on the `apps` network; nginx (the `vexvortex` container) proxies
// /api/v2/* here and caches by the s-maxage this sends. No published port.
//
// The key pool is read from /run/secrets/vex-keys (~/apps/secrets/vex-keys.csv
// on the Mac, mode 0600). Never logs a key.
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';

import { createVexProxy, parseKeys } from './vex-proxy.mjs';

const PORT = Number(process.env.PORT ?? 8787);
const KEYS_FILE = process.env.VEX_KEYS_FILE ?? '/run/secrets/vex-keys';

function loadKeys() {
  let raw = '';
  try {
    raw = readFileSync(KEYS_FILE, 'utf8');
  } catch (err) {
    console.log(JSON.stringify({ keys: 'unavailable', error: String(err?.code ?? err) }));
  }
  const keys = parseKeys(raw);
  console.log(JSON.stringify({ pool: keys.length }));
  return keys;
}

const proxy = createVexProxy({ keys: loadKeys() });

createServer(async (req, res) => {
  if (req.url === '/healthz') {
    res.writeHead(200, { 'content-type': 'text/plain' }).end('ok');
    return;
  }
  try {
    const response = await proxy.handle(
      new Request(`http://localhost${req.url}`, { method: req.method }),
    );
    res.writeHead(response.status, Object.fromEntries(response.headers));
    res.end(Buffer.from(await response.arrayBuffer()));
  } catch (err) {
    console.log(JSON.stringify({ error: String(err?.message ?? err) }));
    res.writeHead(500, { 'content-type': 'application/json' }).end('{"error":"proxy failure"}');
  }
}).listen(PORT, () => console.log(JSON.stringify({ listening: PORT })));
