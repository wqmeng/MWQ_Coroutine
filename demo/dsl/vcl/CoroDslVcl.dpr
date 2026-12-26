program CoroDslVcl;

uses
  Vcl.Forms,
  Demo.Dsl.Vcl.Main in 'Demo.Dsl.Vcl.Main.pas';

begin
  Application.Initialize;
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TfrmCoroDslVcl, frmCoroDslVcl);
  Application.Run;
end.
