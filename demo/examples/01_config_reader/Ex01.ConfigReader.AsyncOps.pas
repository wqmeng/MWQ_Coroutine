unit Ex01.ConfigReader.AsyncOps;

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
  PConfigResult = ^TConfigResult;
  TConfigResult = record
    Scheduler: TCoroScheduler;
    WakeEvent: SyncObjs.TEvent;
    Done: Boolean;
    Succeeded: Boolean;
    Content: string;
    ErrorMsg: string;
  end;

  TReadConfigInput = record
    Scheduler: TCoroScheduler;
    FilePath: string;
    ResultPtr: PConfigResult;
  end;

/// <summary>Starts reading AFilePath on a background worker thread and returns a retained TCoroFuture.</summary>
function StartReadConfigFile(const AFilePath: string; AWakeEvent: SyncObjs.TEvent): TCoroFuture;

/// <summary>Releases a retained TCoroFuture reference and clears the variable.</summary>
procedure ReleaseFuture(var AFut: TCoroFuture);

/// <summary>Copies the loaded text payload into the owner-thread result record.</summary>
procedure SaveConfigSuccess(AResult: PConfigResult; APayload: Pointer);

/// <summary>Records the detached error snapshot into the owner-thread result record.</summary>
procedure SaveConfigError(AResult: PConfigResult; AErr: PCoroErrorSnapshot);

/// <summary>Marks the workflow finished and wakes the owner wait loop.</summary>
procedure MarkConfigDone(AResult: PConfigResult);

/// <summary>Waits for any active background reader thread to finish before program exit.</summary>
procedure WaitConfigWorkers;

implementation

type
  PStringPayload = ^string;

  TFileReaderThread = class(TThread)
  private
    FFilePath: string;
    FFuture: TCoroFuture;
    FWakeEvent: SyncObjs.TEvent;
  protected
    procedure Execute; override;
  public
    constructor Create(const AFilePath: string; AFuture: TCoroFuture; AWakeEvent: SyncObjs.TEvent);
  end;

var
  GLastWorker: TFileReaderThread = nil;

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

procedure WaitConfigWorkers;
begin
  if GLastWorker <> nil then
  begin
    GLastWorker.WaitFor;
    FreeAndNil(GLastWorker);
  end;
end;

constructor TFileReaderThread.Create(const AFilePath: string; AFuture: TCoroFuture;
  AWakeEvent: SyncObjs.TEvent);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FFilePath := AFilePath;
  FFuture := AFuture;
  FWakeEvent := AWakeEvent;
end;

procedure TFileReaderThread.Execute;
var
  LStream: TFileStream;
  LBytes: TBytes;
  LSize: Int64;
  LPtr: PStringPayload;
  LText: string;
begin
  try
    if not FileExists(FFilePath) then
      raise EFOpenError.CreateFmt('Config file not found: %s', [FFilePath]);
    LStream := TFileStream.Create(FFilePath, fmOpenRead or fmShareDenyWrite);
    try
      LSize := LStream.Size;
      SetLength(LBytes, Integer(LSize));
      if LSize > 0 then
        LStream.ReadBuffer(LBytes[0], Integer(LSize));
    finally
      LStream.Free;
    end;
    {$IFDEF FPC}
    SetString(LText, PAnsiChar(LBytes), Length(LBytes));
    {$ELSE}
    LText := TEncoding.UTF8.GetString(LBytes);
    {$ENDIF}
    New(LPtr);
    LPtr^ := LText;
    FFuture.TrySetSucceeded(LPtr, ReleaseStringPayload);
  except
    on E: Exception do
      FFuture.TrySetFailed(CaptureErrorSnapshot(E, 1));
  end;
  FFuture.Release;
  if FWakeEvent <> nil then
    FWakeEvent.SetEvent;
end;

function StartReadConfigFile(const AFilePath: string; AWakeEvent: SyncObjs.TEvent): TCoroFuture;
begin
  WaitConfigWorkers;
  Result := TCoroFuture.Create;
  Result.AddRef; // Retained by the worker thread until Execute finishes.
  GLastWorker := TFileReaderThread.Create(AFilePath, Result, AWakeEvent);
  GLastWorker.Start;
end;

procedure ReleaseFuture(var AFut: TCoroFuture);
begin
  if AFut <> nil then
  begin
    AFut.Release;
    AFut := nil;
  end;
end;

procedure SaveConfigSuccess(AResult: PConfigResult; APayload: Pointer);
begin
  if (AResult <> nil) and (APayload <> nil) then
  begin
    AResult^.Succeeded := True;
    AResult^.Content := PStringPayload(APayload)^;
  end;
end;

procedure SaveConfigError(AResult: PConfigResult; AErr: PCoroErrorSnapshot);
begin
  if AResult <> nil then
  begin
    AResult^.Succeeded := False;
    if AErr <> nil then
      AResult^.ErrorMsg := AErr^.ErrorType + ': ' + AErr^.Message
    else
      AResult^.ErrorMsg := 'Unknown read error';
  end;
end;

procedure MarkConfigDone(AResult: PConfigResult);
begin
  if AResult <> nil then
  begin
    AResult^.Done := True;
    if AResult^.WakeEvent <> nil then
      AResult^.WakeEvent.SetEvent;
  end;
end;

end.
