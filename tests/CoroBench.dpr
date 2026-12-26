program CoroBench;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ELSE}
  {$APPTYPE CONSOLE}
{$ENDIF}

uses
  SysUtils,
  Classes,
  {$IFDEF MSWINDOWS}
  Windows,
  {$ENDIF}
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Clock,
  MWQ.Coroutine.Pool,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.Stats,
  MWQ.Coroutine.Request;

type
  PBenchFrame = ^TBenchFrame;
  TBenchFrame = record
    Scheduler: TCoroScheduler;
    Pool: TCoroBlockPool;
    RemainingYields: Integer;
    PostTimestampUs: Int64;
    LatencyUs: Int64;
    CompletedCounter: PInteger;
    Token: TCoroWaitToken;
    Step: Integer;
  end;

  TInt64Array = array of Int64;
  TBenchFramePtrArray = array of PBenchFrame;
  THandleArray = array of TCoroHandle;

  TBurstProducerThread = class(TThread)
  private
    FEndpoint: TCoroPostEndpoint;
    FFrames: TBenchFramePtrArray;
    FStartIndex: Integer;
    FCount: Integer;
  protected
    procedure Execute; override;
  public
    constructor Create(AEndpoint: TCoroPostEndpoint; const AAllFrames: TBenchFramePtrArray;
      AStartIndex, ACount: Integer);
  end;

var
  GQpcFreq: Int64;

function NowUs: Int64;
{$IFDEF MSWINDOWS}
var
  LCounter: Int64;
begin
  if QueryPerformanceCounter(LCounter) and (GQpcFreq > 0) then
    Result := (LCounter * 1000000) div GQpcFreq
  else
    Result := 0;
end;
{$ELSE}
begin
  Result := 0;
end;
{$ENDIF}

procedure InitTimer;
begin
  {$IFDEF MSWINDOWS}
  if not QueryPerformanceFrequency(GQpcFreq) then
    GQpcFreq := 0;
  {$ELSE}
  GQpcFreq := 0;
  {$ENDIF}
end;

procedure SortInt64(var AValues: TInt64Array; ALo, AHi: Integer);
var
  I, J: Integer;
  LPivot, LTmp: Int64;
begin
  if ALo >= AHi then
    Exit;
  I := ALo;
  J := AHi;
  LPivot := AValues[(ALo + AHi) div 2];
  repeat
    while AValues[I] < LPivot do Inc(I);
    while AValues[J] > LPivot do Dec(J);
    if I <= J then
    begin
      LTmp := AValues[I];
      AValues[I] := AValues[J];
      AValues[J] := LTmp;
      Inc(I);
      Dec(J);
    end;
  until I > J;
  if ALo < J then SortInt64(AValues, ALo, J);
  if I < AHi then SortInt64(AValues, I, AHi);
end;

function Percentile(var AValues: TInt64Array; APct: Double): Int64;
var
  LIdx: Integer;
begin
  if Length(AValues) = 0 then
    Exit(0);
  LIdx := Trunc((Length(AValues) - 1) * APct);
  if LIdx < 0 then
    LIdx := 0
  else if LIdx >= Length(AValues) then
    LIdx := Length(AValues) - 1;
  Result := AValues[LIdx];
end;

function YieldBenchResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PBenchFrame;
begin
  LFrame := PBenchFrame(AFrame);
  if LFrame^.RemainingYields > 0 then
  begin
    Dec(LFrame^.RemainingYields);
    Result := crYielded;
  end
  else
  begin
    if LFrame^.CompletedCounter <> nil then
      Inc(LFrame^.CompletedCounter^);
    Result := crCompleted;
  end;
end;

procedure PooledBenchFinalize(AFrame: Pointer);
var
  LFrame: PBenchFrame;
  LPool: TCoroBlockPool;
begin
  LFrame := PBenchFrame(AFrame);
  LPool := LFrame^.Pool;
  if LPool <> nil then
    LPool.Release(LFrame);
end;

procedure HeapBenchFinalize(AFrame: Pointer);
var
  LFrame: PBenchFrame;
begin
  LFrame := PBenchFrame(AFrame);
  Dispose(LFrame);
end;

function WaitThenCompleteResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PBenchFrame;
begin
  LFrame := PBenchFrame(AFrame);
  Inc(LFrame^.Step);
  if LFrame^.Step = 1 then
  begin
    LFrame^.Scheduler.BeginWait(ACtx^.Handle, LFrame^.Token);
    Result := crSuspended;
  end
  else
  begin
    if LFrame^.PostTimestampUs > 0 then
      LFrame^.LatencyUs := NowUs - LFrame^.PostTimestampUs;
    if LFrame^.CompletedCounter <> nil then
      Inc(LFrame^.CompletedCounter^);
    Result := crCompleted;
  end;
