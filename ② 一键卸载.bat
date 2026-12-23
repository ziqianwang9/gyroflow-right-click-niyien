@echo off
chcp 65001 >nul
title Gyroflow 右键批量稳定化 - 一键卸载
set "TOOLDIR=%~dp0"
cd /d "%TEMP%"
echo.
echo  ================================================
echo   Gyroflow 右键批量稳定化 —— 一键卸载
echo  ================================================
echo.
echo  此操作只删除「本工具」的东西，不会动尼影：
echo    1. 「Gyroflow 批量稳定化」右键菜单（6 处）
echo    2. 本工具文件夹及其中所有文件：
echo       %TOOLDIR%
echo.
echo  不会触碰：尼影 NiYien 的安装目录、程序、注册表和你的视频/草稿。
echo.
echo  提示：请先关闭打开着本文件夹的资源管理器窗口（切到别的目录），
echo        否则文件夹会被占用而删不掉。
echo.
set "CONFIRM="
set /p CONFIRM="  确定要卸载本工具吗？输入 Y 回车继续，其余任意键取消："
if /i not "%CONFIRM%"=="Y" (
  echo.
  echo  已取消，未做任何改动。
  pause
  exit /b 0
)
echo.
echo  正在卸载，请稍候...
set "RESULT=%TEMP%\gyroflow_uninstall_result.txt"
if exist "%RESULT%" del /f /q "%RESULT%" >nul 2>nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%TOOLDIR%安装右键菜单.ps1" -UninstallAll
echo.
echo  正在等待文件夹清理完成（最多 25 秒）...
set /a WAIT=0
:waitloop
if exist "%RESULT%" goto :showresult
set /a WAIT+=1
ping -n 2 127.0.0.1 >nul
if %WAIT% LSS 25 goto :waitloop
echo  清理尚未返回，请稍后检查文件夹是否已删除。
goto :end

:showresult
type "%RESULT%"
del /f /q "%RESULT%" >nul 2>nul

:end
echo.
pause
exit /b 0
