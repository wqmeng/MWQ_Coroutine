unit Test.Coro.M3;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

/// <summary>Registers and executes all M3 fake-executor, cross-thread, shutdown, and stats tests.</summary>
procedure RunM3Tests;

implementation

uses
  SysUtils,
  Classes,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Clock,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Stats,
  MWQ.Coroutine.Request,
  Test.Coro.Runner;

type
  PStrategyPayload = ^TStrategyPayload;
  TStrategyPayload = record
    HasSignal: Boolean;
    SignalValue: Boolean;
    Offset: Integer;
  end;

  TM3WaitFrame = record
    Scheduler: TCoroScheduler;
    Step: Integer;
    WakeCount: Integer;
    LastWaitResult: TCoroWaitResult;
    Token: TCoroWaitToken;
  end;
  PM3WaitFrame = ^TM3WaitFrame;

  TWorkerPostThread = class(TThread)
  private
    FEndpoint: TCoroPostEndpoint;
    FFuture: TCoroFuture;
    FToken: TCoroWaitToken;
    FValue: Integer;
  protected
    procedure Execute; override;
  public
    constructor Create(AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture;
      const AToken: TCoroWaitToken; AValue: Integer);
  end;

var
  GContextReleases: Integer;
  GPayloadReleases: Integer;

procedure ReleaseContextCount(APtr: Pointer);
begin
  Inc(GContextReleases);
end;

procedure ReleasePayloadCount(APtr: Pointer);
begin
  Inc(GPayloadReleases);
end;

function M3WaitResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PM3WaitFrame;
begin
  LFrame := PM3WaitFrame(AFrame);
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

{ TWorkerPostThread }

constructor TWorkerPostThread.Create(AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture;
  const AToken: TCoroWaitToken; AValue: Integer);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FEndpoint := AEndpoint;
  FEndpoint.AddRef;
  FFuture := AFuture;
  FFuture.AddRef;
  FToken := AToken;
  FValue := AValue;
end;

procedure TWorkerPostThread.Execute;
begin
  try
    FFuture.TrySetSucceeded(Pointer(NativeUInt(FValue)), nil);
    FEndpoint.PostWake(FToken, wrCompleted);
  finally
    FFuture.Release;
    FEndpoint.Release;
  end;
end;

procedure Executor_EnqueueRejected_SettlesFutureFailed;
var
  LTable: TCoroRequestTable;
  LFuture: TCoroFuture;
  LReqId: TCoroRequestId;
  LErrPtr: PCoroErrorSnapshot;
begin
  GContextReleases := 0;
  LTable := TCoroRequestTable.Create(8);
  try
    LFuture := TCoroFuture.Create;
    try
      LReqId := LTable.RegisterRequest(CORO_INVALID_TOKEN, LFuture, @LReqId, ReleaseContextCount);
      Check(LTable.InFlightCount = 1, 'Expected 1 in-flight request after register');
      Check(LTable.RejectRequest(LReqId, MakeErrorSnapshot(429, 'ERejected', 'Queue full')),
        'RejectRequest must succeed for pending request');
      Check(LTable.InFlightCount = 0, 'InFlightCount must return to 0 after rejection');
      Check(LTable.RejectedCount = 1, 'RejectedCount must increment');
      Check(GContextReleases = 1, 'Context must release once on rejection');
      Check(LFuture.Status = fsFailed, 'Rejected request future must fail');
      LErrPtr := LFuture.PeekError;
      Check((LErrPtr <> nil) and (LErrPtr^.Code = 429) and (LErrPtr^.ErrorType = 'ERejected'),
        'PeekError must expose immutable rejection details without copying');
    finally
      LFuture.Release;
    end;
  finally
    LTable.Free;
  end;
end;

procedure Executor_AcceptedNeverStarted_FinalizeUnstartedReachesZero;
const
  COUNT = 24;
var
  LTable: TCoroRequestTable;
  LFutures: array[0..COUNT - 1] of TCoroFuture;
  I, LFinalized: Integer;
