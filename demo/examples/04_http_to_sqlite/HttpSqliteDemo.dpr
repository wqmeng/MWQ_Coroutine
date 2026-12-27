program HttpSqliteDemo;

uses
  Vcl.Forms,
  Ex04.HttpSqlite.AsyncOps in 'Ex04.HttpSqlite.AsyncOps.pas',
  Ex04.HttpSqlite.Workflow in 'coro_gen\Ex04.HttpSqlite.Workflow.pas',
  Ex04.HttpSqlite.Main in 'Ex04.HttpSqlite.Main.pas';

begin
  Application.Initialize;
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TfrmHttpSqlite, GMainForm);
  Application.Run;
end.
