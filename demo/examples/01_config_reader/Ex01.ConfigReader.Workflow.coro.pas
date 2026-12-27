unit Ex01.ConfigReader.Workflow;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler,
  Ex01.ConfigReader.AsyncOps;

{ @coroutine }
procedure ReadConfigWorkflow(const AInput: TReadConfigInput);

implementation

{ @coroutine }
procedure ReadConfigWorkflow(const AInput: TReadConfigInput);
var
  LFut: TCoroFuture;
begin
  LFut := nil;
  try
    // Submit async file read and suspend without blocking the owner thread.
    LFut := StartReadConfigFile(AInput.FilePath, AInput.ResultPtr^.WakeEvent);
    Await(LFut);

    if LFut.Status = fsSucceeded then
      SaveConfigSuccess(AInput.ResultPtr, LFut.Payload)
    else
      SaveConfigError(AInput.ResultPtr, LFut.PeekError);
  finally
    ReleaseFuture(LFut);
    MarkConfigDone(AInput.ResultPtr);
  end;
end;

end.
