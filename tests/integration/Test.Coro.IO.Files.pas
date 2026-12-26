unit Test.Coro.IO.Files;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

/// <summary>Runs file stream and Windows IOCP integration acceptance tests.</summary>
/// <param name="ATempDir">Writable isolated directory for temporary test files.</param>
procedure RunFileIoTests(const ATempDir: string);

implementation

uses
  SysUtils,
  Classes,
  {$IFDEF MSWINDOWS}
  Windows,
  {$ENDIF}
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Clock,
  MWQ.Coroutine.Pool,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Request,
  Test.Coro.Runner;

const
  BLOCK_SIZE = 4096;
  BLOCK_COUNT = 8;

type
  TFileWaitFrame = record
    Scheduler: TCoroScheduler;
    Step: Integer;
    WakeCount: Integer;
    LastWaitResult: TCoroWaitResult;
    Token: TCoroWaitToken;
  end;
  PFileWaitFrame = ^TFileWaitFrame;

  TStreamReadCtx = record
    FileName: string;
    Offset: Int64;
    DelayMs: Integer;
    Pool: TCoroBlockPool;
    Buffer: PByte;
    BytesRead: Integer;
    Ok: Boolean;
    ErrorMsg: string;
  end;
  PStreamReadCtx = ^TStreamReadCtx;

  TStreamReadThread = class(TThread)
  private
    FCtx: PStreamReadCtx;
    FEndpoint: TCoroPostEndpoint;
    FFuture: TCoroFuture;
    FToken: TCoroWaitToken;
  protected
    procedure Execute; override;
  public
    constructor Create(ACtx: PStreamReadCtx; AEndpoint: TCoroPostEndpoint;
      AFuture: TCoroFuture; const AToken: TCoroWaitToken);
  end;

  {$IFDEF MSWINDOWS}
  PIocpOp = ^TIocpOp;
  TIocpOp = record
    Overlapped: TOverlapped;
    BlockIndex: Integer;
    IsCancelTest: Boolean;
    Pool: TCoroBlockPool;
    Buffer: PByte;
    BytesTransferred: DWORD;
    WinError: DWORD;
    Token: TCoroWaitToken;
    Future: TCoroFuture;
  end;

  TIocpPumpThread = class(TThread)
  private
    FPort: THandle;
    FEndpoint: TCoroPostEndpoint;
    FExpectedCount: Integer;
    FSeenCount: Integer;
  protected
    procedure Execute; override;
  public
    constructor Create(APort: THandle; AEndpoint: TCoroPostEndpoint; AExpectedCount: Integer);
    property SeenCount: Integer read FSeenCount;
  end;
  {$ENDIF}

var
  GTempDir: string;
  GReleaseCount: Integer;

{$IFDEF MSWINDOWS}
{$IFDEF FPC}
function CoroCancelIoEx(hFile: THandle; lpOverlapped: POverlapped): BOOL; stdcall;
  external 'kernel32.dll' name 'CancelIoEx';
{$ELSE}
function CoroCancelIoEx(hFile: THandle; lpOverlapped: POverlapped): BOOL; stdcall;
  external kernel32 name 'CancelIoEx';
{$ENDIF}
{$ENDIF}

procedure CountRelease(APtr: Pointer);
begin
  Inc(GReleaseCount);
end;

function MakeBlockPattern(ABlockIndex, AOffsetInBlock: Integer): Byte;
begin
  Result := Byte((ABlockIndex * 37 + AOffsetInBlock * 13 + 7) and $FF);
end;

function VerifyBlock(ABuf: PByte; ABlockIndex: Integer): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 0 to BLOCK_SIZE - 1 do
  begin
    if ABuf[I] <> MakeBlockPattern(ABlockIndex, I) then
    begin
      Result := False;
      Exit;
    end;
  end;
end;

