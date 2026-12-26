unit Test.Coro.IO.Http;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

/// <summary>Runs localhost HTTP client integration acceptance tests for Delphi and FPC.</summary>
procedure RunHttpIoTests;

implementation

uses
  SysUtils,
  Classes,
  {$IFDEF MSWINDOWS}
  Windows,
  WinSock2,
  {$ENDIF}
  {$IFDEF FPC}
  fphttpclient,
  {$ELSE}
  System.Types,
  System.Net.HttpClient,
  System.Net.URLClient,
  {$ENDIF}
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Clock,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Request,
  Test.Coro.Runner;

type
  THttpWaitFrame = record
    Scheduler: TCoroScheduler;
    Step: Integer;
    WakeCount: Integer;
    LastWaitResult: TCoroWaitResult;
    Token: TCoroWaitToken;
  end;
  PHttpWaitFrame = ^THttpWaitFrame;

  {$IFDEF MSWINDOWS}
  TMiniHttpServer = class(TThread)
  private
    FListenSock: TSocket;
    FPort: Word;
    FStopFlag: Integer;
    procedure HandleClient(AClient: TSocket);
  protected
    procedure Execute; override;
  public
    constructor Create;
    destructor Destroy; override;
    procedure StopServer;
    property Port: Word read FPort;
  end;
  {$ENDIF}

  THttpResult = record
    StatusCode: Integer;
    Body: string;
    ErrorMsg: string;
    Ok: Boolean;
  end;
  PHttpResult = ^THttpResult;

  THttpWorkerThread = class(TThread)
  private
    FUrl: string;
    FResult: PHttpResult;
    FEndpoint: TCoroPostEndpoint;
    FFuture: TCoroFuture;
    FToken: TCoroWaitToken;
  protected
    procedure Execute; override;
  public
    constructor Create(const AUrl: string; AResult: PHttpResult;
      AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture; const AToken: TCoroWaitToken);
  end;

  {$IFNDEF FPC}
  TBeginGetBridge = class
  private
    FClient: THTTPClient;
    FEndpoint: TCoroPostEndpoint;
    FFuture: TCoroFuture;
    FToken: TCoroWaitToken;
    FResult: PHttpResult;
    FCallbackThreadId: TThreadID;
    FDoneEvent: THandle;
    procedure OnAsyncResult(const ASyncResult: IAsyncResult);
  public
    constructor Create(const AUrl: string; AResult: PHttpResult;
      AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture; const AToken: TCoroWaitToken);
    destructor Destroy; override;
    procedure WaitCallback;
    property CallbackThreadId: TThreadID read FCallbackThreadId;
  end;
  {$ENDIF}

function HttpWaitResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PHttpWaitFrame;
begin
  LFrame := PHttpWaitFrame(AFrame);
  Inc(LFrame^.Step);
  if LFrame^.Step = 1 then
  begin
    LFrame^.Scheduler.BeginWait(ACtx^.Handle, LFrame^.Token);
    Result := crSuspended;
  end
  else
  begin
    Inc(LFrame^.WakeCount);
    LFrame^.LastWaitResult := ACtx^.WaitResult;
    Result := crCompleted;
  end;
end;

{$IFDEF MSWINDOWS}
{ TMiniHttpServer }

constructor TMiniHttpServer.Create;
var
  LAddr: TSockAddrIn;
  LLen: Integer;
  LTimeout: DWORD;
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FStopFlag := 0;
  FListenSock := socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  if FListenSock = INVALID_SOCKET then
    raise Exception.Create('socket creation failed for mini HTTP server');

  FillChar(LAddr, SizeOf(LAddr), 0);
  LAddr.sin_family := AF_INET;
  LAddr.sin_addr.S_addr := inet_addr('127.0.0.1');
  LAddr.sin_port := 0;
  if bind(FListenSock, TSockAddr(LAddr), SizeOf(LAddr)) <> 0 then
    raise Exception.Create('bind failed for mini HTTP server');

  LLen := SizeOf(LAddr);
  if getsockname(FListenSock, TSockAddr(LAddr), LLen) <> 0 then
    raise Exception.Create('getsockname failed for mini HTTP server');
  FPort := ntohs(LAddr.sin_port);

  LTimeout := 50;
  setsockopt(FListenSock, SOL_SOCKET, SO_RCVTIMEO, PAnsiChar(@LTimeout), SizeOf(LTimeout));
  if listen(FListenSock, 16) <> 0 then
    raise Exception.Create('listen failed for mini HTTP server');
