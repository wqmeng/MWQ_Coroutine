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
  Test.Coro.IO.Http;

var
  LTempDir: string;
begin
  if ParamCount >= 1 then
    LTempDir := ParamStr(1)
  else
    LTempDir := GetEnvironmentVariable('TEMP');
  RunFileIoTests(LTempDir);
  RunHttpIoTests;
  FinishTests;
end.
