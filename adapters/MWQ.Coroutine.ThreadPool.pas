unit MWQ.Coroutine.ThreadPool;

{$IFDEF FPC}
  {$ERROR MWQ.Coroutine.ThreadPool is a Delphi-only optional adapter.}
{$ENDIF}

interface

uses
  System.SysUtils,
  System.SyncObjs,
  MWQ.ThreadPool.Common,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Request;

type
  /// <summary>Worker callback invoked inside a MWQ.ThreadPool worker thread.</summary>
  /// <remarks>
  /// Returns a business result pointer via APayload and optional release callback via ARelease.
  /// Exceptions are caught and converted to detached TCoroErrorSnapshot records.
  /// </remarks>
  TCoroPoolWorkProc = procedure(AWorkCtx: Pointer; out APayload: Pointer;
    out ARelease: TCoroPayloadRelease);

  TCoroOrderedGate = class;

  /// <summary>Optional Delphi adapter binding a coroutine wait token to MWQ.ThreadPool.IThreadTask.</summary>
  /// <remarks>
  /// Defaults CanRetry to False so coroutine timers own backoff without sleeping under a key lock.
  /// If the pool drops or purges the task before Run executes, Destroy posts a lightweight
  /// cancellation notification through TCoroPostEndpoint without entering the scheduler or pool locks.
  /// </remarks>
  TCoroPoolTask = class(TInterfacedObject, IThreadTask)
  private
    FEndpoint: TCoroPostEndpoint;
    FFuture: TCoroFuture;
    FToken: TCoroWaitToken;
    FKey: UIntPtr;
    FOwner: UIntPtr;
    FKind: Integer;
    FPriority: Byte;
    FDeadlineTick: UInt64;
    FCanRetry: Boolean;
    FWork: TCoroPoolWorkProc;
    FWorkCtx: Pointer;
    FReleaseWorkCtx: TCoroPayloadRelease;
    FContextObj: TObject;
    FOrderedGate: TCoroOrderedGate;
    FCancelled: Integer;
    FDone: Integer;
    FNotified: Integer;
    procedure NotifyOnce(AStatus: TCoroFutureStatus; APayload: Pointer;
      ARelease: TCoroPayloadRelease; const AError: TCoroErrorSnapshot;
      AWaitResult: TCoroWaitResult);
  public
    /// <summary>Creates a pooled task wrapper holding its own endpoint and future references.</summary>
    constructor Create(AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture;
      const AToken: TCoroWaitToken; AKind: Integer; AKey: UIntPtr; AOwner: UIntPtr;
      AWork: TCoroPoolWorkProc; AWorkCtx: Pointer = nil;
      AReleaseWorkCtx: TCoroPayloadRelease = nil; APriority: Byte = 0;
      ADeadlineTick: UInt64 = 0; ACanRetry: Boolean = False;
      AContextObj: TObject = nil; AOrderedGate: TCoroOrderedGate = nil);
    /// <summary>Fallback cancellation notification if the task was dropped before executing.</summary>
    destructor Destroy; override;
    function Key: UIntPtr;
    function Owner: UIntPtr;
    function Kind: Integer;
    function Priority: Byte;
    function DeadlineTick: UInt64;
    procedure Run;
    function TaskDone: Boolean;
    function CanRetry: Boolean;
    procedure Cancel;
    function IsCancelled: Boolean;
    procedure Cleanup;
    function Context: TObject;
    /// <summary>Marks the task cancelled and settles its future/endpoint immediately if not yet notified.</summary>
    procedure AbortBeforeRun;
  end;

  /// <summary>Reference-counted per-key FIFO dispatcher decoupled from adapter lifetime.</summary>
  /// <remarks>
  /// Guarantees strict FIFO ordering for SubmitOrdered tasks sharing the same Key while allowing
  /// distinct Keys to run concurrently on the underlying thread pool. Uses reusable ring-buffered
  /// key lanes and never invokes pool enqueue or user callbacks while holding its lock.
  /// </remarks>
  TCoroOrderedGate = class
  private
    type
      TTaskArray = array of IThreadTask;
      TKeyLane = record
        Active: Boolean;
        InFlight: Boolean;
        Key: UIntPtr;
        Queue: TTaskArray;
        Head: Integer;
        Count: Integer;
        NextFree: Integer;
      end;
      TKeyLaneArray = array of TKeyLane;
  private
    FLock: TCriticalSection;
    FRefCount: Integer;
    FPool: TCommonThreadPool;
    FStopped: Boolean;
    FLanes: TKeyLaneArray;
    FLaneCount: Integer;
    FFreeHead: Integer;
    function FindLaneLocked(AKey: UIntPtr): Integer;
    function AcquireLaneLocked(AKey: UIntPtr): Integer;
    procedure RecycleLaneLocked(ALaneIndex: Integer);
    procedure PushLaneLocked(ALaneIndex: Integer; const ATask: IThreadTask);
    function PopLaneLocked(ALaneIndex: Integer; out ATask: IThreadTask): Boolean;
    function GetPendingTaskCount: Integer;
  public
    /// <summary>Creates a gate bound to APool with an initial reference count of 1.</summary>
    constructor Create(APool: TCommonThreadPool);
    /// <summary>Releases any remaining queued tasks and frees synchronization primitives.</summary>
    destructor Destroy; override;
    /// <summary>Increments the reference count thread-safely.</summary>
    function AddRef: Integer;
    /// <summary>Decrements the reference count and frees the gate when it reaches zero.</summary>
    function Release: Integer;
    /// <summary>Enqueues immediately if AKey is idle, otherwise appends to AKey's FIFO ring buffer.</summary>
    procedure Submit(AKey: UIntPtr; const ATask: IThreadTask);
    /// <summary>Marks AKey's in-flight task finished and dispatches the next queued task if any.</summary>
    procedure OnTaskFinished(AKey: UIntPtr);
    /// <summary>Stops accepting new ordered tasks, cancels queued tasks outside the lock, and detaches APool.</summary>
    /// <returns>Number of not-yet-submitted queued tasks cancelled and released.</returns>
    function StopAndCancelQueued: Integer;
    /// <summary>Total number of tasks currently queued behind active per-key lanes.</summary>
    property PendingTaskCount: Integer read GetPendingTaskCount;
  end;

  /// <summary>Submits coroutine work to a TCommonThreadPool instance without modifying it.</summary>
  /// <remarks>The caller remains responsible for pool lifetime and never stops a shared pool here.</remarks>
  TCoroThreadPoolAdapter = class
  private
    FPool: TCommonThreadPool;
    FKind: Integer;
    FOwnerId: UIntPtr;
    FOrderedGate: TCoroOrderedGate;
    function EnsureOrderedGate: TCoroOrderedGate;
  public
    /// <summary>Binds an adapter to a thread pool and registered named task kind.</summary>
    constructor Create(APool: TCommonThreadPool; AKind: Integer; AOwnerId: UIntPtr = 0);
    /// <summary>Cancels any queued SubmitOrdered tasks not yet submitted to the pool and detaches.</summary>
    destructor Destroy; override;
    /// <summary>Registers a named task kind with explicit worker limit on the bound pool.</summary>
    procedure RegisterKind(const AName: string; AMaxWorkers: Integer;
      ARateCapacity: Int64 = 0; ARateRefillPerSec: Int64 = 0; ADefaultPriority: Byte = 0);
    /// <summary>Submits a work callback directly to the pool with CanRetry defaulting to False.</summary>
    /// <remarks>Unchanged existing behavior. Use SubmitOrdered when strict per-key FIFO is required.</remarks>
    function Submit(AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture;
      const AToken: TCoroWaitToken; AKey: UIntPtr; AWork: TCoroPoolWorkProc;
      AWorkCtx: Pointer = nil; AReleaseWorkCtx: TCoroPayloadRelease = nil;
      ACanRetry: Boolean = False): IThreadTask;
    /// <summary>Submits a work callback through a per-key FIFO queue so tasks on the same Key run strictly in order.</summary>
    /// <remarks>
    /// Distinct Keys still execute in parallel across available pool workers.
    /// Does not modify MWQ.ThreadPool. At most one task per Key is submitted to the pool at a time.
    /// </remarks>
    function SubmitOrdered(AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture;
      const AToken: TCoroWaitToken; AKey: UIntPtr; AWork: TCoroPoolWorkProc;
      AWorkCtx: Pointer = nil; AReleaseWorkCtx: TCoroPayloadRelease = nil;
      ACanRetry: Boolean = False): IThreadTask;
    /// <summary>Cancels all queued SubmitOrdered tasks not yet handed to the underlying pool.</summary>
    /// <returns>Number of queued tasks cancelled.</returns>
    function CancelQueuedOrdered: Integer;
    property Pool: TCommonThreadPool read FPool;
    property Kind: Integer read FKind;
    property OwnerId: UIntPtr read FOwnerId;
  end;

