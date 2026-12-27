// @generated-by MWQ.Coroutine.Compiler
// Source: Ex06.FileHash.Workflow.coro.pas
// @coro-opts: defines= emit-line=1 hash=AFB84A8B2C07DC29
unit Ex06.FileHash.Workflow;

interface

uses
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Ex06.FileHash.AsyncOps, MWQ.Coroutine.Types, MWQ.Coroutine.Core, MWQ.Coroutine.Event;

type
  PHashFileWorkflowFrame = ^THashFileWorkflowFrame;
  THashFileWorkflowFrame = record
    State: Integer;
    AInput: THashFileInput;
    LFut: TCoroFuture;
    ActiveFuture: TCoroFuture;
    ActiveSubId: TCoroSubId;
    CleanupActive: array[0..0] of Boolean;
    CleanupDone: array[0..0] of Boolean;
    FinalizeCount: PInteger;
  end;

function SpawnHashFileWorkflow(const AInput: THashFileInput; AFinalizeCount: PInteger = nil): TCoroHandle;

implementation

procedure ClearActiveSub_HashFileWorkflow(AFrame: PHashFileWorkflowFrame);
begin
  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then
    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);
  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  AFrame^.ActiveFuture := nil;
end;

procedure RunCleanup_HashFileWorkflow_0(AFrame: PHashFileWorkflowFrame);
begin
  if AFrame^.CleanupActive[0] and (not AFrame^.CleanupDone[0]) then
  begin
    AFrame^.CleanupDone[0] := True;
    AFrame^.CleanupActive[0] := False;
{$IFNDEF FPC}{$LINE 38 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
    ReleaseFuture(AFrame^.LFut); // @src Ex06.FileHash.Workflow.coro.pas:38:5 state=-1
{$IFNDEF FPC}{$LINE 39 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
    FinishHashItem(AFrame^.AInput.Batch); // @src Ex06.FileHash.Workflow.coro.pas:39:5 state=-1
  end;
end;

procedure RunAllCleanups_HashFileWorkflow(AFrame: PHashFileWorkflowFrame);
begin
  RunCleanup_HashFileWorkflow_0(AFrame);
end;

procedure Finalize_HashFileWorkflow(AFrame: Pointer);
var LFrame: PHashFileWorkflowFrame;
begin
  LFrame := PHashFileWorkflowFrame(AFrame);
  ClearActiveSub_HashFileWorkflow(LFrame);
  RunAllCleanups_HashFileWorkflow(LFrame);
  if LFrame^.FinalizeCount <> nil then
    Inc(LFrame^.FinalizeCount^);
  Dispose(LFrame);
end;

function Resume_HashFileWorkflow(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PHashFileWorkflowFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PHashFileWorkflowFrame(AFrame);
  if ACtx^.CancelRequested then
  begin
    ClearActiveSub_HashFileWorkflow(LFrame);
    RunAllCleanups_HashFileWorkflow(LFrame);
    Exit(crCancelled);
  end;
  while True do
  begin
    case LFrame^.State of
      0:
        begin
{$IFNDEF FPC}{$LINE 20 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LFut := nil; // @src Ex06.FileHash.Workflow.coro.pas:20:3 state=0
          LFrame^.CleanupDone[0] := False;
{$IFNDEF FPC}{$LINE 21 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
          LFrame^.CleanupActive[0] := True; // @src Ex06.FileHash.Workflow.coro.pas:21:3 state=0
          LFrame^.State := 1;
        end;
      1:
        begin
{$IFNDEF FPC}{$LINE 22 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
          if IsHashCancelled(LFrame^.AInput.Batch) then // @src Ex06.FileHash.Workflow.coro.pas:22:5 state=1
            LFrame^.State := 3
          else
            LFrame^.State := 4;
        end;
      2:
        begin
          RunCleanup_HashFileWorkflow_0(LFrame);
          LFrame^.State := -1;
          Exit(crCompleted);
        end;
      3:
        begin
{$IFNDEF FPC}{$LINE 24 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
          RecordHashError(LFrame^.AInput.Batch, LFrame^.AInput.Index, 'Cancelled'); // @src Ex06.FileHash.Workflow.coro.pas:24:7 state=3
          RunCleanup_HashFileWorkflow_0(LFrame);
{$IFNDEF FPC}{$LINE 25 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
          LFrame^.State := -1; // @src Ex06.FileHash.Workflow.coro.pas:25:7 state=3
          Exit(crCompleted);
        end;
      4:
        begin
{$IFNDEF FPC}{$LINE 28 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LFut := StartHashFile(LFrame^.AInput.Batch, LFrame^.AInput.Index); // @src Ex06.FileHash.Workflow.coro.pas:28:5 state=4
{$IFNDEF FPC}{$LINE 29 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Ex06.FileHash.Workflow.coro.pas:29:5 state=4
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 5;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      5:
        begin
          ClearActiveSub_HashFileWorkflow(LFrame);
{$IFNDEF FPC}{$LINE 31 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
          if LFrame^.LFut.Status = fsSucceeded then // @src Ex06.FileHash.Workflow.coro.pas:31:5 state=5
          begin
{$IFNDEF FPC}{$LINE 32 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
            RecordHashSuccess(LFrame^.AInput.Batch, LFrame^.AInput.Index, LFrame^.LFut.Payload); // @src Ex06.FileHash.Workflow.coro.pas:32:7 state=5
          end
          else
          begin
{$IFNDEF FPC}{$LINE 33 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
            if LFrame^.LFut.Status = fsCancelled then // @src Ex06.FileHash.Workflow.coro.pas:33:10 state=5
            begin
{$IFNDEF FPC}{$LINE 34 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
              RecordHashError(LFrame^.AInput.Batch, LFrame^.AInput.Index, 'Cancelled'); // @src Ex06.FileHash.Workflow.coro.pas:34:7 state=5
            end
            else
            begin
{$IFNDEF FPC}{$LINE 36 "Ex06.FileHash.Workflow.coro.pas"}{$ENDIF}
              RecordHashError(LFrame^.AInput.Batch, LFrame^.AInput.Index, 'Hash failed'); // @src Ex06.FileHash.Workflow.coro.pas:36:7 state=5
            end;
          end;
          LFrame^.State := 2;
        end;
    else
      Exit(crCompleted);
    end;
  end;
end;

function SpawnHashFileWorkflow(const AInput: THashFileInput; AFinalizeCount: PInteger): TCoroHandle;
var
  LFrame: PHashFileWorkflowFrame;
begin
  New(LFrame);
  FillChar(LFrame^, SizeOf(LFrame^), 0);
  LFrame^.State := 0;
  LFrame^.AInput := AInput;
  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  LFrame^.FinalizeCount := AFinalizeCount;
  Result := LFrame^.AInput.Scheduler.Spawn(LFrame, @Resume_HashFileWorkflow, @Finalize_HashFileWorkflow);
end;

end.
