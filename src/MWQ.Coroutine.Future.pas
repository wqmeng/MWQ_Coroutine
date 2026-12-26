unit MWQ.Coroutine.Future;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SyncObjs,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Event,
  MWQ.Coroutine.Scheduler;

type
  /// <summary>Non-generic reference-counted future retaining its outcome until the last reader releases it.</summary>
  /// <remarks>
  /// Only the first settle call succeeds. Subsequent settle attempts release their rejected payloads once.
  /// Waiter subscriptions use a pre-allocated slot array inside TCoroEvent to avoid steady-state heap churn.
  /// </remarks>
  TCoroFuture = class
  private
    FLock: TCriticalSection;
    FRefCount: Integer;
    FStatus: TCoroFutureStatus;
    FPayload: Pointer;
    FReleasePayload: TCoroPayloadRelease;
    FError: TCoroErrorSnapshot;
    FEvent: TCoroEvent;
    function TrySettle(AStatus: TCoroFutureStatus; APayload: Pointer;
      AReleasePayload: TCoroPayloadRelease; const AError: TCoroErrorSnapshot): Boolean;
    function GetStatus: TCoroFutureStatus;
    function GetIsSettled: Boolean;
    function GetPayload: Pointer;
    function GetError: TCoroErrorSnapshot;
    function GetWaiterCount: Integer;
  public
    /// <summary>Creates a pending future with an initial reference count of 1.</summary>
    /// <param name="AInitialWaiters">Pre-allocated waiter slot capacity.</param>
    constructor Create(AInitialWaiters: Integer = 8);
    /// <summary>Releases any stored payload once and destroys the future.</summary>
    destructor Destroy; override;
    /// <summary>Increments the reference count thread-safely.</summary>
    function AddRef: Integer;
    /// <summary>Decrements the reference count and destroys the future when it reaches zero.</summary>
    function Release: Integer;
    /// <summary>Settles the future as succeeded. Only the first settle call wins.</summary>
    /// <param name="APayload">Optional opaque result pointer retained until Release reaches zero.</param>
    /// <param name="AReleasePayload">Optional single-shot release callback for APayload.</param>
    /// <returns>True when this call settled the future; False if already settled (payload released once).</returns>
    function TrySetSucceeded(APayload: Pointer = nil;
      AReleasePayload: TCoroPayloadRelease = nil): Boolean;
    /// <summary>Settles the future as failed with a detached error snapshot.</summary>
    /// <param name="AError">Immutable error snapshot copied prior to leaving an except block.</param>
    /// <returns>True when this call settled the future.</returns>
    function TrySetFailed(const AError: TCoroErrorSnapshot): Boolean;
    /// <summary>Settles the future as cancelled.</summary>
    /// <returns>True when this call settled the future.</returns>
    function TrySetCancelled: Boolean;
    /// <summary>Subscribes a waiter or notifies immediately if the future is already settled.</summary>
    /// <param name="AScheduler">Scheduler receiving the wake notification.</param>
    /// <param name="AToken">Wait token carried by the notification.</param>
    /// <param name="ACallback">Optional custom notification callback (used by WaitAll/WaitAny).</param>
    /// <param name="AUserData">Opaque pointer passed to ACallback.</param>
    /// <returns>Subscription ID when parked, or CORO_INVALID_SUB_ID if notified immediately.</returns>
    function Subscribe(AScheduler: TCoroScheduler; const AToken: TCoroWaitToken;
      ACallback: TCoroNotifyProc = nil; AUserData: Pointer = nil): TCoroSubId;
    /// <summary>Removes a parked waiter subscription in O(1).</summary>
    /// <param name="ASubId">Subscription ID returned by Subscribe.</param>
    function Unsubscribe(ASubId: TCoroSubId): Boolean;
    /// <summary>Current operation status.</summary>
    property Status: TCoroFutureStatus read GetStatus;
    /// <summary>True once settled as succeeded, failed, or cancelled.</summary>
    property IsSettled: Boolean read GetIsSettled;
    /// <summary>Borrowed payload pointer retained by this future until destroyed.</summary>
    property Payload: Pointer read GetPayload;
    /// <summary>Detached error snapshot recorded when Status is fsFailed.</summary>
    property Error: TCoroErrorSnapshot read GetError;
    /// <summary>Returns a read-only pointer to the immutable error snapshot once settled.</summary>
    /// <remarks>Returns nil while pending; safe to read without copying after IsSettled is True.</remarks>
    function PeekError: PCoroErrorSnapshot;
    /// <summary>Number of waiters currently parked on this future.</summary>
    property WaiterCount: Integer read GetWaiterCount;
  end;

  /// <summary>Reusable array of statuses filled by WaitAll in input order.</summary>
  TCoroStatusArray = array of TCoroFutureStatus;

  /// <summary>Internal branch descriptor stored inline to avoid per-subscribe heap allocations.</summary>
  PCoroWaitBranch = ^TCoroWaitBranch;
  TCoroWaitBranch = record
    Owner: TObject;
    Future: TCoroFuture;
    SubId: TCoroSubId;
    Status: TCoroFutureStatus;
    Index: Integer;
    IsAny: Boolean;
  end;
  TCoroWaitBranchArray = array of TCoroWaitBranch;

  /// <summary>Coordinates a non-recursive WaitAll across multiple futures with pooled branch slots.</summary>
  TCoroWaitAll = class
  private
    FLock: TCriticalSection;
    FScheduler: TCoroScheduler;
    FToken: TCoroWaitToken;
    FBranches: TCoroWaitBranchArray;
    FBranchCount: Integer;
    FRemaining: Integer;
    FCompleted: Boolean;
    FActive: Boolean;
    FStarting: Boolean;
    procedure OnBranchSettled(AIndex: Integer);
  public
    /// <summary>Creates a WaitAll coordinator with optional pre-allocated branch slots.</summary>
    /// <param name="AInitialCapacity">Initial branch capacity.</param>
    constructor Create(AInitialCapacity: Integer = 8);
    /// <summary>Unsubscribes any active branches, releases retained future references, and frees resources.</summary>
    destructor Destroy; override;
    /// <summary>Pre-allocates branch slots so Start avoids runtime reallocation.</summary>
    procedure Reserve(AMinCapacity: Integer);
    /// <summary>Starts waiting for all futures to settle.</summary>
    /// <param name="AScheduler">Owning scheduler that receives the completion wake.</param>
    /// <param name="AToken">Wait token for the parent coroutine.</param>
    /// <param name="AFutures">Input futures; empty array completes immediately with True.</param>
    /// <param name="AImmediate">Set to True when all futures were already settled on return.</param>
    /// <returns>True when the wait was started or completed immediately.</returns>
    function Start(AScheduler: TCoroScheduler; const AToken: TCoroWaitToken;
      const AFutures: array of TCoroFuture; out AImmediate: Boolean): Boolean;
    /// <summary>Cancels all remaining subscriptions without cancelling shared futures.</summary>
    procedure CancelWait;
    /// <summary>Copies settled statuses in input order into AStatuses.</summary>
    procedure GetStatuses(var AStatuses: TCoroStatusArray);
    /// <summary>True after every branch has reached a terminal state.</summary>
    property IsCompleted: Boolean read FCompleted;
  end;

  /// <summary>Coordinates a non-recursive WaitAny across multiple futures with pooled branch slots.</summary>
  TCoroWaitAny = class
  private
    FLock: TCriticalSection;
    FScheduler: TCoroScheduler;
    FToken: TCoroWaitToken;
    FBranches: TCoroWaitBranchArray;
    FBranchCount: Integer;
    FWinnerIndex: Integer;
    FWinnerStatus: TCoroFutureStatus;
    FWon: Boolean;
    FActive: Boolean;
    FStarting: Boolean;
    procedure OnBranchSettled(AIndex: Integer);
    procedure CollectActiveSubsLocked(out ASubs: TCoroWaitBranchArray; out ACount: Integer);
  public
    /// <summary>Creates a WaitAny coordinator with optional pre-allocated branch slots.</summary>
    /// <param name="AInitialCapacity">Initial branch capacity.</param>
    constructor Create(AInitialCapacity: Integer = 8);
    /// <summary>Unsubscribes any active branches, releases retained future references, and frees resources.</summary>
    destructor Destroy; override;
    /// <summary>Pre-allocates branch slots so Start avoids runtime reallocation.</summary>
    procedure Reserve(AMinCapacity: Integer);
    /// <summary>Starts waiting for the first future to settle.</summary>
    /// <param name="AScheduler">Owning scheduler receiving the wake event.</param>
    /// <param name="AToken">Wait token for the parent coroutine.</param>
    /// <param name="AFutures">Non-empty input futures. Already-settled items win in input order.</param>
    /// <param name="AImmediate">True when a winner was already settled before subscribing.</param>
    /// <returns>True when started or completed immediately; False for an empty input set.</returns>
    function Start(AScheduler: TCoroScheduler; const AToken: TCoroWaitToken;
      const AFutures: array of TCoroFuture; out AImmediate: Boolean): Boolean;
    /// <summary>Unsubscribes all branches without cancelling shared futures.</summary>
    procedure CancelWait;
    /// <summary>Index of the winning future, or -1 if none has won yet.</summary>
    property WinnerIndex: Integer read FWinnerIndex;
    /// <summary>Status of the winning future.</summary>
    property WinnerStatus: TCoroFutureStatus read FWinnerStatus;
    /// <summary>True once a branch has won.</summary>
    property HasWinner: Boolean read FWon;
  end;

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

