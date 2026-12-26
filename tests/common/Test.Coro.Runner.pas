unit Test.Coro.Runner;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

type
  /// <summary>Runs one test on the calling thread.</summary>
  TTestProc = procedure;

/// <summary>Runs a named test and records its outcome without stopping the suite.</summary>
/// <param name="AName">Case name shown in the console.</param>
/// <param name="ATest">Procedure that exercises the case.</param>
procedure RunTest(const AName: string; ATest: TTestProc);

/// <summary>Fails the current test when the condition is false.</summary>
/// <param name="ACondition">Condition that must hold.</param>
/// <param name="AMessage">Diagnostic shown on failure.</param>
/// <param name="AFailureCode">Optional nonzero process exit code for this assertion.</param>
procedure Check(ACondition: Boolean; const AMessage: string; AFailureCode: Integer = 1);

/// <summary>Reports case totals and sets a nonzero process exit code for a failed or empty suite.</summary>
procedure FinishTests;

implementation

uses
  SysUtils;

type
  ETestFailure = class(Exception)
    Code: Integer;
  end;

var
  TestCount, FailureCount, FailureCode: Integer;

procedure Check(ACondition: Boolean; const AMessage: string; AFailureCode: Integer);
var
  LFailure: ETestFailure;
begin
  if ACondition then
    Exit;
  LFailure := ETestFailure.Create(AMessage);
  LFailure.Code := AFailureCode;
  raise LFailure;
end;

procedure RunTest(const AName: string; ATest: TTestProc);
begin
  Inc(TestCount);
  WriteLn('[RUN] ', AName);
  try
    ATest();
    WriteLn('[PASS] ', AName);
  except
    on E: Exception do
    begin
      Inc(FailureCount);
      if (FailureCode = 0) and (E is ETestFailure) then
        FailureCode := ETestFailure(E).Code;
      WriteLn('[FAIL] ', AName, ' - ', E.ClassName, ': ', E.Message);
    end;
  end;
end;

procedure FinishTests;
begin
  WriteLn('Tests: ', TestCount, ', passed: ', TestCount - FailureCount, ', failed: ', FailureCount);
  if (TestCount = 0) or (FailureCount > 0) then
  begin
    if FailureCode = 0 then
      FailureCode := 1;
    ExitCode := FailureCode;
  end;
end;

end.
