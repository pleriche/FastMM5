{Regression test for the leak check at shutdown with a leaked debug block whose header was overwritten (issue #113,
 item 2).

 The flags, the user size and the stack trace entry count in a debug block header say what the block is, where its user
 data ends and where its stack traces are.  An underrun of the block or an overrun of the preceding block can overwrite
 them.  The leak check at shutdown used to log a leaked block through its header regardless:  With the flags
 overwritten FastMM_BlockMaximumUserBytes raised an invalid pointer error ("Runtime error 204"), and with the user size
 or the stack trace entry count overwritten the leak detail read past the block.  Either way the leak report was lost.
 A leaked debug block whose header checksum is wrong is now reported as the block that contains it, without its debug
 information.

 The program runs itself as a child process, with the leak detail and summary logged to a file.  The child process
 leaks an intact small debug block and three debug blocks with an overwritten header:  A small block with a 4 byte
 underrun (which overwrites the flags and the stack trace entry count), a small block with a stack trace entry count of
 255 (too many for its footer to fit) and a medium block with a user size of $30000000.  The child process must finish
 normally, and the log must report the intact block with its user size and debug information, and each of the others
 with the size of the whole block and without debug information.

 No parameters.  (The child process gets "child" and the path of the log file.)}

program FastMM5Test_LeakCheckBadHeader;

{$APPTYPE CONSOLE}

uses
  FastMM5,
  {$if CompilerVersion >= 23}Winapi.Windows, System.SysUtils, System.Classes{$else}Windows, SysUtils, Classes{$ifend},
  FastMM_TestUtils in 'FastMM_TestUtils.pas';

const
  CSmallBlockSize = 100;
  CMediumBlockSize = 50000;
  {The overwritten user size:  Larger than any block in the test.}
  COverwrittenUserSize = $30000000;
  CChildTimeoutMilliseconds = 60000;
  CLeakDetailPrefix = 'A memory block has been leaked. The size is: ';
  CDebugInfoText = 'This block was allocated on';

function Header(APointer: Pointer): PFastMM_DebugBlockHeader;
begin
  Result := PFastMM_DebugBlockHeader(PByte(APointer) - SizeOf(TFastMM_DebugBlockHeader));
end;

function GetTempDirectory: string;
var
  LBuffer: array[0..MAX_PATH] of Char;
begin
  SetString(Result, LBuffer, GetTempPath(Length(LBuffer), LBuffer));
end;

{Returns the number of times that ASubText occurs in AText.}
function CountOccurrences(const ASubText, AText: string): Integer;
var
  LOffset: Integer;
begin
  Result := 0;
  LOffset := Pos(ASubText, AText);
  while LOffset > 0 do
  begin
    Inc(Result);
    LOffset := Pos(ASubText, AText, LOffset + Length(ASubText));
  end;
end;

{Returns the usable size of the block that contains a debug block of the given user size, as the leak check reports a
debug block whose header was overwritten.}
function WholeBlockSize(AUserSize: Integer): NativeInt;
var
  LBlock: Pointer;
begin
  GetMem(LBlock, AUserSize);
  Result := FastMM_BlockCurrentUserBytes(Header(LBlock));
  FreeMem(LBlock);
end;

{The child process:  Leaks the blocks, for the leak check at shutdown, which logs to the file given as the second
parameter.}
procedure RunChild;
var
  LIntactBlock, LUnderrunBlock, LStackTraceEntryCountBlock, LUserSizeBlock: Pointer;
begin
  TestsBegin('FastMM5 leak check with overwritten debug block headers (child process)');

  Check(FastMM_EnterDebugMode, 'FastMM_EnterDebugMode succeeds');

  GetMem(LIntactBlock, CSmallBlockSize);
  FillChar(LIntactBlock^, CSmallBlockSize, 0);

  GetMem(LUnderrunBlock, CSmallBlockSize);
  PInteger(PByte(LUnderrunBlock) - SizeOf(Integer))^ := 100;

  GetMem(LStackTraceEntryCountBlock, CSmallBlockSize);
  Header(LStackTraceEntryCountBlock).StackTraceEntryCount := 255;

  GetMem(LUserSizeBlock, CMediumBlockSize);
  Header(LUserSizeBlock).UserSize := COverwrittenUserSize;

  FastMM_SetEventLogFilename(PWideChar(ParamStr(2)));
  FastMM_LogToFileEvents := [mmetUnexpectedMemoryLeakDetail, mmetUnexpectedMemoryLeakSummary];

  TestsEnd;
