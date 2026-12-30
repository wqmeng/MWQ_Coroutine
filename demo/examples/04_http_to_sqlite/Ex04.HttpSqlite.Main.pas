unit Ex04.HttpSqlite.Main;

interface

uses
  Winapi.Windows,
  Winapi.Messages,
  System.SysUtils,
  System.Classes,
  Vcl.Controls,
  Vcl.Forms,
  Vcl.StdCtrls,
  Vcl.ExtCtrls,
  MWQ.Coroutine.Scheduler,
  Ex04.HttpSqlite.AsyncOps,
  Ex04.HttpSqlite.Workflow;

const
  WM_CORO_WAKE = WM_APP + 204;

type
  TfrmHttpSqlite = class(TForm)
  private
    FEdtUrl: TEdit;
    FEdtDb: TEdit;
    FBtnRun: TButton;
    FLblHeartbeat: TLabel;
    FMemo: TMemo;
    FTimer: TTimer;
    FSched: TCoroScheduler;
    FLocalSrv: TLocalJsonServer;
    FCtx: THttpSqliteCtx;
    FSqliteDll: string;
    FHeartbeat: Integer;
    FAutoRun: Boolean;
    FReportFile: string;
    procedure OnRunClick(Sender: TObject);
    procedure OnTimerTick(Sender: TObject);
    procedure StartPipeline;
    procedure CheckFinished;
    procedure WMCoroWake(var AMsg: TMessage); message WM_CORO_WAKE;
  protected
    procedure CreateParams(var Params: TCreateParams); override;
  public
    constructor Create(AOwner: TComponent); override;
    constructor CreateNew(AOwner: TComponent; Dummy: Integer = 0); override;
    destructor Destroy; override;
  end;

var
  GMainForm: TfrmHttpSqlite;

implementation

procedure TfrmHttpSqlite.CreateParams(var Params: TCreateParams);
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

function FindDefaultSqliteDll: string;
const
  {$IFDEF WIN64}
  CANDIDATES: array[0..1] of string = (
    'D:\rad\Alcinoe\Archive\Libraries\dll\sqlite3\win64\sqlite3.dll',
    'sqlite3.dll'
  );
  {$ELSE}
  CANDIDATES: array[0..1] of string = (
    'D:\rad\Alcinoe\Archive\Libraries\dll\sqlite3\win32\sqlite3.dll',
    'sqlite3.dll'
  );
  {$ENDIF}
var
  I: Integer;
begin
  for I := 0 to High(CANDIDATES) do
    if FileExists(CANDIDATES[I]) then
      Exit(CANDIDATES[I]);
  Result := 'sqlite3.dll';
end;

constructor TfrmHttpSqlite.Create(AOwner: TComponent);
begin
  // DFM-less form: bypass resource lookup performed by TCustomForm.Create.
  CreateNew(AOwner, 0);
end;

constructor TfrmHttpSqlite.CreateNew(AOwner: TComponent; Dummy: Integer);
var
  LPnl: TPanel;
  I: Integer;
  LArg: string;