implementation

{ TCoroOrderedGate }

constructor TCoroOrderedGate.Create(APool: TCommonThreadPool);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FRefCount := 1;
  FPool := APool;
  FStopped := False;
  FLaneCount := 0;
  FFreeHead := -1;
end;

destructor TCoroOrderedGate.Destroy;
begin
  StopAndCancelQueued;
  FLock.Free;
  inherited Destroy;
end;

function TCoroOrderedGate.AddRef: Integer;
begin
  Result := TInterlocked.Increment(FRefCount);
end;

function TCoroOrderedGate.Release: Integer;
begin
  Result := TInterlocked.Decrement(FRefCount);
  if Result = 0 then
    Free;
end;

function TCoroOrderedGate.FindLaneLocked(AKey: UIntPtr): Integer;
var
  I: Integer;
begin
  for I := 0 to FLaneCount - 1 do
  begin
    if FLanes[I].Active and (FLanes[I].Key = AKey) then
      Exit(I);
  end;
  Result := -1;
end;

function TCoroOrderedGate.AcquireLaneLocked(AKey: UIntPtr): Integer;
var
  LOldLen, LNewLen, I: Integer;
begin
  if FFreeHead >= 0 then
  begin
    Result := FFreeHead;
    FFreeHead := FLanes[Result].NextFree;
  end
  else
  begin
    LOldLen := Length(FLanes);
    if FLaneCount >= LOldLen then
    begin
      if LOldLen = 0 then
        LNewLen := 8
      else
        LNewLen := LOldLen * 2;
      SetLength(FLanes, LNewLen);
      for I := LOldLen to LNewLen - 1 do
      begin
        FLanes[I].Active := False;
        FLanes[I].InFlight := False;
        FLanes[I].Key := 0;
        FLanes[I].Head := 0;
        FLanes[I].Count := 0;
        FLanes[I].NextFree := -1;
      end;
    end;
    Result := FLaneCount;
    Inc(FLaneCount);
  end;

  FLanes[Result].Active := True;
  FLanes[Result].InFlight := False;
  FLanes[Result].Key := AKey;
  FLanes[Result].Head := 0;
  FLanes[Result].Count := 0;
  FLanes[Result].NextFree := -1;
