unit Demo.Dsl.BenchEngine;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  Demo.Coro.Types;

type
  /// <summary>Optional UI heartbeat callback invoked between generated coroutine polls.</summary>
  TDslUiPumpProc = procedure(AUserData: Pointer);

  TDslScenarioArray = array of TDemoScenarioId;

/// <summary>Returns the ordered list of scenarios exercised by the Phase 2 DSL demo.</summary>
function GetDslDemoScenarios: TDslScenarioArray;

/// <summary>Initializes default demo configuration pointing at ATempDir and sqlite3.dll.</summary>
function MakeDefaultDslConfig(const ATempDir, ASqliteDllPath: string;
  AServerPort: Word): TDemoRunConfig;

/// <summary>Executes one scenario in either Traditional or Generated DSL Coroutine mode.</summary>
function RunDslScenario(AScenario: TDemoScenarioId; AMode: TDemoMode;
  const AConfig: TDemoRunConfig; AOnPump: TDslUiPumpProc = nil;
  AUserData: Pointer = nil): TDemoBenchResult;

/// <summary>Runs both Traditional and Generated DSL Coroutine modes for one scenario.</summary>
function RunDslPair(AScenario: TDemoScenarioId; const AConfig: TDemoRunConfig;
  AOnPump: TDslUiPumpProc = nil; AUserData: Pointer = nil): TDemoScenarioPair;

/// <summary>Stops and frees the persistent DSL worker pool cleanly.</summary>
procedure ShutdownDslEngine;

implementation

uses
  SysUtils,
  Classes,
  {$IFNDEF FPC}
  System.Types,
  {$ENDIF}
  SyncObjs,
  {$IFDEF MSWINDOWS}
  Windows,
  {$ENDIF}
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.SqliteNative,
  {$IFDEF MSWINDOWS}
  MWQ.Coroutine.IOCP,
  {$ENDIF}
  Demo.Dsl.WorkerRuntime,
  Demo.Dsl.CoroWorkflows;

function GetDslDemoScenarios: TDslScenarioArray;
begin
  Result := nil;
  SetLength(Result, 12);
  Result[0] := dsFileIo;
  Result[1] := dsIocpPipes;
  Result[2] := dsStream;
  Result[3] := dsJsonFast;
  Result[4] := dsSvg;
  Result[5] := dsZlib;
  Result[6] := dsCrypto;
  Result[7] := dsSqliteNative;
  Result[8] := dsHttpGetPost;
  Result[9] := dsWebSocket;
  Result[10] := dsProducerConsumer;
  Result[11] := dsTimerCancel;
end;

function MakeDefaultDslConfig(const ATempDir, ASqliteDllPath: string;
  AServerPort: Word): TDemoRunConfig;
begin
  Result.TempDir := ATempDir;
  Result.SqliteDllPath := ASqliteDllPath;
  Result.ScaleFactor := 1;
  Result.WorkerCount := 4;
  Result.ServerPort := AServerPort;
end;

function DslUnitCount(AScenario: TDemoScenarioId; AScale: Integer): Integer;
begin
  if AScale < 1 then
    AScale := 1;
  case AScenario of
    dsFileIo: Result := 16 * AScale;
    dsIocpPipes: Result := 64 * AScale;
    dsStream: Result := 64 * AScale;
    dsJsonFast: Result := 128 * AScale;
    dsSvg: Result := 80 * AScale;
    dsZlib: Result := 64 * AScale;
    dsCrypto: Result := 64 * AScale;
    dsSqliteNative: Result := 48 * AScale;
    dsHttpGetPost: Result := 16 * AScale;
    dsWebSocket: Result := 24 * AScale;
    dsProducerConsumer: Result := 32 * AScale;
    dsTimerCancel: Result := 1000 * AScale;
  else
    Result := 16 * AScale;
  end;
end;

procedure ShutdownDslEngine;
begin
  ShutdownDslWorkers;
end;

