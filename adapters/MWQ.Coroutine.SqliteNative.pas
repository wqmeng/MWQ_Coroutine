unit MWQ.Coroutine.SqliteNative;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  SyncObjs;

const
  CORO_SQLITE_OK = 0;
  CORO_SQLITE_ROW = 100;
  CORO_SQLITE_DONE = 101;
  CORO_SQLITE_INTEGER = 1;
  CORO_SQLITE_FLOAT = 2;
  CORO_SQLITE_TEXT = 3;
  CORO_SQLITE_BLOB = 4;
  CORO_SQLITE_NULL = 5;

  CORO_SQLITE_OPEN_READONLY = $00000001;
  CORO_SQLITE_OPEN_READWRITE = $00000002;
  CORO_SQLITE_OPEN_CREATE = $00000004;
  CORO_SQLITE_OPEN_NOMUTEX = $00008000;

type
  ECoroSqliteError = class(Exception);

  TCoroSqliteConn = class;

  /// <summary>Lightweight wrapper around a native sqlite3_stmt prepared handle.</summary>
  /// <remarks>Zero TDataSet/TField/Variant allocation; reuse via Reset across queries.</remarks>
  TCoroSqliteStmt = class
  private
    FOwner: TCoroSqliteConn;
    FStmt: Pointer;
    procedure EnsureValid;
  public
    constructor Create(AOwner: TCoroSqliteConn; AStmt: Pointer);
    destructor Destroy; override;
    /// <summary>Resets statement execution state for reuse without re-preparing.</summary>
    procedure Reset;
    /// <summary>Clears all bound parameter values back to NULL.</summary>
    procedure ClearBindings;
    /// <summary>Binds a 64-bit integer to 1-based parameter AIndex.</summary>
    procedure BindInt64(AIndex: Integer; AValue: Int64);
    /// <summary>Binds a Double value to 1-based parameter AIndex.</summary>
    procedure BindDouble(AIndex: Integer; AValue: Double);
    /// <summary>Binds UTF-8 text (copied by SQLite via SQLITE_TRANSIENT) to 1-based AIndex.</summary>
    procedure BindText(AIndex: Integer; const AValue: string);
    /// <summary>Binds NULL to 1-based parameter AIndex.</summary>
    procedure BindNull(AIndex: Integer);
    /// <summary>Binds a raw byte buffer as BLOB (copied by SQLite via SQLITE_TRANSIENT) to 1-based AIndex.</summary>
    procedure BindBlobRaw(AIndex: Integer; AData: Pointer; ALength: Integer);
    /// <summary>Binds TBytes as BLOB (copied by SQLite via SQLITE_TRANSIENT) to 1-based AIndex.</summary>
    procedure BindBlob(AIndex: Integer; const AValue: TBytes);
    /// <summary>Resolves a named SQL parameter (:name, @name, $name, or bare name) to its 1-based index.</summary>
    function ParamIndex(const AName: string): Integer;
    /// <summary>Binds a 64-bit integer to a named parameter.</summary>
    procedure BindInt64ByName(const AName: string; AValue: Int64);
    /// <summary>Binds a Double value to a named parameter.</summary>
    procedure BindDoubleByName(const AName: string; AValue: Double);
    /// <summary>Binds UTF-8 text to a named parameter.</summary>
    procedure BindTextByName(const AName: string; const AValue: string);
    /// <summary>Binds TBytes as BLOB to a named parameter.</summary>
    procedure BindBlobByName(const AName: string; const AValue: TBytes);
    /// <summary>Binds NULL to a named parameter.</summary>
    procedure BindNullByName(const AName: string);
    /// <summary>Executes one step and returns raw SQLite status code (ROW/DONE).</summary>
    function StepRaw: Integer;
    /// <summary>Executes a non-query step expecting SQLITE_DONE.</summary>
    procedure ExecStep;
    /// <summary>Advances to the next result row; returns True for SQLITE_ROW, False for SQLITE_DONE.</summary>
    function StepRow: Boolean;
    /// <summary>Returns True when 0-based column ACol is NULL.</summary>
    function ColumnIsNull(ACol: Integer): Boolean;
    /// <summary>Reads 0-based column ACol as Int64.</summary>
    function ColumnInt64(ACol: Integer): Int64;
    /// <summary>Reads 0-based column ACol as Double.</summary>
    function ColumnDouble(ACol: Integer): Double;
    /// <summary>Reads 0-based column ACol as UTF-8 decoded string.</summary>
    function ColumnText(ACol: Integer): string;
    /// <summary>Reads 0-based column ACol as copied raw BLOB bytes (nil when NULL or empty).</summary>
    function ColumnBlob(ACol: Integer): TBytes;
    /// <summary>Raw sqlite3_stmt pointer for advanced zero-copy consumers.</summary>
    property Handle: Pointer read FStmt;
  end;

  /// <summary>Thin cross-compiler/cross-platform native SQLite connection.</summary>
  /// <remarks>Loads sqlite3.dll (Windows) or libsqlite3.so (POSIX/Android) dynamically via cdecl C ABI.</remarks>
  TCoroSqliteConn = class
  private
    FHandle: Pointer;
    FOpen: Boolean;
    procedure EnsureOpen;
    function FormatLastError(ACode: Integer): string;
  public
    constructor Create;
    destructor Destroy; override;
    /// <summary>Opens ADbPath using SQLITE_OPEN_NOMUTEX when ASingleThreadOwned is True.</summary>
    procedure Open(const ADbPath: string; const ALibraryPath: string = '';
      ABusyTimeoutMs: Integer = 5000; ASingleThreadOwned: Boolean = True;
      AReadOnly: Boolean = False);
    /// <summary>Closes the native connection if open.</summary>
    procedure Close;
    /// <summary>Executes a SQL statement string that produces no result rows.</summary>
    procedure Exec(const ASql: string);
    /// <summary>Prepares a reusable parameterized statement using UTF-8 SQL.</summary>
    function Prepare(const ASql: string): TCoroSqliteStmt;
    /// <summary>Starts an immediate/deferred transaction.</summary>
    procedure BeginTransaction;
    /// <summary>Commits the active transaction.</summary>
    procedure Commit;
    /// <summary>Rolls back the active transaction.</summary>
    procedure Rollback;
    /// <summary>Returns row count modified by the last INSERT/UPDATE/DELETE.</summary>
    function Changes: Integer;
    /// <summary>Returns SQLite's last error message string for this connection.</summary>
    function LastError: string;
    property IsOpen: Boolean read FOpen;
    property Handle: Pointer read FHandle;
  end;

  /// <summary>Minimal thread-safe pool of native SQLite connections (default MaxSize=1 for WAL single-writer).</summary>
  TCoroSqlitePool = class
  private
    FLock: SyncObjs.TCriticalSection;
    FDbPath: string;
    FLibraryPath: string;
    FBusyTimeoutMs: Integer;
    FReadOnly: Boolean;
    FMaxSize: Integer;
    FTotal: Integer;
    FClosed: Boolean;
    FIdle: array of TCoroSqliteConn;
  public
    constructor Create(const ADbPath: string; const ALibraryPath: string = '';
      AMaxSize: Integer = 1; ABusyTimeoutMs: Integer = 5000;
      AReadOnly: Boolean = False);
    destructor Destroy; override;
    /// <summary>Borrows an open connection; raises ECoroSqliteError when closed or exhausted.</summary>
    function Acquire: TCoroSqliteConn;
    /// <summary>Returns a borrowed connection back to the pool (or frees it when closed).</summary>
    procedure Release(var AConn: TCoroSqliteConn);
    /// <summary>Closes the pool and frees all idle connections.</summary>
    procedure Shutdown;
    property MaxSize: Integer read FMaxSize;
  end;

