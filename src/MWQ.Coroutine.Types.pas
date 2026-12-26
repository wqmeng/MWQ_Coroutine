unit MWQ.Coroutine.Types;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

type
  /// <summary>Identifies a frame in one scheduler. Generation zero is invalid.</summary>
  TCoroHandle = record
    /// <summary>Zero-based slot index inside the owning scheduler.</summary>
    Index: Cardinal;
    /// <summary>Slot reuse generation starting at 1. Zero denotes an invalid handle.</summary>
    Generation: Cardinal;
  end;

  /// <summary>Distinguishes successive waits on the same frame.</summary>
  TCoroWaitToken = record
    /// <summary>Target coroutine handle.</summary>
    Handle: TCoroHandle;
    /// <summary>Monotonically increasing sequence assigned when entering a wait.</summary>
    WaitSequence: UInt64;
  end;

  /// <summary>Describes how a single resume step ended.</summary>
  TCoroStep = (crYielded, crSuspended, crCompleted, crFailed, crCancelled);

  /// <summary>Tracks the internal lifecycle state of a scheduled frame.</summary>
  TCoroFrameState = (csReady, csRunning, csWaiting, csCompleted, csFailed, csCancelled);

  /// <summary>Tracks the outcome of an underlying operation.</summary>
  TCoroFutureStatus = (fsPending, fsSucceeded, fsFailed, fsCancelled);

  /// <summary>Identifies what ended a wait, independent of the operation outcome.</summary>
  TCoroWaitResult = (wrCompleted, wrTimeout, wrCancelled);

  /// <summary>Identifies the clock domain associated with a timer or timestamp.</summary>
  TCoroTimeDomain = (tdRealTime, tdSimulated);

  /// <summary>Identifies a scheduled timer entry inside one timer heap.</summary>
  TCoroTimerId = UInt64;

  /// <summary>Pointer to an immutable error snapshot.</summary>
  PCoroErrorSnapshot = ^TCoroErrorSnapshot;

  /// <summary>Immutable error details copied before leaving an exception handler.</summary>
  TCoroErrorSnapshot = record
    /// <summary>Application or runtime error code.</summary>
    Code: Integer;
    /// <summary>Exception class name when captured from an Exception instance.</summary>
    ErrorType: string;
    /// <summary>Diagnostic message copied from the exception.</summary>
    Message: string;
    /// <summary>Optional stack trace text when available.</summary>
    StackTrace: string;
  end;

  /// <summary>Borrowed only for the duration of a Resume call.</summary>
  PCoroContext = ^TCoroContext;

  /// <summary>Exposes the current wait token and cancellation state to the frame.</summary>
  TCoroContext = record
    /// <summary>Handle of the frame being resumed.</summary>
    Handle: TCoroHandle;
    /// <summary>Wait sequence active during the resume step.</summary>
    WaitSequence: UInt64;
    /// <summary>Read-only cancellation request flag observed at safe points.</summary>
    CancelRequested: Boolean;
    /// <summary>Opaque value passed through by the scheduler or adapter.</summary>
    /// <remarks>Never store pointers to transient stack variables or assume scheduler ownership.</remarks>
    UserData: Pointer;
    /// <summary>Result of the wait that woke the frame, when applicable.</summary>
    WaitResult: TCoroWaitResult;
    /// <summary>Optional payload pointer delivered by the winning wake event.</summary>
    WakePayload: Pointer;
  end;

  /// <summary>Runs one step until the frame yields, suspends, or finishes.</summary>
  TCoroResume = function(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;

  /// <summary>Releases the resources assigned to a frame exactly once.</summary>
  TCoroFinalize = procedure(AFrame: Pointer);

  /// <summary>Releases an optional opaque payload pointer exactly once.</summary>
  TCoroPayloadRelease = procedure(APayload: Pointer);

  /// <summary>Method callback that asks a host event loop to schedule Poll without reentering.</summary>
  TCoroWakeupCallback = procedure of object;

  /// <summary>Plain callback that asks a host event loop to schedule Poll without reentering.</summary>
  TCoroWakeupProc = procedure(AUserData: Pointer);

const
  /// <summary>Sentinel handle representing no coroutine.</summary>
  CORO_INVALID_HANDLE: TCoroHandle = (Index: 0; Generation: 0);
  /// <summary>Sentinel wait token representing no active wait.</summary>
  CORO_INVALID_TOKEN: TCoroWaitToken = (Handle: (Index: 0; Generation: 0); WaitSequence: 0);
  /// <summary>Sentinel timer identifier representing no scheduled timer.</summary>
  CORO_INVALID_TIMER_ID: TCoroTimerId = 0;

implementation

end.
