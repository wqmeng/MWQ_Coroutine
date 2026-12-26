unit MWQ.Coro.Emit;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  SysUtils,
  Classes,
  MWQ.Coro.Diag,
  MWQ.Coro.Ast,
  MWQ.Coro.Frontend;

type
  /// <summary>Code-generation options controlling output paths and line maps.</summary>
  TCoroEmitOptions = record
    InputFile: string;
    OutputFile: string;
    MapFile: string;
    OptsLine: string;
    EmitLineDirective: Boolean;
  end;

/// <summary>Lowers all { @coroutine } routines in AUnit into a standard Pascal unit.</summary>
/// <returns>True when emission succeeded with zero errors.</returns>
function EmitCoroUnit(AUnit: TCoroParsedUnit; const AOptions: TCoroEmitOptions;
  ADiags: TCoroDiagList): Boolean;

implementation

type
  TEmitLine = record
    Text: string;
    SrcLine: Integer;
    SrcCol: Integer;
    StateId: Integer;
    HasSrc: Boolean;
  end;
  TEmitLineArray = array of TEmitLine;

  TStateBlock = record
    Id: Integer;
    Lines: TEmitLineArray;
    Terminated: Boolean;
  end;

  TCleanupInfo = record
    Index: Integer;
    SrcLine: Integer;
    SrcCol: Integer;
    Stmts: TCoroStmtArray;
  end;

  TForEndField = record
    FieldName: string;
    TypeText: string;
  end;

  TLoopCtx = record
    BreakBlock: Integer;
    ContinueBlock: Integer;
    CleanupDepthAtEntry: Integer;
  end;

  /// <summary>Collects output lines and optional SourceMap entries.</summary>
  TCoroWriter = class
  private
    FLines: TStringList;
    FMap: TStringList;
    FBaseFile: string;
    FFullFile: string;
    FEmitLineDir: Boolean;
    FLastDirLine: Integer;
  public
    constructor Create(const AInputFile: string; AEmitLineDir: Boolean);
    destructor Destroy; override;
    procedure AddRaw(const AText: string);
    procedure AddMapped(const AText: string; ASrcLine, ASrcCol, AStateId: Integer);
    property Lines: TStringList read FLines;
    property MapLines: TStringList read FMap;
  end;

  /// <summary>Lowers one coroutine AST into a flat list of state blocks and cleanup hooks.</summary>
  TRoutineLowerer = class
  private
    FRoutine: TCoroRoutineAst;
    FFileName: string;
    FDiags: TCoroDiagList;
    FLiftedNames: array of string;
    FSchedExpr: string;
    FBlocks: array of TStateBlock;
    FCleanups: array of TCleanupInfo;
    FForEnds: array of TForEndField;
    FLoopStack: array of TLoopCtx;
    FActiveCleanups: array of Integer;
    procedure BuildLiftedNames(ADiags: TCoroDiagList; const AFileName: string);
    function LookupVarType(const AName: string): string;
    function AllocForEndField(const AVarName: string; ALine, ACol: Integer): string;
    procedure PushLoop(ABreakBlock, AContinueBlock: Integer);
    procedure PopLoop;
    procedure PushActiveCleanup(ACleanupIdx: Integer);
    procedure PopActiveCleanup;
    procedure EmitUnwindCleanups(ABlockId, AFromDepth: Integer);
    function NewBlock: Integer;
    procedure AppendLine(ABlockId: Integer; const AText: string;
      ASrcLine, ASrcCol: Integer; AHasSrc: Boolean);
    procedure EmitInlineStmt(ABlockId: Integer; AStmt: TCoroStmt; const AIndent: string);
    procedure LowerStmt(AStmt: TCoroStmt; var ACurBlock: Integer; AExitBlock: Integer);
    procedure LowerStmtList(const AList: TCoroStmtArray; var ACurBlock: Integer; AExitBlock: Integer);
    procedure EmitBody(AWriter: TCoroWriter);
  public
    constructor Create(ARoutine: TCoroRoutineAst);
    function LowerAndEmit(AWriter: TCoroWriter; const AFileName: string;
      ADiags: TCoroDiagList): Boolean;
    procedure EmitInterfaceDecls(AWriter: TCoroWriter);
  end;

function MakeSafeIdent(const AName: string): string;
begin
  Result := AName;
end;

