unit MWQ.Coroutine.Timer;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  MWQ.Coroutine.Types;

type
  /// <summary>Snapshot of a scheduled timer entry returned when popped.</summary>
  TCoroTimerEntry = record
    /// <summary>Unique identifier within the owning timer heap.</summary>
    Id: TCoroTimerId;
    /// <summary>Expiration timestamp in the heap's time domain.</summary>
    DeadlineMs: Int64;
    /// <summary>Strictly increasing registration sequence used to break deadline ties.</summary>
    Order: UInt64;
    /// <summary>Wait token associated with this timer.</summary>
    Token: TCoroWaitToken;
    /// <summary>Opaque caller-owned data associated with this timer.</summary>
    UserData: Pointer;
  end;

  /// <summary>Indexed min-heap of timers for a single time domain with immediate cancellation.</summary>
  /// <remarks>Owner-thread only. Orders entries by (DeadlineMs, Order).</remarks>
  TCoroTimerHeap = class
  private
    type
      TSlot = record
        Entry: TCoroTimerEntry;
        Generation: Cardinal;
        HeapPos: Integer;
        NextFree: Integer;
        Active: Boolean;
      end;
  private
    FDomain: TCoroTimeDomain;
    FSlots: array of TSlot;
    FHeap: array of Integer;
    FCount: Integer;
    FFreeHead: Integer;
    FNextOrder: UInt64;
    FSlotCount: Integer;
    class function MakeTimerId(ASlotIndex: Integer; AGeneration: Cardinal): TCoroTimerId;
    class procedure SplitTimerId(ATimerId: TCoroTimerId; out ASlotIndex: Integer; out AGeneration: Cardinal);
    function CompareHeapPos(APosA, APosB: Integer): Integer;
    procedure SwapHeap(APosA, APosB: Integer);
    procedure SiftUp(AHeapPos: Integer);
    procedure SiftDown(AHeapPos: Integer);
    function AcquireSlot(out ASlotIndex: Integer): Cardinal;
    procedure ReleaseSlot(ASlotIndex: Integer);
    procedure RemoveAtHeapPos(AHeapPos: Integer);
  public
    /// <summary>Creates a timer heap restricted to one time domain.</summary>
    /// <param name="ADomain">Time domain compared by this heap.</param>
    constructor Create(ADomain: TCoroTimeDomain);
    /// <summary>Schedules a timer and returns its unique identifier.</summary>
    /// <param name="ADeadlineMs">Expiration timestamp in milliseconds for this heap's domain.</param>
    /// <param name="AToken">Wait token associated with the timer.</param>
    /// <param name="AUserData">Optional caller-owned metadata.</param>
    /// <returns>Nonzero timer identifier valid for cancellation in this heap.</returns>
    function Schedule(ADeadlineMs: Int64; const AToken: TCoroWaitToken;
      AUserData: Pointer = nil): TCoroTimerId;
    /// <summary>Removes a timer immediately if it is still active.</summary>
    /// <param name="ATimerId">Timer identifier returned by Schedule.</param>
    /// <returns>True when the timer was active and removed.</returns>
    function Cancel(ATimerId: TCoroTimerId): Boolean;
    /// <summary>Returns the earliest deadline without removing it.</summary>
    /// <param name="ADeadlineMs">Receives the earliest deadline when True is returned.</param>
    /// <returns>True when the heap contains at least one active timer.</returns>
    function PeekNextDeadline(out ADeadlineMs: Int64): Boolean;
    /// <summary>Removes and returns the earliest timer due at or before ANowMs.</summary>
    /// <param name="ANowMs">Current timestamp in this heap's time domain.</param>
    /// <param name="AEntry">Receives the due entry when True is returned.</param>
    /// <returns>True when a due timer was popped.</returns>
    function PopDue(ANowMs: Int64; out AEntry: TCoroTimerEntry): Boolean;
    /// <summary>Removes all active timers from the heap.</summary>
    procedure Clear;
    /// <summary>Pre-allocates internal slot and heap storage to avoid runtime growth.</summary>
    /// <param name="AMinCapacity">Minimum timer capacity to reserve.</param>
    procedure Reserve(AMinCapacity: Integer);
    /// <summary>Time domain represented by this heap.</summary>
    property Domain: TCoroTimeDomain read FDomain;
    /// <summary>Number of currently active timers.</summary>
    property Count: Integer read FCount;
    /// <summary>Number of slots allocated by the heap's internal table.</summary>
    property SlotCapacity: Integer read FSlotCount;
  end;

