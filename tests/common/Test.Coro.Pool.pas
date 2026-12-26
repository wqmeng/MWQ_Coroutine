unit Test.Coro.Pool;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

/// <summary>Registers and executes all pre-allocated pool and capacity reservation tests.</summary>
procedure RunPoolTests;

implementation

uses
  SysUtils,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Pool,
  MWQ.Coroutine.Scheduler,
  Test.Coro.Runner;

type
  ICountedObj = interface
    ['{7B0AC7B2-6C57-4E91-9A25-3977C40778AB}']
    function GetId: Integer;
  end;

  TCountedObj = class(TInterfacedObject, ICountedObj)
  private
    FId: Integer;
    FCounter: PInteger;
    function GetId: Integer;
  public
    constructor Create(AId: Integer; ACounter: PInteger);
    destructor Destroy; override;
  end;

  PPooledFrame = ^TPooledFrame;
  TPooledFrame = record
    Step: Integer;
    Tag: string;
    Ref: ICountedObj;
    Pool: TCoroBlockPool;
  end;

var
  GPoolDestroyCount: Integer;

constructor TCountedObj.Create(AId: Integer; ACounter: PInteger);
begin
  inherited Create;
  FId := AId;
  FCounter := ACounter;
end;

destructor TCountedObj.Destroy;
begin
  if FCounter <> nil then
    Inc(FCounter^);
  inherited Destroy;
end;

function TCountedObj.GetId: Integer;
begin
  Result := FId;
end;

function PooledFrameResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PPooledFrame;
begin
  LFrame := PPooledFrame(AFrame);
  Inc(LFrame^.Step);
  if LFrame^.Step = 1 then
    Result := crYielded
  else
    Result := crCompleted;
end;

procedure PooledFrameFinalize(AFrame: Pointer);
var
  LFrame: PPooledFrame;
  LPool: TCoroBlockPool;
begin
  LFrame := PPooledFrame(AFrame);
  LPool := LFrame^.Pool;
  Finalize(LFrame^);
  LPool.Release(LFrame);
end;

procedure Pool_FixedCapacity_ReturnsNilWhenExhausted;
var
  LPool: TCoroBlockPool;
  LP1, LP2, LP3: Pointer;
begin
  LPool := TCoroBlockPool.Create(24, 2, False);
  try
    Check(LPool.Capacity = 2, 'Initial capacity must be 2');
    Check(LPool.SlabCount = 1, 'Initial slab count must be 1');

    LP1 := LPool.Acquire;
    LP2 := LPool.Acquire;
    LP3 := LPool.Acquire;
    Check((LP1 <> nil) and (LP2 <> nil) and (LP1 <> LP2), 'First two blocks must be distinct');
    Check(LP3 = nil, 'Non-growing pool must return nil when exhausted');
    Check(LPool.InUseCount = 2, 'InUseCount must be 2');
    Check(LPool.FreeCount = 0, 'FreeCount must be 0');
    Check(LPool.PeakInUseCount = 2, 'PeakInUseCount must be 2');

    LPool.Release(LP1);
    LP3 := LPool.Acquire;
    Check(LP3 = LP1, 'Released block must be reused immediately');
    LPool.Release(LP2);
    LPool.Release(LP3);
    Check(LPool.InUseCount = 0, 'InUseCount must return to 0');
    Check(LPool.SlabCount = 1, 'Steady-state pool must remain at 1 slab');
  finally
    LPool.Free;
  end;
end;

procedure Pool_GrowingSlabs_KeepPointersStable;
var
  LPool: TCoroBlockPool;
  LPtrs: array[0..9] of Pointer;
  I: Integer;
begin
  LPool := TCoroBlockPool.Create(32, 4, True, 4);
  try
    for I := 0 to 9 do
    begin
      LPtrs[I] := LPool.Acquire;
      Check(LPtrs[I] <> nil, 'Growing pool must allocate across slabs');
      PInteger(LPtrs[I])^ := 1000 + I;
    end;

    Check(LPool.SlabCount = 3, 'Expected 3 slabs for 10 blocks with slab size 4');
    Check(LPool.Capacity = 12, 'Expected total capacity 12');

    // Values written before slab growth must remain intact at original addresses.
    for I := 0 to 9 do
      Check(PInteger(LPtrs[I])^ = 1000 + I, 'Block address/content must remain stable across growth');

    for I := 9 downto 0 do
      LPool.Release(LPtrs[I]);
    Check(LPool.InUseCount = 0, 'All blocks must be released');
  finally
    LPool.Free;
  end;
end;

procedure Pool_SchedulerFrames_SteadyStateZeroSlabGrowth;
const
  CYCLES = 1000;
var
  LPool: TCoroBlockPool;
  LSched: TCoroScheduler;
  LFrame: PPooledFrame;
  LHandle: TCoroHandle;
  I: Integer;
begin
  GPoolDestroyCount := 0;
  LPool := TCoroBlockPool.Create(SizeOf(TPooledFrame), 8, False);
  try
    LSched := TCoroScheduler.Create;
    try
      LSched.Reserve(16, 16, 16, 16);
      for I := 1 to CYCLES do
      begin
        LFrame := PPooledFrame(LPool.Acquire);
        Check(LFrame <> nil, 'Steady-state pool acquire must not fail');
        Initialize(LFrame^);
        LFrame^.Step := 0;
        LFrame^.Tag := 'pooled-frame';
        LFrame^.Ref := TCountedObj.Create(I, @GPoolDestroyCount);
        LFrame^.Pool := LPool;

        LHandle := LSched.Spawn(LFrame, PooledFrameResume, PooledFrameFinalize);
        Check(LHandle.Index = 0, 'Sequential reuse must keep slot index 0');
        Check(LSched.Poll(10, 0) = -1, 'Scheduler must return -1 after frame completes');
      end;

      Check(GPoolDestroyCount = CYCLES,
        Format('Expected %d destructors, got %d', [CYCLES, GPoolDestroyCount]));
      Check(LPool.InUseCount = 0, 'Pool must have 0 live blocks after completion');
      Check(LPool.SlabCount = 1, 'Pool must stay on single pre-allocated slab');
      Check(LPool.PeakInUseCount = 1, 'Sequential cycles must peak at 1 block');
    finally
      LSched.Free;
    end;
  finally
    LPool.Free;
  end;
end;

procedure RunPoolTests;
begin
  RunTest('Pool_FixedCapacity_ReturnsNilWhenExhausted', Pool_FixedCapacity_ReturnsNilWhenExhausted);
  RunTest('Pool_GrowingSlabs_KeepPointersStable', Pool_GrowingSlabs_KeepPointersStable);
  RunTest('Pool_SchedulerFrames_SteadyStateZeroSlabGrowth', Pool_SchedulerFrames_SteadyStateZeroSlabGrowth);
end;

end.
