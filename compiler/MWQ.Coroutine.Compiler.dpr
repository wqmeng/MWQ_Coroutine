program MWQ.Coroutine.Compiler;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ELSE}
  {$APPTYPE CONSOLE}
{$ENDIF}

uses
  SysUtils,
  Classes,
  MWQ.Coro.Diag,
  MWQ.Coro.Lexer,
  MWQ.Coro.Ast,
  MWQ.Coro.Frontend,
  MWQ.Coro.Emit;

procedure PrintUsage;
begin
  WriteLn('Usage:');
  WriteLn('  Single file: MWQ.Coroutine.Compiler -i <input.coro.pas> [-o <output.pas>] [-m <output.map>] [-d<DEFINE>] [--check] [--emit-line] [--force] [--quiet]');
  WriteLn('  Batch scan:  MWQ.Coroutine.Compiler --scan <src_dir> --out-dir <gen_dir> [--map-dir <map_dir>] [-d<DEFINE>] [--emit-line] [--force] [--quiet]');
end;

function NormalizeDirPath(const ADir: string): string;
begin
  if ADir = '' then
    Result := ''
  else
    Result := ExcludeTrailingPathDelimiter(ExpandFileName(ADir));
end;

procedure CollectCoroFiles(const ADir, ASkipDir1, ASkipDir2: string; AOutList: TStrings);
var
  LRec: TSearchRec;
  LBase, LFull, LNorm, LName: string;
begin
  LNorm := NormalizeDirPath(ADir);
  if ((ASkipDir1 <> '') and SameText(LNorm, ASkipDir1)) or
     ((ASkipDir2 <> '') and SameText(LNorm, ASkipDir2)) then
    Exit;

  LBase := IncludeTrailingPathDelimiter(ADir);
  if FindFirst(LBase + '*', faAnyFile, LRec) = 0 then
  begin
    try
      repeat
        LName := LRec.Name;
        if (LName = '.') or (LName = '..') then
          Continue;
        LFull := LBase + LName;
        if (LRec.Attr and faDirectory) <> 0 then
          CollectCoroFiles(LFull, ASkipDir1, ASkipDir2, AOutList)
        else if (Length(LName) > 9) and
                SameText(Copy(LName, Length(LName) - 8, 9), '.coro.pas') then
        begin
          // Never feed already-generated files back into the translator.
          if not HasGeneratedBanner(LFull) then
            AOutList.Add(LFull);
        end;
      until FindNext(LRec) <> 0;
    finally
      FindClose(LRec);
    end;
  end;
end;

function DeriveOutputUnitName(const AInputFile: string): string;
var
  LBase: string;
begin
  Result := ExtractDeclaredUnitName(AInputFile);
  if Result <> '' then
    Exit;
  LBase := ExtractFileName(AInputFile);
  if (Length(LBase) > 9) and SameText(Copy(LBase, Length(LBase) - 8, 9), '.coro.pas') then
    Result := Copy(LBase, 1, Length(LBase) - 9)
  else
    Result := ChangeFileExt(LBase, '');
end;

function ProcessOneFile(const AInput, AOutput, AMap, AOptsPrefix: string;
  ADefines: TStrings; ACheckOnly, AEmitLine, AForce, AQuiet: Boolean;
  out ASkipped: Boolean): Integer;
var
  LDiags: TCoroDiagList;
  LUnit: TCoroParsedUnit;
  LOpts: TCoroEmitOptions;
  LHash: string;
begin
  ASkipped := False;
  LDiags := TCoroDiagList.Create;
  LUnit := TCoroParsedUnit.Create;
  try
    if (AOutput <> '') and SameText(ExpandFileName(AInput), ExpandFileName(AOutput)) then
    begin
      LDiags.AddError(AOutput, 1, 1, 'CORO009',
        'Output path must differ from input .coro.pas path.');
      LDiags.DumpToStdOut;
      Exit(1);
    end;

    if (AOutput <> '') and FileExists(AOutput) and (not HasGeneratedBanner(AOutput)) then
    begin
      LDiags.AddError(AOutput, 1, 1, 'CORO009',
        'Refusing to overwrite existing handwritten file without generated banner.');
      LDiags.DumpToStdOut;
      Exit(1);
    end;

    LHash := '';
    if (not ACheckOnly) and (AOutput <> '') and (not AForce) and
       IsOutputUpToDate(AInput, AOutput, AMap, ParamStr(0), AOptsPrefix, LHash) then
    begin
      ASkipped := True;
      Exit(0);
    end;

    if not LUnit.ParseAndValidate(AInput, ADefines, LDiags) then
    begin
      LDiags.DumpToStdOut;
      Exit(1);
    end;

    if ACheckOnly or (AOutput = '') then
    begin
      if not AQuiet then
        WriteLn(Format('OK %s (%d coroutine(s), 0 errors)', [AInput, Length(LUnit.Routines)]));
      Exit(0);
    end;

    if ExtractFileDir(AOutput) <> '' then
      ForceDirectories(ExtractFileDir(AOutput));
    if (AMap <> '') and (ExtractFileDir(AMap) <> '') then
      ForceDirectories(ExtractFileDir(AMap));

    if LHash = '' then
      LHash := HashFileFnv1a64(AInput);

    LOpts.InputFile := AInput;
    LOpts.OutputFile := AOutput;
    LOpts.MapFile := AMap;
    LOpts.OptsLine := AOptsPrefix + ' hash=' + LHash;
    LOpts.EmitLineDirective := AEmitLine;
    if not EmitCoroUnit(LUnit, LOpts, LDiags) then
    begin
      LDiags.DumpToStdOut;
      Exit(1);
    end;

    if not AQuiet then
      WriteLn(Format('EMITTED %s -> %s (%d coroutine(s))',
        [AInput, AOutput, Length(LUnit.Routines)]));
    Exit(0);
  finally
    LUnit.Free;
    LDiags.Free;
  end;