end;

destructor TMiniHttpServer.Destroy;
begin
  if FListenSock <> INVALID_SOCKET then
  begin
    closesocket(FListenSock);
    FListenSock := INVALID_SOCKET;
  end;
  inherited Destroy;
end;

procedure TMiniHttpServer.StopServer;
var
  LSock: TSocket;
begin
  FStopFlag := 1;
  LSock := FListenSock;
  if LSock <> INVALID_SOCKET then
  begin
    FListenSock := INVALID_SOCKET;
    closesocket(LSock);
  end;
  WaitFor;
end;

procedure TMiniHttpServer.HandleClient(AClient: TSocket);
var
  LReqBuf: array[0..511] of AnsiChar;
  LReceived: Integer;
  LReq, LResp, LBody, LStatus: AnsiString;
begin
  try
    FillChar(LReqBuf, SizeOf(LReqBuf), 0);
    LReceived := recv(AClient, LReqBuf[0], SizeOf(LReqBuf) - 1, 0);
    if LReceived <= 0 then
      Exit;
    SetString(LReq, PAnsiChar(@LReqBuf[0]), LReceived);

    if Pos(AnsiString('GET /slow'), LReq) > 0 then
    begin
      Sleep(80);
      LStatus := '200 OK';
      LBody := 'SLOW_OK';
    end
    else if Pos(AnsiString('GET /err500'), LReq) > 0 then
    begin
      LStatus := '500 Internal Server Error';
      LBody := 'ERR_BODY';
    end
    else
    begin
      LStatus := '200 OK';
      LBody := 'FAST_OK';
    end;

    LResp := 'HTTP/1.1 ' + LStatus + #13#10 +
      'Content-Type: text/plain' + #13#10 +
      'Content-Length: ' + AnsiString(IntToStr(Length(LBody))) + #13#10 +
      'Connection: close' + #13#10 + #13#10 + LBody;
    send(AClient, LResp[1], Length(LResp), 0);
  finally
    closesocket(AClient);
  end;
end;

procedure TMiniHttpServer.Execute;
var
  LClient: TSocket;
  LSock: TSocket;
begin
  while FStopFlag = 0 do
  begin
    LSock := FListenSock;
    if LSock = INVALID_SOCKET then
      Break;
    LClient := accept(LSock, nil, nil);
    if LClient = INVALID_SOCKET then
    begin
      if FStopFlag <> 0 then
        Break;
      Sleep(1);
      Continue;
    end;
    HandleClient(LClient);
  end;
end;
{$ENDIF}

{ THttpWorkerThread }

constructor THttpWorkerThread.Create(const AUrl: string; AResult: PHttpResult;
  AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture; const AToken: TCoroWaitToken);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FUrl := AUrl;
  FResult := AResult;
  FEndpoint := AEndpoint;
  FEndpoint.AddRef;
  FFuture := AFuture;
  FFuture.AddRef;
  FToken := AToken;
end;