procedure WritePatternFile(const AFileName: string);
var
  LStream: TFileStream;
  LBuf: array[0..BLOCK_SIZE - 1] of Byte;
  B, I: Integer;
begin
  LStream := TFileStream.Create(AFileName, fmCreate or fmShareDenyNone);
  try
    for B := 0 to BLOCK_COUNT - 1 do
    begin
      for I := 0 to BLOCK_SIZE - 1 do
        LBuf[I] := MakeBlockPattern(B, I);
      LStream.WriteBuffer(LBuf[0], BLOCK_SIZE);
    end;
  finally
    LStream.Free;
  end;
end;

function FileWaitResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PFileWaitFrame;
begin
  LFrame := PFileWaitFrame(AFrame);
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

{ TStreamReadThread }

constructor TStreamReadThread.Create(ACtx: PStreamReadCtx; AEndpoint: TCoroPostEndpoint;
  AFuture: TCoroFuture; const AToken: TCoroWaitToken);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FCtx := ACtx;
  FEndpoint := AEndpoint;
  FEndpoint.AddRef;
  FFuture := AFuture;
  FFuture.AddRef;
  FToken := AToken;
end;

procedure TStreamReadThread.Execute;
var
  LStream: TFileStream;
begin
  try
    try
      if FCtx^.DelayMs > 0 then
        Sleep(FCtx^.DelayMs);
      LStream := TFileStream.Create(FCtx^.FileName, fmOpenRead or fmShareDenyNone);
      try
        LStream.Position := FCtx^.Offset;
        FCtx^.BytesRead := LStream.Read(FCtx^.Buffer^, BLOCK_SIZE);
      finally
        LStream.Free;
      end;
      FCtx^.Ok := True;
      FFuture.TrySetSucceeded(FCtx, nil);
    except
      on E: Exception do
      begin
        FCtx^.Ok := False;
        FCtx^.ErrorMsg := E.Message;
        FFuture.TrySetFailed(CaptureErrorSnapshot(E));
      end;
    end;
    FEndpoint.PostWake(FToken, wrCompleted);
  finally
    FFuture.Release;
    FEndpoint.Release;
  end;
end;

{$IFDEF MSWINDOWS}
{ TIocpPumpThread }

constructor TIocpPumpThread.Create(APort: THandle; AEndpoint: TCoroPostEndpoint;
  AExpectedCount: Integer);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FPort := APort;
  FEndpoint := AEndpoint;
  FEndpoint.AddRef;
  FExpectedCount := AExpectedCount;
  FSeenCount := 0;
end;

procedure TIocpPumpThread.Execute;
var
  LBytes: DWORD;
  {$IFDEF FPC}
  LKey: ULONG_PTR;
  {$ELSE}
  LKey: NativeUInt;
  {$ENDIF}
  LOv: POverlapped;
  LOp: PIocpOp;
  LOk: BOOL;
  LErr: DWORD;
begin
  try
    while FSeenCount < FExpectedCount do
    begin
      LBytes := 0;
      LKey := 0;
      LOv := nil;
      LOk := GetQueuedCompletionStatus(FPort, LBytes, LKey, LOv, 5000);
      if not LOk then
        LErr := GetLastError
      else
        LErr := ERROR_SUCCESS;

      if LOv = nil then
        Break;

      // Post completion only; never invoke Resume on the IOCP worker thread.
      LOp := PIocpOp(LOv);
      LOp^.BytesTransferred := LBytes;
      LOp^.WinError := LErr;
      Inc(FSeenCount);
      if LOk then
        LOp^.Future.TrySetSucceeded(LOp, nil)
      else
        LOp^.Future.TrySetFailed(MakeErrorSnapshot(Integer(LErr), 'EIocp', 'IOCP operation ended with error'));
      FEndpoint.PostWake(LOp^.Token, wrCompleted);
    end;
  finally
    FEndpoint.Release;
  end;
end;
{$ENDIF}

