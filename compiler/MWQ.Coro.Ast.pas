unit MWQ.Coro.Ast;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils;

type
  TCoroExprKind = (
    ekIdent,
    ekNumber,
    ekString,
    ekBool,
    ekNil,
    ekUnary,
    ekBinary,
    ekMember,
    ekCall,
    ekIndex,
    ekDeref,
    ekSet
  );

  TCoroExpr = class;
  TCoroExprArray = array of TCoroExpr;

  /// <summary>Expression node retaining exact source line and column.</summary>
  TCoroExpr = class
  public
    Kind: TCoroExprKind;
    Text: string;
    Op: string;
    Left: TCoroExpr;
    Right: TCoroExpr;
    Args: TCoroExprArray;
    Line: Integer;
    Col: Integer;
    constructor Create(AKind: TCoroExprKind; ALine, ACol: Integer);
    destructor Destroy; override;
  end;

  TCoroStmtKind = (
    skEmpty,
    skBlock,
    skAssign,
    skSimple,
    skIf,
    skWhile,
    skFor,
    skForIn,
    skRepeat,
    skCase,
    skWith,
    skTryFinally,
    skTryExcept,
    skRaise
  );

  TCoroStmt = class;
  TCoroStmtArray = array of TCoroStmt;

  TCoroCaseArm = record
    Labels: TCoroExprArray;
    Body: TCoroStmt;
  end;
  TCoroCaseArmArray = array of TCoroCaseArm;

  /// <summary>Statement node retaining exact source line and column.</summary>
  TCoroStmt = class
  public
    Kind: TCoroStmtKind;
    Line: Integer;
    Col: Integer;
    Expr: TCoroExpr;
    Target: TCoroExpr;
    AssignOp: string;
    Body: TCoroStmt;
    ElseBody: TCoroStmt;
    Stmts: TCoroStmtArray;
    CleanupStmts: TCoroStmtArray;
    ForVar: string;
    ForDown: Boolean;
    ForStart: TCoroExpr;
    ForEnd: TCoroExpr;
    CaseArms: TCoroCaseArmArray;
    WithExprs: TCoroExprArray;
    constructor Create(AKind: TCoroStmtKind; ALine, ACol: Integer);
    destructor Destroy; override;
  end;

  /// <summary>Parameter declaration for a coroutine routine.</summary>
  TCoroParam = record
    Modifier: string;
    Name: string;
    TypeText: string;
    Line: Integer;
    Col: Integer;
  end;
  TCoroParamArray = array of TCoroParam;

  /// <summary>Local variable declaration lifted into the coroutine frame.</summary>
  TCoroVarDecl = record
    Name: string;
    TypeText: string;
    Line: Integer;
    Col: Integer;
  end;
  TCoroVarDeclArray = array of TCoroVarDecl;

  /// <summary>Nested routine detected inside a coroutine (diagnosed as unsupported).</summary>
  TCoroNestedProc = record
    Name: string;
    Line: Integer;
    Col: Integer;
  end;
  TCoroNestedProcArray = array of TCoroNestedProc;

  /// <summary>Parsed coroutine routine metadata, spans, and statement AST.</summary>
  TCoroRoutineAst = class
  public
    Name: string;
    IsFunction: Boolean;
    ReturnType: string;
    Params: TCoroParamArray;
    Locals: TCoroVarDeclArray;
    NestedProcs: TCoroNestedProcArray;
    Body: TCoroStmt;
    MarkerLine: Integer;
    MarkerCol: Integer;
    IntfMarkerLine: Integer;
    IntfHeaderLine: Integer;
    IntfEndLine: Integer;
    ImplStartLine: Integer;
    ImplEndLine: Integer;
    HeaderLine: Integer;
    HeaderCol: Integer;
    RawSignature: string;
    destructor Destroy; override;
  end;

/// <summary>Returns True when AExpr is a call to Await(...).</summary>
function IsAwaitExpr(AExpr: TCoroExpr): Boolean;

/// <summary>Counts all Await(...) calls inside an expression subtree.</summary>
function CountAwaitInExpr(AExpr: TCoroExpr): Integer;

/// <summary>Returns True when AStmt contains any Await(...) call in its subtree.</summary>
function StmtHasAwait(AStmt: TCoroStmt): Boolean;

