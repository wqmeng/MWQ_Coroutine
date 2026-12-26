unit Test.Coro.Scheduler;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

/// <summary>Registers and executes all M1 scheduler regression tests.</summary>
procedure RunSchedulerTests;

implementation

uses
  SysUtils,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Clock,
  MWQ.Coroutine.Inbox,
  MWQ.Coroutine.Scheduler,
  Test.Coro.Runner;

type
  PTraceFrame = ^TTraceFrame;
  TTraceFrame = record
    Scheduler: TCoroScheduler;
    Step: Integer;
    Trace: string;
    FinalizeCount: Integer;
    LastWaitResult: TCoroWaitResult;
    FirstToken: TCoroWaitToken;
    SecondToken: TCoroWaitToken;
    WakeCount: Integer;
  end;

var
  GLastTerminalState: TCoroFrameState;
  GLastTerminalError: TCoroErrorSnapshot;
  GTerminalCount: Integer;
  GCleanupCount: Integer;
  GPayloadReleaseCount: Integer;
  GWakeCallbackCount: Integer;
  GInlinePollResult: Integer;
  GActiveScheduler: TCoroScheduler;

procedure TestTerminalCallback(const AHandle: TCoroHandle; AState: TCoroFrameState;
  const AError: TCoroErrorSnapshot; AUserData: Pointer);
begin
  Inc(GTerminalCount);
  GLastTerminalState := AState;
  GLastTerminalError := AError;
end;

procedure TestCleanupCallback(AData: Pointer);
begin
  Inc(GCleanupCount);
end;

procedure TestPayloadRelease(APayload: Pointer);
begin
  Inc(GPayloadReleaseCount);
end;

procedure InlineReenterWakeup(AUserData: Pointer);
begin
  Inc(GWakeCallbackCount);
  if AUserData <> nil then
    GInlinePollResult := TCoroScheduler(AUserData).Poll(16, 0);
end;

procedure CountingWakeup(AUserData: Pointer);
begin
  Inc(GWakeCallbackCount);
end;

procedure TraceFinalize(AFrame: Pointer);
var
  LFrame: PTraceFrame;
begin
  LFrame := PTraceFrame(AFrame);
  Inc(LFrame^.FinalizeCount);
end;

function YieldThreeStepsResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PTraceFrame;
begin
  LFrame := PTraceFrame(AFrame);
  Inc(LFrame^.Step);
  case LFrame^.Step of
    1:
      begin
        LFrame^.Trace := LFrame^.Trace + 'A';
        Result := crYielded;
      end;
    2:
      begin
        LFrame^.Trace := LFrame^.Trace + 'B';
        Result := crYielded;
      end;
    3:
      begin
        LFrame^.Trace := LFrame^.Trace + 'C';
        Result := crCompleted;
      end;
  else
    begin
      LFrame^.Trace := LFrame^.Trace + 'X';
      Result := crCompleted;
    end;
  end;
end;

procedure Resume_AfterCompletion_DoesNotRunAgain;
var
  LSched: TCoroScheduler;
  LFrame: TTraceFrame;
  LHandle: TCoroHandle;
  LRet: Integer;
begin
  FillChar(LFrame, SizeOf(LFrame), 0);
  LSched := TCoroScheduler.Create;
  try
    LHandle := LSched.Spawn(@LFrame, YieldThreeStepsResume, TraceFinalize);
    LRet := LSched.Poll(10, 0);
    Check(LRet = -1, 'Scheduler must return -1 when idle with no timers');
    Check(LFrame.Trace = 'ABC', 'Expected trace ABC, got ' + LFrame.Trace);
    Check(LFrame.FinalizeCount = 1, 'Frame must finalize exactly once');
    Check(not LSched.IsAlive(LHandle), 'Completed handle must no longer be alive');

    // Re-waking or polling again must never run the frame again.
    Check(not LSched.TryWake(MakeWaitToken(LHandle, 0), wrCompleted),
      'Completed handle must reject wake');
    Check(not LSched.CancelByHandle(LHandle),
      'Completed handle must reject cancel');
    LSched.Poll(10, 0);
    Check(LFrame.Trace = 'ABC', 'Trace must stay ABC after completion');
    Check(LFrame.FinalizeCount = 1, 'Frame must not finalize twice');
  finally
    LSched.Free;
  end;
end;

function WaitOnceResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PTraceFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PTraceFrame(AFrame);
  Inc(LFrame^.Step);
  if LFrame^.Step = 1 then
  begin
    LFrame^.Scheduler.BeginWait(ACtx^.Handle, LToken);
    LFrame^.FirstToken := LToken;
    Result := crSuspended;
  end
  else
  begin
    Inc(LFrame^.WakeCount);
    LFrame^.LastWaitResult := ACtx^.WaitResult;
    Result := crCompleted;
  end;
