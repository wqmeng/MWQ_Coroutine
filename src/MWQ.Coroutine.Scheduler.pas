unit MWQ.Coroutine.Scheduler;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SyncObjs,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Clock,
  MWQ.Coroutine.Timer,
  MWQ.Coroutine.Inbox,
  MWQ.Coroutine.Stats;

type
  /// <summary>Invoked when a registered wait ends by wake, timeout, cancel, or exception.</summary>
  TCoroWaitCleanupProc = procedure(AData: Pointer);

  /// <summary>Invoked once when a frame reaches a terminal state and has been finalized.</summary>
  TCoroTerminalProc = procedure(const AHandle: TCoroHandle; AState: TCoroFrameState;
    const AError: TCoroErrorSnapshot; AUserData: Pointer);

  /// <summary>Single-threaded, non-reentrant stackless coroutine scheduler.</summary>
  /// <remarks>
  /// Only the owner thread may call Spawn, Resume/Poll, TryWake, CancelByHandle, or Dispose.
  /// Any thread may call PostWake, PostCancel, or PostCustomEvent.
  /// </remarks>
  TCoroScheduler = class
  private
    type
      THandleArray = array of TCoroHandle;
      TSlot = record
        Generation: Cardinal;
        State: TCoroFrameState;
        WaitSequence: UInt64;
        CancelRequested: Boolean;
        InReadyQueue: Boolean;
        Active: Boolean;
        Frame: Pointer;
        ResumeFn: TCoroResume;
        FinalizeFn: TCoroFinalize;
        UserData: Pointer;
        ActiveTimerId: TCoroTimerId;
        ActiveTimerDomain: TCoroTimeDomain;
        WaitResult: TCoroWaitResult;
        PendingPayload: Pointer;
        PendingRelease: TCoroPayloadRelease;
        WaitCleanup: TCoroWaitCleanupProc;
        WaitCleanupData: Pointer;
        HasError: Boolean;
        LastError: TCoroErrorSnapshot;
        NextFree: Integer;
      end;
  private
    FRealClock: TCoroClock;
    FSimClock: TCoroClock;
    FOwnsRealClock: Boolean;
    FOwnsSimClock: Boolean;
    FRealTimers: TCoroTimerHeap;
    FSimTimers: TCoroTimerHeap;
    FInbox: TCoroInbox;
    FSlots: array of TSlot;
    FSlotCount: Integer;
    FActiveCount: Integer;
    FFreeHead: Integer;
    FReadyQueue: THandleArray;
    FReadyHead: Integer;
    FReadyCount: Integer;
    FInDispatch: Integer;
    FWakePending: Integer;
    FWakeupCallback: TCoroWakeupProc;
    FWakeupUserData: Pointer;
    FTerminalCallback: TCoroTerminalProc;
    FTerminalUserData: Pointer;
    FDispatchReentryBlocked: Int64;
    FInboxProcessedCount: Int64;
    FTimerFiredCount: Int64;
    FStepsExecutedCount: Int64;
    FWakeupSignalsCount: Int64;
    function AcquireSlot(out ASlotIndex: Integer): Cardinal;
    procedure ClearSlotTimer(ASlotIndex: Integer);
    procedure InvokeSlotWaitCleanup(ASlotIndex: Integer);
    procedure PushReady(const AHandle: TCoroHandle);
    function PopReady(out AHandle: TCoroHandle): Boolean;
    function ResolveSlot(const AHandle: TCoroHandle; out ASlotIndex: Integer): Boolean;
    procedure TerminateSlot(ASlotIndex: Integer; AState: TCoroFrameState;
      const AError: TCoroErrorSnapshot);
    procedure ProcessInboxEvent(var AEvent: TCoroInboxEvent);
    procedure StepFrame(const AHandle: TCoroHandle);
    procedure SignalWakeup;
    function HasDueRealTimer(ANowMs: Int64): Boolean;
    function HasDueSimTimer: Boolean;
    function ComputePollReturnValue(ABudgetExhausted: Boolean): Integer;
    function GetInboxPendingCount: Integer;
    function GetRealTimerCount: Integer;
    function GetSimTimerCount: Integer;
    function GetWakePending: Boolean;
  public
    /// <summary>Creates a scheduler bound to optional real-time and simulated clocks.</summary>
    /// <param name="ARealClock">Real-time monotonic clock; a default instance is created if nil.</param>
    /// <param name="ASimClock">Optional simulated clock for replay or deterministic tests.</param>
    /// <param name="AOwnsClocks">True to free caller-supplied clock instances when destroyed.</param>
    constructor Create(ARealClock: TCoroClock = nil; ASimClock: TCoroClock = nil;
      AOwnsClocks: Boolean = False);
    /// <summary>Finalizes any remaining active frames and frees owned resources.</summary>
    destructor Destroy; override;
    /// <summary>Installs a host wakeup callback invoked outside locks without reentering Poll.</summary>
    /// <param name="ACallback">Host callback that schedules a future Poll call.</param>
    /// <param name="AUserData">Opaque pointer forwarded to ACallback.</param>
    procedure SetWakeupCallback(ACallback: TCoroWakeupProc; AUserData: Pointer = nil);
    /// <summary>Installs a notification callback invoked after a frame finishes and is finalized.</summary>
    /// <param name="ACallback">Callback receiving terminal state and detached error snapshot.</param>
    /// <param name="AUserData">Opaque pointer forwarded to ACallback.</param>
    procedure SetTerminalCallback(ACallback: TCoroTerminalProc; AUserData: Pointer = nil);
    /// <summary>Allocates a frame slot and enqueues it to run on the next Poll.</summary>
    /// <param name="AFrame">Frame pointer passed to AResume and AFinalize.</param>
    /// <param name="AResume">Step function for the coroutine.</param>
    /// <param name="AFinalize">Single-shot finalizer invoked when the frame terminates.</param>
    /// <param name="AUserData">Optional opaque value exposed via TCoroContext.UserData.</param>
    /// <returns>Valid handle with nonzero generation.</returns>
    function Spawn(AFrame: Pointer; AResume: TCoroResume; AFinalize: TCoroFinalize;
      AUserData: Pointer = nil): TCoroHandle;
    /// <summary>Enters a new wait on the handle and returns its unique wait token.</summary>
    /// <param name="AHandle">Active frame handle.</param>
    /// <param name="AToken">Receives the newly assigned wait token when True is returned.</param>
    /// <returns>True when the frame transitioned to csWaiting.</returns>
    function BeginWait(const AHandle: TCoroHandle; out AToken: TCoroWaitToken): Boolean;
    /// <summary>Attaches a timeout timer to the currently active wait token.</summary>
    /// <param name="AToken">Active wait token returned by BeginWait.</param>
    /// <param name="ADeadlineMs">Expiration timestamp in the chosen time domain.</param>
    /// <param name="ADomain">Clock domain (tdRealTime or tdSimulated).</param>
    /// <returns>Timer identifier or CORO_INVALID_TIMER_ID when rejected.</returns>
    function AttachWaitTimer(const AToken: TCoroWaitToken; ADeadlineMs: Int64;
      ADomain: TCoroTimeDomain = tdRealTime): TCoroTimerId;
    /// <summary>Schedules an arbitrary timer associated with a wait token.</summary>
    /// <param name="ADeadlineMs">Expiration timestamp in the chosen domain.</param>
    /// <param name="AToken">Wait token carried when the timer fires.</param>
    /// <param name="ADomain">Clock domain for the deadline.</param>
    /// <returns>Timer identifier or CORO_INVALID_TIMER_ID if the domain has no clock.</returns>
    function ScheduleTimer(ADeadlineMs: Int64; const AToken: TCoroWaitToken;
      ADomain: TCoroTimeDomain = tdRealTime): TCoroTimerId;
    /// <summary>Registers a cleanup callback fired when the wait ends for any reason.</summary>
    /// <param name="AToken">Active wait token.</param>
    /// <param name="ACleanup">Cleanup procedure executed on the owner thread.</param>
    /// <param name="AData">Opaque data passed to ACleanup.</param>
    /// <returns>True when registered against the active wait.</returns>
    function RegisterWaitCleanup(const AToken: TCoroWaitToken;
      ACleanup: TCoroWaitCleanupProc; AData: Pointer): Boolean;
    /// <summary>Attempts to wake a waiting frame on the owner thread.</summary>
    /// <param name="AToken">Incoming wait token to validate.</param>
    /// <param name="AResult">Outcome reported to the frame on resume.</param>
    /// <param name="APayload">Optional payload pointer passed to the frame.</param>
    /// <param name="AReleasePayload">Optional release callback invoked exactly once.</param>
    /// <returns>True when the token matched and the frame was queued.</returns>
    function TryWake(const AToken: TCoroWaitToken; AResult: TCoroWaitResult;
      APayload: Pointer = nil; AReleasePayload: TCoroPayloadRelease = nil): Boolean;
    /// <summary>Requests cancellation of a handle on the owner thread.</summary>
    /// <param name="AHandle">Handle validated against slot bounds and nonzero generation.</param>
    /// <returns>True when an active frame was cancelled or flagged for cancellation.</returns>
    function CancelByHandle(const AHandle: TCoroHandle): Boolean;
    /// <summary>Thread-safely posts a wake event to the inbox and signals the host wakeup hook.</summary>
    /// <param name="AToken">Target wait token.</param>
    /// <param name="AResult">Outcome reported if the token is still current.</param>
    /// <param name="APayload">Optional payload pointer.</param>
    /// <param name="AReleasePayload">Optional single-shot release callback.</param>
    /// <returns>True when accepted into the inbox.</returns>
    function PostWake(const AToken: TCoroWaitToken; AResult: TCoroWaitResult;
      APayload: Pointer = nil; AReleasePayload: TCoroPayloadRelease = nil): Boolean;
    /// <summary>Thread-safely posts a cancellation request to the inbox.</summary>
    /// <param name="AHandle">Target frame handle.</param>
    /// <returns>True when accepted into the inbox.</returns>
    function PostCancel(const AHandle: TCoroHandle): Boolean;
    /// <summary>Returns True when the handle refers to a currently live frame.</summary>
    function IsAlive(const AHandle: TCoroHandle): Boolean;
    /// <summary>Reads the current lifecycle state of a live handle.</summary>
    function TryGetState(const AHandle: TCoroHandle; out AState: TCoroFrameState): Boolean;
    /// <summary>Returns the current active wait token of a waiting handle.</summary>
    function TryGetActiveToken(const AHandle: TCoroHandle; out AToken: TCoroWaitToken): Boolean;
    /// <summary>Triggers a host wakeup without executing Poll inline.</summary>
    /// <remarks>Useful for testing lost-wakeup invariants on the host boundary.</remarks>
    procedure RequestWakeup;
    /// <summary>Pre-allocates internal slots, ready ring, inbox ring, and timer heaps.</summary>
    /// <param name="ASlotCapacity">Minimum coroutine frame slot capacity.</param>
    /// <param name="AReadyCapacity">Minimum ready ring capacity.</param>
    /// <param name="AInboxCapacity">Minimum cross-thread inbox ring capacity.</param>
    /// <param name="ATimerCapacity">Minimum timer capacity for each domain heap.</param>
    procedure Reserve(ASlotCapacity: Integer; AReadyCapacity: Integer = 0;
      AInboxCapacity: Integer = 0; ATimerCapacity: Integer = 0);
    /// <summary>Runs bounded batches of inbox, timer, and ready work on the owner thread.</summary>
    /// <param name="AMaxSteps">Maximum number of coroutine resume steps to execute.</param>
    /// <param name="AMaxBudgetMs">Optional wall-clock budget in milliseconds (0 disables time cap).</param>
    /// <returns>
    /// 0 when work remains or a timer is due now; positive milliseconds until the next future
    /// real-time timer when otherwise idle; -1 when completely idle with no real-time timer.
    /// </returns>
    function Poll(AMaxSteps: Integer = 64; AMaxBudgetMs: Integer = 0): Integer;
    /// <summary>Fills a caller-owned statistics snapshot without heap allocation.</summary>
    /// <param name="AStats">Snapshot record receiving current scheduler counters.</param>
    procedure GetStats(out AStats: TCoroStatsSnapshot);
    /// <summary>Underlying inbox queue (for diagnostics and shutdown control).</summary>
    property Inbox: TCoroInbox read FInbox;
    /// <summary>Number of live non-terminal frames.</summary>
    property ActiveCount: Integer read FActiveCount;
    /// <summary>Number of frames waiting in the ready queue.</summary>
    property ReadyCount: Integer read FReadyCount;
    /// <summary>Number of events currently queued in the inbox.</summary>
    property InboxPendingCount: Integer read GetInboxPendingCount;
    /// <summary>Number of active real-time timers.</summary>
    property RealTimerCount: Integer read GetRealTimerCount;
    /// <summary>Number of active simulated-time timers.</summary>
    property SimTimerCount: Integer read GetSimTimerCount;
    /// <summary>True when a wakeup notification is pending for the next Poll.</summary>
    property WakePending: Boolean read GetWakePending;
    /// <summary>Count of reentrant Poll calls blocked while dispatching.</summary>
    property DispatchReentryBlocked: Int64 read FDispatchReentryBlocked;
    /// <summary>Total inbox events drained by Poll.</summary>
    property InboxProcessedCount: Int64 read FInboxProcessedCount;
    /// <summary>Total due timers popped by Poll.</summary>
    property TimerFiredCount: Int64 read FTimerFiredCount;
    /// <summary>Total coroutine resume steps executed.</summary>
    property StepsExecutedCount: Int64 read FStepsExecutedCount;
    /// <summary>Total host wakeup callbacks invoked.</summary>
    property WakeupSignalsCount: Int64 read FWakeupSignalsCount;
  end;