implementation

uses
  {$IFDEF MSWINDOWS}
  Windows
  {$ELSE}
    {$IFDEF FPC}
    dynlibs
    {$ENDIF}
  {$ENDIF}
  ;

const
  SQLITE_TRANSIENT = Pointer(-1);
  {$IFDEF MSWINDOWS}
  DEFAULT_SQLITE_LIB = 'sqlite3.dll';
  {$ELSE}
    {$IFDEF DARWIN}
    DEFAULT_SQLITE_LIB = 'libsqlite3.dylib';
    {$ELSE}
    DEFAULT_SQLITE_LIB = 'libsqlite3.so';
    {$ENDIF}
  {$ENDIF}

type
  TSqliteLibHandle = {$IFDEF FPC}TLibHandle{$ELSE}HMODULE{$ENDIF};

  Tsqlite3_open_v2 = function(filename: PAnsiChar; out ppDb: Pointer;
    flags: Integer; zVfs: PAnsiChar): Integer; cdecl;
  Tsqlite3_close = function(db: Pointer): Integer; cdecl;
  Tsqlite3_errmsg = function(db: Pointer): PAnsiChar; cdecl;
  Tsqlite3_busy_timeout = function(db: Pointer; ms: Integer): Integer; cdecl;
  Tsqlite3_prepare_v2 = function(db: Pointer; zSql: PAnsiChar; nByte: Integer;
    out ppStmt: Pointer; out pzTail: PAnsiChar): Integer; cdecl;
  Tsqlite3_finalize = function(stmt: Pointer): Integer; cdecl;
  Tsqlite3_step = function(stmt: Pointer): Integer; cdecl;
  Tsqlite3_reset = function(stmt: Pointer): Integer; cdecl;
  Tsqlite3_clear_bindings = function(stmt: Pointer): Integer; cdecl;
  Tsqlite3_bind_int64 = function(stmt: Pointer; index: Integer; value: Int64): Integer; cdecl;
  Tsqlite3_bind_double = function(stmt: Pointer; index: Integer; value: Double): Integer; cdecl;
  Tsqlite3_bind_text = function(stmt: Pointer; index: Integer; value: PAnsiChar;
    n: Integer; AFree: Pointer): Integer; cdecl;
  Tsqlite3_bind_null = function(stmt: Pointer; index: Integer): Integer; cdecl;
  Tsqlite3_bind_blob = function(stmt: Pointer; index: Integer; value: Pointer;
    n: Integer; AFree: Pointer): Integer; cdecl;
  Tsqlite3_bind_parameter_index = function(stmt: Pointer; zName: PAnsiChar): Integer; cdecl;
  Tsqlite3_column_type = function(stmt: Pointer; col: Integer): Integer; cdecl;
  Tsqlite3_column_int64 = function(stmt: Pointer; col: Integer): Int64; cdecl;
  Tsqlite3_column_double = function(stmt: Pointer; col: Integer): Double; cdecl;
  Tsqlite3_column_text = function(stmt: Pointer; col: Integer): PAnsiChar; cdecl;
  Tsqlite3_column_blob = function(stmt: Pointer; col: Integer): Pointer; cdecl;
  Tsqlite3_column_bytes = function(stmt: Pointer; col: Integer): Integer; cdecl;
  Tsqlite3_changes = function(db: Pointer): Integer; cdecl;

