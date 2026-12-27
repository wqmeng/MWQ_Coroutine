{ This file was automatically created by Lazarus. Do not edit!
  This source is only used to compile and install the package.
 }

unit mwq_coroutine_design;

{$warn 5023 off : no warning about unused units}
interface

uses
  MWQ.Coroutine.DesignConfig, MWQ.Coroutine.Design.Laz, LazarusPackageIntf;

implementation

procedure Register;
begin
  RegisterUnit('MWQ.Coroutine.Design.Laz', @MWQ.Coroutine.Design.Laz.Register);
end;

initialization
  RegisterPackage('mwq_coroutine_design', @Register);
end.
