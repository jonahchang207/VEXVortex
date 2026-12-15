# VEX Vortex on the web — rebuild & redeploy

**Production: https://vexvortex.jonahchang.com, hosted on the MacServer (2026-10-24).**

> **Since 2026-12-15 deploys are automatic** — push to `dev`; CI tests it,
> moves `main`, publishes a release, and the MacServer's updater installs it.
> See [DEV_WORKFLOW.md](DEV_WORKFLOW.md). The PowerShell script below is the
> old manual path (Windows PC), kept for reference.
The Vercel setup described further down is retired.

```powershell
powershell -ExecutionPolicy Bypass -File tool\deploy_macserver.ps1            # build + deploy
powershell -ExecutionPolicy Bypass -File tool\deploy_macserver.ps1 -SkipBuild # redeploy build\web
```

- Builds via `tooluild_web.ps1` (anon key, secret scan), uploads `build\web` to
  `~/apps/vexvortex/site/releases/<id>` on the Mac and swaps the `current` symlink
  (keeps 3 releases). Roll back: `ln -sfn releases/<older-id> site/current.tmp && mv -Tf site/current.tmp site/current`.
- `index.html` loads everything from `/v/<id>/` (rewritten at deploy): Cloudflare
  turns `no-cache` into a 4 h `max-age` on static files, which kept the pre-redesign
  `main.dart.js` live for days. Never reference build files by fixed URL from `index.html`.
- `/api/v2/*` → `vexvortex-api` container (`deploy/macserver/server.mjs` + `api/_lib/vex-proxy.mjs`,
  20-key pool from `~/apps/secrets/vex-keys.csv`), cached by nginx per the proxy's `s-maxage`
  (`X-Cache: HIT|MISS`). `/sb/*` → https://api.jonahchang.com.
- nginx config: `deploy/macserver/nginx.conf`; compose service: `Progects\jonahchang.com\mac-apps\compose.yml`.

---

## Retired: Vercel