end;

procedure Wake_ReusedSlot_IgnoresOldHandle;
var
  LSched: TCoroScheduler;
  LFrameA, LFrameB: TTraceFrame;
  LHandleA, LHandleB: TCoroHandle;
  LState: TCoroFrameState;
begin
  FillChar(LFrameA, SizeOf(LFrameA), 0);
  FillChar(LFrameB, SizeOf(LFrameB), 0);
  LSched := TCoroScheduler.Create;
  try
    LFrameA.Scheduler := LSched;
    LFrameB.Scheduler := LSched;
    LHandleA := LSched.Spawn(@LFrameA, WaitOnceResume, TraceFinalize);
    LSched.Poll(10, 0);
    Check(LSched.TryWake(LFrameA.FirstToken, wrCompleted), 'First wake of A must succeed');
    LSched.Poll(10, 0);
    Check(LFrameA.FinalizeCount = 1, 'A must be finalized');

    LHandleB := LSched.Spawn(@LFrameB, WaitOnceResume, TraceFinalize);
    Check(LHandleB.Index = LHandleA.Index, 'Expected B to reuse slot index of A');
    Check(LHandleB.Generation <> LHandleA.Generation, 'Reused slot must bump generation');

    LSched.Poll(10, 0);
    Check(LSched.TryGetState(LHandleB, LState) and (LState = csWaiting), 'B must be waiting');

    // Deliver A's stale token (even with B's wait sequence).
    Check(not LSched.TryWake(LFrameA.FirstToken, wrTimeout),
      'Stale handle A must be ignored after slot reuse');
    Check(LSched.TryGetState(LHandleB, LState) and (LState = csWaiting),
      'B must remain waiting after stale event');
    Check(LFrameB.WakeCount = 0, 'B wake count must stay 0');

    Check(LSched.TryWake(LFrameB.FirstToken, wrCompleted), 'Valid wake of B must succeed');
    LSched.Poll(10, 0);
    Check(LFrameB.WakeCount = 1, 'B must wake exactly once');
  finally
    LSched.Free;
  end;
end;

function TwoWaitsResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PTraceFrame;
begin
  LFrame := PTraceFrame(AFrame);
  Inc(LFrame^.Step);
  case LFrame^.Step of
    1:
      begin
        LFrame^.Scheduler.BeginWait(ACtx^.Handle, LFrame^.FirstToken);
        LFrame^.Scheduler.AttachWaitTimer(LFrame^.FirstToken, 100, tdSimulated);
        Result := crSuspended;
      end;
    2:
      begin
        LFrame^.Scheduler.BeginWait(ACtx^.Handle, LFrame^.SecondToken);
        LFrame^.Scheduler.AttachWaitTimer(LFrame^.SecondToken, 500, tdSimulated);
        Result := crSuspended;
      end;
    3:
      begin
        Inc(LFrame^.WakeCount);
        LFrame^.LastWaitResult := ACtx^.WaitResult;
        Result := crCompleted;
      end;
  else
    Result := crCompleted;
  end;
end;

procedure Wake_SecondWait_IgnoresFirstTimer;
var
  LRealClock: TCoroSimulatedClock;
  LSimClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LFrame: TTraceFrame;
  LHandle: TCoroHandle;
  LState: TCoroFrameState;
begin
  FillChar(LFrame, SizeOf(LFrame), 0);
  LRealClock := TCoroSimulatedClock.Create(0);
  LSimClock := TCoroSimulatedClock.Create(0);
  LSched := TCoroScheduler.Create(LRealClock, LSimClock, True);
  try
    LFrame.Scheduler := LSched;
    LHandle := LSched.Spawn(@LFrame, TwoWaitsResume, TraceFinalize);
    LSched.Poll(10, 0);

    // Market update ends wait 1 early, starting wait 2.
    Check(LSched.TryWake(LFrame.FirstToken, wrCompleted), 'Market update must end wait 1');
    LSched.Poll(10, 0);
    Check(LSched.TryGetState(LHandle, LState) and (LState = csWaiting),
      'Frame must now be waiting on wait 2');

    // Fire an explicit stale timer carrying wait 1's token.
    LSched.ScheduleTimer(100, LFrame.FirstToken, tdSimulated);
    LSimClock.SetTimeMs(100);
    LSched.Poll(10, 0);
    Check(LSched.TryGetState(LHandle, LState) and (LState = csWaiting),
      'Stale timer from wait 1 must not disturb wait 2');
    Check(LFrame.WakeCount = 0, 'Frame must not complete from stale timer');

    // Order event completes wait 2 once.
    Check(LSched.TryWake(LFrame.SecondToken, wrCompleted), 'Order event must end wait 2');
    LSched.Poll(10, 0);
    Check(LFrame.WakeCount = 1, 'Order event must resume wait 2 exactly once');
    Check(LFrame.LastWaitResult = wrCompleted, 'Wait 2 result must be wrCompleted');
  finally
    LSched.Free;
  end;
