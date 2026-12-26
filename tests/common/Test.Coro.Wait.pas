unit Test.Coro.Wait;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

/// <summary>Registers and executes all M2 event, future, wait combinator, and cancel tests.</summary>
procedure RunWaitTests;

implementation

uses
  SysUtils,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Clock,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.Event,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Cancel,
  Test.Coro.Runner;

type
  PRaceCleanupData = ^TRaceCleanupData;
  TRaceCleanupData = record
    Future: TCoroFuture;
    SubId: TCoroSubId;
    CleanupCalls: Integer;
  end;

  PWaitFrame = ^TWaitFrame;
  TWaitFrame = record
    Scheduler: TCoroScheduler;
    Future: TCoroFuture;
    Step: Integer;
    WakeCount: Integer;
    FinalizeCount: Integer;
    LastWaitResult: TCoroWaitResult;
    Token: TCoroWaitToken;
    SubId: TCoroSubId;
  end;

  PChainFrame = ^TChainFrame;
  TChainFrame = record
    Scheduler: TCoroScheduler;
    Remaining: Integer;
    Completed: Integer;
    CurrentDepth: Integer;
    MaxDepth: Integer;
    ParentFuture: TCoroFuture;
  end;

var
  GPayloadReleases: Integer;
  GLastReleasedVal: Integer;
  GWaitCleanupCalls: Integer;

procedure TestFuturePayloadRelease(APayload: Pointer);
begin
  Inc(GPayloadReleases);
  if APayload <> nil then
    GLastReleasedVal := PInteger(APayload)^;
end;

procedure RaceCleanupProc(AData: Pointer);
var
  LData: PRaceCleanupData;
begin
  Inc(GWaitCleanupCalls);
  LData := PRaceCleanupData(AData);
  if (LData <> nil) then
  begin
    Inc(LData^.CleanupCalls);
    if (LData^.Future <> nil) and (LData^.SubId <> CORO_INVALID_SUB_ID) then
    begin
      LData^.Future.Unsubscribe(LData^.SubId);
      LData^.SubId := CORO_INVALID_SUB_ID;
    end;
  end;
end;

procedure WaitFrameFinalize(AFrame: Pointer);
begin
  Inc(PWaitFrame(AFrame)^.FinalizeCount);
end;

function WaitOnFutureResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PWaitFrame;
begin
  LFrame := PWaitFrame(AFrame);
  Inc(LFrame^.Step);
  if LFrame^.Step = 1 then
  begin
    LFrame^.Scheduler.BeginWait(ACtx^.Handle, LFrame^.Token);
    LFrame^.SubId := LFrame^.Future.Subscribe(LFrame^.Scheduler, LFrame^.Token);
    Result := crSuspended;
  end
  else
  begin
    Inc(LFrame^.WakeCount);
    LFrame^.LastWaitResult := ACtx^.WaitResult;
    Result := crCompleted;
  end;
end;

procedure Future_SettleOnce_ReleasesLatePayloadAndNotifiesLateSubscriber;
var
  LSched: TCoroScheduler;
  LFuture: TCoroFuture;
  LFrame: TWaitFrame;
  LVal1, LVal2: Integer;
begin
  GPayloadReleases := 0;
  GLastReleasedVal := 0;
  LVal1 := 111;
  LVal2 := 222;
  FillChar(LFrame, SizeOf(LFrame), 0);

  LSched := TCoroScheduler.Create;
  try
    LFuture := TCoroFuture.Create;
    try
      Check(LFuture.TrySetSucceeded(@LVal1, TestFuturePayloadRelease),
        'First settle must succeed');
      Check(not LFuture.TrySetSucceeded(@LVal2, TestFuturePayloadRelease),
        'Second settle must fail');
      Check(GPayloadReleases = 1, 'Rejected settle payload must be released immediately once');
      Check(GLastReleasedVal = 222, 'Rejected payload must be the second value');
      Check(PInteger(LFuture.Payload)^ = 111, 'Winner payload must remain intact');

      // Late subscription after settlement must still wake the coroutine.
      LFrame.Scheduler := LSched;
      LFrame.Future := LFuture;
      LSched.Spawn(@LFrame, WaitOnFutureResume, WaitFrameFinalize);
      LSched.Poll(20, 0);
      Check(LFrame.WakeCount = 1, 'Late subscriber must still wake once');
      Check(LFrame.LastWaitResult = wrCompleted, 'Late subscriber must observe wrCompleted');
    finally
      LFuture.Release;
    end;
    Check(GPayloadReleases = 2, 'Winner payload must release once when last reader exits');
    Check(GLastReleasedVal = 111, 'Winner payload value mismatch on release');
  finally
    LSched.Free;
  end;
