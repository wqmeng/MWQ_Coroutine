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

procedure ThreadPool_SubmitOrdered_PreservesStrictFifoWithTwoWorkers;
const
  TASK_COUNT = 4;
  TEST_KIND = 9105;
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
  LPool := TCommonThreadPool.Create(2);
  LSched := TCoroScheduler.Create;
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  LAdapter := TCoroThreadPoolAdapter.Create(LPool, TEST_KIND, 44);
  try
    LAdapter.RegisterKind('CoroTestOrderedFifo', 2, 0, 0, 0);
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
      LAdapter.SubmitOrdered(LEndpoint, LFutures[I], LFrames[I].Token, UIntPtr(1),
        FifoWorkProc, @LCtxs[I]);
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

    Check(LDone = TASK_COUNT, 'All SubmitOrdered tasks must complete and wake');
    Check(LMaxActive = 1, Format('Same-key ordered tasks must never overlap, got max=%d', [LMaxActive]));
    Check(LOrder = '1234', 'SubmitOrdered must guarantee strict FIFO with 2 workers, got: ' + LOrder);
    for I := 0 to TASK_COUNT - 1 do
    begin
      Check(LFutures[I].Status = fsSucceeded, 'Ordered task future must succeed');
      Check(NativeUInt(LFutures[I].Payload) = NativeUInt(Ord(I mod 2 = 0)),
        'Ordered task payload mismatch');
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

type
  TBarrierWorkCtx = record
    Entered: PInteger;
    MaxEntered: PInteger;
    BothEntered: TEvent;
  end;
  PBarrierWorkCtx = ^TBarrierWorkCtx;

procedure BarrierWorkProc(AWorkCtx: Pointer; out APayload: Pointer;
  out ARelease: TCoroPayloadRelease);
var
  LCtx: PBarrierWorkCtx;
  LNow: Integer;
begin
  LCtx := PBarrierWorkCtx(AWorkCtx);
  LNow := TInterlocked.Increment(LCtx^.Entered^);
  if LNow > LCtx^.MaxEntered^ then
    TInterlocked.Exchange(LCtx^.MaxEntered^, LNow);
  if LNow >= 2 then
    LCtx^.BothEntered.SetEvent;
  LCtx^.BothEntered.WaitFor(3000);
  TInterlocked.Decrement(LCtx^.Entered^);
  APayload := nil;
  ARelease := nil;
end;

procedure ThreadPool_SubmitOrdered_DifferentKeysRunInParallel;
const
  TEST_KIND = 9106;
var
  LPool: TCommonThreadPool;
  LAdapter: TCoroThreadPoolAdapter;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LBothEvent: TEvent;
  LEntered, LMaxEntered: Integer;
  LCtx: TBarrierWorkCtx;
  LFrames: array[0..1] of TPoolWaitFrame;
  LFutures: array[0..1] of TCoroFuture;
  I, LDone, LSpin: Integer;
begin
  LEntered := 0;
  LMaxEntered := 0;
  LBothEvent := TEvent.Create(nil, True, False, '');
  LCtx.Entered := @LEntered;
  LCtx.MaxEntered := @LMaxEntered;
  LCtx.BothEntered := LBothEvent;

  LPool := TCommonThreadPool.Create(2);
  LSched := TCoroScheduler.Create;
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  LAdapter := TCoroThreadPoolAdapter.Create(LPool, TEST_KIND, 45);
  try
    LAdapter.RegisterKind('CoroTestOrderedPar', 2, 0, 0, 0);
    for I := 0 to 1 do
    begin
      FillChar(LFrames[I], SizeOf(LFrames[I]), 0);
      LFrames[I].Scheduler := LSched;
      LFutures[I] := TCoroFuture.Create;
      LSched.Spawn(@LFrames[I], PoolWaitResume, nil);
    end;
    LSched.Poll(4, 0);

    // Distinct keys must run simultaneously on the 2-worker pool.
    LAdapter.SubmitOrdered(LEndpoint, LFutures[0], LFrames[0].Token, UIntPtr(1),
      BarrierWorkProc, @LCtx);
    LAdapter.SubmitOrdered(LEndpoint, LFutures[1], LFrames[1].Token, UIntPtr(2),
      BarrierWorkProc, @LCtx);

    LSpin := 0;
    repeat
      LSched.Poll(4, 0);
      LDone := 0;
      for I := 0 to 1 do
        if LFrames[I].WakeCount = 1 then
          Inc(LDone);
      if LDone < 2 then
      begin
        Sleep(1);
        Inc(LSpin);
      end;
    until (LDone = 2) or (LSpin > 5000);

    Check(LDone = 2, 'Both distinct-key ordered tasks must finish');
    Check(LMaxEntered = 2, Format('Distinct keys must run in parallel, got max=%d', [LMaxEntered]));
    LFutures[0].Release;
    LFutures[1].Release;
  finally
    LAdapter.Free;
    LPool.Stop(True);
    LPool.Free;
    LEndpoint.Detach;
    LEndpoint.Release;
    LSched.Free;
    LBothEvent.Free;
  end;
end;