end;

procedure Wake_ZeroHandle_IsRejected;
var
  LSched: TCoroScheduler;
  LFrame: TTraceFrame;
  LHandle: TCoroHandle;
  LZeroToken: TCoroWaitToken;
  LState: TCoroFrameState;
begin
  FillChar(LFrame, SizeOf(LFrame), 0);
  GPayloadReleaseCount := 0;
  LSched := TCoroScheduler.Create;
  try
    LFrame.Scheduler := LSched;
    LHandle := LSched.Spawn(@LFrame, WaitOnceResume, TraceFinalize);
    Check(LHandle.Index = 0, 'First allocated slot should be index 0');
    Check(LHandle.Generation = 1, 'First slot generation must start at 1');
    LSched.Poll(10, 0);

    LZeroToken := CORO_INVALID_TOKEN;
    Check(not LSched.TryWake(LZeroToken, wrTimeout, @LFrame, TestPayloadRelease),
      'Zero handle wake must be rejected');
    Check(GPayloadReleaseCount = 1, 'Rejected wake must still release payload once');
    Check(not LSched.CancelByHandle(CORO_INVALID_HANDLE),
      'Zero handle cancel must be rejected');
    Check(LSched.TryGetState(LHandle, LState) and (LState = csWaiting),
      'Slot 0 must remain unaffected by zero handle operations');

    Check(LSched.CancelByHandle(LHandle), 'Real handle cancel must succeed');
    Check(LFrame.FinalizeCount = 1, 'Cancelled frame must finalize once');
  finally
    LSched.Free;
  end;
end;

function ThrowAfterWaitResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PTraceFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PTraceFrame(AFrame);
  LFrame^.Scheduler.BeginWait(ACtx^.Handle, LToken);
  LFrame^.Scheduler.AttachWaitTimer(LToken, 5000, tdRealTime);
  LFrame^.Scheduler.RegisterWaitCleanup(LToken, TestCleanupCallback, nil);
  Result := crSuspended;
  if LFrame <> nil then
    raise EInvalidOp.Create('Boom inside Resume');
end;

procedure Resume_UnhandledException_TransitionsToFailed;
var
  LSched: TCoroScheduler;
  LFrame: TTraceFrame;
  LHandle: TCoroHandle;
begin
  FillChar(LFrame, SizeOf(LFrame), 0);
  GTerminalCount := 0;
  GCleanupCount := 0;
  ClearErrorSnapshot(GLastTerminalError);

  LSched := TCoroScheduler.Create;
  try
    LFrame.Scheduler := LSched;
    LSched.SetTerminalCallback(TestTerminalCallback, nil);
    LHandle := LSched.Spawn(@LFrame, ThrowAfterWaitResume, TraceFinalize);
    LSched.Poll(10, 0);

    Check(not LSched.IsAlive(LHandle), 'Throwing frame must leave Running and become inactive');
    Check(GTerminalCount = 1, 'Terminal callback must fire once');
    Check(GLastTerminalState = csFailed, 'Unhandled exception must transition to csFailed');
    Check(GLastTerminalError.ErrorType = 'EInvalidOp', 'Error snapshot type mismatch');
    Check(GLastTerminalError.Message = 'Boom inside Resume', 'Error snapshot message mismatch');
    Check(GCleanupCount = 1, 'Wait cleanup must run on unhandled exception');
    Check(LSched.RealTimerCount = 0, 'Registered timer must be removed on failure');
    Check(LFrame.FinalizeCount = 1, 'Failed frame must finalize exactly once');
  finally
    LSched.Free;
  end;
end;

procedure Poll_BudgetExhausted_ReturnsZero;
var
  LSched: TCoroScheduler;
  LFrames: array[0..4] of TTraceFrame;
  I, LRet: Integer;
