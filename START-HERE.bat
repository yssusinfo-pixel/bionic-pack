@echo off
title Bionic setup and speed test
cd /d "%~dp0"
if not exist "%~dp0Fix-And-Test.ps1" (
  echo Please UNZIP the whole folder first, then open START-HERE again.
  pause
  exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Fix-And-Test.ps1"
echo.
pause
