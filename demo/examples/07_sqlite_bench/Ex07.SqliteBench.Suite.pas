unit Ex07.SqliteBench.Suite;

interface

type
  TSqliteBenchOptions = record
    SqliteDllPath: string;
    WorkDir: string;
    RealDbPath: string;
    OutReportPath: string;
    BatchRows: Integer;
    LookupCount: Integer;
    ScanRounds: Integer;
    UpdateRows: Integer;
    NewsPageCalls: Integer;
  end;

function RunSqliteBenchSuite(const AOpt: TSqliteBenchOptions): Boolean;

implementation

uses
  System.SysUtils,
  System.Classes,
  System.IOUtils,
  System.Diagnostics,
  System.SyncObjs,
  Data.DB,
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
  FireDAC.Phys.SQLiteWrapper.Stat,
  FireDAC.Comp.Client,
  MWQ.Coroutine.SqliteNative;

type
  TBenchRow = record
    Id: Int64;
    Symbol: string;
    Ts: Int64;
    Price: Double;
    Title: string;
    Payload: TBytes;
  end;

  TBenchMetric = record
    Name: string;
    FireDacMs: Double;
    FireDacDetail: string;
    NativeMs: Double;
    NativeDetail: string;
  end;

  TReaderWorker = class(TThread)
  private
    FPool: TCoroSqlitePool;
    FIterations: Integer;
    FReadOk: Integer;
    FErrors: Integer;
    FLastErr: string;
  protected
    procedure Execute; override;
  public
    constructor Create(APool: TCoroSqlitePool; AIterations: Integer);
    property ReadOk: Integer read FReadOk;
    property Errors: Integer read FErrors;
    property LastErr: string read FLastErr;
  end;

  TWriterWorker = class(TThread)
  private
    FDbPath: string;
    FDllPath: string;
    FStartId: Integer;
    FCount: Integer;
    FErrors: Integer;
    FLastErr: string;
  protected
    procedure Execute; override;
  public
    constructor Create(const ADbPath, ADllPath: string; AStartId, ACount: Integer);
    property Errors: Integer read FErrors;
    property LastErr: string read FLastErr;
  end;

  TBenchRunner = class
  private
    FOpt: TSqliteBenchOptions;
    FReport: TStringList;
    FMetrics: TArray<TBenchMetric>;
    FPassed: Integer;
    FFailed: Integer;
    procedure LogLine(const ALine: string);
    procedure PassCheck(const AName: string; const ADetail: string = '');
    procedure FailCheck(const AName, AReason: string);
    procedure AddMetric(const AName: string; AFireDacMs: Double;
      const AFireDacDetail: string; ANativeMs: Double; const ANativeDetail: string);
    function CreateFdConnection(const ADbPath: string; AReadOnly: Boolean = False): TFDConnection;
    procedure ApplyNativePragmas(AConn: TCoroSqliteConn);
    function MakeBenchBlob(ASeed, ALen: Integer): TBytes;
    procedure CheckFunc_BlobAndNamedParams;
    procedure CheckFunc_TransactionRollback;
    procedure CheckFunc_ReadOnlyAndPoolBounds;
    procedure CheckFunc_ConcurrentWal;
    procedure CheckFunc_CrossEngineParity;
    procedure Bench_BatchInsert(const ARows: TArray<TBenchRow>; out ANativeDbPath: string);
    procedure Bench_PointLookup(const ADbPath: string; const ARows: TArray<TBenchRow>);
    procedure Bench_RangeScan(const ADbPath: string; AExpectedRows: Integer);
    procedure Bench_BatchUpdate(const ADbPath: string; const ARows: TArray<TBenchRow>);
    procedure Bench_NewsPagination(const ADbPath: string);
    procedure Bench_RealDbIfProvided;
    procedure PrintSummaryTable;
  public
    constructor Create(const AOpt: TSqliteBenchOptions);
    destructor Destroy; override;
    function Execute: Boolean;
  end;

{ TReaderWorker }

constructor TReaderWorker.Create(APool: TCoroSqlitePool; AIterations: Integer);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FPool := APool;
  FIterations := AIterations;
end;

procedure TReaderWorker.Execute;
var
  LConn: TCoroSqliteConn;
  LStmt: TCoroSqliteStmt;
  I: Integer;
begin
  for I := 1 to FIterations do
  begin
    try
      LConn := FPool.Acquire;
      try
        LStmt := LConn.Prepare('SELECT COUNT(*) FROM wal_items;');
        try
          if LStmt.StepRow and (LStmt.ColumnInt64(0) >= 0) then
            Inc(FReadOk)
          else
            Inc(FErrors);
        finally
          LStmt.Free;
        end;
      finally
        FPool.Release(LConn);
      end;
    except
      on E: Exception do
      begin
        Inc(FErrors);
        FLastErr := E.Message;
      end;
    end;
  end;
end;

{ TWriterWorker }

constructor TWriterWorker.Create(const ADbPath, ADllPath: string; AStartId, ACount: Integer);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FDbPath := ADbPath;
  FDllPath := ADllPath;
  FStartId := AStartId;
  FCount := ACount;
end;

procedure TWriterWorker.Execute;
var
  LConn: TCoroSqliteConn;
  LStmt: TCoroSqliteStmt;
  I: Integer;
begin
  try
    LConn := TCoroSqliteConn.Create;
    try
      LConn.Open(FDbPath, FDllPath, 5000, True, False);
      LConn.Exec('PRAGMA synchronous=NORMAL;');
      LStmt := LConn.Prepare('INSERT INTO wal_items (id, val) VALUES (:id, :val);');
      try
        for I := 0 to FCount - 1 do
        begin
          LConn.BeginTransaction;
          try
            LStmt.Reset;
            LStmt.ClearBindings;
            LStmt.BindInt64ByName('id', FStartId + I);
            LStmt.BindTextByName('val', 'w_' + IntToStr(I));
            LStmt.ExecStep;
            LConn.Commit;
          except
            LConn.Rollback;
            raise;
          end;
        end;
      finally
        LStmt.Free;
      end;
    finally
      LConn.Free;
    end;
  except
    on E: Exception do
    begin
      Inc(FErrors);
      FLastErr := E.Message;
    end;
  end;
end;

{ TBenchRunner }

constructor TBenchRunner.Create(const AOpt: TSqliteBenchOptions);
begin
  inherited Create;
  FOpt := AOpt;
  FReport := TStringList.Create;
end;

destructor TBenchRunner.Destroy;
begin
  FReport.Free;
  inherited Destroy;
end;

procedure TBenchRunner.LogLine(const ALine: string);
begin
  Writeln(ALine);
  FReport.Add(ALine);
end;

procedure TBenchRunner.PassCheck(const AName, ADetail: string);
begin
  Inc(FPassed);
  if ADetail <> '' then
    LogLine(Format('[PASS] %s (%s)', [AName, ADetail]))
  else
    LogLine(Format('[PASS] %s', [AName]));
end;

