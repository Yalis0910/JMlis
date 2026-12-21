@echo off
cd /d "%~dp0"
set "FORCE_REBUILD=0"
if /I "%~1"=="--rebuild" set "FORCE_REBUILD=1"

python -c "import fastapi, uvicorn, jmcomic" >nul 2>nul
if errorlevel 1 (
  echo [JMlis] Installing server dependencies...
  python -m pip install -e "./server[dev]"
  if errorlevel 1 goto :fail_py
)

if "%FORCE_REBUILD%"=="0" if exist "web\dist\index.html" goto :start_server
echo [JMlis] Building web frontend...
pushd web
call npm install
if errorlevel 1 goto :fail_web
call npm run build
if errorlevel 1 goto :fail_web
popd
:start_server
echo [JMlis] Starting server at http://127.0.0.1:8800 ...
set "PYTHONPATH=%~dp0server"
python -m app.main
goto :end
:fail_py
echo [JMlis] Server dependency install failed.
goto :end
:fail_web
popd
echo [JMlis] Frontend build failed.
:end
pause
