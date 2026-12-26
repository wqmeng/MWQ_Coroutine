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
      AContextObj: TObject = nil);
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
  end;

  /// <summary>Submits coroutine work to a TCommonThreadPool instance without modifying it.</summary>
  /// <remarks>The caller remains responsible for pool lifetime and never stops a shared pool here.</remarks>
  TCoroThreadPoolAdapter = class
  private
    FPool: TCommonThreadPool;
    FKind: Integer;
    FOwnerId: UIntPtr;
  public
    /// <summary>Binds an adapter to a thread pool and registered named task kind.</summary>
    constructor Create(APool: TCommonThreadPool; AKind: Integer; AOwnerId: UIntPtr = 0);
    /// <summary>Registers a named task kind with explicit worker limit on the bound pool.</summary>
    procedure RegisterKind(const AName: string; AMaxWorkers: Integer;
      ARateCapacity: Int64 = 0; ARateRefillPerSec: Int64 = 0; ADefaultPriority: Byte = 0);
    /// <summary>Submits a work callback for a coroutine wait token with CanRetry defaulting to False.</summary>
    function Submit(AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture;
      const AToken: TCoroWaitToken; AKey: UIntPtr; AWork: TCoroPoolWorkProc;
      AWorkCtx: Pointer = nil; AReleaseWorkCtx: TCoroPayloadRelease = nil;
      ACanRetry: Boolean = False): IThreadTask;
    property Pool: TCommonThreadPool read FPool;
    property Kind: Integer read FKind;
    property OwnerId: UIntPtr read FOwnerId;
  end;

implementation

{ TCoroPoolTask }

constructor TCoroPoolTask.Create(AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture;
  const AToken: TCoroWaitToken; AKind: Integer; AKey, AOwner: UIntPtr;
  AWork: TCoroPoolWorkProc; AWorkCtx: Pointer; AReleaseWorkCtx: TCoroPayloadRelease;
  APriority: Byte; ADeadlineTick: UInt64; ACanRetry: Boolean; AContextObj: TObject);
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
    AWork, AWorkCtx, AReleaseWorkCtx, 0, 0, ACanRetry, nil);
  FPool.Enqueue(Result);
end;

end.
