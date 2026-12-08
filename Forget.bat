@echo off
rem Removes the saved phone, password and token from Windows Credential Manager.
rem Close the tray app first (right-click its icon > Exit).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0IrancellBalanceTray.ps1" -Forget
pause
