# VEX Vortex — full VEX data resync into the MacServer's Supabase.
#
# Mirrors every season, all VRC teams, every event, every match of every round
# and every skills run, and recomputes qualification-only TrueSkill for every
# season. Round-robin over the key pool, capped to what Cloudflare allows
# (see tool/key_pool.dart). Resumable and idempotent.
#
# Preferred: run it ON the MacServer (survives this PC sleeping):
#   see "Where it runs" in CLAUDE.md -> ~/vexvortex-lab/vex_resync --all --local-db
#
# From this PC (over Tailscale SSH, no API secret needed):
#   powershell -File tool\seed_all_trueskill.ps1 [-Last 2] [-NoTeams]
#
# Keys: %LOCALAPPDATA%\VexVortexLab\keys.csv (outside the repo; 'Key_N,token'
# rows or one token per line).

param(
  [int]$Last = 0,       # 0 = every season; N = newest N
  [switch]$NoTeams
)

$extra = @()
if ($Last -gt 0) { $extra += "--last=$Last" } else { $extra += "--all" }
if ($NoTeams) { $extra += "--no-teams" }

& "$env:LOCALAPPDATA\flutter\bin\dart.bat" run tool/push_trueskill.dart @extra
