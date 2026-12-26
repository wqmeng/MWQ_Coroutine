unit MWQ.Coro.Frontend;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  Classes,
  PScanner,
  PasTree,
  PParser,
  MWQ.Coro.Diag;

type
  /// <summary>Recorded location of a { @coroutine } marker comment.</summary>
  TCoroMarker = record
    FileName: string;
    Line: Integer;
    Col: Integer;
  end;
  TCoroMarkerArray = array of TCoroMarker;

  /// <summary>One coroutine procedure selected for state-machine lowering.</summary>
  TCoroRoutineInfo = record
    Proc: TPasProcedure;
    MarkerLine: Integer;
    MarkerCol: Integer;
    HeaderLine: Integer;
    EndLine: Integer;
  end;
  TCoroRoutineArray = array of TCoroRoutineInfo;

  /// <summary>Parsed compilation unit ready for validation and emission.</summary>
  TCoroParsedUnit = class
  private
    FEngine: TPasTreeContainer;
    FResolver: TFileResolver;
    FScanner: TPascalScanner;
    FModule: TPasModule;
    FFileName: string;
    FSourceLines: TStringList;
    FMarkers: TCoroMarkerArray;
    FRoutines: TCoroRoutineArray;
    procedure OnComment(Sender: TObject; AComment: String);
    procedure CollectRoutines(ADiags: TCoroDiagList);
    procedure ValidateRoutine(const ARoutine: TCoroRoutineInfo; ADiags: TCoroDiagList);
    procedure ValidateImpl(AEl: TPasImplElement; AInCleanup, AInTryExcept,
      AInUnsupportedFlow: Boolean; const AFlowKind: string; ADiags: TCoroDiagList);
    function GuessCol(ALine: Integer; const AToken: string): Integer;
    function FindAwaitInExpr(AExpr: TPasExpr; out ACount: Integer;
      out AFirst: TParamsExpr): Boolean;
  public
    /// <summary>Creates an empty parsed unit wrapper.</summary>
    constructor Create;
    /// <summary>Releases AST, scanner, resolver, and cached source lines.</summary>
    destructor Destroy; override;
    /// <summary>Parses AFileName with ADefines and validates all { @coroutine } routines.</summary>
    /// <returns>True when parsing and validation produced zero errors.</returns>
    function ParseAndValidate(const AFileName: string; ADefines: TStrings;
      ADiags: TCoroDiagList): Boolean;
    /// <summary>Returns the 1-based column of AToken on 1-based source line ALine.</summary>
    function FindTokenCol(ALine: Integer; const AToken: string): Integer;
    /// <summary>Returns the 1-based source line text or empty string if out of range.</summary>
    function SourceLineText(ALine: Integer): string;
    property FileName: string read FFileName;
    property Module: TPasModule read FModule;
    property SourceLines: TStringList read FSourceLines;
    property Routines: TCoroRoutineArray read FRoutines;
    property Markers: TCoroMarkerArray read FMarkers;
  end;

/// <summary>Returns True when AExpr is a call to Await(...).</summary>
function IsAwaitCall(AExpr: TPasExpr; out ACall: TParamsExpr): Boolean;

/// <summary>Counts all Await(...) calls anywhere inside AExpr.</summary>
function CountAwaitCalls(AExpr: TPasExpr): Integer;

/// <summary>Returns True when AEl contains any Await(...) call in its subtree.</summary>
function SubtreeHasAwait(AEl: TPasImplElement): Boolean;

implementation

type
  TSimplePasEngine = class(TPasTreeContainer)
  public
    function CreateElement(AClass: TPTreeElement; const AName: String;
      AParent: TPasElement; AVisibility: TPasMemberVisibility;
      const ASourceFilename: String; ASourceLinenumber: Integer): TPasElement; override;
    function FindElement(const AName: String): TPasElement; override;
  end;

function TSimplePasEngine.CreateElement(AClass: TPTreeElement; const AName: String;
  AParent: TPasElement; AVisibility: TPasMemberVisibility;
  const ASourceFilename: String; ASourceLinenumber: Integer): TPasElement;
begin
  Result := AClass.Create(AName, AParent);
  Result.Visibility := AVisibility;
  Result.SourceFilename := ASourceFilename;
  Result.SourceLinenumber := ASourceLinenumber;
end;

function TSimplePasEngine.FindElement(const AName: String): TPasElement;
begin
  Result := nil;
end;

