unit Demo.Vcl.Main;

interface

uses
  Winapi.Windows,
  Winapi.Messages,
  Winapi.WinSock2,
  System.SysUtils,
  System.Classes,
  Vcl.Graphics,
  Vcl.Controls,
  Vcl.Forms,
  Vcl.ExtCtrls,
  Vcl.StdCtrls,
  Vcl.ComCtrls,
  Vcl.Skia,
  Demo.Coro.Types,
  Demo.Coro.I18n,
  Demo.Coro.ChartData,
  Demo.Coro.SvgData,
  Demo.Coro.HttpServer,
  Demo.Coro.BenchEngine;

const
  WM_CORO_WAKE = WM_APP + 101;

type
  TfrmCoroStressVcl = class(TForm)
  private
    FpnlTop: TPanel;
    FbtnRunAll: TButton;
    FbtnRunSel: TButton;
    FchkRunTrad: TCheckBox;
    FchkRunCoro: TCheckBox;
    FlblLang: TLabel;
    FcmbLang: TComboBox;
    FlblStatus: TLabel;
    FlblHeartbeat: TLabel;
    FList: TListView;
    FpnlBottom: TPanel;
    FChartBox: TPaintBox;
    FpnlSvg: TPanel;
    FlblSvgTitle: TLabel;
    FSvgView: TSkSvg;
    FHeartbeatTimer: TTimer;
    FServer: TDemoLoopbackServer;
    FWsaReady: Boolean;
    FConfig: TDemoRunConfig;
    FPairs: TDemoScenarioPairArray;
    FBaseDir: string;
    FAutoRun: Boolean;
    FAutoOutFile: string;
    FTickCount: Integer;
    FTradMaxStallMs: Double;
    FCoroMaxStallMs: Double;
    FRunning: Boolean;
    procedure UpdateMaxStalls(const APair: TDemoScenarioPair);
    procedure UpdateHeartbeatLabel;
    procedure BuildUi;
    procedure ApplyTranslations;
    procedure PopulateList;
    function RunSelectedModes(AScenario: TDemoScenarioId): TDemoScenarioPair;
    procedure RunScenarioIndex(AIndex: Integer);
    procedure RunAllScenarios;
    procedure HandleRunAllClick(Sender: TObject);
    procedure HandleRunSelClick(Sender: TObject);
    procedure HandleLangChange(Sender: TObject);
    procedure HandleHeartbeat(Sender: TObject);
    procedure HandleChartPaint(Sender: TObject);
    procedure HandleAutoRunTimer(Sender: TObject);
    procedure WmCoroWake(var AMessage: TMessage); message WM_CORO_WAKE;
  protected
    procedure CreateParams(var Params: TCreateParams); override;
  public
    constructor Create(AOwner: TComponent); override;
    constructor CreateNew(AOwner: TComponent; Dummy: Integer = 0); override;
    destructor Destroy; override;
  end;

var
  frmCoroStressVcl: TfrmCoroStressVcl;

implementation

procedure TfrmCoroStressVcl.CreateParams(var Params: TCreateParams);
begin
  inherited CreateParams(Params);
  if Application.MainFormOnTaskbar and
     ((Application.MainForm = nil) or (Application.MainForm = Self)) then
  begin
    Params.ExStyle := Params.ExStyle or WS_EX_APPWINDOW;
    Params.WndParent := 0;
  end;
end;

procedure VclUiPump(AUserData: Pointer);
begin
  // Cooperative pump lets Win32/VCL messages and repaint stay responsive during runs.
  Application.ProcessMessages;
end;

function FindBaseDemoDir: string;
var
  LDir: string;
begin
  LDir := ExcludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
  if DirectoryExists(LDir + '\locale') then
    Exit(LDir);
  if DirectoryExists(LDir + '\..\locale') then
    Exit(ExpandFileName(LDir + '\..'));
  if DirectoryExists('E:\git\Delphi\MWQ_Coroutine\demo\locale') then
    Exit('E:\git\Delphi\MWQ_Coroutine\demo');
  Result := LDir;
end;

function ParseArgValue(const APrefix: string): string;
var
  I: Integer;
  LS: string;
begin
  Result := '';
  for I := 1 to ParamCount do
  begin
    LS := ParamStr(I);
    if Pos(APrefix, LS) = 1 then
      Exit(Copy(LS, Length(APrefix) + 1, Length(LS) - Length(APrefix)));
  end;
end;