begin
  LSched := TCoroScheduler.Create;
  try
    for I := 0 to 4 do
    begin
      FillChar(LFrames[I], SizeOf(LFrames[I]), 0);
      LSched.Spawn(@LFrames[I], YieldThreeStepsResume, TraceFinalize);
    end;

    LRet := LSched.Poll(2, 0);
    Check(LRet = 0, 'Poll must return 0 when ready work exceeds AMaxSteps');
    Check(LSched.StepsExecutedCount = 2, 'Poll must execute only budgeted steps');
    Check(LSched.ReadyCount = 5, 'Remaining ready items must be preserved');

    LRet := LSched.Poll(100, 0);
    Check(LRet = -1, 'Poll must return -1 once all frames complete with no timers');
    for I := 0 to 4 do
    begin
      Check(LFrames[I].Trace = 'ABC', 'Each frame must complete ABC');
      Check(LFrames[I].FinalizeCount = 1, 'Each frame must finalize once');
    end;
  finally
    LSched.Free;
  end;
end;

procedure Poll_InboxFlood_TimerStillRuns;
var
  LRealClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LFrame: TTraceFrame;
  I, LRet: Integer;
begin
  FillChar(LFrame, SizeOf(LFrame), 0);
  LRealClock := TCoroSimulatedClock.Create(0);
  LSched := TCoroScheduler.Create(LRealClock, nil, True);
  try
    LFrame.Scheduler := LSched;
    LSched.Spawn(@LFrame, WaitOnceResume, TraceFinalize);
    LSched.Poll(10, 0);
    LSched.AttachWaitTimer(LFrame.FirstToken, 50, tdRealTime);

    // Flood inbox with more stale wakes than one batch (64).
    for I := 1 to 100 do
      LSched.PostWake(CORO_INVALID_TOKEN, wrCompleted);

    LRealClock.SetTimeMs(50);
    // Single Poll drains bounded inbox batch, fires due timer, and finishes frame.
    LRet := LSched.Poll(10, 0);
    Check(LFrame.WakeCount = 1, 'Due timer must run even under inbox flood');
    Check(LFrame.LastWaitResult = wrTimeout, 'Timer wake must deliver wrTimeout');
    Check(LRet = -1, 'Expected idle return after draining flood and timer');
  finally
    LSched.Free;
  end;
end;

function WakeDuringDispatchResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
begin
  if GActiveScheduler <> nil then
    GActiveScheduler.RequestWakeup;
  Result := crCompleted;
end;

procedure Wakeup_DuringDispatch_IsNotLost;
var
  LSched: TCoroScheduler;
  LFrame: TTraceFrame;
  LRet: Integer;
begin
  FillChar(LFrame, SizeOf(LFrame), 0);
  GWakeCallbackCount := 0;
  LSched := TCoroScheduler.Create;
  try
    GActiveScheduler := LSched;
    LSched.SetWakeupCallback(CountingWakeup, nil);
    LSched.Spawn(@LFrame, WakeDuringDispatchResume, TraceFinalize);

    LRet := LSched.Poll(10, 0);
    Check(LRet = 0, 'Poll must return 0 when a wakeup arrived during dispatch');
    Check(LSched.WakePending, 'WakePending flag must remain set after dispatch');
    Check(GWakeCallbackCount = 1, 'Host wakeup callback must have fired once');

    LRet := LSched.Poll(10, 0);
    Check(LRet = -1, 'Following Poll must clear WakePending and return -1 when idle');
    Check(not LSched.WakePending, 'WakePending must be cleared after draining');
  finally
    GActiveScheduler := nil;
    LSched.Free;
  end;
end;

function TriggerInlineFailResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PTraceFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PTraceFrame(AFrame);
  Inc(LFrame^.Step);
  if LFrame^.Step = 1 then
  begin
    LFrame^.Scheduler.BeginWait(ACtx^.Handle, LToken);
    LFrame^.FirstToken := LToken;
    // Simulate an async API invoking a failure callback synchronously before returning.
    LFrame^.Scheduler.PostWake(LToken, wrCancelled);
    Result := crSuspended;
  end
  else
  begin
    Inc(LFrame^.WakeCount);
    LFrame^.LastWaitResult := ACtx^.WaitResult;
    Result := crCompleted;
  end;
end;

procedure Wakeup_InlineCallback_DoesNotReenter;
var
  LSched: TCoroScheduler;
  LFrame: TTraceFrame;
