// @generated-by MWQ.Coroutine.Compiler
// Source: Ex01.ConfigReader.Workflow.coro.pas
// @coro-opts: defines= emit-line=1 hash=57EFC7AF79BCF93B
unit Ex01.ConfigReader.Workflow;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Ex01.ConfigReader.AsyncOps, MWQ.Coroutine.Types, MWQ.Coroutine.Core, MWQ.Coroutine.Event;

type
  PReadConfigWorkflowFrame = ^TReadConfigWorkflowFrame;
  TReadConfigWorkflowFrame = record
    State: Integer;
    AInput: TReadConfigInput;
    LFut: TCoroFuture;
    ActiveFuture: TCoroFuture;
    ActiveSubId: TCoroSubId;
    CleanupActive: array[0..0] of Boolean;
    CleanupDone: array[0..0] of Boolean;
    FinalizeCount: PInteger;
  end;

function SpawnReadConfigWorkflow(const AInput: TReadConfigInput; AFinalizeCount: PInteger = nil): TCoroHandle;

implementation

procedure ClearActiveSub_ReadConfigWorkflow(AFrame: PReadConfigWorkflowFrame);
begin
  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then
    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);
  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  AFrame^.ActiveFuture := nil;
end;

procedure RunCleanup_ReadConfigWorkflow_0(AFrame: PReadConfigWorkflowFrame);
begin
  if AFrame^.CleanupActive[0] and (not AFrame^.CleanupDone[0]) then
  begin
    AFrame^.CleanupDone[0] := True;
    AFrame^.CleanupActive[0] := False;
{$IFNDEF FPC}{$LINE 35 "Ex01.ConfigReader.Workflow.coro.pas"}{$ENDIF}
    ReleaseFuture(AFrame^.LFut); // @src Ex01.ConfigReader.Workflow.coro.pas:35:5 state=-1
{$IFNDEF FPC}{$LINE 36 "Ex01.ConfigReader.Workflow.coro.pas"}{$ENDIF}
    MarkConfigDone(AFrame^.AInput.ResultPtr); // @src Ex01.ConfigReader.Workflow.coro.pas:36:5 state=-1
  end;
end;

procedure RunAllCleanups_ReadConfigWorkflow(AFrame: PReadConfigWorkflowFrame);
begin
  RunCleanup_ReadConfigWorkflow_0(AFrame);
end;

procedure Finalize_ReadConfigWorkflow(AFrame: Pointer);
var LFrame: PReadConfigWorkflowFrame;
begin
  LFrame := PReadConfigWorkflowFrame(AFrame);
  ClearActiveSub_ReadConfigWorkflow(LFrame);
  RunAllCleanups_ReadConfigWorkflow(LFrame);
  if LFrame^.FinalizeCount <> nil then
    Inc(LFrame^.FinalizeCount^);
  Dispose(LFrame);
end;

function Resume_ReadConfigWorkflow(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PReadConfigWorkflowFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PReadConfigWorkflowFrame(AFrame);
  if ACtx^.CancelRequested then
  begin
    ClearActiveSub_ReadConfigWorkflow(LFrame);
    RunAllCleanups_ReadConfigWorkflow(LFrame);
    Exit(crCancelled);
  end;
  while True do
  begin
    case LFrame^.State of
      0:
        begin
{$IFNDEF FPC}{$LINE 24 "Ex01.ConfigReader.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LFut := nil; // @src Ex01.ConfigReader.Workflow.coro.pas:24:3 state=0
          LFrame^.CleanupDone[0] := False;
{$IFNDEF FPC}{$LINE 25 "Ex01.ConfigReader.Workflow.coro.pas"}{$ENDIF}
          LFrame^.CleanupActive[0] := True; // @src Ex01.ConfigReader.Workflow.coro.pas:25:3 state=0
          LFrame^.State := 1;
        end;
      1:
        begin
{$IFNDEF FPC}{$LINE 27 "Ex01.ConfigReader.Workflow.coro.pas"}{$ENDIF}
          LFrame^.LFut := StartReadConfigFile(LFrame^.AInput.FilePath, LFrame^.AInput.ResultPtr^.WakeEvent); // @src Ex01.ConfigReader.Workflow.coro.pas:27:5 state=1
{$IFNDEF FPC}{$LINE 28 "Ex01.ConfigReader.Workflow.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Ex01.ConfigReader.Workflow.coro.pas:28:5 state=1
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 3;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      2:
        begin
          RunCleanup_ReadConfigWorkflow_0(LFrame);
          LFrame^.State := -1;
          Exit(crCompleted);
        end;
      3:
        begin
          ClearActiveSub_ReadConfigWorkflow(LFrame);
{$IFNDEF FPC}{$LINE 30 "Ex01.ConfigReader.Workflow.coro.pas"}{$ENDIF}
          if LFrame^.LFut.Status = fsSucceeded then // @src Ex01.ConfigReader.Workflow.coro.pas:30:5 state=3
          begin
{$IFNDEF FPC}{$LINE 31 "Ex01.ConfigReader.Workflow.coro.pas"}{$ENDIF}
            SaveConfigSuccess(LFrame^.AInput.ResultPtr, LFrame^.LFut.Payload); // @src Ex01.ConfigReader.Workflow.coro.pas:31:7 state=3
          end
          else
          begin
{$IFNDEF FPC}{$LINE 33 "Ex01.ConfigReader.Workflow.coro.pas"}{$ENDIF}
            SaveConfigError(LFrame^.AInput.ResultPtr, LFrame^.LFut.PeekError); // @src Ex01.ConfigReader.Workflow.coro.pas:33:7 state=3
          end;
          LFrame^.State := 2;
        end;
    else
      Exit(crCompleted);
    end;
  end;
end;

function SpawnReadConfigWorkflow(const AInput: TReadConfigInput; AFinalizeCount: PInteger): TCoroHandle;
var
  LFrame: PReadConfigWorkflowFrame;
begin
  New(LFrame);
  FillChar(LFrame^, SizeOf(LFrame^), 0);
  LFrame^.State := 0;
  LFrame^.AInput := AInput;
  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  LFrame^.FinalizeCount := AFinalizeCount;
  Result := LFrame^.AInput.Scheduler.Spawn(LFrame, @Resume_ReadConfigWorkflow, @Finalize_ReadConfigWorkflow);
end;

end.