procedure TBenchRunner.FailCheck(const AName, AReason: string);
begin
  Inc(FFailed);
  LogLine(Format('[FAIL] %s: %s', [AName, AReason]));
end;

procedure TBenchRunner.AddMetric(const AName: string; AFireDacMs: Double;
  const AFireDacDetail: string; ANativeMs: Double; const ANativeDetail: string);
var
  LM: TBenchMetric;
begin
  LM.Name := AName;
  LM.FireDacMs := AFireDacMs;
  LM.FireDacDetail := AFireDacDetail;
  LM.NativeMs := ANativeMs;
  LM.NativeDetail := ANativeDetail;
  SetLength(FMetrics, Length(FMetrics) + 1);
  FMetrics[High(FMetrics)] := LM;
end;

function TBenchRunner.CreateFdConnection(const ADbPath: string; AReadOnly: Boolean): TFDConnection;
begin
  Result := TFDConnection.Create(nil);
  try
    Result.LoginPrompt := False;
    Result.DriverName := 'SQLite';
    Result.Params.Clear;
    Result.Params.Add('DriverID=SQLite');
    Result.Params.Add('Database=' + ADbPath);
    Result.Params.Add('LockingMode=Normal');
    Result.Params.Add('JournalMode=WAL');
    Result.Params.Add('Synchronous=NORMAL');
    Result.Params.Add('BusyTimeout=5000');
    Result.Params.Add('SQLiteAdvanced=temp_store=Memory;page_size=4096;cache_size=-4096');
    Result.Params.Add('SharedCache=False');
    if AReadOnly then
      Result.Params.Add('ReadOnly=True');
    Result.FormatOptions.OwnMapRules := True;
    with Result.FormatOptions.MapRules.Add do
    begin
      SourceDataType := dtInt32;
      TargetDataType := dtInt64;
    end;
    Result.Connected := True;
  except
    Result.Free;
    raise;
  end;
end;

procedure TBenchRunner.ApplyNativePragmas(AConn: TCoroSqliteConn);
begin
  AConn.Exec('PRAGMA journal_mode=WAL;');
  AConn.Exec('PRAGMA synchronous=NORMAL;');
  AConn.Exec('PRAGMA temp_store=MEMORY;');
  AConn.Exec('PRAGMA cache_size=-4096;');
end;

function TBenchRunner.MakeBenchBlob(ASeed, ALen: Integer): TBytes;
var
  I: Integer;
begin
  SetLength(Result, ALen);
  for I := 0 to ALen - 1 do
    Result[I] := Byte((ASeed + I * 31) and $FF);
end;

procedure TBenchRunner.CheckFunc_BlobAndNamedParams;
var
  LDb: string;
  LConn: TCoroSqliteConn;
  LStmt, LSel: TCoroSqliteStmt;
  LSmall, LBig, LEmpty, LOut: TBytes;
  LRaised: Boolean;
begin
  LDb := TPath.Combine(FOpt.WorkDir, 'func_blob.db3');
  if TFile.Exists(LDb) then TFile.Delete(LDb);
  LSmall := TBytes.Create($00, $01, $7F, $80, $FE, $FF);
  LBig := MakeBenchBlob(7, 65536);
  SetLength(LEmpty, 0);

  LConn := TCoroSqliteConn.Create;
  try
    LConn.Open(LDb, FOpt.SqliteDllPath, 5000, True, False);
    ApplyNativePragmas(LConn);
    LConn.Exec('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, val REAL, data BLOB);');

    LStmt := LConn.Prepare('INSERT INTO items (id, name, val, data) VALUES (:id, :name, :val, :data);');
    try
      LStmt.BindInt64ByName(':id', 1);
      LStmt.BindTextByName('name', '中文-UTF8-测试');
      LStmt.BindDoubleByName(':val', 12.345);
      LStmt.BindBlobByName(':data', LSmall);
      LStmt.ExecStep;

      LStmt.Reset; LStmt.ClearBindings;
      LStmt.BindInt64ByName('id', 2);
      LStmt.BindTextByName('name', 'bigblob');
      LStmt.BindDoubleByName('val', 99.5);
      LStmt.BindBlobByName('data', LBig);
      LStmt.ExecStep;

      LStmt.Reset; LStmt.ClearBindings;
      LStmt.BindInt64ByName('id', 3);
      LStmt.BindTextByName('name', 'emptyblob');
      LStmt.BindNullByName('val');
      LStmt.BindBlobByName('data', LEmpty);
      LStmt.ExecStep;

      LStmt.Reset; LStmt.ClearBindings;
      LStmt.BindInt64ByName('id', 4);
      LStmt.BindTextByName('name', 'nullblob');
      LStmt.BindNullByName('val');
      LStmt.BindNullByName('data');
      LStmt.ExecStep;

      LRaised := False;
      try
        LStmt.ParamIndex('not_found_param');
      except
        on E: ECoroSqliteError do LRaised := True;
      end;
      if not LRaised then
      begin
        FailCheck('NamedParam.MissingError', 'Expected ECoroSqliteError for missing parameter');
        Exit;
      end;

      LRaised := False;
      try
        LStmt.ParamIndex('   ');
      except
        on E: ECoroSqliteError do LRaised := True;
      end;
      if not LRaised then
      begin
        FailCheck('NamedParam.EmptyError', 'Expected ECoroSqliteError for empty parameter');
        Exit;
      end;
    finally
      LStmt.Free;
    end;

    // @name, $name and BindBlobRaw
    LStmt := LConn.Prepare('INSERT INTO items (id, name, val, data) VALUES (@id, $name, :val, :data);');
    try
      LStmt.BindInt64ByName('@id', 5);
      LStmt.BindTextByName('$name', 'at_dollar');
      LStmt.BindDoubleByName(':val', 1.5);
      LStmt.BindBlobRaw(4, @LSmall[0], Length(LSmall));
      LStmt.ExecStep;
    finally
      LStmt.Free;
    end;

    LSel := LConn.Prepare('SELECT name, val, data FROM items WHERE id = :id;');
    try
      LSel.BindInt64ByName('id', 1);
      if (not LSel.StepRow) or (LSel.ColumnText(0) <> '中文-UTF8-测试') or
         (Abs(LSel.ColumnDouble(1) - 12.345) > 1e-9) then
      begin
        FailCheck('BlobAndNamedParams', 'Row 1 scalar mismatch');
        Exit;
      end;
      LOut := LSel.ColumnBlob(2);
      if (Length(LOut) <> Length(LSmall)) or (not CompareMem(@LOut[0], @LSmall[0], Length(LSmall))) then
      begin
        FailCheck('BlobAndNamedParams', 'Row 1 small BLOB mismatch');
        Exit;
      end;

      LSel.Reset; LSel.BindInt64ByName('id', 2);
      if not LSel.StepRow then begin FailCheck('BlobAndNamedParams', 'Row 2 missing'); Exit; end;
      LOut := LSel.ColumnBlob(2);
      if (Length(LOut) <> Length(LBig)) or (not CompareMem(@LOut[0], @LBig[0], Length(LBig))) then
      begin
        FailCheck('BlobAndNamedParams', 'Row 2 64KB BLOB mismatch');
        Exit;
      end;

      LSel.Reset; LSel.BindInt64ByName('id', 3);
      if (not LSel.StepRow) or (not LSel.ColumnIsNull(1)) or (LSel.ColumnBlob(2) <> nil) then
      begin
        FailCheck('BlobAndNamedParams', 'Row 3 empty BLOB / NULL mismatch');
        Exit;
      end;

      LSel.Reset; LSel.BindInt64ByName('id', 4);
      if (not LSel.StepRow) or (LSel.ColumnBlob(2) <> nil) then
      begin
        FailCheck('BlobAndNamedParams', 'Row 4 NULL BLOB mismatch');
        Exit;
      end;

      LSel.Reset; LSel.BindInt64ByName('id', 5);
      if (not LSel.StepRow) or (LSel.ColumnText(0) <> 'at_dollar') then
      begin
        FailCheck('BlobAndNamedParams', 'Row 5 @/$ mismatch');
        Exit;
      end;
      LOut := LSel.ColumnBlob(2);
      if (Length(LOut) <> Length(LSmall)) or (not CompareMem(@LOut[0], @LSmall[0], Length(LSmall))) then
      begin
        FailCheck('BlobAndNamedParams', 'Row 5 BindBlobRaw mismatch');
        Exit;
      end;
    finally
      LSel.Free;
    end;
    PassCheck('Func.BlobAndNamedParams', ':name / bare / @ / $ / 64KB / empty / NULL / error guards');
  finally
    LConn.Free;
  end;
