unit Test.Coro.Core;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

/// <summary>Registers and executes all M1 core type and frame lifecycle tests.</summary>
procedure RunCoreTests;

implementation

uses
  SysUtils,
  Variants,
  MWQ.Coroutine.Types,
  MWQ.Coroutine.Core,
  Test.Coro.Runner;

type
  ICountedResource = interface
    ['{D1D554B8-7CE4-4B73-B0F5-156A902F5C7C}']
    function GetId: Integer;
  end;

  TCountedResource = class(TInterfacedObject, ICountedResource)
  private
    FId: Integer;
    FCounter: PInteger;
    function GetId: Integer;
  public
    constructor Create(AId: Integer; ACounter: PInteger);
    destructor Destroy; override;
  end;

  PManagedTestFrame = ^TManagedTestFrame;
  TManagedTestFrame = record
    Text: string;
    Numbers: array of Integer;
    Tag: Variant;
    Resource: ICountedResource;
    StepCount: Integer;
  end;

var
  GFinalizeCalls: Integer;
  GReleaseCalls: Integer;
  GLastReleased: Pointer;

{ TCountedResource }

constructor TCountedResource.Create(AId: Integer; ACounter: PInteger);
begin
  inherited Create;
  FId := AId;
  FCounter := ACounter;
end;

destructor TCountedResource.Destroy;
begin
  if FCounter <> nil then
    Inc(FCounter^);
  inherited Destroy;
end;

function TCountedResource.GetId: Integer;
begin
  Result := FId;
end;

procedure CountingFinalizer(AFrame: Pointer);
var
  LFrame: PManagedTestFrame;
begin
  Inc(GFinalizeCalls);
  if AFrame <> nil then
  begin
    LFrame := PManagedTestFrame(AFrame);
    Dispose(LFrame);
  end;
end;

procedure CountingPayloadRelease(APayload: Pointer);
begin
  Inc(GReleaseCalls);
  GLastReleased := APayload;
end;

procedure Core_IsCurrentWait_ValidatesTokenAndZeroGeneration;
var
  LNow, LOld: TCoroWaitToken;
begin
  LNow.Handle.Index := 3;
  LNow.Handle.Generation := 7;
  LNow.WaitSequence := 2;

  LOld := LNow;
  LOld.WaitSequence := 1;

  Check(IsCurrentWait(LNow, LNow, True), 'Matching waiting token must be accepted', 11);
  Check(not IsCurrentWait(LNow, LOld, True), 'Stale WaitSequence must be rejected', 12);
  Check(not IsCurrentWait(LNow, LNow, False), 'Non-waiting frame must reject wake token', 13);

  LOld := LNow;
  LOld.Handle.Generation := 6;
  Check(not IsCurrentWait(LNow, LOld, True), 'Stale Generation must be rejected', 14);

  LNow.Handle.Generation := 0;
  LOld := LNow;
  Check(not IsCurrentWait(LNow, LOld, True), 'Zero Generation on both sides must be rejected', 15);
end;

procedure Core_HandleHelpers_EnforceZeroSentinel;
var
  LZero, LA, LB: TCoroHandle;
begin
  LZero := CORO_INVALID_HANDLE;
  LA.Index := 0;
  LA.Generation := 1;
  LB.Index := 0;
  LB.Generation := 1;

  Check(not IsHandleValid(LZero), 'Zero handle must be invalid');
  Check(not HandlesEqual(LZero, LZero), 'Two zero handles must not match');
  Check(IsHandleValid(LA), 'Handle with generation 1 must be valid');
  Check(HandlesEqual(LA, LB), 'Identical nonzero handles must match');

  LB.Generation := 2;
  Check(not HandlesEqual(LA, LB), 'Handles with different generations must not match');
end;

procedure Core_FinalizeFrameOnce_ReleasesOnlyOnce;
var
  LFrame: PManagedTestFrame;
  LRaw: Pointer;
  LFin: TCoroFinalize;
  LDestroyCount: Integer;
begin
  GFinalizeCalls := 0;
  LDestroyCount := 0;

  New(LFrame);
  LFrame^.Text := 'frame-once';
  LFrame^.Resource := TCountedResource.Create(1, @LDestroyCount);
  LRaw := LFrame;
  LFin := CountingFinalizer;

  FinalizeFrameOnce(LRaw, LFin);
  Check(LRaw = nil, 'Frame pointer must be cleared after finalization');
  Check(not Assigned(LFin), 'Finalizer pointer must be cleared after finalization');
  Check(GFinalizeCalls = 1, 'Finalizer must run exactly once');
  Check(LDestroyCount = 1, 'Managed interface inside frame must be released once');

  FinalizeFrameOnce(LRaw, LFin);
  Check(GFinalizeCalls = 1, 'Second finalization call must be a no-op');
