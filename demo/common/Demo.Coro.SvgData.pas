unit Demo.Coro.SvgData;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

/// <summary>Generates a deterministic benchmark SVG document depicting metric bars.</summary>
/// <param name="ABarCount">Number of rect bars included in the SVG.</param>
/// <returns>UTF-8 SVG XML markup.</returns>
function GenerateBenchmarkSvg(ABarCount: Integer = 12): string;

/// <summary>Counts rect elements in an SVG string to verify round-trip fidelity.</summary>
function CountSvgRects(const ASvgXml: string): Integer;

implementation

uses
  SysUtils;

function GenerateBenchmarkSvg(ABarCount: Integer): string;
const
  PALETTE: array[0..3] of string = ('#2563EB', '#10B981', '#F59E0B', '#EF4444');
var
  I, LX, LH, LY: Integer;
  LBuilder: string;
begin
  if ABarCount < 4 then
    ABarCount := 4;
  LBuilder := '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 360 180" width="360" height="180">'#10 +
    '  <rect x="0" y="0" width="360" height="180" rx="8" fill="#F8FAFC" stroke="#CBD5E1"/>'#10;
  for I := 0 to ABarCount - 1 do
  begin
    LX := 18 + (I * 28);
    LH := 30 + ((I * 29) mod 110);
    LY := 155 - LH;
    LBuilder := LBuilder + Format(
      '  <rect x="%d" y="%d" width="20" height="%d" rx="3" fill="%s"/>'#10,
      [LX, LY, LH, PALETTE[I mod 4]]);
  end;
  LBuilder := LBuilder +
    '  <line x1="12" y1="156" x2="348" y2="156" stroke="#64748B" stroke-width="1"/>'#10 +
    '</svg>'#10;
  Result := LBuilder;
end;

function CountSvgRects(const ASvgXml: string): Integer;
var
  LPos, LFound: Integer;
begin
  Result := 0;
  LPos := 1;
  while True do
  begin
    LFound := Pos('<rect ', Copy(ASvgXml, LPos, Length(ASvgXml) - LPos + 1));
    if LFound = 0 then
      Break;
    Inc(Result);
    Inc(LPos, LFound + 5);
  end;
end;

end.
