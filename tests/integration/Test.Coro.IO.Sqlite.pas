unit Test.Coro.IO.Sqlite;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

/// <summary>Runs isolated SQLite WAL integration acceptance tests via FireDAC (Delphi) or SQLDB (FPC).</summary>
/// <param name="ATempDir">Writable isolated directory for temporary database files.</param>
/// <param name="ASqliteDllPath">Optional explicit path to matching sqlite3.dll.</param>
procedure RunSqliteIoTests(const ATempDir, ASqliteDllPath: string);

implementation

uses
  SysUtils,
  Classes,
  {$IFDEF FPC}
  sqlite3dyn,
  sqlite3conn,
  sqldb,
  db,
  {$ELSE}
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
  {$ENDIF}
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Clock,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Request,
  Test.Coro.Runner;

type
  TDbWaitFrame = record
    Scheduler: TCoroScheduler;
    Step: Integer;
    WakeCount: Integer;
    LastWaitResult: TCoroWaitResult;
    Token: TCoroWaitToken;
  end;
  PDbWaitFrame = ^TDbWaitFrame;

  TDbWorkerThread = class(TThread)
  private
    FDbPath: string;
    FKey: string;
    FDelayMs: Integer;
    FDoRollback: Boolean;
    FInTxEvent: THandle;
    FProceedEvent: THandle;
    FEndpoint: TCoroPostEndpoint;
    FFuture: TCoroFuture;
    FToken: TCoroWaitToken;
    FErrorMsg: string;
  protected
    procedure Execute; override;
  public
    constructor Create(const ADbPath, AKey: string; ADelayMs: Integer; ADoRollback: Boolean;
      AInTxEvent, AProceedEvent: THandle; AEndpoint: TCoroPostEndpoint;
      AFuture: TCoroFuture; const AToken: TCoroWaitToken);
    property ErrorMsg: string read FErrorMsg;
  end;

var
  GDbDir: string;
  GDbDllPath: string;
  {$IFNDEF FPC}
  GDriverLink: TFDPhysSQLiteDriverLink;
  {$ENDIF}

{$IFDEF MSWINDOWS}
function CreateEvent(lpEventAttributes: Pointer; bManualReset, bInitialState: LongBool;
  lpName: PChar): THandle; stdcall; external 'kernel32.dll' name {$IFDEF UNICODE}'CreateEventW'{$ELSE}'CreateEventA'{$ENDIF};
function SetEvent(hEvent: THandle): LongBool; stdcall; external 'kernel32.dll';
function WaitForSingleObject(hHandle: THandle; dwMilliseconds: LongWord): LongWord; stdcall; external 'kernel32.dll';
function CloseHandle(hObject: THandle): LongBool; stdcall; external 'kernel32.dll';
{$ENDIF}

function DbWaitResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PDbWaitFrame;
begin
  LFrame := PDbWaitFrame(AFrame);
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

procedure InitDatabase(const ADbPath: string);
{$IFDEF FPC}
var
  LConn: TSQLite3Connection;
  LTrans: TSQLTransaction;
begin
  LConn := TSQLite3Connection.Create(nil);
  LTrans := TSQLTransaction.Create(nil);
  try
    LConn.DatabaseName := ADbPath;
    LConn.Transaction := LTrans;
    // PRAGMA journal_mode=WAL cannot run inside an explicit transaction.
    LTrans.Options := [stoUseImplicit];
    LConn.Open;
    LConn.ExecuteDirect('PRAGMA journal_mode=WAL;');
    LConn.Close;
    LTrans.Options := [];
    LConn.Open;
    LTrans.StartTransaction;
    LConn.ExecuteDirect('CREATE TABLE IF NOT EXISTS items (k TEXT PRIMARY KEY, v INTEGER);');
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
  LConn := TFDConnection.Create(nil);
  try
    LConn.DriverName := 'SQLite';
    LConn.Params.Values['Database'] := ADbPath;
    LConn.Params.Values['SharedCache'] := 'False';
    LConn.Params.Values['LockingMode'] := 'Normal';
    LConn.Params.Values['JournalMode'] := 'WAL';
    LConn.Params.Values['Synchronous'] := 'Normal';
    LConn.Params.Values['BusyTimeout'] := '5000';
    LConn.Connected := True;
    LConn.ExecSQL('PRAGMA journal_mode=WAL;');
    LConn.ExecSQL('CREATE TABLE IF NOT EXISTS items (k TEXT PRIMARY KEY, v INTEGER);');
  finally
    LConn.Free;
  end;
