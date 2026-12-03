# Prompt for the web-build agent (Opus 5.5, high effort)

> Paste everything below the line into a fresh Claude Code session opened in
> `C:\Users\jonah\Documents\VEXVortex`, with the model set to Opus 5.5 and effort **high**.
> It is self-contained. It contains no secrets (the anon key and VEX keys are fetched
> from the places named in §3 at run time).

---

# MISSION

Build **VEX Vortex for the web**: a full desktop-browser version of the existing iOS
app, feature-for-feature and visually identical to the mobile app (same "Riverbed"
design language, same screens, same data, same algorithms), re-laid-out for desktop
(wide viewports, mouse, keyboard). Then **deploy it to Vercel in production** and hand
back the live URL with evidence that it works.

"Identical to mobile" means: someone who knows the iPhone app opens the site on a
laptop and sees the same app — same palette, shapes, water background, copy, tabs,
cards, predictions, numbers — not a lookalike. Where desktop needs more room, the
layout adapts; the design does not change.

You are done only when the production URL loads, every screen in §6 works against live
data, and §10's verification checklist is satisfied **with screenshots you actually
took**. Do not report anything as working that you did not run.

# 1. THE DECISION (already made — do not relitigate)

**Build it as a Flutter web target of the existing codebase. Do not rewrite the app in
React/Next.js.**

Why: the app is ~11,200 lines of Dart containing a from-scratch TrueSkill, an
OPR/DPR/CCWM/EPA stats engine, a neural-net match predictor, a self-tuning model, fuzzy
search and a custom painted water background. A TypeScript rewrite would drift from the
mobile app in subtle numeric and visual ways — the exact opposite of "identical". A
Flutter web build is identical by construction; your work is the desktop shell, the
web-specific plumbing, the API proxy and the deployment.

The repo is already web-clean: `lib/` has **no** `dart:io`/`dart:html`; a `web/`
scaffold exists (`web/index.html`, `manifest.json`, icons); `Env.vexApiBaseUrl` is
overridable with `--dart-define=VEX_API_BASE_URL=/api/v2` precisely so a browser build
can use a same-origin proxy (the VEX API sends **no CORS headers**); and
`tool/demo_server.dart` is a working reference for that proxy. Read it.

# 2. READ FIRST (in this order, before writing code)

1. `CLAUDE.md` — project memory. Read "Project Snapshot", **"MacServer backend (session
   24)"**, the Decisions Log and the Session Notes for sessions 16–23 (design system,
   TrueSkill, prediction engine, learning, search). It is long; it is the source of
   truth for *why* things are the way they are.
2. `lib/ui/theme/colors.dart`, `app_theme.dart`, `lib/ui/widgets/glass_container.dart`
   (despite the name: "river stone" cards, `VortexShapes` pebble/droplet/chip),
   `dot_mesh_background.dart` (the animated river + scroll parallax — the centerpiece),
   `common.dart`, `shell.dart`.
3. Every file in `lib/ui/screens/` and `lib/ui/widgets/`.
4. `lib/providers/*`, `lib/services/*`, `lib/utils/*` — the logic you must not change.
5. `tool/demo_server.dart`, `tool/key_pool.dart` (round-robin + Cloudflare handling —
   see §5), `docs/SUPABASE_MACSERVER.sql` (the schema/RLS the web app reads).

The mobile app has **never been rendered on a real device** by the previous sessions
(no Mac/emulator on the dev machine; CodeMagic builds are the first real pixels). So you
cannot "compare to the iPhone". The Dart widget code *is* the spec. Your Flutter web
render is ground truth for what mobile looks like; match it.

# 3. BACKEND FACTS (verified 2026-10-16)

The cloud Supabase project is **retired**. The only backend is the self-hosted Supabase
on the owner's always-on "MacServer".

