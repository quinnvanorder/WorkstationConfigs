# WorkstationConfigs
IAC for personal workstation preferences

## Files
- `WinGet - Install.ps1`: app installs.
- `Windows 11 UI Fix.reg`: taskbar, classic right-click menu, dark mode, Explorer options. Reboot after applying.
- `Optional - NAS Worker Setup.ps1`: makes the PC a GPU worker for Claude on the NAS: SSH (NAS only, key login), WSL2 + Ubuntu, Speedtest CLI, Tailscale unattended mode (stays on the tailnet after a reboot with nobody signed in). Needs SVM/VT-x enabled in BIOS first.
- `Optional - WGU Test Mode/`: one desktop button that walls the PC off from the NAS for proctored WGU exams (stops sshd, Tailscale, the Claude desktop app, WSL, GPU/encode jobs and NAS tasks; blocks the NAS in the firewall; survives reboots). Install elevated with `Install-TestMode.ps1`. Ending it: tell Claude "all clear". Break glass: `TestMode-ForceOff.ps1` (elevated).
- `uBlock Filters.txt`, `Ninite - FileZilla.exe`.