begin
  inherited CreateNew(AOwner, Dummy);
  Caption := 'MWQ Coroutine Example 04 - HTTP JSON -> Native SQLite3 [VCL]';
  Width := 780;
  Height := 460;
  Position := poScreenCenter;

  LPnl := TPanel.Create(Self);
  LPnl.Parent := Self;
  LPnl.Align := alTop;
  LPnl.Height := 80;
  LPnl.BevelOuter := bvNone;

  FEdtUrl := TEdit.Create(Self);
  FEdtUrl.Parent := LPnl;
  FEdtUrl.Left := 12;
  FEdtUrl.Top := 10;
  FEdtUrl.Width := 490;

  FEdtDb := TEdit.Create(Self);
  FEdtDb.Parent := LPnl;
  FEdtDb.Left := 12;
  FEdtDb.Top := 42;
  FEdtDb.Width := 490;
  FEdtDb.Text := ExtractFilePath(ParamStr(0)) + 'quotes_example.db';

  FBtnRun := TButton.Create(Self);
  FBtnRun.Parent := LPnl;
  FBtnRun.Left := 516;
  FBtnRun.Top := 10;
  FBtnRun.Width := 130;
  FBtnRun.Height := 56;
  FBtnRun.Caption := 'Fetch && Save';
  FBtnRun.OnClick := OnRunClick;

  FLblHeartbeat := TLabel.Create(Self);
  FLblHeartbeat.Parent := LPnl;
  FLblHeartbeat.Left := 658;
  FLblHeartbeat.Top := 30;
  FLblHeartbeat.Caption := 'Heartbeat: 0';

  FMemo := TMemo.Create(Self);
  FMemo.Parent := Self;
  FMemo.Align := alClient;
  FMemo.ReadOnly := True;
  FMemo.ScrollBars := ssVertical;

  FLocalSrv := TLocalJsonServer.Create;
  FLocalSrv.Start;
  FEdtUrl.Text := Format('http://127.0.0.1:%d/quote.json', [FLocalSrv.Port]);
  FSqliteDll := FindDefaultSqliteDll;

  FSched := TCoroScheduler.Create;
  FSched.SetWakeupCallback(OnSchedWake, Pointer(Handle));
  SetHttpSqliteWakeTarget(Handle, WM_CORO_WAKE);

  FTimer := TTimer.Create(Self);
  FTimer.Interval := 50;
  FTimer.OnTimer := OnTimerTick;
  FTimer.Enabled := True;

  for I := 1 to ParamCount do
  begin
    LArg := ParamStr(I);
    if SameText(LArg, '--auto-run-and-exit') then
      FAutoRun := True
    else if Pos('--sqlite=', LowerCase(LArg)) = 1 then
      FSqliteDll := Copy(LArg, 10, Length(LArg))
    else if Pos('--db=', LowerCase(LArg)) = 1 then
      FEdtDb.Text := Copy(LArg, 6, Length(LArg))
    else if Pos('--out=', LowerCase(LArg)) = 1 then
      FReportFile := Copy(LArg, 7, Length(LArg));
  end;
  if FAutoRun then
    PostMessage(Handle, WM_CORO_WAKE, 1, 0);
end;

destructor TfrmHttpSqlite.Destroy;
begin
  if FTimer <> nil then
    FTimer.Enabled := False;
  if HandleAllocated then
    SetHttpSqliteWakeTarget(0, 0);
  WaitHttpSqliteWorkers;
  FSched.Free;
  if FLocalSrv <> nil then
  begin
    FLocalSrv.StopServer;
    FLocalSrv.WaitFor;
    FLocalSrv.Free;
  end;
  inherited Destroy;
end;

procedure TfrmHttpSqlite.StartPipeline;
var
  LIn: THttpToSqliteInput;
begin
  if not FBtnRun.Enabled then
    Exit;
  FillChar(FCtx, SizeOf(FCtx), 0);
  FillChar(LIn, SizeOf(LIn), 0);
  LIn.Scheduler := FSched;
  LIn.Url := Trim(FEdtUrl.Text);
  LIn.DbPath := Trim(FEdtDb.Text);
  LIn.SqliteDllPath := FSqliteDll;
  LIn.Ctx := @FCtx;

  FBtnRun.Enabled := False;
  SpawnHttpToSqliteWorkflow(LIn);
  PostMessage(Handle, WM_CORO_WAKE, 0, 0);
end;

procedure TfrmHttpSqlite.CheckFinished;
var
  LReport: TStringList;
begin
  if not FCtx.Done then
    Exit;
  FBtnRun.Enabled := True;
  if FCtx.Succeeded then
    FMemo.Lines.Text := 'Saved rows (latest first):' + sLineBreak + FCtx.SavedRowsText
  else
    FMemo.Lines.Text := 'ERROR: ' + FCtx.ErrorMsg;

  if FAutoRun then
  begin
    if FReportFile <> '' then
    begin
      ForceDirectories(ExtractFileDir(FReportFile));
      LReport := TStringList.Create;
      try
        LReport.Add(Format('Succeeded=%s Err=%s', [BoolToStr(FCtx.Succeeded, True), FCtx.ErrorMsg]));
        LReport.Add(FCtx.SavedRowsText);
        LReport.SaveToFile(FReportFile, TEncoding.UTF8);
      finally
        LReport.Free;
      end;
    end;
    Close;
  end;
end;

procedure TfrmHttpSqlite.OnRunClick(Sender: TObject);
begin
  StartPipeline;
end;

procedure TfrmHttpSqlite.OnTimerTick(Sender: TObject);
begin
  Inc(FHeartbeat);
  FLblHeartbeat.Caption := Format('Heartbeat: %d', [FHeartbeat]);
  FSched.Poll(64, 8);
  CheckFinished;
end;

procedure TfrmHttpSqlite.WMCoroWake(var AMsg: TMessage);
begin
  if AMsg.WParam = 1 then
    StartPipeline
  else
  begin
    FSched.Poll(64, 8);
    CheckFinished;
  end;
end;

end.