end;

procedure Future_SharedOwnership_SurvivesEarlyParentAndChildExit;
var
  LFuture, LReaderA, LReaderB: TCoroFuture;
  LPayload: Integer;
begin
  GPayloadReleases := 0;
  LPayload := 777;
  LFuture := TCoroFuture.Create;
  LFuture.AddRef;
  LReaderA := LFuture;
  LFuture.AddRef;
  LReaderB := LFuture;

  // Child settles and releases its own handle first.
  Check(LFuture.TrySetSucceeded(@LPayload, TestFuturePayloadRelease), 'Settle must succeed');
  Check(LFuture.Release = 2, 'Two readers should still hold references');
  Check(GPayloadReleases = 0, 'Payload must stay alive while readers hold references');

  // Reader A exits early.
  Check(LReaderA.Release = 1, 'One reader should remain');
  Check(GPayloadReleases = 0, 'Payload must stay alive for Reader B');
  Check(PInteger(LReaderB.Payload)^ = 777, 'Reader B must still observe valid payload');

  // Reader B exits last.
  Check(LReaderB.Release = 0, 'Last release must drop refcount to zero');
  Check(GPayloadReleases = 1, 'Payload must release exactly once on final release');
end;

procedure RunOneRaceOrder(AFirst, ASecond, AThird: Integer);
const
  EV_COMPLETE = 1;
  EV_TIMEOUT = 2;
  EV_CANCEL = 3;
var
  LSched: TCoroScheduler;
  LFuture: TCoroFuture;
  LFrame: TWaitFrame;
  LCleanup: TRaceCleanupData;
  LHandle: TCoroHandle;
  LOrder: array[0..2] of Integer;
  I, LWinners, LLateVal: Integer;
  LPayloadReleased: Integer;
  LWonByCancel, LWasWaiting: Boolean;
  LState: TCoroFrameState;
begin
  GPayloadReleases := 0;
  GWaitCleanupCalls := 0;
  LLateVal := 999;
  FillChar(LFrame, SizeOf(LFrame), 0);
  FillChar(LCleanup, SizeOf(LCleanup), 0);
  LOrder[0] := AFirst;
  LOrder[1] := ASecond;
  LOrder[2] := AThird;

  LSched := TCoroScheduler.Create;
  try
    LFuture := TCoroFuture.Create;
    try
      LFrame.Scheduler := LSched;
      LFrame.Future := LFuture;
      LHandle := LSched.Spawn(@LFrame, WaitOnFutureResume, WaitFrameFinalize);
      LSched.Poll(10, 0);

      LCleanup.Future := LFuture;
      LCleanup.SubId := LFrame.SubId;
      LSched.RegisterWaitCleanup(LFrame.Token, RaceCleanupProc, @LCleanup);

      LWinners := 0;
      LWonByCancel := False;
      for I := 0 to 2 do
      begin
        case LOrder[I] of
          EV_COMPLETE:
            if LSched.TryWake(LFrame.Token, wrCompleted, @LLateVal, TestFuturePayloadRelease) then
              Inc(LWinners);
          EV_TIMEOUT:
            if LSched.TryWake(LFrame.Token, wrTimeout) then
              Inc(LWinners);
          EV_CANCEL:
            begin
              LWasWaiting := LSched.TryGetState(LHandle, LState) and (LState = csWaiting);
              if LSched.CancelByHandle(LHandle) and LWasWaiting then
              begin
                Inc(LWinners);
                LWonByCancel := True;
              end;
            end;
        end;
      end;

      LSched.Poll(20, 0);
      LPayloadReleased := GPayloadReleases;

      Check(LWinners = 1, 'Exactly one event must win the terminal race');
      Check(LCleanup.CleanupCalls = 1, 'Wait cleanup must execute exactly once');
      Check(LFuture.WaiterCount = 0, 'All subscriptions must be removed');
      Check(LFrame.FinalizeCount = 1, 'Frame must finalize exactly once');
      Check(LPayloadReleased = 1, 'Complete event payload must be released exactly once');
      if LWonByCancel then
        Check(LFrame.WakeCount = 0, 'Cancelled wait must not resume frame')
      else
        Check(LFrame.WakeCount = 1, 'Non-cancel winner must resume frame exactly once');
    finally
      LFuture.Release;
    end;
  finally
    LSched.Free;
  end;
