# Optional: makes this PC a GPU worker for Claude on the NAS (FlutterNAS, 192.168.1.250).
# What it sets up:
#   1. OpenSSH Server: key-only login, firewall open to the NAS only, PowerShell as the SSH shell.
#      Claude on the NAS runs commands through it with its `pc` helper.
#   2. WSL2 (Virtual Machine Platform + WSL package) and Ubuntu 24.04. GPU jobs run in Linux,
#      because Smart App Control blocks unsigned Python on Windows. Smart App Control stays ON.
#   3. Ookla Speedtest CLI, for checking network speed remotely.
#   4. Tailscale unattended mode (if Tailscale is installed and signed in): stays connected after a reboot with nobody
#      signed in (added 2026-12-17; the PC rebooted overnight and dropped off the tailnet). WGU Test Mode still stops it.
#
# Before running:
#   - BIOS: enable CPU virtualization. ASUS TUF X570: F7 (Advanced) > Advanced > CPU Configuration > SVM Mode = Enabled.
#     Network note: virtualization on is fine for 5 Gb WAN on the 10 Gb NIC (tested 6.25/5.36 Gbps on 2026-12-04).
#     If speeds drop, check Memory Integrity (Windows Security > Device security > Core isolation) first.
#   - Leave WSL networking on its default (NAT); never "mirrored" mode.
#
# Run in an ELEVATED PowerShell, then reboot:
#   powershell -ExecutionPolicy Bypass -File ".\Optional - NAS Worker Setup.ps1"
# After the reboot Claude can finish the rest remotely (Ubuntu install, project workers such as
# the Lynnwood transcription worker from the private claude-lynnwood repo, worker/install.ps1).
$ErrorActionPreference = "Stop"
$NasIp  = "192.168.1.250"
$PubKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGpr5WcPC4NbaFwzFNDP8x6YId6lvoTBYWutcJ5zoBlD claude-nas@flutternas"

# ---- 1. OpenSSH Server ----
if ((Get-WindowsCapability -Online -Name OpenSSH.Server*).State -ne "Installed") {
  Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 | Out-Null
}
Set-Service sshd -StartupType Automatic
Start-Service sshd
New-ItemProperty -Path "HKLM:\SOFTWARE\OpenSSH" -Name DefaultShell -PropertyType String -Force `
  -Value "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" | Out-Null

# Admin accounts read keys from ProgramData (Windows OpenSSH rule)
$isAdmin = (Get-LocalGroupMember -SID S-1-5-32-544 -ErrorAction SilentlyContinue).Name -contains "$env:COMPUTERNAME\$env:USERNAME"
if ($isAdmin) {
  $ak = "$env:ProgramData\ssh\administrators_authorized_keys"
  if (-not (Test-Path $ak) -or -not (Select-String -Path $ak -SimpleMatch $PubKey -Quiet)) { Add-Content -Path $ak -Value $PubKey }
  icacls $ak /inheritance:r /grant "*S-1-5-32-544:F" /grant "SYSTEM:F" | Out-Null
} else {
  $dir = "$env:USERPROFILE\.ssh"; New-Item -ItemType Directory -Force $dir | Out-Null
  $ak = "$dir\authorized_keys"
  if (-not (Test-Path $ak) -or -not (Select-String -Path $ak -SimpleMatch $PubKey -Quiet)) { Add-Content -Path $ak -Value $PubKey }
}
$cfg = "$env:ProgramData\ssh\sshd_config"
$c = Get-Content $cfg
if ($c -notmatch '^PasswordAuthentication no') {
  ($c -replace '^#?PasswordAuthentication .*', 'PasswordAuthentication no') | Set-Content $cfg
  if (-not (Select-String -Path $cfg -Pattern '^PasswordAuthentication no' -Quiet)) { Add-Content $cfg "PasswordAuthentication no" }
}
Restart-Service sshd
Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (NAS only)" -Direction Inbound `
  -Protocol TCP -LocalPort 22 -RemoteAddress $NasIp -Action Allow -Profile Any | Out-Null

# ---- 2. WSL2 ----
dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart | Out-Null
dism.exe /online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart | Out-Null
winget install --id Microsoft.WSL -e --silent --accept-source-agreements --accept-package-agreements

# ---- 3. Tools ----
winget install --id Ookla.Speedtest.CLI -e --silent --accept-source-agreements --accept-package-agreements

# ---- 4. Tailscale unattended ----
$ts = "C:\Program Files\Tailscale\tailscale.exe"
if (Test-Path $ts) { & $ts up --unattended }   # sets ForceDaemon; keeps the existing login and other settings

$ip = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -like "192.168.*" } | Select-Object -First 1).IPAddress
Write-Host ""
Write-Host "Done. REBOOT now. Then tell Claude:  PC_HOST=$ip  PC_USER=$env:USERNAME"
Write-Host "After the reboot Claude installs Ubuntu 24.04 in WSL (wsl --install -d Ubuntu-24.04 --no-launch) and any workers."