procedure DslSchedWakeupHook(AUserData: Pointer);
begin
  if AUserData <> nil then
    SyncObjs.TEvent(AUserData).SetEvent;
end;

{$IFDEF MSWINDOWS}
type
  TDslPipeWriterThread = class(TThread)
  private
    FHandles: array of THandle;
    FReadyEvent: SyncObjs.TEvent;
    FDelayMs: DWORD;
    FOverlapped: Boolean;
  protected
    procedure Execute; override;
  public
    constructor Create(const AHandles: array of THandle; AReadyEvent: SyncObjs.TEvent;
      ADelayMs: DWORD; AOverlapped: Boolean);
  end;

constructor TDslPipeWriterThread.Create(const AHandles: array of THandle;
  AReadyEvent: SyncObjs.TEvent; ADelayMs: DWORD; AOverlapped: Boolean);
var
  I: Integer;
begin
  inherited Create(True);
  FreeOnTerminate := False;
  SetLength(FHandles, Length(AHandles));
  for I := 0 to Length(AHandles) - 1 do
    FHandles[I] := AHandles[I];
  FReadyEvent := AReadyEvent;
  FDelayMs := ADelayMs;
  FOverlapped := AOverlapped;
end;

procedure TDslPipeWriterThread.Execute;
var
  I: Integer;
  LPayload: array[0..63] of Byte;
  LWritten: DWORD;
  LOvl: TOverlapped;
begin
  FReadyEvent.WaitFor(5000);
  if FDelayMs > 0 then
    Sleep(FDelayMs);
  for I := 0 to Length(FHandles) - 1 do
  begin
    FillChar(LPayload, SizeOf(LPayload), Byte((I + 1) and $FF));
    LWritten := 0;
    if FOverlapped then
    begin
      FillChar(LOvl, SizeOf(LOvl), 0);
      WriteFile(FHandles[I], LPayload[0], SizeOf(LPayload), LWritten, @LOvl);
    end
    else
      WriteFile(FHandles[I], LPayload[0], SizeOf(LPayload), LWritten, nil);
  end;
end;

function RunDslIocpPipes(AMode: TDemoMode; const AConfig: TDemoRunConfig;
  AOnPump: TDslUiPumpProc; AUserData: Pointer): TDemoBenchResult;
const
  PIPE_DELAY_MS = 12;
var
  LCount, I: Integer;
  LPrefix, LName: string;
  LServerPipes, LClientPipes: array of THandle;
  LBufs: array of array[0..63] of Byte;
  LWriter: TDslPipeWriterThread;
  LReadyEv: SyncObjs.TEvent;
  LIocp: TCoroIocpEngine;
  LSched: TCoroScheduler;
  LBatch: TDslBatchState;
  LCtxs: array of TDslTaskCtx;
  LIn: TDslTaskInput;
  LStart, LEnd, LStepStart, LStepMs, LMaxStall: Double;
  LRead: DWORD;
