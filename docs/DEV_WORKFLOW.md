# How code reaches the MacServer

```
dev  ──push──▶  CI: analyze + tests  ──pass──▶  bundle  ──▶  main fast-forwarded
                                                         ──▶  GitHub release build-<id>
MacServer cron (every 5 min) ──▶ downloads the newest release ──▶ installs it
```

1. **All work lands on `dev`.** Never commit to `main` directly; `main` only
   ever holds commits that passed CI on `dev`.
2. **CI** (`.github/workflows/ci.yml`) runs on every push and pull request:
   `flutter analyze --no-fatal-infos` (Flutter 3.50 marks `material.dart`
   deprecated, so infos can't be fatal) and `flutter test`.
3. **A green push to `dev`** builds the release bundle
   (`deploy/ci/build_bundle.sh`: website, API proxy, nginx config, database
   migrations, the Linux predictor binary, the updater), fast-forwards `main`
   to that exact commit, and publishes the bundle as a GitHub release
   `build-<YYYYMMDD-HHMMSS>` (the newest 10 are kept). If `main` has commits
   `dev` lacks, the fast-forward fails and nothing is published.
4. **The MacServer** runs `~/apps/vexvortex/bin/vexvortex-update.sh` from cron
   every 5 minutes (`deploy/macserver/vexvortex-update.sh`). When a newer
   release exists it verifies the checksum, then:
   - applies new `deploy/migrations/*.sql` files (each once, tracked in
     `public.deploy_migrations`; a migration is never re-run, so a change
     needs a new file);
   - installs the site as `~/apps/vexvortex/site/releases/<id>` and swaps
     the `current` symlink (keeps 3), syncs the API proxy (restarting it only
     if it changed) and nginx.conf (checked with `nginx -t` first);
   - swaps in the new predictor, waits for its heartbeat, and rolls back to
     `vex_predictor.prev` if it doesn't come up;
   - updates itself.
   A failed release is logged and not retried until a newer one appears
   (`vexvortex-update.sh --retry` forces it). Log: `~/apps/vexvortex/update.log`.

## One-time setup

- **GitHub secret** `SUPABASE_PUBLISHABLE_KEY`: the public anon key the web
  bundle is built with (it ships in every bundle, but stays out of the repo).
  From a checkout with a local web build, without printing it:

  ```sh
  grep -o 'eyJ[A-Za-z0-9_-]*\.eyJ[A-Za-z0-9_-]*\.[A-Za-z0-9_-]*' build/web/main.dart.js \
    | head -1 | tr -d '\n' | gh secret set SUPABASE_PUBLISHABLE_KEY --repo jonahchang207/VEXVortex
  ```

  Without it the tests still run, but no bundle is built and nothing ships.
- **MacServer updater**: create a fine-grained GitHub token (Settings →
  Developer settings → Fine-grained tokens; repository access: only
  `VEXVortex`; permission: Contents read-only), then in an SSH session on the
  Mac (as `admin`):

  ```sh
  read -rsp 'GitHub token: ' T && echo && curl -fsSL \
    -H "Authorization: Bearer $T" -H "Accept: application/vnd.github.raw" \
    "https://api.github.com/repos/jonahchang207/VEXVortex/contents/deploy/macserver/install-updater.sh?ref=main" \
    | GITHUB_TOKEN="$T" bash; unset T
  ```

  It saves the token to `~/apps/secrets/github-token` (0600), installs the
  cron entry and runs the first update.

## Rolling back

- Website: `ln -sfn releases/<older-id> ~/apps/vexvortex/site/current.tmp &&
  mv -Tf ~/apps/vexvortex/site/current.tmp ~/apps/vexvortex/site/current`.
- Predictor: `cp -p ~/vexvortex-lab/vex_predictor.prev ~/vexvortex-lab/vex_predictor`,
  kill it, and let `ensure_predictor.sh` restart it.
- Code: revert on `dev` and push; the revert ships like any other change.

iOS still builds on CodeMagic (`codemagic.yaml`), separately from this.
