{Changing the optimization strategy while other threads allocate.

 Only mmosOptimizeForSpeed switches small block arena affinity on, and only outside debug mode.  The strategy may be
 changed, and debug mode entered and left, by any thread at any time, so doing so switches affinity on and off under the
 feet of the other threads.  So may the number of small block arenas (FastMM_SetSmallBlockArenaCount), and raising it
 sets up new arenas while other threads use the others.  The main thread switches between the three strategies about
 every 100 microseconds, enters or leaves debug mode on every 16th switch, and changes the number of small block arenas
 on every 8th:  It is raised one arena at a time to the maximum, and then dropped back to 1.  Meanwhile worker threads
 allocate, reallocate and free small and medium blocks with a size dependent fill pattern, and a spawner thread keeps
 starting short lived threads, which are assigned arenas (and counted) and end again.

 What is asserted:  The TLS slot that FastMM5 allocated when it was installed is kept while the strategy changes (it
 must not be given back, or other code in the process could take it).  The Pascal version has no TLS slot, so this
 holds trivially there.  In debug mode affinity is off, whatever the strategy:  Debug mode never frees small block
 spans, so a thread reuses the spans that another thread has emptied, instead of filling new ones in an arena of its
 own (FastMM5Test_DebugModeSpanReuse).  The default number of small block arenas is CFastMM_DefaultSmallBlockArenaCount,
 and changing the strategy leaves the number as it is.  FastMM_SetSmallBlockArenaCount limits the number to the range 1
 to CFastMM_MaxSmallBlockArenaCount, and FastMM_GetSmallBlockArenaCount returns the number that was set.  While the
 strategy, debug mode and the number of small block arenas change, every block keeps its content, and the allocated byte
 count returns to where it started, within 64K in either direction.

 Parameters:  DurationMilliseconds WorkerThreads
 Defaults:    5000 8}

program FastMM5Test_StrategySwitch;

{$APPTYPE CONSOLE}

uses
  FastMM5,
  {$if CompilerVersion >= 23}Winapi.Windows, System.SysUtils{$else}Windows, SysUtils{$ifend},
  FastMM_TestUtils in 'FastMM_TestUtils.pas',
  FastMM5Test_DebugModeSpanReuse in 'FastMM5Test_DebugModeSpanReuse.pas';

