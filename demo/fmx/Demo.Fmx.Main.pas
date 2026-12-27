unit Demo.Fmx.Main;

interface

uses
  Winapi.Windows,
  Winapi.WinSock2,
  System.SysUtils,
  System.Types,
  System.UITypes,
  System.Classes,
  System.SyncObjs,
  System.Rtti,
  FMX.Types,
  FMX.Controls,
  FMX.Controls.Presentation,
  FMX.Forms,
  FMX.Graphics,
  FMX.StdCtrls,
  FMX.Layouts,
  FMX.ListBox,
  FMX.Objects,
  FMX.Grid,
  FMX.Grid.Style,
  FMX.ScrollBox,
  FMX.Skia,
  Demo.Coro.Types,
  Demo.Coro.I18n,
  Demo.Coro.ChartData,
  Demo.Coro.SvgData,
  Demo.Coro.HttpServer,
  Demo.Coro.BenchEngine;

type
  TfrmCoroStressFmx = class(TForm)
  private
    FpnlTop: TLayout;
    FbtnRunAll: TButton;
    FbtnRunSel: TButton;
    FchkRunTrad: TCheckBox;
    FchkRunCoro: TCheckBox;
    FlblLang: TLabel;
    FcmbLang: TComboBox;
    FlblStatus: TLabel;
    FlblHeartbeat: TLabel;
    FGrid: TStringGrid;
    FpnlBottom: TLayout;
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
    FWakePending: Integer;
    FRunning: Boolean;
    procedure UpdateMaxStalls(const APair: TDemoScenarioPair);
    procedure UpdateHeartbeatLabel;
    procedure BuildUi;
    procedure ApplyTranslations;
    procedure PopulateGrid;
    function RunSelectedModes(AScenario: TDemoScenarioId): TDemoScenarioPair;
    procedure RunScenarioIndex(AIndex: Integer);
    procedure RunAllScenarios;
    procedure HandleRunAllClick(Sender: TObject);
    procedure HandleRunSelClick(Sender: TObject);
    procedure HandleLangChange(Sender: TObject);
    procedure HandleHeartbeat(Sender: TObject);
    procedure HandleChartPaint(Sender: TObject; Canvas: TCanvas);
    procedure HandleAutoRunTimer(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    constructor CreateNew(AOwner: TComponent; Dummy: NativeInt = 0); override;
    destructor Destroy; override;
  end;

var
  frmCoroStressFmx: TfrmCoroStressFmx;

implementation

procedure FmxUiPump(AUserData: Pointer);
begin
  // Cooperative pump lets FMX messages and repaint stay responsive without TThread.Queue reentrancy.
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

{ TfrmCoroStressFmx }

constructor TfrmCoroStressFmx.Create(AOwner: TComponent);
begin
  CreateNew(AOwner, 0);
end;

constructor TfrmCoroStressFmx.CreateNew(AOwner: TComponent; Dummy: NativeInt);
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
    LTempDir := IncludeTrailingPathDelimiter(GetEnvironmentVariable('TEMP')) + 'mwq_coro_fmx_demo';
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
  PopulateGrid;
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

destructor TfrmCoroStressFmx.Destroy;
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

procedure TfrmCoroStressFmx.BuildUi;
const
  COL_WIDTHS: array[0..6] of Single = (295, 130, 130, 95, 135, 135, 100);
var
  I: Integer;
  LCol: TStringColumn;
begin
  Width := 1280;
  Height := 900;
  if (Screen <> nil) and (Screen.WorkAreaHeight > 600) and (Height > Round(Screen.WorkAreaHeight) - 24) then
    Height := Round(Screen.WorkAreaHeight) - 24;
  if (Screen <> nil) and (Screen.WorkAreaWidth > 800) and (Width > Round(Screen.WorkAreaWidth) - 24) then
    Width := Round(Screen.WorkAreaWidth) - 24;
  Position := TFormPosition.ScreenCenter;

  FpnlTop := TLayout.Create(Self);
  FpnlTop.Parent := Self;
  FpnlTop.Align := TAlignLayout.Top;
  FpnlTop.Height := 76;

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
  FchkRunTrad.IsChecked := True;

  FchkRunCoro := TCheckBox.Create(Self);
  FchkRunCoro.Parent := FpnlTop;
  FchkRunCoro.SetBounds(460, 12, 92, 20);
  FchkRunCoro.IsChecked := True;

  FlblLang := TLabel.Create(Self);
  FlblLang.Parent := FpnlTop;
  FlblLang.SetBounds(564, 14, 60, 20);

  FcmbLang := TComboBox.Create(Self);
  FcmbLang.Parent := FpnlTop;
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

  FGrid := TStringGrid.Create(Self);
  FGrid.Parent := Self;
  FGrid.Position.Y := 1000;
  FGrid.Align := TAlignLayout.Top;
  FGrid.Height := 370;
  FGrid.ReadOnly := True;
  FGrid.Options := FGrid.Options + [TGridOption.RowSelect, TGridOption.ColLines, TGridOption.RowLines];
  for I := 0 to 6 do
  begin
    LCol := TStringColumn.Create(FGrid);
    LCol.Width := COL_WIDTHS[I];
    FGrid.AddObject(LCol);
  end;

  FpnlBottom := TLayout.Create(Self);
  FpnlBottom.Parent := Self;
  FpnlBottom.Align := TAlignLayout.Client;
  FpnlBottom.ClipChildren := True;

  FpnlSvg := TPanel.Create(Self);
  FpnlSvg.Parent := FpnlBottom;
  FpnlSvg.Align := TAlignLayout.Right;
  FpnlSvg.Width := 340;
  FpnlSvg.ClipChildren := True;

  FlblSvgTitle := TLabel.Create(Self);
  FlblSvgTitle.Parent := FpnlSvg;
  FlblSvgTitle.Align := TAlignLayout.Top;
  FlblSvgTitle.Height := 26;
  FlblSvgTitle.TextSettings.HorzAlign := TTextAlign.Center;

  FSvgView := TSkSvg.Create(Self);
  FSvgView.Parent := FpnlSvg;
  FSvgView.Align := TAlignLayout.Client;

  FChartBox := TPaintBox.Create(Self);
  FChartBox.Parent := FpnlBottom;
  FChartBox.Align := TAlignLayout.Client;
  FChartBox.ClipChildren := True;
  FChartBox.OnPaint := HandleChartPaint;
end;

procedure TfrmCoroStressFmx.ApplyTranslations;
begin
  Caption := _('MWQ_Coroutine Stress & Comparison Demo') + ' [FMX]';
  FbtnRunAll.Text := _('Run All (Traditional vs Coroutine)');
  FbtnRunSel.Text := _('Run Selected');
  FchkRunTrad.Text := _('Traditional');
  FchkRunCoro.Text := _('Coroutine');
  FlblLang.Text := _('Language');
  FlblStatus.Text := _('Ready.');
  FlblSvgTitle.Text := _('SVG Preview');
  FGrid.Columns[0].Header := _('Scenario');
  FGrid.Columns[1].Header := _('Traditional (ms)');
  FGrid.Columns[2].Header := _('Coroutine (ms)');
  FGrid.Columns[3].Header := _('Speedup');
  FGrid.Columns[4].Header := _('UI Stall Trad (ms)');
  FGrid.Columns[5].Header := _('UI Stall Coro (ms)');
  FGrid.Columns[6].Header := _('Status');
  PopulateGrid;
  UpdateHeartbeatLabel;
  FChartBox.Repaint;
end;

procedure TfrmCoroStressFmx.UpdateMaxStalls(const APair: TDemoScenarioPair);
begin
  if APair.Traditional.MaxUiStallMs > FTradMaxStallMs then
    FTradMaxStallMs := APair.Traditional.MaxUiStallMs;
  if APair.Coroutine.MaxUiStallMs > FCoroMaxStallMs then
    FCoroMaxStallMs := APair.Coroutine.MaxUiStallMs;
  UpdateHeartbeatLabel;
end;

procedure TfrmCoroStressFmx.UpdateHeartbeatLabel;
begin
  FlblHeartbeat.Text := Format(_('Ticks: %d | Max Stall Trad: %.1f ms | Coro: %.1f ms'),
    [FTickCount, FTradMaxStallMs, FCoroMaxStallMs]);
end;

procedure TfrmCoroStressFmx.PopulateGrid;
var
  I: Integer;
  LHasTrad, LHasCoro, LOk: Boolean;
begin
  FGrid.RowCount := Length(FPairs);
  for I := 0 to Length(FPairs) - 1 do
  begin
    FGrid.Cells[0, I] := _(ScenarioTitleKey(FPairs[I].Scenario));
    LHasTrad := FPairs[I].Traditional.Operations > 0;
    LHasCoro := FPairs[I].Coroutine.Operations > 0;
    if LHasTrad then
      FGrid.Cells[1, I] := Format('%.2f', [FPairs[I].Traditional.ElapsedMs])
    else
      FGrid.Cells[1, I] := '-';
    if LHasCoro then
      FGrid.Cells[2, I] := Format('%.2f', [FPairs[I].Coroutine.ElapsedMs])
    else
      FGrid.Cells[2, I] := '-';
    if FPairs[I].HasBoth then
      FGrid.Cells[3, I] := Format('%.2fx', [ComputeSpeedup(FPairs[I])])
    else
      FGrid.Cells[3, I] := '-';
    if LHasTrad then
      FGrid.Cells[4, I] := Format('%.1f', [FPairs[I].Traditional.MaxUiStallMs])
    else
      FGrid.Cells[4, I] := '-';
    if LHasCoro then
      FGrid.Cells[5, I] := Format('%.1f', [FPairs[I].Coroutine.MaxUiStallMs])
    else
      FGrid.Cells[5, I] := '-';
    if LHasTrad or LHasCoro then
    begin
      LOk := ((not LHasTrad) or FPairs[I].Traditional.Success) and
        ((not LHasCoro) or FPairs[I].Coroutine.Success);
      if LOk then
        FGrid.Cells[6, I] := _('PASS')
      else
        FGrid.Cells[6, I] := _('FAIL');
    end
    else
      FGrid.Cells[6, I] := '-';
  end;
end;

function TfrmCoroStressFmx.RunSelectedModes(AScenario: TDemoScenarioId): TDemoScenarioPair;
begin
  Result := Default(TDemoScenarioPair);
  Result.Scenario := AScenario;
  if FchkRunTrad.IsChecked then
    Result.Traditional := RunDemoScenario(AScenario, dmTraditional, FConfig, FmxUiPump, Self);
  if FchkRunCoro.IsChecked then
    Result.Coroutine := RunDemoScenario(AScenario, dmCoroutine, FConfig, FmxUiPump, Self);
  Result.HasBoth := FchkRunTrad.IsChecked and FchkRunCoro.IsChecked and
    Result.Traditional.Success and Result.Coroutine.Success;
end;

procedure TfrmCoroStressFmx.RunScenarioIndex(AIndex: Integer);
var
  LXml: string;
begin
  if (AIndex < 0) or (AIndex >= Length(FPairs)) or FRunning then
    Exit;
  if (not FchkRunTrad.IsChecked) and (not FchkRunCoro.IsChecked) then
  begin
    FlblStatus.Text := _('Select at least one mode.');
    Exit;
  end;
  FRunning := True;
  FbtnRunAll.Enabled := False;
  FbtnRunSel.Enabled := False;
  FchkRunTrad.Enabled := False;
  FchkRunCoro.Enabled := False;
  FlblStatus.Text := _('Running benchmarks...');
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
    PopulateGrid;
    TInterlocked.Exchange(FWakePending, 1);
  finally
    FRunning := False;
    FbtnRunAll.Enabled := True;
    FbtnRunSel.Enabled := True;
    FchkRunTrad.Enabled := True;
    FchkRunCoro.Enabled := True;
  end;
end;

procedure TfrmCoroStressFmx.RunAllScenarios;
var
  I, LFailed: Integer;
  LLines: TStringList;
  LRunTrad, LRunCoro, LModeOk: Boolean;
  LXml: string;
begin
  if FRunning then
    Exit;
  LRunTrad := FchkRunTrad.IsChecked;
  LRunCoro := FchkRunCoro.IsChecked;
  if (not LRunTrad) and (not LRunCoro) then
  begin
    FlblStatus.Text := _('Select at least one mode.');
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
  FlblStatus.Text := _('Running benchmarks...');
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
      PopulateGrid;
      TInterlocked.Exchange(FWakePending, 1);
      Application.ProcessMessages;
    end;
    FlblStatus.Text := Format(_('Completed %d scenarios. Failed: %d.'), [Length(FPairs), LFailed]);

    if FAutoOutFile <> '' then
    begin
      LLines := TStringList.Create;
      try
        LLines.Add('FMX Demo Verification');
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

procedure TfrmCoroStressFmx.HandleRunAllClick(Sender: TObject);
begin
  RunAllScenarios;
end;

procedure TfrmCoroStressFmx.HandleRunSelClick(Sender: TObject);
begin
  if (FGrid.Selected >= 0) and (FGrid.Selected < Length(FPairs)) then
    RunScenarioIndex(FGrid.Selected);
end;

procedure TfrmCoroStressFmx.HandleLangChange(Sender: TObject);
begin
  if FcmbLang.Selected <> nil then
  begin
    SetDemoLocale(FcmbLang.Selected.Text, FBaseDir);
    ApplyTranslations;
  end;
end;

procedure TfrmCoroStressFmx.HandleHeartbeat(Sender: TObject);
begin
  Inc(FTickCount);
  UpdateHeartbeatLabel;
  if TInterlocked.Exchange(FWakePending, 0) <> 0 then
    FChartBox.Repaint;
end;

procedure TfrmCoroStressFmx.HandleChartPaint(Sender: TObject; Canvas: TCanvas);
var
  LRows: TDemoChartRowArray;
  LMaxMs, LBarRight: Double;
  I: Integer;
  LR: TRectF;
begin
  // Never call Canvas.Clear inside FMX TPaintBox.OnPaint: it wipes the whole form surface including sibling panels.
  Canvas.Fill.Color := TAlphaColors.White;
  Canvas.FillRect(RectF(0, 0, FChartBox.Width, FChartBox.Height), 0, 0, [], 1.0);
  Canvas.Fill.Color := TAlphaColors.Black;
  Canvas.Font.Style := [TFontStyle.fsBold];
  Canvas.FillText(RectF(10, 6, FChartBox.Width - 200, 26),
    _('Performance Comparison (ms, lower is better)'), False, 1.0, [], TTextAlign.Leading);

  // Legend.
  Canvas.Fill.Color := $FF3B82F6;
  Canvas.FillRect(RectF(FChartBox.Width - 190, 8, FChartBox.Width - 176, 20), 0, 0, [], 1.0);
  Canvas.Fill.Color := TAlphaColors.Black;
  Canvas.Font.Style := [];
  Canvas.FillText(RectF(FChartBox.Width - 172, 6, FChartBox.Width - 100, 24),
    _('Traditional'), False, 1.0, [], TTextAlign.Leading);
  Canvas.Fill.Color := $FF10B981;
  Canvas.FillRect(RectF(FChartBox.Width - 95, 8, FChartBox.Width - 81, 20), 0, 0, [], 1.0);
  Canvas.Fill.Color := TAlphaColors.Black;
  Canvas.FillText(RectF(FChartBox.Width - 77, 6, FChartBox.Width - 4, 24),
    _('Coroutine'), False, 1.0, [], TTextAlign.Leading);

  BuildChartLayout(FPairs, FChartBox.Width, FChartBox.Height, LRows, LMaxMs);
  for I := 0 to Length(LRows) - 1 do
  begin
    Canvas.Fill.Color := TAlphaColors.Black;
    Canvas.FillText(
      RectF(LRows[I].LabelRect.Left, LRows[I].LabelRect.Top,
            LRows[I].LabelRect.Left + LRows[I].LabelRect.Width,
            LRows[I].LabelRect.Top + LRows[I].LabelRect.Height),
      _(ScenarioTitleKey(LRows[I].Scenario)), False, 1.0, [], TTextAlign.Leading);

    Canvas.Fill.Color := $FF3B82F6;
    LR := RectF(LRows[I].TraditionalBar.Left, LRows[I].TraditionalBar.Top,
      LRows[I].TraditionalBar.Left + LRows[I].TraditionalBar.Width,
      LRows[I].TraditionalBar.Top + LRows[I].TraditionalBar.Height);
    Canvas.FillRect(LR, 0, 0, [], 1.0);

    Canvas.Fill.Color := $FF10B981;
    LR := RectF(LRows[I].CoroutineBar.Left, LRows[I].CoroutineBar.Top,
      LRows[I].CoroutineBar.Left + LRows[I].CoroutineBar.Width,
      LRows[I].CoroutineBar.Top + LRows[I].CoroutineBar.Height);
    Canvas.FillRect(LR, 0, 0, [], 1.0);

    if LRows[I].Valid then
    begin
      LBarRight := LRows[I].TraditionalBar.Left + LRows[I].TraditionalBar.Width;
      if (LRows[I].CoroutineBar.Left + LRows[I].CoroutineBar.Width) > LBarRight then
        LBarRight := LRows[I].CoroutineBar.Left + LRows[I].CoroutineBar.Width;
      Canvas.Fill.Color := TAlphaColors.Black;
      Canvas.FillText(
        RectF(LBarRight + 6,
              LRows[I].TraditionalBar.Top - 1, FChartBox.Width - 4,
              LRows[I].CoroutineBar.Top + LRows[I].CoroutineBar.Height + 2),
        Format('%.1f / %.1f (%.2fx)', [LRows[I].TraditionalMs, LRows[I].CoroutineMs, LRows[I].Speedup]),
        False, 1.0, [], TTextAlign.Leading);
    end;
  end;
end;

procedure TfrmCoroStressFmx.HandleAutoRunTimer(Sender: TObject);
begin
  TTimer(Sender).Enabled := False;
  RunAllScenarios;
  Close;
end;

end.
