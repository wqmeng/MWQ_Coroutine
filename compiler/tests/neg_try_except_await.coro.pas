unit Neg.Coro.TryExceptAwait;

interface

uses
  MWQ.Coroutine.Future;

{ @coroutine }
procedure RunTryExceptAwait(AFut: TCoroFuture);

implementation

{ @coroutine }
procedure RunTryExceptAwait(AFut: TCoroFuture);
begin
  try
    Await(AFut);
  except
  end;
end;

end.
