# VEX Vortex — security review (2026-07-24)

Scope: the whole Dart codebase, the Supabase policy/schema SQL, the iOS
native layer's entitlements and Info.plist, and the repo's git history.
This is a read-of-the-code review, not a live pentest against the running
Supabase project.

---

## Fixed in this pass

### 1. PostgREST filter injection in team search — *high*

`SupabaseService.searchTeams` interpolated the user's raw search box text
into a PostgREST `or()` expression:

```dart
.or('number.ilike.%$query%,team_name.ilike.%$query%')
```

`or()` is not a bound parameter — PostgREST parses it as a filter
mini-language, where `,` separates clauses and `(` `)` nest them. A search
for `x,id.gt.0` closes the intended clause and appends a filter of the
searcher's choosing, evaluated server-side against `public.teams`.

Impact is bounded today: the anon role already holds `select` on that table,
so nothing is reachable that a direct query couldn't reach anyway. It is
still an injection into a query language, and it stops being bounded the
moment any table gains a narrower policy — which is exactly what
recommendation A below proposes.

**Fixed:** `SupabaseService.sanitizeFilterTerm` neutralises the filter
metacharacters (`, ( ) "`), applied to both search paths. Four tests in
`test/widget_test.dart`.

### 2. LIKE wildcard injection in both search paths — *medium*

Neither search escaped `%`, `_`, `*` or `\`. Beyond the correctness bug
(every search silently over-matched), a query of `%` alone became
`ilike '%%%'` — a full-table match returning `limit` arbitrary rows.
Same fix; a term that collapses to nothing now short-circuits to an empty
result instead of issuing a bare scan.

### 3. Rejected API keys stayed in rotation — *low*

`vex_api_service` treated HTTP 401 as a rate limit, so a key the API had
rejected outright rejoined the rotation after every 90-second cooldown and
burned another request. Across an 80-key CSV one revoked or mistyped key
would do that indefinitely. 401 now removes the key for the session
(`ApiKeyRotator.reportRevoked`); 429 and 403 still cool down and heal.

### 4. Debug logging in release builds — *low*

The shared logger printed at debug level in release. No secrets go through
it — the rotator already truncates keys to their last six characters — but
the info stream narrates cache keys, event ids and API paths into device
logs, which anyone who can attach Console.app to a sideloaded phone can
read. Release builds are now warning-and-above.

---

## Verified clean

- **No secrets in git history.** `assets/api_keys.csv` has only ever been
  committed as the `REPLACE_ME…` placeholder (one commit, the initial
  build). No `service_role` key appears anywhere in the repo.
- **`lib/config/env.dart`** holds only `String.fromEnvironment` lookups with
  inert placeholder defaults; real values arrive as `--dart-define` from the
  CodeMagic `vex_supabase` group.
- **No ATS exceptions** in `ios/Runner/Info.plist` — no
  `NSAllowsArbitraryLoads`, no exception domains. All VEX and Supabase
  traffic is TLS-enforced by the platform.
- **App Group / Siri snapshot payload** (`siri_snapshot_service.dart`) is
  public competition data only: team number, event name, next match, rank,
  record. No tokens, no credentials, no PII.
- **`user_favorites` RLS** is correctly scoped to `auth.uid() = user_id` on
  all four verbs (`docs/SUPABASE_AUTH.sql`).
- **Auth error handling** surfaces Supabase's own `AuthException` messages
  and a generic string otherwise — no extra account-existence oracle beyond
  what Supabase itself returns.

---

## Outstanding — your call

### A. The anon key can write every cache table — *medium*

`docs/SUPABASE_POLICIES.sql` grants `insert` and `update` `with check (true)`
on `robotevents_cache`, `events`, `teams`, `team_skills`, `event_matches`,
`seasons`, and `trueskill_ratings`. The publishable key ships inside the IPA
and is trivially extractable, so anyone who pulls it can corrupt the shared
cache — bogus rankings, fabricated events — for the whole team. No `delete`
policy exists, so the blast radius is corruption, not deletion.

Cheapest real fix: add `to authenticated` to each write policy.

```sql
create policy "auth insert events" on public.events
  for insert to authenticated with check (true);
```

The cost is that signed-out write-through stops, so the search index and the
TrueSkill corpus only grow for signed-in users. The app already gates
favorites and Tournament Mode behind sign-in, so for a 5–6 person team this
is probably the right trade — but it changes live behaviour on a database I
can't see, so I've left the SQL alone rather than deciding for you.

### B. Sessions live in UserDefaults, not the Keychain — *medium*

`supabase_flutter`'s default `LocalStorage` writes the refresh token into
NSUserDefaults, which lands in an unencrypted device backup. Fixing it means
adding `flutter_secure_storage` and a custom `LocalStorage` implementation —
a new dependency against a threat model (attacker has the phone or its
backup) that may not be worth it for this app. Flagging, not fixing.

### C. `assets/api_keys.csv` is tracked and CI overwrites it — *low*

In git it's the placeholder; on CodeMagic it's overwritten with 80 real keys
before the build. That's the right design, but it means one careless
`git add -A` after a local experiment commits the real keys. Make it
impossible without touching CI:

```bash
git update-index --skip-worktree assets/api_keys.csv
```

### D. `tool/push_trueskill.dart:25` hardcodes the anon JWT — *low*

Same grade as the publishable key (RLS-governed, ships in the app regardless)
so this isn't a leak — but it pins one specific project into a committed
file. Move it to an environment variable when convenient.

### E. `robotevents_cache` grows without bound — *not security, cost*

`expires_at` is written on every row and nothing ever enforces it. When the
table starts to matter, one scheduled statement handles it:

```sql
delete from public.robotevents_cache where expires_at < now();
```