begin
  FillChar(LFrame, SizeOf(LFrame), 0);
  GWakeCallbackCount := 0;
  GInlinePollResult := -99;
  LSched := TCoroScheduler.Create;
  try
    LFrame.Scheduler := LSched;
    LSched.SetWakeupCallback(InlineReenterWakeup, LSched);
    LSched.Spawn(@LFrame, TriggerInlineFailResume, TraceFinalize);

    LSched.Poll(10, 0);
    Check(GWakeCallbackCount >= 1, 'Wakeup callback must have run');
    Check(LSched.DispatchReentryBlocked >= 1, 'Reentrant Poll from inline callback must be blocked');
    Check(GInlinePollResult = 0, 'Blocked reentrant Poll must return 0');
    Check(LFrame.WakeCount = 1, 'Failure event must still be consumed after unwind');
    Check(LFrame.LastWaitResult = wrCancelled, 'Frame must observe wrCancelled from inline callback');
  finally
    LSched.Free;
  end;
end;

procedure Wakeup_BeforeSleep_DoesNotGetLost;
var
  LRealClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LFrame: TTraceFrame;
  LRet: Integer;
begin
  FillChar(LFrame, SizeOf(LFrame), 0);
  GWakeCallbackCount := 0;
  LRealClock := TCoroSimulatedClock.Create(0);
  LSched := TCoroScheduler.Create(LRealClock, nil, True);
  try
    LFrame.Scheduler := LSched;
    LSched.SetWakeupCallback(CountingWakeup, nil);
    LSched.Spawn(@LFrame, WaitOnceResume, TraceFinalize);
    LRet := LSched.Poll(10, 0);
    Check(LRet = -1, 'Host thinks scheduler is idle before sleep');

    // Race window: Post + Wakeup arrives after idle check and before OS sleep.
    Check(LSched.PostWake(LFrame.FirstToken, wrCompleted), 'PostWake must succeed');
    Check(GWakeCallbackCount = 1, 'Wakeup must fire to prevent sleeping');
    Check(LSched.WakePending, 'WakePending must be latched');

    LRet := LSched.Poll(10, 0);
    Check(LFrame.WakeCount = 1, 'Event posted before sleep must be processed');
    Check(LRet = -1, 'Scheduler must return -1 once work finishes');
  finally
    LSched.Free;
  end;
end;

procedure Poll_RealTimerWaitHint_ReturnsRemainingMs;
var
  LRealClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LFrame: TTraceFrame;
  LRet: Integer;
begin
  FillChar(LFrame, SizeOf(LFrame), 0);
  LRealClock := TCoroSimulatedClock.Create(100);
  LSched := TCoroScheduler.Create(LRealClock, nil, True);
  try
    LFrame.Scheduler := LSched;
    LSched.Spawn(@LFrame, WaitOnceResume, TraceFinalize);
    LSched.Poll(10, 0);
    LSched.AttachWaitTimer(LFrame.FirstToken, 175, tdRealTime);

    LRet := LSched.Poll(10, 0);
    Check(LRet = 75, Format('Expected 75 ms wait hint, got %d', [LRet]));

    LRealClock.SetTimeMs(175);
    LRet := LSched.Poll(10, 0);
    Check(LFrame.WakeCount = 1, 'Timer must fire at deadline');
    Check(LFrame.LastWaitResult = wrTimeout, 'Timer wake must report wrTimeout');
    Check(LRet = -1, 'Scheduler must return -1 after timer completes');
  finally
    LSched.Free;
  end;
end;

procedure RunSchedulerTests;
begin
  RunTest('Resume_AfterCompletion_DoesNotRunAgain', Resume_AfterCompletion_DoesNotRunAgain);
  RunTest('Wake_ReusedSlot_IgnoresOldHandle', Wake_ReusedSlot_IgnoresOldHandle);
  RunTest('Wake_SecondWait_IgnoresFirstTimer', Wake_SecondWait_IgnoresFirstTimer);
  RunTest('Wake_ZeroHandle_IsRejected', Wake_ZeroHandle_IsRejected);
  RunTest('Resume_UnhandledException_TransitionsToFailed', Resume_UnhandledException_TransitionsToFailed);
  RunTest('Poll_BudgetExhausted_ReturnsZero', Poll_BudgetExhausted_ReturnsZero);
  RunTest('Poll_InboxFlood_TimerStillRuns', Poll_InboxFlood_TimerStillRuns);
  RunTest('Wakeup_DuringDispatch_IsNotLost', Wakeup_DuringDispatch_IsNotLost);
  RunTest('Wakeup_InlineCallback_DoesNotReenter', Wakeup_InlineCallback_DoesNotReenter);
  RunTest('Wakeup_BeforeSleep_DoesNotGetLost', Wakeup_BeforeSleep_DoesNotGetLost);
  RunTest('Poll_RealTimerWaitHint_ReturnsRemainingMs', Poll_RealTimerWaitHint_ReturnsRemainingMs);
end;

end.
