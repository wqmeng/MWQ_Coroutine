unit Ex03.HttpRetry.Workflow;

interface

uses
  System.SysUtils,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Ex03.HttpRetry.AsyncOps;

{ @coroutine }
procedure HttpRetryWorkflow(const AInput: THttpRetryInput);

implementation

{ @coroutine }
procedure HttpRetryWorkflow(const AInput: THttpRetryInput);
var
  LFut: TCoroFuture;
  LAttempt: Integer;
begin
  LFut := nil;
  try
    for LAttempt := 1 to AInput.MaxRetry do
    begin
      if IsRetryCancelled(AInput.Ctx) then
      begin
        SaveRetryFailure(AInput.Ctx, 'Cancelled by user');
        Exit;
      end;

      LogRetryStep(AInput.Ctx, Format('Attempt %d/%d -> %s',
        [LAttempt, AInput.MaxRetry, AInput.Url]));
      LFut := StartHttpGetAttempt(AInput.Url, LAttempt, AInput.SimulateFailCount,
        @AInput.Ctx^.CancelFlag, 0, 0);
      Await(LFut);

      if IsRetryCancelled(AInput.Ctx) or (LFut.Status = fsCancelled) then
      begin
        SaveRetryFailure(AInput.Ctx, 'Cancelled by user');
        Exit;
      end;

      if LFut.Status = fsSucceeded then
      begin
        SaveRetrySuccess(AInput.Ctx, LAttempt, LFut.Payload);
        LogRetryStep(AInput.Ctx, Format('Succeeded on attempt %d', [LAttempt]));
        Exit;
      end;

      LogRetryStep(AInput.Ctx, Format('Attempt %d failed, retrying...', [LAttempt]));
      ReleaseFuture(LFut);
    end;

    SaveRetryFailure(AInput.Ctx, 'All retry attempts failed');
  finally
    ReleaseFuture(LFut);
    FinishRetryTask(AInput.Ctx);
  end;
end;

end.