procedure WaitBranchNotify(const AToken: TCoroWaitToken; AScheduler: TCoroScheduler;
  AUserData: Pointer);
var
  LBranch: PCoroWaitBranch;
begin
  LBranch := PCoroWaitBranch(AUserData);
  if LBranch = nil then
    Exit;
  if LBranch^.IsAny then
    TCoroWaitAny(LBranch^.Owner).OnBranchSettled(LBranch^.Index)
  else
    TCoroWaitAll(LBranch^.Owner).OnBranchSettled(LBranch^.Index);
end;

{ TCoroFuture }

constructor TCoroFuture.Create(AInitialWaiters: Integer);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FEvent := TCoroEvent.Create(AInitialWaiters);
  FRefCount := 1;
  FStatus := fsPending;
  FPayload := nil;
  FReleasePayload := nil;
  ClearErrorSnapshot(FError);
end;

destructor TCoroFuture.Destroy;
var
  LPayload: Pointer;
  LRelease: TCoroPayloadRelease;
begin
  LPayload := FPayload;
  LRelease := FReleasePayload;
  FPayload := nil;
  FReleasePayload := nil;
  ReleasePayloadOnce(LPayload, LRelease);
  FEvent.Free;
  FLock.Free;
  inherited Destroy;
end;

function TCoroFuture.AddRef: Integer;
begin
  Result := AtomicIncInt(FRefCount);
