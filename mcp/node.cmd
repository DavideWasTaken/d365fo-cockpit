@echo off
rem Codex starts the MCP server and the hooks with this, because it does not fill in variables in its settings.
rem Without Node.js there is nothing to start yet: the d365-setup skill installs it.
setlocal
if not defined D365_ROOT set "D365_ROOT=C:\D365"
set "NODE=%D365_ROOT%\tools\node24\node.exe"
if exist "%NODE%" "%NODE%" "%~dp0..\%~1"
