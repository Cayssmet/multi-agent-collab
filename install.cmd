@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0skills\multi-agent-collab\scripts\install_plugin.ps1" %*
if "%~1"=="" pause
