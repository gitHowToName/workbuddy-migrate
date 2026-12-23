@echo off
chcp 65001 >nul
echo ============================================================
echo  WorkBuddy data directory migration  (C: -^> F:)
echo  Make sure WorkBuddy is COMPLETELY closed before continuing.
echo ============================================================
echo.
pause
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0migrate.ps1" %*
echo.
echo  If an error occurred, check the log: %TEMP%\workbuddy-migrate.log
echo  If rename failed due to a locked folder, try RUN-SWITCH-ENV.cmd instead.
echo.
pause
