unit MWQ.Coroutine.DesignConfig;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  Classes;

const
  /// <summary>Default generated Pascal output directory relative to the project root (Option A).</summary>
  CORO_DEFAULT_GEN_DIR = 'coro_gen';
  /// <summary>Menu caption shown when pre-build code generation is disabled for the selected project.</summary>
  CORO_MENU_CAPTION_ENABLE = 'Enable MWQ Coroutine CodeGen';
  /// <summary>Menu caption shown when pre-build code generation is enabled for the selected project.</summary>
  CORO_MENU_CAPTION_DISABLE = 'Disable MWQ Coroutine CodeGen';

/// <summary>Walks parent directories from AStartDir to locate the MWQ_Coroutine repository root.</summary>
function FindCoroRepoRoot(const AStartDir: string): string;

/// <summary>Builds the Delphi MSBuild PreBuildEvent command (avoiding trailing backslash before quotes).</summary>
function BuildDelphiPreBuildCommand(const ARepoRoot: string): string; overload;

/// <summary>Builds the Delphi MSBuild PreBuildEvent command using paths relative to $(PROJECTDIR).</summary>
function BuildDelphiPreBuildCommand(const ARepoRoot, ASrcDir, AOutDir: string;
  const AMapDir: string = ''): string; overload;

/// <summary>Builds the Lazarus ExecuteBefore command for Option A (project root -> coro_gen).</summary>
function BuildLazarusPreBuildCommand(const ARepoRoot: string): string;

/// <summary>Converts ATargetDir to a path relative to AProjectDir ('.' when equal, absolute across drives).</summary>
function ToRelativeProjectPath(const AProjectDir, ATargetDir: string): string;

/// <summary>Suggests the output directory for ASrcDir: existing sibling gen, or sibling coro_gen.</summary>
function SuggestCoroOutDir(const ASrcDir: string): string;

/// <summary>Scans AProjectDir and AModuleFiles directories (plus coro subdirs) for *.coro.pas sources.</summary>
procedure FindCoroSourceDirs(const AProjectDir: string; AModuleFiles, AOutDirs: TStrings);

/// <summary>Extracts the configured output directory from a MWQ Coroutine pre-build command.</summary>
function ExtractCoroOutDir(const ACommand: string): string;

/// <summary>Returns True when ACommand already invokes the MWQ Coroutine pre-build translator.</summary>
function IsCoroPreBuildEnabled(const ACommand: string): Boolean;

/// <summary>Appends AToolCmd to AExisting using ASeparator if not already enabled.</summary>
function AddCoroPreBuildCommand(const AExisting, AToolCmd, ASeparator: string): string;

/// <summary>Removes only MWQ Coroutine pre-build command segments from AExisting, preserving user commands.</summary>
function RemoveCoroPreBuildCommand(const AExisting, ASeparator: string): string;

/// <summary>Adds AEntry to a semicolon-delimited search path list if not already present.</summary>
function AddSearchPathEntry(const AExisting, AEntry: string): string;

/// <summary>Removes entries matching AEntry from a semicolon-delimited search path list.</summary>
function RemoveSearchPathEntry(const AExisting, AEntry: string): string;

implementation

uses
  SysUtils;

