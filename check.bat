@echo off
chcp 65001 >nul
title AntiRisk - check by INN
cd /d "%~dp0"
if "%~1"=="" (
  echo Usage: check.bat 7701234560
  pause
  exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0check.ps1" -Inn %~1
pause