end;
{$ENDIF}

function CountRowsByKey(const ADbPath, AKey: string): Integer;
{$IFDEF FPC}
var
  LConn: TSQLite3Connection;
  LTrans: TSQLTransaction;
  LQry: TSQLQuery;
begin
  Result := -1;
  LConn := TSQLite3Connection.Create(nil);
  LTrans := TSQLTransaction.Create(nil);
  LQry := TSQLQuery.Create(nil);
  try
    LConn.DatabaseName := ADbPath;
    LConn.Transaction := LTrans;
    LQry.Database := LConn;
    LQry.Transaction := LTrans;
    LConn.Open;
    LTrans.StartTransaction;
    LQry.SQL.Text := 'SELECT COUNT(*) AS cnt FROM items WHERE k = :k';
    LQry.ParamByName('k').AsString := AKey;
    LQry.Open;
    Result := LQry.FieldByName('cnt').AsInteger;
    LQry.Close;
    LTrans.Commit;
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
    LConn.Params.Values['Database'] := ADbPath;
    LConn.Params.Values['SharedCache'] := 'False';
    LConn.Params.Values['LockingMode'] := 'Normal';
    LConn.Params.Values['JournalMode'] := 'WAL';
    LConn.Params.Values['BusyTimeout'] := '5000';
    LConn.Connected := True;
    LQry.Connection := LConn;
    LQry.SQL.Text := 'SELECT COUNT(*) AS cnt FROM items WHERE k = :k';
    LQry.ParamByName('k').AsString := AKey;
    LQry.Open;
    Result := LQry.FieldByName('cnt').AsInteger;
    LQry.Close;
  finally
    LQry.Free;
    LConn.Free;
  end;
end;
{$ENDIF}

{ TDbWorkerThread }

constructor TDbWorkerThread.Create(const ADbPath, AKey: string; ADelayMs: Integer;
  ADoRollback: Boolean; AInTxEvent, AProceedEvent: THandle;
  AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture; const AToken: TCoroWaitToken);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FDbPath := ADbPath;
  FKey := AKey;
  FDelayMs := ADelayMs;
  FDoRollback := ADoRollback;
  FInTxEvent := AInTxEvent;
  FProceedEvent := AProceedEvent;
  FEndpoint := AEndpoint;
  FEndpoint.AddRef;
  FFuture := AFuture;
  FFuture.AddRef;
  FToken := AToken;
end;

procedure TDbWorkerThread.Execute;
{$IFDEF FPC}
var
  LConn: TSQLite3Connection;
  LTrans: TSQLTransaction;
  LQry: TSQLQuery;
begin
  try
    try
      LConn := TSQLite3Connection.Create(nil);
      LTrans := TSQLTransaction.Create(nil);
      LQry := TSQLQuery.Create(nil);
      try
        LConn.DatabaseName := FDbPath;
        LConn.Transaction := LTrans;
        LQry.Database := LConn;
        LQry.Transaction := LTrans;
        LConn.Open;
        LConn.ExecuteDirect('PRAGMA busy_timeout=5000;');
        if LTrans.Active then
          LTrans.Commit;
        LTrans.StartTransaction;
        LQry.SQL.Text := 'INSERT INTO items (k, v) VALUES (:k, 1)';
        LQry.ParamByName('k').AsString := FKey;
        LQry.ExecSQL;

        // Signal owner thread that uncommitted write is active.
        SetEvent(FInTxEvent);
        WaitForSingleObject(FProceedEvent, 5000);
        if FDelayMs > 0 then
          Sleep(FDelayMs);

        if FDoRollback then
          LTrans.Rollback
        else
          LTrans.Commit;
      finally
        LQry.Free;
        LTrans.Free;
        LConn.Free;
      end;
      FFuture.TrySetSucceeded;
    except
      on E: Exception do
      begin
        FErrorMsg := E.Message;
        FFuture.TrySetFailed(CaptureErrorSnapshot(E));
      end;
    end;
    FEndpoint.PostWake(FToken, wrCompleted);
  finally
    FFuture.Release;
    FEndpoint.Release;
  end;