end;

procedure Wait_SixDeliveryOrders_PickSingleWinner;
begin
  RunOneRaceOrder(1, 2, 3);
  RunOneRaceOrder(1, 3, 2);
  RunOneRaceOrder(2, 1, 3);
  RunOneRaceOrder(2, 3, 1);
  RunOneRaceOrder(3, 1, 2);
  RunOneRaceOrder(3, 2, 1);
end;

procedure WaitAll_EmptyAndMixedStatuses_PreservesInputOrder;
var
  LSched: TCoroScheduler;
  LWaitAll: TCoroWaitAll;
  LF0, LF1, LF2: TCoroFuture;
  LStatuses: TCoroStatusArray;
  LFrame: TWaitFrame;
  LImmediate: Boolean;
begin
  FillChar(LFrame, SizeOf(LFrame), 0);
  LSched := TCoroScheduler.Create;
  try
    LWaitAll := TCoroWaitAll.Create;
    try
      Check(LWaitAll.Start(LSched, CORO_INVALID_TOKEN, [], LImmediate) and LImmediate,
        'Empty WaitAll must complete immediately');

      LF0 := TCoroFuture.Create;
      LF1 := TCoroFuture.Create;
      LF2 := TCoroFuture.Create;
      try
        LFrame.Scheduler := LSched;
        LFrame.Future := LF0;
        LSched.Spawn(@LFrame, WaitOnFutureResume, WaitFrameFinalize);
        LSched.Poll(10, 0);
        // Unsubscribe the direct wait so WaitAll owns the wake for this token.
        LF0.Unsubscribe(LFrame.SubId);

        Check(LWaitAll.Start(LSched, LFrame.Token, [LF0, LF1, LF2], LImmediate),
          'WaitAll start must succeed');
        Check(not LImmediate, 'Pending futures must not complete immediately');

        // Settle out of order: 2 cancelled, 0 succeeded, 1 failed.
        Check(LF2.TrySetCancelled, 'LF2 cancel must succeed');
        Check(LF0.TrySetSucceeded, 'LF0 succeed must succeed');
        Check(LFrame.WakeCount = 0, 'WaitAll must not wake before all branches settle');
        Check(LF1.TrySetFailed(MakeErrorSnapshot(500, 'EWorker', 'Failed branch')),
          'LF1 fail must succeed');

        LSched.Poll(20, 0);
        Check(LWaitAll.IsCompleted, 'WaitAll must be completed');
        Check(LFrame.WakeCount = 1, 'WaitAll must wake parent exactly once');
        Check(LFrame.LastWaitResult = wrCompleted, 'WaitAll wait result must be wrCompleted');

        LWaitAll.GetStatuses(LStatuses);
        Check(Length(LStatuses) = 3, 'Expected 3 statuses');
        Check(LStatuses[0] = fsSucceeded, 'Index 0 must be fsSucceeded');
        Check(LStatuses[1] = fsFailed, 'Index 1 must be fsFailed');
        Check(LStatuses[2] = fsCancelled, 'Index 2 must be fsCancelled');
      finally
        LF2.Release;
        LF1.Release;
        LF0.Release;
      end;
    finally
      LWaitAll.Free;
    end;
  finally
    LSched.Free;
  end;
end;