end;

procedure TCoroOrderedGate.RecycleLaneLocked(ALaneIndex: Integer);
begin
  FLanes[ALaneIndex].Active := False;
  FLanes[ALaneIndex].InFlight := False;
  FLanes[ALaneIndex].Key := 0;
  FLanes[ALaneIndex].Head := 0;
  FLanes[ALaneIndex].Count := 0;
  FLanes[ALaneIndex].NextFree := FFreeHead;
  FFreeHead := ALaneIndex;
end;

procedure TCoroOrderedGate.PushLaneLocked(ALaneIndex: Integer; const ATask: IThreadTask);
var
  LOldCap, LNewCap, I, LTail: Integer;
  LNewBuf: TTaskArray;
begin
  LOldCap := Length(FLanes[ALaneIndex].Queue);
  if FLanes[ALaneIndex].Count >= LOldCap then
  begin
    if LOldCap = 0 then
      LNewCap := 8
    else
      LNewCap := LOldCap * 2;
    SetLength(LNewBuf, LNewCap);
    for I := 0 to FLanes[ALaneIndex].Count - 1 do
      LNewBuf[I] := FLanes[ALaneIndex].Queue[(FLanes[ALaneIndex].Head + I) mod LOldCap];
    FLanes[ALaneIndex].Queue := LNewBuf;
    FLanes[ALaneIndex].Head := 0;
    LOldCap := LNewCap;
  end;

  LTail := (FLanes[ALaneIndex].Head + FLanes[ALaneIndex].Count) mod LOldCap;
  FLanes[ALaneIndex].Queue[LTail] := ATask;
  Inc(FLanes[ALaneIndex].Count);
