@echo off
chcp 65001 >nul
title AntiRisk - web wizard
cd /d "%~dp0"
echo.
echo  ANTIRISK - web wizard is starting
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0server.ps1" -Port 8090
if errorlevel 1 (
  echo.
  echo  Failed to start. Check that port 8090 is free.
  pause
)