begin
  Result := Default(TDemoBenchResult);
  Result.Scenario := dsIocpPipes;
  Result.Mode := AMode;
  LCount := DslUnitCount(dsIocpPipes, AConfig.ScaleFactor);
  Result.Operations := LCount;
  LMaxStall := 0;

  SetLength(LServerPipes, LCount);
  SetLength(LClientPipes, LCount);
  SetLength(LBufs, LCount);
  for I := 0 to LCount - 1 do
  begin
    LServerPipes[I] := INVALID_HANDLE_VALUE;
    LClientPipes[I] := INVALID_HANDLE_VALUE;
  end;

  LPrefix := Format('\\.\pipe\mwq_dsl_%u_%u_',
    [GetCurrentProcessId, Cardinal(GetTickCount and $FFFF)]);
  LReadyEv := SyncObjs.TEvent.Create(nil, True, False, '');
  LWriter := nil;
  try
    for I := 0 to LCount - 1 do
    begin
      LName := LPrefix + IntToStr(I);
      if AMode = dmCoroutine then
      begin
        LServerPipes[I] := CreateNamedPipe(PChar(LName),
          PIPE_ACCESS_OUTBOUND or FILE_FLAG_OVERLAPPED,
          PIPE_TYPE_BYTE or PIPE_WAIT, 1, 256, 256, 0, nil);
        LClientPipes[I] := CreateFile(PChar(LName), GENERIC_READ, 0, nil,
          OPEN_EXISTING, FILE_FLAG_OVERLAPPED, 0);
      end
      else
      begin
        LServerPipes[I] := CreateNamedPipe(PChar(LName),
          PIPE_ACCESS_OUTBOUND,
          PIPE_TYPE_BYTE or PIPE_WAIT, 1, 256, 256, 0, nil);
        LClientPipes[I] := CreateFile(PChar(LName), GENERIC_READ, 0, nil,
          OPEN_EXISTING, 0, 0);
      end;
      if (LServerPipes[I] = INVALID_HANDLE_VALUE) or (LClientPipes[I] = INVALID_HANDLE_VALUE) then
      begin
        Result.ErrorMessage := Format('Pipe %d create failed: %d', [I, GetLastError]);
        Exit;
      end;
    end;

    LStart := DslNowMs;
    if AMode = dmTraditional then
    begin
      for I := 0 to LCount - 1 do
      begin
        LReadyEv.ResetEvent;
        LWriter := TDslPipeWriterThread.Create([LServerPipes[I]], LReadyEv, PIPE_DELAY_MS, False);
        LWriter.Start;
        LReadyEv.SetEvent;
        LRead := 0;
        if (not ReadFile(LClientPipes[I], LBufs[I][0], 64, LRead, nil)) or (LRead <> 64) then
        begin
          Result.ErrorMessage := Format('Sync pipe read %d failed', [I]);
          LWriter.WaitFor;
          LWriter.Free;
          LWriter := nil;
          Exit;
        end;
        LWriter.WaitFor;
        LWriter.Free;
        LWriter := nil;
      end;
      LEnd := DslNowMs;
      Result.Success := True;
      Result.ElapsedMs := LEnd - LStart;
      Result.MaxUiStallMs := Result.ElapsedMs;
    end
    else
    begin
      LIocp := TCoroIocpEngine.Create(LCount * 2);
      LSched := TCoroScheduler.Create;
      FillChar(LBatch, SizeOf(LBatch), 0);
      LBatch.DoneEvent := SyncObjs.TEvent.Create(nil, False, False, '');
      LBatch.Remaining := LCount;
      SetLength(LCtxs, LCount);
      try
        LSched.SetWakeupCallback(@DslSchedWakeupHook, LBatch.DoneEvent);
        LSched.Reserve(LCount + 16, LCount * 2, LCount * 2, 16);
        for I := 0 to LCount - 1 do
        begin
          if not LIocp.AssociateHandle(LClientPipes[I]) then
          begin
            Result.ErrorMessage := Format('IOCP associate pipe %d failed', [I]);
            Exit;
          end;
          FillChar(LCtxs[I], SizeOf(LCtxs[I]), 0);
          LCtxs[I].Scenario := dsIocpPipes;
          LCtxs[I].Index := I;
          LCtxs[I].Iocp := LIocp;
          LCtxs[I].PipeHandle := LClientPipes[I];
          LCtxs[I].PipeBuf := @LBufs[I][0];
          LCtxs[I].Batch := @LBatch;

          FillChar(LIn, SizeOf(LIn), 0);
          LIn.Scheduler := LSched;
          LIn.Ctx := @LCtxs[I];
          SpawnCoroDslIocpPipe(LIn);
        end;

        LWriter := TDslPipeWriterThread.Create(LServerPipes, LReadyEv, PIPE_DELAY_MS, True);
        LWriter.Start;

        // First poll runs state 0 of all 64 generated coroutines -> submits 64 overlapped reads.
        LStepStart := DslNowMs;
        LSched.Poll(LCount * 2, 0);
        LStepMs := DslNowMs - LStepStart;
        if LStepMs > LMaxStall then
          LMaxStall := LStepMs;
        LReadyEv.SetEvent;

        while LBatch.Remaining > 0 do
        begin
          LStepStart := DslNowMs;
          LSched.Poll(64, 0);
