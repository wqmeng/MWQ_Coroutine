unit MWQ.Coroutine.Design.Delphi;

interface

procedure Register;

implementation

uses
  SysUtils,
  Classes,
  System.UITypes,
  Dialogs,
  Vcl.FileCtrl,
  ToolsAPI,
  DCCStrs,
  MWQ.Coroutine.DesignConfig;

const
  sPreBuildEvent = 'PreBuildEvent';
  sPreBuildEventCancelOnError = 'PreBuildEventCancelOnError';
  CORO_MENU_NAME = 'MWQCoroToggleCodeGenMenuItem';
  CORO_MENU_VERB = 'MWQCoroToggleCodeGen';

type
  TCoroToggleMenuItem = class(TNotifierObject, IOTALocalMenu, IOTAProjectManagerMenu)
  private
    FCaption: string;
    FChecked: Boolean;
    FEnabled: Boolean;
    FHelpContext: Integer;
    FIsMultiSelectable: Boolean;
    FName: string;
    FParent: string;
    FPosition: Integer;
    FVerb: string;
    function GetCaption: string;
    function GetChecked: Boolean;
    function GetEnabled: Boolean;
    function GetHelpContext: Integer;
    function GetIsMultiSelectable: Boolean;
    function GetName: string;
    function GetParent: string;
    function GetPosition: Integer;
    function GetVerb: string;
    procedure SetCaption(const Value: string);
    procedure SetChecked(Value: Boolean);
    procedure SetEnabled(Value: Boolean);
    procedure SetHelpContext(Value: Integer);
    procedure SetIsMultiSelectable(Value: Boolean);
    procedure SetName(const Value: string);
    procedure SetParent(const Value: string);
    procedure SetPosition(Value: Integer);
    procedure SetVerb(const Value: string);
    procedure Execute(const MenuContextList: IInterfaceList);
    function PreExecute(const MenuContextList: IInterfaceList): Boolean;
    function PostExecute(const MenuContextList: IInterfaceList): Boolean;
  public
    constructor Create(AIsEnabled: Boolean);
  end;

  TCoroProjectMenuCreator = class(TNotifierObject, IOTAProjectMenuItemCreatorNotifier)
  public
    procedure AddMenu(const Project: IOTAProject; const IdentList: TStrings;
      const ProjectManagerMenuList: IInterfaceList; IsMultiSelect: Boolean);
  end;

var
  GMenuNotifierIndex: Integer = -1;

function GetBaseConfig(const AProject: IOTAProject): IOTABuildConfiguration;
var
  LConfigs: IOTAProjectOptionsConfigurations;
begin
  Result := nil;
  if (AProject = nil) or (AProject.ProjectOptions = nil) then
    Exit;
  if Supports(AProject.ProjectOptions, IOTAProjectOptionsConfigurations, LConfigs) then
  begin
    Result := LConfigs.BaseConfiguration;
    if Result = nil then
      Result := LConfigs.ActiveConfiguration;
  end;
end;

function IsProjectCodeGenEnabled(const AProject: IOTAProject): Boolean;
var
  LCfg: IOTABuildConfiguration;
begin
  LCfg := GetBaseConfig(AProject);
  Result := (LCfg <> nil) and IsCoroPreBuildEnabled(LCfg.Value[sPreBuildEvent]);
end;

procedure CollectProjectModuleFiles(const AProject: IOTAProject; AOutFiles: TStrings);
var
  I: Integer;
  LModInfo: IOTAModuleInfo;
  LFileName: string;
begin
  AOutFiles.Clear;
  if AProject = nil then
    Exit;
  for I := 0 to AProject.GetModuleCount - 1 do
  begin
    LModInfo := AProject.GetModule(I);
    if LModInfo = nil then
      Continue;
    LFileName := Trim(LModInfo.FileName);
    if LFileName <> '' then
      AOutFiles.Add(LFileName);
  end;
end;

procedure ToggleProjectCodeGen(const AProject: IOTAProject);
var
  LCfg: IOTABuildConfiguration;
  LRepoRoot, LCurCmd, LToolCmd, LNewCmd, LCurPath, LNewPath: string;
  LProjectDir, LSrcDir, LOutDir, LSrcRel, LOutRel, LPrompt: string;
  LModules, LCandidates: TStringList;
  LEnabled: Boolean;
