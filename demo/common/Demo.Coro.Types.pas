unit Demo.Coro.Types;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

type
  /// <summary>Identifies one stress benchmark scenario in the demo suite.</summary>
  TDemoScenarioId = (
    dsFileIo,
    dsIocpFile,
    dsIocpUnbuffered,
    dsIocpPipes,
    dsStream,
    dsJson,
    dsJsonFast,
    {$IFDEF USE_NESLIB_JSON}
    dsJsonNeslib,
    {$ENDIF}
    {$IFDEF USE_JDO}
    dsJsonJdo,
    dsJsonJdoSax,
    {$ENDIF}
    dsSvg,
    dsZlib,
    dsCrypto,
    dsSqlite,
    dsSqlitePooled,
    dsSqliteNative,
    {$IFDEF USE_ZSQLITE}
    dsZSqlite,
    {$ENDIF}
    dsHttpGetPost,
    dsWebSocket,
    {$IFDEF USE_CROSSSOCKET}
    dsCrossSocketTcp,
    {$ENDIF}
    dsProducerConsumer,
    dsTimerCancel
  );

  /// <summary>Execution mode compared side-by-side in the demo UI.</summary>
  TDemoMode = (dmTraditional, dmCoroutine);

  /// <summary>Configuration passed to each scenario run.</summary>
  TDemoRunConfig = record
    /// <summary>Isolated temporary directory for generated files and SQLite databases.</summary>
    TempDir: string;
    /// <summary>Optional explicit path to matching sqlite3.dll.</summary>
    SqliteDllPath: string;
    /// <summary>Workload scale factor (1 = default, 2 = heavier stress).</summary>
    ScaleFactor: Integer;
    /// <summary>Number of worker threads used by coroutine and producer-consumer paths.</summary>
    WorkerCount: Integer;
    /// <summary>In-process loopback HTTP/WebSocket server port.</summary>
    ServerPort: Word;
  end;

  /// <summary>Measured metrics for one scenario and execution mode.</summary>
  TDemoBenchResult = record
    /// <summary>Scenario identifier.</summary>
    Scenario: TDemoScenarioId;
    /// <summary>Execution mode (Traditional or Coroutine).</summary>
    Mode: TDemoMode;
    /// <summary>True when all operations succeeded and data validation passed.</summary>
    Success: Boolean;
    /// <summary>Total wall-clock elapsed time in milliseconds.</summary>
    ElapsedMs: Double;
    /// <summary>Total logical operations completed.</summary>
    Operations: Integer;
    /// <summary>Operations completed per second.</summary>
    OpsPerSec: Double;
    /// <summary>Maximum UI/owner-thread stall observed in milliseconds.</summary>
    MaxUiStallMs: Double;
    /// <summary>Generated SVG XML text for dsSvg preview.</summary>
    SvgPreviewXml: string;
    /// <summary>Optional short English diagnostic message on failure.</summary>
    ErrorMessage: string;
  end;

  /// <summary>Side-by-side comparison pair for one scenario.</summary>
  TDemoScenarioPair = record
    /// <summary>Scenario identifier.</summary>
    Scenario: TDemoScenarioId;
    /// <summary>Traditional baseline result.</summary>
    Traditional: TDemoBenchResult;
    /// <summary>Coroutine runtime result.</summary>
    Coroutine: TDemoBenchResult;
    /// <summary>True once both modes have been executed.</summary>
    HasBoth: Boolean;
  end;

  TDemoScenarioPairArray = array of TDemoScenarioPair;

/// <summary>Returns the canonical English display key for a scenario (passed to _()).</summary>
function ScenarioTitleKey(AScenario: TDemoScenarioId): string;

/// <summary>Computes Traditional / Coroutine elapsed speedup ratio safely.</summary>
function ComputeSpeedup(const APair: TDemoScenarioPair): Double;

implementation

function ScenarioTitleKey(AScenario: TDemoScenarioId): string;
begin
  case AScenario of
    dsFileIo: Result := 'File I/O (Concurrent Read/Write)';
    dsIocpFile: Result := 'IOCP File Read (64 Overlapped Blocks)';
    dsIocpUnbuffered: Result := 'IOCP Unbuffered Disk (64 Random Reads)';
    dsIocpPipes: Result := 'IOCP Named Pipes (64 Concurrent)';
    dsStream: Result := 'Stream (Memory Copy & Seek)';
    dsJson: Result := 'JSON (Serialize & Parse)';
    dsJsonFast: Result := 'JSON (Zero-Alloc UTF-8 Pointer)';
    {$IFDEF USE_NESLIB_JSON}
    dsJsonNeslib: Result := 'JSON (Neslib.Json)';
    {$ENDIF}
    {$IFDEF USE_JDO}
    dsJsonJdo: Result := 'JSON (JsonDataObjects DOM)';
    dsJsonJdoSax: Result := 'JSON (JsonDataObjects SAX)';
    {$ENDIF}
    dsSvg: Result := 'SVG (Generate, Save & Load)';
    dsZlib: Result := 'Compression (ZLib Round-Trip)';
    dsCrypto: Result := 'Encryption (AES-256-CBC BCrypt)';
    dsSqlite: Result := 'SQLite WAL (Read/Write)';
    dsSqlitePooled: Result := 'SQLite WAL (Reused Connection)';
    dsSqliteNative: Result := 'SQLite WAL (MWQ Native sqlite3)';
    {$IFDEF USE_ZSQLITE}
    dsZSqlite: Result := 'SQLite WAL (ZSqlitePool Native)';
    {$ENDIF}
    dsHttpGetPost: Result := 'HTTP GET/POST (Loopback)';
    dsWebSocket: Result := 'WebSocket (Echo Loopback)';
    {$IFDEF USE_CROSSSOCKET}
    dsCrossSocketTcp: Result := 'CrossSocket IOCP TCP (64 Concurrent)';
    {$ENDIF}
    dsProducerConsumer: Result := 'Producer-Consumer (Multi-Task)';
    dsTimerCancel: Result := 'Scheduler (Timer & Cancel Storm)';
  else
    Result := 'Unknown Scenario';
  end;
end;

function ComputeSpeedup(const APair: TDemoScenarioPair): Double;
begin
  if (not APair.HasBoth) or (APair.Coroutine.ElapsedMs <= 0.001) then
    Result := 0
  else
    Result := APair.Traditional.ElapsedMs / APair.Coroutine.ElapsedMs;
end;

end.
