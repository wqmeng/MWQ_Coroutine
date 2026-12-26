unit MWQ.Coroutine.Core;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  MWQ.Coroutine.Types;

/// <summary>Returns True when a handle carries a nonzero generation.</summary>
/// <param name="AHandle">Handle to test.</param>
/// <returns>True if Generation is nonzero.</returns>
function IsHandleValid(const AHandle: TCoroHandle): Boolean;

/// <summary>Returns True when two handles refer to the same slot and nonzero generation.</summary>
/// <param name="ALeft">First handle.</param>
/// <param name="ARight">Second handle.</param>
/// <returns>True when both handles are valid and identical.</returns>
function HandlesEqual(const ALeft, ARight: TCoroHandle): Boolean;

/// <summary>Builds a wait token from a coroutine handle and wait sequence.</summary>
/// <param name="AHandle">Target frame handle.</param>
/// <param name="AWaitSequence">Sequence number for the current wait.</param>
/// <returns>Constructed wait token.</returns>
function MakeWaitToken(const AHandle: TCoroHandle; AWaitSequence: UInt64): TCoroWaitToken;

/// <summary>Checks whether an event belongs to the active wait.</summary>
/// <param name="ACurrent">Token registered by the scheduler.</param>
/// <param name="AIncoming">Token carried by the event.</param>
/// <param name="AWaiting">True while the frame is waiting.</param>
/// <returns>True for a matching token with a nonzero generation on a waiting frame.</returns>
function IsCurrentWait(const ACurrent, AIncoming: TCoroWaitToken;
  AWaiting: Boolean): Boolean;

/// <summary>Copies exception metadata into an immutable value snapshot.</summary>
/// <param name="AException">Exception caught inside an except block.</param>
/// <param name="ACode">Optional domain error code.</param>
/// <param name="AStackTrace">Optional stack trace captured by the caller.</param>
/// <returns>Detached error snapshot safe to pass across threads.</returns>
function CaptureErrorSnapshot(AException: Exception; ACode: Integer = 0;
  const AStackTrace: string = ''): TCoroErrorSnapshot;

/// <summary>Creates an error snapshot without an Exception instance.</summary>
/// <param name="ACode">Domain error code.</param>
/// <param name="AErrorType">Logical error classification.</param>
/// <param name="AMessage">Diagnostic message in English.</param>
/// <returns>Detached error snapshot.</returns>
function MakeErrorSnapshot(ACode: Integer; const AErrorType, AMessage: string): TCoroErrorSnapshot;

/// <summary>Clears all fields of an error snapshot.</summary>
/// <param name="ASnapshot">Snapshot to reset.</param>
procedure ClearErrorSnapshot(var ASnapshot: TCoroErrorSnapshot);

/// <summary>Returns True when a frame state is terminal.</summary>
/// <param name="AState">Frame lifecycle state.</param>
/// <returns>True for completed, failed, or cancelled states.</returns>
function IsTerminalFrameState(AState: TCoroFrameState): Boolean;

/// <summary>Invokes a frame finalizer at most once and clears both pointers before calling.</summary>
/// <param name="AFrame">Frame pointer cleared before invoking the finalizer.</param>
/// <param name="AFinalize">Finalizer callback cleared before invoking.</param>
procedure FinalizeFrameOnce(var AFrame: Pointer; var AFinalize: TCoroFinalize);

/// <summary>Invokes a payload release callback at most once and clears both pointers before calling.</summary>
/// <param name="APayload">Opaque payload pointer cleared before invoking the callback.</param>
/// <param name="ARelease">Release callback cleared before invoking.</param>
procedure ReleasePayloadOnce(var APayload: Pointer; var ARelease: TCoroPayloadRelease);

implementation

function IsHandleValid(const AHandle: TCoroHandle): Boolean;
begin
  Result := AHandle.Generation <> 0;
end;

function HandlesEqual(const ALeft, ARight: TCoroHandle): Boolean;
begin
  Result := (ALeft.Generation <> 0)
    and (ALeft.Index = ARight.Index)
    and (ALeft.Generation = ARight.Generation);
end;

function MakeWaitToken(const AHandle: TCoroHandle; AWaitSequence: UInt64): TCoroWaitToken;
begin
  Result.Handle := AHandle;
  Result.WaitSequence := AWaitSequence;
end;

function IsCurrentWait(const ACurrent, AIncoming: TCoroWaitToken;
  AWaiting: Boolean): Boolean;
begin
  Result := AWaiting
    and (AIncoming.Handle.Generation <> 0)
    and (ACurrent.Handle.Index = AIncoming.Handle.Index)
    and (ACurrent.Handle.Generation = AIncoming.Handle.Generation)
    and (ACurrent.WaitSequence = AIncoming.WaitSequence);
end;

function CaptureErrorSnapshot(AException: Exception; ACode: Integer;
  const AStackTrace: string): TCoroErrorSnapshot;
begin
  Result.Code := ACode;
  if AException <> nil then
  begin
    Result.ErrorType := AException.ClassName;
    Result.Message := AException.Message;
  end
  else
  begin
    Result.ErrorType := '';
    Result.Message := '';
  end;
  Result.StackTrace := AStackTrace;
end;

function MakeErrorSnapshot(ACode: Integer; const AErrorType, AMessage: string): TCoroErrorSnapshot;
begin
  Result.Code := ACode;
  Result.ErrorType := AErrorType;
  Result.Message := AMessage;
  Result.StackTrace := '';
end;

procedure ClearErrorSnapshot(var ASnapshot: TCoroErrorSnapshot);
begin
  ASnapshot.Code := 0;
  ASnapshot.ErrorType := '';
  ASnapshot.Message := '';
  ASnapshot.StackTrace := '';
end;

function IsTerminalFrameState(AState: TCoroFrameState): Boolean;
begin
  Result := AState in [csCompleted, csFailed, csCancelled];
end;

procedure FinalizeFrameOnce(var AFrame: Pointer; var AFinalize: TCoroFinalize);
var
  LFrame: Pointer;
  LFinalize: TCoroFinalize;
begin
  // Detach before invoking so exceptions or reentrancy cannot finalize twice.
  LFrame := AFrame;
  LFinalize := AFinalize;
  AFrame := nil;
  AFinalize := nil;
  if Assigned(LFinalize) then
    LFinalize(LFrame);
end;

procedure ReleasePayloadOnce(var APayload: Pointer; var ARelease: TCoroPayloadRelease);
var
  LPayload: Pointer;
  LRelease: TCoroPayloadRelease;
begin
  LPayload := APayload;
  LRelease := ARelease;
  APayload := nil;
  ARelease := nil;
  if Assigned(LRelease) then
    LRelease(LPayload);
end;

end.
