@echo off
chcp 65001 >nul
title Gyroflow 右键批量稳定化 - 安装
cd /d "%~dp0"
echo.
echo  正在安装右键菜单，请稍候...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0安装右键菜单.ps1"
echo.
echo  安装窗口已关闭。如果上面没有报错，就装好了。
echo  现在去任意文件夹，右键点一个视频试试。
echo.
pause