procedure IoFile_WorkerStream_InterleavedOffsetsAndTimer;
var
  LFileName: string;
  LSimClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LPool: TCoroBlockPool;
  LFrameA, LFrameB, LTimerFrame: TFileWaitFrame;
  LCtxA, LCtxB: TStreamReadCtx;
  LFA, LFB: TCoroFuture;
  LTA, LTB: TStreamReadThread;
  LSpin: Integer;
begin
  LFileName := IncludeTrailingPathDelimiter(GTempDir) + 'coro_stream_test.bin';
  WritePatternFile(LFileName);
  try
    LSimClock := TCoroSimulatedClock.Create(0);
    LSched := TCoroScheduler.Create(nil, LSimClock, True);
    LEndpoint := TCoroPostEndpoint.Create(LSched);
    LPool := TCoroBlockPool.Create(BLOCK_SIZE, 4, False);
    try
      FillChar(LFrameA, SizeOf(LFrameA), 0);
      FillChar(LFrameB, SizeOf(LFrameB), 0);
      FillChar(LTimerFrame, SizeOf(LTimerFrame), 0);
      LFrameA.Scheduler := LSched;
      LFrameB.Scheduler := LSched;
      LTimerFrame.Scheduler := LSched;

      LSched.Spawn(@LFrameA, FileWaitResume, nil);
      LSched.Spawn(@LFrameB, FileWaitResume, nil);
      LSched.Spawn(@LTimerFrame, FileWaitResume, nil);
      LSched.Poll(10, 0);
      LSched.AttachWaitTimer(LTimerFrame.Token, 10, tdSimulated);

      FillChar(LCtxA, SizeOf(LCtxA), 0);
      LCtxA.FileName := LFileName;
      LCtxA.Offset := 1 * BLOCK_SIZE;
      LCtxA.DelayMs := 40;
      LCtxA.Pool := LPool;
      LCtxA.Buffer := PByte(LPool.Acquire);

      FillChar(LCtxB, SizeOf(LCtxB), 0);
      LCtxB.FileName := LFileName;
      LCtxB.Offset := 6 * BLOCK_SIZE;
      LCtxB.DelayMs := 15;
      LCtxB.Pool := LPool;
      LCtxB.Buffer := PByte(LPool.Acquire);

      LFA := TCoroFuture.Create;
      LFB := TCoroFuture.Create;
      LTA := TStreamReadThread.Create(@LCtxA, LEndpoint, LFA, LFrameA.Token);
      LTB := TStreamReadThread.Create(@LCtxB, LEndpoint, LFB, LFrameB.Token);
      try
        LTA.Start;
        LTB.Start;

        // Timer coroutine runs on the scheduler before slow file reads complete.
        LSimClock.AdvanceBy(10);
        LSched.Poll(10, 0);
        Check(LTimerFrame.WakeCount = 1, 'Timer coroutine must run while file I/O is blocked');

        LSpin := 0;
        while ((LFrameA.WakeCount = 0) or (LFrameB.WakeCount = 0)) and (LSpin < 5000) do
        begin
          LSched.Poll(10, 0);
          if (LFrameA.WakeCount = 0) or (LFrameB.WakeCount = 0) then
          begin
            Sleep(1);
            Inc(LSpin);
          end;
        end;

        LTA.WaitFor;
        LTB.WaitFor;

        Check((LFrameA.WakeCount = 1) and (LFrameB.WakeCount = 1), 'Both file reads must wake once');
        Check(LCtxA.Ok and (LCtxA.BytesRead = BLOCK_SIZE) and VerifyBlock(LCtxA.Buffer, 1),
          'Stream read A offset/content mismatch');
        Check(LCtxB.Ok and (LCtxB.BytesRead = BLOCK_SIZE) and VerifyBlock(LCtxB.Buffer, 6),
          'Stream read B offset/content mismatch');
      finally
        LTB.Free;
        LTA.Free;
        LFB.Release;
        LFA.Release;
        LPool.Release(LCtxB.Buffer);
        LPool.Release(LCtxA.Buffer);
      end;

      Check(LPool.InUseCount = 0, 'All pooled file buffers must be returned');
    finally
      LPool.Free;
      LEndpoint.Detach;
      LEndpoint.Release;
      LSched.Free;
    end;
  finally
    SysUtils.DeleteFile(LFileName);
  end;
