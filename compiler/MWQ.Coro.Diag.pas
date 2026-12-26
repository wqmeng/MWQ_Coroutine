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

procedure WriteUtf8BomCrlf(const AFileName, AContent: string);
const
  UTF8_BOM: array[0..2] of Byte = ($EF, $BB, $BF);
var
  LNormalized: string;
  LStream: TFileStream;
  LUtf8: UTF8String;
begin
  LNormalized := StringReplace(AContent, #13#10, #10, [rfReplaceAll]);
  LNormalized := StringReplace(LNormalized, #13, #10, [rfReplaceAll]);
  LNormalized := StringReplace(LNormalized, #10, #13#10, [rfReplaceAll]);
  LUtf8 := UTF8String(LNormalized);
  LStream := TFileStream.Create(AFileName, fmCreate);
  try
    LStream.WriteBuffer(UTF8_BOM[0], 3);
    if Length(LUtf8) > 0 then
      LStream.WriteBuffer(LUtf8[1], Length(LUtf8));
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
    SetString(LText, PAnsiChar(@LBytes[LStart]), LLen - LStart)
  else
    LText := '';
  LText := StringReplace(LText, #13#10, #10, [rfReplaceAll]);
  LText := StringReplace(LText, #13, #10, [rfReplaceAll]);
  ALines.Text := LText;
end;

end.