function HasFlag(const AFlag: string): Boolean;
var
  I: Integer;
begin
  for I := 1 to ParamCount do
    if SameText(ParamStr(I), AFlag) then
      Exit(True);
  Result := False;
end;

{ TfrmCoroStressVcl }

constructor TfrmCoroStressVcl.Create(AOwner: TComponent);
begin
  CreateNew(AOwner, 0);
end;

constructor TfrmCoroStressVcl.CreateNew(AOwner: TComponent; Dummy: Integer);
var
  LWsa: TWSAData;
  LTempDir, LDll, LLocale: string;
  LAutoTimer: TTimer;
  LS: TDemoScenarioId;
  I: Integer;
begin
  inherited CreateNew(AOwner, Dummy);
  FBaseDir := FindBaseDemoDir;
  LLocale := ParseArgValue('--locale=');
  if LLocale = '' then
    LLocale := 'zh_CN';
  SetDemoLocale(LLocale, FBaseDir);

  LTempDir := ParseArgValue('--temp=');
  if LTempDir = '' then
    LTempDir := IncludeTrailingPathDelimiter(GetEnvironmentVariable('TEMP')) + 'mwq_coro_vcl_demo';
  LDll := ParseArgValue('--sqlite=');
  if LDll = '' then
  begin
    LDll := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) + 'sqlite3.dll';
    if not FileExists(LDll) then
    begin
      {$IFDEF WIN64}
      LDll := 'D:\Program Files (x86)\Embarcadero\Studio\37.0\bin64\sqlite3.dll';
      {$ELSE}
      LDll := 'D:\Program Files (x86)\Embarcadero\Studio\37.0\bin\sqlite3.dll';
      {$ENDIF}
    end;
  end;
  FAutoRun := HasFlag('--run-all-and-exit');
  FAutoOutFile := ParseArgValue('--out=');

  FWsaReady := (WSAStartup(MAKEWORD(2, 2), LWsa) = 0);
  if FWsaReady then
  begin
    FServer := TDemoLoopbackServer.Create;
    FServer.Start;
    FConfig := MakeDefaultDemoConfig(LTempDir, LDll, FServer.Port);
  end
  else
    FConfig := MakeDefaultDemoConfig(LTempDir, LDll, 0);

  SetLength(FPairs, Ord(High(TDemoScenarioId)) + 1);
  I := 0;
  for LS := Low(TDemoScenarioId) to High(TDemoScenarioId) do
  begin
    FillChar(FPairs[I], SizeOf(FPairs[I]), 0);
    FPairs[I].Scenario := LS;
    Inc(I);
  end;

  BuildUi;
  ApplyTranslations;
  PopulateList;
  FSvgView.Svg.Source := GenerateBenchmarkSvg(12);

  FHeartbeatTimer := TTimer.Create(Self);
  FHeartbeatTimer.Interval := 16;
  FHeartbeatTimer.OnTimer := HandleHeartbeat;
  FHeartbeatTimer.Enabled := True;

  if FAutoRun then
  begin
    LAutoTimer := TTimer.Create(Self);
    LAutoTimer.Interval := 50;
    LAutoTimer.OnTimer := HandleAutoRunTimer;
    LAutoTimer.Enabled := True;
  end;
end;

destructor TfrmCoroStressVcl.Destroy;
begin
  if FHeartbeatTimer <> nil then
    FHeartbeatTimer.Enabled := False;
  ShutdownDemoWorkers;
  if FServer <> nil then
  begin
    FServer.StopServer;
    FServer.Free;
    FServer := nil;
  end;
  if FWsaReady then
    WSACleanup;
  inherited Destroy;
end;

procedure TfrmCoroStressVcl.BuildUi;
var
  I: Integer;