/// <summary>Returns True when any statement in AList contains an Await(...) call.</summary>
function StmtListHasAwait(const AList: TCoroStmtArray): Boolean;

/// <summary>Returns True when AStmt is a Break statement.</summary>
function IsBreakStmt(AStmt: TCoroStmt): Boolean;

/// <summary>Returns True when AStmt is a Continue statement.</summary>
function IsContinueStmt(AStmt: TCoroStmt): Boolean;

/// <summary>Returns True when AStmt is an Exit statement.</summary>
function IsExitStmt(AStmt: TCoroStmt): Boolean;

/// <summary>Returns True when AStmt contains any Exit statement in its subtree.</summary>
function StmtHasExit(AStmt: TCoroStmt): Boolean;

/// <summary>Returns True when AStmt contains Break or Continue targeting an enclosing loop.</summary>
function StmtHasUnboundLoopTransfer(AStmt: TCoroStmt): Boolean;

/// <summary>Returns True when AStmt must be lowered to states rather than emitted inline.</summary>
function StmtNeedsLowering(AStmt: TCoroStmt; AInLoweredLoop: Boolean): Boolean;

/// <summary>Renders AExpr to Pascal source text, optionally rewriting lifted field names.</summary>
function RenderExpr(AExpr: TCoroExpr; const AFieldPrefix: string;
  const ALiftedNames: array of string): string;

implementation

function IsNameInList(const AName: string; const AList: array of string): Boolean;
var
  I: Integer;
begin
  for I := 0 to Length(AList) - 1 do
    if SameText(AName, AList[I]) then
      Exit(True);
  Result := False;
end;

{ TCoroExpr }

constructor TCoroExpr.Create(AKind: TCoroExprKind; ALine, ACol: Integer);
begin
  inherited Create;
  Kind := AKind;
  Line := ALine;
  Col := ACol;
end;

destructor TCoroExpr.Destroy;
var
  I: Integer;
begin
  Left.Free;
  Right.Free;
  for I := 0 to Length(Args) - 1 do
    Args[I].Free;
  inherited Destroy;
end;

{ TCoroStmt }

constructor TCoroStmt.Create(AKind: TCoroStmtKind; ALine, ACol: Integer);
begin
  inherited Create;
  Kind := AKind;
  Line := ALine;
  Col := ACol;
end;

destructor TCoroStmt.Destroy;
var
  I, J: Integer;
begin
  Expr.Free;
  Target.Free;
  Body.Free;
  ElseBody.Free;
  ForStart.Free;
  ForEnd.Free;
  for I := 0 to Length(Stmts) - 1 do
    Stmts[I].Free;
  for I := 0 to Length(CleanupStmts) - 1 do
    CleanupStmts[I].Free;
  for I := 0 to Length(CaseArms) - 1 do
  begin
    for J := 0 to Length(CaseArms[I].Labels) - 1 do
      CaseArms[I].Labels[J].Free;
    CaseArms[I].Body.Free;
  end;
  for I := 0 to Length(WithExprs) - 1 do
    WithExprs[I].Free;
  inherited Destroy;
end;

{ TCoroRoutineAst }

destructor TCoroRoutineAst.Destroy;
begin
  Body.Free;
  inherited Destroy;
end;

function IsAwaitExpr(AExpr: TCoroExpr): Boolean;
begin
  Result := (AExpr <> nil) and
    (AExpr.Kind = ekCall) and
    (AExpr.Left <> nil) and
    (AExpr.Left.Kind = ekIdent) and
    SameText(AExpr.Left.Text, 'Await');
end;

function CountAwaitInExpr(AExpr: TCoroExpr): Integer;
var
  I: Integer;
begin
  Result := 0;
  if AExpr = nil then
    Exit;
  if IsAwaitExpr(AExpr) then
    Inc(Result);
  Inc(Result, CountAwaitInExpr(AExpr.Left));
  Inc(Result, CountAwaitInExpr(AExpr.Right));
  for I := 0 to Length(AExpr.Args) - 1 do
    Inc(Result, CountAwaitInExpr(AExpr.Args[I]));
end;

function StmtListHasAwait(const AList: TCoroStmtArray): Boolean;
var
  I: Integer;
begin
  for I := 0 to Length(AList) - 1 do
    if StmtHasAwait(AList[I]) then
      Exit(True);
  Result := False;