end;

{$IFDEF MSWINDOWS}
procedure IoFile_WindowsIocp_EightConcurrentOffsetReads;
var
  LFileName: string;
  LFileHandle, LPort: THandle;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LBufPool: TCoroBlockPool;
  LFrames: array[0..BLOCK_COUNT - 1] of TFileWaitFrame;
  LOps: array[0..BLOCK_COUNT - 1] of TIocpOp;
  LFutures: array[0..BLOCK_COUNT - 1] of TCoroFuture;
  LPump: TIocpPumpThread;
  I, LDone, LSpin: Integer;
  LBytes: DWORD;
  LErr: DWORD;
begin
  LFileName := IncludeTrailingPathDelimiter(GTempDir) + 'coro_iocp_test.bin';
  WritePatternFile(LFileName);
  LFileHandle := INVALID_HANDLE_VALUE;
  LPort := 0;
  try
    LFileHandle := CreateFile(PChar(LFileName), GENERIC_READ, FILE_SHARE_READ, nil,
      OPEN_EXISTING, FILE_FLAG_OVERLAPPED, 0);
    Check(LFileHandle <> INVALID_HANDLE_VALUE, 'CreateFile overlapped failed');

    LPort := CreateIoCompletionPort(LFileHandle, 0, 1, 1);
    Check(LPort <> 0, 'CreateIoCompletionPort failed');

    LSched := TCoroScheduler.Create;
    LEndpoint := TCoroPostEndpoint.Create(LSched);
    LBufPool := TCoroBlockPool.Create(BLOCK_SIZE, BLOCK_COUNT, False);
    try
      LSched.Reserve(BLOCK_COUNT * 2, BLOCK_COUNT * 2, BLOCK_COUNT * 2, 8);
      for I := 0 to BLOCK_COUNT - 1 do
      begin
        FillChar(LFrames[I], SizeOf(LFrames[I]), 0);
        LFrames[I].Scheduler := LSched;
        LFutures[I] := TCoroFuture.Create;
        LSched.Spawn(@LFrames[I], FileWaitResume, nil);
      end;
      LSched.Poll(BLOCK_COUNT * 2, 0);

      LPump := TIocpPumpThread.Create(LPort, LEndpoint, BLOCK_COUNT);
      try
        LPump.Start;

        for I := 0 to BLOCK_COUNT - 1 do
        begin
          FillChar(LOps[I], SizeOf(LOps[I]), 0);
          LOps[I].BlockIndex := I;
          LOps[I].Pool := LBufPool;
          LOps[I].Buffer := PByte(LBufPool.Acquire);
          LOps[I].Overlapped.Offset := DWORD(I * BLOCK_SIZE);
          LOps[I].Token := LFrames[I].Token;
          LOps[I].Future := LFutures[I];
          LOps[I].Future.AddRef;

          LBytes := 0;
          if not ReadFile(LFileHandle, LOps[I].Buffer^, BLOCK_SIZE, LBytes, @LOps[I].Overlapped) then
          begin
            LErr := GetLastError;
            Check(LErr = ERROR_IO_PENDING,
              Format('ReadFile block %d failed with Win32 error %d', [I, LErr]));
          end;
        end;

        LSpin := 0;
        repeat
          LSched.Poll(BLOCK_COUNT * 2, 0);
          LDone := 0;
          for I := 0 to BLOCK_COUNT - 1 do
            if LFrames[I].WakeCount = 1 then
              Inc(LDone);
          if LDone < BLOCK_COUNT then
          begin
            Sleep(1);
            Inc(LSpin);
          end;
        until (LDone = BLOCK_COUNT) or (LSpin > 5000);

        LPump.WaitFor;
        Check(LDone = BLOCK_COUNT, Format('Expected %d IOCP completions, got %d', [BLOCK_COUNT, LDone]));
        Check(LPump.SeenCount = BLOCK_COUNT, 'IOCP pump must observe all 8 completions');

        for I := 0 to BLOCK_COUNT - 1 do
        begin
          Check(LFutures[I].Status = fsSucceeded, Format('Block %d future must succeed', [I]));
          Check(LOps[I].BytesTransferred = BLOCK_SIZE, Format('Block %d byte count mismatch', [I]));
          Check(VerifyBlock(LOps[I].Buffer, I), Format('Block %d content mismatch', [I]));
        end;
      finally
        LPump.Free;
        for I := 0 to BLOCK_COUNT - 1 do
        begin
          if LOps[I].Buffer <> nil then
            LBufPool.Release(LOps[I].Buffer);
          if LOps[I].Future <> nil then
            LOps[I].Future.Release;
          LFutures[I].Release;
        end;
      end;

      Check(LBufPool.InUseCount = 0, 'All IOCP buffers must return to pool');
      Check(LBufPool.SlabCount = 1, 'IOCP buffer pool must stay on 1 pre-allocated slab');
    finally
      LBufPool.Free;
      LEndpoint.Detach;
      LEndpoint.Release;
      LSched.Free;
    end;
  finally
    if LPort <> 0 then
      CloseHandle(LPort);
    if LFileHandle <> INVALID_HANDLE_VALUE then
      CloseHandle(LFileHandle);
    SysUtils.DeleteFile(LFileName);
  end;
