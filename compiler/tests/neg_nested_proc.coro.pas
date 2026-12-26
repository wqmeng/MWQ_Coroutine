unit Neg.Coro.NestedProc;

interface

uses
  MWQ.Coroutine.Future;

{ @coroutine }
procedure RunNested(AFut: TCoroFuture);

implementation

{ @coroutine }
procedure RunNested(AFut: TCoroFuture);
  procedure Helper;
  begin
  end;
begin
  Helper;
  Await(AFut);
end;

end.