const
  INVALID_LIB_HANDLE = TSqliteLibHandle(0);

var
  GLibLock: SyncObjs.TCriticalSection;
  GLibHandle: TSqliteLibHandle;
  GOpenV2: Tsqlite3_open_v2;
  GClose: Tsqlite3_close;
  GErrMsg: Tsqlite3_errmsg;
  GBusyTimeout: Tsqlite3_busy_timeout;
  GPrepareV2: Tsqlite3_prepare_v2;
  GFinalize: Tsqlite3_finalize;
  GStep: Tsqlite3_step;
  GReset: Tsqlite3_reset;
  GClearBindings: Tsqlite3_clear_bindings;
  GBindInt64: Tsqlite3_bind_int64;
  GBindDouble: Tsqlite3_bind_double;
  GBindText: Tsqlite3_bind_text;
  GBindNull: Tsqlite3_bind_null;
  GBindBlob: Tsqlite3_bind_blob;
  GBindParameterIndex: Tsqlite3_bind_parameter_index;
  GColumnType: Tsqlite3_column_type;
  GColumnInt64: Tsqlite3_column_int64;
  GColumnDouble: Tsqlite3_column_double;
  GColumnText: Tsqlite3_column_text;
  GColumnBlob: Tsqlite3_column_blob;
  GColumnBytes: Tsqlite3_column_bytes;
  GChanges: Tsqlite3_changes;

function ToUtf8Bytes(const AText: string): TBytes;
begin
  {$IFDEF FPC}
  Result := TEncoding.UTF8.GetBytes(UTF8Decode(AText));
  {$ELSE}
  Result := TEncoding.UTF8.GetBytes(AText);
  {$ENDIF}
end;

function FromUtf8Ptr(APtr: PAnsiChar; ALen: Integer): string;
var
  LUtf8: RawByteString;
