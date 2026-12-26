unit Neg.Coro.MultiAwait;

interface

uses
  MWQ.Coroutine.Future;

{ @coroutine }
procedure RunMultiAwait(AFut1, AFut2: TCoroFuture);

implementation

{ @coroutine }
procedure RunMultiAwait(AFut1, AFut2: TCoroFuture);
begin
  Foo(Await(AFut1), Await(AFut2));
end;

end.
