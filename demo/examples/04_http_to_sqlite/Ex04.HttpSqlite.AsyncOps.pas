unit Ex04.HttpSqlite.AsyncOps;

interface

uses
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  System.JSON,
  System.Net.HttpClient,
  Winapi.Windows,
  Winapi.WinSock2,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.SqliteNative;

type
  PStringPayload = ^string;

  /// <summary>Tiny offline loopback HTTP/1.1 JSON server so this example runs with zero internet access.</summary>
  TLocalJsonServer = class(TThread)
  private
    FListenSock: TSocket;
    FPort: Word;
    FStopFlag: Integer;
  protected
    procedure Execute; override;
  public
    constructor Create;
    destructor Destroy; override;
    procedure StopServer;
    property Port: Word read FPort;
  end;

  THttpSqliteCtx = record
    Done: Boolean;
    Succeeded: Boolean;
    JsonText: string;
    SavedRowsText: string;
    ErrorMsg: string;
  end;
  PHttpSqliteCtx = ^THttpSqliteCtx;

  THttpToSqliteInput = record
    Scheduler: TCoroScheduler;
    Url: string;
    DbPath: string;
    SqliteDllPath: string;
    Ctx: PHttpSqliteCtx;
  end;

/// <summary>Stage 1: Fetches JSON from AUrl on a background thread.</summary>
function StartFetchJson(const AUrl: string): TCoroFuture;

/// <summary>Stage 2: Parses JSON text, inserts a row into native SQLite3, and reads back recent rows.</summary>
function StartSaveJsonToSqlite(const ADbPath, ASqliteDllPath: string;
  AJsonPayload: Pointer): TCoroFuture;

/// <summary>Releases a retained TCoroFuture safely.</summary>
procedure ReleaseFuture(var AFut: TCoroFuture);

/// <summary>Records the saved SQLite rows text on the owner thread.</summary>
procedure RecordPipelineSuccess(ACtx: PHttpSqliteCtx; APayload: Pointer);

/// <summary>Records an error message on the owner thread.</summary>
procedure RecordPipelineError(ACtx: PHttpSqliteCtx; const AStage: string; AErr: PCoroErrorSnapshot);

/// <summary>Marks the pipeline finished and notifies the UI wake target.</summary>
procedure FinishPipelineTask(ACtx: PHttpSqliteCtx);

/// <summary>Configures the host window message used to wake TCoroScheduler.Poll.</summary>
procedure SetHttpSqliteWakeTarget(AHwnd: HWND; AMsg: Cardinal);

/// <summary>Waits for all background worker threads before shutdown.</summary>
procedure WaitHttpSqliteWorkers;

implementation

type
  TWorkerArray = array of TThread;

var
  GWorkersLock: TCriticalSection = nil;
  GWorkers: TWorkerArray;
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

procedure SetHttpSqliteWakeTarget(AHwnd: HWND; AMsg: Cardinal);
begin
  GWakeHwnd := AHwnd;
  GWakeMsg := AMsg;
end;

procedure TrackWorker(AThread: TThread);
begin
  GWorkersLock.Enter;
  try
    SetLength(GWorkers, Length(GWorkers) + 1);
    GWorkers[High(GWorkers)] := AThread;
  finally
    GWorkersLock.Leave;
  end;
end;

procedure ReapWorkers;
var
  I, LKeep: Integer;
  LDone: array of TThread;
begin
  LDone := nil;
  GWorkersLock.Enter;
  try
    LKeep := 0;
    for I := 0 to Length(GWorkers) - 1 do
    begin
      if GWorkers[I].Finished then
      begin
        SetLength(LDone, Length(LDone) + 1);
        LDone[High(LDone)] := GWorkers[I];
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
  for I := 0 to Length(LDone) - 1 do
  begin
    LDone[I].WaitFor;
    LDone[I].Free;
  end;
end;

procedure WaitHttpSqliteWorkers;
var
  LAll: TWorkerArray;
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

{ TLocalJsonServer }