end;

function TCoroFuture.Release: Integer;
begin
  Result := AtomicDecInt(FRefCount);
  if Result = 0 then
    Free;
end;

function TCoroFuture.TrySettle(AStatus: TCoroFutureStatus; APayload: Pointer;
  AReleasePayload: TCoroPayloadRelease; const AError: TCoroErrorSnapshot): Boolean;
var
  LRejectedPayload: Pointer;
  LRejectedRelease: TCoroPayloadRelease;
begin
  Result := False;
  LRejectedPayload := APayload;
  LRejectedRelease := AReleasePayload;

  FLock.Enter;
  try
    if FStatus = fsPending then
    begin
      FStatus := AStatus;
      FPayload := APayload;
      FReleasePayload := AReleasePayload;
      FError := AError;
      Result := True;
    end;
  finally
    FLock.Leave;
  end;

  if Result then
    FEvent.Signal(True)
  else
    ReleasePayloadOnce(LRejectedPayload, LRejectedRelease);
end;

function TCoroFuture.TrySetSucceeded(APayload: Pointer;
  AReleasePayload: TCoroPayloadRelease): Boolean;
var
  LError: TCoroErrorSnapshot;
begin
  ClearErrorSnapshot(LError);
  Result := TrySettle(fsSucceeded, APayload, AReleasePayload, LError);
