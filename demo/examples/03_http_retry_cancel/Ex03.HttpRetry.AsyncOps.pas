unit Ex03.HttpRetry.AsyncOps;

interface

uses
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  System.Net.HttpClient,
  Winapi.Windows,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler;

type
  PStringPayload = ^string;

  THttpLogProc = procedure(const AMsg: string) of object;

  PHttpRetryCtx = ^THttpRetryCtx;
  THttpRetryCtx = record
    CancelFlag: Integer;
    Done: Boolean;
    Succeeded: Boolean;
    AttemptsUsed: Integer;
    ResponseBody: string;
    ErrorMsg: string;
    OnLog: THttpLogProc;
  end;

  THttpRetryInput = record
    Scheduler: TCoroScheduler;
    Url: string;
    MaxRetry: Integer;
    SimulateFailCount: Integer;
    Ctx: PHttpRetryCtx;
  end;

/// <summary>Starts an async HTTP GET attempt on a background thread and returns a retained TCoroFuture.</summary>
function StartHttpGetAttempt(const AUrl: string; AAttempt, ASimulateFailCount: Integer;
  ACancelFlag: PInteger; AWakeHwnd: HWND; AWakeMsg: Cardinal): TCoroFuture;

/// <summary>Releases a retained TCoroFuture safely.</summary>
procedure ReleaseFuture(var AFut: TCoroFuture);

/// <summary>Returns True when the user requested cancellation.</summary>
function IsRetryCancelled(ACtx: PHttpRetryCtx): Boolean;

/// <summary>Appends a status message to the owner-thread UI log.</summary>
procedure LogRetryStep(ACtx: PHttpRetryCtx; const AMsg: string);

/// <summary>Records the winning HTTP response on the owner thread.</summary>
procedure SaveRetrySuccess(ACtx: PHttpRetryCtx; AAttempt: Integer; APayload: Pointer);

/// <summary>Records final failure details on the owner thread.</summary>
procedure SaveRetryFailure(ACtx: PHttpRetryCtx; const AMsg: string);

/// <summary>Marks the coroutine workflow finished.</summary>
procedure FinishRetryTask(ACtx: PHttpRetryCtx);

/// <summary>Waits for any active HTTP worker threads before form destruction.</summary>
procedure WaitHttpRetryWorkers;

/// <summary>Global wakeup target handle/message configured by the main form.</summary>
procedure SetHttpRetryWakeTarget(AHwnd: HWND; AMsg: Cardinal);

implementation

type
  THttpGetWorker = class(TThread)
  private
    FUrl: string;
    FAttempt: Integer;
    FSimFailCount: Integer;
    FCancelFlag: PInteger;
    FFuture: TCoroFuture;
    FWakeHwnd: HWND;
    FWakeMsg: Cardinal;
  protected
    procedure Execute; override;
  public
    constructor Create(const AUrl: string; AAttempt, ASimFailCount: Integer;
      ACancelFlag: PInteger; AFuture: TCoroFuture; AWakeHwnd: HWND; AWakeMsg: Cardinal);
  end;
  THttpGetWorkerArray = array of THttpGetWorker;

var
  GWorkersLock: TCriticalSection = nil;
  GWorkers: THttpGetWorkerArray;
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

procedure SetHttpRetryWakeTarget(AHwnd: HWND; AMsg: Cardinal);
begin
  GWakeHwnd := AHwnd;
  GWakeMsg := AMsg;
end;

procedure ReapFinishedWorkers;
var
  I, LKeep: Integer;
  LToFree: array of THttpGetWorker;
begin
  LToFree := nil;
  GWorkersLock.Enter;
  try
    LKeep := 0;
    for I := 0 to Length(GWorkers) - 1 do
    begin
      if GWorkers[I].Finished then
      begin
        SetLength(LToFree, Length(LToFree) + 1);
        LToFree[High(LToFree)] := GWorkers[I];
      end
      else
      begin
        GWorkers[LKeep] := GWorkers[I];
        Inc(LKeep);
      end;
    end;
    SetLength(GWorkers, LKeep);
  finally
    GWorkersLock.Leave;
  end;
  for I := 0 to Length(LToFree) - 1 do
  begin
    LToFree[I].WaitFor;
    LToFree[I].Free;
  end;
end;

procedure WaitHttpRetryWorkers;
var
  LAll: THttpGetWorkerArray;
  I: Integer;
begin
  if GWorkersLock = nil then
    Exit;
  GWorkersLock.Enter;
  try
    LAll := GWorkers;
    GWorkers := nil;
  finally
    GWorkersLock.Leave;
  end;
  for I := 0 to Length(LAll) - 1 do
  begin
    LAll[I].WaitFor;
    LAll[I].Free;
  end;
end;

