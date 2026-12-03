# VEX Vortex Web — build status (web-build agent)

> Live progress log for the lead. Brief: `docs/WEB_BUILD_PROMPT.md`.
> Updated after every milestone. Newest notes at the bottom of "Log".

## Current state (2026-10-17 ~15:30, session 2 of the web agent)

**DEPLOYED.** Production: **https://vex-vortex-web.vercel.app** — public (no Vercel login).

| | |
|---|---|
| Vercel project / scope | `vex-vortex-web` / `jonahchang207s-projects` (Hobby) |
| Production deployment | `dpl_3fshmU1tsxd2PUpVK83BX9S2EtUi` (`vex-vortex-niwcga1kd-…vercel.app`), region `iad1` |
| Protection | Project default "Standard Protection": **previews** need a Vercel login, **production is public** (verified: `curl` with no cookies → 200) |
| Server env vars | `VEX_KEYS_SECRET` (Production + Preview, sensitive). `VEX_API_KEYS` **removed** — see decision 14 |
| `flutter analyze` | 0 issues |
| `flutter test` | **101/101** |
| `node --test "test/web/*.test.mjs"` | **18/18** (proxy 13 + key vault 5) |
| `node test/web/parity_check.mjs` | **PARITY OK — 228/228 values bit-identical, VM vs dart2js** (baseline net, a fixed probe net, and `MatchNet.active()` as it is at run time) |

## What exists (verified on disk)

| Path | What |
|---|---|
| `lib/ui/layout/breakpoints.dart` | `Breakpoints` (700 / 1100), `LayoutSize`, `ContentCap`, `ColumnGrid` |
| `lib/ui/navigation/app_routes.dart` | URL vocabulary (`ShellRouteState`, `PaneSelection`, `AppPaths`) — pure, testable |
| `lib/ui/navigation/app_router.dart` | go_router config, `DetailFrame` (rail stays put beside pushed pages), `TournamentGate`, not-found page, `extraCodec` |
| `lib/ui/navigation/app_nav.dart` | `AppNav` (every navigation → a URL), `DetailPaneScope` (master–detail), `TabMemory` |
| `lib/ui/navigation/keyboard_shortcuts.dart` | `1–4`, `/`, `Esc` |
| `lib/ui/navigation/web_chrome*.dart` | `theme-color` meta tracks resolved light/dark (conditional import, no-op on iOS) |
| `lib/ui/widgets/nav_rail.dart` | `NavStone` (shared by bottom nav + rail), `VortexNavRail` |
| `lib/services/hybrid_vex_api_service.dart` | web data source: MacServer mirror first for history, VEX proxy for gaps |
| `api/vex.mjs`, `api/_lib/vex-proxy.mjs`, `api/_lib/key-vault.mjs` | Vercel proxy (rotation, Cloudflare 503, CDN cache headers, allow-list, coalescing) + sealed key pool |
| `test/web/vex_proxy.test.mjs`, `test/web/key_vault.test.mjs` | 18 node tests (mock upstream only) |
| `test/web/parity_fixture.dart`, `parity_main.dart`, `parity_check.mjs`, `prediction_parity_test.dart` | VM ↔ web prediction parity (see decision 15) |
| `test/web/routing_test.dart`, `reduced_motion_test.dart`, `keyboard_activation_test.dart` | route parsing / breakpoints, Reduce Motion freezes the river, Enter/Space activate stones |
| `deploy/vercel.json`, `deploy/package.json`, `deploy/.vercelignore` | copied into `web_deploy/` by the build script |
| `tool/build_web.ps1` | builds (`--no-web-resources-cdn`), assembles `web_deploy/`, seals the key pool, JWT secret scan |
| `web/index.html`, `web/splash.js`, `web/manifest.json`, `web/icons/*`, `web/favicon.png` | splash in app colours, viewport, theme-color, real app icons |
| `.gitignore` | `build/`, `web_deploy/`, `.vercel/`, `.env*` |

## §6 screens checklist (all verified live on production data, 2026-10-17)