begin
  LCfg := GetBaseConfig(AProject);
  if LCfg = nil then
    Exit;

  LCurCmd := LCfg.Value[sPreBuildEvent];
  LEnabled := IsCoroPreBuildEnabled(LCurCmd);
  if LEnabled then
  begin
    LOutRel := ExtractCoroOutDir(LCurCmd);
    if LOutRel = '' then
      LOutRel := CORO_DEFAULT_GEN_DIR;
    LNewCmd := RemoveCoroPreBuildCommand(LCurCmd, sLineBreak);
    LCfg.Value[sPreBuildEvent] := LNewCmd;
    if Trim(LNewCmd) = '' then
      LCfg.SetBoolean(sPreBuildEventCancelOnError, False);
    LCurPath := LCfg.Value[sUnitSearchPath];
    LNewPath := RemoveSearchPathEntry(LCurPath, LOutRel);
    if LNewPath <> LCurPath then
      LCfg.Value[sUnitSearchPath] := LNewPath;
  end
  else
  begin
    LRepoRoot := FindCoroRepoRoot(ExtractFileDir(GetModuleName(HInstance)));
    if LRepoRoot = '' then
    begin
      MessageDlg('MWQ.Coroutine repository root (tools\coro-prebuild.bat) could not be located relative to ' +
        GetModuleName(HInstance) + '.', mtError, [mbOK], 0);
      Exit;
    end;

    LProjectDir := ExtractFileDir(AProject.FileName);
    LModules := TStringList.Create;
    LCandidates := TStringList.Create;
    try
      CollectProjectModuleFiles(AProject, LModules);
      FindCoroSourceDirs(LProjectDir, LModules, LCandidates);
      if LCandidates.Count = 1 then
        LSrcDir := LCandidates[0]
      else
      begin
        if LCandidates.Count > 1 then
        begin
          LSrcDir := LCandidates[0];
          LPrompt := 'Multiple *.coro.pas directories found. Select the coroutine source directory:';
        end
        else
        begin
          LSrcDir := LProjectDir;
          LPrompt := 'No *.coro.pas files detected. Select the coroutine source directory:';
        end;
        if not SelectDirectory(LPrompt, '', LSrcDir) then
          Exit;
      end;
    finally
      LCandidates.Free;
      LModules.Free;
    end;

    LOutDir := SuggestCoroOutDir(LSrcDir);
    LSrcRel := ToRelativeProjectPath(LProjectDir, LSrcDir);
    LOutRel := ToRelativeProjectPath(LProjectDir, LOutDir);
    if MessageDlg(Format('Enable MWQ Coroutine CodeGen?' + sLineBreak +
        'Source: %s' + sLineBreak +
        'Output: %s', [LSrcRel, LOutRel]),
        mtConfirmation, [mbOK, mbCancel], 0) <> mrOk then
      Exit;

    LToolCmd := BuildDelphiPreBuildCommand(LRepoRoot, LSrcRel, LOutRel);
    LCfg.Value[sPreBuildEvent] := AddCoroPreBuildCommand(LCurCmd, LToolCmd, sLineBreak);
    LCfg.SetBoolean(sPreBuildEventCancelOnError, True);
    LCurPath := LCfg.Value[sUnitSearchPath];
    LNewPath := AddSearchPathEntry(LCurPath, LOutRel);
    if LNewPath <> LCurPath then
      LCfg.Value[sUnitSearchPath] := LNewPath;
  end;

  (AProject as IOTAModule).MarkModified;
end;

{ TCoroToggleMenuItem }

constructor TCoroToggleMenuItem.Create(AIsEnabled: Boolean);
begin
  inherited Create;
  if AIsEnabled then
    FCaption := CORO_MENU_CAPTION_DISABLE
  else
    FCaption := CORO_MENU_CAPTION_ENABLE;
  FChecked := False;
  FEnabled := True;
  FHelpContext := 0;
  FIsMultiSelectable := False;
  FName := CORO_MENU_NAME;
  FParent := '';
  FPosition := pmmpRunNoDebug + 10;
  FVerb := CORO_MENU_VERB;
end;

function TCoroToggleMenuItem.GetCaption: string;
begin
  Result := FCaption;