begin
  Width := 1280;
  Height := 900;
  if (Screen <> nil) and (Screen.WorkAreaHeight > 600) and (Height > Screen.WorkAreaHeight - 24) then
    Height := Screen.WorkAreaHeight - 24;
  if (Screen <> nil) and (Screen.WorkAreaWidth > 800) and (Width > Screen.WorkAreaWidth - 24) then
    Width := Screen.WorkAreaWidth - 24;
  Position := poScreenCenter;

  FpnlTop := TPanel.Create(Self);
  FpnlTop.Parent := Self;
  FpnlTop.Align := alTop;
  FpnlTop.Top := 0;
  FpnlTop.Height := 76;
  FpnlTop.BevelOuter := bvNone;

  FbtnRunAll := TButton.Create(Self);
  FbtnRunAll.Parent := FpnlTop;
  FbtnRunAll.SetBounds(10, 8, 210, 28);
  FbtnRunAll.OnClick := HandleRunAllClick;

  FbtnRunSel := TButton.Create(Self);
  FbtnRunSel.Parent := FpnlTop;
  FbtnRunSel.SetBounds(228, 8, 120, 28);
  FbtnRunSel.OnClick := HandleRunSelClick;

  FchkRunTrad := TCheckBox.Create(Self);
  FchkRunTrad.Parent := FpnlTop;
  FchkRunTrad.SetBounds(362, 12, 92, 20);
  FchkRunTrad.Checked := True;

  FchkRunCoro := TCheckBox.Create(Self);
  FchkRunCoro.Parent := FpnlTop;
  FchkRunCoro.SetBounds(460, 12, 92, 20);
  FchkRunCoro.Checked := True;

  FlblLang := TLabel.Create(Self);
  FlblLang.Parent := FpnlTop;
  FlblLang.SetBounds(564, 14, 60, 20);

  FcmbLang := TComboBox.Create(Self);
  FcmbLang.Parent := FpnlTop;
  FcmbLang.Style := csDropDownList;
  FcmbLang.SetBounds(626, 10, 100, 24);
  FcmbLang.Items.Add('zh_CN');
  FcmbLang.Items.Add('en');
  if SameText(GetDemoLocale, 'en') then
    FcmbLang.ItemIndex := 1
  else
    FcmbLang.ItemIndex := 0;
  FcmbLang.OnChange := HandleLangChange;

  FlblStatus := TLabel.Create(Self);
  FlblStatus.Parent := FpnlTop;
  FlblStatus.SetBounds(12, 46, 360, 20);

  FlblHeartbeat := TLabel.Create(Self);
  FlblHeartbeat.Parent := FpnlTop;
  FlblHeartbeat.SetBounds(384, 46, 620, 20);

  FList := TListView.Create(Self);
  FList.Parent := Self;
  FList.Top := 1000;
  FList.Align := alTop;
  FList.Height := 370;
  FList.ViewStyle := vsReport;
  FList.RowSelect := True;
  FList.GridLines := True;
  FList.ReadOnly := True;
  for I := 0 to 6 do
    FList.Columns.Add;
  FList.Columns[0].Width := 295;
  FList.Columns[1].Width := 130;
  FList.Columns[2].Width := 130;
  FList.Columns[3].Width := 95;
  FList.Columns[4].Width := 135;
  FList.Columns[5].Width := 135;
  FList.Columns[6].Width := 100;

  FpnlBottom := TPanel.Create(Self);
  FpnlBottom.Parent := Self;
  FpnlBottom.Align := alClient;
  FpnlBottom.BevelOuter := bvNone;

  FpnlSvg := TPanel.Create(Self);
  FpnlSvg.Parent := FpnlBottom;
  FpnlSvg.Align := alRight;
  FpnlSvg.Width := 340;
  FpnlSvg.BevelOuter := bvLowered;

  FlblSvgTitle := TLabel.Create(Self);
  FlblSvgTitle.Parent := FpnlSvg;
  FlblSvgTitle.Align := alTop;
  FlblSvgTitle.Height := 26;
  FlblSvgTitle.Alignment := taCenter;

  FSvgView := TSkSvg.Create(Self);
  FSvgView.Parent := FpnlSvg;
  FSvgView.Align := alClient;

  FChartBox := TPaintBox.Create(Self);
  FChartBox.Parent := FpnlBottom;
  FChartBox.Align := alClient;
  FChartBox.OnPaint := HandleChartPaint;
end;

procedure TfrmCoroStressVcl.ApplyTranslations;
begin
  Caption := _('MWQ_Coroutine Stress & Comparison Demo') + ' [VCL]';
  FbtnRunAll.Caption := _('Run All (Traditional vs Coroutine)');
  FbtnRunSel.Caption := _('Run Selected');
  FchkRunTrad.Caption := _('Traditional');
  FchkRunCoro.Caption := _('Coroutine');
  FlblLang.Caption := _('Language');
  FlblStatus.Caption := _('Ready.');
  FlblSvgTitle.Caption := _('SVG Preview');
  FList.Columns[0].Caption := _('Scenario');
  FList.Columns[1].Caption := _('Traditional (ms)');
  FList.Columns[2].Caption := _('Coroutine (ms)');
  FList.Columns[3].Caption := _('Speedup');
  FList.Columns[4].Caption := _('UI Stall Trad (ms)');
  FList.Columns[5].Caption := _('UI Stall Coro (ms)');
  FList.Columns[6].Caption := _('Status');
  PopulateList;
  UpdateHeartbeatLabel;
  FChartBox.Invalidate;