| Screen | Verified | Notes |
|---|---|---|
| Home | ✅ | greeting pool by time of day; Next Competition = Harbor Havoc (TODAY) with Enter Tournament Mode; This Season 2-col ≥1100 |
| Search | ✅ | `/` focuses the field; `lobstah` → this-season + past Lobstah Bowl events; `lobster` → 4 teams only (see "differences"); `1698`/`96Z` → teams; master–detail pane ≥1100 |
| Ranks — Skills Runs | ✅ | sticky sortable header on wide; team names via batched lookup |
| Ranks — True Skill | ✅ | precomputed board, "top 1994 teams" (after the paging fix), my-team highlight |
| Event detail | ✅ | Worlds HS 2026 (event 64025): division chips, MATCHES 2-col, RANKINGS w/ projected rank, TEAMS, SKILLS, AWARDS w/ winner chips |
| Team detail | ✅ | deep link `/team/189332`, season chips scoped to played seasons, EVENTS/SKILLS/AWARDS |
| Tournament Mode | ✅ **LIVE event** | Harbor Havoc (64926, today) with team 1698Z: rank #4 (8-1-0 of 43), next match SF #1-1, 3-column desktop board, refresh ring |
| Match sheet → team | ✅ | Worlds Practice #1 → 74762A → `/team/91456` |
| Settings | ✅ | team number persists across reload; iPhone-only cards for Notifications / Dynamic Island |
| Auth | ✅ (UI only) | renders; empty submit shows "Enter a valid email address." — no account created, no password entered (owner to confirm real sign-up) |

## §10 evidence

