@echo off
setlocal
title ComicDiet

rem Prefer pwsh on PATH; fall back to the default install folder (a fresh
rem winget install is not on PATH until the next sign-in).
set "PWSH=pwsh.exe"
where pwsh.exe >nul 2>&1
if errorlevel 1 set "PWSH=%ProgramFiles%\PowerShell\7\pwsh.exe"
if not exist "%PWSH%" if /i not "%PWSH%"=="pwsh.exe" (
    echo PowerShell 7 is not installed.
    echo Please run Install.bat first to set up ComicDiet.
    pause
    exit /b 1
)

rem Run the GUI without a console window (conhost --headless also stops Windows
rem Terminal from opening one) and close this window straight away.
start "" conhost.exe --headless "%PWSH%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\ComicDiet.ps1"
exit /b 0