end;

function TCoroOrderedGate.PopLaneLocked(ALaneIndex: Integer; out ATask: IThreadTask): Boolean;
var
  LCap: Integer;
begin
  if FLanes[ALaneIndex].Count = 0 then
  begin
    ATask := nil;
    Exit(False);
  end;

  LCap := Length(FLanes[ALaneIndex].Queue);
  ATask := FLanes[ALaneIndex].Queue[FLanes[ALaneIndex].Head];
  FLanes[ALaneIndex].Queue[FLanes[ALaneIndex].Head] := nil;
  FLanes[ALaneIndex].Head := (FLanes[ALaneIndex].Head + 1) mod LCap;
  Dec(FLanes[ALaneIndex].Count);
  Result := True;
end;

procedure TCoroOrderedGate.Submit(AKey: UIntPtr; const ATask: IThreadTask);
var
  LLaneIndex: Integer;
  LPool: TCommonThreadPool;
  LRunNow, LRejected: Boolean;
begin
  LRunNow := False;
  LPool := nil;

  FLock.Enter;
  try
    LRejected := FStopped or (FPool = nil);
    if LRejected then
      Exit;

    LLaneIndex := FindLaneLocked(AKey);
    if LLaneIndex < 0 then
      LLaneIndex := AcquireLaneLocked(AKey);

    if not FLanes[LLaneIndex].InFlight then
    begin
      FLanes[LLaneIndex].InFlight := True;
      LPool := FPool;
      LRunNow := True;
    end
    else
      PushLaneLocked(LLaneIndex, ATask);
  finally
    FLock.Leave;
  end;

  // Enqueue or abort strictly outside the lock.
  if LRunNow then
    LPool.Enqueue(ATask)
  else if LRejected and (ATask <> nil) then
  begin
    if (ATask as TObject) is TCoroPoolTask then
      TCoroPoolTask(ATask as TObject).AbortBeforeRun
    else
      ATask.Cancel;
  end;
end;

procedure TCoroOrderedGate.OnTaskFinished(AKey: UIntPtr);
var
  LLaneIndex: Integer;
  LNextTask: IThreadTask;
  LPool: TCommonThreadPool;
begin
  LNextTask := nil;
  LPool := nil;

  FLock.Enter;
  try
    LLaneIndex := FindLaneLocked(AKey);
    if LLaneIndex < 0 then
      Exit;

    if (not FStopped) and (FPool <> nil) and PopLaneLocked(LLaneIndex, LNextTask) then
    begin
      // Keep InFlight=True while handing off the next task on this key.
      LPool := FPool;
    end
    else
    begin
      // Recycle idle lane immediately (if stopped, StopAndCancelQueued drains remaining items).
      if FLanes[LLaneIndex].Count = 0 then
        RecycleLaneLocked(LLaneIndex)
      else
        FLanes[LLaneIndex].InFlight := False;
    end;
  finally
    FLock.Leave;
  end;

  if (LNextTask <> nil) and (LPool <> nil) then
    LPool.Enqueue(LNextTask);
