unit MWQ.Coroutine.Request;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SyncObjs,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Inbox,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Stats;

type
  /// <summary>Generation-checked identifier for an in-flight external request.</summary>
  TCoroRequestId = UInt64;

  /// <summary>Lifecycle state of a registered external or I/O request.</summary>
  TCoroRequestState = (rsAccepted, rsSucceeded, rsFailed, rsCancelled, rsRejected);

  /// <summary>Thread-safe posting endpoint decoupled from scheduler lifetime.</summary>
  /// <remarks>
  /// Workers hold a reference via AddRef/Release. After the scheduler calls Detach during
  /// shutdown, late PostWake/PostCancel calls safely return False and release payloads once
  /// without touching freed scheduler memory.
  /// </remarks>
  TCoroPostEndpoint = class
  private
    FLock: TCriticalSection;
    FRefCount: Integer;
    FScheduler: TCoroScheduler;
    FAccepting: Boolean;
    FActive: Boolean;
    function GetIsActive: Boolean;
    function GetIsAccepting: Boolean;
  public
    /// <summary>Creates a posting endpoint bound to AScheduler with initial RefCount 1.</summary>
    /// <param name="AScheduler">Owning scheduler that calls Detach before destruction.</param>
    constructor Create(AScheduler: TCoroScheduler);
    /// <summary>Destroys the endpoint synchronization primitive.</summary>
    destructor Destroy; override;
    /// <summary>Increments the reference count thread-safely.</summary>
    function AddRef: Integer;
    /// <summary>Decrements the reference count and frees the endpoint when it reaches zero.</summary>
    function Release: Integer;
    /// <summary>Stops accepting new submissions while keeping completion delivery active.</summary>
    procedure StopAccepting;
    /// <summary>Detaches from the scheduler during shutdown so future posts safely drop payloads.</summary>
    procedure Detach;
    /// <summary>Posts a wake event if the endpoint is still attached to a live scheduler.</summary>
    /// <param name="AToken">Target wait token.</param>
    /// <param name="AResult">Wait outcome reported if token is still current.</param>
    /// <param name="APayload">Optional opaque payload pointer.</param>
    /// <param name="AReleasePayload">Optional single-shot release callback.</param>
    /// <returns>True when enqueued; False if detached (payload released once outside lock).</returns>
    function PostWake(const AToken: TCoroWaitToken; AResult: TCoroWaitResult;
      APayload: Pointer = nil; AReleasePayload: TCoroPayloadRelease = nil): Boolean;
    /// <summary>Posts a cancel request if the endpoint is still attached to a live scheduler.</summary>
    function PostCancel(const AHandle: TCoroHandle): Boolean;
    /// <summary>True while attached to a live scheduler.</summary>
    property IsActive: Boolean read GetIsActive;
    /// <summary>True while accepting new external submissions.</summary>
    property IsAccepting: Boolean read GetIsAccepting;
  end;

  /// <summary>Pre-allocated tracking table for in-flight async/external requests.</summary>
  /// <remarks>
  /// Uses a slot array with an intrusive free-list and generation-encoded request IDs so steady-state
  /// request tracking performs zero per-request heap allocation. Owner-thread only.
  /// </remarks>
  TCoroRequestTable = class
  private
    type
      TRequestSlot = record
        Active: Boolean;
        Generation: Cardinal;
        State: TCoroRequestState;
        Epoch: Cardinal;
        Token: TCoroWaitToken;
        Future: TCoroFuture;
        ContextPtr: Pointer;
        ReleaseContext: TCoroPayloadRelease;
        NextFree: Integer;
      end;
      TRequestSlotArray = array of TRequestSlot;
      TRevokedEntry = record
        Future: TCoroFuture;
        ContextPtr: Pointer;
        ReleaseContext: TCoroPayloadRelease;
      end;
      TRevokedArray = array of TRevokedEntry;
  private
    FSlots: TRequestSlotArray;
    FSlotCount: Integer;
    FInFlightCount: Integer;
    FFreeHead: Integer;
    FRejectedCount: Int64;
    FCancelledCount: Int64;
    FLateCompletionCount: Int64;
    FDuplicateCompletionCount: Int64;
    FCurrentEpoch: Cardinal;
    class function MakeRequestId(ASlotIndex: Integer; AGeneration: Cardinal): TCoroRequestId;
    class procedure SplitRequestId(ARequestId: TCoroRequestId; out ASlotIndex: Integer;
      out AGeneration: Cardinal);
    function AcquireSlot(out ASlotIndex: Integer): Cardinal;
    procedure RecycleSlot(ASlotIndex: Integer);
    function ResolveSlot(ARequestId: TCoroRequestId; out ASlotIndex: Integer): Boolean;
  public
    /// <summary>Creates a request table with optional pre-allocated slot capacity.</summary>
    /// <param name="AInitialCapacity">Initial slot count reserved upfront.</param>
    constructor Create(AInitialCapacity: Integer = 32);
    /// <summary>Revokes any remaining in-flight entries and frees backing memory.</summary>
    destructor Destroy; override;
    /// <summary>Pre-allocates at least AMinCapacity request slots.</summary>
    procedure Reserve(AMinCapacity: Integer);
    /// <summary>Increments the connection/session epoch so older responses are treated as stale.</summary>
    /// <returns>The new nonzero epoch value.</returns>
    function AdvanceEpoch: Cardinal;
    /// <summary>Registers a pending external request before submitting it to an executor.</summary>
    /// <param name="AToken">Associated coroutine wait token.</param>
    /// <param name="AFuture">Future settled when this request finishes (AddRef'd by table).</param>
    /// <param name="AContextPtr">Optional worker context kept alive until finalization.</param>
    /// <param name="AReleaseContext">Optional single-shot release callback for AContextPtr.</param>
    /// <returns>Generation-checked nonzero request identifier.</returns>
    function RegisterRequest(const AToken: TCoroWaitToken; AFuture: TCoroFuture;
      AContextPtr: Pointer = nil; AReleaseContext: TCoroPayloadRelease = nil): TCoroRequestId;
    /// <summary>Records a submission rejection, settles the future as failed, and releases context once.</summary>
    /// <param name="ARequestId">Identifier returned by RegisterRequest.</param>
    /// <param name="AError">Error snapshot describing why submission was rejected.</param>
    /// <returns>True when the request was pending and transitioned to rsRejected.</returns>
    function RejectRequest(ARequestId: TCoroRequestId;
      const AError: TCoroErrorSnapshot): Boolean;
    /// <summary>Completes an accepted request exactly once with epoch validation.</summary>
    /// <param name="ARequestId">Identifier returned by RegisterRequest.</param>
    /// <param name="AEpoch">Connection/session epoch captured when the request was submitted.</param>
    /// <param name="AStatus">Terminal operation outcome (fsSucceeded, fsFailed, or fsCancelled).</param>
    /// <param name="APayload">Optional result payload (released once if ignored or duplicate).</param>
    /// <param name="AReleasePayload">Optional single-shot release callback for APayload.</param>
    /// <returns>True when this call settled the request; False if stale, duplicate, or wrong epoch.</returns>
    function CompleteRequest(ARequestId: TCoroRequestId; AEpoch: Cardinal;
      AStatus: TCoroFutureStatus; APayload: Pointer = nil;
      AReleasePayload: TCoroPayloadRelease = nil): Boolean;
    /// <summary>Completes an accepted request as failed with a detached error snapshot.</summary>
    /// <param name="ARequestId">Identifier returned by RegisterRequest.</param>
    /// <param name="AEpoch">Connection/session epoch captured when the request was submitted.</param>
    /// <param name="AError">Immutable error snapshot copied before leaving an except block.</param>
    /// <returns>True when this call settled the request.</returns>
    function FailRequest(ARequestId: TCoroRequestId; AEpoch: Cardinal;
      const AError: TCoroErrorSnapshot): Boolean;
    /// <summary>Marks a pending request as cancelled and releases its context after detaching.</summary>
    /// <param name="ARequestId">Identifier returned by RegisterRequest.</param>
    /// <returns>True when the request was pending and transitioned to rsCancelled.</returns>
    function CancelRequest(ARequestId: TCoroRequestId): Boolean;
    /// <summary>Marks a request as late completion after timeout/cancellation without reviving waiters.</summary>
    procedure RecordLateCompletion;
    /// <summary>Cancels and releases all remaining unstarted/in-flight requests during shutdown.</summary>
    /// <returns>Number of pending requests finalized.</returns>
    function FinalizeUnstarted: Integer;
    /// <summary>Copies request counters into an existing statistics snapshot.</summary>
    procedure FillStats(var AStats: TCoroStatsSnapshot);
    /// <summary>Current session/connection epoch.</summary>
    property CurrentEpoch: Cardinal read FCurrentEpoch;
    /// <summary>Number of currently active in-flight requests.</summary>
    property InFlightCount: Integer read FInFlightCount;
    /// <summary>Total rejected submissions.</summary>
    property RejectedCount: Int64 read FRejectedCount;
    /// <summary>Total cancelled or shutdown-revoked requests.</summary>
    property CancelledCount: Int64 read FCancelledCount;
    /// <summary>Total stale or epoch-mismatched completions ignored.</summary>
    property LateCompletionCount: Int64 read FLateCompletionCount;
    /// <summary>Total duplicate completions ignored.</summary>
    property DuplicateCompletionCount: Int64 read FDuplicateCompletionCount;
  end;