//          if Assigned(AOnPump) then
//            AOnPump(AUserData);
          LStepMs := DslNowMs - LStepStart;
          if LStepMs > LMaxStall then
            LMaxStall := LStepMs;
          if (LBatch.Remaining > 0) and (LSched.ReadyCount = 0) and (LSched.InboxPendingCount = 0) then
            LBatch.DoneEvent.WaitFor(5);
        end;
        LSched.Poll(LCount * 2, 0);
        LIocp.WaitDrain(5000);
        for I := 0 to LCount - 1 do
          LIocp.ReleaseOp(LCtxs[I].PipeOp);
        LWriter.WaitFor;
        LWriter.Free;
        LWriter := nil;

        LEnd := DslNowMs;
        Result.ElapsedMs := LEnd - LStart;
        Result.MaxUiStallMs := LMaxStall;
        Result.Success := (LBatch.FailedCount = 0) and (LBatch.SucceededCount = LCount) and
          (LBatch.CleanupCount = LCount) and (LSched.ActiveCount = 0);
        if not Result.Success then
          Result.ErrorMessage := Format('IOCP pipe ok=%d clean=%d fail=%d %s',
            [LBatch.SucceededCount, LBatch.CleanupCount, LBatch.FailedCount, LBatch.FirstError]);
      finally
        LBatch.DoneEvent.Free;
        LSched.Free;
        LIocp.Free;
      end;
    end;

    if Result.ElapsedMs > 0.001 then
      Result.OpsPerSec := (Result.Operations * 1000.0) / Result.ElapsedMs;
  finally
    if LWriter <> nil then
    begin
      LReadyEv.SetEvent;
      LWriter.WaitFor;
      LWriter.Free;
    end;
    LReadyEv.Free;
    for I := 0 to LCount - 1 do
    begin
      if LClientPipes[I] <> INVALID_HANDLE_VALUE then
        CloseHandle(LClientPipes[I]);
      if LServerPipes[I] <> INVALID_HANDLE_VALUE then
        CloseHandle(LServerPipes[I]);
    end;
  end;
end;
{$ENDIF}

function RunDslTimerCancel(AMode: TDemoMode; const AConfig: TDemoRunConfig;
  AOnPump: TDslUiPumpProc; AUserData: Pointer): TDemoBenchResult;
var
  LCount, I: Integer;
  LSched: TCoroScheduler;
  LFutures: array of TCoroFuture;
  LHandles: array of TCoroHandle;
  LCtxs: array of TDslTaskCtx;
  LBatch: TDslBatchState;
  LIn: TDslTaskInput;
  LList: TList;
  LStart, LEnd, LStepStart, LStepMs, LMaxStall: Double;