procedure THttpWorkerThread.Execute;
{$IFDEF FPC}
var
  LClient: TFPHTTPClient;
  LStream: TStringStream;
{$ELSE}
var
  LClient: THTTPClient;
  LResp: IHTTPResponse;
{$ENDIF}
begin
  try
    try
      {$IFDEF FPC}
      LClient := TFPHTTPClient.Create(nil);
      LStream := TStringStream.Create('');
      try
        LClient.AllowRedirect := False;
        LClient.Get(FUrl, LStream);
        FResult^.StatusCode := LClient.ResponseStatusCode;
        FResult^.Body := LStream.DataString;
        FResult^.Ok := (FResult^.StatusCode >= 200) and (FResult^.StatusCode < 300);
      finally
        LStream.Free;
        LClient.Free;
      end;
      {$ELSE}
      LClient := THTTPClient.Create;
      try
        LResp := LClient.Get(FUrl);
        FResult^.StatusCode := LResp.StatusCode;
        FResult^.Body := LResp.ContentAsString(TEncoding.UTF8);
        FResult^.Ok := (FResult^.StatusCode >= 200) and (FResult^.StatusCode < 300);
      finally
        LClient.Free;
      end;
      {$ENDIF}
      if FResult^.Ok then
        FFuture.TrySetSucceeded(FResult, nil)
      else
        FFuture.TrySetFailed(MakeErrorSnapshot(FResult^.StatusCode, 'EHttpStatus', 'Non-2xx HTTP status'));
    except
      on E: Exception do
      begin
        FResult^.Ok := False;
        FResult^.ErrorMsg := E.Message;
        FFuture.TrySetFailed(CaptureErrorSnapshot(E));
      end;
    end;
    FEndpoint.PostWake(FToken, wrCompleted);
  finally
    FFuture.Release;
    FEndpoint.Release;
  end;
end;

{$IFNDEF FPC}
{ TBeginGetBridge }

constructor TBeginGetBridge.Create(const AUrl: string; AResult: PHttpResult;
  AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture; const AToken: TCoroWaitToken);
begin
  inherited Create;
  FResult := AResult;
  FEndpoint := AEndpoint;
  FEndpoint.AddRef;
  FFuture := AFuture;
  FFuture.AddRef;
  FToken := AToken;
  FDoneEvent := CreateEvent(nil, True, False, nil);
  FClient := THTTPClient.Create;
  FClient.BeginGet(OnAsyncResult, AUrl);
end;

destructor TBeginGetBridge.Destroy;
begin
  WaitCallback;
  FClient.Free;
  if FDoneEvent <> 0 then
    CloseHandle(FDoneEvent);
  inherited Destroy;
end;

procedure TBeginGetBridge.OnAsyncResult(const ASyncResult: IAsyncResult);
var
  LResp: IHTTPResponse;
begin
  FCallbackThreadId := GetCurrentThreadId;
  try
    try
      LResp := FClient.EndAsyncHTTP(ASyncResult);
      FResult^.StatusCode := LResp.StatusCode;
      FResult^.Body := LResp.ContentAsString(TEncoding.UTF8);
      FResult^.Ok := (FResult^.StatusCode >= 200) and (FResult^.StatusCode < 300);
      FFuture.TrySetSucceeded(FResult, nil);
    except
      on E: Exception do
      begin
        FResult^.Ok := False;
        FResult^.ErrorMsg := E.Message;
        FFuture.TrySetFailed(CaptureErrorSnapshot(E));
      end;
    end;
    // Post only; never call Resume on the HTTP async callback thread.
    FEndpoint.PostWake(FToken, wrCompleted);
  finally
    FFuture.Release;
    FEndpoint.Release;
    SetEvent(FDoneEvent);
  end;
end;

procedure TBeginGetBridge.WaitCallback;
begin
  if FDoneEvent <> 0 then
    WaitForSingleObject(FDoneEvent, 5000);
end;
{$ENDIF}

procedure IoHttp_SlowGet_DoesNotBlockSchedulerTimer;
var
  LServer: TMiniHttpServer;
  LSimClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LHttpFrame, LTimerFrame: THttpWaitFrame;
  LRes: THttpResult;
  LFuture: TCoroFuture;
  LWorker: THttpWorkerThread;
  LUrl: string;
  LSpin: Integer;