function IsAwaitCall(AExpr: TPasExpr; out ACall: TParamsExpr): Boolean;
begin
  Result := False;
  ACall := nil;
  if (AExpr is TParamsExpr) and (TParamsExpr(AExpr).Kind = pekFuncParams) then
  begin
    if (TParamsExpr(AExpr).Value is TPrimitiveExpr) and
       SameText(TPrimitiveExpr(TParamsExpr(AExpr).Value).Value, 'Await') then
    begin
      ACall := TParamsExpr(AExpr);
      Result := True;
    end;
  end;
end;

function CountAwaitCalls(AExpr: TPasExpr): Integer;
var
  LCall: TParamsExpr;
  I: Integer;
begin
  Result := 0;
  if AExpr = nil then
    Exit;
  if IsAwaitCall(AExpr, LCall) then
    Inc(Result);
  if AExpr is TUnaryExpr then
    Inc(Result, CountAwaitCalls(TUnaryExpr(AExpr).Operand))
  else if AExpr is TBinaryExpr then
  begin
    Inc(Result, CountAwaitCalls(TBinaryExpr(AExpr).left));
    Inc(Result, CountAwaitCalls(TBinaryExpr(AExpr).right));
  end
  else if AExpr is TParamsExpr then
  begin
    Inc(Result, CountAwaitCalls(TParamsExpr(AExpr).Value));
    for I := 0 to Length(TParamsExpr(AExpr).Params) - 1 do
      Inc(Result, CountAwaitCalls(TParamsExpr(AExpr).Params[I]));
  end;
end;

function SubtreeHasAwait(AEl: TPasImplElement): Boolean;
var
  LBlock: TPasImplBlock;
  LIf: TPasImplIfElse;
  LTry: TPasImplTry;
  LWhile: TPasImplWhileDo;
  LFor: TPasImplForLoop;
  LRepeat: TPasImplRepeatUntil;
  LWith: TPasImplWithDo;
  LCase: TPasImplCaseOf;
  LCaseStmt: TPasImplCaseStatement;
  LExceptOn: TPasImplExceptOn;
  I: Integer;
begin
  Result := False;
  if AEl = nil then
    Exit;
  if AEl is TPasImplSimple then
    Exit(CountAwaitCalls(TPasImplSimple(AEl).Expr) > 0);
  if AEl is TPasImplAssign then
    Exit((CountAwaitCalls(TPasImplAssign(AEl).left) > 0) or
         (CountAwaitCalls(TPasImplAssign(AEl).right) > 0));
  if AEl is TPasImplRaise then
    Exit((CountAwaitCalls(TPasImplRaise(AEl).ExceptObject) > 0) or
         (CountAwaitCalls(TPasImplRaise(AEl).ExceptAddr) > 0));
  if AEl is TPasImplIfElse then
  begin
    LIf := TPasImplIfElse(AEl);
    Exit((CountAwaitCalls(LIf.ConditionExpr) > 0) or
         SubtreeHasAwait(LIf.IfBranch) or
         SubtreeHasAwait(LIf.ElseBranch));
  end;
  if AEl is TPasImplWhileDo then
  begin
    LWhile := TPasImplWhileDo(AEl);
    Exit((CountAwaitCalls(LWhile.ConditionExpr) > 0) or
         SubtreeHasAwait(LWhile.Body));
  end;
  if AEl is TPasImplForLoop then
  begin
    LFor := TPasImplForLoop(AEl);
    Exit((CountAwaitCalls(LFor.StartExpr) > 0) or
         (CountAwaitCalls(LFor.EndExpr) > 0) or
         SubtreeHasAwait(LFor.Body));
  end;
  if AEl is TPasImplRepeatUntil then
  begin
    LRepeat := TPasImplRepeatUntil(AEl);
    if CountAwaitCalls(LRepeat.ConditionExpr) > 0 then
      Exit(True);
    for I := 0 to LRepeat.Elements.Count - 1 do
      if (TObject(LRepeat.Elements[I]) is TPasImplElement) and
         SubtreeHasAwait(TPasImplElement(LRepeat.Elements[I])) then
        Exit(True);
    Exit(False);
  end;
  if AEl is TPasImplWithDo then
  begin
    LWith := TPasImplWithDo(AEl);
    for I := 0 to LWith.Expressions.Count - 1 do
      if CountAwaitCalls(TPasExpr(LWith.Expressions[I])) > 0 then
        Exit(True);
    Exit(SubtreeHasAwait(LWith.Body));
  end;
  if AEl is TPasImplCaseOf then
  begin
    LCase := TPasImplCaseOf(AEl);
    if CountAwaitCalls(LCase.CaseExpr) > 0 then
      Exit(True);
    for I := 0 to LCase.Elements.Count - 1 do
    begin
      if TObject(LCase.Elements[I]) is TPasImplCaseStatement then
      begin
        LCaseStmt := TPasImplCaseStatement(LCase.Elements[I]);
        if SubtreeHasAwait(LCaseStmt.Body) then
          Exit(True);
      end
      else if (TObject(LCase.Elements[I]) is TPasImplElement) and
              SubtreeHasAwait(TPasImplElement(LCase.Elements[I])) then
        Exit(True);
    end;
    Exit(False);
  end;
  if AEl is TPasImplExceptOn then
  begin
    LExceptOn := TPasImplExceptOn(AEl);
    Exit(SubtreeHasAwait(LExceptOn.Body));
  end;
  if AEl is TPasImplTry then
  begin
    LTry := TPasImplTry(AEl);
    for I := 0 to LTry.Elements.Count - 1 do
      if (TObject(LTry.Elements[I]) is TPasImplElement) and
         SubtreeHasAwait(TPasImplElement(LTry.Elements[I])) then
        Exit(True);
    Exit(SubtreeHasAwait(LTry.FinallyExcept) or SubtreeHasAwait(LTry.ElseBranch));
  end;
  if AEl is TPasImplBlock then
  begin
    LBlock := TPasImplBlock(AEl);
    for I := 0 to LBlock.Elements.Count - 1 do
      if (TObject(LBlock.Elements[I]) is TPasImplElement) and
         SubtreeHasAwait(TPasImplElement(LBlock.Elements[I])) then
        Exit(True);
  end;