1. analyze 0 · tests 101/101 · node 18/18 · parity OK (table above).
2. Production loads; per-route console: **no errors** on the final build (headless matrix + extension browser). Only expected
   non-200s: on *preview* URLs `manifest.json` used to 401 behind Vercel Auth (fixed with `crossorigin="use-credentials"`)
   and `vercel.live/feedback.js` (Vercel's preview toolbar, blocked by our CSP — preview only).
3. Screenshots: `build/web_evidence/<screen>-<390|1280|1920>-<dark|light>.png` (18 screens × 3 widths × 2 themes),
   captured from production with a private headless Brave via CDP (`Emulation.setDeviceMetricsOverride` +
   `prefers-color-scheme`), because the extension browser's window cannot be resized on this machine.
4. Deep links: `/team/189332`, `/event/64926`, `/event/64926/tournament`, `/search?q=lobster`, `/settings`, `/auth`,
   unknown paths → 200 index (curl, cold); Back/Forward walk `/search` ↔ `/search?q=1698`; reload keeps team/theme.
5. Proxy: `/api/v2/seasons?program[]=1` → 200 JSON (`"total":18`), 2nd request `x-vercel-cache: HIT`;
   `/api/v2/users`, `/api/v2/../etc`, `/api/v2/teams/1;x`, `POST /api/v2/seasons` → 404; `/api/_lib/keys.enc` → 404.
   Rotation (production logs, indices only): cold start `{"pool":20}`, then keys 13→14→…→19→0→1→2 across distinct requests.
   The app's `/api/v2` requests carry **no Authorization header** (CDP request-header audit, 7 requests); bundle secret
   scan: the only JWT is the public anon key; `assets/api_keys.csv` is the REPLACE_ME placeholder.
6. TrueSkill parity: board top 9 = direct REST `order=conservative.desc` (1940A 32.711, 1698Z 31.758, 1940H 30.533,
   2468Y 30.243, 26163X 28.547, 222B 28.494, 96Z 27.781, 85829A 27.744, 2566C 27.683). Predictions: parity table above.
7. Responsiveness: 390 / 1280 / 1920 matrix, plus `build/web_evidence/responsive/resp-<home|event|ranks|tournament>-<w>.png`
   at 600, 699, 700, 834, 1099, 1100, 1440, 2560: stepping stones at 699 → rail at 700; content capped at 2560 (~1250 px
   column centred); no clipped text or overflow seen in any of the 140 captures (release builds draw no overflow
   stripes, so this was checked by eye); 0 console errors / 0 failed requests across all 140.
8. Perf (headless Brave, 1440×900, wheel-scrolling for 6 s with the river on): Home p50 9.6 ms / p95 10.1 ms / 0 frames
   > 16.7 ms; Ranks p50 9.6 / p95 10.2 / 4 frames > 16.7 ms of 607. Cold load (cache disabled): first Flutter frame
   **903 ms**, **5.57 MB** transferred; `build/web` on disk 43.7 MB (all CanvasKit variants; only one is fetched).
9. Reduced motion: with `prefers-reduced-motion: reduce` two captures 1.5 s apart are pixel-identical (river frozen);
   without it they differ. Keyboard: `1–4`, `/` (focus lands in the field), Tab → 2 px focus ring, Enter opens the
   card (master–detail pane), Esc closes the pane, Back/Forward.

## Decisions

1. **Flutter web of the same tree, go_router.** Four tab routes build the *same* page key so the shell updates in place (tab state preserved); team/event/tournament/auth are children of `/` pushed over the shell, so deep links have Home underneath. `optionURLReflectsImperativeAPIs = true` so pushes show their real URL.
2. **Master–detail via query params** (`/search?q=…&event=123`, `/ranks?tab=trueskill&team=456`) at ≥1100 px only; pane opens only when something is selected (full-width board otherwise). Narrower widths push full pages, exactly like the phone.
3. **Rail on pushed pages:** `DetailFrame` draws the same rail in the same place; only the content runs the fluid transition, so the rail reads as persistent.
4. **Shared river clock:** every `DotMeshBackground` reads one stopwatch, so currents don't jump between pages; a nested backdrop steps aside (`_RiverScope`).
5. **Web data order:** mirror first for seasons/events/teams/matches/skills (historical), VEX API for gaps; **live** (event today / Tournament Mode) uses `liveVexApiProvider` = API only.
6. **Client cache writes skipped on web** (`SupabaseService.writesEnabled = !kIsWeb`) — every cache table is read-only for anon on the MacServer; no wasted requests or console warnings. `publishNet` now skips when signed out (would be 42501 anyway).
7. **Tournament Mode on the web does not require sign-in** (needs a team number). What sign-in unlocks on iPhone (notifications, Dynamic Island) doesn't exist on web; also makes it verifiable without creating accounts. Mobile unchanged.
8. **Notifications on web:** hidden, replaced by an "iPhone only" card (no browser Notification API — would need a service-worker design to be done properly). Dynamic Island card likewise.
9. **Theme default on web = system** (`prefers-color-scheme`) when nothing is saved; saved setting wins. Mobile default unchanged (dark).
10. **Proxy:** Web `Request/Response` handlers (`export const GET`), Node 24, `iad1`, `maxDuration 20`. `api/vex.mjs` + a `vercel.json` rewrite (`/api/v2/:path*` → `/api/vex?__path=`) instead of `api/v2/[...path].js` (plain Vercel functions have no multi-segment catch-all). Cache: live event sub-resources 25 s (+30 s SWR); event 5 min; season event lists 30 min; teams 1 h; seasons/programs 6 h.
11. **CanvasKit self-hosted** (`--no-web-resources-cdn`) so the CSP needs no gstatic script source; `fonts.gstatic.com` allowed only for Flutter's font fallback.
12. Flutter's `main.dart.js`/assets are **not content-hashed**, so nothing is marked immutable: entry files `no-cache`, canvaskit/icons/fonts 1 h + SWR.
13. **Supabase same-origin via `/sb`** (see findings) — CSP `connect-src 'self'`.
14. **Sealed key pool (session 2).** The 20-key pool is ~20 KB; a Vercel Function only gets ~4 KB of env. Production logs
    showed `{"key":4,"revoked":true,"live":4}` — VEX_API_KEYS had been truncated to 4 good keys + a cut-off 5th that 401'd.
    Now `tool/build_web.ps1` AES-256-GCM-encrypts `%LOCALAPPDATA%\VexVortexLab\keys.csv` into
    `web_deploy/api/_lib/keys.enc` (git-ignored, ciphertext only, not served — 404) and Vercel holds only the 44-char
    `VEX_KEYS_SECRET`. The secret lives at `%LOCALAPPDATA%\VexVortexLab\proxy_vault_secret.txt` (outside the repo).
    `VEX_API_KEYS` is still honoured as a small optional override. Details: `docs/WEB_DEPLOY.md`.
15. **Parity fixture (finished the half-done refactor).** Pure-Dart `test/web/parity_fixture.dart` shared by the VM golden
    test (pinned to `MatchNet.baseline()`, so the lead changing `trainedWeights` can't break it) and by
    `parity_check.mjs`, which runs the same fixture on the VM and as dart2js-in-V8 and diffs **relative** results for
    baseline + a fixed non-trivial probe net + `MatchNet.active()`. Found while doing it: the old fixture's LCG
    (`s * 1103515245`) overflows 2^53 under dart2js, so the *fixture itself* differed in the browser — every "parity"
    value mismatched. Switched to MINSTD (products < 2^47) and recaptured goldens. `flutter test --platform chrome`
    can't run here (no Chrome; Brave as `CHROME_EXECUTABLE` hangs), so the dart2js comparison is the script.
16. **SelectionArea only on the top route** (`webSelectable` in `common.dart`). An offstage page's SelectionArea threw
    "RenderBox was not laid out" while sorting selectables (cold `/event/<id>/tournament`: the event page sits offstage
    underneath). The child is under a GlobalKey so toggling reparents with state intact.
17. **Explicit Enter/Space → ActivateIntent** (`kActivateShortcuts`) on every FocusableActionDetector — Flutter's web
    default shortcuts don't bind Enter, so Tab reached a card (ring drawn) but Enter did nothing.
18. **TrueSkill board paged** (`getPrecomputedTrueSkill` → `_selectAll`, max 3000, `team_id` tiebreak): PostgREST
    `max-rows` = 1000 silently cut the old `.limit(3000)` to 1000 rows. **Shared with iOS** (same service).

## Dependencies added

- `go_router ^17.5.0` (routing, deep links, browser history)
- `flutter_web_plugins` (SDK) — `usePathUrlStrategy()`
- `web ^1.1.0` (already transitive) — `theme-color` meta via JS interop, web-only file
- No npm dependencies (the proxy and vault use Node built-ins only).

## Findings for the lead

- **⚠️ URGENT (affects iOS too): `ModelTuner.maybeRetune` takes 510 s on the Dart VM** for the MacServer's current
  Override corpus (6,593 rows → 5,239 clean quals; measured 2026-10-17 08:30 with a throwaway benchmark against live data,
  `retune=510803ms`). It is synchronous on the calling isolate, so on a phone it would freeze the UI for minutes. It
  never ran before only because `getSeasonMatches` was broken by the PGRST200 embed bug (returned `[]`); my fix makes it
  return real data. I therefore added a guard in `_learn` (`lib/providers/leaderboard_providers.dart`): **skip on web
  always** (Flutter web has no isolates — `compute()` runs inline on the page's only thread), and **skip on mobile when
  the clean corpus > 1,500 matches** (`_maxLearnCorpus`, logs a warning). Suggested real fix (your files): run the
  retune in `compute()`/`Isolate.run` on iOS and/or bound the per-rebuild `AdvancedStats` solve in
  `CorpusReplay.samples` (likely the cost — a season-wide ridge solve per 12-match rebuild). Remove/raise the cap once fixed.
- **Tailnet browsers can't call the Funnel directly**: a browser on the tailnet resolves `macserver-1…ts.net` to its
  100.x address and Chrome's Private Network Access blocks a public page from calling it (fetch hangs). The website
  therefore talks to Supabase **same-origin** via a Vercel rewrite `/sb/*` → `https://macserver-1.tail9e3c7b.ts.net:10000/*`
  (`--dart-define=SUPABASE_URL=/sb`, resolved against the page origin in `main.dart`).
- **PostgREST embeds fail on the MacServer** (no FKs): `event_matches?select=*,events!inner(season_id)` and `team_skills?select=*,teams(...)` → `PGRST200`. This broke `getSeasonMatches` and `getSeasonSkills` **on mobile too**. Fixed in `lib/services/supabase_service.dart` with two-step queries + 1000-row paging.
- **PostgREST `max-rows` is 1000** on the MacServer: any single request asking for more silently gets 1000. Fixed for
  the TrueSkill board (decision 18); worth remembering for any new query.
- **Open sign-ups:** the Funnel exposes `/auth/v1` publicly and `SITE_URL` is `http://localhost:3000`, so anyone can
  sign up and confirmation links point at localhost. Not changed (out of scope / owner's call).
- The browser-tool extension can't open `localhost` and can't resize its window on this machine; visual verification
  uses Vercel deployments and a private headless Brave (CDP) for exact viewport sizes.
- Data: `trueskill_ratings` season 204 (Override) = 1,994 rows (Content-Range). Other tables not re-counted this session.

## Blockers / requests for the lead

- None blocking. Owner follow-ups: confirm a real sign-up works end-to-end (and fix `SITE_URL`), decide on open sign-ups.

## Log

- 22:xx Survey; baseline `flutter build web` OK (unchanged code).
- 23:0x Platform guards, proxy mode in `VexApiService` (no Authorization header when `VEX_API_BASE_URL` is relative), Supabase embed fixes, hybrid source.
- 23:xx Router/shell/rail/master–detail/keyboard; desktop layouts (Home, Search, Ranks, Event, Team, Tournament, Settings, Auth); hover/focus/cursor on every tappable stone; web/index.html + icons; proxy + tests; build script; first deploy.
- (session limit hit; resumed 07:45; cut off again ~08:30)
- 14:17 Session 2 (new agent). Tree consistent: analyze 0, tests 97/97. Rebuilt, preview verified in the browser, promoted
  (deep links were 404 in the old production build only).
- 14:25 Parity refactor finished (decision 15) — found the dart2js LCG overflow.
- 14:40 Fixed `/`-focus retry, Enter activation (decision 17), preview-manifest 401. Deployed.
- 14:50 Found the truncated key pool in production logs → sealed vault (decision 14); production now `{"pool":20}`.
- 14:55 Found the SelectionArea exception on cold tournament deep links (decision 16). Fixed, deployed.
- 15:05 TrueSkill board paging (decision 18). Deployed `dpl_3fshmU1tsxd2PUpVK83BX9S2EtUi`.
- 15:40 Screenshot matrix (108) + responsive set (32) + metrics from production (headless Brave/CDP): 0 console errors,
  0 failed requests. Done.
