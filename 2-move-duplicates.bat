@echo off
title Duplicate Finder v1.3 - Move
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0DuplicateFinder.ps1" -Mode Move
echo.
pause
