unit MWQ.Coro.Frontend;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  Classes,
  MWQ.Coro.Diag,
  MWQ.Coro.Lexer,
  MWQ.Coro.Ast;

type
  TCoroRoutineAstArray = array of TCoroRoutineAst;

  /// <summary>Pure cross-Delphi/FPC frontend producing exact line/col AST and diagnostics.</summary>
  TCoroParsedUnit = class
  private
    FFileName: string;
    FUnitName: string;
    FSourceLines: TStringList;
    FLexer: TCoroLexer;
    FToks: TCoroTokenArray;
    FTokCount: Integer;
    FIdx: Integer;
    FIntfLine: Integer;
    FImplLine: Integer;
    FEndDotLine: Integer;
    FIntfUsesLine: Integer;
    FIntfUsesEndLine: Integer;
    FIntfUsesList: TStringList;
    FRoutines: TCoroRoutineAstArray;
    FDiags: TCoroDiagList;
    function Cur: TCoroToken;
    function Peek(AOffset: Integer = 0): TCoroToken;
    function Advance: TCoroToken;
    function IsKw(const AKw: string; AOffset: Integer = 0): Boolean;
    function IsSym(const ASym: string; AOffset: Integer = 0): Boolean;
    function MatchKw(const AKw: string): Boolean;
    function MatchSym(const ASym: string): Boolean;
    procedure ExpectKw(const AKw: string);
    procedure ExpectSym(const ASym: string);
    function HasMarkerBefore(ALine: Integer; out AMarkerLine, AMarkerCol: Integer): Boolean;
    procedure ParseUses(AList: TStringList; out AStartLine, AEndLine: Integer);
    function ParseTypeText: string;
    procedure ParseParamList(var AParams: TCoroParamArray);
    procedure ParseVarSection(var ALocals: TCoroVarDeclArray);
    procedure SkipBalancedBlock;
    procedure SkipRoutineHeaderOnly(out AEndLine: Integer);
    procedure SkipRoutineBody;
    function ParseExpr: TCoroExpr;
    function ParseRelExpr: TCoroExpr;
    function ParseAddExpr: TCoroExpr;
    function ParseMulExpr: TCoroExpr;
    function ParseUnaryExpr: TCoroExpr;
    function ParsePostfixExpr: TCoroExpr;
    function ParsePrimaryExpr: TCoroExpr;
    function ParseStmt: TCoroStmt;
    procedure ParseStmtList(var AStmts: TCoroStmtArray; const ATerm1, ATerm2, ATerm3: string);
    function ParseCoroutineRoutine(AMarkerLine, AMarkerCol: Integer): TCoroRoutineAst;
    procedure ParseUnit;
    procedure ValidateExpr(AExpr: TCoroExpr; AInCleanup, AInTryExcept: Boolean;
      AStandaloneOk: Boolean);
    procedure ValidateStmt(AStmt: TCoroStmt; AInCleanup, AInTryExcept: Boolean;
      ALoopDepth: Integer);
    procedure ValidateRoutine(ARoutine: TCoroRoutineAst);
    procedure AddRoutine(ARoutine: TCoroRoutineAst);
  public
    /// <summary>Creates an empty frontend unit wrapper.</summary>
    constructor Create;
    /// <summary>Releases AST nodes, lexer, and cached source lines.</summary>
    destructor Destroy; override;
    /// <summary>Lexes, parses, and validates AFileName with ADefines.</summary>
    /// <returns>True when zero errors were reported.</returns>
    function ParseAndValidate(const AFileName: string; ADefines: TStrings;
      ADiags: TCoroDiagList): Boolean;
    /// <summary>Returns the 1-based source line text or empty string if out of range.</summary>
    function SourceLineText(ALine: Integer): string;
    property FileName: string read FFileName;
    property SourceUnitName: string read FUnitName;
    property SourceLines: TStringList read FSourceLines;
    property Routines: TCoroRoutineAstArray read FRoutines;
    property IntfLine: Integer read FIntfLine;
    property ImplLine: Integer read FImplLine;
    property EndDotLine: Integer read FEndDotLine;
    property IntfUsesLine: Integer read FIntfUsesLine;
    property IntfUsesEndLine: Integer read FIntfUsesEndLine;
    property IntfUsesList: TStringList read FIntfUsesList;
  end;

implementation

type
  ECoroParseAbort = class(Exception);

{ TCoroParsedUnit }

constructor TCoroParsedUnit.Create;
begin
  inherited Create;
  FSourceLines := TStringList.Create;
  FLexer := TCoroLexer.Create;
  FIntfUsesList := TStringList.Create;
  FIntfUsesList.CaseSensitive := False;
end;

destructor TCoroParsedUnit.Destroy;
var
  I: Integer;
begin
  for I := 0 to Length(FRoutines) - 1 do
    FRoutines[I].Free;
  FRoutines := nil;
  FIntfUsesList.Free;
  FLexer.Free;
  FSourceLines.Free;
  inherited Destroy;
end;

function TCoroParsedUnit.Cur: TCoroToken;
begin
  Result := Peek(0);
end;

function TCoroParsedUnit.Peek(AOffset: Integer): TCoroToken;
var
  LPos: Integer;
begin
  LPos := FIdx + AOffset;
  if (LPos >= 0) and (LPos < FTokCount) then
    Result := FToks[LPos]
  else if FTokCount > 0 then
    Result := FToks[FTokCount - 1]
  else
    FillChar(Result, SizeOf(Result), 0);
