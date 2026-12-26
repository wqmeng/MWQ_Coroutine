unit Test.Coro.ThreadPool;

interface

/// <summary>Runs Delphi-only read-only MWQ.ThreadPool adapter acceptance tests.</summary>
procedure RunThreadPoolAdapterTests;

implementation

uses
  System.SysUtils,
  System.SyncObjs,
  MWQ.ThreadPool.Common,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Request,
  MWQ.Coroutine.ThreadPool,
  Test.Coro.Runner;

type
  TPoolWaitFrame = record
    Scheduler: TCoroScheduler;
    Step: Integer;
    WakeCount: Integer;
    LastWaitResult: TCoroWaitResult;
    Token: TCoroWaitToken;
  end;
  PPoolWaitFrame = ^TPoolWaitFrame;

  TFifoWorkCtx = record
    Id: Integer;
    SignalValue: Boolean;
    Lock: TCriticalSection;
    ActiveCount: PInteger;
    MaxActive: PInteger;
    Order: PString;
  end;
  PFifoWorkCtx = ^TFifoWorkCtx;

var
  GWorkCtxReleases: Integer;

procedure ReleaseWorkCtxCount(APtr: Pointer);
begin
  Inc(GWorkCtxReleases);
end;

function PoolWaitResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PPoolWaitFrame;
begin
  LFrame := PPoolWaitFrame(AFrame);
  Inc(LFrame^.Step);
  if LFrame^.Step = 1 then
  begin
    LFrame^.Scheduler.BeginWait(ACtx^.Handle, LFrame^.Token);
    Result := crSuspended;
  end
  else
  begin
    Inc(LFrame^.WakeCount);
    LFrame^.LastWaitResult := ACtx^.WaitResult;
    Result := crCompleted;
  end;
end;

procedure FifoWorkProc(AWorkCtx: Pointer; out APayload: Pointer;
  out ARelease: TCoroPayloadRelease);
var
  LCtx: PFifoWorkCtx;
  LNowActive: Integer;
begin
  LCtx := PFifoWorkCtx(AWorkCtx);
  LNowActive := TInterlocked.Increment(LCtx^.ActiveCount^);
  try
    if LNowActive > LCtx^.MaxActive^ then
      TInterlocked.Exchange(LCtx^.MaxActive^, LNowActive);
    Sleep(5);
    LCtx^.Lock.Enter;
    try
      LCtx^.Order^ := LCtx^.Order^ + IntToStr(LCtx^.Id);
    finally
      LCtx^.Lock.Leave;
    end;
  finally
    TInterlocked.Decrement(LCtx^.ActiveCount^);
  end;
  APayload := Pointer(NativeUInt(Ord(LCtx^.SignalValue)));
  ARelease := nil;
end;

procedure FailingWorkProc(AWorkCtx: Pointer; out APayload: Pointer;
  out ARelease: TCoroPayloadRelease);
begin
  APayload := nil;
  ARelease := nil;
  raise EInvalidOp.Create('Worker boom');
end;

procedure RunKeyedBatchTest(AMaxWorkers, AKind: Integer; ARequireStrictFifo: Boolean);
const
  TASK_COUNT = 4;
var
  LPool: TCommonThreadPool;
  LAdapter: TCoroThreadPoolAdapter;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LLock: TCriticalSection;
  LOrder: string;
  LActive, LMaxActive: Integer;
  LFrames: array[0..TASK_COUNT - 1] of TPoolWaitFrame;
  LFutures: array[0..TASK_COUNT - 1] of TCoroFuture;
  LCtxs: array[0..TASK_COUNT - 1] of TFifoWorkCtx;
  I, LDone, LSpin: Integer;
begin
  LOrder := '';
  LActive := 0;
  LMaxActive := 0;
  LLock := TCriticalSection.Create;
  LPool := TCommonThreadPool.Create(AMaxWorkers);
  LSched := TCoroScheduler.Create;
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  LAdapter := TCoroThreadPoolAdapter.Create(LPool, AKind, 42);
  try
    LAdapter.RegisterKind('CoroTestKeyed_' + IntToStr(AKind), AMaxWorkers, 0, 0, 0);
    for I := 0 to TASK_COUNT - 1 do
    begin
      FillChar(LFrames[I], SizeOf(LFrames[I]), 0);
      LFrames[I].Scheduler := LSched;
      LFutures[I] := TCoroFuture.Create;
      LSched.Spawn(@LFrames[I], PoolWaitResume, nil);
    end;
    LSched.Poll(TASK_COUNT * 2, 0);

    for I := 0 to TASK_COUNT - 1 do
    begin
      LCtxs[I].Id := I + 1;
      LCtxs[I].SignalValue := (I mod 2 = 0);
      LCtxs[I].Lock := LLock;
      LCtxs[I].ActiveCount := @LActive;
      LCtxs[I].MaxActive := @LMaxActive;
      LCtxs[I].Order := @LOrder;
      LAdapter.Submit(LEndpoint, LFutures[I], LFrames[I].Token, UIntPtr(1), FifoWorkProc, @LCtxs[I]);
    end;

    LSpin := 0;
    repeat
      LSched.Poll(TASK_COUNT * 2, 0);
      LDone := 0;
      for I := 0 to TASK_COUNT - 1 do
        if LFrames[I].WakeCount = 1 then
          Inc(LDone);
      if LDone < TASK_COUNT then
      begin
        Sleep(1);
        Inc(LSpin);
      end;
    until (LDone = TASK_COUNT) or (LSpin > 5000);

    Check(LDone = TASK_COUNT, 'All keyed thread-pool tasks must wake');
    Check(LMaxActive = 1, Format('Keyed tasks must not overlap concurrently, got max=%d', [LMaxActive]));
    Check(Length(LOrder) = TASK_COUNT, 'All keyed tasks must execute exactly once, got: ' + LOrder);
    if ARequireStrictFifo then
      Check(LOrder = '1234', 'Single-worker kind must preserve strict FIFO order, got: ' + LOrder);

    for I := 0 to TASK_COUNT - 1 do
    begin
      // Task status stays fsSucceeded even when business signal is False.
      Check(LFutures[I].Status = fsSucceeded, 'Every task must succeed independently of signal');
      Check(NativeUInt(LFutures[I].Payload) = NativeUInt(Ord(I mod 2 = 0)),
        'Business signal payload mismatch');
      LFutures[I].Release;
    end;
  finally
    LAdapter.Free;
    LPool.Stop(True);
    LPool.Free;
    LEndpoint.Detach;
    LEndpoint.Release;
    LSched.Free;
    LLock.Free;
  end;