begin
  GContextReleases := 0;
  LTable := TCoroRequestTable.Create(8);
  try
    for I := 0 to COUNT - 1 do
    begin
      LFutures[I] := TCoroFuture.Create;
      LTable.RegisterRequest(CORO_INVALID_TOKEN, LFutures[I], @LFutures[I], ReleaseContextCount);
    end;
    Check(LTable.InFlightCount = COUNT, 'All registered requests must be in-flight');

    // Exercises both the 16-item stack scratch buffer and heap fallback.
    LFinalized := LTable.FinalizeUnstarted;
    Check(LFinalized = COUNT, 'FinalizeUnstarted must settle every pending request');
    Check(LTable.InFlightCount = 0, 'InFlightCount must be 0 after shutdown finalize');
    Check(LTable.CancelledCount = COUNT, 'CancelledCount must match finalized requests');
    Check(GContextReleases = COUNT, 'Every context must release exactly once');

    for I := 0 to COUNT - 1 do
    begin
      Check(LFutures[I].Status = fsCancelled, 'Unstarted request future must be cancelled');
      LFutures[I].Release;
    end;
  finally
    LTable.Free;
  end;
end;

procedure Executor_DuplicateAndLate_IgnoreAndReleaseOnce;
var
  LTable: TCoroRequestTable;
  LFuture: TCoroFuture;
  LReqId: TCoroRequestId;
  LEpoch: Cardinal;
  LP1, LP2: Integer;
begin
  GContextReleases := 0;
  GPayloadReleases := 0;
  LP1 := 10;
  LP2 := 20;

  LTable := TCoroRequestTable.Create(8);
  try
    LFuture := TCoroFuture.Create;
    try
      LEpoch := LTable.CurrentEpoch;
      LReqId := LTable.RegisterRequest(CORO_INVALID_TOKEN, LFuture, @LP1, ReleaseContextCount);
      Check(LTable.CompleteRequest(LReqId, LEpoch, fsSucceeded, @LP1, ReleasePayloadCount),
        'First completion must win');
      Check(not LTable.CompleteRequest(LReqId, LEpoch, fsSucceeded, @LP2, ReleasePayloadCount),
        'Duplicate completion must be rejected');
      Check(LTable.DuplicateCompletionCount = 1, 'DuplicateCompletionCount must be 1');
      Check(GPayloadReleases = 1, 'Duplicate payload must be released once');
      Check(GContextReleases = 1, 'Request context must release once');
      Check(PInteger(LFuture.Payload)^ = 10, 'Winner payload must remain intact');
    finally
      LFuture.Release;
    end;
    Check(GPayloadReleases = 2, 'Winner payload must release once on future destroy');
  finally
    LTable.Free;
  end;
end;

procedure Executor_BusinessSignal_IndependentFromTaskStatus;
var
  LTable: TCoroRequestTable;
  LFTrue, LFFalse, LFFail, LFCancel: TCoroFuture;
  LSigTrue, LSigFalse: TStrategyPayload;
  LReqId: TCoroRequestId;
  LEpoch: Cardinal;
