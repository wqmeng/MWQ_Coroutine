unit MWQ.Coroutine.IOCP;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

{$IFDEF MSWINDOWS}
uses
  SysUtils,
  Classes,
  SyncObjs,
  Windows,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Pool,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Request;

type
  PCoroIocpOp = ^TCoroIocpOp;
  /// <summary>Pooled overlapped I/O request context kept alive until kernel completion.</summary>
  TCoroIocpOp = record
    Overlapped: TOverlapped;
    Handle: THandle;
    Buffer: PByte;
    Length: DWORD;
    BytesTransferred: DWORD;
    ErrorCode: DWORD;
    Completed: Integer;
    Endpoint: TCoroPostEndpoint;
    Token: TCoroWaitToken;
    Future: TCoroFuture;
    Tag: NativeUInt;
    DoneEvent: SyncObjs.TEvent;
  end;

  /// <summary>Windows IOCP completion engine driving non-blocking overlapped file/pipe I/O.</summary>
  /// <remarks>One lightweight reaper thread batches completions via GetQueuedCompletionStatusEx and posts wakes to TCoroPostEndpoint without reentering Poll.</remarks>
  TCoroIocpEngine = class
  private
    FPort: THandle;
    FReaper: TThread;
    FLock: SyncObjs.TCriticalSection;
    FOpPool: TCoroBlockPool;
    FStopped: Integer;
    FInFlight: Integer;
    FCompletedCount: Integer;
    FEmptyEvent: SyncObjs.TEvent;
    FSkipHandles: array of THandle;
    FSkipCount: Integer;
    FLastSkipHandle: THandle;
    procedure ReaperLoop;
    procedure CompleteOp(AOp: PCoroIocpOp; ABytes, AError: DWORD);
    function FindSkipHandleIndexLocked(AHandle: THandle): Integer;
    function CanTrackSkipHandle(AHandle: THandle): Boolean;
    procedure SetSkipHandle(AHandle: THandle; AEnabled: Boolean);
    function AcquireOp(AHandle: THandle; out ASkipOnSuccess: Boolean): PCoroIocpOp;
    procedure ReturnOpInternal(AOp: PCoroIocpOp);
  public
    /// <summary>Creates an IOCP completion port and starts one batching reaper thread.</summary>
    constructor Create(AInitialOps: Integer = 128);
    /// <summary>Stops the reaper thread, waits for in-flight cleanup, and closes the port.</summary>
    destructor Destroy; override;
    /// <summary>Associates an overlapped file or named-pipe handle with this IOCP port.</summary>
    function AssociateHandle(AHandle: THandle): Boolean;
    /// <summary>Submits an overlapped ReadFile at AOffset; returns op handle kept alive until ReleaseOp.</summary>
    /// <remarks>When FILE_SKIP_COMPLETION_PORT_ON_SUCCESS is active on AHandle, synchronous success completes inline without queuing an IOCP packet or reentering Poll.</remarks>
    function SubmitRead(AHandle: THandle; ABuffer: PByte; ALength: DWORD;
      AOffset: Int64; AEndpoint: TCoroPostEndpoint; const AToken: TCoroWaitToken;
      AFuture: TCoroFuture; ADoneEvent: SyncObjs.TEvent = nil;
      ATag: NativeUInt = 0): PCoroIocpOp;
    /// <summary>Submits an overlapped WriteFile at AOffset; returns op handle kept alive until ReleaseOp.</summary>
    function SubmitWrite(AHandle: THandle; ABuffer: PByte; ALength: DWORD;
      AOffset: Int64; AEndpoint: TCoroPostEndpoint; const AToken: TCoroWaitToken;
      AFuture: TCoroFuture; ADoneEvent: SyncObjs.TEvent = nil;
      ATag: NativeUInt = 0): PCoroIocpOp;
    /// <summary>Requests cancellation of an in-flight overlapped op via CancelIoEx.</summary>
    function CancelOp(AOp: PCoroIocpOp): Boolean;
    /// <summary>Returns a completed op record back to the pool. Call only after op Completed=1.</summary>
    procedure ReleaseOp(var AOp: PCoroIocpOp);
    /// <summary>Waits until all submitted operations have posted completion (up to ATimeoutMs).</summary>
    function WaitDrain(ATimeoutMs: Cardinal = 5000): Boolean;
    /// <summary>Stops new submissions and terminates the reaper thread cleanly.</summary>
    procedure Shutdown;
    property Port: THandle read FPort;
    property InFlight: Integer read FInFlight;
    property CompletedCount: Integer read FCompletedCount;
  end;
{$ENDIF}