procedure WaitAny_EmptyRejected_AndAlreadyReadyUsesInputOrder;
var
  LSched: TCoroScheduler;
  LWaitAny: TCoroWaitAny;
  LF0, LF1, LF2: TCoroFuture;
  LImmediate: Boolean;
begin
  LSched := TCoroScheduler.Create;
  try
    LWaitAny := TCoroWaitAny.Create;
    try
      Check(not LWaitAny.Start(LSched, CORO_INVALID_TOKEN, [], LImmediate),
        'Empty WaitAny must be rejected');

      LF0 := TCoroFuture.Create;
      LF1 := TCoroFuture.Create;
      LF2 := TCoroFuture.Create;
      try
        LF1.TrySetCancelled;
        LF2.TrySetSucceeded;
        Check(LWaitAny.Start(LSched, CORO_INVALID_TOKEN, [LF0, LF1, LF2], LImmediate),
          'WaitAny start must succeed');
        Check(LImmediate, 'Already-settled branch must complete immediately');
        Check(LWaitAny.WinnerIndex = 1, 'Input-order tie-break must pick index 1 before 2');
        Check(LWaitAny.WinnerStatus = fsCancelled, 'Winner status must match index 1');
      finally
        LF2.Release;
        LF1.Release;
        LF0.Release;
      end;
    finally
      LWaitAny.Free;
    end;
  finally
    LSched.Free;
  end;
end;

procedure WaitAny_UnsubscribesLosers_AndIgnoresLateFailure;
var
  LSched: TCoroScheduler;
  LWaitAny: TCoroWaitAny;
  LF0, LF1: TCoroFuture;
  LFrame: TWaitFrame;
  LImmediate: Boolean;
begin
  FillChar(LFrame, SizeOf(LFrame), 0);
  LSched := TCoroScheduler.Create;
  try
    LWaitAny := TCoroWaitAny.Create;
    try
      LF0 := TCoroFuture.Create;
      LF1 := TCoroFuture.Create;
      try
        LFrame.Scheduler := LSched;
        LFrame.Future := LF0;
        LSched.Spawn(@LFrame, WaitOnFutureResume, WaitFrameFinalize);
        LSched.Poll(10, 0);
        LF0.Unsubscribe(LFrame.SubId);

        Check(LWaitAny.Start(LSched, LFrame.Token, [LF0, LF1], LImmediate) and (not LImmediate),
          'WaitAny must park on pending futures');
        Check((LF0.WaiterCount = 1) and (LF1.WaiterCount = 1),
          'Both futures should have one waiter');

        // Branch 1 wins; branch 0 must be unsubscribed immediately.
        Check(LF1.TrySetSucceeded, 'LF1 settle must succeed');
        Check(LWaitAny.WinnerIndex = 1, 'LF1 must win WaitAny');
        Check((LF0.WaiterCount = 0) and (LF1.WaiterCount = 0),
          'WaitAny must unsubscribe all losing branches');

        // Late failure of losing branch must stay isolated and never wake again.
        Check(LF0.TrySetFailed(MakeErrorSnapshot(503, 'ELate', 'Late branch error')),
          'Losing shared future may still settle later');
        LSched.Poll(20, 0);
        Check(LFrame.WakeCount = 1, 'Parent must wake exactly once');
      finally
        LF1.Release;
        LF0.Release;
      end;
    finally
      LWaitAny.Free;
    end;
  finally
    LSched.Free;
  end;
end;

procedure CancelScope_CascadesByHandle_IgnoresReusedSlot;
var
  LSched: TCoroScheduler;
  LScope: TCoroCancelScope;
  LChild1, LChild2: TWaitFrame;
  LFuture: TCoroFuture;
  LH1, LH2: TCoroHandle;
  LState: TCoroFrameState;