function HasUnitInUses(AList: TStrings; const AUnit: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to AList.Count - 1 do
    if SameText(Trim(AList[I]), AUnit) then
      Exit(True);
  Result := False;
end;

{ TCoroWriter }

constructor TCoroWriter.Create(const AInputFile: string; AEmitLineDir: Boolean);
begin
  inherited Create;
  FLines := TStringList.Create;
  FMap := TStringList.Create;
  FFullFile := AInputFile;
  FBaseFile := ExtractFileName(AInputFile);
  FEmitLineDir := AEmitLineDir;
  FLastDirLine := -1;
end;

destructor TCoroWriter.Destroy;
begin
  FMap.Free;
  FLines.Free;
  inherited Destroy;
end;

procedure TCoroWriter.AddRaw(const AText: string);
begin
  FLines.Add(AText);
end;

procedure TCoroWriter.AddMapped(const AText: string; ASrcLine, ASrcCol, AStateId: Integer);
var
  LOutLine: Integer;
  LSrcComment: string;
begin
  if FEmitLineDir and (ASrcLine > 0) and (ASrcLine <> FLastDirLine) then
  begin
    FLastDirLine := ASrcLine;
    FLines.Add(Format('{$IFNDEF FPC}{$LINE %d "%s"}{$ENDIF}', [ASrcLine, FBaseFile]));
  end;
  if ASrcLine > 0 then
    LSrcComment := Format(' // @src %s:%d:%d state=%d', [FBaseFile, ASrcLine, ASrcCol, AStateId])
  else
    LSrcComment := '';
  FLines.Add(AText + LSrcComment);
  LOutLine := FLines.Count;
  if ASrcLine > 0 then
    FMap.Add(Format('%d -> %s:%d:%d state=%d', [LOutLine, FFullFile, ASrcLine, ASrcCol, AStateId]));
end;

{ TRoutineLowerer }

constructor TRoutineLowerer.Create(ARoutine: TCoroRoutineAst);
begin
  inherited Create;
  FRoutine := ARoutine;
end;

procedure TRoutineLowerer.BuildLiftedNames(ADiags: TCoroDiagList; const AFileName: string);
var
  I, LN: Integer;
  LParam: TCoroParam;
begin
  FLiftedNames := nil;
  FSchedExpr := '';
  for I := 0 to Length(FRoutine.Params) - 1 do
  begin
    LParam := FRoutine.Params[I];
    LN := Length(FLiftedNames);
    SetLength(FLiftedNames, LN + 1);
    FLiftedNames[LN] := LParam.Name;
    if FSchedExpr = '' then
    begin
      if SameText(Trim(LParam.TypeText), 'TCoroScheduler') then
        FSchedExpr := 'LFrame^.' + LParam.Name
      else if (I = 0) and (Pos('Input', LParam.Name) > 0) then
        FSchedExpr := 'LFrame^.' + LParam.Name + '.Scheduler';
    end;
  end;
  if (FSchedExpr = '') and (Length(FRoutine.Params) > 0) then
    FSchedExpr := 'LFrame^.' + FRoutine.Params[0].Name + '.Scheduler';
  if FSchedExpr = '' then
    ADiags.AddError(AFileName, FRoutine.HeaderLine, FRoutine.HeaderCol, 'CORO012',
      Format('Cannot determine TCoroScheduler expression for coroutine "%s".', [FRoutine.Name]));
  for I := 0 to Length(FRoutine.Locals) - 1 do
  begin
    LN := Length(FLiftedNames);
    SetLength(FLiftedNames, LN + 1);
    FLiftedNames[LN] := FRoutine.Locals[I].Name;
  end;
end;

function TRoutineLowerer.LookupVarType(const AName: string): string;
var
  I: Integer;
begin
  for I := 0 to Length(FRoutine.Locals) - 1 do
    if SameText(FRoutine.Locals[I].Name, AName) then
      Exit(FRoutine.Locals[I].TypeText);
  for I := 0 to Length(FRoutine.Params) - 1 do
    if SameText(FRoutine.Params[I].Name, AName) then
      Exit(FRoutine.Params[I].TypeText);
  Result := '';
end;

function TRoutineLowerer.AllocForEndField(const AVarName: string; ALine, ACol: Integer): string;
var
  LType: string;
  LN: Integer;
begin
  LType := LookupVarType(AVarName);
  if LType = '' then
  begin
    FDiags.AddError(FFileName, ALine, ACol, 'CORO012',
      Format('Cannot resolve loop variable "%s" type for for-loop lowering.', [AVarName]));
    LType := 'Integer';
  end;
  LN := Length(FForEnds);
  SetLength(FForEnds, LN + 1);
  Result := Format('_ForEnd_%d', [LN]);
  FForEnds[LN].FieldName := Result;
  FForEnds[LN].TypeText := LType;
end;

procedure TRoutineLowerer.PushLoop(ABreakBlock, AContinueBlock: Integer);
var
  LN: Integer;
begin
  LN := Length(FLoopStack);
  SetLength(FLoopStack, LN + 1);
  FLoopStack[LN].BreakBlock := ABreakBlock;
  FLoopStack[LN].ContinueBlock := AContinueBlock;
  FLoopStack[LN].CleanupDepthAtEntry := Length(FActiveCleanups);
end;

procedure TRoutineLowerer.PopLoop;
begin
  if Length(FLoopStack) > 0 then
    SetLength(FLoopStack, Length(FLoopStack) - 1);
end;

procedure TRoutineLowerer.PushActiveCleanup(ACleanupIdx: Integer);
var
  LN: Integer;
begin
  LN := Length(FActiveCleanups);
  SetLength(FActiveCleanups, LN + 1);
  FActiveCleanups[LN] := ACleanupIdx;
end;

procedure TRoutineLowerer.PopActiveCleanup;
begin
  if Length(FActiveCleanups) > 0 then
    SetLength(FActiveCleanups, Length(FActiveCleanups) - 1);
end;

procedure TRoutineLowerer.EmitUnwindCleanups(ABlockId, AFromDepth: Integer);
var
  I: Integer;
begin
  for I := Length(FActiveCleanups) - 1 downto AFromDepth do
    AppendLine(ABlockId,
      Format('          RunCleanup_%s_%d(LFrame);',
        [MakeSafeIdent(FRoutine.Name), FActiveCleanups[I]]),
      0, 0, False);
end;

function TRoutineLowerer.NewBlock: Integer;
begin
  Result := Length(FBlocks);
  SetLength(FBlocks, Result + 1);
  FBlocks[Result].Id := Result;
  FBlocks[Result].Lines := nil;
  FBlocks[Result].Terminated := False;
end;

procedure TRoutineLowerer.AppendLine(ABlockId: Integer; const AText: string;
  ASrcLine, ASrcCol: Integer; AHasSrc: Boolean);
var
  LN: Integer;
begin
  LN := Length(FBlocks[ABlockId].Lines);
  SetLength(FBlocks[ABlockId].Lines, LN + 1);
  FBlocks[ABlockId].Lines[LN].Text := AText;
  FBlocks[ABlockId].Lines[LN].SrcLine := ASrcLine;
  FBlocks[ABlockId].Lines[LN].SrcCol := ASrcCol;
  FBlocks[ABlockId].Lines[LN].StateId := ABlockId;
  FBlocks[ABlockId].Lines[LN].HasSrc := AHasSrc;
end;

procedure TRoutineLowerer.EmitInlineStmt(ABlockId: Integer; AStmt: TCoroStmt;
  const AIndent: string);
var
  I, J: Integer;
  LText: string;
begin
  if AStmt = nil then
    Exit;
  case AStmt.Kind of
    skEmpty: ;
    skAssign:
      begin
        LText := AIndent + RenderExpr(AStmt.Target, 'LFrame^.', FLiftedNames) +
          ' ' + AStmt.AssignOp + ' ' +
          RenderExpr(AStmt.Expr, 'LFrame^.', FLiftedNames) + ';';
        AppendLine(ABlockId, LText, AStmt.Line, AStmt.Col, True);
      end;
    skSimple:
      begin
        LText := AIndent + RenderExpr(AStmt.Expr, 'LFrame^.', FLiftedNames) + ';';
        AppendLine(ABlockId, LText, AStmt.Line, AStmt.Col, True);
      end;
    skRaise:
      begin
        if AStmt.Expr <> nil then
          LText := AIndent + 'raise ' + RenderExpr(AStmt.Expr, 'LFrame^.', FLiftedNames) + ';'
        else
          LText := AIndent + 'raise;';
        AppendLine(ABlockId, LText, AStmt.Line, AStmt.Col, True);
      end;
    skBlock:
      begin
        AppendLine(ABlockId, AIndent + 'begin', AStmt.Line, AStmt.Col, False);
        for I := 0 to Length(AStmt.Stmts) - 1 do
          EmitInlineStmt(ABlockId, AStmt.Stmts[I], AIndent + '  ');
        AppendLine(ABlockId, AIndent + 'end;', 0, 0, False);
      end;
    skIf:
      begin
        LText := AIndent + 'if ' + RenderExpr(AStmt.Expr, 'LFrame^.', FLiftedNames) + ' then';
        AppendLine(ABlockId, LText, AStmt.Line, AStmt.Col, True);
        AppendLine(ABlockId, AIndent + 'begin', 0, 0, False);
        EmitInlineStmt(ABlockId, AStmt.Body, AIndent + '  ');
        AppendLine(ABlockId, AIndent + 'end', 0, 0, False);
        if AStmt.ElseBody <> nil then
        begin
          AppendLine(ABlockId, AIndent + 'else', 0, 0, False);
          AppendLine(ABlockId, AIndent + 'begin', 0, 0, False);
          EmitInlineStmt(ABlockId, AStmt.ElseBody, AIndent + '  ');
          AppendLine(ABlockId, AIndent + 'end;', 0, 0, False);
        end
        else
          AppendLine(ABlockId, AIndent + ';', 0, 0, False);
      end;
    skWhile:
      begin
        LText := AIndent + 'while ' + RenderExpr(AStmt.Expr, 'LFrame^.', FLiftedNames) + ' do';
        AppendLine(ABlockId, LText, AStmt.Line, AStmt.Col, True);
        AppendLine(ABlockId, AIndent + 'begin', 0, 0, False);
        EmitInlineStmt(ABlockId, AStmt.Body, AIndent + '  ');
        AppendLine(ABlockId, AIndent + 'end;', 0, 0, False);
      end;
    skFor:
      begin
        if AStmt.ForDown then
          LText := 'downto'
        else
          LText := 'to';
        AppendLine(ABlockId,
          AIndent + 'for LFrame^.' + AStmt.ForVar + ' := ' +
            RenderExpr(AStmt.ForStart, 'LFrame^.', FLiftedNames) + ' ' + LText + ' ' +
            RenderExpr(AStmt.ForEnd, 'LFrame^.', FLiftedNames) + ' do',
          AStmt.Line, AStmt.Col, True);
        AppendLine(ABlockId, AIndent + 'begin', 0, 0, False);
        EmitInlineStmt(ABlockId, AStmt.Body, AIndent + '  ');
        AppendLine(ABlockId, AIndent + 'end;', 0, 0, False);
      end;
    skRepeat:
      begin
        AppendLine(ABlockId, AIndent + 'repeat', AStmt.Line, AStmt.Col, True);
        for I := 0 to Length(AStmt.Stmts) - 1 do
          EmitInlineStmt(ABlockId, AStmt.Stmts[I], AIndent + '  ');
        AppendLine(ABlockId,
          AIndent + 'until ' + RenderExpr(AStmt.Expr, 'LFrame^.', FLiftedNames) + ';',
          AStmt.Line, AStmt.Col, False);
      end;
    skCase:
      begin
        AppendLine(ABlockId,
          AIndent + 'case ' + RenderExpr(AStmt.Expr, 'LFrame^.', FLiftedNames) + ' of',
          AStmt.Line, AStmt.Col, True);
        for I := 0 to Length(AStmt.CaseArms) - 1 do
        begin
          LText := '';
          for J := 0 to Length(AStmt.CaseArms[I].Labels) - 1 do
          begin
            if J > 0 then
              LText := LText + ', ';
            LText := LText + RenderExpr(AStmt.CaseArms[I].Labels[J], 'LFrame^.', FLiftedNames);
          end;
          AppendLine(ABlockId, AIndent + '  ' + LText + ':', 0, 0, False);
          AppendLine(ABlockId, AIndent + '  begin', 0, 0, False);
          EmitInlineStmt(ABlockId, AStmt.CaseArms[I].Body, AIndent + '    ');
          AppendLine(ABlockId, AIndent + '  end;', 0, 0, False);
        end;
        if AStmt.ElseBody <> nil then
        begin
          AppendLine(ABlockId, AIndent + 'else', 0, 0, False);
          EmitInlineStmt(ABlockId, AStmt.ElseBody, AIndent + '  ');
        end;
        AppendLine(ABlockId, AIndent + 'end;', 0, 0, False);
      end;
    skTryFinally:
      begin
        AppendLine(ABlockId, AIndent + 'try', AStmt.Line, AStmt.Col, True);
        for I := 0 to Length(AStmt.Stmts) - 1 do
          EmitInlineStmt(ABlockId, AStmt.Stmts[I], AIndent + '  ');
        AppendLine(ABlockId, AIndent + 'finally', 0, 0, False);
        for I := 0 to Length(AStmt.CleanupStmts) - 1 do
          EmitInlineStmt(ABlockId, AStmt.CleanupStmts[I], AIndent + '  ');
        AppendLine(ABlockId, AIndent + 'end;', 0, 0, False);
      end;
    skTryExcept:
      begin
        AppendLine(ABlockId, AIndent + 'try', AStmt.Line, AStmt.Col, True);
        for I := 0 to Length(AStmt.Stmts) - 1 do
          EmitInlineStmt(ABlockId, AStmt.Stmts[I], AIndent + '  ');
        AppendLine(ABlockId, AIndent + 'except', 0, 0, False);
        for I := 0 to Length(AStmt.CleanupStmts) - 1 do
          EmitInlineStmt(ABlockId, AStmt.CleanupStmts[I], AIndent + '  ');
        AppendLine(ABlockId, AIndent + 'end;', 0, 0, False);
      end;
  end;
end;

procedure TRoutineLowerer.LowerStmtList(const AList: TCoroStmtArray;
  var ACurBlock: Integer; AExitBlock: Integer);
var
  I, LNext: Integer;
begin
  for I := 0 to Length(AList) - 1 do
  begin
    if FBlocks[ACurBlock].Terminated then
    begin
      LNext := NewBlock;
      ACurBlock := LNext;
    end;
    LowerStmt(AList[I], ACurBlock, AExitBlock);
  end;
end;

procedure TRoutineLowerer.LowerStmt(AStmt: TCoroStmt; var ACurBlock: Integer;
  AExitBlock: Integer);
var
  LResumeBlock, LCondBlock, LBodyBlock, LAfterBlock, LStepBlock: Integer;
  LThenBlock, LElseBlock, LJoinBlock: Integer;
  LCleanupIdx, LTryBodyBlock, I, J: Integer;
  LArmBlocks: array of Integer;
  LFutText, LEndField, LVarExpr, LLabelList: string;
  LLoop: TLoopCtx;
begin
  if (AStmt = nil) or (AStmt.Kind = skEmpty) then
    Exit;

  if not StmtNeedsLowering(AStmt, Length(FLoopStack) > 0) then
  begin
    EmitInlineStmt(ACurBlock, AStmt, '          ');
    Exit;
  end;

  case AStmt.Kind of
    skBlock:
      LowerStmtList(AStmt.Stmts, ACurBlock, AExitBlock);

    skSimple:
      if IsAwaitExpr(AStmt.Expr) then
      begin
        LResumeBlock := NewBlock;
        LFutText := RenderExpr(AStmt.Expr.Args[0], 'LFrame^.', FLiftedNames);
        AppendLine(ACurBlock,
          Format('          if not %s.BeginWait(ACtx^.Handle, LToken) then', [FSchedExpr]),
          AStmt.Line, AStmt.Col, True);
        AppendLine(ACurBlock, '            Exit(crFailed);', 0, 0, False);
        AppendLine(ACurBlock,
          Format('          LFrame^.ActiveFuture := %s;', [LFutText]),
          AStmt.Line, AStmt.Col, False);
        AppendLine(ACurBlock,
          Format('          LFrame^.State := %d;', [LResumeBlock]),
          AStmt.Line, AStmt.Col, False);
        AppendLine(ACurBlock,
          Format('          LFrame^.ActiveSubId := LFrame^.ActiveFuture.Subscribe(%s, LToken);', [FSchedExpr]),
          AStmt.Line, AStmt.Col, False);
        AppendLine(ACurBlock, '          Exit(crSuspended);', 0, 0, False);
        FBlocks[ACurBlock].Terminated := True;

        AppendLine(LResumeBlock,
          Format('          ClearActiveSub_%s(LFrame);', [MakeSafeIdent(FRoutine.Name)]),
          AStmt.Line, AStmt.Col, False);
        ACurBlock := LResumeBlock;
      end
      else if IsBreakStmt(AStmt) then
      begin
        LLoop := FLoopStack[High(FLoopStack)];
        EmitUnwindCleanups(ACurBlock, LLoop.CleanupDepthAtEntry);
        AppendLine(ACurBlock,
          Format('          LFrame^.State := %d;', [LLoop.BreakBlock]),
          AStmt.Line, AStmt.Col, True);
        FBlocks[ACurBlock].Terminated := True;
      end
      else if IsContinueStmt(AStmt) then
      begin
        LLoop := FLoopStack[High(FLoopStack)];
        EmitUnwindCleanups(ACurBlock, LLoop.CleanupDepthAtEntry);
        AppendLine(ACurBlock,
          Format('          LFrame^.State := %d;', [LLoop.ContinueBlock]),
          AStmt.Line, AStmt.Col, True);
        FBlocks[ACurBlock].Terminated := True;
      end
      else if IsExitStmt(AStmt) then
      begin
        EmitUnwindCleanups(ACurBlock, 0);
        AppendLine(ACurBlock, '          LFrame^.State := -1;', AStmt.Line, AStmt.Col, True);
        AppendLine(ACurBlock, '          Exit(crCompleted);', 0, 0, False);
        FBlocks[ACurBlock].Terminated := True;
      end;

    skIf:
      begin
        LThenBlock := NewBlock;
        LJoinBlock := NewBlock;
        if AStmt.ElseBody <> nil then
          LElseBlock := NewBlock
        else
          LElseBlock := LJoinBlock;

        AppendLine(ACurBlock,
          Format('          if %s then', [RenderExpr(AStmt.Expr, 'LFrame^.', FLiftedNames)]),
          AStmt.Line, AStmt.Col, True);
        AppendLine(ACurBlock,
          Format('            LFrame^.State := %d', [LThenBlock]), 0, 0, False);
        AppendLine(ACurBlock, '          else', 0, 0, False);
        AppendLine(ACurBlock,
          Format('            LFrame^.State := %d;', [LElseBlock]), 0, 0, False);
        FBlocks[ACurBlock].Terminated := True;

        ACurBlock := LThenBlock;
        LowerStmt(AStmt.Body, ACurBlock, LJoinBlock);
        if not FBlocks[ACurBlock].Terminated then
        begin
          AppendLine(ACurBlock, Format('          LFrame^.State := %d;', [LJoinBlock]), 0, 0, False);
          FBlocks[ACurBlock].Terminated := True;
        end;

        if AStmt.ElseBody <> nil then
        begin
          ACurBlock := LElseBlock;
          LowerStmt(AStmt.ElseBody, ACurBlock, LJoinBlock);
          if not FBlocks[ACurBlock].Terminated then
          begin
            AppendLine(ACurBlock, Format('          LFrame^.State := %d;', [LJoinBlock]), 0, 0, False);
            FBlocks[ACurBlock].Terminated := True;
          end;
        end;

        ACurBlock := LJoinBlock;
      end;

    skCase:
      begin
        SetLength(LArmBlocks, Length(AStmt.CaseArms));
        for I := 0 to Length(AStmt.CaseArms) - 1 do
          LArmBlocks[I] := NewBlock;
        LJoinBlock := NewBlock;
        if AStmt.ElseBody <> nil then
          LElseBlock := NewBlock
        else
          LElseBlock := LJoinBlock;

        AppendLine(ACurBlock,
          Format('          case %s of', [RenderExpr(AStmt.Expr, 'LFrame^.', FLiftedNames)]),
          AStmt.Line, AStmt.Col, True);
        for I := 0 to Length(AStmt.CaseArms) - 1 do
        begin
          LLabelList := '';
          for J := 0 to Length(AStmt.CaseArms[I].Labels) - 1 do
          begin
            if J > 0 then
              LLabelList := LLabelList + ', ';
            LLabelList := LLabelList +
              RenderExpr(AStmt.CaseArms[I].Labels[J], 'LFrame^.', FLiftedNames);
          end;
          AppendLine(ACurBlock,
            Format('            %s: LFrame^.State := %d;', [LLabelList, LArmBlocks[I]]),
            0, 0, False);
        end;
        AppendLine(ACurBlock, '          else', 0, 0, False);
        AppendLine(ACurBlock,
          Format('            LFrame^.State := %d;', [LElseBlock]), 0, 0, False);
        AppendLine(ACurBlock, '          end;', 0, 0, False);
        FBlocks[ACurBlock].Terminated := True;

        for I := 0 to Length(AStmt.CaseArms) - 1 do
        begin
          ACurBlock := LArmBlocks[I];
          LowerStmt(AStmt.CaseArms[I].Body, ACurBlock, LJoinBlock);
          if not FBlocks[ACurBlock].Terminated then
          begin
            AppendLine(ACurBlock, Format('          LFrame^.State := %d;', [LJoinBlock]), 0, 0, False);
            FBlocks[ACurBlock].Terminated := True;
          end;
        end;

        if AStmt.ElseBody <> nil then
        begin
          ACurBlock := LElseBlock;
          LowerStmt(AStmt.ElseBody, ACurBlock, LJoinBlock);
          if not FBlocks[ACurBlock].Terminated then
          begin
            AppendLine(ACurBlock, Format('          LFrame^.State := %d;', [LJoinBlock]), 0, 0, False);
            FBlocks[ACurBlock].Terminated := True;
          end;
        end;

        ACurBlock := LJoinBlock;
      end;

    skWhile:
      begin
        LCondBlock := NewBlock;
        LBodyBlock := NewBlock;
        LAfterBlock := NewBlock;

        AppendLine(ACurBlock, Format('          LFrame^.State := %d;', [LCondBlock]), 0, 0, False);
        FBlocks[ACurBlock].Terminated := True;

        AppendLine(LCondBlock,
          Format('          if %s then', [RenderExpr(AStmt.Expr, 'LFrame^.', FLiftedNames)]),
          AStmt.Line, AStmt.Col, True);
        AppendLine(LCondBlock,
          Format('            LFrame^.State := %d', [LBodyBlock]), 0, 0, False);
        AppendLine(LCondBlock, '          else', 0, 0, False);
        AppendLine(LCondBlock,
          Format('            LFrame^.State := %d;', [LAfterBlock]), 0, 0, False);
        FBlocks[LCondBlock].Terminated := True;

        PushLoop(LAfterBlock, LCondBlock);
        try
          ACurBlock := LBodyBlock;
          LowerStmt(AStmt.Body, ACurBlock, LCondBlock);
          if not FBlocks[ACurBlock].Terminated then
          begin
            AppendLine(ACurBlock, Format('          LFrame^.State := %d;', [LCondBlock]), 0, 0, False);
            FBlocks[ACurBlock].Terminated := True;
          end;
        finally
          PopLoop;
        end;

        ACurBlock := LAfterBlock;
      end;

    skFor:
      begin
        LEndField := AllocForEndField(AStmt.ForVar, AStmt.Line, AStmt.Col);
        LVarExpr := 'LFrame^.' + AStmt.ForVar;
        LBodyBlock := NewBlock;
        LStepBlock := NewBlock;
        LAfterBlock := NewBlock;

        AppendLine(ACurBlock,
          Format('          %s := %s;', [LVarExpr, RenderExpr(AStmt.ForStart, 'LFrame^.', FLiftedNames)]),
          AStmt.Line, AStmt.Col, True);
        AppendLine(ACurBlock,
          Format('          LFrame^.%s := %s;', [LEndField, RenderExpr(AStmt.ForEnd, 'LFrame^.', FLiftedNames)]),
          AStmt.Line, AStmt.Col, False);
        if AStmt.ForDown then
          AppendLine(ACurBlock, Format('          if %s >= LFrame^.%s then', [LVarExpr, LEndField]), 0, 0, False)
        else
          AppendLine(ACurBlock, Format('          if %s <= LFrame^.%s then', [LVarExpr, LEndField]), 0, 0, False);
        AppendLine(ACurBlock, Format('            LFrame^.State := %d', [LBodyBlock]), 0, 0, False);
        AppendLine(ACurBlock, '          else', 0, 0, False);
        AppendLine(ACurBlock, Format('            LFrame^.State := %d;', [LAfterBlock]), 0, 0, False);
        FBlocks[ACurBlock].Terminated := True;

        // Overflow-safe ordinal step: check bound strictly before Inc/Dec.
        if AStmt.ForDown then
        begin
          AppendLine(LStepBlock, Format('          if %s > LFrame^.%s then', [LVarExpr, LEndField]), 0, 0, False);
          AppendLine(LStepBlock, '          begin', 0, 0, False);
          AppendLine(LStepBlock, Format('            Dec(%s);', [LVarExpr]), 0, 0, False);
        end
        else
        begin
          AppendLine(LStepBlock, Format('          if %s < LFrame^.%s then', [LVarExpr, LEndField]), 0, 0, False);
          AppendLine(LStepBlock, '          begin', 0, 0, False);
          AppendLine(LStepBlock, Format('            Inc(%s);', [LVarExpr]), 0, 0, False);
        end;
        AppendLine(LStepBlock, Format('            LFrame^.State := %d;', [LBodyBlock]), 0, 0, False);
        AppendLine(LStepBlock, '          end', 0, 0, False);
        AppendLine(LStepBlock, '          else', 0, 0, False);
        AppendLine(LStepBlock, Format('            LFrame^.State := %d;', [LAfterBlock]), 0, 0, False);
        FBlocks[LStepBlock].Terminated := True;

        PushLoop(LAfterBlock, LStepBlock);
        try
          ACurBlock := LBodyBlock;
          LowerStmt(AStmt.Body, ACurBlock, LStepBlock);
          if not FBlocks[ACurBlock].Terminated then
          begin
            AppendLine(ACurBlock, Format('          LFrame^.State := %d;', [LStepBlock]), 0, 0, False);
            FBlocks[ACurBlock].Terminated := True;
          end;
        finally
          PopLoop;
        end;

        ACurBlock := LAfterBlock;
      end;

    skRepeat:
      begin
        LBodyBlock := NewBlock;
        LCondBlock := NewBlock;
        LAfterBlock := NewBlock;

        AppendLine(ACurBlock, Format('          LFrame^.State := %d;', [LBodyBlock]), 0, 0, False);
        FBlocks[ACurBlock].Terminated := True;

        AppendLine(LCondBlock,
          Format('          if %s then', [RenderExpr(AStmt.Expr, 'LFrame^.', FLiftedNames)]),
          AStmt.Line, AStmt.Col, True);
        AppendLine(LCondBlock,
          Format('            LFrame^.State := %d', [LAfterBlock]), 0, 0, False);
        AppendLine(LCondBlock, '          else', 0, 0, False);
        AppendLine(LCondBlock,
          Format('            LFrame^.State := %d;', [LBodyBlock]), 0, 0, False);
        FBlocks[LCondBlock].Terminated := True;

        PushLoop(LAfterBlock, LCondBlock);
        try
          ACurBlock := LBodyBlock;
          LowerStmtList(AStmt.Stmts, ACurBlock, LCondBlock);
          if not FBlocks[ACurBlock].Terminated then
          begin
            AppendLine(ACurBlock, Format('          LFrame^.State := %d;', [LCondBlock]), 0, 0, False);
            FBlocks[ACurBlock].Terminated := True;
          end;
        finally
          PopLoop;
        end;

        ACurBlock := LAfterBlock;
      end;

    skTryFinally:
      begin
        LCleanupIdx := Length(FCleanups);
        SetLength(FCleanups, LCleanupIdx + 1);
        FCleanups[LCleanupIdx].Index := LCleanupIdx;
        FCleanups[LCleanupIdx].SrcLine := AStmt.Line;
        FCleanups[LCleanupIdx].SrcCol := AStmt.Col;
        FCleanups[LCleanupIdx].Stmts := AStmt.CleanupStmts;

        // Reset CleanupDone so try..finally inside a loop runs cleanly on every iteration.
        AppendLine(ACurBlock,
          Format('          LFrame^.CleanupDone[%d] := False;', [LCleanupIdx]),
          AStmt.Line, AStmt.Col, False);
        AppendLine(ACurBlock,
          Format('          LFrame^.CleanupActive[%d] := True;', [LCleanupIdx]),
          AStmt.Line, AStmt.Col, True);
        LTryBodyBlock := NewBlock;
        LAfterBlock := NewBlock;
        AppendLine(ACurBlock,
          Format('          LFrame^.State := %d;', [LTryBodyBlock]), 0, 0, False);
        FBlocks[ACurBlock].Terminated := True;

        PushActiveCleanup(LCleanupIdx);
        try
          ACurBlock := LTryBodyBlock;
          LowerStmtList(AStmt.Stmts, ACurBlock, LAfterBlock);
          if not FBlocks[ACurBlock].Terminated then
          begin
            AppendLine(ACurBlock,
              Format('          LFrame^.State := %d;', [LAfterBlock]), 0, 0, False);
            FBlocks[ACurBlock].Terminated := True;
          end;
        finally
          PopActiveCleanup;
        end;

        AppendLine(LAfterBlock,
          Format('          RunCleanup_%s_%d(LFrame);', [MakeSafeIdent(FRoutine.Name), LCleanupIdx]),
          AStmt.Line, AStmt.Col, False);
        ACurBlock := LAfterBlock;
      end;
  end;
  if AExitBlock >= 0 then
    ;
end;

procedure TRoutineLowerer.EmitInterfaceDecls(AWriter: TCoroWriter);
var
  LName, LParamsSig: string;
  I: Integer;
begin
  LName := MakeSafeIdent(FRoutine.Name);
  LParamsSig := '';
  for I := 0 to Length(FRoutine.Params) - 1 do
  begin
    if I > 0 then
      LParamsSig := LParamsSig + '; ';
    if FRoutine.Params[I].Modifier <> '' then
      LParamsSig := LParamsSig + FRoutine.Params[I].Modifier + ' ';
    LParamsSig := LParamsSig + FRoutine.Params[I].Name + ': ' + FRoutine.Params[I].TypeText;
  end;
  if LParamsSig <> '' then
    LParamsSig := LParamsSig + '; ';
  AWriter.AddRaw('type');
  AWriter.AddRaw(Format('  P%sFrame = ^T%sFrame;', [LName, LName]));
  AWriter.AddRaw(Format('  T%sFrame = record', [LName]));
  AWriter.AddRaw('    State: Integer;');
  for I := 0 to Length(FRoutine.Params) - 1 do
    AWriter.AddRaw(Format('    %s: %s;', [FRoutine.Params[I].Name, FRoutine.Params[I].TypeText]));
  for I := 0 to Length(FRoutine.Locals) - 1 do
    AWriter.AddRaw(Format('    %s: %s;', [FRoutine.Locals[I].Name, FRoutine.Locals[I].TypeText]));
  for I := 0 to Length(FForEnds) - 1 do
    AWriter.AddRaw(Format('    %s: %s;', [FForEnds[I].FieldName, FForEnds[I].TypeText]));
  AWriter.AddRaw('    ActiveFuture: TCoroFuture;');
  AWriter.AddRaw('    ActiveSubId: TCoroSubId;');
  if Length(FCleanups) > 0 then
  begin
    AWriter.AddRaw(Format('    CleanupActive: array[0..%d] of Boolean;', [Length(FCleanups) - 1]));
    AWriter.AddRaw(Format('    CleanupDone: array[0..%d] of Boolean;', [Length(FCleanups) - 1]));
  end;
  AWriter.AddRaw('    FinalizeCount: PInteger;');
  AWriter.AddRaw('  end;');
  AWriter.AddRaw('');
  AWriter.AddRaw(Format('function Spawn%s(%sAFinalizeCount: PInteger = nil): TCoroHandle;',
    [LName, LParamsSig]));
end;

procedure EmitCleanupBlockInline(AWriter: TCoroWriter; const AStmt: TCoroStmt;
  const AIndent: string; const ALiftedNames: array of string; AStateId: Integer);
var
  I: Integer;
begin
  if AStmt = nil then
    Exit;
  case AStmt.Kind of
    skEmpty: ;
    skAssign:
      AWriter.AddMapped(AIndent + RenderExpr(AStmt.Target, 'AFrame^.', ALiftedNames) +
        ' ' + AStmt.AssignOp + ' ' +
        RenderExpr(AStmt.Expr, 'AFrame^.', ALiftedNames) + ';',
        AStmt.Line, AStmt.Col, AStateId);
    skSimple:
      AWriter.AddMapped(AIndent + RenderExpr(AStmt.Expr, 'AFrame^.', ALiftedNames) + ';',
        AStmt.Line, AStmt.Col, AStateId);
    skRaise:
      if AStmt.Expr <> nil then
        AWriter.AddMapped(AIndent + 'raise ' + RenderExpr(AStmt.Expr, 'AFrame^.', ALiftedNames) + ';',
          AStmt.Line, AStmt.Col, AStateId)
      else
        AWriter.AddMapped(AIndent + 'raise;', AStmt.Line, AStmt.Col, AStateId);
    skBlock:
      begin
        AWriter.AddRaw(AIndent + 'begin');
        for I := 0 to Length(AStmt.Stmts) - 1 do
          EmitCleanupBlockInline(AWriter, AStmt.Stmts[I], AIndent + '  ', ALiftedNames, AStateId);
        AWriter.AddRaw(AIndent + 'end;');
      end;
    skIf:
      begin
        AWriter.AddMapped(AIndent + 'if ' + RenderExpr(AStmt.Expr, 'AFrame^.', ALiftedNames) + ' then',
          AStmt.Line, AStmt.Col, AStateId);
        AWriter.AddRaw(AIndent + 'begin');
        EmitCleanupBlockInline(AWriter, AStmt.Body, AIndent + '  ', ALiftedNames, AStateId);
        if AStmt.ElseBody <> nil then
        begin
          AWriter.AddRaw(AIndent + 'end');
          AWriter.AddRaw(AIndent + 'else');
          AWriter.AddRaw(AIndent + 'begin');
          EmitCleanupBlockInline(AWriter, AStmt.ElseBody, AIndent + '  ', ALiftedNames, AStateId);
        end;
        AWriter.AddRaw(AIndent + 'end;');
      end;
  end;
end;

procedure TRoutineLowerer.EmitBody(AWriter: TCoroWriter);
var
  LName, LParamsSig: string;
  I, J: Integer;
begin
  LName := MakeSafeIdent(FRoutine.Name);
  LParamsSig := '';
  for I := 0 to Length(FRoutine.Params) - 1 do
  begin
    if I > 0 then
      LParamsSig := LParamsSig + '; ';
    if FRoutine.Params[I].Modifier <> '' then
      LParamsSig := LParamsSig + FRoutine.Params[I].Modifier + ' ';
    LParamsSig := LParamsSig + FRoutine.Params[I].Name + ': ' + FRoutine.Params[I].TypeText;
  end;
  if LParamsSig <> '' then
    LParamsSig := LParamsSig + '; ';

  AWriter.AddRaw(Format('procedure ClearActiveSub_%s(AFrame: P%sFrame);', [LName, LName]));
  AWriter.AddRaw('begin');
  AWriter.AddRaw('  if (AFrame^.ActiveFuture <> nil) and (AFrame^.ActiveSubId <> CORO_INVALID_SUB_ID) then');
  AWriter.AddRaw('    AFrame^.ActiveFuture.Unsubscribe(AFrame^.ActiveSubId);');
  AWriter.AddRaw('  AFrame^.ActiveSubId := CORO_INVALID_SUB_ID;');
  AWriter.AddRaw('  AFrame^.ActiveFuture := nil;');
  AWriter.AddRaw('end;');
  AWriter.AddRaw('');

  for I := 0 to Length(FCleanups) - 1 do
  begin
    AWriter.AddRaw(Format('procedure RunCleanup_%s_%d(AFrame: P%sFrame);', [LName, I, LName]));
    AWriter.AddRaw('begin');
    AWriter.AddRaw(Format('  if AFrame^.CleanupActive[%d] and (not AFrame^.CleanupDone[%d]) then', [I, I]));
    AWriter.AddRaw('  begin');
    AWriter.AddRaw(Format('    AFrame^.CleanupDone[%d] := True;', [I]));
    AWriter.AddRaw(Format('    AFrame^.CleanupActive[%d] := False;', [I]));
    for J := 0 to Length(FCleanups[I].Stmts) - 1 do
      EmitCleanupBlockInline(AWriter, FCleanups[I].Stmts[J], '    ', FLiftedNames, -1);
    AWriter.AddRaw('  end;');
    AWriter.AddRaw('end;');
    AWriter.AddRaw('');
  end;

  AWriter.AddRaw(Format('procedure RunAllCleanups_%s(AFrame: P%sFrame);', [LName, LName]));
  AWriter.AddRaw('begin');
  // Execute active finally handlers strictly in reverse (LIFO) order.
  for I := Length(FCleanups) - 1 downto 0 do
    AWriter.AddRaw(Format('  RunCleanup_%s_%d(AFrame);', [LName, I]));
  AWriter.AddRaw('end;');
  AWriter.AddRaw('');

  AWriter.AddRaw(Format('procedure Finalize_%s(AFrame: Pointer);', [LName]));
  AWriter.AddRaw(Format('var LFrame: P%sFrame;', [LName]));
  AWriter.AddRaw('begin');
  AWriter.AddRaw(Format('  LFrame := P%sFrame(AFrame);', [LName]));
  AWriter.AddRaw(Format('  ClearActiveSub_%s(LFrame);', [LName]));
  AWriter.AddRaw(Format('  RunAllCleanups_%s(LFrame);', [LName]));
  AWriter.AddRaw('  if LFrame^.FinalizeCount <> nil then');
  AWriter.AddRaw('    Inc(LFrame^.FinalizeCount^);');
  AWriter.AddRaw('  Dispose(LFrame);');
  AWriter.AddRaw('end;');
  AWriter.AddRaw('');

  AWriter.AddRaw(Format('function Resume_%s(AFrame: Pointer; ACtx: PCoroContext): TCoroStep;', [LName]));
  AWriter.AddRaw('var');
  AWriter.AddRaw(Format('  LFrame: P%sFrame;', [LName]));
  AWriter.AddRaw('  LToken: TCoroWaitToken;');
  AWriter.AddRaw('begin');
  AWriter.AddRaw(Format('  LFrame := P%sFrame(AFrame);', [LName]));
  AWriter.AddRaw('  if ACtx^.CancelRequested then');
  AWriter.AddRaw('  begin');
  AWriter.AddRaw(Format('    ClearActiveSub_%s(LFrame);', [LName]));
  AWriter.AddRaw(Format('    RunAllCleanups_%s(LFrame);', [LName]));
  AWriter.AddRaw('    Exit(crCancelled);');
  AWriter.AddRaw('  end;');
  AWriter.AddRaw('  while True do');
  AWriter.AddRaw('  begin');
  AWriter.AddRaw('    case LFrame^.State of');

  for I := 0 to Length(FBlocks) - 1 do
  begin
    AWriter.AddRaw(Format('      %d:', [FBlocks[I].Id]));
    AWriter.AddRaw('        begin');
    for J := 0 to Length(FBlocks[I].Lines) - 1 do
    begin
      if FBlocks[I].Lines[J].HasSrc then
        AWriter.AddMapped(FBlocks[I].Lines[J].Text,
          FBlocks[I].Lines[J].SrcLine,
          FBlocks[I].Lines[J].SrcCol,
          FBlocks[I].Id)
      else
        AWriter.AddRaw(FBlocks[I].Lines[J].Text);
    end;
    AWriter.AddRaw('        end;');
  end;

  AWriter.AddRaw('    else');
  AWriter.AddRaw('      Exit(crCompleted);');
  AWriter.AddRaw('    end;');
  AWriter.AddRaw('  end;');
  AWriter.AddRaw('end;');
  AWriter.AddRaw('');

  AWriter.AddRaw(Format('function Spawn%s(%sAFinalizeCount: PInteger): TCoroHandle;',
    [LName, LParamsSig]));
  AWriter.AddRaw('var');
  AWriter.AddRaw(Format('  LFrame: P%sFrame;', [LName]));
  AWriter.AddRaw('begin');
  AWriter.AddRaw('  New(LFrame);');
  AWriter.AddRaw('  FillChar(LFrame^, SizeOf(LFrame^), 0);');
  AWriter.AddRaw('  LFrame^.State := 0;');
  for I := 0 to Length(FRoutine.Params) - 1 do
    AWriter.AddRaw(Format('  LFrame^.%s := %s;', [FRoutine.Params[I].Name, FRoutine.Params[I].Name]));
  AWriter.AddRaw('  LFrame^.ActiveSubId := CORO_INVALID_SUB_ID;');
  AWriter.AddRaw('  LFrame^.FinalizeCount := AFinalizeCount;');
  AWriter.AddRaw(Format('  Result := %s.Spawn(LFrame, @Resume_%s, @Finalize_%s);',
    [FSchedExpr, LName, LName]));
  AWriter.AddRaw('end;');
end;

function TRoutineLowerer.LowerAndEmit(AWriter: TCoroWriter; const AFileName: string;
  ADiags: TCoroDiagList): Boolean;
var
  LCurBlock: Integer;
begin
  FFileName := AFileName;
  FDiags := ADiags;
  BuildLiftedNames(ADiags, AFileName);
  if ADiags.ErrorCount > 0 then
    Exit(False);
  FBlocks := nil;
  FCleanups := nil;
  FForEnds := nil;
  FLoopStack := nil;
  FActiveCleanups := nil;
  LCurBlock := NewBlock;
  LowerStmt(FRoutine.Body, LCurBlock, -1);
  if ADiags.ErrorCount > 0 then
    Exit(False);
  if not FBlocks[LCurBlock].Terminated then
  begin
    AppendLine(LCurBlock, '          LFrame^.State := -1;', 0, 0, False);
    AppendLine(LCurBlock, '          Exit(crCompleted);', 0, 0, False);
    FBlocks[LCurBlock].Terminated := True;
  end;
  EmitBody(AWriter);
  Result := True;
end;

function EmitCoroUnit(AUnit: TCoroParsedUnit; const AOptions: TCoroEmitOptions;
  ADiags: TCoroDiagList): Boolean;
const
  REQUIRED_UNITS: array[0..4] of string = (
    'MWQ.Coroutine.Types',
    'MWQ.Coroutine.Core',
    'MWQ.Coroutine.Event',
    'MWQ.Coroutine.Future',
    'MWQ.Coroutine.Scheduler'
  );
var
  LWriter: TCoroWriter;
  LLowerers: array of TRoutineLowerer;
  LBodyWriters: array of TCoroWriter;
  I, J, LLineIdx, LMaxLine, LBaseLine, LArrow, LLocalLine: Integer;
  LReplaced: Boolean;
  LAddedUses, LOutUnitName, LUnitLine, LMapEntry: string;
begin
  Result := False;
  LWriter := TCoroWriter.Create(AOptions.InputFile, AOptions.EmitLineDirective);
  SetLength(LLowerers, Length(AUnit.Routines));
  SetLength(LBodyWriters, Length(AUnit.Routines));
  try
    for I := 0 to Length(AUnit.Routines) - 1 do
    begin
      LLowerers[I] := TRoutineLowerer.Create(AUnit.Routines[I]);
      LBodyWriters[I] := TCoroWriter.Create(AOptions.InputFile, AOptions.EmitLineDirective);
      if not LLowerers[I].LowerAndEmit(LBodyWriters[I], AOptions.InputFile, ADiags) then
        Exit;
    end;

    LAddedUses := '';
    for I := 0 to High(REQUIRED_UNITS) do
      if not HasUnitInUses(AUnit.IntfUsesList, REQUIRED_UNITS[I]) then
      begin
        if LAddedUses <> '' then
          LAddedUses := LAddedUses + ', ';
        LAddedUses := LAddedUses + REQUIRED_UNITS[I];
      end;

    LWriter.AddRaw(CORO_GENERATED_BANNER);
    LWriter.AddRaw('// Source: ' + ExtractFileName(AOptions.InputFile));
    if AOptions.OptsLine <> '' then
      LWriter.AddRaw(AOptions.OptsLine)
    else
      LWriter.AddRaw(CORO_OPTS_PREFIX + 'defines= emit-line=0');
    LOutUnitName := ChangeFileExt(ExtractFileName(AOptions.OutputFile), '');
    LMaxLine := AUnit.SourceLines.Count;
    LLineIdx := 1;
    while LLineIdx <= LMaxLine do
    begin
      // Match unit declaration name to the output filename when generating a separate .pas file.
      if (LLineIdx = 1) and (Pos('unit ', LowerCase(Trim(AUnit.SourceLines[0]))) = 1) and
         (LOutUnitName <> '') then
      begin
        LUnitLine := 'unit ' + LOutUnitName + ';';
        LWriter.AddRaw(LUnitLine);
        Inc(LLineIdx);
        Continue;
      end;

      // Inject missing core coroutine units into the interface uses clause.
      if (LLineIdx = AUnit.IntfUsesEndLine) and (LAddedUses <> '') then
      begin
        LWriter.AddRaw(AUnit.SourceLines[LLineIdx - 1]);
        // Append before the terminating semicolon on the uses end line.
        LWriter.Lines[LWriter.Lines.Count - 1] :=
          StringReplace(LWriter.Lines[LWriter.Lines.Count - 1], ';', ', ' + LAddedUses + ';', []);
        Inc(LLineIdx);
        Continue;
      end;

      LReplaced := False;
      for I := 0 to Length(AUnit.Routines) - 1 do
      begin
        if (AUnit.Routines[I].IntfMarkerLine > 0) and
           (LLineIdx = AUnit.Routines[I].IntfMarkerLine) then
        begin
          LLowerers[I].EmitInterfaceDecls(LWriter);
          LLineIdx := AUnit.Routines[I].IntfEndLine + 1;
          LReplaced := True;
          Break;
        end;
        if LLineIdx = AUnit.Routines[I].ImplStartLine then
        begin
          LBaseLine := LWriter.Lines.Count;
          for J := 0 to LBodyWriters[I].Lines.Count - 1 do
            LWriter.AddRaw(LBodyWriters[I].Lines[J]);
          for J := 0 to LBodyWriters[I].MapLines.Count - 1 do
          begin
            LMapEntry := LBodyWriters[I].MapLines[J];
            LArrow := Pos(' -> ', LMapEntry);
            if LArrow > 1 then
            begin
              LLocalLine := StrToIntDef(Copy(LMapEntry, 1, LArrow - 1), 0);
              if LLocalLine > 0 then
                LMapEntry := IntToStr(LBaseLine + LLocalLine) +
                  Copy(LMapEntry, LArrow, Length(LMapEntry) - LArrow + 1);
            end;
            LWriter.MapLines.Add(LMapEntry);
          end;
          LLineIdx := AUnit.Routines[I].ImplEndLine + 1;
          LReplaced := True;
          Break;
        end;
      end;
      if not LReplaced then
      begin
        LWriter.AddRaw(AUnit.SourceLines[LLineIdx - 1]);
        Inc(LLineIdx);
      end;
    end;

    WriteUtf8BomCrlf(AOptions.OutputFile, LWriter.Lines.Text);
    if AOptions.MapFile <> '' then
    begin
      LWriter.MapLines.Insert(0, '# MWQ.Coroutine SourceMap (out_line -> src_file:line:col state=N)');
      WriteUtf8BomCrlf(AOptions.MapFile, LWriter.MapLines.Text);
    end;
    Result := True;
  finally
    for I := 0 to Length(LBodyWriters) - 1 do
      LBodyWriters[I].Free;
    for I := 0 to Length(LLowerers) - 1 do
      LLowerers[I].Free;
    LWriter.Free;
  end;
end;

end.
