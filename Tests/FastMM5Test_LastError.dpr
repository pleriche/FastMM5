{Last error code preservation.

 GetMem, ReallocMem and FreeMem must not change the last error code:  Code such as
   if not SomeApiCall then
     raise Exception.Create('Could not open ' + AFileName + ':  ' + SysErrorMessage(GetLastError));
 allocates between the failing call and GetLastError.

 The check (in FastMM5Test_LastErrorCheck) runs on the main thread and on a new thread.  A new thread is assigned a
 small block arena on its first small block allocation, which goes through a different path.  It runs both in this
 program, and in a library that has FastMM5 as its own memory manager (FastMM5Test_LastErrorLibrary).  In a library
 a threadvar is read through TlsGetValue with the classic compilers, which resets the last error code, so that is where
 the Pascal version of FastMM_GetMem (PurePascal) needs care.

 The library is unloaded while a thread that used it is still running.  FastMM5 uses fiber local storage to notice
 when a thread ends, and Windows calls back into the library when a thread with a value in the library's FLS slot
 ends.  If the library did not free that slot when it is unloaded, the thread would crash when it ends.

 Parameter:  the path of FastMM5Test_LastErrorLibrary.}

program FastMM5Test_LastError;

{$APPTYPE CONSOLE}

uses
  FastMM5,
  {$if CompilerVersion >= 23}Winapi.Windows, System.SysUtils{$else}Windows, SysUtils{$ifend},
  FastMM_TestUtils in 'FastMM_TestUtils.pas',
  FastMM5Test_LastErrorCheck in 'FastMM5Test_LastErrorCheck.pas';

type
  TCountLastErrorChanges = procedure(AIterations: Integer; var AChanges: TLastErrorChanges); stdcall;

  {Shared between the main thread and a check thread.}
  TCheckThreadData = record
    CountLastErrorChanges: TCountLastErrorChanges;
    Changes: TLastErrorChanges;
    {Set by the check thread when the check is done.}
    CheckDoneEvent: THandle;
    {Set by the main thread when the check thread may end.}
    MayEndEvent: THandle;
  end;
  PCheckThreadData = ^TCheckThreadData;

const
  CIterations = 100000;

function CheckThread(AParameter: Pointer): Integer; stdcall;
var
  LPData: PCheckThreadData;
begin
  LPData := AParameter;
  LPData.CountLastErrorChanges(CIterations, LPData.Changes);
  SetEvent(LPData.CheckDoneEvent);
  WaitForSingleObject(LPData.MayEndEvent, INFINITE);
  Result := 0;
end;

procedure CheckNoChanges(const AChanges: TLastErrorChanges; const AWhere: string);
begin
  CheckEqualsInt(0, AChanges.GetMemChanges, AWhere + ':  GetMem keeps the last error code');
  CheckEqualsInt(0, AChanges.ReallocMemChanges, AWhere + ':  ReallocMem keeps the last error code');
  CheckEqualsInt(0, AChanges.FreeMemChanges, AWhere + ':  FreeMem keeps the last error code');
end;

{Starts a thread that runs the check and then waits for MayEndEvent, and waits for the check to be done.  Returns the
 thread handle, or 0 if the thread could not be started.}
function StartCheckThread(var AData: TCheckThreadData; ACountLastErrorChanges: TCountLastErrorChanges): THandle;
var
  LThreadId: Cardinal;
begin
  AData.CountLastErrorChanges := ACountLastErrorChanges;
  {A thread that never runs the check must not pass.}
  AData.Changes.GetMemChanges := -1;
  AData.Changes.ReallocMemChanges := -1;
  AData.Changes.FreeMemChanges := -1;
  AData.CheckDoneEvent := CreateEvent(nil, True, False, nil);
  AData.MayEndEvent := CreateEvent(nil, True, False, nil);
  Result := CreateThread(nil, 0, @CheckThread, @AData, 0, LThreadId);
  Check(Result <> 0, 'the check thread starts');
  if Result <> 0 then
    WaitForSingleObject(AData.CheckDoneEvent, INFINITE);
end;

procedure EndCheckThread(var AData: TCheckThreadData; AThread: THandle);
var
  LExitCode: Cardinal;
begin
  SetEvent(AData.MayEndEvent);
  WaitForSingleObject(AThread, INFINITE);
  GetExitCodeThread(AThread, LExitCode);
  CheckEqualsInt(0, LExitCode, 'the check thread ends normally');
  CloseHandle(AThread);
  CloseHandle(AData.CheckDoneEvent);
  CloseHandle(AData.MayEndEvent);
end;

procedure CheckInThisProgram;
var
  LChanges: TLastErrorChanges;
  LData: TCheckThreadData;
  LThread: THandle;
begin
  Section('In this program');
  CountLastErrorChanges(CIterations, LChanges);
  CheckNoChanges(LChanges, 'main thread');

  LThread := StartCheckThread(LData, CountLastErrorChanges);
  if LThread = 0 then
    Exit;
  CheckNoChanges(LData.Changes, 'new thread');
  EndCheckThread(LData, LThread);
end;

procedure CheckInLibrary(const ALibraryPath: string);
var
  LLibrary: HMODULE;
  LCountLastErrorChanges: TCountLastErrorChanges;
  LChanges: TLastErrorChanges;
  LData: TCheckThreadData;
  LThread: THandle;
begin
  Section('In a library with FastMM5 as its own memory manager');
  if ALibraryPath = '' then
  begin
    Fail('the path of FastMM5Test_LastErrorLibrary is given as the parameter');
    Exit;
  end;

  LLibrary := LoadLibrary(PChar(ALibraryPath));
  Check(LLibrary <> 0, 'the library loads');
  if LLibrary = 0 then
    Exit;
  @LCountLastErrorChanges := GetProcAddress(LLibrary, 'CountLastErrorChanges');
  Check(Assigned(LCountLastErrorChanges), 'the library exports CountLastErrorChanges');
  if not Assigned(LCountLastErrorChanges) then
  begin
    FreeLibrary(LLibrary);
    Exit;
  end;

  LCountLastErrorChanges(CIterations, LChanges);
  CheckNoChanges(LChanges, 'main thread');

  LThread := StartCheckThread(LData, LCountLastErrorChanges);
  if LThread <> 0 then
    CheckNoChanges(LData.Changes, 'new thread');

  {Unload the library while the thread that used it is still running, and then let the thread end.}
  Check(FreeLibrary(LLibrary), 'the library unloads while a thread that used it is still running');
  if LThread <> 0 then
    EndCheckThread(LData, LThread);
end;

begin
  TestsBegin('FastMM5 last error code preservation');
  CheckInThisProgram;
  CheckInLibrary(ParamStr(1));
  TestsEnd;
end.
