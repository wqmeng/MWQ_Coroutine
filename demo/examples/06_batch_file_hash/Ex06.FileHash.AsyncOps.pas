unit Ex06.FileHash.AsyncOps;

interface

uses
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  System.Hash,
  Winapi.Windows,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler;

type
  PStringPayload = ^string;

  TFileHashItem = record
    FilePath: string;
    Sha256: string;
    ErrorMsg: string;
    Succeeded: Boolean;
  end;
  TFileHashItemArray = array of TFileHashItem;

  PBatchHashState = ^TBatchHashState;
  TBatchHashState = record
    Items: TFileHashItemArray;
    Remaining: Integer;
    Completed: Integer;
    SucceededCount: Integer;
    FailedCount: Integer;
    CancelFlag: Integer;
  end;

  THashFileInput = record
    Scheduler: TCoroScheduler;
    Batch: PBatchHashState;
    Index: Integer;
  end;

/// <summary>Configures the host window message used to wake TCoroScheduler.Poll.</summary>
procedure SetFileHashWakeTarget(AHwnd: HWND; AMsg: Cardinal);

/// <summary>Starts the bounded 4-worker SHA-256 hashing pool.</summary>
procedure StartHashPool(AWorkerCount: Integer = 4);

/// <summary>Stops and frees the hashing pool cleanly.</summary>
procedure StopHashPool;

/// <summary>Submits one file for SHA-256 hashing and returns a retained TCoroFuture.</summary>
function StartHashFile(ABatch: PBatchHashState; AIndex: Integer): TCoroFuture;

/// <summary>Releases a retained TCoroFuture safely.</summary>
procedure ReleaseFuture(var AFut: TCoroFuture);

/// <summary>Returns True when the user requested batch cancellation.</summary>
function IsHashCancelled(ABatch: PBatchHashState): Boolean;

/// <summary>Stores the computed SHA-256 hex digest on the owner thread.</summary>
procedure RecordHashSuccess(ABatch: PBatchHashState; AIndex: Integer; APayload: Pointer);

/// <summary>Stores the error or cancellation message on the owner thread.</summary>
procedure RecordHashError(ABatch: PBatchHashState; AIndex: Integer; const AMsg: string);

/// <summary>Updates progress counters and notifies the host window.</summary>
procedure FinishHashItem(ABatch: PBatchHashState);

implementation

type
  PHashJob = ^THashJob;
  THashJob = record
    Batch: PBatchHashState;
    Index: Integer;
    Future: TCoroFuture;
  end;
  THashJobArray = array of PHashJob;

  THashWorker = class(TThread)
  protected
    procedure Execute; override;
  public
    constructor Create;
  end;

var
  GLock: TCriticalSection = nil;
  GWake: TEvent = nil;
  GQueue: THashJobArray;
  GHead: Integer = 0;
  GTail: Integer = 0;
  GCount: Integer = 0;
  GStop: Integer = 0;
  GWorkers: array of THashWorker;
  GWakeHwnd: HWND = 0;
  GWakeMsg: Cardinal = 0;

procedure ReleaseStringPayload(APayload: Pointer);
var
  LPtr: PStringPayload;
begin
  if APayload <> nil then
  begin
    LPtr := PStringPayload(APayload);
    Finalize(LPtr^);
    FreeMem(LPtr);
  end;
end;

procedure SetFileHashWakeTarget(AHwnd: HWND; AMsg: Cardinal);
begin
  GWakeHwnd := AHwnd;
  GWakeMsg := AMsg;
end;

constructor THashWorker.Create;
begin
  inherited Create(True);
  FreeOnTerminate := False;
end;

procedure THashWorker.Execute;
var
  LJob: PHashJob;
  LPtr: PStringPayload;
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
        if TInterlocked.CompareExchange(LJob^.Batch^.CancelFlag, 0, 0) <> 0 then
          LJob^.Future.TrySetCancelled
        else
        begin
          New(LPtr);
          LPtr^ := THashSHA2.GetHashStringFromFile(LJob^.Batch^.Items[LJob^.Index].FilePath);
          LJob^.Future.TrySetSucceeded(LPtr, ReleaseStringPayload);
        end;
      except
        on E: Exception do
          LJob^.Future.TrySetFailed(CaptureErrorSnapshot(E, 30));
      end;
      LJob^.Future.Release;
      Dispose(LJob);
      if (GWakeHwnd <> 0) and (GWakeMsg <> 0) then
        PostMessage(GWakeHwnd, GWakeMsg, 0, 0);
      Continue;
    end;

    if GStop <> 0 then
      Break;
    GWake.WaitFor(5);
  end;
end;

procedure StartHashPool(AWorkerCount: Integer);
var
  I: Integer;
begin
  if Length(GWorkers) > 0 then
    Exit;
  if AWorkerCount < 1 then
    AWorkerCount := 1;
  GLock := TCriticalSection.Create;
  GWake := TEvent.Create(nil, True, False, '');
  SetLength(GQueue, 256);
  GHead := 0;
  GTail := 0;
  GCount := 0;
  GStop := 0;
  SetLength(GWorkers, AWorkerCount);
  for I := 0 to AWorkerCount - 1 do
  begin
    GWorkers[I] := THashWorker.Create;
    GWorkers[I].Start;
  end;
end;

procedure StopHashPool;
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

procedure GrowQueueLocked;
var
  LNew: THashJobArray;
  I, LOldCap: Integer;
begin
  LOldCap := Length(GQueue);
  SetLength(LNew, LOldCap * 2);
  for I := 0 to GCount - 1 do
    LNew[I] := GQueue[(GHead + I) mod LOldCap];
  GQueue := LNew;
  GHead := 0;
  GTail := GCount;
end;

function StartHashFile(ABatch: PBatchHashState; AIndex: Integer): TCoroFuture;
var
  LJob: PHashJob;
begin
  Result := TCoroFuture.Create;
  Result.AddRef;
  New(LJob);
  LJob^.Batch := ABatch;
  LJob^.Index := AIndex;
  LJob^.Future := Result;

  GLock.Enter;
  try
    if GCount >= Length(GQueue) then
      GrowQueueLocked;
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

function IsHashCancelled(ABatch: PBatchHashState): Boolean;
begin
  Result := (ABatch <> nil) and (TInterlocked.CompareExchange(ABatch^.CancelFlag, 0, 0) <> 0);
end;

procedure RecordHashSuccess(ABatch: PBatchHashState; AIndex: Integer; APayload: Pointer);
begin
  if ABatch <> nil then
  begin
    ABatch^.Items[AIndex].Succeeded := True;
    if APayload <> nil then
      ABatch^.Items[AIndex].Sha256 := PStringPayload(APayload)^;
    Inc(ABatch^.SucceededCount);
  end;
end;

procedure RecordHashError(ABatch: PBatchHashState; AIndex: Integer; const AMsg: string);
begin
  if ABatch <> nil then
  begin
    ABatch^.Items[AIndex].Succeeded := False;
    ABatch^.Items[AIndex].ErrorMsg := AMsg;
    Inc(ABatch^.FailedCount);
  end;
end;

procedure FinishHashItem(ABatch: PBatchHashState);
begin
  if ABatch <> nil then
  begin
    Inc(ABatch^.Completed);
    Dec(ABatch^.Remaining);
    if (ABatch^.Remaining = 0) and (GWakeHwnd <> 0) and (GWakeMsg <> 0) then
      PostMessage(GWakeHwnd, GWakeMsg, 0, 0);
  end;
end;

end.
