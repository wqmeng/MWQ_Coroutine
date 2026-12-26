unit Neg.Coro.ExitFinally;

interface

uses
  MWQ.Coroutine.Future;

{ @coroutine }
procedure RunBadExit(AFut: TCoroFuture);

implementation

{ @coroutine }
procedure RunBadExit(AFut: TCoroFuture);
begin
  try
    Await(AFut);
  finally
    Exit;
  end;
end;

end.
