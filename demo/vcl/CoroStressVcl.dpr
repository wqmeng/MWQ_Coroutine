program CoroStressVcl;

uses
  Vcl.Forms,
  Demo.Vcl.Main in 'Demo.Vcl.Main.pas';

begin
  Application.Initialize;
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TfrmCoroStressVcl, frmCoroStressVcl);
  Application.Run;
end.