implementation

uses
  SysUtils;

{ TCoroTimerHeap }

constructor TCoroTimerHeap.Create(ADomain: TCoroTimeDomain);
begin
  inherited Create;
  FDomain := ADomain;
  FCount := 0;
  FFreeHead := -1;
  FNextOrder := 0;
  FSlotCount := 0;
end;

class function TCoroTimerHeap.MakeTimerId(ASlotIndex: Integer; AGeneration: Cardinal): TCoroTimerId;
begin
  Result := (UInt64(AGeneration) shl 32) or UInt64(Cardinal(ASlotIndex));
end;

class procedure TCoroTimerHeap.SplitTimerId(ATimerId: TCoroTimerId; out ASlotIndex: Integer;
  out AGeneration: Cardinal);
begin
  ASlotIndex := Integer(ATimerId and UInt64($FFFFFFFF));
  AGeneration := Cardinal(ATimerId shr 32);
end;

function TCoroTimerHeap.CompareHeapPos(APosA, APosB: Integer): Integer;
var
  LEntryA, LEntryB: TCoroTimerEntry;
begin
  LEntryA := FSlots[FHeap[APosA]].Entry;
  LEntryB := FSlots[FHeap[APosB]].Entry;
  if LEntryA.DeadlineMs < LEntryB.DeadlineMs then
    Result := -1
  else if LEntryA.DeadlineMs > LEntryB.DeadlineMs then
    Result := 1
  else if LEntryA.Order < LEntryB.Order then
    Result := -1
  else if LEntryA.Order > LEntryB.Order then
    Result := 1
  else
    Result := 0;
end;

procedure TCoroTimerHeap.SwapHeap(APosA, APosB: Integer);
var
  LTmpSlot: Integer;
begin
  if APosA = APosB then
    Exit;
  LTmpSlot := FHeap[APosA];
  FHeap[APosA] := FHeap[APosB];
  FHeap[APosB] := LTmpSlot;
  FSlots[FHeap[APosA]].HeapPos := APosA;
  FSlots[FHeap[APosB]].HeapPos := APosB;
end;

procedure TCoroTimerHeap.SiftUp(AHeapPos: Integer);
var
  LParent: Integer;
begin
  while AHeapPos > 0 do
  begin
    LParent := (AHeapPos - 1) div 2;
    if CompareHeapPos(AHeapPos, LParent) >= 0 then
      Break;
    SwapHeap(AHeapPos, LParent);
    AHeapPos := LParent;
  end;
end;

procedure TCoroTimerHeap.SiftDown(AHeapPos: Integer);
var
  LLeft, LRight, LSmallest: Integer;
begin
  while True do
  begin
    LLeft := AHeapPos * 2 + 1;
    if LLeft >= FCount then
      Break;
    LRight := LLeft + 1;
    LSmallest := LLeft;
    if (LRight < FCount) and (CompareHeapPos(LRight, LLeft) < 0) then
      LSmallest := LRight;
    if CompareHeapPos(AHeapPos, LSmallest) <= 0 then
      Break;
    SwapHeap(AHeapPos, LSmallest);
    AHeapPos := LSmallest;
  end;
end;

function TCoroTimerHeap.AcquireSlot(out ASlotIndex: Integer): Cardinal;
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
      FSlots[I].Generation := 1;
      FSlots[I].HeapPos := -1;
      FSlots[I].NextFree := -1;
      FSlots[I].Active := False;
    end;
  end;

  ASlotIndex := FSlotCount;
  Inc(FSlotCount);
  Result := FSlots[ASlotIndex].Generation;
end;

procedure TCoroTimerHeap.ReleaseSlot(ASlotIndex: Integer);
begin
  FSlots[ASlotIndex].Active := False;
  FSlots[ASlotIndex].HeapPos := -1;
  FSlots[ASlotIndex].Entry.Id := CORO_INVALID_TIMER_ID;
  FSlots[ASlotIndex].Entry.Token := CORO_INVALID_TOKEN;
  FSlots[ASlotIndex].Entry.UserData := nil;

  // Retire the slot before Generation could wrap back to 0.
  if FSlots[ASlotIndex].Generation = High(Cardinal) then
  begin
    FSlots[ASlotIndex].NextFree := -1;
    Exit;
  end;

  Inc(FSlots[ASlotIndex].Generation);
  FSlots[ASlotIndex].NextFree := FFreeHead;
  FFreeHead := ASlotIndex;
end;

