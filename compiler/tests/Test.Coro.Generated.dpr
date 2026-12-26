program Test.Coro.Generated;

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
  Ref.Coro.Sample,
  Gen.Coro.Sample,
  Gen.Coro.NestedFinally;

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

function RunRefNormal: string;
var
  LSched: TCoroScheduler;
  LIn: Ref.Coro.Sample.TSampleLoopInput;
  LTrace: TStringList;
  LFin, I: Integer;
begin
  LSched := TCoroScheduler.Create;
  LTrace := TStringList.Create;
  try
    FillChar(LIn, SizeOf(LIn), 0);
    LIn.Scheduler := LSched;
    LIn.Count := 3;
    LIn.Trace := @RecordTrace;
    LIn.UserData := LTrace;
    for I := 0 to 2 do
      LIn.Futures[I] := TCoroFuture.Create;
    LFin := 0;
    try
      SpawnSampleLoopFinallyRef(LIn, @LFin);
      LSched.Poll(16, 0);
      for I := 0 to 2 do
      begin
        LIn.Futures[I].TrySetSucceeded;
        LSched.Poll(16, 0);
      end;
      AssertEqualInt('RefNormalFin', 1, LFin);
      AssertEqualInt('RefNormalActive', 0, LSched.ActiveCount);
      Result := JoinTrace(LTrace);
    finally
      for I := 0 to 2 do
        LIn.Futures[I].Release;
    end;
  finally
    LTrace.Free;
    LSched.Free;
  end;
end;

function RunGenNormal: string;
var
  LSched: TCoroScheduler;
  LIn: Gen.Coro.Sample.TSampleLoopInput;
  LTrace: TStringList;
  LFin, I: Integer;
begin
  LSched := TCoroScheduler.Create;
  LTrace := TStringList.Create;
  try
    FillChar(LIn, SizeOf(LIn), 0);
    LIn.Scheduler := LSched;
    LIn.Count := 3;
    LIn.Trace := @RecordTrace;
    LIn.UserData := LTrace;
    for I := 0 to 2 do
      LIn.Futures[I] := TCoroFuture.Create;
    LFin := 0;
    try
      SpawnRunSampleLoopFinally(LIn, @LFin);
      LSched.Poll(16, 0);
      for I := 0 to 2 do
      begin
        LIn.Futures[I].TrySetSucceeded;
        LSched.Poll(16, 0);
      end;
      AssertEqualInt('GenNormalFin', 1, LFin);
      AssertEqualInt('GenNormalActive', 0, LSched.ActiveCount);
      Result := JoinTrace(LTrace);
    finally
      for I := 0 to 2 do
        LIn.Futures[I].Release;
    end;
  finally
    LTrace.Free;
    LSched.Free;
  end;
end;

function RunRefCancel: string;
var
  LSched: TCoroScheduler;
  LIn: Ref.Coro.Sample.TSampleLoopInput;
  LTrace: TStringList;
  LHandle: TCoroHandle;
  LFin, I: Integer;
begin
  LSched := TCoroScheduler.Create;
  LTrace := TStringList.Create;
  try
    FillChar(LIn, SizeOf(LIn), 0);
    LIn.Scheduler := LSched;
    LIn.Count := 3;
    LIn.Trace := @RecordTrace;
    LIn.UserData := LTrace;
    for I := 0 to 2 do
      LIn.Futures[I] := TCoroFuture.Create;
    LFin := 0;
    try
      LHandle := SpawnSampleLoopFinallyRef(LIn, @LFin);
      LSched.Poll(16, 0);
      LIn.Futures[0].TrySetSucceeded;
      LSched.Poll(16, 0);
      LSched.CancelByHandle(LHandle);
      LSched.Poll(16, 0);
      LIn.Futures[1].TrySetSucceeded;
      LSched.Poll(16, 0);
      AssertEqualInt('RefCancelFin', 1, LFin);
      AssertEqualInt('RefCancelActive', 0, LSched.ActiveCount);
      Result := JoinTrace(LTrace);
    finally
      for I := 0 to 2 do
        LIn.Futures[I].Release;
    end;
  finally
    LTrace.Free;
    LSched.Free;
  end;
