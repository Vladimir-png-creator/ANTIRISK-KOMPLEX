@echo off
chcp 65001 >nul
title AntiRisk - fix encoding
cd /d "%~dp0"
echo.
echo  Fixing UTF-8 BOM for all .ps1 files...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-ChildItem -LiteralPath '%~dp0' -Recurse -Filter *.ps1 | ForEach-Object { $t = [System.IO.File]::ReadAllText($_.FullName, [System.Text.Encoding]::UTF8); [System.IO.File]::WriteAllText($_.FullName, $t, (New-Object System.Text.UTF8Encoding($true))); Write-Host ('  fixed: ' + $_.Name) }"
echo.
echo  Done. Now run start.bat
echo.
pause
