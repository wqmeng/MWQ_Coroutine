unit Demo.Coro.ChartData;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  Demo.Coro.Types;

type
  /// <summary>Device-independent rectangle geometry for a chart bar.</summary>
  TDemoChartRect = record
    Left: Single;
    Top: Single;
    Width: Single;
    Height: Single;
  end;

  /// <summary>Computed row geometry for comparing Traditional vs Coroutine bars.</summary>
  TDemoChartRow = record
    Scenario: TDemoScenarioId;
    LabelRect: TDemoChartRect;
    TraditionalBar: TDemoChartRect;
    CoroutineBar: TDemoChartRect;
    TraditionalMs: Double;
    CoroutineMs: Double;
    Speedup: Double;
    Valid: Boolean;
  end;
  TDemoChartRowArray = array of TDemoChartRow;

/// <summary>Computes normalized grouped bar-chart layout for any canvas size (VCL/FMX/LCL).</summary>
/// <param name="APairs">Scenario result pairs to plot.</param>
/// <param name="AWidth">Canvas width in pixels.</param>
/// <param name="AHeight">Canvas height in pixels.</param>
/// <param name="ARows">Receives computed bar rectangles.</param>
/// <param name="AMaxMs">Receives the horizontal axis maximum scale in milliseconds.</param>
procedure BuildChartLayout(const APairs: TDemoScenarioPairArray;
  AWidth, AHeight: Single; out ARows: TDemoChartRowArray; out AMaxMs: Double);

implementation

procedure BuildChartLayout(const APairs: TDemoScenarioPairArray;
  AWidth, AHeight: Single; out ARows: TDemoChartRowArray; out AMaxMs: Double);
var
  I, LCount: Integer;
  LLabelW, LPlotLeft, LPlotW, LTopMargin, LRowH, LBarH: Single;
  LY, LVal: Double;
begin
  LCount := Length(APairs);
  SetLength(ARows, LCount);
  AMaxMs := 1.0;
  for I := 0 to LCount - 1 do
  begin
    if APairs[I].Traditional.ElapsedMs > AMaxMs then
      AMaxMs := APairs[I].Traditional.ElapsedMs;
    if APairs[I].Coroutine.ElapsedMs > AMaxMs then
      AMaxMs := APairs[I].Coroutine.ElapsedMs;
  end;
  AMaxMs := AMaxMs * 1.15;
  if LCount = 0 then
    Exit;

  LLabelW := 215.0;
  if LLabelW > AWidth * 0.42 then
    LLabelW := AWidth * 0.42;
  LPlotLeft := LLabelW + 10.0;
  LPlotW := AWidth - LPlotLeft - 145.0;
  if LPlotW < 40.0 then
    LPlotW := 40.0;

  LTopMargin := 30.0;
  LRowH := (AHeight - LTopMargin - 12.0) / LCount;
  if LRowH < 18.0 then
    LRowH := 18.0;
  LBarH := (LRowH - 6.0) * 0.5;
  if LBarH < 4.0 then
    LBarH := 4.0;

  for I := 0 to LCount - 1 do
  begin
    LY := LTopMargin + I * LRowH;
    ARows[I].Scenario := APairs[I].Scenario;
    ARows[I].LabelRect.Left := 8.0;
    ARows[I].LabelRect.Top := LY;
    ARows[I].LabelRect.Width := LLabelW - 8.0;
    ARows[I].LabelRect.Height := LRowH;

    ARows[I].TraditionalMs := APairs[I].Traditional.ElapsedMs;
    ARows[I].CoroutineMs := APairs[I].Coroutine.ElapsedMs;
    ARows[I].Speedup := ComputeSpeedup(APairs[I]);
    ARows[I].Valid := APairs[I].HasBoth;

    LVal := (ARows[I].TraditionalMs / AMaxMs) * LPlotW;
    if (ARows[I].TraditionalMs > 0) and (LVal < 2.0) then
      LVal := 2.0;
    ARows[I].TraditionalBar.Left := LPlotLeft;
    ARows[I].TraditionalBar.Top := LY + 2.0;
    ARows[I].TraditionalBar.Width := LVal;
    ARows[I].TraditionalBar.Height := LBarH;

    LVal := (ARows[I].CoroutineMs / AMaxMs) * LPlotW;
    if (ARows[I].CoroutineMs > 0) and (LVal < 2.0) then
      LVal := 2.0;
    ARows[I].CoroutineBar.Left := LPlotLeft;
    ARows[I].CoroutineBar.Top := LY + 3.0 + LBarH;
    ARows[I].CoroutineBar.Width := LVal;
    ARows[I].CoroutineBar.Height := LBarH;
  end;
end;

end.
