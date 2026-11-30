@echo off
REM Rebuilds "Feeds Ledger Setup.exe" (repo root) from Launcher.cs, with the
REM icon from installer\feeds-ledger.ico and installer\setup.ps1 built in
REM (the offline fallback). Uses the C# compiler that comes with Windows.
cd /d "%~dp0.."
set CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
if not exist "%CSC%" set CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe
"%CSC%" /nologo /target:exe /optimize+ /win32icon:installer\feeds-ledger.ico /resource:installer\setup.ps1,setup.ps1 /out:"Feeds Ledger Setup.exe" installer\Launcher.cs
