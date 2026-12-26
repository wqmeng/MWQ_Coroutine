unit Gen.Coro.NestedFinally;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  MWQ.Coroutine.Future,
  MWQ.Coroutine.Scheduler;

type
  TNestedTraceProc = procedure(const AEvent: string; AUserData: Pointer);

  TNestedInput = record
    Scheduler: TCoroScheduler;
    Fut1: TCoroFuture;
    Fut2: TCoroFuture;
    ThrowAfterFirst: Boolean;
    Trace: TNestedTraceProc;
    UserData: Pointer;
  end;

{ @coroutine }
procedure RunNestedFinally(const AInput: TNestedInput);

implementation

{ @coroutine }
procedure RunNestedFinally(const AInput: TNestedInput);
begin
  AInput.Trace('enter', AInput.UserData);
  try
    AInput.Trace('outer_try', AInput.UserData);
    Await(AInput.Fut1);
    try
      AInput.Trace('inner_try', AInput.UserData);
      if AInput.ThrowAfterFirst then
        raise Exception.Create('boom');
      Await(AInput.Fut2);
      AInput.Trace('after_fut2', AInput.UserData);
    finally
      AInput.Trace('cleanup_inner', AInput.UserData);
    end;
  finally
    AInput.Trace('cleanup_outer', AInput.UserData);
  end;
  AInput.Trace('exit', AInput.UserData);
end;

end.