begin
  Result := Default(TDemoBenchResult);
  Result.Scenario := dsTimerCancel;
  Result.Mode := AMode;
  LCount := DslUnitCount(dsTimerCancel, AConfig.ScaleFactor);
  Result.Operations := LCount;
  LMaxStall := 0;

  LStart := DslNowMs;
  if AMode = dmTraditional then
  begin
    // Traditional baseline: linear list insert/scan/remove for equivalent cancel churn.
    LList := TList.Create;
    try
      for I := 0 to LCount - 1 do
        LList.Add(Pointer(NativeInt(I + 1)));
      for I := 0 to (LCount div 2) - 1 do
        LList.Remove(Pointer(NativeInt(I * 2 + 1)));
      LList.Clear;
    finally
      LList.Free;
    end;
    LEnd := DslNowMs;
    Result.Success := True;
    Result.ElapsedMs := LEnd - LStart;
    Result.MaxUiStallMs := Result.ElapsedMs;
  end
  else
  begin
    LSched := TCoroScheduler.Create;
    FillChar(LBatch, SizeOf(LBatch), 0);
    LBatch.DoneEvent := SyncObjs.TEvent.Create(nil, True, False, '');
    LBatch.Remaining := LCount;
    SetLength(LFutures, LCount);
    SetLength(LHandles, LCount);
    SetLength(LCtxs, LCount);
    try
      LSched.Reserve(LCount + 32, LCount * 2, LCount * 2, 64);
      for I := 0 to LCount - 1 do
      begin
        LFutures[I] := TCoroFuture.Create;
        FillChar(LCtxs[I], SizeOf(LCtxs[I]), 0);
        LCtxs[I].Scenario := dsTimerCancel;
        LCtxs[I].Index := I;
        LCtxs[I].Batch := @LBatch;
        FillChar(LIn, SizeOf(LIn), 0);
        LIn.Scheduler := LSched;
        LIn.Ctx := @LCtxs[I];
        LIn.PresetFuture := LFutures[I];
        LHandles[I] := SpawnCoroDslCancellableTask(LIn);
      end;

      // Park all generated coroutines on their futures.
      while LSched.ReadyCount > 0 do
      begin
        LStepStart := DslNowMs;
        LSched.Poll(256, 0);
        LStepMs := DslNowMs - LStepStart;
        if LStepMs > LMaxStall then
          LMaxStall := LStepMs;
      end;

      // Cancel even coroutines and succeed odd coroutines; all must execute finally exactly once.
      for I := 0 to LCount - 1 do
      begin
        if (I and 1) = 0 then
          LSched.CancelByHandle(LHandles[I])
        else
          LFutures[I].TrySetSucceeded;
      end;

      while (LSched.ActiveCount > 0) or (LSched.ReadyCount > 0) or (LSched.InboxPendingCount > 0) do
      begin
        LStepStart := DslNowMs;
        LSched.Poll(256, 0);
//        if Assigned(AOnPump) then
//          AOnPump(AUserData);
        LStepMs := DslNowMs - LStepStart;
        if LStepMs > LMaxStall then
          LMaxStall := LStepMs;
      end;

      LEnd := DslNowMs;
      Result.ElapsedMs := LEnd - LStart;
      Result.MaxUiStallMs := LMaxStall;
      Result.Success := (LBatch.CleanupCount = LCount) and
        (LBatch.SucceededCount = (LCount div 2)) and
        (LBatch.FailedCount = 0) and
        (LSched.ActiveCount = 0);
      if not Result.Success then
        Result.ErrorMessage := Format('Cancel storm ok=%d clean=%d active=%d',
          [LBatch.SucceededCount, LBatch.CleanupCount, LSched.ActiveCount]);
    finally
      for I := 0 to LCount - 1 do
        if LFutures[I] <> nil then
          LFutures[I].Release;
      LBatch.DoneEvent.Free;
      LSched.Free;
    end;
  end;

  if Result.ElapsedMs > 0.001 then
    Result.OpsPerSec := (Result.Operations * 1000.0) / Result.ElapsedMs;
end;

function RunDslScenario(AScenario: TDemoScenarioId; AMode: TDemoMode;
  const AConfig: TDemoRunConfig; AOnPump: TDslUiPumpProc;
  AUserData: Pointer): TDemoBenchResult;
var
  LCount, I, LExpectedCleanups: Integer;
  LDbPath: string;
  LSqlState: TDslSqliteState;
  LCtxs: array of TDslTaskCtx;
  LBatch: TDslBatchState;
  LSched: TCoroScheduler;
  LIn: TDslTaskInput;
  LStart, LEnd, LStepStart, LStepMs, LMaxStall: Double;