begin
  FillChar(LChild1, SizeOf(LChild1), 0);
  FillChar(LChild2, SizeOf(LChild2), 0);
  LSched := TCoroScheduler.Create;
  try
    LScope := TCoroCancelScope.Create;
    try
      LFuture := TCoroFuture.Create;
      try
        LChild1.Scheduler := LSched;
        LChild1.Future := LFuture;
        LH1 := LSched.Spawn(@LChild1, WaitOnFutureResume, WaitFrameFinalize);
        LScope.AddChild(LSched, LH1);
        LSched.Poll(10, 0);
        Check(LSched.CancelByHandle(LH1), 'Direct cancel of child 1 must succeed');

        LChild2.Scheduler := LSched;
        LChild2.Future := LFuture;
        LH2 := LSched.Spawn(@LChild2, WaitOnFutureResume, WaitFrameFinalize);
        Check(LH2.Index = LH1.Index, 'Expected child 2 to reuse child 1 slot');
        LSched.Poll(10, 0);

        // Scope holds stale LH1; cascading must reject it without touching child 2.
        Check(LScope.CancelAll(LSched) = 0, 'Stale child handle must not cancel reused slot');
        Check(LSched.TryGetState(LH2, LState) and (LState = csWaiting),
          'Child 2 must remain waiting');
      finally
        LFuture.Release;
      end;
    finally
      LScope.Free;
    end;
  finally
    LSched.Free;
  end;
end;

function ChainStepResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PChainFrame;
begin
  LFrame := PChainFrame(AFrame);
  Inc(LFrame^.CurrentDepth);
  if LFrame^.CurrentDepth > LFrame^.MaxDepth then
    LFrame^.MaxDepth := LFrame^.CurrentDepth;
  try
    Inc(LFrame^.Completed);
    if LFrame^.Remaining > 0 then
    begin
      Dec(LFrame^.Remaining);
      LFrame^.Scheduler.Spawn(LFrame, ChainStepResume, nil);
    end;
    Result := crCompleted;
  finally
    Dec(LFrame^.CurrentDepth);
  end;
end;

procedure Chain_ImmediateCompletions_KeepsFlatStackDepth;
const
  CHAIN_LENGTH = 2000;
var
  LSched: TCoroScheduler;
  LFrame: TChainFrame;
begin
  FillChar(LFrame, SizeOf(LFrame), 0);
  LFrame.Remaining := CHAIN_LENGTH - 1;
  LSched := TCoroScheduler.Create;
  try
    LFrame.Scheduler := LSched;
    LSched.Reserve(16, 16, 16, 16);
    LSched.Spawn(@LFrame, ChainStepResume, nil);
    LSched.Poll(CHAIN_LENGTH + 10, 0);

    Check(LFrame.Completed = CHAIN_LENGTH,
      Format('Expected %d chained completions, got %d', [CHAIN_LENGTH, LFrame.Completed]));
    Check(LFrame.MaxDepth = 1,
      Format('Expected iterative stack depth 1, got %d', [LFrame.MaxDepth]));
  finally
    LSched.Free;
  end;
end;

procedure RunWaitTests;
begin
  RunTest('Future_SettleOnce_ReleasesLatePayloadAndNotifiesLateSubscriber',
    Future_SettleOnce_ReleasesLatePayloadAndNotifiesLateSubscriber);
  RunTest('Future_SharedOwnership_SurvivesEarlyParentAndChildExit',
    Future_SharedOwnership_SurvivesEarlyParentAndChildExit);
  RunTest('Wait_SixDeliveryOrders_PickSingleWinner',
    Wait_SixDeliveryOrders_PickSingleWinner);
  RunTest('WaitAll_EmptyAndMixedStatuses_PreservesInputOrder',
    WaitAll_EmptyAndMixedStatuses_PreservesInputOrder);
  RunTest('WaitAny_EmptyRejected_AndAlreadyReadyUsesInputOrder',
    WaitAny_EmptyRejected_AndAlreadyReadyUsesInputOrder);
  RunTest('WaitAny_UnsubscribesLosers_AndIgnoresLateFailure',
    WaitAny_UnsubscribesLosers_AndIgnoresLateFailure);
  RunTest('CancelScope_CascadesByHandle_IgnoresReusedSlot',
    CancelScope_CascadesByHandle_IgnoresReusedSlot);
  RunTest('Chain_ImmediateCompletions_KeepsFlatStackDepth',
    Chain_ImmediateCompletions_KeepsFlatStackDepth);
end;

end.
