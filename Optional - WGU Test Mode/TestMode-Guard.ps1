# WGU Test Mode guard. Runs as SYSTEM: at startup and every minute (task "TestModeGuard").
# While test mode is on it keeps the PC closed to the NAS and keeps every NAS-driven job off:
#   - disables + stops the NAS-work scheduled tasks and the sshd / Tailscale services (saved first, put back after)
#   - stops WSL, kills llama/ffmpeg, the Tailscale tray, the Claude desktop app (+ its CoworkVMService) and NAS job scripts
#   - blocks inbound traffic from the NAS in Windows Firewall
# The only way back is the NAS saying "off" (Claude runs pc-testmode off on Quinn's all clear in a chat).
# The guard asks the NAS itself (outbound, every ~2 min, never while a proctoring app is running).
# Local files can only turn test mode ON (inbox\request.json from the desktop button), never off.
param([switch]$ForceRestore, [string]$Dir = "C:\ProgramData\TestMode")
$ErrorActionPreference = "Continue"
# (Dir is a parameter only so a sandbox copy can be tested)
$StateF = "$Dir\state.json"; $SavedF = "$Dir\saved.json"; $StatusF = "$Dir\status.json"
$ReqF = "$Dir\inbox\request.json"; $LogF = "$Dir\guard.log"; $FwName = "WGU Test Mode - block NAS"
$Cfg = Get-Content "$Dir\config.json" -Raw | ConvertFrom-Json

function Log($m) {
  $line = "{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $m
  Add-Content -Path $LogF -Value $line
  if ((Get-Item $LogF).Length -gt 512KB) { $k = Get-Content $LogF -Tail 1000; Set-Content $LogF $k }
}
function Now { (Get-Date).ToString("yyyy-MM-ddTHH:mm:sszzz") }
function Save-Json($obj, $path) { $t = "$path.tmp"; $obj | ConvertTo-Json -Depth 6 | Set-Content -Path $t -Encoding UTF8; Move-Item -Force $t $path }
function Read-State {
  if (-not (Test-Path $StateF)) { return @{ mode = "off" } }
  try { $s = Get-Content $StateF -Raw | ConvertFrom-Json; $h = @{}; $s.psobject.Properties | % { $h[$_.Name] = $_.Value }; return $h }
  catch { Log "state.json unreadable: staying ON"; return @{ mode = "on"; since = (Now); nas_seen_on = $false } }
}
function Nas($method, $path) {
  $tok = (Get-Content "$Dir\nas.token" -Raw).Trim()
  $p = @{ Uri = "$($Cfg.nas_url)$path"; Method = $method; Headers = @{ Authorization = "Bearer $tok" }; TimeoutSec = 8 }
  if ($method -eq "POST") { $p.Body = "{}"; $p.ContentType = "application/json" }
  return Invoke-RestMethod @p
}

function Enter-TestMode($state, $req) {
  if (-not (Test-Path $SavedF)) {
    $saved = @{ at = (Now); services = @{}; tasks = @{} }
    foreach ($n in $Cfg.services) { $s = Get-Service $n -EA SilentlyContinue; if ($s) { $saved.services[$n] = @{ start = "$($s.StartType)"; running = ($s.Status -eq "Running") } } }
    foreach ($n in $Cfg.tasks) { $t = Get-ScheduledTask -TaskName $n -EA SilentlyContinue; if ($t) { $saved.tasks[$n] = @{ enabled = ($t.State -ne "Disabled"); running = ($t.State -eq "Running") } } }
    $saved.tray = [bool](Get-Process tailscale-ipn -EA SilentlyContinue) -or [bool]$req.tray
    $saved.claude = [bool](Get-Process claude -EA SilentlyContinue) -or [bool]$req.claude
    # The button stops your tasks before the guard gets here, so it says which were running (only names in config.json count).
    foreach ($n in @($req.running_tasks)) { if ($saved.tasks.ContainsKey("$n")) { $saved.tasks["$n"].running = $true } }
    Save-Json $saved $SavedF
  }
  $state = @{ mode = "on"; since = (Now); nas_seen_on = [bool]$req.nas_ok; last_poll = $null }
  Save-Json $state $StateF
  Log "ENTER test mode (button at $($req.at), NAS told by button: $([bool]$req.nas_ok))"
  return $state
}

function Enforce {
  foreach ($n in $Cfg.tasks) {
    $t = Get-ScheduledTask -TaskName $n -EA SilentlyContinue
    if ($t) { if ($t.State -eq "Running") { Stop-ScheduledTask -TaskName $n -EA SilentlyContinue; Log "stopped task $n" }
              if ($t.State -ne "Disabled") { Disable-ScheduledTask -TaskName $n -EA SilentlyContinue | Out-Null; Log "disabled task $n" } }
  }
  foreach ($n in $Cfg.services) {
    $s = Get-Service $n -EA SilentlyContinue
    if ($s) { if ($s.StartType -ne "Disabled") { Set-Service $n -StartupType Disabled; Log "disabled service $n" }
              if ($s.Status -ne "Stopped") { Stop-Service $n -Force -EA SilentlyContinue; Log "stopped service $n" } }
  }
  foreach ($n in $Cfg.kill_names) { Get-Process -Name $n -EA SilentlyContinue | % { Stop-Process -Id $_.Id -Force -EA SilentlyContinue; Log "killed $($_.ProcessName) ($($_.Id))" } }
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe' OR Name='python.exe' OR Name='cmd.exe'" -EA SilentlyContinue |
    ? { $_.ProcessId -ne $PID -and $_.CommandLine -and $_.CommandLine -match $Cfg.kill_cmdline -and $_.CommandLine -notmatch "TestMode" } |
    % { Stop-Process -Id $_.ProcessId -Force -EA SilentlyContinue; Log "killed job script $($_.Name) ($($_.ProcessId))" }
  foreach ($n in $Cfg.stop_services) { $s = Get-Service $n -EA SilentlyContinue; if ($s -and $s.Status -eq "Running") { Stop-Service $n -Force -EA SilentlyContinue; Log "stopped service $n" } }
  if (-not (Get-NetFirewallRule -DisplayName $FwName -EA SilentlyContinue)) {
    New-NetFirewallRule -DisplayName $FwName -Direction Inbound -Action Block -RemoteAddress $Cfg.nas_ips -Profile Any | Out-Null; Log "firewall: blocked inbound from NAS"
  }
}

