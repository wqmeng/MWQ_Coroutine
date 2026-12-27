unit MWQ.Coroutine.Design.Laz;

{$mode delphi}{$H+}

interface

procedure Register;

implementation

uses
  SysUtils,
  Dialogs,
  MenuIntf,
  LazIDEIntf,
  ProjectIntf,
  CompOptsIntf,
  PackageIntf,
  MWQ.Coroutine.DesignConfig;

const
  LAZ_PKG_NAME = 'mwq_coroutine_design';
  LAZ_MENU_PROJ_NAME = 'MWQCoroToggleCodeGenProjectMenu';
  LAZ_MENU_INSP_NAME = 'MWQCoroToggleCodeGenInspMenu';

type
  TCoroLazMenuHandler = class
  private
    FCmdProject: TIDEMenuCommand;
    FCmdInsp: TIDEMenuCommand;
    procedure RefreshCommand(ACmd: TIDEMenuCommand);
    procedure OnMenuShow(Sender: TObject);
    procedure OnToggleClick(Sender: TObject);
  public
    procedure Attach;
    procedure Detach;
  end;

var
  GHandler: TCoroLazMenuHandler = nil;

function FindLazRepoRoot: string;
var
  LPkg: TIDEPackage;
begin
  Result := '';
  if PackageEditingInterface <> nil then
  begin
    LPkg := PackageEditingInterface.FindPackageWithName(LAZ_PKG_NAME);
    if LPkg <> nil then
      Result := FindCoroRepoRoot(LPkg.DirectoryExpanded);
  end;
  if Result = '' then
    Result := FindCoroRepoRoot(ExtractFileDir(ParamStr(0)));
end;

function ActiveCompOpts: TLazCompilerOptions;
var
  LProj: TLazProject;
begin
  Result := nil;
  if LazarusIDE = nil then
    Exit;
  LProj := LazarusIDE.ActiveProject;
  if (LProj <> nil) then
    Result := LProj.LazCompilerOptions;
end;

procedure TCoroLazMenuHandler.RefreshCommand(ACmd: TIDEMenuCommand);
var
  LOpts: TLazCompilerOptions;
begin
  if ACmd = nil then
    Exit;
  LOpts := ActiveCompOpts;
  ACmd.Enabled := LOpts <> nil;
  if (LOpts <> nil) and IsCoroPreBuildEnabled(LOpts.ExecuteBefore.Command) then
    ACmd.Caption := CORO_MENU_CAPTION_DISABLE
  else
    ACmd.Caption := CORO_MENU_CAPTION_ENABLE;
end;

procedure TCoroLazMenuHandler.OnMenuShow(Sender: TObject);
begin
  RefreshCommand(FCmdProject);
  RefreshCommand(FCmdInsp);
end;

procedure TCoroLazMenuHandler.OnToggleClick(Sender: TObject);
var
  LProj: TLazProject;
  LOpts: TLazCompilerOptions;
  LRepoRoot, LCurCmd, LToolCmd, LCurPath, LNewPath: string;
begin
  if LazarusIDE = nil then
    Exit;
  LProj := LazarusIDE.ActiveProject;
  if LProj = nil then
    Exit;
  LOpts := LProj.LazCompilerOptions;
  if LOpts = nil then
    Exit;

  LCurCmd := LOpts.ExecuteBefore.Command;
  if IsCoroPreBuildEnabled(LCurCmd) then
  begin
    LOpts.ExecuteBefore.Command := RemoveCoroPreBuildCommand(LCurCmd, ' && ');
    LCurPath := LOpts.OtherUnitFiles;
    LNewPath := RemoveSearchPathEntry(LCurPath, CORO_DEFAULT_GEN_DIR);
    if LNewPath <> LCurPath then
      LOpts.OtherUnitFiles := LNewPath;
  end
  else
  begin
    LRepoRoot := FindLazRepoRoot;
    if LRepoRoot = '' then
    begin
      MessageDlg('MWQ.Coroutine repository root (tools/coro-prebuild) could not be located from package ' +
        LAZ_PKG_NAME + '.', mtError, [mbOK], 0);
      Exit;
    end;
    LToolCmd := BuildLazarusPreBuildCommand(LRepoRoot);
    LOpts.ExecuteBefore.Command := AddCoroPreBuildCommand(LCurCmd, LToolCmd, ' && ');
    LOpts.ExecuteBefore.CompileReasons := crAll;
    LCurPath := LOpts.OtherUnitFiles;
    LNewPath := AddSearchPathEntry(LCurPath, CORO_DEFAULT_GEN_DIR);
    if LNewPath <> LCurPath then
      LOpts.OtherUnitFiles := LNewPath;
  end;

  LOpts.Modified := True;
  LProj.Modified := True;
  RefreshCommand(FCmdProject);
  RefreshCommand(FCmdInsp);
end;

procedure TCoroLazMenuHandler.Attach;
begin
  if itmProjectAddRemoveSection <> nil then
  begin
    FCmdProject := RegisterIDEMenuCommand(itmProjectAddRemoveSection,
      LAZ_MENU_PROJ_NAME, CORO_MENU_CAPTION_ENABLE, OnToggleClick);
    itmProjectAddRemoveSection.AddHandlerOnShow(OnMenuShow);
  end;
  if ProjInspMenuSectionFiles <> nil then
  begin
    FCmdInsp := RegisterIDEMenuCommand(ProjInspMenuSectionFiles,
      LAZ_MENU_INSP_NAME, CORO_MENU_CAPTION_ENABLE, OnToggleClick);
    ProjInspMenuSectionFiles.AddHandlerOnShow(OnMenuShow);
  end;
end;

procedure TCoroLazMenuHandler.Detach;
begin
  if itmProjectAddRemoveSection <> nil then
    itmProjectAddRemoveSection.RemoveHandlerOnShow(OnMenuShow);
  if ProjInspMenuSectionFiles <> nil then
    ProjInspMenuSectionFiles.RemoveHandlerOnShow(OnMenuShow);
end;

procedure Register;
begin
  if GHandler = nil then
  begin
    GHandler := TCoroLazMenuHandler.Create;
    GHandler.Attach;
  end;
end;

initialization

finalization
  if GHandler <> nil then
  begin
    GHandler.Detach;
    FreeAndNil(GHandler);
  end;

end.
