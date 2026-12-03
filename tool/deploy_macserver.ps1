# VEX Vortex — build the website and deploy it to the MacServer
# (https://vexvortex.jonahchang.com, tunnel macserver-apps; see
# C:\Users\jonah\Progects\jonahchang.com\README.md).
#
#   powershell -ExecutionPolicy Bypass -File tool\deploy_macserver.ps1
#   powershell -ExecutionPolicy Bypass -File tool\deploy_macserver.ps1 -SkipBuild
#
# Builds with tool\build_web.ps1 (anon key + secret scan), uploads build\web
# as a new release to ~/apps/vexvortex/site/releases/<id> on the Mac, points
# the `current` symlink at it atomically, and keeps the last 3 releases.
# Also syncs the proxy (deploy/macserver/server.mjs + api/_lib/vex-proxy.mjs)
# and nginx.conf, restarting only what changed. Needs Tailscale SSH.

param(
  [string]$Target = 'admin@macserver-1.tail9e3c7b.ts.net',
  [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

if (-not $SkipBuild) {
  & powershell -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'build_web.ps1')
  if ($LASTEXITCODE -ne 0) { throw "build_web.ps1 failed ($LASTEXITCODE)" }
}

$web = Join-Path $root 'build\web'
if (-not (Test-Path (Join-Path $web 'main.dart.js'))) { throw 'build\web is missing; build first.' }

$id = Get-Date -Format 'yyyyMMdd-HHmmss'
$stage = Join-Path $env:TEMP "vexvortex-deploy-$id"
New-Item -ItemType Directory -Force "$stage\api" | Out-Null
Copy-Item (Join-Path $root 'deploy\macserver\server.mjs') "$stage\api\"
Copy-Item (Join-Path $root 'api\_lib\vex-proxy.mjs') "$stage\api\"
Copy-Item (Join-Path $root 'deploy\macserver\nginx.conf') $stage
# Point index.html at /v/<id>/ for everything it loads (see the /v/ location
# in deploy/macserver/nginx.conf for why); canvaskit stays unversioned.
$site = Join-Path $stage 'site'
Copy-Item -Recurse $web $site
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Edit-Text($path, $old, $new) {
  $text = [IO.File]::ReadAllText($path, $utf8)
  if (-not $text.Contains($old)) { throw "'$old' not found in $path" }
  [IO.File]::WriteAllText($path, $text.Replace($old, $new), $utf8)
}
Edit-Text "$site\index.html" 'src="flutter_bootstrap.js"' "src=`"v/$id/flutter_bootstrap.js`""
Edit-Text "$site\index.html" 'src="splash.js"' "src=`"v/$id/splash.js`""
Edit-Text "$site\flutter_bootstrap.js" '_flutter.loader.load();' `
  "_flutter.loader.load({config: {entrypointBaseUrl: `"/v/$id/`", assetBase: `"/v/$id/`"}});"
tar -C $site -czf "$stage\site.tgz" .
if ($LASTEXITCODE -ne 0) { throw 'packing build\web failed' }

$remote = @"
set -eu
cd ~/apps/vexvortex
mkdir -p site/releases api incoming
rel=site/releases/$id
mkdir -p "`$rel"
tar -xzf incoming/site.tgz -C "`$rel"
restart=""
for f in server.mjs vex-proxy.mjs; do
  cmp -s incoming/api/`$f api/`$f || { cp incoming/api/`$f api/`$f; restart="vexvortex-api"; }
done
(cd ~/apps
 if [ -n "`$restart" ]; then docker compose up -d --force-recreate vexvortex-api; fi
 docker compose up -d vexvortex-api vexvortex)
# nginx.conf goes live BEFORE the new index.html, which needs its /v/ route.
if ! cmp -s incoming/nginx.conf nginx.conf; then
  # cp keeps the inode, so the running container sees the new file at once.
  cp nginx.conf nginx.conf.prev 2>/dev/null || true
  cp incoming/nginx.conf nginx.conf
  if ! (cd ~/apps && docker compose exec -T vexvortex nginx -t -q); then
    cp nginx.conf.prev nginx.conf
    echo "nginx.conf rejected by nginx -t; kept the previous one" >&2
    exit 1
  fi
  (cd ~/apps && docker compose exec -T vexvortex nginx -s reload -q)
fi
ln -sfn "releases/$id" site/current.tmp && mv -Tf site/current.tmp site/current
rm -rf incoming
ls -1dt site/releases/* | tail -n +4 | xargs -r rm -rf
echo "deployed $id"
"@

# Shipped as a file: piping from PowerShell 5.1 prepends a BOM to line 1.
[IO.File]::WriteAllText("$stage\deploy.sh", ($remote -replace "`r", ''), $utf8)
ssh $Target 'rm -rf ~/apps/vexvortex/incoming && mkdir -p ~/apps/vexvortex/incoming/api'
scp -q "$stage\site.tgz" "$stage\nginx.conf" "$stage\deploy.sh" "${Target}:apps/vexvortex/incoming/"
scp -q "$stage\api\server.mjs" "$stage\api\vex-proxy.mjs" "${Target}:apps/vexvortex/incoming/api/"
ssh $Target 'cp ~/apps/vexvortex/incoming/deploy.sh /tmp/vexvortex-deploy.sh && bash /tmp/vexvortex-deploy.sh; s=$?; rm -f /tmp/vexvortex-deploy.sh; exit $s'
if ($LASTEXITCODE -ne 0) { throw "remote deploy failed ($LASTEXITCODE)" }
Remove-Item -Recurse -Force $stage
Write-Host "Live: https://vexvortex.jonahchang.com (release $id)"