begin
  {$IFDEF MSWINDOWS}
  if AScenario = dsIocpPipes then
    Exit(RunDslIocpPipes(AMode, AConfig, AOnPump, AUserData));
  {$ENDIF}
  if AScenario = dsTimerCancel then
    Exit(RunDslTimerCancel(AMode, AConfig, AOnPump, AUserData));

  Result := Default(TDemoBenchResult);
  Result.Scenario := AScenario;
  Result.Mode := AMode;
  ForceDirectories(AConfig.TempDir);
  LCount := DslUnitCount(AScenario, AConfig.ScaleFactor);
  Result.Operations := LCount;
  LMaxStall := 0;

  FillChar(LSqlState, SizeOf(LSqlState), 0);
  LDbPath := IncludeTrailingPathDelimiter(AConfig.TempDir) +
    Format('dsl_sqlite_%d.db', [Ord(AMode)]);
  try
    if AScenario = dsSqliteNative then
    begin
      SysUtils.DeleteFile(LDbPath);
      SysUtils.DeleteFile(LDbPath + '-wal');
      SysUtils.DeleteFile(LDbPath + '-shm');
      LSqlState.Conn := TCoroSqliteConn.Create;
      LSqlState.Conn.Open(LDbPath, AConfig.SqliteDllPath, 5000, True);
      LSqlState.Conn.Exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;');
      LSqlState.Conn.Exec('CREATE TABLE IF NOT EXISTS dsl_kv (id INTEGER PRIMARY KEY, val TEXT);');
      LSqlState.StmtInsert := LSqlState.Conn.Prepare(
        'INSERT OR REPLACE INTO dsl_kv(id, val) VALUES(?, ?);');
      LSqlState.StmtSelect := LSqlState.Conn.Prepare(
        'SELECT val FROM dsl_kv WHERE id = ?;');
    end;

    SetLength(LCtxs, LCount);
    FillChar(LBatch, SizeOf(LBatch), 0);
    LBatch.Remaining := LCount;

    for I := 0 to LCount - 1 do
    begin
      FillChar(LCtxs[I], SizeOf(LCtxs[I]), 0);
      LCtxs[I].Scenario := AScenario;
      LCtxs[I].Index := I;
      LCtxs[I].TempDir := AConfig.TempDir;
      LCtxs[I].ServerPort := AConfig.ServerPort;
      if AScenario = dsSqliteNative then
        LCtxs[I].SqliteState := @LSqlState;
      LCtxs[I].Batch := @LBatch;
      LCtxs[I].ModeKind := I mod 5;
    end;

    if AMode = dmTraditional then
    begin
      LStart := DslNowMs;
      for I := 0 to LCount - 1 do
      begin
        if AScenario = dsHttpGetPost then
        begin
          DslExecWorkUnit(@LCtxs[I], 1);
          if LCtxs[I].Ok then
            DslExecWorkUnit(@LCtxs[I], 2);
        end
        else if AScenario = dsProducerConsumer then
        begin
          DslExecWorkUnit(@LCtxs[I], 1);
          if LCtxs[I].Ok then
            DslExecWorkUnit(@LCtxs[I], 2);
          if LCtxs[I].Ok then
            DslExecWorkUnit(@LCtxs[I], 1);
        end
        else
          DslExecWorkUnit(@LCtxs[I], 1);

        if LCtxs[I].Ok then
          DslMarkSuccess(@LCtxs[I])
        else
          DslMarkFailure(@LCtxs[I], 'Traditional work failed');
      end;
      LEnd := DslNowMs;
      Result.ElapsedMs := LEnd - LStart;
      Result.MaxUiStallMs := Result.ElapsedMs;
      Result.SvgPreviewXml := LBatch.SvgPreviewXml;
      Result.Success := (LBatch.FailedCount = 0) and (LBatch.SucceededCount = LCount);
      if not Result.Success then
        Result.ErrorMessage := LBatch.FirstError;
    end
    else
    begin
      EnsureDslWorkers(AConfig.WorkerCount);
      LSched := TCoroScheduler.Create;
      LBatch.DoneEvent := SyncObjs.TEvent.Create(nil, False, False, '');
      try
        LSched.SetWakeupCallback(@DslSchedWakeupHook, LBatch.DoneEvent);
        LSched.Reserve(LCount + 16, LCount * 2, LCount * 2, 16);
        LStart := DslNowMs;
        for I := 0 to LCount - 1 do
        begin
          FillChar(LIn, SizeOf(LIn), 0);
          LIn.Scheduler := LSched;
          LIn.Ctx := @LCtxs[I];
          LIn.StageCount := 3;
          if AScenario = dsHttpGetPost then
            SpawnCoroDslHttpTwoStage(LIn)
          else if AScenario = dsProducerConsumer then
            SpawnCoroDslMultiStagePipeline(LIn)
          else
            SpawnCoroDslSingleStage(LIn);
        end;

        while (LBatch.Remaining > 0) or (LSched.ActiveCount > 0) or
              (LSched.ReadyCount > 0) or (LSched.InboxPendingCount > 0) do
        begin
          LStepStart := DslNowMs;
          LSched.Poll(64, 0);