end;

function TCoroOrderedGate.StopAndCancelQueued: Integer;
const
  STACK_CAP = 16;
var
  LStackBuf: array[0..STACK_CAP - 1] of IThreadTask;
  LHeapBuf: TTaskArray;
  LCount, I, J, LTotal: Integer;
  LTask: IThreadTask;
begin
  LCount := 0;
  LHeapBuf := nil;

  FLock.Enter;
  try
    FStopped := True;
    FPool := nil;
    LTotal := 0;
    for I := 0 to FLaneCount - 1 do
      if FLanes[I].Active then
        Inc(LTotal, FLanes[I].Count);

    if LTotal > STACK_CAP then
      SetLength(LHeapBuf, LTotal - STACK_CAP);

    for I := 0 to FLaneCount - 1 do
    begin
      if not FLanes[I].Active then
        Continue;
      while PopLaneLocked(I, LTask) do
      begin
        if LCount < STACK_CAP then
          LStackBuf[LCount] := LTask
        else
          LHeapBuf[LCount - STACK_CAP] := LTask;
        LTask := nil;
        Inc(LCount);
      end;
      if not FLanes[I].InFlight then
        RecycleLaneLocked(I);
    end;
  finally
    FLock.Leave;
  end;

  // Notify and release strictly outside the lock even if caller kept an IThreadTask reference.
  for J := 0 to LCount - 1 do
  begin
    if J < STACK_CAP then
    begin
      if (LStackBuf[J] as TObject) is TCoroPoolTask then
        TCoroPoolTask(LStackBuf[J] as TObject).AbortBeforeRun
      else
        LStackBuf[J].Cancel;
      LStackBuf[J] := nil;
    end
    else
    begin
      if (LHeapBuf[J - STACK_CAP] as TObject) is TCoroPoolTask then
        TCoroPoolTask(LHeapBuf[J - STACK_CAP] as TObject).AbortBeforeRun
      else
        LHeapBuf[J - STACK_CAP].Cancel;
      LHeapBuf[J - STACK_CAP] := nil;
    end;
  end;

  Result := LCount;
end;

function TCoroOrderedGate.GetPendingTaskCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  FLock.Enter;
  try
    for I := 0 to FLaneCount - 1 do
      if FLanes[I].Active then
        Inc(Result, FLanes[I].Count);
  finally
    FLock.Leave;
  end;
end;

{ TCoroPoolTask }

constructor TCoroPoolTask.Create(AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture;
  const AToken: TCoroWaitToken; AKind: Integer; AKey, AOwner: UIntPtr;
  AWork: TCoroPoolWorkProc; AWorkCtx: Pointer; AReleaseWorkCtx: TCoroPayloadRelease;
  APriority: Byte; ADeadlineTick: UInt64; ACanRetry: Boolean; AContextObj: TObject;
  AOrderedGate: TCoroOrderedGate);
begin
  inherited Create;
  FEndpoint := AEndpoint;
  if FEndpoint <> nil then
    FEndpoint.AddRef;
  FFuture := AFuture;
  if FFuture <> nil then
    FFuture.AddRef;
  FToken := AToken;
  FKind := AKind;
  FKey := AKey;
  FOwner := AOwner;
  FWork := AWork;
  FWorkCtx := AWorkCtx;
  FReleaseWorkCtx := AReleaseWorkCtx;
  FPriority := APriority;
  FDeadlineTick := ADeadlineTick;
  FCanRetry := ACanRetry;
  FContextObj := AContextObj;
  FOrderedGate := AOrderedGate;
  if FOrderedGate <> nil then
    FOrderedGate.AddRef;
  FCancelled := 0;
  FDone := 0;
  FNotified := 0;
end;

destructor TCoroPoolTask.Destroy;
var
  LError: TCoroErrorSnapshot;