type
  THoldWorkCtx = record
    Started: TEvent;
    Proceed: TEvent;
  end;
  PHoldWorkCtx = ^THoldWorkCtx;

procedure HoldWorkProc(AWorkCtx: Pointer; out APayload: Pointer;
  out ARelease: TCoroPayloadRelease);
var
  LCtx: PHoldWorkCtx;
begin
  LCtx := PHoldWorkCtx(AWorkCtx);
  LCtx^.Started.SetEvent;
  LCtx^.Proceed.WaitFor(3000);
  APayload := nil;
  ARelease := nil;
end;

procedure ThreadPool_SubmitOrdered_CancelQueuedReleasesAll;
const
  TEST_KIND = 9107;
var
  LPool: TCommonThreadPool;
  LAdapter: TCoroThreadPoolAdapter;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LStarted, LProceed: TEvent;
  LHoldCtx: THoldWorkCtx;
  LFrames: array[0..2] of TPoolWaitFrame;
  LFutures: array[0..2] of TCoroFuture;
  I, LCancelled, LSpin: Integer;
begin
  GWorkCtxReleases := 0;
  LStarted := TEvent.Create(nil, True, False, '');
  LProceed := TEvent.Create(nil, True, False, '');
  LHoldCtx.Started := LStarted;
  LHoldCtx.Proceed := LProceed;

  LPool := TCommonThreadPool.Create(2);
  LSched := TCoroScheduler.Create;
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  LAdapter := TCoroThreadPoolAdapter.Create(LPool, TEST_KIND, 46);
  try
    LAdapter.RegisterKind('CoroTestOrderedCancel', 2, 0, 0, 0);
    for I := 0 to 2 do
    begin
      FillChar(LFrames[I], SizeOf(LFrames[I]), 0);
      LFrames[I].Scheduler := LSched;
      LFutures[I] := TCoroFuture.Create;
      LSched.Spawn(@LFrames[I], PoolWaitResume, nil);
    end;
    LSched.Poll(6, 0);

    // Task 0 holds the lane in flight; tasks 1 and 2 remain queued in the adapter.
    LAdapter.SubmitOrdered(LEndpoint, LFutures[0], LFrames[0].Token, UIntPtr(1),
      HoldWorkProc, @LHoldCtx);
    Check(LStarted.WaitFor(3000) = wrSignaled, 'First ordered task did not start');

    LAdapter.SubmitOrdered(LEndpoint, LFutures[1], LFrames[1].Token, UIntPtr(1),
      FailingWorkProc, @LHoldCtx, ReleaseWorkCtxCount);
    LAdapter.SubmitOrdered(LEndpoint, LFutures[2], LFrames[2].Token, UIntPtr(1),
      FailingWorkProc, @LHoldCtx, ReleaseWorkCtxCount);

    LCancelled := LAdapter.CancelQueuedOrdered;
    Check(LCancelled = 2, Format('Expected 2 queued tasks cancelled, got %d', [LCancelled]));
    Check(LFutures[1].Status = fsCancelled, 'Queued task 1 must settle fsCancelled');
    Check(LFutures[2].Status = fsCancelled, 'Queued task 2 must settle fsCancelled');
    Check(GWorkCtxReleases = 2, 'Queued task contexts must release exactly once each');

    LProceed.SetEvent;
    LSpin := 0;
    while ((LFrames[0].WakeCount = 0) or (LFrames[1].WakeCount = 0) or
      (LFrames[2].WakeCount = 0)) and (LSpin < 5000) do
    begin
      LSched.Poll(10, 0);
      Sleep(1);
      Inc(LSpin);
    end;
    Check(LFutures[0].Status = fsSucceeded, 'In-flight task 0 must still finish cleanly');
    Check((LFrames[0].WakeCount = 1) and (LFrames[1].WakeCount = 1) and
      (LFrames[2].WakeCount = 1), 'All three frames must wake exactly once');

    for I := 0 to 2 do
      LFutures[I].Release;
  finally
    LProceed.SetEvent;
    LAdapter.Free;
    LPool.Stop(True);
    LPool.Free;
    LEndpoint.Detach;
    LEndpoint.Release;
    LSched.Free;
    LProceed.Free;
    LStarted.Free;
  end;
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
  RunTest('ThreadPool_SubmitOrdered_PreservesStrictFifoWithTwoWorkers',
    ThreadPool_SubmitOrdered_PreservesStrictFifoWithTwoWorkers);
  RunTest('ThreadPool_SubmitOrdered_DifferentKeysRunInParallel',
    ThreadPool_SubmitOrdered_DifferentKeysRunInParallel);
  RunTest('ThreadPool_SubmitOrdered_CancelQueuedReleasesAll',
    ThreadPool_SubmitOrdered_CancelQueuedReleasesAll);
  RunTest('ThreadPool_DroppedTask_DestructorFallbackSettlesCancelled',
    ThreadPool_DroppedTask_DestructorFallbackSettlesCancelled);
  RunTest('ThreadPool_TaskException_DetachesErrorSnapshot',
    ThreadPool_TaskException_DetachesErrorSnapshot);
end;

end.
