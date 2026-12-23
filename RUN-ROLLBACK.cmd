@echo off
chcp 65001 >nul
echo ============================================================
echo  WorkBuddy migration ROLLBACK  (F: -^> C:)
echo  Make sure WorkBuddy is COMPLETELY closed before continuing.
echo ============================================================
echo.
pause
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0rollback.ps1"
echo.
pause
