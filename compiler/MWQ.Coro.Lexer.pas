unit MWQ.Coro.Lexer;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  Classes,
  MWQ.Coro.Diag;

type
  /// <summary>Token kinds produced by the pure cross-compiler Pascal lexer.</summary>
  TCoroTokKind = (
    tkEof,
    tkIdent,
    tkNumber,
    tkString,
    tkSymbol
  );

  /// <summary>Single lexed token with exact 1-based line/column and source span.</summary>
  TCoroToken = record
    Kind: TCoroTokKind;
    Text: string;
    UpperText: string;
    Line: Integer;
    Col: Integer;
    EndLine: Integer;
    EndCol: Integer;
    StartOffset: Integer;
    EndOffset: Integer;
  end;
  TCoroTokenArray = array of TCoroToken;

  /// <summary>Exact location of a { @coroutine } marker comment.</summary>
  TCoroMarker = record
    FileName: string;
    Line: Integer;
    Col: Integer;
  end;
  TCoroMarkerArray = array of TCoroMarker;

  /// <summary>Pure cross-Delphi/FPC Pascal lexer with conditional directives and exact line/col.</summary>
  TCoroLexer = class
  private
    type
      TCondState = record
        ParentActive: Boolean;
        BranchActive: Boolean;
        SeenElse: Boolean;
        AnyTaken: Boolean;
      end;
  private
    FFileName: string;
    FSource: string;
    FLen: Integer;
    FPos: Integer;
    FLine: Integer;
    FCol: Integer;
    FDefines: TStringList;
    FCondStack: array of TCondState;
    FCondCount: Integer;
    FTokens: TCoroTokenArray;
    FTokenCount: Integer;
    FMarkers: TCoroMarkerArray;
    function IsActive: Boolean;
    function IsDefined(const AName: string): Boolean;
    procedure SetDefine(const AName: string; AEnabled: Boolean);
    function PeekChar(AOffset: Integer = 0): Char;
    function NextChar: Char;
    procedure AddToken(AKind: TCoroTokKind; const AText: string;
      AStartLine, AStartCol, AStartOff, AEndLine, AEndCol, AEndOff: Integer);
    procedure AddMarker(ALine, ACol: Integer);
    procedure HandleDirective(const ABody: string; ALine, ACol: Integer;
      ADiags: TCoroDiagList);
    procedure ScanCurlyComment(ADiags: TCoroDiagList);
    procedure ScanParenStarComment;
    procedure ScanLineComment;
    procedure ScanString(AStartLine, AStartCol, AStartOff: Integer; ADiags: TCoroDiagList);
    procedure ScanNumber(AStartLine, AStartCol, AStartOff: Integer);
    procedure ScanIdentOrKeyword(AStartLine, AStartCol, AStartOff: Integer);
    procedure ScanHexNumber(AStartLine, AStartCol, AStartOff: Integer);
    procedure ScanSymbol(AStartLine, AStartCol, AStartOff: Integer);
  public
    /// <summary>Creates a lexer instance.</summary>
    constructor Create;
    /// <summary>Releases internal define table.</summary>
    destructor Destroy; override;
    /// <summary>Tokenizes ASource text using ADefines for conditional directives.</summary>
    /// <returns>True when tokenization completed without lexical or directive errors.</returns>
    function Tokenize(const AFileName, ASource: string; ADefines: TStrings;
      ADiags: TCoroDiagList): Boolean;
    property Tokens: TCoroTokenArray read FTokens;
    property TokenCount: Integer read FTokenCount;
    property Markers: TCoroMarkerArray read FMarkers;
  end;

implementation

function IsIdentStart(ACh: Char): Boolean;
begin
  Result := ((ACh >= 'A') and (ACh <= 'Z')) or
            ((ACh >= 'a') and (ACh <= 'z')) or
            (ACh = '_');
end;

function IsIdentPart(ACh: Char): Boolean;
begin
  Result := IsIdentStart(ACh) or ((ACh >= '0') and (ACh <= '9'));
end;

function IsDigit(ACh: Char): Boolean;
begin
  Result := (ACh >= '0') and (ACh <= '9');
end;

function IsHexDigit(ACh: Char): Boolean;
begin
  Result := IsDigit(ACh) or
            ((ACh >= 'A') and (ACh <= 'F')) or
            ((ACh >= 'a') and (ACh <= 'f'));
end;

{ TCoroLexer }

constructor TCoroLexer.Create;
begin
  inherited Create;
  FDefines := TStringList.Create;
  FDefines.CaseSensitive := False;
  FDefines.Duplicates := dupIgnore;
end;

destructor TCoroLexer.Destroy;
begin
  FDefines.Free;
  inherited Destroy;
end;

function TCoroLexer.IsActive: Boolean;
begin
  if FCondCount = 0 then
    Result := True
  else
    Result := FCondStack[FCondCount - 1].BranchActive;