Since 2026-10-24 the Vercel project `vex-vortex` (https://vex-vortex-web.vercel.app) is a
redirect only: a `vercel.json` with 308 redirects of every path and query to
https://vexvortex.jonahchang.com. Do not deploy the app there again. The notes below are history.

Production: **https://vex-vortex-web.vercel.app** · Vercel project `vex-vortex-web`
(scope `jonahchang207s-projects`).

The site is the same Flutter codebase as the iPhone app, built for the web
target. Vercel's build image has no Flutter SDK, so the site is **built
locally** and the prebuilt output is deployed together with one serverless
function (the VEX API proxy).

## Rebuild + deploy

```powershell
# 1. Build and assemble web_deploy/ (needs Tailscale up to read the anon key,
#    or set $env:VEX_SUPABASE_ANON_KEY first)
powershell -ExecutionPolicy Bypass -File tool\build_web.ps1

# 2. Preview, check it, then production
cd web_deploy
vercel deploy            # preview URL (behind Vercel login by default)
vercel deploy --prod     # https://vex-vortex-web.vercel.app
```

`tool/build_web.ps1` runs `flutter build web --release --no-web-resources-cdn`
with three defines — `VEX_API_BASE_URL=/api/v2`, `SUPABASE_URL=/sb`,
`SUPABASE_PUBLISHABLE_KEY=<anon key, read in-process, never echoed>` — copies
`build/web`, `api/`, and `deploy/{vercel.json,package.json,.vercelignore}` into
`web_deploy/` (keeping the `.vercel/` project link), and fails the build if any
JWT other than the public Supabase anon key appears in the output.

`-SkipBuild` re-assembles `web_deploy/` from the existing `build/web` (for a
`vercel.json` / proxy-only change).

First-time setup on a new machine: `npm i -g vercel`, `vercel login`, then
`cd web_deploy; vercel link --project vex-vortex-web`. `vercel link` drops a
`.env.local` (an OIDC token) into the folder — `.vercelignore` keeps it out of
uploads and the build script deletes it.

## Environment variables (Vercel)

| Name | Environments | What |
|---|---|---|
| `VEX_KEYS_SECRET` | Production, Preview (sensitive) | 32-byte AES-256-GCM key (base64, 44 chars) that unlocks the sealed key pool `api/_lib/keys.enc`. |
| `VEX_API_KEYS` | *(optional, not set)* | A small manual pool (≤ 4 keys), merged with the sealed pool. JSON array, one per line, comma-separated, or `Key_N,<token>` rows. |

**Why the pool is sealed instead of an env var:** each VEX key is a ~990-char
JWT, so the 20-key pool is ~20 KB — and a Vercel Function only receives about
**4 KB** of environment variables. With the whole pool in `VEX_API_KEYS` the
function silently got five keys: four intact and a truncated fifth that the
API rejected with 401 (seen in the logs as `{"key":4,"revoked":true,"live":4}`).
So `tool/build_web.ps1` encrypts `%LOCALAPPDATA%\VexVortexLab\keys.csv` with
`%LOCALAPPDATA%\VexVortexLab\proxy_vault_secret.txt` into
`web_deploy/api/_lib/keys.enc` (git-ignored; never in the repo), and the secret
lives in Vercel. Neither half alone reveals a key; files under `api/` are not
served (`/api/_lib/keys.enc` → 404, verified). On a cold start the function
logs `{"pool":20}`.

Rotate keys: edit `keys.csv`, rebuild (`-SkipBuild` is enough), redeploy.
Rotate the secret: delete `proxy_vault_secret.txt` (the next build creates a
new one) and set it in Vercel without it appearing on screen:

```powershell
cd web_deploy
foreach ($e in 'production','preview') { Get-Content "$env:LOCALAPPDATA\VexVortexLab\proxy_vault_secret.txt" -Raw | vercel env add VEX_KEYS_SECRET $e --sensitive --force }
```

Both take effect on the next deploy.

Nothing else is server-side: the Supabase URL and anon key are build-time
defines in the static bundle (public by design, exactly like the iOS build).

## Routing (`deploy/vercel.json`)

| Path | Goes to |
|---|---|
| `/api/v2/*` | rewritten to `/api/vex?__path=*` — the proxy function (`api/vex.mjs`). Plain Vercel functions have no multi-segment catch-all route, hence the rewrite. |
| `/sb/*` | rewritten to the MacServer's public Funnel `https://macserver-1.tail9e3c7b.ts.net:10000/*` (Supabase). Same-origin on purpose — see below. |
| everything without a dot that isn't `api/`, `sb/`, `assets/`, `canvaskit/`, `icons/` | `/` (index.html) — the SPA fallback that makes `/team/1698V`, `/event/64987`, `/ranks?tab=trueskill` deep links work. |

**Why Supabase goes through `/sb`:** a browser on the team's tailnet resolves
`macserver-1.tail9e3c7b.ts.net` (MagicDNS) to the Mac's private `100.x`
address, and Chrome's Private Network Access blocks a public website from
calling a private address — the request just hangs. Routing through the site's
own origin avoids that for everyone and lets the CSP say `connect-src 'self'`.

Headers: CSP (`default-src 'self'`; `wasm-unsafe-eval` for CanvasKit;
`fonts.gstatic.com` only for Flutter's glyph-fallback fonts; `frame-ancestors
'self'`), `nosniff`, `strict-origin-when-cross-origin`, a minimal
`Permissions-Policy`, `X-Frame-Options: SAMEORIGIN`. Caching: entry files
(`index.html`, `flutter_bootstrap.js`, `main.dart.js`, …) `no-cache`;
`canvaskit/`, `icons/`, fonts 1 h + SWR. Flutter's output is **not
content-hashed**, so nothing is marked `immutable`.

## The VEX API proxy (`api/vex.mjs` → `api/_lib/vex-proxy.mjs`)

* `GET` only, and only `/events…`, `/teams…`, `/seasons…`, `/programs…` (path
  characters `[A-Za-z0-9/_-]` only). Anything else is a 404 — it is not an open
  relay.
* Injects `Authorization: Bearer <key>` server-side; the browser never sees a
  key. Keys rotate round-robin; each cold instance starts at a random offset.
  A JSON 429 cools that key for `Retry-After` (else 90 s) and retries on the
  next key; a 401 drops the key for the instance's life. Logs carry key
  **indices only**.
* **The Cloudflare lesson.** `events.vex.com` is behind Cloudflare, which
  rate-limits by source IP (`error code: 1015`, an HTTP 429). Rotating keys
  cannot beat that, and Vercel's egress IPs are shared. So a Cloudflare block
  is answered with a clean `503` + `Retry-After` (no key burned, no retry
  storm), and every success carries `s-maxage` + `stale-while-revalidate` so
  Vercel's CDN absorbs repeat traffic: live event data 25 s, an event 5 min,
  season event lists 30 min, teams 1 h, seasons/programs 6 h. Identical
  concurrent requests share one upstream call.
* Tests: `node --test "test/web/*.test.mjs"` (mocked upstream only — never the
  real API).

## Data order on the web

The web build reads the **MacServer mirror first** for anything historical
(seasons, events, teams, matches, skills — `lib/services/hybrid_vex_api_service.dart`)
and only asks the proxy when the mirror has nothing (or the event hasn't
started, in which case it asks nobody). Live data — Tournament Mode and an
event running today — always comes from the VEX API. Rankings, awards, team
event lists and team-season lists are not mirrored in a queryable form and stay
API-only (CDN-cached).

## Deployment Protection

Vercel's default for this project is **Standard Protection**: preview
deployments require a Vercel login, production (`vex-vortex-web.vercel.app`)
is public. That is intentional: the data is public VEX statistics.