implementation

{$IFDEF MSWINDOWS}
const
  IOCP_QUIT_KEY = NativeUInt(1);
  IOCP_BATCH_SIZE = 64;
  IOCP_MAX_SKIP_HANDLES = 4096;
  CORO_ERROR_ABANDONED_WAIT_0 = 735;
  FILE_SKIP_COMPLETION_PORT_ON_SUCCESS = $01;

type
  TOverlappedEntry = record
    lpCompletionKey: NativeUInt;
    lpOverlapped: POverlapped;
    Internal: NativeUInt;
    dwNumberOfBytesTransferred: DWORD;
  end;
  POverlappedEntry = ^TOverlappedEntry;

  TGetQueuedCompletionStatusEx = function(CompletionPort: THandle;
    lpCompletionPortEntries: POverlappedEntry; ulCount: DWORD;
    var ulNumEntriesRemoved: DWORD; dwMilliseconds: DWORD;
    fAlertable: BOOL): BOOL; stdcall;

  TSetFileCompletionNotificationModes = function(FileHandle: THandle;
    Flags: Byte): BOOL; stdcall;

  TCoroIocpReaper = class(TThread)
  private
    FEngine: TCoroIocpEngine;
  protected
    procedure Execute; override;
  public
    constructor Create(AEngine: TCoroIocpEngine);
  end;

var
  GGetQueuedEx: TGetQueuedCompletionStatusEx;
  GSetFileCompModes: TSetFileCompletionNotificationModes;
  GGetQueuedExLoaded: Integer;

function CoroCancelIoEx(hFile: THandle; lpOverlapped: POverlapped): BOOL; stdcall;
  external 'kernel32.dll' name 'CancelIoEx';

