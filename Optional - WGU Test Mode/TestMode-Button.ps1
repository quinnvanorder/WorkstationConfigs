# WGU Test Mode button (desktop shortcut). Runs as you, no admin needed.
# Turns test mode ON right away: tells the guard (SYSTEM) and the NAS, then shows what's locked down.
# It can't be turned off from here: tell Claude "all clear" and the desktop goes back to normal within ~2 minutes.
$ErrorActionPreference = "Continue"
$Dir = "C:\ProgramData\TestMode"
$Cfg = Get-Content "$Dir\config.json" -Raw | ConvertFrom-Json
$host.UI.RawUI.WindowTitle = "WGU Test Mode"
$t0 = Get-Date
function Now { (Get-Date).ToString("yyyy-MM-ddTHH:mm:sszzz") }
# What's running right now, before anything is stopped, so the all clear can start exactly these again.
$running = @($Cfg.tasks | ? { (Get-ScheduledTask -TaskName $_ -EA SilentlyContinue).State -eq "Running" })
$tray = [bool](Get-Process tailscale-ipn -EA SilentlyContinue)
$claude = [bool](Get-Process claude -EA SilentlyContinue)
function Request($nasOk) { @{ mode = "on"; at = (Now); nas_ok = $nasOk; running_tasks = $running; tray = $tray; claude = $claude } | ConvertTo-Json | Set-Content "$Dir\inbox\request.json" -Encoding UTF8 }

Write-Host "WGU TEST MODE: locking the desktop away from the NAS..." -ForegroundColor Yellow
Request $false
$nasOk = $false
try {
  $tok = (Get-Content "$Dir\nas.token" -Raw -ErrorAction Stop).Trim()
  $r = Invoke-RestMethod -Uri "$($Cfg.nas_url)/api/testmode/on" -Method POST -Body "{}" -ContentType "application/json" -Headers @{ Authorization = "Bearer $tok" } -TimeoutSec 8
  $nasOk = ($r.mode -eq "on")
} catch {}
if ($nasOk) { Request $true; Write-Host "  NAS: test mode ON (no connections to this PC until your all clear)" -ForegroundColor Green }
else { Write-Host "  NAS: not reached right now. The guard keeps trying; the PC is locked down either way." -ForegroundColor DarkYellow }

# Things running as you stop right away; the guard (SYSTEM) does the rest.
Start-ScheduledTask -TaskName "TestModeGuard" -EA SilentlyContinue
foreach ($n in $Cfg.tasks) { Stop-ScheduledTask -TaskName $n -EA SilentlyContinue }
wsl.exe --shutdown 2>$null
foreach ($n in $Cfg.kill_names) { Get-Process -Name $n -EA SilentlyContinue | Stop-Process -Force -EA SilentlyContinue }

Write-Host "  Waiting for the guard..." -NoNewline
$st = $null
for ($i = 0; $i -lt 45; $i++) {
  Start-Sleep 2; Write-Host "." -NoNewline
  $st = $null
  if (Test-Path "$Dir\status.json") { try { $st = Get-Content "$Dir\status.json" -Raw -ErrorAction Stop | ConvertFrom-Json } catch { $st = $null } }
  if ($st -and $st.mode -eq "on" -and [datetime]$st.at -gt $t0.AddSeconds(-1)) { break } else { $st = $null }
}
Write-Host ""
if ($st) {
  Write-Host ""; Write-Host "TEST MODE IS ON (since $($st.since))" -ForegroundColor Green
  $st.services.psobject.Properties | % { Write-Host ("  service {0,-12} {1}" -f $_.Name, $_.Value) }
  $st.tasks.psobject.Properties   | % { Write-Host ("  task    {0,-18} {1}" -f $_.Name, $_.Value) }
  Write-Host "  NAS blocked in firewall: $($st.firewall)"
  Write-Host "  $($st.nas)"
  Write-Host ""; Write-Host "Stays on through reboots. To end it, tell Claude: all clear." -ForegroundColor Cyan
} else {
  Write-Host "The guard hasn't reported yet (it runs every minute). Test mode is requested; check again in a minute," -ForegroundColor DarkYellow
  Write-Host "or open $Dir\status.json." -ForegroundColor DarkYellow
}
Write-Host ""; Read-Host "Press Enter to close"
