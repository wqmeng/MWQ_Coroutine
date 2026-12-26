unit MWQ.Coroutine.Cancel;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Scheduler;

type
  /// <summary>Tracks explicitly owned child handles so cancellation cascades via validated handles only.</summary>
  /// <remarks>Owner-thread only. Never retains or dereferences child frame pointers.</remarks>
  TCoroCancelScope = class
  private
    type
      THandleArray = array of TCoroHandle;
  private
    FChildren: THandleArray;
    FChildCount: Integer;
    FCancelled: Boolean;
  public
    /// <summary>Creates a cancel scope with optional pre-allocated child handle capacity.</summary>
    /// <param name="AInitialCapacity">Initial handle array capacity.</param>
    constructor Create(AInitialCapacity: Integer = 8);
    /// <summary>Pre-allocates child handle slots to avoid runtime reallocation.</summary>
    procedure Reserve(AMinCapacity: Integer);
    /// <summary>Registers an explicitly owned child handle.</summary>
    /// <param name="AScheduler">Owning scheduler used only if already cancelled.</param>
    /// <param name="AChild">Child handle to track; invalid zero handles are ignored.</param>
    procedure AddChild(AScheduler: TCoroScheduler; const AChild: TCoroHandle);
    /// <summary>Requests cancellation of all tracked children via CancelByHandle.</summary>
    /// <param name="AScheduler">Scheduler validating each child handle's generation.</param>
    /// <returns>Number of live child handles that accepted cancellation.</returns>
    function CancelAll(AScheduler: TCoroScheduler): Integer;
    /// <summary>Clears tracked handles and resets the cancelled flag for scope reuse.</summary>
    procedure Reset;
    /// <summary>True after CancelAll has been invoked.</summary>
    property IsCancelled: Boolean read FCancelled;
    /// <summary>Number of tracked child handles.</summary>
    property ChildCount: Integer read FChildCount;
  end;

implementation

uses
  MWQ.Coroutine.Core;

{ TCoroCancelScope }

constructor TCoroCancelScope.Create(AInitialCapacity: Integer);
begin
  inherited Create;
  FChildCount := 0;
  FCancelled := False;
  if AInitialCapacity > 0 then
    SetLength(FChildren, AInitialCapacity);
end;

procedure TCoroCancelScope.Reserve(AMinCapacity: Integer);
begin
  if AMinCapacity > Length(FChildren) then
    SetLength(FChildren, AMinCapacity);
end;

procedure TCoroCancelScope.AddChild(AScheduler: TCoroScheduler; const AChild: TCoroHandle);
var
  LOldCap: Integer;
begin
  if not IsHandleValid(AChild) then
    Exit;
  if FCancelled then
  begin
    if AScheduler <> nil then
      AScheduler.CancelByHandle(AChild);
    Exit;
  end;

  LOldCap := Length(FChildren);
  if FChildCount >= LOldCap then
  begin
    if LOldCap = 0 then
      SetLength(FChildren, 8)
    else
      SetLength(FChildren, LOldCap * 2);
  end;

  FChildren[FChildCount] := AChild;
  Inc(FChildCount);
end;

function TCoroCancelScope.CancelAll(AScheduler: TCoroScheduler): Integer;
var
  I: Integer;
  LChild: TCoroHandle;
begin
  FCancelled := True;
  Result := 0;
  if AScheduler = nil then
    Exit;

  for I := 0 to FChildCount - 1 do
  begin
    LChild := FChildren[I];
    if AScheduler.CancelByHandle(LChild) then
      Inc(Result);
  end;
  FChildCount := 0;
end;

procedure TCoroCancelScope.Reset;
begin
  FChildCount := 0;
  FCancelled := False;
end;

end.
