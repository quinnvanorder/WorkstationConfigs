# Optional: WGU Test Mode. One desktop button that walls this PC off from the NAS for proctored exams
# (proctoring software flags Tailscale, remote shells, background GPU jobs). Run ELEVATED, as the desktop user:
#   powershell -ExecutionPolicy Bypass -File ".\Install-TestMode.ps1" [-TokenFile <file with the NAS TESTMODE_TOKEN>]
# Installs to C:\ProgramData\TestMode:
#   TestMode-Guard.ps1   task "TestModeGuard" (SYSTEM, at startup + every minute). While on: disables/stops the
#                        tasks + services in config.json (state saved first), stops WSL, kills GPU/encode jobs and
#                        the Tailscale tray, blocks inbound from the NAS in Windows Firewall. Survives reboots.
#   TestMode-Button.ps1  desktop shortcut "WGU Test Mode". Turns it ON (never off) and tells the NAS.
#   tasks "TestModeUserRestore" / "TestModeUserRestoreClaude" reopen the Tailscale tray / Claude app after the all clear.
#   TestMode-ForceOff.ps1 break glass only (elevated), for when the NAS is gone.
# Turning it OFF: tell Claude "all clear". Claude runs pc-testmode off on the NAS; the guard sees it (polling
# outbound, never while a proctoring app runs) and puts back exactly what it saved.
# Installing doesn't turn anything on.
param([string]$TokenFile)
$ErrorActionPreference = "Stop"
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw "Run elevated." }
$Dir = "C:\ProgramData\TestMode"; $Me = [Security.Principal.WindowsIdentity]::GetCurrent()
$User = $Me.Name; $Sid = $Me.User.Value

New-Item -ItemType Directory -Force "$Dir\inbox" | Out-Null
# Only SYSTEM/Administrators may change the scripts (the guard runs them as SYSTEM). Users read; you may drop a request in inbox.
icacls $Dir /inheritance:r /grant:r "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "*S-1-5-32-545:(OI)(CI)RX" | Out-Null
icacls "$Dir\inbox" /grant "*${Sid}:(OI)(CI)M" | Out-Null
foreach ($f in "TestMode-Guard.ps1", "TestMode-Button.ps1", "TestMode-ForceOff.ps1", "config.json") { Copy-Item -Force "$PSScriptRoot\$f" "$Dir\$f" }

if ($TokenFile) { Copy-Item -Force $TokenFile "$Dir\nas.token" }
if (-not (Test-Path "$Dir\nas.token")) {
  $s = Read-Host "NAS TESTMODE_TOKEN (claude-lynnwood .env; ask Claude)" -AsSecureString
  [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)) | Set-Content "$Dir\nas.token" -NoNewline
}
icacls "$Dir\nas.token" /inheritance:r /grant:r "*S-1-5-18:F" "*S-1-5-32-544:F" "*${Sid}:R" | Out-Null

$xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>WGU Test Mode guard (WorkstationConfigs). Does nothing unless test mode is on.</Description></RegistrationInfo>
  <Triggers>
    <BootTrigger><Enabled>true</Enabled></BootTrigger>
    <TimeTrigger><StartBoundary>2026-01-01T00:00:00</StartBoundary><Enabled>true</Enabled>
      <Repetition><Interval>PT1M</Interval><StopAtDurationEnd>false</StopAtDurationEnd></Repetition></TimeTrigger>
  </Triggers>
  <Principals><Principal id="Author"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries><StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <StartWhenAvailable>true</StartWhenAvailable><ExecutionTimeLimit>PT10M</ExecutionTimeLimit><Priority>5</Priority>
    <IdleSettings><StopOnIdleEnd>false</StopOnIdleEnd><RestartOnIdle>false</RestartOnIdle></IdleSettings>
  </Settings>
  <Actions Context="Author"><Exec><Command>powershell.exe</Command>
    <Arguments>-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$Dir\TestMode-Guard.ps1"</Arguments></Exec></Actions>
</Task>
"@
Register-ScheduledTask -TaskName "TestModeGuard" -Xml $xml -Force | Out-Null
# Let the desktop user start the guard right away from the button (read + run only).
$svc = New-Object -ComObject Schedule.Service; $svc.Connect()
$task = $svc.GetFolder("\").GetTask("TestModeGuard"); $sd = $task.GetSecurityDescriptor(4)
if ($sd -notmatch [regex]::Escape($Sid)) { $task.SetSecurityDescriptor($sd + "(A;;GRGX;;;$Sid)", 0) }

$ipn = "C:\Program Files\Tailscale\tailscale-ipn.exe"
$a = New-ScheduledTaskAction -Execute $ipn
$p = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName "TestModeUserRestore" -Action $a -Principal $p -Description "WGU Test Mode: reopen the Tailscale tray after the all clear" -Force | Out-Null
# Claude desktop app (Store package): reopened after the all clear if it was open before.
$a = New-ScheduledTaskAction -Execute "explorer.exe" -Argument "shell:AppsFolder\Claude_pzs8sxrjxfjjc!Claude"
Register-ScheduledTask -TaskName "TestModeUserRestoreClaude" -Action $a -Principal $p -Description "WGU Test Mode: reopen the Claude app after the all clear" -Force | Out-Null

$lnk = Join-Path ([Environment]::GetFolderPath("Desktop")) "WGU Test Mode.lnk"
$sh = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$sh.TargetPath = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
$sh.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$Dir\TestMode-Button.ps1`""
$sh.IconLocation = "$env:WINDIR\System32\shell32.dll,47"
$sh.Description = "Wall this PC off from the NAS for a proctored exam. Tell Claude 'all clear' to end it."
$sh.Save()
Write-Host "Installed. Test mode is OFF. Shortcut: $lnk"