end;

{Runs the child process, and checks that it finished normally and that its leak check reported the leaks.}
procedure CheckLeakCheck(AWholeSmallBlockSize, AWholeMediumBlockSize: NativeInt);
var
  LLogFile, LCommandLine, LLog: string;
  LStartupInfo: TStartupInfo;
  LProcessInfo: TProcessInformation;
  LExitCode: Cardinal;
  LFinished: Boolean;
  LLines: TStringList;
begin
  Section('The leak check at shutdown');

  LLogFile := Format('%sFastMM5Test_LeakCheckBadHeader_%d.txt', [GetTempDirectory, GetCurrentProcessId]);
  DeleteFile(LLogFile);

  {CreateProcess may write to the command line, so it must not be shared.}
  LCommandLine := Format('"%s" child "%s"', [ParamStr(0), LLogFile]);
  UniqueString(LCommandLine);

  {The child process writes its checks to the same output.}
  FillChar(LStartupInfo, SizeOf(LStartupInfo), 0);
  LStartupInfo.cb := SizeOf(LStartupInfo);
  LStartupInfo.dwFlags := STARTF_USESTDHANDLES;
  LStartupInfo.hStdInput := GetStdHandle(STD_INPUT_HANDLE);
  LStartupInfo.hStdOutput := GetStdHandle(STD_OUTPUT_HANDLE);
  LStartupInfo.hStdError := GetStdHandle(STD_ERROR_HANDLE);

  if not CreateProcess(nil, PChar(LCommandLine), nil, nil, True, 0, nil, nil, LStartupInfo, LProcessInfo) then
  begin
    Fail(Format('the child process starts (error %d)', [GetLastError]));
    Exit;
  end;
  CloseHandle(LProcessInfo.hThread);

  LFinished := WaitForSingleObject(LProcessInfo.hProcess, CChildTimeoutMilliseconds) = WAIT_OBJECT_0;
  if not LFinished then
  begin
    TerminateProcess(LProcessInfo.hProcess, 1);
    WaitForSingleObject(LProcessInfo.hProcess, 10000);
  end;
  LExitCode := 1;
  GetExitCodeProcess(LProcessInfo.hProcess, LExitCode);
  CloseHandle(LProcessInfo.hProcess);

  Check(LFinished, 'the child process finishes');
  Check(LExitCode = 0, Format('the child process exits normally, after its leak check (exit code %d)', [LExitCode]));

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

  CheckEqualsInt(4, CountOccurrences(CLeakDetailPrefix, LLog), 'the leak detail reports the four leaked blocks');
  CheckEqualsInt(1, CountOccurrences(Format('%s%d'#13#10, [CLeakDetailPrefix, CSmallBlockSize]), LLog),
    Format('the leak detail reports the intact block with its user size, %d', [CSmallBlockSize]));
  CheckEqualsInt(1, CountOccurrences(CDebugInfoText, LLog),
    'the leak detail reports debug information for the intact block only');
  CheckEqualsInt(2, CountOccurrences(Format('%s%d'#13#10, [CLeakDetailPrefix, AWholeSmallBlockSize]), LLog),
    Format('the leak detail reports the two small blocks with an overwritten header with the size of the whole block, '
    + '%d', [AWholeSmallBlockSize]));
  CheckEqualsInt(1, CountOccurrences(Format('%s%d'#13#10, [CLeakDetailPrefix, AWholeMediumBlockSize]), LLog),
    Format('the leak detail reports the medium block with an overwritten header with the size of the whole block, %d',
    [AWholeMediumBlockSize]));
  Check(Pos('This application has leaked memory.', LLog) > 0, 'the leak summary is logged');
end;

var
  GWholeSmallBlockSize, GWholeMediumBlockSize: NativeInt;

begin
  if ParamStr(1) = 'child' then
  begin
    RunChild;
    Exit;
  end;

  TestsBegin('FastMM5 leak check with overwritten debug block headers (issue #113)');

  {The child process leaks debug blocks of the same sizes, so the blocks that contain them have these sizes.}
  Check(FastMM_EnterDebugMode, 'FastMM_EnterDebugMode succeeds');
  GWholeSmallBlockSize := WholeBlockSize(CSmallBlockSize);
  GWholeMediumBlockSize := WholeBlockSize(CMediumBlockSize);
  Check(FastMM_ExitDebugMode, 'FastMM_ExitDebugMode succeeds');

  CheckLeakCheck(GWholeSmallBlockSize, GWholeMediumBlockSize);

  TestsEnd;
end.
