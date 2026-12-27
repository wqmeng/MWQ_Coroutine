program BatchSort;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ELSE}
  {$APPTYPE CONSOLE}
{$ENDIF}

uses
  SysUtils,
  Classes,
  SyncObjs,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Scheduler,
  Ex05.BatchSort.AsyncOps,
  Ex05.BatchSort.Workflow;

const
  CHUNK_COUNT = 8;
  ITEMS_PER_CHUNK = 2500;

procedure OnSchedWake(AUserData: Pointer);
begin
  if AUserData <> nil then
    SyncObjs.TEvent(AUserData).SetEvent;
end;

function NowMs: Int64;
begin
  {$IFDEF FPC}
  Result := Int64(SysUtils.GetTickCount64 and UInt64(High(Int64)));
  {$ELSE}
  Result := Int64(TThread.GetTickCount64 and UInt64(High(Int64)));
  {$ENDIF}
end;

function MergeSortedChunks(const AChunks: TChunkArray): TStringChunk;
var
  LCursors: array of Integer;
  LTotal, LOut, C, LBest: Integer;
begin
  LTotal := 0;
  SetLength(LCursors, Length(AChunks));
  for C := 0 to Length(AChunks) - 1 do
  begin
    LCursors[C] := 0;
    Inc(LTotal, Length(AChunks[C]));
  end;
  Result := nil;
  SetLength(Result, LTotal);
  for LOut := 0 to LTotal - 1 do
  begin
    LBest := -1;
    for C := 0 to Length(AChunks) - 1 do
    begin
      if LCursors[C] >= Length(AChunks[C]) then
        Continue;
      if (LBest < 0) or
         (CompareStr(AChunks[C][LCursors[C]], AChunks[LBest][LCursors[LBest]]) < 0) then
        LBest := C;
    end;
    Result[LOut] := AChunks[LBest][LCursors[LBest]];
    Inc(LCursors[LBest]);
  end;
end;

var
  LSched: TCoroScheduler;
  LWakeEv: SyncObjs.TEvent;
  LBatch: TBatchSortState;
  LIn: TSortChunkInput;
  LMerged: TStringChunk;
  C, I: Integer;
  LSeed: Cardinal;
  LT0, LT1: Int64;
begin
  StartSortPool(4);
  LSched := TCoroScheduler.Create;
  LWakeEv := SyncObjs.TEvent.Create(nil, False, False, '');
  try
    FillChar(LBatch, SizeOf(LBatch), 0);
    LBatch.WakeEvent := LWakeEv;
    LBatch.Remaining := CHUNK_COUNT;
    SetLength(LBatch.Chunks, CHUNK_COUNT);
    LSeed := 1234567;
    for C := 0 to CHUNK_COUNT - 1 do
    begin
      SetLength(LBatch.Chunks[C], ITEMS_PER_CHUNK);
      for I := 0 to ITEMS_PER_CHUNK - 1 do
      begin
        LSeed := Cardinal((UInt64(LSeed) * 1664525 + 1013904223) and $FFFFFFFF);
        LBatch.Chunks[C][I] := Format('KEY_%0.8X_%0.5d', [LSeed, C * ITEMS_PER_CHUNK + I]);
      end;
    end;

    LSched.SetWakeupCallback(OnSchedWake, LWakeEv);
    LSched.Reserve(CHUNK_COUNT + 8, CHUNK_COUNT * 2, CHUNK_COUNT * 2, 16);

    LT0 := NowMs;
    for C := 0 to CHUNK_COUNT - 1 do
    begin
      FillChar(LIn, SizeOf(LIn), 0);
      LIn.Scheduler := LSched;
      LIn.Batch := @LBatch;
      LIn.ChunkIndex := C;
      SpawnSortChunkWorkflow(LIn);
    end;

    while (LBatch.Remaining > 0) or (LSched.ActiveCount > 0) or
          (LSched.ReadyCount > 0) or (LSched.InboxPendingCount > 0) do
    begin
      LSched.Poll(64, 0);
      if (LBatch.Remaining > 0) and (LSched.ReadyCount = 0) and (LSched.InboxPendingCount = 0) then
        LWakeEv.WaitFor(10);
    end;

    if (LBatch.FailedCount > 0) or (LBatch.SucceededCount <> CHUNK_COUNT) then
    begin
      WriteLn('FAIL sort error: ' + LBatch.FirstError);
      Halt(1);
    end;

    // K-way merge all sorted chunks on the owner thread.
    LMerged := MergeSortedChunks(LBatch.Chunks);
    LT1 := NowMs;

    for I := 1 to Length(LMerged) - 1 do
      if CompareStr(LMerged[I - 1], LMerged[I]) > 0 then
      begin
        WriteLn(Format('FAIL order broken at %d: %s > %s', [I, LMerged[I - 1], LMerged[I]]));
        Halt(1);
      end;

    WriteLn(Format('Sorted and merged %d strings (%d chunks) in %d ms',
      [Length(LMerged), CHUNK_COUNT, LT1 - LT0]));
    WriteLn('  First: ' + LMerged[0]);
    WriteLn('  Last : ' + LMerged[High(LMerged)]);
    WriteLn('PASS Ex05 BatchSort');
  finally
    StopSortPool;
    LWakeEv.Free;
    LSched.Free;
  end;
end.