begin
  LServer := TMiniHttpServer.Create;
  LSimClock := TCoroSimulatedClock.Create(0);
  LSched := TCoroScheduler.Create(nil, LSimClock, True);
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  try
    LServer.Start;
    LUrl := Format('http://127.0.0.1:%d/slow', [LServer.Port]);

    FillChar(LHttpFrame, SizeOf(LHttpFrame), 0);
    FillChar(LTimerFrame, SizeOf(LTimerFrame), 0);
    FillChar(LRes, SizeOf(LRes), 0);
    LHttpFrame.Scheduler := LSched;
    LTimerFrame.Scheduler := LSched;

    LSched.Spawn(@LHttpFrame, HttpWaitResume, nil);
    LSched.Spawn(@LTimerFrame, HttpWaitResume, nil);
    LSched.Poll(10, 0);
    LSched.AttachWaitTimer(LTimerFrame.Token, 10, tdSimulated);

    LFuture := TCoroFuture.Create;
    LWorker := THttpWorkerThread.Create(LUrl, @LRes, LEndpoint, LFuture, LHttpFrame.Token);
    try
      LWorker.Start;

      // Timer coroutine executes while the blocking HTTP call waits on /slow.
      LSimClock.AdvanceBy(10);
      LSched.Poll(10, 0);
      Check(LTimerFrame.WakeCount = 1, 'Timer must fire while HTTP GET is in flight');

      LSpin := 0;
      while (LHttpFrame.WakeCount = 0) and (LSpin < 5000) do
      begin
        LSched.Poll(10, 0);
        if LHttpFrame.WakeCount = 0 then
        begin
          Sleep(1);
          Inc(LSpin);
        end;
      end;
      LWorker.WaitFor;

      Check(LHttpFrame.WakeCount = 1, 'HTTP coroutine must wake exactly once');
      Check(LFuture.Status = fsSucceeded, 'HTTP future must succeed');
      Check(LRes.StatusCode = 200, Format('Expected HTTP 200, got %d', [LRes.StatusCode]));
      Check(LRes.Body = 'SLOW_OK', 'Unexpected HTTP body: ' + LRes.Body);
    finally
      LWorker.Free;
      LFuture.Release;
    end;
  finally
    LServer.StopServer;
    LServer.Free;
    LEndpoint.Detach;
    LEndpoint.Release;
    LSched.Free;
  end;
end;

procedure IoHttp_Timeout_LeavesWorkerCleanupIsolated;
var
  LServer: TMiniHttpServer;
  LRealClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LHttpFrame: THttpWaitFrame;
  LRes: THttpResult;
  LFuture: TCoroFuture;
  LWorker: THttpWorkerThread;
  LUrl: string;
begin
  LServer := TMiniHttpServer.Create;
  LRealClock := TCoroSimulatedClock.Create(0);
  LSched := TCoroScheduler.Create(LRealClock, nil, True);
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  try
    LServer.Start;
    LUrl := Format('http://127.0.0.1:%d/slow', [LServer.Port]);

    FillChar(LHttpFrame, SizeOf(LHttpFrame), 0);
    FillChar(LRes, SizeOf(LRes), 0);
    LHttpFrame.Scheduler := LSched;
    LSched.Spawn(@LHttpFrame, HttpWaitResume, nil);
    LSched.Poll(10, 0);
    LSched.AttachWaitTimer(LHttpFrame.Token, 20, tdRealTime);

    LFuture := TCoroFuture.Create;
    LWorker := THttpWorkerThread.Create(LUrl, @LRes, LEndpoint, LFuture, LHttpFrame.Token);
    try
      LWorker.Start;

      // Coroutine times out before /slow replies.
      LRealClock.SetTimeMs(20);
      LSched.Poll(10, 0);
      Check(LHttpFrame.WakeCount = 1, 'Timed-out HTTP coroutine must wake once');
      Check(LHttpFrame.LastWaitResult = wrTimeout, 'Wait result must be wrTimeout');

      // Wait for worker completion and verify no duplicate wake occurs.
      LWorker.WaitFor;
      LSched.Poll(10, 0);
      Check(LHttpFrame.WakeCount = 1, 'Late HTTP completion must not wake frame again');
    finally
      LWorker.Free;
      LFuture.Release;
    end;
  finally
    LServer.StopServer;
    LServer.Free;
    LEndpoint.Detach;
    LEndpoint.Release;
    LSched.Free;
  end;
