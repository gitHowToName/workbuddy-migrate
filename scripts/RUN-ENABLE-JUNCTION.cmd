@echo off
chcp 65001 >nul
echo ============================================================
echo  WorkBuddy legacy path -^> Junction redirect (scan by default)
echo  Make sure WorkBuddy is COMPLETELY closed before continuing.
echo ============================================================
echo.
echo  This is SCAN ONLY. To merge the legacy folder and create the
echo  Junction, run the -Confirm command shown on screen.
echo.
pause
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\core\enable-junction.ps1" %*
echo.
echo  To apply: powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\core\enable-junction.ps1" -Confirm
echo  Log file: %TEMP%\workbuddy-migrate.log
echo.
pause
