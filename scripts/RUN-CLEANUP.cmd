@echo off
chcp 65001 >nul
echo ============================================================
echo  WorkBuddy backup cleanup  (scan by default)
echo  Make sure WorkBuddy is COMPLETELY closed before continuing.
echo ============================================================
echo.
echo  This is SCAN ONLY. To actually move backups to Recycle Bin,
echo  run the -Confirm command shown on screen.
echo.
pause
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\core\cleanup-backup.ps1" %*
echo.
echo  To apply: powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\core\cleanup-backup.ps1" -Confirm
echo.
pause