end;

{ TCoroParsedUnit }

constructor TCoroParsedUnit.Create;
begin
  inherited Create;
  FEngine := TSimplePasEngine.Create;
  FResolver := TFileResolver.Create;
  FScanner := TPascalScanner.Create(FResolver);
  FSourceLines := TStringList.Create;
  FScanner.OnComment := OnComment;
end;

destructor TCoroParsedUnit.Destroy;
begin
  if FModule <> nil then
    FModule.Release;
  FSourceLines.Free;
  FScanner.Free;
  FResolver.Free;
  FEngine.Free;
  inherited Destroy;
end;

procedure TCoroParsedUnit.OnComment(Sender: TObject; AComment: String);
var
  LN: Integer;
begin
  if Pos('@coroutine', LowerCase(AComment)) > 0 then
  begin
    LN := Length(FMarkers);
    SetLength(FMarkers, LN + 1);
    FMarkers[LN].FileName := FScanner.CurFilename;
    FMarkers[LN].Line := FScanner.CurRow;
    FMarkers[LN].Col := FScanner.CurColumn;
  end;
end;

function TCoroParsedUnit.SourceLineText(ALine: Integer): string;
begin
  if (ALine >= 1) and (ALine <= FSourceLines.Count) then
    Result := FSourceLines[ALine - 1]
  else
    Result := '';
end;

function TCoroParsedUnit.FindTokenCol(ALine: Integer; const AToken: string): Integer;
var
  LLineText, LUpperLine, LUpperTok: string;
  LPos, I: Integer;
