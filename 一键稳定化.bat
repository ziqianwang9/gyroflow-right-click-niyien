@echo off
chcp 65001 >nul
title Gyroflow Batch Stabilizer
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0gyroflow-batch.ps1" -Source "%~1"
echo.
pause
