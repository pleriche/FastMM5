{Regression test for the lock timeout of the block walk and the leak check (issue #113, item 3).

 A thread that is suspended, or in a library ended by ExitProcess, while it holds a lock never releases it.
 FastMM_WalkBlocks locks a small block manager once for every one of its spans, and it used to wait the full lock
 timeout again for each of them:  The leak check at shutdown, with its lock timeout of a second, then took a second for
 every span of that size in that arena.  The lock timeout is now the total time that a walk waits for locks.  The leak
 check also ignored that the walk had skipped blocks, so its report looked complete.

 The test parks two threads while each of them holds the lock of a small block manager with many spans:  Each thread
 allocates many blocks of its own size, which fill many spans, and then keeps freeing and reallocating them.  Every one
 of those calls takes the lock of the manager, and none of them empties a span or needs a new one, so the threads never
 hold the lock of a medium block arena.  The main thread suspends each thread until a walk without a lock timeout skips
 the spans of that thread.  Then:

   - A walk must take one lock timeout in total, not one for every span, nor one for each of the two managers, and must
     report that it skipped blocks.
   - The leak check must take about one lock timeout too, and must report that it skipped blocks.  The leak check runs
     at shutdown, so the program runs itself as a child process for this, with the leak summary logged to a file:
     Once with another leak, which the leak check does find (the leak summary must contain
     FastMM_MemoryLeakSummaryMessage_IncompleteWarning), and once without (no leaks are found, so
     FastMM_MemoryLeakCheckIncompleteMessage must be logged instead).

 No parameters.  (The child process gets "child", the path of the log file, and 1 or 0 for the other leak.)}

program FastMM5Test_LeakCheckTimeout;

{$APPTYPE CONSOLE}

uses
  FastMM5,
  {$if CompilerVersion >= 23}Winapi.Windows, System.SysUtils, System.Classes{$else}Windows, SysUtils, Classes{$ifend},
  FastMM_TestUtils in 'FastMM_TestUtils.pas';

const
  {The blocks of the parked threads:  About 30 small block spans for each size.}
  CChurnerCount = 2;
  CChurnerBlockSizes: array[0..CChurnerCount - 1] of Integer = (1000, 600);
  CBlockCount = 2000;
  {With fewer spans one lock timeout could not be told apart from one for every span.}
  CMinimumSpanCount = 10;
  {The lock timeout of the walk in the child process.  The walk must take at least that long, since the locks are never
  released, and less than CWalkMaximumMilliseconds:  Waiting the full lock timeout for each of the two managers would
  take twice as long.}
  CWalkLockTimeoutMilliseconds = 500;
  CWalkMaximumMilliseconds = CWalkLockTimeoutMilliseconds * 3 div 2;
  {How many times the main thread suspends a churning thread to find it holding the lock, before it gives up.}
  CMaximumParkAttempts = 2000;
  {The lock timeout of the leak check is a second, so waiting for every span would take at least CMinimumSpanCount
  seconds.  With the fix the child process takes about two seconds.  It is killed if it has not finished after
  CChildTimeoutMilliseconds.}
  CChildMaximumMilliseconds = 8000;
  CChildTimeoutMilliseconds = 120000;

type
  PChurner = ^TChurner;
  TChurner = record
    BlockSize: Integer;
    Blocks: array[0..CBlockCount - 1] of Pointer;
    Ready: Integer;
    Thread: THandle;
    SpanCount: Integer;
  end;

var
  GChurners: array[0..CChurnerCount - 1] of TChurner;
  GChurnersGo: Integer;
  {The other leak of the child process.}
  GOtherLeak: Pointer;

{A thread that is parked:  It allocates its blocks, and once it is told to go, it frees and reallocates them one at a
time, forever.  The GetMem gets the block the FreeMem gave back (or another free block of the same manager), so no span
is emptied and none is added:  Only the lock of the small block manager is ever taken.}
function ChurnerThread(AParameter: Pointer): DWORD; stdcall;
var
  LPChurner: PChurner;
  LIndex: Integer;
begin
  LPChurner := AParameter;
  for LIndex := 0 to CBlockCount - 1 do
    GetMem(LPChurner.Blocks[LIndex], LPChurner.BlockSize);
  InterlockedExchange(LPChurner.Ready, 1);

  while GChurnersGo = 0 do
    Sleep(1);

  while True do
  begin
    for LIndex := 0 to CBlockCount - 1 do
    begin
      FreeMem(LPChurner.Blocks[LIndex]);
      GetMem(LPChurner.Blocks[LIndex], LPChurner.BlockSize);
    end;
  end;
end;

procedure NoOpCallback(const ABlockInfo: TFastMM_WalkAllocatedBlocks_BlockInfo);
begin
end;

{Counts the small block spans that hold blocks of the churning thread in UserData.}
procedure CountSpansCallback(const ABlockInfo: TFastMM_WalkAllocatedBlocks_BlockInfo);
var
  LPChurner: PChurner;
  LIndex: Integer;
  LSpanStart, LSpanEnd: NativeUInt;
begin
  LPChurner := ABlockInfo.UserData;
  LSpanStart := NativeUInt(ABlockInfo.BlockAddress);
  LSpanEnd := LSpanStart + NativeUInt(ABlockInfo.BlockSize);
  for LIndex := 0 to CBlockCount - 1 do
  begin
    if (NativeUInt(LPChurner.Blocks[LIndex]) >= LSpanStart) and (NativeUInt(LPChurner.Blocks[LIndex]) < LSpanEnd) then
    begin
      Inc(LPChurner.SpanCount);
      Exit;
    end;
  end;
end;

{Returns the number of small block spans that hold blocks of the churning thread, and that a walk with the given lock
timeout could lock.}
function CountSpansOfChurner(var AChurner: TChurner; ALockTimeoutMilliseconds: Cardinal): Integer;
begin
  AChurner.SpanCount := 0;
  FastMM_WalkBlocks(CountSpansCallback, [btSmallBlockSpan], True, @AChurner, ALockTimeoutMilliseconds);
  Result := AChurner.SpanCount;
end;

{Suspends the churning thread at a moment when it holds the lock of its small block manager:  Then a walk without a
lock timeout skips all of its spans.  Returns False if that did not happen within CMaximumParkAttempts attempts.}
function ParkChurnerWhileItHoldsTheLock(var AChurner: TChurner): Boolean;
var
  LAttempt: Integer;
  LContextBuffer: array[0..SizeOf(TContext) + 15] of Byte;
  LPContext: PContext;
begin
  {GetThreadContext needs a 16 byte aligned context under 64-bit.}
  LPContext := PContext((NativeUInt(@LContextBuffer) + 15) and not NativeUInt(15));

  for LAttempt := 1 to CMaximumParkAttempts do
  begin
    Sleep(1);
    if SuspendThread(AChurner.Thread) = DWORD(-1) then
      Exit(False);

    {SuspendThread may return before the thread has stopped:  GetThreadContext waits for it.}
    LPContext.ContextFlags := CONTEXT_CONTROL;
    if GetThreadContext(AChurner.Thread, LPContext^) and (CountSpansOfChurner(AChurner, 0) = 0) then
    begin
      Info(Format('the thread with %d byte blocks is parked after %d attempt(s)', [AChurner.BlockSize, LAttempt]));
      Exit(True);
    end;

    ResumeThread(AChurner.Thread);
  end;

  Result := False;
end;

{The child process:  Parks the churning threads, checks the walk, and leaves the threads parked for the leak check at
shutdown, which logs its summary to the file given as the second parameter.}
procedure RunChild;
var
  LChurnerIndex, LSpanCount: Integer;
  LThreadId: DWORD;
  LStart, LElapsed: Cardinal;
  LParked, LAllBlocksWalked: Boolean;
begin
  TestsBegin('FastMM5 lock timeout of the block walk and the leak check (child process)');

  for LChurnerIndex := 0 to CChurnerCount - 1 do
  begin
    GChurners[LChurnerIndex].BlockSize := CChurnerBlockSizes[LChurnerIndex];
    GChurners[LChurnerIndex].Thread := CreateThread(nil, 0, @ChurnerThread, @GChurners[LChurnerIndex], 0, LThreadId);
    Check(GChurners[LChurnerIndex].Thread <> 0, Format('the thread with %d byte blocks starts',
      [GChurners[LChurnerIndex].BlockSize]));
    if GChurners[LChurnerIndex].Thread = 0 then
    begin
      TestsEnd;
      Exit;
    end;
  end;

  for LChurnerIndex := 0 to CChurnerCount - 1 do
  begin
    LStart := GetTickCount;
    while (GChurners[LChurnerIndex].Ready = 0) and (GetTickCount - LStart < 30000) do
      Sleep(1);
    Check(GChurners[LChurnerIndex].Ready <> 0, Format('the thread with %d byte blocks allocates its blocks',
      [GChurners[LChurnerIndex].BlockSize]));
    if GChurners[LChurnerIndex].Ready = 0 then
    begin
      TestsEnd;
      Exit;
    end;
  end;

  for LChurnerIndex := 0 to CChurnerCount - 1 do
  begin
    LSpanCount := CountSpansOfChurner(GChurners[LChurnerIndex], 1000);
    Check(LSpanCount >= CMinimumSpanCount, Format('the %d byte blocks are in %d small block spans, at least %d',
      [GChurners[LChurnerIndex].BlockSize, LSpanCount, CMinimumSpanCount]));
  end;

  InterlockedExchange(GChurnersGo, 1);
  for LChurnerIndex := 0 to CChurnerCount - 1 do
  begin
    LParked := ParkChurnerWhileItHoldsTheLock(GChurners[LChurnerIndex]);
    Check(LParked, Format('the thread with %d byte blocks is suspended while it holds the lock of its small block '
      + 'manager', [GChurners[LChurnerIndex].BlockSize]));
    if not LParked then
    begin
      TestsEnd;
      Exit;
    end;
  end;

  LStart := GetTickCount;
  LAllBlocksWalked := FastMM_WalkBlocks(NoOpCallback, [btSmallBlock], True, nil, CWalkLockTimeoutMilliseconds);
  LElapsed := GetTickCount - LStart;
  Check(not LAllBlocksWalked, 'the walk reports that it skipped blocks');
  Check(LElapsed >= CWalkLockTimeoutMilliseconds, Format('the walk takes %d ms:  It waits the lock timeout of %d ms '
    + 'for the locks', [LElapsed, CWalkLockTimeoutMilliseconds]));
  Check(LElapsed < CWalkMaximumMilliseconds, Format('the walk takes %d ms (less than %d):  The lock timeout of %d ms '
    + 'is the total wait, not the wait for every span or every manager', [LElapsed, CWalkMaximumMilliseconds,
    CWalkLockTimeoutMilliseconds]));

  {The threads stay parked, so the leak check at shutdown finds the locks taken.  The other leak is a block of another
  size, so the leak check can lock it and find it.}
  if ParamStr(3) = '1' then
    GetMem(GOtherLeak, 100);
  FastMM_SetEventLogFilename(PWideChar(ParamStr(2)));
  FastMM_LogToFileEvents := [mmetUnexpectedMemoryLeakSummary];

  TestsEnd;
end;

function GetTempDirectory: string;
var
  LBuffer: array[0..MAX_PATH] of Char;
begin
  SetString(Result, LBuffer, GetTempPath(Length(LBuffer), LBuffer));
end;

{Runs the child process, and checks how long it took and what its leak check logged.}
procedure RunChildProcess(AWithOtherLeak: Boolean);
var
  LLogFile, LCommandLine, LLog: string;
  LStartupInfo: TStartupInfo;
  LProcessInfo: TProcessInformation;
  LStart, LElapsed, LExitCode: Cardinal;
  LFinished: Boolean;
  LLines: TStringList;
begin
  if AWithOtherLeak then
    Section('Leak check with a leak that it can find')
  else
    Section('Leak check without a leak that it can find');

  LLogFile := Format('%sFastMM5Test_LeakCheckTimeout_%d_%d.log',
    [GetTempDirectory, GetCurrentProcessId, Ord(AWithOtherLeak)]);
  DeleteFile(LLogFile);

  {CreateProcess may write to the command line, so it must not be shared.}
  LCommandLine := Format('"%s" child "%s" %d', [ParamStr(0), LLogFile, Ord(AWithOtherLeak)]);
  UniqueString(LCommandLine);

  {The child process writes its checks to the same output.}
  FillChar(LStartupInfo, SizeOf(LStartupInfo), 0);
  LStartupInfo.cb := SizeOf(LStartupInfo);
  LStartupInfo.dwFlags := STARTF_USESTDHANDLES;
  LStartupInfo.hStdInput := GetStdHandle(STD_INPUT_HANDLE);
  LStartupInfo.hStdOutput := GetStdHandle(STD_OUTPUT_HANDLE);
  LStartupInfo.hStdError := GetStdHandle(STD_ERROR_HANDLE);

  LStart := GetTickCount;
  if not CreateProcess(nil, PChar(LCommandLine), nil, nil, True, 0, nil, nil, LStartupInfo, LProcessInfo) then
  begin
    Fail(Format('the child process starts (error %d)', [GetLastError]));
    Exit;
  end;
  CloseHandle(LProcessInfo.hThread);

  LFinished := WaitForSingleObject(LProcessInfo.hProcess, CChildTimeoutMilliseconds) = WAIT_OBJECT_0;
  LElapsed := GetTickCount - LStart;
  if not LFinished then
  begin
    TerminateProcess(LProcessInfo.hProcess, 1);
    WaitForSingleObject(LProcessInfo.hProcess, 10000);
  end;
  LExitCode := 1;
  GetExitCodeProcess(LProcessInfo.hProcess, LExitCode);
  CloseHandle(LProcessInfo.hProcess);

  Check(LFinished, 'the child process finishes');
  CheckEqualsInt(0, LExitCode, 'the checks in the child process pass');
  Check(LElapsed < CChildMaximumMilliseconds, Format('the child process, with its leak check, takes %d ms (less than '
    + '%d):  The leak check waits about one lock timeout, not one for every span', [LElapsed,
    CChildMaximumMilliseconds]));

  if not FileExists(LLogFile) then
  begin
    Fail('the leak check logs to the event log file');
    Exit;
  end;
  LLines := TStringList.Create;
  try
    LLines.LoadFromFile(LLogFile, TEncoding.UTF8);
    LLog := LLines.Text;
  finally
    LLines.Free;
  end;
  DeleteFile(LLogFile);

  if AWithOtherLeak then
  begin
    Check(Pos(Trim(FastMM_MemoryLeakSummaryMessage_IncompleteWarning), LLog) > 0,
      'the leak summary warns that blocks were skipped');
    Check(Pos(Trim(FastMM_MemoryLeakCheckIncompleteMessage), LLog) = 0,
      'the leak check does not report that no leaks were found');
  end
  else
  begin
    Check(Pos(Trim(FastMM_MemoryLeakCheckIncompleteMessage), LLog) > 0,
      'the leak check reports that no leaks were found, but that it skipped blocks');
    Check(Pos(Trim(FastMM_MemoryLeakSummaryMessage_IncompleteWarning), LLog) = 0,
      'no leak summary is logged');
  end;
end;

begin
  if ParamStr(1) = 'child' then
    RunChild
  else
  begin
    TestsBegin('FastMM5 lock timeout of the block walk and the leak check (issue #113)');
    RunChildProcess(True);
    RunChildProcess(False);
    TestsEnd;
  end;
end.
