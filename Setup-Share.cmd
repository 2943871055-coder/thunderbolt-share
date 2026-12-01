@echo off
title Thunderbolt Share - Setup (Administrator required)
chcp 65001 >nul
cd /d "%~dp0"
echo.
echo  ==========================================================
echo   Thunderbolt Share - Setup
echo   This will create the shared folder and SMB share at:
echo     D:\apps\ThunderboltShare\ThunderboltShareFile
echo   Requires administrator rights.
echo  ==========================================================
echo.
net session >nul 2>&1
if errorlevel 1 (
    echo  [ERROR] Not running as administrator.
    echo  Please right-click this file and choose "Run as administrator".
    echo.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Setup-ThunderboltShare.ps1"
echo.
echo  ==========================================================
echo   Done. Log: D:\apps\ThunderboltShare\setup-log.txt
echo  ==========================================================
pause >nul