function AtomicIncInt(var AValue: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedIncrement(AValue);
  {$ELSE}
  Result := TInterlocked.Increment(AValue);
  {$ENDIF}
end;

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

function AtomicExchangeInt(var AValue: Integer; ANewValue: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterlockedExchange(AValue, ANewValue);
  {$ELSE}
  Result := TInterlocked.Exchange(AValue, ANewValue);
  {$ENDIF}
end;

procedure EnsureGetQueuedEx;
var
  LMod: HMODULE;
begin
  if AtomicLoadInt(GGetQueuedExLoaded) <> 0 then
    Exit;
  LMod := GetModuleHandle('kernel32.dll');
  if LMod <> 0 then
  begin
    GGetQueuedEx := TGetQueuedCompletionStatusEx(GetProcAddress(LMod, 'GetQueuedCompletionStatusEx'));
    GSetFileCompModes := TSetFileCompletionNotificationModes(
      GetProcAddress(LMod, 'SetFileCompletionNotificationModes'));
  end;
  AtomicExchangeInt(GGetQueuedExLoaded, 1);
end;

{ TCoroIocpReaper }

constructor TCoroIocpReaper.Create(AEngine: TCoroIocpEngine);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FEngine := AEngine;
end;

procedure TCoroIocpReaper.Execute;
begin
  FEngine.ReaperLoop;
end;

{ TCoroIocpEngine }

constructor TCoroIocpEngine.Create(AInitialOps: Integer);
begin
  inherited Create;
  EnsureGetQueuedEx;
  if AInitialOps < 16 then
    AInitialOps := 16;
  FLock := SyncObjs.TCriticalSection.Create;
  FOpPool := TCoroBlockPool.Create(SizeOf(TCoroIocpOp), AInitialOps, False);
  FEmptyEvent := SyncObjs.TEvent.Create(nil, True, True, '');
  FStopped := 0;
  FInFlight := 0;
  FCompletedCount := 0;
  FSkipCount := 0;
  FLastSkipHandle := 0;
  FPort := CreateIoCompletionPort(INVALID_HANDLE_VALUE, 0, 0, 1);
  if FPort = 0 then
    raise Exception.CreateFmt('CreateIoCompletionPort failed: %d', [GetLastError]);
  FReaper := TCoroIocpReaper.Create(Self);
  FReaper.Start;
end;

destructor TCoroIocpEngine.Destroy;
begin
  Shutdown;
  FOpPool.Free;
  FEmptyEvent.Free;
  FLock.Free;
  inherited Destroy;
end;

function TCoroIocpEngine.FindSkipHandleIndexLocked(AHandle: THandle): Integer;
var
  I: Integer;
begin
  for I := 0 to FSkipCount - 1 do
    if FSkipHandles[I] = AHandle then
      Exit(I);
  Result := -1;
end;

function TCoroIocpEngine.CanTrackSkipHandle(AHandle: THandle): Boolean;
begin
  FLock.Enter;
  try
    Result := (FindSkipHandleIndexLocked(AHandle) >= 0) or
      (FSkipCount < IOCP_MAX_SKIP_HANDLES);
  finally
    FLock.Leave;
  end;
end;

procedure TCoroIocpEngine.SetSkipHandle(AHandle: THandle; AEnabled: Boolean);
var
  LIdx, LNewCap: Integer;
begin
  FLock.Enter;
  try
    LIdx := FindSkipHandleIndexLocked(AHandle);
    if AEnabled then
    begin
      if LIdx < 0 then
      begin
        if FSkipCount >= Length(FSkipHandles) then
        begin
          LNewCap := Length(FSkipHandles) * 2;
          if LNewCap < 16 then
            LNewCap := 16;
          if LNewCap > IOCP_MAX_SKIP_HANDLES then
            LNewCap := IOCP_MAX_SKIP_HANDLES;
          SetLength(FSkipHandles, LNewCap);
        end;
        FSkipHandles[FSkipCount] := AHandle;
        Inc(FSkipCount);
      end;
      FLastSkipHandle := AHandle;
    end
    else if LIdx >= 0 then
    begin
      Dec(FSkipCount);
      FSkipHandles[LIdx] := FSkipHandles[FSkipCount];
      if FLastSkipHandle = AHandle then
        FLastSkipHandle := 0;
    end;
  finally
    FLock.Leave;
  end;
end;

function TCoroIocpEngine.AssociateHandle(AHandle: THandle): Boolean;
begin
  Result := (FPort <> 0) and
    (CreateIoCompletionPort(AHandle, FPort, NativeUInt(AHandle), 0) = FPort);
  if Result and Assigned(GSetFileCompModes) and CanTrackSkipHandle(AHandle) then
    SetSkipHandle(AHandle,
      GSetFileCompModes(AHandle, FILE_SKIP_COMPLETION_PORT_ON_SUCCESS));
end;

function TCoroIocpEngine.AcquireOp(AHandle: THandle; out ASkipOnSuccess: Boolean): PCoroIocpOp;
begin
  FLock.Enter;
  try
    Result := PCoroIocpOp(FOpPool.Acquire);
    if FSkipCount = 0 then
      ASkipOnSuccess := False
    else if AHandle = FLastSkipHandle then
      ASkipOnSuccess := True
    else
    begin
      ASkipOnSuccess := FindSkipHandleIndexLocked(AHandle) >= 0;
      if ASkipOnSuccess then
        FLastSkipHandle := AHandle;
    end;
  finally
    FLock.Leave;
  end;
  FillChar(Result^, SizeOf(TCoroIocpOp), 0);
end;

procedure TCoroIocpEngine.ReturnOpInternal(AOp: PCoroIocpOp);
begin
  if AOp = nil then
    Exit;
  FLock.Enter;
  try
    FOpPool.Release(AOp);
  finally
    FLock.Leave;
  end;
end;

procedure TCoroIocpEngine.CompleteOp(AOp: PCoroIocpOp; ABytes, AError: DWORD);
begin
  if AOp = nil then
    Exit;
  AOp^.BytesTransferred := ABytes;
  AOp^.ErrorCode := AError;
  if AOp^.Future <> nil then
  begin
    if AError = ERROR_SUCCESS then
      AOp^.Future.TrySetSucceeded
    else if AError = ERROR_OPERATION_ABORTED then
      AOp^.Future.TrySetCancelled
    else
      AOp^.Future.TrySetFailed(MakeErrorSnapshot(Integer(AError), 'EIocp',
        Format('IOCP error %d', [AError])));
  end;
  AtomicExchangeInt(AOp^.Completed, 1);
  if AOp^.Endpoint <> nil then
    AOp^.Endpoint.PostWake(AOp^.Token, wrCompleted);
  AtomicIncInt(FCompletedCount);
  if AtomicDecInt(FInFlight) = 0 then
    FEmptyEvent.SetEvent;
  if AOp^.DoneEvent <> nil then
    AOp^.DoneEvent.SetEvent;
end;

procedure TCoroIocpEngine.ReaperLoop;
var
  LEntries: array[0..IOCP_BATCH_SIZE - 1] of TOverlappedEntry;
  LRemoved, I: DWORD;
  LBytes: DWORD;
  LKey: {$IFDEF FPC}PtrUInt{$ELSE}ULONG_PTR{$ENDIF};
  LOvl: POverlapped;
  LOp: PCoroIocpOp;
  LOk: BOOL;
  LErr: DWORD;
begin
  while True do
  begin
    if Assigned(GGetQueuedEx) then
    begin
      LRemoved := 0;
      LOk := GGetQueuedEx(FPort, @LEntries[0], IOCP_BATCH_SIZE, LRemoved, INFINITE, False);
      if not LOk then
      begin
        LErr := GetLastError;
        if (LErr = CORO_ERROR_ABANDONED_WAIT_0) or (AtomicLoadInt(FStopped) <> 0) then
          Break;
        Continue;
      end;
      for I := 0 to LRemoved - 1 do
      begin
        if LEntries[I].lpCompletionKey = IOCP_QUIT_KEY then
          Exit;
        LOvl := LEntries[I].lpOverlapped;
        if LOvl <> nil then
        begin
          LOp := PCoroIocpOp(LOvl);
          LErr := DWORD(LEntries[I].Internal);
          if LErr <> 0 then
          begin
            // Convert NTSTATUS error to Win32 error code when available.
            if (LErr = $C0000120) or (LErr = $C00000B5) then
              LErr := ERROR_OPERATION_ABORTED
            else if LErr = $C0000011 then
              LErr := ERROR_HANDLE_EOF;
          end;
          CompleteOp(LOp, LEntries[I].dwNumberOfBytesTransferred, LErr);
        end;
      end;
    end
    else
    begin
      LBytes := 0;
      LKey := 0;
      LOvl := nil;
      LOk := GetQueuedCompletionStatus(FPort, LBytes, LKey, LOvl, INFINITE);
      if LKey = IOCP_QUIT_KEY then
        Exit;
      if LOvl <> nil then
      begin
        if LOk then
          LErr := ERROR_SUCCESS
        else
          LErr := GetLastError;
        CompleteOp(PCoroIocpOp(LOvl), LBytes, LErr);
      end
      else if (not LOk) and (AtomicLoadInt(FStopped) <> 0) then
        Break;
    end;
  end;
end;

function TCoroIocpEngine.SubmitRead(AHandle: THandle; ABuffer: PByte; ALength: DWORD;
  AOffset: Int64; AEndpoint: TCoroPostEndpoint; const AToken: TCoroWaitToken;
  AFuture: TCoroFuture; ADoneEvent: SyncObjs.TEvent; ATag: NativeUInt): PCoroIocpOp;
var
  LRead: DWORD;
  LErr: DWORD;
  LSkipOnSuccess: Boolean;
begin
  Result := nil;
  if AtomicLoadInt(FStopped) <> 0 then
    Exit;
  Result := AcquireOp(AHandle, LSkipOnSuccess);
  Result^.Handle := AHandle;
  Result^.Buffer := ABuffer;
  Result^.Length := ALength;
  Result^.Overlapped.Offset := DWORD(UInt64(AOffset) and $FFFFFFFF);
  Result^.Overlapped.OffsetHigh := DWORD(UInt64(AOffset) shr 32);
  Result^.Endpoint := AEndpoint;
  Result^.Token := AToken;
  Result^.Future := AFuture;
  Result^.DoneEvent := ADoneEvent;
  Result^.Tag := ATag;

  FEmptyEvent.ResetEvent;
  AtomicIncInt(FInFlight);
  LRead := 0;
  if ReadFile(AHandle, ABuffer^, ALength, LRead, @Result^.Overlapped) then
  begin
    if LSkipOnSuccess then
      CompleteOp(Result, LRead, ERROR_SUCCESS);
  end
  else
  begin
    LErr := GetLastError;
    if LErr <> ERROR_IO_PENDING then
      CompleteOp(Result, 0, LErr);
  end;
end;

function TCoroIocpEngine.SubmitWrite(AHandle: THandle; ABuffer: PByte; ALength: DWORD;
  AOffset: Int64; AEndpoint: TCoroPostEndpoint; const AToken: TCoroWaitToken;
  AFuture: TCoroFuture; ADoneEvent: SyncObjs.TEvent; ATag: NativeUInt): PCoroIocpOp;
var
  LWritten: DWORD;
  LErr: DWORD;
  LSkipOnSuccess: Boolean;
begin
  Result := nil;
  if AtomicLoadInt(FStopped) <> 0 then
    Exit;
  Result := AcquireOp(AHandle, LSkipOnSuccess);
  Result^.Handle := AHandle;
  Result^.Buffer := ABuffer;
  Result^.Length := ALength;
  Result^.Overlapped.Offset := DWORD(UInt64(AOffset) and $FFFFFFFF);
  Result^.Overlapped.OffsetHigh := DWORD(UInt64(AOffset) shr 32);
  Result^.Endpoint := AEndpoint;
  Result^.Token := AToken;
  Result^.Future := AFuture;
  Result^.DoneEvent := ADoneEvent;
  Result^.Tag := ATag;

  FEmptyEvent.ResetEvent;
  AtomicIncInt(FInFlight);
  LWritten := 0;
  if WriteFile(AHandle, ABuffer^, ALength, LWritten, @Result^.Overlapped) then
  begin
    if LSkipOnSuccess then
      CompleteOp(Result, LWritten, ERROR_SUCCESS);
  end
  else
  begin
    LErr := GetLastError;
    if LErr <> ERROR_IO_PENDING then
      CompleteOp(Result, 0, LErr);
  end;
end;

function TCoroIocpEngine.CancelOp(AOp: PCoroIocpOp): Boolean;
begin
  Result := False;
  if (AOp = nil) or (AOp^.Handle = 0) or (AOp^.Handle = INVALID_HANDLE_VALUE) then
    Exit;
  Result := CoroCancelIoEx(AOp^.Handle, @AOp^.Overlapped);
end;

procedure TCoroIocpEngine.ReleaseOp(var AOp: PCoroIocpOp);
begin
  if AOp = nil then
    Exit;
  ReturnOpInternal(AOp);
  AOp := nil;
end;

function TCoroIocpEngine.WaitDrain(ATimeoutMs: Cardinal): Boolean;
begin
  if AtomicLoadInt(FInFlight) = 0 then
    Exit(True);
  Result := (FEmptyEvent.WaitFor(ATimeoutMs) = wrSignaled) and
    (AtomicLoadInt(FInFlight) = 0);
end;

procedure TCoroIocpEngine.Shutdown;
begin
  if AtomicExchangeInt(FStopped, 1) <> 0 then
    Exit;
  WaitDrain(3000);
  if (FPort <> 0) and (FReaper <> nil) then
    PostQueuedCompletionStatus(FPort, 0, IOCP_QUIT_KEY, nil);
  if FReaper <> nil then
  begin
    FReaper.WaitFor;
    FReaper.Free;
    FReaper := nil;
  end;
  if FPort <> 0 then
  begin
    CloseHandle(FPort);
    FPort := 0;
  end;
end;
{$ENDIF}

end.
