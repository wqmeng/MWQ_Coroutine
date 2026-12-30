program SqliteBenchDemo;

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.IOUtils,
  System.Diagnostics,
  Ex07.SqliteBench.Suite in 'Ex07.SqliteBench.Suite.pas';

function ArgValue(const AName: string): string;
var
  I: Integer;
  LPrefix, LArg: string;
begin
  Result := '';
  LPrefix := '--' + AName + '=';
  for I := 1 to ParamCount do
  begin
    LArg := ParamStr(I);
    if SameText(Copy(LArg, 1, Length(LPrefix)), LPrefix) then
      Exit(Copy(LArg, Length(LPrefix) + 1, MaxInt));
  end;
end;

function FindDefaultSqliteDll: string;
var
  LAppDir, LSub, LCand: string;
begin
  LAppDir := ExtractFilePath(ParamStr(0));
  if TFile.Exists(TPath.Combine(LAppDir, 'sqlite3.dll')) then
    Exit(TPath.Combine(LAppDir, 'sqlite3.dll'));
  LSub := {$IFDEF WIN64}'bin\win64\sqlite3.dll'{$ELSE}'bin\win32\sqlite3.dll'{$ENDIF};
  LCand := TPath.Combine(LAppDir, LSub);
  if TFile.Exists(LCand) then
    Exit(LCand);
  LCand := ExpandFileName(TPath.Combine(LAppDir, '..\' + LSub));
  if TFile.Exists(LCand) then
    Exit(LCand);
  Result := 'sqlite3.dll';
end;

var
  LOpt: TSqliteBenchOptions;
  LTempDir: string;
  LOk: Boolean;
begin
  LOpt.SqliteDllPath := ArgValue('sqlite');
  if LOpt.SqliteDllPath = '' then
    LOpt.SqliteDllPath := FindDefaultSqliteDll;

  LOpt.RealDbPath := ArgValue('real-db');
  LOpt.OutReportPath := ArgValue('out');
  LOpt.BatchRows := StrToIntDef(ArgValue('rows'), 10000);
  LOpt.LookupCount := StrToIntDef(ArgValue('lookups'), 2000);
  LOpt.ScanRounds := StrToIntDef(ArgValue('scans'), 3);
  LOpt.UpdateRows := StrToIntDef(ArgValue('updates'), 5000);
  LOpt.NewsPageCalls := StrToIntDef(ArgValue('pages'), 100);

  LTempDir := ArgValue('workdir');
  if LTempDir = '' then
    LTempDir := TPath.Combine(TPath.GetTempPath, 'mwq_sqlite_bench_' + IntToStr(TStopwatch.GetTimeStamp));
  LOpt.WorkDir := LTempDir;

  try
    LOk := RunSqliteBenchSuite(LOpt);
    if LOk then
      ExitCode := 0
    else
      ExitCode := 1;
  except
    on E: Exception do
    begin
      Writeln('FATAL: ', E.ClassName, ': ', E.Message);
      ExitCode := 2;
    end;
  end;

  if ArgValue('workdir') = '' then
    try
      if TDirectory.Exists(LTempDir) then
        TDirectory.Delete(LTempDir, True);
    except
    end;
end.
