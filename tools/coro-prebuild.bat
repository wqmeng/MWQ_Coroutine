@echo off
setlocal EnableExtensions

rem ============================================================================
rem MWQ_Coroutine IDE Pre-Build Hook (Delphi RAD Studio & Lazarus on Windows)
rem Usage:
rem   coro-prebuild.bat <src_dir> <out_dir> [extra MWQ.Coroutine.Compiler args...]
rem Examples:
rem   Delphi:  call "E:\git\Delphi\MWQ_Coroutine\tools\coro-prebuild.bat" "$(PROJECTDIR)\src" "$(PROJECTDIR)\gen" --emit-line
rem   Lazarus: E:\git\Delphi\MWQ_Coroutine\tools\coro-prebuild.bat src gen -dFPC
rem ============================================================================

if "%~1"=="" goto :usage
if "%~2"=="" goto :usage

set "SCRIPT_DIR=%~dp0"
for %%I in ("%SCRIPT_DIR%..") do set "REPO_ROOT=%%~fI"
set "SRC_DIR=%~1"
set "OUT_DIR=%~2"
shift
shift

set "EXTRA_ARGS="
:collect_args
if "%~1"=="" goto :args_done
set "EXTRA_ARGS=%EXTRA_ARGS% "%~1""
shift
goto :collect_args
:args_done

set "COMP_DIR=%REPO_ROOT%\compiler"
set "BIN_DIR=%COMP_DIR%\bin"
set "LIB_DIR=%COMP_DIR%\lib"
set "COMP_EXE=%BIN_DIR%\MWQ.Coroutine.Compiler.exe"

set "NEED_BUILD=0"
if not exist "%COMP_EXE%" set "NEED_BUILD=1"
if "%MWQ_CORO_REBUILD_COMPILER%"=="1" set "NEED_BUILD=1"

if "%NEED_BUILD%"=="1" (
  if not exist "%BIN_DIR%" mkdir "%BIN_DIR%" >nul 2>&1
  if not exist "%LIB_DIR%" mkdir "%LIB_DIR%" >nul 2>&1
  call :bootstrap_compiler
  if errorlevel 1 exit /b 1
)

"%COMP_EXE%" --scan "%SRC_DIR%" --out-dir "%OUT_DIR%" %EXTRA_ARGS%
exit /b %ERRORLEVEL%

:bootstrap_compiler
set "TOOL=%MWQ_CORO_BUILD_TOOL%"
if not "%TOOL%"=="" goto :run_tool

where dcc64.exe >nul 2>&1 && (set "TOOL=dcc64.exe" & goto :run_tool)
where dcc32.exe >nul 2>&1 && (set "TOOL=dcc32.exe" & goto :run_tool)
where fpc.exe >nul 2>&1 && (set "TOOL=fpc.exe" & goto :run_tool)
if exist "D:\Program Files (x86)\Embarcadero\Studio\37.0\bin\dcc64.exe" (set "TOOL=D:\Program Files (x86)\Embarcadero\Studio\37.0\bin\dcc64.exe" & goto :run_tool)
if exist "D:\Program Files (x86)\Embarcadero\Studio\37.0\bin\dcc32.exe" (set "TOOL=D:\Program Files (x86)\Embarcadero\Studio\37.0\bin\dcc32.exe" & goto :run_tool)
if exist "E:\FPC\3.2.2\bin\i386-win32\fpc.exe" (set "TOOL=E:\FPC\3.2.2\bin\i386-win32\fpc.exe" & goto :run_tool)
if exist "I:\Lazarus\fpc\3.2.2\bin\x86_64-win64\fpc.exe" (set "TOOL=I:\Lazarus\fpc\3.2.2\bin\x86_64-win64\fpc.exe" & goto :run_tool)

echo MWQ.Coroutine prebuild error: neither dcc64, dcc32, nor fpc was found. Set MWQ_CORO_BUILD_TOOL.
exit /b 1

:run_tool
echo MWQ.Coroutine: bootstrapping compiler with "%TOOL%"...
echo "%TOOL%" | find /I "fpc" >nul
if not errorlevel 1 (
  "%TOOL%" -B -Mdelphi "-Fu%COMP_DIR%" "-FU%LIB_DIR%" "-FE%BIN_DIR%" "%COMP_DIR%\MWQ.Coroutine.Compiler.dpr"
) else (
  "%TOOL%" -Q -B -NSSystem "-U%COMP_DIR%" "-N0%LIB_DIR%" "-E%BIN_DIR%" "%COMP_DIR%\MWQ.Coroutine.Compiler.dpr"
)
exit /b %ERRORLEVEL%

:usage
echo Usage: coro-prebuild.bat ^<src_dir^> ^<out_dir^> [--map-dir ^<dir^>] [-d^<DEFINE^>] [--emit-line] [--force] [--quiet]
exit /b 2