const
  /// <summary>Sentinel request ID representing no registered request.</summary>
  CORO_INVALID_REQUEST_ID: TCoroRequestId = 0;

implementation

uses
  SysUtils;

function AtomicIncInt(var ATarget: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedIncrement(ATarget);
  {$ELSE}
  Result := TInterlocked.Increment(ATarget);
  {$ENDIF}
end;

function AtomicDecInt(var ATarget: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedDecrement(ATarget);
  {$ELSE}
  Result := TInterlocked.Decrement(ATarget);
  {$ENDIF}
end;

{ TCoroPostEndpoint }

constructor TCoroPostEndpoint.Create(AScheduler: TCoroScheduler);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FRefCount := 1;
  FScheduler := AScheduler;
  FAccepting := AScheduler <> nil;
  FActive := AScheduler <> nil;
end;

destructor TCoroPostEndpoint.Destroy;
begin
  FLock.Free;
  inherited Destroy;
end;

function TCoroPostEndpoint.AddRef: Integer;
begin
  Result := AtomicIncInt(FRefCount);
end;

function TCoroPostEndpoint.Release: Integer;
begin
  Result := AtomicDecInt(FRefCount);
  if Result = 0 then
    Free;
end;

procedure TCoroPostEndpoint.StopAccepting;
begin
  FLock.Enter;
  try
    FAccepting := False;
  finally
    FLock.Leave;
  end;
end;

procedure TCoroPostEndpoint.Detach;
begin
  FLock.Enter;
  try
    FAccepting := False;
    FActive := False;
    FScheduler := nil;
  finally
    FLock.Leave;
  end;
end;

function TCoroPostEndpoint.PostWake(const AToken: TCoroWaitToken; AResult: TCoroWaitResult;
  APayload: Pointer; AReleasePayload: TCoroPayloadRelease): Boolean;
var
  LSched: TCoroScheduler;
  LPayload: Pointer;
  LRelease: TCoroPayloadRelease;
begin
  LPayload := APayload;
  LRelease := AReleasePayload;
  Result := False;
  LSched := nil;

  FLock.Enter;
  try
    if FActive and (FScheduler <> nil) then
      LSched := FScheduler;
  finally
    FLock.Leave;
  end;

  if LSched <> nil then
    Result := LSched.PostWake(AToken, AResult, LPayload, LRelease)
  else
    ReleasePayloadOnce(LPayload, LRelease);
end;

function TCoroPostEndpoint.PostCancel(const AHandle: TCoroHandle): Boolean;
var
  LSched: TCoroScheduler;
begin
  Result := False;
  LSched := nil;

  FLock.Enter;
  try
    if FActive and (FScheduler <> nil) then
      LSched := FScheduler;
  finally
    FLock.Leave;
  end;

  if LSched <> nil then
    Result := LSched.PostCancel(AHandle);
end;

function TCoroPostEndpoint.GetIsActive: Boolean;
begin
  FLock.Enter;
  try
    Result := FActive;
  finally
    FLock.Leave;
  end;
end;

function TCoroPostEndpoint.GetIsAccepting: Boolean;
begin
  FLock.Enter;
  try
    Result := FAccepting;
  finally
    FLock.Leave;
  end;
end;

{ TCoroRequestTable }

constructor TCoroRequestTable.Create(AInitialCapacity: Integer);
begin
  inherited Create;
  FFreeHead := -1;
  FSlotCount := 0;
  FInFlightCount := 0;
  FCurrentEpoch := 1;
  if AInitialCapacity > 0 then
    Reserve(AInitialCapacity);
end;

destructor TCoroRequestTable.Destroy;
begin
  FinalizeUnstarted;
  inherited Destroy;
end;

class function TCoroRequestTable.MakeRequestId(ASlotIndex: Integer;
  AGeneration: Cardinal): TCoroRequestId;
begin
  Result := (UInt64(AGeneration) shl 32) or UInt64(Cardinal(ASlotIndex));
end;

class procedure TCoroRequestTable.SplitRequestId(ARequestId: TCoroRequestId;
  out ASlotIndex: Integer; out AGeneration: Cardinal);
begin
  ASlotIndex := Integer(ARequestId and UInt64($FFFFFFFF));
  AGeneration := Cardinal(ARequestId shr 32);
end;

procedure TCoroRequestTable.Reserve(AMinCapacity: Integer);
var
  LOldLen, I: Integer;
begin
  LOldLen := Length(FSlots);
  if AMinCapacity <= LOldLen then
    Exit;
  SetLength(FSlots, AMinCapacity);
  for I := LOldLen to AMinCapacity - 1 do
  begin
    FSlots[I].Active := False;
    FSlots[I].Generation := 1;
    FSlots[I].State := rsAccepted;
    FSlots[I].Epoch := 0;
    FSlots[I].Token := CORO_INVALID_TOKEN;
    FSlots[I].Future := nil;
    FSlots[I].ContextPtr := nil;
    FSlots[I].ReleaseContext := nil;
    FSlots[I].NextFree := -1;
  end;
end;

function TCoroRequestTable.AdvanceEpoch: Cardinal;
begin
  Inc(FCurrentEpoch);
  if FCurrentEpoch = 0 then
    FCurrentEpoch := 1;
  Result := FCurrentEpoch;
end;

function TCoroRequestTable.AcquireSlot(out ASlotIndex: Integer): Cardinal;
var
  LOldLen, LNewLen: Integer;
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
    Reserve(LNewLen);
  end;

  ASlotIndex := FSlotCount;
  Inc(FSlotCount);
  Result := FSlots[ASlotIndex].Generation;
end;

procedure TCoroRequestTable.RecycleSlot(ASlotIndex: Integer);
begin
  FSlots[ASlotIndex].Active := False;
  FSlots[ASlotIndex].Future := nil;
  FSlots[ASlotIndex].ContextPtr := nil;
  FSlots[ASlotIndex].ReleaseContext := nil;
  FSlots[ASlotIndex].Token := CORO_INVALID_TOKEN;
  Dec(FInFlightCount);

  if FSlots[ASlotIndex].Generation = High(Cardinal) then
    FSlots[ASlotIndex].NextFree := -1
  else
  begin
    Inc(FSlots[ASlotIndex].Generation);
    FSlots[ASlotIndex].NextFree := FFreeHead;
    FFreeHead := ASlotIndex;
  end;
end;

function TCoroRequestTable.ResolveSlot(ARequestId: TCoroRequestId;
  out ASlotIndex: Integer): Boolean;
var
  LGen: Cardinal;
begin
  Result := False;
  ASlotIndex := -1;
  if ARequestId = CORO_INVALID_REQUEST_ID then
    Exit;
  SplitRequestId(ARequestId, ASlotIndex, LGen);
  if (LGen = 0) or (ASlotIndex < 0) or (ASlotIndex >= FSlotCount) then
    Exit;
  if (not FSlots[ASlotIndex].Active) or (FSlots[ASlotIndex].Generation <> LGen) then
    Exit;
  Result := True;
end;

function TCoroRequestTable.RegisterRequest(const AToken: TCoroWaitToken;
  AFuture: TCoroFuture; AContextPtr: Pointer;
  AReleaseContext: TCoroPayloadRelease): TCoroRequestId;
var
  LSlotIndex: Integer;
  LGen: Cardinal;
begin
  LGen := AcquireSlot(LSlotIndex);
  Result := MakeRequestId(LSlotIndex, LGen);

  FSlots[LSlotIndex].Active := True;
  FSlots[LSlotIndex].State := rsAccepted;
  FSlots[LSlotIndex].Epoch := FCurrentEpoch;
  FSlots[LSlotIndex].Token := AToken;
  FSlots[LSlotIndex].Future := AFuture;
  if AFuture <> nil then
    AFuture.AddRef;
  FSlots[LSlotIndex].ContextPtr := AContextPtr;
  FSlots[LSlotIndex].ReleaseContext := AReleaseContext;
  Inc(FInFlightCount);
end;

function TCoroRequestTable.RejectRequest(ARequestId: TCoroRequestId;
  const AError: TCoroErrorSnapshot): Boolean;
var
  LSlotIndex: Integer;
  LFuture: TCoroFuture;
  LCtxPtr: Pointer;
  LRelCtx: TCoroPayloadRelease;
begin
  Result := False;
  if not ResolveSlot(ARequestId, LSlotIndex) then
    Exit;

  FSlots[LSlotIndex].State := rsRejected;
  LFuture := FSlots[LSlotIndex].Future;
  LCtxPtr := FSlots[LSlotIndex].ContextPtr;
  LRelCtx := FSlots[LSlotIndex].ReleaseContext;
  RecycleSlot(LSlotIndex);
  Inc(FRejectedCount);

  if LFuture <> nil then
  begin
    LFuture.TrySetFailed(AError);
    LFuture.Release;
  end;
  ReleasePayloadOnce(LCtxPtr, LRelCtx);
  Result := True;
end;

function TCoroRequestTable.CompleteRequest(ARequestId: TCoroRequestId; AEpoch: Cardinal;
  AStatus: TCoroFutureStatus; APayload: Pointer;
  AReleasePayload: TCoroPayloadRelease): Boolean;
var
  LSlotIndex: Integer;
  LFuture: TCoroFuture;
  LCtxPtr: Pointer;
  LRelCtx: TCoroPayloadRelease;
  LPayload: Pointer;
  LRelPayload: TCoroPayloadRelease;
  LError: TCoroErrorSnapshot;
begin
  LPayload := APayload;
  LRelPayload := AReleasePayload;
  ClearErrorSnapshot(LError);
  Result := False;

  if not ResolveSlot(ARequestId, LSlotIndex) then
  begin
    Inc(FDuplicateCompletionCount);
    ReleasePayloadOnce(LPayload, LRelPayload);
    Exit;
  end;

  if (AEpoch <> FCurrentEpoch) or (AEpoch <> FSlots[LSlotIndex].Epoch) then
  begin
    Inc(FLateCompletionCount);
    ReleasePayloadOnce(LPayload, LRelPayload);
    Exit;
  end;

  LFuture := FSlots[LSlotIndex].Future;
  LCtxPtr := FSlots[LSlotIndex].ContextPtr;
  LRelCtx := FSlots[LSlotIndex].ReleaseContext;
  case AStatus of
    fsSucceeded: FSlots[LSlotIndex].State := rsSucceeded;
    fsFailed: FSlots[LSlotIndex].State := rsFailed;
  else
    FSlots[LSlotIndex].State := rsCancelled;
  end;
  RecycleSlot(LSlotIndex);

  if LFuture <> nil then
  begin
    case AStatus of
      fsSucceeded:
        LFuture.TrySetSucceeded(LPayload, LRelPayload);
      fsFailed:
        begin
          ReleasePayloadOnce(LPayload, LRelPayload);
          LFuture.TrySetFailed(LError);
        end;
    else
      ReleasePayloadOnce(LPayload, LRelPayload);
      LFuture.TrySetCancelled;
    end;
    LFuture.Release;
  end
  else
    ReleasePayloadOnce(LPayload, LRelPayload);

  ReleasePayloadOnce(LCtxPtr, LRelCtx);
  Result := True;
end;

function TCoroRequestTable.FailRequest(ARequestId: TCoroRequestId; AEpoch: Cardinal;
  const AError: TCoroErrorSnapshot): Boolean;
var
  LSlotIndex: Integer;
  LFuture: TCoroFuture;
  LCtxPtr: Pointer;
  LRelCtx: TCoroPayloadRelease;
begin
  Result := False;
  if not ResolveSlot(ARequestId, LSlotIndex) then
  begin
    Inc(FDuplicateCompletionCount);
    Exit;
  end;

  if (AEpoch <> FCurrentEpoch) or (AEpoch <> FSlots[LSlotIndex].Epoch) then
  begin
    Inc(FLateCompletionCount);
    Exit;
  end;

  FSlots[LSlotIndex].State := rsFailed;
  LFuture := FSlots[LSlotIndex].Future;
  LCtxPtr := FSlots[LSlotIndex].ContextPtr;
  LRelCtx := FSlots[LSlotIndex].ReleaseContext;
  RecycleSlot(LSlotIndex);

  if LFuture <> nil then
  begin
    LFuture.TrySetFailed(AError);
    LFuture.Release;
  end;
  ReleasePayloadOnce(LCtxPtr, LRelCtx);
  Result := True;
end;

function TCoroRequestTable.CancelRequest(ARequestId: TCoroRequestId): Boolean;
var
  LSlotIndex: Integer;
  LFuture: TCoroFuture;
  LCtxPtr: Pointer;
  LRelCtx: TCoroPayloadRelease;
begin
  Result := False;
  if not ResolveSlot(ARequestId, LSlotIndex) then
    Exit;

  FSlots[LSlotIndex].State := rsCancelled;
  LFuture := FSlots[LSlotIndex].Future;
  LCtxPtr := FSlots[LSlotIndex].ContextPtr;
  LRelCtx := FSlots[LSlotIndex].ReleaseContext;
  RecycleSlot(LSlotIndex);
  Inc(FCancelledCount);

  if LFuture <> nil then
  begin
    LFuture.TrySetCancelled;
    LFuture.Release;
  end;
  ReleasePayloadOnce(LCtxPtr, LRelCtx);
  Result := True;
end;

procedure TCoroRequestTable.RecordLateCompletion;
begin
  Inc(FLateCompletionCount);
end;

function TCoroRequestTable.FinalizeUnstarted: Integer;
const
  STACK_CAP = 16;
var
  I, LCount: Integer;
  LStackBuf: array[0..STACK_CAP - 1] of TRevokedEntry;
  LHeapBuf: TRevokedArray;
  LItem: TRevokedEntry;
begin
  LCount := 0;
  LHeapBuf := nil;

  for I := 0 to FSlotCount - 1 do
  begin
    if FSlots[I].Active then
    begin
      LItem.Future := FSlots[I].Future;
      LItem.ContextPtr := FSlots[I].ContextPtr;
      LItem.ReleaseContext := FSlots[I].ReleaseContext;
      if LCount < STACK_CAP then
        LStackBuf[LCount] := LItem
      else
      begin
        if LCount = STACK_CAP then
          SetLength(LHeapBuf, FInFlightCount);
        LHeapBuf[LCount - STACK_CAP] := LItem;
      end;
      Inc(LCount);
      FSlots[I].State := rsCancelled;
      RecycleSlot(I);
      Inc(FCancelledCount);
    end;
  end;

  for I := 0 to LCount - 1 do
  begin
    if I < STACK_CAP then
      LItem := LStackBuf[I]
    else
      LItem := LHeapBuf[I - STACK_CAP];
    if LItem.Future <> nil then
    begin
      LItem.Future.TrySetCancelled;
      LItem.Future.Release;
    end;
    ReleasePayloadOnce(LItem.ContextPtr, LItem.ReleaseContext);
  end;

  Result := LCount;
end;

procedure TCoroRequestTable.FillStats(var AStats: TCoroStatsSnapshot);
begin
  AStats.InFlightRequests := FInFlightCount;
  AStats.RejectedCount := FRejectedCount;
  AStats.CancelledCount := FCancelledCount;
  AStats.LateCompletionCount := FLateCompletionCount;
  AStats.DuplicateCompletionCount := FDuplicateCompletionCount;
end;

end.