end;

function RunGenCancel: string;
var
  LSched: TCoroScheduler;
  LIn: Gen.Coro.Sample.TSampleLoopInput;
  LTrace: TStringList;
  LHandle: TCoroHandle;
  LFin, I: Integer;
begin
  LSched := TCoroScheduler.Create;
  LTrace := TStringList.Create;
  try
    FillChar(LIn, SizeOf(LIn), 0);
    LIn.Scheduler := LSched;
    LIn.Count := 3;
    LIn.Trace := @RecordTrace;
    LIn.UserData := LTrace;
    for I := 0 to 2 do
      LIn.Futures[I] := TCoroFuture.Create;
    LFin := 0;
    try
      LHandle := SpawnRunSampleLoopFinally(LIn, @LFin);
      LSched.Poll(16, 0);
      LIn.Futures[0].TrySetSucceeded;
      LSched.Poll(16, 0);
      LSched.CancelByHandle(LHandle);
      LSched.Poll(16, 0);
      LIn.Futures[1].TrySetSucceeded;
      LSched.Poll(16, 0);
      AssertEqualInt('GenCancelFin', 1, LFin);
      AssertEqualInt('GenCancelActive', 0, LSched.ActiveCount);
      Result := JoinTrace(LTrace);
    finally
      for I := 0 to 2 do
        LIn.Futures[I].Release;
    end;
  finally
    LTrace.Free;
    LSched.Free;
  end;
end;

procedure RunNestedCase(const AName: string; ACancel, AThrow: Boolean;
  const AExpected: string);
var
  LSched: TCoroScheduler;
  LIn: TNestedInput;
  LTrace: TStringList;
  LHandle: TCoroHandle;
  LFin: Integer;
begin
  LSched := TCoroScheduler.Create;
  LTrace := TStringList.Create;
  try
    FillChar(LIn, SizeOf(LIn), 0);
    LIn.Scheduler := LSched;
    LIn.Fut1 := TCoroFuture.Create;
    LIn.Fut2 := TCoroFuture.Create;
    LIn.ThrowAfterFirst := AThrow;
    LIn.Trace := @RecordTrace;
    LIn.UserData := LTrace;
    LFin := 0;
    try
      LHandle := SpawnRunNestedFinally(LIn, @LFin);
      LSched.Poll(16, 0);
      LIn.Fut1.TrySetSucceeded;
      LSched.Poll(16, 0);
      if ACancel then
      begin
        LSched.CancelByHandle(LHandle);
        LSched.Poll(16, 0);
      end
      else if not AThrow then
      begin
        LIn.Fut2.TrySetSucceeded;
        LSched.Poll(16, 0);
      end;
      AssertEqualStr(AName, AExpected, JoinTrace(LTrace));
      AssertEqualInt(AName + '.Fin', 1, LFin);
      AssertEqualInt(AName + '.Active', 0, LSched.ActiveCount);
    finally
      LIn.Fut1.Release;
      LIn.Fut2.Release;
    end;
  finally
    LTrace.Free;
    LSched.Free;
  end;
  WriteLn('PASS ', AName);
end;

var
  LRefNorm, LGenNorm, LRefCancel, LGenCancel: string;
begin
  LRefNorm := RunRefNormal;
  LGenNorm := RunGenNormal;
  AssertEqualStr('EquivalenceNormal', LRefNorm, LGenNorm);
  WriteLn('PASS EquivalenceNormal: ', LGenNorm);

  LRefCancel := RunRefCancel;
  LGenCancel := RunGenCancel;
  AssertEqualStr('EquivalenceCancel', LRefCancel, LGenCancel);
  WriteLn('PASS EquivalenceCancel: ', LGenCancel);

  RunNestedCase('NestedNormal', False, False,
    'enter,outer_try,inner_try,after_fut2,cleanup_inner,cleanup_outer,exit');
  RunNestedCase('NestedCancel', True, False,
    'enter,outer_try,inner_try,cleanup_inner,cleanup_outer');
  RunNestedCase('NestedException', False, True,
    'enter,outer_try,inner_try,cleanup_inner,cleanup_outer');
  WriteLn('All generated vs reference equivalence tests passed.');
end.
