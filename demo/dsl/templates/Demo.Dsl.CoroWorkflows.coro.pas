unit Demo.Dsl.CoroWorkflows;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Demo.Dsl.WorkerRuntime;

{ @coroutine }
procedure CoroDslSingleStage(const AInput: TDslTaskInput);

{ @coroutine }
procedure CoroDslIocpPipe(const AInput: TDslTaskInput);

{ @coroutine }
procedure CoroDslHttpTwoStage(const AInput: TDslTaskInput);

{ @coroutine }
procedure CoroDslMultiStagePipeline(const AInput: TDslTaskInput);

{ @coroutine }
procedure CoroDslCancellableTask(const AInput: TDslTaskInput);

implementation

{ @coroutine }
procedure CoroDslSingleStage(const AInput: TDslTaskInput);
var
  LFut: TCoroFuture;
begin
  LFut := nil;
  try
    LFut := DslSubmitWork(AInput.Ctx, 1);
    Await(LFut);
    if (LFut.Status = fsSucceeded) and DslStageOk(AInput.Ctx) then
      DslMarkSuccess(AInput.Ctx)
    else
      DslMarkFailure(AInput.Ctx, 'Single-stage DSL worker failed');
  finally
    DslReleaseFuture(LFut);
    DslFinishTask(AInput.Ctx);
  end;
end;

{ @coroutine }
procedure CoroDslIocpPipe(const AInput: TDslTaskInput);
var
  LFut: TCoroFuture;
begin
  LFut := nil;
  try
    LFut := DslSubmitIocpPipe(AInput.Ctx);
    Await(LFut);
    if LFut.Status = fsSucceeded then
      DslMarkSuccess(AInput.Ctx)
    else
      DslMarkFailure(AInput.Ctx, 'IOCP named-pipe read failed');
  finally
    DslReleaseFuture(LFut);
    DslFinishTask(AInput.Ctx);
  end;
end;

{ @coroutine }
procedure CoroDslHttpTwoStage(const AInput: TDslTaskInput);
var
  LFut: TCoroFuture;
begin
  LFut := nil;
  try
    // Stage 1: async HTTP GET on worker pool.
    LFut := DslSubmitWork(AInput.Ctx, 1);
    Await(LFut);
    if (LFut.Status <> fsSucceeded) or (not DslStageOk(AInput.Ctx)) then
    begin
      DslMarkFailure(AInput.Ctx, 'HTTP GET stage failed');
      Exit;
    end;
    DslReleaseFuture(LFut);

    // Stage 2: async HTTP POST after GET finishes cleanly.
    LFut := DslSubmitWork(AInput.Ctx, 2);
    Await(LFut);
    if (LFut.Status = fsSucceeded) and DslStageOk(AInput.Ctx) then
      DslMarkSuccess(AInput.Ctx)
    else
      DslMarkFailure(AInput.Ctx, 'HTTP POST stage failed');
  finally
    DslReleaseFuture(LFut);
    DslFinishTask(AInput.Ctx);
  end;
end;

{ @coroutine }
procedure CoroDslMultiStagePipeline(const AInput: TDslTaskInput);
var
  LFut: TCoroFuture;
  LStep: Integer;
  LRepeatIdx: Integer;
begin
  LFut := nil;
  try
    // Exercise for..to, case (comma + range + else), Continue, Break, and nested try..finally.
    for LStep := 1 to AInput.StageCount do
    begin
      try
        case AInput.Ctx^.ModeKind of
          0, 1:
            begin
              LFut := DslSubmitWork(AInput.Ctx, LStep);
              Await(LFut);
              DslAddScore(AInput.Ctx, 10);
            end;
          2..3:
            begin
              LFut := DslSubmitWork(AInput.Ctx, LStep + 1);
              Await(LFut);
              DslAddScore(AInput.Ctx, 20);
            end;
        else
          LFut := DslSubmitWork(AInput.Ctx, 1);
          Await(LFut);
          DslAddScore(AInput.Ctx, 5);
        end;

        if (LFut.Status <> fsSucceeded) or (not DslStageOk(AInput.Ctx)) then
        begin
          DslMarkFailure(AInput.Ctx, 'Pipeline stage failed');
          Exit;
        end;
        DslReleaseFuture(LFut);

        if LStep = 1 then
          Continue;
        if LStep >= 2 then
          Break;
      finally
        DslReleaseFuture(LFut);
        DslRecordCleanup(AInput.Ctx);
      end;
    end;

    // Exercise repeat..until across Await.
    LRepeatIdx := 0;
    repeat
      LRepeatIdx := LRepeatIdx + 1;
      LFut := DslSubmitWork(AInput.Ctx, LRepeatIdx);
      Await(LFut);
      if (LFut.Status <> fsSucceeded) or (not DslStageOk(AInput.Ctx)) then
      begin
        DslMarkFailure(AInput.Ctx, 'Pipeline repeat stage failed');
        Exit;
      end;
      DslReleaseFuture(LFut);
    until LRepeatIdx >= 1;

    DslMarkSuccess(AInput.Ctx);
  finally
    DslReleaseFuture(LFut);
    DslFinishTask(AInput.Ctx);
  end;
end;

{ @coroutine }
procedure CoroDslCancellableTask(const AInput: TDslTaskInput);
begin
  try
    Await(AInput.PresetFuture);
    if AInput.PresetFuture.Status = fsSucceeded then
      DslMarkSuccess(AInput.Ctx)
    else
      DslMarkFailure(AInput.Ctx, 'Preset future failed');
  finally
    DslFinishTask(AInput.Ctx);
  end;
end;

end.
