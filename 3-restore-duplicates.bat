@echo off
title Duplicate Finder v1.3 - Restore
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0DuplicateFinder.ps1" -Mode Restore
echo.
pause
