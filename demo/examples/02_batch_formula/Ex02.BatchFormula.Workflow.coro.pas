unit Ex02.BatchFormula.Workflow;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Ex02.BatchFormula.AsyncOps;

{ @coroutine }
procedure FormulaItemWorkflow(const AInput: TFormulaItemInput);

implementation

{ @coroutine }
procedure FormulaItemWorkflow(const AInput: TFormulaItemInput);
var
  LFut: TCoroFuture;
begin
  LFut := nil;
  try
    LFut := StartComputeFormula(AInput.Batch, AInput.Index);
    Await(LFut);
    if LFut.Status = fsSucceeded then
      RecordFormulaOk(AInput.Batch)
    else
      RecordFormulaFail(AInput.Batch, LFut.PeekError);
  finally
    ReleaseFuture(LFut);
    FinishFormulaItem(AInput.Batch);
  end;
end;

end.
