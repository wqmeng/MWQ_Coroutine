program Test.Coro.ControlFlow;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ELSE}
  {$APPTYPE CONSOLE}
{$ENDIF}

uses
  SysUtils,
  Classes,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Gen.Coro.ControlFlow;

procedure RecordTrace(const AEvent: string; AUserData: Pointer);
begin
  TStringList(AUserData).Add(AEvent);
end;

procedure AssertEqualStr(const AName, AExpected, AActual: string);
begin
  if AExpected <> AActual then
  begin
    WriteLn('FAIL ', AName, ': expected="', AExpected, '" actual="', AActual, '"');
    Halt(1);
  end;
end;

procedure AssertEqualInt(const AName: string; AExpected, AActual: Integer);
begin
  if AExpected <> AActual then
  begin
    WriteLn('FAIL ', AName, ': expected=', AExpected, ' actual=', AActual);
    Halt(1);
  end;
end;

function JoinTrace(ATrace: TStringList): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to ATrace.Count - 1 do
  begin
    if I > 0 then
      Result := Result + ',';
    Result := Result + ATrace[I];
  end;
end;

procedure RunCaseScenario(const AName: string; ASelector, ASettleIdx: Integer;
  const AExpected: string);
var
  LSched: TCoroScheduler;
  LIn: TCfInput;
  LTrace: TStringList;
  LFin, I: Integer;
begin
  LSched := TCoroScheduler.Create;
  LTrace := TStringList.Create;
  try
    FillChar(LIn, SizeOf(LIn), 0);
    LIn.Scheduler := LSched;
    LIn.CaseSelector := ASelector;
    LIn.Trace := @RecordTrace;
    LIn.UserData := LTrace;
    for I := 0 to 5 do
      LIn.Futures[I] := TCoroFuture.Create;
    LFin := 0;
    try
      SpawnRunCaseDispatch(LIn, @LFin);
      LSched.Poll(16, 0);
      LIn.Futures[ASettleIdx].TrySetSucceeded;
      LSched.Poll(16, 0);
      AssertEqualStr(AName, AExpected, JoinTrace(LTrace));
      AssertEqualInt(AName + '.Fin', 1, LFin);
      AssertEqualInt(AName + '.Active', 0, LSched.ActiveCount);
    finally
      for I := 0 to 5 do
        LIn.Futures[I].Release;
    end;
  finally
    LTrace.Free;
    LSched.Free;
  end;
  WriteLn('PASS ', AName);
end;

procedure TestForBreakContinue;
var
  LSched: TCoroScheduler;
  LIn: TCfInput;
  LTrace: TStringList;
  LFin, I: Integer;
begin
  LSched := TCoroScheduler.Create;
  LTrace := TStringList.Create;
  try
    FillChar(LIn, SizeOf(LIn), 0);
    LIn.Scheduler := LSched;
    LIn.Trace := @RecordTrace;
    LIn.UserData := LTrace;
    for I := 0 to 5 do
      LIn.Futures[I] := TCoroFuture.Create;
    LFin := 0;
    try
      SpawnRunForBreakContinue(LIn, @LFin);
      LSched.Poll(16, 0);
      for I := 1 to 5 do
      begin
        LIn.Futures[I].TrySetSucceeded;
        LSched.Poll(16, 0);
      end;
      // Iter 1: normal; Iter 2: Continue (skips body_end:2, runs fin:2);
      // Iter 3: normal; Iter 4: Break (skips body_end:4, runs fin:4, exits loop before iter 5).
      AssertEqualStr('ForBreakContinue',
        'for_start,iter:1,body_end:1,fin:1,iter:2,fin:2,iter:3,body_end:3,fin:3,iter:4,fin:4,for_done',
        JoinTrace(LTrace));
      AssertEqualInt('ForBreakContinue.Fin', 1, LFin);
      AssertEqualInt('ForBreakContinue.Active', 0, LSched.ActiveCount);
    finally
      for I := 0 to 5 do
        LIn.Futures[I].Release;
    end;
  finally
    LTrace.Free;
    LSched.Free;
  end;
  WriteLn('PASS ForBreakContinue');
end;

procedure TestForDownto;
var
  LSched: TCoroScheduler;
  LIn: TCfInput;
  LTrace: TStringList;
  LFin, I: Integer;
