unit Ex05.BatchSort.Workflow;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Ex05.BatchSort.AsyncOps;

{ @coroutine }
procedure SortChunkWorkflow(const AInput: TSortChunkInput);

implementation

{ @coroutine }
procedure SortChunkWorkflow(const AInput: TSortChunkInput);
var
  LFut: TCoroFuture;
begin
  LFut := nil;
  try
    LFut := StartSortChunk(AInput.Batch, AInput.ChunkIndex);
    Await(LFut);
    if LFut.Status = fsSucceeded then
      RecordSortOk(AInput.Batch)
    else
      RecordSortFail(AInput.Batch, LFut.PeekError);
  finally
    ReleaseFuture(LFut);
    FinishSortChunk(AInput.Batch);
  end;
end;

end.
