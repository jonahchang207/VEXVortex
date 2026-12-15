#!/usr/bin/env bash
# Builds everything the MacServer runs into one release bundle (CI, Linux):
#
#   site/              the website (index.html loads from /v/<release>/)
#   api/               the VEX API proxy (server.mjs + vex-proxy.mjs)
#   nginx.conf
#   migrations/*.sql   database migrations, applied in name order
#   predictor/vex_predictor   the prediction daemon (Linux x64)
#   bin/vexvortex-update.sh   the server's updater (it updates itself)
#   manifest.json
#
# Output: dist/vexvortex-<release>.tgz and its .sha256, and the release id in
# dist/release.txt. The Supabase anon key arrives in $SUPABASE_PUBLISHABLE_KEY
# (a repository secret); it is public by design (it ships in every bundle) but
# is never echoed. The build fails if any other JWT shows up in the output.
set -euo pipefail
cd "$(dirname "$0")/../.."

: "${SUPABASE_PUBLISHABLE_KEY:?set the SUPABASE_PUBLISHABLE_KEY secret}"
if [ "${#SUPABASE_PUBLISHABLE_KEY}" -lt 40 ]; then
  echo "SUPABASE_PUBLISHABLE_KEY looks malformed" >&2
  exit 1
fi

# nginx serves /v/<release>/ only for ids shaped like 20261215-142233.
release=$(date -u +%Y%m%d-%H%M%S)
sha=${GITHUB_SHA:-$(git rev-parse HEAD)}

flutter build web --release --no-web-resources-cdn --no-wasm-dry-run \
  --pwa-strategy=none \
  --dart-define=VEX_API_BASE_URL=/api/v2 \
  --dart-define=SUPABASE_URL=/sb \
  --dart-define=SUPABASE_PUBLISHABLE_KEY="$SUPABASE_PUBLISHABLE_KEY"

# Secret scan: the anon key is the only token allowed in the bundle.
leaks=$(grep -rhoE 'eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}' build/web |
  sort -u | grep -vxF "$SUPABASE_PUBLISHABLE_KEY" || true)
if [ -n "$leaks" ]; then
  echo "A token other than the public anon key is in build/web; refusing to ship." >&2
  exit 1
fi

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage"/{api,migrations,predictor,bin}
cp -R build/web "$stage/site"

# index.html and the bootstrap load everything from /v/<release>/ (see the
# /v/ location in deploy/macserver/nginx.conf): Cloudflare caches fixed URLs
# for hours, so a new build must never reuse one.
replace() { # file old new
  python3 - "$@" <<'PY'
import sys
path, old, new = sys.argv[1:4]
text = open(path, encoding='utf-8').read()
if old not in text:
    sys.exit(f"'{old}' not found in {path}")
open(path, 'w', encoding='utf-8').write(text.replace(old, new))
PY
}
replace "$stage/site/index.html" 'src="flutter_bootstrap.js"' "src=\"v/$release/flutter_bootstrap.js\""
replace "$stage/site/index.html" 'src="splash.js"' "src=\"v/$release/splash.js\""
replace "$stage/site/flutter_bootstrap.js" '_flutter.loader.load();' \
  "_flutter.loader.load({config: {entrypointBaseUrl: \"/v/$release/\", assetBase: \"/v/$release/\"}});"

cp deploy/macserver/server.mjs api/_lib/vex-proxy.mjs "$stage/api/"
cp deploy/macserver/nginx.conf "$stage/"
cp deploy/migrations/*.sql "$stage/migrations/" 2>/dev/null || true
cp deploy/macserver/vexvortex-update.sh "$stage/bin/"
chmod 755 "$stage/bin/vexvortex-update.sh"

dart compile exe tool/predict_service.dart -o "$stage/predictor/vex_predictor"

cat > "$stage/manifest.json" <<EOF
{"release": "$release", "commit": "$sha", "built_at": "$(date -u +%FT%TZ)"}
EOF

mkdir -p dist
tar -C "$stage" -czf "dist/vexvortex-$release.tgz" .
(cd dist && sha256sum "vexvortex-$release.tgz" > "vexvortex-$release.tgz.sha256")
echo "$release" > dist/release.txt
echo "built release $release from $sha"
