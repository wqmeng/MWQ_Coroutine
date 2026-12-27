unit MWQ.Coroutine.DesignConfig;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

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
function BuildDelphiPreBuildCommand(const ARepoRoot: string): string;

/// <summary>Builds the Lazarus ExecuteBefore command for Option A (project root -> coro_gen).</summary>
function BuildLazarusPreBuildCommand(const ARepoRoot: string): string;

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
  SysUtils,
  Classes;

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

function BuildDelphiPreBuildCommand(const ARepoRoot: string): string;
var
  LScript: string;
begin
  LScript := IncludeTrailingPathDelimiter(StripTrailingSeps(ARepoRoot)) + 'tools\coro-prebuild.bat';
  // Include "\" because $(PROJECTDIR) has no trailing backslash in RAD Studio MSBuild,
  // and append "." so a trailing "\" never escapes the closing quote on older IDEs.
  Result := Format('call "%s" "$(PROJECTDIR)\." "$(PROJECTDIR)\%s" --map-dir "$(PROJECTDIR)\%s" --emit-line',
    [LScript, CORO_DEFAULT_GEN_DIR, CORO_DEFAULT_GEN_DIR]);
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