procedure TCoroTimerHeap.RemoveAtHeapPos(AHeapPos: Integer);
var
  LRemovedSlot, LLastPos: Integer;
begin
  LRemovedSlot := FHeap[AHeapPos];
  LLastPos := FCount - 1;
  Dec(FCount);

  if AHeapPos < LLastPos then
  begin
    FHeap[AHeapPos] := FHeap[LLastPos];
    FSlots[FHeap[AHeapPos]].HeapPos := AHeapPos;
    if (AHeapPos > 0) and (CompareHeapPos(AHeapPos, (AHeapPos - 1) div 2) < 0) then
      SiftUp(AHeapPos)
    else
      SiftDown(AHeapPos);
  end;

  ReleaseSlot(LRemovedSlot);
end;

function TCoroTimerHeap.Schedule(ADeadlineMs: Int64; const AToken: TCoroWaitToken;
  AUserData: Pointer): TCoroTimerId;
var
  LSlotIndex, LHeapCap: Integer;
  LGen: Cardinal;
begin
  LGen := AcquireSlot(LSlotIndex);
  Inc(FNextOrder);
  Result := MakeTimerId(LSlotIndex, LGen);

  FSlots[LSlotIndex].Entry.Id := Result;
  FSlots[LSlotIndex].Entry.DeadlineMs := ADeadlineMs;
  FSlots[LSlotIndex].Entry.Order := FNextOrder;
  FSlots[LSlotIndex].Entry.Token := AToken;
  FSlots[LSlotIndex].Entry.UserData := AUserData;
  FSlots[LSlotIndex].Active := True;

  LHeapCap := Length(FHeap);
  if FCount >= LHeapCap then
  begin
    if LHeapCap = 0 then
      SetLength(FHeap, 16)
    else
      SetLength(FHeap, LHeapCap * 2);
  end;

  FHeap[FCount] := LSlotIndex;
  FSlots[LSlotIndex].HeapPos := FCount;
  Inc(FCount);
  SiftUp(FCount - 1);
end;

function TCoroTimerHeap.Cancel(ATimerId: TCoroTimerId): Boolean;
var
  LSlotIndex: Integer;
  LGen: Cardinal;
begin
  Result := False;
  if ATimerId = CORO_INVALID_TIMER_ID then
    Exit;

  SplitTimerId(ATimerId, LSlotIndex, LGen);
  if (LGen = 0) or (LSlotIndex < 0) or (LSlotIndex >= FSlotCount) then
    Exit;
  if (not FSlots[LSlotIndex].Active) or (FSlots[LSlotIndex].Generation <> LGen) then
    Exit;

  RemoveAtHeapPos(FSlots[LSlotIndex].HeapPos);
  Result := True;
end;

function TCoroTimerHeap.PeekNextDeadline(out ADeadlineMs: Int64): Boolean;
begin
  if FCount = 0 then
  begin
    ADeadlineMs := 0;
    Result := False;
    Exit;
  end;
  ADeadlineMs := FSlots[FHeap[0]].Entry.DeadlineMs;
  Result := True;
end;

function TCoroTimerHeap.PopDue(ANowMs: Int64; out AEntry: TCoroTimerEntry): Boolean;
var
  LRootSlot: Integer;
begin
  if FCount = 0 then
  begin
    Result := False;
    Exit;
  end;
  LRootSlot := FHeap[0];
  if FSlots[LRootSlot].Entry.DeadlineMs > ANowMs then
  begin
    Result := False;
    Exit;
  end;

  AEntry := FSlots[LRootSlot].Entry;
  RemoveAtHeapPos(0);
  Result := True;
end;

procedure TCoroTimerHeap.Clear;
var
  I: Integer;
begin
  for I := FCount - 1 downto 0 do
    ReleaseSlot(FHeap[I]);
  FCount := 0;
end;

procedure TCoroTimerHeap.Reserve(AMinCapacity: Integer);
var
  LOldSlotLen, I: Integer;
begin
  LOldSlotLen := Length(FSlots);
  if AMinCapacity > LOldSlotLen then
  begin
    SetLength(FSlots, AMinCapacity);
    for I := LOldSlotLen to AMinCapacity - 1 do
    begin
      FSlots[I].Generation := 1;
      FSlots[I].HeapPos := -1;
      FSlots[I].NextFree := -1;
      FSlots[I].Active := False;
    end;
  end;
  if AMinCapacity > Length(FHeap) then
    SetLength(FHeap, AMinCapacity);
end;

end.