end;

procedure TBenchRunner.CheckFunc_TransactionRollback;
var
  LDb: string;
  LConn: TCoroSqliteConn;
  LSel: TCoroSqliteStmt;
  LCnt: Int64;
begin
  LDb := TPath.Combine(FOpt.WorkDir, 'func_tx.db3');
  if TFile.Exists(LDb) then TFile.Delete(LDb);
  LConn := TCoroSqliteConn.Create;
  try
    LConn.Open(LDb, FOpt.SqliteDllPath, 5000, True, False);
    ApplyNativePragmas(LConn);
    LConn.Exec('CREATE TABLE tx (id INTEGER PRIMARY KEY);');
    LConn.BeginTransaction;
    LConn.Exec('INSERT INTO tx (id) VALUES (1);');
    LConn.Exec('INSERT INTO tx (id) VALUES (2);');
    LConn.Commit;
    if LConn.Changes <> 1 then
    begin
      FailCheck('Func.TransactionRollback', Format('Unexpected Changes=%d', [LConn.Changes]));
      Exit;
    end;

    LConn.BeginTransaction;
    LConn.Exec('INSERT INTO tx (id) VALUES (3);');
    LConn.Rollback;

    LSel := LConn.Prepare('SELECT COUNT(*) FROM tx;');
    try
      LSel.StepRow;
      LCnt := LSel.ColumnInt64(0);
    finally
      LSel.Free;
    end;
    if LCnt = 2 then
      PassCheck('Func.TransactionRollback', 'Commit=2, Rollback discarded row 3')
    else
      FailCheck('Func.TransactionRollback', Format('Expected 2 rows, got %d', [LCnt]));
  finally
    LConn.Free;
  end;
end;

procedure TBenchRunner.CheckFunc_ReadOnlyAndPoolBounds;
var
  LDb: string;
  LPool: TCoroSqlitePool;
  LC1, LC2, LC3: TCoroSqliteConn;
  LRaised: Boolean;
begin
  LDb := TPath.Combine(FOpt.WorkDir, 'func_blob.db3');
  LPool := TCoroSqlitePool.Create(LDb, FOpt.SqliteDllPath, 2, 5000, True);
  try
    LC1 := LPool.Acquire;
    LC2 := LPool.Acquire;
    try
      LRaised := False;
      try
        LC3 := LPool.Acquire;
        LPool.Release(LC3);
      except
        on E: ECoroSqliteError do LRaised := True;
      end;
      if not LRaised then
      begin
        FailCheck('Func.PoolBounds', 'Expected pool exhausted error');
        Exit;
      end;

      LRaised := False;
      try
        LC1.Exec('INSERT INTO items (id, name) VALUES (999, ''fail'');');
      except
        on E: ECoroSqliteError do LRaised := True;
      end;
      if not LRaised then
      begin
        FailCheck('Func.ReadOnlyWriteBlock', 'Read-only connection allowed INSERT');
        Exit;
      end;
    finally
      LPool.Release(LC1);
      LPool.Release(LC2);
    end;
    LPool.Shutdown;

    LRaised := False;
    try
      LC3 := LPool.Acquire;
      LPool.Release(LC3);
    except
      on E: ECoroSqliteError do LRaised := True;
    end;
    if not LRaised then
      FailCheck('Func.PoolAfterShutdown', 'Acquire after Shutdown should raise')
    else
      PassCheck('Func.ReadOnlyAndPoolBounds', 'MaxSize=2 / RO write blocked / Shutdown guard');
  finally
    LPool.Free;
  end;
end;

procedure TBenchRunner.CheckFunc_ConcurrentWal;
var
  LDb: string;
  LInit: TCoroSqliteConn;
  LPool: TCoroSqlitePool;
  LWriter: TWriterWorker;
  LReaders: array[0..3] of TReaderWorker;
  I, LErrors, LReads: Integer;
  LSel: TCoroSqliteStmt;
  LFinalCount: Int64;
begin
  LDb := TPath.Combine(FOpt.WorkDir, 'func_wal.db3');
  if TFile.Exists(LDb) then TFile.Delete(LDb);
  LInit := TCoroSqliteConn.Create;
  try
    LInit.Open(LDb, FOpt.SqliteDllPath, 5000, True, False);
    ApplyNativePragmas(LInit);
    LInit.Exec('CREATE TABLE wal_items (id INTEGER PRIMARY KEY, val TEXT);');
  finally
    LInit.Free;
  end;

  LPool := TCoroSqlitePool.Create(LDb, FOpt.SqliteDllPath, 4, 5000, True);
  try
    LWriter := TWriterWorker.Create(LDb, FOpt.SqliteDllPath, 1, 200);
    for I := 0 to High(LReaders) do
      LReaders[I] := TReaderWorker.Create(LPool, 100);
    LWriter.Start;
    for I := 0 to High(LReaders) do
      LReaders[I].Start;

    LErrors := 0;
    LReads := 0;
    LWriter.WaitFor;
    Inc(LErrors, LWriter.Errors);
    if LWriter.Errors > 0 then
      LogLine('  Writer error: ' + LWriter.LastErr);
    LWriter.Free;

    for I := 0 to High(LReaders) do
    begin
      LReaders[I].WaitFor;
      Inc(LErrors, LReaders[I].Errors);
      Inc(LReads, LReaders[I].ReadOk);
      if LReaders[I].Errors > 0 then
        LogLine('  Reader error: ' + LReaders[I].LastErr);
      LReaders[I].Free;
    end;
  finally
    LPool.Free;
  end;

  LInit := TCoroSqliteConn.Create;
  try
    LInit.Open(LDb, FOpt.SqliteDllPath, 5000, True, True);
    LSel := LInit.Prepare('SELECT COUNT(*) FROM wal_items;');
    try
      LSel.StepRow;
      LFinalCount := LSel.ColumnInt64(0);
    finally
      LSel.Free;
    end;
  finally
    LInit.Free;
  end;

  if (LErrors = 0) and (LFinalCount = 200) and (LReads = 400) then
    PassCheck('Func.ConcurrentWal', Format('1W(200)+4R(400) Errors=0 FinalRows=%d', [LFinalCount]))
  else
    FailCheck('Func.ConcurrentWal', Format('Errors=%d Reads=%d FinalRows=%d', [LErrors, LReads, LFinalCount]));
