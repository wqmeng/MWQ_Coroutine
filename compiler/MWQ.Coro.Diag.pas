unit MWQ.Coro.Diag;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  Classes;

const
  CORO_GENERATED_BANNER = '// @generated-by MWQ.Coroutine.Compiler';
  CORO_OPTS_PREFIX = '// @coro-opts: ';

type
  /// <summary>Severity level for compiler diagnostics.</summary>
  TCoroDiagSeverity = (dsWarning, dsError);

  /// <summary>Single compiler diagnostic referencing an original source location.</summary>
  TCoroDiag = record
    Severity: TCoroDiagSeverity;
    FileName: string;
    Line: Integer;
    Col: Integer;
    Code: string;
    Message: string;
  end;

  /// <summary>Accumulates diagnostics and formats them as file(line,col): kind [CODE]: msg.</summary>
  TCoroDiagList = class
  private
    FItems: array of TCoroDiag;
    FCount: Integer;
    FErrorCount: Integer;
    function GetItem(AIndex: Integer): TCoroDiag;
  public
    /// <summary>Appends a warning or error diagnostic.</summary>
    procedure Add(ASeverity: TCoroDiagSeverity; const AFileName: string;
      ALine, ACol: Integer; const ACode, AMessage: string);
    /// <summary>Appends an error diagnostic.</summary>
    procedure AddError(const AFileName: string; ALine, ACol: Integer;
      const ACode, AMessage: string);
    /// <summary>Formats one diagnostic using Delphi/FPC compatible location syntax.</summary>
    class function FormatDiag(const ADiag: TCoroDiag): string;
    /// <summary>Writes all diagnostics to standard output.</summary>
    procedure DumpToStdOut;
    property Count: Integer read FCount;
    property ErrorCount: Integer read FErrorCount;
    property Items[AIndex: Integer]: TCoroDiag read GetItem; default;
  end;

/// <summary>Returns True when AFileName exists and begins with the generated banner.</summary>
function HasGeneratedBanner(const AFileName: string): Boolean;

/// <summary>Builds a normalized options and optional source-hash header embedded in generated units.</summary>
function BuildCoroOptsLine(ADefines: TStrings; AEmitLine: Boolean;
  const ASourceHash: string = ''): string;

/// <summary>Computes a fast 64-bit FNV-1a hex hash over raw file bytes.</summary>
function HashFileFnv1a64(const AFileName: string): string;

/// <summary>Returns True when AFileName has the generated banner and matching options prefix (and optional hash).</summary>
function HasMatchingGeneratedHeader(const AFileName, AOptsPrefix, ASourceHash: string;
  ARequireHashMatch: Boolean): Boolean;

/// <summary>Extracts the declared Pascal unit name from a .coro.pas header without full parsing.</summary>
function ExtractDeclaredUnitName(const AFileName: string): string;

/// <summary>Returns True when AOutFile is up-to-date by fast timestamp or content-hash match.</summary>
function IsOutputUpToDate(const AInFile, AOutFile, AMapFile, ACompilerExe,
  AOptsPrefix: string; out ASourceHash: string): Boolean;

/// <summary>Writes AContent to AFileName as UTF-8 with BOM and CRLF line endings.</summary>
procedure WriteUtf8BomCrlf(const AFileName, AContent: string);

/// <summary>Loads text file lines stripping an optional UTF-8 BOM.</summary>
procedure LoadSourceLines(const AFileName: string; ALines: TStrings);

implementation

{ TCoroDiagList }

function TCoroDiagList.GetItem(AIndex: Integer): TCoroDiag;
begin
  Result := FItems[AIndex];
end;

procedure TCoroDiagList.Add(ASeverity: TCoroDiagSeverity; const AFileName: string;
  ALine, ACol: Integer; const ACode, AMessage: string);
var
  LNewCap: Integer;
begin
  if FCount >= Length(FItems) then
  begin
    LNewCap := Length(FItems) * 2;
    if LNewCap < 16 then
      LNewCap := 16;
    SetLength(FItems, LNewCap);
  end;
  FItems[FCount].Severity := ASeverity;
  FItems[FCount].FileName := AFileName;
  FItems[FCount].Line := ALine;
  FItems[FCount].Col := ACol;
  FItems[FCount].Code := ACode;
  FItems[FCount].Message := AMessage;
  Inc(FCount);
  if ASeverity = dsError then
    Inc(FErrorCount);
end;

procedure TCoroDiagList.AddError(const AFileName: string; ALine, ACol: Integer;
  const ACode, AMessage: string);