implementation

uses
  SysUtils;

const
  DEFAULT_INBOX_BATCH = 64;
  DEFAULT_TIMER_BATCH = 64;

function AtomicExchangeInt(var ATarget: Integer; AValue: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedExchange(ATarget, AValue);
  {$ELSE}
  Result := TInterlocked.Exchange(ATarget, AValue);
  {$ENDIF}
end;

function AtomicCompareExchangeInt(var ATarget: Integer; AValue, AComparand: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedCompareExchange(ATarget, AValue, AComparand);
  {$ELSE}
  Result := TInterlocked.CompareExchange(ATarget, AValue, AComparand);
  {$ENDIF}
end;

{ TCoroScheduler }

constructor TCoroScheduler.Create(ARealClock, ASimClock: TCoroClock; AOwnsClocks: Boolean);
begin
  inherited Create;
  if ARealClock = nil then
  begin
    FRealClock := TCoroMonotonicClock.Create;
    FOwnsRealClock := True;
  end
  else
  begin
    FRealClock := ARealClock;
    FOwnsRealClock := AOwnsClocks;
  end;

  FSimClock := ASimClock;
  FOwnsSimClock := AOwnsClocks and (ASimClock <> nil);

  FRealTimers := TCoroTimerHeap.Create(tdRealTime);
  FSimTimers := TCoroTimerHeap.Create(tdSimulated);
  FInbox := TCoroInbox.Create(64);
  SetLength(FReadyQueue, 64);
  FReadyHead := 0;
  FReadyCount := 0;
  FFreeHead := -1;
  FSlotCount := 0;
  FActiveCount := 0;
  FInDispatch := 0;
  FWakePending := 0;
end;

destructor TCoroScheduler.Destroy;
var
  I: Integer;
  LError: TCoroErrorSnapshot;
begin
  FInbox.Close;
  ClearErrorSnapshot(LError);
  for I := 0 to FSlotCount - 1 do
  begin
    if FSlots[I].Active then
      TerminateSlot(I, csCancelled, LError);
  end;
  FInbox.Free;
  FSimTimers.Free;
  FRealTimers.Free;
  if FOwnsSimClock then
    FSimClock.Free;
  if FOwnsRealClock then
    FRealClock.Free;
  inherited Destroy;
end;

procedure TCoroScheduler.SetWakeupCallback(ACallback: TCoroWakeupProc; AUserData: Pointer);
begin
  FWakeupCallback := ACallback;
  FWakeupUserData := AUserData;
end;

procedure TCoroScheduler.SetTerminalCallback(ACallback: TCoroTerminalProc; AUserData: Pointer);
begin
  FTerminalCallback := ACallback;
  FTerminalUserData := AUserData;
end;

function TCoroScheduler.AcquireSlot(out ASlotIndex: Integer): Cardinal;
var
  LOldLen, LNewLen, I: Integer;
begin
  if FFreeHead >= 0 then
  begin
    ASlotIndex := FFreeHead;
    FFreeHead := FSlots[ASlotIndex].NextFree;
    Result := FSlots[ASlotIndex].Generation;
    Exit;
  end;

  LOldLen := Length(FSlots);
  if FSlotCount >= LOldLen then
  begin
    if LOldLen = 0 then
      LNewLen := 32
    else
      LNewLen := LOldLen * 2;
    SetLength(FSlots, LNewLen);
    for I := LOldLen to LNewLen - 1 do
    begin
      FSlots[I].Generation := 1;
      FSlots[I].State := csCompleted;
      FSlots[I].WaitSequence := 0;
      FSlots[I].CancelRequested := False;
      FSlots[I].InReadyQueue := False;
      FSlots[I].Active := False;
      FSlots[I].Frame := nil;
      FSlots[I].ResumeFn := nil;
      FSlots[I].FinalizeFn := nil;
      FSlots[I].UserData := nil;
      FSlots[I].ActiveTimerId := CORO_INVALID_TIMER_ID;
      FSlots[I].ActiveTimerDomain := tdRealTime;
      FSlots[I].WaitResult := wrCompleted;
      FSlots[I].PendingPayload := nil;
      FSlots[I].PendingRelease := nil;
      FSlots[I].WaitCleanup := nil;
      FSlots[I].WaitCleanupData := nil;
      FSlots[I].HasError := False;
      ClearErrorSnapshot(FSlots[I].LastError);
      FSlots[I].NextFree := -1;
    end;
  end;

  ASlotIndex := FSlotCount;
  Inc(FSlotCount);
  Result := FSlots[ASlotIndex].Generation;
end;

procedure TCoroScheduler.ClearSlotTimer(ASlotIndex: Integer);
var
  LTimerId: TCoroTimerId;
  LDomain: TCoroTimeDomain;
begin
  LTimerId := FSlots[ASlotIndex].ActiveTimerId;
  if LTimerId = CORO_INVALID_TIMER_ID then
    Exit;
  LDomain := FSlots[ASlotIndex].ActiveTimerDomain;
  FSlots[ASlotIndex].ActiveTimerId := CORO_INVALID_TIMER_ID;
  if LDomain = tdSimulated then
    FSimTimers.Cancel(LTimerId)
  else
    FRealTimers.Cancel(LTimerId);
end;

procedure TCoroScheduler.InvokeSlotWaitCleanup(ASlotIndex: Integer);
var
  LCleanup: TCoroWaitCleanupProc;
  LData: Pointer;
begin
  LCleanup := FSlots[ASlotIndex].WaitCleanup;
  LData := FSlots[ASlotIndex].WaitCleanupData;
  FSlots[ASlotIndex].WaitCleanup := nil;
  FSlots[ASlotIndex].WaitCleanupData := nil;
  if Assigned(LCleanup) then
    LCleanup(LData);
end;

procedure TCoroScheduler.PushReady(const AHandle: TCoroHandle);
var
  LOldCap, LNewCap, I, LTail: Integer;
  LNewBuf: THandleArray;
begin
  LOldCap := Length(FReadyQueue);
  if FReadyCount >= LOldCap then
  begin
    LNewCap := LOldCap * 2;
    SetLength(LNewBuf, LNewCap);
    for I := 0 to FReadyCount - 1 do
      LNewBuf[I] := FReadyQueue[(FReadyHead + I) mod LOldCap];
    FReadyQueue := LNewBuf;
    FReadyHead := 0;
    LOldCap := LNewCap;
  end;

  LTail := (FReadyHead + FReadyCount) mod LOldCap;
  FReadyQueue[LTail] := AHandle;
  Inc(FReadyCount);
end;

function TCoroScheduler.PopReady(out AHandle: TCoroHandle): Boolean;
begin
  if FReadyCount = 0 then
  begin
    AHandle := CORO_INVALID_HANDLE;
    Result := False;
    Exit;
  end;

  AHandle := FReadyQueue[FReadyHead];
  FReadyHead := (FReadyHead + 1) mod Length(FReadyQueue);
  Dec(FReadyCount);
  Result := True;
end;

function TCoroScheduler.ResolveSlot(const AHandle: TCoroHandle; out ASlotIndex: Integer): Boolean;
begin
  Result := False;
  ASlotIndex := -1;
  if not IsHandleValid(AHandle) then
    Exit;
  if AHandle.Index >= Cardinal(FSlotCount) then
    Exit;
  ASlotIndex := Integer(AHandle.Index);
  if (not FSlots[ASlotIndex].Active) or (FSlots[ASlotIndex].Generation <> AHandle.Generation) then
    Exit;
  Result := True;
end;

procedure TCoroScheduler.TerminateSlot(ASlotIndex: Integer; AState: TCoroFrameState;
  const AError: TCoroErrorSnapshot);
var
  LHandle: TCoroHandle;
  LFrame: Pointer;
  LFinalize: TCoroFinalize;
  LPayload: Pointer;
  LRelease: TCoroPayloadRelease;
  LTerminalCb: TCoroTerminalProc;
  LTerminalData: Pointer;
begin
  if not FSlots[ASlotIndex].Active then
    Exit;

  LHandle.Index := Cardinal(ASlotIndex);
  LHandle.Generation := FSlots[ASlotIndex].Generation;

  ClearSlotTimer(ASlotIndex);
  InvokeSlotWaitCleanup(ASlotIndex);

  LFrame := FSlots[ASlotIndex].Frame;
  LFinalize := FSlots[ASlotIndex].FinalizeFn;
  LPayload := FSlots[ASlotIndex].PendingPayload;
  LRelease := FSlots[ASlotIndex].PendingRelease;

  FSlots[ASlotIndex].Active := False;
  FSlots[ASlotIndex].State := AState;
  FSlots[ASlotIndex].InReadyQueue := False;
  FSlots[ASlotIndex].CancelRequested := False;
  FSlots[ASlotIndex].Frame := nil;
  FSlots[ASlotIndex].ResumeFn := nil;
  FSlots[ASlotIndex].FinalizeFn := nil;
  FSlots[ASlotIndex].UserData := nil;
  FSlots[ASlotIndex].PendingPayload := nil;
  FSlots[ASlotIndex].PendingRelease := nil;
  FSlots[ASlotIndex].HasError := (AState = csFailed);
  FSlots[ASlotIndex].LastError := AError;
  Dec(FActiveCount);

  // Retire the slot before Generation could wrap back to 0.
  if FSlots[ASlotIndex].Generation = High(Cardinal) then
    FSlots[ASlotIndex].NextFree := -1
  else
  begin
    Inc(FSlots[ASlotIndex].Generation);
    FSlots[ASlotIndex].NextFree := FFreeHead;
    FFreeHead := ASlotIndex;
  end;

  ReleasePayloadOnce(LPayload, LRelease);
  FinalizeFrameOnce(LFrame, LFinalize);

  LTerminalCb := FTerminalCallback;
  LTerminalData := FTerminalUserData;
  if Assigned(LTerminalCb) then
    LTerminalCb(LHandle, AState, AError, LTerminalData);
end;

function TCoroScheduler.Spawn(AFrame: Pointer; AResume: TCoroResume;
  AFinalize: TCoroFinalize; AUserData: Pointer): TCoroHandle;
var
  LSlotIndex: Integer;
  LGen: Cardinal;
begin
  if not Assigned(AResume) then
    raise EArgumentNilException.Create('Coroutine resume function cannot be nil.');

  LGen := AcquireSlot(LSlotIndex);
  Result.Index := Cardinal(LSlotIndex);
  Result.Generation := LGen;

  FSlots[LSlotIndex].Active := True;
  FSlots[LSlotIndex].State := csReady;
  FSlots[LSlotIndex].WaitSequence := 0;
  FSlots[LSlotIndex].CancelRequested := False;
  FSlots[LSlotIndex].InReadyQueue := True;
  FSlots[LSlotIndex].Frame := AFrame;
  FSlots[LSlotIndex].ResumeFn := AResume;
  FSlots[LSlotIndex].FinalizeFn := AFinalize;
  FSlots[LSlotIndex].UserData := AUserData;
  FSlots[LSlotIndex].ActiveTimerId := CORO_INVALID_TIMER_ID;
  FSlots[LSlotIndex].ActiveTimerDomain := tdRealTime;
  FSlots[LSlotIndex].WaitResult := wrCompleted;
  FSlots[LSlotIndex].PendingPayload := nil;
  FSlots[LSlotIndex].PendingRelease := nil;
  FSlots[LSlotIndex].WaitCleanup := nil;
  FSlots[LSlotIndex].WaitCleanupData := nil;
  FSlots[LSlotIndex].HasError := False;
  ClearErrorSnapshot(FSlots[LSlotIndex].LastError);
  Inc(FActiveCount);

  PushReady(Result);
end;

function TCoroScheduler.BeginWait(const AHandle: TCoroHandle; out AToken: TCoroWaitToken): Boolean;
var
  LSlotIndex: Integer;
begin
  AToken := CORO_INVALID_TOKEN;
  Result := False;
  if not ResolveSlot(AHandle, LSlotIndex) then
    Exit;
  if not (FSlots[LSlotIndex].State in [csRunning, csReady]) then
    Exit;

  ClearSlotTimer(LSlotIndex);
  Inc(FSlots[LSlotIndex].WaitSequence);
  FSlots[LSlotIndex].State := csWaiting;
  AToken := MakeWaitToken(AHandle, FSlots[LSlotIndex].WaitSequence);
  Result := True;
end;

function TCoroScheduler.AttachWaitTimer(const AToken: TCoroWaitToken; ADeadlineMs: Int64;
  ADomain: TCoroTimeDomain): TCoroTimerId;
var
  LSlotIndex: Integer;
  LCurrent: TCoroWaitToken;
begin
  Result := CORO_INVALID_TIMER_ID;
  if not ResolveSlot(AToken.Handle, LSlotIndex) then
    Exit;
  LCurrent := MakeWaitToken(AToken.Handle, FSlots[LSlotIndex].WaitSequence);
  if not IsCurrentWait(LCurrent, AToken, FSlots[LSlotIndex].State = csWaiting) then
    Exit;
  if (ADomain = tdSimulated) and (FSimClock = nil) then
    Exit;

  ClearSlotTimer(LSlotIndex);
  if ADomain = tdSimulated then
    Result := FSimTimers.Schedule(ADeadlineMs, AToken, nil)
  else
    Result := FRealTimers.Schedule(ADeadlineMs, AToken, nil);

  FSlots[LSlotIndex].ActiveTimerId := Result;
  FSlots[LSlotIndex].ActiveTimerDomain := ADomain;
end;

function TCoroScheduler.ScheduleTimer(ADeadlineMs: Int64; const AToken: TCoroWaitToken;
  ADomain: TCoroTimeDomain): TCoroTimerId;
begin
  if ADomain = tdSimulated then
  begin
    if FSimClock = nil then
      Exit(CORO_INVALID_TIMER_ID);
    Result := FSimTimers.Schedule(ADeadlineMs, AToken, nil);
  end
  else
    Result := FRealTimers.Schedule(ADeadlineMs, AToken, nil);
end;

function TCoroScheduler.RegisterWaitCleanup(const AToken: TCoroWaitToken;
  ACleanup: TCoroWaitCleanupProc; AData: Pointer): Boolean;
var
  LSlotIndex: Integer;
  LCurrent: TCoroWaitToken;
begin
  Result := False;
  if not ResolveSlot(AToken.Handle, LSlotIndex) then
    Exit;
  LCurrent := MakeWaitToken(AToken.Handle, FSlots[LSlotIndex].WaitSequence);
  if not IsCurrentWait(LCurrent, AToken, FSlots[LSlotIndex].State = csWaiting) then
    Exit;
  FSlots[LSlotIndex].WaitCleanup := ACleanup;
  FSlots[LSlotIndex].WaitCleanupData := AData;
  Result := True;
end;

function TCoroScheduler.TryWake(const AToken: TCoroWaitToken; AResult: TCoroWaitResult;
  APayload: Pointer; AReleasePayload: TCoroPayloadRelease): Boolean;
var
  LSlotIndex: Integer;
  LCurrent: TCoroWaitToken;
  LPayload: Pointer;
  LRelease: TCoroPayloadRelease;
begin
  LPayload := APayload;
  LRelease := AReleasePayload;
  Result := False;

  if not ResolveSlot(AToken.Handle, LSlotIndex) then
  begin
    ReleasePayloadOnce(LPayload, LRelease);
    Exit;
  end;

  LCurrent := MakeWaitToken(AToken.Handle, FSlots[LSlotIndex].WaitSequence);
  if not IsCurrentWait(LCurrent, AToken, FSlots[LSlotIndex].State = csWaiting) then
  begin
    ReleasePayloadOnce(LPayload, LRelease);
    Exit;
  end;

  // End the wait before enqueuing so competing events see the non-waiting state.
  ClearSlotTimer(LSlotIndex);
  FSlots[LSlotIndex].WaitResult := AResult;
  FSlots[LSlotIndex].PendingPayload := LPayload;
  FSlots[LSlotIndex].PendingRelease := LRelease;
  FSlots[LSlotIndex].State := csReady;
  InvokeSlotWaitCleanup(LSlotIndex);

  if not FSlots[LSlotIndex].InReadyQueue then
  begin
    FSlots[LSlotIndex].InReadyQueue := True;
    PushReady(AToken.Handle);
  end;
  Result := True;
end;

function TCoroScheduler.CancelByHandle(const AHandle: TCoroHandle): Boolean;
var
  LSlotIndex: Integer;
  LError: TCoroErrorSnapshot;
begin
  Result := False;
  if not ResolveSlot(AHandle, LSlotIndex) then
    Exit;

  FSlots[LSlotIndex].CancelRequested := True;
  if FSlots[LSlotIndex].State = csWaiting then
  begin
    ClearErrorSnapshot(LError);
    TerminateSlot(LSlotIndex, csCancelled, LError);
    Result := True;
  end
  else if FSlots[LSlotIndex].State in [csReady, csRunning] then
    Result := True;
end;

procedure TCoroScheduler.SignalWakeup;
var
  LCallback: TCoroWakeupProc;
  LUserData: Pointer;
begin
  // Only the caller that flips FWakePending from 0 to 1 triggers the host hook.
  if AtomicExchangeInt(FWakePending, 1) = 0 then
  begin
    LCallback := FWakeupCallback;
    LUserData := FWakeupUserData;
    if Assigned(LCallback) then
    begin
      Inc(FWakeupSignalsCount);
      LCallback(LUserData);
    end;
  end;
end;

procedure TCoroScheduler.RequestWakeup;
begin
  SignalWakeup;
end;

procedure TCoroScheduler.Reserve(ASlotCapacity, AReadyCapacity, AInboxCapacity,
  ATimerCapacity: Integer);
var
  LOldLen, I: Integer;
  LNewReady: THandleArray;
begin
  LOldLen := Length(FSlots);
  if ASlotCapacity > LOldLen then
  begin
    SetLength(FSlots, ASlotCapacity);
    for I := LOldLen to ASlotCapacity - 1 do
    begin
      FSlots[I].Generation := 1;
      FSlots[I].State := csCompleted;
      FSlots[I].WaitSequence := 0;
      FSlots[I].CancelRequested := False;
      FSlots[I].InReadyQueue := False;
      FSlots[I].Active := False;
      FSlots[I].Frame := nil;
      FSlots[I].ResumeFn := nil;
      FSlots[I].FinalizeFn := nil;
      FSlots[I].UserData := nil;
      FSlots[I].ActiveTimerId := CORO_INVALID_TIMER_ID;
      FSlots[I].ActiveTimerDomain := tdRealTime;
      FSlots[I].WaitResult := wrCompleted;
      FSlots[I].PendingPayload := nil;
      FSlots[I].PendingRelease := nil;
      FSlots[I].WaitCleanup := nil;
      FSlots[I].WaitCleanupData := nil;
      FSlots[I].HasError := False;
      ClearErrorSnapshot(FSlots[I].LastError);
      FSlots[I].NextFree := -1;
    end;
  end;

  if AReadyCapacity > Length(FReadyQueue) then
  begin
    SetLength(LNewReady, AReadyCapacity);
    for I := 0 to FReadyCount - 1 do
      LNewReady[I] := FReadyQueue[(FReadyHead + I) mod Length(FReadyQueue)];
    FReadyQueue := LNewReady;
    FReadyHead := 0;
  end;

  if AInboxCapacity > 0 then
    FInbox.Reserve(AInboxCapacity);
  if ATimerCapacity > 0 then
  begin
    FRealTimers.Reserve(ATimerCapacity);
    FSimTimers.Reserve(ATimerCapacity);
  end;
end;

function TCoroScheduler.PostWake(const AToken: TCoroWaitToken; AResult: TCoroWaitResult;
  APayload: Pointer; AReleasePayload: TCoroPayloadRelease): Boolean;
var
  LEvent: TCoroInboxEvent;
begin
  LEvent.Kind := iekWake;
  LEvent.Token := AToken;
  LEvent.WaitResult := AResult;
  LEvent.Payload := APayload;
  LEvent.ReleasePayload := AReleasePayload;
  LEvent.Tag := 0;
  Result := FInbox.Post(LEvent);
  if Result then
    SignalWakeup;
end;

function TCoroScheduler.PostCancel(const AHandle: TCoroHandle): Boolean;
var
  LEvent: TCoroInboxEvent;
begin
  LEvent.Kind := iekCancel;
  LEvent.Token := MakeWaitToken(AHandle, 0);
  LEvent.WaitResult := wrCancelled;
  LEvent.Payload := nil;
  LEvent.ReleasePayload := nil;
  LEvent.Tag := 0;
  Result := FInbox.Post(LEvent);
  if Result then
    SignalWakeup;
end;

procedure TCoroScheduler.ProcessInboxEvent(var AEvent: TCoroInboxEvent);
begin
  case AEvent.Kind of
    iekWake:
      TryWake(AEvent.Token, AEvent.WaitResult, AEvent.Payload, AEvent.ReleasePayload);
    iekCancel:
      begin
        CancelByHandle(AEvent.Token.Handle);
        ReleaseInboxEventPayload(AEvent);
      end;
    iekCustom:
      ReleaseInboxEventPayload(AEvent);
  else
    ReleaseInboxEventPayload(AEvent);
  end;
  AEvent.Payload := nil;
  AEvent.ReleasePayload := nil;
end;

procedure TCoroScheduler.StepFrame(const AHandle: TCoroHandle);
var
  LSlotIndex: Integer;
  LFrame: Pointer;
  LResume: TCoroResume;
  LCtx: TCoroContext;
  LPayload: Pointer;
  LRelease: TCoroPayloadRelease;
  LStep: TCoroStep;
  LRaised: Boolean;
  LError: TCoroErrorSnapshot;
  LWaitSeq: UInt64;
begin
  if not ResolveSlot(AHandle, LSlotIndex) then
    Exit;

  FSlots[LSlotIndex].InReadyQueue := False;
  if FSlots[LSlotIndex].State <> csReady then
    Exit;

  LFrame := FSlots[LSlotIndex].Frame;
  LResume := FSlots[LSlotIndex].ResumeFn;
  LPayload := FSlots[LSlotIndex].PendingPayload;
  LRelease := FSlots[LSlotIndex].PendingRelease;
  FSlots[LSlotIndex].PendingPayload := nil;
  FSlots[LSlotIndex].PendingRelease := nil;
  FSlots[LSlotIndex].State := csRunning;

  LCtx.Handle := AHandle;
  LCtx.WaitSequence := FSlots[LSlotIndex].WaitSequence;
  LCtx.CancelRequested := FSlots[LSlotIndex].CancelRequested;
  LCtx.UserData := FSlots[LSlotIndex].UserData;
  LCtx.WaitResult := FSlots[LSlotIndex].WaitResult;
  LCtx.WakePayload := LPayload;

  LRaised := False;
  ClearErrorSnapshot(LError);
  LStep := crCompleted;
  try
    LStep := LResume(LFrame, @LCtx);
  except
    on E: Exception do
    begin
      LRaised := True;
      LError := CaptureErrorSnapshot(E);
    end;
  end;

  Inc(FStepsExecutedCount);
  ReleasePayloadOnce(LPayload, LRelease);

  // Re-resolve after user code because Spawn may have grown FSlots.
  if not ResolveSlot(AHandle, LSlotIndex) then
    Exit;

  if LRaised then
  begin
    TerminateSlot(LSlotIndex, csFailed, LError);
    Exit;
  end;

  case LStep of
    crYielded:
      begin
        ClearSlotTimer(LSlotIndex);
        InvokeSlotWaitCleanup(LSlotIndex);
        FSlots[LSlotIndex].State := csReady;
        if not FSlots[LSlotIndex].InReadyQueue then
        begin
          FSlots[LSlotIndex].InReadyQueue := True;
          PushReady(AHandle);
        end;
      end;
    crSuspended:
      begin
        if FSlots[LSlotIndex].State = csRunning then
        begin
          Inc(FSlots[LSlotIndex].WaitSequence);
          LWaitSeq := FSlots[LSlotIndex].WaitSequence;
          FSlots[LSlotIndex].State := csWaiting;
          LCtx.WaitSequence := LWaitSeq;
        end;
      end;
    crCompleted:
      TerminateSlot(LSlotIndex, csCompleted, LError);
    crFailed:
      TerminateSlot(LSlotIndex, csFailed, LError);
    crCancelled:
      TerminateSlot(LSlotIndex, csCancelled, LError);
  end;
end;

function TCoroScheduler.HasDueRealTimer(ANowMs: Int64): Boolean;
var
  LDeadline: Int64;
begin
  Result := FRealTimers.PeekNextDeadline(LDeadline) and (LDeadline <= ANowMs);
end;

function TCoroScheduler.HasDueSimTimer: Boolean;
var
  LDeadline: Int64;
begin
  Result := (FSimClock <> nil)
    and FSimTimers.PeekNextDeadline(LDeadline)
    and (LDeadline <= FSimClock.NowMs);
end;

function TCoroScheduler.ComputePollReturnValue(ABudgetExhausted: Boolean): Integer;
var
  LNow, LDeadline, LDiff: Int64;
begin
  LNow := FRealClock.NowMs;
  if ABudgetExhausted
    or (FReadyCount > 0)
    or FInbox.HasPending
    or (AtomicCompareExchangeInt(FWakePending, 0, 0) <> 0)
    or HasDueRealTimer(LNow)
    or HasDueSimTimer then
  begin
    Result := 0;
    Exit;
  end;

  if FRealTimers.PeekNextDeadline(LDeadline) then
  begin
    LDiff := LDeadline - LNow;
    if LDiff <= 0 then
      Result := 0
    else if LDiff > High(Integer) then
      Result := High(Integer)
    else
      Result := Integer(LDiff);
    Exit;
  end;

  Result := -1;
end;

function TCoroScheduler.Poll(AMaxSteps, AMaxBudgetMs: Integer): Integer;
var
  LStartMs, LNowMs: Int64;
  LSteps, LInboxDone, LTimersDone: Integer;
  LInboxBatch, LTimerBatch: Integer;
  LInboxEvent: TCoroInboxEvent;
  LTimerEntry: TCoroTimerEntry;
  LHandle: TCoroHandle;
  LProgressed, LBudgetExhausted: Boolean;
begin
  if AtomicCompareExchangeInt(FInDispatch, 1, 0) <> 0 then
  begin
    Inc(FDispatchReentryBlocked);
    Result := 0;
    Exit;
  end;

  try
    if AMaxSteps < 0 then
      AMaxSteps := 0;
    LInboxBatch := DEFAULT_INBOX_BATCH;
    LTimerBatch := DEFAULT_TIMER_BATCH;
    LStartMs := FRealClock.NowMs;
    LSteps := 0;
    LBudgetExhausted := False;

    // Clear wakeup latch before draining so wakeups arriving during dispatch persist.
    AtomicExchangeInt(FWakePending, 0);

    repeat
      LProgressed := False;

      // 1. Bounded inbox batch.
      LInboxDone := 0;
      while (LInboxDone < LInboxBatch) and FInbox.TryPop(LInboxEvent) do
      begin
        Inc(LInboxDone);
        Inc(FInboxProcessedCount);
        LProgressed := True;
        ProcessInboxEvent(LInboxEvent);
      end;

      // 2. Bounded due simulated timers (if simulated clock is attached).
      LTimersDone := 0;
      if FSimClock <> nil then
      begin
        while (LTimersDone < LTimerBatch) and FSimTimers.PopDue(FSimClock.NowMs, LTimerEntry) do
        begin
          Inc(LTimersDone);
          Inc(FTimerFiredCount);
          LProgressed := True;
          TryWake(LTimerEntry.Token, wrTimeout);
        end;
      end;

      // 3. Bounded due real-time timers.
      LNowMs := FRealClock.NowMs;
      while (LTimersDone < LTimerBatch) and FRealTimers.PopDue(LNowMs, LTimerEntry) do
      begin
        Inc(LTimersDone);
        Inc(FTimerFiredCount);
        LProgressed := True;
        TryWake(LTimerEntry.Token, wrTimeout);
      end;

      // 4. Step ready frames within the step and time budget.
      while (LSteps < AMaxSteps) and PopReady(LHandle) do
      begin
        Inc(LSteps);
        LProgressed := True;
        StepFrame(LHandle);
        if (AMaxBudgetMs > 0) and (FRealClock.NowMs - LStartMs >= AMaxBudgetMs) then
        begin
          LBudgetExhausted := True;
          Break;
        end;
      end;

      if (LSteps >= AMaxSteps) and (FReadyCount > 0) then
      begin
        LBudgetExhausted := True;
        Break;
      end;
      if (AMaxBudgetMs > 0) and (FRealClock.NowMs - LStartMs >= AMaxBudgetMs) then
      begin
        LBudgetExhausted := True;
        Break;
      end;
    until not LProgressed;

    Result := ComputePollReturnValue(LBudgetExhausted);
  finally
    AtomicExchangeInt(FInDispatch, 0);
  end;
end;

function TCoroScheduler.IsAlive(const AHandle: TCoroHandle): Boolean;
var
  LSlotIndex: Integer;
begin
  Result := ResolveSlot(AHandle, LSlotIndex);
end;

function TCoroScheduler.TryGetState(const AHandle: TCoroHandle; out AState: TCoroFrameState): Boolean;
var
  LSlotIndex: Integer;
begin
  Result := ResolveSlot(AHandle, LSlotIndex);
  if Result then
    AState := FSlots[LSlotIndex].State;
end;

function TCoroScheduler.TryGetActiveToken(const AHandle: TCoroHandle;
  out AToken: TCoroWaitToken): Boolean;
var
  LSlotIndex: Integer;
begin
  AToken := CORO_INVALID_TOKEN;
  Result := ResolveSlot(AHandle, LSlotIndex) and (FSlots[LSlotIndex].State = csWaiting);
  if Result then
    AToken := MakeWaitToken(AHandle, FSlots[LSlotIndex].WaitSequence);
end;

function TCoroScheduler.GetInboxPendingCount: Integer;
begin
  Result := FInbox.Count;
end;

function TCoroScheduler.GetRealTimerCount: Integer;
begin
  Result := FRealTimers.Count;
end;

function TCoroScheduler.GetSimTimerCount: Integer;
begin
  Result := FSimTimers.Count;
end;

function TCoroScheduler.GetWakePending: Boolean;
begin
  Result := AtomicCompareExchangeInt(FWakePending, 0, 0) <> 0;
end;

procedure TCoroScheduler.GetStats(out AStats: TCoroStatsSnapshot);
begin
  ClearStatsSnapshot(AStats);
  AStats.ActiveFrames := FActiveCount;
  AStats.ReadyCount := FReadyCount;
  AStats.InboxPendingCount := FInbox.Count;
  AStats.RealTimerCount := FRealTimers.Count;
  AStats.SimTimerCount := FSimTimers.Count;
  AStats.StepsExecuted := FStepsExecutedCount;
  AStats.InboxProcessed := FInboxProcessedCount;
  AStats.TimerFired := FTimerFiredCount;
  AStats.WakeupSignals := FWakeupSignalsCount;
  AStats.DispatchReentryBlocked := FDispatchReentryBlocked;
end;

end.
