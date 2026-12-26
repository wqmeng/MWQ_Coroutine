program CoroTests;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ELSE}
  {$APPTYPE CONSOLE}
{$ENDIF}

uses
  {$IFNDEF FPC}
    {$IFDEF CORO_FASTMM}
    FastMM5,
    {$ENDIF}
  {$ENDIF}
  SysUtils,
  Test.Coro.Runner,
  Test.Coro.Core,
  Test.Coro.Timer,
  Test.Coro.Scheduler,
  Test.Coro.Pool,
  Test.Coro.Wait,
  Test.Coro.M3;

procedure Runner_FailingCheck_ReportsFailure;
begin
  Check(False, 'Intentional assertion failure');
end;

procedure Runner_FailingCheck_PreservesMessage;
begin
  try
    Runner_FailingCheck_ReportsFailure;
  except
    on E: Exception do
    begin
      Check(E.Message = 'Intentional assertion failure', 'Unexpected assertion message');
      Exit;
    end;
  end;
  raise Exception.Create('Failed check did not raise an exception');
end;

begin
  if ParamStr(1) = '--self-test-failure' then
    RunTest('Runner_FailingCheck_ReportsFailure', Runner_FailingCheck_ReportsFailure)
  else
  begin
    RunTest('Runner_FailingCheck_PreservesMessage', Runner_FailingCheck_PreservesMessage);
    RunCoreTests;
    RunTimerTests;
    RunSchedulerTests;
    RunPoolTests;
    RunWaitTests;
    RunM3Tests;
  end;
  FinishTests;
end.