end;

function RunCli: Integer;
var
  I, LGenCount, LSkipCount, LCode: Integer;
  LArg, LInput, LOutput, LMap, LScanDir, LOutDir, LMapDir, LOptsPrefix: string;
  LUnitName, LTargetPas, LTargetMap, LSkipOut, LSkipMap: string;
  LCheckOnly, LEmitLine, LForce, LQuiet, LSkipped: Boolean;
  LDefines, LFiles, LSeenUnits: TStringList;
  LDiags: TCoroDiagList;
begin
  LInput := '';
  LOutput := '';
  LMap := '';
  LScanDir := '';
  LOutDir := '';
  LMapDir := '';
  LCheckOnly := False;
  LEmitLine := False;
  LForce := False;
  LQuiet := False;
  LDefines := TStringList.Create;
  LFiles := TStringList.Create;
  LSeenUnits := TStringList.Create;
  LSeenUnits.CaseSensitive := False;
  LDiags := TCoroDiagList.Create;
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
      else if (LArg = '--scan') and (I < ParamCount) then
      begin
        Inc(I);
        LScanDir := ParamStr(I);
      end
      else if (LArg = '--out-dir') and (I < ParamCount) then
      begin
        Inc(I);
        LOutDir := ParamStr(I);
      end
      else if (LArg = '--map-dir') and (I < ParamCount) then
      begin
        Inc(I);
        LMapDir := ParamStr(I);
      end
      else if (Length(LArg) > 2) and (Copy(LArg, 1, 2) = '-d') then
        LDefines.Add(Copy(LArg, 3, Length(LArg) - 2))
      else if LArg = '--check' then
        LCheckOnly := True
      else if LArg = '--emit-line' then
        LEmitLine := True
      else if LArg = '--force' then
        LForce := True
      else if LArg = '--quiet' then
        LQuiet := True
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

    LOptsPrefix := BuildCoroOptsLine(LDefines, LEmitLine);

    if LScanDir <> '' then
    begin
      if not DirectoryExists(LScanDir) then
      begin
        LDiags.AddError(LScanDir, 1, 1, 'CORO010', 'Scan directory does not exist.');
        LDiags.DumpToStdOut;
        Exit(1);
      end;
      if (not LCheckOnly) and (LOutDir = '') then
      begin
        LDiags.AddError('', 0, 0, 'CORO011', '--scan requires --out-dir (or --check).');
        LDiags.DumpToStdOut;
        Exit(2);
      end;
      LSkipOut := NormalizeDirPath(LOutDir);
      LSkipMap := NormalizeDirPath(LMapDir);
      LFiles.Sorted := True;
      CollectCoroFiles(LScanDir, LSkipOut, LSkipMap, LFiles);
      LGenCount := 0;
      LSkipCount := 0;
      for I := 0 to LFiles.Count - 1 do
      begin
        LUnitName := DeriveOutputUnitName(LFiles[I]);
        if LSeenUnits.IndexOf(LUnitName) >= 0 then
        begin
          LDiags.AddError(LFiles[I], 1, 1, 'CORO016',
            Format('Duplicate output unit name "%s" during --scan.', [LUnitName]));
          LDiags.DumpToStdOut;
          Exit(1);
        end;
        LSeenUnits.Add(LUnitName);

        if LCheckOnly then
        begin
          LTargetPas := '';
          LTargetMap := '';
        end
        else
        begin
          LTargetPas := IncludeTrailingPathDelimiter(LOutDir) + LUnitName + '.pas';
          if LMapDir <> '' then
            LTargetMap := IncludeTrailingPathDelimiter(LMapDir) + LUnitName + '.map'
          else
            LTargetMap := '';
        end;
        LCode := ProcessOneFile(LFiles[I], LTargetPas, LTargetMap, LOptsPrefix,
          LDefines, LCheckOnly, LEmitLine, LForce, LQuiet, LSkipped);
        if LCode <> 0 then
          Exit(LCode);
        if LSkipped then
          Inc(LSkipCount)
        else
          Inc(LGenCount);
      end;
      WriteLn(Format('MWQ.Coroutine: %d generated, %d up-to-date (%d template(s) in %s)',
        [LGenCount, LSkipCount, LFiles.Count, LScanDir]));
      Exit(0);
    end;

    if LInput = '' then
    begin
      PrintUsage;
      Exit(2);
    end;

    Result := ProcessOneFile(LInput, LOutput, LMap, LOptsPrefix,
      LDefines, LCheckOnly, LEmitLine, LForce, LQuiet, LSkipped);
    if (Result = 0) and LSkipped and (not LQuiet) then
      WriteLn(Format('UP-TO-DATE %s -> %s', [LInput, LOutput]));
  finally
    LSeenUnits.Free;
    LDiags.Free;
    LFiles.Free;
    LDefines.Free;
  end;
end;

begin
  ExitCode := RunCli;
end.
