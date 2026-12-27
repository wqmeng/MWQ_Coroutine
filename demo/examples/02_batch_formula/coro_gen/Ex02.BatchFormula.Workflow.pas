// @generated-by MWQ.Coroutine.Compiler
// Source: Ex02.BatchFormula.Workflow.coro.pas
// @coro-opts: defines= emit-line=1 hash=D3ABABDA4FC8B33A
unit Ex02.BatchFormula.Workflow;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Ex02.BatchFormula.AsyncOps, MWQ.Coroutine.Types, MWQ.Coroutine.Core, MWQ.Coroutine.Event;

type
  PFormulaItemWorkflowFrame = ^TFormulaItemWorkflowFrame;
  TFormulaItemWorkflowFrame = record
    State: Integer;
    AInput: TFormulaItemInput;
    LFut: TCoroFuture;
    ActiveFuture: TCoroFuture;
    ActiveSubId: TCoroSubId;
    CleanupActive: array[0..0] of Boolean;
    CleanupDone: array[0..0] of Boolean;
    FinalizeCount: PInteger;
  end;

function SpawnFormulaItemWorkflow(const AInput: TFormulaItemInput; AFinalizeCount: PInteger = nil): TCoroHandle;

implementation

procedure ClearActiveSub_FormulaItemWorkflow(AFrame: PFormulaItemWorkflowFrame);
begin
  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then
    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);
  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  AFrame^.ActiveFuture := nil;
end;

procedure RunCleanup_FormulaItemWorkflow_0(AFrame: PFormulaItemWorkflowFrame);
begin
  if AFrame^.CleanupActive[0] and (not AFrame^.CleanupDone[0]) then
  begin
    AFrame^.CleanupDone[0] := True;
    AFrame^.CleanupActive[0] := False;
{$IFNDEF FPC}{$LINE 33 "Ex02.BatchFormula.Workflow.coro.pas"}{$ENDIF}
    ReleaseFuture(AFrame^.LFut); // @src Ex02.BatchFormula.Workflow.coro.pas:33:5 state=-1
{$IFNDEF FPC}{$LINE 34 "Ex02.BatchFormula.Workflow.coro.pas"}{$ENDIF}
    FinishFormulaItem(AFrame^.AInput.Batch); // @src Ex02.BatchFormula.Workflow.coro.pas:34:5 state=-1
  end;
end;

procedure RunAllCleanups_FormulaItemWorkflow(AFrame: PFormulaItemWorkflowFrame);
begin
  RunCleanup_FormulaItemWorkflow_0(AFrame);
end;

procedure Finalize_FormulaItemWorkflow(AFrame: Pointer);
var LFrame: PFormulaItemWorkflowFrame;
begin
  LFrame := PFormulaItemWorkflowFrame(AFrame);
  ClearActiveSub_FormulaItemWorkflow(LFrame);
  RunAllCleanups_FormulaItemWorkflow(LFrame);
  if LFrame^.FinalizeCount <> nil then
    Inc(LFrame^.FinalizeCount^);
  Dispose(LFrame);
end;

function Resume_FormulaItemWorkflow(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PFormulaItemWorkflowFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PFormulaItemWorkflowFrame(AFrame);
  if ACtx^.CancelRequested then
  begin
    ClearActiveSub_FormulaItemWorkflow(LFrame);
    RunAllCleanups_FormulaItemWorkflow(LFrame);
    Exit(crCancelled);
  end;
  while True do
  begin
    case LFrame^.State of
      0:
        begin
{$IFNDEF FPC}{$LINE 24 "Ex02.BatchFormula.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LFut := nil; // @src Ex02.BatchFormula.Workflow.coro.pas:24:3 state=0
          LFrame^.CleanupDone[0] := False;
{$IFNDEF FPC}{$LINE 25 "Ex02.BatchFormula.Workflow.coro.pas"}{$ENDIF}
          LFrame^.CleanupActive[0] := True; // @src Ex02.BatchFormula.Workflow.coro.pas:25:3 state=0
          LFrame^.State := 1;
        end;
      1:
        begin
{$IFNDEF FPC}{$LINE 26 "Ex02.BatchFormula.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LFut := StartComputeFormula(LFrame^.AInput.Batch, LFrame^.AInput.Index); // @src Ex02.BatchFormula.Workflow.coro.pas:26:5 state=1
{$IFNDEF FPC}{$LINE 27 "Ex02.BatchFormula.Workflow.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Ex02.BatchFormula.Workflow.coro.pas:27:5 state=1
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 3;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      2:
        begin
          RunCleanup_FormulaItemWorkflow_0(LFrame);
          LFrame^.State := -1;
          Exit(crCompleted);
        end;
      3:
        begin
          ClearActiveSub_FormulaItemWorkflow(LFrame);
{$IFNDEF FPC}{$LINE 28 "Ex02.BatchFormula.Workflow.coro.pas"}{$ENDIF}
          if LFrame^.LFut.Status = fsSucceeded then // @src Ex02.BatchFormula.Workflow.coro.pas:28:5 state=3
          begin
{$IFNDEF FPC}{$LINE 29 "Ex02.BatchFormula.Workflow.coro.pas"}{$ENDIF}
            RecordFormulaOk(LFrame^.AInput.Batch); // @src Ex02.BatchFormula.Workflow.coro.pas:29:7 state=3
          end
          else
          begin
{$IFNDEF FPC}{$LINE 31 "Ex02.BatchFormula.Workflow.coro.pas"}{$ENDIF}
            RecordFormulaFail(LFrame^.AInput.Batch, LFrame^.LFut.PeekError); // @src Ex02.BatchFormula.Workflow.coro.pas:31:7 state=3
          end;
          LFrame^.State := 2;
        end;
    else
      Exit(crCompleted);
    end;
  end;
end;

function SpawnFormulaItemWorkflow(const AInput: TFormulaItemInput; AFinalizeCount: PInteger): TCoroHandle;
var
  LFrame: PFormulaItemWorkflowFrame;
begin
  New(LFrame);
  FillChar(LFrame^, SizeOf(LFrame^), 0);
  LFrame^.State := 0;
  LFrame^.AInput := AInput;
  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  LFrame^.FinalizeCount := AFinalizeCount;
  Result := LFrame^.AInput.Scheduler.Spawn(LFrame, @Resume_FormulaItemWorkflow, @Finalize_FormulaItemWorkflow);
end;

end.
