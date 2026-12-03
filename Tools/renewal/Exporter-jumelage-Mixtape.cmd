@echo off
setlocal
where py >nul 2>nul
if errorlevel 1 goto python
py -3 "%~dp0export_pairing.py" %*
goto finish
:python
python "%~dp0export_pairing.py" %*
:finish
echo.
pause
