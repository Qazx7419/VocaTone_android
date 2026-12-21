@echo off
setlocal
cd /d "%~dp0"
echo ==============================================
echo ABA English Android Release
 echo ==============================================
call flutter clean
if errorlevel 1 goto :error
call flutter pub get
if errorlevel 1 goto :error
call flutter build apk --release
if errorlevel 1 goto :error
echo.
echo APK created in build\app\outputs\flutter-apk\app-release.apk
pause
exit /b 0
:error
echo.
echo BUILD FAILED
pause
exit /b 1
