@echo off
setlocal
if "%~1"=="" (
    start "" /B powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%~dp0skills\multi-agent-collab\scripts\control_center.ps1"
    exit /b 0
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0skills\multi-agent-collab\scripts\cli.ps1" %*
exit /b %ERRORLEVEL%
