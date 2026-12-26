unit Demo.Dsl.WorkerRuntime;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  Classes,
  SyncObjs,
  {$IFDEF MSWINDOWS}
  Windows,
  {$ENDIF}
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.SqliteNative,
  {$IFDEF MSWINDOWS}
  MWQ.Coroutine.IOCP,
  {$ENDIF}
  Demo.Coro.Types,
  Demo.Coro.Crypto,
  Demo.Coro.SvgData,
  Demo.Coro.HttpServer;

type
  /// <summary>Shared batch completion state passed to generated DSL coroutines.</summary>
  PDslBatchState = ^TDslBatchState;
  TDslBatchState = record
    DoneEvent: SyncObjs.TEvent;
    Remaining: Integer;
    SucceededCount: Integer;
    CleanupCount: Integer;
    FailedCount: Integer;
    FirstError: string;
    SvgPreviewXml: string;
  end;

  /// <summary>Shared native SQLite3 state serialized inside one writer lane.</summary>
  PDslSqliteState = ^TDslSqliteState;
  TDslSqliteState = record
    Conn: TCoroSqliteConn;
    StmtInsert: TCoroSqliteStmt;
    StmtSelect: TCoroSqliteStmt;
  end;

  /// <summary>Per-coroutine task context carried into generated .coro.pas routines.</summary>
  PDslTaskCtx = ^TDslTaskCtx;
  TDslTaskCtx = record
    Scenario: TDemoScenarioId;
    Index: Integer;
    Stage: Integer;
    TempDir: string;
    ServerPort: Word;
    SqliteState: PDslSqliteState;
    {$IFDEF MSWINDOWS}
    Iocp: TCoroIocpEngine;
    PipeHandle: THandle;
    PipeOp: PCoroIocpOp;
    PipeBuf: PByte;
    {$ENDIF}
    Batch: PDslBatchState;
    Ok: Boolean;
    ErrorMsg: string;
    SvgXml: string;
    SumOut: Int64;
    ModeKind: Integer;
  end;

  /// <summary>Value input record passed to generated { @coroutine } procedures.</summary>
  TDslTaskInput = record
    Scheduler: TCoroScheduler;
    Ctx: PDslTaskCtx;
    StageCount: Integer;
    PresetFuture: TCoroFuture;
  end;

/// <summary>Executes one synchronous workload unit (shared by Traditional and worker pool).</summary>
procedure DslExecWorkUnit(ACtx: PDslTaskCtx; AStage: Integer);

/// <summary>Submits one workload stage onto the persistent worker pool and returns a retained TCoroFuture.</summary>
function DslSubmitWork(ACtx: PDslTaskCtx; AStage: Integer): TCoroFuture;

/// <summary>Submits an overlapped named-pipe read on ACtx^.Iocp and returns a retained TCoroFuture.</summary>
function DslSubmitIocpPipe(ACtx: PDslTaskCtx): TCoroFuture;

/// <summary>Releases a local TCoroFuture reference safely and sets it to nil.</summary>
procedure DslReleaseFuture(var AFut: TCoroFuture);

/// <summary>Returns True when the latest stage succeeded on ACtx.</summary>
function DslStageOk(ACtx: PDslTaskCtx): Boolean;

/// <summary>Accumulates a deterministic step score for multi-stage pipeline verification.</summary>
procedure DslAddScore(ACtx: PDslTaskCtx; ADelta: Int64);

/// <summary>Records one successful coroutine completion in the shared batch.</summary>
procedure DslMarkSuccess(ACtx: PDslTaskCtx);

/// <summary>Records one failure message in the shared batch.</summary>
procedure DslMarkFailure(ACtx: PDslTaskCtx; const AFallbackMsg: string);

/// <summary>Increments cleanup counter and decrements remaining batch count (waking waiter at 0).</summary>
procedure DslFinishTask(ACtx: PDslTaskCtx);

/// <summary>Increments cleanup counter for nested try..finally verification.</summary>
procedure DslRecordCleanup(ACtx: PDslTaskCtx);

