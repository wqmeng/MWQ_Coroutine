unit Ex03.HttpRetry.Main;

interface

uses
  Winapi.Windows,
  Winapi.Messages,
  Winapi.WinSock2,
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  Vcl.Controls,
  Vcl.Forms,
  Vcl.StdCtrls,
  Vcl.ExtCtrls,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Scheduler,
  Demo.Coro.HttpServer,
  Ex03.HttpRetry.AsyncOps,
  Ex03.HttpRetry.Workflow;

const
  WM_CORO_WAKE = WM_APP + 203;

type
  TfrmHttpRetry = class(TForm)
  private
    FEdtUrl: TEdit;
    FBtnRun: TButton;
    FBtnCancel: TButton;
    FLblHeartbeat: TLabel;
    FMemo: TMemo;
    FTimer: TTimer;
    FSched: TCoroScheduler;
    FLoopback: TDemoLoopbackServer;
    FCtx: THttpRetryCtx;
    FActiveHandle: TCoroHandle;
    FRunning: Boolean;
    FHeartbeat: Integer;
    FAutoRun: Boolean;
    FReportFile: string;
    procedure OnRunClick(Sender: TObject);
    procedure OnCancelClick(Sender: TObject);
    procedure OnTimerTick(Sender: TObject);
    procedure OnLogMessage(const AMsg: string);
    procedure StartFetch;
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
  GMainForm: TfrmHttpRetry;

implementation

procedure TfrmHttpRetry.CreateParams(var Params: TCreateParams);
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

constructor TfrmHttpRetry.Create(AOwner: TComponent);
begin
  // DFM-less form: bypass resource lookup performed by TCustomForm.Create.
  CreateNew(AOwner, 0);
end;

constructor TfrmHttpRetry.CreateNew(AOwner: TComponent; Dummy: Integer);
var
  LPnl: TPanel;
  I: Integer;
  LArg: string;
  LWsa: TWSAData;
begin
  inherited CreateNew(AOwner, Dummy);
  Caption := 'MWQ Coroutine Example 03 - HTTP GET with Retry & Cancel [VCL]';
  Width := 760;
  Height := 460;
  Position := poScreenCenter;

  LPnl := TPanel.Create(Self);
  LPnl.Parent := Self;
  LPnl.Align := alTop;
  LPnl.Height := 48;
  LPnl.BevelOuter := bvNone;

  FEdtUrl := TEdit.Create(Self);
  FEdtUrl.Parent := LPnl;
  FEdtUrl.Left := 12;
  FEdtUrl.Top := 12;
  FEdtUrl.Width := 340;

  FBtnRun := TButton.Create(Self);
  FBtnRun.Parent := LPnl;
  FBtnRun.Left := 362;
  FBtnRun.Top := 10;
  FBtnRun.Width := 110;
  FBtnRun.Caption := 'Fetch (Retry x3)';
  FBtnRun.OnClick := OnRunClick;

  FBtnCancel := TButton.Create(Self);
  FBtnCancel.Parent := LPnl;
  FBtnCancel.Left := 480;
  FBtnCancel.Top := 10;
  FBtnCancel.Width := 80;
  FBtnCancel.Caption := 'Cancel';
  FBtnCancel.Enabled := False;
  FBtnCancel.OnClick := OnCancelClick;

  FLblHeartbeat := TLabel.Create(Self);
  FLblHeartbeat.Parent := LPnl;
  FLblHeartbeat.Left := 574;
  FLblHeartbeat.Top := 16;
  FLblHeartbeat.Caption := 'UI Heartbeat: 0';

  FMemo := TMemo.Create(Self);
  FMemo.Parent := Self;
  FMemo.Align := alClient;
  FMemo.ReadOnly := True;
  FMemo.ScrollBars := ssVertical;

  WSAStartup($0202, LWsa);
  FLoopback := TDemoLoopbackServer.Create;
  FLoopback.Start;
  FEdtUrl.Text := Format('http://127.0.0.1:%d/status', [FLoopback.Port]);

  FSched := TCoroScheduler.Create;
  FSched.SetWakeupCallback(OnSchedWake, Pointer(Handle));
  SetHttpRetryWakeTarget(Handle, WM_CORO_WAKE);
  FActiveHandle := CORO_INVALID_HANDLE;

  FTimer := TTimer.Create(Self);
  FTimer.Interval := 50;
  FTimer.OnTimer := OnTimerTick;
  FTimer.Enabled := True;

  for I := 1 to ParamCount do
  begin
    LArg := ParamStr(I);
    if SameText(LArg, '--auto-run-and-exit') then
      FAutoRun := True
    else if Pos('--out=', LowerCase(LArg)) = 1 then
      FReportFile := Copy(LArg, 7, Length(LArg));
  end;
  if FAutoRun then
    PostMessage(Handle, WM_CORO_WAKE, 1, 0);
