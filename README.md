# VEX Vortex

VEX V5 statistics and live tournament companion for a small team. Flutter,
iOS-only, built on CodeMagic, sideloaded with Sideloadly.

**Read `CLAUDE.md` first** — it's the living development checklist and session
context for Claude Code.

## What it does

- **Home** — time-of-day greeting, your next competition (with one-tap
  Tournament Mode when the event is today), and the rest of your season.
- **Search** — debounced (1 s) dual-source search: exact team-number / event-SKU
  lookups against the VEX API + fuzzy name search against the Supabase mirror.
- **Leaderboards** — skills standings (driver + autonomous, sortable), scoped
  season-wide or per event. True Skill tab is a placeholder for a future
  provider.
- **Tournament Mode** — polls the VEX API every minute (configurable) for
  rankings, matches, skills, and awards; diffs snapshots to fire notifications
  (rank changes, match results, awards); drives the Dynamic Island Live
  Activity and the Siri snapshot.
- **Siri** — "What's my next match in VEX Vortex?", "Where are we ranked in
  VEX Vortex?" — answered natively from an App Group snapshot, no app launch.
- **Design** — glass morphism over a dot-mesh geometric backdrop, beveled
  corners, black/gray/white with a steel-cyan signal accent, light + dark.

## Data flow

```
VEX Events API (source of truth, 80 rotating keys — "ADT" engine)
      │  success: write-through
      ▼
Supabase (robotevents_cache JSONB + typed mirror tables)
      │  API failure: fallback + "last updated …" banner
      ▼
UI (connection dot: green live / yellow cached / red offline)
```

## Setup

1. **API keys**: replace `assets/api_keys.csv` with the real key list
   (one key per line, optional `key` header).
2. **Supabase policies**: run `docs/SUPABASE_POLICIES.sql` in the Supabase SQL
   editor once, so the anon key can read/write the cache tables.
3. **Build**: push to a Git host, connect the repo in CodeMagic — the
   `ios-sideload` workflow in `codemagic.yaml` produces
   `VexVortex-unsigned.ipa` for Sideloadly. Native targets (widget extension,
   App Intents) are injected automatically by
   `scripts/add_live_activity_extension.rb`; see `docs/IOS_NATIVE_SETUP.md`.

## Local dev (any OS)

```sh
flutter pub get
flutter analyze
flutter test
```

iOS builds require macOS/Xcode — that's what CodeMagic is for.

## Layout

```
lib/
  config/       env + tuning constants
  models/       VEX API schema types (events, teams, matches, rankings, …)
  services/     key rotator, API client, Supabase cache, sync/fallback,
                tournament polling, notifications, Live Activity + Siri bridges
  providers/    Riverpod state (settings, data, search, leaderboards, tournament)
  ui/           theme, glass/dot-mesh design system, screens
ios/Runner/     AppDelegate + native bridge, ActivityKit, App Intents
ios/VexVortexWidgets/  Live Activity / Dynamic Island UI (SwiftUI)
scripts/        Xcode project injection (runs on CI)
docs/           API spec, Supabase schema + policies, iOS native setup
```