end;

function TCoroFuture.TrySetFailed(const AError: TCoroErrorSnapshot): Boolean;
begin
  Result := TrySettle(fsFailed, nil, nil, AError);
end;

function TCoroFuture.TrySetCancelled: Boolean;
var
  LError: TCoroErrorSnapshot;
begin
  ClearErrorSnapshot(LError);
  Result := TrySettle(fsCancelled, nil, nil, LError);
end;

function TCoroFuture.Subscribe(AScheduler: TCoroScheduler; const AToken: TCoroWaitToken;
  ACallback: TCoroNotifyProc; AUserData: Pointer): TCoroSubId;
begin
  // TrySettle sets FStatus before calling FEvent.Signal(True), so settling before
  // or during Subscribe is latched inside FEvent and cannot be lost.
  Result := FEvent.Subscribe(AScheduler, AToken, ACallback, AUserData);
end;

function TCoroFuture.Unsubscribe(ASubId: TCoroSubId): Boolean;
begin
  Result := FEvent.Unsubscribe(ASubId);
end;

function TCoroFuture.GetStatus: TCoroFutureStatus;
begin
  FLock.Enter;
  try
    Result := FStatus;
  finally
    FLock.Leave;
  end;
end;

function TCoroFuture.GetIsSettled: Boolean;
begin
  Result := GetStatus <> fsPending;
end;

function TCoroFuture.GetPayload: Pointer;
begin
  FLock.Enter;
  try
    Result := FPayload;
  finally
    FLock.Leave;
  end;
end;

function TCoroFuture.GetError: TCoroErrorSnapshot;
begin
  FLock.Enter;
  try
    Result := FError;
  finally
    FLock.Leave;
  end;
end;

function TCoroFuture.PeekError: PCoroErrorSnapshot;
begin
  if GetIsSettled then
    Result := @FError
  else
    Result := nil;
end;

function TCoroFuture.GetWaiterCount: Integer;
begin
  Result := FEvent.WaiterCount;
end;

{ TCoroWaitAll }

constructor TCoroWaitAll.Create(AInitialCapacity: Integer);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FBranchCount := 0;
  FRemaining := 0;
  FCompleted := False;
  FActive := False;
  FStarting := False;
  if AInitialCapacity > 0 then
    Reserve(AInitialCapacity);
end;

destructor TCoroWaitAll.Destroy;
begin
  CancelWait;
  FLock.Free;
  inherited Destroy;
end;

procedure TCoroWaitAll.Reserve(AMinCapacity: Integer);
begin
  FLock.Enter;
  try
    if AMinCapacity > Length(FBranches) then
      SetLength(FBranches, AMinCapacity);
  finally
    FLock.Leave;
  end;
end;

function TCoroWaitAll.Start(AScheduler: TCoroScheduler; const AToken: TCoroWaitToken;
  const AFutures: array of TCoroFuture; out AImmediate: Boolean): Boolean;
var
  LCount, I: Integer;
  LStatus: TCoroFutureStatus;
  LSubId: TCoroSubId;
  LBranchPtr: PCoroWaitBranch;
  LFuture: TCoroFuture;