begin
  LLineText := SourceLineText(ALine);
  if LLineText = '' then
    Exit(1);
  if AToken <> '' then
  begin
    LUpperLine := UpperCase(LLineText);
    LUpperTok := UpperCase(AToken);
    LPos := Pos(LUpperTok, LUpperLine);
    if LPos > 0 then
      Exit(LPos);
  end;
  for I := 1 to Length(LLineText) do
    if not (LLineText[I] in [' ', #9]) then
      Exit(I);
  Result := 1;
end;

function TCoroParsedUnit.GuessCol(ALine: Integer; const AToken: string): Integer;
begin
  Result := FindTokenCol(ALine, AToken);
end;

function TCoroParsedUnit.FindAwaitInExpr(AExpr: TPasExpr; out ACount: Integer;
  out AFirst: TParamsExpr): Boolean;
begin
  ACount := CountAwaitCalls(AExpr);
  AFirst := nil;
  Result := ACount > 0;
  if Result then
    IsAwaitCall(AExpr, AFirst);
end;

procedure TCoroParsedUnit.CollectRoutines(ADiags: TCoroDiagList);
var
  I, J, LN: Integer;
  LEl: TPasElement;
  LProc: TPasProcedure;
  LBestMarker: Integer;
begin
  FRoutines := nil;
  if (FModule = nil) or (FModule.ImplementationSection = nil) then
    Exit;
  for I := 0 to FModule.ImplementationSection.Functions.Count - 1 do
  begin
    LEl := TPasElement(FModule.ImplementationSection.Functions[I]);
    if not (LEl is TPasProcedure) then
      Continue;
    LProc := TPasProcedure(LEl);
    LBestMarker := -1;
    for J := 0 to Length(FMarkers) - 1 do
    begin
      if (FMarkers[J].Line < LProc.SourceLinenumber) and
         (LProc.SourceLinenumber - FMarkers[J].Line <= 3) then
      begin
        LBestMarker := J;
      end;
    end;
    if LBestMarker >= 0 then
    begin
      LN := Length(FRoutines);
      SetLength(FRoutines, LN + 1);
      FRoutines[LN].Proc := LProc;
      FRoutines[LN].MarkerLine := FMarkers[LBestMarker].Line;
      FRoutines[LN].MarkerCol := FMarkers[LBestMarker].Col;
      FRoutines[LN].HeaderLine := LProc.SourceLinenumber;
      FRoutines[LN].EndLine := LProc.SourceEndLinenumber;
    end;
  end;
  if Length(FRoutines) = 0 then
    ADiags.AddError(FFileName, 1, 1, 'CORO000',
      'No implementation procedure marked with { @coroutine } was found.');
end;

procedure TCoroParsedUnit.ValidateImpl(AEl: TPasImplElement; AInCleanup, AInTryExcept,
  AInUnsupportedFlow: Boolean; const AFlowKind: string; ADiags: TCoroDiagList);
var
  LBlock: TPasImplBlock;
  LIf: TPasImplIfElse;
  LWhile: TPasImplWhileDo;
  LFor: TPasImplForLoop;
  LRepeat: TPasImplRepeatUntil;
  LWith: TPasImplWithDo;
  LCase: TPasImplCaseOf;
  LCaseStmt: TPasImplCaseStatement;
  LTry: TPasImplTry;
  LSimple: TPasImplSimple;
  LAssign: TPasImplAssign;
  LRaise: TPasImplRaise;
  LAwaitCall: TParamsExpr;
  LAwaitCount, I: Integer;
begin
  if AEl = nil then
    Exit;

  if AEl is TPasImplWithDo then
  begin
    LWith := TPasImplWithDo(AEl);
    ADiags.AddError(FFileName, LWith.SourceLinenumber, GuessCol(LWith.SourceLinenumber, 'with'),
      'CORO002', 'The with statement is not supported inside a coroutine.');
    Exit;
  end;

  if AEl is TPasImplForLoop then
  begin
    LFor := TPasImplForLoop(AEl);
    if LFor.LoopType = ltIn then
    begin
      ADiags.AddError(FFileName, LFor.SourceLinenumber, GuessCol(LFor.SourceLinenumber, 'for'),
        'CORO003', 'for..in loops are not supported inside a coroutine.');
      Exit;
    end;
    if CountAwaitCalls(LFor.StartExpr) + CountAwaitCalls(LFor.EndExpr) > 0 then
      ADiags.AddError(FFileName, LFor.SourceLinenumber, GuessCol(LFor.SourceLinenumber, 'Await'),
        'CORO005', 'Await is not allowed inside a for-loop header expression.');
    ValidateImpl(LFor.Body, AInCleanup, AInTryExcept, True, 'for', ADiags);
    Exit;
  end;

  if AEl is TPasImplRepeatUntil then
  begin
    LRepeat := TPasImplRepeatUntil(AEl);
    if CountAwaitCalls(LRepeat.ConditionExpr) > 0 then
      ADiags.AddError(FFileName, LRepeat.SourceLinenumber, GuessCol(LRepeat.SourceLinenumber, 'Await'),
        'CORO005', 'Await is not allowed inside a repeat..until condition.');
    for I := 0 to LRepeat.Elements.Count - 1 do
      if TObject(LRepeat.Elements[I]) is TPasImplElement then
        ValidateImpl(TPasImplElement(LRepeat.Elements[I]), AInCleanup, AInTryExcept,
          True, 'repeat', ADiags);
    Exit;
  end;

  if AEl is TPasImplCaseOf then
  begin
    LCase := TPasImplCaseOf(AEl);
    if CountAwaitCalls(LCase.CaseExpr) > 0 then
      ADiags.AddError(FFileName, LCase.SourceLinenumber, GuessCol(LCase.SourceLinenumber, 'Await'),
        'CORO005', 'Await is not allowed inside a case selector expression.');
    for I := 0 to LCase.Elements.Count - 1 do
    begin
      if TObject(LCase.Elements[I]) is TPasImplCaseStatement then
      begin
        LCaseStmt := TPasImplCaseStatement(LCase.Elements[I]);
        ValidateImpl(LCaseStmt.Body, AInCleanup, AInTryExcept, True, 'case', ADiags);
      end
      else if TObject(LCase.Elements[I]) is TPasImplElement then
        ValidateImpl(TPasImplElement(LCase.Elements[I]), AInCleanup, AInTryExcept,
          True, 'case', ADiags);
    end;
    Exit;
  end;

  if AEl is TPasImplSimple then
  begin
    LSimple := TPasImplSimple(AEl);
    if FindAwaitInExpr(LSimple.Expr, LAwaitCount, LAwaitCall) then
    begin
      if AInCleanup then
        ADiags.AddError(FFileName, LSimple.SourceLinenumber, GuessCol(LSimple.SourceLinenumber, 'Await'),
          'CORO004', 'Await is not allowed inside a finally or except cleanup block.')
      else if AInTryExcept then
        ADiags.AddError(FFileName, LSimple.SourceLinenumber, GuessCol(LSimple.SourceLinenumber, 'Await'),
          'CORO006', 'try..except blocks cannot span an Await suspension point.')
      else if AInUnsupportedFlow then
        ADiags.AddError(FFileName, LSimple.SourceLinenumber, GuessCol(LSimple.SourceLinenumber, 'Await'),
          'CORO008', Format('Await inside a %s statement is not supported in this release.', [AFlowKind]))
      else if (LAwaitCall = nil) or (LAwaitCount > 1) then
        ADiags.AddError(FFileName, LSimple.SourceLinenumber, GuessCol(LSimple.SourceLinenumber, 'Await'),
          'CORO005', 'Only standalone single Await(future) statements are supported.')
      else if Length(LAwaitCall.Params) <> 1 then
        ADiags.AddError(FFileName, LSimple.SourceLinenumber, GuessCol(LSimple.SourceLinenumber, 'Await'),
          'CORO007', Format('Await expects exactly 1 argument, got %d.', [Length(LAwaitCall.Params)]));
    end;
    Exit;
  end;

  if AEl is TPasImplAssign then
  begin
    LAssign := TPasImplAssign(AEl);
    if (CountAwaitCalls(LAssign.left) > 0) or (CountAwaitCalls(LAssign.right) > 0) then
      ADiags.AddError(FFileName, LAssign.SourceLinenumber, GuessCol(LAssign.SourceLinenumber, 'Await'),
        'CORO005', 'Await inside assignment expressions is not supported; use standalone Await(future).');
    Exit;
  end;

  if AEl is TPasImplRaise then
  begin
    LRaise := TPasImplRaise(AEl);
    if (CountAwaitCalls(LRaise.ExceptObject) > 0) or (CountAwaitCalls(LRaise.ExceptAddr) > 0) then
      ADiags.AddError(FFileName, LRaise.SourceLinenumber, GuessCol(LRaise.SourceLinenumber, 'Await'),
        'CORO005', 'Await is not allowed inside a raise statement.');
    Exit;
  end;

  if AEl is TPasImplIfElse then
  begin
    LIf := TPasImplIfElse(AEl);
    if CountAwaitCalls(LIf.ConditionExpr) > 0 then
      ADiags.AddError(FFileName, LIf.SourceLinenumber, GuessCol(LIf.SourceLinenumber, 'Await'),
        'CORO005', 'Await is not allowed inside an if condition expression.');
    ValidateImpl(LIf.IfBranch, AInCleanup, AInTryExcept, AInUnsupportedFlow, AFlowKind, ADiags);
    ValidateImpl(LIf.ElseBranch, AInCleanup, AInTryExcept, AInUnsupportedFlow, AFlowKind, ADiags);
    Exit;
  end;

  if AEl is TPasImplWhileDo then
  begin
    LWhile := TPasImplWhileDo(AEl);
    if CountAwaitCalls(LWhile.ConditionExpr) > 0 then
      ADiags.AddError(FFileName, LWhile.SourceLinenumber, GuessCol(LWhile.SourceLinenumber, 'Await'),
        'CORO005', 'Await is not allowed inside a while condition expression.');
    ValidateImpl(LWhile.Body, AInCleanup, AInTryExcept, AInUnsupportedFlow, AFlowKind, ADiags);
    Exit;
  end;

  if AEl is TPasImplTry then
  begin
    LTry := TPasImplTry(AEl);
    if LTry.FinallyExcept is TPasImplTryExcept then
    begin
      for I := 0 to LTry.Elements.Count - 1 do
        if TObject(LTry.Elements[I]) is TPasImplElement then
          ValidateImpl(TPasImplElement(LTry.Elements[I]), AInCleanup, True,
            AInUnsupportedFlow, AFlowKind, ADiags);
      ValidateImpl(LTry.FinallyExcept, True, AInTryExcept, AInUnsupportedFlow, AFlowKind, ADiags);
      ValidateImpl(LTry.ElseBranch, True, AInTryExcept, AInUnsupportedFlow, AFlowKind, ADiags);
    end
    else
    begin
      for I := 0 to LTry.Elements.Count - 1 do
        if TObject(LTry.Elements[I]) is TPasImplElement then
          ValidateImpl(TPasImplElement(LTry.Elements[I]), AInCleanup, AInTryExcept,
            AInUnsupportedFlow, AFlowKind, ADiags);
      ValidateImpl(LTry.FinallyExcept, True, AInTryExcept, AInUnsupportedFlow, AFlowKind, ADiags);
    end;
    Exit;
  end;

  if AEl is TPasImplBlock then
  begin
    LBlock := TPasImplBlock(AEl);
    for I := 0 to LBlock.Elements.Count - 1 do
      if TObject(LBlock.Elements[I]) is TPasImplElement then
        ValidateImpl(TPasImplElement(LBlock.Elements[I]), AInCleanup, AInTryExcept,
          AInUnsupportedFlow, AFlowKind, ADiags);
  end;
end;

procedure TCoroParsedUnit.ValidateRoutine(const ARoutine: TCoroRoutineInfo;
  ADiags: TCoroDiagList);
var
  LProc: TPasProcedure;
  I: Integer;
  LNested: TPasElement;
begin
  LProc := ARoutine.Proc;
  if LProc.Body = nil then
  begin
    ADiags.AddError(FFileName, LProc.SourceLinenumber, GuessCol(LProc.SourceLinenumber, LProc.Name),
      'CORO000', 'Coroutine procedure has no body.');
    Exit;
  end;
  for I := 0 to LProc.Body.Declarations.Count - 1 do
  begin
    LNested := TPasElement(LProc.Body.Declarations[I]);
    if LNested is TPasProcedureBase then
      ADiags.AddError(FFileName, LNested.SourceLinenumber,
        GuessCol(LNested.SourceLinenumber, LNested.Name),
        'CORO001', Format('Nested procedure "%s" is not supported inside a coroutine.',
          [LNested.Name]));
  end;
  ValidateImpl(LProc.Body.Body, False, False, False, '', ADiags);
end;

function TCoroParsedUnit.ParseAndValidate(const AFileName: string; ADefines: TStrings;
  ADiags: TCoroDiagList): Boolean;
var
  LParser: TPasParser;
  I: Integer;
begin
  Result := False;
  FFileName := AFileName;
  FMarkers := nil;
  FRoutines := nil;
  if FModule <> nil then
  begin
    FModule.Release;
    FModule := nil;
  end;
  if not FileExists(AFileName) then
  begin
    ADiags.AddError(AFileName, 1, 1, 'CORO010', 'Input file does not exist.');
    Exit;
  end;

  LoadSourceLines(AFileName, FSourceLines);
  if ADefines <> nil then
    for I := 0 to ADefines.Count - 1 do
      if ADefines[I] <> '' then
        FScanner.AddDefine(ADefines[I]);

  LParser := TPasParser.Create(FScanner, FResolver, FEngine);
  try
    try
      FScanner.OpenFile(AFileName);
      LParser.ParseMain(FModule);
    except
      on E: EParserError do
      begin
        ADiags.AddError(E.Filename, E.Row, E.Column, 'CORO010', E.Message);
        Exit;
      end;
      on E: EScannerError do
      begin
        ADiags.AddError(FScanner.CurFilename, FScanner.CurRow, FScanner.CurColumn,
          'CORO010', E.Message);
        Exit;
      end;
    end;
  finally
    LParser.Free;
  end;

  CollectRoutines(ADiags);
  for I := 0 to Length(FRoutines) - 1 do
    ValidateRoutine(FRoutines[I], ADiags);
  Result := ADiags.ErrorCount = 0;
end;

end.