/// <summary>Ensures the persistent worker pool is started with at least AWorkerCount workers.</summary>
procedure EnsureDslWorkers(AWorkerCount: Integer);

/// <summary>Stops and frees the persistent DSL worker pool cleanly.</summary>
procedure ShutdownDslWorkers;

/// <summary>Returns the high-resolution monotonic time in milliseconds (Int64-rebased).</summary>
function DslNowMs: Double;

implementation

uses
  {$IFDEF FPC}
  ZStream,
  fphttpclient
  {$ELSE}
  System.ZLib,
  System.Net.HttpClient
  {$ENDIF}
  ;

type
  PDslWorkJob = ^TDslWorkJob;
  TDslWorkJob = record
    Ctx: PDslTaskCtx;
    Stage: Integer;
    Future: TCoroFuture;
  end;
  TDslWorkJobArray = array of PDslWorkJob;

  TDslPoolWorker = class(TThread)
  protected
    procedure Execute; override;
  public
    constructor Create;
  end;
  TDslPoolWorkerArray = array of TDslPoolWorker;

var
  GDslQpcFreq: Int64;
  GDslQpcBase: Int64;
  GDslSqliteLock: SyncObjs.TCriticalSection;
  GDslBatchLock: SyncObjs.TCriticalSection;
  GDslPoolLock: SyncObjs.TCriticalSection;
  GDslPoolWake: SyncObjs.TEvent;
  GDslQueue: TDslWorkJobArray;
  GDslHead: Integer;
  GDslTail: Integer;
  GDslCount: Integer;
  GDslStop: Integer;
  GDslWorkers: TDslPoolWorkerArray;

