unit MWQ.Coroutine.Stats;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

type
  /// <summary>Pointer to a read-only scheduler statistics snapshot.</summary>
  PCoroStatsSnapshot = ^TCoroStatsSnapshot;

  /// <summary>Value snapshot of scheduler, queue, timer, and request counters.</summary>
  /// <remarks>Filled on the caller's stack via out parameters to avoid heap allocation.</remarks>
  TCoroStatsSnapshot = record
    /// <summary>Live non-terminal coroutine frames.</summary>
    ActiveFrames: Integer;
    /// <summary>Frames currently queued in the ready ring buffer.</summary>
    ReadyCount: Integer;
    /// <summary>Events waiting in the cross-thread inbox ring buffer.</summary>
    InboxPendingCount: Integer;
    /// <summary>Active real-time timers.</summary>
    RealTimerCount: Integer;
    /// <summary>Active simulated-time timers.</summary>
    SimTimerCount: Integer;
    /// <summary>External requests accepted and not yet terminated.</summary>
    InFlightRequests: Integer;
    /// <summary>Requests rejected before execution.</summary>
    RejectedCount: Int64;
    /// <summary>Requests cancelled or revoked prior to completion.</summary>
    CancelledCount: Int64;
    /// <summary>Completion notifications arriving after wait timeout, cancel, or epoch change.</summary>
    LateCompletionCount: Int64;
    /// <summary>Duplicate completion notifications ignored for already-settled requests.</summary>
    DuplicateCompletionCount: Int64;
    /// <summary>Total coroutine resume steps executed.</summary>
    StepsExecuted: Int64;
    /// <summary>Total inbox events drained by Poll.</summary>
    InboxProcessed: Int64;
    /// <summary>Total due timers fired by Poll.</summary>
    TimerFired: Int64;
    /// <summary>Total host wakeup callbacks invoked.</summary>
    WakeupSignals: Int64;
    /// <summary>Total reentrant Poll calls blocked during dispatch.</summary>
    DispatchReentryBlocked: Int64;
    /// <summary>Duration in microseconds of the most recent resume step when measured.</summary>
    LastStepDurationUs: Int64;
  end;

/// <summary>Zeroes every field of a statistics snapshot.</summary>
/// <param name="AStats">Snapshot record to reset.</param>
procedure ClearStatsSnapshot(out AStats: TCoroStatsSnapshot);

implementation

procedure ClearStatsSnapshot(out AStats: TCoroStatsSnapshot);
begin
  FillChar(AStats, SizeOf(AStats), 0);
end;

end.
