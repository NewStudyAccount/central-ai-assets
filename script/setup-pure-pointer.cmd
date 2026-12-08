@echo off
rem One-click wrapper for setup-pure-pointer.ps1 (pure-pointer mode setup)
rem Usage: double-click (machine-level only), or pass args:
rem   setup-pure-pointer.cmd -Code D:\path\to\repo -MountSkills
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup-pure-pointer.ps1" %*
echo.
pause