constructor THttpGetWorker.Create(const AUrl: string; AAttempt, ASimFailCount: Integer;
  ACancelFlag: PInteger; AFuture: TCoroFuture; AWakeHwnd: HWND; AWakeMsg: Cardinal);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FUrl := AUrl;
  FAttempt := AAttempt;
  FSimFailCount := ASimFailCount;
  FCancelFlag := ACancelFlag;
  FFuture := AFuture;
  FWakeHwnd := AWakeHwnd;
  FWakeMsg := AWakeMsg;
end;

procedure THttpGetWorker.Execute;
var
  LClient: THTTPClient;
  LResp: IHTTPResponse;
  LPtr: PStringPayload;
  I: Integer;
begin
  try
    // Brief cooperative delay to demonstrate non-blocking UI & live Cancel.
    for I := 1 to 5 do
    begin
      if (FCancelFlag <> nil) and (TInterlocked.CompareExchange(FCancelFlag^, 0, 0) <> 0) then
      begin
        FFuture.TrySetCancelled;
        Exit;
      end;
      Sleep(50);
    end;

    if FAttempt <= FSimFailCount then
      raise Exception.CreateFmt('Simulated transient HTTP failure on attempt %d', [FAttempt]);

    LClient := THTTPClient.Create;
    try
      LClient.ConnectionTimeout := 3000;
      LClient.ResponseTimeout := 3000;
      LResp := LClient.Get(FUrl);
      if (LResp.StatusCode < 200) or (LResp.StatusCode >= 300) then
        raise Exception.CreateFmt('HTTP %d %s', [LResp.StatusCode, LResp.StatusText]);
      New(LPtr);
      LPtr^ := LResp.ContentAsString(TEncoding.UTF8);
      FFuture.TrySetSucceeded(LPtr, ReleaseStringPayload);
    finally
      LClient.Free;
    end;
  except
    on E: Exception do
      FFuture.TrySetFailed(CaptureErrorSnapshot(E, 3));
  end;
  FFuture.Release;
  if (FWakeHwnd <> 0) and (FWakeMsg <> 0) then
    PostMessage(FWakeHwnd, FWakeMsg, 0, 0);
end;

function StartHttpGetAttempt(const AUrl: string; AAttempt, ASimulateFailCount: Integer;
  ACancelFlag: PInteger; AWakeHwnd: HWND; AWakeMsg: Cardinal): TCoroFuture;
var
  LWorker: THttpGetWorker;
begin
  ReapFinishedWorkers;
  Result := TCoroFuture.Create;
  Result.AddRef;
  LWorker := THttpGetWorker.Create(AUrl, AAttempt, ASimulateFailCount,
    ACancelFlag, Result, AWakeHwnd, AWakeMsg);
  GWorkersLock.Enter;
  try
    SetLength(GWorkers, Length(GWorkers) + 1);
    GWorkers[High(GWorkers)] := LWorker;
  finally
    GWorkersLock.Leave;
  end;
  LWorker.Start;
end;

procedure ReleaseFuture(var AFut: TCoroFuture);
begin
  if AFut <> nil then
  begin
    AFut.Release;
    AFut := nil;
  end;
end;

function IsRetryCancelled(ACtx: PHttpRetryCtx): Boolean;
begin
  Result := (ACtx <> nil) and (TInterlocked.CompareExchange(ACtx^.CancelFlag, 0, 0) <> 0);
end;

procedure LogRetryStep(ACtx: PHttpRetryCtx; const AMsg: string);
begin
  if (ACtx <> nil) and Assigned(ACtx^.OnLog) then
    ACtx^.OnLog(AMsg);
end;

procedure SaveRetrySuccess(ACtx: PHttpRetryCtx; AAttempt: Integer; APayload: Pointer);
begin
  if ACtx <> nil then
  begin
    ACtx^.Succeeded := True;
    ACtx^.AttemptsUsed := AAttempt;
    if APayload <> nil then
      ACtx^.ResponseBody := PStringPayload(APayload)^
    else
      ACtx^.ResponseBody := '';
  end;
end;

procedure SaveRetryFailure(ACtx: PHttpRetryCtx; const AMsg: string);
begin
  if ACtx <> nil then
  begin
    ACtx^.Succeeded := False;
    ACtx^.ErrorMsg := AMsg;
  end;
end;

procedure FinishRetryTask(ACtx: PHttpRetryCtx);
begin
  if ACtx <> nil then
  begin
    ACtx^.Done := True;
    if (GWakeHwnd <> 0) and (GWakeMsg <> 0) then
      PostMessage(GWakeHwnd, GWakeMsg, 0, 0);
  end;
end;

initialization
  GWorkersLock := TCriticalSection.Create;

finalization
  WaitHttpRetryWorkers;
  FreeAndNil(GWorkersLock);

end.