end;

function TCoroToggleMenuItem.GetChecked: Boolean;
begin
  Result := FChecked;
end;

function TCoroToggleMenuItem.GetEnabled: Boolean;
begin
  Result := FEnabled;
end;

function TCoroToggleMenuItem.GetHelpContext: Integer;
begin
  Result := FHelpContext;
end;

function TCoroToggleMenuItem.GetIsMultiSelectable: Boolean;
begin
  Result := FIsMultiSelectable;
end;

function TCoroToggleMenuItem.GetName: string;
begin
  Result := FName;
end;

function TCoroToggleMenuItem.GetParent: string;
begin
  Result := FParent;
end;

function TCoroToggleMenuItem.GetPosition: Integer;
begin
  Result := FPosition;
end;

function TCoroToggleMenuItem.GetVerb: string;
begin
  Result := FVerb;
end;

procedure TCoroToggleMenuItem.SetCaption(const Value: string);
begin
  FCaption := Value;
end;

procedure TCoroToggleMenuItem.SetChecked(Value: Boolean);
begin
  FChecked := Value;
end;

procedure TCoroToggleMenuItem.SetEnabled(Value: Boolean);
begin
  FEnabled := Value;
end;

procedure TCoroToggleMenuItem.SetHelpContext(Value: Integer);
begin
  FHelpContext := Value;
end;

procedure TCoroToggleMenuItem.SetIsMultiSelectable(Value: Boolean);
begin
  FIsMultiSelectable := Value;
end;

procedure TCoroToggleMenuItem.SetName(const Value: string);
begin
  FName := Value;
end;

procedure TCoroToggleMenuItem.SetParent(const Value: string);
begin
  FParent := Value;
end;

procedure TCoroToggleMenuItem.SetPosition(Value: Integer);
begin
  FPosition := Value;
end;

procedure TCoroToggleMenuItem.SetVerb(const Value: string);
begin
  FVerb := Value;
end;

function TCoroToggleMenuItem.PreExecute(const MenuContextList: IInterfaceList): Boolean;
begin
  Result := Assigned(MenuContextList) and (MenuContextList.Count > 0);
end;

procedure TCoroToggleMenuItem.Execute(const MenuContextList: IInterfaceList);
var
  LCtx: IOTAProjectMenuContext;
begin
  if (MenuContextList = nil) or (MenuContextList.Count = 0) then
    Exit;
  if Supports(MenuContextList[0], IOTAProjectMenuContext, LCtx) and (LCtx.Project <> nil) then
    ToggleProjectCodeGen(LCtx.Project);
end;

function TCoroToggleMenuItem.PostExecute(const MenuContextList: IInterfaceList): Boolean;
begin
  Result := True;
end;

{ TCoroProjectMenuCreator }

procedure TCoroProjectMenuCreator.AddMenu(const Project: IOTAProject;
  const IdentList: TStrings; const ProjectManagerMenuList: IInterfaceList;
  IsMultiSelect: Boolean);
begin
  if IsMultiSelect or (Project = nil) or (IdentList = nil) or (ProjectManagerMenuList = nil) then
    Exit;
  if IdentList.IndexOf(sProjectContainer) < 0 then
    Exit;
  if GetBaseConfig(Project) = nil then
    Exit;
  ProjectManagerMenuList.Add(TCoroToggleMenuItem.Create(IsProjectCodeGenEnabled(Project)));
end;

procedure Register;
var
  LProjMgr: IOTAProjectManager;
begin
  if GMenuNotifierIndex >= 0 then
    Exit;
  if Supports(BorlandIDEServices, IOTAProjectManager, LProjMgr) then
    GMenuNotifierIndex := LProjMgr.AddMenuItemCreatorNotifier(TCoroProjectMenuCreator.Create);
end;

procedure Unregister;
var
  LProjMgr: IOTAProjectManager;
begin
  if GMenuNotifierIndex < 0 then
    Exit;
  if Supports(BorlandIDEServices, IOTAProjectManager, LProjMgr) then
    LProjMgr.RemoveMenuItemCreatorNotifier(GMenuNotifierIndex);
  GMenuNotifierIndex := -1;
end;

initialization

finalization
  Unregister;

end.
