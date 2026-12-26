unit MWQ.Coroutine.Event;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SyncObjs,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Scheduler;

type
  /// <summary>Identifies one waiter subscription inside a TCoroEvent.</summary>
  TCoroSubId = UInt64;

  /// <summary>Callback invoked when an event or future notifies a waiter.</summary>
  TCoroNotifyProc = procedure(const AToken: TCoroWaitToken; AScheduler: TCoroScheduler;
    AUserData: Pointer);

  /// <summary>Reusable waiter list backed by a pre-allocated slot array and free-list.</summary>
  /// <remarks>
  /// Minimizes runtime heap allocations by recycling waiter slots across subscribe/unsubscribe cycles.
  /// Notifications are always copied into a caller-supplied or local array and invoked outside the lock.
  /// </remarks>
  TCoroEvent = class
  private
    type
      TWaiterSlot = record
        Active: Boolean;
        Generation: Cardinal;
        Scheduler: TCoroScheduler;
        Token: TCoroWaitToken;
        Callback: TCoroNotifyProc;
        UserData: Pointer;
        NextFree: Integer;
      end;
      TWaiterNotify = record
        Scheduler: TCoroScheduler;
        Token: TCoroWaitToken;
        Callback: TCoroNotifyProc;
        UserData: Pointer;
      end;
      TWaiterSlotArray = array of TWaiterSlot;
      TWaiterNotifyArray = array of TWaiterNotify;
  private
    FLock: TCriticalSection;
    FSlots: TWaiterSlotArray;
    FSlotCount: Integer;
    FActiveCount: Integer;
    FFreeHead: Integer;
    FSignaled: Boolean;
    class function MakeSubId(ASlotIndex: Integer; AGeneration: Cardinal): TCoroSubId;
    class procedure SplitSubId(ASubId: TCoroSubId; out ASlotIndex: Integer;
      out AGeneration: Cardinal);
    function AcquireSlotLocked(out ASlotIndex: Integer): Cardinal;
    procedure ReleaseSlotLocked(ASlotIndex: Integer);
    function GetWaiterCount: Integer;
    function GetIsSignaled: Boolean;
  public
    /// <summary>Creates an event with optional initial waiter slot capacity.</summary>
    /// <param name="AInitialCapacity">Initial number of pre-allocated waiter slots.</param>
    constructor Create(AInitialCapacity: Integer = 16);
    /// <summary>Destroys the event and its synchronization primitive.</summary>
    destructor Destroy; override;
    /// <summary>Pre-allocates waiter slots to avoid runtime growth during steady state.</summary>
    /// <param name="AMinCapacity">Minimum waiter slot capacity.</param>
    procedure Reserve(AMinCapacity: Integer);
    /// <summary>Subscribes a waiter or notifies immediately if already signaled.</summary>
    /// <param name="AScheduler">Target scheduler receiving the wake event.</param>
    /// <param name="AToken">Wait token carried by the notification.</param>
    /// <param name="ACallback">Optional custom notification callback; nil posts wake directly.</param>
    /// <param name="AUserData">Opaque pointer passed to ACallback.</param>
    /// <returns>Subscription ID when parked, or 0 if notified immediately.</returns>
    function Subscribe(AScheduler: TCoroScheduler; const AToken: TCoroWaitToken;
      ACallback: TCoroNotifyProc = nil; AUserData: Pointer = nil): TCoroSubId;
    /// <summary>Removes an active waiter subscription in O(1).</summary>
    /// <param name="ASubId">Subscription ID returned by Subscribe.</param>
    /// <returns>True when the subscription was active and removed.</returns>
    function Unsubscribe(ASubId: TCoroSubId): Boolean;
    /// <summary>Signals the event and wakes all current waiters outside the lock.</summary>
    /// <param name="AKeepSignaled">When True, future subscribers wake immediately until Reset.</param>
    /// <returns>Number of waiters notified.</returns>
    function Signal(AKeepSignaled: Boolean = True): Integer;
    /// <summary>Resets the signaled latch so subsequent subscribers wait again.</summary>
    procedure Reset;
    /// <summary>Number of currently parked waiters.</summary>
    property WaiterCount: Integer read GetWaiterCount;
    /// <summary>True when the event is currently latched signaled.</summary>
    property IsSignaled: Boolean read GetIsSignaled;
  end;

