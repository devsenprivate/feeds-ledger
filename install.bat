@echo off
REM Same as "Feeds Ledger Setup.exe": installs everything this PC needs,
REM the app and its settings, runs it in the background, and can make this
REM PC the public host. Safe to run again to update or repair.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0installer\setup.ps1" -LauncherDir "%~dp0."
if errorlevel 1 pause