end;

function TCoroParsedUnit.Advance: TCoroToken;
begin
  Result := Cur;
  if FIdx < FTokCount - 1 then
    Inc(FIdx);
end;

function TCoroParsedUnit.IsKw(const AKw: string; AOffset: Integer): Boolean;
var
  LT: TCoroToken;
begin
  LT := Peek(AOffset);
  Result := (LT.Kind = tkIdent) and (LT.UpperText = UpperCase(AKw));
end;

function TCoroParsedUnit.IsSym(const ASym: string; AOffset: Integer): Boolean;
var
  LT: TCoroToken;
begin
  LT := Peek(AOffset);
  Result := (LT.Kind = tkSymbol) and (LT.Text = ASym);
end;

function TCoroParsedUnit.MatchKw(const AKw: string): Boolean;
begin
  if IsKw(AKw) then
  begin
    Advance;
    Result := True;
  end
  else
    Result := False;
end;

function TCoroParsedUnit.MatchSym(const ASym: string): Boolean;
begin
  if IsSym(ASym) then
  begin
    Advance;
    Result := True;
  end
  else
    Result := False;
end;

procedure TCoroParsedUnit.ExpectKw(const AKw: string);
var
  LT: TCoroToken;
begin
  LT := Cur;
  if not MatchKw(AKw) then
  begin
    FDiags.AddError(FFileName, LT.Line, LT.Col, 'CORO010',
      Format('Expected keyword "%s", got "%s".', [AKw, LT.Text]));
    raise ECoroParseAbort.Create('parse error');
  end;
end;

procedure TCoroParsedUnit.ExpectSym(const ASym: string);
var
  LT: TCoroToken;
begin
  LT := Cur;
  if not MatchSym(ASym) then
  begin
    FDiags.AddError(FFileName, LT.Line, LT.Col, 'CORO010',
      Format('Expected "%s", got "%s".', [ASym, LT.Text]));
    raise ECoroParseAbort.Create('parse error');
  end;
end;