begin
  if (APtr = nil) or (ALen <= 0) then
  begin
    Result := '';
    Exit;
  end;
  LUtf8 := '';
  SetLength(LUtf8, ALen);
  Move(APtr^, LUtf8[1], ALen);
  {$IFDEF FPC}
  Result := string(LUtf8);
  {$ELSE}
  Result := TEncoding.UTF8.GetString(TBytes(BytesOf(LUtf8)));
  {$ENDIF}
end;

function LoadLibByPath(const APath: string): TSqliteLibHandle;
begin
  {$IFDEF MSWINDOWS}
  Result := LoadLibraryW(PWideChar(WideString(APath)));
  {$ELSE}
    {$IFDEF FPC}
    Result := dynlibs.LoadLibrary(APath);
    {$ELSE}
    Result := SysUtils.LoadLibrary(PChar(APath));
    {$ENDIF}
  {$ENDIF}
end;

function GetLibProc(ALib: TSqliteLibHandle; const AName: AnsiString): Pointer;
begin
  {$IFDEF MSWINDOWS}
  Result := GetProcAddress(ALib, PAnsiChar(AName));
  {$ELSE}
    {$IFDEF FPC}
    Result := dynlibs.GetProcedureAddress(ALib, string(AName));
    {$ELSE}
    Result := SysUtils.GetProcAddress(ALib, PChar(string(AName)));
    {$ENDIF}
  {$ENDIF}
end;

procedure UnloadLib(var ALib: TSqliteLibHandle);
begin
  if ALib = INVALID_LIB_HANDLE then
    Exit;
  {$IFDEF MSWINDOWS}
  FreeLibrary(ALib);
  {$ELSE}
    {$IFDEF FPC}
    dynlibs.UnloadLibrary(ALib);
    {$ELSE}
    SysUtils.FreeLibrary(ALib);
    {$ENDIF}
  {$ENDIF}
  ALib := INVALID_LIB_HANDLE;
end;

procedure EnsureSqliteLibrary(const ALibraryPath: string);
var
  LPath: string;
  LMissing: string;

  procedure Resolve(const AName: AnsiString; var AProc; ARequired: Boolean);
  begin
    Pointer(AProc) := GetLibProc(GLibHandle, AName);
    if ARequired and (Pointer(AProc) = nil) then
      LMissing := string(AName);
  end;

begin
  GLibLock.Enter;
  try
    if GLibHandle <> INVALID_LIB_HANDLE then
      Exit;
    LPath := ALibraryPath;
    if LPath = '' then
      LPath := DEFAULT_SQLITE_LIB;
    GLibHandle := LoadLibByPath(LPath);
    if GLibHandle = INVALID_LIB_HANDLE then
      raise ECoroSqliteError.Create('Cannot load SQLite library: ' + LPath);

    LMissing := '';
    Resolve('sqlite3_open_v2', GOpenV2, True);
    Resolve('sqlite3_close_v2', GClose, False);
    if not Assigned(GClose) then
      Resolve('sqlite3_close', GClose, True);
    Resolve('sqlite3_errmsg', GErrMsg, True);
    Resolve('sqlite3_busy_timeout', GBusyTimeout, False);
    Resolve('sqlite3_prepare_v2', GPrepareV2, True);
    Resolve('sqlite3_finalize', GFinalize, True);
    Resolve('sqlite3_step', GStep, True);
    Resolve('sqlite3_reset', GReset, True);
    Resolve('sqlite3_clear_bindings', GClearBindings, False);
    Resolve('sqlite3_bind_int64', GBindInt64, True);
    Resolve('sqlite3_bind_double', GBindDouble, False);
    Resolve('sqlite3_bind_text', GBindText, True);
    Resolve('sqlite3_bind_null', GBindNull, True);
    Resolve('sqlite3_bind_blob', GBindBlob, False);
    Resolve('sqlite3_bind_parameter_index', GBindParameterIndex, False);
    Resolve('sqlite3_column_type', GColumnType, True);
    Resolve('sqlite3_column_int64', GColumnInt64, True);
    Resolve('sqlite3_column_double', GColumnDouble, False);
    Resolve('sqlite3_column_text', GColumnText, True);
    Resolve('sqlite3_column_blob', GColumnBlob, False);
    Resolve('sqlite3_column_bytes', GColumnBytes, True);
    Resolve('sqlite3_changes', GChanges, False);
    if LMissing <> '' then
    begin
      UnloadLib(GLibHandle);
      raise ECoroSqliteError.Create('Missing SQLite symbol: ' + LMissing);
    end;
  finally
    GLibLock.Leave;
  end;
