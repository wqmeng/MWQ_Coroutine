unit Ex06.FileHash.Main;

interface

uses
  Winapi.Windows,
  Winapi.Messages,
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  Vcl.Controls,
  Vcl.Forms,
  Vcl.StdCtrls,
  Vcl.ExtCtrls,
  Vcl.ComCtrls,
  MWQ.Coroutine.Scheduler,
  Ex06.FileHash.AsyncOps,
  Ex06.FileHash.Workflow;

const
  WM_CORO_WAKE = WM_APP + 206;

type
  TfrmFileHash = class(TForm)
  private
    FEdtDir: TEdit;
    FBtnRun: TButton;
    FBtnCancel: TButton;
    FProgress: TProgressBar;
    FLblStatus: TLabel;
    FMemo: TMemo;
    FTimer: TTimer;
    FSched: TCoroScheduler;
    FBatch: TBatchHashState;
    FRunning: Boolean;
    FHeartbeat: Integer;
    FAutoRun: Boolean;
    FReportFile: string;
    procedure OnRunClick(Sender: TObject);
    procedure OnCancelClick(Sender: TObject);
    procedure OnTimerTick(Sender: TObject);
    procedure CollectFiles(const ADir: string; AList: TStrings);
    procedure StartBatch;
    procedure UpdateProgress;
    procedure WMCoroWake(var AMsg: TMessage); message WM_CORO_WAKE;
  protected
    procedure CreateParams(var Params: TCreateParams); override;
  public
    constructor Create(AOwner: TComponent); override;
    constructor CreateNew(AOwner: TComponent; Dummy: Integer = 0); override;
    destructor Destroy; override;
  end;

var
  GMainForm: TfrmFileHash;

implementation

procedure TfrmFileHash.CreateParams(var Params: TCreateParams);
begin
  inherited CreateParams(Params);
  if Application.MainFormOnTaskbar and
     ((Application.MainForm = nil) or (Application.MainForm = Self)) then
  begin
    Params.ExStyle := Params.ExStyle or WS_EX_APPWINDOW;
    Params.WndParent := 0;
  end;
end;

procedure OnSchedWake(AUserData: Pointer);
begin
  if AUserData <> nil then
    PostMessage(HWND(AUserData), WM_CORO_WAKE, 0, 0);
end;

function ResolveDefaultDir: string;
var
  LDir: string;
begin
  LDir := ExpandFileName(ExtractFilePath(ParamStr(0)) + '..\..\..\src');
  if DirectoryExists(LDir) then
    Exit(LDir);
  Result := ExcludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
end;

constructor TfrmFileHash.Create(AOwner: TComponent);
begin
  // DFM-less form: bypass resource lookup performed by TCustomForm.Create.
  CreateNew(AOwner, 0);
end;

constructor TfrmFileHash.CreateNew(AOwner: TComponent; Dummy: Integer);
var
  LPnl: TPanel;
  I: Integer;
  LArg: string;
begin
  inherited CreateNew(AOwner, Dummy);
  Caption := 'MWQ Coroutine Example 06 - Batch SHA-256 File Hasher [VCL]';
  Width := 820;
  Height := 480;
  Position := poScreenCenter;

  LPnl := TPanel.Create(Self);
  LPnl.Parent := Self;
  LPnl.Align := alTop;
  LPnl.Height := 72;
  LPnl.BevelOuter := bvNone;

  FEdtDir := TEdit.Create(Self);
  FEdtDir.Parent := LPnl;
  FEdtDir.Left := 12;
  FEdtDir.Top := 10;
  FEdtDir.Width := 460;
  FEdtDir.Text := ResolveDefaultDir;

  FBtnRun := TButton.Create(Self);
  FBtnRun.Parent := LPnl;
  FBtnRun.Left := 484;
  FBtnRun.Top := 8;
  FBtnRun.Width := 110;
  FBtnRun.Caption := 'Scan && Hash';
  FBtnRun.OnClick := OnRunClick;

  FBtnCancel := TButton.Create(Self);
  FBtnCancel.Parent := LPnl;
  FBtnCancel.Left := 604;
  FBtnCancel.Top := 8;
  FBtnCancel.Width := 80;
  FBtnCancel.Caption := 'Cancel';
  FBtnCancel.Enabled := False;
  FBtnCancel.OnClick := OnCancelClick;

  FProgress := TProgressBar.Create(Self);
  FProgress.Parent := LPnl;
  FProgress.Left := 12;
  FProgress.Top := 40;
  FProgress.Width := 460;
  FProgress.Height := 20;

  FLblStatus := TLabel.Create(Self);
  FLblStatus.Parent := LPnl;
  FLblStatus.Left := 484;
  FLblStatus.Top := 42;
  FLblStatus.Caption := 'Ready | Heartbeat: 0';

  FMemo := TMemo.Create(Self);
  FMemo.Parent := Self;
  FMemo.Align := alClient;
  FMemo.ReadOnly := True;
  FMemo.ScrollBars := ssBoth;
  FMemo.Font.Name := 'Consolas';

  StartHashPool(4);
  FSched := TCoroScheduler.Create;
  FSched.SetWakeupCallback(OnSchedWake, Pointer(Handle));
  SetFileHashWakeTarget(Handle, WM_CORO_WAKE);

  FTimer := TTimer.Create(Self);
  FTimer.Interval := 50;
  FTimer.OnTimer := OnTimerTick;
  FTimer.Enabled := True;

  for I := 1 to ParamCount do
  begin
    LArg := ParamStr(I);
    if SameText(LArg, '--auto-run-and-exit') then
      FAutoRun := True
    else if Pos('--dir=', LowerCase(LArg)) = 1 then
      FEdtDir.Text := Copy(LArg, 7, Length(LArg))
    else if Pos('--out=', LowerCase(LArg)) = 1 then
      FReportFile := Copy(LArg, 7, Length(LArg));
  end;
  if FAutoRun then
    PostMessage(Handle, WM_CORO_WAKE, 1, 0);
