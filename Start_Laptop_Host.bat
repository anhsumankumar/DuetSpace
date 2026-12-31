@echo off
cd /d "%~dp0windows_host"
echo Starting ChaloDisplay Windows Host...
python host_app.py
if errorlevel 1 pause