begin
  Add(dsError, AFileName, ALine, ACol, ACode, AMessage);
end;

class function TCoroDiagList.FormatDiag(const ADiag: TCoroDiag): string;
var
  LKind: string;
begin
  if ADiag.Severity = dsError then
    LKind := 'error'
  else
    LKind := 'warning';
  Result := Format('%s(%d,%d): %s [%s]: %s',
    [ADiag.FileName, ADiag.Line, ADiag.Col, LKind, ADiag.Code, ADiag.Message]);
end;

procedure TCoroDiagList.DumpToStdOut;
var
  I: Integer;
begin
  for I := 0 to FCount - 1 do
    WriteLn(FormatDiag(FItems[I]));
end;

function HasGeneratedBanner(const AFileName: string): Boolean;
var
  LLines: TStringList;
  LFirst: string;
begin
  Result := False;
  if not FileExists(AFileName) then
    Exit;
  LLines := TStringList.Create;
  try
    LoadSourceLines(AFileName, LLines);
    if LLines.Count > 0 then
    begin
      LFirst := LLines[0];
      Result := Pos(CORO_GENERATED_BANNER, LFirst) = 1;
    end;
  finally
    LLines.Free;
  end;
end;

function BuildCoroOptsLine(ADefines: TStrings; AEmitLine: Boolean;
  const ASourceHash: string): string;
var
  LSorted: TStringList;
  LDefs: string;
  I: Integer;
begin
  LDefs := '';
  if (ADefines <> nil) and (ADefines.Count > 0) then
  begin
    LSorted := TStringList.Create;
    try
      LSorted.CaseSensitive := False;
      LSorted.Duplicates := dupIgnore;
      LSorted.Sorted := True;
      for I := 0 to ADefines.Count - 1 do
        if Trim(ADefines[I]) <> '' then
          LSorted.Add(UpperCase(Trim(ADefines[I])));
      for I := 0 to LSorted.Count - 1 do
      begin
        if I > 0 then
          LDefs := LDefs + ',';
        LDefs := LDefs + LSorted[I];
      end;
    finally
      LSorted.Free;
    end;
  end;
  if AEmitLine then
    Result := CORO_OPTS_PREFIX + 'defines=' + LDefs + ' emit-line=1'
  else
    Result := CORO_OPTS_PREFIX + 'defines=' + LDefs + ' emit-line=0';
  if ASourceHash <> '' then
    Result := Result + ' hash=' + ASourceHash;
end;

function HashFileFnv1a64(const AFileName: string): string;
const
  FNV_OFFSET_HI: UInt64 = $CBF29CE4;
  FNV_OFFSET_LO: UInt64 = $84222325;
  FNV_PRIME: UInt64 = $00000100000001B3;
var
  LStream: TFileStream;
  LBuf: array[0..8191] of Byte;
  LRead, I: Integer;
  LH: UInt64;
begin
  LH := (FNV_OFFSET_HI shl 32) or FNV_OFFSET_LO;
  LStream := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
  try
    repeat
      LRead := LStream.Read(LBuf[0], SizeOf(LBuf));
      for I := 0 to LRead - 1 do
      begin
        LH := LH xor UInt64(LBuf[I]);
        {$Q-}
        LH := LH * FNV_PRIME;
        {$Q+}
      end;
    until LRead = 0;
  finally
    LStream.Free;
  end;
  Result := IntToHex(LH, 16);
end;

function HasMatchingGeneratedHeader(const AFileName, AOptsPrefix, ASourceHash: string;
  ARequireHashMatch: Boolean): Boolean;
var
  LLines: TStringList;
  LOptLine, LExpected: string;
begin
  Result := False;
  if not FileExists(AFileName) then
    Exit;
  LLines := TStringList.Create;
  try
    LoadSourceLines(AFileName, LLines);
    if LLines.Count < 3 then
      Exit;
    if Pos(CORO_GENERATED_BANNER, LLines[0]) <> 1 then
      Exit;
    LOptLine := Trim(LLines[2]);
    if ARequireHashMatch then
    begin
      LExpected := Trim(AOptsPrefix) + ' hash=' + ASourceHash;
      Result := LOptLine = LExpected;
    end
    else
      Result := (LOptLine = Trim(AOptsPrefix)) or
        (Pos(Trim(AOptsPrefix) + ' hash=', LOptLine) = 1);
  finally
    LLines.Free;
  end;
end;

function ExtractDeclaredUnitName(const AFileName: string): string;
var
  LLines: TStringList;
  I, LSemi: Integer;
  LLine, LRest: string;