begin
  CancelWait;
  LCount := Length(AFutures);
  AImmediate := False;
  if LCount = 0 then
  begin
    FLock.Enter;
    try
      FBranchCount := 0;
      FRemaining := 0;
      FCompleted := True;
      FActive := False;
    finally
      FLock.Leave;
    end;
    AImmediate := True;
    Result := True;
    Exit;
  end;

  FLock.Enter;
  try
    if LCount > Length(FBranches) then
      SetLength(FBranches, LCount);
    FScheduler := AScheduler;
    FToken := AToken;
    FBranchCount := LCount;
    FRemaining := LCount;
    FCompleted := False;
    FActive := True;
    FStarting := True;
    for I := 0 to LCount - 1 do
    begin
      FBranches[I].Owner := Self;
      FBranches[I].Future := AFutures[I];
      FBranches[I].Future.AddRef;
      FBranches[I].SubId := CORO_INVALID_SUB_ID;
      FBranches[I].Status := fsPending;
      FBranches[I].Index := I;
      FBranches[I].IsAny := False;
    end;
  finally
    FLock.Leave;
  end;

  // FBranches is not resized while active, so PCoroWaitBranch pointers stay stable.
  for I := 0 to LCount - 1 do
  begin
    LBranchPtr := @FBranches[I];
    LFuture := LBranchPtr^.Future;
    LStatus := LFuture.Status;
    if LStatus <> fsPending then
    begin
      FLock.Enter;
      try
        if FActive and (FBranches[I].Status = fsPending) then
        begin
          FBranches[I].Status := LStatus;
          Dec(FRemaining);
        end;
      finally
        FLock.Leave;
      end;
    end
    else
    begin
      LSubId := LFuture.Subscribe(AScheduler, AToken, WaitBranchNotify, LBranchPtr);
      FLock.Enter;
      try
        // Only record SubId if OnBranchSettled did not already mark this branch settled.
        if FActive and (FBranches[I].Status = fsPending) then
          FBranches[I].SubId := LSubId;
      finally
        FLock.Leave;
      end;
    end;
  end;

  FLock.Enter;
  try
    FStarting := False;
    if FActive and (FRemaining = 0) then
    begin
      FCompleted := True;
      FActive := False;
      AImmediate := True;
    end;
  finally
    FLock.Leave;
  end;

  Result := True;
end;

procedure TCoroWaitAll.OnBranchSettled(AIndex: Integer);
var
  LStatus: TCoroFutureStatus;
  LShouldWake: Boolean;
  LSched: TCoroScheduler;
  LToken: TCoroWaitToken;
begin
  LShouldWake := False;
  LSched := nil;
  LToken := CORO_INVALID_TOKEN;

  FLock.Enter;
  try
    if (not FActive) or (AIndex < 0) or (AIndex >= FBranchCount) then
      Exit;
    if FBranches[AIndex].Status <> fsPending then
      Exit;
    LStatus := FBranches[AIndex].Future.Status;
    FBranches[AIndex].Status := LStatus;
    FBranches[AIndex].SubId := CORO_INVALID_SUB_ID;
    Dec(FRemaining);
    if (FRemaining = 0) and (not FStarting) then
    begin
      FCompleted := True;
      FActive := False;
      LShouldWake := True;
      LSched := FScheduler;
      LToken := FToken;
    end;
  finally
    FLock.Leave;
  end;

  if LShouldWake and (LSched <> nil) then
    LSched.PostWake(LToken, wrCompleted);
end;

procedure TCoroWaitAll.CancelWait;
const
  STACK_CAP = 16;
var
  I, LCount: Integer;
  LFuture: TCoroFuture;
  LSubId: TCoroSubId;
  LStackBuf: array[0..STACK_CAP - 1] of TCoroWaitBranch;
  LHeapBuf: TCoroWaitBranchArray;
  LItem: TCoroWaitBranch;
begin
  LHeapBuf := nil;

  FLock.Enter;
  try
    FActive := False;
    FStarting := False;
    LCount := FBranchCount;
    if LCount > 0 then
    begin
      if LCount > STACK_CAP then
        SetLength(LHeapBuf, LCount - STACK_CAP);
      for I := 0 to LCount - 1 do
      begin
        if I < STACK_CAP then
          LStackBuf[I] := FBranches[I]
        else
          LHeapBuf[I - STACK_CAP] := FBranches[I];
        FBranches[I].Future := nil;
        FBranches[I].SubId := CORO_INVALID_SUB_ID;
      end;
      FBranchCount := 0;
    end;
  finally
    FLock.Leave;
  end;

  // Unsubscribe and release references strictly outside the lock.
  for I := 0 to LCount - 1 do
  begin
    if I < STACK_CAP then
      LItem := LStackBuf[I]
    else
      LItem := LHeapBuf[I - STACK_CAP];
    LFuture := LItem.Future;
    LSubId := LItem.SubId;
    if (LSubId <> CORO_INVALID_SUB_ID) and (LFuture <> nil) then
      LFuture.Unsubscribe(LSubId);
    if LFuture <> nil then
      LFuture.Release;
  end;