function Restore($why) {
  Log "RESTORE ($why)"
  Remove-NetFirewallRule -DisplayName $FwName -EA SilentlyContinue
  $saved = $null; if (Test-Path $SavedF) { try { $saved = Get-Content $SavedF -Raw | ConvertFrom-Json } catch {} }
  foreach ($n in $Cfg.services) {
    $start = "Automatic"; $run = $true
    if ($saved -and $saved.services.$n) { $start = $saved.services.$n.start; $run = $saved.services.$n.running }
    if ($start -notin @("Automatic", "Manual", "Disabled")) { $start = "Automatic" }   # PS 5.1 can't set AutomaticDelayedStart
    if (Get-Service $n -EA SilentlyContinue) { Set-Service $n -StartupType $start; if ($run) { Start-Service $n -EA SilentlyContinue }; Log "service $n -> $start, running=$run" }
  }
  foreach ($n in $Cfg.tasks) {
    $en = $true; $run = $false
    if ($saved -and $saved.tasks.$n) { $en = $saved.tasks.$n.enabled; $run = $saved.tasks.$n.running }
    if (Get-ScheduledTask -TaskName $n -EA SilentlyContinue) {
      if ($en) { Enable-ScheduledTask -TaskName $n | Out-Null }
      if ($run) { Start-ScheduledTask -TaskName $n }
      Log "task $n -> enabled=$en, started=$run"
    }
  }
  if (-not $saved -or $saved.tray) { Start-ScheduledTask -TaskName "TestModeUserRestore" -EA SilentlyContinue }
  if ($saved -and $saved.claude) { Start-ScheduledTask -TaskName "TestModeUserRestoreClaude" -EA SilentlyContinue }
  Save-Json @{ mode = "off"; since = (Now) } $StateF
  Remove-Item $SavedF -EA SilentlyContinue
  Save-Json @{ mode = "off"; at = (Now); note = "Desktop back to normal." } $StatusF
}

# ---------- main ----------
$m = New-Object System.Threading.Mutex($false, "Global\TestModeGuard")
if (-not $m.WaitOne(0)) { exit 0 }
try {
  $state = Read-State
  if ($ForceRestore) { Restore "manual force-off on the PC (NAS still holds until pc-testmode off)"; exit 0 }

  if (Test-Path $ReqF) {
    $req = $null; try { $req = Get-Content $ReqF -Raw | ConvertFrom-Json } catch {}
    Remove-Item $ReqF -Force -EA SilentlyContinue
    if ($req -and $req.mode -eq "on") {
      if ($state.mode -ne "on") { $state = Enter-TestMode $state $req }
      elseif ($req.nas_ok) { $state.nas_seen_on = $true; Save-Json $state $StateF }
    }
  }
  if ($state.mode -ne "on") { exit 0 }

  Enforce
  $proctor = Get-Process -EA SilentlyContinue | ? { $_.ProcessName -match $Cfg.proctor_regex } | select -First 1
  $nasNote = "not asked yet"
  $due = (-not $state.last_poll) -or (((Get-Date) - [datetime]$state.last_poll).TotalSeconds -ge $Cfg.poll_seconds)
  if ($proctor) { $nasNote = "not asking the NAS while $($proctor.ProcessName) is running" }
  elseif ($due) {
    $state.last_poll = (Now)
    try {
      if (-not $state.nas_seen_on) {
        $r = Nas "POST" "/api/testmode/on"
        if ($r.mode -eq "on") { $state.nas_seen_on = $true; Log "NAS confirmed test mode on" }
        $nasNote = "NAS: $($r.mode)"
      } else {
        $r = Nas "GET" "/api/testmode"
        $nasNote = "NAS: $($r.mode)"
        if ($r.mode -eq "off") { Save-Json $state $StateF; Restore "NAS all clear"; exit 0 }
      }
    } catch { $nasNote = "NAS not reached (staying on)" }
    Save-Json $state $StateF
  } else { $nasNote = "NAS checked at $($state.last_poll)" }

  $svc = @{}; foreach ($n in $Cfg.services) { $s = Get-Service $n -EA SilentlyContinue; if ($s) { $svc[$n] = "$($s.Status), $($s.StartType)" } }
  $tsk = @{}; foreach ($n in $Cfg.tasks) { $t = Get-ScheduledTask -TaskName $n -EA SilentlyContinue; if ($t) { $tsk[$n] = "$($t.State)" } }
  Save-Json @{ mode = "on"; since = $state.since; at = (Now); nas_confirmed = [bool]$state.nas_seen_on; nas = $nasNote;
               firewall = [bool](Get-NetFirewallRule -DisplayName $FwName -EA SilentlyContinue); services = $svc; tasks = $tsk } $StatusF
} finally { $m.ReleaseMutex() }
