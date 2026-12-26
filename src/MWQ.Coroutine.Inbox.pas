unit MWQ.Coroutine.Inbox;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SyncObjs,
  MWQ.Coroutine.Types;

type
  /// <summary>Identifies the action carried by an inbox event.</summary>
  TCoroInboxEventKind = (iekWake, iekCancel, iekCustom);

  /// <summary>Message posted from any thread to the scheduler owner thread.</summary>
  TCoroInboxEvent = record
    /// <summary>Event category.</summary>
    Kind: TCoroInboxEventKind;
    /// <summary>Target wait token (or handle in Token.Handle for cancellation).</summary>
    Token: TCoroWaitToken;
    /// <summary>Wait outcome delivered for iekWake events.</summary>
    WaitResult: TCoroWaitResult;
    /// <summary>Optional payload pointer owned until consumed or released.</summary>
    Payload: Pointer;
    /// <summary>Optional single-shot release callback for Payload.</summary>
    ReleasePayload: TCoroPayloadRelease;
    /// <summary>Optional application or adapter tag for custom events.</summary>
    Tag: NativeUInt;
  end;

  /// <summary>Short-lock MPSC queue delivering events to one scheduler owner thread.</summary>
  /// <remarks>Never invokes user callbacks or frees payloads while holding its lock.</remarks>
  TCoroInbox = class
  private
    type
      TEventArray = array of TCoroInboxEvent;
  private
    FLock: TCriticalSection;
    FBuffer: TEventArray;
    FHead: Integer;
    FCount: Integer;
    FClosed: Boolean;
    procedure Grow;
    function GetCount: Integer;
    function GetIsClosed: Boolean;
  public
    /// <summary>Creates an inbox with the requested initial ring capacity.</summary>
    /// <param name="AInitialCapacity">Initial slot count; values below 16 clamp to 16.</param>
    constructor Create(AInitialCapacity: Integer = 64);
    /// <summary>Releases any remaining payloads outside the lock and destroys the inbox.</summary>
    destructor Destroy; override;
    /// <summary>Enqueues an event for the owner thread.</summary>
    /// <param name="AEvent">Event to enqueue.</param>
    /// <returns>True when accepted; False when closed (payload is released outside the lock).</returns>
    function Post(const AEvent: TCoroInboxEvent): Boolean;
    /// <summary>Removes one event from the head of the queue.</summary>
    /// <param name="AEvent">Receives the dequeued event when True is returned.</param>
    /// <returns>True when an event was dequeued.</returns>
    function TryPop(out AEvent: TCoroInboxEvent): Boolean;
    /// <summary>Returns True when at least one event is queued.</summary>
    function HasPending: Boolean;
    /// <summary>Stops accepting new events while keeping existing events drainable.</summary>
    procedure Close;
    /// <summary>Pre-allocates at least AMinCapacity ring slots to avoid runtime growth.</summary>
    /// <param name="AMinCapacity">Minimum ring buffer capacity.</param>
    procedure Reserve(AMinCapacity: Integer);
    /// <summary>Current number of queued events.</summary>
    property Count: Integer read GetCount;
    /// <summary>True after Close has been called.</summary>
    property IsClosed: Boolean read GetIsClosed;
  end;

/// <summary>Releases any payload attached to an inbox event exactly once.</summary>
/// <param name="AEvent">Event whose payload fields are cleared and released.</param>
procedure ReleaseInboxEventPayload(var AEvent: TCoroInboxEvent);

implementation

uses
  MWQ.Coroutine.Core;

procedure ReleaseInboxEventPayload(var AEvent: TCoroInboxEvent);
begin
  ReleasePayloadOnce(AEvent.Payload, AEvent.ReleasePayload);
end;

{ TCoroInbox }

constructor TCoroInbox.Create(AInitialCapacity: Integer);
begin
  inherited Create;
  if AInitialCapacity < 16 then
    AInitialCapacity := 16;
  FLock := TCriticalSection.Create;
  SetLength(FBuffer, AInitialCapacity);
  FHead := 0;
  FCount := 0;
  FClosed := False;
end;

destructor TCoroInbox.Destroy;
var
  LEvent: TCoroInboxEvent;
begin
  Close;
  while TryPop(LEvent) do
    ReleaseInboxEventPayload(LEvent);
  FLock.Free;
  inherited Destroy;
end;

procedure TCoroInbox.Grow;
var
  LOldCap, LNewCap, I: Integer;
  LNewBuf: TEventArray;
begin
  LOldCap := Length(FBuffer);
  LNewCap := LOldCap * 2;
  SetLength(LNewBuf, LNewCap);
  for I := 0 to FCount - 1 do
    LNewBuf[I] := FBuffer[(FHead + I) mod LOldCap];
  FBuffer := LNewBuf;
  FHead := 0;
end;

function TCoroInbox.Post(const AEvent: TCoroInboxEvent): Boolean;
var
  LTail: Integer;
  LRejected: TCoroInboxEvent;
begin
  Result := False;
  LRejected := AEvent;

  FLock.Enter;
  try
    if not FClosed then
    begin
      if FCount >= Length(FBuffer) then
        Grow;
      LTail := (FHead + FCount) mod Length(FBuffer);
      FBuffer[LTail] := AEvent;
      Inc(FCount);
      Result := True;
    end;
  finally
    FLock.Leave;
  end;

  // Release rejected payloads strictly outside the lock.
  if not Result then
    ReleaseInboxEventPayload(LRejected);
end;

function TCoroInbox.TryPop(out AEvent: TCoroInboxEvent): Boolean;
var
  LCap: Integer;
begin
  FLock.Enter;
  try
    if FCount = 0 then
    begin
      Result := False;
      Exit;
    end;
    LCap := Length(FBuffer);
    AEvent := FBuffer[FHead];
    FBuffer[FHead].Payload := nil;
    FBuffer[FHead].ReleasePayload := nil;
    FHead := (FHead + 1) mod LCap;
    Dec(FCount);
    Result := True;
  finally
    FLock.Leave;
  end;
end;

function TCoroInbox.HasPending: Boolean;
begin
  FLock.Enter;
  try
    Result := FCount > 0;
  finally
    FLock.Leave;
  end;
end;

procedure TCoroInbox.Close;
begin
  FLock.Enter;
  try
    FClosed := True;
  finally
    FLock.Leave;
  end;
end;

procedure TCoroInbox.Reserve(AMinCapacity: Integer);
var
  LOldCap, I: Integer;
  LNewBuf: TEventArray;
begin
  FLock.Enter;
  try
    LOldCap := Length(FBuffer);
    if AMinCapacity <= LOldCap then
      Exit;
    SetLength(LNewBuf, AMinCapacity);
    for I := 0 to FCount - 1 do
      LNewBuf[I] := FBuffer[(FHead + I) mod LOldCap];
    FBuffer := LNewBuf;
    FHead := 0;
  finally
    FLock.Leave;
  end;
end;

function TCoroInbox.GetCount: Integer;
begin
  FLock.Enter;
  try
    Result := FCount;
  finally
    FLock.Leave;
  end;
end;

function TCoroInbox.GetIsClosed: Boolean;
begin
  FLock.Enter;
  try
    Result := FClosed;
  finally
    FLock.Leave;
  end;
end;

end.
