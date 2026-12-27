// @generated-by MWQ.Coroutine.Compiler
// Source: Ex03.HttpRetry.Workflow.coro.pas
// @coro-opts: defines= emit-line=1 hash=F43A5697C37C715E
unit Ex03.HttpRetry.Workflow;

interface

uses
  System.SysUtils,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Ex03.HttpRetry.AsyncOps, MWQ.Coroutine.Types, MWQ.Coroutine.Core, MWQ.Coroutine.Event;

type
  PHttpRetryWorkflowFrame = ^THttpRetryWorkflowFrame;
  THttpRetryWorkflowFrame = record
    State: Integer;
    AInput: THttpRetryInput;
    LFut: TCoroFuture;
    LAttempt: Integer;
    _ForEnd_0: Integer;
    ActiveFuture: TCoroFuture;
    ActiveSubId: TCoroSubId;
    CleanupActive: array[0..0] of Boolean;
    CleanupDone: array[0..0] of Boolean;
    FinalizeCount: PInteger;
  end;

function SpawnHttpRetryWorkflow(const AInput: THttpRetryInput; AFinalizeCount: PInteger = nil): TCoroHandle;

implementation

procedure ClearActiveSub_HttpRetryWorkflow(AFrame: PHttpRetryWorkflowFrame);
begin
  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then
    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);
  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  AFrame^.ActiveFuture := nil;
end;