begin
  // Independent fallback for tasks dropped or purged before Run executed.
  if FNotified = 0 then
  begin
    ClearErrorSnapshot(LError);
    NotifyOnce(fsCancelled, nil, nil, LError, wrCancelled);
  end;
  ReleasePayloadOnce(FWorkCtx, FReleaseWorkCtx);
  if FOrderedGate <> nil then
  begin
    FOrderedGate.Release;
    FOrderedGate := nil;
  end;
  if FFuture <> nil then
  begin
    FFuture.Release;
    FFuture := nil;
  end;
  if FEndpoint <> nil then
  begin
    FEndpoint.Release;
    FEndpoint := nil;
  end;
  inherited Destroy;
end;

procedure TCoroPoolTask.NotifyOnce(AStatus: TCoroFutureStatus; APayload: Pointer;
  ARelease: TCoroPayloadRelease; const AError: TCoroErrorSnapshot;
  AWaitResult: TCoroWaitResult);
var
  LPayload: Pointer;
  LRelease: TCoroPayloadRelease;
begin
  LPayload := APayload;
  LRelease := ARelease;
  if TInterlocked.CompareExchange(FNotified, 1, 0) <> 0 then
  begin
    ReleasePayloadOnce(LPayload, LRelease);
    Exit;
  end;

  try
    if FFuture <> nil then
    begin
      case AStatus of
        fsSucceeded:
          FFuture.TrySetSucceeded(LPayload, LRelease);
        fsFailed:
          begin
            ReleasePayloadOnce(LPayload, LRelease);
            FFuture.TrySetFailed(AError);
          end;
      else
        ReleasePayloadOnce(LPayload, LRelease);
        FFuture.TrySetCancelled;
      end;
    end
    else
      ReleasePayloadOnce(LPayload, LRelease);

    // Only post to inbox; never enter the scheduler or acquire pool locks here.
    if FEndpoint <> nil then
      FEndpoint.PostWake(FToken, AWaitResult);
  finally
    // Release the per-key FIFO lane after settling and posting completion.
    if FOrderedGate <> nil then
      FOrderedGate.OnTaskFinished(FKey);
  end;
end;

function TCoroPoolTask.Key: UIntPtr;
begin
  Result := FKey;
end;

function TCoroPoolTask.Owner: UIntPtr;
begin
  Result := FOwner;
end;

function TCoroPoolTask.Kind: Integer;
begin
  Result := FKind;
end;

function TCoroPoolTask.Priority: Byte;
begin
  Result := FPriority;
end;

function TCoroPoolTask.DeadlineTick: UInt64;
begin
  Result := FDeadlineTick;
end;

procedure TCoroPoolTask.Run;
var
  LPayload: Pointer;
  LRelease: TCoroPayloadRelease;
  LError: TCoroErrorSnapshot;
begin
  LPayload := nil;
  LRelease := nil;
  ClearErrorSnapshot(LError);

  if IsCancelled then
  begin
    TInterlocked.Exchange(FDone, 1);
    NotifyOnce(fsCancelled, nil, nil, LError, wrCancelled);
    Exit;
  end;

  try
    if Assigned(FWork) then
      FWork(FWorkCtx, LPayload, LRelease);
    TInterlocked.Exchange(FDone, 1);
    NotifyOnce(fsSucceeded, LPayload, LRelease, LError, wrCompleted);
  except
    on E: Exception do
    begin
      ReleasePayloadOnce(LPayload, LRelease);
      LError := CaptureErrorSnapshot(E);
      TInterlocked.Exchange(FDone, 1);
      NotifyOnce(fsFailed, nil, nil, LError, wrCompleted);
    end;
  end;
end;

function TCoroPoolTask.TaskDone: Boolean;
begin
  Result := TInterlocked.CompareExchange(FDone, 0, 0) <> 0;
end;

function TCoroPoolTask.CanRetry: Boolean;
begin
  Result := FCanRetry;