end;
{$ELSE}
var
  LConn: TFDConnection;
  LQry: TFDQuery;
begin
  try
    try
      LConn := TFDConnection.Create(nil);
      LQry := TFDQuery.Create(nil);
      try
        LConn.DriverName := 'SQLite';
        LConn.Params.Values['Database'] := FDbPath;
        LConn.Params.Values['SharedCache'] := 'False';
        LConn.Params.Values['LockingMode'] := 'Normal';
        LConn.Params.Values['JournalMode'] := 'WAL';
        LConn.Params.Values['BusyTimeout'] := '5000';
        LConn.Connected := True;
        LQry.Connection := LConn;
        LConn.StartTransaction;
        LQry.SQL.Text := 'INSERT INTO items (k, v) VALUES (:k, 1)';
        LQry.ParamByName('k').AsString := FKey;
        LQry.ExecSQL;

        SetEvent(FInTxEvent);
        WaitForSingleObject(FProceedEvent, 5000);
        if FDelayMs > 0 then
          Sleep(FDelayMs);

        if FDoRollback then
          LConn.Rollback
        else
          LConn.Commit;
      finally
        LQry.Free;
        LConn.Free;
      end;
      FFuture.TrySetSucceeded;
    except
      on E: Exception do
      begin
        FErrorMsg := E.Message;
        FFuture.TrySetFailed(CaptureErrorSnapshot(E));
      end;
    end;
    FEndpoint.PostWake(FToken, wrCompleted);
  finally
    FFuture.Release;
    FEndpoint.Release;
  end;
end;
{$ENDIF}

procedure RunDelayedOutcomeTest(const AKey: string; ADoRollback: Boolean; AExpectedRows: Integer);
var
  LDbPath: string;
  LClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LWaitFrame, LTimerFrame: TDbWaitFrame;
  LFuture: TCoroFuture;
  LWorker: TDbWorkerThread;
  LInTxEvent, LProceedEvent: THandle;