end;

procedure TCoroWaitAll.GetStatuses(var AStatuses: TCoroStatusArray);
var
  I: Integer;
begin
  FLock.Enter;
  try
    SetLength(AStatuses, FBranchCount);
    for I := 0 to FBranchCount - 1 do
      AStatuses[I] := FBranches[I].Status;
  finally
    FLock.Leave;
  end;
end;

{ TCoroWaitAny }

constructor TCoroWaitAny.Create(AInitialCapacity: Integer);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FBranchCount := 0;
  FWinnerIndex := -1;
  FWinnerStatus := fsPending;
  FWon := False;
  FActive := False;
  FStarting := False;
  if AInitialCapacity > 0 then
    Reserve(AInitialCapacity);
end;

destructor TCoroWaitAny.Destroy;
begin
  CancelWait;
  FLock.Free;
  inherited Destroy;
end;

procedure TCoroWaitAny.Reserve(AMinCapacity: Integer);
begin
  FLock.Enter;
  try
    if AMinCapacity > Length(FBranches) then
      SetLength(FBranches, AMinCapacity);
  finally
    FLock.Leave;
  end;
end;

procedure TCoroWaitAny.CollectActiveSubsLocked(out ASubs: TCoroWaitBranchArray;
  out ACount: Integer);
var
  I: Integer;
begin
  ACount := 0;
  ASubs := nil;
  for I := 0 to FBranchCount - 1 do
    if (FBranches[I].SubId <> CORO_INVALID_SUB_ID) and (FBranches[I].Future <> nil) then
      Inc(ACount);
  if ACount = 0 then
    Exit;
  SetLength(ASubs, ACount);
  ACount := 0;
  for I := 0 to FBranchCount - 1 do
  begin
    if (FBranches[I].SubId <> CORO_INVALID_SUB_ID) and (FBranches[I].Future <> nil) then
    begin
      ASubs[ACount] := FBranches[I];
      FBranches[I].SubId := CORO_INVALID_SUB_ID;
      Inc(ACount);
    end;
  end;
end;

function TCoroWaitAny.Start(AScheduler: TCoroScheduler; const AToken: TCoroWaitToken;
  const AFutures: array of TCoroFuture; out AImmediate: Boolean): Boolean;
var
  LCount, I, LSubCount: Integer;
  LStatus: TCoroFutureStatus;
  LSubId: TCoroSubId;
  LBranchPtr: PCoroWaitBranch;
  LFuture: TCoroFuture;
  LToUnsub: TCoroWaitBranchArray;
  LStop: Boolean;
