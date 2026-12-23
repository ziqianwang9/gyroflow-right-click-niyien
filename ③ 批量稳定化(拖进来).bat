@echo off
chcp 65001 >nul
title Gyroflow 批量稳定化
cd /d "%~dp0"
if "%~1"=="" goto :picker
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0gyroflow-context.ps1" -Files %*
goto :end

:picker
echo  没有检测到拖入的文件，打开选择窗口...
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0gyroflow-context.ps1" -PickFiles

:end
echo.
pause