function AtomicIncInt(var AVal: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedIncrement(AVal);
  {$ELSE}
  Result := TInterlocked.Increment(AVal);
  {$ENDIF}
end;

function AtomicDecInt(var AVal: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedDecrement(AVal);
  {$ELSE}
  Result := TInterlocked.Decrement(AVal);
  {$ENDIF}
end;

function AtomicLoadInt(var AVal: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedExchangeAdd(AVal, 0);
  {$ELSE}
  Result := TInterlocked.CompareExchange(AVal, 0, 0);
  {$ENDIF}
end;

function AtomicStoreInt(var AVal: Integer; ANewVal: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedExchange(AVal, ANewVal);
  {$ELSE}
  Result := TInterlocked.Exchange(AVal, ANewVal);
  {$ENDIF}
end;

function DslNowMs: Double;
{$IFDEF MSWINDOWS}
var
  LCounter: Int64;
begin
  if GDslQpcFreq = 0 then
    QueryPerformanceFrequency(GDslQpcFreq);
  if QueryPerformanceCounter(LCounter) and (GDslQpcFreq > 0) then
  begin
    if GDslQpcBase = 0 then
      GDslQpcBase := LCounter;
    Result := ((LCounter - GDslQpcBase) * 1000.0) / GDslQpcFreq;
  end
  else
    Result := 0;
end;
{$ELSE}
begin
  Result := 0;
end;
{$ENDIF}

procedure AppendAsciiLit(var ABuf: array of AnsiChar; var APos: Integer;
  const AStr: AnsiString);
var
  LLen: Integer;
begin
  LLen := Length(AStr);
  if LLen > 0 then
  begin
    Move(AStr[1], ABuf[APos], LLen);
    Inc(APos, LLen);
  end;
end;

procedure AppendUIntAscii(var ABuf: array of AnsiChar; var APos: Integer; AVal: Cardinal);
var
  LDigits: array[0..15] of AnsiChar;
  LN: Integer;
begin
  if AVal = 0 then
  begin
    ABuf[APos] := '0';
    Inc(APos);
    Exit;
  end;
  LN := 0;
  while AVal > 0 do
  begin
    LDigits[LN] := AnsiChar(Ord('0') + (AVal mod 10));
    AVal := AVal div 10;
    Inc(LN);
  end;
  while LN > 0 do
  begin
    Dec(LN);
    ABuf[APos] := LDigits[LN];
    Inc(APos);
  end;
end;

function ParseIdFromJsonPtr(APtr: PAnsiChar; ALen: Integer; out AId: Integer): Boolean;
var
  LP, LEnd: PAnsiChar;
  LVal: Integer;
begin
  Result := False;
  AId := -1;
  LP := APtr;
  LEnd := APtr + ALen;
  while (LP + 4) < LEnd do
  begin
    if (LP^ = '"') and ((LP + 1)^ = 'i') and ((LP + 2)^ = 'd') and ((LP + 3)^ = '"') then
    begin
      Inc(LP, 4);
      while (LP < LEnd) and ((LP^ = ' ') or (LP^ = ':')) do
        Inc(LP);
      if (LP < LEnd) and (LP^ >= '0') and (LP^ <= '9') then
      begin
        LVal := 0;
        while (LP < LEnd) and (LP^ >= '0') and (LP^ <= '9') do
        begin
          LVal := LVal * 10 + (Ord(LP^) - Ord('0'));
          Inc(LP);
        end;
        AId := LVal;
        Exit(True);
      end;
      Exit(False);
    end;
    Inc(LP);
  end;
end;

procedure ExecFileIo(ACtx: PDslTaskCtx);
const
  DATA_LEN = 32768;
var
  LPath: string;
  LStream: TFileStream;
  LWriteBuf, LReadBuf: array of Byte;
  I: Integer;
begin
  LPath := IncludeTrailingPathDelimiter(ACtx^.TempDir) +
    Format('dsl_file_%d.bin', [ACtx^.Index]);
  SetLength(LWriteBuf, DATA_LEN);
  SetLength(LReadBuf, DATA_LEN);
  for I := 0 to DATA_LEN - 1 do
    LWriteBuf[I] := Byte((I * 13 + ACtx^.Index) and $FF);
  try
    LStream := TFileStream.Create(LPath, fmCreate or fmShareDenyNone);
    try
      LStream.WriteBuffer(LWriteBuf[0], DATA_LEN);
    finally
      LStream.Free;
    end;
    LStream := TFileStream.Create(LPath, fmOpenRead or fmShareDenyNone);
    try
      if LStream.Read(LReadBuf[0], DATA_LEN) <> DATA_LEN then
        raise Exception.Create('Short file read');
    finally
      LStream.Free;
    end;
    if LReadBuf[DATA_LEN - 1] <> LWriteBuf[DATA_LEN - 1] then
      raise Exception.Create('File verification mismatch');
  finally
    SysUtils.DeleteFile(LPath);
  end;
end;

procedure ExecStream(ACtx: PDslTaskCtx);
const
  CHUNK_LEN = 131072;
  LOOP_COUNT = 40;
var
  LSrc, LDst: TMemoryStream;
  LBuf: array of Byte;
  I, J: Integer;
  LCheck: Byte;
begin
  SetLength(LBuf, CHUNK_LEN);
  for I := 0 to CHUNK_LEN - 1 do
    LBuf[I] := Byte((I * 7 + ACtx^.Index) and $FF);
  LSrc := TMemoryStream.Create;
  LDst := TMemoryStream.Create;
  try
    LSrc.WriteBuffer(LBuf[0], CHUNK_LEN);
    LDst.Size := CHUNK_LEN;
    for J := 1 to LOOP_COUNT do
    begin
      LSrc.Position := 0;
      LDst.Position := 0;
      LDst.CopyFrom(LSrc, CHUNK_LEN);
    end;
    LDst.Position := CHUNK_LEN - 1;
    LCheck := 0;
    LDst.ReadBuffer(LCheck, 1);
    if LCheck <> LBuf[CHUNK_LEN - 1] then
      raise Exception.Create('Stream copy mismatch');
  finally
    LDst.Free;
    LSrc.Free;
  end;
end;

procedure ExecJsonFast(ACtx: PDslTaskCtx);
const
  LOOP_COUNT = 48;
var
  LBuf: array[0..255] of AnsiChar;
  LPos, LExpectedId, LParsedId, J: Integer;
begin
  for J := 1 to LOOP_COUNT do
  begin
    LExpectedId := ACtx^.Index + J;
    LPos := 0;
    AppendAsciiLit(LBuf, LPos, '{"id":');
    AppendUIntAscii(LBuf, LPos, Cardinal(LExpectedId));
    AppendAsciiLit(LBuf, LPos, ',"symbol":"AAPL","price":192.');
    AppendUIntAscii(LBuf, LPos, Cardinal((45 + ACtx^.Index) mod 100));
    AppendAsciiLit(LBuf, LPos, ',"ok":true}');
    if (not ParseIdFromJsonPtr(@LBuf[0], LPos, LParsedId)) or (LParsedId <> LExpectedId) then
      raise Exception.Create('Zero-alloc UTF-8 JSON id mismatch');
  end;
end;

procedure ExecSvg(ACtx: PDslTaskCtx);
var
  LPath, LSvg, LLoaded: string;
  LStream: TFileStream;
  LRaw: UTF8String;
begin
  LSvg := GenerateBenchmarkSvg(8 + (ACtx^.Index mod 5));
  LPath := IncludeTrailingPathDelimiter(ACtx^.TempDir) +
    Format('dsl_svg_%d.svg', [ACtx^.Index]);
  try
    LRaw := UTF8String(LSvg);
    LStream := TFileStream.Create(LPath, fmCreate or fmShareDenyNone);
    try
      if Length(LRaw) > 0 then
        LStream.WriteBuffer(LRaw[1], Length(LRaw));
    finally
      LStream.Free;
    end;
    LStream := TFileStream.Create(LPath, fmOpenRead or fmShareDenyNone);
    try
      SetLength(LRaw, LStream.Size);
      if Length(LRaw) > 0 then
        LStream.ReadBuffer(LRaw[1], Length(LRaw));
      LLoaded := string(LRaw);
    finally
      LStream.Free;
    end;
    if CountSvgRects(LLoaded) < 5 then
      raise Exception.Create('SVG rect verification failed');
    if ACtx^.Index = 0 then
      ACtx^.SvgXml := LLoaded;
  finally
    SysUtils.DeleteFile(LPath);
  end;
end;

procedure ExecZlib(ACtx: PDslTaskCtx);
const
  RAW_LEN = 32768;
  LOOP_COUNT = 2;
var
  LIn, LOut: TBytes;
  I, J: Integer;
  {$IFDEF FPC}
  LCompBuf: TMemoryStream;
  LComp: TCompressionStream;
  LDecomp: TDecompressionStream;
  {$ELSE}
  LCompBuf, LOutBuf: TMemoryStream;
  LComp: TZCompressionStream;
  LDecomp: TZDecompressionStream;
  {$ENDIF}
begin
  SetLength(LIn, RAW_LEN);
  for I := 0 to RAW_LEN - 1 do
    LIn[I] := Byte(((I div 3) + ACtx^.Index) and $FF);
  for J := 1 to LOOP_COUNT do
  begin
    {$IFDEF FPC}
    LCompBuf := TMemoryStream.Create;
    try
      LComp := TCompressionStream.Create(clFastest, LCompBuf);
      try
        LComp.WriteBuffer(LIn[0], RAW_LEN);
      finally
        LComp.Free;
      end;
      LCompBuf.Position := 0;
      SetLength(LOut, RAW_LEN);
      LDecomp := TDecompressionStream.Create(LCompBuf);
      try
        if LDecomp.Read(LOut[0], RAW_LEN) <> RAW_LEN then
          raise Exception.Create('ZLib decompress short read');
      finally
        LDecomp.Free;
      end;
    finally
      LCompBuf.Free;
    end;
    {$ELSE}
    LCompBuf := TMemoryStream.Create;
    LOutBuf := TMemoryStream.Create;
    try
      LComp := TZCompressionStream.Create(clFastest, LCompBuf);
      try
        LComp.WriteBuffer(LIn[0], RAW_LEN);
      finally
        LComp.Free;
      end;
      LCompBuf.Position := 0;
      LDecomp := TZDecompressionStream.Create(LCompBuf);
      try
        LOutBuf.CopyFrom(LDecomp, 0);
      finally
        LDecomp.Free;
      end;
      if LOutBuf.Size <> RAW_LEN then
        raise Exception.Create('ZLib decompress length mismatch');
      SetLength(LOut, RAW_LEN);
      Move(LOutBuf.Memory^, LOut[0], RAW_LEN);
    finally
      LOutBuf.Free;
      LCompBuf.Free;
    end;
    {$ENDIF}
    if LOut[RAW_LEN - 1] <> LIn[RAW_LEN - 1] then
      raise Exception.Create('ZLib verification mismatch');
  end;
end;

procedure ExecCrypto(ACtx: PDslTaskCtx);
const
  DATA_LEN = 16384;
  LOOP_COUNT = 20;
var
  LKey, LIv, LPlain, LCipher, LBack: TBytes;
  I, J: Integer;
begin
  SetLength(LKey, 32);
  SetLength(LIv, 16);
  SetLength(LPlain, DATA_LEN);
  for I := 0 to 31 do
    LKey[I] := Byte((I * 11 + 3) and $FF);
  for I := 0 to 15 do
    LIv[I] := Byte((I * 17 + ACtx^.Index) and $FF);
  for I := 0 to DATA_LEN - 1 do
    LPlain[I] := Byte((I * 23 + ACtx^.Index) and $FF);
  for J := 1 to LOOP_COUNT do
  begin
    if not Aes256CbcEncrypt(LKey, LIv, LPlain, LCipher) then
      raise Exception.Create('AES-256-CBC encrypt failed');
    if not Aes256CbcDecrypt(LKey, LIv, LCipher, LBack) then
      raise Exception.Create('AES-256-CBC decrypt failed');
    if (Length(LBack) <> DATA_LEN) or (LBack[DATA_LEN - 1] <> LPlain[DATA_LEN - 1]) then
      raise Exception.Create('AES-256-CBC verification mismatch');
  end;
end;

procedure ExecSqliteNative(ACtx: PDslTaskCtx);
var
  LState: PDslSqliteState;
  LId: Int64;
  LVal: string;
begin
  LState := ACtx^.SqliteState;
  if (LState = nil) or (LState^.Conn = nil) then
    raise Exception.Create('Native SQLite state not initialized');
  LId := 5000 + ACtx^.Index;
  GDslSqliteLock.Enter;
  try
    LState^.StmtInsert.Reset;
    LState^.StmtInsert.BindInt64(1, LId);
    LState^.StmtInsert.BindText(2, Format('dsl_%d', [ACtx^.Index]));
    LState^.StmtInsert.ExecStep;

    LState^.StmtSelect.Reset;
    LState^.StmtSelect.BindInt64(1, LId);
    if not LState^.StmtSelect.StepRow then
      raise Exception.Create('Native SQLite row missing');
    LVal := LState^.StmtSelect.ColumnText(0);
    LState^.StmtSelect.Reset;
    if LVal <> Format('dsl_%d', [ACtx^.Index]) then
      raise Exception.Create('Native SQLite payload mismatch');
  finally
    GDslSqliteLock.Leave;
  end;
end;

procedure ExecHttpStage(ACtx: PDslTaskCtx; AStage: Integer);
var
  LUrl: string;
  {$IFDEF FPC}
  LResp: string;
  LClient: TFPHTTPClient;
  LBody: TStringStream;
  {$ELSE}
  LClient: THTTPClient;
  LBody: TStringStream;
  LHttpResp: IHTTPResponse;
  {$ENDIF}
begin
  {$IFDEF FPC}
  LClient := TFPHTTPClient.Create(nil);
  try
    LClient.IOTimeout := 5000;
    if AStage = 1 then
    begin
      LUrl := Format('http://127.0.0.1:%d/dsl-get/%d', [ACtx^.ServerPort, ACtx^.Index]);
      LResp := LClient.Get(LUrl);
      if LResp <> 'DEMO_GET_OK' then
        raise Exception.Create('HTTP GET mismatch: ' + LResp);
    end
    else
    begin
      LUrl := Format('http://127.0.0.1:%d/dsl-post/%d', [ACtx^.ServerPort, ACtx^.Index]);
      LBody := TStringStream.Create(Format('DSL_POST_%d', [ACtx^.Index]));
      try
        LClient.RequestBody := LBody;
        LResp := LClient.Post(LUrl);
      finally
        LBody.Free;
      end;
      if LResp <> Format('DSL_POST_%d', [ACtx^.Index]) then
        raise Exception.Create('HTTP POST mismatch: ' + LResp);
    end;
  finally
    LClient.Free;
  end;
  {$ELSE}
  LClient := THTTPClient.Create;
  try
    LClient.ConnectionTimeout := 5000;
    LClient.ResponseTimeout := 5000;
    if AStage = 1 then
    begin
      LUrl := Format('http://127.0.0.1:%d/dsl-get/%d', [ACtx^.ServerPort, ACtx^.Index]);
      LHttpResp := LClient.Get(LUrl);
      if LHttpResp.ContentAsString <> 'DEMO_GET_OK' then
        raise Exception.Create('HTTP GET mismatch');
    end
    else
    begin
      LUrl := Format('http://127.0.0.1:%d/dsl-post/%d', [ACtx^.ServerPort, ACtx^.Index]);
      LBody := TStringStream.Create(Format('DSL_POST_%d', [ACtx^.Index]), TEncoding.UTF8);
      try
        LHttpResp := LClient.Post(LUrl, LBody);
      finally
        LBody.Free;
      end;
      if LHttpResp.ContentAsString <> Format('DSL_POST_%d', [ACtx^.Index]) then
        raise Exception.Create('HTTP POST mismatch');
    end;
  finally
    LClient.Free;
  end;
  {$ENDIF}
end;

procedure ExecWebSocket(ACtx: PDslTaskCtx);
var
  LErr: string;
begin
  if not WsLoopbackEcho(ACtx^.ServerPort, 8, AnsiString(Format('DSL_WS_%d', [ACtx^.Index])), LErr) then
    raise Exception.Create(LErr);
end;

procedure ExecProducerStage(ACtx: PDslTaskCtx; AStage: Integer);
var
  I: Integer;
  LSum: Int64;
begin
  LSum := 0;
  for I := 1 to 20000 do
    LSum := LSum + ((Int64(I) * Int64(ACtx^.Index + AStage + 1)) mod 97);
  ACtx^.SumOut := ACtx^.SumOut + LSum;
end;

procedure DslExecWorkUnit(ACtx: PDslTaskCtx; AStage: Integer);
begin
  ACtx^.Stage := AStage;
  try
    case ACtx^.Scenario of
      dsFileIo: ExecFileIo(ACtx);
      dsStream: ExecStream(ACtx);
      dsJsonFast: ExecJsonFast(ACtx);
      dsSvg: ExecSvg(ACtx);
      dsZlib: ExecZlib(ACtx);
      dsCrypto: ExecCrypto(ACtx);
      dsSqliteNative: ExecSqliteNative(ACtx);
      dsHttpGetPost: ExecHttpStage(ACtx, AStage);
      dsWebSocket: ExecWebSocket(ACtx);
      dsProducerConsumer: ExecProducerStage(ACtx, AStage);
    end;
    ACtx^.Ok := True;
  except
    on E: Exception do
    begin
      ACtx^.Ok := False;
      ACtx^.ErrorMsg := E.ClassName + ': ' + E.Message;
    end;
  end;
end;

{ TDslPoolWorker }

constructor TDslPoolWorker.Create;
begin
  inherited Create(True);
  FreeOnTerminate := False;
end;

procedure TDslPoolWorker.Execute;
var
  LJob: PDslWorkJob;
begin
  while True do
  begin
    LJob := nil;
    GDslPoolLock.Enter;
    try
      if GDslCount > 0 then
      begin
        LJob := GDslQueue[GDslHead];
        GDslQueue[GDslHead] := nil;
        GDslHead := (GDslHead + 1) mod Length(GDslQueue);
        Dec(GDslCount);
        if GDslCount = 0 then
          GDslPoolWake.ResetEvent;
      end;
    finally
      GDslPoolLock.Leave;
    end;

    if LJob <> nil then
    begin
      try
        DslExecWorkUnit(LJob^.Ctx, LJob^.Stage);
        if LJob^.Ctx^.Ok then
          LJob^.Future.TrySetSucceeded
        else
          LJob^.Future.TrySetFailed(MakeErrorSnapshot(1, 'EDslWork', LJob^.Ctx^.ErrorMsg));
      finally
        LJob^.Future.Release;
        Dispose(LJob);
      end;
    end
    else
    begin
      if AtomicLoadInt(GDslStop) <> 0 then
        Break;
      GDslPoolWake.WaitFor(50);
    end;
  end;
end;

procedure EnsureDslWorkers(AWorkerCount: Integer);
var
  I, LOldLen: Integer;
begin
  if AWorkerCount < 1 then
    AWorkerCount := 1;
  GDslPoolLock.Enter;
  try
    AtomicStoreInt(GDslStop, 0);
    if Length(GDslQueue) < 512 then
      SetLength(GDslQueue, 512);
    LOldLen := Length(GDslWorkers);
    if LOldLen < AWorkerCount then
    begin
      SetLength(GDslWorkers, AWorkerCount);
      for I := LOldLen to AWorkerCount - 1 do
      begin
        GDslWorkers[I] := TDslPoolWorker.Create;
        GDslWorkers[I].Start;
      end;
    end;
  finally
    GDslPoolLock.Leave;
  end;
end;

procedure ShutdownDslWorkers;
var
  I: Integer;
  LWorkers: TDslPoolWorkerArray;
begin
  GDslPoolLock.Enter;
  try
    AtomicStoreInt(GDslStop, 1);
    GDslPoolWake.SetEvent;
    LWorkers := GDslWorkers;
    GDslWorkers := nil;
  finally
    GDslPoolLock.Leave;
  end;
  for I := 0 to Length(LWorkers) - 1 do
  begin
    LWorkers[I].WaitFor;
    LWorkers[I].Free;
  end;
end;

function DslSubmitWork(ACtx: PDslTaskCtx; AStage: Integer): TCoroFuture;
var
  LJob: PDslWorkJob;
  LNewCap, I: Integer;
  LNewQ: TDslWorkJobArray;
begin
  Result := TCoroFuture.Create;
  Result.AddRef; // One ref for worker, one returned to coroutine caller.
  New(LJob);
  LJob^.Ctx := ACtx;
  LJob^.Stage := AStage;
  LJob^.Future := Result;

  GDslPoolLock.Enter;
  try
    if GDslCount >= Length(GDslQueue) then
    begin
      LNewCap := Length(GDslQueue) * 2;
      if LNewCap < 512 then
        LNewCap := 512;
      SetLength(LNewQ, LNewCap);
      for I := 0 to GDslCount - 1 do
        LNewQ[I] := GDslQueue[(GDslHead + I) mod Length(GDslQueue)];
      GDslQueue := LNewQ;
      GDslHead := 0;
      GDslTail := GDslCount;
    end;
    GDslQueue[GDslTail] := LJob;
    GDslTail := (GDslTail + 1) mod Length(GDslQueue);
    Inc(GDslCount);
    GDslPoolWake.SetEvent;
  finally
    GDslPoolLock.Leave;
  end;
end;

function DslSubmitIocpPipe(ACtx: PDslTaskCtx): TCoroFuture;
{$IFDEF MSWINDOWS}
var
  LDummyTok: TCoroWaitToken;
begin
  Result := TCoroFuture.Create;
  FillChar(LDummyTok, SizeOf(LDummyTok), 0);
  // TCoroIocpEngine settles Result on kernel completion; coroutine subscribes to Result via Await.
  ACtx^.PipeOp := ACtx^.Iocp.SubmitRead(ACtx^.PipeHandle, ACtx^.PipeBuf, 64, 0,
    nil, LDummyTok, Result, nil, NativeUInt(ACtx^.Index));
end;
{$ELSE}
begin
  Result := TCoroFuture.Create;
  Result.TrySetFailed(MakeErrorSnapshot(1, 'EPlatform', 'IOCP named pipes require Windows'));
  if ACtx <> nil then
    ;
end;
{$ENDIF}

procedure DslReleaseFuture(var AFut: TCoroFuture);
begin
  if AFut <> nil then
  begin
    AFut.Release;
    AFut := nil;
  end;
end;

function DslStageOk(ACtx: PDslTaskCtx): Boolean;
begin
  Result := (ACtx <> nil) and ACtx^.Ok;
end;

procedure DslAddScore(ACtx: PDslTaskCtx; ADelta: Int64);
begin
  if ACtx <> nil then
    ACtx^.SumOut := ACtx^.SumOut + ADelta;
end;

procedure DslMarkSuccess(ACtx: PDslTaskCtx);
begin
  if (ACtx = nil) or (ACtx^.Batch = nil) then
    Exit;
  AtomicIncInt(ACtx^.Batch^.SucceededCount);
  if ACtx^.SvgXml <> '' then
  begin
    GDslBatchLock.Enter;
    try
      if ACtx^.Batch^.SvgPreviewXml = '' then
        ACtx^.Batch^.SvgPreviewXml := ACtx^.SvgXml;
    finally
      GDslBatchLock.Leave;
    end;
  end;
end;

procedure DslMarkFailure(ACtx: PDslTaskCtx; const AFallbackMsg: string);
begin
  if (ACtx = nil) or (ACtx^.Batch = nil) then
    Exit;
  AtomicIncInt(ACtx^.Batch^.FailedCount);
  GDslBatchLock.Enter;
  try
    if ACtx^.Batch^.FirstError = '' then
    begin
      if ACtx^.ErrorMsg <> '' then
        ACtx^.Batch^.FirstError := ACtx^.ErrorMsg
      else
        ACtx^.Batch^.FirstError := AFallbackMsg;
    end;
  finally
    GDslBatchLock.Leave;
  end;
end;

procedure DslRecordCleanup(ACtx: PDslTaskCtx);
begin
  if (ACtx <> nil) and (ACtx^.Batch <> nil) then
    AtomicIncInt(ACtx^.Batch^.CleanupCount);
end;

procedure DslFinishTask(ACtx: PDslTaskCtx);
begin
  if (ACtx = nil) or (ACtx^.Batch = nil) then
    Exit;
  DslRecordCleanup(ACtx);
  if AtomicDecInt(ACtx^.Batch^.Remaining) = 0 then
    if ACtx^.Batch^.DoneEvent <> nil then
      ACtx^.Batch^.DoneEvent.SetEvent;
end;

initialization
  GDslQpcFreq := 0;
  GDslQpcBase := 0;
  GDslSqliteLock := SyncObjs.TCriticalSection.Create;
  GDslBatchLock := SyncObjs.TCriticalSection.Create;
  GDslPoolLock := SyncObjs.TCriticalSection.Create;
  GDslPoolWake := SyncObjs.TEvent.Create(nil, True, False, '');
  GDslHead := 0;
  GDslTail := 0;
  GDslCount := 0;
  GDslStop := 0;

finalization
  ShutdownDslWorkers;
  GDslPoolWake.Free;
  GDslPoolLock.Free;
  GDslBatchLock.Free;
  GDslSqliteLock.Free;

end.