begin
  Result := '';
  if not FileExists(AFileName) then
    Exit;
  LLines := TStringList.Create;
  try
    LoadSourceLines(AFileName, LLines);
    for I := 0 to LLines.Count - 1 do
    begin
      LLine := Trim(LLines[I]);
      if (Length(LLine) > 5) and SameText(Copy(LLine, 1, 5), 'unit ') then
      begin
        LRest := Trim(Copy(LLine, 6, Length(LLine) - 5));
        LSemi := Pos(';', LRest);
        if LSemi > 1 then
          Result := Trim(Copy(LRest, 1, LSemi - 1))
        else
          Result := Trim(LRest);
        Exit;
      end;
    end;
  finally
    LLines.Free;
  end;
end;

function IsOutputUpToDate(const AInFile, AOutFile, AMapFile, ACompilerExe,
  AOptsPrefix: string; out ASourceHash: string): Boolean;
var
  LOutTime, LExeTime, LMapTime: TDateTime;
  LCompilerNewer, LMapOk: Boolean;
begin
  Result := False;
  ASourceHash := '';
  if (not FileExists(AInFile)) or (not FileExists(AOutFile)) then
    Exit;
  if not FileAge(AOutFile, LOutTime) then
    Exit;

  LCompilerNewer := (ACompilerExe <> '') and FileAge(ACompilerExe, LExeTime) and
    (LOutTime < LExeTime);
  if LCompilerNewer then
    Exit;

  LMapOk := True;
  if AMapFile <> '' then
    LMapOk := FileExists(AMapFile) and FileAge(AMapFile, LMapTime) and (LMapTime >= LOutTime);
  if not LMapOk then
    Exit;

  // Always verify 64-bit FNV-1a content hash + option fingerprint:
  // immune to sub-second edits, 2-second DOS FileAge granularity, git checkout, and touch.
  ASourceHash := HashFileFnv1a64(AInFile);
  Result := HasMatchingGeneratedHeader(AOutFile, AOptsPrefix, ASourceHash, True);
end;

procedure WriteUtf8BomCrlf(const AFileName, AContent: string);
const
  UTF8_BOM: array[0..2] of Byte = ($EF, $BB, $BF);
var
  LNormalized: string;
  LStream: TFileStream;
  {$IFNDEF FPC}
  LBytes: TBytes;
  {$ENDIF}
begin
  LNormalized := StringReplace(AContent, #13#10, #10, [rfReplaceAll]);
  LNormalized := StringReplace(LNormalized, #13, #10, [rfReplaceAll]);
  LNormalized := StringReplace(LNormalized, #10, #13#10, [rfReplaceAll]);
  LStream := TFileStream.Create(AFileName, fmCreate);
  try
    LStream.WriteBuffer(UTF8_BOM[0], 3);
    {$IFDEF FPC}
    // FPC strings in this tool carry raw UTF-8 bytes directly without ACP conversion.
    if Length(LNormalized) > 0 then
      LStream.WriteBuffer(LNormalized[1], Length(LNormalized));
    {$ELSE}
    LBytes := TEncoding.UTF8.GetBytes(LNormalized);
    if Length(LBytes) > 0 then
      LStream.WriteBuffer(LBytes[0], Length(LBytes));
    {$ENDIF}
  finally
    LStream.Free;
  end;
end;

procedure LoadSourceLines(const AFileName: string; ALines: TStrings);
var
  LStream: TFileStream;
  LBytes: TBytes;
  LStart, LLen: Integer;
  LText: string;
begin
  LStream := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
  try
    LLen := Integer(LStream.Size);
    SetLength(LBytes, LLen);
    if LLen > 0 then
      LStream.ReadBuffer(LBytes[0], LLen);
  finally
    LStream.Free;
  end;
  LStart := 0;
  if (LLen >= 3) and (LBytes[0] = $EF) and (LBytes[1] = $BB) and (LBytes[2] = $BF) then
    LStart := 3;
  if LLen > LStart then
  begin
    {$IFDEF FPC}
    SetString(LText, PAnsiChar(@LBytes[LStart]), LLen - LStart);
    {$ELSE}
    LText := TEncoding.UTF8.GetString(LBytes, LStart, LLen - LStart);
    {$ENDIF}
  end
  else
    LText := '';
  LText := StringReplace(LText, #13#10, #10, [rfReplaceAll]);
  LText := StringReplace(LText, #13, #10, [rfReplaceAll]);
  ALines.Text := LText;
end;

end.
