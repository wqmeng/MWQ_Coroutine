program HttpRetryDemo;

uses
  Vcl.Forms,
  Ex03.HttpRetry.AsyncOps in 'Ex03.HttpRetry.AsyncOps.pas',
  Ex03.HttpRetry.Workflow in 'coro_gen\Ex03.HttpRetry.Workflow.pas',
  Ex03.HttpRetry.Main in 'Ex03.HttpRetry.Main.pas';

begin
  Application.Initialize;
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TfrmHttpRetry, GMainForm);
  Application.Run;
end.
