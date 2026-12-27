program FileHashDemo;

uses
  Vcl.Forms,
  Ex06.FileHash.AsyncOps in 'Ex06.FileHash.AsyncOps.pas',
  Ex06.FileHash.Workflow in 'coro_gen\Ex06.FileHash.Workflow.pas',
  Ex06.FileHash.Main in 'Ex06.FileHash.Main.pas';

begin
  Application.Initialize;
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TfrmFileHash, GMainForm);
  Application.Run;
end.
