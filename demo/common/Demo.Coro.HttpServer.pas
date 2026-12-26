unit Demo.Coro.HttpServer;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

{$IFDEF MSWINDOWS}
uses
  SysUtils,
  Classes,
  Windows,
  WinSock2;

type
  /// <summary>Client connection handler thread spawned by TDemoLoopbackServer.</summary>
  TDemoClientThread = class(TThread)
  private
    FClient: TSocket;
    FStopFlag: PInteger;
    procedure HandleHttpOrWs;
    procedure HandleWebSocketLoop;
  protected
    procedure Execute; override;
  public
    constructor Create(AClient: TSocket; AStopFlag: PInteger);
  end;

  /// <summary>Multi-connection loopback HTTP/1.1 (GET/POST) and RFC 6455 WebSocket echo server.</summary>
  /// <remarks>Binds 127.0.0.1:0 to avoid port collisions and serves concurrent client connections.</remarks>
  TDemoLoopbackServer = class(TThread)
  private
    FListenSock: TSocket;
    FPort: Word;
    FStopFlag: Integer;
    FWorkers: array of TDemoClientThread;
    procedure ReapFinishedWorkers;
  protected
    procedure Execute; override;
  public
    constructor Create;
    destructor Destroy; override;
    procedure StopServer;
    property Port: Word read FPort;
  end;

/// <summary>Sends and verifies an echo round-trip over an RFC 6455 loopback WebSocket.</summary>
function WsLoopbackEcho(APort: Word; AMsgCount: Integer; const APayload: AnsiString;
  out AErrorMsg: string): Boolean;
{$ENDIF}

implementation

{$IFDEF MSWINDOWS}
uses
  {$IFDEF FPC}
  sha1,
  base64
  {$ELSE}
  System.Hash,
  System.NetEncoding
  {$ENDIF}
  ;

const
  WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

function ComputeWsAccept(const AClientKey: string): AnsiString;
{$IFDEF FPC}
var
  LDigest: TSHA1Digest;
  LRaw: AnsiString;
begin
  LDigest := SHA1String(AClientKey + WS_GUID);
  SetLength(LRaw, SizeOf(LDigest));
  Move(LDigest[0], LRaw[1], SizeOf(LDigest));
  Result := AnsiString(EncodeStringBase64(LRaw));
end;
{$ELSE}
var
  LDigest: TBytes;
begin
  LDigest := THashSHA1.GetHashBytes(AClientKey + WS_GUID);
  Result := AnsiString(TNetEncoding.Base64.EncodeBytesToString(LDigest));
end;
{$ENDIF}

function RecvExact(ASock: TSocket; ABuf: PByte; ALen: Integer): Boolean;
var
  LGone, LGot: Integer;
begin
  LGone := 0;
  while LGone < ALen do
  begin
    LGot := recv(ASock, (ABuf + LGone)^, ALen - LGone, 0);
    if LGot <= 0 then
      Exit(False);
    Inc(LGone, LGot);
  end;
  Result := True;
end;

function SendAll(ASock: TSocket; ABuf: PByte; ALen: Integer): Boolean;
var
  LSent, LN: Integer;
begin
  LSent := 0;
  while LSent < ALen do
  begin
    LN := send(ASock, (ABuf + LSent)^, ALen - LSent, 0);
    if LN <= 0 then
      Exit(False);
    Inc(LSent, LN);
  end;
  Result := True;
end;

function ExtractHeaderValue(const AReq, AHeaderName: AnsiString): string;
var
  LPos, LEnd: Integer;
  LKey, LUpperReq, LUpperKey, LSub: AnsiString;
