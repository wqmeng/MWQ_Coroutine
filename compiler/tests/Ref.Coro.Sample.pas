unit Ref.Coro.Sample;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  MWQ.Coroutine.Event,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler;

type
  TSampleTraceProc = procedure(const AEvent: string; AUserData: Pointer);

  TSampleLoopInput = record
    Scheduler: TCoroScheduler;
    Futures: array[0..2] of TCoroFuture;
    Count: Integer;
    Trace: TSampleTraceProc;
    UserData: Pointer;
  end;

  PSampleLoopFrame = ^TSampleLoopFrame;
  /// <summary>Handwritten reference state machine matching sample_loop_finally.coro.pas.</summary>
  TSampleLoopFrame = record
    State: Integer;
    Input: TSampleLoopInput;
    LIndex: Integer;
    LTotal: Integer;
    LTag: string;
    ActiveFuture: TCoroFuture;
    ActiveSubId: TCoroSubId;
    CleanupActive: Boolean;
    CleanupDone: Boolean;
    FinalizeCount: PInteger;
  end;

/// <summary>Spawns the handwritten reference coroutine on Input.Scheduler.</summary>
/// <param name="AInput">Immutable test inputs and trace callback.</param>
/// <param name="AFinalizeCount">Optional counter incremented once when finalized.</param>
/// <returns>Valid coroutine handle on AInput.Scheduler.</returns>
function SpawnSampleLoopFinallyRef(const AInput: TSampleLoopInput;
  AFinalizeCount: PInteger = nil): TCoroHandle;

implementation

procedure ClearActiveSub(AFrame: PSampleLoopFrame);
begin
  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then
    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);
  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  AFrame^.ActiveFuture := nil;
end;

procedure RunCleanupOnce(AFrame: PSampleLoopFrame);
begin
  if AFrame^.CleanupActive and (not AFrame^.CleanupDone) then
  begin
    AFrame^.CleanupDone := True;
    AFrame^.CleanupActive := False;
    if Assigned(AFrame^.Input.Trace) then
      AFrame^.Input.Trace('cleanup', AFrame^.Input.UserData);
  end;
end;

procedure FinalizeSampleLoopFrame(AFrame: Pointer);
var
  LFrame: PSampleLoopFrame;
begin
  LFrame := PSampleLoopFrame(AFrame);
  ClearActiveSub(LFrame);
  // Cancellation or unhandled exception terminates through Finalize; run active finally once.
  RunCleanupOnce(LFrame);
  if LFrame^.FinalizeCount <> nil then
    Inc(LFrame^.FinalizeCount^);
  Dispose(LFrame);
end;

function ResumeSampleLoopFrame(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PSampleLoopFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PSampleLoopFrame(AFrame);
  if ACtx^.CancelRequested then
  begin
    ClearActiveSub(LFrame);
    RunCleanupOnce(LFrame);
    Exit(crCancelled);
  end;

  // State machine loop mirrors sample_loop_finally.coro.pas line for line.
  while True do
  begin
    case LFrame^.State of
      0:
        begin
          LFrame^.LIndex := 0;
          LFrame^.LTotal := 0;
          {$IFDEF FPC}
          LFrame^.LTag := 'fpc';
          {$ELSE}
          LFrame^.LTag := 'delphi';
          {$ENDIF}
          if Assigned(LFrame^.Input.Trace) then
            LFrame^.Input.Trace('enter:' + LFrame^.LTag, LFrame^.Input.UserData);
          LFrame^.CleanupActive := True;
          LFrame^.State := 1;
        end;
      1:
        begin
          if LFrame^.LIndex < LFrame^.Input.Count then
          begin
            if Assigned(LFrame^.Input.Trace) then
              LFrame^.Input.Trace('before_wait', LFrame^.Input.UserData);
            if not LFrame^.Input.Scheduler.BeginWait(ACtx^.Handle, LToken) then
              Exit(crFailed);
            LFrame^.ActiveFuture := LFrame^.Input.Futures[LFrame^.LIndex];
            LFrame^.State := 2;
            LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(
              LFrame^.Input.Scheduler, LToken);
            Exit(crSuspended);
          end
          else
            LFrame^.State := 3;
        end;
      2:
        begin
          ClearActiveSub(LFrame);
          if LFrame^.Input.Futures[LFrame^.LIndex].Status = fsSucceeded then
            LFrame^.LTotal := LFrame^.LTotal + (LFrame^.LIndex + 1) * 10
          else
            LFrame^.LTotal := LFrame^.LTotal - 1;
          if Assigned(LFrame^.Input.Trace) then
            LFrame^.Input.Trace('after_wait', LFrame^.Input.UserData);
          LFrame^.LIndex := LFrame^.LIndex + 1;
          LFrame^.State := 1;
        end;
      3:
        begin
          if LFrame^.LTotal > 0 then
          begin
            if Assigned(LFrame^.Input.Trace) then
              LFrame^.Input.Trace('positive', LFrame^.Input.UserData);
          end
          else
          begin
            if Assigned(LFrame^.Input.Trace) then
              LFrame^.Input.Trace('non_positive', LFrame^.Input.UserData);
          end;
          RunCleanupOnce(LFrame);
          LFrame^.State := 4;
        end;
      4:
        begin
          if Assigned(LFrame^.Input.Trace) then
            LFrame^.Input.Trace('exit', LFrame^.Input.UserData);
          LFrame^.State := -1;
          Exit(crCompleted);
        end;
    else
      Exit(crCompleted);
    end;
  end;
end;

function SpawnSampleLoopFinallyRef(const AInput: TSampleLoopInput;
  AFinalizeCount: PInteger): TCoroHandle;
var
  LFrame: PSampleLoopFrame;
begin
  New(LFrame);
  LFrame^.State := 0;
  LFrame^.Input := AInput;
  LFrame^.LIndex := 0;
  LFrame^.LTotal := 0;
  LFrame^.LTag := '';
  LFrame^.ActiveFuture := nil;
  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  LFrame^.CleanupActive := False;
  LFrame^.CleanupDone := False;
  LFrame^.FinalizeCount := AFinalizeCount;
  Result := AInput.Scheduler.Spawn(LFrame, @ResumeSampleLoopFrame, @FinalizeSampleLoopFrame);
end;

end.