constructor TLocalJsonServer.Create;
var
  LWsa: TWSAData;
  LAddr: TSockAddrIn;
  LLen: Integer;
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FStopFlag := 0;
  WSAStartup($0202, LWsa);
  FListenSock := socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  FillChar(LAddr, SizeOf(LAddr), 0);
  LAddr.sin_family := AF_INET;
  LAddr.sin_addr.S_addr := inet_addr('127.0.0.1');
  LAddr.sin_port := 0;
  bind(FListenSock, TSockAddr(LAddr), SizeOf(LAddr));
  listen(FListenSock, 8);
  LLen := SizeOf(LAddr);
  getsockname(FListenSock, TSockAddr(LAddr), LLen);
  FPort := ntohs(LAddr.sin_port);
end;

destructor TLocalJsonServer.Destroy;
begin
  StopServer;
  inherited Destroy;
end;

procedure TLocalJsonServer.StopServer;
begin
  if TInterlocked.Exchange(FStopFlag, 1) = 0 then
  begin
    if FListenSock <> INVALID_SOCKET then
    begin
      closesocket(FListenSock);
      FListenSock := INVALID_SOCKET;
    end;
  end;
end;

procedure TLocalJsonServer.Execute;
var
  LClient: TSocket;
  LBuf: array[0..1023] of AnsiChar;
  LBody, LResp: AnsiString;
begin
  while TInterlocked.CompareExchange(FStopFlag, 0, 0) = 0 do
  begin
    LClient := accept(FListenSock, nil, nil);
    if LClient = INVALID_SOCKET then
      Break;
    try
      recv(LClient, LBuf[0], SizeOf(LBuf), 0);
      LBody := '{"symbol":"AAPL","price":192.45,"note":"offline loopback quote"}';
      LResp := 'HTTP/1.1 200 OK'#13#10 +
        'Content-Type: application/json'#13#10 +
        'Content-Length: ' + AnsiString(IntToStr(Length(LBody))) + #13#10 +
        'Connection: close'#13#10#13#10 + LBody;
      send(LClient, PAnsiChar(LResp)^, Length(LResp), 0);
    finally
      closesocket(LClient);
    end;
  end;
end;

type
  TFetchJsonThread = class(TThread)
  private
    FUrl: string;
    FFuture: TCoroFuture;
  protected
    procedure Execute; override;
  public
    constructor Create(const AUrl: string; AFuture: TCoroFuture);
  end;

  TSaveSqliteThread = class(TThread)
  private
    FDbPath: string;
    FSqliteDll: string;
    FJson: string;
    FFuture: TCoroFuture;
  protected
    procedure Execute; override;
  public
    constructor Create(const ADbPath, ASqliteDll, AJson: string; AFuture: TCoroFuture);
  end;

constructor TFetchJsonThread.Create(const AUrl: string; AFuture: TCoroFuture);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FUrl := AUrl;
  FFuture := AFuture;
end;

procedure TFetchJsonThread.Execute;
var
  LClient: THTTPClient;
  LResp: IHTTPResponse;
  LPtr: PStringPayload;
begin
  try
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
      FFuture.TrySetFailed(CaptureErrorSnapshot(E, 10));
  end;
  FFuture.Release;
  if (GWakeHwnd <> 0) and (GWakeMsg <> 0) then
    PostMessage(GWakeHwnd, GWakeMsg, 0, 0);
end;

constructor TSaveSqliteThread.Create(const ADbPath, ASqliteDll, AJson: string; AFuture: TCoroFuture);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FDbPath := ADbPath;
  FSqliteDll := ASqliteDll;
  FJson := AJson;
  FFuture := AFuture;
end;

procedure TSaveSqliteThread.Execute;
var
  LVal: TJSONValue;
  LObj: TJSONObject;
  LSymbol, LNote, LOut: string;
  LPrice: Double;
  LConn: TCoroSqliteConn;
  LStmtIns, LStmtSel: TCoroSqliteStmt;
  LPtr: PStringPayload;