function TCoroParsedUnit.HasMarkerBefore(ALine: Integer; out AMarkerLine, AMarkerCol: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  AMarkerLine := 0;
  AMarkerCol := 0;
  for I := 0 to Length(FLexer.Markers) - 1 do
  begin
    if (FLexer.Markers[I].Line < ALine) and (ALine - FLexer.Markers[I].Line <= 3) then
    begin
      AMarkerLine := FLexer.Markers[I].Line;
      AMarkerCol := FLexer.Markers[I].Col;
      Result := True;
    end;
  end;
end;

procedure TCoroParsedUnit.AddRoutine(ARoutine: TCoroRoutineAst);
var
  LN: Integer;
begin
  LN := Length(FRoutines);
  SetLength(FRoutines, LN + 1);
  FRoutines[LN] := ARoutine;
end;

function TCoroParsedUnit.SourceLineText(ALine: Integer): string;
begin
  if (ALine >= 1) and (ALine <= FSourceLines.Count) then
    Result := FSourceLines[ALine - 1]
  else
    Result := '';
end;

procedure TCoroParsedUnit.ParseUses(AList: TStringList; out AStartLine, AEndLine: Integer);
var
  LName: string;
begin
  AStartLine := Cur.Line;
  Advance; // 'uses'
  while Cur.Kind <> tkEof do
  begin
    LName := Advance.Text;
    while MatchSym('.') do
      LName := LName + '.' + Advance.Text;
    if AList <> nil then
      AList.Add(LName);
    if MatchKw('IN') then
      Advance; // string literal path
    if not MatchSym(',') then
      Break;
  end;
  AEndLine := Cur.Line;
  ExpectSym(';');
end;

function TCoroParsedUnit.ParseTypeText: string;
var
  LParen, LBrack: Integer;
  LT, LPrev: TCoroToken;
begin
  Result := '';
  LParen := 0;
  LBrack := 0;
  LPrev.Kind := tkEof;
  LPrev.Text := '';
  while Cur.Kind <> tkEof do
  begin
    if (LParen = 0) and (LBrack = 0) and
       (IsSym(';') or IsSym(')') or IsSym('=')) then
      Break;
    LT := Advance;
    if LT.Text = '(' then Inc(LParen)
    else if (LT.Text = ')') and (LParen > 0) then Dec(LParen)
    else if LT.Text = '[' then Inc(LBrack)
    else if (LT.Text = ']') and (LBrack > 0) then Dec(LBrack);
    if (Result <> '') and
       (LPrev.Kind = tkIdent) and
       ((LT.Kind = tkIdent) or (LT.Kind = tkNumber)) then
      Result := Result + ' '
    else if (Result <> '') and (LPrev.Text = 'of') then
      Result := Result + ' ';
    Result := Result + LT.Text;
    LPrev := LT;
  end;
end;

procedure TCoroParsedUnit.ParseParamList(var AParams: TCoroParamArray);
var
  LMod, LType: string;
  LNames: TStringList;
  I, LN: Integer;
  LLines, LCols: array of Integer;
begin
  if not MatchSym('(') then
    Exit;
  LNames := TStringList.Create;
  try
    while (Cur.Kind <> tkEof) and (not IsSym(')')) do
    begin
      LMod := '';
      if IsKw('CONST') or IsKw('VAR') or IsKw('OUT') or IsKw('CONSTREF') then
        LMod := LowerCase(Advance.Text);
      LNames.Clear;
      LLines := nil;
      LCols := nil;
      repeat
        if Cur.Kind <> tkIdent then
        begin
          FDiags.AddError(FFileName, Cur.Line, Cur.Col, 'CORO010',
            Format('Expected parameter name, got "%s".', [Cur.Text]));
          raise ECoroParseAbort.Create('parse error');
        end;
        LN := Length(LLines);
        SetLength(LLines, LN + 1);
        SetLength(LCols, LN + 1);
        LLines[LN] := Cur.Line;
        LCols[LN] := Cur.Col;
        LNames.Add(Advance.Text);
      until not MatchSym(',');
      LType := '';
      if MatchSym(':') then
        LType := ParseTypeText;
      for I := 0 to LNames.Count - 1 do
      begin
        LN := Length(AParams);
        SetLength(AParams, LN + 1);
        AParams[LN].Modifier := LMod;
        AParams[LN].Name := LNames[I];
        AParams[LN].TypeText := LType;
        AParams[LN].Line := LLines[I];
        AParams[LN].Col := LCols[I];
      end;
      if not MatchSym(';') then
        Break;
    end;
    ExpectSym(')');
  finally
    LNames.Free;
  end;
end;

procedure TCoroParsedUnit.ParseVarSection(var ALocals: TCoroVarDeclArray);
var
  LNames: TStringList;
  LType: string;
  LLines, LCols: array of Integer;
  I, LN: Integer;
begin
  ExpectKw('VAR');
  LNames := TStringList.Create;
  try
    while (Cur.Kind = tkIdent) and
          (not IsKw('BEGIN')) and
          (not IsKw('CONST')) and
          (not IsKw('TYPE')) and
          (not IsKw('VAR')) and
          (not IsKw('PROCEDURE')) and
          (not IsKw('FUNCTION')) do
    begin
      LNames.Clear;
      LLines := nil;
      LCols := nil;
      repeat
        LN := Length(LLines);
        SetLength(LLines, LN + 1);
        SetLength(LCols, LN + 1);
        LLines[LN] := Cur.Line;
        LCols[LN] := Cur.Col;
        LNames.Add(Advance.Text);
      until not MatchSym(',');
      ExpectSym(':');
      LType := ParseTypeText;
      ExpectSym(';');
      for I := 0 to LNames.Count - 1 do
      begin
        LN := Length(ALocals);
        SetLength(ALocals, LN + 1);
        ALocals[LN].Name := LNames[I];
        ALocals[LN].TypeText := LType;
        ALocals[LN].Line := LLines[I];
        ALocals[LN].Col := LCols[I];
      end;
    end;
  finally
    LNames.Free;
  end;
end;

procedure TCoroParsedUnit.SkipBalancedBlock;
var
  LDepth: Integer;
begin
  LDepth := 1;
  Advance; // opening block keyword
  while (Cur.Kind <> tkEof) and (LDepth > 0) do
  begin
    if IsKw('BEGIN') or IsKw('CASE') or IsKw('TRY') or
       IsKw('RECORD') or IsKw('OBJECT') or IsKw('CLASS') or
       IsKw('INTERFACE') or IsKw('ASM') then
      Inc(LDepth)
    else if IsKw('END') then
      Dec(LDepth);
    Advance;
  end;
end;

procedure TCoroParsedUnit.SkipRoutineHeaderOnly(out AEndLine: Integer);
var
  LParen: Integer;
begin
  LParen := 0;
  while Cur.Kind <> tkEof do
  begin
    if IsSym('(') then Inc(LParen)
    else if IsSym(')') and (LParen > 0) then Dec(LParen)
    else if (LParen = 0) and IsSym(';') then
    begin
      AEndLine := Cur.Line;
      Advance;
      Break;
    end;
    Advance;
  end;
end;

procedure TCoroParsedUnit.SkipRoutineBody;
var
  LDepth: Integer;
begin
  while (Cur.Kind <> tkEof) and (not IsKw('BEGIN')) and (not IsKw('ASM')) do
  begin
    if IsKw('FORWARD') or IsKw('EXTERNAL') then
    begin
      Advance;
      MatchSym(';');
      Exit;
    end;
    if IsKw('RECORD') or IsKw('OBJECT') or IsKw('CLASS') or IsKw('CASE') then
      SkipBalancedBlock
    else
      Advance;
  end;
  if Cur.Kind = tkEof then
    Exit;
  LDepth := 1;
  Advance; // 'begin' / 'asm'
  while (Cur.Kind <> tkEof) and (LDepth > 0) do
  begin
    if IsKw('BEGIN') or IsKw('CASE') or IsKw('TRY') or IsKw('ASM') then
      Inc(LDepth)
    else if IsKw('END') then
      Dec(LDepth);
    Advance;
  end;
  MatchSym(';');
end;

function TCoroParsedUnit.ParsePrimaryExpr: TCoroExpr;
var
  LT: TCoroToken;
  LArg: TCoroExpr;
  LN: Integer;
begin
  LT := Cur;
  if MatchSym('(') then
  begin
    Result := ParseExpr;
    ExpectSym(')');
    Exit;
  end;
  if MatchSym('[') then
  begin
    Result := TCoroExpr.Create(ekSet, LT.Line, LT.Col);
    while (Cur.Kind <> tkEof) and (not IsSym(']')) do
    begin
      LArg := ParseExpr;
      LN := Length(Result.Args);
      SetLength(Result.Args, LN + 1);
      Result.Args[LN] := LArg;
      if not MatchSym(',') then
        Break;
    end;
    ExpectSym(']');
    Exit;
  end;
  if MatchKw('NIL') then
  begin
    Result := TCoroExpr.Create(ekNil, LT.Line, LT.Col);
    Result.Text := LT.Text;
    Exit;
  end;
  if IsKw('TRUE') or IsKw('FALSE') then
  begin
    Advance;
    Result := TCoroExpr.Create(ekBool, LT.Line, LT.Col);
    Result.Text := LT.Text;
    Exit;
  end;
  if LT.Kind = tkNumber then
  begin
    Advance;
    Result := TCoroExpr.Create(ekNumber, LT.Line, LT.Col);
    Result.Text := LT.Text;
    Exit;
  end;
  if LT.Kind = tkString then
  begin
    Advance;
    Result := TCoroExpr.Create(ekString, LT.Line, LT.Col);
    Result.Text := LT.Text;
    Exit;
  end;
  if LT.Kind = tkIdent then
  begin
    Advance;
    Result := TCoroExpr.Create(ekIdent, LT.Line, LT.Col);
    Result.Text := LT.Text;
    Exit;
  end;
  FDiags.AddError(FFileName, LT.Line, LT.Col, 'CORO010',
    Format('Unexpected token "%s" in expression.', [LT.Text]));
  raise ECoroParseAbort.Create('parse error');
end;

function TCoroParsedUnit.ParsePostfixExpr: TCoroExpr;
var
  LT: TCoroToken;
  LNode, LArg: TCoroExpr;
  LN: Integer;
begin
  Result := ParsePrimaryExpr;
  while True do
  begin
    if IsSym('.') then
    begin
      LT := Advance;
      if Cur.Kind <> tkIdent then
      begin
        FDiags.AddError(FFileName, Cur.Line, Cur.Col, 'CORO010',
          Format('Expected identifier after ".", got "%s".', [Cur.Text]));
        raise ECoroParseAbort.Create('parse error');
      end;
      LNode := TCoroExpr.Create(ekMember, LT.Line, LT.Col);
      LNode.Left := Result;
      LNode.Text := Advance.Text;
      Result := LNode;
    end
    else if IsSym('^') then
    begin
      LT := Advance;
      LNode := TCoroExpr.Create(ekDeref, LT.Line, LT.Col);
      LNode.Left := Result;
      Result := LNode;
    end
    else if IsSym('(') then
    begin
      LT := Advance;
      LNode := TCoroExpr.Create(ekCall, Result.Line, Result.Col);
      LNode.Left := Result;
      if not IsSym(')') then
      begin
        repeat
          LArg := ParseExpr;
          LN := Length(LNode.Args);
          SetLength(LNode.Args, LN + 1);
          LNode.Args[LN] := LArg;
        until not MatchSym(',');
      end;
      ExpectSym(')');
      Result := LNode;
    end
    else if IsSym('[') then
    begin
      LT := Advance;
      LNode := TCoroExpr.Create(ekIndex, LT.Line, LT.Col);
      LNode.Left := Result;
      repeat
        LArg := ParseExpr;
        LN := Length(LNode.Args);
        SetLength(LNode.Args, LN + 1);
        LNode.Args[LN] := LArg;
      until not MatchSym(',');
      ExpectSym(']');
      Result := LNode;
    end
    else
      Break;
  end;
end;

function TCoroParsedUnit.ParseUnaryExpr: TCoroExpr;
var
  LT: TCoroToken;
begin
  if IsSym('+') or IsSym('-') or IsSym('@') or IsSym('@@') or IsKw('NOT') then
  begin
    LT := Advance;
    Result := TCoroExpr.Create(ekUnary, LT.Line, LT.Col);
    Result.Op := LT.Text;
    Result.Right := ParseUnaryExpr;
    Exit;
  end;
  Result := ParsePostfixExpr;
end;

function TCoroParsedUnit.ParseMulExpr: TCoroExpr;
var
  LT: TCoroToken;
  LBin: TCoroExpr;
begin
  Result := ParseUnaryExpr;
  while IsSym('*') or IsSym('/') or IsKw('DIV') or IsKw('MOD') or
        IsKw('AND') or IsKw('SHL') or IsKw('SHR') do
  begin
    LT := Advance;
    LBin := TCoroExpr.Create(ekBinary, LT.Line, LT.Col);
    LBin.Op := LT.Text;
    LBin.Left := Result;
    LBin.Right := ParseUnaryExpr;
    Result := LBin;
  end;
end;

function TCoroParsedUnit.ParseAddExpr: TCoroExpr;
var
  LT: TCoroToken;
  LBin: TCoroExpr;
begin
  Result := ParseMulExpr;
  while IsSym('+') or IsSym('-') or IsKw('OR') or IsKw('XOR') do
  begin
    LT := Advance;
    LBin := TCoroExpr.Create(ekBinary, LT.Line, LT.Col);
    LBin.Op := LT.Text;
    LBin.Left := Result;
    LBin.Right := ParseMulExpr;
    Result := LBin;
  end;
end;

function TCoroParsedUnit.ParseRelExpr: TCoroExpr;
var
  LT: TCoroToken;
  LBin: TCoroExpr;
begin
  Result := ParseAddExpr;
  while IsSym('=') or IsSym('<>') or IsSym('<') or IsSym('>') or
        IsSym('<=') or IsSym('>=') or IsKw('IN') or IsKw('IS') or IsKw('AS') do
  begin
    LT := Advance;
    LBin := TCoroExpr.Create(ekBinary, LT.Line, LT.Col);
    LBin.Op := LT.Text;
    LBin.Left := Result;
    LBin.Right := ParseAddExpr;
    Result := LBin;
  end;
end;

function TCoroParsedUnit.ParseExpr: TCoroExpr;
begin
  Result := ParseRelExpr;
end;

procedure TCoroParsedUnit.ParseStmtList(var AStmts: TCoroStmtArray;
  const ATerm1, ATerm2, ATerm3: string);
var
  LStmt: TCoroStmt;
  LN: Integer;
begin
  while (Cur.Kind <> tkEof) and
        (not IsKw(ATerm1)) and
        ((ATerm2 = '') or (not IsKw(ATerm2))) and
        ((ATerm3 = '') or (not IsKw(ATerm3))) do
  begin
    if MatchSym(';') then
      Continue;
    LStmt := ParseStmt;
    LN := Length(AStmts);
    SetLength(AStmts, LN + 1);
    AStmts[LN] := LStmt;
    MatchSym(';');
  end;
end;

function TCoroParsedUnit.ParseStmt: TCoroStmt;
var
  LT: TCoroToken;
  LExpr, LRange: TCoroExpr;
  LN: Integer;
  LArm: TCoroCaseArm;
begin
  LT := Cur;
  if IsSym(';') or IsKw('END') or IsKw('ELSE') or IsKw('UNTIL') or
     IsKw('FINALLY') or IsKw('EXCEPT') then
    Exit(TCoroStmt.Create(skEmpty, LT.Line, LT.Col));

  if MatchKw('BEGIN') then
  begin
    Result := TCoroStmt.Create(skBlock, LT.Line, LT.Col);
    ParseStmtList(Result.Stmts, 'END', '', '');
    ExpectKw('END');
    Exit;
  end;

  if MatchKw('IF') then
  begin
    Result := TCoroStmt.Create(skIf, LT.Line, LT.Col);
    Result.Expr := ParseExpr;
    ExpectKw('THEN');
    Result.Body := ParseStmt;
    if MatchKw('ELSE') then
      Result.ElseBody := ParseStmt;
    Exit;
  end;

  if MatchKw('WHILE') then
  begin
    Result := TCoroStmt.Create(skWhile, LT.Line, LT.Col);
    Result.Expr := ParseExpr;
    ExpectKw('DO');
    Result.Body := ParseStmt;
    Exit;
  end;

  if MatchKw('FOR') then
  begin
    Result := TCoroStmt.Create(skFor, LT.Line, LT.Col);
    Result.ForVar := Advance.Text;
    if MatchKw('IN') then
    begin
      Result.Kind := skForIn;
      Result.Expr := ParseExpr;
      ExpectKw('DO');
      Result.Body := ParseStmt;
    end
    else
    begin
      ExpectSym(':=');
      Result.ForStart := ParseExpr;
      if MatchKw('DOWNTO') then
        Result.ForDown := True
      else
        ExpectKw('TO');
      Result.ForEnd := ParseExpr;
      ExpectKw('DO');
      Result.Body := ParseStmt;
    end;
    Exit;
  end;

  if MatchKw('REPEAT') then
  begin
    Result := TCoroStmt.Create(skRepeat, LT.Line, LT.Col);
    ParseStmtList(Result.Stmts, 'UNTIL', '', '');
    ExpectKw('UNTIL');
    Result.Expr := ParseExpr;
    Exit;
  end;

  if MatchKw('WITH') then
  begin
    Result := TCoroStmt.Create(skWith, LT.Line, LT.Col);
    repeat
      LExpr := ParseExpr;
      LN := Length(Result.WithExprs);
      SetLength(Result.WithExprs, LN + 1);
      Result.WithExprs[LN] := LExpr;
    until not MatchSym(',');
    ExpectKw('DO');
    Result.Body := ParseStmt;
    Exit;
  end;

  if MatchKw('CASE') then
  begin
    Result := TCoroStmt.Create(skCase, LT.Line, LT.Col);
    Result.Expr := ParseExpr;
    ExpectKw('OF');
    while (Cur.Kind <> tkEof) and (not IsKw('ELSE')) and (not IsKw('END')) do
    begin
      LArm.Labels := nil;
      LArm.Body := nil;
      repeat
        LExpr := ParseExpr;
        if IsSym('..') then
        begin
          LT := Advance;
          LRange := TCoroExpr.Create(ekBinary, LT.Line, LT.Col);
          LRange.Op := '..';
          LRange.Left := LExpr;
          LRange.Right := ParseExpr;
          LExpr := LRange;
        end;
        LN := Length(LArm.Labels);
        SetLength(LArm.Labels, LN + 1);
        LArm.Labels[LN] := LExpr;
      until not MatchSym(',');
      ExpectSym(':');
      LArm.Body := ParseStmt;
      MatchSym(';');
      LN := Length(Result.CaseArms);
      SetLength(Result.CaseArms, LN + 1);
      Result.CaseArms[LN] := LArm;
    end;
    if MatchKw('ELSE') then
    begin
      Result.ElseBody := TCoroStmt.Create(skBlock, Cur.Line, Cur.Col);
      ParseStmtList(Result.ElseBody.Stmts, 'END', '', '');
    end;
    ExpectKw('END');
    Exit;
  end;

  if MatchKw('TRY') then
  begin
    Result := TCoroStmt.Create(skTryFinally, LT.Line, LT.Col);
    ParseStmtList(Result.Stmts, 'FINALLY', 'EXCEPT', '');
    if MatchKw('FINALLY') then
    begin
      Result.Kind := skTryFinally;
      ParseStmtList(Result.CleanupStmts, 'END', '', '');
    end
    else
    begin
      ExpectKw('EXCEPT');
      Result.Kind := skTryExcept;
      ParseStmtList(Result.CleanupStmts, 'END', '', '');
    end;
    ExpectKw('END');
    Exit;
  end;

  if MatchKw('RAISE') then
  begin
    Result := TCoroStmt.Create(skRaise, LT.Line, LT.Col);
    if not (IsSym(';') or IsKw('END') or IsKw('ELSE') or IsKw('FINALLY') or IsKw('EXCEPT')) then
      Result.Expr := ParseExpr;
    Exit;
  end;

  LExpr := ParseExpr;
  if IsSym(':=') or IsSym('+=') or IsSym('-=') or IsSym('*=') or IsSym('/=') then
  begin
    Result := TCoroStmt.Create(skAssign, LT.Line, LT.Col);
    Result.Target := LExpr;
    Result.AssignOp := Advance.Text;
    Result.Expr := ParseExpr;
  end
  else
  begin
    Result := TCoroStmt.Create(skSimple, LExpr.Line, LExpr.Col);
    Result.Expr := LExpr;
  end;
end;

function TCoroParsedUnit.ParseCoroutineRoutine(AMarkerLine, AMarkerCol: Integer): TCoroRoutineAst;
var
  LStartTok, LNameTok: TCoroToken;
  LN: Integer;
  LIsFunc: Boolean;
begin
  LStartTok := Cur;
  LIsFunc := MatchKw('FUNCTION');
  if not LIsFunc then
    ExpectKw('PROCEDURE');
  LNameTok := Advance;

  Result := TCoroRoutineAst.Create;
  Result.Name := LNameTok.Text;
  Result.IsFunction := LIsFunc;
  Result.MarkerLine := AMarkerLine;
  Result.MarkerCol := AMarkerCol;
  Result.HeaderLine := LStartTok.Line;
  Result.HeaderCol := LStartTok.Col;
  Result.ImplStartLine := AMarkerLine;
  if LStartTok.Line < Result.ImplStartLine then
    Result.ImplStartLine := LStartTok.Line;

  ParseParamList(Result.Params);
  if LIsFunc and MatchSym(':') then
    Result.ReturnType := ParseTypeText;
  ExpectSym(';');

  while (Cur.Kind <> tkEof) and (not IsKw('BEGIN')) do
  begin
    if IsKw('VAR') then
      ParseVarSection(Result.Locals)
    else if IsKw('PROCEDURE') or IsKw('FUNCTION') then
    begin
      Advance;
      LN := Length(Result.NestedProcs);
      SetLength(Result.NestedProcs, LN + 1);
      Result.NestedProcs[LN].Line := Cur.Line;
      Result.NestedProcs[LN].Col := Cur.Col;
      Result.NestedProcs[LN].Name := Advance.Text;
      SkipRoutineBody;
    end
    else
      Advance;
  end;
  Result.Body := ParseStmt;
  Result.ImplEndLine := Cur.Line;
  MatchSym(';');
  if Result.ImplEndLine < Result.HeaderLine then
    Result.ImplEndLine := Result.HeaderLine;
end;

procedure TCoroParsedUnit.ParseUnit;
var
  LIntfMarkerLine, LIntfMarkerCol, LEndLine, LUsesStart, LUsesEnd: Integer;
  LName: string;
  LIsFunc: Boolean;
  LProc: TCoroRoutineAst;
  LIntfRoutines: array of record
    Name: string;
    MarkerLine: Integer;
    HeaderLine: Integer;
    EndLine: Integer;
  end;
  I, LN: Integer;
begin
  LIntfRoutines := nil;
  if MatchKw('UNIT') then
  begin
    FUnitName := Advance.Text;
    while MatchSym('.') do
      FUnitName := FUnitName + '.' + Advance.Text;
    ExpectSym(';');
  end;

  if MatchKw('INTERFACE') then
  begin
    FIntfLine := Peek(-1).Line;
    while (Cur.Kind <> tkEof) and (not IsKw('IMPLEMENTATION')) do
    begin
      if IsKw('USES') then
        ParseUses(FIntfUsesList, FIntfUsesLine, FIntfUsesEndLine)
      else if IsKw('RECORD') or IsKw('OBJECT') or IsKw('CLASS') or IsKw('INTERFACE') then
        SkipBalancedBlock
      else if IsKw('PROCEDURE') or IsKw('FUNCTION') then
      begin
        LIsFunc := IsKw('FUNCTION');
        if LIsFunc then ;
        if HasMarkerBefore(Cur.Line, LIntfMarkerLine, LIntfMarkerCol) then
        begin
          LN := Length(LIntfRoutines);
          SetLength(LIntfRoutines, LN + 1);
          LIntfRoutines[LN].MarkerLine := LIntfMarkerLine;
          LIntfRoutines[LN].HeaderLine := Cur.Line;
          Advance;
          LIntfRoutines[LN].Name := Cur.Text;
          SkipRoutineHeaderOnly(LEndLine);
          LIntfRoutines[LN].EndLine := LEndLine;
        end
        else
          SkipRoutineHeaderOnly(LEndLine);
      end
      else
        Advance;
    end;
  end;

  if MatchKw('IMPLEMENTATION') then
  begin
    FImplLine := Peek(-1).Line;
    while (Cur.Kind <> tkEof) and (not IsKw('INITIALIZATION')) and (not IsKw('FINALIZATION')) do
    begin
      if IsKw('END') and IsSym('.', 1) then
      begin
        FEndDotLine := Cur.Line;
        Break;
      end;
      if IsKw('USES') then
        ParseUses(nil, LUsesStart, LUsesEnd)
      else if IsKw('RECORD') or IsKw('OBJECT') or IsKw('CLASS') then
        SkipBalancedBlock
      else if IsKw('PROCEDURE') or IsKw('FUNCTION') then
      begin
        if HasMarkerBefore(Cur.Line, LIntfMarkerLine, LIntfMarkerCol) then
        begin
          LProc := ParseCoroutineRoutine(LIntfMarkerLine, LIntfMarkerCol);
          // Correlate interface stub span by routine name.
          for I := 0 to Length(LIntfRoutines) - 1 do
          begin
            if SameText(LIntfRoutines[I].Name, LProc.Name) then
            begin
              LProc.IntfMarkerLine := LIntfRoutines[I].MarkerLine;
              LProc.IntfHeaderLine := LIntfRoutines[I].HeaderLine;
              LProc.IntfEndLine := LIntfRoutines[I].EndLine;
            end;
          end;
          AddRoutine(LProc);
        end
        else
        begin
          LName := Peek(1).Text;
          if LName <> '' then
            ;
          Advance;
          SkipRoutineBody;
        end;
      end
      else
        Advance;
    end;
  end;

  if Length(FRoutines) = 0 then
    FDiags.AddError(FFileName, 1, 1, 'CORO000',
      'No implementation procedure marked with { @coroutine } was found.');
end;

procedure TCoroParsedUnit.ValidateExpr(AExpr: TCoroExpr; AInCleanup, AInTryExcept: Boolean;
  AStandaloneOk: Boolean);
var
  I: Integer;
begin
  if AExpr = nil then
    Exit;
  if IsAwaitExpr(AExpr) then
  begin
    if AInCleanup then
      FDiags.AddError(FFileName, AExpr.Line, AExpr.Col, 'CORO004',
        'Await is not allowed inside a finally or except cleanup block.')
    else if AInTryExcept then
      FDiags.AddError(FFileName, AExpr.Line, AExpr.Col, 'CORO006',
        'try..except blocks cannot span an Await suspension point.')
    else if not AStandaloneOk then
      FDiags.AddError(FFileName, AExpr.Line, AExpr.Col, 'CORO005',
        'Only standalone single Await(future) statements are supported.')
    else if Length(AExpr.Args) <> 1 then
      FDiags.AddError(FFileName, AExpr.Line, AExpr.Col, 'CORO007',
        Format('Await expects exactly 1 argument, got %d.', [Length(AExpr.Args)]));
    // Check nested Await inside argument list.
    for I := 0 to Length(AExpr.Args) - 1 do
      ValidateExpr(AExpr.Args[I], AInCleanup, AInTryExcept, False);
    Exit;
  end;
  ValidateExpr(AExpr.Left, AInCleanup, AInTryExcept, False);
  ValidateExpr(AExpr.Right, AInCleanup, AInTryExcept, False);
  for I := 0 to Length(AExpr.Args) - 1 do
    ValidateExpr(AExpr.Args[I], AInCleanup, AInTryExcept, False);
end;

procedure TCoroParsedUnit.ValidateStmt(AStmt: TCoroStmt; AInCleanup, AInTryExcept: Boolean;
  ALoopDepth: Integer);
var
  I: Integer;
begin
  if AStmt = nil then
    Exit;
  case AStmt.Kind of
    skEmpty: ;
    skWith:
      FDiags.AddError(FFileName, AStmt.Line, AStmt.Col, 'CORO002',
        'The with statement is not supported inside a coroutine.');
    skForIn:
      FDiags.AddError(FFileName, AStmt.Line, AStmt.Col, 'CORO003',
        'for..in loops are not supported inside a coroutine.');
    skFor:
      begin
        ValidateExpr(AStmt.ForStart, AInCleanup, AInTryExcept, False);
        ValidateExpr(AStmt.ForEnd, AInCleanup, AInTryExcept, False);
        ValidateStmt(AStmt.Body, AInCleanup, AInTryExcept, ALoopDepth + 1);
      end;
    skRepeat:
      begin
        for I := 0 to Length(AStmt.Stmts) - 1 do
          ValidateStmt(AStmt.Stmts[I], AInCleanup, AInTryExcept, ALoopDepth + 1);
        ValidateExpr(AStmt.Expr, AInCleanup, AInTryExcept, False);
      end;
    skCase:
      begin
        ValidateExpr(AStmt.Expr, AInCleanup, AInTryExcept, False);
        for I := 0 to Length(AStmt.CaseArms) - 1 do
          ValidateStmt(AStmt.CaseArms[I].Body, AInCleanup, AInTryExcept, ALoopDepth);
        ValidateStmt(AStmt.ElseBody, AInCleanup, AInTryExcept, ALoopDepth);
      end;
    skSimple:
      begin
        if IsBreakStmt(AStmt) or IsContinueStmt(AStmt) then
        begin
          if AInCleanup then
            FDiags.AddError(FFileName, AStmt.Line, AStmt.Col, 'CORO014',
              'Break/Continue is not allowed inside a finally or except cleanup block.')
          else if ALoopDepth <= 0 then
            FDiags.AddError(FFileName, AStmt.Line, AStmt.Col, 'CORO013',
              'Break/Continue is only allowed inside a loop.');
        end
        else if IsExitStmt(AStmt) then
        begin
          if AInCleanup then
            FDiags.AddError(FFileName, AStmt.Line, AStmt.Col, 'CORO014',
              'Exit is not allowed inside a finally or except cleanup block.')
          else if (AStmt.Expr.Kind = ekCall) and (Length(AStmt.Expr.Args) > 0) then
            FDiags.AddError(FFileName, AStmt.Line, AStmt.Col, 'CORO014',
              'Exit with a return value is not supported in procedure coroutines.');
        end;
        ValidateExpr(AStmt.Expr, AInCleanup, AInTryExcept, True);
      end;
    skAssign:
      begin
        ValidateExpr(AStmt.Target, AInCleanup, AInTryExcept, False);
        ValidateExpr(AStmt.Expr, AInCleanup, AInTryExcept, False);
      end;
    skRaise:
      ValidateExpr(AStmt.Expr, AInCleanup, AInTryExcept, False);
    skIf:
      begin
        ValidateExpr(AStmt.Expr, AInCleanup, AInTryExcept, False);
        ValidateStmt(AStmt.Body, AInCleanup, AInTryExcept, ALoopDepth);
        ValidateStmt(AStmt.ElseBody, AInCleanup, AInTryExcept, ALoopDepth);
      end;
    skWhile:
      begin
        ValidateExpr(AStmt.Expr, AInCleanup, AInTryExcept, False);
        ValidateStmt(AStmt.Body, AInCleanup, AInTryExcept, ALoopDepth + 1);
      end;
    skBlock:
      for I := 0 to Length(AStmt.Stmts) - 1 do
        ValidateStmt(AStmt.Stmts[I], AInCleanup, AInTryExcept, ALoopDepth);
    skTryFinally:
      begin
        for I := 0 to Length(AStmt.Stmts) - 1 do
          ValidateStmt(AStmt.Stmts[I], AInCleanup, AInTryExcept, ALoopDepth);
        for I := 0 to Length(AStmt.CleanupStmts) - 1 do
          ValidateStmt(AStmt.CleanupStmts[I], True, AInTryExcept, 0);
      end;
    skTryExcept:
      begin
        for I := 0 to Length(AStmt.Stmts) - 1 do
          ValidateStmt(AStmt.Stmts[I], AInCleanup, True, ALoopDepth);
        for I := 0 to Length(AStmt.CleanupStmts) - 1 do
          ValidateStmt(AStmt.CleanupStmts[I], True, AInTryExcept, 0);
      end;
  end;
end;

procedure TCoroParsedUnit.ValidateRoutine(ARoutine: TCoroRoutineAst);
var
  I: Integer;
begin
  for I := 0 to Length(ARoutine.NestedProcs) - 1 do
    FDiags.AddError(FFileName, ARoutine.NestedProcs[I].Line, ARoutine.NestedProcs[I].Col,
      'CORO001', Format('Nested procedure "%s" is not supported inside a coroutine.',
        [ARoutine.NestedProcs[I].Name]));
  ValidateStmt(ARoutine.Body, False, False, 0);
end;

function TCoroParsedUnit.ParseAndValidate(const AFileName: string; ADefines: TStrings;
  ADiags: TCoroDiagList): Boolean;
var
  I: Integer;
begin
  Result := False;
  FDiags := ADiags;
  FFileName := AFileName;
  FUnitName := '';
  FIntfLine := 0;
  FImplLine := 0;
  FEndDotLine := 0;
  FIntfUsesLine := 0;
  FIntfUsesEndLine := 0;
  FIntfUsesList.Clear;
  for I := 0 to Length(FRoutines) - 1 do
    FRoutines[I].Free;
  FRoutines := nil;

  if not FileExists(AFileName) then
  begin
    ADiags.AddError(AFileName, 1, 1, 'CORO010', 'Input file does not exist.');
    Exit;
  end;

  LoadSourceLines(AFileName, FSourceLines);
  if (FSourceLines.Count > 0) and (Pos(CORO_GENERATED_BANNER, FSourceLines[0]) = 1) then
  begin
    ADiags.AddError(AFileName, 1, 1, 'CORO015',
      'Refusing to re-expand an already generated coroutine output file.');
    Exit;
  end;
  if not FLexer.Tokenize(AFileName, FSourceLines.Text, ADefines, ADiags) then
    Exit;

  FToks := FLexer.Tokens;
  FTokCount := FLexer.TokenCount;
  FIdx := 0;
  try
    ParseUnit;
  except
    on ECoroParseAbort do
      Exit;
  end;

  for I := 0 to Length(FRoutines) - 1 do
    ValidateRoutine(FRoutines[I]);
  Result := ADiags.ErrorCount = 0;
end;

end.
