@echo off
rem ANTIRISK - Antiresk complex. Local launcher (ASCII only, no BOM).
@echo off
cd /d "%~dp0"
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0hub.ps1" %*
