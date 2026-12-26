unit MWQ.Coroutine.Clock;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

uses
  MWQ.Coroutine.Types;

type
  /// <summary>Provides timestamps in a single time domain for scheduler timers.</summary>
  TCoroClock = class
  public
    /// <summary>Returns the time domain represented by this clock.</summary>
    function GetDomain: TCoroTimeDomain; virtual; abstract;
    /// <summary>Returns the current timestamp in milliseconds for this domain.</summary>
    function NowMs: Int64; virtual; abstract;
    /// <summary>Time domain of timestamps returned by NowMs.</summary>
    property Domain: TCoroTimeDomain read GetDomain;
  end;

  /// <summary>Monotonic real-time clock backed by the RTL tick counter.</summary>
  TCoroMonotonicClock = class(TCoroClock)
  public
    /// <summary>Returns tdRealTime.</summary>
    function GetDomain: TCoroTimeDomain; override;
    /// <summary>Returns a monotonic millisecond timestamp.</summary>
    function NowMs: Int64; override;
  end;

  /// <summary>Controllable clock used for deterministic tests and historical replay.</summary>
  TCoroSimulatedClock = class(TCoroClock)
  private
    FCurrentMs: Int64;
  public
    /// <summary>Creates a simulated clock initialized to the specified timestamp.</summary>
    /// <param name="AInitialMs">Starting timestamp in milliseconds.</param>
    constructor Create(AInitialMs: Int64 = 0);
    /// <summary>Returns tdSimulated.</summary>
    function GetDomain: TCoroTimeDomain; override;
    /// <summary>Returns the current simulated timestamp in milliseconds.</summary>
    function NowMs: Int64; override;
    /// <summary>Sets the simulated clock to an explicit timestamp.</summary>
    /// <param name="ATimeMs">New timestamp in milliseconds.</param>
    procedure SetTimeMs(ATimeMs: Int64);
    /// <summary>Advances the simulated clock forward by a non-negative offset.</summary>
    /// <param name="ADeltaMs">Milliseconds to add. Must be zero or positive.</param>
    procedure AdvanceBy(ADeltaMs: Int64);
  end;

implementation

uses
  SysUtils,
  Classes;

{ TCoroMonotonicClock }

function TCoroMonotonicClock.GetDomain: TCoroTimeDomain;
begin
  Result := tdRealTime;
end;

function TCoroMonotonicClock.NowMs: Int64;
begin
  {$IFDEF FPC}
  Result := Int64(SysUtils.GetTickCount64 and UInt64(High(Int64)));
  {$ELSE}
  Result := Int64(TThread.GetTickCount64 and UInt64(High(Int64)));
  {$ENDIF}
end;

{ TCoroSimulatedClock }

constructor TCoroSimulatedClock.Create(AInitialMs: Int64);
begin
  inherited Create;
  FCurrentMs := AInitialMs;
end;

function TCoroSimulatedClock.GetDomain: TCoroTimeDomain;
begin
  Result := tdSimulated;
end;

function TCoroSimulatedClock.NowMs: Int64;
begin
  Result := FCurrentMs;
end;

procedure TCoroSimulatedClock.SetTimeMs(ATimeMs: Int64);
begin
  FCurrentMs := ATimeMs;
end;

procedure TCoroSimulatedClock.AdvanceBy(ADeltaMs: Int64);
begin
  if ADeltaMs < 0 then
    raise EArgumentOutOfRangeException.Create('Clock advance delta must not be negative.');
  Inc(FCurrentMs, ADeltaMs);
end;

end.