end;

{ TCoroSqliteStmt }

constructor TCoroSqliteStmt.Create(AOwner: TCoroSqliteConn; AStmt: Pointer);
begin
  inherited Create;
  FOwner := AOwner;
  FStmt := AStmt;
end;

destructor TCoroSqliteStmt.Destroy;
begin
  if FStmt <> nil then
  begin
    if Assigned(GFinalize) then
      GFinalize(FStmt);
    FStmt := nil;
  end;
  inherited Destroy;
end;

procedure TCoroSqliteStmt.EnsureValid;
begin
  if FStmt = nil then
    raise ECoroSqliteError.Create('SQLite statement is finalized');
end;

procedure TCoroSqliteStmt.Reset;
begin
  EnsureValid;
  GReset(FStmt);
end;

procedure TCoroSqliteStmt.ClearBindings;
begin
  EnsureValid;
  if Assigned(GClearBindings) then
    GClearBindings(FStmt);
end;

procedure TCoroSqliteStmt.BindInt64(AIndex: Integer; AValue: Int64);
var
  LRc: Integer;
begin
  EnsureValid;
  LRc := GBindInt64(FStmt, AIndex, AValue);
  if LRc <> CORO_SQLITE_OK then
    raise ECoroSqliteError.Create(FOwner.FormatLastError(LRc));
end;

procedure TCoroSqliteStmt.BindDouble(AIndex: Integer; AValue: Double);
var
  LRc: Integer;
begin
  EnsureValid;
  if not Assigned(GBindDouble) then
    raise ECoroSqliteError.Create('sqlite3_bind_double is unavailable');
  LRc := GBindDouble(FStmt, AIndex, AValue);
  if LRc <> CORO_SQLITE_OK then
    raise ECoroSqliteError.Create(FOwner.FormatLastError(LRc));
end;

procedure TCoroSqliteStmt.BindText(AIndex: Integer; const AValue: string);
var
  LBytes: TBytes;
  LRc: Integer;
begin
  EnsureValid;
  LBytes := ToUtf8Bytes(AValue);
  if Length(LBytes) > 0 then
    LRc := GBindText(FStmt, AIndex, PAnsiChar(@LBytes[0]), Length(LBytes), SQLITE_TRANSIENT)
  else
    LRc := GBindText(FStmt, AIndex, PAnsiChar(AnsiString('')), 0, SQLITE_TRANSIENT);
  if LRc <> CORO_SQLITE_OK then
    raise ECoroSqliteError.Create(FOwner.FormatLastError(LRc));
end;

procedure TCoroSqliteStmt.BindNull(AIndex: Integer);
var
  LRc: Integer;
begin
  EnsureValid;
  LRc := GBindNull(FStmt, AIndex);
  if LRc <> CORO_SQLITE_OK then
    raise ECoroSqliteError.Create(FOwner.FormatLastError(LRc));
end;

procedure TCoroSqliteStmt.BindBlobRaw(AIndex: Integer; AData: Pointer; ALength: Integer);
var
  LRc: Integer;
  LEmpty: Byte;
begin
  EnsureValid;
  if not Assigned(GBindBlob) then
    raise ECoroSqliteError.Create('sqlite3_bind_blob is unavailable');
  if (AData = nil) or (ALength <= 0) then
  begin
    LEmpty := 0;
    LRc := GBindBlob(FStmt, AIndex, @LEmpty, 0, SQLITE_TRANSIENT);
  end
  else
    LRc := GBindBlob(FStmt, AIndex, AData, ALength, SQLITE_TRANSIENT);
  if LRc <> CORO_SQLITE_OK then
    raise ECoroSqliteError.Create(FOwner.FormatLastError(LRc));
end;

procedure TCoroSqliteStmt.BindBlob(AIndex: Integer; const AValue: TBytes);
begin
  if Length(AValue) > 0 then
    BindBlobRaw(AIndex, @AValue[0], Length(AValue))
  else
    BindBlobRaw(AIndex, nil, 0);
end;

function TCoroSqliteStmt.ParamIndex(const AName: string): Integer;
var
  LNameBytes: TBytes;
  LTrimmed: string;
