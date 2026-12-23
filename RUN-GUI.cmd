@echo off
chcp 65001 >nul
set "SCRIPT=%~dp0gui\workbuddy_migrate_gui.py"

if exist "%LOCALAPPDATA%\Python\pythoncore-3.14-64\pythonw.exe" (
    start "" "%LOCALAPPDATA%\Python\pythoncore-3.14-64\pythonw.exe" "%SCRIPT%"
    exit /b 0
)

where pythonw >nul 2>nul
if %ERRORLEVEL%==0 (
    start "" pythonw "%SCRIPT%"
    exit /b 0
)

where python >nul 2>nul
if %ERRORLEVEL%==0 (
    start "" python "%SCRIPT%"
    exit /b 0
)

echo Python 3 was not found. Please install Python 3 with tkinter support.
pause
