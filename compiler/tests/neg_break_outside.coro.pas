unit Neg.Coro.BreakOutside;

interface

uses
  MWQ.Coroutine.Future;

{ @coroutine }
procedure RunBadBreak(AFut: TCoroFuture);

implementation

{ @coroutine }
procedure RunBadBreak(AFut: TCoroFuture);
begin
  Await(AFut);
  Break;
end;

end.
