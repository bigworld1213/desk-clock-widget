@echo off
setlocal
set "SCRIPT=%~dp0DeskClock.ps1"
set "PSEXE=powershell.exe"
where pwsh.exe >nul 2>nul
if not errorlevel 1 set "PSEXE=pwsh.exe"
start "" "%PSEXE%" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%SCRIPT%" -Close