end;

procedure ThreadPool_NamedKind_EnforcesKeyMutualExclusion;
begin
  // TCommonThreadPool enforces mutex per Task.Key, not strict FIFO across multiple workers.
  RunKeyedBatchTest(2, 9101, False);
end;

procedure ThreadPool_SingleWorkerKind_PreservesStrictFifo;
begin
  RunKeyedBatchTest(1, 9104, True);
end;

procedure ThreadPool_DroppedTask_DestructorFallbackSettlesCancelled;
var
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LFrame: TPoolWaitFrame;
  LFuture: TCoroFuture;
  LTask: IThreadTask;
  LMarker: Integer;
begin
  GWorkCtxReleases := 0;
  LMarker := 1;
  LSched := TCoroScheduler.Create;
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  try
    FillChar(LFrame, SizeOf(LFrame), 0);
    LFrame.Scheduler := LSched;
    LSched.Spawn(@LFrame, PoolWaitResume, nil);
    LSched.Poll(10, 0);

    LFuture := TCoroFuture.Create;
    try
      LTask := TCoroPoolTask.Create(LEndpoint, LFuture, LFrame.Token, 9102, 0, 0,
        FailingWorkProc, @LMarker, ReleaseWorkCtxCount, 0, 0, False, nil);
      Check(not LTask.CanRetry, 'Adapter tasks must default CanRetry to False');
      // Release task without calling Run (simulates drop/purge before execution).
      LTask := nil;

      LSched.Poll(10, 0);
      Check(LFuture.Status = fsCancelled, 'Dropped task destructor fallback must cancel future');
      Check(LFrame.WakeCount = 1, 'Dropped task must wake waiting coroutine once');
      Check(LFrame.LastWaitResult = wrCancelled, 'Dropped task wake must report wrCancelled');
      Check(GWorkCtxReleases = 1, 'Work context must release exactly once');
    finally
      LFuture.Release;
    end;
  finally
    LEndpoint.Detach;
    LEndpoint.Release;
    LSched.Free;
  end;
end;

procedure ThreadPool_TaskException_DetachesErrorSnapshot;
const
  TEST_KIND = 9103;
var
  LPool: TCommonThreadPool;
  LAdapter: TCoroThreadPoolAdapter;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LFrame: TPoolWaitFrame;
  LFuture: TCoroFuture;
  LErrPtr: PCoroErrorSnapshot;
  LSpin: Integer;
begin
  LPool := TCommonThreadPool.Create(1);
  LSched := TCoroScheduler.Create;
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  LAdapter := TCoroThreadPoolAdapter.Create(LPool, TEST_KIND, 43);
  try
    LAdapter.RegisterKind('CoroTestFail', 1, 0, 0, 0);
    FillChar(LFrame, SizeOf(LFrame), 0);
    LFrame.Scheduler := LSched;
    LSched.Spawn(@LFrame, PoolWaitResume, nil);
    LSched.Poll(10, 0);

    LFuture := TCoroFuture.Create;
    try
      LAdapter.Submit(LEndpoint, LFuture, LFrame.Token, 0, FailingWorkProc, nil);
      LSpin := 0;
      while (LFrame.WakeCount = 0) and (LSpin < 5000) do
      begin
        LSched.Poll(10, 0);
        if LFrame.WakeCount = 0 then
        begin
          Sleep(1);
          Inc(LSpin);
        end;
      end;

      Check(LFrame.WakeCount = 1, 'Failing task must wake coroutine once');
      Check(LFuture.Status = fsFailed, 'Failing task future must settle fsFailed');
      LErrPtr := LFuture.PeekError;
      Check((LErrPtr <> nil) and (LErrPtr^.ErrorType = 'EInvalidOp') and
        (LErrPtr^.Message = 'Worker boom'), 'Detached error snapshot mismatch');
    finally
      LFuture.Release;
    end;
  finally
    LAdapter.Free;
    LPool.Stop(True);
    LPool.Free;
    LEndpoint.Detach;
    LEndpoint.Release;
    LSched.Free;
  end;
end;

procedure RunThreadPoolAdapterTests;
begin
  RunTest('ThreadPool_NamedKind_EnforcesKeyMutualExclusion',
    ThreadPool_NamedKind_EnforcesKeyMutualExclusion);
  RunTest('ThreadPool_SingleWorkerKind_PreservesStrictFifo',
    ThreadPool_SingleWorkerKind_PreservesStrictFifo);
  RunTest('ThreadPool_DroppedTask_DestructorFallbackSettlesCancelled',
    ThreadPool_DroppedTask_DestructorFallbackSettlesCancelled);
  RunTest('ThreadPool_TaskException_DetachesErrorSnapshot',
    ThreadPool_TaskException_DetachesErrorSnapshot);
end;

end.