begin
  EnsureValid;
  if not Assigned(GBindParameterIndex) then
    raise ECoroSqliteError.Create('sqlite3_bind_parameter_index is unavailable');
  LTrimmed := Trim(AName);
  if LTrimmed = '' then
    raise ECoroSqliteError.Create('SQLite parameter name is empty');
  if (LTrimmed[1] <> ':') and (LTrimmed[1] <> '@') and (LTrimmed[1] <> '$') then
    LTrimmed := ':' + LTrimmed;
  LNameBytes := ToUtf8Bytes(LTrimmed);
  SetLength(LNameBytes, Length(LNameBytes) + 1);
  LNameBytes[High(LNameBytes)] := 0;
  Result := GBindParameterIndex(FStmt, PAnsiChar(@LNameBytes[0]));
  if Result <= 0 then
    raise ECoroSqliteError.Create('SQLite parameter not found: ' + LTrimmed);
end;

procedure TCoroSqliteStmt.BindInt64ByName(const AName: string; AValue: Int64);
begin
  BindInt64(ParamIndex(AName), AValue);
end;

procedure TCoroSqliteStmt.BindDoubleByName(const AName: string; AValue: Double);
begin
  BindDouble(ParamIndex(AName), AValue);
end;

procedure TCoroSqliteStmt.BindTextByName(const AName: string; const AValue: string);
begin
  BindText(ParamIndex(AName), AValue);
end;

procedure TCoroSqliteStmt.BindBlobByName(const AName: string; const AValue: TBytes);
begin
  BindBlob(ParamIndex(AName), AValue);
end;

procedure TCoroSqliteStmt.BindNullByName(const AName: string);
begin
  BindNull(ParamIndex(AName));
end;

function TCoroSqliteStmt.StepRaw: Integer;
begin
  EnsureValid;
  Result := GStep(FStmt);
end;

procedure TCoroSqliteStmt.ExecStep;
var
  LRc: Integer;
begin
  LRc := StepRaw;
  if LRc <> CORO_SQLITE_DONE then
    raise ECoroSqliteError.Create(FOwner.FormatLastError(LRc));
end;

function TCoroSqliteStmt.StepRow: Boolean;
var
  LRc: Integer;
begin
  LRc := StepRaw;
  if LRc = CORO_SQLITE_ROW then
    Result := True
  else if LRc = CORO_SQLITE_DONE then
    Result := False
  else
    raise ECoroSqliteError.Create(FOwner.FormatLastError(LRc));
end;

function TCoroSqliteStmt.ColumnIsNull(ACol: Integer): Boolean;
begin
  EnsureValid;
  Result := (GColumnType(FStmt, ACol) = CORO_SQLITE_NULL);
end;

function TCoroSqliteStmt.ColumnInt64(ACol: Integer): Int64;
begin
  EnsureValid;
  Result := GColumnInt64(FStmt, ACol);
end;

function TCoroSqliteStmt.ColumnDouble(ACol: Integer): Double;
begin
  EnsureValid;
  if Assigned(GColumnDouble) then
    Result := GColumnDouble(FStmt, ACol)
  else
    Result := 0;
end;

function TCoroSqliteStmt.ColumnText(ACol: Integer): string;
var
  LPtr: PAnsiChar;
  LLen: Integer;
begin
  EnsureValid;
  LPtr := GColumnText(FStmt, ACol);
  LLen := GColumnBytes(FStmt, ACol);
  Result := FromUtf8Ptr(LPtr, LLen);
end;

function TCoroSqliteStmt.ColumnBlob(ACol: Integer): TBytes;
var
  LPtr: Pointer;
  LLen: Integer;
begin
  EnsureValid;
  Result := nil;
  if GColumnType(FStmt, ACol) = CORO_SQLITE_NULL then
    Exit;
  if not Assigned(GColumnBlob) then
    raise ECoroSqliteError.Create('sqlite3_column_blob is unavailable');
  LPtr := GColumnBlob(FStmt, ACol);
  LLen := GColumnBytes(FStmt, ACol);
  if (LPtr = nil) or (LLen <= 0) then
    Exit;
  SetLength(Result, LLen);
  Move(LPtr^, Result[0], LLen);
end;

{ TCoroSqliteConn }

constructor TCoroSqliteConn.Create;
begin
  inherited Create;
  FHandle := nil;
  FOpen := False;
end;

destructor TCoroSqliteConn.Destroy;
begin
  Close;
  inherited Destroy;
end;

