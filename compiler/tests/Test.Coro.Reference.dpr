program Test.Coro.Reference;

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
  Ref.Coro.Sample;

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

procedure RunNormalCase;
var
  LSched: TCoroScheduler;
  LInput: TSampleLoopInput;
  LTrace: TStringList;
  LFinCount: Integer;
  LTag, LExpected: string;
  I: Integer;
begin
  {$IFDEF FPC}
  LTag := 'fpc';
  {$ELSE}
  LTag := 'delphi';
  {$ENDIF}
  LSched := TCoroScheduler.Create;
  LTrace := TStringList.Create;
  try
    FillChar(LInput, SizeOf(LInput), 0);
    LInput.Scheduler := LSched;
    LInput.Count := 3;
    LInput.Trace := @RecordTrace;
    LInput.UserData := LTrace;
    for I := 0 to 2 do
      LInput.Futures[I] := TCoroFuture.Create;
    LFinCount := 0;
    try
      SpawnSampleLoopFinallyRef(LInput, @LFinCount);
      LSched.Poll(16, 0);
      LInput.Futures[0].TrySetSucceeded;
      LSched.Poll(16, 0);
      LInput.Futures[1].TrySetSucceeded;
      LSched.Poll(16, 0);
      LInput.Futures[2].TrySetSucceeded;
      LSched.Poll(16, 0);

      LExpected := 'enter:' + LTag +
        ',before_wait,after_wait,before_wait,after_wait,before_wait,after_wait,positive,cleanup,exit';
      AssertEqualStr('NormalTrace', LExpected, JoinTrace(LTrace));
      AssertEqualInt('NormalFinalize', 1, LFinCount);
      AssertEqualInt('NormalActive', 0, LSched.ActiveCount);
    finally
      for I := 0 to 2 do
        LInput.Futures[I].Release;
    end;
  finally
    LTrace.Free;
    LSched.Free;
  end;
  WriteLn('PASS NormalCase');
end;

procedure RunCancelCase;
var
  LSched: TCoroScheduler;
  LInput: TSampleLoopInput;
  LTrace: TStringList;
  LHandle: TCoroHandle;
  LFinCount: Integer;
  LTag, LExpected: string;
  I: Integer;
begin
  {$IFDEF FPC}
  LTag := 'fpc';
  {$ELSE}
  LTag := 'delphi';
  {$ENDIF}
  LSched := TCoroScheduler.Create;
  LTrace := TStringList.Create;
  try
    FillChar(LInput, SizeOf(LInput), 0);
    LInput.Scheduler := LSched;
    LInput.Count := 3;
    LInput.Trace := @RecordTrace;
    LInput.UserData := LTrace;
    for I := 0 to 2 do
      LInput.Futures[I] := TCoroFuture.Create;
    LFinCount := 0;
    try
      LHandle := SpawnSampleLoopFinallyRef(LInput, @LFinCount);
      LSched.Poll(16, 0);
      LInput.Futures[0].TrySetSucceeded;
      LSched.Poll(16, 0);
      // Cancel while parked on future[1]; finally must execute exactly once without exit trace.
      LSched.CancelByHandle(LHandle);
      LSched.Poll(16, 0);
      LInput.Futures[1].TrySetSucceeded;
      LSched.Poll(16, 0);

      LExpected := 'enter:' + LTag + ',before_wait,after_wait,before_wait,cleanup';
      AssertEqualStr('CancelTrace', LExpected, JoinTrace(LTrace));
      AssertEqualInt('CancelFinalize', 1, LFinCount);
      AssertEqualInt('CancelActive', 0, LSched.ActiveCount);
    finally
      for I := 0 to 2 do
        LInput.Futures[I].Release;
    end;
  finally
    LTrace.Free;
    LSched.Free;
  end;
  WriteLn('PASS CancelCase');
end;

begin
  RunNormalCase;
  RunCancelCase;
  WriteLn('All reference state-machine tests passed.');
end.