end;

destructor TfrmFileHash.Destroy;
begin
  if FTimer <> nil then
    FTimer.Enabled := False;
  TInterlocked.Exchange(FBatch.CancelFlag, 1);
  if HandleAllocated then
    SetFileHashWakeTarget(0, 0);
  StopHashPool;
  FSched.Free;
  inherited Destroy;
end;

procedure TfrmFileHash.CollectFiles(const ADir: string; AList: TStrings);
var
  LRec: TSearchRec;
  LBase: string;
begin
  LBase := IncludeTrailingPathDelimiter(ADir);
  if FindFirst(LBase + '*', faAnyFile, LRec) = 0 then
  begin
    try
      repeat
        if (LRec.Name = '.') or (LRec.Name = '..') then
          Continue;
        if (LRec.Attr and faDirectory) = 0 then
          AList.Add(LBase + LRec.Name);
      until FindNext(LRec) <> 0;
    finally
      FindClose(LRec);
    end;
  end;
end;

procedure TfrmFileHash.StartBatch;
var
  LFiles: TStringList;
  I: Integer;
  LIn: THashFileInput;
begin
  if FRunning then
    Exit;
  LFiles := TStringList.Create;
  try
    CollectFiles(Trim(FEdtDir.Text), LFiles);
    if LFiles.Count = 0 then
    begin
      FMemo.Lines.Text := 'No files found in: ' + Trim(FEdtDir.Text);
      if FAutoRun then
        Close;
      Exit;
    end;

    FMemo.Clear;
    FillChar(FBatch, SizeOf(FBatch), 0);
    SetLength(FBatch.Items, LFiles.Count);
    for I := 0 to LFiles.Count - 1 do
      FBatch.Items[I].FilePath := LFiles[I];
    FBatch.Remaining := LFiles.Count;

    FProgress.Min := 0;
    FProgress.Max := LFiles.Count;
    FProgress.Position := 0;
    FRunning := True;
    FBtnRun.Enabled := False;
    FBtnCancel.Enabled := True;

    FSched.Reserve(LFiles.Count + 16, LFiles.Count * 2, LFiles.Count * 2, 16);
    for I := 0 to LFiles.Count - 1 do
    begin
      FillChar(LIn, SizeOf(LIn), 0);
      LIn.Scheduler := FSched;
      LIn.Batch := @FBatch;
      LIn.Index := I;
      SpawnHashFileWorkflow(LIn);
    end;
    PostMessage(Handle, WM_CORO_WAKE, 0, 0);
  finally
    LFiles.Free;
  end;
end;

procedure TfrmFileHash.UpdateProgress;
var
  I: Integer;
  LLines, LReport: TStringList;
begin
  if not FRunning then
  begin
    FLblStatus.Caption := Format('Ready | Heartbeat: %d', [FHeartbeat]);
    Exit;
  end;

  FProgress.Position := FBatch.Completed;
  FLblStatus.Caption := Format('Hashed %d/%d | Heartbeat: %d',
    [FBatch.Completed, Length(FBatch.Items), FHeartbeat]);

  if FBatch.Remaining > 0 then
    Exit;

  FRunning := False;
  FBtnRun.Enabled := True;
  FBtnCancel.Enabled := False;

  LLines := TStringList.Create;
  try
    for I := 0 to Length(FBatch.Items) - 1 do
    begin
      if FBatch.Items[I].Succeeded then
        LLines.Add(Format('%s  %s', [FBatch.Items[I].Sha256, ExtractFileName(FBatch.Items[I].FilePath)]))
      else
        LLines.Add(Format('ERROR (%s)  %s', [FBatch.Items[I].ErrorMsg, ExtractFileName(FBatch.Items[I].FilePath)]));
    end;
    FMemo.Lines.Assign(LLines);

    if FAutoRun then
    begin
      if FReportFile <> '' then
      begin
        ForceDirectories(ExtractFileDir(FReportFile));
        LReport := TStringList.Create;
        try
          LReport.Add(Format('Total=%d Succeeded=%d Failed=%d Heartbeat=%d',
            [Length(FBatch.Items), FBatch.SucceededCount, FBatch.FailedCount, FHeartbeat]));
          LReport.AddStrings(LLines);
          LReport.SaveToFile(FReportFile, TEncoding.UTF8);
        finally
          LReport.Free;
        end;
      end;
      Close;
    end;
  finally
    LLines.Free;
  end;
end;

procedure TfrmFileHash.OnRunClick(Sender: TObject);
begin
  StartBatch;
end;

procedure TfrmFileHash.OnCancelClick(Sender: TObject);
begin
  TInterlocked.Exchange(FBatch.CancelFlag, 1);
  FLblStatus.Caption := 'Cancelling...';
end;

procedure TfrmFileHash.OnTimerTick(Sender: TObject);
begin
  Inc(FHeartbeat);
  FSched.Poll(64, 8);
  UpdateProgress;
end;

procedure TfrmFileHash.WMCoroWake(var AMsg: TMessage);
begin
  if AMsg.WParam = 1 then
    StartBatch
  else
  begin
    FSched.Poll(64, 8);
    UpdateProgress;
  end;
end;

end.