procedure TCoroSqliteConn.EnsureOpen;
begin
  if (not FOpen) or (FHandle = nil) then
    raise ECoroSqliteError.Create('SQLite connection is closed');
end;

function TCoroSqliteConn.FormatLastError(ACode: Integer): string;
var
  LPtr: PAnsiChar;
begin
  if (FHandle <> nil) and Assigned(GErrMsg) then
  begin
    LPtr := GErrMsg(FHandle);
    if LPtr <> nil then
    begin
      Result := Format('SQLite error %d: %s', [ACode, string(AnsiString(LPtr))]);
      Exit;
    end;
  end;
  Result := Format('SQLite error %d', [ACode]);
end;

procedure TCoroSqliteConn.Open(const ADbPath, ALibraryPath: string;
  ABusyTimeoutMs: Integer; ASingleThreadOwned: Boolean; AReadOnly: Boolean);
var
  LFlags: Integer;
  LPathBytes: TBytes;
  LRc: Integer;
  LMsg: string;
begin
  Close;
  EnsureSqliteLibrary(ALibraryPath);

  if AReadOnly then
    LFlags := CORO_SQLITE_OPEN_READONLY
  else
    LFlags := CORO_SQLITE_OPEN_READWRITE or CORO_SQLITE_OPEN_CREATE;
  if ASingleThreadOwned then
    LFlags := LFlags or CORO_SQLITE_OPEN_NOMUTEX;

  LPathBytes := ToUtf8Bytes(ADbPath);
  SetLength(LPathBytes, Length(LPathBytes) + 1);
  LPathBytes[High(LPathBytes)] := 0;

  LRc := GOpenV2(PAnsiChar(@LPathBytes[0]), FHandle, LFlags, nil);
  if LRc <> CORO_SQLITE_OK then
  begin
    LMsg := FormatLastError(LRc);
    if FHandle <> nil then
    begin
      GClose(FHandle);
      FHandle := nil;
    end;
    raise ECoroSqliteError.Create(LMsg);
  end;
  FOpen := True;
  if (ABusyTimeoutMs > 0) and Assigned(GBusyTimeout) then
    GBusyTimeout(FHandle, ABusyTimeoutMs);
end;

procedure TCoroSqliteConn.Close;
begin
  if FHandle <> nil then
  begin
    if Assigned(GClose) then
      GClose(FHandle);
    FHandle := nil;
  end;
  FOpen := False;
end;

function TCoroSqliteConn.Prepare(const ASql: string): TCoroSqliteStmt;
var
  LSqlBytes: TBytes;
  LStmt: Pointer;
  LTail: PAnsiChar;
  LRc: Integer;
begin
  EnsureOpen;
  LSqlBytes := ToUtf8Bytes(ASql);
  SetLength(LSqlBytes, Length(LSqlBytes) + 1);
  LSqlBytes[High(LSqlBytes)] := 0;
  LStmt := nil;
  LTail := nil;
  LRc := GPrepareV2(FHandle, PAnsiChar(@LSqlBytes[0]), Length(LSqlBytes), LStmt, LTail);
  if (LRc <> CORO_SQLITE_OK) or (LStmt = nil) then
    raise ECoroSqliteError.Create(FormatLastError(LRc));
  Result := TCoroSqliteStmt.Create(Self, LStmt);
end;

procedure TCoroSqliteConn.Exec(const ASql: string);
var
  LSqlBytes: TBytes;
  LCursor, LTail: PAnsiChar;
  LRemaining: Integer;
  LStmt: Pointer;
  LRc: Integer;
begin
  EnsureOpen;
  LSqlBytes := ToUtf8Bytes(ASql);
  SetLength(LSqlBytes, Length(LSqlBytes) + 1);
  LSqlBytes[High(LSqlBytes)] := 0;
  LCursor := PAnsiChar(@LSqlBytes[0]);
  LRemaining := Length(LSqlBytes);
  while LRemaining > 1 do
  begin
    LStmt := nil;
    LTail := nil;
    LRc := GPrepareV2(FHandle, LCursor, LRemaining, LStmt, LTail);
    if LRc <> CORO_SQLITE_OK then
      raise ECoroSqliteError.Create(FormatLastError(LRc));
    if LStmt <> nil then
    begin
      try
        repeat
          LRc := GStep(LStmt);
        until LRc <> CORO_SQLITE_ROW;
        if LRc <> CORO_SQLITE_DONE then
          raise ECoroSqliteError.Create(FormatLastError(LRc));
      finally
        GFinalize(LStmt);
      end;
    end;
    if (LTail = nil) or (LTail <= LCursor) then
      Break;
    {$IFDEF FPC}
    Dec(LRemaining, LTail - LCursor);
    {$ELSE}
    Dec(LRemaining, NativeInt(LTail) - NativeInt(LCursor));
    {$ENDIF}
    LCursor := LTail;
  end;