begin
  LSigTrue.HasSignal := True;
  LSigTrue.SignalValue := True;
  LSigFalse.HasSignal := True;
  LSigFalse.SignalValue := False;

  LTable := TCoroRequestTable.Create(8);
  try
    LEpoch := LTable.CurrentEpoch;
    LFTrue := TCoroFuture.Create;
    LFFalse := TCoroFuture.Create;
    LFFail := TCoroFuture.Create;
    LFCancel := TCoroFuture.Create;
    try
      // Script triggered: task succeeded + signal True.
      LReqId := LTable.RegisterRequest(CORO_INVALID_TOKEN, LFTrue);
      Check(LTable.CompleteRequest(LReqId, LEpoch, fsSucceeded, @LSigTrue, nil), 'True signal ok');
      Check((LFTrue.Status = fsSucceeded) and PStrategyPayload(LFTrue.Payload)^.SignalValue,
        'Triggered script must report task succeeded and signal True');

      // Script ran cleanly without trigger: task succeeded + signal False.
      LReqId := LTable.RegisterRequest(CORO_INVALID_TOKEN, LFFalse);
      Check(LTable.CompleteRequest(LReqId, LEpoch, fsSucceeded, @LSigFalse, nil), 'False signal ok');
      Check((LFFalse.Status = fsSucceeded) and (not PStrategyPayload(LFFalse.Payload)^.SignalValue),
        'Non-triggered script must still report task succeeded with signal False');

      // Script threw exception: task failed + no valid signal payload.
      LReqId := LTable.RegisterRequest(CORO_INVALID_TOKEN, LFFail);
      Check(LTable.FailRequest(LReqId, LEpoch, MakeErrorSnapshot(500, 'EScript', 'Eval error')),
        'Script fail ok');
      Check((LFFail.Status = fsFailed) and (LFFail.Payload = nil),
        'Failed script must carry error snapshot and no signal payload');

      // Cancelled/rejected: task cancelled + no signal payload.
      LReqId := LTable.RegisterRequest(CORO_INVALID_TOKEN, LFCancel);
      Check(LTable.CancelRequest(LReqId), 'Cancel ok');
      Check((LFCancel.Status = fsCancelled) and (LFCancel.Payload = nil),
        'Cancelled request must have no signal payload');
    finally
      LFCancel.Release;
      LFFail.Release;
      LFFalse.Release;
      LFTrue.Release;
    end;
  finally
    LTable.Free;
  end;
end;

procedure Io_ConnectionEpoch_RejectsStaleResponseAfterReconnect;
var
  LTable: TCoroRequestTable;
  LF1, LF2: TCoroFuture;
  LReq1, LReq2: TCoroRequestId;
  LEpoch1, LEpoch2: Cardinal;
  LVal1, LVal2: Integer;
begin
  GPayloadReleases := 0;
  LVal1 := 1;
  LVal2 := 2;

  LTable := TCoroRequestTable.Create(8);
  try
    LF1 := TCoroFuture.Create;
    LF2 := TCoroFuture.Create;
    try
      LEpoch1 := LTable.CurrentEpoch;
      LReq1 := LTable.RegisterRequest(CORO_INVALID_TOKEN, LF1);

      // Reconnect bumps epoch before request 1 responds.
      LEpoch2 := LTable.AdvanceEpoch;
      Check(LEpoch2 <> LEpoch1, 'Reconnect must advance connection epoch');
      LReq2 := LTable.RegisterRequest(CORO_INVALID_TOKEN, LF2);

      // Old response arrives with stale epoch 1.
      Check(not LTable.CompleteRequest(LReq1, LEpoch1, fsSucceeded, @LVal1, ReleasePayloadCount),
        'Stale epoch response must be rejected');
      Check(LTable.LateCompletionCount = 1, 'LateCompletionCount must increment on epoch mismatch');
      Check(GPayloadReleases = 1, 'Stale epoch payload must release once');
      Check(LF1.Status = fsPending, 'Request 1 must not settle from stale epoch');

      // New request succeeds on epoch 2.
      Check(LTable.CompleteRequest(LReq2, LEpoch2, fsSucceeded, @LVal2, ReleasePayloadCount),
        'Current epoch response must succeed');
      Check(LF2.Status = fsSucceeded, 'Request 2 must settle as succeeded');

      Check(LTable.CancelRequest(LReq1), 'Cancel remaining old request');
    finally
      LF2.Release;
      LF1.Release;
    end;
  finally
    LTable.Free;
  end;
end;

procedure Io_InterleavedReads_AndTimeout_KeepsBufferAliveUntilDone;
var
  LClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LTable: TCoroRequestTable;
  LF1, LF2: TCoroFuture;
  LFrame: TM3WaitFrame;
  LB1, LB2: TStrategyPayload;
  LReq1, LReq2: TCoroRequestId;
  LEpoch: Cardinal;