end;

{$IFNDEF FPC}
procedure IoHttp_DelphiBeginGet_PostsOffOwnerThread;
var
  LServer: TMiniHttpServer;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LHttpFrame: THttpWaitFrame;
  LRes: THttpResult;
  LFuture: TCoroFuture;
  LBridge: TBeginGetBridge;
  LOwnerThreadId: TThreadID;
  LUrl: string;
  LSpin: Integer;
begin
  LOwnerThreadId := GetCurrentThreadId;
  LServer := TMiniHttpServer.Create;
  LSched := TCoroScheduler.Create;
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  try
    LServer.Start;
    LUrl := Format('http://127.0.0.1:%d/fast', [LServer.Port]);

    FillChar(LHttpFrame, SizeOf(LHttpFrame), 0);
    FillChar(LRes, SizeOf(LRes), 0);
    LHttpFrame.Scheduler := LSched;
    LSched.Spawn(@LHttpFrame, HttpWaitResume, nil);
    LSched.Poll(10, 0);

    LFuture := TCoroFuture.Create;
    LBridge := TBeginGetBridge.Create(LUrl, @LRes, LEndpoint, LFuture, LHttpFrame.Token);
    try
      LSpin := 0;
      while (LHttpFrame.WakeCount = 0) and (LSpin < 5000) do
      begin
        LSched.Poll(10, 0);
        if LHttpFrame.WakeCount = 0 then
        begin
          Sleep(1);
          Inc(LSpin);
        end;
      end;
      LBridge.WaitCallback;

      Check(LHttpFrame.WakeCount = 1, 'BeginGet coroutine must wake once');
      Check(LFuture.Status = fsSucceeded, 'BeginGet future must succeed');
      Check(LRes.StatusCode = 200, 'Expected HTTP 200 from BeginGet');
      Check(LRes.Body = 'FAST_OK', 'Unexpected BeginGet body: ' + LRes.Body);
      Check(LBridge.CallbackThreadId <> LOwnerThreadId,
        'Expected BeginGet callback to run off owner thread and post via endpoint');
    finally
      LBridge.Free;
      LFuture.Release;
    end;
  finally
    LServer.StopServer;
    LServer.Free;
    LEndpoint.Detach;
    LEndpoint.Release;
    LSched.Free;
  end;
end;
{$ENDIF}

procedure RunHttpIoTests;
{$IFDEF MSWINDOWS}
var
  LWsa: TWSAData;
begin
  if WSAStartup(MAKEWORD(2, 2), LWsa) <> 0 then
    raise Exception.Create('WSAStartup failed');
  try
    RunTest('IoHttp_SlowGet_DoesNotBlockSchedulerTimer',
      IoHttp_SlowGet_DoesNotBlockSchedulerTimer);
    RunTest('IoHttp_Timeout_LeavesWorkerCleanupIsolated',
      IoHttp_Timeout_LeavesWorkerCleanupIsolated);
    {$IFNDEF FPC}
    RunTest('IoHttp_DelphiBeginGet_PostsOffOwnerThread',
      IoHttp_DelphiBeginGet_PostsOffOwnerThread);
    {$ENDIF}
  finally
    WSACleanup;
  end;
end;
{$ELSE}
begin
end;
{$ENDIF}

end.
