@echo off
setlocal
net session >nul 2>&1
if %errorlevel% neq 0 (
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs -WorkingDirectory '%~dp0'"
  exit /b
)
set "STAGE=%TEMP%\mze_setup_%RANDOM%"
mkdir "%STAGE%"
powershell -NoProfile -ExecutionPolicy Bypass -Command "Expand-Archive -LiteralPath '%~dp0payload.zip' -DestinationPath '%STAGE%' -Force"
if errorlevel 1 ( echo Extraction failed & pause & exit /b 2 )
powershell -NoProfile -ExecutionPolicy Bypass -File "%STAGE%\install.ps1" -Src "%STAGE%"
set RC=%errorlevel%
echo.
echo Exit code: %RC%   (log: %ProgramData%\MILANO ZEUS ELITE\data\install.log)
rmdir /s /q "%STAGE%" >nul 2>&1
pause
exit /b %RC%