begin
  GContextReleases := 0;
  FillChar(LFrame, SizeOf(LFrame), 0);
  LB1.Offset := 4096;
  LB2.Offset := 8192;

  LClock := TCoroSimulatedClock.Create(0);
  LSched := TCoroScheduler.Create(LClock, nil, True);
  try
    LTable := TCoroRequestTable.Create(8);
    try
      LF1 := TCoroFuture.Create;
      LF2 := TCoroFuture.Create;
      try
        LFrame.Scheduler := LSched;
        LSched.Spawn(@LFrame, M3WaitResume, nil);
        LSched.Poll(10, 0);
        LSched.AttachWaitTimer(LFrame.Token, 50, tdRealTime);

        LEpoch := LTable.CurrentEpoch;
        LReq1 := LTable.RegisterRequest(LFrame.Token, LF1, @LB1, ReleaseContextCount);
        LReq2 := LTable.RegisterRequest(CORO_INVALID_TOKEN, LF2, @LB2, ReleaseContextCount);

        // Coroutine times out before underlying reads finish.
        LClock.SetTimeMs(50);
        LSched.Poll(10, 0);
        Check(LFrame.WakeCount = 1, 'Timed-out wait must resume once with wrTimeout');
        Check(LFrame.LastWaitResult = wrTimeout, 'Expected wrTimeout');
        Check(GContextReleases = 0, 'Underlying buffers must stay alive until requests finish');

        // Read 2 finishes before Read 1 with matching offset.
        Check(LTable.CompleteRequest(LReq2, LEpoch, fsSucceeded, @LB2, nil), 'Read 2 completes');
        Check(PStrategyPayload(LF2.Payload)^.Offset = 8192, 'Read 2 offset mismatch');
        Check(GContextReleases = 1, 'Read 2 buffer released once');

        Check(LTable.CompleteRequest(LReq1, LEpoch, fsSucceeded, @LB1, nil), 'Read 1 completes');
        Check(PStrategyPayload(LF1.Payload)^.Offset = 4096, 'Read 1 offset mismatch');
        Check(GContextReleases = 2, 'Read 1 buffer released once');
        Check(LTable.InFlightCount = 0, 'No in-flight requests should remain');
      finally
        LF2.Release;
        LF1.Release;
      end;
    finally
      LTable.Free;
    end;
  finally
    LSched.Free;
  end;
end;

procedure Shutdown_Order_DetachesEndpointAndSurvivesLateWorkerPost;
var
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LWorkerRef: TCoroPostEndpoint;
  LVal: Integer;
begin
  GPayloadReleases := 0;
  LVal := 55;
  LSched := TCoroScheduler.Create;
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  LEndpoint.AddRef;
  LWorkerRef := LEndpoint;

  // Shutdown sequence: stop accepting -> detach -> free scheduler.
  LEndpoint.StopAccepting;
  Check(not LEndpoint.IsAccepting, 'Endpoint must stop accepting new submissions');
  LEndpoint.Detach;
  Check(not LEndpoint.IsActive, 'Detached endpoint must report inactive');
  LEndpoint.Release;
  LSched.Free;

  // Late worker posts after scheduler destruction without AV and releases payload once.
  Check(not LWorkerRef.PostWake(CORO_INVALID_TOKEN, wrCompleted, @LVal, ReleasePayloadCount),
    'Late worker post to detached endpoint must safely return False');
  Check(GPayloadReleases = 1, 'Dropped late payload must release exactly once');
  Check(LWorkerRef.Release = 0, 'Endpoint frees once last worker reference drops');
end;

procedure CrossThread_RealWorkerPosts_CompleteAllRequests;
const
  WORKER_COUNT = 8;
var
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LFrames: array[0..WORKER_COUNT - 1] of TM3WaitFrame;
  LFutures: array[0..WORKER_COUNT - 1] of TCoroFuture;
  LWorkers: array[0..WORKER_COUNT - 1] of TWorkerPostThread;
  I, LCompleted, LSpin: Integer;
