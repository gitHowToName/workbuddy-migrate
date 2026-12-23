@echo off
chcp 65001 >nul
echo ============================================================
echo  WorkBuddy data directory migration  (system drive -^> target drive)
echo  Make sure WorkBuddy is COMPLETELY closed before continuing.
echo ============================================================
echo.
pause
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\core\migrate.ps1" %*
echo.
echo  If an error occurred, check the log: %TEMP%\workbuddy-migrate.log
echo  If rename failed due to a locked folder, try RUN-SWITCH-ENV.cmd instead.
echo.
pause
