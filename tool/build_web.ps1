# VEX Vortex — build the website and assemble the Vercel deploy directory.
#
#   powershell -ExecutionPolicy Bypass -File tool\build_web.ps1
#   cd web_deploy; vercel deploy            # preview
#   cd web_deploy; vercel deploy --prod     # production
#
# Vercel's build image has no Flutter SDK, so the site is built HERE and the
# prebuilt static output is deployed together with the serverless proxy in
# api/ (see docs/WEB_DEPLOY.md).
#
# The Supabase anon key (public by design, but never committed) is read
# in-process from the MacServer admin page — tailnet only — or, on a machine
# without Tailscale, from $env:VEX_SUPABASE_ANON_KEY. It is never echoed or
# written to disk; it reaches the bundle only as a --dart-define, exactly
# like the iOS pipeline. The VEX API keys are NOT part of the build at all:
# they live in the Vercel env var VEX_API_KEYS and are only ever read by the
# proxy function.

param(
  # '/sb' = this site's origin; vercel.json rewrites /sb/* to the MacServer's
  # public API (https://api.jonahchang.com, a Cloudflare Tunnel). See main.dart.
  [string]$SupabaseUrl = '/sb',
  [string]$StatusUrl = 'https://macserver-1.tail9e3c7b.ts.net/api/status',
  [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$flutter = Join-Path $env:LOCALAPPDATA 'flutter\bin\flutter.bat'
if (-not (Test-Path $flutter)) { $flutter = 'flutter' }

if (-not $SkipBuild) {
  $anon = $env:VEX_SUPABASE_ANON_KEY
  if (-not $anon) {
    try {
      $anon = (Invoke-RestMethod -Uri $StatusUrl -TimeoutSec 20).public_keys.ANON_KEY
    } catch {
      throw "Could not read the anon key from $StatusUrl (is Tailscale up?). " +
            "Set `$env:VEX_SUPABASE_ANON_KEY instead."
    }
  }
  if (-not $anon -or $anon.Length -lt 40) { throw 'Anon key missing or malformed.' }
  Write-Host "Anon key: obtained ($($anon.Length) chars, not shown)."

  & $flutter build web --release --no-web-resources-cdn --no-wasm-dry-run --pwa-strategy=none `
    "--dart-define=VEX_API_BASE_URL=/api/v2" `
    "--dart-define=SUPABASE_URL=$SupabaseUrl" `
    "--dart-define=SUPABASE_PUBLISHABLE_KEY=$anon"
  if ($LASTEXITCODE -ne 0) { throw "flutter build web failed ($LASTEXITCODE)" }
  Remove-Variable anon
}

$out = Join-Path $root 'web_deploy'
New-Item -ItemType Directory -Force $out | Out-Null
# Clear the previous assembly but keep the Vercel project link (.vercel/).
Get-ChildItem -Force $out | Where-Object { $_.Name -ne '.vercel' } |
  Remove-Item -Recurse -Force

Copy-Item -Recurse -Force (Join-Path $root 'build\web\*') $out
New-Item -ItemType Directory -Force (Join-Path $out 'api') | Out-Null
Copy-Item -Recurse -Force (Join-Path $root 'api\*') (Join-Path $out 'api')
Copy-Item -Force (Join-Path $root 'deploy\vercel.json') $out
Copy-Item -Force (Join-Path $root 'deploy\package.json') $out
# The VEX key pool, sealed for the proxy (api/_lib/key-vault.mjs explains
# why it can't simply be an env var: ~20 KB vs a function's ~4 KB). The
# plaintext pool and the 32-byte secret both live OUTSIDE the repo, in
# %LOCALAPPDATA%\VexVortexLab; only the ciphertext lands in web_deploy/
# (git-ignored), and the secret goes to Vercel as VEX_KEYS_SECRET. Node reads
# both files itself, so neither passes through this script's variables.
$keysCsv = Join-Path $env:LOCALAPPDATA 'VexVortexLab\keys.csv'
$vaultSecret = Join-Path $env:LOCALAPPDATA 'VexVortexLab\proxy_vault_secret.txt'
if (Test-Path $keysCsv) {
  $env:VV_KEYS_CSV = $keysCsv
  $env:VV_SECRET_FILE = $vaultSecret
  $env:VV_OUT = Join-Path $out 'api\_lib\keys.enc'
  $vault = (Join-Path $root 'api\_lib\key-vault.mjs').Replace('\', '/')
  node --input-type=module -e @"
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { sealKeys, newSecret } from 'file:///$vault';
const f = process.env.VV_SECRET_FILE;
if (!existsSync(f)) { writeFileSync(f, newSecret()); console.log('Created a new vault secret at ' + f + ' -- set it in Vercel as VEX_KEYS_SECRET (see docs/WEB_DEPLOY.md).'); }
writeFileSync(process.env.VV_OUT, sealKeys(readFileSync(process.env.VV_KEYS_CSV, 'utf8'), readFileSync(f, 'utf8').trim()));
"@
  if ($LASTEXITCODE -ne 0) { throw 'sealing the key pool failed' }
  Remove-Item Env:VV_KEYS_CSV, Env:VV_SECRET_FILE, Env:VV_OUT
  Write-Host 'Key pool: sealed into web_deploy/api/_lib/keys.enc (ciphertext only).'
} else {
  Write-Warning "No $keysCsv - the proxy will only have VEX_API_KEYS (if set in Vercel)."
}

# `vercel link` drops a .env.local (an OIDC token) here; never upload it.
Copy-Item -Force (Join-Path $root 'deploy\.vercelignore') $out
Remove-Item -Force (Join-Path $out '.env*') -ErrorAction SilentlyContinue

# Guard: nothing secret may ride along. VEX API keys and Supabase keys are
# all JWTs, so find every JWT in the deploy output and decode its claims
# (never printing the token): the only one allowed is the Supabase anon key
# (iss=supabase, role=anon). Anything else — a VEX key, a service_role key —
# fails the build.
$jwt = [regex]'eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}'
$found = 0
foreach ($f in Get-ChildItem -Recurse -File $out | Where-Object { $_.Length -lt 50MB -and $_.FullName -notlike '*\.vercel\*' }) {
  foreach ($m in $jwt.Matches([IO.File]::ReadAllText($f.FullName))) {
    $payload = $m.Value.Split('.')[1].Replace('-', '+').Replace('_', '/')
    $payload += '=' * ((4 - $payload.Length % 4) % 4)
    $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
    if ($claims.iss -ne 'supabase' -or $claims.role -ne 'anon') {
      throw "Non-anon token (iss=$($claims.iss), role=$($claims.role)) found in $($f.FullName)"
    }
    $found++
  }
}
Write-Host "Secret scan: $found JWT(s) in web_deploy, all the public Supabase anon key."

$size = (Get-ChildItem -Recurse -File (Join-Path $root 'build\web') | Measure-Object Length -Sum).Sum
Write-Host ("web_deploy assembled. build/web = {0:N1} MB" -f ($size / 1MB))