end;

procedure TBenchRunner.CheckFunc_CrossEngineParity;
var
  LDb: string;
  LFDConn: TFDConnection;
  LFDQ: TFDQuery;
  LNatConn: TCoroSqliteConn;
  LStmt: TCoroSqliteStmt;
  LBlob, LFdBlob, LNatBlob: TBytes;
  LFdText, LNatText: string;
  LFdPrice, LNatPrice: Double;
begin
  LDb := TPath.Combine(FOpt.WorkDir, 'func_parity.db3');
  if TFile.Exists(LDb) then TFile.Delete(LDb);
  LBlob := MakeBenchBlob(42, 1024);

  // Write via FireDAC and close completely before opening via dynamic sqlite3.dll
  LFDConn := CreateFdConnection(LDb, False);
  LFDQ := TFDQuery.Create(nil);
  try
    LFDConn.ExecSQL('CREATE TABLE p (id INTEGER PRIMARY KEY, sym TEXT, price REAL, title TEXT, raw BLOB);');
    LFDQ.Connection := LFDConn;
    LFDQ.SQL.Text := 'INSERT INTO p (id, sym, price, title, raw) VALUES (:id, :sym, :price, :title, :raw);';
    LFDQ.ParamByName('id').AsLargeInt := 1;
    LFDQ.ParamByName('sym').AsString := 'AAPL';
    LFDQ.ParamByName('price').AsFloat := 234.5678;
    LFDQ.ParamByName('title').AsString := '苹果财报超预期 🚀';
    LFDQ.ParamByName('raw').DataType := ftBlob;
    LFDQ.ParamByName('raw').SetBlobRawData(Length(LBlob), @LBlob[0]);
    LFDQ.ExecSQL;

    LFDQ.SQL.Text := 'SELECT sym, price, title, raw FROM p WHERE id = 1;';
    LFDQ.Open;
    LFdText := LFDQ.FieldByName('title').AsString;
    LFdPrice := LFDQ.FieldByName('price').AsFloat;
    LFdBlob := LFDQ.FieldByName('raw').AsBytes;
    LFDQ.Close;
    LFDConn.Connected := False;
  finally
    LFDQ.Free;
    LFDConn.Free;
  end;

  LNatConn := TCoroSqliteConn.Create;
  try
    LNatConn.Open(LDb, FOpt.SqliteDllPath, 5000, True, True);
    LStmt := LNatConn.Prepare('SELECT sym, price, title, raw FROM p WHERE id = :id;');
    try
      LStmt.BindInt64ByName('id', 1);
      if not LStmt.StepRow then
      begin
        FailCheck('Func.CrossEngineParity', 'Native row missing');
        Exit;
      end;
      LNatPrice := LStmt.ColumnDouble(1);
      LNatText := LStmt.ColumnText(2);
      LNatBlob := LStmt.ColumnBlob(3);
    finally
      LStmt.Free;
    end;
  finally
    LNatConn.Free;
  end;

  if (LFdText = LNatText) and (Abs(LFdPrice - LNatPrice) < 1e-9) and
     (Length(LFdBlob) = Length(LNatBlob)) and
     CompareMem(@LFdBlob[0], @LNatBlob[0], Length(LFdBlob)) then
    PassCheck('Func.CrossEngineParity', 'FireDAC write -> Native read (UTF-8 emoji + Double + 1KB BLOB)')
  else
    FailCheck('Func.CrossEngineParity', Format('Mismatch text=<%s/%s> blob=%d/%d',
      [LFdText, LNatText, Length(LFdBlob), Length(LNatBlob)]));
end;

procedure TBenchRunner.Bench_BatchInsert(const ARows: TArray<TBenchRow>; out ANativeDbPath: string);
var
  LFdDb, LNatDb: string;
  LFDConn: TFDConnection;
  LFDQ: TFDQuery;
  LNatConn: TCoroSqliteConn;
  LStmt: TCoroSqliteStmt;
  I, LIdIdx, LSymIdx, LTsIdx, LPriceIdx, LTitleIdx, LBlobIdx: Integer;
  SW: TStopwatch;
  LFdMs, LNatByNameMs, LNatCachedMs: Double;
