unit Test.Coro.CrossSocket;

interface

/// <summary>Runs Delphi-only CrossSocket loopback integration acceptance tests.</summary>
procedure RunCrossSocketTests;

implementation

uses
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  Net.CrossSocket.Base,
  Net.CrossSocket,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Scheduler,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Request,
  Test.Coro.Runner;

type
  TCsWaitFrame = record
    Scheduler: TCoroScheduler;
    Step: Integer;
    WakeCount: Integer;
    LastWaitResult: TCoroWaitResult;
    Token: TCoroWaitToken;
  end;
  PCsWaitFrame = ^TCsWaitFrame;

  TEchoBridge = class
  private
    FServer: ICrossSocket;
    FClient: ICrossSocket;
    FEndpoint: TCoroPostEndpoint;
    FFuture: TCoroFuture;
    FToken: TCoroWaitToken;
    FReceivedText: string;
    FCallbackThreadId: TThreadID;
    procedure OnServerReceived(const Sender: TObject; const AConnection: ICrossConnection;
      const ABuf: Pointer; const ALen: Integer);
    procedure OnClientReceived(const Sender: TObject; const AConnection: ICrossConnection;
      const ABuf: Pointer; const ALen: Integer);
  public
    constructor Create(AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture;
      const AToken: TCoroWaitToken);
    destructor Destroy; override;
    property Server: ICrossSocket read FServer;
    property Client: ICrossSocket read FClient;
    property ReceivedText: string read FReceivedText;
    property CallbackThreadId: TThreadID read FCallbackThreadId;
  end;

function CsWaitResume(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PCsWaitFrame;
begin
  LFrame := PCsWaitFrame(AFrame);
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

{ TEchoBridge }

constructor TEchoBridge.Create(AEndpoint: TCoroPostEndpoint; AFuture: TCoroFuture;
  const AToken: TCoroWaitToken);
begin
  inherited Create;
  FEndpoint := AEndpoint;
  FEndpoint.AddRef;
  FFuture := AFuture;
  FFuture.AddRef;
  FToken := AToken;
  FServer := TCrossSocket.Create(1);
  FServer.OnReceived := OnServerReceived;
  FClient := TCrossSocket.Create(1);
  FClient.OnReceived := OnClientReceived;
end;

destructor TEchoBridge.Destroy;
begin
  FClient.CloseAll;
  FServer.CloseAll;
  FClient.StopLoop;
  FServer.StopLoop;
  FClient := nil;
  FServer := nil;
  FFuture.Release;
  FEndpoint.Release;
  inherited Destroy;
end;

procedure TEchoBridge.OnServerReceived(const Sender: TObject;
  const AConnection: ICrossConnection; const ABuf: Pointer; const ALen: Integer);
var
  LCopy: TBytes;
begin
  if (ABuf = nil) or (ALen <= 0) then
    Exit;
  // Copy buffer before returning from the CrossSocket receive callback.
  SetLength(LCopy, ALen);
  Move(ABuf^, LCopy[0], ALen);
  AConnection.SendBytes(LCopy);
end;

procedure TEchoBridge.OnClientReceived(const Sender: TObject;
  const AConnection: ICrossConnection; const ABuf: Pointer; const ALen: Integer);
var
  LCopy: TBytes;
begin
  if (ABuf = nil) or (ALen <= 0) then
    Exit;
  FCallbackThreadId := TThread.CurrentThread.ThreadID;
  SetLength(LCopy, ALen);
  Move(ABuf^, LCopy[0], ALen);
  FReceivedText := TEncoding.UTF8.GetString(LCopy);
  // Post completion only; never invoke Resume inside a CrossSocket callback.
  FFuture.TrySetSucceeded;
  FEndpoint.PostWake(FToken, wrCompleted);
end;

procedure CrossSocket_LoopbackEcho_PostsOffOwnerThread;
var
  LSched: TCoroScheduler;
  LEndpoint: TCoroPostEndpoint;
  LFrame: TCsWaitFrame;
  LFuture: TCoroFuture;
  LBridge: TEchoBridge;
  LListenEvent, LConnEvent: TEvent;
  LPort: Word;
  LListenOk, LConnOk: Boolean;
  LPayload: TBytes;
  LOwnerTid: TThreadID;
  LSpin: Integer;
begin
  LOwnerTid := TThread.CurrentThread.ThreadID;
  LSched := TCoroScheduler.Create;
  LEndpoint := TCoroPostEndpoint.Create(LSched);
  LFuture := TCoroFuture.Create;
  LListenEvent := TEvent.Create(nil, True, False, '');
  LConnEvent := TEvent.Create(nil, True, False, '');
  LPort := 0;
  LListenOk := False;
  LConnOk := False;
  try
    FillChar(LFrame, SizeOf(LFrame), 0);
    LFrame.Scheduler := LSched;
    LSched.Spawn(@LFrame, CsWaitResume, nil);
    LSched.Poll(10, 0);

    LBridge := TEchoBridge.Create(LEndpoint, LFuture, LFrame.Token);
    try
      LBridge.Server.Listen('127.0.0.1', 0,
        procedure(const AListen: ICrossListen; const ASuccess: Boolean)
        begin
          LListenOk := ASuccess;
          if ASuccess and (AListen <> nil) then
            LPort := AListen.LocalPort;
          LListenEvent.SetEvent;
        end);
      Check(LListenEvent.WaitFor(5000) = wrSignaled, 'CrossSocket Listen timed out');
      Check(LListenOk and (LPort > 0), 'CrossSocket Listen failed');

      LPayload := TEncoding.UTF8.GetBytes('PING_CORO');
      LBridge.Client.Connect('127.0.0.1', LPort,
        procedure(const AConnection: ICrossConnection; const ASuccess: Boolean)
        begin
          LConnOk := ASuccess;
          if ASuccess and (AConnection <> nil) then
            AConnection.SendBytes(LPayload);
          LConnEvent.SetEvent;
        end);
      Check(LConnEvent.WaitFor(5000) = wrSignaled, 'CrossSocket Connect timed out');
      Check(LConnOk, 'CrossSocket Connect failed');

      LSpin := 0;
      while (LFrame.WakeCount = 0) and (LSpin < 5000) do
      begin
        LSched.Poll(10, 0);
        if LFrame.WakeCount = 0 then
        begin
          Sleep(1);
          Inc(LSpin);
        end;
      end;

      Check(LFrame.WakeCount = 1, 'CrossSocket echo must wake coroutine once');
      Check(LFuture.Status = fsSucceeded, 'CrossSocket echo future must succeed');
      Check(LBridge.ReceivedText = 'PING_CORO',
        'Unexpected CrossSocket echo payload: ' + LBridge.ReceivedText);
      Check(LBridge.CallbackThreadId <> LOwnerTid,
        'CrossSocket receive callback must post off the owner thread');
    finally
      LBridge.Free;
    end;
  finally
    LConnEvent.Free;
    LListenEvent.Free;
    LFuture.Release;
    LEndpoint.Detach;
    LEndpoint.Release;
    LSched.Free;
  end;
end;

procedure RunCrossSocketTests;
begin
  RunTest('CrossSocket_LoopbackEcho_PostsOffOwnerThread',
    CrossSocket_LoopbackEcho_PostsOffOwnerThread);
end;

end.