end;

function StmtHasAwait(AStmt: TCoroStmt): Boolean;
var
  I: Integer;
begin
  Result := False;
  if AStmt = nil then
    Exit;
  if (CountAwaitInExpr(AStmt.Expr) > 0) or
     (CountAwaitInExpr(AStmt.Target) > 0) or
     (CountAwaitInExpr(AStmt.ForStart) > 0) or
     (CountAwaitInExpr(AStmt.ForEnd) > 0) then
    Exit(True);
  if StmtHasAwait(AStmt.Body) or StmtHasAwait(AStmt.ElseBody) then
    Exit(True);
  if StmtListHasAwait(AStmt.Stmts) or StmtListHasAwait(AStmt.CleanupStmts) then
    Exit(True);
  for I := 0 to Length(AStmt.CaseArms) - 1 do
    if StmtHasAwait(AStmt.CaseArms[I].Body) then
      Exit(True);
  for I := 0 to Length(AStmt.WithExprs) - 1 do
    if CountAwaitInExpr(AStmt.WithExprs[I]) > 0 then
      Exit(True);
end;

function IsBreakStmt(AStmt: TCoroStmt): Boolean;
begin
  Result := (AStmt <> nil) and
    (AStmt.Kind = skSimple) and
    (AStmt.Expr <> nil) and
    (AStmt.Expr.Kind = ekIdent) and
    SameText(AStmt.Expr.Text, 'Break');
end;

function IsContinueStmt(AStmt: TCoroStmt): Boolean;
begin
  Result := (AStmt <> nil) and
    (AStmt.Kind = skSimple) and
    (AStmt.Expr <> nil) and
    (AStmt.Expr.Kind = ekIdent) and
    SameText(AStmt.Expr.Text, 'Continue');
end;

function IsExitStmt(AStmt: TCoroStmt): Boolean;
begin
  Result := (AStmt <> nil) and
    (AStmt.Kind = skSimple) and
    (AStmt.Expr <> nil) and
    (((AStmt.Expr.Kind = ekIdent) and SameText(AStmt.Expr.Text, 'Exit')) or
     ((AStmt.Expr.Kind = ekCall) and (AStmt.Expr.Left <> nil) and
      (AStmt.Expr.Left.Kind = ekIdent) and SameText(AStmt.Expr.Left.Text, 'Exit')));
end;

function StmtListHasExit(const AList: TCoroStmtArray): Boolean;
var
  I: Integer;
begin
  for I := 0 to Length(AList) - 1 do
    if StmtHasExit(AList[I]) then
      Exit(True);
  Result := False;
end;

function StmtHasExit(AStmt: TCoroStmt): Boolean;
var
  I: Integer;
begin
  Result := False;
  if AStmt = nil then
    Exit;
  if IsExitStmt(AStmt) then
    Exit(True);
  if StmtHasExit(AStmt.Body) or StmtHasExit(AStmt.ElseBody) then
    Exit(True);
  if StmtListHasExit(AStmt.Stmts) or StmtListHasExit(AStmt.CleanupStmts) then
    Exit(True);
  for I := 0 to Length(AStmt.CaseArms) - 1 do
    if StmtHasExit(AStmt.CaseArms[I].Body) then
      Exit(True);
end;

function StmtListHasUnboundLoopTransfer(const AList: TCoroStmtArray): Boolean;
var
  I: Integer;
begin
  for I := 0 to Length(AList) - 1 do
    if StmtHasUnboundLoopTransfer(AList[I]) then
      Exit(True);
  Result := False;
end;

function StmtHasUnboundLoopTransfer(AStmt: TCoroStmt): Boolean;
var
  I: Integer;
begin
  Result := False;
  if AStmt = nil then
    Exit;
  if IsBreakStmt(AStmt) or IsContinueStmt(AStmt) then
    Exit(True);
  // Inner loops bind their own Break/Continue statements.
  if AStmt.Kind in [skWhile, skFor, skForIn, skRepeat] then
    Exit(False);
  if StmtHasUnboundLoopTransfer(AStmt.Body) or StmtHasUnboundLoopTransfer(AStmt.ElseBody) then
    Exit(True);
  if StmtListHasUnboundLoopTransfer(AStmt.Stmts) or
     StmtListHasUnboundLoopTransfer(AStmt.CleanupStmts) then
    Exit(True);
  for I := 0 to Length(AStmt.CaseArms) - 1 do
    if StmtHasUnboundLoopTransfer(AStmt.CaseArms[I].Body) then
      Exit(True);