begin
  LFdDb := TPath.Combine(FOpt.WorkDir, 'bench_fd.db3');
  LNatDb := TPath.Combine(FOpt.WorkDir, 'bench_nat.db3');
  ANativeDbPath := LNatDb;
  if TFile.Exists(LFdDb) then TFile.Delete(LFdDb);
  if TFile.Exists(LNatDb) then TFile.Delete(LNatDb);

  // FireDAC
  LFDConn := CreateFdConnection(LFdDb, False);
  LFDQ := TFDQuery.Create(nil);
  try
    LFDConn.ExecSQL(
      'CREATE TABLE kdata (id INTEGER PRIMARY KEY, sym TEXT, ts INTEGER, price REAL, title TEXT, raw BLOB);' +
      'CREATE INDEX idx_kdata_ts ON kdata(ts DESC);');
    LFDQ.Connection := LFDConn;
    LFDQ.SQL.Text :=
      'INSERT INTO kdata (id, sym, ts, price, title, raw) ' +
      'VALUES (:id, :sym, :ts, :price, :title, :raw);';
    LFDQ.ParamByName('raw').DataType := ftBlob;

    SW := TStopwatch.StartNew;
    LFDConn.StartTransaction;
    try
      for I := 0 to High(ARows) do
      begin
        LFDQ.ParamByName('id').AsLargeInt := ARows[I].Id;
        LFDQ.ParamByName('sym').AsString := ARows[I].Symbol;
        LFDQ.ParamByName('ts').AsLargeInt := ARows[I].Ts;
        LFDQ.ParamByName('price').AsFloat := ARows[I].Price;
        LFDQ.ParamByName('title').AsString := ARows[I].Title;
        LFDQ.ParamByName('raw').SetBlobRawData(Length(ARows[I].Payload), @ARows[I].Payload[0]);
        LFDQ.ExecSQL;
      end;
      LFDConn.Commit;
    except
      LFDConn.Rollback;
      raise;
    end;
    SW.Stop;
    LFdMs := SW.Elapsed.TotalMilliseconds;
    LFDConn.Connected := False;
  finally
    LFDQ.Free;
    LFDConn.Free;
  end;

  // Native ByName
  LNatConn := TCoroSqliteConn.Create;
  try
    LNatConn.Open(LNatDb, FOpt.SqliteDllPath, 5000, True, False);
    ApplyNativePragmas(LNatConn);
    LNatConn.Exec(
      'CREATE TABLE kdata (id INTEGER PRIMARY KEY, sym TEXT, ts INTEGER, price REAL, title TEXT, raw BLOB);' +
      'CREATE INDEX idx_kdata_ts ON kdata(ts DESC);');
    LStmt := LNatConn.Prepare(
      'INSERT INTO kdata (id, sym, ts, price, title, raw) ' +
      'VALUES (:id, :sym, :ts, :price, :title, :raw);');
    try
      SW := TStopwatch.StartNew;
      LNatConn.BeginTransaction;
      try
        for I := 0 to High(ARows) do
        begin
          LStmt.Reset;
          LStmt.BindInt64ByName('id', ARows[I].Id);
          LStmt.BindTextByName('sym', ARows[I].Symbol);
          LStmt.BindInt64ByName('ts', ARows[I].Ts);
          LStmt.BindDoubleByName('price', ARows[I].Price);
          LStmt.BindTextByName('title', ARows[I].Title);
          LStmt.BindBlobByName('raw', ARows[I].Payload);
          LStmt.ExecStep;
        end;
        LNatConn.Commit;
      except
        LNatConn.Rollback;
        raise;
      end;
      SW.Stop;
      LNatByNameMs := SW.Elapsed.TotalMilliseconds;
    finally
      LStmt.Free;
    end;
  finally
    LNatConn.Free;
  end;

  // Native CachedIdx (fresh DB)
  if TFile.Exists(LNatDb) then TFile.Delete(LNatDb);
  LNatConn := TCoroSqliteConn.Create;
  try
    LNatConn.Open(LNatDb, FOpt.SqliteDllPath, 5000, True, False);
    ApplyNativePragmas(LNatConn);
    LNatConn.Exec(
      'CREATE TABLE kdata (id INTEGER PRIMARY KEY, sym TEXT, ts INTEGER, price REAL, title TEXT, raw BLOB);' +
      'CREATE INDEX idx_kdata_ts ON kdata(ts DESC);');
    LStmt := LNatConn.Prepare(
      'INSERT INTO kdata (id, sym, ts, price, title, raw) ' +
      'VALUES (:id, :sym, :ts, :price, :title, :raw);');
    try
      LIdIdx := LStmt.ParamIndex('id');
      LSymIdx := LStmt.ParamIndex('sym');
      LTsIdx := LStmt.ParamIndex('ts');
      LPriceIdx := LStmt.ParamIndex('price');
      LTitleIdx := LStmt.ParamIndex('title');
      LBlobIdx := LStmt.ParamIndex('raw');

      SW := TStopwatch.StartNew;
      LNatConn.BeginTransaction;
      try
        for I := 0 to High(ARows) do
        begin
          LStmt.Reset;
          LStmt.BindInt64(LIdIdx, ARows[I].Id);
          LStmt.BindText(LSymIdx, ARows[I].Symbol);
          LStmt.BindInt64(LTsIdx, ARows[I].Ts);
          LStmt.BindDouble(LPriceIdx, ARows[I].Price);
          LStmt.BindText(LTitleIdx, ARows[I].Title);
          LStmt.BindBlob(LBlobIdx, ARows[I].Payload);
          LStmt.ExecStep;
        end;
        LNatConn.Commit;
      except
        LNatConn.Rollback;
        raise;
      end;
      SW.Stop;
      LNatCachedMs := SW.Elapsed.TotalMilliseconds;
    finally
      LStmt.Free;
    end;
  finally
    LNatConn.Free;
  end;

  AddMetric(Format('BatchInsert (%d rows, 1KB BLOB)', [Length(ARows)]),
    LFdMs, Format('%.0f row/s', [Length(ARows) * 1000.0 / LFdMs]),
    LNatByNameMs, Format('ByName %.0f row/s', [Length(ARows) * 1000.0 / LNatByNameMs]));
  AddMetric(Format('BatchInsert CachedIdx (%d rows)', [Length(ARows)]),
    LFdMs, Format('%.0f row/s', [Length(ARows) * 1000.0 / LFdMs]),
    LNatCachedMs, Format('CachedIdx %.0f row/s', [Length(ARows) * 1000.0 / LNatCachedMs]));
end;

procedure TBenchRunner.Bench_PointLookup(const ADbPath: string; const ARows: TArray<TBenchRow>);
var
  LFDConn: TFDConnection;
  LFDQ: TFDQuery;
  LNatConn: TCoroSqliteConn;
  LStmt: TCoroSqliteStmt;
  I, LIdIdx, LHits: Integer;
  LTargetId: Int64;
  LBlob: TBytes;
  SW: TStopwatch;
  LFdReuseMs, LFdNewQMs, LNatMs: Double;
begin
  // Phase 1: FireDAC (reused TFDQuery vs per-call TFDQuery.Create/Free)
  LFDConn := CreateFdConnection(ADbPath, True);
  try
    LFDQ := TFDQuery.Create(nil);
    try
      LFDQ.Connection := LFDConn;
      LFDQ.SQL.Text := 'SELECT sym, ts, price, title, raw FROM kdata WHERE id = :id;';
      // warmup
      LFDQ.ParamByName('id').AsLargeInt := 1;
      LFDQ.Open; LFDQ.Close;

      LHits := 0;
      SW := TStopwatch.StartNew;
      for I := 0 to FOpt.LookupCount - 1 do
      begin
        LTargetId := ((I * 97) mod Length(ARows)) + 1;
        LFDQ.Close;
        LFDQ.ParamByName('id').AsLargeInt := LTargetId;
        LFDQ.Open;
        if not LFDQ.Eof then
        begin
          LBlob := LFDQ.FieldByName('raw').AsBytes;
          if Length(LBlob) > 0 then Inc(LHits);
        end;
      end;
      SW.Stop;
      LFdReuseMs := SW.Elapsed.TotalMilliseconds;
    finally
      LFDQ.Free;
    end;

    SW := TStopwatch.StartNew;
    for I := 0 to FOpt.LookupCount - 1 do
    begin
      LTargetId := ((I * 97) mod Length(ARows)) + 1;
      LFDQ := TFDQuery.Create(nil);
      try
        LFDQ.Connection := LFDConn;
        LFDQ.SQL.Text := 'SELECT sym, ts, price, title, raw FROM kdata WHERE id = :id;';
        LFDQ.ParamByName('id').AsLargeInt := LTargetId;
        LFDQ.Open;
        if not LFDQ.Eof then
          LBlob := LFDQ.FieldByName('raw').AsBytes;
      finally
        LFDQ.Free;
      end;
    end;
    SW.Stop;
    LFdNewQMs := SW.Elapsed.TotalMilliseconds;
    LFDConn.Connected := False;
  finally
    LFDConn.Free;
  end;

  // Phase 2: Native (reused prepared stmt)
  LNatConn := TCoroSqliteConn.Create;
  try
    LNatConn.Open(ADbPath, FOpt.SqliteDllPath, 5000, True, True);
    LStmt := LNatConn.Prepare('SELECT sym, ts, price, title, raw FROM kdata WHERE id = :id;');
    try
      LIdIdx := LStmt.ParamIndex('id');
      LStmt.BindInt64(LIdIdx, 1);
      LStmt.StepRow;
      SW := TStopwatch.StartNew;
      for I := 0 to FOpt.LookupCount - 1 do
      begin
        LTargetId := ((I * 97) mod Length(ARows)) + 1;
        LStmt.Reset;
        LStmt.BindInt64(LIdIdx, LTargetId);
        if LStmt.StepRow then
        begin
          LBlob := LStmt.ColumnBlob(4);
          if Length(LBlob) = 0 then FailCheck('Bench.PointLookup', 'Empty BLOB');
        end;
      end;
      SW.Stop;
      LNatMs := SW.Elapsed.TotalMilliseconds;
    finally
      LStmt.Free;
    end;
  finally
    LNatConn.Free;
  end;

  AddMetric(Format('PointLookup ReuseQ (%d ops)', [FOpt.LookupCount]),
    LFdReuseMs, Format('hits=%d', [LHits]),
    LNatMs, 'CachedIdx stmt');
  AddMetric(Format('PointLookup NewQ (%d ops)', [FOpt.LookupCount]),
    LFdNewQMs, 'Create/Free per call',
    LNatMs, 'CachedIdx stmt');