const
  CMaxWorkerThreads = 32;
  CPoolSize = 512;
  CStrategies: array[0..2] of TFastMM_MemoryManagerOptimizationStrategy =
    (mmosOptimizeForSpeed, mmosBalanced, mmosOptimizeForLowMemoryUsage);
  {Debug mode is entered or left on every CDebugModeSwitchInterval'th strategy switch.}
  CDebugModeSwitchInterval = 16;
  {The number of small block arenas is changed on every CArenaCountChangeInterval'th strategy switch.}
  CArenaCountChangeInterval = 8;

var
  GStop: Integer;
  {Counts blocks whose content did not survive.}
  GContentErrors: Integer;
  {The blocks each worker thread handled, written when it ends.}
  GBlocksHandled: array[0..CMaxWorkerThreads - 1] of Int64;
  GShortLivedThreads: Integer;

{A per thread xorshift generator:  the RTL random number generator is global state and would serialise the threads.}
function NextRandom(var ASeed: Cardinal): Cardinal;
begin
  ASeed := ASeed xor (ASeed shl 13);
  ASeed := ASeed xor (ASeed shr 17);
  ASeed := ASeed xor (ASeed shl 5);
  Result := ASeed;
end;

{Mostly small blocks, and every 16th a medium block.}
function RandomBlockSize(var ASeed: Cardinal): Integer;
begin
  if NextRandom(ASeed) and 15 = 0 then
    Result := 3000 + Integer(NextRandom(ASeed) and 16383)
  else
    Result := 1 + Integer(NextRandom(ASeed) and 1023);
end;

{Fills a block with a size dependent pattern:  the size in the first bytes (if the block is big enough), and the low
 byte of the size in the rest.}
procedure FillBlock(APointer: Pointer; ASize: Integer);
begin
  FillChar(APointer^, ASize, Byte(ASize));
  if ASize >= SizeOf(Integer) then
    PInteger(APointer)^ := ASize;
end;

{Verifies the pattern that FillBlock wrote into a block.}
function ContentIsIntact(APointer: Pointer; ASize: Integer): Boolean;
var
  i, LFirstPatternByte: Integer;
begin
  Result := False;
  LFirstPatternByte := 0;
  if ASize >= SizeOf(Integer) then
  begin
    if PInteger(APointer)^ <> ASize then
      Exit;
    LFirstPatternByte := SizeOf(Integer);
  end;
  for i := LFirstPatternByte to ASize - 1 do
  begin
    if PByte(PAnsiChar(APointer) + i)^ <> Byte(ASize) then
      Exit;
  end;
  Result := True;
end;

{Replaces, reallocates or keeps random blocks of a pool until told to stop, checking every block before it is changed.}
function WorkerThread(AParameter: Pointer): Integer; stdcall;
var
  LSeed: Cardinal;
  LBlocks: array[0..CPoolSize - 1] of Pointer;
  LSizes: array[0..CPoolSize - 1] of Integer;
  i, LSlot, LSize: Integer;
  LHandled: Int64;
begin
  LSeed := Cardinal(NativeUInt(AParameter)) * $9E3779B9 + 1;
  FillChar(LBlocks, SizeOf(LBlocks), 0);
  LHandled := 0;
  while GStop = 0 do
  begin
    LSlot := Integer(NextRandom(LSeed) mod CPoolSize);
    Inc(LHandled);
    if LBlocks[LSlot] <> nil then
    begin
      if not ContentIsIntact(LBlocks[LSlot], LSizes[LSlot]) then
        InterlockedIncrement(GContentErrors);
      if NextRandom(LSeed) and 3 = 0 then
      begin
        {Reallocate:  the content up to the smaller of the two sizes must survive.}
        LSize := RandomBlockSize(LSeed);
        ReallocMem(LBlocks[LSlot], LSize);
        if LSize >= LSizes[LSlot] then
        begin
          if not ContentIsIntact(LBlocks[LSlot], LSizes[LSlot]) then
            InterlockedIncrement(GContentErrors);
        end;
        FillBlock(LBlocks[LSlot], LSize);
        LSizes[LSlot] := LSize;
        Continue;
      end;
      FreeMem(LBlocks[LSlot]);
    end;
    LSize := RandomBlockSize(LSeed);
    GetMem(LBlocks[LSlot], LSize);
    FillBlock(LBlocks[LSlot], LSize);
    LSizes[LSlot] := LSize;
  end;

  for i := 0 to CPoolSize - 1 do
  begin
    if LBlocks[i] <> nil then
    begin
      if not ContentIsIntact(LBlocks[i], LSizes[i]) then
        InterlockedIncrement(GContentErrors);
      FreeMem(LBlocks[i]);
    end;
  end;
  {The parameter is the worker number, from 1.}
  GBlocksHandled[NativeInt(AParameter) - 1] := LHandled;
  Result := 0;
end;

{A thread that allocates a few small blocks and ends:  it is assigned an arena (while affinity is switched on) and
counted, and its end is noticed.}
function ShortLivedThread(AParameter: Pointer): Integer; stdcall;
var
  i, LSize: Integer;
  LPointer: Pointer;
begin
  for i := 1 to 20 do
  begin
    LSize := 8 + i * 13;
    GetMem(LPointer, LSize);
    FillBlock(LPointer, LSize);
    if not ContentIsIntact(LPointer, LSize) then
      InterlockedIncrement(GContentErrors);
    FreeMem(LPointer);
  end;
  Result := 0;
end;

function SpawnerThread(AParameter: Pointer): Integer; stdcall;
var
  LThread: THandle;
  LThreadId: Cardinal;
begin
  while GStop = 0 do
  begin
    LThread := CreateThread(nil, 0, @ShortLivedThread, nil, 0, LThreadId);
    if LThread <> 0 then
    begin
      WaitForSingleObject(LThread, INFINITE);
      CloseHandle(LThread);
      InterlockedIncrement(GShortLivedThreads);
    end;
  end;
  Result := 0;
end;

{Returns the lowest TLS index that is free.}
function LowestFreeTlsIndex: Cardinal;
begin
  Result := TlsAlloc;
  TlsFree(Result);
end;

{Switches between the three strategies until the time is up, waiting about 100 microseconds after each switch.  Enters
 or leaves debug mode on every CDebugModeSwitchInterval'th switch, and changes the number of small block arenas on every
 CArenaCountChangeInterval'th:  1, 2, and so on up to the maximum, and then 1 again.  Debug mode is left at the end, but
 the strategy and the number of arenas are left as they are.  Returns the number of strategy switches, the number of
 times debug mode was entered in ADebugModeEntries, and the number of times the number of arenas was changed in
 AArenaCountChanges.}
function SwitchStrategies(ADurationMilliseconds: Integer; var ADebugModeEntries, AArenaCountChanges: Integer): Integer;
var
  LFrequency, LStart, LWaitStart, LNow: Int64;
  LInDebugMode: Boolean;
begin
  Result := 0;
  ADebugModeEntries := 0;
  AArenaCountChanges := 0;
  LInDebugMode := False;
  QueryPerformanceFrequency(LFrequency);
  QueryPerformanceCounter(LStart);
  repeat
    FastMM_SetOptimizationStrategy(CStrategies[Result mod 3]);
    Inc(Result);
    if Result mod CDebugModeSwitchInterval = 0 then
    begin
      if LInDebugMode then
        FastMM_ExitDebugMode
      else
      begin
        FastMM_EnterDebugMode;
        Inc(ADebugModeEntries);
      end;
      LInDebugMode := not LInDebugMode;
    end;
    if Result mod CArenaCountChangeInterval = 0 then
    begin
      FastMM_SetSmallBlockArenaCount(1 + AArenaCountChanges mod CFastMM_MaxSmallBlockArenaCount);
      Inc(AArenaCountChanges);
    end;
    QueryPerformanceCounter(LWaitStart);
    repeat
      QueryPerformanceCounter(LNow);
    until (LNow - LWaitStart) * 10000 >= LFrequency;
  until (LNow - LStart) * 1000 >= Int64(ADurationMilliseconds) * LFrequency;
  if LInDebugMode then
    FastMM_ExitDebugMode;
end;

var
  GThreads: array[0..CMaxWorkerThreads] of THandle;
  GThreadId: Cardinal;
  i, GWorkerCount, GDurationMilliseconds, GSwitches, GDebugModeEntries, GArenaCountChanges: Integer;
  GTotalBlocksHandled: Int64;
  GInitialStrategy: TFastMM_MemoryManagerOptimizationStrategy;
  GInitialArenaCount: Integer;
  GLowestFreeTlsIndex: Cardinal;
  GUsageBefore, GUsageAfter: TFastMM_UsageSummary;

begin
  TestsBegin('FastMM5 optimization strategy switching');

  GDurationMilliseconds := StrToIntDef(ParamStr(1), 5000);
  GWorkerCount := StrToIntDef(ParamStr(2), 8);
  if GWorkerCount > CMaxWorkerThreads then
    GWorkerCount := CMaxWorkerThreads;
  Info(Format('duration %d ms, %d worker threads', [GDurationMilliseconds, GWorkerCount]));

  {The threads are started with CreateThread, which does not set this flag.}
  IsMultiThread := True;
  GInitialStrategy := FastMM_GetCurrentOptimizationStrategy;
  GInitialArenaCount := FastMM_GetSmallBlockArenaCount;

  Section('The TLS slot is kept while the strategy changes');
  GLowestFreeTlsIndex := LowestFreeTlsIndex;
  for i := 0 to 5 do
    FastMM_SetOptimizationStrategy(CStrategies[i mod 3]);
  FastMM_SetOptimizationStrategy(GInitialStrategy);
  CheckEqualsInt(GLowestFreeTlsIndex, LowestFreeTlsIndex, 'the lowest free TLS index is the same afterwards');

  Section('Debug mode switches arena affinity off');
  FastMM_SetOptimizationStrategy(mmosOptimizeForSpeed);
  Check(FastMM_EnterDebugMode, 'FastMM_EnterDebugMode succeeds');
  CheckDebugModeThreadsReuseSpans;
  Check(FastMM_ExitDebugMode, 'FastMM_ExitDebugMode succeeds');
  FastMM_SetOptimizationStrategy(GInitialStrategy);

  Section('The number of small block arenas');
  Info(Format('%d small block arenas', [GInitialArenaCount]));
  CheckEqualsInt(CFastMM_DefaultSmallBlockArenaCount, GInitialArenaCount,
    'the default number of arenas is CFastMM_DefaultSmallBlockArenaCount');
  FastMM_SetSmallBlockArenaCount(0);
  CheckEqualsInt(1, FastMM_GetSmallBlockArenaCount, 'a count of 0 is limited to 1');
  FastMM_SetSmallBlockArenaCount(CFastMM_MaxSmallBlockArenaCount + 1);
  CheckEqualsInt(CFastMM_MaxSmallBlockArenaCount, FastMM_GetSmallBlockArenaCount,
    'a count above the maximum is limited to the maximum');
  FastMM_SetSmallBlockArenaCount(5);
  CheckEqualsInt(5, FastMM_GetSmallBlockArenaCount, 'a count within the limits is set as it is');
  for i := 0 to 2 do
  begin
    FastMM_SetOptimizationStrategy(CStrategies[i]);
    CheckEqualsInt(5, FastMM_GetSmallBlockArenaCount, 'changing the strategy leaves the count as it is');
  end;
  FastMM_SetOptimizationStrategy(GInitialStrategy);
  FastMM_SetSmallBlockArenaCount(GInitialArenaCount);

  Section('Switching the strategy while other threads allocate');
  FastMM_ProcessAllPendingFrees;
  GUsageBefore := FastMM_GetUsageSummary;
  GStop := 0;
  GContentErrors := 0;
  GShortLivedThreads := 0;
  for i := 0 to GWorkerCount - 1 do
    GThreads[i] := CreateThread(nil, 0, @WorkerThread, Pointer(i + 1), 0, GThreadId);
  GThreads[GWorkerCount] := CreateThread(nil, 0, @SpawnerThread, nil, 0, GThreadId);

  GSwitches := SwitchStrategies(GDurationMilliseconds, GDebugModeEntries, GArenaCountChanges);
  FastMM_SetOptimizationStrategy(GInitialStrategy);
  FastMM_SetSmallBlockArenaCount(GInitialArenaCount);

  InterlockedExchange(GStop, 1);
  GTotalBlocksHandled := 0;
  for i := 0 to GWorkerCount do
  begin
    WaitForSingleObject(GThreads[i], INFINITE);
    CloseHandle(GThreads[i]);
    if i < GWorkerCount then
      Inc(GTotalBlocksHandled, GBlocksHandled[i]);
  end;

  Info(Format('%d strategy switches, %d times into debug mode, %d arena count changes, %d blocks handled, '
    + '%d short lived threads', [GSwitches, GDebugModeEntries, GArenaCountChanges, GTotalBlocksHandled,
    GShortLivedThreads]));
  Check(GSwitches > 100, 'the strategy was switched many times');
  Check(GDebugModeEntries > 1, 'debug mode was entered and left repeatedly');
  Check(GArenaCountChanges > 1, 'the number of small block arenas was changed repeatedly');
  Check(not FastMM_DebugModeActive, 'debug mode was left at the end');
  Check(GShortLivedThreads > 0, 'short lived threads came and went');
  CheckEqualsInt(0, GContentErrors, 'every block kept its content');

  {Blocks freed by the threads may still be sitting in pending free lists, so they have to be processed before the
   balance can be compared.}
  FastMM_ProcessAllPendingFrees;
  GUsageAfter := FastMM_GetUsageSummary;
  Info(Format('allocated before %d, after %d',
    [Int64(GUsageBefore.AllocatedBytes), Int64(GUsageAfter.AllocatedBytes)]));
  Check(Abs(Int64(GUsageAfter.AllocatedBytes) - Int64(GUsageBefore.AllocatedBytes)) < 65536,
    'the allocated byte count returns to its starting value');

  TestsEnd;
end.
