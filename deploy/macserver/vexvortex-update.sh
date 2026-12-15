#!/usr/bin/env bash
# VEX Vortex updater for the MacServer. Installs the newest release that CI
# published (.github/workflows/ci.yml, built by deploy/ci/build_bundle.sh):
#
#   1. database migrations (deploy/migrations/*.sql), each applied once
#   2. the website, API proxy and nginx config (same layout and checks as
#      tool/deploy_macserver.ps1 used)
#   3. the prediction daemon, health-checked by its heartbeat and rolled
#      back if the new binary doesn't come up
#   4. this script itself
#
# Cron runs it every 5 minutes (install-updater.sh sets that up); it does
# nothing when the newest release is already installed. A release that fails
# is not retried until a newer one appears (or run with --retry).
#
# Needs ~/apps/secrets/github-token (a fine-grained token with read-only
# "Contents" on the repo), curl, python3, docker (admin is in the docker
# group), tar and sha256sum.
set -euo pipefail

REPO=${VEXVORTEX_REPO:-jonahchang207/VEXVortex}
APPS=$HOME/apps
APP=$APPS/vexvortex
LAB=$HOME/vexvortex-lab
TOKEN_FILE=$APPS/secrets/github-token
DEPLOYED=$APP/deployed-release
FAILED=$APP/failed-release
WORK=$APP/incoming
LOG=$APP/update.log

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*"; }
tag=
die() {
  log "FAILED: $*"
  if [ -n "$tag" ]; then echo "$tag" > "$FAILED"; fi
  exit 1
}

# Keep the log (cron appends to it) from growing without bound.
if [ -f "$LOG" ] && [ "$(stat -c %s "$LOG")" -gt 5000000 ]; then
  tail -c 1000000 "$LOG" > "$LOG.tmp" && mv -f "$LOG.tmp" "$LOG"
fi

[ -s "$TOKEN_FILE" ] || { log "no GitHub token at $TOKEN_FILE"; exit 1; }
token=$(<"$TOKEN_FILE")
gh_api() {
  curl -fsSL --retry 2 -H "Authorization: Bearer $token" \
    -H "X-GitHub-Api-Version: 2022-11-28" "$@"
}
json() { python3 -c "import json,sys; d=json.load(sys.stdin); $1"; }

latest=$(gh_api -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/$REPO/releases/latest") || {
  log "could not read the latest release"
  exit 1
}
tag=$(json 'print(d["tag_name"])' <<<"$latest")
release=${tag#build-}
if [ "$(cat "$DEPLOYED" 2>/dev/null)" = "$tag" ]; then exit 0; fi
if [ "${1:-}" != "--retry" ] && [ "$(cat "$FAILED" 2>/dev/null)" = "$tag" ]; then
  exit 0
fi
case "$release" in
  [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]) ;;
  *) die "unexpected release tag $tag" ;;
esac

# ── Download and verify ────────────────────────────────────────────────────
rm -rf "$WORK"
mkdir -p "$WORK/bundle"
for name in "vexvortex-$release.tgz" "vexvortex-$release.tgz.sha256"; do
  id=$(json "print(next(a['id'] for a in d['assets'] if a['name'] == '$name'))" \
    <<<"$latest") || die "release has no asset $name"
  # The asset URL redirects to storage; curl drops the token on that hop.
  gh_api -H "Accept: application/octet-stream" -o "$WORK/$name" \
    "https://api.github.com/repos/$REPO/releases/assets/$id" || die "download $name"
done
(cd "$WORK" && sha256sum -c --quiet "vexvortex-$release.tgz.sha256") ||
  die "checksum mismatch"
tar -xzf "$WORK/vexvortex-$release.tgz" -C "$WORK/bundle"
B=$WORK/bundle
commit=$(json 'print(d["commit"][:7])' < "$B/manifest.json")
log "installing $tag (commit $commit)"

# ── 1. Database migrations ─────────────────────────────────────────────────
psql() {
  docker exec -i supabase-db psql -U postgres -d postgres -X -q \
    -v ON_ERROR_STOP=1 "$@"
}
psql -c "create table if not exists public.deploy_migrations (
           name text primary key,
           sha256 text not null,
           applied_at timestamptz not null default now());
         revoke all on public.deploy_migrations from anon, authenticated;" \
  >/dev/null || die "migrations table"
