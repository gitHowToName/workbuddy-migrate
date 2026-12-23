@echo off
chcp 65001 >nul
echo ============================================================
echo  WorkBuddy data directory - ENV VAR ONLY switch (system drive -^> target drive)
echo  No folder rename, no junction. Safe if C: folder is locked.
echo  Make sure WorkBuddy is COMPLETELY closed before continuing.
echo ============================================================
echo.
pause
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\core\migrate.ps1" -EnvOnly %*
echo.
echo  Log file: %TEMP%\workbuddy-migrate.log
echo  IMPORTANT: restart Windows (or Explorer) so env vars take effect.
echo.
pause
