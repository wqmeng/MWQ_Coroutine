program CoroStressLaz;

{$mode delphi}{$H+}

uses
  Interfaces,
  Forms,
  Demo.Laz.Main;

begin
  RequireDerivedFormResource := False;
  Application.Scaled := True;
  Application.Initialize;
  Application.CreateForm(TfrmCoroStressLaz, frmCoroStressLaz);
  Application.Run;
end.
