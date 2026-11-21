{Shared by FastMM5Test_StrategySwitch and FastMM5Test_EarlyDebugMode:  checks that small block arena affinity is off
 in debug mode.

 Two threads in turn allocate and free the same blocks, and stay alive until both have done so.  Debug mode keeps the
 small block spans they empty (dmoNeverFreeSmallBlockSpans), so with affinity the second thread would be assigned
 another arena than the first (which still has the first thread) and fill new spans there.  Without affinity both
 start at arena 0, and the second thread reuses the spans of the first.  Nothing is allocated between the
 measurements.}

unit FastMM5Test_DebugModeSpanReuse;

interface

{Runs the check, and reports through Check and Info.  Debug mode must be active, with the optimization strategy
 mmosOptimizeForSpeed, so that only debug mode keeps affinity off.}
procedure CheckDebugModeThreadsReuseSpans;

implementation

uses
  {$if CompilerVersion >= 23}Winapi.Windows, System.SysUtils{$else}Windows, SysUtils{$ifend},
  FastMM5,
  FastMM_TestUtils;

const
  {The blocks each thread allocates and frees.  With the debug header and footer each one is a small block of several
   hundred bytes, so together they fill many spans.}
  CBlockCount = 2000;
  CBlockSize = 100;

type
  TAllocateAndFreeThreadEvents = record
    {Set by the thread once it has freed its blocks.}
    BlocksFreed: THandle;
    {The thread ends once this is set.}
    EndThread: THandle;
  end;
  PAllocateAndFreeThreadEvents = ^TAllocateAndFreeThreadEvents;

{Allocates CBlockCount blocks, frees them all, and then waits to be told to end:  While it is alive it keeps its arena,
 if it was assigned one.}
function AllocateAndFreeThread(AParameter: Pointer): Integer; stdcall;
var
  LBlocks: array[0..CBlockCount - 1] of Pointer;
  i: Integer;
begin
  for i := 0 to CBlockCount - 1 do
    GetMem(LBlocks[i], CBlockSize);
  for i := 0 to CBlockCount - 1 do
    FreeMem(LBlocks[i]);
  SetEvent(PAllocateAndFreeThreadEvents(AParameter).BlocksFreed);
  WaitForSingleObject(PAllocateAndFreeThreadEvents(AParameter).EndThread, INFINITE);
  Result := 0;
end;

{Starts an AllocateAndFreeThread and waits until it has freed its blocks.}
function StartAllocateAndFreeThread(var AEvents: TAllocateAndFreeThreadEvents): THandle;
var
  LThreadId: Cardinal;
begin
  Result := CreateThread(nil, 0, @AllocateAndFreeThread, @AEvents, 0, LThreadId);
  WaitForSingleObject(AEvents.BlocksFreed, INFINITE);
end;

{Returns the address space reserved for small block spans, of all sizes together, or 0 if not all blocks could be
 walked.}
function SmallBlockSpanBytes: NativeUInt;
var
  LState: TFastMM_MemoryManagerState;
  i: Integer;
begin
  Result := 0;
  if not FastMM_GetMemoryManagerState(LState, 1000) then
    Exit;
  for i := 0 to Integer(LState.SmallBlockTypeCount) - 1 do
    Inc(Result, LState.SmallBlockTypeStates[i].ReservedAddressSpace);
end;

procedure CheckDebugModeThreadsReuseSpans;
var
  LEvents: TAllocateAndFreeThreadEvents;
  LFirstThread, LSecondThread: THandle;
  LSpanBytesBefore, LSpanBytesAfterFirst, LSpanBytesAfterSecond: NativeUInt;
begin
  LEvents.BlocksFreed := CreateEvent(nil, False, False, nil);
  LEvents.EndThread := CreateEvent(nil, True, False, nil);
  LSpanBytesBefore := SmallBlockSpanBytes;
  LFirstThread := StartAllocateAndFreeThread(LEvents);
  LSpanBytesAfterFirst := SmallBlockSpanBytes;
  LSecondThread := StartAllocateAndFreeThread(LEvents);
  LSpanBytesAfterSecond := SmallBlockSpanBytes;
  SetEvent(LEvents.EndThread);
  WaitForSingleObject(LFirstThread, INFINITE);
  WaitForSingleObject(LSecondThread, INFINITE);
  CloseHandle(LFirstThread);
  CloseHandle(LSecondThread);
  CloseHandle(LEvents.BlocksFreed);
  CloseHandle(LEvents.EndThread);

  Info(Format('small block spans:  %d bytes before, %d after the first thread, %d after the second',
    [Int64(LSpanBytesBefore), Int64(LSpanBytesAfterFirst), Int64(LSpanBytesAfterSecond)]));
  Check(LSpanBytesAfterFirst >= LSpanBytesBefore + CBlockCount * CBlockSize,
    'the first thread filled new spans, which debug mode kept');
  Check(LSpanBytesAfterSecond < LSpanBytesAfterFirst + CBlockCount * CBlockSize div 4,
    'the second thread reused the spans of the first');
end;

end.