end;

procedure IoFile_WindowsPipe_CancelIoExAfterTimeout;
var
  LPipeName: string;
  LServerPipe, LClientPipe, LPort: THandle;
  LClock: TCoroSimulatedClock;
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LTable: TCoroRequestTable;
  LFrame: TFileWaitFrame;
  LOp: TIocpOp;
  LFuture: TCoroFuture;
  LPump: TIocpPumpThread;
  LBuf: array[0..63] of Byte;
  LBytes, LErr: DWORD;
  LReqId: TCoroRequestId;
  LEpoch: Cardinal;
  LSpin: Integer;
begin
  GReleaseCount := 0;
  LPipeName := '\\.\pipe\mwq_coro_cancel_' + IntToStr(GetCurrentProcessId) + '_' +
    IntToStr(GetTickCount);
  LServerPipe := INVALID_HANDLE_VALUE;
  LClientPipe := INVALID_HANDLE_VALUE;
  LPort := 0;
  try
    LServerPipe := CreateNamedPipe(PChar(LPipeName),
      PIPE_ACCESS_INBOUND or FILE_FLAG_OVERLAPPED,
      PIPE_TYPE_BYTE or PIPE_READMODE_BYTE or PIPE_WAIT,
      1, 4096, 4096, 0, nil);
    Check(LServerPipe <> INVALID_HANDLE_VALUE, 'CreateNamedPipe failed');

    LClientPipe := CreateFile(PChar(LPipeName), GENERIC_WRITE, 0, nil, OPEN_EXISTING, 0, 0);
    Check(LClientPipe <> INVALID_HANDLE_VALUE, 'CreateFile pipe client failed');

    LPort := CreateIoCompletionPort(LServerPipe, 0, 2, 1);
    Check(LPort <> 0, 'CreateIoCompletionPort for pipe failed');

    LClock := TCoroSimulatedClock.Create(0);
    LSched := TCoroScheduler.Create(LClock, nil, True);
    LEndpoint := TCoroPostEndpoint.Create(LSched);
    LTable := TCoroRequestTable.Create(4);
    try
      FillChar(LFrame, SizeOf(LFrame), 0);
      LFrame.Scheduler := LSched;
      LSched.Spawn(@LFrame, FileWaitResume, nil);
      LSched.Poll(10, 0);
      LSched.AttachWaitTimer(LFrame.Token, 20, tdRealTime);

      LFuture := TCoroFuture.Create;
      LEpoch := LTable.CurrentEpoch;
      LReqId := LTable.RegisterRequest(LFrame.Token, LFuture, @LBuf[0], CountRelease);

      FillChar(LOp, SizeOf(LOp), 0);
      LOp.IsCancelTest := True;
      LOp.Buffer := @LBuf[0];
      LOp.Token := LFrame.Token;
      LOp.Future := LFuture;
      LOp.Future.AddRef;

      LPump := TIocpPumpThread.Create(LPort, LEndpoint, 1);
      try
        LPump.Start;

        LBytes := 0;
        if not ReadFile(LServerPipe, LBuf[0], SizeOf(LBuf), LBytes, @LOp.Overlapped) then
        begin
          LErr := GetLastError;
          Check(LErr = ERROR_IO_PENDING, Format('Expected ERROR_IO_PENDING, got %d', [LErr]));
        end;

        // Wait times out before cancelling the pending OS overlapped read.
        LClock.SetTimeMs(20);
        LSched.Poll(10, 0);
        Check(LFrame.WakeCount = 1, 'Coroutine must time out once');
        Check(LFrame.LastWaitResult = wrTimeout, 'Wait result must be wrTimeout');
        Check(GReleaseCount = 0, 'Pipe buffer must stay alive until IOCP confirms abort');

        CoroCancelIoEx(LServerPipe, @LOp.Overlapped);
        LPump.WaitFor;

        Check(LPump.SeenCount = 1, 'IOCP must report the cancelled read');
        Check(LOp.WinError = ERROR_OPERATION_ABORTED,
          Format('Expected ERROR_OPERATION_ABORTED, got %d', [LOp.WinError]));

        LTable.CancelRequest(LReqId);
        Check(GReleaseCount = 1, 'Buffer must release exactly once after IOCP completion');
        Check(LTable.InFlightCount = 0, 'No in-flight requests should remain');

        // Confirm late IOCP wake does not resume frame a second time.
        LSpin := 0;
        while LSpin < 5 do
        begin
          LSched.Poll(10, 0);
          Inc(LSpin);
        end;
        Check(LFrame.WakeCount = 1, 'Cancelled pipe completion must not wake frame again');
      finally
        LPump.Free;
        LOp.Future.Release;
        LFuture.Release;
      end;
      // Touch LEpoch to avoid unused variable warning on strict compilers.
      Check(LEpoch > 0, 'Epoch must be nonzero');
    finally
      LTable.Free;
      LEndpoint.Detach;
      LEndpoint.Release;
      LSched.Free;
    end;
  finally
    if LPort <> 0 then
      CloseHandle(LPort);
    if LClientPipe <> INVALID_HANDLE_VALUE then
      CloseHandle(LClientPipe);
    if LServerPipe <> INVALID_HANDLE_VALUE then
      CloseHandle(LServerPipe);
  end;
end;
{$ENDIF}

procedure RunFileIoTests(const ATempDir: string);
begin
  GTempDir := ATempDir;
  ForceDirectories(GTempDir);
  RunTest('IoFile_WorkerStream_InterleavedOffsetsAndTimer',
    IoFile_WorkerStream_InterleavedOffsetsAndTimer);
  {$IFDEF MSWINDOWS}
  RunTest('IoFile_WindowsIocp_EightConcurrentOffsetReads',
    IoFile_WindowsIocp_EightConcurrentOffsetReads);
  RunTest('IoFile_WindowsPipe_CancelIoExAfterTimeout',
    IoFile_WindowsPipe_CancelIoExAfterTimeout);
  {$ENDIF}
end;

end.