end;

procedure TCoroSqliteConn.BeginTransaction;
begin
  Exec('BEGIN;');
end;

procedure TCoroSqliteConn.Commit;
begin
  Exec('COMMIT;');
end;

procedure TCoroSqliteConn.Rollback;
begin
  Exec('ROLLBACK;');
end;

function TCoroSqliteConn.Changes: Integer;
begin
  if (FHandle <> nil) and Assigned(GChanges) then
    Result := GChanges(FHandle)
  else
    Result := 0;
end;

function TCoroSqliteConn.LastError: string;
begin
  Result := FormatLastError(0);
end;

{ TCoroSqlitePool }

constructor TCoroSqlitePool.Create(const ADbPath, ALibraryPath: string;
  AMaxSize, ABusyTimeoutMs: Integer; AReadOnly: Boolean);
begin
  inherited Create;
  FLock := SyncObjs.TCriticalSection.Create;
  FDbPath := ADbPath;
  FLibraryPath := ALibraryPath;
  FBusyTimeoutMs := ABusyTimeoutMs;
  FReadOnly := AReadOnly;
  if AMaxSize < 1 then
    FMaxSize := 1
  else
    FMaxSize := AMaxSize;
  FTotal := 0;
  FClosed := False;
end;

destructor TCoroSqlitePool.Destroy;
begin
  Shutdown;
  FLock.Free;
  inherited Destroy;
end;

function TCoroSqlitePool.Acquire: TCoroSqliteConn;
var
  LLen: Integer;
begin
  Result := nil;
  FLock.Enter;
  try
    if FClosed then
      raise ECoroSqliteError.Create('SQLite pool is closed');
    LLen := Length(FIdle);
    if LLen > 0 then
    begin
      Result := FIdle[LLen - 1];
      SetLength(FIdle, LLen - 1);
      Exit;
    end;
    if FTotal >= FMaxSize then
      raise ECoroSqliteError.Create('SQLite pool exhausted');
    Inc(FTotal);
  finally
    FLock.Leave;
  end;

  Result := TCoroSqliteConn.Create;
  try
    Result.Open(FDbPath, FLibraryPath, FBusyTimeoutMs, True, FReadOnly);
  except
    FreeAndNil(Result);
    FLock.Enter;
    try
      Dec(FTotal);
    finally
      FLock.Leave;
    end;
    raise;
  end;
end;

procedure TCoroSqlitePool.Release(var AConn: TCoroSqliteConn);
var
  LFreeNow: Boolean;
begin
  if AConn = nil then
    Exit;
  LFreeNow := False;
  FLock.Enter;
  try
    if FClosed or (not AConn.IsOpen) then
    begin
      Dec(FTotal);
      LFreeNow := True;
    end
    else
    begin
      SetLength(FIdle, Length(FIdle) + 1);
      FIdle[High(FIdle)] := AConn;
    end;
  finally
    FLock.Leave;
  end;
  if LFreeNow then
    AConn.Free;
  AConn := nil;
end;

procedure TCoroSqlitePool.Shutdown;
var
  LToFree: array of TCoroSqliteConn;
  I: Integer;
begin
  FLock.Enter;
  try
    FClosed := True;
    LToFree := nil;
    SetLength(LToFree, Length(FIdle));
    for I := 0 to High(FIdle) do
      LToFree[I] := FIdle[I];
    FIdle := nil;
    Dec(FTotal, Length(LToFree));
  finally
    FLock.Leave;
  end;
  for I := 0 to High(LToFree) do
    LToFree[I].Free;
end;

initialization
  GLibLock := SyncObjs.TCriticalSection.Create;
  GLibHandle := INVALID_LIB_HANDLE;

finalization
  // Leave the SQLite library loaded only if unsafe; release handle cleanly on teardown.
  UnloadLib(GLibHandle);
  GLibLock.Free;
  GLibLock := nil;

end.