end;

procedure TfrmCoroStressVcl.UpdateMaxStalls(const APair: TDemoScenarioPair);
begin
  if APair.Traditional.MaxUiStallMs > FTradMaxStallMs then
    FTradMaxStallMs := APair.Traditional.MaxUiStallMs;
  if APair.Coroutine.MaxUiStallMs > FCoroMaxStallMs then
    FCoroMaxStallMs := APair.Coroutine.MaxUiStallMs;
  UpdateHeartbeatLabel;
end;

procedure TfrmCoroStressVcl.UpdateHeartbeatLabel;
begin
  FlblHeartbeat.Caption := Format(_('Ticks: %d | Max Stall Trad: %.1f ms | Coro: %.1f ms'),
    [FTickCount, FTradMaxStallMs, FCoroMaxStallMs]);
end;

procedure TfrmCoroStressVcl.PopulateList;
var
  I: Integer;
  LItem: TListItem;
  LHasTrad, LHasCoro, LOk: Boolean;
begin
  FList.Items.BeginUpdate;
  try
    FList.Items.Clear;
    for I := 0 to Length(FPairs) - 1 do
    begin
      LItem := FList.Items.Add;
      LItem.Caption := _(ScenarioTitleKey(FPairs[I].Scenario));
      LHasTrad := FPairs[I].Traditional.Operations > 0;
      LHasCoro := FPairs[I].Coroutine.Operations > 0;
      if LHasTrad then
        LItem.SubItems.Add(Format('%.2f', [FPairs[I].Traditional.ElapsedMs]))
      else
        LItem.SubItems.Add('-');
      if LHasCoro then
        LItem.SubItems.Add(Format('%.2f', [FPairs[I].Coroutine.ElapsedMs]))
      else
        LItem.SubItems.Add('-');
      if FPairs[I].HasBoth then
        LItem.SubItems.Add(Format('%.2fx', [ComputeSpeedup(FPairs[I])]))
      else
        LItem.SubItems.Add('-');
      if LHasTrad then
        LItem.SubItems.Add(Format('%.1f', [FPairs[I].Traditional.MaxUiStallMs]))
      else
        LItem.SubItems.Add('-');
      if LHasCoro then
        LItem.SubItems.Add(Format('%.1f', [FPairs[I].Coroutine.MaxUiStallMs]))
      else
        LItem.SubItems.Add('-');
      if LHasTrad or LHasCoro then
      begin
        LOk := ((not LHasTrad) or FPairs[I].Traditional.Success) and
          ((not LHasCoro) or FPairs[I].Coroutine.Success);
        if LOk then
          LItem.SubItems.Add(_('PASS'))
        else
          LItem.SubItems.Add(_('FAIL'));
      end
      else
        LItem.SubItems.Add('-');
    end;
  finally
    FList.Items.EndUpdate;
  end;
end;

function TfrmCoroStressVcl.RunSelectedModes(AScenario: TDemoScenarioId): TDemoScenarioPair;
begin
  Result := Default(TDemoScenarioPair);
  Result.Scenario := AScenario;
  if FchkRunTrad.Checked then
    Result.Traditional := RunDemoScenario(AScenario, dmTraditional, FConfig, VclUiPump, Self);
  if FchkRunCoro.Checked then
    Result.Coroutine := RunDemoScenario(AScenario, dmCoroutine, FConfig, VclUiPump, Self);
  Result.HasBoth := FchkRunTrad.Checked and FchkRunCoro.Checked and
    Result.Traditional.Success and Result.Coroutine.Success;
end;

procedure TfrmCoroStressVcl.RunScenarioIndex(AIndex: Integer);
var
  LXml: string;