function StripTrailingSeps(const APath: string): string;
begin
  Result := Trim(APath);
  while (Length(Result) > 1) and ((Result[Length(Result)] = '\') or (Result[Length(Result)] = '/')) do
    SetLength(Result, Length(Result) - 1);
end;

function NormalizePathKey(const APath: string): string;
begin
  Result := LowerCase(StringReplace(StripTrailingSeps(APath), '/', '\', [rfReplaceAll]));
  // Normalize leading ".\" so ".\coro_gen" and "coro_gen" compare equal.
  while (Length(Result) > 2) and (Copy(Result, 1, 2) = '.\') do
    Delete(Result, 1, 2);
end;

function IsCoroHookSegment(const ASegment: string): Boolean;
var
  LLower: string;
begin
  LLower := LowerCase(ASegment);
  Result := (Pos('coro-prebuild.bat', LLower) > 0) or
    (Pos('coro-prebuild.sh', LLower) > 0) or
    (Pos('mwq.coroutine.compiler', LLower) > 0);
end;

function FindCoroRepoRoot(const AStartDir: string): string;
var
  LDir, LParent: string;
  LDepth: Integer;
begin
  Result := '';
  LDir := StripTrailingSeps(AStartDir);
  if LDir = '' then
    Exit;
  for LDepth := 0 to 8 do
  begin
    if FileExists(IncludeTrailingPathDelimiter(LDir) + 'tools' + PathDelim + 'coro-prebuild.bat') or
       FileExists(IncludeTrailingPathDelimiter(LDir) + 'tools' + PathDelim + 'coro-prebuild.sh') then
      Exit(LDir);
    LParent := StripTrailingSeps(ExtractFileDir(LDir));
    if (LParent = '') or SameText(LParent, LDir) then
      Break;
    LDir := LParent;
  end;
end;

function FormatMsBuildProjectPath(const ADir: string): string;
var
  LDir: string;
  LIsAbs: Boolean;
begin
  LDir := StringReplace(StripTrailingSeps(ADir), '/', '\', [rfReplaceAll]);
  while (Length(LDir) > 2) and (Copy(LDir, 1, 2) = '.\') do
    Delete(LDir, 1, 2);
  LIsAbs := ((Length(LDir) >= 2) and (LDir[2] = ':')) or
            ((Length(LDir) >= 2) and (LDir[1] = '\') and (LDir[2] = '\'));
  if LIsAbs then
    Result := LDir
  else if (LDir = '') or (LDir = '.') then
    // Include "\" because $(PROJECTDIR) has no trailing backslash in RAD Studio MSBuild,
    // and append "." so a trailing "\" never escapes the closing quote on older IDEs.
    Result := '$(PROJECTDIR)\.'
  else if Copy(LowerCase(LDir), 1, 14) = '$(projectdir)\' then
    Result := LDir
  else
    Result := '$(PROJECTDIR)\' + LDir;
end;

function BuildDelphiPreBuildCommand(const ARepoRoot: string): string;
begin
  Result := BuildDelphiPreBuildCommand(ARepoRoot, '.', CORO_DEFAULT_GEN_DIR, CORO_DEFAULT_GEN_DIR);
end;

function BuildDelphiPreBuildCommand(const ARepoRoot, ASrcDir, AOutDir: string;
  const AMapDir: string = ''): string;
var
  LScript, LSrcArg, LOutArg, LMapArg: string;
begin
  LScript := IncludeTrailingPathDelimiter(StripTrailingSeps(ARepoRoot)) + 'tools\coro-prebuild.bat';
  LSrcArg := FormatMsBuildProjectPath(ASrcDir);
  LOutArg := FormatMsBuildProjectPath(AOutDir);
  if Trim(AMapDir) = '' then
    LMapArg := LOutArg
  else
    LMapArg := FormatMsBuildProjectPath(AMapDir);
  Result := Format('call "%s" "%s" "%s" --map-dir "%s" --emit-line',
    [LScript, LSrcArg, LOutArg, LMapArg]);
end;

function ToRelativeProjectPath(const AProjectDir, ATargetDir: string): string;
var
  LProj, LTarget: string;
begin
  LTarget := StripTrailingSeps(ATargetDir);
  if LTarget = '' then
    Exit('');
  LProj := StripTrailingSeps(AProjectDir);
  if LProj = '' then
    Exit(LTarget);
  LProj := StripTrailingSeps(ExpandFileName(LProj));
  LTarget := StripTrailingSeps(ExpandFileName(LTarget));
  if SameText(LProj, LTarget) then
    Exit('.');
  Result := StripTrailingSeps(ExtractRelativePath(IncludeTrailingPathDelimiter(LProj), LTarget));
  if Result = '' then
    Result := '.';
end;

function SuggestCoroOutDir(const ASrcDir: string): string;
var
  LDir, LParent, LBase, LGenCandidate: string;
begin
  LDir := StripTrailingSeps(ASrcDir);
  if LDir = '' then
    Exit('');
  LBase := ExtractFileName(LDir);
  if SameText(LBase, 'coro') then
  begin
    LParent := StripTrailingSeps(ExtractFileDir(LDir));
    if LParent <> '' then
    begin
      LGenCandidate := LParent + PathDelim + 'gen';
      if DirectoryExists(LGenCandidate) then
        Exit(LGenCandidate);
      Exit(LParent + PathDelim + CORO_DEFAULT_GEN_DIR);
    end;
  end;
  LGenCandidate := LDir + PathDelim + 'gen';
  if DirectoryExists(LGenCandidate) then
    Exit(LGenCandidate);
  Result := LDir + PathDelim + CORO_DEFAULT_GEN_DIR;
end;

function FileHasGeneratedBanner(const AFileName: string): Boolean;
var
  LStream: TFileStream;
  LBuf: array[0..63] of AnsiChar;
  LRead, LStart, I: Integer;
  LHeader: AnsiString;
begin
  Result := False;
  if not FileExists(AFileName) then
    Exit;
  try
    LStream := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
    try
      LRead := LStream.Read(LBuf[0], SizeOf(LBuf));
    finally
      LStream.Free;
    end;
  except
    Exit;
  end;
  LStart := 0;
  if (LRead >= 3) and (Byte(LBuf[0]) = $EF) and (Byte(LBuf[1]) = $BB) and (Byte(LBuf[2]) = $BF) then
    LStart := 3;
  LHeader := '';
  for I := LStart to LRead - 1 do
  begin
    if (LBuf[I] = #13) or (LBuf[I] = #10) then
      Break;
    LHeader := LHeader + LBuf[I];
  end;
  Result := Pos(AnsiString('// @generated-by MWQ.Coroutine.Compiler'), LHeader) = 1;
end;

function DirHasCoroPas(const ADir: string): Boolean;
var
  LRec: TSearchRec;
  LDir, LBase, LName: string;
begin
  Result := False;
  LDir := StripTrailingSeps(ADir);
  if (LDir = '') or (not DirectoryExists(LDir)) then
    Exit;
  LBase := IncludeTrailingPathDelimiter(LDir);
  if FindFirst(LBase + '*.coro.pas', faAnyFile and not faDirectory, LRec) = 0 then
  begin
    try
      repeat
        LName := LRec.Name;
        if (Length(LName) > 9) and
           SameText(Copy(LName, Length(LName) - 8, 9), '.coro.pas') and
           (not FileHasGeneratedBanner(LBase + LName)) then
        begin
          Result := True;
          Break;
        end;
      until FindNext(LRec) <> 0;
    finally
      FindClose(LRec);
    end;
  end;
end;

procedure AddUniqueDir(ADirs: TStrings; const ADir: string);
var
  LNorm, LKey: string;
  I: Integer;
begin
  LNorm := StripTrailingSeps(ADir);
  if LNorm = '' then
    Exit;
  LKey := NormalizePathKey(LNorm);
  for I := 0 to ADirs.Count - 1 do
    if NormalizePathKey(ADirs[I]) = LKey then
      Exit;
  ADirs.Add(LNorm);
end;

procedure FindCoroSourceDirs(const AProjectDir: string; AModuleFiles, AOutDirs: TStrings);
var
  LBaseDirs: TStringList;
  I: Integer;
  LDir, LBase, LParent, LSubCoro: string;
begin
  AOutDirs.Clear;
  LBaseDirs := TStringList.Create;
  try
    if Trim(AProjectDir) <> '' then
      AddUniqueDir(LBaseDirs, ExpandFileName(AProjectDir));
    if AModuleFiles <> nil then
    begin
      for I := 0 to AModuleFiles.Count - 1 do
      begin
        LDir := ExtractFileDir(Trim(AModuleFiles[I]));
        if LDir <> '' then
          AddUniqueDir(LBaseDirs, ExpandFileName(LDir));
      end;
    end;

    for I := 0 to LBaseDirs.Count - 1 do
    begin
      LDir := LBaseDirs[I];
      if DirHasCoroPas(LDir) then
        AddUniqueDir(AOutDirs, LDir);
      LSubCoro := LDir + PathDelim + 'coro';
      if DirHasCoroPas(LSubCoro) then
        AddUniqueDir(AOutDirs, LSubCoro);
      LBase := ExtractFileName(LDir);
      if SameText(LBase, 'gen') or SameText(LBase, CORO_DEFAULT_GEN_DIR) then
      begin
        LParent := StripTrailingSeps(ExtractFileDir(LDir));
        if LParent <> '' then
        begin
          LSubCoro := LParent + PathDelim + 'coro';
          if DirHasCoroPas(LSubCoro) then
            AddUniqueDir(AOutDirs, LSubCoro);
        end;
      end;
    end;
  finally
    LBaseDirs.Free;
  end;
end;

procedure TokenizeCommandSegment(const ASegment: string; ATokens: TStrings);
var
  I, LLen: Integer;
  LInQuote: Boolean;
  LTok: string;
  Ch: Char;
begin
  ATokens.Clear;
  LTok := '';
  LInQuote := False;
  LLen := Length(ASegment);
  I := 1;
  while I <= LLen do
  begin
    Ch := ASegment[I];
    if Ch = '"' then
      LInQuote := not LInQuote
    else if (not LInQuote) and ((Ch = ' ') or (Ch = #9)) then
    begin
      if LTok <> '' then
      begin
        ATokens.Add(LTok);
        LTok := '';
      end;
    end
    else
      LTok := LTok + Ch;
    Inc(I);
  end;
  if LTok <> '' then
    ATokens.Add(LTok);
end;

function StripProjectDirMacro(const APath: string): string;
var
  LNorm: string;
begin
  LNorm := StripTrailingSeps(StringReplace(Trim(APath), '/', '\', [rfReplaceAll]));
  if Copy(LowerCase(LNorm), 1, 14) = '$(projectdir)\' then
    Delete(LNorm, 1, 14)
  else if SameText(LNorm, '$(projectdir)') then
    LNorm := '.';
  while (Length(LNorm) > 2) and (Copy(LNorm, 1, 2) = '.\') do
    Delete(LNorm, 1, 2);
  Result := LNorm;
end;

function ExtractCoroOutDirFromSegment(const ASegment: string): string;
var
  LTokens: TStringList;
  I, LStart: Integer;
  LLower: string;
begin
  Result := '';
  if not IsCoroHookSegment(ASegment) then
    Exit;
  LTokens := TStringList.Create;
  try
    TokenizeCommandSegment(ASegment, LTokens);
    if LTokens.Count = 0 then
      Exit;
    LStart := 0;
    if SameText(LTokens[0], 'call') then
      LStart := 1;
    if LStart >= LTokens.Count then
      Exit;
    LLower := LowerCase(LTokens[LStart]);
    if (Pos('coro-prebuild.bat', LLower) > 0) or (Pos('coro-prebuild.sh', LLower) > 0) then
    begin
      // coro-prebuild <src_dir> <out_dir> [...]
      if LTokens.Count > LStart + 2 then
        Result := StripProjectDirMacro(LTokens[LStart + 2]);
      Exit;
    end;
    if Pos('mwq.coroutine.compiler', LLower) > 0 then
    begin
      for I := LStart + 1 to LTokens.Count - 2 do
        if SameText(LTokens[I], '--out-dir') then
          Exit(StripProjectDirMacro(LTokens[I + 1]));
    end;
  finally
    LTokens.Free;
  end;
end;

function ExtractCoroOutDir(const ACommand: string): string;
var
  LNormalized, LLine, LSeg: string;
  LStart, LPos, LLen, I, LSegStart, LLineLen: Integer;
  LInQuote: Boolean;
begin
  Result := '';
  if Trim(ACommand) = '' then
    Exit;
  LNormalized := StringReplace(ACommand, #13#10, #10, [rfReplaceAll]);
  LNormalized := StringReplace(LNormalized, #13, #10, [rfReplaceAll]);
  LLen := Length(LNormalized);
  LStart := 1;
  while LStart <= LLen + 1 do
  begin
    LPos := LStart;
    while (LPos <= LLen) and (LNormalized[LPos] <> #10) do
      Inc(LPos);
    LLine := Trim(Copy(LNormalized, LStart, LPos - LStart));
    if (LLine <> '') and IsCoroHookSegment(LLine) then
    begin
      LInQuote := False;
      LSegStart := 1;
      LLineLen := Length(LLine);
      I := 1;
      while I <= LLineLen do
      begin
        if LLine[I] = '"' then
          LInQuote := not LInQuote
        else if (not LInQuote) and (I < LLineLen) and (LLine[I] = '&') and (LLine[I + 1] = '&') then
        begin
          LSeg := Trim(Copy(LLine, LSegStart, I - LSegStart));
          Result := ExtractCoroOutDirFromSegment(LSeg);
          if Result <> '' then
            Exit;
          Inc(I, 2);
          LSegStart := I;
          Continue;
        end;
        Inc(I);
      end;
      LSeg := Trim(Copy(LLine, LSegStart, LLineLen - LSegStart + 1));
      Result := ExtractCoroOutDirFromSegment(LSeg);
      if Result <> '' then
        Exit;
    end;
    if LPos > LLen then
      Break;
    LStart := LPos + 1;
  end;
end;

function BuildLazarusPreBuildCommand(const ARepoRoot: string): string;
var
  LRoot, LScript: string;
begin
  LRoot := IncludeTrailingPathDelimiter(StripTrailingSeps(ARepoRoot));
  {$IFDEF MSWINDOWS}
  LScript := LRoot + 'tools\coro-prebuild.bat';
  Result := Format('"%s" . %s --map-dir %s --emit-line -dFPC',
    [LScript, CORO_DEFAULT_GEN_DIR, CORO_DEFAULT_GEN_DIR]);
  {$ELSE}
  LScript := LRoot + 'tools/coro-prebuild.sh';
  Result := Format('"%s" . %s --map-dir %s --emit-line -dFPC',
    [LScript, CORO_DEFAULT_GEN_DIR, CORO_DEFAULT_GEN_DIR]);
  {$ENDIF}
end;

function IsCoroPreBuildEnabled(const ACommand: string): Boolean;
begin
  Result := IsCoroHookSegment(ACommand);
end;

function AddCoroPreBuildCommand(const AExisting, AToolCmd, ASeparator: string): string;
var
  LTrimmed: string;
begin
  if IsCoroPreBuildEnabled(AExisting) then
    Exit(AExisting);
  LTrimmed := Trim(AExisting);
  if LTrimmed = '' then
    Result := AToolCmd
  else
    Result := LTrimmed + ASeparator + AToolCmd;
end;

function RemoveHookFromLine(const ALine: string): string;
var
  I, LStart, LLen: Integer;
  LInQuote: Boolean;
  LSeg, LOut: string;
begin
  LOut := '';
  LInQuote := False;
  LStart := 1;
  LLen := Length(ALine);
  I := 1;
  while I <= LLen do
  begin
    if ALine[I] = '"' then
      LInQuote := not LInQuote
    else if (not LInQuote) and (I < LLen) and (ALine[I] = '&') and (ALine[I + 1] = '&') then
    begin
      LSeg := Trim(Copy(ALine, LStart, I - LStart));
      if (LSeg <> '') and (not IsCoroHookSegment(LSeg)) then
      begin
        if LOut <> '' then
          LOut := LOut + ' && ';
        LOut := LOut + LSeg;
      end;
      Inc(I, 2);
      LStart := I;
      Continue;
    end;
    Inc(I);
  end;

  LSeg := Trim(Copy(ALine, LStart, LLen - LStart + 1));
  if (LSeg <> '') and (not IsCoroHookSegment(LSeg)) then
  begin
    if LOut <> '' then
      LOut := LOut + ' && ';
    LOut := LOut + LSeg;
  end;
  Result := LOut;
end;

function RemoveCoroPreBuildCommand(const AExisting, ASeparator: string): string;
var
  LNormalized, LLine, LKept: string;
  LStart, LPos, LLen: Integer;
begin
  Result := '';
  if Trim(AExisting) = '' then
    Exit;
  LNormalized := StringReplace(AExisting, #13#10, #10, [rfReplaceAll]);
  LNormalized := StringReplace(LNormalized, #13, #10, [rfReplaceAll]);
  LLen := Length(LNormalized);
  LStart := 1;
  while LStart <= LLen + 1 do
  begin
    LPos := LStart;
    while (LPos <= LLen) and (LNormalized[LPos] <> #10) do
      Inc(LPos);
    LLine := Trim(Copy(LNormalized, LStart, LPos - LStart));
    if LLine <> '' then
    begin
      LKept := RemoveHookFromLine(LLine);
      if LKept <> '' then
      begin
        if Result <> '' then
          Result := Result + ASeparator;
        Result := Result + LKept;
      end;
    end;
    if LPos > LLen then
      Break;
    LStart := LPos + 1;
  end;
end;

procedure SplitSearchPaths(const APaths: string; AOut: TStrings);
var
  LStart, LPos, LLen: Integer;
begin
  AOut.Clear;
  LLen := Length(APaths);
  LStart := 1;
  while LStart <= LLen + 1 do
  begin
    LPos := LStart;
    while (LPos <= LLen) and (APaths[LPos] <> ';') do
      Inc(LPos);
    AOut.Add(Copy(APaths, LStart, LPos - LStart));
    if LPos > LLen then
      Break;
    LStart := LPos + 1;
  end;
end;

function JoinSearchPaths(AItems: TStrings): string;
var
  I: Integer;
  LItem: string;
begin
  Result := '';
  for I := 0 to AItems.Count - 1 do
  begin
    LItem := Trim(AItems[I]);
    if LItem = '' then
      Continue;
    if Result <> '' then
      Result := Result + ';';
    Result := Result + LItem;
  end;
end;

function AddSearchPathEntry(const AExisting, AEntry: string): string;
var
  LItems: TStringList;
  LKey: string;
  I: Integer;
  LFound: Boolean;
begin
  LKey := NormalizePathKey(AEntry);
  if LKey = '' then
    Exit(AExisting);
  LItems := TStringList.Create;
  try
    SplitSearchPaths(AExisting, LItems);
    LFound := False;
    for I := 0 to LItems.Count - 1 do
      if NormalizePathKey(LItems[I]) = LKey then
      begin
        LFound := True;
        Break;
      end;
    if not LFound then
      LItems.Add(Trim(AEntry));
    Result := JoinSearchPaths(LItems);
  finally
    LItems.Free;
  end;
end;

function RemoveSearchPathEntry(const AExisting, AEntry: string): string;
var
  LItems: TStringList;
  LKey: string;
  I: Integer;
begin
  LKey := NormalizePathKey(AEntry);
  if (LKey = '') or (Trim(AExisting) = '') then
    Exit(AExisting);
  LItems := TStringList.Create;
  try
    SplitSearchPaths(AExisting, LItems);
    for I := LItems.Count - 1 downto 0 do
      if NormalizePathKey(LItems[I]) = LKey then
        LItems.Delete(I);
    Result := JoinSearchPaths(LItems);
  finally
    LItems.Free;
  end;
end;

end.