begin
  LDbPath := IncludeTrailingPathDelimiter(GDbDir) + 'coro_wal_' + AKey + '.db';
  SysUtils.DeleteFile(LDbPath);
  SysUtils.DeleteFile(LDbPath + '-wal');
  SysUtils.DeleteFile(LDbPath + '-shm');
  InitDatabase(LDbPath);
  LInTxEvent := CreateEvent(nil, True, False, nil);
  LProceedEvent := CreateEvent(nil, True, False, nil);
  try
    LClock := TCoroSimulatedClock.Create(0);
    LSched := TCoroScheduler.Create(LClock, nil, True);
    LEndpoint := TCoroPostEndpoint.Create(LSched);
    try
      FillChar(LWaitFrame, SizeOf(LWaitFrame), 0);
      FillChar(LTimerFrame, SizeOf(LTimerFrame), 0);
      LWaitFrame.Scheduler := LSched;
      LTimerFrame.Scheduler := LSched;
      LSched.Spawn(@LWaitFrame, DbWaitResume, nil);
      LSched.Spawn(@LTimerFrame, DbWaitResume, nil);
      LSched.Poll(10, 0);
      LSched.AttachWaitTimer(LWaitFrame.Token, 20, tdRealTime);
      LSched.AttachWaitTimer(LTimerFrame.Token, 10, tdRealTime);

      LFuture := TCoroFuture.Create;
      LWorker := TDbWorkerThread.Create(LDbPath, AKey, 10, ADoRollback,
        LInTxEvent, LProceedEvent, LEndpoint, LFuture, LWaitFrame.Token);
      try
        LWorker.Start;
        Check(WaitForSingleObject(LInTxEvent, 5000) = 0,
          'Worker did not enter transaction: ' + LWorker.ErrorMsg);

        // Uncommitted write must be invisible to an independent reader.
        Check(CountRowsByKey(LDbPath, AKey) = 0, 'Uncommitted row must not be visible in WAL');

        // Timer coroutine executes while DB transaction is held open.
        LClock.SetTimeMs(10);
        LSched.Poll(10, 0);
        Check(LTimerFrame.WakeCount = 1, 'Timer must fire while DB worker holds transaction');

        // Coroutine times out before worker commits or rolls back.
        LClock.SetTimeMs(20);
        LSched.Poll(10, 0);
        Check(LWaitFrame.WakeCount = 1, 'DB wait must time out once');
        Check(LWaitFrame.LastWaitResult = wrTimeout, 'DB wait result must be wrTimeout');

        // Let worker finish commit/rollback cleanly.
        SetEvent(LProceedEvent);
        LWorker.WaitFor;
        Check(LWorker.ErrorMsg = '', 'DB worker failed: ' + LWorker.ErrorMsg);
        Check(LFuture.Status = fsSucceeded, 'DB worker future must settle succeeded');

        // Late wake must not resume timed-out coroutine again.
        LSched.Poll(10, 0);
        Check(LWaitFrame.WakeCount = 1, 'Late DB completion must not wake frame again');

        // Independent Repository-style read verifies final durable state.
        Check(CountRowsByKey(LDbPath, AKey) = AExpectedRows,
          Format('Expected %d row(s) for %s after tx completion', [AExpectedRows, AKey]));
      finally
        SetEvent(LProceedEvent);
        LWorker.WaitFor;
        LWorker.Free;
        LFuture.Release;
      end;
    finally
      LEndpoint.Detach;
      LEndpoint.Release;
      LSched.Free;
    end;
  finally
    CloseHandle(LProceedEvent);
    CloseHandle(LInTxEvent);
    SysUtils.DeleteFile(LDbPath);
    SysUtils.DeleteFile(LDbPath + '-wal');
    SysUtils.DeleteFile(LDbPath + '-shm');
  end;
end;

procedure IoDb_SqliteWal_TimeoutThenDelayedCommit_ConsistentRead;
begin
  RunDelayedOutcomeTest('commit_key', False, 1);
end;

procedure IoDb_SqliteWal_TimeoutThenDelayedRollback_NoResidualRow;
begin
  RunDelayedOutcomeTest('rollback_key', True, 0);
end;

procedure RunSqliteIoTests(const ATempDir, ASqliteDllPath: string);
begin
  GDbDir := ATempDir;
  GDbDllPath := ASqliteDllPath;
  ForceDirectories(GDbDir);

  {$IFDEF FPC}
  if GDbDllPath <> '' then
    SQLiteDefaultLibrary := GDbDllPath;
  {$ELSE}
  GDriverLink := TFDPhysSQLiteDriverLink.Create(nil);
  if GDbDllPath <> '' then
    GDriverLink.VendorLib := GDbDllPath;
  {$ENDIF}
  try
    RunTest('IoDb_SqliteWal_TimeoutThenDelayedCommit_ConsistentRead',
      IoDb_SqliteWal_TimeoutThenDelayedCommit_ConsistentRead);
    RunTest('IoDb_SqliteWal_TimeoutThenDelayedRollback_NoResidualRow',
      IoDb_SqliteWal_TimeoutThenDelayedRollback_NoResidualRow);
  finally
    {$IFNDEF FPC}
    GDriverLink.Free;
    GDriverLink := nil;
    {$ENDIF}
  end;
end;

end.