begin
  if (AIndex < 0) or (AIndex >= Length(FPairs)) or FRunning then
    Exit;
  if (not FchkRunTrad.Checked) and (not FchkRunCoro.Checked) then
  begin
    FlblStatus.Caption := _('Select at least one mode.');
    Exit;
  end;
  FRunning := True;
  FbtnRunAll.Enabled := False;
  FbtnRunSel.Enabled := False;
  FchkRunTrad.Enabled := False;
  FchkRunCoro.Enabled := False;
  FlblStatus.Caption := _('Running benchmarks...');
  Application.ProcessMessages;
  try
    FPairs[AIndex] := RunSelectedModes(FPairs[AIndex].Scenario);
    UpdateMaxStalls(FPairs[AIndex]);
    if FPairs[AIndex].Scenario = dsSvg then
    begin
      LXml := FPairs[AIndex].Coroutine.SvgPreviewXml;
      if LXml = '' then
        LXml := FPairs[AIndex].Traditional.SvgPreviewXml;
      if LXml <> '' then
        FSvgView.Svg.Source := LXml;
    end;
    PopulateList;
    FChartBox.Invalidate;
    // Post async Win32 wake message to verify non-reentrant host wake boundary.
    PostMessage(Handle, WM_CORO_WAKE, 0, 0);
  finally
    FRunning := False;
    FbtnRunAll.Enabled := True;
    FbtnRunSel.Enabled := True;
    FchkRunTrad.Enabled := True;
    FchkRunCoro.Enabled := True;
  end;
end;

procedure TfrmCoroStressVcl.RunAllScenarios;
var
  I, LFailed: Integer;
  LLines: TStringList;
  LRunTrad, LRunCoro, LModeOk: Boolean;
  LXml: string;
begin
  if FRunning then
    Exit;
  LRunTrad := FchkRunTrad.Checked;
  LRunCoro := FchkRunCoro.Checked;
  if (not LRunTrad) and (not LRunCoro) then
  begin
    FlblStatus.Caption := _('Select at least one mode.');
    Exit;
  end;
  FRunning := True;
  FbtnRunAll.Enabled := False;
  FbtnRunSel.Enabled := False;
  FchkRunTrad.Enabled := False;
  FchkRunCoro.Enabled := False;
  FTradMaxStallMs := 0;
  FCoroMaxStallMs := 0;
  LFailed := 0;
  FlblStatus.Caption := _('Running benchmarks...');
  Application.ProcessMessages;
  try
    for I := 0 to Length(FPairs) - 1 do
    begin
      FPairs[I] := RunSelectedModes(FPairs[I].Scenario);
      UpdateMaxStalls(FPairs[I]);
      LModeOk := ((not LRunTrad) or FPairs[I].Traditional.Success) and
        ((not LRunCoro) or FPairs[I].Coroutine.Success);
      if not LModeOk then
        Inc(LFailed);
      if FPairs[I].Scenario = dsSvg then
      begin
        LXml := FPairs[I].Coroutine.SvgPreviewXml;
        if LXml = '' then
          LXml := FPairs[I].Traditional.SvgPreviewXml;
        if LXml <> '' then
          FSvgView.Svg.Source := LXml;
      end;
      PopulateList;
      FChartBox.Invalidate;
      PostMessage(Handle, WM_CORO_WAKE, 0, 0);
      Application.ProcessMessages;
    end;
    FlblStatus.Caption := Format(_('Completed %d scenarios. Failed: %d.'), [Length(FPairs), LFailed]);

    if FAutoOutFile <> '' then
    begin
      LLines := TStringList.Create;
      try
        LLines.Add('VCL Demo Verification');
        LLines.Add('Locale=' + GetDemoLocale + ' Title=' + Caption);
        for I := 0 to Length(FPairs) - 1 do
          LLines.Add(Format('%s | trad=%.2fms | coro=%.2fms | sp=%.2fx | ok=%s/%s | %s %s',
            [ScenarioTitleKey(FPairs[I].Scenario),
             FPairs[I].Traditional.ElapsedMs,
             FPairs[I].Coroutine.ElapsedMs,
             ComputeSpeedup(FPairs[I]),
             BoolToStr(FPairs[I].Traditional.Success, True),
             BoolToStr(FPairs[I].Coroutine.Success, True),
             FPairs[I].Traditional.ErrorMessage,
             FPairs[I].Coroutine.ErrorMessage]));
        LLines.Add(Format('Failed=%d', [LFailed]));
        LLines.SaveToFile(FAutoOutFile, TEncoding.UTF8);
      finally
        LLines.Free;
      end;
    end;
    if LFailed > 0 then
      ExitCode := LFailed;
  finally
    FRunning := False;
    FbtnRunAll.Enabled := True;
    FbtnRunSel.Enabled := True;
    FchkRunTrad.Enabled := True;
    FchkRunCoro.Enabled := True;
  end;
