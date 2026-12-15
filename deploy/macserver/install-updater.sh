#!/usr/bin/env bash
# One-time setup of the VEX Vortex auto-updater on the MacServer (as admin).
# Paste this into an SSH session on the Mac; it asks for the token without
# showing it:
#
#   read -rsp 'GitHub token: ' T && echo && curl -fsSL \
#     -H "Authorization: Bearer $T" -H "Accept: application/vnd.github.raw" \
#     "https://api.github.com/repos/jonahchang207/VEXVortex/contents/deploy/macserver/install-updater.sh?ref=main" \
#     | GITHUB_TOKEN="$T" bash; unset T
#
# The token: github.com → Settings → Developer settings → Fine-grained tokens,
# repository access "Only select repositories: VEXVortex", permission
# "Contents: Read-only". It is saved to ~/apps/secrets/github-token (0600).
#
# Then cron runs ~/apps/vexvortex/bin/vexvortex-update.sh every 5 minutes;
# its log is ~/apps/vexvortex/update.log. Re-running this script is safe.
set -euo pipefail

REPO=jonahchang207/VEXVortex
token=${GITHUB_TOKEN:-}
if [ -z "$token" ]; then
  read -rsp 'GitHub token: ' token </dev/tty
  echo
fi

for c in curl python3 docker flock tar sha256sum crontab pgrep; do
  command -v "$c" >/dev/null || { echo "missing: $c" >&2; exit 1; }
done
docker exec supabase-db true 2>/dev/null ||
  { echo "can't reach the supabase-db container (is admin in the docker group?)" >&2; exit 1; }

mkdir -p "$HOME/apps/secrets" "$HOME/apps/vexvortex/bin"
(umask 077 && printf '%s' "$token" > "$HOME/apps/secrets/github-token")
chmod 600 "$HOME/apps/secrets/github-token"

curl -fsSL -H "Authorization: Bearer $token" -H "Accept: application/vnd.github.raw" \
  "https://api.github.com/repos/$REPO/contents/deploy/macserver/vexvortex-update.sh?ref=main" \
  -o "$HOME/apps/vexvortex/bin/vexvortex-update.sh"
chmod 755 "$HOME/apps/vexvortex/bin/vexvortex-update.sh"

line='*/5 * * * * flock -n /tmp/vexvortex-update.lock $HOME/apps/vexvortex/bin/vexvortex-update.sh >> $HOME/apps/vexvortex/update.log 2>&1'
{ crontab -l 2>/dev/null | grep -v 'vexvortex-update.sh' || true; echo "$line"; } | crontab -
echo "Cron installed (every 5 minutes). First update now:"
flock -n /tmp/vexvortex-update.lock "$HOME/apps/vexvortex/bin/vexvortex-update.sh" |
  tee -a "$HOME/apps/vexvortex/update.log"