procedure RunCleanup_HttpRetryWorkflow_0(AFrame: PHttpRetryWorkflowFrame);
begin
  if AFrame^.CleanupActive[0] and (not AFrame^.CleanupDone[0]) then
  begin
    AFrame^.CleanupDone[0] := True;
    AFrame^.CleanupActive[0] := False;
{$IFNDEF FPC}{$LINE 57 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
    ReleaseFuture(AFrame^.LFut); // @src Ex03.HttpRetry.Workflow.coro.pas:57:5 state=-1
{$IFNDEF FPC}{$LINE 58 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
    FinishRetryTask(AFrame^.AInput.Ctx); // @src Ex03.HttpRetry.Workflow.coro.pas:58:5 state=-1
  end;
end;

procedure RunAllCleanups_HttpRetryWorkflow(AFrame: PHttpRetryWorkflowFrame);
begin
  RunCleanup_HttpRetryWorkflow_0(AFrame);
end;

procedure Finalize_HttpRetryWorkflow(AFrame: Pointer);
var LFrame: PHttpRetryWorkflowFrame;
begin
  LFrame := PHttpRetryWorkflowFrame(AFrame);
  ClearActiveSub_HttpRetryWorkflow(LFrame);
  RunAllCleanups_HttpRetryWorkflow(LFrame);
  if LFrame^.FinalizeCount <> nil then
    Inc(LFrame^.FinalizeCount^);
  Dispose(LFrame);
end;

function Resume_HttpRetryWorkflow(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PHttpRetryWorkflowFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PHttpRetryWorkflowFrame(AFrame);
  if ACtx^.CancelRequested then
  begin
    ClearActiveSub_HttpRetryWorkflow(LFrame);
    RunAllCleanups_HttpRetryWorkflow(LFrame);
    Exit(crCancelled);
  end;
  while True do
  begin
    case LFrame^.State of
      0:
        begin
{$IFNDEF FPC}{$LINE 22 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LFut := nil; // @src Ex03.HttpRetry.Workflow.coro.pas:22:3 state=0
          LFrame^.CleanupDone[0] := False;
{$IFNDEF FPC}{$LINE 23 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          LFrame^.CleanupActive[0] := True; // @src Ex03.HttpRetry.Workflow.coro.pas:23:3 state=0
          LFrame^.State := 1;
        end;
      1:
        begin
{$IFNDEF FPC}{$LINE 24 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LAttempt := 1; // @src Ex03.HttpRetry.Workflow.coro.pas:24:5 state=1
          LFrame^._ForEnd_0 := LFrame^.AInput.MaxRetry;
          if LFrame^.LAttempt <= LFrame^._ForEnd_0 then
            LFrame^.State := 3
          else
            LFrame^.State := 5;
        end;
      2:
        begin
          RunCleanup_HttpRetryWorkflow_0(LFrame);
          LFrame^.State := -1;
          Exit(crCompleted);
        end;
      3:
        begin
{$IFNDEF FPC}{$LINE 26 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          if IsRetryCancelled(LFrame^.AInput.Ctx) then // @src Ex03.HttpRetry.Workflow.coro.pas:26:7 state=3
            LFrame^.State := 6
          else
            LFrame^.State := 7;
        end;
      4:
        begin
          if LFrame^.LAttempt < LFrame^._ForEnd_0 then
          begin
            Inc(LFrame^.LAttempt);
            LFrame^.State := 3;
          end
          else
            LFrame^.State := 5;
        end;
      5:
        begin
{$IFNDEF FPC}{$LINE 55 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          SaveRetryFailure(LFrame^.AInput.Ctx, 'All retry attempts failed'); // @src Ex03.HttpRetry.Workflow.coro.pas:55:5 state=5
          LFrame^.State := 2;
        end;
      6:
        begin
{$IFNDEF FPC}{$LINE 28 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          SaveRetryFailure(LFrame^.AInput.Ctx, 'Cancelled by user'); // @src Ex03.HttpRetry.Workflow.coro.pas:28:9 state=6
          RunCleanup_HttpRetryWorkflow_0(LFrame);
{$IFNDEF FPC}{$LINE 29 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          LFrame^.State := -1; // @src Ex03.HttpRetry.Workflow.coro.pas:29:9 state=6
          Exit(crCompleted);
        end;
      7:
        begin
{$IFNDEF FPC}{$LINE 32 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          LogRetryStep(LFrame^.AInput.Ctx, Format('Attempt %d/%d -> %s', [LFrame^.LAttempt, LFrame^.AInput.MaxRetry, LFrame^.AInput.Url])); // @src Ex03.HttpRetry.Workflow.coro.pas:32:7 state=7
{$IFNDEF FPC}{$LINE 34 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LFut := StartHttpGetAttempt(LFrame^.AInput.Url, LFrame^.LAttempt, LFrame^.AInput.SimulateFailCount, @LFrame^.AInput.Ctx^.CancelFlag, 0, 0); // @src Ex03.HttpRetry.Workflow.coro.pas:34:7 state=7
{$IFNDEF FPC}{$LINE 36 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Ex03.HttpRetry.Workflow.coro.pas:36:7 state=7
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 8;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      8:
        begin
          ClearActiveSub_HttpRetryWorkflow(LFrame);
{$IFNDEF FPC}{$LINE 38 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          if IsRetryCancelled(LFrame^.AInput.Ctx) or (LFrame^.LFut.Status = fsCancelled) then // @src Ex03.HttpRetry.Workflow.coro.pas:38:7 state=8
            LFrame^.State := 9
          else
            LFrame^.State := 10;
        end;
      9:
        begin
{$IFNDEF FPC}{$LINE 40 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          SaveRetryFailure(LFrame^.AInput.Ctx, 'Cancelled by user'); // @src Ex03.HttpRetry.Workflow.coro.pas:40:9 state=9
          RunCleanup_HttpRetryWorkflow_0(LFrame);
{$IFNDEF FPC}{$LINE 41 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          LFrame^.State := -1; // @src Ex03.HttpRetry.Workflow.coro.pas:41:9 state=9
          Exit(crCompleted);
        end;
      10:
        begin
{$IFNDEF FPC}{$LINE 44 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          if LFrame^.LFut.Status = fsSucceeded then // @src Ex03.HttpRetry.Workflow.coro.pas:44:7 state=10
            LFrame^.State := 11
          else
            LFrame^.State := 12;
        end;
      11:
        begin
{$IFNDEF FPC}{$LINE 46 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          SaveRetrySuccess(LFrame^.AInput.Ctx, LFrame^.LAttempt, LFrame^.LFut.Payload); // @src Ex03.HttpRetry.Workflow.coro.pas:46:9 state=11
{$IFNDEF FPC}{$LINE 47 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          LogRetryStep(LFrame^.AInput.Ctx, Format('Succeeded on attempt %d', [LFrame^.LAttempt])); // @src Ex03.HttpRetry.Workflow.coro.pas:47:9 state=11
          RunCleanup_HttpRetryWorkflow_0(LFrame);
{$IFNDEF FPC}{$LINE 48 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          LFrame^.State := -1; // @src Ex03.HttpRetry.Workflow.coro.pas:48:9 state=11
          Exit(crCompleted);
        end;
      12:
        begin
{$IFNDEF FPC}{$LINE 51 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          LogRetryStep(LFrame^.AInput.Ctx, Format('Attempt %d failed, retrying...', [LFrame^.LAttempt])); // @src Ex03.HttpRetry.Workflow.coro.pas:51:7 state=12
{$IFNDEF FPC}{$LINE 52 "Ex03.HttpRetry.Workflow.coro.pas"}{$ENDIF}
          ReleaseFuture(LFrame^.LFut); // @src Ex03.HttpRetry.Workflow.coro.pas:52:7 state=12
          LFrame^.State := 4;
        end;
    else
      Exit(crCompleted);
    end;
  end;
end;

function SpawnHttpRetryWorkflow(const AInput: THttpRetryInput; AFinalizeCount: PInteger): TCoroHandle;
var
  LFrame: PHttpRetryWorkflowFrame;
begin
  New(LFrame);
  FillChar(LFrame^, SizeOf(LFrame^), 0);
  LFrame^.State := 0;
  LFrame^.AInput := AInput;
  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  LFrame^.FinalizeCount := AFinalizeCount;
  Result := LFrame^.AInput.Scheduler.Spawn(LFrame, @Resume_HttpRetryWorkflow, @Finalize_HttpRetryWorkflow);
end;

end.
