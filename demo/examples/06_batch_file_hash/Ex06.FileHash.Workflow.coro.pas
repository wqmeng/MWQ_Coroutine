unit Ex06.FileHash.Workflow;

interface

uses
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Ex06.FileHash.AsyncOps;

{ @coroutine }
procedure HashFileWorkflow(const AInput: THashFileInput);

implementation

{ @coroutine }
procedure HashFileWorkflow(const AInput: THashFileInput);
var
  LFut: TCoroFuture;
begin
  LFut := nil;
  try
    if IsHashCancelled(AInput.Batch) then
    begin
      RecordHashError(AInput.Batch, AInput.Index, 'Cancelled');
      Exit;
    end;

    LFut := StartHashFile(AInput.Batch, AInput.Index);
    Await(LFut);

    if LFut.Status = fsSucceeded then
      RecordHashSuccess(AInput.Batch, AInput.Index, LFut.Payload)
    else if LFut.Status = fsCancelled then
      RecordHashError(AInput.Batch, AInput.Index, 'Cancelled')
    else
      RecordHashError(AInput.Batch, AInput.Index, 'Hash failed');
  finally
    ReleaseFuture(LFut);
    FinishHashItem(AInput.Batch);
  end;
end;

end.
