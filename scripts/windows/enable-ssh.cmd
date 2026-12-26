@echo off
rem Double-click this. It asks for administrator rights, then runs
rem enable-ssh.ps1 from the same folder.
net session >nul 2>&1
if %errorlevel% neq 0 (
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0enable-ssh.ps1"
