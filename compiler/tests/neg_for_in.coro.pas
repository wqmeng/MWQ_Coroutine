unit Neg.Coro.ForIn;

interface

uses
  MWQ.Coroutine.Future;

{ @coroutine }
procedure RunForIn(AFut: TCoroFuture);

implementation

{ @coroutine }
procedure RunForIn(AFut: TCoroFuture);
var
  A: array[0..2] of Integer;
  X: Integer;
begin
  for X in A do
    Await(AFut);
end;

end.