begin
  LStmtIns := nil;
  LStmtSel := nil;
  LConn := nil;
  try
    LVal := TJSONObject.ParseJSONValue(FJson);
    if not (LVal is TJSONObject) then
    begin
      LVal.Free;
      raise Exception.Create('Response is not a JSON object');
    end;
    LObj := TJSONObject(LVal);
    try
      LSymbol := LObj.GetValue<string>('symbol', 'UNKNOWN');
      LPrice := LObj.GetValue<Double>('price', 0.0);
      LNote := LObj.GetValue<string>('note', Copy(FJson, 1, 80));
    finally
      LObj.Free;
    end;

    if ExtractFileDir(FDbPath) <> '' then
      ForceDirectories(ExtractFileDir(FDbPath));

    LConn := TCoroSqliteConn.Create;
    LConn.Open(FDbPath, FSqliteDll, 5000, True);
    LConn.Exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;');
    LConn.Exec('CREATE TABLE IF NOT EXISTS quotes (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, symbol TEXT, price REAL, note TEXT);');

    LStmtIns := LConn.Prepare('INSERT INTO quotes(symbol, price, note) VALUES(?, ?, ?);');
    LStmtIns.BindText(1, LSymbol);
    LStmtIns.BindDouble(2, LPrice);
    LStmtIns.BindText(3, LNote);
    LStmtIns.ExecStep;

    LStmtSel := LConn.Prepare('SELECT id, symbol, price, note FROM quotes ORDER BY id DESC LIMIT 10;');
    LOut := '';
    while LStmtSel.StepRow do
    begin
      if LOut <> '' then
        LOut := LOut + sLineBreak;
      LOut := LOut + Format('#%d  %s  %.2f  (%s)',
        [LStmtSel.ColumnInt64(0), LStmtSel.ColumnText(1),
         LStmtSel.ColumnDouble(2), LStmtSel.ColumnText(3)]);
    end;

    New(LPtr);
    LPtr^ := LOut;
    FFuture.TrySetSucceeded(LPtr, ReleaseStringPayload);
  except
    on E: Exception do
      FFuture.TrySetFailed(CaptureErrorSnapshot(E, 20));
  end;
  LStmtSel.Free;
  LStmtIns.Free;
  LConn.Free;
  FFuture.Release;
  if (GWakeHwnd <> 0) and (GWakeMsg <> 0) then
    PostMessage(GWakeHwnd, GWakeMsg, 0, 0);
end;

function StartFetchJson(const AUrl: string): TCoroFuture;
var
  LW: TFetchJsonThread;
begin
  ReapWorkers;
  Result := TCoroFuture.Create;
  Result.AddRef;
  LW := TFetchJsonThread.Create(AUrl, Result);
  TrackWorker(LW);
  LW.Start;
end;

function StartSaveJsonToSqlite(const ADbPath, ASqliteDllPath: string;
  AJsonPayload: Pointer): TCoroFuture;
var
  LJson: string;
  LW: TSaveSqliteThread;
begin
  ReapWorkers;
  if AJsonPayload <> nil then
    LJson := PStringPayload(AJsonPayload)^
  else
    LJson := '';
  Result := TCoroFuture.Create;
  Result.AddRef;
  LW := TSaveSqliteThread.Create(ADbPath, ASqliteDllPath, LJson, Result);
  TrackWorker(LW);
  LW.Start;
end;

procedure ReleaseFuture(var AFut: TCoroFuture);
begin
  if AFut <> nil then
  begin
    AFut.Release;
    AFut := nil;
  end;
end;

procedure RecordPipelineSuccess(ACtx: PHttpSqliteCtx; APayload: Pointer);
begin
  if ACtx <> nil then
  begin
    ACtx^.Succeeded := True;
    if APayload <> nil then
      ACtx^.SavedRowsText := PStringPayload(APayload)^
    else
      ACtx^.SavedRowsText := '';
  end;
end;

procedure RecordPipelineError(ACtx: PHttpSqliteCtx; const AStage: string; AErr: PCoroErrorSnapshot);
begin
  if ACtx <> nil then
  begin
    ACtx^.Succeeded := False;
    if AErr <> nil then
      ACtx^.ErrorMsg := AStage + ': ' + AErr^.Message
    else
      ACtx^.ErrorMsg := AStage + ': unknown error';
  end;
end;

procedure FinishPipelineTask(ACtx: PHttpSqliteCtx);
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
  WaitHttpSqliteWorkers;
  FreeAndNil(GWorkersLock);

end.