end;

function StmtNeedsLowering(AStmt: TCoroStmt; AInLoweredLoop: Boolean): Boolean;
begin
  if AStmt = nil then
    Exit(False);
  Result := StmtHasAwait(AStmt) or StmtHasExit(AStmt) or
    (AInLoweredLoop and StmtHasUnboundLoopTransfer(AStmt));
end;

function NeedsParens(AExpr: TCoroExpr): Boolean;
begin
  Result := (AExpr <> nil) and (AExpr.Kind = ekBinary);
end;

function RenderExpr(AExpr: TCoroExpr; const AFieldPrefix: string;
  const ALiftedNames: array of string): string;
var
  I: Integer;
  LLeft, LRight, LArgs: string;
begin
  if AExpr = nil then
    Exit('');
  case AExpr.Kind of
    ekIdent:
      if (AFieldPrefix <> '') and IsNameInList(AExpr.Text, ALiftedNames) then
        Result := AFieldPrefix + AExpr.Text
      else
        Result := AExpr.Text;
    ekNumber, ekString, ekBool, ekNil:
      Result := AExpr.Text;
    ekUnary:
      begin
        LRight := RenderExpr(AExpr.Right, AFieldPrefix, ALiftedNames);
        if NeedsParens(AExpr.Right) then
          LRight := '(' + LRight + ')';
        if (Length(AExpr.Op) > 0) and
           (((AExpr.Op[1] >= 'A') and (AExpr.Op[1] <= 'Z')) or
            ((AExpr.Op[1] >= 'a') and (AExpr.Op[1] <= 'z'))) then
          Result := AExpr.Op + ' ' + LRight
        else
          Result := AExpr.Op + LRight;
      end;
    ekBinary:
      begin
        LLeft := RenderExpr(AExpr.Left, AFieldPrefix, ALiftedNames);
        LRight := RenderExpr(AExpr.Right, AFieldPrefix, ALiftedNames);
        if AExpr.Op = '..' then
          Result := LLeft + '..' + LRight
        else
        begin
          if NeedsParens(AExpr.Left) then
            LLeft := '(' + LLeft + ')';
          if NeedsParens(AExpr.Right) then
            LRight := '(' + LRight + ')';
          Result := LLeft + ' ' + AExpr.Op + ' ' + LRight;
        end;
      end;
    ekMember:
      // Rewrite only the receiver expression; preserve the member identifier verbatim.
      Result := RenderExpr(AExpr.Left, AFieldPrefix, ALiftedNames) + '.' + AExpr.Text;
    ekDeref:
      Result := RenderExpr(AExpr.Left, AFieldPrefix, ALiftedNames) + '^';
    ekCall:
      begin
        LArgs := '';
        for I := 0 to Length(AExpr.Args) - 1 do
        begin
          if I > 0 then
            LArgs := LArgs + ', ';
          LArgs := LArgs + RenderExpr(AExpr.Args[I], AFieldPrefix, ALiftedNames);
        end;
        Result := RenderExpr(AExpr.Left, AFieldPrefix, ALiftedNames) + '(' + LArgs + ')';
      end;
    ekIndex:
      begin
        LArgs := '';
        for I := 0 to Length(AExpr.Args) - 1 do
        begin
          if I > 0 then
            LArgs := LArgs + ', ';
          LArgs := LArgs + RenderExpr(AExpr.Args[I], AFieldPrefix, ALiftedNames);
        end;
        Result := RenderExpr(AExpr.Left, AFieldPrefix, ALiftedNames) + '[' + LArgs + ']';
      end;
    ekSet:
      begin
        LArgs := '';
        for I := 0 to Length(AExpr.Args) - 1 do
        begin
          if I > 0 then
            LArgs := LArgs + ', ';
          LArgs := LArgs + RenderExpr(AExpr.Args[I], AFieldPrefix, ALiftedNames);
        end;
        Result := '[' + LArgs + ']';
      end;
  else
    Result := AExpr.Text;
  end;
end;

end.
