unit Demo.Coro.BenchEngine;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  Demo.Coro.Types;

type
  /// <summary>Optional UI heartbeat callback invoked between coroutine polls.</summary>
  TDemoUiPumpProc = procedure(AUserData: Pointer);

/// <summary>Executes one scenario in either Traditional or Coroutine mode.</summary>
function RunDemoScenario(AScenario: TDemoScenarioId; AMode: TDemoMode;
  const AConfig: TDemoRunConfig; AOnPump: TDemoUiPumpProc = nil;
  AUserData: Pointer = nil): TDemoBenchResult;

/// <summary>Runs both Traditional and Coroutine modes for one scenario.</summary>
function RunDemoPair(AScenario: TDemoScenarioId; const AConfig: TDemoRunConfig;
  AOnPump: TDemoUiPumpProc = nil; AUserData: Pointer = nil): TDemoScenarioPair;

/// <summary>Initializes default demo configuration pointing at ATempDir and matching sqlite3.dll.</summary>
function MakeDefaultDemoConfig(const ATempDir, ASqliteDllPath: string;
  AServerPort: Word): TDemoRunConfig;

/// <summary>Stops and frees the persistent reusable benchmark worker pool.</summary>
procedure ShutdownDemoWorkers;

implementation

uses
  {$IFDEF USE_JDO}
  JsonDataObjects,
  {$ENDIF}
  SysUtils,
  Classes,
  SyncObjs,
  {$IFDEF MSWINDOWS}
  Windows,
  {$IFDEF USE_CROSSSOCKET}
  Winapi.WinSock2,
  {$ENDIF}
  {$ENDIF}
  {$IFDEF FPC}
  ZStream,
  fpjson,
  jsonparser,
  fphttpclient,
  sqlite3dyn,
  sqlite3conn,
  sqldb,
  db,
  {$ELSE}
  System.ZLib,
  System.JSON,
  System.Net.HttpClient,
  FireDAC.Stan.Intf,
  FireDAC.Stan.Option,
  FireDAC.Stan.Error,
  FireDAC.Stan.Def,
  FireDAC.Stan.Pool,
  FireDAC.Stan.Async,
  FireDAC.Stan.Param,
  FireDAC.DApt,
  FireDAC.Phys,
  FireDAC.Phys.SQLite,
  FireDAC.Phys.SQLiteDef,
  FireDAC.Comp.Client,
  {$IFDEF USE_ZSQLITE}
  zbar.db.pg.types,
  zbar.db.sqlite,
  zbar.db.sqlite.pool,
  {$ENDIF}
  {$IFDEF USE_NESLIB_JSON}
  Neslib.Json,
  {$ENDIF}
  {$IFDEF USE_CROSSSOCKET}
  Net.CrossSocket.Base,
  Net.CrossSocket,
  {$ENDIF}
  {$ENDIF}
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Pool,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Request,
  MWQ.Coroutine.Clock,
  MWQ.Coroutine.Timer,
  MWQ.Coroutine.SqliteNative,
  {$IFDEF MSWINDOWS}
  MWQ.Coroutine.IOCP,
  {$ENDIF}
  Demo.Coro.Crypto,
  Demo.Coro.SvgData,
  Demo.Coro.HttpServer;

type
  PWorkBatch = ^TWorkBatch;
  TWorkBatch = record
    Endpoint: TCoroPostEndpoint;
    DoneEvent: SyncObjs.TEvent;
    Remaining: Integer;
  end;

  {$IFDEF FPC}
  PSharedSqlite = ^TSharedSqlite;
  TSharedSqlite = record
    Conn: TSQLite3Connection;
    Trans: TSQLTransaction;
    QryInsert: TSQLQuery;
    QrySelect: TSQLQuery;
  end;
  {$ELSE}
  PSharedSqlite = ^TSharedSqlite;
  TSharedSqlite = record
    Conn: TFDConnection;
    QryInsert: TFDQuery;
    QrySelect: TFDQuery;
  end;
  {$ENDIF}

  PSharedNativeSqlite = ^TSharedNativeSqlite;
  TSharedNativeSqlite = record
    Pool: TCoroSqlitePool;
    Conn: TCoroSqliteConn;
    StmtInsert: TCoroSqliteStmt;
    StmtSelect: TCoroSqliteStmt;
  end;

  PWorkUnit = ^TWorkUnit;
  TWorkUnit = record
    Scenario: TDemoScenarioId;
    Index: Integer;
    TempDir: string;
    ServerPort: Word;
    DbPath: string;
    SharedSqlite: PSharedSqlite;
    SharedNativeSqlite: PSharedNativeSqlite;
    {$IFDEF USE_ZSQLITE}
    ZSqlitePool: TZSqlitePool;
    {$ENDIF}
    Ok: Boolean;
    ErrorMsg: string;
    SvgXml: string;
    SumOut: Int64;
    Token: TCoroWaitToken;
    Future: TCoroFuture;
    Batch: PWorkBatch;
  end;

  TWorkUnitPtrArray = array of PWorkUnit;

  TCoroPoolWorker = class(TThread)
  protected
    procedure Execute; override;
  public
    constructor Create;
  end;
  TCoroPoolWorkerArray = array of TCoroPoolWorker;

  TDemoFrame = record
    Scheduler: TCoroScheduler;
    Step: Integer;
    WakeCount: Integer;
    Token: TCoroWaitToken;
  end;
  PDemoFrame = ^TDemoFrame;

var
  GQpcFreq: Int64;
  GQpcBase: Int64;
  GSqliteWriteLock: SyncObjs.TCriticalSection;
  GPoolLock: SyncObjs.TCriticalSection;
  GPoolWakeWorkers: SyncObjs.TEvent;
  GPoolQueue: TWorkUnitPtrArray;
  GPoolHead: Integer;
  GPoolTail: Integer;
  GPoolCount: Integer;
  GPoolStop: Integer;
  GPoolWorkers: TCoroPoolWorkerArray;