//          if Assigned(AOnPump) then
//            AOnPump(AUserData);
          LStepMs := DslNowMs - LStepStart;
          if LStepMs > LMaxStall then
            LMaxStall := LStepMs;
          if (LBatch.Remaining > 0) and (LSched.ReadyCount = 0) and (LSched.InboxPendingCount = 0) then
            LBatch.DoneEvent.WaitFor(5);
        end;

        LEnd := DslNowMs;
        Result.ElapsedMs := LEnd - LStart;
        Result.MaxUiStallMs := LMaxStall;
        Result.SvgPreviewXml := LBatch.SvgPreviewXml;
        // MultiStagePipeline runs inner try..finally twice (LStep=1 Continue, LStep=2 Break) + outer finish = 3 per task.
        if AScenario = dsProducerConsumer then
          LExpectedCleanups := LCount * 3
        else
          LExpectedCleanups := LCount;
        Result.Success := (LBatch.FailedCount = 0) and
          (LBatch.SucceededCount = LCount) and
          (LBatch.CleanupCount = LExpectedCleanups) and
          (LSched.ActiveCount = 0);
        if not Result.Success then
          Result.ErrorMessage := Format('DSL ok=%d/%d clean=%d/%d fail=%d %s',
            [LBatch.SucceededCount, LCount, LBatch.CleanupCount, LExpectedCleanups,
             LBatch.FailedCount, LBatch.FirstError]);
      finally
        LBatch.DoneEvent.Free;
        LSched.Free;
      end;
    end;

    if Result.ElapsedMs > 0.001 then
      Result.OpsPerSec := (Result.Operations * 1000.0) / Result.ElapsedMs;
  except
    on E: Exception do
    begin
      Result.Success := False;
      Result.ErrorMessage := E.ClassName + ': ' + E.Message;
    end;
  end;

  LSqlState.StmtSelect.Free;
  LSqlState.StmtInsert.Free;
  LSqlState.Conn.Free;
  if AScenario = dsSqliteNative then
  begin
    SysUtils.DeleteFile(LDbPath);
    SysUtils.DeleteFile(LDbPath + '-wal');
    SysUtils.DeleteFile(LDbPath + '-shm');
  end;
end;

function RunDslPair(AScenario: TDemoScenarioId; const AConfig: TDemoRunConfig;
  AOnPump: TDslUiPumpProc; AUserData: Pointer): TDemoScenarioPair;
begin
  Result.Scenario := AScenario;
  Result.Traditional := RunDslScenario(AScenario, dmTraditional, AConfig, AOnPump, AUserData);
  Result.Coroutine := RunDslScenario(AScenario, dmCoroutine, AConfig, AOnPump, AUserData);
  Result.HasBoth := Result.Traditional.Success and Result.Coroutine.Success;
end;

end.
