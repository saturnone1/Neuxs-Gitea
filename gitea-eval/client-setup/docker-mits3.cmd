@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0docker-mits3.ps1" %*
exit /b %errorlevel%