end;

function TCoroLexer.IsDefined(const AName: string): Boolean;
begin
  Result := FDefines.IndexOf(Trim(AName)) >= 0;
end;

procedure TCoroLexer.SetDefine(const AName: string; AEnabled: Boolean);
var
  LName: string;
  LIdx: Integer;
begin
  LName := Trim(AName);
  if LName = '' then
    Exit;
  LIdx := FDefines.IndexOf(LName);
  if AEnabled then
  begin
    if LIdx < 0 then
      FDefines.Add(LName);
  end
  else if LIdx >= 0 then
    FDefines.Delete(LIdx);
end;

function TCoroLexer.PeekChar(AOffset: Integer): Char;
var
  LIdx: Integer;
begin
  LIdx := FPos + AOffset;
  if (LIdx >= 1) and (LIdx <= FLen) then
    Result := FSource[LIdx]
  else
    Result := #0;
end;

function TCoroLexer.NextChar: Char;
begin
  if FPos > FLen then
    Exit(#0);
  Result := FSource[FPos];
  Inc(FPos);
  if Result = #13 then
  begin
    if (FPos <= FLen) and (FSource[FPos] = #10) then
      Inc(FPos);
    Inc(FLine);
    FCol := 1;
    Result := #10;
  end
  else if Result = #10 then
  begin
    Inc(FLine);
    FCol := 1;
  end
  else
    Inc(FCol);
end;

procedure TCoroLexer.AddToken(AKind: TCoroTokKind; const AText: string;
  AStartLine, AStartCol, AStartOff, AEndLine, AEndCol, AEndOff: Integer);
var
  LNewCap: Integer;
begin
  if FTokenCount >= Length(FTokens) then
  begin
    LNewCap := Length(FTokens) * 2;
    if LNewCap < 128 then
      LNewCap := 128;
    SetLength(FTokens, LNewCap);
  end;
  FTokens[FTokenCount].Kind := AKind;
  FTokens[FTokenCount].Text := AText;
  if AKind = tkIdent then
    FTokens[FTokenCount].UpperText := UpperCase(AText)
  else
    FTokens[FTokenCount].UpperText := AText;
  FTokens[FTokenCount].Line := AStartLine;
  FTokens[FTokenCount].Col := AStartCol;
  FTokens[FTokenCount].EndLine := AEndLine;
  FTokens[FTokenCount].EndCol := AEndCol;
  FTokens[FTokenCount].StartOffset := AStartOff;
  FTokens[FTokenCount].EndOffset := AEndOff;
  Inc(FTokenCount);
end;

procedure TCoroLexer.AddMarker(ALine, ACol: Integer);
var
  LN: Integer;
begin
  LN := Length(FMarkers);
  SetLength(FMarkers, LN + 1);
  FMarkers[LN].FileName := FFileName;
  FMarkers[LN].Line := ALine;
  FMarkers[LN].Col := ACol;
end;

procedure TCoroLexer.HandleDirective(const ABody: string; ALine, ACol: Integer;
  ADiags: TCoroDiagList);
var
  LTrim, LCmd, LArg: string;
  LSpace: Integer;
  LState: TCondState;
  LParenAct, LCond: Boolean;
begin
  LTrim := Trim(ABody);
  if LTrim = '' then
    Exit;
  LSpace := Pos(' ', LTrim);
  if LSpace > 0 then
  begin
    LCmd := UpperCase(Copy(LTrim, 1, LSpace - 1));
    LArg := Trim(Copy(LTrim, LSpace + 1, Length(LTrim) - LSpace));
  end
  else
  begin
    LCmd := UpperCase(LTrim);
    LArg := '';
  end;

  if (LCmd = 'IFDEF') or (LCmd = 'IFNDEF') then
  begin
    LParenAct := IsActive;
    if LArg = '' then
    begin
      ADiags.AddError(FFileName, ALine, ACol, 'CORO010',
        'Conditional directive ' + LCmd + ' requires a symbol name.');
      LCond := False;
    end
    else
    begin
      LCond := IsDefined(LArg);
      if LCmd = 'IFNDEF' then
        LCond := not LCond;
    end;
    LState.ParentActive := LParenAct;
    LState.BranchActive := LParenAct and LCond;
    LState.SeenElse := False;
    LState.AnyTaken := LState.BranchActive;
    if FCondCount >= Length(FCondStack) then
      SetLength(FCondStack, FCondCount + 8);
    FCondStack[FCondCount] := LState;
    Inc(FCondCount);
  end
  else if LCmd = 'ELSE' then
  begin
    if FCondCount = 0 then
    begin
      ADiags.AddError(FFileName, ALine, ACol, 'CORO010', 'Unmatched {$ELSE}.');
      Exit;
    end;
    if FCondStack[FCondCount - 1].SeenElse then
    begin
      ADiags.AddError(FFileName, ALine, ACol, 'CORO010', 'Duplicate {$ELSE} in conditional block.');
      Exit;
    end;
    FCondStack[FCondCount - 1].SeenElse := True;
    FCondStack[FCondCount - 1].BranchActive :=
      FCondStack[FCondCount - 1].ParentActive and (not FCondStack[FCondCount - 1].AnyTaken);
    if FCondStack[FCondCount - 1].BranchActive then
      FCondStack[FCondCount - 1].AnyTaken := True;
  end
  else if LCmd = 'ENDIF' then
  begin
    if FCondCount = 0 then
    begin
      ADiags.AddError(FFileName, ALine, ACol, 'CORO010', 'Unmatched {$ENDIF}.');
      Exit;
    end;
    Dec(FCondCount);
  end
  else if (LCmd = 'DEFINE') and IsActive then
    SetDefine(LArg, True)
  else if (LCmd = 'UNDEF') and IsActive then
    SetDefine(LArg, False);
end;

procedure TCoroLexer.ScanCurlyComment(ADiags: TCoroDiagList);
var
  LStartLine, LStartCol, LBodyStart, LBodyEnd: Integer;
  LBody: string;
  LCh: Char;
  LIsDirective: Boolean;
begin
  LStartLine := FLine;
  LStartCol := FCol;
  NextChar; // consume '{'
  LIsDirective := (PeekChar = '$');
  if LIsDirective then
    NextChar; // consume '$'
  LBodyStart := FPos;
  while FPos <= FLen do
  begin
    LBodyEnd := FPos;
    LCh := NextChar;
    if LCh = '}' then
    begin
      LBody := Copy(FSource, LBodyStart, LBodyEnd - LBodyStart);
      if LIsDirective then
        HandleDirective(LBody, LStartLine, LStartCol, ADiags)
      else if IsActive and (Pos('@coroutine', LowerCase(LBody)) > 0) then
        AddMarker(LStartLine, LStartCol);
      Exit;
    end;
  end;
  ADiags.AddError(FFileName, LStartLine, LStartCol, 'CORO010', 'Unterminated comment or directive.');
end;

procedure TCoroLexer.ScanParenStarComment;
var
  LStartLine, LStartCol, LBodyStart, LBodyEnd: Integer;
  LBody: string;
begin
  LStartLine := FLine;
  LStartCol := FCol;
  NextChar; // '('
  NextChar; // '*'
  LBodyStart := FPos;
  while FPos <= FLen do
  begin
    if (PeekChar = '*') and (PeekChar(1) = ')') then
    begin
      LBodyEnd := FPos;
      NextChar;
      NextChar;
      LBody := Copy(FSource, LBodyStart, LBodyEnd - LBodyStart);
      if IsActive and (Pos('@coroutine', LowerCase(LBody)) > 0) then
        AddMarker(LStartLine, LStartCol);
      Exit;
    end;
    NextChar;
  end;
end;

procedure TCoroLexer.ScanLineComment;
begin
  NextChar; // '/'
  NextChar; // '/'
  while (FPos <= FLen) and (PeekChar <> #10) and (PeekChar <> #13) do
    NextChar;
end;

procedure TCoroLexer.ScanString(AStartLine, AStartCol, AStartOff: Integer; ADiags: TCoroDiagList);
var
  LCh: Char;
begin
  while True do
  begin
    if PeekChar = '''' then
    begin
      NextChar;
      while FPos <= FLen do
      begin
        LCh := PeekChar;
        if LCh = '''' then
        begin
          NextChar;
          if PeekChar = '''' then
            NextChar
          else
            Break;
        end
        else if (LCh = #10) or (LCh = #13) then
        begin
          ADiags.AddError(FFileName, AStartLine, AStartCol, 'CORO010',
            'Unterminated string literal.');
          Break;
        end
        else
          NextChar;
      end;
    end
    else if PeekChar = '#' then
    begin
      NextChar;
      if PeekChar = '$' then
      begin
        NextChar;
        while IsHexDigit(PeekChar) do
          NextChar;
      end
      else
      begin
        while IsDigit(PeekChar) do
          NextChar;
      end;
    end
    else
      Break;
  end;
  // Slice directly from FSource to preserve multi-byte UTF-8 sequences verbatim on FPC and Delphi.
  if IsActive then
    AddToken(tkString, Copy(FSource, AStartOff, FPos - AStartOff),
      AStartLine, AStartCol, AStartOff, FLine, FCol, FPos);
end;

procedure TCoroLexer.ScanNumber(AStartLine, AStartCol, AStartOff: Integer);
begin
  while IsDigit(PeekChar) do
    NextChar;
  if (PeekChar = '.') and (PeekChar(1) <> '.') and IsDigit(PeekChar(1)) then
  begin
    NextChar;
    while IsDigit(PeekChar) do
      NextChar;
  end;
  if (PeekChar = 'e') or (PeekChar = 'E') then
  begin
    NextChar;
    if (PeekChar = '+') or (PeekChar = '-') then
      NextChar;
    while IsDigit(PeekChar) do
      NextChar;
  end;
  if IsActive then
    AddToken(tkNumber, Copy(FSource, AStartOff, FPos - AStartOff),
      AStartLine, AStartCol, AStartOff, FLine, FCol, FPos);
end;

procedure TCoroLexer.ScanHexNumber(AStartLine, AStartCol, AStartOff: Integer);
begin
  NextChar; // '$'
  while IsHexDigit(PeekChar) do
    NextChar;
  if IsActive then
    AddToken(tkNumber, Copy(FSource, AStartOff, FPos - AStartOff),
      AStartLine, AStartCol, AStartOff, FLine, FCol, FPos);
end;

procedure TCoroLexer.ScanIdentOrKeyword(AStartLine, AStartCol, AStartOff: Integer);
begin
  if PeekChar = '&' then
    NextChar;
  while IsIdentPart(PeekChar) do
    NextChar;
  if IsActive then
    AddToken(tkIdent, Copy(FSource, AStartOff, FPos - AStartOff),
      AStartLine, AStartCol, AStartOff, FLine, FCol, FPos);
end;

procedure TCoroLexer.ScanSymbol(AStartLine, AStartCol, AStartOff: Integer);
var
  LCh, LNext: Char;
  LSym: string;
begin
  LCh := NextChar;
  LNext := PeekChar;
  LSym := LCh;
  if ((LCh = ':') and (LNext = '=')) or
     ((LCh = '<') and (LNext = '>')) or
     ((LCh = '<') and (LNext = '=')) or
     ((LCh = '>') and (LNext = '=')) or
     ((LCh = '.') and (LNext = '.')) or
     ((LCh = '+') and (LNext = '=')) or
     ((LCh = '-') and (LNext = '=')) or
     ((LCh = '*') and (LNext = '=')) or
     ((LCh = '/') and (LNext = '=')) or
     ((LCh = '@') and (LNext = '@')) then
    LSym := LSym + NextChar;
  if IsActive then
    AddToken(tkSymbol, LSym, AStartLine, AStartCol, AStartOff, FLine, FCol, FPos);
end;

function TCoroLexer.Tokenize(const AFileName, ASource: string; ADefines: TStrings;
  ADiags: TCoroDiagList): Boolean;
var
  I, LStartLine, LStartCol, LStartOff: Integer;
  LCh: Char;
  LErrBefore: Integer;
begin
  FFileName := AFileName;
  FSource := ASource;
  FLen := Length(ASource);
  FPos := 1;
  FLine := 1;
  FCol := 1;
  FTokenCount := 0;
  FTokens := nil;
  FMarkers := nil;
  FCondCount := 0;
  FDefines.Clear;
  if ADefines <> nil then
    for I := 0 to ADefines.Count - 1 do
      SetDefine(ADefines[I], True);

  LErrBefore := ADiags.ErrorCount;
  while FPos <= FLen do
  begin
    LCh := PeekChar;
    if (LCh = ' ') or (LCh = #9) or (LCh = #10) or (LCh = #13) then
    begin
      NextChar;
      Continue;
    end;
    if LCh = '{' then
    begin
      ScanCurlyComment(ADiags);
      Continue;
    end;
    if (LCh = '(') and (PeekChar(1) = '*') then
    begin
      ScanParenStarComment;
      Continue;
    end;
    if (LCh = '/') and (PeekChar(1) = '/') then
    begin
      ScanLineComment;
      Continue;
    end;

    LStartLine := FLine;
    LStartCol := FCol;
    LStartOff := FPos;
    if (LCh = '''') or (LCh = '#') then
      ScanString(LStartLine, LStartCol, LStartOff, ADiags)
    else if LCh = '$' then
      ScanHexNumber(LStartLine, LStartCol, LStartOff)
    else if IsDigit(LCh) then
      ScanNumber(LStartLine, LStartCol, LStartOff)
    else if IsIdentStart(LCh) or ((LCh = '&') and IsIdentStart(PeekChar(1))) then
      ScanIdentOrKeyword(LStartLine, LStartCol, LStartOff)
    else
      ScanSymbol(LStartLine, LStartCol, LStartOff);
  end;

  if FCondCount > 0 then
    ADiags.AddError(FFileName, FLine, FCol, 'CORO010',
      'Unterminated conditional directive ({$ENDIF} expected).');

  AddToken(tkEof, '', FLine, FCol, FLen + 1, FLine, FCol, FLen + 1);
  Result := ADiags.ErrorCount = LErrBefore;
end;

end.
