program ProbePassrc;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

uses
  SysUtils,
  Classes,
  PScanner,
  PasTree,
  PParser;

type
  TSimpleEngine = class(TPasTreeContainer)
  public
    function CreateElement(AClass: TPTreeElement; const AName: String;
      AParent: TPasElement; AVisibility: TPasMemberVisibility;
      const ASourceFilename: String; ASourceLinenumber: Integer): TPasElement; override;
    function FindElement(const AName: String): TPasElement; override;
  end;

  TCommentCatcher = class
  public
    Scanner: TPascalScanner;
    Count: Integer;
    procedure OnComment(Sender: TObject; AComment: String);
  end;

function TSimpleEngine.CreateElement(AClass: TPTreeElement; const AName: String;
  AParent: TPasElement; AVisibility: TPasMemberVisibility;
  const ASourceFilename: String; ASourceLinenumber: Integer): TPasElement;
begin
  Result := AClass.Create(AName, AParent);
  Result.Visibility := AVisibility;
  Result.SourceFilename := ASourceFilename;
  Result.SourceLinenumber := ASourceLinenumber;
end;

function TSimpleEngine.FindElement(const AName: String): TPasElement;
begin
  Result := nil;
end;

procedure TCommentCatcher.OnComment(Sender: TObject; AComment: String);
begin
  if Pos('@coroutine', LowerCase(AComment)) > 0 then
  begin
    Inc(Count);
    WriteLn('COMMENT @coroutine at line=', Scanner.CurRow, ' col=', Scanner.CurColumn,
      ' text="', Trim(AComment), '"');
  end;
end;

procedure DumpImpl(AEl: TPasImplElement; AIndent: Integer);
var
  LPad: string;
  LBlock: TPasImplBlock;
  LIf: TPasImplIfElse;
  LTry: TPasImplTry;
  I: Integer;
begin
  if AEl = nil then
    Exit;
  LPad := StringOfChar(' ', AIndent);
  WriteLn(LPad, AEl.ClassName, ' line=', AEl.SourceLinenumber,
    ' end=', AEl.SourceEndLinenumber);
  if AEl is TPasImplIfElse then
  begin
    LIf := TPasImplIfElse(AEl);
    if LIf.IfBranch <> nil then
      DumpImpl(LIf.IfBranch, AIndent + 2);
    if LIf.ElseBranch <> nil then
      DumpImpl(LIf.ElseBranch, AIndent + 2);
  end
  else if AEl is TPasImplTry then
  begin
    LTry := TPasImplTry(AEl);
    for I := 0 to LTry.Elements.Count - 1 do
      if TObject(LTry.Elements[I]) is TPasImplElement then
        DumpImpl(TPasImplElement(LTry.Elements[I]), AIndent + 2);
    if LTry.FinallyExcept <> nil then
      DumpImpl(LTry.FinallyExcept, AIndent + 2);
  end
  else if AEl is TPasImplBlock then
  begin
    LBlock := TPasImplBlock(AEl);
    for I := 0 to LBlock.Elements.Count - 1 do
      if TObject(LBlock.Elements[I]) is TPasImplElement then
        DumpImpl(TPasImplElement(LBlock.Elements[I]), AIndent + 2);
  end;
end;

var
  LFile: string;
  LEngine: TSimpleEngine;
  LResolver: TFileResolver;
  LScanner: TPascalScanner;
  LParser: TPasParser;
  LCatcher: TCommentCatcher;
  LModule: TPasModule;
  LProc: TPasProcedure;
  I: Integer;
begin
  if ParamCount < 1 then
  begin
    WriteLn('Usage: ProbePassrc <file.coro.pas> [DEFINE]');
    Halt(2);
  end;
  LFile := ParamStr(1);
  LEngine := TSimpleEngine.Create;
  LResolver := TFileResolver.Create;
  LScanner := TPascalScanner.Create(LResolver);
  LCatcher := TCommentCatcher.Create;
  LModule := nil;
  try
    LCatcher.Scanner := LScanner;
    LScanner.OnComment := LCatcher.OnComment;
    if ParamCount >= 2 then
      LScanner.AddDefine(ParamStr(2));
    LParser := TPasParser.Create(LScanner, LResolver, LEngine);
    try
      LParser.Options := LParser.Options;
      LScanner.OpenFile(LFile);
      LParser.ParseMain(LModule);
      WriteLn('MODULE ', LModule.Name, ' ok; coroutine comments=', LCatcher.Count);
      if (LModule.ImplementationSection <> nil) then
      begin
        for I := 0 to LModule.ImplementationSection.Functions.Count - 1 do
        begin
          LProc := TPasProcedure(LModule.ImplementationSection.Functions[I]);
          WriteLn('PROC ', LProc.Name, ' line=', LProc.SourceLinenumber,
            ' end=', LProc.SourceEndLinenumber);
          if (LProc.Body <> nil) and (LProc.Body.Body <> nil) then
            DumpImpl(LProc.Body.Body, 2);
        end;
      end;
    finally
      LParser.Free;
    end;
  finally
    if LModule <> nil then
      LModule.Release;
    LCatcher.Free;
    LScanner.Free;
    LResolver.Free;
    LEngine.Free;
  end;
end.