end;

{ TBurstProducerThread }

constructor TBurstProducerThread.Create(AEndpoint: TCoroPostEndpoint;
  const AAllFrames: TBenchFramePtrArray; AStartIndex, ACount: Integer);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FEndpoint := AEndpoint;
  FEndpoint.AddRef;
  FFrames := AAllFrames;
  FStartIndex := AStartIndex;
  FCount := ACount;
end;

procedure TBurstProducerThread.Execute;
var
  I: Integer;
  LFrame: PBenchFrame;
begin
  try
    for I := FStartIndex to FStartIndex + FCount - 1 do
    begin
      LFrame := FFrames[I];
      LFrame^.PostTimestampUs := NowUs;
      FEndpoint.PostWake(LFrame^.Token, wrCompleted);
    end;
  finally
    FEndpoint.Release;
  end;
end;

procedure Bench_YieldThroughput(const ALabel: string; AUsePool: Boolean);
const
  CORO_COUNT = 2000;
  YIELDS_EACH = 50;
var
  LSched: TCoroScheduler;
  LPool: TCoroBlockPool;
  LFrame: PBenchFrame;
  LStats: TCoroStatsSnapshot;
  I, LCompleted: Integer;
  LStartUs, LElapsedUs: Int64;
  LRate: Double;
begin
  LCompleted := 0;
  LSched := TCoroScheduler.Create;
  LPool := nil;
  try
    if AUsePool then
      LPool := TCoroBlockPool.Create(SizeOf(TBenchFrame), CORO_COUNT, False);
    LSched.Reserve(CORO_COUNT + 16, CORO_COUNT + 16, 64, 64);

    // Warmup pass.
    for I := 1 to 64 do
    begin
      if AUsePool then
        LFrame := PBenchFrame(LPool.Acquire)
      else
        New(LFrame);
      FillChar(LFrame^, SizeOf(TBenchFrame), 0);
      LFrame^.Pool := LPool;
      LFrame^.RemainingYields := 4;
      if AUsePool then
        LSched.Spawn(LFrame, YieldBenchResume, PooledBenchFinalize)
      else
        LSched.Spawn(LFrame, YieldBenchResume, HeapBenchFinalize);
    end;
    LSched.Poll(1000, 0);

    LCompleted := 0;
    LStartUs := NowUs;
    for I := 1 to CORO_COUNT do
    begin
      if AUsePool then
        LFrame := PBenchFrame(LPool.Acquire)
      else
        New(LFrame);
      FillChar(LFrame^, SizeOf(TBenchFrame), 0);
      LFrame^.Pool := LPool;
      LFrame^.RemainingYields := YIELDS_EACH;
      LFrame^.CompletedCounter := @LCompleted;
      if AUsePool then
        LSched.Spawn(LFrame, YieldBenchResume, PooledBenchFinalize)
      else
        LSched.Spawn(LFrame, YieldBenchResume, HeapBenchFinalize);
    end;
    LSched.Poll(CORO_COUNT * (YIELDS_EACH + 2), 0);
    LElapsedUs := NowUs - LStartUs;

    LSched.GetStats(LStats);
    if LElapsedUs > 0 then
      LRate := (LStats.StepsExecuted / LElapsedUs) * 1000000.0
    else
      LRate := 0;

    if AUsePool then
      WriteLn(Format('%-26s done=%d steps=%d time=%.2f ms rate=%.0f steps/s slabs=%d inuse=%d',
        [ALabel, LCompleted, LStats.StepsExecuted, LElapsedUs / 1000.0, LRate,
         LPool.SlabCount, LPool.InUseCount]))
    else
      WriteLn(Format('%-26s done=%d steps=%d time=%.2f ms rate=%.0f steps/s',
        [ALabel, LCompleted, LStats.StepsExecuted, LElapsedUs / 1000.0, LRate]));

    if LCompleted <> CORO_COUNT then
      raise Exception.Create(ALabel + ': incomplete frame count');
    if AUsePool and ((LPool.SlabCount <> 1) or (LPool.InUseCount <> 0)) then
      raise Exception.Create(ALabel + ': pool invariant violated');
  finally
    LSched.Free;
    LPool.Free;
  end;