begin
  Result := '';
  LKey := AHeaderName + ':';
  LUpperReq := AnsiString(UpperCase(string(AReq)));
  LUpperKey := AnsiString(UpperCase(string(LKey)));
  LPos := Pos(LUpperKey, LUpperReq);
  if LPos = 0 then
    Exit;
  Inc(LPos, Length(LKey));
  LSub := Copy(AReq, LPos, Length(AReq) - LPos + 1);
  LEnd := Pos(AnsiString(#13#10), LSub);
  if LEnd = 0 then
    Result := Trim(string(LSub))
  else
    Result := Trim(string(Copy(LSub, 1, LEnd - 1)));
end;

function ExtractContentLength(const AReq: AnsiString): Integer;
begin
  Result := StrToIntDef(ExtractHeaderValue(AReq, 'Content-Length'), 0);
end;

{ TDemoClientThread }

constructor TDemoClientThread.Create(AClient: TSocket; AStopFlag: PInteger);
var
  LTimeout: DWORD;
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FClient := AClient;
  FStopFlag := AStopFlag;
  LTimeout := 3000;
  setsockopt(FClient, SOL_SOCKET, SO_RCVTIMEO, PAnsiChar(@LTimeout), SizeOf(LTimeout));
end;

procedure TDemoClientThread.HandleWebSocketLoop;
var
  LHeader: array[0..1] of Byte;
  LLen16: array[0..1] of Byte;
  LMask: array[0..3] of Byte;
  LPayload: array of Byte;
  LOutFrame: array of Byte;
  LOpc, LMasked: Byte;
  LLen: Integer;
  I, LPos: Integer;
begin
  while FStopFlag^ = 0 do
  begin
    if not RecvExact(FClient, @LHeader[0], 2) then
      Break;
    LOpc := LHeader[0] and $0F;
    if LOpc = 8 then
      Break; // Close frame.
    LMasked := LHeader[1] and $80;
    LLen := LHeader[1] and $7F;
    if LLen = 126 then
    begin
      if not RecvExact(FClient, @LLen16[0], 2) then
        Break;
      LLen := (Integer(LLen16[0]) shl 8) or LLen16[1];
    end
    else if LLen > 126 then
      Break;

    if LMasked <> 0 then
      if not RecvExact(FClient, @LMask[0], 4) then
        Break;

    SetLength(LPayload, LLen);
    if (LLen > 0) and (not RecvExact(FClient, @LPayload[0], LLen)) then
      Break;
    if LMasked <> 0 then
      for I := 0 to LLen - 1 do
        LPayload[I] := LPayload[I] xor LMask[I and 3];

    // Echo unmasked text frame back to client.
    if LLen < 126 then
    begin
      SetLength(LOutFrame, 2 + LLen);
      LOutFrame[0] := $81;
      LOutFrame[1] := Byte(LLen);
      LPos := 2;
    end
    else
    begin
      SetLength(LOutFrame, 4 + LLen);
      LOutFrame[0] := $81;
      LOutFrame[1] := 126;
      LOutFrame[2] := Byte((LLen shr 8) and $FF);
      LOutFrame[3] := Byte(LLen and $FF);
      LPos := 4;
    end;
    if LLen > 0 then
      Move(LPayload[0], LOutFrame[LPos], LLen);
    if not SendAll(FClient, @LOutFrame[0], Length(LOutFrame)) then
      Break;
  end;
end;

procedure TDemoClientThread.HandleHttpOrWs;
var
  LBuf: array[0..4095] of AnsiChar;
  LGot, LHeaderEnd, LContentLen, LAlready, LNeed: Integer;
  LReq, LBody, LResp, LWsKey, LAccept: AnsiString;
begin
  LReq := '';
  LHeaderEnd := 0;
  while LHeaderEnd = 0 do
  begin
    LGot := recv(FClient, LBuf[0], SizeOf(LBuf), 0);
    if LGot <= 0 then
      Exit;
    SetString(LBody, PAnsiChar(@LBuf[0]), LGot);
    LReq := LReq + LBody;
    LHeaderEnd := Pos(AnsiString(#13#10#13#10), LReq);
    if Length(LReq) > 65536 then
      Exit;
  end;

  if Pos(AnsiString('Upgrade: websocket'), LReq) > 0 then
  begin
    LWsKey := AnsiString(ExtractHeaderValue(LReq, 'Sec-WebSocket-Key'));
    if LWsKey = '' then
      Exit;
    LAccept := ComputeWsAccept(string(LWsKey));
    LResp := 'HTTP/1.1 101 Switching Protocols'#13#10 +
      'Upgrade: websocket'#13#10 +
      'Connection: Upgrade'#13#10 +
      'Sec-WebSocket-Accept: ' + LAccept + #13#10#13#10;
    if SendAll(FClient, PByte(PAnsiChar(LResp)), Length(LResp)) then
      HandleWebSocketLoop;
    Exit;
  end;

  // Simulated 6 ms network/backend latency to distinguish sequential vs concurrent clients.
  Sleep(6);
  LContentLen := ExtractContentLength(LReq);
  LAlready := Length(LReq) - (LHeaderEnd + 3);
  if LAlready > 0 then
    LBody := Copy(LReq, LHeaderEnd + 4, LAlready)
  else
    LBody := '';
  LNeed := LContentLen - LAlready;
  while LNeed > 0 do
  begin
    if LNeed > SizeOf(LBuf) then
      LGot := recv(FClient, LBuf[0], SizeOf(LBuf), 0)
    else
      LGot := recv(FClient, LBuf[0], LNeed, 0);
    if LGot <= 0 then
      Break;
    LBody := LBody + Copy(AnsiString(LBuf), 1, LGot);
    Dec(LNeed, LGot);
  end;

  if Pos(AnsiString('POST '), LReq) = 1 then
  begin
    LResp := 'HTTP/1.1 200 OK'#13#10 +
      'Content-Type: text/plain'#13#10 +
      'Content-Length: ' + AnsiString(IntToStr(Length(LBody))) + #13#10 +
      'Connection: close'#13#10#13#10 + LBody;
  end
  else
  begin
    LBody := 'DEMO_GET_OK';
    LResp := 'HTTP/1.1 200 OK'#13#10 +
      'Content-Type: text/plain'#13#10 +
      'Content-Length: ' + AnsiString(IntToStr(Length(LBody))) + #13#10 +
      'Connection: close'#13#10#13#10 + LBody;
  end;
  SendAll(FClient, PByte(PAnsiChar(LResp)), Length(LResp));
end;

procedure TDemoClientThread.Execute;
begin
  try
    HandleHttpOrWs;
  finally
    closesocket(FClient);
  end;
end;

{ TDemoLoopbackServer }

constructor TDemoLoopbackServer.Create;
var
  LAddr: TSockAddrIn;
  LLen: Integer;
  LTimeout: DWORD;
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FStopFlag := 0;
  FListenSock := socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  if FListenSock = INVALID_SOCKET then
    raise Exception.Create('Loopback server socket creation failed');

  FillChar(LAddr, SizeOf(LAddr), 0);
  LAddr.sin_family := AF_INET;
  LAddr.sin_addr.S_addr := inet_addr('127.0.0.1');
  LAddr.sin_port := 0;
  if bind(FListenSock, TSockAddr(LAddr), SizeOf(LAddr)) <> 0 then
    raise Exception.Create('Loopback server bind failed');

  LLen := SizeOf(LAddr);
  if getsockname(FListenSock, TSockAddr(LAddr), LLen) <> 0 then
    raise Exception.Create('Loopback server getsockname failed');
  FPort := ntohs(LAddr.sin_port);

  LTimeout := 50;
  setsockopt(FListenSock, SOL_SOCKET, SO_RCVTIMEO, PAnsiChar(@LTimeout), SizeOf(LTimeout));
  if listen(FListenSock, 64) <> 0 then
    raise Exception.Create('Loopback server listen failed');
end;

destructor TDemoLoopbackServer.Destroy;
var
  I: Integer;
begin
  if FListenSock <> INVALID_SOCKET then
  begin
    closesocket(FListenSock);
    FListenSock := INVALID_SOCKET;
  end;
  for I := 0 to Length(FWorkers) - 1 do
  begin
    FWorkers[I].WaitFor;
    FWorkers[I].Free;
  end;
  FWorkers := nil;
  inherited Destroy;
end;

procedure TDemoLoopbackServer.ReapFinishedWorkers;
var
  I, LKeep: Integer;
begin
  LKeep := 0;
  for I := 0 to Length(FWorkers) - 1 do
  begin
    if FWorkers[I].Finished then
    begin
      FWorkers[I].WaitFor;
      FWorkers[I].Free;
    end
    else
    begin
      FWorkers[LKeep] := FWorkers[I];
      Inc(LKeep);
    end;
  end;
  SetLength(FWorkers, LKeep);
end;

procedure TDemoLoopbackServer.StopServer;
var
  LSock: TSocket;
begin
  FStopFlag := 1;
  LSock := FListenSock;
  if LSock <> INVALID_SOCKET then
  begin
    FListenSock := INVALID_SOCKET;
    closesocket(LSock);
  end;
  WaitFor;
end;

procedure TDemoLoopbackServer.Execute;
var
  LSock, LClient: TSocket;
  LWorker: TDemoClientThread;
begin
  while FStopFlag = 0 do
  begin
    ReapFinishedWorkers;
    LSock := FListenSock;
    if LSock = INVALID_SOCKET then
      Break;
    LClient := accept(LSock, nil, nil);
    if LClient = INVALID_SOCKET then
    begin
      if FStopFlag <> 0 then
        Break;
      Sleep(1);
      Continue;
    end;
    LWorker := TDemoClientThread.Create(LClient, @FStopFlag);
    SetLength(FWorkers, Length(FWorkers) + 1);
    FWorkers[High(FWorkers)] := LWorker;
    LWorker.Start;
  end;
end;

function WsLoopbackEcho(APort: Word; AMsgCount: Integer; const APayload: AnsiString;
  out AErrorMsg: string): Boolean;
var
  LSock: TSocket;
  LAddr: TSockAddrIn;
  LReq, LResp, LKey, LExpectedAccept: AnsiString;
  LBuf: array[0..1023] of AnsiChar;
  LGot, I, J, LLen, LPos: Integer;
  LMask: array[0..3] of Byte;
  LFrame, LRecvBuf: array of Byte;
  LHeader: array[0..1] of Byte;
  LLen16: array[0..1] of Byte;
  LTimeout: DWORD;
begin
  Result := False;
  AErrorMsg := '';
  LSock := socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  if LSock = INVALID_SOCKET then
  begin
    AErrorMsg := 'WebSocket client socket failed';
    Exit;
  end;
  try
    LTimeout := 3000;
    setsockopt(LSock, SOL_SOCKET, SO_RCVTIMEO, PAnsiChar(@LTimeout), SizeOf(LTimeout));
    FillChar(LAddr, SizeOf(LAddr), 0);
    LAddr.sin_family := AF_INET;
    LAddr.sin_addr.S_addr := inet_addr('127.0.0.1');
    LAddr.sin_port := htons(APort);
    if connect(LSock, TSockAddr(LAddr), SizeOf(LAddr)) <> 0 then
    begin
      AErrorMsg := 'WebSocket connect failed';
      Exit;
    end;

    LKey := 'dGhlIHNhbXBsZSBub25jZQ==';
    LExpectedAccept := ComputeWsAccept(string(LKey));
    LReq := 'GET /ws HTTP/1.1'#13#10 +
      'Host: 127.0.0.1:'#13#10 +
      'Upgrade: websocket'#13#10 +
      'Connection: Upgrade'#13#10 +
      'Sec-WebSocket-Key: ' + LKey + #13#10 +
      'Sec-WebSocket-Version: 13'#13#10#13#10;
    if not SendAll(LSock, PByte(PAnsiChar(LReq)), Length(LReq)) then
    begin
      AErrorMsg := 'WebSocket handshake send failed';
      Exit;
    end;

    FillChar(LBuf, SizeOf(LBuf), 0);
    LGot := recv(LSock, LBuf[0], SizeOf(LBuf) - 1, 0);
    if LGot <= 0 then
    begin
      AErrorMsg := 'WebSocket handshake recv failed';
      Exit;
    end;
    SetString(LResp, PAnsiChar(@LBuf[0]), LGot);
    if (Pos(AnsiString('101'), LResp) = 0) or (Pos(LExpectedAccept, LResp) = 0) then
    begin
      AErrorMsg := 'WebSocket handshake validation failed';
      Exit;
    end;

    LLen := Length(APayload);
    LMask[0] := $12; LMask[1] := $34; LMask[2] := $56; LMask[3] := $78;
    for I := 1 to AMsgCount do
    begin
      if LLen < 126 then
      begin
        SetLength(LFrame, 6 + LLen);
        LFrame[0] := $81;
        LFrame[1] := $80 or Byte(LLen);
        LPos := 2;
      end
      else
      begin
        SetLength(LFrame, 8 + LLen);
        LFrame[0] := $81;
        LFrame[1] := $80 or 126;
        LFrame[2] := Byte((LLen shr 8) and $FF);
        LFrame[3] := Byte(LLen and $FF);
        LPos := 4;
      end;
      Move(LMask[0], LFrame[LPos], 4);
      Inc(LPos, 4);
      for J := 0 to LLen - 1 do
        LFrame[LPos + J] := Byte(APayload[J + 1]) xor LMask[J and 3];

      if not SendAll(LSock, @LFrame[0], Length(LFrame)) then
      begin
        AErrorMsg := 'WebSocket frame send failed';
        Exit;
      end;
      if not RecvExact(LSock, @LHeader[0], 2) then
      begin
        AErrorMsg := 'WebSocket frame header recv failed';
        Exit;
      end;
      LGot := LHeader[1] and $7F;
      if LGot = 126 then
      begin
        if not RecvExact(LSock, @LLen16[0], 2) then
        begin
          AErrorMsg := 'WebSocket extlen recv failed';
          Exit;
        end;
        LGot := (Integer(LLen16[0]) shl 8) or LLen16[1];
      end;
      if LGot <> LLen then
      begin
        AErrorMsg := 'WebSocket echoed length mismatch';
        Exit;
      end;
      SetLength(LRecvBuf, LGot);
      if (LGot > 0) and (not RecvExact(LSock, @LRecvBuf[0], LGot)) then
      begin
        AErrorMsg := 'WebSocket payload recv failed';
        Exit;
      end;
      for J := 0 to LGot - 1 do
      begin
        if LRecvBuf[J] <> Byte(APayload[J + 1]) then
        begin
          AErrorMsg := 'WebSocket echoed byte mismatch';
          Exit;
        end;
      end;
    end;

    // Send close frame cleanly.
    LFrame := nil;
    SetLength(LFrame, 6);
    LFrame[0] := $88; LFrame[1] := $80;
    SendAll(LSock, @LFrame[0], 6);
    Result := True;
  finally
    closesocket(LSock);
  end;
end;
{$ENDIF}

end.
