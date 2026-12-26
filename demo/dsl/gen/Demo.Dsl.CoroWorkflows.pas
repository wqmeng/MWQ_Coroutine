// @generated-by MWQ.Coroutine.Compiler
// Source: Demo.Dsl.CoroWorkflows.coro.pas
// @coro-opts: defines= emit-line=1 hash=561A2E0604A66AE0
unit Demo.Dsl.CoroWorkflows;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Demo.Dsl.WorkerRuntime, MWQ.Coroutine.Types, MWQ.Coroutine.Core, MWQ.Coroutine.Event;

type
  PCoroDslSingleStageFrame = ^TCoroDslSingleStageFrame;
  TCoroDslSingleStageFrame = record
    State: Integer;
    AInput: TDslTaskInput;
    LFut: TCoroFuture;
    ActiveFuture: TCoroFuture;
    ActiveSubId: TCoroSubId;
    CleanupActive: array[0..0] of Boolean;
    CleanupDone: array[0..0] of Boolean;
    FinalizeCount: PInteger;
  end;

function SpawnCoroDslSingleStage(const AInput: TDslTaskInput; AFinalizeCount: PInteger = nil): TCoroHandle;

type
  PCoroDslIocpPipeFrame = ^TCoroDslIocpPipeFrame;
  TCoroDslIocpPipeFrame = record
    State: Integer;
    AInput: TDslTaskInput;
    LFut: TCoroFuture;
    ActiveFuture: TCoroFuture;
    ActiveSubId: TCoroSubId;
    CleanupActive: array[0..0] of Boolean;
    CleanupDone: array[0..0] of Boolean;
    FinalizeCount: PInteger;
  end;

function SpawnCoroDslIocpPipe(const AInput: TDslTaskInput; AFinalizeCount: PInteger = nil): TCoroHandle;

type
  PCoroDslHttpTwoStageFrame = ^TCoroDslHttpTwoStageFrame;
  TCoroDslHttpTwoStageFrame = record
    State: Integer;
    AInput: TDslTaskInput;
    LFut: TCoroFuture;
    ActiveFuture: TCoroFuture;
    ActiveSubId: TCoroSubId;
    CleanupActive: array[0..0] of Boolean;
    CleanupDone: array[0..0] of Boolean;
    FinalizeCount: PInteger;
  end;

function SpawnCoroDslHttpTwoStage(const AInput: TDslTaskInput; AFinalizeCount: PInteger = nil): TCoroHandle;

type
  PCoroDslMultiStagePipelineFrame = ^TCoroDslMultiStagePipelineFrame;
  TCoroDslMultiStagePipelineFrame = record
    State: Integer;
    AInput: TDslTaskInput;
    LFut: TCoroFuture;
    LStep: Integer;
    LRepeatIdx: Integer;
    _ForEnd_0: Integer;
    ActiveFuture: TCoroFuture;
    ActiveSubId: TCoroSubId;
    CleanupActive: array[0..1] of Boolean;
    CleanupDone: array[0..1] of Boolean;
    FinalizeCount: PInteger;
  end;

function SpawnCoroDslMultiStagePipeline(const AInput: TDslTaskInput; AFinalizeCount: PInteger = nil): TCoroHandle;

type
  PCoroDslCancellableTaskFrame = ^TCoroDslCancellableTaskFrame;
  TCoroDslCancellableTaskFrame = record
    State: Integer;
    AInput: TDslTaskInput;
    ActiveFuture: TCoroFuture;
    ActiveSubId: TCoroSubId;
    CleanupActive: array[0..0] of Boolean;
    CleanupDone: array[0..0] of Boolean;
    FinalizeCount: PInteger;
  end;

function SpawnCoroDslCancellableTask(const AInput: TDslTaskInput; AFinalizeCount: PInteger = nil): TCoroHandle;

implementation

procedure ClearActiveSub_CoroDslSingleStage(AFrame: PCoroDslSingleStageFrame);
begin
  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then
    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);
  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  AFrame^.ActiveFuture := nil;
end;