end;

procedure TBenchRunner.Bench_RangeScan(const ADbPath: string; AExpectedRows: Integer);
var
  LFDConn: TFDConnection;
  LFDQ: TFDQuery;
  LNatConn: TCoroSqliteConn;
  LStmt: TCoroSqliteStmt;
  LRound, LCount: Integer;
  LSym, LTitle: string;
  LBlob: TBytes;
  LPrice: Double;
  LTs: Int64;
  SW: TStopwatch;
  LFdMs, LNatMs: Double;
begin
  LFDConn := CreateFdConnection(ADbPath, True);
  LFDQ := TFDQuery.Create(nil);
  try
    LFDQ.Connection := LFDConn;
    LFDQ.FetchOptions.Unidirectional := True;
    LFDQ.SQL.Text := 'SELECT id, sym, ts, price, title, raw FROM kdata;';
    SW := TStopwatch.StartNew;
    for LRound := 1 to FOpt.ScanRounds do
    begin
      LCount := 0;
      LFDQ.Open;
      try
        while not LFDQ.Eof do
        begin
          LTs := LFDQ.Fields[2].AsLargeInt;
          LSym := LFDQ.Fields[1].AsString;
          LPrice := LFDQ.Fields[3].AsFloat;
          LTitle := LFDQ.Fields[4].AsString;
          LBlob := LFDQ.Fields[5].AsBytes;
          if (LTs > 0) and (LSym <> '') and (LPrice >= 0) and (LTitle <> '') and (Length(LBlob) > 0) then
            Inc(LCount);
          LFDQ.Next;
        end;
      finally
        LFDQ.Close;
      end;
      if LCount <> AExpectedRows then
        FailCheck('Bench.RangeScan.FD', Format('Expected %d, got %d', [AExpectedRows, LCount]));
    end;
    SW.Stop;
    LFdMs := SW.Elapsed.TotalMilliseconds;
    LFDConn.Connected := False;
  finally
    LFDQ.Free;
    LFDConn.Free;
  end;

  LNatConn := TCoroSqliteConn.Create;
  try
    LNatConn.Open(ADbPath, FOpt.SqliteDllPath, 5000, True, True);
    LStmt := LNatConn.Prepare('SELECT id, sym, ts, price, title, raw FROM kdata;');
    try
      SW := TStopwatch.StartNew;
      for LRound := 1 to FOpt.ScanRounds do
      begin
        LCount := 0;
        LStmt.Reset;
        while LStmt.StepRow do
        begin
          LTs := LStmt.ColumnInt64(2);
          LSym := LStmt.ColumnText(1);
          LPrice := LStmt.ColumnDouble(3);
          LTitle := LStmt.ColumnText(4);
          LBlob := LStmt.ColumnBlob(5);
          if (LTs > 0) and (LSym <> '') and (LPrice >= 0) and (LTitle <> '') and (Length(LBlob) > 0) then
            Inc(LCount);
        end;
        if LCount <> AExpectedRows then
          FailCheck('Bench.RangeScan.Native', Format('Expected %d, got %d', [AExpectedRows, LCount]));
      end;
      SW.Stop;
      LNatMs := SW.Elapsed.TotalMilliseconds;
    finally
      LStmt.Free;
    end;
  finally
    LNatConn.Free;
  end;

  AddMetric(Format('RangeScan (%dx%d rows)', [FOpt.ScanRounds, AExpectedRows]),
    LFdMs, Format('%.0f row/s', [FOpt.ScanRounds * AExpectedRows * 1000.0 / LFdMs]),
    LNatMs, Format('%.0f row/s', [FOpt.ScanRounds * AExpectedRows * 1000.0 / LNatMs]));
end;

procedure TBenchRunner.Bench_BatchUpdate(const ADbPath: string; const ARows: TArray<TBenchRow>);
var
  LFdDb, LNatDb: string;
  LFDConn: TFDConnection;
  LFDQ: TFDQuery;
  LNatConn: TCoroSqliteConn;
  LStmt: TCoroSqliteStmt;
  I, LPriceIdx, LIdIdx, LN: Integer;
  SW: TStopwatch;
  LFdMs, LNatMs: Double;
begin
  LN := FOpt.UpdateRows;
  if LN > Length(ARows) then LN := Length(ARows);
  LFdDb := TPath.Combine(FOpt.WorkDir, 'bench_fd.db3');
  LNatDb := ADbPath;

  LFDConn := CreateFdConnection(LFdDb, False);
  LFDQ := TFDQuery.Create(nil);
  try
    LFDQ.Connection := LFDConn;
    LFDQ.SQL.Text := 'UPDATE kdata SET price = :price WHERE id = :id;';
    SW := TStopwatch.StartNew;
    LFDConn.StartTransaction;
    try
      for I := 0 to LN - 1 do
      begin
        LFDQ.ParamByName('price').AsFloat := ARows[I].Price + 1.0;
        LFDQ.ParamByName('id').AsLargeInt := ARows[I].Id;
        LFDQ.ExecSQL;
      end;
      LFDConn.Commit;
    except
      LFDConn.Rollback;
      raise;
    end;
    SW.Stop;
    LFdMs := SW.Elapsed.TotalMilliseconds;
    LFDConn.Connected := False;
  finally
    LFDQ.Free;
    LFDConn.Free;
  end;

  LNatConn := TCoroSqliteConn.Create;
  try
    LNatConn.Open(LNatDb, FOpt.SqliteDllPath, 5000, True, False);
    ApplyNativePragmas(LNatConn);
    LStmt := LNatConn.Prepare('UPDATE kdata SET price = :price WHERE id = :id;');
    try
      LPriceIdx := LStmt.ParamIndex('price');
      LIdIdx := LStmt.ParamIndex('id');
      SW := TStopwatch.StartNew;
      LNatConn.BeginTransaction;
      try
        for I := 0 to LN - 1 do
        begin
          LStmt.Reset;
          LStmt.BindDouble(LPriceIdx, ARows[I].Price + 1.0);
          LStmt.BindInt64(LIdIdx, ARows[I].Id);
          LStmt.ExecStep;
        end;
        LNatConn.Commit;
      except
        LNatConn.Rollback;
        raise;
      end;
      SW.Stop;
      LNatMs := SW.Elapsed.TotalMilliseconds;
    finally
      LStmt.Free;
    end;
  finally
    LNatConn.Free;
  end;

  AddMetric(Format('BatchUpdate (%d rows)', [LN]),
    LFdMs, Format('%.0f row/s', [LN * 1000.0 / LFdMs]),
    LNatMs, Format('CachedIdx %.0f row/s', [LN * 1000.0 / LNatMs]));
