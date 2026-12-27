// @generated-by MWQ.Coroutine.Compiler
// Source: Ex05.BatchSort.Workflow.coro.pas
// @coro-opts: defines= emit-line=1 hash=8218883531C406F7
unit Ex05.BatchSort.Workflow;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Ex05.BatchSort.AsyncOps, MWQ.Coroutine.Types, MWQ.Coroutine.Core, MWQ.Coroutine.Event;

type
  PSortChunkWorkflowFrame = ^TSortChunkWorkflowFrame;
  TSortChunkWorkflowFrame = record
    State: Integer;
    AInput: TSortChunkInput;
    LFut: TCoroFuture;
    ActiveFuture: TCoroFuture;
    ActiveSubId: TCoroSubId;
    CleanupActive: array[0..0] of Boolean;
    CleanupDone: array[0..0] of Boolean;
    FinalizeCount: PInteger;
  end;

function SpawnSortChunkWorkflow(const AInput: TSortChunkInput; AFinalizeCount: PInteger = nil): TCoroHandle;

implementation

procedure ClearActiveSub_SortChunkWorkflow(AFrame: PSortChunkWorkflowFrame);
begin
  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then
    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);
  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  AFrame^.ActiveFuture := nil;
end;

procedure RunCleanup_SortChunkWorkflow_0(AFrame: PSortChunkWorkflowFrame);
begin
  if AFrame^.CleanupActive[0] and (not AFrame^.CleanupDone[0]) then
  begin
    AFrame^.CleanupDone[0] := True;
    AFrame^.CleanupActive[0] := False;
{$IFNDEF FPC}{$LINE 33 "Ex05.BatchSort.Workflow.coro.pas"}{$ENDIF}
    ReleaseFuture(AFrame^.LFut); // @src Ex05.BatchSort.Workflow.coro.pas:33:5 state=-1
{$IFNDEF FPC}{$LINE 34 "Ex05.BatchSort.Workflow.coro.pas"}{$ENDIF}
    FinishSortChunk(AFrame^.AInput.Batch); // @src Ex05.BatchSort.Workflow.coro.pas:34:5 state=-1
  end;
end;

procedure RunAllCleanups_SortChunkWorkflow(AFrame: PSortChunkWorkflowFrame);
begin
  RunCleanup_SortChunkWorkflow_0(AFrame);
end;

procedure Finalize_SortChunkWorkflow(AFrame: Pointer);
var LFrame: PSortChunkWorkflowFrame;
begin
  LFrame := PSortChunkWorkflowFrame(AFrame);
  ClearActiveSub_SortChunkWorkflow(LFrame);
  RunAllCleanups_SortChunkWorkflow(LFrame);
  if LFrame^.FinalizeCount <> nil then
    Inc(LFrame^.FinalizeCount^);
  Dispose(LFrame);
end;

function Resume_SortChunkWorkflow(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PSortChunkWorkflowFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PSortChunkWorkflowFrame(AFrame);
  if ACtx^.CancelRequested then
  begin
    ClearActiveSub_SortChunkWorkflow(LFrame);
    RunAllCleanups_SortChunkWorkflow(LFrame);
    Exit(crCancelled);
  end;
  while True do
  begin
    case LFrame^.State of
      0:
        begin
{$IFNDEF FPC}{$LINE 24 "Ex05.BatchSort.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LFut := nil; // @src Ex05.BatchSort.Workflow.coro.pas:24:3 state=0
          LFrame^.CleanupDone[0] := False;
{$IFNDEF FPC}{$LINE 25 "Ex05.BatchSort.Workflow.coro.pas"}{$ENDIF}
          LFrame^.CleanupActive[0] := True; // @src Ex05.BatchSort.Workflow.coro.pas:25:3 state=0
          LFrame^.State := 1;
        end;
      1:
        begin
{$IFNDEF FPC}{$LINE 26 "Ex05.BatchSort.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LFut := StartSortChunk(LFrame^.AInput.Batch, LFrame^.AInput.ChunkIndex); // @src Ex05.BatchSort.Workflow.coro.pas:26:5 state=1
{$IFNDEF FPC}{$LINE 27 "Ex05.BatchSort.Workflow.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Ex05.BatchSort.Workflow.coro.pas:27:5 state=1
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 3;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      2:
        begin
          RunCleanup_SortChunkWorkflow_0(LFrame);
          LFrame^.State := -1;
          Exit(crCompleted);
        end;
      3:
        begin
          ClearActiveSub_SortChunkWorkflow(LFrame);
{$IFNDEF FPC}{$LINE 28 "Ex05.BatchSort.Workflow.coro.pas"}{$ENDIF}
          if LFrame^.LFut.Status = fsSucceeded then // @src Ex05.BatchSort.Workflow.coro.pas:28:5 state=3
          begin
{$IFNDEF FPC}{$LINE 29 "Ex05.BatchSort.Workflow.coro.pas"}{$ENDIF}
            RecordSortOk(LFrame^.AInput.Batch); // @src Ex05.BatchSort.Workflow.coro.pas:29:7 state=3
          end
          else
          begin
{$IFNDEF FPC}{$LINE 31 "Ex05.BatchSort.Workflow.coro.pas"}{$ENDIF}
            RecordSortFail(LFrame^.AInput.Batch, LFrame^.LFut.PeekError); // @src Ex05.BatchSort.Workflow.coro.pas:31:7 state=3
          end;
          LFrame^.State := 2;
        end;
    else
      Exit(crCompleted);
    end;
  end;
end;

function SpawnSortChunkWorkflow(const AInput: TSortChunkInput; AFinalizeCount: PInteger): TCoroHandle;
var
  LFrame: PSortChunkWorkflowFrame;
begin
  New(LFrame);
  FillChar(LFrame^, SizeOf(LFrame^), 0);
  LFrame^.State := 0;
  LFrame^.AInput := AInput;
  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  LFrame^.FinalizeCount := AFinalizeCount;
  Result := LFrame^.AInput.Scheduler.Spawn(LFrame, @Resume_SortChunkWorkflow, @Finalize_SortChunkWorkflow);
end;

end.