const
  /// <summary>Sentinel subscription ID representing no parked waiter.</summary>
  CORO_INVALID_SUB_ID: TCoroSubId = 0;

implementation

uses
  MWQ.Coroutine.Core;

{ TCoroEvent }

constructor TCoroEvent.Create(AInitialCapacity: Integer);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FFreeHead := -1;
  FSlotCount := 0;
  FActiveCount := 0;
  FSignaled := False;
  if AInitialCapacity > 0 then
    Reserve(AInitialCapacity);
end;

destructor TCoroEvent.Destroy;
begin
  FLock.Free;
  inherited Destroy;
end;

class function TCoroEvent.MakeSubId(ASlotIndex: Integer; AGeneration: Cardinal): TCoroSubId;
begin
  Result := (UInt64(AGeneration) shl 32) or UInt64(Cardinal(ASlotIndex));
end;

class procedure TCoroEvent.SplitSubId(ASubId: TCoroSubId; out ASlotIndex: Integer;
  out AGeneration: Cardinal);
begin
  ASlotIndex := Integer(ASubId and UInt64($FFFFFFFF));
  AGeneration := Cardinal(ASubId shr 32);
end;

procedure TCoroEvent.Reserve(AMinCapacity: Integer);
var
  LOldLen, I: Integer;
begin
  FLock.Enter;
  try
    LOldLen := Length(FSlots);
    if AMinCapacity <= LOldLen then
      Exit;
    SetLength(FSlots, AMinCapacity);
    for I := LOldLen to AMinCapacity - 1 do
    begin
      FSlots[I].Active := False;
      FSlots[I].Generation := 1;
      FSlots[I].Scheduler := nil;
      FSlots[I].Token := CORO_INVALID_TOKEN;
      FSlots[I].Callback := nil;
      FSlots[I].UserData := nil;
      FSlots[I].NextFree := -1;
    end;
  finally
    FLock.Leave;
  end;
end;

function TCoroEvent.AcquireSlotLocked(out ASlotIndex: Integer): Cardinal;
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
      LNewLen := 16
    else
      LNewLen := LOldLen * 2;
    SetLength(FSlots, LNewLen);
    for I := LOldLen to LNewLen - 1 do
    begin
      FSlots[I].Active := False;
      FSlots[I].Generation := 1;
      FSlots[I].Scheduler := nil;
      FSlots[I].Token := CORO_INVALID_TOKEN;
      FSlots[I].Callback := nil;
      FSlots[I].UserData := nil;
      FSlots[I].NextFree := -1;
    end;
  end;

  ASlotIndex := FSlotCount;
  Inc(FSlotCount);
  Result := FSlots[ASlotIndex].Generation;
end;

procedure TCoroEvent.ReleaseSlotLocked(ASlotIndex: Integer);
begin
  FSlots[ASlotIndex].Active := False;
  FSlots[ASlotIndex].Scheduler := nil;
  FSlots[ASlotIndex].Token := CORO_INVALID_TOKEN;
  FSlots[ASlotIndex].Callback := nil;
  FSlots[ASlotIndex].UserData := nil;
  Dec(FActiveCount);

  if FSlots[ASlotIndex].Generation = High(Cardinal) then
    FSlots[ASlotIndex].NextFree := -1
  else
  begin
    Inc(FSlots[ASlotIndex].Generation);
    FSlots[ASlotIndex].NextFree := FFreeHead;
    FFreeHead := ASlotIndex;
  end;
end;

function TCoroEvent.Subscribe(AScheduler: TCoroScheduler; const AToken: TCoroWaitToken;
  ACallback: TCoroNotifyProc; AUserData: Pointer): TCoroSubId;
var
  LSlotIndex: Integer;
  LGen: Cardinal;
  LFireNow: Boolean;