end;

procedure TCoroPoolTask.Cancel;
begin
  TInterlocked.Exchange(FCancelled, 1);
end;

function TCoroPoolTask.IsCancelled: Boolean;
begin
  Result := TInterlocked.CompareExchange(FCancelled, 0, 0) <> 0;
end;

procedure TCoroPoolTask.Cleanup;
begin
  ReleasePayloadOnce(FWorkCtx, FReleaseWorkCtx);
end;

function TCoroPoolTask.Context: TObject;
begin
  Result := FContextObj;
end;

procedure TCoroPoolTask.AbortBeforeRun;
var
  LError: TCoroErrorSnapshot;
begin
  TInterlocked.Exchange(FCancelled, 1);
  TInterlocked.Exchange(FDone, 1);
  ClearErrorSnapshot(LError);
  NotifyOnce(fsCancelled, nil, nil, LError, wrCancelled);
  ReleasePayloadOnce(FWorkCtx, FReleaseWorkCtx);
end;

{ TCoroThreadPoolAdapter }

constructor TCoroThreadPoolAdapter.Create(APool: TCommonThreadPool; AKind: Integer;
  AOwnerId: UIntPtr);
begin
  inherited Create;
  if APool = nil then
    raise EArgumentNilException.Create('ThreadPool instance cannot be nil.');
  FPool := APool;
  FKind := AKind;
  FOwnerId := AOwnerId;
  FOrderedGate := nil;
end;

destructor TCoroThreadPoolAdapter.Destroy;
begin
  if FOrderedGate <> nil then
  begin
    FOrderedGate.StopAndCancelQueued;
    FOrderedGate.Release;
    FOrderedGate := nil;
  end;
  inherited Destroy;
end;

function TCoroThreadPoolAdapter.EnsureOrderedGate: TCoroOrderedGate;
begin
  if FOrderedGate = nil then
    FOrderedGate := TCoroOrderedGate.Create(FPool);
  Result := FOrderedGate;
end;

procedure TCoroThreadPoolAdapter.RegisterKind(const AName: string; AMaxWorkers: Integer;
  ARateCapacity, ARateRefillPerSec: Int64; ADefaultPriority: Byte);
begin
  FPool.RegisterKind(FKind, AName, AMaxWorkers, ARateCapacity, ARateRefillPerSec, ADefaultPriority);
end;

function TCoroThreadPoolAdapter.Submit(AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture;
  const AToken: TCoroWaitToken; AKey: UIntPtr; AWork: TCoroPoolWorkProc;
  AWorkCtx: Pointer; AReleaseWorkCtx: TCoroPayloadRelease; ACanRetry: Boolean): IThreadTask;
begin
  Result := TCoroPoolTask.Create(AEndpoint, AFuture, AToken, FKind, AKey, FOwnerId,
    AWork, AWorkCtx, AReleaseWorkCtx, 0, 0, ACanRetry, nil, nil);
  FPool.Enqueue(Result);
end;

function TCoroThreadPoolAdapter.SubmitOrdered(AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture;
  const AToken: TCoroWaitToken; AKey: UIntPtr; AWork: TCoroPoolWorkProc;
  AWorkCtx: Pointer; AReleaseWorkCtx: TCoroPayloadRelease; ACanRetry: Boolean): IThreadTask;
var
  LGate: TCoroOrderedGate;
begin
  LGate := EnsureOrderedGate;
  Result := TCoroPoolTask.Create(AEndpoint, AFuture, AToken, FKind, AKey, FOwnerId,
    AWork, AWorkCtx, AReleaseWorkCtx, 0, 0, ACanRetry, nil, LGate);
  LGate.Submit(AKey, Result);
end;

function TCoroThreadPoolAdapter.CancelQueuedOrdered: Integer;
begin
  if FOrderedGate = nil then
    Exit(0);
  Result := FOrderedGate.StopAndCancelQueued;
end;

end.
