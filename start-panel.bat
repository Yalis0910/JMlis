@echo off
cd /d "%~dp0"

python -c "import fastapi, uvicorn, jmcomic" >nul 2>nul
if errorlevel 1 (
  echo [JMlis] Installing server dependencies...
  python -m pip install -e "./server[dev]"
  if errorlevel 1 goto :fail_py
)

echo [JMlis] Starting headless LAN server at http://127.0.0.1:8800 ...
echo [JMlis] Connect using the JMlis Windows / Android client.
set "PYTHONPATH=%~dp0server"
python -m app.main
goto :end
:fail_py
echo [JMlis] Server dependency install failed.
:end
pause
