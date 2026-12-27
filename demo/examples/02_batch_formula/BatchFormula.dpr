program BatchFormula;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ELSE}
  {$APPTYPE CONSOLE}
{$ENDIF}

uses
  SysUtils,
  Classes,
  SyncObjs,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Scheduler,
  Ex02.BatchFormula.AsyncOps,
  Ex02.BatchFormula.Workflow;

const
  GROUP_COUNT = 100;

procedure OnSchedWake(AUserData: Pointer);
begin
  if AUserData <> nil then
    SyncObjs.TEvent(AUserData).SetEvent;
end;

function NowMs: Int64;
begin
  {$IFDEF FPC}
  Result := Int64(SysUtils.GetTickCount64 and UInt64(High(Int64)));
  {$ELSE}
  Result := Int64(TThread.GetTickCount64 and UInt64(High(Int64)));
  {$ENDIF}
end;

var
  LSched: TCoroScheduler;
  LWakeEv: SyncObjs.TEvent;
  LBatch: TBatchFormulaState;
  LIn: TFormulaItemInput;
  I: Integer;
  LSumCoro, LSumRef: Double;
  LT0, LT1: Int64;
begin
  StartFormulaPool(4);
  LSched := TCoroScheduler.Create;
  LWakeEv := SyncObjs.TEvent.Create(nil, False, False, '');
  try
    FillChar(LBatch, SizeOf(LBatch), 0);
    LBatch.WakeEvent := LWakeEv;
    LBatch.Remaining := GROUP_COUNT;
    SetLength(LBatch.Groups, GROUP_COUNT);
    for I := 0 to GROUP_COUNT - 1 do
    begin
      LBatch.Groups[I].A := 3.0 + I * 0.5;
      LBatch.Groups[I].B := 4.0 + I * 0.25;
      LBatch.Groups[I].C := I * 0.1;
      LBatch.Groups[I].Value := 0.0;
    end;

    LSched.SetWakeupCallback(OnSchedWake, LWakeEv);
    LSched.Reserve(GROUP_COUNT + 16, GROUP_COUNT * 2, GROUP_COUNT * 2, 16);

    LT0 := NowMs;
    // Fan-out: spawn all 100 coroutines concurrently onto the 4-worker pool.
    for I := 0 to GROUP_COUNT - 1 do
    begin
      FillChar(LIn, SizeOf(LIn), 0);
      LIn.Scheduler := LSched;
      LIn.Batch := @LBatch;
      LIn.Index := I;
      SpawnFormulaItemWorkflow(LIn);
    end;

    // Fan-in: drive ready coroutines until all 100 finish.
    while (LBatch.Remaining > 0) or (LSched.ActiveCount > 0) or
          (LSched.ReadyCount > 0) or (LSched.InboxPendingCount > 0) do
    begin
      LSched.Poll(64, 0);
      if (LBatch.Remaining > 0) and (LSched.ReadyCount = 0) and (LSched.InboxPendingCount = 0) then
        LWakeEv.WaitFor(10);
    end;
    LT1 := NowMs;

    if (LBatch.FailedCount > 0) or (LBatch.SucceededCount <> GROUP_COUNT) then
    begin
      WriteLn(Format('FAIL ok=%d fail=%d err=%s',
        [LBatch.SucceededCount, LBatch.FailedCount, LBatch.FirstError]));
      Halt(1);
    end;

    LSumCoro := 0.0;
    LSumRef := 0.0;
    for I := 0 to GROUP_COUNT - 1 do
    begin
      LSumCoro := LSumCoro + LBatch.Groups[I].Value;
      LSumRef := LSumRef + ComputeFormulaValue(LBatch.Groups[I]);
    end;

    WriteLn(Format('Computed %d groups in %d ms | Sum=%.6f | Diff=%.12f',
      [GROUP_COUNT, LT1 - LT0, LSumCoro, Abs(LSumCoro - LSumRef)]));
    if Abs(LSumCoro - LSumRef) > 1e-9 then
    begin
      WriteLn('FAIL checksum mismatch');
      Halt(1);
    end;
    WriteLn('PASS Ex02 BatchFormula');
  finally
    StopFormulaPool;
    LWakeEv.Free;
    LSched.Free;
  end;
end.
