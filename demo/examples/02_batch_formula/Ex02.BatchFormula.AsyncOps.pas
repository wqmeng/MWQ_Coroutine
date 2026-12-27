unit Ex02.BatchFormula.AsyncOps;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  Classes,
  SyncObjs,
  Math,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler;

type
  TFormulaGroup = record
    A: Double;
    B: Double;
    C: Double;
    Value: Double;
  end;
  TFormulaGroupArray = array of TFormulaGroup;

  PBatchFormulaState = ^TBatchFormulaState;
  TBatchFormulaState = record
    WakeEvent: SyncObjs.TEvent;
    Groups: TFormulaGroupArray;
    Remaining: Integer;
    SucceededCount: Integer;
    FailedCount: Integer;
    FirstError: string;
  end;

  TFormulaItemInput = record
    Scheduler: TCoroScheduler;
    Batch: PBatchFormulaState;
    Index: Integer;
  end;

/// <summary>Computes one formula group synchronously (shared for exact verification).</summary>
function ComputeFormulaValue(const AGroup: TFormulaGroup): Double;

/// <summary>Starts the bounded 4-worker pool used by this example.</summary>
procedure StartFormulaPool(AWorkerCount: Integer = 4);

/// <summary>Stops and frees the bounded worker pool cleanly.</summary>
procedure StopFormulaPool;

/// <summary>Submits one formula item onto the bounded worker pool and returns a retained TCoroFuture.</summary>
function StartComputeFormula(ABatch: PBatchFormulaState; AIndex: Integer): TCoroFuture;

/// <summary>Releases a retained TCoroFuture reference safely.</summary>
procedure ReleaseFuture(var AFut: TCoroFuture);

/// <summary>Records one completed item on the owner thread.</summary>
procedure RecordFormulaOk(ABatch: PBatchFormulaState);

/// <summary>Records one failed item on the owner thread.</summary>
procedure RecordFormulaFail(ABatch: PBatchFormulaState; AErr: PCoroErrorSnapshot);

/// <summary>Decrements Remaining and wakes the owner loop when the batch reaches zero.</summary>
procedure FinishFormulaItem(ABatch: PBatchFormulaState);

implementation

type
  PFormulaJob = ^TFormulaJob;
  TFormulaJob = record
    Batch: PBatchFormulaState;
    Index: Integer;
    Future: TCoroFuture;
  end;

  TFormulaWorker = class(TThread)
  protected
    procedure Execute; override;
  public
    constructor Create;
  end;

var
  GLock: SyncObjs.TCriticalSection = nil;
  GWake: SyncObjs.TEvent = nil;
  GQueue: array of PFormulaJob;
  GHead: Integer = 0;
  GTail: Integer = 0;
  GCount: Integer = 0;
  GStop: Integer = 0;
  GWorkers: array of TFormulaWorker;

function ComputeFormulaValue(const AGroup: TFormulaGroup): Double;
var
  I: Integer;
  LAcc: Double;
begin
  // Light repeated math so concurrent workers measurably overlap.
  LAcc := 0.0;
  for I := 1 to 2000 do
    LAcc := LAcc + (Sqrt(Sqr(AGroup.A) + Sqr(AGroup.B)) * Sin(AGroup.C + I * 0.0001));
  Result := LAcc / 2000.0;
end;

constructor TFormulaWorker.Create;
begin
  inherited Create(True);
  FreeOnTerminate := False;
end;

procedure TFormulaWorker.Execute;
var
  LJob: PFormulaJob;
  LVal: Double;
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
        LVal := ComputeFormulaValue(LJob^.Batch^.Groups[LJob^.Index]);
        LJob^.Batch^.Groups[LJob^.Index].Value := LVal;
        LJob^.Future.TrySetSucceeded;
      except
        on E: Exception do
          LJob^.Future.TrySetFailed(CaptureErrorSnapshot(E, 2));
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

procedure StartFormulaPool(AWorkerCount: Integer);
var
  I: Integer;
begin
  if Length(GWorkers) > 0 then
    Exit;
  if AWorkerCount < 1 then
    AWorkerCount := 1;
  GLock := SyncObjs.TCriticalSection.Create;
  GWake := SyncObjs.TEvent.Create(nil, True, False, '');
  SetLength(GQueue, 256);
  GHead := 0;
  GTail := 0;
  GCount := 0;
  GStop := 0;
  SetLength(GWorkers, AWorkerCount);
  for I := 0 to AWorkerCount - 1 do
  begin
    GWorkers[I] := TFormulaWorker.Create;
    GWorkers[I].Start;
  end;
end;

procedure StopFormulaPool;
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

function StartComputeFormula(ABatch: PBatchFormulaState; AIndex: Integer): TCoroFuture;
var
  LJob: PFormulaJob;
begin
  Result := TCoroFuture.Create;
  Result.AddRef;
  New(LJob);
  LJob^.Batch := ABatch;
  LJob^.Index := AIndex;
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

procedure RecordFormulaOk(ABatch: PBatchFormulaState);
begin
  if ABatch <> nil then
    Inc(ABatch^.SucceededCount);
end;

procedure RecordFormulaFail(ABatch: PBatchFormulaState; AErr: PCoroErrorSnapshot);
begin
  if ABatch <> nil then
  begin
    Inc(ABatch^.FailedCount);
    if (ABatch^.FirstError = '') and (AErr <> nil) then
      ABatch^.FirstError := AErr^.Message;
  end;
end;

procedure FinishFormulaItem(ABatch: PBatchFormulaState);
begin
  if ABatch <> nil then
  begin
    Dec(ABatch^.Remaining);
    if (ABatch^.Remaining = 0) and (ABatch^.WakeEvent <> nil) then
      ABatch^.WakeEvent.SetEvent;
  end;
end;

end.