begin
  Result := CORO_INVALID_SUB_ID;
  LFireNow := False;

  FLock.Enter;
  try
    if FSignaled then
      LFireNow := True
    else
    begin
      LGen := AcquireSlotLocked(LSlotIndex);
      FSlots[LSlotIndex].Active := True;
      FSlots[LSlotIndex].Scheduler := AScheduler;
      FSlots[LSlotIndex].Token := AToken;
      FSlots[LSlotIndex].Callback := ACallback;
      FSlots[LSlotIndex].UserData := AUserData;
      Inc(FActiveCount);
      Result := MakeSubId(LSlotIndex, LGen);
    end;
  finally
    FLock.Leave;
  end;

  // Dispatch strictly outside the lock so callbacks cannot deadlock or reenter.
  if LFireNow then
  begin
    if Assigned(ACallback) then
      ACallback(AToken, AScheduler, AUserData)
    else if AScheduler <> nil then
      AScheduler.PostWake(AToken, wrCompleted);
  end;
end;

function TCoroEvent.Unsubscribe(ASubId: TCoroSubId): Boolean;
var
  LSlotIndex: Integer;
  LGen: Cardinal;
begin
  Result := False;
  if ASubId = CORO_INVALID_SUB_ID then
    Exit;
  SplitSubId(ASubId, LSlotIndex, LGen);
  if LGen = 0 then
    Exit;

  FLock.Enter;
  try
    if (LSlotIndex >= 0) and (LSlotIndex < FSlotCount)
      and FSlots[LSlotIndex].Active
      and (FSlots[LSlotIndex].Generation = LGen) then
    begin
      ReleaseSlotLocked(LSlotIndex);
      Result := True;
    end;
  finally
    FLock.Leave;
  end;
end;

function TCoroEvent.Signal(AKeepSignaled: Boolean): Integer;
const
  STACK_CAP = 16;
var
  LStackBatch: array[0..STACK_CAP - 1] of TWaiterNotify;
  LHeapBatch: TWaiterNotifyArray;
  LCount, I: Integer;
  LItem: TWaiterNotify;
begin
  LCount := 0;
  LHeapBatch := nil;

  FLock.Enter;
  try
    if AKeepSignaled then
      FSignaled := True;
    if FActiveCount > 0 then
    begin
      if FActiveCount > STACK_CAP then
        SetLength(LHeapBatch, FActiveCount);
      for I := 0 to FSlotCount - 1 do
      begin
        if FSlots[I].Active then
        begin
          LItem.Scheduler := FSlots[I].Scheduler;
          LItem.Token := FSlots[I].Token;
          LItem.Callback := FSlots[I].Callback;
          LItem.UserData := FSlots[I].UserData;
          if LCount < STACK_CAP then
            LStackBatch[LCount] := LItem
          else
            LHeapBatch[LCount - STACK_CAP] := LItem;
          Inc(LCount);
          ReleaseSlotLocked(I);
        end;
      end;
    end;
  finally
    FLock.Leave;
  end;

  for I := 0 to LCount - 1 do
  begin
    if I < STACK_CAP then
      LItem := LStackBatch[I]
    else
      LItem := LHeapBatch[I - STACK_CAP];
    if Assigned(LItem.Callback) then
      LItem.Callback(LItem.Token, LItem.Scheduler, LItem.UserData)
    else if LItem.Scheduler <> nil then
      LItem.Scheduler.PostWake(LItem.Token, wrCompleted);
  end;
  Result := LCount;
end;

procedure TCoroEvent.Reset;
begin
  FLock.Enter;
  try
    FSignaled := False;
  finally
    FLock.Leave;
  end;
end;

function TCoroEvent.GetWaiterCount: Integer;
begin
  FLock.Enter;
  try
    Result := FActiveCount;
  finally
    FLock.Leave;
  end;
end;

function TCoroEvent.GetIsSignaled: Boolean;
begin
  FLock.Enter;
  try
    Result := FSignaled;
  finally
    FLock.Leave;
  end;
end;

end.
