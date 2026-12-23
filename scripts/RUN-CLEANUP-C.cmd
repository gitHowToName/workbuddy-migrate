@echo off
chcp 65001 >nul
echo ============================================================
echo  Clean up OLD system-drive WorkBuddy folder (after migration)
echo  SCAN ONLY by default. Make sure WorkBuddy is closed.
echo ============================================================
echo.
pause
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\core\cleanup-c-folder.ps1" %*
echo.
echo  To apply: powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\core\cleanup-c-folder.ps1" -Confirm
echo.
pause