end;

procedure TBenchRunner.Bench_NewsPagination(const ADbPath: string);
var
  LFDConn: TFDConnection;
  LFDQ: TFDQuery;
  LNatConn: TCoroSqliteConn;
  LStmt: TCoroSqliteStmt;
  I, LOffIdx, LFdCount, LNatCount: Integer;
  LTitle: string;
  SW: TStopwatch;
  LFdMs, LNatMs: Double;
begin
  LFDConn := CreateFdConnection(ADbPath, True);
  LFDQ := TFDQuery.Create(nil);
  try
    LFDQ.Connection := LFDConn;
    LFDQ.FetchOptions.Unidirectional := True;
    LFDQ.SQL.Text := 'SELECT id, sym, ts, title FROM kdata ORDER BY ts DESC LIMIT 100 OFFSET :off;';
    SW := TStopwatch.StartNew;
    LFdCount := 0;
    for I := 0 to FOpt.NewsPageCalls - 1 do
    begin
      LFDQ.Close;
      LFDQ.ParamByName('off').AsInteger := (I mod 10) * 100;
      LFDQ.Open;
      while not LFDQ.Eof do
      begin
        LTitle := LFDQ.Fields[3].AsString;
        if LTitle <> '' then Inc(LFdCount);
        LFDQ.Next;
      end;
    end;
    SW.Stop;
    LFdMs := SW.Elapsed.TotalMilliseconds;
    LFDConn.Connected := False;
  finally
    LFDQ.Free;
    LFDConn.Free;
  end;

  LNatConn := TCoroSqliteConn.Create;
  try
    LNatConn.Open(ADbPath, FOpt.SqliteDllPath, 5000, True, True);
    LStmt := LNatConn.Prepare('SELECT id, sym, ts, title FROM kdata ORDER BY ts DESC LIMIT 100 OFFSET :off;');
    try
      LOffIdx := LStmt.ParamIndex('off');
      SW := TStopwatch.StartNew;
      LNatCount := 0;
      for I := 0 to FOpt.NewsPageCalls - 1 do
      begin
        LStmt.Reset;
        LStmt.BindInt64(LOffIdx, (I mod 10) * 100);
        while LStmt.StepRow do
        begin
          LTitle := LStmt.ColumnText(3);
          if LTitle <> '' then Inc(LNatCount);
        end;
      end;
      SW.Stop;
      LNatMs := SW.Elapsed.TotalMilliseconds;
    finally
      LStmt.Free;
    end;
  finally
    LNatConn.Free;
  end;

  if LFdCount <> LNatCount then
    FailCheck('Bench.NewsPagination', Format('FD=%d Native=%d', [LFdCount, LNatCount]));
  AddMetric(Format('NewsPage LIMIT 100 (%d calls)', [FOpt.NewsPageCalls]),
    LFdMs, Format('rows=%d', [LFdCount]),
    LNatMs, Format('rows=%d', [LNatCount]));
end;

procedure TBenchRunner.Bench_RealDbIfProvided;
var
  LCopyDb, LSym: string;
  LTs: Int64;
  LFDConn: TFDConnection;
  LFDQ: TFDQuery;
  LNatConn: TCoroSqliteConn;
  LStmt: TCoroSqliteStmt;
  LFdBlob, LNatBlob: TBytes;
  I, LSymIdx, LTsIdx: Integer;
  SW: TStopwatch;
  LFdMs, LNatMs: Double;
begin
  if (FOpt.RealDbPath = '') or (not TFile.Exists(FOpt.RealDbPath)) then
    Exit;
  LCopyDb := TPath.Combine(FOpt.WorkDir, 'real_copy.db3');
  TFile.Copy(FOpt.RealDbPath, LCopyDb, True);
  if TFile.Exists(FOpt.RealDbPath + '-wal') then
    TFile.Copy(FOpt.RealDbPath + '-wal', LCopyDb + '-wal', True);
  if TFile.Exists(FOpt.RealDbPath + '-shm') then
    TFile.Copy(FOpt.RealDbPath + '-shm', LCopyDb + '-shm', True);

  LSym := ''; LTs := 0;
  LFDConn := CreateFdConnection(LCopyDb, False);
  LFDQ := TFDQuery.Create(nil);
  try
    LFDQ.Connection := LFDConn;
    try
      LFDQ.SQL.Text := 'SELECT Symbol, ChangedAt FROM SymbolFundamentalHistory LIMIT 1;';
      LFDQ.Open;
      if not LFDQ.Eof then
      begin
        LSym := LFDQ.FieldByName('Symbol').AsString;
        LTs := LFDQ.FieldByName('ChangedAt').AsLargeInt;
      end;
      LFDQ.Close;
    except
      LSym := '';
    end;
    if LSym = '' then
    begin
      LogLine('[SKIP] RealDb has no SymbolFundamentalHistory rows');
      Exit;
    end;
    LFDQ.SQL.Text :=
      'SELECT RawBlob, ChangedAt FROM SymbolFundamentalHistory ' +
      'WHERE Symbol = :Symbol AND ChangedAt <= :ChangedAt ORDER BY ChangedAt DESC LIMIT 1;';
    LFDQ.ParamByName('Symbol').AsString := LSym;
    LFDQ.ParamByName('ChangedAt').AsLargeInt := LTs;
    LFDQ.Open;
    LFdBlob := LFDQ.FieldByName('RawBlob').AsBytes;
    LFDQ.Close;

    SW := TStopwatch.StartNew;
    for I := 1 to 1000 do
    begin
      LFDQ.Close;
      LFDQ.ParamByName('Symbol').AsString := LSym;
      LFDQ.ParamByName('ChangedAt').AsLargeInt := LTs;
      LFDQ.Open;
      if not LFDQ.Eof then
        LFdBlob := LFDQ.FieldByName('RawBlob').AsBytes;
    end;
    SW.Stop;
    LFdMs := SW.Elapsed.TotalMilliseconds;
    LFDConn.Connected := False;
  finally
    LFDQ.Free;
    LFDConn.Free;
  end;

  LNatConn := TCoroSqliteConn.Create;
  try
    LNatConn.Open(LCopyDb, FOpt.SqliteDllPath, 5000, True, True);
    LStmt := LNatConn.Prepare(
      'SELECT RawBlob, ChangedAt FROM SymbolFundamentalHistory ' +
      'WHERE Symbol = :Symbol AND ChangedAt <= :ChangedAt ORDER BY ChangedAt DESC LIMIT 1;');
    try
      LSymIdx := LStmt.ParamIndex('Symbol');
      LTsIdx := LStmt.ParamIndex('ChangedAt');
      LStmt.BindText(LSymIdx, LSym);
      LStmt.BindInt64(LTsIdx, LTs);
      if not LStmt.StepRow then
      begin
        FailCheck('RealDb.Parity', 'Native row missing');
        Exit;
      end;
      LNatBlob := LStmt.ColumnBlob(0);
      if (Length(LNatBlob) <> Length(LFdBlob)) or
         ((Length(LFdBlob) > 0) and (not CompareMem(@LNatBlob[0], @LFdBlob[0], Length(LFdBlob)))) then
      begin
        FailCheck('RealDb.Parity', 'BLOB mismatch');
        Exit;
      end;
      PassCheck('RealDb.Parity', Format('%s RawBlob=%d bytes', [LSym, Length(LFdBlob)]));

      SW := TStopwatch.StartNew;
      for I := 1 to 1000 do
      begin
        LStmt.Reset;
        LStmt.BindText(LSymIdx, LSym);
        LStmt.BindInt64(LTsIdx, LTs);
        if LStmt.StepRow then
          LNatBlob := LStmt.ColumnBlob(0);
      end;
      SW.Stop;
      LNatMs := SW.Elapsed.TotalMilliseconds;
    finally
      LStmt.Free;
    end;
  finally
    LNatConn.Free;
  end;

  AddMetric(Format('RealDb Fundamental (%s, x1000)', [LSym]),
    LFdMs, Format('blob=%dB', [Length(LFdBlob)]),
    LNatMs, 'CachedIdx stmt');
