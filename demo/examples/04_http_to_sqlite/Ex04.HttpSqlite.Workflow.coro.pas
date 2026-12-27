unit Ex04.HttpSqlite.Workflow;

interface

uses
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Ex04.HttpSqlite.AsyncOps;

{ @coroutine }
procedure HttpToSqliteWorkflow(const AInput: THttpToSqliteInput);

implementation

{ @coroutine }
procedure HttpToSqliteWorkflow(const AInput: THttpToSqliteInput);
var
  LGetFut: TCoroFuture;
  LDbFut: TCoroFuture;
begin
  LGetFut := nil;
  LDbFut := nil;
  try
    // Stage 1: fetch JSON asynchronously.
    LGetFut := StartFetchJson(AInput.Url);
    Await(LGetFut);
    if LGetFut.Status <> fsSucceeded then
    begin
      RecordPipelineError(AInput.Ctx, 'HTTP GET', LGetFut.PeekError);
      Exit;
    end;

    // Stage 2: keep LGetFut alive so its Payload stays valid while SQLite writes it.
    LDbFut := StartSaveJsonToSqlite(AInput.DbPath, AInput.SqliteDllPath, LGetFut.Payload);
    Await(LDbFut);
    if LDbFut.Status = fsSucceeded then
      RecordPipelineSuccess(AInput.Ctx, LDbFut.Payload)
    else
      RecordPipelineError(AInput.Ctx, 'SQLite', LDbFut.PeekError);
  finally
    ReleaseFuture(LDbFut);
    ReleaseFuture(LGetFut);
    FinishPipelineTask(AInput.Ctx);
  end;
end;

end.