end;

procedure TfrmCoroStressVcl.HandleRunAllClick(Sender: TObject);
begin
  RunAllScenarios;
end;

procedure TfrmCoroStressVcl.HandleRunSelClick(Sender: TObject);
begin
  if FList.Selected <> nil then
    RunScenarioIndex(FList.Selected.Index);
end;

procedure TfrmCoroStressVcl.HandleLangChange(Sender: TObject);
begin
  SetDemoLocale(FcmbLang.Text, FBaseDir);
  ApplyTranslations;
end;

procedure TfrmCoroStressVcl.HandleHeartbeat(Sender: TObject);
begin
  Inc(FTickCount);
  UpdateHeartbeatLabel;
end;

procedure TfrmCoroStressVcl.HandleChartPaint(Sender: TObject);
var
  LC: TCanvas;
  LRows: TDemoChartRowArray;
  LMaxMs, LBarRight: Double;
  I: Integer;
begin
  LC := FChartBox.Canvas;
  LC.Brush.Color := clWhite;
  LC.FillRect(FChartBox.ClientRect);

  LC.Font.Color := clBlack;
  LC.Font.Style := [fsBold];
  LC.TextOut(10, 6, _('Performance Comparison (ms, lower is better)'));

  // Legend.
  LC.Brush.Color := $003B82F6;
  LC.FillRect(Rect(FChartBox.Width - 190, 8, FChartBox.Width - 176, 20));
  LC.Brush.Color := clWhite;
  LC.Font.Style := [];
  LC.TextOut(FChartBox.Width - 172, 6, _('Traditional'));
  LC.Brush.Color := $0081B910;
  LC.FillRect(Rect(FChartBox.Width - 95, 8, FChartBox.Width - 81, 20));
  LC.Brush.Color := clWhite;
  LC.TextOut(FChartBox.Width - 77, 6, _('Coroutine'));

  BuildChartLayout(FPairs, FChartBox.Width, FChartBox.Height, LRows, LMaxMs);
  for I := 0 to Length(LRows) - 1 do
  begin
    LC.Brush.Color := clWhite;
    LC.Font.Color := clBlack;
    LC.TextOut(Round(LRows[I].LabelRect.Left), Round(LRows[I].LabelRect.Top + 4),
      _(ScenarioTitleKey(LRows[I].Scenario)));

    LC.Brush.Color := $003B82F6; // Traditional bar.
    LC.FillRect(Rect(
      Round(LRows[I].TraditionalBar.Left),
      Round(LRows[I].TraditionalBar.Top),
      Round(LRows[I].TraditionalBar.Left + LRows[I].TraditionalBar.Width),
      Round(LRows[I].TraditionalBar.Top + LRows[I].TraditionalBar.Height)));

    LC.Brush.Color := $0081B910; // Coroutine bar.
    LC.FillRect(Rect(
      Round(LRows[I].CoroutineBar.Left),
      Round(LRows[I].CoroutineBar.Top),
      Round(LRows[I].CoroutineBar.Left + LRows[I].CoroutineBar.Width),
      Round(LRows[I].CoroutineBar.Top + LRows[I].CoroutineBar.Height)));

    if LRows[I].Valid then
    begin
      LBarRight := LRows[I].TraditionalBar.Left + LRows[I].TraditionalBar.Width;
      if (LRows[I].CoroutineBar.Left + LRows[I].CoroutineBar.Width) > LBarRight then
        LBarRight := LRows[I].CoroutineBar.Left + LRows[I].CoroutineBar.Width;
      LC.Brush.Color := clWhite;
      LC.TextOut(Round(LBarRight + 6),
        Round(LRows[I].TraditionalBar.Top - 1),
        Format('%.1f / %.1f (%.2fx)', [LRows[I].TraditionalMs, LRows[I].CoroutineMs, LRows[I].Speedup]));
    end;
  end;
end;

procedure TfrmCoroStressVcl.HandleAutoRunTimer(Sender: TObject);
begin
  TTimer(Sender).Enabled := False;
  RunAllScenarios;
  Close;
end;

procedure TfrmCoroStressVcl.WmCoroWake(var AMessage: TMessage);
begin
  // Host wake handler intentionally avoids recursive Poll inside sender callbacks.
  FChartBox.Invalidate;
end;

end.
