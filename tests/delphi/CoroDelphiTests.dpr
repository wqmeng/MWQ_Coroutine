program CoroDelphiTests;

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  Test.Coro.Runner,
  Test.Coro.ThreadPool,
  Test.Coro.CrossSocket;

begin
  RunThreadPoolAdapterTests;
  RunCrossSocketTests;
  FinishTests;
end.
