@echo off
title Jordan's PC Optimizer
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0PcOptimizer.ps1"
if errorlevel 1 pause
