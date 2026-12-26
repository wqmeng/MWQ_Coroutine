unit Neg.Coro.WithStmt;

interface

uses
  MWQ.Coroutine.Future;

type
  TRec = record
    Value: Integer;
  end;

{ @coroutine }
procedure RunWith(AFut: TCoroFuture);

implementation

{ @coroutine }
procedure RunWith(AFut: TCoroFuture);
var
  R: TRec;
begin
  with R do
    Value := 1;
  Await(AFut);
end;

end.
