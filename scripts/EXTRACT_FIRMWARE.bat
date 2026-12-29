@echo off
title HP Elite Folio - Linux Firmware Extractor
echo ============================================================================
echo   HP Elite Folio - Local Firmware Extractor (Windows -> Linux Installer USB)
echo ============================================================================
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0copy-firmware-from-windows.ps1"
echo.
pause