* **API base URL (use this one for the public website):**
  `https://macserver-1.tail9e3c7b.ts.net:10000` — a public Tailscale Funnel route to
  the Supabase API gateway. Reachable from anywhere. (The tailnet-only
  `…:8443` URL is **not** reachable from Vercel or the public internet — don't use it.)
* **Public anon key** (a client-safe publishable key; ships in every client by design):
  fetch it from the tailnet-only admin page on a machine with Tailscale on:
  `curl https://macserver-1.tail9e3c7b.ts.net/api/status` → `public_keys.ANON_KEY`.
  Pass it to the build as `--dart-define=SUPABASE_PUBLISHABLE_KEY=<ANON_KEY>`. Never
  commit it to the repo (the project convention is build-time defines — see
  `lib/config/env.dart`). **Never** fetch, print, or use the server's `service_role`
  key or `/opt/macserver/supabase/.env` — nothing in this task needs it and the harness
  will block you.
* **CORS** on the Funnel URL is verified working (it echoes the request `Origin`).
* **Security model:** every cache table (`seasons, teams, events, event_matches,
  event_awards, team_skills, robotevents_cache, trueskill_ratings`) is **read-only** for
  anon/authenticated (verified: anon `INSERT` → `42501`). So the app's client-side
  "write-through" calls fail by design and only log a warning — make sure that path
  degrades silently on web and never shows an error to the user. `user_favorites` is
  own-rows-only (needs a signed-in user). `model_nets` is world-readable,
  authenticated-writable.
* **Data:** a full resync of the VEX database (all seasons, all VRC teams, every event,
  every match of every round, every skills run, qualification-only TrueSkill for every
  season) is being loaded onto the MacServer. Check row counts with a read-only REST
  query before you assume a table is full (`select=id&limit=1` with
  `Prefer: count=exact` → `Content-Range`). If a table is still filling, say so in your
  report; do not treat a partial table as a bug in your code.
* **Auth:** Supabase email/password. The server's `SITE_URL` is currently
  `http://localhost:3000`, so email-confirmation links would point at localhost. Do not
  create accounts in the owner's database to test sign-up. Verify the sign-in UI renders
  and surfaces errors correctly, and **ask the owner** to confirm a real sign-up works.
* **The Funnel exposes the whole Supabase API (including `/auth/v1`) publicly.** Don't
  change it; do mention it in your report (open sign-ups).

# 4. THE DESKTOP ADAPTATION (the design work)

The mobile layout is a single column with a floating "stepping stones" bottom nav
(`shell.dart`: Home, Search, Ranks, Settings). On desktop keep every visual primitive
(river background, pebble/droplet shapes, waterline hero cards, colors, type, motion)
and change only *arrangement*. Build this as a responsive layer — **one codebase, one
widget tree, breakpoints** — not a fork:

| Viewport | Layout |
|---|---|
| < 700 px (phone/narrow) | Exactly the mobile app, unchanged (bottom stepping-stone nav). This must still look right — people will resize the window. |
| 700–1099 px (tablet/small laptop) | Left **navigation rail** (stone-shaped icons + labels, active stone swells and fills primary exactly like the mobile active stone), content column capped at ~860 px, centered. |
| ≥ 1100 px (desktop) | Left rail + **content area capped ~1280 px** with multi-column arrangements below. Never let line lengths or cards stretch edge-to-edge on a 2560 px monitor. |

Concrete desktop behaviours (all required):

1. **Navigation rail** replaces the bottom bar ≥ 700 px: same four destinations, same
   icons, same active-state language (swelling stone, glowing primary shadow). Add the
   app wordmark ("VEX VORTEX", the silver/bark→terracotta gradient treatment from Home)
   at the top and the connection-status dot at the bottom. Keyboard: `1–4` switch tabs
   (when no text field is focused), `/` focuses Search, `Esc` pops a pushed route.
2. **Master–detail** for drill-downs where it fits: Search results and Ranks lists on
   the left (≈ 420 px), Team/Event detail on the right, instead of full-screen pushes —
   with the same hero morph where the router still pushes. Deep links must work: every
   team and event has a URL (`/team/<id>`, `/event/<id>`, `/event/<id>/tournament`,
   `/ranks`, `/search?q=`, `/settings`) and the browser Back/Forward buttons behave. Use
   `go_router` (or `Router`/`RouteInformationParser` if you can justify not adding a dep),
   with **path URL strategy** (`usePathUrlStrategy()`), and make Vercel serve the SPA
   fallback (§8).
3. **Home:** the "Next Competition" hero card and "This Season" list become a two-column
   grid ≥ 1100 px (hero card spanning the top). "Saved" stays a section.
4. **Event detail:** the five tabs (MATCHES / RANKINGS / TEAMS / SKILLS / AWARDS) keep
   their tabs, but MATCHES gets a two-column grid of match tiles and RANKINGS/TEAMS use
   wider rows with the secondary stats inline. Division picker chips stay.
5. **Tournament mode:** on desktop show RANKS and MATCHES side by side with SKILLS /
   AWARDS as tabs beneath or beside — it is the screen people leave open on a second
   monitor at an event, so design it to be glanceable (large rank delta, countdown to
   next match, auto-refresh countdown ring). Keep the 30/60/120/300 s refresh options.
6. **Leaderboards:** SKILLS RUNS and TRUE SKILL boards use wider rows; add sticky column
   headers and sortable columns on desktop (score/team/rank — same sort semantics as
   mobile). Top-100 logic unchanged.
7. **Pointer affordances:** hover states on every tappable `GlassContainer` (subtle lift
   + brighter hairline, 120 ms), `SystemMouseCursors.click`, tooltips on icon-only
   buttons, visible keyboard focus rings (the water palette's primary, 2 px), text
   selectable in detail screens (`SelectionArea`), mouse-wheel and trackpad scrolling
   feel native (`ScrollConfiguration` with mouse drag enabled for desktop dev, but wheel
   scroll is the default).
8. **Parallax water:** unchanged — `DotMeshBackground` listens to vertical scroll
   notifications; verify it still reacts to mouse-wheel scroll on web and that "Reduce
   Motion" (`prefers-reduced-motion`) freezes the currents (map it through
   `MediaQuery.disableAnimations`; confirm Flutter web propagates it, and if it does not,
   read the media query via `package:web`/JS interop and feed it in).
9. **Window chrome:** sensible `<title>` per route, `theme-color` meta that tracks
   light/dark, favicon + PWA manifest + maskable icons already in `web/` (update names to
   "VEX Vortex"), and no scroll-bounce or text-size-adjust weirdness on desktop Safari.
10. **Dark/light:** honor the saved theme setting, defaulting to `prefers-color-scheme`.

Do **not** change: the palette (`colors.dart`), the shape scale (`VortexShapes`), copy
strings, the contrast-tested color pairs (`test/contrast_test.dart` must stay green),
or any algorithm. If a desktop layout needs a new color pair, add it to the contrast
test first.

# 5. WEB-SPECIFIC PLUMBING

* **VEX API proxy (Vercel serverless function).** The browser cannot call
  `events.vex.com` (no CORS) and **must never hold a VEX key**. Implement
  `api/v2/[...path].js` (Node runtime, ESM) that forwards `GET /api/v2/*` to
  `https://events.vex.com/api/v2/*`, injects `Authorization: Bearer <key>`, passes through
  query strings (`per_page`, `season[]`, `program[]`, …) and status codes, and returns
  JSON with correct `Cache-Control`.
  * **Key rotation:** read the pool from the env var `VEX_API_KEYS` (a JSON array or
    newline/comma-separated list; the owner's `Keys - Sheet1.csv` format is
    `Key_N,<token>` — accept it). **Round-robin** across keys; on an upstream **JSON 429**
    mark that key cooling for `Retry-After` (else 90 s) and retry on the next key; on 401
    drop the key for the instance's life. Serverless instances don't share memory, so keep
    the cursor per-instance but start each cold instance at a **random offset** so load
    still spreads. Never log or echo a key (log the index only).
  * **Cloudflare IP limit — the lesson of this project:** `events.vex.com` sits behind
    Cloudflare, which rate-limits by *source IP* (response `error code: 1015`, an HTTP 429
    with a **non-JSON** body). Rotating keys does **not** help against that. Detect it
    (status 429 and body not starting with `{`), do **not** burn keys on it, return a clean
    `503` + `Retry-After` to the client, and let the app's existing retry/fallback handle
    it. Because Vercel egress IPs are shared and the limit is per IP, **cut upstream calls
    hard**: set `Cache-Control: public, s-maxage=…, stale-while-revalidate=…` on every
    proxied response (completed-season data: hours; live event data: 20–30 s) so Vercel's
    CDN absorbs repeat traffic, and coalesce identical in-flight requests inside an
    instance.
  * Allow only `GET`, only paths matching `^/(events|teams|seasons|programs)(/|$)` , and
    reject anything else with 404. No open proxy.
* **Data strategy (important):** on web, **Supabase (the MacServer) is the primary
  source** for everything it holds — it has the entire VEX database now — and the VEX API
  proxy is for *live* data (an event happening today: matches, rankings, skills, awards)
  and for gaps. This inverts the mobile code's "API first, Supabase fallback" order for
  *historical* reads only; live/Tournament Mode keeps API-first. Implement this by a small
  strategy switch in `DataSyncService`/providers (`kIsWeb`), not by forking screens,
  and keep the existing staleness banner ("last updated …") semantics. Confirm every
  Supabase query shape the app already uses works through the Funnel (`events`
  search/`ilike`, `trueskill_ratings` ordered by `conservative`, `event_matches` joined on
  `events.season_id`, `team_skills`) — the schema is in `docs/SUPABASE_MACSERVER.sql`.
* **Platform-gated features (no-ops on web, no crashes, no dead buttons):** Live
  Activities / Dynamic Island (`live_activity_service`), Siri snapshot
  (`siri_snapshot_service`), and local notifications (`flutter_local_notifications` has no
  web implementation — guard with `kIsWeb` and, where the Settings toggles would be inert,
  replace the Dynamic Island card with a short "iPhone only" explainer and wire the
  Notifications toggles to the browser Notification API only if you can do it properly
  with a permission prompt; otherwise hide them on web and say so in your report).
  `MethodChannel` calls must be wrapped so a missing plugin never throws.
* **Keys in the bundle:** `assets/api_keys.csv` ships as a `REPLACE_ME` placeholder; keep
  it that way. On web the rotator should be effectively unused because
  `VEX_API_BASE_URL=/api/v2` points at the proxy which injects the real key.
* **Local storage:** `shared_preferences` works on web (localStorage). Wrap nothing
  extra, but verify theme, team selection, tournament settings and `ModelTuner`
  persistence survive a reload.
* **Rendering backend:** use the default Flutter 3.44 web renderer (skwasm/CanvasKit via
  `flutter build web --release`); confirm the painted background runs at a steady frame
  rate on a mid laptop (use Chrome's performance tooling via the browser MCP, report fps),
  and add `<meta name="viewport">`/loading splash in `web/index.html` that matches the
  app background color (no white flash in dark mode).

# 6. SCREENS AND FEATURES THAT MUST WORK (all of them)

Home (greeting pools by time of day, Next Competition card incl. "Enter Tournament Mode"
when an event is today, This Season list, Saved) · Search (1 s debounce, fuzzy event +
team search, signature-events rail, past events section, index-health line) · Ranks
(Skills Runs: sortable, season/event filters, driver+programming+combined; True Skill:
precomputed board, team names via batched lookup, my-team highlight) · Event detail
(MATCHES with win-probability bars, RANKINGS with projected rank, TEAMS, SKILLS, AWARDS,
division chips, bookmark) · Team detail (identity card, season chips scoped to seasons the
team played, EVENTS/SKILLS/AWARDS, bookmark; hydrates from `teamId`/`teamNumber`) ·
Tournament Mode (live ranks, schedule with live status, awards, skills, rank-position
indicator, refresh countdown) · Match bottom-sheet with four teams → team detail · Award
winner chips → team detail · Settings (Account, My Team, Appearance, Notifications,
Tournament Mode, Dynamic Island card or its web replacement, Connection with last-synced)
· Auth screen. Every team row anywhere opens Team detail; every event reference opens
Event detail. Skeleton loaders everywhere the mobile app has them. Hero morphs where
the router keeps them.

The on-device intelligence must run unchanged in the browser: TrueSkill (qualification
matches only — `VexMatch.isQualification`), `AdvancedStats` (OPR/DPR/CCWM/EPA),
`PredictionEngine` + `MatchNet` + `ModelTuner`/`CorpusReplay`. Confirm they run off the
UI thread's critical path (the ridge solve and tuner replays can be heavy — if you see
jank, move them to `compute()`/isolates, which work on web via web workers, **without
changing numerical results**). Add a test or script that proves the web build produces
identical predictions to the VM for a fixed fixture.

# 7. HOW TO WORK

* Work in the existing repo. Add dependencies sparingly and justify each (`go_router` is
  the likely only one). Keep `flutter analyze` at **0 issues** and `flutter test` green
  (currently 84/84) at every step; add tests for new logic (responsive breakpoint
  selection, route parsing, proxy key rotation — test the JS proxy with `node --test`).
* Flutter lives at `%LOCALAPPDATA%\flutter\bin` (3.44.6 stable; already on the user PATH
  — open a new shell). First `flutter config --enable-web` and
  `flutter build web --release` once, *unchanged*, to establish a baseline before editing.
* Put new code where the codebase puts things (`lib/ui/…`, `lib/providers/…`). Match
  existing style, naming and comment density. Keep widget names/signatures stable (the
  project rule since session 16) — extend, don't rename.
* Desktop layout: introduce one `Breakpoints`/`ResponsiveShell` abstraction and use it
  everywhere; no per-screen magic numbers.
* Work in small verified increments and **look at the result at each step** with the
  browser tools (load `tabs_context_mcp` first; create your own tab; resize with
  `resize_window` to 390×844, 834×1112, 1280×800, 1440×900, 1920×1080, 2560×1440).
  Take screenshots of every screen at 390, 1280 and 1920 widths in light **and** dark.
  Look for: overflow stripes, clipped text, cards stretching, hover states missing,
  dead nav items, console errors (`read_console_messages`), failed network calls
  (`read_network_requests`).
* Never trigger `alert/confirm/prompt` dialogs in the browser tool. If a browser action
  fails 2–3 times, stop and report rather than looping.
* Secrets: never paste the VEX keys, the anon key, or any token into chat, code, docs, or
  commits. Keys go to Vercel via stdin/env only (§8). `Keys - Sheet1.csv` lives at
  `C:\Users\jonah\Downloads\Keys - Sheet1.csv` (20 keys, `Key_N,token` rows, all
  verified live); a normalized copy is at
  `%LOCALAPPDATA%\VexVortexLab\keys.csv` (`key` header, one token per line).
* Don't touch the MacServer. It is read-only for you (REST reads with the anon key). Do
  not SSH to it, restart anything, or change its Funnel/serve config. A long-running
  resync is writing to its database — don't compete for its API quota or the shared
  Cloudflare IP: **do not hammer `events.vex.com` while testing** (a handful of requests;
  prefer the Supabase reads).

# 8. DEPLOYMENT (Vercel, production)

Vercel's build image has no Flutter SDK, so **build locally and deploy the prebuilt
static output plus the serverless function**:

1. Create `web_deploy/` (git-ignored build artifact dir) assembled by a script
   `tool/build_web.ps1` that: runs
   `flutter build web --release --dart-define=VEX_API_BASE_URL=/api/v2
   --dart-define=SUPABASE_URL=https://macserver-1.tail9e3c7b.ts.net:10000
   --dart-define=SUPABASE_PUBLISHABLE_KEY=<fetched ANON_KEY>` (read the key from the admin
   page into a variable in-process; never write it to disk or echo it), copies
   `build/web/*` into `web_deploy/`, and copies `api/` next to it.
2. `web_deploy/vercel.json`: `{"framework": null, "buildCommand": null,
   "outputDirectory": ".", "cleanUrls": true, "rewrites": [ {"source":
   "/((?!api/|assets/|canvaskit/|icons/|.*\\..*).*)", "destination": "/index.html"} ],
   "headers": [ … ] }` — SPA fallback for deep links, long-lived immutable caching for
   hashed/static assets, `no-cache` on `index.html`, `flutter_service_worker.js` and
   `flutter_bootstrap.js`, correct `application/wasm` content type, and security headers
   (`X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin`,
   `Permissions-Policy` minimal, a CSP that allows only: self, the Supabase Funnel origin
   (`connect-src`), `data:`/`blob:` images, Flutter's required `wasm-unsafe-eval`/`blob:`
   workers, and Google Fonts only if the app uses them). Test the CSP in the browser — a
   too-tight CSP that blanks the app is a failure; a missing CSP is a lesser one.
3. Function config: Node 20+ runtime, `maxDuration` ≥ 15 s, region closest to the
   US East (the VEX API and the MacServer are US East), `memory` default.
4. Vercel project name `vex-vortex-web`. Use the Vercel CLI (`vercel`, or the Vercel
   plugin's `vercel:deploy` / `vercel:env` / `vercel:vercel-cli` skills). Authentication:
   if `vercel whoami` fails, run the plugin's authenticate flow and **stop and ask the
   user** to complete the browser login — do not attempt to bypass it. Confirm with the
   user which Vercel scope/team to deploy under if there is more than one.
5. Environment variables (Production **and** Preview) — set via the CLI reading from
   stdin so the value never appears in your transcript:
   * `VEX_API_KEYS` — the 20-key pool (from the normalized `keys.csv`). Mark **sensitive**.
   * Nothing else should be needed server-side; the Supabase URL/anon key are build-time
     defines in the static bundle (public by design).
6. Deploy: first a **preview** (`vercel deploy`), run §10 against it, then
   `vercel deploy --prod`. Record the production URL and the deployment ID.
7. Deployment Protection: the owner's team is 5–6 people and the data is public VEX
   statistics, so the production site should be **publicly reachable** — but check the
   project's default protection setting and tell the user what it is; don't silently
   leave production behind a Vercel login wall (that would make "deployed" a lie).
8. Add a short `docs/WEB_DEPLOY.md` (how to rebuild + redeploy, env vars, what the proxy
   does, the Cloudflare lesson) and update `CLAUDE.md` with a session note and any new
   decisions. Add `web_deploy/` and `build/` to `.gitignore`.

# 9. WHAT NOT TO DO

* Don't rewrite the app in another framework. Don't fork screens into `*_web.dart`
  copies; use one tree with responsive layout and `kIsWeb` seams.
* Don't put any VEX API key, anon key or Supabase secret in the client bundle, the repo,
  logs, or chat. The anon key is public-by-design but is still supplied only through the
  build define, matching the iOS pipeline.
* Don't make the proxy an open relay; don't disable Cloudflare/429 handling to "make it
  work"; don't scrape faster than ~2 requests/s upstream in aggregate.
* Don't "fix" read-only RLS by asking for write access or the service key. The cache is
  populated by the MacServer's own resync job.
* Don't claim parity you haven't checked. If something can't match mobile on the web
  (Live Activities, Siri), say exactly what you did instead.
* Don't delete or modify anything on the owner's other projects or on the MacServer.

# 10. VERIFICATION CHECKLIST (evidence required in your final report)

1. `flutter analyze` → 0 issues. `flutter test` → all green (state the count). `node
   --test` for the proxy → green.
2. Production URL loads in the browser tool; no console errors on first load of each
   route; no failed requests except expected ones (name them).
3. Screenshots (light+dark) of: Home, Search (idle + results for "lobster" and for a team
   number), Ranks (both tabs), an Event detail (each of the five tabs, one with a division
   picker), a Team detail (each tab), Tournament Mode, Settings, Auth — at **390, 1280 and
   1920** px wide. State any screen that you could not exercise with live data and why
   (for Tournament Mode, if no event is live today, use a recently completed event and say so).
4. Deep links: open `/team/<id>` and `/event/<id>` in a fresh tab → renders, not 404;
   browser Back/Forward work; refresh keeps state.
5. Proxy: a call through `/api/v2/seasons?program[]=1` returns 200 JSON; a disallowed
   path returns 404; the response carries the cache headers; the browser bundle and the
   network panel contain **no** `Authorization` header values for the VEX API. Show
   key rotation working (log indices, not keys) by sending a handful of *different*
   cheap requests and showing the index advancing.
6. Data parity: TrueSkill board for the current season renders from the precomputed table
   and the top-10 teams match what the mobile code would show (compare against a direct
   REST query ordered by `conservative`). Predictions on a fixed fixture equal the Dart VM
   test values.
7. Responsiveness: resize 390 → 2560 live; no overflow stripes at any width between;
   rail ↔ bottom-nav switch at the 700 px breakpoint; content capped on ultra-wide.
8. Perf: report measured frame rate while scrolling Home and Ranks (water background on),
   initial load size (`build/web` MB) and time-to-interactive on a cold cache.
9. Reduced-motion + dark mode + keyboard navigation (tab order, focus rings, `1–4`, `/`,
   `Esc`) demonstrated.
10. The final message lists: production URL, deployment ID, Vercel scope, protection
    setting, env vars set (names only), what differs from mobile and why, anything
    unverified, and any follow-ups the owner must do (e.g. confirm real sign-up works,
    consider closing open sign-ups on the Funnel).

# 11. DEFINITION OF DONE

The production URL is live and public; a person on a 1440×900 laptop sees the VEX Vortex
Riverbed UI, uses every screen in §6 against live MacServer data and the live VEX API via
the rotating-key proxy; the mobile layout still works when the window is narrowed; analyze
/ tests are green; secrets appear nowhere they shouldn't; and your report contains the
screenshots and measurements from §10. If any of that is not true, say which part is not
true instead of declaring victory.
