program ConfigReader;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ELSE}
  {$APPTYPE CONSOLE}
{$ENDIF}

uses
  SysUtils,
  Classes,
  SyncObjs,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Scheduler,
  Ex01.ConfigReader.AsyncOps,
  Ex01.ConfigReader.Workflow;

procedure OnSchedWake(AUserData: Pointer);
begin
  if AUserData <> nil then
    SyncObjs.TEvent(AUserData).SetEvent;
end;

function ResolveConfigPath: string;
var
  LDir: string;
begin
  if ParamCount >= 1 then
    Exit(ParamStr(1));
  LDir := ExtractFilePath(ParamStr(0));
  if FileExists(LDir + 'sample_config.ini') then
    Exit(LDir + 'sample_config.ini');
  Result := ExpandFileName(LDir + '..\sample_config.ini');
end;

var
  LSched: TCoroScheduler;
  LWakeEv: SyncObjs.TEvent;
  LRes: TConfigResult;
  LIn: TReadConfigInput;
  LLines: TStringList;
  I: Integer;
begin
  LSched := TCoroScheduler.Create;
  LWakeEv := SyncObjs.TEvent.Create(nil, False, False, '');
  try
    FillChar(LRes, SizeOf(LRes), 0);
    LRes.Scheduler := LSched;
    LRes.WakeEvent := LWakeEv;
    LSched.SetWakeupCallback(OnSchedWake, LWakeEv);

    FillChar(LIn, SizeOf(LIn), 0);
    LIn.Scheduler := LSched;
    LIn.FilePath := ResolveConfigPath;
    LIn.ResultPtr := @LRes;

    WriteLn('Reading config asynchronously: ' + LIn.FilePath);
    SpawnReadConfigWorkflow(LIn);

    while (not LRes.Done) or (LSched.ActiveCount > 0) or
          (LSched.ReadyCount > 0) or (LSched.InboxPendingCount > 0) do
    begin
      LSched.Poll(64, 0);
      if (not LRes.Done) and (LSched.ReadyCount = 0) and (LSched.InboxPendingCount = 0) then
        LWakeEv.WaitFor(20);
    end;

    WaitConfigWorkers;
    if not LRes.Succeeded then
    begin
      WriteLn('ERROR: ' + LRes.ErrorMsg);
      Halt(1);
    end;

    LLines := TStringList.Create;
    try
      LLines.Text := LRes.Content;
      WriteLn(Format('Loaded %d line(s):', [LLines.Count]));
      for I := 0 to LLines.Count - 1 do
        if Trim(LLines[I]) <> '' then
          WriteLn('  ' + LLines[I]);
    finally
      LLines.Free;
    end;
    WriteLn('PASS Ex01 ConfigReader');
  finally
    WaitConfigWorkers;
    LWakeEv.Free;
    LSched.Free;
  end;
end.
