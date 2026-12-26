program CoroDslLaz;

{$mode delphi}{$H+}

uses
  Interfaces,
  Forms,
  Demo.Dsl.Laz.Main;

begin
  RequireDerivedFormResource := False;
  Application.Scaled := True;
  Application.Initialize;
  Application.CreateForm(TfrmCoroDslLaz, frmCoroDslLaz);
  Application.Run;
end.
