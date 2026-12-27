// @generated-by MWQ.Coroutine.Compiler
// Source: Ex04.HttpSqlite.Workflow.coro.pas
// @coro-opts: defines= emit-line=1 hash=E605911A1A0E1C84
unit Ex04.HttpSqlite.Workflow;

interface

uses
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Ex04.HttpSqlite.AsyncOps, MWQ.Coroutine.Types, MWQ.Coroutine.Core, MWQ.Coroutine.Event;

type
  PHttpToSqliteWorkflowFrame = ^THttpToSqliteWorkflowFrame;
  THttpToSqliteWorkflowFrame = record
    State: Integer;
    AInput: THttpToSqliteInput;
    LGetFut: TCoroFuture;
    LDbFut: TCoroFuture;
    ActiveFuture: TCoroFuture;
    ActiveSubId: TCoroSubId;
    CleanupActive: array[0..0] of Boolean;
    CleanupDone: array[0..0] of Boolean;
    FinalizeCount: PInteger;
  end;

function SpawnHttpToSqliteWorkflow(const AInput: THttpToSqliteInput; AFinalizeCount: PInteger = nil): TCoroHandle;

implementation

procedure ClearActiveSub_HttpToSqliteWorkflow(AFrame: PHttpToSqliteWorkflowFrame);
begin
  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then
    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);
  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  AFrame^.ActiveFuture := nil;
end;

