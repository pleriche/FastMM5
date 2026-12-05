{Regression test for the size classes in FastMM_GetMemoryManagerState after the minimum alignment is raised (issue #113,
 item 13).

 FastMM_EnterMinimumAddressAlignment leaves the small block types that are not a multiple of the new alignment out of
 the table that converts an allocation request size to a small block type, so new requests of such a type get a block
 of the next larger type.  FastMM_GetMemoryManagerState used that same table to find the type of existing blocks and
 spans, so blocks that were allocated before the alignment was raised were counted under the next larger type.  It now
 gets the type of a block from the block walk (SmallBlockTypeIndex).

 The test allocates blocks of the 48 byte small block type, which 64 byte alignment leaves out, raises the minimum
 alignment to 64 bytes, and checks that FastMM_GetMemoryManagerState still counts those blocks, and their spans, under
 the 48 byte type.

 No parameters.}

program FastMM5Test_StateSizeClasses;

{$APPTYPE CONSOLE}

uses
  FastMM5,
  {$if CompilerVersion >= 23}System.SysUtils{$else}SysUtils{$ifend},
  FastMM_TestUtils in 'FastMM_TestUtils.pas';

const
  CSmallBlockHeaderSize = 2;
  {The block size of the small block type, which 64 byte alignment leaves out, and the request size that gets it.}
  CBlockSize = 48;
  CRequestSize = CBlockSize - CSmallBlockHeaderSize;
  {The block size that a request of CRequestSize gets with 64 byte alignment.}
  CAlignedBlockSize = 64;
  CBlockCount = 1000;

type
  TSizeClassState = record
    AllocatedBlockCount: NativeUInt;
    ReservedAddressSpace: NativeUInt;
  end;

var
  GBlocks: array[0..CBlockCount - 1] of Pointer;

{Takes the memory manager state, and returns the state of the small block types with the given block sizes.}
procedure GetSizeClassStates(out AState, AAlignedState: TSizeClassState);
var
  LState: TFastMM_MemoryManagerState;
  LIndex: Integer;
begin
  AState := Default(TSizeClassState);
  AAlignedState := Default(TSizeClassState);
  Check(FastMM_GetMemoryManagerState(LState, 1000), 'FastMM_GetMemoryManagerState walks all blocks');
  for LIndex := 0 to Integer(LState.SmallBlockTypeCount) - 1 do
  begin
    if LState.SmallBlockTypeStates[LIndex].InternalBlockSize = CBlockSize then
    begin
      AState.AllocatedBlockCount := LState.SmallBlockTypeStates[LIndex].AllocatedBlockCount;
      AState.ReservedAddressSpace := LState.SmallBlockTypeStates[LIndex].ReservedAddressSpace;
    end;
    if LState.SmallBlockTypeStates[LIndex].InternalBlockSize = CAlignedBlockSize then
    begin
      AAlignedState.AllocatedBlockCount := LState.SmallBlockTypeStates[LIndex].AllocatedBlockCount;
      AAlignedState.ReservedAddressSpace := LState.SmallBlockTypeStates[LIndex].ReservedAddressSpace;
    end;
  end;
end;

var
  GIndex: Integer;
  GBlock: Pointer;
  GStateBefore, GAlignedStateBefore, GStateAfter, GAlignedStateAfter: TSizeClassState;

begin
  TestsBegin('FastMM5 memory manager state size classes with raised minimum alignment (issue #113)');

  Section('Before the minimum alignment is raised');
  for GIndex := Low(GBlocks) to High(GBlocks) do
    GetMem(GBlocks[GIndex], CRequestSize);
  CheckEqualsInt(CRequestSize, FastMM_BlockMaximumUserBytes(GBlocks[0]),
    Format('a request of %d bytes gets a block of %d bytes', [CRequestSize, CBlockSize]));
  GetSizeClassStates(GStateBefore, GAlignedStateBefore);
  Check(GStateBefore.AllocatedBlockCount >= CBlockCount, Format('the %d byte type counts the %d blocks (%d)',
    [CBlockSize, CBlockCount, GStateBefore.AllocatedBlockCount]));
  Check(GStateBefore.ReservedAddressSpace > 0, Format('the %d byte type has reserved address space', [CBlockSize]));

  Section('After the minimum alignment is raised to 64 bytes');
  FastMM_EnterMinimumAddressAlignment(maa64Bytes);
  try
    GetMem(GBlock, CRequestSize);
    CheckEqualsInt(CAlignedBlockSize - CSmallBlockHeaderSize, FastMM_BlockMaximumUserBytes(GBlock),
      Format('a request of %d bytes now gets a block of %d bytes', [CRequestSize, CAlignedBlockSize]));
    FreeMem(GBlock);

    GetSizeClassStates(GStateAfter, GAlignedStateAfter);
    Check(GStateAfter.AllocatedBlockCount >= CBlockCount, Format('the %d byte type still counts the %d blocks (%d)',
      [CBlockSize, CBlockCount, GStateAfter.AllocatedBlockCount]));
    Check(GStateAfter.ReservedAddressSpace > 0, Format('the %d byte type still has reserved address space',
      [CBlockSize]));
    Check(GAlignedStateAfter.AllocatedBlockCount < GAlignedStateBefore.AllocatedBlockCount + CBlockCount,
      Format('the %d byte type does not count the %d byte blocks (%d before, %d after)', [CAlignedBlockSize,
      CBlockSize, GAlignedStateBefore.AllocatedBlockCount, GAlignedStateAfter.AllocatedBlockCount]));
  finally
    FastMM_ExitMinimumAddressAlignment(maa64Bytes);
  end;

  for GIndex := Low(GBlocks) to High(GBlocks) do
    FreeMem(GBlocks[GIndex]);

  TestsEnd;
end.
