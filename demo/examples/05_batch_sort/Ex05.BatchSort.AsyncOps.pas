unit Ex05.BatchSort.AsyncOps;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  Classes,
  SyncObjs,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler;

type
  TStringChunk = array of string;
  TChunkArray = array of TStringChunk;

  PBatchSortState = ^TBatchSortState;
  TBatchSortState = record
    WakeEvent: SyncObjs.TEvent;
    Chunks: TChunkArray;
    Remaining: Integer;
    SucceededCount: Integer;
    FailedCount: Integer;
    FirstError: string;
  end;

  TSortChunkInput = record
    Scheduler: TCoroScheduler;
    Batch: PBatchSortState;
    ChunkIndex: Integer;
  end;

/// <summary>Starts the bounded 4-worker sort pool.</summary>
procedure StartSortPool(AWorkerCount: Integer = 4);

/// <summary>Stops and frees the bounded sort pool.</summary>
procedure StopSortPool;

/// <summary>Submits one string chunk for background sorting and returns a retained TCoroFuture.</summary>
function StartSortChunk(ABatch: PBatchSortState; AChunkIndex: Integer): TCoroFuture;

/// <summary>Releases a retained TCoroFuture reference safely.</summary>
procedure ReleaseFuture(var AFut: TCoroFuture);

/// <summary>Records one sorted chunk completion on the owner thread.</summary>
procedure RecordSortOk(ABatch: PBatchSortState);

/// <summary>Records one chunk sort failure on the owner thread.</summary>
procedure RecordSortFail(ABatch: PBatchSortState; AErr: PCoroErrorSnapshot);

/// <summary>Decrements Remaining and wakes the owner loop when all chunks finish.</summary>
procedure FinishSortChunk(ABatch: PBatchSortState);

implementation

type
  PSortJob = ^TSortJob;
  TSortJob = record
    Batch: PBatchSortState;
    ChunkIndex: Integer;
    Future: TCoroFuture;
  end;

  TSortWorker = class(TThread)
  protected
    procedure Execute; override;
  public
    constructor Create;
  end;

var
  GLock: SyncObjs.TCriticalSection = nil;
  GWake: SyncObjs.TEvent = nil;
  GQueue: array of PSortJob;
  GHead: Integer = 0;
  GTail: Integer = 0;
  GCount: Integer = 0;
  GStop: Integer = 0;
  GWorkers: array of TSortWorker;

procedure QuickSortChunk(var AItems: TStringChunk; ALo, AHi: Integer);
var
  I, J: Integer;
  LPivot, LTmp: string;
begin
  I := ALo;
  J := AHi;
  LPivot := AItems[(ALo + AHi) shr 1];
  repeat
    while CompareStr(AItems[I], LPivot) < 0 do
      Inc(I);
    while CompareStr(AItems[J], LPivot) > 0 do
      Dec(J);
    if I <= J then
    begin
      if I <> J then
      begin
        LTmp := AItems[I];
        AItems[I] := AItems[J];
        AItems[J] := LTmp;
      end;
      Inc(I);
      Dec(J);
    end;
  until I > J;
  if ALo < J then
    QuickSortChunk(AItems, ALo, J);
  if I < AHi then
    QuickSortChunk(AItems, I, AHi);
end;

constructor TSortWorker.Create;
begin
  inherited Create(True);
  FreeOnTerminate := False;
end;

procedure TSortWorker.Execute;
var
  LJob: PSortJob;
  LLen: Integer;
begin
  while True do
  begin
    LJob := nil;
    GLock.Enter;
    try
      if GCount > 0 then
      begin
        LJob := GQueue[GHead];
        GQueue[GHead] := nil;
        GHead := (GHead + 1) mod Length(GQueue);
        Dec(GCount);
        if GCount = 0 then
          GWake.ResetEvent;
      end;
    finally
      GLock.Leave;
    end;

    if LJob <> nil then
    begin
      try
        LLen := Length(LJob^.Batch^.Chunks[LJob^.ChunkIndex]);
        if LLen > 1 then
          QuickSortChunk(LJob^.Batch^.Chunks[LJob^.ChunkIndex], 0, LLen - 1);
        LJob^.Future.TrySetSucceeded;
      except
        on E: Exception do
          LJob^.Future.TrySetFailed(CaptureErrorSnapshot(E, 3));
      end;
      LJob^.Future.Release;
      Dispose(LJob);
      Continue;
    end;

    if GStop <> 0 then
      Break;
    GWake.WaitFor(5);
  end;
end;

procedure StartSortPool(AWorkerCount: Integer);
var
  I: Integer;
begin
  if Length(GWorkers) > 0 then
    Exit;
  if AWorkerCount < 1 then
    AWorkerCount := 1;
  GLock := SyncObjs.TCriticalSection.Create;
  GWake := SyncObjs.TEvent.Create(nil, True, False, '');
  SetLength(GQueue, 64);
  GHead := 0;
  GTail := 0;
  GCount := 0;
  GStop := 0;
  SetLength(GWorkers, AWorkerCount);
  for I := 0 to AWorkerCount - 1 do
  begin
    GWorkers[I] := TSortWorker.Create;
    GWorkers[I].Start;
  end;
end;

procedure StopSortPool;
var
  I: Integer;
begin
  if Length(GWorkers) = 0 then
    Exit;
  GStop := 1;
  GWake.SetEvent;
  for I := 0 to Length(GWorkers) - 1 do
  begin
    GWorkers[I].WaitFor;
    GWorkers[I].Free;
  end;
  GWorkers := nil;
  GQueue := nil;
  FreeAndNil(GWake);
  FreeAndNil(GLock);
end;

function StartSortChunk(ABatch: PBatchSortState; AChunkIndex: Integer): TCoroFuture;
var
  LJob: PSortJob;
begin
  Result := TCoroFuture.Create;
  Result.AddRef;
  New(LJob);
  LJob^.Batch := ABatch;
  LJob^.ChunkIndex := AChunkIndex;
  LJob^.Future := Result;

  GLock.Enter;
  try
    GQueue[GTail] := LJob;
    GTail := (GTail + 1) mod Length(GQueue);
    Inc(GCount);
    GWake.SetEvent;
  finally
    GLock.Leave;
  end;
end;

procedure ReleaseFuture(var AFut: TCoroFuture);
begin
  if AFut <> nil then
  begin
    AFut.Release;
    AFut := nil;
  end;
end;

procedure RecordSortOk(ABatch: PBatchSortState);
begin
  if ABatch <> nil then
    Inc(ABatch^.SucceededCount);
end;

procedure RecordSortFail(ABatch: PBatchSortState; AErr: PCoroErrorSnapshot);
begin
  if ABatch <> nil then
  begin
    Inc(ABatch^.FailedCount);
    if (ABatch^.FirstError = '') and (AErr <> nil) then
      ABatch^.FirstError := AErr^.Message;
  end;
end;

procedure FinishSortChunk(ABatch: PBatchSortState);
begin
  if ABatch <> nil then
  begin
    Dec(ABatch^.Remaining);
    if (ABatch^.Remaining = 0) and (ABatch^.WakeEvent <> nil) then
      ABatch^.WakeEvent.SetEvent;
  end;
end;

end.