begin
  LSched := TCoroScheduler.Create;
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  try
    LSched.Reserve(WORKER_COUNT * 2, WORKER_COUNT * 2, WORKER_COUNT * 2, 16);
    for I := 0 to WORKER_COUNT - 1 do
    begin
      FillChar(LFrames[I], SizeOf(LFrames[I]), 0);
      LFrames[I].Scheduler := LSched;
      LFutures[I] := TCoroFuture.Create;
      LSched.Spawn(@LFrames[I], M3WaitResume, nil);
    end;
    LSched.Poll(WORKER_COUNT * 2, 0);

    for I := 0 to WORKER_COUNT - 1 do
    begin
      LWorkers[I] := TWorkerPostThread.Create(LEndpoint, LFutures[I], LFrames[I].Token, 100 + I);
      LWorkers[I].Start;
    end;

    LSpin := 0;
    repeat
      LSched.Poll(WORKER_COUNT * 2, 0);
      LCompleted := 0;
      for I := 0 to WORKER_COUNT - 1 do
        if LFrames[I].WakeCount = 1 then
          Inc(LCompleted);
      if LCompleted < WORKER_COUNT then
      begin
        Sleep(1);
        Inc(LSpin);
      end;
    until (LCompleted = WORKER_COUNT) or (LSpin > 2000);

    for I := 0 to WORKER_COUNT - 1 do
    begin
      LWorkers[I].WaitFor;
      LWorkers[I].Free;
    end;

    Check(LCompleted = WORKER_COUNT,
      Format('Expected all %d cross-thread wakes, got %d', [WORKER_COUNT, LCompleted]));
    for I := 0 to WORKER_COUNT - 1 do
    begin
      Check(LFutures[I].Status = fsSucceeded, 'Every worker future must succeed');
      Check(NativeUInt(LFutures[I].Payload) = NativeUInt(100 + I), 'Worker payload mismatch');
      LFutures[I].Release;
    end;
  finally
    LEndpoint.Detach;
    LEndpoint.Release;
    LSched.Free;
  end;
end;

procedure Stats_Snapshot_ReportsAccurateCountersWithoutAllocation;
var
  LSched: TCoroScheduler;
  LTable: TCoroRequestTable;
  LStats: TCoroStatsSnapshot;
  LReqId: TCoroRequestId;
begin
  LSched := TCoroScheduler.Create;
  try
    LTable := TCoroRequestTable.Create(4);
    try
      LReqId := LTable.RegisterRequest(CORO_INVALID_TOKEN, nil);
      LTable.RejectRequest(LReqId, MakeErrorSnapshot(1, 'ERej', 'Full'));
      LTable.RecordLateCompletion;

      LSched.GetStats(LStats);
      LTable.FillStats(LStats);
      Check(LStats.ActiveFrames = 0, 'ActiveFrames must be 0');
      Check(LStats.InFlightRequests = 0, 'InFlightRequests must be 0');
      Check(LStats.RejectedCount = 1, 'RejectedCount must be 1');
      Check(LStats.LateCompletionCount = 1, 'LateCompletionCount must be 1');
    finally
      LTable.Free;
    end;
  finally
    LSched.Free;
  end;
end;

procedure RunM3Tests;
begin
  RunTest('Executor_EnqueueRejected_SettlesFutureFailed',
    Executor_EnqueueRejected_SettlesFutureFailed);
  RunTest('Executor_AcceptedNeverStarted_FinalizeUnstartedReachesZero',
    Executor_AcceptedNeverStarted_FinalizeUnstartedReachesZero);
  RunTest('Executor_DuplicateAndLate_IgnoreAndReleaseOnce',
    Executor_DuplicateAndLate_IgnoreAndReleaseOnce);
  RunTest('Executor_BusinessSignal_IndependentFromTaskStatus',
    Executor_BusinessSignal_IndependentFromTaskStatus);
  RunTest('Io_ConnectionEpoch_RejectsStaleResponseAfterReconnect',
    Io_ConnectionEpoch_RejectsStaleResponseAfterReconnect);
  RunTest('Io_InterleavedReads_AndTimeout_KeepsBufferAliveUntilDone',
    Io_InterleavedReads_AndTimeout_KeepsBufferAliveUntilDone);
  RunTest('Shutdown_Order_DetachesEndpointAndSurvivesLateWorkerPost',
    Shutdown_Order_DetachesEndpointAndSurvivesLateWorkerPost);
  RunTest('CrossThread_RealWorkerPosts_CompleteAllRequests',
    CrossThread_RealWorkerPosts_CompleteAllRequests);
  RunTest('Stats_Snapshot_ReportsAccurateCountersWithoutAllocation',
    Stats_Snapshot_ReportsAccurateCountersWithoutAllocation);
end;

end.
