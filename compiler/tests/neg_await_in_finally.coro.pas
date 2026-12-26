unit Neg.Coro.AwaitFinally;

interface

uses
  MWQ.Coroutine.Future;

{ @coroutine }
procedure RunAwaitFinally(AFut: TCoroFuture);

implementation

{ @coroutine }
procedure RunAwaitFinally(AFut: TCoroFuture);
begin
  try
    Await(AFut);
  finally
    Await(AFut);
  end;
end;

end.