end;

procedure TBenchRunner.PrintSummaryTable;
var
  I: Integer;
  LSpeedup: Double;
begin
  LogLine('');
  LogLine('=== Performance Comparison Summary (FireDAC vs MWQ.Coroutine.SqliteNative) ===');
  LogLine(Format('%-38s %12s %12s %10s', ['Benchmark', 'FireDAC(ms)', 'Native(ms)', 'Speedup']));
  LogLine(StringOfChar('-', 76));
  for I := 0 to High(FMetrics) do
  begin
    if FMetrics[I].NativeMs > 0 then
      LSpeedup := FMetrics[I].FireDacMs / FMetrics[I].NativeMs
    else
      LSpeedup := 0;
    LogLine(Format('%-38s %12.2f %12.2f %9.2fx',
      [FMetrics[I].Name, FMetrics[I].FireDacMs, FMetrics[I].NativeMs, LSpeedup]));
  end;
  LogLine(StringOfChar('-', 76));
  LogLine(Format('Functional Checks: PASSED=%d FAILED=%d', [FPassed, FFailed]));
end;

function TBenchRunner.Execute: Boolean;
var
  ARows: TArray<TBenchRow>;
  LNatDb, LFdVer, LNatVer, LVerDb: string;
  LFDConn: TFDConnection;
  LFDQ: TFDQuery;
  LNatConn: TCoroSqliteConn;
  LStmt: TCoroSqliteStmt;
  I: Integer;
begin
  ForceDirectories(FOpt.WorkDir);
  LVerDb := TPath.Combine(FOpt.WorkDir, 'ver.db3');
  LFDConn := CreateFdConnection(LVerDb, False);
  LFDQ := TFDQuery.Create(nil);
  try
    LFDQ.Connection := LFDConn;
    LFDQ.SQL.Text := 'SELECT sqlite_version();';
    LFDQ.Open;
    LFdVer := LFDQ.Fields[0].AsString;
    LFDQ.Close;
    LFDConn.Connected := False;
  finally
    LFDQ.Free;
    LFDConn.Free;
  end;
  LNatConn := TCoroSqliteConn.Create;
  try
    LNatConn.Open(LVerDb, FOpt.SqliteDllPath, 5000, True, False);
    LStmt := LNatConn.Prepare('SELECT sqlite_version();');
    try
      LStmt.StepRow;
      LNatVer := LStmt.ColumnText(0);
    finally
      LStmt.Free;
    end;
  finally
    LNatConn.Free;
  end;

  LogLine('=== MWQ.Coroutine.SqliteNative Full Test & FireDAC Benchmark ===');
  LogLine('Platform: ' + {$IFDEF WIN64}'Win64'{$ELSE}'Win32'{$ENDIF});
  LogLine('SQLite DLL: ' + FOpt.SqliteDllPath);
  LogLine(Format('SQLite Engine Versions: FireDAC=%s | Native=%s', [LFdVer, LNatVer]));
  LogLine('WorkDir: ' + FOpt.WorkDir);
  LogLine('');

  LogLine('--- Part 1: Functional & Concurrency Tests ---');
  CheckFunc_BlobAndNamedParams;
  CheckFunc_TransactionRollback;
  CheckFunc_ReadOnlyAndPoolBounds;
  CheckFunc_ConcurrentWal;
  CheckFunc_CrossEngineParity;

  LogLine('');
  LogLine('--- Part 2: Performance Benchmarks ---');
  SetLength(ARows, FOpt.BatchRows);
  for I := 0 to High(ARows) do
  begin
    ARows[I].Id := I + 1;
    ARows[I].Symbol := 'SYM' + IntToStr((I mod 200) + 1);
    ARows[I].Ts := Int64(1700000000000) + Int64(I) * 60000;
    ARows[I].Price := 10.0 + (I mod 500) * 0.25;
    ARows[I].Title := Format('新闻标题 #%d 市场异动分析', [I]);
    ARows[I].Payload := MakeBenchBlob(I, 1024);
  end;

  Bench_BatchInsert(ARows, LNatDb);
  Bench_PointLookup(LNatDb, ARows);
  Bench_RangeScan(LNatDb, Length(ARows));
  Bench_BatchUpdate(LNatDb, ARows);
  Bench_NewsPagination(LNatDb);
  Bench_RealDbIfProvided;

  PrintSummaryTable;

  if FOpt.OutReportPath <> '' then
    FReport.SaveToFile(FOpt.OutReportPath, TEncoding.UTF8);

  Result := (FFailed = 0);
end;

function RunSqliteBenchSuite(const AOpt: TSqliteBenchOptions): Boolean;
var
  LRunner: TBenchRunner;
begin
  LRunner := TBenchRunner.Create(AOpt);
  try
    Result := LRunner.Execute;
  finally
    LRunner.Free;
  end;
end;

end.
