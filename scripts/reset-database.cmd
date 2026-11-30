@echo off
rem Nhap lai toan bo database PetDream (LocalDB). Nhay dup file nay hoac chay tu terminal.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0reset-database.ps1" %*
echo.
pause
