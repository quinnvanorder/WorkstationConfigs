# Break glass only (e.g. the NAS is down for days). Run ELEVATED. Normal way out: tell Claude "all clear".
# Restores the PC locally. The NAS keeps holding all PC work until Claude runs pc-testmode off.
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw "Run elevated." }
if ((Read-Host "Type OFF to end WGU test mode on this PC") -ne "OFF") { exit 1 }
& powershell -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\TestMode\TestMode-Guard.ps1" -ForceRestore
Get-Content "C:\ProgramData\TestMode\status.json"
