program CoroIoTests;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ELSE}
  {$APPTYPE CONSOLE}
{$ENDIF}

uses
  SysUtils,
  Test.Coro.Runner,
  Test.Coro.IO.Files,
  Test.Coro.IO.Http,
  Test.Coro.IO.Sqlite;

var
  LTempDir, LSqliteDll: string;
begin
  if ParamCount >= 1 then
    LTempDir := ParamStr(1)
  else
    LTempDir := GetEnvironmentVariable('TEMP');
  if ParamCount >= 2 then
    LSqliteDll := ParamStr(2)
  else
    LSqliteDll := '';
  RunFileIoTests(LTempDir);
  RunHttpIoTests;
  RunSqliteIoTests(LTempDir, LSqliteDll);
  FinishTests;
end.
