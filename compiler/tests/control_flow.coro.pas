unit Gen.Coro.ControlFlow;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler;

type
  TCfTraceProc = procedure(const AEvent: string; AUserData: Pointer);

  TCfInput = record
    Scheduler: TCoroScheduler;
    Futures: array[0..5] of TCoroFuture;
    CaseSelector: Integer;
    EarlyExitAt: Integer;
    Trace: TCfTraceProc;
    UserData: Pointer;
  end;

{ @coroutine }
procedure RunForBreakContinue(const AInput: TCfInput);

{ @coroutine }
procedure RunForDownto(const AInput: TCfInput);

{ @coroutine }
procedure RunRepeatControl(const AInput: TCfInput);

{ @coroutine }
procedure RunCaseDispatch(const AInput: TCfInput);

{ @coroutine }
procedure RunExitUnwind(const AInput: TCfInput);

implementation

{ @coroutine }
procedure RunForBreakContinue(const AInput: TCfInput);
var
  LIdx: Integer;
  LLimit: Integer;
begin
  LLimit := 5;
  AInput.Trace('for_start', AInput.UserData);
  for LIdx := 1 to LLimit do
  begin
    // Mutating LLimit inside the body must not change Pascal for-loop end bound.
    LLimit := 1;
    try
      AInput.Trace('iter:' + IntToStr(LIdx), AInput.UserData);
      Await(AInput.Futures[LIdx]);
      if LIdx = 2 then
        Continue;
      if LIdx = 4 then
        Break;
      AInput.Trace('body_end:' + IntToStr(LIdx), AInput.UserData);
    finally
      AInput.Trace('fin:' + IntToStr(LIdx), AInput.UserData);
    end;
  end;
  AInput.Trace('for_done', AInput.UserData);
end;

{ @coroutine }
procedure RunForDownto(const AInput: TCfInput);
var
  LIdx: Integer;
begin
  for LIdx := 3 downto 1 do
  begin
    Await(AInput.Futures[LIdx]);
    AInput.Trace('down:' + IntToStr(LIdx), AInput.UserData);
  end;
  AInput.Trace('down_done', AInput.UserData);
end;

{ @coroutine }
procedure RunRepeatControl(const AInput: TCfInput);
var
  LStep: Integer;
begin
  LStep := 0;
  repeat
    LStep := LStep + 1;
    AInput.Trace('rep:' + IntToStr(LStep), AInput.UserData);
    Await(AInput.Futures[LStep]);
    if LStep = 2 then
      Continue;
    if LStep = 4 then
      Break;
    AInput.Trace('rep_after:' + IntToStr(LStep), AInput.UserData);
  until LStep >= 5;
  AInput.Trace('rep_done', AInput.UserData);
end;

{ @coroutine }
procedure RunCaseDispatch(const AInput: TCfInput);
begin
  AInput.Trace('case_start', AInput.UserData);
  case AInput.CaseSelector of
    1, 2:
      begin
        AInput.Trace('arm_12_pre', AInput.UserData);
        Await(AInput.Futures[0]);
        AInput.Trace('arm_12_post', AInput.UserData);
      end;
    3..5:
      begin
        AInput.Trace('arm_35_pre', AInput.UserData);
        Await(AInput.Futures[1]);
        AInput.Trace('arm_35_post', AInput.UserData);
      end;
  else
    AInput.Trace('arm_else_pre', AInput.UserData);
    Await(AInput.Futures[2]);
    AInput.Trace('arm_else_post', AInput.UserData);
  end;
  AInput.Trace('case_done', AInput.UserData);
end;

{ @coroutine }
procedure RunExitUnwind(const AInput: TCfInput);
var
  LIdx: Integer;
begin
  AInput.Trace('exit_enter', AInput.UserData);
  try
    for LIdx := 1 to 3 do
    begin
      try
        AInput.Trace('step:' + IntToStr(LIdx), AInput.UserData);
        Await(AInput.Futures[LIdx]);
        if LIdx = AInput.EarlyExitAt then
          Exit;
        AInput.Trace('after:' + IntToStr(LIdx), AInput.UserData);
      finally
        AInput.Trace('inner_fin:' + IntToStr(LIdx), AInput.UserData);
      end;
    end;
    AInput.Trace('after_loop', AInput.UserData);
  finally
    AInput.Trace('outer_fin', AInput.UserData);
  end;
  AInput.Trace('unreachable_after_exit', AInput.UserData);
end;

end.
