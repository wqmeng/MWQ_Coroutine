program MWQ.Coroutine.Compiler;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

uses
  SysUtils,
  Classes,
  MWQ.Coro.Diag,
  MWQ.Coro.Frontend;

procedure PrintUsage;
begin
  WriteLn('Usage: MWQ.Coroutine.Compiler -i <input.coro.pas> [-o <output.pas>] [-m <output.map>] [-d<DEFINE>] [--check] [--emit-line]');
end;

function RunCli: Integer;
var
  I: Integer;
  LArg, LInput, LOutput, LMap: string;
  LCheckOnly, LEmitLine: Boolean;
  LDefines: TStringList;
  LDiags: TCoroDiagList;
  LUnit: TCoroParsedUnit;
begin
  LInput := '';
  LOutput := '';
  LMap := '';
  LCheckOnly := False;
  LEmitLine := False;
  LDefines := TStringList.Create;
  LDiags := TCoroDiagList.Create;
  LUnit := TCoroParsedUnit.Create;
  try
    I := 1;
    while I <= ParamCount do
    begin
      LArg := ParamStr(I);
      if (LArg = '-i') and (I < ParamCount) then
      begin
        Inc(I);
        LInput := ParamStr(I);
      end
      else if (LArg = '-o') and (I < ParamCount) then
      begin
        Inc(I);
        LOutput := ParamStr(I);
      end
      else if (LArg = '-m') and (I < ParamCount) then
      begin
        Inc(I);
        LMap := ParamStr(I);
      end
      else if (Length(LArg) > 2) and (Copy(LArg, 1, 2) = '-d') then
        LDefines.Add(Copy(LArg, 3, Length(LArg) - 2))
      else if LArg = '--check' then
        LCheckOnly := True
      else if LArg = '--emit-line' then
        LEmitLine := True
      else if (LArg = '-h') or (LArg = '--help') then
      begin
        PrintUsage;
        Exit(0);
      end
      else
      begin
        LDiags.AddError('', 0, 0, 'CORO011', 'Unknown argument: ' + LArg);
        LDiags.DumpToStdOut;
        PrintUsage;
        Exit(2);
      end;
      Inc(I);
    end;

    if LInput = '' then
    begin
      PrintUsage;
      Exit(2);
    end;

    if (LOutput <> '') and SameText(ExpandFileName(LInput), ExpandFileName(LOutput)) then
    begin
      LDiags.AddError(LOutput, 1, 1, 'CORO009',
        'Output path must differ from input .coro.pas path.');
      LDiags.DumpToStdOut;
      Exit(1);
    end;

    if (LOutput <> '') and FileExists(LOutput) and (not HasGeneratedBanner(LOutput)) then
    begin
      LDiags.AddError(LOutput, 1, 1, 'CORO009',
        'Refusing to overwrite existing handwritten file without generated banner.');
      LDiags.DumpToStdOut;
      Exit(1);
    end;

    if not LUnit.ParseAndValidate(LInput, LDefines, LDiags) then
    begin
      LDiags.DumpToStdOut;
      Exit(1);
    end;

    if LCheckOnly or (LOutput = '') then
    begin
      WriteLn(Format('OK %s (%d coroutine(s), 0 errors)', [LInput, Length(LUnit.Routines)]));
      Exit(0);
    end;

    // Emission is implemented in the next step (M6 Step 3).
    if LEmitLine or (LMap <> '') then
      ;
    LDiags.AddError(LOutput, 1, 1, 'CORO099',
      'Code emission is not enabled yet; pass --check to validate.');
    LDiags.DumpToStdOut;
    Exit(3);
  finally
    LUnit.Free;
    LDiags.Free;
    LDefines.Free;
  end;
end;

begin
  ExitCode := RunCli;
end.
