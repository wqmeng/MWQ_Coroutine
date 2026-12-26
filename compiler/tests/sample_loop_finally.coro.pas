unit Sample.Coro.LoopFinally;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler;

type
  TSampleTraceProc = procedure(const AEvent: string; AUserData: Pointer);

  TSampleLoopInput = record
    Scheduler: TCoroScheduler;
    Futures: array[0..2] of TCoroFuture;
    Count: Integer;
    Trace: TSampleTraceProc;
    UserData: Pointer;
  end;

{ @coroutine }
procedure RunSampleLoopFinally(const AInput: TSampleLoopInput);

implementation

{ @coroutine }
procedure RunSampleLoopFinally(const AInput: TSampleLoopInput);
var
  LIndex: Integer;
  LTotal: Integer;
  LTag: string;
begin
  LIndex := 0;
  LTotal := 0;
  {$IFDEF FPC}
  LTag := 'fpc';
  {$ELSE}
  LTag := 'delphi';
  {$ENDIF}
  AInput.Trace('enter:' + LTag, AInput.UserData);
  try
    while LIndex < AInput.Count do
    begin
      AInput.Trace('before_wait', AInput.UserData);
      Await(AInput.Futures[LIndex]);
      if AInput.Futures[LIndex].Status = fsSucceeded then
        LTotal := LTotal + (LIndex + 1) * 10
      else
        LTotal := LTotal - 1;
      AInput.Trace('after_wait', AInput.UserData);
      LIndex := LIndex + 1;
    end;
    if LTotal > 0 then
      AInput.Trace('positive', AInput.UserData)
    else
      AInput.Trace('non_positive', AInput.UserData);
  finally
    AInput.Trace('cleanup', AInput.UserData);
  end;
  AInput.Trace('exit', AInput.UserData);
end;

end.
