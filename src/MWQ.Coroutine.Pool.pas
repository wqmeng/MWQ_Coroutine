unit MWQ.Coroutine.Pool;

{$IFDEF FPC}
  {$mode delphi}{$H+}
{$ENDIF}

interface

type
  /// <summary>Pre-allocated slab pool for fixed-size coroutine frames and nodes.</summary>
  /// <remarks>
  /// Blocks returned by Acquire remain at stable addresses for the lifetime of the pool,
  /// even when additional slabs are appended. Owner-thread only.
  /// </remarks>
  TCoroBlockPool = class
  private
    type
      PFreeNode = ^TFreeNode;
      TFreeNode = record
        Next: PFreeNode;
      end;
      TSlab = record
        Memory: Pointer;
        ByteSize: NativeUInt;
      end;
      TSlabArray = array of TSlab;
  private
    FBlockSize: NativeUInt;
    FSlabBlocks: Integer;
    FGrowable: Boolean;
    FSlabs: TSlabArray;
    FFreeHead: PFreeNode;
    FCapacity: Integer;
    FInUseCount: Integer;
    FPeakInUseCount: Integer;
    class function AlignBlockSize(ABlockSize: NativeUInt): NativeUInt;
    procedure AllocateSlab(ABlockCount: Integer);
    function GetFreeCount: Integer;
    function GetSlabCount: Integer;
  public
    /// <summary>Creates a fixed-block slab pool and pre-allocates the initial slab.</summary>
    /// <param name="ABlockSize">Requested payload bytes per block (aligned up to pointer size).</param>
    /// <param name="AInitialBlocks">Blocks allocated immediately in the first slab.</param>
    /// <param name="AGrowable">When True, appends a new slab if exhausted; otherwise returns nil.</param>
    /// <param name="AGrowthBlocks">Blocks per appended slab (defaults to AInitialBlocks when 0).</param>
    constructor Create(ABlockSize: NativeUInt; AInitialBlocks: Integer;
      AGrowable: Boolean = True; AGrowthBlocks: Integer = 0);
    /// <summary>Releases all slab backing memory.</summary>
    /// <remarks>Callers must finalize any managed fields inside live blocks before destroying the pool.</remarks>
    destructor Destroy; override;
    /// <summary>Acquires one zeroed-free-node block in O(1) without heap allocation in steady state.</summary>
    /// <returns>Stable block pointer, or nil when exhausted on a non-growing pool.</returns>
    function Acquire: Pointer;
    /// <summary>Returns a block to the pool free-list in O(1).</summary>
    /// <param name="ABlock">Block previously returned by Acquire on this pool; nil is ignored.</param>
    procedure Release(ABlock: Pointer);
    /// <summary>Ensures at least AMinBlocks total capacity by pre-allocating a single slab if needed.</summary>
    /// <param name="AMinBlocks">Minimum total number of blocks desired.</param>
    procedure Reserve(AMinBlocks: Integer);
    /// <summary>Aligned byte size of each block.</summary>
    property BlockSize: NativeUInt read FBlockSize;
    /// <summary>Total number of blocks allocated across all slabs.</summary>
    property Capacity: Integer read FCapacity;
    /// <summary>Number of blocks currently acquired by callers.</summary>
    property InUseCount: Integer read FInUseCount;
    /// <summary>Number of blocks currently available in the free-list.</summary>
    property FreeCount: Integer read GetFreeCount;
    /// <summary>High-water mark of concurrently acquired blocks.</summary>
    property PeakInUseCount: Integer read FPeakInUseCount;
    /// <summary>Number of contiguous slab allocations owned by this pool.</summary>
    property SlabCount: Integer read GetSlabCount;
  end;

implementation

uses
  SysUtils;

{ TCoroBlockPool }

class function TCoroBlockPool.AlignBlockSize(ABlockSize: NativeUInt): NativeUInt;
const
  ALIGN_MASK = SizeOf(Pointer) - 1;
begin
  if ABlockSize < SizeOf(PFreeNode) then
    Result := SizeOf(PFreeNode)
  else
    Result := (ABlockSize + ALIGN_MASK) and (not NativeUInt(ALIGN_MASK));
end;

constructor TCoroBlockPool.Create(ABlockSize: NativeUInt; AInitialBlocks: Integer;
  AGrowable: Boolean; AGrowthBlocks: Integer);
begin
  inherited Create;
  if AInitialBlocks <= 0 then
    raise EArgumentOutOfRangeException.Create('Initial pool block count must be positive.');
  FBlockSize := AlignBlockSize(ABlockSize);
  FGrowable := AGrowable;
  if AGrowthBlocks > 0 then
    FSlabBlocks := AGrowthBlocks
  else
    FSlabBlocks := AInitialBlocks;
  FFreeHead := nil;
  FCapacity := 0;
  FInUseCount := 0;
  FPeakInUseCount := 0;
  AllocateSlab(AInitialBlocks);
end;

destructor TCoroBlockPool.Destroy;
var
  I: Integer;
begin
  for I := 0 to Length(FSlabs) - 1 do
    FreeMem(FSlabs[I].Memory);
  FSlabs := nil;
  FFreeHead := nil;
  inherited Destroy;
end;

procedure TCoroBlockPool.AllocateSlab(ABlockCount: Integer);
var
  LSlabIndex, I: Integer;
  LBytes: NativeUInt;
  LBase: PByte;
  LNode: PFreeNode;
begin
  LBytes := FBlockSize * NativeUInt(ABlockCount);
  GetMem(LBase, LBytes);
  LSlabIndex := Length(FSlabs);
  SetLength(FSlabs, LSlabIndex + 1);
  FSlabs[LSlabIndex].Memory := LBase;
  FSlabs[LSlabIndex].ByteSize := LBytes;

  // Link in reverse so Acquire hands out blocks sequentially from the start of the slab.
  for I := ABlockCount - 1 downto 0 do
  begin
    LNode := PFreeNode(LBase + NativeUInt(I) * FBlockSize);
    LNode^.Next := FFreeHead;
    FFreeHead := LNode;
  end;
  Inc(FCapacity, ABlockCount);
end;

function TCoroBlockPool.Acquire: Pointer;
var
  LNode: PFreeNode;
begin
  if FFreeHead = nil then
  begin
    if not FGrowable then
      Exit(nil);
    AllocateSlab(FSlabBlocks);
  end;

  LNode := FFreeHead;
  FFreeHead := LNode^.Next;
  LNode^.Next := nil;
  Inc(FInUseCount);
  if FInUseCount > FPeakInUseCount then
    FPeakInUseCount := FInUseCount;
  Result := LNode;
end;

procedure TCoroBlockPool.Release(ABlock: Pointer);
var
  LNode: PFreeNode;
begin
  if ABlock = nil then
    Exit;
  LNode := PFreeNode(ABlock);
  LNode^.Next := FFreeHead;
  FFreeHead := LNode;
  Dec(FInUseCount);
end;

procedure TCoroBlockPool.Reserve(AMinBlocks: Integer);
begin
  if AMinBlocks > FCapacity then
    AllocateSlab(AMinBlocks - FCapacity);
end;

function TCoroBlockPool.GetFreeCount: Integer;
begin
  Result := FCapacity - FInUseCount;
end;

function TCoroBlockPool.GetSlabCount: Integer;
begin
  Result := Length(FSlabs);
end;

end.