end;

destructor TfrmHttpRetry.Destroy;
begin
  if FTimer <> nil then
    FTimer.Enabled := False;
  TInterlocked.Exchange(FCtx.CancelFlag, 1);
  if HandleAllocated then
    SetHttpRetryWakeTarget(0, 0);
  WaitHttpRetryWorkers;
  FSched.Free;
  if FLoopback <> nil then
  begin
    FLoopback.StopServer;
    FLoopback.WaitFor;
    FLoopback.Free;
  end;
  inherited Destroy;
end;

procedure TfrmHttpRetry.OnLogMessage(const AMsg: string);
begin
  FMemo.Lines.Add(Format('[%s] %s', [FormatDateTime('hh:nn:ss.zzz', Now), AMsg]));
end;

procedure TfrmHttpRetry.StartFetch;
var
  LIn: THttpRetryInput;
begin
  if not FBtnRun.Enabled then
    Exit;
  FMemo.Clear;
  FillChar(FCtx, SizeOf(FCtx), 0);
  FCtx.OnLog := OnLogMessage;
  FillChar(LIn, SizeOf(LIn), 0);
  LIn.Scheduler := FSched;
  LIn.Url := Trim(FEdtUrl.Text);
  LIn.MaxRetry := 3;
  // Simulate 2 transient failures so the 3rd attempt demonstrates retry recovery.
  LIn.SimulateFailCount := 2;
  LIn.Ctx := @FCtx;

  FRunning := True;
  FBtnRun.Enabled := False;
  FBtnCancel.Enabled := True;
  FActiveHandle := SpawnHttpRetryWorkflow(LIn);
  PostMessage(Handle, WM_CORO_WAKE, 0, 0);
end;

procedure TfrmHttpRetry.CheckFinished;
var
  LReport: TStringList;
begin
  if (not FRunning) or (not FCtx.Done) then
    Exit;
  FRunning := False;
  FActiveHandle := CORO_INVALID_HANDLE;
  FBtnRun.Enabled := True;
  FBtnCancel.Enabled := False;
  if FCtx.Succeeded then
    OnLogMessage(Format('DONE (attempts=%d): %s', [FCtx.AttemptsUsed, FCtx.ResponseBody]))
  else
    OnLogMessage('FAILED: ' + FCtx.ErrorMsg);

  if FAutoRun then
  begin
    if FReportFile <> '' then
    begin
      ForceDirectories(ExtractFileDir(FReportFile));
      LReport := TStringList.Create;
      try
        LReport.Add(Format('Succeeded=%s Attempts=%d Heartbeat=%d Body=%s Err=%s',
          [BoolToStr(FCtx.Succeeded, True), FCtx.AttemptsUsed, FHeartbeat,
           FCtx.ResponseBody, FCtx.ErrorMsg]));
        LReport.SaveToFile(FReportFile, TEncoding.UTF8);
      finally
        LReport.Free;
      end;
    end;
    Close;
  end;
end;

procedure TfrmHttpRetry.OnRunClick(Sender: TObject);
begin
  StartFetch;
end;

procedure TfrmHttpRetry.OnCancelClick(Sender: TObject);
begin
  TInterlocked.Exchange(FCtx.CancelFlag, 1);
  if FActiveHandle.Generation <> 0 then
    FSched.CancelByHandle(FActiveHandle);
  OnLogMessage('Cancel requested...');
end;

procedure TfrmHttpRetry.OnTimerTick(Sender: TObject);
begin
  Inc(FHeartbeat);
  FLblHeartbeat.Caption := Format('UI Heartbeat: %d', [FHeartbeat]);
  FSched.Poll(64, 8);
  CheckFinished;
end;

procedure TfrmHttpRetry.WMCoroWake(var AMsg: TMessage);
begin
  if AMsg.WParam = 1 then
    StartFetch
  else
  begin
    FSched.Poll(64, 8);
    CheckFinished;
  end;
end;

end.