begin
  LSched := TCoroScheduler.Create;
  LTrace := TStringList.Create;
  try
    FillChar(LIn, SizeOf(LIn), 0);
    LIn.Scheduler := LSched;
    LIn.Trace := @RecordTrace;
    LIn.UserData := LTrace;
    for I := 0 to 5 do
      LIn.Futures[I] := TCoroFuture.Create;
    LFin := 0;
    try
      SpawnRunForDownto(LIn, @LFin);
      LSched.Poll(16, 0);
      for I := 3 downto 1 do
      begin
        LIn.Futures[I].TrySetSucceeded;
        LSched.Poll(16, 0);
      end;
      AssertEqualStr('ForDownto', 'down:3,down:2,down:1,down_done', JoinTrace(LTrace));
      AssertEqualInt('ForDownto.Fin', 1, LFin);
      AssertEqualInt('ForDownto.Active', 0, LSched.ActiveCount);
    finally
      for I := 0 to 5 do
        LIn.Futures[I].Release;
    end;
  finally
    LTrace.Free;
    LSched.Free;
  end;
  WriteLn('PASS ForDownto');
end;

procedure TestRepeatControl;
var
  LSched: TCoroScheduler;
  LIn: TCfInput;
  LTrace: TStringList;
  LFin, I: Integer;
begin
  LSched := TCoroScheduler.Create;
  LTrace := TStringList.Create;
  try
    FillChar(LIn, SizeOf(LIn), 0);
    LIn.Scheduler := LSched;
    LIn.Trace := @RecordTrace;
    LIn.UserData := LTrace;
    for I := 0 to 5 do
      LIn.Futures[I] := TCoroFuture.Create;
    LFin := 0;
    try
      SpawnRunRepeatControl(LIn, @LFin);
      LSched.Poll(16, 0);
      for I := 1 to 5 do
      begin
        LIn.Futures[I].TrySetSucceeded;
        LSched.Poll(16, 0);
      end;
      AssertEqualStr('RepeatControl',
        'rep:1,rep_after:1,rep:2,rep:3,rep_after:3,rep:4,rep_done',
        JoinTrace(LTrace));
      AssertEqualInt('RepeatControl.Fin', 1, LFin);
      AssertEqualInt('RepeatControl.Active', 0, LSched.ActiveCount);
    finally
      for I := 0 to 5 do
        LIn.Futures[I].Release;
    end;
  finally
    LTrace.Free;
    LSched.Free;
  end;
  WriteLn('PASS RepeatControl');
end;

procedure TestExitUnwind;
var
  LSched: TCoroScheduler;
  LIn: TCfInput;
  LTrace: TStringList;
  LFin, I: Integer;
begin
  LSched := TCoroScheduler.Create;
  LTrace := TStringList.Create;
  try
    FillChar(LIn, SizeOf(LIn), 0);
    LIn.Scheduler := LSched;
    LIn.EarlyExitAt := 2;
    LIn.Trace := @RecordTrace;
    LIn.UserData := LTrace;
    for I := 0 to 5 do
      LIn.Futures[I] := TCoroFuture.Create;
    LFin := 0;
    try
      SpawnRunExitUnwind(LIn, @LFin);
      LSched.Poll(16, 0);
      for I := 1 to 3 do
      begin
        LIn.Futures[I].TrySetSucceeded;
        LSched.Poll(16, 0);
      end;
      // Early exit at iter 2 must run inner_fin:2 then outer_fin, skipping after:2, iter 3, and trailing trace.
      AssertEqualStr('ExitUnwind',
        'exit_enter,step:1,after:1,inner_fin:1,step:2,inner_fin:2,outer_fin',
        JoinTrace(LTrace));
      AssertEqualInt('ExitUnwind.Fin', 1, LFin);
      AssertEqualInt('ExitUnwind.Active', 0, LSched.ActiveCount);
    finally
      for I := 0 to 5 do
        LIn.Futures[I].Release;
    end;
  finally
    LTrace.Free;
    LSched.Free;
  end;
  WriteLn('PASS ExitUnwind');
end;

begin
  TestForBreakContinue;
  TestForDownto;
  TestRepeatControl;
  RunCaseScenario('CaseCommaArm', 2, 0, 'case_start,arm_12_pre,arm_12_post,case_done');
  RunCaseScenario('CaseRangeArm', 4, 1, 'case_start,arm_35_pre,arm_35_post,case_done');
  RunCaseScenario('CaseElseArm', 99, 2, 'case_start,arm_else_pre,arm_else_post,case_done');
  TestExitUnwind;
  WriteLn('All control-flow lowering tests passed.');
end.