end;

procedure Bench_TimerExpiryStorm;
const
  TIMER_COUNT = 10000;
var
  LSimClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LPool: TCoroBlockPool;
  LFrames: TBenchFramePtrArray;
  LCompleted, I: Integer;
  LStartUs, LElapsedUs: Int64;
  LRate: Double;
begin
  LCompleted := 0;
  SetLength(LFrames, TIMER_COUNT);
  LSimClock := TCoroSimulatedClock.Create(0);
  LSched := TCoroScheduler.Create(nil, LSimClock, True);
  LPool := TCoroBlockPool.Create(SizeOf(TBenchFrame), TIMER_COUNT, False);
  try
    LSched.Reserve(TIMER_COUNT + 16, TIMER_COUNT + 16, 64, TIMER_COUNT + 16);
    for I := 0 to TIMER_COUNT - 1 do
    begin
      LFrames[I] := PBenchFrame(LPool.Acquire);
      FillChar(LFrames[I]^, SizeOf(TBenchFrame), 0);
      LFrames[I]^.Scheduler := LSched;
      LFrames[I]^.Pool := LPool;
      LFrames[I]^.CompletedCounter := @LCompleted;
      LSched.Spawn(LFrames[I], WaitThenCompleteResume, PooledBenchFinalize);
    end;
    LSched.Poll(TIMER_COUNT + 16, 0);

    for I := 0 to TIMER_COUNT - 1 do
      LSched.AttachWaitTimer(LFrames[I]^.Token, 100, tdSimulated);

    // Worst-case synchronized expiry of all 10,000 timers at once.
    LSimClock.SetTimeMs(100);
    LStartUs := NowUs;
    while LCompleted < TIMER_COUNT do
      LSched.Poll(1024, 0);
    LElapsedUs := NowUs - LStartUs;

    if LElapsedUs > 0 then
      LRate := (TIMER_COUNT / LElapsedUs) * 1000000.0
    else
      LRate := 0;

    WriteLn(Format('%-26s done=%d time=%.2f ms rate=%.0f timers/s slabs=%d inuse=%d left_timers=%d',
      ['Timer_ExpiryStorm_10k', LCompleted, LElapsedUs / 1000.0, LRate,
       LPool.SlabCount, LPool.InUseCount, LSched.SimTimerCount]));
    if (LCompleted <> TIMER_COUNT) or (LPool.InUseCount <> 0) or (LSched.SimTimerCount <> 0) then
      raise Exception.Create('Timer_ExpiryStorm_10k invariant violated');
  finally
    LSched.Free;
    LPool.Free;
  end;
end;

procedure Bench_CancelStorm;
const
  CANCEL_COUNT = 10000;
var
  LSimClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LPool: TCoroBlockPool;
  LHandles: THandleArray;
  LFrame: PBenchFrame;
  LToken: TCoroWaitToken;
  I, LCancelled: Integer;
  LStartUs, LElapsedUs: Int64;
  LRate: Double;
begin
  SetLength(LHandles, CANCEL_COUNT);
  LSimClock := TCoroSimulatedClock.Create(0);
  LSched := TCoroScheduler.Create(nil, LSimClock, True);
  LPool := TCoroBlockPool.Create(SizeOf(TBenchFrame), CANCEL_COUNT, False);
  try
    LSched.Reserve(CANCEL_COUNT + 16, CANCEL_COUNT + 16, 64, CANCEL_COUNT + 16);
    for I := 0 to CANCEL_COUNT - 1 do
    begin
      LFrame := PBenchFrame(LPool.Acquire);
      FillChar(LFrame^, SizeOf(TBenchFrame), 0);
      LFrame^.Scheduler := LSched;
      LFrame^.Pool := LPool;
      LHandles[I] := LSched.Spawn(LFrame, WaitThenCompleteResume, PooledBenchFinalize);
    end;
    LSched.Poll(CANCEL_COUNT + 16, 0);

    for I := 0 to CANCEL_COUNT - 1 do
    begin
      LSched.TryGetActiveToken(LHandles[I], LToken);
      LSched.AttachWaitTimer(LToken, 5000, tdSimulated);
    end;

    LCancelled := 0;
    LStartUs := NowUs;
    for I := 0 to CANCEL_COUNT - 1 do
      if LSched.CancelByHandle(LHandles[I]) then
        Inc(LCancelled);
    LElapsedUs := NowUs - LStartUs;

    if LElapsedUs > 0 then
      LRate := (LCancelled / LElapsedUs) * 1000000.0
    else
      LRate := 0;

    WriteLn(Format('%-26s cancelled=%d time=%.2f ms rate=%.0f cancels/s slabs=%d inuse=%d left_timers=%d',
      ['Cancel_Storm_10k', LCancelled, LElapsedUs / 1000.0, LRate,
       LPool.SlabCount, LPool.InUseCount, LSched.SimTimerCount]));
    if (LCancelled <> CANCEL_COUNT) or (LSched.ActiveCount <> 0) or
       (LPool.InUseCount <> 0) or (LSched.SimTimerCount <> 0) then
      raise Exception.Create('Cancel_Storm_10k invariant violated');
  finally
    LSched.Free;
    LPool.Free;
  end;