for f in "$B"/migrations/*.sql; do
  [ -e "$f" ] || continue
  name=$(basename "$f")
  case "$name" in
    *[!A-Za-z0-9._-]*) die "bad migration name $name" ;;
  esac
  sum=$(sha256sum "$f" | cut -d' ' -f1)
  have=$(psql -tA -c "select sha256 from public.deploy_migrations where name = '$name'") ||
    die "reading applied migrations"
  if [ -z "$have" ]; then
    psql -1 < "$f" >/dev/null || die "migration $name"
    psql -c "insert into public.deploy_migrations (name, sha256) values ('$name', '$sum')" \
      >/dev/null
    log "applied migration $name"
  elif [ "$have" != "$sum" ]; then
    log "migration $name changed after it was applied; not re-run (add a new file)"
  fi
done

# ── 2. Website, proxy, nginx ───────────────────────────────────────────────
mkdir -p "$APP/site/releases" "$APP/api"
rel=$APP/site/releases/$release
rm -rf "$rel"
cp -R "$B/site" "$rel"
restart=
for f in server.mjs vex-proxy.mjs; do
  if ! cmp -s "$B/api/$f" "$APP/api/$f"; then
    cp "$B/api/$f" "$APP/api/$f"
    restart=1
  fi
done
(
  cd "$APPS"
  if [ -n "$restart" ]; then docker compose up -d --force-recreate vexvortex-api; fi
  docker compose up -d vexvortex-api vexvortex
) >/dev/null 2>&1 || die "docker compose"
# nginx.conf goes live BEFORE the new index.html, which needs its /v/ route.
if ! cmp -s "$B/nginx.conf" "$APP/nginx.conf"; then
  cp "$APP/nginx.conf" "$APP/nginx.conf.prev" 2>/dev/null || true
  # cp keeps the inode, so the running container sees the new file at once.
  cp "$B/nginx.conf" "$APP/nginx.conf"
  if ! (cd "$APPS" && docker compose exec -T vexvortex nginx -t -q); then
    cp "$APP/nginx.conf.prev" "$APP/nginx.conf"
    die "nginx.conf rejected by nginx -t; kept the previous one"
  fi
  (cd "$APPS" && docker compose exec -T vexvortex nginx -s reload -q)
fi
ln -sfn "releases/$release" "$APP/site/current.tmp"
mv -Tf "$APP/site/current.tmp" "$APP/site/current"
ls -1dt "$APP"/site/releases/* | tail -n +4 | xargs -r rm -rf
log "site live: release $release"

# ── 3. Prediction daemon ───────────────────────────────────────────────────
pids() { pgrep -f 'vex_predictor --local-db' || true; }
stop_predictor() {
  local p
  p=$(pids)
  [ -z "$p" ] && return 0
  kill $p 2>/dev/null || true
  for _ in $(seq 1 30); do
    [ -z "$(pids)" ] && return 0
    sleep 0.5
  done
  pkill -9 -f 'vex_predictor --local-db' || true
}
start_predictor() {
  if [ -x "$LAB/ensure_predictor.sh" ]; then
    "$LAB/ensure_predictor.sh" >/dev/null 2>&1 || true
  else
    (cd "$LAB" && nohup setsid ./vex_predictor --local-db >> predictor.log 2>&1 &)
  fi
}
# The watchdog cron can restart the OLD binary between our stop and swap;
# a process still running a replaced binary shows "(deleted)" on its exe.
runs_new_binary() {
  local p
  p=$(pids)
  [ -n "$p" ] || return 1
  for pid in $p; do
    case "$(readlink "/proc/$pid/exe" 2>/dev/null)" in *"(deleted)") return 1 ;; esac
  done
}
heartbeat_after() { # epoch seconds; waits up to 4 minutes
  for _ in $(seq 1 48); do
    local hb
    hb=$(stat -c %Y "$LAB/predictor.heartbeat" 2>/dev/null || echo 0)
    if [ "$hb" -gt "$1" ] && runs_new_binary; then return 0; fi
    sleep 5
  done
  return 1
}
new=$B/predictor/vex_predictor
if [ -f "$new" ] && ! cmp -s "$new" "$LAB/vex_predictor"; then
  install -m 755 "$new" "$LAB/vex_predictor.new"
  cp -p "$LAB/vex_predictor" "$LAB/vex_predictor.prev" 2>/dev/null || true
  stop_predictor
  mv -f "$LAB/vex_predictor.new" "$LAB/vex_predictor"
  runs_new_binary || stop_predictor
  t0=$(date +%s)
  start_predictor
  if heartbeat_after "$t0"; then
    log "predictor updated"
  else
    log "the new predictor never came up; rolling back"
    stop_predictor
    if [ -f "$LAB/vex_predictor.prev" ]; then
      cp -p "$LAB/vex_predictor.prev" "$LAB/vex_predictor"
    fi
    start_predictor
    die "predictor rolled back"
  fi
fi

# ── 4. This script ─────────────────────────────────────────────────────────
self=$APP/bin/vexvortex-update.sh
if [ -f "$B/bin/vexvortex-update.sh" ] && ! cmp -s "$B/bin/vexvortex-update.sh" "$self"; then
  # mv swaps the inode, so this running copy keeps reading the old one.
  install -m 755 "$B/bin/vexvortex-update.sh" "$self.new" && mv -f "$self.new" "$self"
  log "updater updated"
fi

echo "$tag" > "$DEPLOYED"
rm -f "$FAILED"
rm -rf "$WORK"
log "done: $tag"