procedure RunCleanup_CoroDslSingleStage_0(AFrame: PCoroDslSingleStageFrame);
begin
  if AFrame^.CleanupActive[0] and (not AFrame^.CleanupDone[0]) then
  begin
    AFrame^.CleanupDone[0] := True;
    AFrame^.CleanupActive[0] := False;
{$IFNDEF FPC}{$LINE 46 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
    DslReleaseFuture(AFrame^.LFut); // @src Demo.Dsl.CoroWorkflows.coro.pas:46:5 state=-1
{$IFNDEF FPC}{$LINE 47 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
    DslFinishTask(AFrame^.AInput.Ctx); // @src Demo.Dsl.CoroWorkflows.coro.pas:47:5 state=-1
  end;
end;

procedure RunAllCleanups_CoroDslSingleStage(AFrame: PCoroDslSingleStageFrame);
begin
  RunCleanup_CoroDslSingleStage_0(AFrame);
end;

procedure Finalize_CoroDslSingleStage(AFrame: Pointer);
var LFrame: PCoroDslSingleStageFrame;
begin
  LFrame := PCoroDslSingleStageFrame(AFrame);
  ClearActiveSub_CoroDslSingleStage(LFrame);
  RunAllCleanups_CoroDslSingleStage(LFrame);
  if LFrame^.FinalizeCount <> nil then
    Inc(LFrame^.FinalizeCount^);
  Dispose(LFrame);
end;

function Resume_CoroDslSingleStage(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PCoroDslSingleStageFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PCoroDslSingleStageFrame(AFrame);
  if ACtx^.CancelRequested then
  begin
    ClearActiveSub_CoroDslSingleStage(LFrame);
    RunAllCleanups_CoroDslSingleStage(LFrame);
    Exit(crCancelled);
  end;
  while True do
  begin
    case LFrame^.State of
      0:
        begin
{$IFNDEF FPC}{$LINE 37 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LFut := nil; // @src Demo.Dsl.CoroWorkflows.coro.pas:37:3 state=0
          LFrame^.CleanupDone[0] := False;
{$IFNDEF FPC}{$LINE 38 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.CleanupActive[0] := True; // @src Demo.Dsl.CoroWorkflows.coro.pas:38:3 state=0
          LFrame^.State := 1;
        end;
      1:
        begin
{$IFNDEF FPC}{$LINE 39 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LFut := DslSubmitWork(LFrame^.AInput.Ctx, 1); // @src Demo.Dsl.CoroWorkflows.coro.pas:39:5 state=1
{$IFNDEF FPC}{$LINE 40 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Demo.Dsl.CoroWorkflows.coro.pas:40:5 state=1
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 3;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      2:
        begin
          RunCleanup_CoroDslSingleStage_0(LFrame);
          LFrame^.State := -1;
          Exit(crCompleted);
        end;
      3:
        begin
          ClearActiveSub_CoroDslSingleStage(LFrame);
{$IFNDEF FPC}{$LINE 41 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if (LFrame^.LFut.Status = fsSucceeded) and DslStageOk(LFrame^.AInput.Ctx) then // @src Demo.Dsl.CoroWorkflows.coro.pas:41:5 state=3
          begin
{$IFNDEF FPC}{$LINE 42 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
            DslMarkSuccess(LFrame^.AInput.Ctx); // @src Demo.Dsl.CoroWorkflows.coro.pas:42:7 state=3
          end
          else
          begin
{$IFNDEF FPC}{$LINE 44 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
            DslMarkFailure(LFrame^.AInput.Ctx, 'Single-stage DSL worker failed'); // @src Demo.Dsl.CoroWorkflows.coro.pas:44:7 state=3
          end;
          LFrame^.State := 2;
        end;
    else
      Exit(crCompleted);
    end;
  end;
end;

function SpawnCoroDslSingleStage(const AInput: TDslTaskInput; AFinalizeCount: PInteger): TCoroHandle;
var
  LFrame: PCoroDslSingleStageFrame;
begin
  New(LFrame);
  FillChar(LFrame^, SizeOf(LFrame^), 0);
  LFrame^.State := 0;
  LFrame^.AInput := AInput;
  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  LFrame^.FinalizeCount := AFinalizeCount;
  Result := LFrame^.AInput.Scheduler.Spawn(LFrame, @Resume_CoroDslSingleStage, @Finalize_CoroDslSingleStage);
end;

procedure ClearActiveSub_CoroDslIocpPipe(AFrame: PCoroDslIocpPipeFrame);
begin
  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then
    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);
  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  AFrame^.ActiveFuture := nil;
end;

procedure RunCleanup_CoroDslIocpPipe_0(AFrame: PCoroDslIocpPipeFrame);
begin
  if AFrame^.CleanupActive[0] and (not AFrame^.CleanupDone[0]) then
  begin
    AFrame^.CleanupDone[0] := True;
    AFrame^.CleanupActive[0] := False;
{$IFNDEF FPC}{$LINE 65 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
    DslReleaseFuture(AFrame^.LFut); // @src Demo.Dsl.CoroWorkflows.coro.pas:65:5 state=-1
{$IFNDEF FPC}{$LINE 66 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
    DslFinishTask(AFrame^.AInput.Ctx); // @src Demo.Dsl.CoroWorkflows.coro.pas:66:5 state=-1
  end;
end;

procedure RunAllCleanups_CoroDslIocpPipe(AFrame: PCoroDslIocpPipeFrame);
begin
  RunCleanup_CoroDslIocpPipe_0(AFrame);
end;

procedure Finalize_CoroDslIocpPipe(AFrame: Pointer);
var LFrame: PCoroDslIocpPipeFrame;
begin
  LFrame := PCoroDslIocpPipeFrame(AFrame);
  ClearActiveSub_CoroDslIocpPipe(LFrame);
  RunAllCleanups_CoroDslIocpPipe(LFrame);
  if LFrame^.FinalizeCount <> nil then
    Inc(LFrame^.FinalizeCount^);
  Dispose(LFrame);
end;

function Resume_CoroDslIocpPipe(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PCoroDslIocpPipeFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PCoroDslIocpPipeFrame(AFrame);
  if ACtx^.CancelRequested then
  begin
    ClearActiveSub_CoroDslIocpPipe(LFrame);
    RunAllCleanups_CoroDslIocpPipe(LFrame);
    Exit(crCancelled);
  end;
  while True do
  begin
    case LFrame^.State of
      0:
        begin
{$IFNDEF FPC}{$LINE 56 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LFut := nil; // @src Demo.Dsl.CoroWorkflows.coro.pas:56:3 state=0
          LFrame^.CleanupDone[0] := False;
{$IFNDEF FPC}{$LINE 57 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.CleanupActive[0] := True; // @src Demo.Dsl.CoroWorkflows.coro.pas:57:3 state=0
          LFrame^.State := 1;
        end;
      1:
        begin
{$IFNDEF FPC}{$LINE 58 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LFut := DslSubmitIocpPipe(LFrame^.AInput.Ctx); // @src Demo.Dsl.CoroWorkflows.coro.pas:58:5 state=1
{$IFNDEF FPC}{$LINE 59 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Demo.Dsl.CoroWorkflows.coro.pas:59:5 state=1
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 3;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      2:
        begin
          RunCleanup_CoroDslIocpPipe_0(LFrame);
          LFrame^.State := -1;
          Exit(crCompleted);
        end;
      3:
        begin
          ClearActiveSub_CoroDslIocpPipe(LFrame);
{$IFNDEF FPC}{$LINE 60 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if LFrame^.LFut.Status = fsSucceeded then // @src Demo.Dsl.CoroWorkflows.coro.pas:60:5 state=3
          begin
{$IFNDEF FPC}{$LINE 61 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
            DslMarkSuccess(LFrame^.AInput.Ctx); // @src Demo.Dsl.CoroWorkflows.coro.pas:61:7 state=3
          end
          else
          begin
{$IFNDEF FPC}{$LINE 63 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
            DslMarkFailure(LFrame^.AInput.Ctx, 'IOCP named-pipe read failed'); // @src Demo.Dsl.CoroWorkflows.coro.pas:63:7 state=3
          end;
          LFrame^.State := 2;
        end;
    else
      Exit(crCompleted);
    end;
  end;
end;

function SpawnCoroDslIocpPipe(const AInput: TDslTaskInput; AFinalizeCount: PInteger): TCoroHandle;
var
  LFrame: PCoroDslIocpPipeFrame;
begin
  New(LFrame);
  FillChar(LFrame^, SizeOf(LFrame^), 0);
  LFrame^.State := 0;
  LFrame^.AInput := AInput;
  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  LFrame^.FinalizeCount := AFinalizeCount;
  Result := LFrame^.AInput.Scheduler.Spawn(LFrame, @Resume_CoroDslIocpPipe, @Finalize_CoroDslIocpPipe);
end;

procedure ClearActiveSub_CoroDslHttpTwoStage(AFrame: PCoroDslHttpTwoStageFrame);
begin
  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then
    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);
  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  AFrame^.ActiveFuture := nil;
end;

procedure RunCleanup_CoroDslHttpTwoStage_0(AFrame: PCoroDslHttpTwoStageFrame);
begin
  if AFrame^.CleanupActive[0] and (not AFrame^.CleanupDone[0]) then
  begin
    AFrame^.CleanupDone[0] := True;
    AFrame^.CleanupActive[0] := False;
{$IFNDEF FPC}{$LINE 95 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
    DslReleaseFuture(AFrame^.LFut); // @src Demo.Dsl.CoroWorkflows.coro.pas:95:5 state=-1
{$IFNDEF FPC}{$LINE 96 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
    DslFinishTask(AFrame^.AInput.Ctx); // @src Demo.Dsl.CoroWorkflows.coro.pas:96:5 state=-1
  end;
end;

procedure RunAllCleanups_CoroDslHttpTwoStage(AFrame: PCoroDslHttpTwoStageFrame);
begin
  RunCleanup_CoroDslHttpTwoStage_0(AFrame);
end;

procedure Finalize_CoroDslHttpTwoStage(AFrame: Pointer);
var LFrame: PCoroDslHttpTwoStageFrame;
begin
  LFrame := PCoroDslHttpTwoStageFrame(AFrame);
  ClearActiveSub_CoroDslHttpTwoStage(LFrame);
  RunAllCleanups_CoroDslHttpTwoStage(LFrame);
  if LFrame^.FinalizeCount <> nil then
    Inc(LFrame^.FinalizeCount^);
  Dispose(LFrame);
end;

function Resume_CoroDslHttpTwoStage(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PCoroDslHttpTwoStageFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PCoroDslHttpTwoStageFrame(AFrame);
  if ACtx^.CancelRequested then
  begin
    ClearActiveSub_CoroDslHttpTwoStage(LFrame);
    RunAllCleanups_CoroDslHttpTwoStage(LFrame);
    Exit(crCancelled);
  end;
  while True do
  begin
    case LFrame^.State of
      0:
        begin
{$IFNDEF FPC}{$LINE 75 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LFut := nil; // @src Demo.Dsl.CoroWorkflows.coro.pas:75:3 state=0
          LFrame^.CleanupDone[0] := False;
{$IFNDEF FPC}{$LINE 76 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.CleanupActive[0] := True; // @src Demo.Dsl.CoroWorkflows.coro.pas:76:3 state=0
          LFrame^.State := 1;
        end;
      1:
        begin
{$IFNDEF FPC}{$LINE 78 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LFut := DslSubmitWork(LFrame^.AInput.Ctx, 1); // @src Demo.Dsl.CoroWorkflows.coro.pas:78:5 state=1
{$IFNDEF FPC}{$LINE 79 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Demo.Dsl.CoroWorkflows.coro.pas:79:5 state=1
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 3;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      2:
        begin
          RunCleanup_CoroDslHttpTwoStage_0(LFrame);
          LFrame^.State := -1;
          Exit(crCompleted);
        end;
      3:
        begin
          ClearActiveSub_CoroDslHttpTwoStage(LFrame);
{$IFNDEF FPC}{$LINE 80 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if (LFrame^.LFut.Status <> fsSucceeded) or not DslStageOk(LFrame^.AInput.Ctx) then // @src Demo.Dsl.CoroWorkflows.coro.pas:80:5 state=3
            LFrame^.State := 4
          else
            LFrame^.State := 5;
        end;
      4:
        begin
{$IFNDEF FPC}{$LINE 82 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          DslMarkFailure(LFrame^.AInput.Ctx, 'HTTP GET stage failed'); // @src Demo.Dsl.CoroWorkflows.coro.pas:82:7 state=4
          RunCleanup_CoroDslHttpTwoStage_0(LFrame);
{$IFNDEF FPC}{$LINE 83 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.State := -1; // @src Demo.Dsl.CoroWorkflows.coro.pas:83:7 state=4
          Exit(crCompleted);
        end;
      5:
        begin
{$IFNDEF FPC}{$LINE 85 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          DslReleaseFuture(LFrame^.LFut); // @src Demo.Dsl.CoroWorkflows.coro.pas:85:5 state=5
{$IFNDEF FPC}{$LINE 88 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LFut := DslSubmitWork(LFrame^.AInput.Ctx, 2); // @src Demo.Dsl.CoroWorkflows.coro.pas:88:5 state=5
{$IFNDEF FPC}{$LINE 89 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Demo.Dsl.CoroWorkflows.coro.pas:89:5 state=5
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 6;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      6:
        begin
          ClearActiveSub_CoroDslHttpTwoStage(LFrame);
{$IFNDEF FPC}{$LINE 90 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if (LFrame^.LFut.Status = fsSucceeded) and DslStageOk(LFrame^.AInput.Ctx) then // @src Demo.Dsl.CoroWorkflows.coro.pas:90:5 state=6
          begin
{$IFNDEF FPC}{$LINE 91 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
            DslMarkSuccess(LFrame^.AInput.Ctx); // @src Demo.Dsl.CoroWorkflows.coro.pas:91:7 state=6
          end
          else
          begin
{$IFNDEF FPC}{$LINE 93 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
            DslMarkFailure(LFrame^.AInput.Ctx, 'HTTP POST stage failed'); // @src Demo.Dsl.CoroWorkflows.coro.pas:93:7 state=6
          end;
          LFrame^.State := 2;
        end;
    else
      Exit(crCompleted);
    end;
  end;
end;

function SpawnCoroDslHttpTwoStage(const AInput: TDslTaskInput; AFinalizeCount: PInteger): TCoroHandle;
var
  LFrame: PCoroDslHttpTwoStageFrame;
begin
  New(LFrame);
  FillChar(LFrame^, SizeOf(LFrame^), 0);
  LFrame^.State := 0;
  LFrame^.AInput := AInput;
  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  LFrame^.FinalizeCount := AFinalizeCount;
  Result := LFrame^.AInput.Scheduler.Spawn(LFrame, @Resume_CoroDslHttpTwoStage, @Finalize_CoroDslHttpTwoStage);
end;

procedure ClearActiveSub_CoroDslMultiStagePipeline(AFrame: PCoroDslMultiStagePipelineFrame);
begin
  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then
    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);
  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  AFrame^.ActiveFuture := nil;
end;

procedure RunCleanup_CoroDslMultiStagePipeline_0(AFrame: PCoroDslMultiStagePipelineFrame);
begin
  if AFrame^.CleanupActive[0] and (not AFrame^.CleanupDone[0]) then
  begin
    AFrame^.CleanupDone[0] := True;
    AFrame^.CleanupActive[0] := False;
{$IFNDEF FPC}{$LINE 165 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
    DslReleaseFuture(AFrame^.LFut); // @src Demo.Dsl.CoroWorkflows.coro.pas:165:5 state=-1
{$IFNDEF FPC}{$LINE 166 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
    DslFinishTask(AFrame^.AInput.Ctx); // @src Demo.Dsl.CoroWorkflows.coro.pas:166:5 state=-1
  end;
end;

procedure RunCleanup_CoroDslMultiStagePipeline_1(AFrame: PCoroDslMultiStagePipelineFrame);
begin
  if AFrame^.CleanupActive[1] and (not AFrame^.CleanupDone[1]) then
  begin
    AFrame^.CleanupDone[1] := True;
    AFrame^.CleanupActive[1] := False;
{$IFNDEF FPC}{$LINE 144 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
    DslReleaseFuture(AFrame^.LFut); // @src Demo.Dsl.CoroWorkflows.coro.pas:144:9 state=-1
{$IFNDEF FPC}{$LINE 145 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
    DslRecordCleanup(AFrame^.AInput.Ctx); // @src Demo.Dsl.CoroWorkflows.coro.pas:145:9 state=-1
  end;
end;

procedure RunAllCleanups_CoroDslMultiStagePipeline(AFrame: PCoroDslMultiStagePipelineFrame);
begin
  RunCleanup_CoroDslMultiStagePipeline_1(AFrame);
  RunCleanup_CoroDslMultiStagePipeline_0(AFrame);
end;

procedure Finalize_CoroDslMultiStagePipeline(AFrame: Pointer);
var LFrame: PCoroDslMultiStagePipelineFrame;
begin
  LFrame := PCoroDslMultiStagePipelineFrame(AFrame);
  ClearActiveSub_CoroDslMultiStagePipeline(LFrame);
  RunAllCleanups_CoroDslMultiStagePipeline(LFrame);
  if LFrame^.FinalizeCount <> nil then
    Inc(LFrame^.FinalizeCount^);
  Dispose(LFrame);
end;

function Resume_CoroDslMultiStagePipeline(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PCoroDslMultiStagePipelineFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PCoroDslMultiStagePipelineFrame(AFrame);
  if ACtx^.CancelRequested then
  begin
    ClearActiveSub_CoroDslMultiStagePipeline(LFrame);
    RunAllCleanups_CoroDslMultiStagePipeline(LFrame);
    Exit(crCancelled);
  end;
  while True do
  begin
    case LFrame^.State of
      0:
        begin
{$IFNDEF FPC}{$LINE 107 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LFut := nil; // @src Demo.Dsl.CoroWorkflows.coro.pas:107:3 state=0
          LFrame^.CleanupDone[0] := False;
{$IFNDEF FPC}{$LINE 108 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.CleanupActive[0] := True; // @src Demo.Dsl.CoroWorkflows.coro.pas:108:3 state=0
          LFrame^.State := 1;
        end;
      1:
        begin
{$IFNDEF FPC}{$LINE 110 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LStep := 1; // @src Demo.Dsl.CoroWorkflows.coro.pas:110:5 state=1
          LFrame^._ForEnd_0 := LFrame^.AInput.StageCount;
          if LFrame^.LStep <= LFrame^._ForEnd_0 then
            LFrame^.State := 3
          else
            LFrame^.State := 5;
        end;
      2:
        begin
          RunCleanup_CoroDslMultiStagePipeline_0(LFrame);
          LFrame^.State := -1;
          Exit(crCompleted);
        end;
      3:
        begin
          LFrame^.CleanupDone[1] := False;
{$IFNDEF FPC}{$LINE 112 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.CleanupActive[1] := True; // @src Demo.Dsl.CoroWorkflows.coro.pas:112:7 state=3
          LFrame^.State := 6;
        end;
      4:
        begin
          if LFrame^.LStep < LFrame^._ForEnd_0 then
          begin
            Inc(LFrame^.LStep);
            LFrame^.State := 3;
          end
          else
            LFrame^.State := 5;
        end;
      5:
        begin
{$IFNDEF FPC}{$LINE 150 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LRepeatIdx := 0; // @src Demo.Dsl.CoroWorkflows.coro.pas:150:5 state=5
          LFrame^.State := 21;
        end;
      6:
        begin
{$IFNDEF FPC}{$LINE 113 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          case LFrame^.AInput.Ctx^.ModeKind of // @src Demo.Dsl.CoroWorkflows.coro.pas:113:9 state=6
            0, 1: LFrame^.State := 8;
            2..3: LFrame^.State := 9;
          else
            LFrame^.State := 11;
          end;
        end;
      7:
        begin
          RunCleanup_CoroDslMultiStagePipeline_1(LFrame);
          LFrame^.State := 4;
        end;
      8:
        begin
{$IFNDEF FPC}{$LINE 116 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LFut := DslSubmitWork(LFrame^.AInput.Ctx, LFrame^.LStep); // @src Demo.Dsl.CoroWorkflows.coro.pas:116:15 state=8
{$IFNDEF FPC}{$LINE 117 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Demo.Dsl.CoroWorkflows.coro.pas:117:15 state=8
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 12;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      9:
        begin
{$IFNDEF FPC}{$LINE 122 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LFut := DslSubmitWork(LFrame^.AInput.Ctx, LFrame^.LStep + 1); // @src Demo.Dsl.CoroWorkflows.coro.pas:122:15 state=9
{$IFNDEF FPC}{$LINE 123 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Demo.Dsl.CoroWorkflows.coro.pas:123:15 state=9
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 13;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      10:
        begin
{$IFNDEF FPC}{$LINE 132 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if (LFrame^.LFut.Status <> fsSucceeded) or not DslStageOk(LFrame^.AInput.Ctx) then // @src Demo.Dsl.CoroWorkflows.coro.pas:132:9 state=10
            LFrame^.State := 15
          else
            LFrame^.State := 16;
        end;
      11:
        begin
{$IFNDEF FPC}{$LINE 127 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LFut := DslSubmitWork(LFrame^.AInput.Ctx, 1); // @src Demo.Dsl.CoroWorkflows.coro.pas:127:11 state=11
{$IFNDEF FPC}{$LINE 128 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Demo.Dsl.CoroWorkflows.coro.pas:128:11 state=11
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 14;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      12:
        begin
          ClearActiveSub_CoroDslMultiStagePipeline(LFrame);
{$IFNDEF FPC}{$LINE 118 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          DslAddScore(LFrame^.AInput.Ctx, 10); // @src Demo.Dsl.CoroWorkflows.coro.pas:118:15 state=12
          LFrame^.State := 10;
        end;
      13:
        begin
          ClearActiveSub_CoroDslMultiStagePipeline(LFrame);
{$IFNDEF FPC}{$LINE 124 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          DslAddScore(LFrame^.AInput.Ctx, 20); // @src Demo.Dsl.CoroWorkflows.coro.pas:124:15 state=13
          LFrame^.State := 10;
        end;
      14:
        begin
          ClearActiveSub_CoroDslMultiStagePipeline(LFrame);
{$IFNDEF FPC}{$LINE 129 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          DslAddScore(LFrame^.AInput.Ctx, 5); // @src Demo.Dsl.CoroWorkflows.coro.pas:129:11 state=14
          LFrame^.State := 10;
        end;
      15:
        begin
{$IFNDEF FPC}{$LINE 134 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          DslMarkFailure(LFrame^.AInput.Ctx, 'Pipeline stage failed'); // @src Demo.Dsl.CoroWorkflows.coro.pas:134:11 state=15
          RunCleanup_CoroDslMultiStagePipeline_1(LFrame);
          RunCleanup_CoroDslMultiStagePipeline_0(LFrame);
{$IFNDEF FPC}{$LINE 135 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.State := -1; // @src Demo.Dsl.CoroWorkflows.coro.pas:135:11 state=15
          Exit(crCompleted);
        end;
      16:
        begin
{$IFNDEF FPC}{$LINE 137 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          DslReleaseFuture(LFrame^.LFut); // @src Demo.Dsl.CoroWorkflows.coro.pas:137:9 state=16
{$IFNDEF FPC}{$LINE 139 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if LFrame^.LStep = 1 then // @src Demo.Dsl.CoroWorkflows.coro.pas:139:9 state=16
            LFrame^.State := 17
          else
            LFrame^.State := 18;
        end;
      17:
        begin
          RunCleanup_CoroDslMultiStagePipeline_1(LFrame);
{$IFNDEF FPC}{$LINE 140 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.State := 4; // @src Demo.Dsl.CoroWorkflows.coro.pas:140:11 state=17
        end;
      18:
        begin
{$IFNDEF FPC}{$LINE 141 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if LFrame^.LStep >= 2 then // @src Demo.Dsl.CoroWorkflows.coro.pas:141:9 state=18
            LFrame^.State := 19
          else
            LFrame^.State := 20;
        end;
      19:
        begin
          RunCleanup_CoroDslMultiStagePipeline_1(LFrame);
{$IFNDEF FPC}{$LINE 142 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.State := 5; // @src Demo.Dsl.CoroWorkflows.coro.pas:142:11 state=19
        end;
      20:
        begin
          LFrame^.State := 7;
        end;
      21:
        begin
{$IFNDEF FPC}{$LINE 152 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LRepeatIdx := LFrame^.LRepeatIdx + 1; // @src Demo.Dsl.CoroWorkflows.coro.pas:152:7 state=21
{$IFNDEF FPC}{$LINE 153 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.LFut := DslSubmitWork(LFrame^.AInput.Ctx, LFrame^.LRepeatIdx); // @src Demo.Dsl.CoroWorkflows.coro.pas:153:7 state=21
{$IFNDEF FPC}{$LINE 154 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Demo.Dsl.CoroWorkflows.coro.pas:154:7 state=21
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.LFut;
          LFrame^.State := 24;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      22:
        begin
{$IFNDEF FPC}{$LINE 151 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if LFrame^.LRepeatIdx >= 1 then // @src Demo.Dsl.CoroWorkflows.coro.pas:151:5 state=22
            LFrame^.State := 23
          else
            LFrame^.State := 21;
        end;
      23:
        begin
{$IFNDEF FPC}{$LINE 163 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          DslMarkSuccess(LFrame^.AInput.Ctx); // @src Demo.Dsl.CoroWorkflows.coro.pas:163:5 state=23
          LFrame^.State := 2;
        end;
      24:
        begin
          ClearActiveSub_CoroDslMultiStagePipeline(LFrame);
{$IFNDEF FPC}{$LINE 155 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if (LFrame^.LFut.Status <> fsSucceeded) or not DslStageOk(LFrame^.AInput.Ctx) then // @src Demo.Dsl.CoroWorkflows.coro.pas:155:7 state=24
            LFrame^.State := 25
          else
            LFrame^.State := 26;
        end;
      25:
        begin
{$IFNDEF FPC}{$LINE 157 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          DslMarkFailure(LFrame^.AInput.Ctx, 'Pipeline repeat stage failed'); // @src Demo.Dsl.CoroWorkflows.coro.pas:157:9 state=25
          RunCleanup_CoroDslMultiStagePipeline_0(LFrame);
{$IFNDEF FPC}{$LINE 158 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.State := -1; // @src Demo.Dsl.CoroWorkflows.coro.pas:158:9 state=25
          Exit(crCompleted);
        end;
      26:
        begin
{$IFNDEF FPC}{$LINE 160 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          DslReleaseFuture(LFrame^.LFut); // @src Demo.Dsl.CoroWorkflows.coro.pas:160:7 state=26
          LFrame^.State := 22;
        end;
    else
      Exit(crCompleted);
    end;
  end;
end;

function SpawnCoroDslMultiStagePipeline(const AInput: TDslTaskInput; AFinalizeCount: PInteger): TCoroHandle;
var
  LFrame: PCoroDslMultiStagePipelineFrame;
begin
  New(LFrame);
  FillChar(LFrame^, SizeOf(LFrame^), 0);
  LFrame^.State := 0;
  LFrame^.AInput := AInput;
  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  LFrame^.FinalizeCount := AFinalizeCount;
  Result := LFrame^.AInput.Scheduler.Spawn(LFrame, @Resume_CoroDslMultiStagePipeline, @Finalize_CoroDslMultiStagePipeline);
end;

procedure ClearActiveSub_CoroDslCancellableTask(AFrame: PCoroDslCancellableTaskFrame);
begin
  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then
    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);
  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  AFrame^.ActiveFuture := nil;
end;

procedure RunCleanup_CoroDslCancellableTask_0(AFrame: PCoroDslCancellableTaskFrame);
begin
  if AFrame^.CleanupActive[0] and (not AFrame^.CleanupDone[0]) then
  begin
    AFrame^.CleanupDone[0] := True;
    AFrame^.CleanupActive[0] := False;
{$IFNDEF FPC}{$LINE 180 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
    DslFinishTask(AFrame^.AInput.Ctx); // @src Demo.Dsl.CoroWorkflows.coro.pas:180:5 state=-1
  end;
end;

procedure RunAllCleanups_CoroDslCancellableTask(AFrame: PCoroDslCancellableTaskFrame);
begin
  RunCleanup_CoroDslCancellableTask_0(AFrame);
end;

procedure Finalize_CoroDslCancellableTask(AFrame: Pointer);
var LFrame: PCoroDslCancellableTaskFrame;
begin
  LFrame := PCoroDslCancellableTaskFrame(AFrame);
  ClearActiveSub_CoroDslCancellableTask(LFrame);
  RunAllCleanups_CoroDslCancellableTask(LFrame);
  if LFrame^.FinalizeCount <> nil then
    Inc(LFrame^.FinalizeCount^);
  Dispose(LFrame);
end;

function Resume_CoroDslCancellableTask(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;
var
  LFrame: PCoroDslCancellableTaskFrame;
  LToken: TCoroWaitToken;
begin
  LFrame := PCoroDslCancellableTaskFrame(AFrame);
  if ACtx^.CancelRequested then
  begin
    ClearActiveSub_CoroDslCancellableTask(LFrame);
    RunAllCleanups_CoroDslCancellableTask(LFrame);
    Exit(crCancelled);
  end;
  while True do
  begin
    case LFrame^.State of
      0:
        begin
          LFrame^.CleanupDone[0] := False;
{$IFNDEF FPC}{$LINE 173 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          LFrame^.CleanupActive[0] := True; // @src Demo.Dsl.CoroWorkflows.coro.pas:173:3 state=0
          LFrame^.State := 1;
        end;
      1:
        begin
{$IFNDEF FPC}{$LINE 174 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if not LFrame^.AInput.Scheduler.BeginWait(ACtx^.Handle, LToken) then // @src Demo.Dsl.CoroWorkflows.coro.pas:174:5 state=1
            Exit(crFailed);
          LFrame^.ActiveFuture := LFrame^.AInput.PresetFuture;
          LFrame^.State := 3;
          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(LFrame^.AInput.Scheduler, LToken);
          Exit(crSuspended);
        end;
      2:
        begin
          RunCleanup_CoroDslCancellableTask_0(LFrame);
          LFrame^.State := -1;
          Exit(crCompleted);
        end;
      3:
        begin
          ClearActiveSub_CoroDslCancellableTask(LFrame);
{$IFNDEF FPC}{$LINE 175 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
          if LFrame^.AInput.PresetFuture.Status = fsSucceeded then // @src Demo.Dsl.CoroWorkflows.coro.pas:175:5 state=3
          begin
{$IFNDEF FPC}{$LINE 176 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
            DslMarkSuccess(LFrame^.AInput.Ctx); // @src Demo.Dsl.CoroWorkflows.coro.pas:176:7 state=3
          end
          else
          begin
{$IFNDEF FPC}{$LINE 178 "Demo.Dsl.CoroWorkflows.coro.pas"}{$ENDIF}
            DslMarkFailure(LFrame^.AInput.Ctx, 'Preset future failed'); // @src Demo.Dsl.CoroWorkflows.coro.pas:178:7 state=3
          end;
          LFrame^.State := 2;
        end;
    else
      Exit(crCompleted);
    end;
  end;
end;

function SpawnCoroDslCancellableTask(const AInput: TDslTaskInput; AFinalizeCount: PInteger): TCoroHandle;
var
  LFrame: PCoroDslCancellableTaskFrame;
begin
  New(LFrame);
  FillChar(LFrame^, SizeOf(LFrame^), 0);
  LFrame^.State := 0;
  LFrame^.AInput := AInput;
  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;
  LFrame^.FinalizeCount := AFinalizeCount;
  Result := LFrame^.AInput.Scheduler.Spawn(LFrame, @Resume_CoroDslCancellableTask, @Finalize_CoroDslCancellableTask);
end;

end.
