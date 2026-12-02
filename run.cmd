@echo off
rem Launch run.ps1 with Windows PowerShell 5.1 (no ExecutionPolicy change needed).
rem Usage: run.cmd <folder name under targets> [Phase] [options]
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0run.ps1" %*
exit /b %ERRORLEVEL%
