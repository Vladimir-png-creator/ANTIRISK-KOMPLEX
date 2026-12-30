@echo off
chcp 65001 >nul
title AntiRisk - acceptance tests
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0tests.ps1"
pause
