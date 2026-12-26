unit Test.Coro.Timer;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

/// <summary>Registers and executes all M1 clock and timer heap tests.</summary>
procedure RunTimerTests;

implementation

uses
  SysUtils,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Clock,
  MWQ.Coroutine.Timer,
  Test.Coro.Runner;

procedure Clock_Simulated_ControlsTimeIndependently;
var
  LClock: TCoroSimulatedClock;
  LRaised: Boolean;
begin
  LClock := TCoroSimulatedClock.Create(1000);
  try
    Check(LClock.Domain = tdSimulated, 'Simulated clock must report tdSimulated domain');
    Check(LClock.NowMs = 1000, 'Initial simulated timestamp mismatch');
    LClock.AdvanceBy(250);
    Check(LClock.NowMs = 1250, 'AdvanceBy did not update simulated timestamp');
    LClock.SetTimeMs(5000);
    Check(LClock.NowMs = 5000, 'SetTimeMs did not update simulated timestamp');

    LRaised := False;
    try
      LClock.AdvanceBy(-1);
    except
      on E: EArgumentOutOfRangeException do
        LRaised := True;
    end;
    Check(LRaised, 'Negative AdvanceBy delta must raise EArgumentOutOfRangeException');
  finally
    LClock.Free;
  end;
end;

procedure Clock_Monotonic_IsRealTimeAndNonDecreasing;
var
  LClock: TCoroMonotonicClock;
  LT1, LT2: Int64;
begin
  LClock := TCoroMonotonicClock.Create;
  try
    Check(LClock.Domain = tdRealTime, 'Monotonic clock must report tdRealTime domain');
    LT1 := LClock.NowMs;
    LT2 := LClock.NowMs;
    Check(LT2 >= LT1, 'Monotonic clock must not move backwards');
  finally
    LClock.Free;
  end;
end;

procedure Timer_EqualDeadline_PreservesOrder;
var
  LClock: TCoroSimulatedClock;
  LHeap: TCoroTimerHeap;
  LToken: TCoroWaitToken;
  LEntry: TCoroTimerEntry;
  LOrder: string;
begin
  LClock := TCoroSimulatedClock.Create(100);
  try
    LHeap := TCoroTimerHeap.Create(tdSimulated);
    try
      LToken := MakeWaitToken(CORO_INVALID_HANDLE, 1);
      LHeap.Schedule(200, LToken, Pointer(Ord('B')));
      LHeap.Schedule(200, LToken, Pointer(Ord('A')));
      LHeap.Schedule(200, LToken, Pointer(Ord('C')));

      LClock.SetTimeMs(199);
      Check(not LHeap.PopDue(LClock.NowMs, LEntry), 'No timer should fire before deadline');

      LClock.SetTimeMs(200);
      LOrder := '';
      while LHeap.PopDue(LClock.NowMs, LEntry) do
        LOrder := LOrder + Char(NativeUInt(LEntry.UserData));

      Check(LOrder = 'BAC', 'Equal-deadline timers must preserve registration order, got: ' + LOrder);
    finally
      LHeap.Free;
    end;
  finally
    LClock.Free;
  end;
end;

procedure Timer_CancelAndReuse_DoesNotAccumulateStaleEntries;
const
  CYCLES = 2000;
var
  I: Integer;
  LHeap: TCoroTimerHeap;
  LId, LKeepId: TCoroTimerId;
  LToken: TCoroWaitToken;
  LEntry: TCoroTimerEntry;
  LDeadline: Int64;
begin
  LHeap := TCoroTimerHeap.Create(tdRealTime);
  try
    LToken := CORO_INVALID_TOKEN;
    Check(not LHeap.Cancel(CORO_INVALID_TIMER_ID), 'Invalid timer ID cancel must return False');

    for I := 1 to CYCLES do
    begin
      LId := LHeap.Schedule(1000 + I, LToken, nil);
      Check(LHeap.Cancel(LId), 'Active timer cancel must succeed');
      Check(not LHeap.Cancel(LId), 'Second cancel of same timer ID must return False');
    end;

    Check(LHeap.Count = 0, 'Heap must be empty after cancelling all timers');
    Check(LHeap.SlotCapacity <= 16, 'Cancelled timer slots must be reused without unbounded growth');
    Check(not LHeap.PeekNextDeadline(LDeadline), 'Empty heap must report no next deadline');

    LKeepId := LHeap.Schedule(500, LToken, Pointer(99));
    Check(LHeap.PeekNextDeadline(LDeadline) and (LDeadline = 500), 'PeekNextDeadline mismatch');
    Check(LHeap.PopDue(500, LEntry) and (LEntry.Id = LKeepId), 'Expected kept timer to pop');
    Check(not LHeap.Cancel(LKeepId), 'Popped timer ID must no longer cancel');
  finally
    LHeap.Free;
  end;
end;

procedure Timer_Domains_RemainIndependent;
var
  LSimClock: TCoroSimulatedClock;
  LRealHeap, LSimHeap: TCoroTimerHeap;
  LEntry: TCoroTimerEntry;
  LDeadline: Int64;
begin
  LSimClock := TCoroSimulatedClock.Create(0);
  try
    LRealHeap := TCoroTimerHeap.Create(tdRealTime);
    try
      LSimHeap := TCoroTimerHeap.Create(tdSimulated);
      try
        LRealHeap.Schedule(50, CORO_INVALID_TOKEN, Pointer(1));
        LSimHeap.Schedule(50, CORO_INVALID_TOKEN, Pointer(2));

        // Pausing simulated time does not affect the real-time heap.
        Check(not LSimHeap.PopDue(LSimClock.NowMs, LEntry), 'Simulated timer must wait while clock is paused');
        Check(LRealHeap.PopDue(60, LEntry) and (NativeUInt(LEntry.UserData) = 1),
          'Real-time timer must fire independently of simulated clock');
        Check(LSimHeap.PeekNextDeadline(LDeadline) and (LDeadline = 50),
          'Simulated timer must still be pending');
      finally
        LSimHeap.Free;
      end;
    finally
      LRealHeap.Free;
    end;
  finally
    LSimClock.Free;
  end;
end;

procedure RunTimerTests;
begin
  RunTest('Clock_Simulated_ControlsTimeIndependently', Clock_Simulated_ControlsTimeIndependently);
  RunTest('Clock_Monotonic_IsRealTimeAndNonDecreasing', Clock_Monotonic_IsRealTimeAndNonDecreasing);
  RunTest('Timer_EqualDeadline_PreservesOrder', Timer_EqualDeadline_PreservesOrder);
  RunTest('Timer_CancelAndReuse_DoesNotAccumulateStaleEntries', Timer_CancelAndReuse_DoesNotAccumulateStaleEntries);
  RunTest('Timer_Domains_RemainIndependent', Timer_Domains_RemainIndependent);
end;

end.
