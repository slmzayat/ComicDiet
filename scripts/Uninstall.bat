@echo off
title ComicDiet - Uninstall
rem Leave the install folder so this window does not hold it open (it may be recycled).
cd /d "%TEMP%"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Uninstall.ps1"
exit /b %errorlevel%