begin
  CancelWait;
  AImmediate := False;
  LCount := Length(AFutures);
  if LCount = 0 then
    Exit(False);

  FLock.Enter;
  try
    if LCount > Length(FBranches) then
      SetLength(FBranches, LCount);
    FScheduler := AScheduler;
    FToken := AToken;
    FBranchCount := LCount;
    FWinnerIndex := -1;
    FWinnerStatus := fsPending;
    FWon := False;
    FActive := True;
    FStarting := True;
    for I := 0 to LCount - 1 do
    begin
      FBranches[I].Owner := Self;
      FBranches[I].Future := AFutures[I];
      FBranches[I].Future.AddRef;
      FBranches[I].SubId := CORO_INVALID_SUB_ID;
      FBranches[I].Status := fsPending;
      FBranches[I].Index := I;
      FBranches[I].IsAny := True;
    end;
  finally
    FLock.Leave;
  end;

  // Deterministic input-order selection when multiple futures are already settled.
  for I := 0 to LCount - 1 do
  begin
    LStatus := FBranches[I].Future.Status;
    if LStatus <> fsPending then
    begin
      FLock.Enter;
      try
        FWinnerIndex := I;
        FWinnerStatus := LStatus;
        FWon := True;
        FActive := False;
        FStarting := False;
      finally
        FLock.Leave;
      end;
      AImmediate := True;
      Exit(True);
    end;
  end;

  LStop := False;
  for I := 0 to LCount - 1 do
  begin
    LBranchPtr := @FBranches[I];
    LFuture := LBranchPtr^.Future;
    LSubId := LFuture.Subscribe(AScheduler, AToken, WaitBranchNotify, LBranchPtr);

    FLock.Enter;
    try
      if FWon then
      begin
        LStop := True;
        if LSubId <> CORO_INVALID_SUB_ID then
          FBranches[I].SubId := LSubId;
      end
      else
        FBranches[I].SubId := LSubId;
    finally
      FLock.Leave;
    end;

    if LStop then
      Break;
  end;

  LSubCount := 0;
  LToUnsub := nil;
  FLock.Enter;
  try
    FStarting := False;
    if FWon then
    begin
      FActive := False;
      CollectActiveSubsLocked(LToUnsub, LSubCount);
      AImmediate := True;
    end;
  finally
    FLock.Leave;
  end;

  for I := 0 to LSubCount - 1 do
    LToUnsub[I].Future.Unsubscribe(LToUnsub[I].SubId);

  Result := True;
end;

procedure TCoroWaitAny.OnBranchSettled(AIndex: Integer);
var
  LShouldWake: Boolean;
  LSched: TCoroScheduler;
  LToken: TCoroWaitToken;
  LToUnsub: TCoroWaitBranchArray;
  LSubCount, I: Integer;
begin
  LShouldWake := False;
  LSched := nil;
  LToken := CORO_INVALID_TOKEN;
  LSubCount := 0;
  LToUnsub := nil;

  FLock.Enter;
  try
    if (not FActive) or FWon or (AIndex < 0) or (AIndex >= FBranchCount) then
      Exit;
    FWon := True;
    FWinnerIndex := AIndex;
    FWinnerStatus := FBranches[AIndex].Future.Status;
    FBranches[AIndex].SubId := CORO_INVALID_SUB_ID;
    if not FStarting then
    begin
      FActive := False;
      CollectActiveSubsLocked(LToUnsub, LSubCount);
      LShouldWake := True;
      LSched := FScheduler;
      LToken := FToken;
    end;
  finally
    FLock.Leave;
  end;

  for I := 0 to LSubCount - 1 do
    LToUnsub[I].Future.Unsubscribe(LToUnsub[I].SubId);

  if LShouldWake and (LSched <> nil) then
    LSched.PostWake(LToken, wrCompleted);
end;

procedure TCoroWaitAny.CancelWait;
const
  STACK_CAP = 16;
var
  I, LCount: Integer;
  LStackBuf: array[0..STACK_CAP - 1] of TCoroWaitBranch;
  LHeapBuf: TCoroWaitBranchArray;
  LItem: TCoroWaitBranch;
begin
  LHeapBuf := nil;

  FLock.Enter;
  try
    FActive := False;
    FStarting := False;
    LCount := FBranchCount;
    if LCount > 0 then
    begin
      if LCount > STACK_CAP then
        SetLength(LHeapBuf, LCount - STACK_CAP);
      for I := 0 to LCount - 1 do
      begin
        if I < STACK_CAP then
          LStackBuf[I] := FBranches[I]
        else
          LHeapBuf[I - STACK_CAP] := FBranches[I];
        FBranches[I].Future := nil;
        FBranches[I].SubId := CORO_INVALID_SUB_ID;
      end;
      FBranchCount := 0;
    end;
  finally
    FLock.Leave;
  end;

  for I := 0 to LCount - 1 do
  begin
    if I < STACK_CAP then
      LItem := LStackBuf[I]
    else
      LItem := LHeapBuf[I - STACK_CAP];
    if (LItem.SubId <> CORO_INVALID_SUB_ID) and (LItem.Future <> nil) then
      LItem.Future.Unsubscribe(LItem.SubId);
    if LItem.Future <> nil then
      LItem.Future.Release;
  end;
end;

end.