procedure RunCleanup_HttpToSqliteWorkflow_0(AFrame: PHttpToSqliteWorkflowFrame);
begin
  if AFrame^.CleanupActive[0] and (not AFrame^.CleanupDone[0]) then
  begin
    AFrame^.CleanupDone[0] := True;
    AFrame^.CleanupActive[0] := False;
{$IFNDEF FPC}{$LINE 41 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
    ReleaseFuture(AFrame^.LDbFut); // @src Ex04.HttpSqlite.Workflow.coro.pas:41:5 state=-1
{$IFNDEF FPC}{$LINE 42 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
    ReleaseFuture(AFrame^.LGetFut); // @src Ex04.HttpSqlite.Workflow.coro.pas:42:5 state=-1
{$IFNDEF FPC}{$LINE 43 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
    FinishPipelineTask(AFrame^.AInput.Ctx); // @src Ex04.HttpSqlite.Workflow.coro.pas:43:5 state=-1
  end;
end;

procedure RunAllCleanups_HttpToSqliteWorkflow(AFrame: PHttpToSqliteWorkflowFrame);
begin
  RunCleanup_HttpToSqliteWorkflow_0(AFrame);
end;

procedure Finalize_HttpToSqliteWorkflow(AFrame: Pointer);
var LFrame: PHttpToSqliteWorkflowFrame;
begin
  LFrame := PHttpToSqliteWorkflowFrame(AFrame);
  ClearActiveSub_HttpToSqliteWorkflow(LFrame);
  RunAllCleanups_HttpToSqliteWorkflow(LFrame);
  if LFrame^.FinalizeCount <> nil then
    Inc(LFrame^.FinalizeCount^);
  Dispose(LFrame);
end;

function Resume_HttpToSqliteWorkflow(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PHttpToSqliteWorkflowFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PHttpToSqliteWorkflowFrame(AFrame);
  if ACtx^.CancelRequested then
  begin
    ClearActiveSub_HttpToSqliteWorkflow(LFrame);
    RunAllCleanups_HttpToSqliteWorkflow(LFrame);
    Exit(crCancelled);
  end;
  while True do
  begin
    case LFrame^.State of
      0:
        begin
{$IFNDEF FPC}{$LINE 21 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LGetFut := nil; // @src Ex04.HttpSqlite.Workflow.coro.pas:21:3 state=0
{$IFNDEF FPC}{$LINE 22 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LDbFut := nil; // @src Ex04.HttpSqlite.Workflow.coro.pas:22:3 state=0
          LFrame^.CleanupDone[0] := False;
{$IFNDEF FPC}{$LINE 23 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
          LFrame^.CleanupActive[0] := True; // @src Ex04.HttpSqlite.Workflow.coro.pas:23:3 state=0
          LFrame^.State := 1;
        end;
      1:
        begin
{$IFNDEF FPC}{$LINE 25 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LGetFut := StartFetchJson(LFrame^.AInput.Url); // @src Ex04.HttpSqlite.Workflow.coro.pas:25:5 state=1
{$IFNDEF FPC}{$LINE 26 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Ex04.HttpSqlite.Workflow.coro.pas:26:5 state=1
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LGetFut;
          LFrame^.State := 3;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      2:
        begin
          RunCleanup_HttpToSqliteWorkflow_0(LFrame);
          LFrame^.State := -1;
          Exit(crCompleted);
        end;
      3:
        begin
          ClearActiveSub_HttpToSqliteWorkflow(LFrame);
{$IFNDEF FPC}{$LINE 27 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
          if LFrame^.LGetFut.Status <> fsSucceeded then // @src Ex04.HttpSqlite.Workflow.coro.pas:27:5 state=3
            LFrame^.State := 4
          else
            LFrame^.State := 5;
        end;
      4:
        begin
{$IFNDEF FPC}{$LINE 29 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
          RecordPipelineError(LFrame^.AInput.Ctx, 'HTTP GET', LFrame^.LGetFut.PeekError); // @src Ex04.HttpSqlite.Workflow.coro.pas:29:7 state=4
          RunCleanup_HttpToSqliteWorkflow_0(LFrame);
{$IFNDEF FPC}{$LINE 30 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
          LFrame^.State := -1; // @src Ex04.HttpSqlite.Workflow.coro.pas:30:7 state=4
          Exit(crCompleted);
        end;
      5:
        begin
{$IFNDEF FPC}{$LINE 34 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LDbFut := StartSaveJsonToSqlite(LFrame^.AInput.DbPath, LFrame^.AInput.SqliteDllPath, LFrame^.LGetFut.Payload); // @src Ex04.HttpSqlite.Workflow.coro.pas:34:5 state=5
{$IFNDEF FPC}{$LINE 35 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Ex04.HttpSqlite.Workflow.coro.pas:35:5 state=5
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LDbFut;
          LFrame^.State := 6;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      6:
        begin
          ClearActiveSub_HttpToSqliteWorkflow(LFrame);
{$IFNDEF FPC}{$LINE 36 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
          if LFrame^.LDbFut.Status = fsSucceeded then // @src Ex04.HttpSqlite.Workflow.coro.pas:36:5 state=6
          begin
{$IFNDEF FPC}{$LINE 37 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
            RecordPipelineSuccess(LFrame^.AInput.Ctx, LFrame^.LDbFut.Payload); // @src Ex04.HttpSqlite.Workflow.coro.pas:37:7 state=6
          end
          else
          begin
{$IFNDEF FPC}{$LINE 39 "Ex04.HttpSqlite.Workflow.coro.pas"}{$ENDIF}
            RecordPipelineError(LFrame^.AInput.Ctx, 'SQLite', LFrame^.LDbFut.PeekError); // @src Ex04.HttpSqlite.Workflow.coro.pas:39:7 state=6
          end;
          LFrame^.State := 2;
        end;
    else
      Exit(crCompleted);
    end;
  end;
end;

function SpawnHttpToSqliteWorkflow(const AInput: THttpToSqliteInput; AFinalizeCount: PInteger): TCoroHandle;
var
  LFrame: PHttpToSqliteWorkflowFrame;
begin
  New(LFrame);
  FillChar(LFrame^, SizeOf(LFrame^), 0);
  LFrame^.State := 0;
  LFrame^.AInput := AInput;
  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  LFrame^.FinalizeCount := AFinalizeCount;
  Result := LFrame^.AInput.Scheduler.Spawn(LFrame, @Resume_HttpToSqliteWorkflow, @Finalize_HttpToSqliteWorkflow);
end;

end.