end;

procedure Bench_CrossThreadBurst;
const
  WORKER_COUNT = 8;
  PER_WORKER = 1000;
  TOTAL = WORKER_COUNT * PER_WORKER;
var
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LPool: TCoroBlockPool;
  LFrames: TBenchFramePtrArray;
  LLatencies: TInt64Array;
  LWorkers: array[0..WORKER_COUNT - 1] of TBurstProducerThread;
  I, LCompleted: Integer;
  LStartUs, LElapsedUs: Int64;
  LRate: Double;
begin
  LCompleted := 0;
  SetLength(LFrames, TOTAL);
  SetLength(LLatencies, TOTAL);
  LSched := TCoroScheduler.Create;
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  LPool := TCoroBlockPool.Create(SizeOf(TBenchFrame), TOTAL, False);
  try
    LSched.Reserve(TOTAL + 16, TOTAL + 16, TOTAL + 16, 64);
    for I := 0 to TOTAL - 1 do
    begin
      LFrames[I] := PBenchFrame(LPool.Acquire);
      FillChar(LFrames[I]^, SizeOf(TBenchFrame), 0);
      LFrames[I]^.Scheduler := LSched;
      LFrames[I]^.Pool := nil; // Keep pointers readable until latencies are harvested.
      LFrames[I]^.CompletedCounter := @LCompleted;
      LSched.Spawn(LFrames[I], WaitThenCompleteResume, nil);
    end;
    LSched.Poll(TOTAL + 16, 0);

    for I := 0 to WORKER_COUNT - 1 do
      LWorkers[I] := TBurstProducerThread.Create(LEndpoint, LFrames, I * PER_WORKER, PER_WORKER);

    LStartUs := NowUs;
    for I := 0 to WORKER_COUNT - 1 do
      LWorkers[I].Start;

    while LCompleted < TOTAL do
      LSched.Poll(512, 0);
    LElapsedUs := NowUs - LStartUs;

    for I := 0 to WORKER_COUNT - 1 do
    begin
      LWorkers[I].WaitFor;
      LWorkers[I].Free;
    end;

    for I := 0 to TOTAL - 1 do
    begin
      LLatencies[I] := LFrames[I]^.LatencyUs;
      LPool.Release(LFrames[I]);
    end;
    SortInt64(LLatencies, 0, TOTAL - 1);

    if LElapsedUs > 0 then
      LRate := (TOTAL / LElapsedUs) * 1000000.0
    else
      LRate := 0;

    WriteLn(Format('%-26s done=%d time=%.2f ms rate=%.0f ops/s p50=%d us p95=%d us p99=%d us slabs=%d inuse=%d',
      ['CrossThread_Burst_8x1k', LCompleted, LElapsedUs / 1000.0, LRate,
       Percentile(LLatencies, 0.50), Percentile(LLatencies, 0.95), Percentile(LLatencies, 0.99),
       LPool.SlabCount, LPool.InUseCount]));
    if (LCompleted <> TOTAL) or (LPool.InUseCount <> 0) or (LPool.SlabCount <> 1) then
      raise Exception.Create('CrossThread_Burst_8x1k invariant violated');
  finally
    LEndpoint.Detach;
    LEndpoint.Release;
    LSched.Free;
    LPool.Free;
  end;
end;

begin
  InitTimer;
  WriteLn('=== MWQ_Coroutine M5 Performance & Stress Demo ===');
  Bench_YieldThroughput('Yield_2k_x50_Pooled', True);
  Bench_YieldThroughput('Yield_2k_x50_HeapNew', False);
  Bench_TimerExpiryStorm;
  Bench_CancelStorm;
  Bench_CrossThreadBurst;
  WriteLn('=== All benchmarks passed ===');
end.