end;

procedure Core_ReleasePayloadOnce_ReleasesOnlyOnce;
var
  LMarker: Integer;
  LPayload: Pointer;
  LRelease: TCoroPayloadRelease;
begin
  GReleaseCalls := 0;
  GLastReleased := nil;
  LMarker := 42;
  LPayload := @LMarker;
  LRelease := CountingPayloadRelease;

  ReleasePayloadOnce(LPayload, LRelease);
  Check(LPayload = nil, 'Payload pointer must be cleared');
  Check(not Assigned(LRelease), 'Release callback must be cleared');
  Check(GReleaseCalls = 1, 'Release callback must run once');
  Check(GLastReleased = @LMarker, 'Release callback must receive original pointer');

  ReleasePayloadOnce(LPayload, LRelease);
  Check(GReleaseCalls = 1, 'Repeated release must be a no-op');
end;

procedure Finalize_ReusedFrame_ReleasesManagedFields;
const
  ITERATIONS = 1000;
var
  I: Integer;
  LDestroyCount: Integer;
  LFrame: PManagedTestFrame;
begin
  LDestroyCount := 0;
  GetMem(LFrame, SizeOf(TManagedTestFrame));
  try
    for I := 1 to ITERATIONS do
    begin
      Initialize(LFrame^);
      try
        LFrame^.StepCount := I;
        LFrame^.Text := 'coro-iteration-' + IntToStr(I);
        SetLength(LFrame^.Numbers, 4);
        LFrame^.Numbers[0] := I;
        LFrame^.Numbers[3] := I * 2;
        LFrame^.Tag := 'tag-' + IntToStr(I);
        LFrame^.Resource := TCountedResource.Create(I, @LDestroyCount);
      finally
        Finalize(LFrame^);
      end;
    end;
  finally
    FreeMem(LFrame);
  end;

  Check(LDestroyCount = ITERATIONS,
    Format('Expected %d destructor calls, got %d', [ITERATIONS, LDestroyCount]));
end;

procedure Core_CaptureErrorSnapshot_DetachesExceptionInfo;
var
  LSnap: TCoroErrorSnapshot;
begin
  try
    raise EInvalidOp.Create('Simulated resume failure');
  except
    on E: Exception do
      LSnap := CaptureErrorSnapshot(E, 501, 'line 42');
  end;

  Check(LSnap.Code = 501, 'Snapshot code mismatch');
  Check(LSnap.ErrorType = 'EInvalidOp', 'Snapshot error type mismatch');
  Check(LSnap.Message = 'Simulated resume failure', 'Snapshot message mismatch');
  Check(LSnap.StackTrace = 'line 42', 'Snapshot stack trace mismatch');

  ClearErrorSnapshot(LSnap);
  Check(LSnap.Code = 0, 'Cleared code must be 0');
  Check(LSnap.ErrorType = '', 'Cleared error type must be empty');
  Check(LSnap.Message = '', 'Cleared message must be empty');
  Check(LSnap.StackTrace = '', 'Cleared stack trace must be empty');
end;

procedure RunCoreTests;
begin
  RunTest('Core_IsCurrentWait_ValidatesTokenAndZeroGeneration', Core_IsCurrentWait_ValidatesTokenAndZeroGeneration);
  RunTest('Core_HandleHelpers_EnforceZeroSentinel', Core_HandleHelpers_EnforceZeroSentinel);
  RunTest('Core_FinalizeFrameOnce_ReleasesOnlyOnce', Core_FinalizeFrameOnce_ReleasesOnlyOnce);
  RunTest('Core_ReleasePayloadOnce_ReleasesOnlyOnce', Core_ReleasePayloadOnce_ReleasesOnlyOnce);
  RunTest('Finalize_ReusedFrame_ReleasesManagedFields', Finalize_ReusedFrame_ReleasesManagedFields);
  RunTest('Core_CaptureErrorSnapshot_DetachesExceptionInfo', Core_CaptureErrorSnapshot_DetachesExceptionInfo);
end;

end.