function AtomicDecInt(var AValue: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedDecrement(AValue);
  {$ELSE}
  Result := TInterlocked.Decrement(AValue);
  {$ENDIF}
end;

function AtomicLoadInt(var AValue: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedExchangeAdd(AValue, 0);
  {$ELSE}
  Result := TInterlocked.CompareExchange(AValue, 0, 0);
  {$ENDIF}
end;

function AtomicStoreInt(var AValue: Integer; ANewValue: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedExchange(AValue, ANewValue);
  {$ELSE}
  Result := TInterlocked.Exchange(AValue, ANewValue);
  {$ENDIF}
end;

function NowMsDouble: Double;
{$IFDEF MSWINDOWS}
var
  LCounter: Int64;
begin
  if GQpcFreq = 0 then
    QueryPerformanceFrequency(GQpcFreq);
  if QueryPerformanceCounter(LCounter) and (GQpcFreq > 0) then
  begin
    // Subtract baseline in Int64 before scaling to Double so 53-bit mantissa keeps sub-us precision.
    if GQpcBase = 0 then
      GQpcBase := LCounter;
    Result := ((LCounter - GQpcBase) * 1000.0) / GQpcFreq;
  end
  else
    Result := 0;
end;
{$ELSE}
begin
  Result := 0;
end;
{$ENDIF}

function MakeDefaultDemoConfig(const ATempDir, ASqliteDllPath: string;
  AServerPort: Word): TDemoRunConfig;
begin
  Result.TempDir := ATempDir;
  Result.SqliteDllPath := ASqliteDllPath;
  Result.ScaleFactor := 1;
  Result.WorkerCount := 4;
  Result.ServerPort := AServerPort;
end;

function ScenarioUnitCount(AScenario: TDemoScenarioId; AScale: Integer): Integer;
begin
  if AScale < 1 then
    AScale := 1;
  case AScenario of
    dsFileIo: Result := 16 * AScale;
    dsIocpFile: Result := 64 * AScale;
    dsIocpUnbuffered: Result := 64 * AScale;
    dsIocpPipes: Result := 64 * AScale;
    dsStream: Result := 64 * AScale;
    dsJson: Result := 128 * AScale;
    dsJsonFast: Result := 128 * AScale;
    {$IFDEF USE_NESLIB_JSON}
    dsJsonNeslib: Result := 128 * AScale;
    {$ENDIF}
    {$IFDEF USE_JDO}
    dsJsonJdo: Result := 128 * AScale;
    dsJsonJdoSax: Result := 128 * AScale;
    {$ENDIF}
    dsSvg: Result := 80 * AScale;
    dsZlib: Result := 64 * AScale;
    dsCrypto: Result := 64 * AScale;
    dsSqlite: Result := 12 * AScale;
    dsSqlitePooled: Result := 12 * AScale;
    dsSqliteNative: Result := 12 * AScale;
    {$IFDEF USE_ZSQLITE}
    dsZSqlite: Result := 12 * AScale;
    {$ENDIF}
    dsHttpGetPost: Result := 16 * AScale;
    dsWebSocket: Result := 24 * AScale;
    {$IFDEF USE_CROSSSOCKET}
    dsCrossSocketTcp: Result := 64 * AScale;
    {$ENDIF}
    dsProducerConsumer: Result := 64 * AScale;
    dsTimerCancel: Result := 4000 * AScale;
  else
    Result := 16 * AScale;
  end;
end;

function DemoWaitResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PDemoFrame;
begin
  LFrame := PDemoFrame(AFrame);
  Inc(LFrame^.Step);
  if LFrame^.Step = 1 then
  begin
    LFrame^.Scheduler.BeginWait(ACtx^.Handle, LFrame^.Token);
    Result := crSuspended;
  end
  else
  begin
    Inc(LFrame^.WakeCount);
    Result := crCompleted;
  end;
end;

procedure ExecuteFileIoUnit(AUnit: PWorkUnit);
const
  DATA_LEN = 32768;
var
  LPath: string;
  LStream: TFileStream;
  LWriteBuf, LReadBuf: array of Byte;
  I: Integer;
begin
  LPath := IncludeTrailingPathDelimiter(AUnit^.TempDir) +
    Format('demo_file_%d.bin', [AUnit^.Index]);
  SetLength(LWriteBuf, DATA_LEN);
  SetLength(LReadBuf, DATA_LEN);
  for I := 0 to DATA_LEN - 1 do
    LWriteBuf[I] := Byte((I * 13 + AUnit^.Index) and $FF);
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

procedure ExecuteStreamUnit(AUnit: PWorkUnit);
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
    LBuf[I] := Byte((I * 7 + AUnit^.Index) and $FF);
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

procedure ExecuteJsonUnit(AUnit: PWorkUnit);
const
  LOOP_COUNT = 48;
{$IFDEF FPC}
var
  LObj, LParsed: TJSONObject;
  LText: string;
  J: Integer;
begin
  for J := 1 to LOOP_COUNT do
  begin
    LObj := TJSONObject.Create;
    try
      LObj.Add('id', AUnit^.Index + J);
      LObj.Add('symbol', 'AAPL');
      LObj.Add('price', 192.45 + AUnit^.Index * 0.01);
      LObj.Add('ok', True);
      LText := LObj.AsJSON;
    finally
      LObj.Free;
    end;
    LParsed := TJSONObject(GetJSON(LText));
    try
      if LParsed.Get('id', -1) <> AUnit^.Index + J then
        raise Exception.Create('JSON id mismatch');
    finally
      LParsed.Free;
    end;
  end;
end;
{$ELSE}
var
  LObj, LParsed: TJSONObject;
  LText: string;
  J: Integer;
begin
  for J := 1 to LOOP_COUNT do
  begin
    LObj := TJSONObject.Create;
    try
      LObj.AddPair('id', TJSONNumber.Create(AUnit^.Index + J));
      LObj.AddPair('symbol', 'AAPL');
      LObj.AddPair('price', TJSONNumber.Create(192.45 + AUnit^.Index * 0.01));
      LObj.AddPair('ok', TJSONBool.Create(True));
      LText := LObj.ToJSON;
    finally
      LObj.Free;
    end;
    LParsed := TJSONObject(TJSONObject.ParseJSONValue(LText));
    try
      if (LParsed = nil) or (LParsed.GetValue<Integer>('id') <> AUnit^.Index + J) then
        raise Exception.Create('JSON id mismatch');
    finally
      LParsed.Free;
    end;
  end;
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
    Inc(LN);
    AVal := AVal div 10;
  end;
  while LN > 0 do
  begin
    Dec(LN);
    ABuf[APos] := LDigits[LN];
    Inc(APos);
  end;
end;

procedure AppendCentsAscii(var ABuf: array of AnsiChar; var APos: Integer; ACents: Cardinal);
begin
  AppendUIntAscii(ABuf, APos, ACents div 100);
  ABuf[APos] := '.';
  Inc(APos);
  ABuf[APos] := AnsiChar(Ord('0') + ((ACents div 10) mod 10));
  Inc(APos);
  ABuf[APos] := AnsiChar(Ord('0') + (ACents mod 10));
  Inc(APos);
end;

function ParseJsonIdFast(APtr: PAnsiChar; ALen: Integer; out AId: Integer): Boolean;
const
  KEY_LEN = 5; // "id":
var
  I, LVal: Integer;
  P, PEnd: PAnsiChar;
begin
  Result := False;
  AId := -1;
  if ALen < KEY_LEN + 1 then
    Exit;
  PEnd := APtr + ALen;
  P := APtr;
  while (P + KEY_LEN) < PEnd do
  begin
    if (P[0] = '"') and (P[1] = 'i') and (P[2] = 'd') and (P[3] = '"') and (P[4] = ':') then
    begin
      Inc(P, KEY_LEN);
      while (P < PEnd) and (P^ = ' ') do
        Inc(P);
      if (P >= PEnd) or (not (P^ in ['0'..'9'])) then
        Exit;
      LVal := 0;
      I := 0;
      while (P < PEnd) and (P^ in ['0'..'9']) and (I < 10) do
      begin
        LVal := LVal * 10 + (Ord(P^) - Ord('0'));
        Inc(P);
        Inc(I);
      end;
      AId := LVal;
      Exit(True);
    end;
    Inc(P);
  end;
end;

procedure ExecuteJsonFastUnit(AUnit: PWorkUnit);
const
  LOOP_COUNT = 48;
var
  LBuf: array[0..255] of AnsiChar;
  LPos, J, LExpectedId, LParsedId: Integer;
  LCents: Cardinal;
begin
  for J := 1 to LOOP_COUNT do
  begin
    LExpectedId := AUnit^.Index + J;
    LCents := Cardinal(19245 + AUnit^.Index);
    LPos := 0;
    AppendAsciiLit(LBuf, LPos, '{"id":');
    AppendUIntAscii(LBuf, LPos, Cardinal(LExpectedId));
    AppendAsciiLit(LBuf, LPos, ',"symbol":"AAPL","price":');
    AppendCentsAscii(LBuf, LPos, LCents);
    AppendAsciiLit(LBuf, LPos, ',"ok":true}');
    if (not ParseJsonIdFast(@LBuf[0], LPos, LParsedId)) or (LParsedId <> LExpectedId) then
      raise Exception.Create('Fast JSON id mismatch');
  end;
end;

{$IFDEF USE_NESLIB_JSON}
procedure ExecuteJsonNeslibUnit(AUnit: PWorkUnit);
const
  LOOP_COUNT = 48;
var
  LDoc, LParsed: IJsonDocument;
  LText: string;
  J, LExpectedId: Integer;
begin
  for J := 1 to LOOP_COUNT do
  begin
    LExpectedId := AUnit^.Index + J;
    LDoc := TJsonDocument.CreateDictionary;
    LDoc.Root.AddOrSetValue('id', LExpectedId);
    LDoc.Root.AddOrSetValue('symbol', 'AAPL');
    LDoc.Root.AddOrSetValue('price', 192.45 + AUnit^.Index * 0.01);
    LDoc.Root.AddOrSetValue('ok', True);
    LText := LDoc.ToJson(False);
    LParsed := TJsonDocument.Parse(LText);
    if LParsed.Root.Values['id'].ToInteger(-1) <> LExpectedId then
      raise Exception.Create('Neslib JSON id mismatch');
  end;
end;
{$ENDIF}

{$IFDEF USE_JDO}
type
  TJdoIdSaxParser = class(TJsonAbstractParser)
  private
    FId: Integer;
  protected
    function CreateRootObject: TJsonAbstractParser.PObjectData; override;
    function CreateRootArray: TJsonAbstractParser.PArrayData; override;
    function CreateRootPrimitive: TJsonAbstractParser.PItemData; override;
    procedure Cleanup; override;
    procedure ClearRootObject(Data: TJsonAbstractParser.PObjectData); override;
    procedure ClearRootArray(Data: TJsonAbstractParser.PArrayData); override;
    procedure ClearRootPrimitive(Data: TJsonAbstractParser.PItemData); override;
    function AddObjectProperty(Data: TJsonAbstractParser.PObjectData;
      var PropName: string): TJsonAbstractParser.PObjectData; override;
    function AddArrayProperty(Data: TJsonAbstractParser.PObjectData;
      var PropName: string): TJsonAbstractParser.PArrayData; override;
    function AddProperty(Data: TJsonAbstractParser.PObjectData;
      var PropName: string): TJsonAbstractParser.PItemData; override;
    function AddObjectElement(Data: TJsonAbstractParser.PArrayData): TJsonAbstractParser.PObjectData; override;
    function AddArrayElement(Data: TJsonAbstractParser.PArrayData): TJsonAbstractParser.PArrayData; override;
    function AddElement(Data: TJsonAbstractParser.PArrayData): TJsonAbstractParser.PItemData; override;
    procedure SetNullValue(Data: TJsonAbstractParser.PItemData); override;
    procedure SetStrValue(Data: TJsonAbstractParser.PItemData; var Value: string); override;
    procedure SetIntValue(Data: TJsonAbstractParser.PItemData; const Value: Integer); override;
    procedure SetLongValue(Data: TJsonAbstractParser.PItemData; const Value: Int64); override;
    procedure SetULongValue(Data: TJsonAbstractParser.PItemData; const Value: UInt64); override;
    procedure SetFloatValue(Data: TJsonAbstractParser.PItemData; const Value: Double); override;
    procedure SetBoolValue(Data: TJsonAbstractParser.PItemData; const Value: Boolean); override;
  public
    property ParsedId: Integer read FId;
  end;

function TJdoIdSaxParser.CreateRootObject: TJsonAbstractParser.PObjectData;
begin
  FId := -1;
  Result := TJsonAbstractParser.PObjectData(1);
end;

function TJdoIdSaxParser.CreateRootArray: TJsonAbstractParser.PArrayData;
begin
  Result := nil;
end;

function TJdoIdSaxParser.CreateRootPrimitive: TJsonAbstractParser.PItemData;
begin
  Result := nil;
end;

procedure TJdoIdSaxParser.Cleanup;
begin
  FId := -1;
end;

procedure TJdoIdSaxParser.ClearRootObject(Data: TJsonAbstractParser.PObjectData);
begin
  FId := -1;
end;

procedure TJdoIdSaxParser.ClearRootArray(Data: TJsonAbstractParser.PArrayData);
begin
end;

procedure TJdoIdSaxParser.ClearRootPrimitive(Data: TJsonAbstractParser.PItemData);
begin
end;

function TJdoIdSaxParser.AddObjectProperty(Data: TJsonAbstractParser.PObjectData;
  var PropName: string): TJsonAbstractParser.PObjectData;
begin
  Result := nil;
end;

function TJdoIdSaxParser.AddArrayProperty(Data: TJsonAbstractParser.PObjectData;
  var PropName: string): TJsonAbstractParser.PArrayData;
begin
  Result := nil;
end;

function TJdoIdSaxParser.AddProperty(Data: TJsonAbstractParser.PObjectData;
  var PropName: string): TJsonAbstractParser.PItemData;
begin
  if PropName = 'id' then
    Result := TJsonAbstractParser.PItemData(1)
  else
    Result := nil;
end;

function TJdoIdSaxParser.AddObjectElement(Data: TJsonAbstractParser.PArrayData): TJsonAbstractParser.PObjectData;
begin
  Result := nil;
end;

function TJdoIdSaxParser.AddArrayElement(Data: TJsonAbstractParser.PArrayData): TJsonAbstractParser.PArrayData;
begin
  Result := nil;
end;

function TJdoIdSaxParser.AddElement(Data: TJsonAbstractParser.PArrayData): TJsonAbstractParser.PItemData;
begin
  Result := nil;
end;

procedure TJdoIdSaxParser.SetNullValue(Data: TJsonAbstractParser.PItemData);
begin
end;

procedure TJdoIdSaxParser.SetStrValue(Data: TJsonAbstractParser.PItemData; var Value: string);
begin
end;

procedure TJdoIdSaxParser.SetIntValue(Data: TJsonAbstractParser.PItemData; const Value: Integer);
begin
  if Data = TJsonAbstractParser.PItemData(1) then
    FId := Value;
end;

procedure TJdoIdSaxParser.SetLongValue(Data: TJsonAbstractParser.PItemData; const Value: Int64);
begin
  if Data = TJsonAbstractParser.PItemData(1) then
    FId := Integer(Value);
end;

procedure TJdoIdSaxParser.SetULongValue(Data: TJsonAbstractParser.PItemData; const Value: UInt64);
begin
  if Data = TJsonAbstractParser.PItemData(1) then
    FId := Integer(Value);
end;

procedure TJdoIdSaxParser.SetFloatValue(Data: TJsonAbstractParser.PItemData; const Value: Double);
begin
end;

procedure TJdoIdSaxParser.SetBoolValue(Data: TJsonAbstractParser.PItemData; const Value: Boolean);
begin
end;

procedure ExecuteJsonJdoUnit(AUnit: PWorkUnit);
const
  LOOP_COUNT = 48;
var
  LDoc, LParsed: JsonDataObjects.TJsonObject;
  LText: string;
  J, LExpectedId: Integer;
begin
  for J := 1 to LOOP_COUNT do
  begin
    LExpectedId := AUnit^.Index + J;
    LDoc := JsonDataObjects.TJsonObject.Create;
    try
      LDoc.I['id'] := LExpectedId;
      LDoc.S['symbol'] := 'AAPL';
      LDoc.F['price'] := 192.45 + AUnit^.Index * 0.01;
      LDoc.B['ok'] := True;
      LText := LDoc.ToJSON(True);
    finally
      LDoc.Free;
    end;
    LParsed := JsonDataObjects.TJsonObject.Parse(LText) as JsonDataObjects.TJsonObject;
    try
      if (LParsed = nil) or (LParsed.I['id'] <> LExpectedId) then
        raise Exception.Create('JsonDataObjects DOM id mismatch');
    finally
      LParsed.Free;
    end;
  end;
end;

procedure ExecuteJsonJdoSaxUnit(AUnit: PWorkUnit);
const
  LOOP_COUNT = 48;
var
  LBuf: array[0..255] of AnsiChar;
  LParser: TJdoIdSaxParser;
  LPos, J, LExpectedId: Integer;
  LCents: Cardinal;
begin
  LParser := TJdoIdSaxParser.Create;
  try
    for J := 1 to LOOP_COUNT do
    begin
      LExpectedId := AUnit^.Index + J;
      LCents := Cardinal(19245 + AUnit^.Index);
      LPos := 0;
      AppendAsciiLit(LBuf, LPos, '{"id":');
      AppendUIntAscii(LBuf, LPos, Cardinal(LExpectedId));
      AppendAsciiLit(LBuf, LPos, ',"symbol":"AAPL","price":');
      AppendCentsAscii(LBuf, LPos, LCents);
      AppendAsciiLit(LBuf, LPos, ',"ok":true}');
      LParser.ParseUtf8(@LBuf[0], LPos);
      if LParser.ParsedId <> LExpectedId then
        raise Exception.Create('JsonDataObjects SAX id mismatch');
    end;
  finally
    LParser.Free;
  end;
end;
{$ENDIF}

procedure ExecuteSvgUnit(AUnit: PWorkUnit);
var
  LPath, LSvg, LLoaded: string;
  LStream: TStringStream;
  LBytes: TBytes;
begin
  LPath := IncludeTrailingPathDelimiter(AUnit^.TempDir) +
    Format('demo_svg_%d.svg', [AUnit^.Index]);
  LSvg := GenerateBenchmarkSvg(12);
  LBytes := TEncoding.UTF8.GetBytes(UnicodeString(LSvg));
  try
    LStream := TStringStream.Create('');
    try
      if Length(LBytes) > 0 then
        LStream.WriteBuffer(LBytes[0], Length(LBytes));
      LStream.SaveToFile(LPath);
    finally
      LStream.Free;
    end;
    LStream := TStringStream.Create('');
    try
      LStream.LoadFromFile(LPath);
      LLoaded := LStream.DataString;
    finally
      LStream.Free;
    end;
    if CountSvgRects(LLoaded) <> 13 then
      raise Exception.Create('SVG rect count mismatch');
    if AUnit^.Index = 0 then
      AUnit^.SvgXml := LLoaded;
  finally
    SysUtils.DeleteFile(LPath);
  end;
end;

procedure ExecuteZlibUnit(AUnit: PWorkUnit);
const
  RAW_LEN = 262144;
var
  LRaw, LOut: array of Byte;
  LCompStream, LDecompStream: TMemoryStream;
  {$IFDEF FPC}
  LZip: TCompressionStream;
  LUnzip: TDecompressionStream;
  {$ELSE}
  LZip: TZCompressionStream;
  LUnzip: TZDecompressionStream;
  {$ENDIF}
  I: Integer;
begin
  SetLength(LRaw, RAW_LEN);
  for I := 0 to RAW_LEN - 1 do
    LRaw[I] := Byte((I mod 31) + (AUnit^.Index and 7));

  LCompStream := TMemoryStream.Create;
  LDecompStream := TMemoryStream.Create;
  try
    {$IFDEF FPC}
    LZip := TCompressionStream.Create(clFastest, LCompStream);
    {$ELSE}
    LZip := TZCompressionStream.Create(clFastest, LCompStream);
    {$ENDIF}
    try
      LZip.WriteBuffer(LRaw[0], RAW_LEN);
    finally
      LZip.Free;
    end;

    LCompStream.Position := 0;
    {$IFDEF FPC}
    LUnzip := TDecompressionStream.Create(LCompStream);
    {$ELSE}
    LUnzip := TZDecompressionStream.Create(LCompStream);
    {$ENDIF}
    try
      SetLength(LOut, RAW_LEN);
      if LUnzip.Read(LOut[0], RAW_LEN) <> RAW_LEN then
        raise Exception.Create('ZLib decompress length mismatch');
    finally
      LUnzip.Free;
    end;

    if LOut[RAW_LEN - 1] <> LRaw[RAW_LEN - 1] then
      raise Exception.Create('ZLib round-trip byte mismatch');
  finally
    LDecompStream.Free;
    LCompStream.Free;
  end;
end;

procedure ExecuteCryptoUnit(AUnit: PWorkUnit);
const
  PLAIN_LEN = 524288;
var
  LKey, LIv, LPlain, LCipher, LBack: TBytes;
  I: Integer;
begin
  SetLength(LKey, 32);
  SetLength(LIv, 16);
  SetLength(LPlain, PLAIN_LEN);
  for I := 0 to 31 do LKey[I] := Byte((I + AUnit^.Index) and $FF);
  for I := 0 to 15 do LIv[I] := Byte((I * 3 + AUnit^.Index) and $FF);
  for I := 0 to PLAIN_LEN - 1 do LPlain[I] := Byte((I * 11 + AUnit^.Index) and $FF);

  if not Aes256CbcEncrypt(LKey, LIv, LPlain, LCipher) then
    raise Exception.Create('AES-256 encrypt failed');
  if not Aes256CbcDecrypt(LKey, LIv, LCipher, LBack) then
    raise Exception.Create('AES-256 decrypt failed');
  if (Length(LBack) <> PLAIN_LEN) or (LBack[PLAIN_LEN - 1] <> LPlain[PLAIN_LEN - 1]) then
    raise Exception.Create('AES-256 round-trip mismatch');
end;

procedure InitDemoSqliteDb(const ADbPath: string);
{$IFDEF FPC}
var
  LConn: TSQLite3Connection;
  LTrans: TSQLTransaction;
begin
  SysUtils.DeleteFile(ADbPath);
  SysUtils.DeleteFile(ADbPath + '-wal');
  SysUtils.DeleteFile(ADbPath + '-shm');
  LConn := TSQLite3Connection.Create(nil);
  LTrans := TSQLTransaction.Create(nil);
  try
    LConn.DatabaseName := ADbPath;
    LConn.Transaction := LTrans;
    LTrans.Options := [stoUseImplicit];
    LConn.Open;
    LConn.ExecuteDirect('PRAGMA journal_mode=WAL;');
    LConn.Close;
    LTrans.Options := [];
    LConn.Open;
    LTrans.StartTransaction;
    LConn.ExecuteDirect('CREATE TABLE IF NOT EXISTS bench (id INTEGER PRIMARY KEY, val TEXT);');
    LTrans.Commit;
  finally
    LTrans.Free;
    LConn.Free;
  end;
end;
{$ELSE}
var
  LConn: TFDConnection;
begin
  SysUtils.DeleteFile(ADbPath);
  SysUtils.DeleteFile(ADbPath + '-wal');
  SysUtils.DeleteFile(ADbPath + '-shm');
  LConn := TFDConnection.Create(nil);
  try
    LConn.DriverName := 'SQLite';
    LConn.ResourceOptions.SilentMode := True;
    LConn.Params.Values['Database'] := ADbPath;
    LConn.Params.Values['SharedCache'] := 'False';
    LConn.Params.Values['LockingMode'] := 'Normal';
    LConn.Params.Values['JournalMode'] := 'WAL';
    LConn.Params.Values['Synchronous'] := 'Normal';
    LConn.Params.Values['BusyTimeout'] := '5000';
    LConn.Connected := True;
    LConn.ExecSQL('PRAGMA journal_mode=WAL;');
    LConn.ExecSQL('CREATE TABLE IF NOT EXISTS bench (id INTEGER PRIMARY KEY, val TEXT);');
  finally
    LConn.Free;
  end;
end;
{$ENDIF}

procedure ExecuteSqliteUnit(AUnit: PWorkUnit);
{$IFDEF FPC}
var
  LConn: TSQLite3Connection;
  LTrans: TSQLTransaction;
  LQry: TSQLQuery;
begin
  LConn := TSQLite3Connection.Create(nil);
  LTrans := TSQLTransaction.Create(nil);
  LQry := TSQLQuery.Create(nil);
  try
    LConn.DatabaseName := AUnit^.DbPath;
    LConn.Transaction := LTrans;
    LQry.Database := LConn;
    LQry.Transaction := LTrans;
    // FPC sqlite3conn requires serializing connection open/write/read to avoid WAL deadlock.
    GSqliteWriteLock.Enter;
    try
      LConn.Open;
      LConn.ExecuteDirect('PRAGMA busy_timeout=5000;');
      if LTrans.Active then
        LTrans.Commit;
      LTrans.StartTransaction;
      LQry.SQL.Text := 'INSERT OR REPLACE INTO bench (id, val) VALUES (:id, :val)';
      LQry.ParamByName('id').AsInteger := AUnit^.Index;
      LQry.ParamByName('val').AsString := 'row-' + IntToStr(AUnit^.Index);
      LQry.ExecSQL;
      LTrans.Commit;

      LTrans.StartTransaction;
      LQry.SQL.Text := 'SELECT val FROM bench WHERE id = :id';
      LQry.ParamByName('id').AsInteger := AUnit^.Index;
      LQry.Open;
      if LQry.FieldByName('val').AsString <> 'row-' + IntToStr(AUnit^.Index) then
        raise Exception.Create('SQLite read mismatch');
      LQry.Close;
      LTrans.Commit;
      LConn.Close;
    finally
      GSqliteWriteLock.Leave;
    end;
  finally
    LQry.Free;
    LTrans.Free;
    LConn.Free;
  end;
end;
{$ELSE}
var
  LConn: TFDConnection;
  LQry: TFDQuery;
begin
  LConn := TFDConnection.Create(nil);
  LQry := TFDQuery.Create(nil);
  try
    LConn.DriverName := 'SQLite';
    LConn.ResourceOptions.SilentMode := True;
    LConn.Params.Values['Database'] := AUnit^.DbPath;
    LConn.Params.Values['SharedCache'] := 'False';
    LConn.Params.Values['LockingMode'] := 'Normal';
    LConn.Params.Values['Synchronous'] := 'Normal';
    LConn.Params.Values['BusyTimeout'] := '5000';
    LQry.Connection := LConn;
    // Serialize connection open + write/read to avoid WAL busy-retry stalls across threads.
    GSqliteWriteLock.Enter;
    try
      LConn.Connected := True;
      LConn.ExecSQL('PRAGMA busy_timeout=5000;');
      LConn.StartTransaction;
      LQry.SQL.Text := 'INSERT OR REPLACE INTO bench (id, val) VALUES (:id, :val)';
      LQry.ParamByName('id').AsInteger := AUnit^.Index;
      LQry.ParamByName('val').AsString := 'row-' + IntToStr(AUnit^.Index);
      LQry.ExecSQL;
      LConn.Commit;

      LQry.SQL.Text := 'SELECT val FROM bench WHERE id = :id';
      LQry.ParamByName('id').AsInteger := AUnit^.Index;
      LQry.Open;
      if LQry.FieldByName('val').AsString <> 'row-' + IntToStr(AUnit^.Index) then
        raise Exception.Create('SQLite read mismatch');
      LQry.Close;
    finally
      GSqliteWriteLock.Leave;
    end;
  finally
    LQry.Free;
    LConn.Free;
  end;
end;
{$ENDIF}

procedure InitSharedSqlite(const ADbPath: string; out AShared: TSharedSqlite);
begin
  {$IFDEF FPC}
  AShared.Conn := TSQLite3Connection.Create(nil);
  AShared.Trans := TSQLTransaction.Create(nil);
  AShared.QryInsert := TSQLQuery.Create(nil);
  AShared.QrySelect := TSQLQuery.Create(nil);
  try
    AShared.Conn.DatabaseName := ADbPath;
    AShared.Conn.Transaction := AShared.Trans;
    AShared.QryInsert.Database := AShared.Conn;
    AShared.QryInsert.Transaction := AShared.Trans;
    AShared.QrySelect.Database := AShared.Conn;
    AShared.QrySelect.Transaction := AShared.Trans;
    AShared.Conn.Open;
    AShared.Conn.ExecuteDirect('PRAGMA busy_timeout=5000;');
    if AShared.Trans.Active then
      AShared.Trans.Commit;
    AShared.QryInsert.SQL.Text := 'INSERT OR REPLACE INTO bench (id, val) VALUES (:id, :val)';
    AShared.QrySelect.SQL.Text := 'SELECT val FROM bench WHERE id = :id';
  except
    AShared.QrySelect.Free;
    AShared.QryInsert.Free;
    AShared.Trans.Free;
    AShared.Conn.Free;
    FillChar(AShared, SizeOf(AShared), 0);
    raise;
  end;
  {$ELSE}
  AShared.Conn := TFDConnection.Create(nil);
  AShared.QryInsert := TFDQuery.Create(nil);
  AShared.QrySelect := TFDQuery.Create(nil);
  try
    AShared.Conn.DriverName := 'SQLite';
    AShared.Conn.ResourceOptions.SilentMode := True;
    AShared.Conn.Params.Values['Database'] := ADbPath;
    AShared.Conn.Params.Values['SharedCache'] := 'False';
    AShared.Conn.Params.Values['LockingMode'] := 'Normal';
    AShared.Conn.Params.Values['Synchronous'] := 'Normal';
    AShared.Conn.Params.Values['BusyTimeout'] := '5000';
    AShared.Conn.Connected := True;
    AShared.Conn.ExecSQL('PRAGMA busy_timeout=5000;');
    AShared.QryInsert.Connection := AShared.Conn;
    AShared.QryInsert.SQL.Text := 'INSERT OR REPLACE INTO bench (id, val) VALUES (:id, :val)';
    AShared.QryInsert.Params[0].AsInteger := 0;
    AShared.QryInsert.Params[1].AsString := '';
    AShared.QryInsert.Prepare;
    AShared.QrySelect.Connection := AShared.Conn;
    AShared.QrySelect.SQL.Text := 'SELECT val FROM bench WHERE id = :id';
    AShared.QrySelect.Params[0].AsInteger := 0;
    AShared.QrySelect.Prepare;
  except
    AShared.QrySelect.Free;
    AShared.QryInsert.Free;
    AShared.Conn.Free;
    FillChar(AShared, SizeOf(AShared), 0);
    raise;
  end;
  {$ENDIF}
end;

procedure FreeSharedSqlite(var AShared: TSharedSqlite);
begin
  {$IFDEF FPC}
  AShared.QrySelect.Free;
  AShared.QryInsert.Free;
  AShared.Trans.Free;
  AShared.Conn.Free;
  {$ELSE}
  AShared.QrySelect.Free;
  AShared.QryInsert.Free;
  AShared.Conn.Free;
  {$ENDIF}
  FillChar(AShared, SizeOf(AShared), 0);
end;

procedure ExecuteSqlitePooledUnit(AUnit: PWorkUnit);
var
  LExpected: string;
  LS: PSharedSqlite;
begin
  LExpected := 'row-' + IntToStr(AUnit^.Index);
  LS := AUnit^.SharedSqlite;
  GSqliteWriteLock.Enter;
  try
    {$IFDEF FPC}
    LS^.Trans.StartTransaction;
    try
      LS^.QryInsert.ParamByName('id').AsInteger := AUnit^.Index;
      LS^.QryInsert.ParamByName('val').AsString := LExpected;
      LS^.QryInsert.ExecSQL;
      LS^.Trans.Commit;
    except
      LS^.Trans.Rollback;
      raise;
    end;
    LS^.Trans.StartTransaction;
    try
      LS^.QrySelect.ParamByName('id').AsInteger := AUnit^.Index;
      LS^.QrySelect.Open;
      if LS^.QrySelect.FieldByName('val').AsString <> LExpected then
        raise Exception.Create('SQLite pooled read mismatch');
      LS^.QrySelect.Close;
      LS^.Trans.Commit;
    except
      LS^.QrySelect.Close;
      LS^.Trans.Rollback;
      raise;
    end;
    {$ELSE}
    LS^.Conn.StartTransaction;
    try
      LS^.QryInsert.Params[0].AsInteger := AUnit^.Index;
      LS^.QryInsert.Params[1].AsString := LExpected;
      LS^.QryInsert.ExecSQL;
      LS^.Conn.Commit;
    except
      LS^.Conn.Rollback;
      raise;
    end;
    LS^.QrySelect.Params[0].AsInteger := AUnit^.Index;
    LS^.QrySelect.Open;
    try
      if LS^.QrySelect.Fields[0].AsString <> LExpected then
        raise Exception.Create('SQLite pooled read mismatch');
    finally
      LS^.QrySelect.Close;
    end;
    {$ENDIF}
  finally
    GSqliteWriteLock.Leave;
  end;
end;

procedure InitSharedNativeSqlite(const ADbPath, ALibPath: string;
  out AShared: TSharedNativeSqlite);
begin
  SysUtils.DeleteFile(ADbPath);
  SysUtils.DeleteFile(ADbPath + '-wal');
  SysUtils.DeleteFile(ADbPath + '-shm');
  FillChar(AShared, SizeOf(AShared), 0);
  AShared.Pool := TCoroSqlitePool.Create(ADbPath, ALibPath, 1, 5000);
  try
    AShared.Conn := AShared.Pool.Acquire;
    AShared.Conn.Exec('PRAGMA journal_mode=WAL;');
    AShared.Conn.Exec('PRAGMA synchronous=NORMAL;');
    AShared.Conn.Exec('CREATE TABLE IF NOT EXISTS bench (id INTEGER PRIMARY KEY, val TEXT);');
    AShared.StmtInsert := AShared.Conn.Prepare('INSERT OR REPLACE INTO bench (id, val) VALUES (?, ?)');
    AShared.StmtSelect := AShared.Conn.Prepare('SELECT val FROM bench WHERE id = ?');
  except
    AShared.StmtSelect.Free;
    AShared.StmtInsert.Free;
    if AShared.Conn <> nil then
      AShared.Pool.Release(AShared.Conn);
    AShared.Pool.Free;
    FillChar(AShared, SizeOf(AShared), 0);
    raise;
  end;
end;

procedure FreeSharedNativeSqlite(var AShared: TSharedNativeSqlite);
begin
  AShared.StmtSelect.Free;
  AShared.StmtInsert.Free;
  if (AShared.Pool <> nil) and (AShared.Conn <> nil) then
    AShared.Pool.Release(AShared.Conn);
  AShared.Pool.Free;
  FillChar(AShared, SizeOf(AShared), 0);
end;

procedure ExecuteSqliteNativeUnit(AUnit: PWorkUnit);
var
  LExpected: string;
  LS: PSharedNativeSqlite;
begin
  LExpected := 'row-' + IntToStr(AUnit^.Index);
  LS := AUnit^.SharedNativeSqlite;
  GSqliteWriteLock.Enter;
  try
    LS^.Conn.BeginTransaction;
    try
      LS^.StmtInsert.Reset;
      LS^.StmtInsert.BindInt64(1, AUnit^.Index);
      LS^.StmtInsert.BindText(2, LExpected);
      LS^.StmtInsert.ExecStep;
      LS^.Conn.Commit;
    except
      LS^.Conn.Rollback;
      raise;
    end;

    LS^.StmtSelect.Reset;
    LS^.StmtSelect.BindInt64(1, AUnit^.Index);
    try
      if (not LS^.StmtSelect.StepRow) or (LS^.StmtSelect.ColumnText(0) <> LExpected) then
        raise Exception.Create('Native SQLite read mismatch');
    finally
      LS^.StmtSelect.Reset;
    end;
  finally
    GSqliteWriteLock.Leave;
  end;
end;

{$IFDEF USE_ZSQLITE}
procedure InitDemoZSqliteDb(const ADbPath, ADllPath: string; AMaxPool: Integer;
  out APool: TZSqlitePool);
var
  LOpen: TZSqliteOptions;
  LPoolOpts: TZSqlitePoolOptions;
  LConn: TZSqliteDb;
begin
  SysUtils.DeleteFile(ADbPath);
  SysUtils.DeleteFile(ADbPath + '-wal');
  SysUtils.DeleteFile(ADbPath + '-shm');
  LOpen := Default(TZSqliteOptions);
  LOpen.FileName := ADbPath;
  LOpen.Mode := sqliteCreate;
  LOpen.BusyTimeoutMs := 5000;
  LOpen.LibraryPath := ADllPath;

  LPoolOpts := TZSqlitePoolOptions.Default(LOpen);
  if AMaxPool < 1 then
    AMaxPool := 1;
  LPoolOpts.MaxSize := AMaxPool;
  LPoolOpts.IdleTimeoutMs := 60000;
  LPoolOpts.PingOnAcquire := False;
  APool := TZSqlitePool.Create(LPoolOpts);
  try
    LConn := APool.Acquire;
    try
      LConn.Execute('PRAGMA journal_mode=WAL;');
      LConn.Execute('PRAGMA synchronous=NORMAL;');
      LConn.Execute('CREATE TABLE IF NOT EXISTS bench (id INTEGER PRIMARY KEY, val TEXT);');
    finally
      APool.Release(LConn);
    end;
  except
    FreeAndNil(APool);
    raise;
  end;
end;

procedure ExecuteZSqliteUnit(AUnit: PWorkUnit);
var
  LConn: TZSqliteDb;
  LRes: TPgQueryResult;
  LExpected: string;
begin
  LExpected := 'row-' + IntToStr(AUnit^.Index);
  // Route all pooled WAL write/read ops through the single-writer lane to avoid
  // multi-connection WAL -shm thrashing (50x faster than 4 competing writers).
  GSqliteWriteLock.Enter;
  try
    LConn := AUnit^.ZSqlitePool.Acquire;
    try
      LConn.BeginTransaction;
      try
        LConn.QueryParams('INSERT OR REPLACE INTO bench (id, val) VALUES (?, ?)',
          [TPgParam.FromInt(AUnit^.Index), TPgParam.FromText(LExpected)]);
        LConn.Commit;
      except
        LConn.Rollback;
        raise;
      end;
      LRes := LConn.QueryParams('SELECT val FROM bench WHERE id = ?',
        [TPgParam.FromInt(AUnit^.Index)]);
      if (Length(LRes.Sets) = 0) or (Length(LRes.Sets[0].Rows) = 0) or
         (LRes.Sets[0].Rows[0][0].Text <> LExpected) then
        raise Exception.Create('ZSqlite read mismatch');
    finally
      AUnit^.ZSqlitePool.Release(LConn);
    end;
  finally
    GSqliteWriteLock.Leave;
  end;
end;
{$ENDIF}

procedure ExecuteHttpUnit(AUnit: PWorkUnit);
var
  LBaseUrl, LBody, LResp: string;
  {$IFDEF FPC}
  LClient: TFPHTTPClient;
  LOut: TStringStream;
  {$ELSE}
  LClient: THTTPClient;
  LPostStream: TStringStream;
  LHttpResp: IHTTPResponse;
  {$ENDIF}
begin
  if AUnit^.ServerPort = 0 then
    raise Exception.Create('Loopback HTTP server port is 0');
  LBaseUrl := Format('http://127.0.0.1:%d', [AUnit^.ServerPort]);
  LBody := Format('post-%d', [AUnit^.Index]);

  {$IFDEF FPC}
  LClient := TFPHTTPClient.Create(nil);
  LOut := TStringStream.Create('');
  try
    LClient.AllowRedirect := False;
    LClient.Get(LBaseUrl + '/get', LOut);
    if LOut.DataString <> 'DEMO_GET_OK' then
      raise Exception.Create('HTTP GET mismatch');
    LResp := LClient.SimpleFormPost(LBaseUrl + '/post', LBody);
    if Pos(LBody, LResp) = 0 then
      raise Exception.Create('HTTP POST mismatch');
  finally
    LOut.Free;
    LClient.Free;
  end;
  {$ELSE}
  LClient := THTTPClient.Create;
  LPostStream := TStringStream.Create(LBody, TEncoding.UTF8);
  try
    LHttpResp := LClient.Get(LBaseUrl + '/get');
    if LHttpResp.ContentAsString(TEncoding.UTF8) <> 'DEMO_GET_OK' then
      raise Exception.Create('HTTP GET mismatch');
    LPostStream.Position := 0;
    LHttpResp := LClient.Post(LBaseUrl + '/post', LPostStream);
    LResp := LHttpResp.ContentAsString(TEncoding.UTF8);
    if LResp <> LBody then
      raise Exception.Create('HTTP POST mismatch');
  finally
    LPostStream.Free;
    LClient.Free;
  end;
  {$ENDIF}
end;

procedure ExecuteWebSocketUnit(AUnit: PWorkUnit);
var
  LErr: string;
begin
  {$IFDEF MSWINDOWS}
  if AUnit^.ServerPort = 0 then
    raise Exception.Create('Loopback WebSocket server port is 0');
  if not WsLoopbackEcho(AUnit^.ServerPort, 32, AnsiString('WS_PING_' + IntToStr(AUnit^.Index)), LErr) then
    raise Exception.Create(LErr);
  {$ELSE}
  raise Exception.Create('WebSocket loopback requires Windows Winsock');
  {$ENDIF}
end;

procedure ExecuteProducerConsumerUnit(AUnit: PWorkUnit);
var
  I: Integer;
  LSum: Int64;
begin
  LSum := 0;
  for I := 1 to 350000 do
    Inc(LSum, (I * (AUnit^.Index + 1)) mod 97);
  AUnit^.SumOut := LSum;
end;

{$IFDEF MSWINDOWS}
const
  IOCP_BLOCK_LEN = 4096;
  IOCP_PIPE_MSG_LEN = 64;

type
  TIocpPipeServerThread = class(TThread)
  private
    FPipes: array of THandle;
    FDelayMs: Cardinal;
    FReady: SyncObjs.TEvent;
  protected
    procedure Execute; override;
  public
    constructor Create(const APipes: array of THandle; ADelayMs: Cardinal;
      AReady: SyncObjs.TEvent);
  end;

constructor TIocpPipeServerThread.Create(const APipes: array of THandle;
  ADelayMs: Cardinal; AReady: SyncObjs.TEvent);
var
  I: Integer;
begin
  inherited Create(True);
  FreeOnTerminate := False;
  SetLength(FPipes, Length(APipes));
  for I := 0 to High(APipes) do
    FPipes[I] := APipes[I];
  FDelayMs := ADelayMs;
  FReady := AReady;
end;

procedure TIocpPipeServerThread.Execute;
var
  I: Integer;
  LBuf: array[0..IOCP_PIPE_MSG_LEN - 1] of Byte;
  LWritten: DWORD;
begin
  FReady.WaitFor(5000);
  if FDelayMs > 0 then
    Sleep(FDelayMs);
  for I := 0 to High(FPipes) do
  begin
    FillChar(LBuf, SizeOf(LBuf), Byte((I * 19 + 5) and $FF));
    LWritten := 0;
    WriteFile(FPipes[I], LBuf[0], IOCP_PIPE_MSG_LEN, LWritten, nil);
  end;
end;

function MakeIocpBlockByte(ABlockIdx, AOffset: Integer): Byte;
begin
  Result := Byte((ABlockIdx * 37 + AOffset * 13 + 7) and $FF);
end;

function RunIocpFileScenario(AMode: TDemoMode; const AConfig: TDemoRunConfig;
  AOnPump: TDemoUiPumpProc; AUserData: Pointer): TDemoBenchResult;
var
  LCount, I, J, LDone: Integer;
  LPath: string;
  LStream: TFileStream;
  LWriteBuf: array[0..IOCP_BLOCK_LEN - 1] of Byte;
  LHandle: THandle;
  LReadBufs: array of PByte;
  LBufPool: TCoroBlockPool;
  LIocp: TCoroIocpEngine;
  LOps: array of PCoroIocpOp;
  LFramePool: TCoroBlockPool;
  LFrames: array of PDemoFrame;
  LFutures: array of TCoroFuture;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LDoneEvent: SyncObjs.TEvent;
  LOvl: TOverlapped;
  LRead: DWORD;
  LStartMs, LPollStart, LPollDt: Double;
begin
  LCount := ScenarioUnitCount(dsIocpFile, AConfig.ScaleFactor);
  Result.Scenario := dsIocpFile;
  Result.Mode := AMode;
  Result.Success := False;
  Result.ElapsedMs := 0;
  Result.Operations := LCount;
  Result.OpsPerSec := 0;
  Result.MaxUiStallMs := 0;
  Result.SvgPreviewXml := '';
  Result.ErrorMessage := '';

  ForceDirectories(AConfig.TempDir);
  LPath := IncludeTrailingPathDelimiter(AConfig.TempDir) + 'coro_demo_iocp.bin';
  LStream := TFileStream.Create(LPath, fmCreate or fmShareDenyNone);
  try
    for I := 0 to LCount - 1 do
    begin
      for J := 0 to IOCP_BLOCK_LEN - 1 do
        LWriteBuf[J] := MakeIocpBlockByte(I, J);
      LStream.WriteBuffer(LWriteBuf[0], IOCP_BLOCK_LEN);
    end;
  finally
    LStream.Free;
  end;

  try
    if AMode = dmTraditional then
    begin
      LHandle := CreateFileW(PWideChar(WideString(LPath)), GENERIC_READ,
        FILE_SHARE_READ, nil, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0);
      if LHandle = INVALID_HANDLE_VALUE then
        raise Exception.CreateFmt('CreateFileW sync failed: %d', [GetLastError]);
      try
        LStartMs := NowMsDouble;
        for I := 0 to LCount - 1 do
        begin
          FillChar(LOvl, SizeOf(LOvl), 0);
          LOvl.Offset := DWORD(UInt64(I) * IOCP_BLOCK_LEN);
          LRead := 0;
          if (not ReadFile(LHandle, LWriteBuf[0], IOCP_BLOCK_LEN, LRead, @LOvl)) or
             (LRead <> IOCP_BLOCK_LEN) then
            raise Exception.Create('Sync ReadFile failed');
          if LWriteBuf[IOCP_BLOCK_LEN - 1] <> MakeIocpBlockByte(I, IOCP_BLOCK_LEN - 1) then
            raise Exception.Create('Sync ReadFile verify mismatch');
        end;
        Result.ElapsedMs := NowMsDouble - LStartMs;
        Result.MaxUiStallMs := Result.ElapsedMs;
        Result.Success := True;
      finally
        CloseHandle(LHandle);
      end;
    end
    else
    begin
      LHandle := CreateFileW(PWideChar(WideString(LPath)), GENERIC_READ,
        FILE_SHARE_READ, nil, OPEN_EXISTING, FILE_FLAG_OVERLAPPED, 0);
      if LHandle = INVALID_HANDLE_VALUE then
        raise Exception.CreateFmt('CreateFileW overlapped failed: %d', [GetLastError]);
      LIocp := TCoroIocpEngine.Create(LCount + 8);
      LBufPool := TCoroBlockPool.Create(IOCP_BLOCK_LEN, LCount, False);
      LFramePool := TCoroBlockPool.Create(SizeOf(TDemoFrame), LCount, False);
      LSched := TCoroScheduler.Create;
      LEndpoint := TCoroPostEndpoint.Create(LSched);
      LDoneEvent := SyncObjs.TEvent.Create(nil, False, False, '');
      SetLength(LReadBufs, LCount);
      SetLength(LOps, LCount);
      SetLength(LFrames, LCount);
      SetLength(LFutures, LCount);
      try
        if not LIocp.AssociateHandle(LHandle) then
          raise Exception.Create('IOCP AssociateHandle failed');
        LSched.Reserve(LCount + 8, LCount + 8, LCount + 8, 16);
        for I := 0 to LCount - 1 do
        begin
          LReadBufs[I] := PByte(LBufPool.Acquire);
          LFrames[I] := PDemoFrame(LFramePool.Acquire);
          FillChar(LFrames[I]^, SizeOf(TDemoFrame), 0);
          LFrames[I]^.Scheduler := LSched;
          LFutures[I] := TCoroFuture.Create;
          LSched.Spawn(LFrames[I], DemoWaitResume, nil);
        end;
        LSched.Poll(LCount + 8, 0);

        LStartMs := NowMsDouble;
        for I := 0 to LCount - 1 do
          LOps[I] := LIocp.SubmitRead(LHandle, LReadBufs[I], IOCP_BLOCK_LEN,
            Int64(I) * IOCP_BLOCK_LEN, LEndpoint, LFrames[I]^.Token, LFutures[I], LDoneEvent, NativeUInt(I));

        repeat
          LPollStart := NowMsDouble;
          LSched.Poll(64, 8);
//          if Assigned(AOnPump) then
//            AOnPump(AUserData);
          LPollDt := NowMsDouble - LPollStart;
          if LPollDt > Result.MaxUiStallMs then
            Result.MaxUiStallMs := LPollDt;
          LDone := 0;
          for I := 0 to LCount - 1 do
            if LFrames[I]^.WakeCount = 1 then
              Inc(LDone);
          if LDone < LCount then
            LDoneEvent.WaitFor(10);
        until LDone = LCount;
        Result.ElapsedMs := NowMsDouble - LStartMs;
        LIocp.WaitDrain(3000);

        Result.Success := True;
        for I := 0 to LCount - 1 do
        begin
          if (LOps[I] = nil) or (LOps[I]^.ErrorCode <> ERROR_SUCCESS) or
             (LOps[I]^.BytesTransferred <> IOCP_BLOCK_LEN) or
             (LReadBufs[I][IOCP_BLOCK_LEN - 1] <> MakeIocpBlockByte(I, IOCP_BLOCK_LEN - 1)) then
          begin
            Result.Success := False;
            if Result.ErrorMessage = '' then
              Result.ErrorMessage := Format('IOCP file op %d failed', [I]);
          end;
        end;
      finally
        LIocp.Shutdown;
        for I := 0 to LCount - 1 do
        begin
          if LOps[I] <> nil then
            LIocp.ReleaseOp(LOps[I]);
          if LFutures[I] <> nil then
            LFutures[I].Release;
          if LFrames[I] <> nil then
            LFramePool.Release(LFrames[I]);
          if LReadBufs[I] <> nil then
            LBufPool.Release(LReadBufs[I]);
        end;
        LEndpoint.Detach;
        LEndpoint.Release;
        LDoneEvent.Free;
        LSched.Free;
        LFramePool.Free;
        LBufPool.Free;
        LIocp.Free;
        CloseHandle(LHandle);
      end;
    end;
    if Result.ElapsedMs > 0.001 then
      Result.OpsPerSec := (Result.Operations / Result.ElapsedMs) * 1000.0;
  except
    on E: Exception do
    begin
      Result.Success := False;
      Result.ErrorMessage := E.ClassName + ': ' + E.Message;
    end;
  end;
  SysUtils.DeleteFile(LPath);
end;

function RunIocpUnbufferedScenario(AMode: TDemoMode; const AConfig: TDemoRunConfig;
  AOnPump: TDemoUiPumpProc; AUserData: Pointer): TDemoBenchResult;
const
  TOTAL_BLOCKS = 8192; // 32 MiB file (8192 * 4 KiB sectors)
  WRITE_CHUNK_BLOCKS = 256; // 1 MiB write buffer
var
  LCount, I, J, LBlockIdx, LDone: Integer;
  LPath: string;
  LStream: TFileStream;
  LWriteChunk: array of Byte;
  LHandle: THandle;
  LAlignedMem: PByte;
  LReadBufs: array of PByte;
  LIocp: TCoroIocpEngine;
  LOps: array of PCoroIocpOp;
  LFramePool: TCoroBlockPool;
  LFrames: array of PDemoFrame;
  LFutures: array of TCoroFuture;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LDoneEvent: SyncObjs.TEvent;
  LOvl: TOverlapped;
  LRead: DWORD;
  LOffset: Int64;
  LStartMs, LPollStart, LPollDt: Double;
begin
  LCount := ScenarioUnitCount(dsIocpUnbuffered, AConfig.ScaleFactor);
  Result.Scenario := dsIocpUnbuffered;
  Result.Mode := AMode;
  Result.Success := False;
  Result.ElapsedMs := 0;
  Result.Operations := LCount;
  Result.OpsPerSec := 0;
  Result.MaxUiStallMs := 0;
  Result.SvgPreviewXml := '';
  Result.ErrorMessage := '';

  ForceDirectories(AConfig.TempDir);
  LPath := IncludeTrailingPathDelimiter(AConfig.TempDir) + 'coro_demo_iocp_nobuf.bin';
  SetLength(LWriteChunk, WRITE_CHUNK_BLOCKS * IOCP_BLOCK_LEN);
  LStream := TFileStream.Create(LPath, fmCreate or fmShareDenyNone);
  try
    for I := 0 to (TOTAL_BLOCKS div WRITE_CHUNK_BLOCKS) - 1 do
    begin
      for J := 0 to WRITE_CHUNK_BLOCKS - 1 do
      begin
        LBlockIdx := I * WRITE_CHUNK_BLOCKS + J;
        // Tag last byte of each 4 KiB sector deterministically for fast verification.
        LWriteChunk[(J + 1) * IOCP_BLOCK_LEN - 1] := MakeIocpBlockByte(LBlockIdx, IOCP_BLOCK_LEN - 1);
      end;
      LStream.WriteBuffer(LWriteChunk[0], Length(LWriteChunk));
    end;
  finally
    LStream.Free;
  end;

  // VirtualAlloc returns page-aligned memory required by FILE_FLAG_NO_BUFFERING.
  LAlignedMem := VirtualAlloc(nil, SIZE_T(LCount) * IOCP_BLOCK_LEN,
    MEM_COMMIT or MEM_RESERVE, PAGE_READWRITE);
  if LAlignedMem = nil then
  begin
    SysUtils.DeleteFile(LPath);
    Result.ErrorMessage := 'VirtualAlloc failed';
    Exit;
  end;

  try
    if AMode = dmTraditional then
    begin
      LHandle := CreateFileW(PWideChar(WideString(LPath)), GENERIC_READ,
        FILE_SHARE_READ, nil, OPEN_EXISTING, FILE_FLAG_NO_BUFFERING, 0);
      if LHandle = INVALID_HANDLE_VALUE then
        raise Exception.CreateFmt('CreateFileW nobuf sync failed: %d', [GetLastError]);
      try
        LStartMs := NowMsDouble;
        for I := 0 to LCount - 1 do
        begin
          LBlockIdx := (I * 127) mod TOTAL_BLOCKS;
          LOffset := Int64(LBlockIdx) * IOCP_BLOCK_LEN;
          FillChar(LOvl, SizeOf(LOvl), 0);
          LOvl.Offset := DWORD(UInt64(LOffset) and $FFFFFFFF);
          LOvl.OffsetHigh := DWORD(UInt64(LOffset) shr 32);
          LRead := 0;
          if (not ReadFile(LHandle, (LAlignedMem + NativeInt(I) * IOCP_BLOCK_LEN)^,
                IOCP_BLOCK_LEN, LRead, @LOvl)) or (LRead <> IOCP_BLOCK_LEN) then
            raise Exception.Create('Sync nobuf ReadFile failed');
          if (LAlignedMem + NativeInt(I) * IOCP_BLOCK_LEN)[IOCP_BLOCK_LEN - 1] <>
             MakeIocpBlockByte(LBlockIdx, IOCP_BLOCK_LEN - 1) then
            raise Exception.Create('Sync nobuf verify mismatch');
        end;
        Result.ElapsedMs := NowMsDouble - LStartMs;
        Result.MaxUiStallMs := Result.ElapsedMs;
        Result.Success := True;
      finally
        CloseHandle(LHandle);
      end;
    end
    else
    begin
      LHandle := CreateFileW(PWideChar(WideString(LPath)), GENERIC_READ,
        FILE_SHARE_READ, nil, OPEN_EXISTING, FILE_FLAG_OVERLAPPED or FILE_FLAG_NO_BUFFERING, 0);
      if LHandle = INVALID_HANDLE_VALUE then
        raise Exception.CreateFmt('CreateFileW nobuf overlapped failed: %d', [GetLastError]);
      LIocp := TCoroIocpEngine.Create(LCount + 8);
      LFramePool := TCoroBlockPool.Create(SizeOf(TDemoFrame), LCount, False);
      LSched := TCoroScheduler.Create;
      LEndpoint := TCoroPostEndpoint.Create(LSched);
      LDoneEvent := SyncObjs.TEvent.Create(nil, False, False, '');
      SetLength(LReadBufs, LCount);
      SetLength(LOps, LCount);
      SetLength(LFrames, LCount);
      SetLength(LFutures, LCount);
      try
        if not LIocp.AssociateHandle(LHandle) then
          raise Exception.Create('IOCP nobuf AssociateHandle failed');
        LSched.Reserve(LCount + 8, LCount + 8, LCount + 8, 16);
        for I := 0 to LCount - 1 do
        begin
          LReadBufs[I] := LAlignedMem + NativeInt(I) * IOCP_BLOCK_LEN;
          LFrames[I] := PDemoFrame(LFramePool.Acquire);
          FillChar(LFrames[I]^, SizeOf(TDemoFrame), 0);
          LFrames[I]^.Scheduler := LSched;
          LFutures[I] := TCoroFuture.Create;
          LSched.Spawn(LFrames[I], DemoWaitResume, nil);
        end;
        LSched.Poll(LCount + 8, 0);

        LStartMs := NowMsDouble;
        // Submit all random 4 KiB unbuffered reads simultaneously (queue depth = LCount).
        for I := 0 to LCount - 1 do
        begin
          LBlockIdx := (I * 127) mod TOTAL_BLOCKS;
          LOps[I] := LIocp.SubmitRead(LHandle, LReadBufs[I], IOCP_BLOCK_LEN,
            Int64(LBlockIdx) * IOCP_BLOCK_LEN, LEndpoint, LFrames[I]^.Token, LFutures[I],
            LDoneEvent, NativeUInt(LBlockIdx));
        end;

        repeat
          LPollStart := NowMsDouble;
          LSched.Poll(64, 8);
//          if Assigned(AOnPump) then
//            AOnPump(AUserData);
          LPollDt := NowMsDouble - LPollStart;
          if LPollDt > Result.MaxUiStallMs then
            Result.MaxUiStallMs := LPollDt;
          LDone := 0;
          for I := 0 to LCount - 1 do
            if LFrames[I]^.WakeCount = 1 then
              Inc(LDone);
          if LDone < LCount then
            LDoneEvent.WaitFor(10);
        until LDone = LCount;
        Result.ElapsedMs := NowMsDouble - LStartMs;
        LIocp.WaitDrain(3000);

        Result.Success := True;
        for I := 0 to LCount - 1 do
        begin
          LBlockIdx := (I * 127) mod TOTAL_BLOCKS;
          if (LOps[I] = nil) or (LOps[I]^.ErrorCode <> ERROR_SUCCESS) or
             (LOps[I]^.BytesTransferred <> IOCP_BLOCK_LEN) or
             (LReadBufs[I][IOCP_BLOCK_LEN - 1] <> MakeIocpBlockByte(LBlockIdx, IOCP_BLOCK_LEN - 1)) then
          begin
            Result.Success := False;
            if Result.ErrorMessage = '' then
              Result.ErrorMessage := Format('IOCP nobuf op %d failed (err=%d)',
                [I, Integer(LOps[I]^.ErrorCode)]);
          end;
        end;
      finally
        LIocp.Shutdown;
        for I := 0 to LCount - 1 do
        begin
          if LOps[I] <> nil then
            LIocp.ReleaseOp(LOps[I]);
          if LFutures[I] <> nil then
            LFutures[I].Release;
          if LFrames[I] <> nil then
            LFramePool.Release(LFrames[I]);
        end;
        LEndpoint.Detach;
        LEndpoint.Release;
        LDoneEvent.Free;
        LSched.Free;
        LFramePool.Free;
        LIocp.Free;
        CloseHandle(LHandle);
      end;
    end;
    if Result.ElapsedMs > 0.001 then
      Result.OpsPerSec := (Result.Operations / Result.ElapsedMs) * 1000.0;
  except
    on E: Exception do
    begin
      Result.Success := False;
      Result.ErrorMessage := E.ClassName + ': ' + E.Message;
    end;
  end;
  VirtualFree(LAlignedMem, 0, MEM_RELEASE);
  SysUtils.DeleteFile(LPath);
end;

{$IFDEF USE_CROSSSOCKET}
type
  TCsClientSlot = record
    Received: Integer;
    Ok: Boolean;
    Token: TCoroWaitToken;
    Future: TCoroFuture;
  end;
  PCsClientSlot = ^TCsClientSlot;

  TCsBenchBridge = class
  private
    FServer: ICrossSocket;
    FClient: ICrossSocket;
    FEndpoint: TCoroPostEndpoint;
    FDoneEvent: SyncObjs.TEvent;
    FRemaining: Integer;
    FLock: SyncObjs.TCriticalSection;
    FEchoCount: Integer;
    procedure OnServerReceived(const Sender: TObject; const AConnection: ICrossConnection;
      const ABuf: Pointer; const ALen: Integer);
    procedure OnClientReceived(const Sender: TObject; const AConnection: ICrossConnection;
      const ABuf: Pointer; const ALen: Integer);
  public
    constructor Create(AEndpoint: TCoroPostEndpoint; ADoneEvent: SyncObjs.TEvent;
      ACount, AEchoCount: Integer);
    destructor Destroy; override;
    property Server: ICrossSocket read FServer;
    property Client: ICrossSocket read FClient;
    property Remaining: Integer read FRemaining;
  end;

constructor TCsBenchBridge.Create(AEndpoint: TCoroPostEndpoint;
  ADoneEvent: SyncObjs.TEvent; ACount, AEchoCount: Integer);
begin
  inherited Create;
  FEndpoint := AEndpoint;
  FEndpoint.AddRef;
  FDoneEvent := ADoneEvent;
  FRemaining := ACount;
  FEchoCount := AEchoCount;
  FLock := SyncObjs.TCriticalSection.Create;
  FServer := TCrossSocket.Create(1);
  FServer.OnReceived := OnServerReceived;
  FClient := TCrossSocket.Create(1);
  FClient.OnReceived := OnClientReceived;
end;

destructor TCsBenchBridge.Destroy;
begin
  FClient.CloseAll;
  FServer.CloseAll;
  FClient.StopLoop;
  FServer.StopLoop;
  FClient := nil;
  FServer := nil;
  FLock.Free;
  FEndpoint.Release;
  inherited Destroy;
end;

procedure TCsBenchBridge.OnServerReceived(const Sender: TObject;
  const AConnection: ICrossConnection; const ABuf: Pointer; const ALen: Integer);
var
  LCopy: TBytes;
begin
  if (ABuf = nil) or (ALen <= 0) then
    Exit;
  SetLength(LCopy, ALen);
  Move(ABuf^, LCopy[0], ALen);
  AConnection.SendBytes(LCopy);
end;

procedure TCsBenchBridge.OnClientReceived(const Sender: TObject;
  const AConnection: ICrossConnection; const ABuf: Pointer; const ALen: Integer);
var
  LSlot: PCsClientSlot;
  LPayload: TBytes;
begin
  if (ABuf = nil) or (ALen <= 0) or (AConnection = nil) then
    Exit;
  LSlot := PCsClientSlot(AConnection.UserObject);
  if LSlot = nil then
    Exit;
  Inc(LSlot^.Received);
  if LSlot^.Received < FEchoCount then
  begin
    SetLength(LPayload, ALen);
    Move(ABuf^, LPayload[0], ALen);
    AConnection.SendBytes(LPayload);
  end
  else
  begin
    LSlot^.Ok := True;
    LSlot^.Future.TrySetSucceeded;
    FEndpoint.PostWake(LSlot^.Token, wrCompleted);
    TInterlocked.Decrement(FRemaining);
    FDoneEvent.SetEvent;
  end;
end;

function RunCrossSocketTcpScenario(AMode: TDemoMode; const AConfig: TDemoRunConfig;
  AOnPump: TDemoUiPumpProc; AUserData: Pointer): TDemoBenchResult;
const
  ECHO_COUNT = 16;
  MSG_TEXT = 'CS_IOCP_ECHO_16B';
var
  LCount, I, J, LDone: Integer;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LFramePool: TCoroBlockPool;
  LFrames: array of PDemoFrame;
  LSlots: array of TCsClientSlot;
  LBridge: TCsBenchBridge;
  LListenEv, LDoneEv: SyncObjs.TEvent;
  LPort: Word;
  LListenOk: Boolean;
  LPayload: TBytes;
  LSock: TSocket;
  LAddr: TSockAddrIn;
  LRxBuf: array[0..63] of AnsiChar;
  LMsg: AnsiString;
  LGot: Integer;
  LStartMs, LPollStart, LPollDt: Double;
  LSavedLogEnabled: Boolean;
  procedure ConnectSlot(ASlot: PCsClientSlot);
  begin
    LBridge.Client.Connect('127.0.0.1', LPort,
      procedure(const AConnection: ICrossConnection; const ASuccess: Boolean)
      begin
        if ASuccess and (AConnection <> nil) then
        begin
          AConnection.UserObject := TObject(ASlot);
          AConnection.SendBytes(LPayload);
        end
        else
        begin
          ASlot^.Ok := False;
          ASlot^.Future.TrySetFailed(MakeErrorSnapshot(1, 'ECs', 'Connect failed'));
          LEndpoint.PostWake(ASlot^.Token, wrCompleted);
          TInterlocked.Decrement(LBridge.FRemaining);
          LDoneEv.SetEvent;
        end;
      end);
  end;

begin
  LCount := ScenarioUnitCount(dsCrossSocketTcp, AConfig.ScaleFactor);
  Result.Scenario := dsCrossSocketTcp;
  Result.Mode := AMode;
  Result.Success := False;
  Result.ElapsedMs := 0;
  Result.Operations := LCount * ECHO_COUNT;
  Result.OpsPerSec := 0;
  Result.MaxUiStallMs := 0;
  Result.SvgPreviewXml := '';
  Result.ErrorMessage := '';

  LSavedLogEnabled := CrossSocketLogEnabled;
  LSched := TCoroScheduler.Create;
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  LDoneEv := SyncObjs.TEvent.Create(nil, False, False, '');
  LListenEv := SyncObjs.TEvent.Create(nil, True, False, '');
  LBridge := nil;
  LPort := 0;
  LListenOk := False;
  try
    try
      CrossSocketLogEnabled := False;
      LBridge := TCsBenchBridge.Create(LEndpoint, LDoneEv, LCount, ECHO_COUNT);
      LBridge.Server.Listen('127.0.0.1', 0,
      procedure(const AListen: ICrossListen; const ASuccess: Boolean)
      begin
        LListenOk := ASuccess;
        if ASuccess and (AListen <> nil) then
          LPort := AListen.LocalPort;
        LListenEv.SetEvent;
      end);
    if (LListenEv.WaitFor(5000) <> wrSignaled) or (not LListenOk) or (LPort = 0) then
      raise Exception.Create('CrossSocket Listen failed');

    if AMode = dmTraditional then
    begin
      LMsg := AnsiString(MSG_TEXT);
      LStartMs := NowMsDouble;
      for I := 0 to LCount - 1 do
      begin
        LSock := socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        if LSock = INVALID_SOCKET then
          raise Exception.Create('Winsock socket failed');
        try
          FillChar(LAddr, SizeOf(LAddr), 0);
          LAddr.sin_family := AF_INET;
          LAddr.sin_addr.S_addr := inet_addr('127.0.0.1');
          LAddr.sin_port := htons(LPort);
          if connect(LSock, TSockAddr(LAddr), SizeOf(LAddr)) <> 0 then
            raise Exception.Create('Winsock connect failed');
          for J := 1 to ECHO_COUNT do
          begin
            if send(LSock, PAnsiChar(LMsg)^, Length(LMsg), 0) <> Length(LMsg) then
              raise Exception.Create('Winsock send failed');
            LGot := recv(LSock, LRxBuf[0], Length(LMsg), 0);
            if LGot <> Length(LMsg) then
              raise Exception.Create('Winsock recv mismatch');
          end;
        finally
          closesocket(LSock);
        end;
      end;
      Result.ElapsedMs := NowMsDouble - LStartMs;
      Result.MaxUiStallMs := Result.ElapsedMs;
      Result.Success := True;
    end
    else
    begin
      LFramePool := TCoroBlockPool.Create(SizeOf(TDemoFrame), LCount, False);
      SetLength(LFrames, LCount);
      SetLength(LSlots, LCount);
      LPayload := TEncoding.UTF8.GetBytes(MSG_TEXT);
      try
        LSched.Reserve(LCount + 8, LCount + 8, LCount + 8, 16);
        for I := 0 to LCount - 1 do
        begin
          FillChar(LSlots[I], SizeOf(LSlots[I]), 0);
          LSlots[I].Future := TCoroFuture.Create;
          LFrames[I] := PDemoFrame(LFramePool.Acquire);
          FillChar(LFrames[I]^, SizeOf(TDemoFrame), 0);
          LFrames[I]^.Scheduler := LSched;
          LSched.Spawn(LFrames[I], DemoWaitResume, nil);
        end;
        LSched.Poll(LCount + 8, 0);
        for I := 0 to LCount - 1 do
          LSlots[I].Token := LFrames[I]^.Token;

        LStartMs := NowMsDouble;
        for I := 0 to LCount - 1 do
          ConnectSlot(@LSlots[I]);

        repeat
          LPollStart := NowMsDouble;
          LSched.Poll(64, 8);
//          if Assigned(AOnPump) then
//            AOnPump(AUserData);
          LPollDt := NowMsDouble - LPollStart;
          if LPollDt > Result.MaxUiStallMs then
            Result.MaxUiStallMs := LPollDt;
          LDone := 0;
          for I := 0 to LCount - 1 do
            if LFrames[I]^.WakeCount = 1 then
              Inc(LDone);
          if LDone < LCount then
            LDoneEv.WaitFor(10);
        until LDone = LCount;
        Result.ElapsedMs := NowMsDouble - LStartMs;

        Result.Success := True;
        for I := 0 to LCount - 1 do
          if not LSlots[I].Ok then
            Result.Success := False;
      finally
        for I := 0 to LCount - 1 do
        begin
          if LSlots[I].Future <> nil then
            LSlots[I].Future.Release;
          if LFrames[I] <> nil then
            LFramePool.Release(LFrames[I]);
        end;
        LFramePool.Free;
      end;
    end;
    if Result.ElapsedMs > 0.001 then
      Result.OpsPerSec := (Result.Operations / Result.ElapsedMs) * 1000.0;
    except
      on E: Exception do
      begin
        Result.Success := False;
        Result.ErrorMessage := E.ClassName + ': ' + E.Message;
      end;
    end;
  finally
    LBridge.Free;
    CrossSocketLogEnabled := LSavedLogEnabled;
    LListenEv.Free;
    LDoneEv.Free;
    LEndpoint.Detach;
    LEndpoint.Release;
    LSched.Free;
  end;
end;
{$ENDIF}

function RunIocpPipesScenario(AMode: TDemoMode; const AConfig: TDemoRunConfig;
  AOnPump: TDemoUiPumpProc; AUserData: Pointer): TDemoBenchResult;
var
  LCount, I, LDone: Integer;
  LServerPipes, LClientPipes: array of THandle;
  LName: string;
  LBuf: array[0..IOCP_PIPE_MSG_LEN - 1] of Byte;
  LRead, LWritten: DWORD;
  LStartMs, LPollStart, LPollDt: Double;
  LIocp: TCoroIocpEngine;
  LBufPool: TCoroBlockPool;
  LFramePool: TCoroBlockPool;
  LReadBufs: array of PByte;
  LOps: array of PCoroIocpOp;
  LFrames: array of PDemoFrame;
  LFutures: array of TCoroFuture;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LDoneEvent, LReadyEvent: SyncObjs.TEvent;
  LServerThread: TIocpPipeServerThread;
  LPid: DWORD;
begin
  LCount := ScenarioUnitCount(dsIocpPipes, AConfig.ScaleFactor);
  Result.Scenario := dsIocpPipes;
  Result.Mode := AMode;
  Result.Success := False;
  Result.ElapsedMs := 0;
  Result.Operations := LCount;
  Result.OpsPerSec := 0;
  Result.MaxUiStallMs := 0;
  Result.SvgPreviewXml := '';
  Result.ErrorMessage := '';

  SetLength(LServerPipes, LCount);
  SetLength(LClientPipes, LCount);
  for I := 0 to LCount - 1 do
  begin
    LServerPipes[I] := INVALID_HANDLE_VALUE;
    LClientPipes[I] := INVALID_HANDLE_VALUE;
  end;

  LPid := GetCurrentProcessId;
  try
    for I := 0 to LCount - 1 do
    begin
      LName := Format('\\.\pipe\mwq_coro_demo_%u_%d_%d', [LPid, Ord(AMode), I]);
      if AMode = dmCoroutine then
      begin
        LServerPipes[I] := CreateNamedPipeW(PWideChar(WideString(LName)),
          PIPE_ACCESS_DUPLEX or FILE_FLAG_OVERLAPPED,
          PIPE_TYPE_BYTE or PIPE_READMODE_BYTE or PIPE_WAIT,
          1, 4096, 4096, 0, nil);
        if LServerPipes[I] = INVALID_HANDLE_VALUE then
          raise Exception.CreateFmt('CreateNamedPipeW failed: %d', [GetLastError]);
        LClientPipes[I] := CreateFileW(PWideChar(WideString(LName)),
          GENERIC_READ or GENERIC_WRITE, 0, nil, OPEN_EXISTING,
          FILE_FLAG_OVERLAPPED, 0);
      end
      else
      begin
        LServerPipes[I] := CreateNamedPipeW(PWideChar(WideString(LName)),
          PIPE_ACCESS_DUPLEX,
          PIPE_TYPE_BYTE or PIPE_READMODE_BYTE or PIPE_WAIT,
          1, 4096, 4096, 0, nil);
        if LServerPipes[I] = INVALID_HANDLE_VALUE then
          raise Exception.CreateFmt('CreateNamedPipeW failed: %d', [GetLastError]);
        LClientPipes[I] := CreateFileW(PWideChar(WideString(LName)),
          GENERIC_READ or GENERIC_WRITE, 0, nil, OPEN_EXISTING,
          FILE_ATTRIBUTE_NORMAL, 0);
      end;
      if LClientPipes[I] = INVALID_HANDLE_VALUE then
        raise Exception.CreateFmt('CreateFileW pipe failed: %d', [GetLastError]);
    end;

    if AMode = dmTraditional then
    begin
      // Sequential baseline: wait 2 ms per pipe reply (simulates blocking pipe/network RTT).
      LStartMs := NowMsDouble;
      for I := 0 to LCount - 1 do
      begin
        Sleep(2);
        FillChar(LBuf, SizeOf(LBuf), Byte((I * 19 + 5) and $FF));
        LWritten := 0;
        WriteFile(LServerPipes[I], LBuf[0], IOCP_PIPE_MSG_LEN, LWritten, nil);
        FillChar(LBuf, SizeOf(LBuf), 0);
        LRead := 0;
        if (not ReadFile(LClientPipes[I], LBuf[0], IOCP_PIPE_MSG_LEN, LRead, nil)) and
           (GetLastError <> ERROR_IO_PENDING) then
          raise Exception.Create('Sync pipe ReadFile failed');
        if LBuf[0] <> Byte((I * 19 + 5) and $FF) then
          raise Exception.Create('Sync pipe verify mismatch');
      end;
      Result.ElapsedMs := NowMsDouble - LStartMs;
      Result.MaxUiStallMs := Result.ElapsedMs;
      Result.Success := True;
    end
    else
    begin
      LIocp := TCoroIocpEngine.Create(LCount + 8);
      LBufPool := TCoroBlockPool.Create(IOCP_PIPE_MSG_LEN, LCount, False);
      LFramePool := TCoroBlockPool.Create(SizeOf(TDemoFrame), LCount, False);
      LSched := TCoroScheduler.Create;
      LEndpoint := TCoroPostEndpoint.Create(LSched);
      LDoneEvent := SyncObjs.TEvent.Create(nil, False, False, '');
      LReadyEvent := SyncObjs.TEvent.Create(nil, True, False, '');
      LServerThread := TIocpPipeServerThread.Create(LServerPipes, 2, LReadyEvent);
      SetLength(LReadBufs, LCount);
      SetLength(LOps, LCount);
      SetLength(LFrames, LCount);
      SetLength(LFutures, LCount);
      try
        for I := 0 to LCount - 1 do
          if not LIocp.AssociateHandle(LClientPipes[I]) then
            raise Exception.Create('IOCP pipe AssociateHandle failed');
        LSched.Reserve(LCount + 8, LCount + 8, LCount + 8, 16);
        for I := 0 to LCount - 1 do
        begin
          LReadBufs[I] := PByte(LBufPool.Acquire);
          LFrames[I] := PDemoFrame(LFramePool.Acquire);
          FillChar(LFrames[I]^, SizeOf(TDemoFrame), 0);
          LFrames[I]^.Scheduler := LSched;
          LFutures[I] := TCoroFuture.Create;
          LSched.Spawn(LFrames[I], DemoWaitResume, nil);
        end;
        LSched.Poll(LCount + 8, 0);

        LServerThread.Start;
        LStartMs := NowMsDouble;
        // Post all 64 overlapped pipe reads concurrently using just 1 IOCP reaper thread.
        for I := 0 to LCount - 1 do
          LOps[I] := LIocp.SubmitRead(LClientPipes[I], LReadBufs[I], IOCP_PIPE_MSG_LEN,
            0, LEndpoint, LFrames[I]^.Token, LFutures[I], LDoneEvent, NativeUInt(I));
        LReadyEvent.SetEvent;

        repeat
          LPollStart := NowMsDouble;
          LSched.Poll(64, 8);
//          if Assigned(AOnPump) then
//            AOnPump(AUserData);
          LPollDt := NowMsDouble - LPollStart;
          if LPollDt > Result.MaxUiStallMs then
            Result.MaxUiStallMs := LPollDt;
          LDone := 0;
          for I := 0 to LCount - 1 do
            if LFrames[I]^.WakeCount = 1 then
              Inc(LDone);
          if LDone < LCount then
            LDoneEvent.WaitFor(10);
        until LDone = LCount;
        Result.ElapsedMs := NowMsDouble - LStartMs;
        LIocp.WaitDrain(3000);
        LServerThread.WaitFor;

        Result.Success := True;
        for I := 0 to LCount - 1 do
        begin
          if (LOps[I] = nil) or (LOps[I]^.ErrorCode <> ERROR_SUCCESS) or
             (LOps[I]^.BytesTransferred <> IOCP_PIPE_MSG_LEN) or
             (LReadBufs[I][0] <> Byte((I * 19 + 5) and $FF)) then
          begin
            Result.Success := False;
            if Result.ErrorMessage = '' then
              Result.ErrorMessage := Format('IOCP pipe op %d failed', [I]);
          end;
        end;
      finally
        LReadyEvent.SetEvent;
        LServerThread.WaitFor;
        LServerThread.Free;
        LIocp.Shutdown;
        for I := 0 to LCount - 1 do
        begin
          if LOps[I] <> nil then
            LIocp.ReleaseOp(LOps[I]);
          if LFutures[I] <> nil then
            LFutures[I].Release;
          if LFrames[I] <> nil then
            LFramePool.Release(LFrames[I]);
          if LReadBufs[I] <> nil then
            LBufPool.Release(LReadBufs[I]);
        end;
        LEndpoint.Detach;
        LEndpoint.Release;
        LReadyEvent.Free;
        LDoneEvent.Free;
        LSched.Free;
        LFramePool.Free;
        LBufPool.Free;
        LIocp.Free;
      end;
    end;
    if Result.ElapsedMs > 0.001 then
      Result.OpsPerSec := (Result.Operations / Result.ElapsedMs) * 1000.0;
  except
    on E: Exception do
    begin
      Result.Success := False;
      Result.ErrorMessage := E.ClassName + ': ' + E.Message;
    end;
  end;

  for I := 0 to LCount - 1 do
  begin
    if LClientPipes[I] <> INVALID_HANDLE_VALUE then
      CloseHandle(LClientPipes[I]);
    if LServerPipes[I] <> INVALID_HANDLE_VALUE then
      CloseHandle(LServerPipes[I]);
  end;
end;
{$ENDIF}

function RunTimerCancelScenario(AMode: TDemoMode; const AConfig: TDemoRunConfig): TDemoBenchResult;
var
  LCount, I: Integer;
  LClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LFramePool: TCoroBlockPool;
  LFrames: array of PDemoFrame;
  LHandles: array of TCoroHandle;
  LList: TList;
  LStartMs: Double;
  LP: PInteger;
begin
  LCount := ScenarioUnitCount(dsTimerCancel, AConfig.ScaleFactor);
  Result.Scenario := dsTimerCancel;
  Result.Mode := AMode;
  Result.Success := False;
  Result.ElapsedMs := 0;
  Result.Operations := LCount;
  Result.OpsPerSec := 0;
  Result.MaxUiStallMs := 0;
  Result.SvgPreviewXml := '';
  Result.ErrorMessage := '';

  if AMode = dmTraditional then
  begin
    // Baseline: heap-allocated timer items in a flat TList with linear removal/cancel.
    LList := TList.Create;
    try
      LStartMs := NowMsDouble;
      for I := 0 to LCount - 1 do
      begin
        New(LP);
        LP^ := I;
        LList.Add(LP);
      end;
      while LList.Count > 0 do
      begin
        LP := PInteger(LList[0]);
        LList.Delete(0);
        Dispose(LP);
      end;
      Result.ElapsedMs := NowMsDouble - LStartMs;
      Result.MaxUiStallMs := Result.ElapsedMs;
      Result.Success := True;
    finally
      LList.Free;
    end;
  end
  else
  begin
    LClock := TCoroSimulatedClock.Create;
    LSched := TCoroScheduler.Create(nil, LClock);
    LFramePool := TCoroBlockPool.Create(SizeOf(TDemoFrame), LCount, False);
    SetLength(LFrames, LCount);
    SetLength(LHandles, LCount);
    try
      LSched.Reserve(LCount + 8, LCount + 8, LCount + 8, 16);
      LStartMs := NowMsDouble;
      for I := 0 to LCount - 1 do
      begin
        LFrames[I] := PDemoFrame(LFramePool.Acquire);
        FillChar(LFrames[I]^, SizeOf(TDemoFrame), 0);
        LFrames[I]^.Scheduler := LSched;
        LHandles[I] := LSched.Spawn(LFrames[I], DemoWaitResume, nil);
      end;
      LSched.Poll(LCount + 8, 0);
      for I := 0 to LCount - 1 do
        if not LSched.CancelByHandle(LHandles[I]) then
          raise Exception.Create('CancelByHandle failed');
      LSched.Poll(LCount + 8, 0);
      Result.ElapsedMs := NowMsDouble - LStartMs;
      Result.Success := (LSched.ActiveCount = 0);
      if not Result.Success then
        Result.ErrorMessage := Format('ActiveCount=%d after cancel storm', [LSched.ActiveCount]);
    finally
      for I := 0 to LCount - 1 do
        if LFrames[I] <> nil then
          LFramePool.Release(LFrames[I]);
      LFramePool.Free;
      LSched.Free;
      LClock.Free;
    end;
  end;
  if Result.ElapsedMs > 0.001 then
    Result.OpsPerSec := (Result.Operations / Result.ElapsedMs) * 1000.0;
end;

procedure ExecuteOneUnit(AUnit: PWorkUnit);
begin
  try
    case AUnit^.Scenario of
      dsFileIo: ExecuteFileIoUnit(AUnit);
      dsStream: ExecuteStreamUnit(AUnit);
      dsJson: ExecuteJsonUnit(AUnit);
      dsJsonFast: ExecuteJsonFastUnit(AUnit);
      {$IFDEF USE_NESLIB_JSON}
      dsJsonNeslib: ExecuteJsonNeslibUnit(AUnit);
      {$ENDIF}
      {$IFDEF USE_JDO}
      dsJsonJdo: ExecuteJsonJdoUnit(AUnit);
      dsJsonJdoSax: ExecuteJsonJdoSaxUnit(AUnit);
      {$ENDIF}
      dsSvg: ExecuteSvgUnit(AUnit);
      dsZlib: ExecuteZlibUnit(AUnit);
      dsCrypto: ExecuteCryptoUnit(AUnit);
      dsSqlite: ExecuteSqliteUnit(AUnit);
      dsSqlitePooled: ExecuteSqlitePooledUnit(AUnit);
      dsSqliteNative: ExecuteSqliteNativeUnit(AUnit);
      {$IFDEF USE_ZSQLITE}
      dsZSqlite: ExecuteZSqliteUnit(AUnit);
      {$ENDIF}
      dsHttpGetPost: ExecuteHttpUnit(AUnit);
      dsWebSocket: ExecuteWebSocketUnit(AUnit);
      dsProducerConsumer: ExecuteProducerConsumerUnit(AUnit);
    end;
    AUnit^.Ok := True;
  except
    on E: Exception do
    begin
      AUnit^.Ok := False;
      AUnit^.ErrorMsg := E.ClassName + ': ' + E.Message;
    end;
  end;
end;

{ Persistent Demo Worker Pool }

procedure GrowPoolQueueLocked(ANeeded: Integer);
var
  LNewCap, I: Integer;
  LNewBuf: TWorkUnitPtrArray;
begin
  if Length(GPoolQueue) >= ANeeded then
    Exit;
  LNewCap := Length(GPoolQueue);
  if LNewCap < 256 then
    LNewCap := 256;
  while LNewCap < ANeeded do
    LNewCap := LNewCap * 2;
  SetLength(LNewBuf, LNewCap);
  for I := 0 to GPoolCount - 1 do
    LNewBuf[I] := GPoolQueue[(GPoolHead + I) mod Length(GPoolQueue)];
  GPoolQueue := LNewBuf;
  GPoolHead := 0;
  GPoolTail := GPoolCount;
end;

procedure EnsureDemoWorkers(AWorkerCount: Integer);
var
  LOldLen, I: Integer;
begin
  if AWorkerCount < 1 then
    AWorkerCount := 1;
  if AWorkerCount > 16 then
    AWorkerCount := 16;

  GPoolLock.Enter;
  try
    if AtomicLoadInt(GPoolStop) <> 0 then
      AtomicStoreInt(GPoolStop, 0);
    if Length(GPoolQueue) = 0 then
      GrowPoolQueueLocked(256);
    LOldLen := Length(GPoolWorkers);
    if LOldLen < AWorkerCount then
    begin
      SetLength(GPoolWorkers, AWorkerCount);
      for I := LOldLen to AWorkerCount - 1 do
      begin
        GPoolWorkers[I] := TCoroPoolWorker.Create;
        GPoolWorkers[I].Start;
      end;
    end;
  finally
    GPoolLock.Leave;
  end;
end;

procedure EnqueueDemoBatch(const AUnits: TWorkUnitPtrArray; ACount: Integer);
var
  I, LCap: Integer;
begin
  if ACount <= 0 then
    Exit;
  GPoolLock.Enter;
  try
    GrowPoolQueueLocked(GPoolCount + ACount);
    LCap := Length(GPoolQueue);
    for I := 0 to ACount - 1 do
    begin
      GPoolQueue[GPoolTail] := AUnits[I];
      Inc(GPoolTail);
      if GPoolTail = LCap then
        GPoolTail := 0;
      Inc(GPoolCount);
    end;
    GPoolWakeWorkers.SetEvent;
  finally
    GPoolLock.Leave;
  end;
end;

function DequeueDemoUnit(out AUnit: PWorkUnit): Boolean;
begin
  Result := False;
  AUnit := nil;
  GPoolLock.Enter;
  try
    if GPoolCount > 0 then
    begin
      AUnit := GPoolQueue[GPoolHead];
      GPoolQueue[GPoolHead] := nil;
      Inc(GPoolHead);
      if GPoolHead = Length(GPoolQueue) then
        GPoolHead := 0;
      Dec(GPoolCount);
      if GPoolCount = 0 then
        GPoolWakeWorkers.ResetEvent;
      Result := True;
    end
    else if AtomicLoadInt(GPoolStop) = 0 then
      GPoolWakeWorkers.ResetEvent;
  finally
    GPoolLock.Leave;
  end;
end;

procedure ShutdownDemoWorkers;
var
  LWorkers: TCoroPoolWorkerArray;
  I: Integer;
begin
  if GPoolLock = nil then
    Exit;
  GPoolLock.Enter;
  try
    AtomicStoreInt(GPoolStop, 1);
    LWorkers := GPoolWorkers;
    GPoolWorkers := nil;
    GPoolHead := 0;
    GPoolTail := 0;
    GPoolCount := 0;
    if GPoolWakeWorkers <> nil then
      GPoolWakeWorkers.SetEvent;
  finally
    GPoolLock.Leave;
  end;

  for I := 0 to Length(LWorkers) - 1 do
  begin
    LWorkers[I].WaitFor;
    LWorkers[I].Free;
  end;
end;

{ TCoroPoolWorker }

constructor TCoroPoolWorker.Create;
begin
  inherited Create(True);
  FreeOnTerminate := False;
end;

procedure TCoroPoolWorker.Execute;
var
  LUnit: PWorkUnit;
  LBatch: PWorkBatch;
begin
  while True do
  begin
    if DequeueDemoUnit(LUnit) then
    begin
      LBatch := LUnit^.Batch;
      ExecuteOneUnit(LUnit);
      if LUnit^.Ok then
        LUnit^.Future.TrySetSucceeded
      else
        LUnit^.Future.TrySetFailed(MakeErrorSnapshot(1, 'EBench', LUnit^.ErrorMsg));
      LBatch^.Endpoint.PostWake(LUnit^.Token, wrCompleted);
      AtomicDecInt(LBatch^.Remaining);
      LBatch^.DoneEvent.SetEvent;
    end
    else
    begin
      if AtomicLoadInt(GPoolStop) <> 0 then
        Break;
      GPoolWakeWorkers.WaitFor(INFINITE);
    end;
  end;
end;

function RunDemoScenario(AScenario: TDemoScenarioId; AMode: TDemoMode;
  const AConfig: TDemoRunConfig; AOnPump: TDemoUiPumpProc;
  AUserData: Pointer): TDemoBenchResult;
var
  LCount, I, LWorkerCount, LDone: Integer;
  LUnits: TWorkUnitPtrArray;
  LUnitPool: TCoroBlockPool;
  LFramePool: TCoroBlockPool;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LBatch: TWorkBatch;
  LFrames: array of PDemoFrame;
  LDbPath: string;
  LSharedSqlite: TSharedSqlite;
  LHasSharedSqlite: Boolean;
  LSharedNative: TSharedNativeSqlite;
  LHasSharedNative: Boolean;
  {$IFNDEF FPC}
  LDriverLink: TFDPhysSQLiteDriverLink;
  {$ENDIF}
  {$IFDEF USE_ZSQLITE}
  LZSqlitePool: TZSqlitePool;
  {$ENDIF}
  LStartMs, LPollStart, LPollDt: Double;
begin
  Result.Scenario := AScenario;
  Result.Mode := AMode;
  Result.Success := False;
  Result.ElapsedMs := 0;
  Result.Operations := 0;
  Result.OpsPerSec := 0;
  Result.MaxUiStallMs := 0;
  Result.SvgPreviewXml := '';
  Result.ErrorMessage := '';

  {$IFDEF MSWINDOWS}
  if AScenario = dsIocpFile then
  begin
    Result := RunIocpFileScenario(AMode, AConfig, AOnPump, AUserData);
    Exit;
  end;
  if AScenario = dsIocpUnbuffered then
  begin
    Result := RunIocpUnbufferedScenario(AMode, AConfig, AOnPump, AUserData);
    Exit;
  end;
  if AScenario = dsIocpPipes then
  begin
    Result := RunIocpPipesScenario(AMode, AConfig, AOnPump, AUserData);
    Exit;
  end;
  {$IFDEF USE_CROSSSOCKET}
  if AScenario = dsCrossSocketTcp then
  begin
    Result := RunCrossSocketTcpScenario(AMode, AConfig, AOnPump, AUserData);
    Exit;
  end;
  {$ENDIF}
  {$ENDIF}
  if AScenario = dsTimerCancel then
  begin
    Result := RunTimerCancelScenario(AMode, AConfig);
    Exit;
  end;

  ForceDirectories(AConfig.TempDir);
  LCount := ScenarioUnitCount(AScenario, AConfig.ScaleFactor);
  Result.Operations := LCount;
  LDbPath := '';
  FillChar(LSharedSqlite, SizeOf(LSharedSqlite), 0);
  LHasSharedSqlite := False;
  FillChar(LSharedNative, SizeOf(LSharedNative), 0);
  LHasSharedNative := False;

  {$IFNDEF FPC}
  LDriverLink := nil;
  {$ENDIF}
  {$IFDEF USE_ZSQLITE}
  LZSqlitePool := nil;
  {$ENDIF}
  if (AScenario = dsSqlite) or (AScenario = dsSqlitePooled) then
  begin
    {$IFDEF FPC}
    if AConfig.SqliteDllPath <> '' then
      SQLiteDefaultLibrary := AConfig.SqliteDllPath;
    {$ELSE}
    LDriverLink := TFDPhysSQLiteDriverLink.Create(nil);
    if AConfig.SqliteDllPath <> '' then
      LDriverLink.VendorLib := AConfig.SqliteDllPath;
    {$ENDIF}
    LDbPath := IncludeTrailingPathDelimiter(AConfig.TempDir) + 'coro_demo_bench.db';
    try
      InitDemoSqliteDb(LDbPath);
      if AScenario = dsSqlitePooled then
      begin
        InitSharedSqlite(LDbPath, LSharedSqlite);
        LHasSharedSqlite := True;
      end;
    except
      on E: Exception do
      begin
        Result.Success := False;
        Result.ErrorMessage := E.ClassName + ': ' + E.Message;
        {$IFNDEF FPC}
        LDriverLink.Free;
        {$ENDIF}
        Exit;
      end;
    end;
  end;
  if AScenario = dsSqliteNative then
  begin
    LDbPath := IncludeTrailingPathDelimiter(AConfig.TempDir) + 'coro_demo_native.db';
    try
      InitSharedNativeSqlite(LDbPath, AConfig.SqliteDllPath, LSharedNative);
      LHasSharedNative := True;
    except
      on E: Exception do
      begin
        Result.Success := False;
        Result.ErrorMessage := E.ClassName + ': ' + E.Message;
        Exit;
      end;
    end;
  end;
  {$IFDEF USE_ZSQLITE}
  if AScenario = dsZSqlite then
  begin
    LDbPath := IncludeTrailingPathDelimiter(AConfig.TempDir) + 'coro_demo_zsqlite.db';
    try
      InitDemoZSqliteDb(LDbPath, AConfig.SqliteDllPath, AConfig.WorkerCount, LZSqlitePool);
    except
      on E: Exception do
      begin
        Result.Success := False;
        Result.ErrorMessage := E.ClassName + ': ' + E.Message;
        Exit;
      end;
    end;
  end;
  {$ENDIF}

  LUnitPool := TCoroBlockPool.Create(SizeOf(TWorkUnit), LCount, False);
  SetLength(LUnits, LCount);
  try
    for I := 0 to LCount - 1 do
    begin
      LUnits[I] := PWorkUnit(LUnitPool.Acquire);
      Initialize(LUnits[I]^);
      LUnits[I]^.Scenario := AScenario;
      LUnits[I]^.Index := I;
      LUnits[I]^.TempDir := AConfig.TempDir;
      LUnits[I]^.ServerPort := AConfig.ServerPort;
      LUnits[I]^.DbPath := LDbPath;
      if LHasSharedSqlite then
        LUnits[I]^.SharedSqlite := @LSharedSqlite
      else
        LUnits[I]^.SharedSqlite := nil;
      if LHasSharedNative then
        LUnits[I]^.SharedNativeSqlite := @LSharedNative
      else
        LUnits[I]^.SharedNativeSqlite := nil;
      {$IFDEF USE_ZSQLITE}
      LUnits[I]^.ZSqlitePool := LZSqlitePool;
      {$ENDIF}
    end;

    if AMode = dmTraditional then
    begin
      LStartMs := NowMsDouble;
      for I := 0 to LCount - 1 do
        ExecuteOneUnit(LUnits[I]);
      Result.ElapsedMs := NowMsDouble - LStartMs;
      // Traditional synchronous execution stalls the calling/UI thread for the entire duration.
      Result.MaxUiStallMs := Result.ElapsedMs;
    end
    else
    begin
      LWorkerCount := AConfig.WorkerCount;
      if LWorkerCount < 1 then LWorkerCount := 1;
      EnsureDemoWorkers(LWorkerCount);

      LFramePool := TCoroBlockPool.Create(SizeOf(TDemoFrame), LCount, False);
      LSched := TCoroScheduler.Create;
      LEndpoint := TCoroPostEndpoint.Create(LSched);
      LBatch.Endpoint := LEndpoint;
      LBatch.DoneEvent := SyncObjs.TEvent.Create(nil, False, False, '');
      LBatch.Remaining := LCount;
      SetLength(LFrames, LCount);
      try
        LSched.Reserve(LCount + 8, LCount + 8, LCount + 8, 16);
        for I := 0 to LCount - 1 do
        begin
          LFrames[I] := PDemoFrame(LFramePool.Acquire);
          FillChar(LFrames[I]^, SizeOf(TDemoFrame), 0);
          LFrames[I]^.Scheduler := LSched;
          LUnits[I]^.Future := TCoroFuture.Create;
          LUnits[I]^.Batch := @LBatch;
          LSched.Spawn(LFrames[I], DemoWaitResume, nil);
        end;
        LSched.Poll(LCount + 8, 0);
        for I := 0 to LCount - 1 do
          LUnits[I]^.Token := LFrames[I]^.Token;

        LStartMs := NowMsDouble;
        EnqueueDemoBatch(LUnits, LCount);

        repeat
          LPollStart := NowMsDouble;
          LSched.Poll(64, 8);
//          if Assigned(AOnPump) then
//            AOnPump(AUserData);
          LPollDt := NowMsDouble - LPollStart;
          if LPollDt > Result.MaxUiStallMs then
            Result.MaxUiStallMs := LPollDt;

          LDone := 0;
          for I := 0 to LCount - 1 do
            if LFrames[I]^.WakeCount = 1 then
              Inc(LDone);
          if LDone < LCount then
            LBatch.DoneEvent.WaitFor(10);
        until LDone = LCount;
        Result.ElapsedMs := NowMsDouble - LStartMs;

        // Guarantee every worker finished AtomicDecInt(Remaining) + SetEvent before teardown.
        while AtomicLoadInt(LBatch.Remaining) > 0 do
          LBatch.DoneEvent.WaitFor(5);
      finally
        for I := 0 to LCount - 1 do
        begin
          if LUnits[I]^.Future <> nil then
          begin
            LUnits[I]^.Future.Release;
            LUnits[I]^.Future := nil;
          end;
          if LFrames[I] <> nil then
            LFramePool.Release(LFrames[I]);
        end;
        LEndpoint.Detach;
        LEndpoint.Release;
        LBatch.DoneEvent.Free;
        LSched.Free;
        LFramePool.Free;
      end;
    end;

    Result.Success := True;
    for I := 0 to LCount - 1 do
    begin
      if not LUnits[I]^.Ok then
      begin
        Result.Success := False;
        if Result.ErrorMessage = '' then
          Result.ErrorMessage := LUnits[I]^.ErrorMsg;
      end;
      if (AScenario = dsSvg) and (LUnits[I]^.SvgXml <> '') then
        Result.SvgPreviewXml := LUnits[I]^.SvgXml;
    end;
    if Result.ElapsedMs > 0.001 then
      Result.OpsPerSec := (Result.Operations / Result.ElapsedMs) * 1000.0;
  finally
    for I := 0 to LCount - 1 do
    begin
      Finalize(LUnits[I]^);
      LUnitPool.Release(LUnits[I]);
    end;
    LUnitPool.Free;
    if LHasSharedSqlite then
      FreeSharedSqlite(LSharedSqlite);
    if LHasSharedNative then
      FreeSharedNativeSqlite(LSharedNative);
    {$IFDEF USE_ZSQLITE}
    if LZSqlitePool <> nil then
    begin
      LZSqlitePool.Shutdown;
      LZSqlitePool.Free;
      LZSqlitePool := nil;
    end;
    {$ENDIF}
    if LDbPath <> '' then
    begin
      SysUtils.DeleteFile(LDbPath);
      SysUtils.DeleteFile(LDbPath + '-wal');
      SysUtils.DeleteFile(LDbPath + '-shm');
    end;
    {$IFNDEF FPC}
    LDriverLink.Free;
    {$ENDIF}
  end;
end;

function RunDemoPair(AScenario: TDemoScenarioId; const AConfig: TDemoRunConfig;
  AOnPump: TDemoUiPumpProc; AUserData: Pointer): TDemoScenarioPair;
begin
  Result.Scenario := AScenario;
  Result.Traditional := RunDemoScenario(AScenario, dmTraditional, AConfig, AOnPump, AUserData);
  Result.Coroutine := RunDemoScenario(AScenario, dmCoroutine, AConfig, AOnPump, AUserData);
  Result.HasBoth := Result.Traditional.Success and Result.Coroutine.Success;
end;

initialization
  GSqliteWriteLock := SyncObjs.TCriticalSection.Create;
  GPoolLock := SyncObjs.TCriticalSection.Create;
  GPoolWakeWorkers := SyncObjs.TEvent.Create(nil, True, False, '');

finalization
  ShutdownDemoWorkers;
  GPoolWakeWorkers.Free;
  GPoolWakeWorkers := nil;
  GPoolLock.Free;
  GPoolLock := nil;
  GSqliteWriteLock.Free;
  GSqliteWriteLock := nil;

end.
