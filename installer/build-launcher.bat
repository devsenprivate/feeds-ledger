@echo off
REM Rebuilds "Feeds Ledger Setup.exe" (repo root) from Launcher.cs: a windowed
REM installer with the icon from installer\feeds-ledger.ico, an admin-rights
REM manifest, and installer\setup.ps1 built in (the offline fallback).
REM Uses the C# compiler that comes with Windows (.NET Framework 4).
cd /d "%~dp0.."
set CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
if not exist "%CSC%" set CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe
"%CSC%" /nologo /target:winexe /optimize+ /win32icon:installer\feeds-ledger.ico /win32manifest:installer\app.manifest /resource:installer\setup.ps1,setup.ps1 /r:System.Windows.Forms.dll /r:System.Drawing.dll /out:"Feeds Ledger Setup.exe" installer\Launcher.cs
if errorlevel 1 exit /b 1
