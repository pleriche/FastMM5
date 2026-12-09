# FastMM5 test suite

Console test programs for FastMM5, plus a script that builds and runs them.

Each test is a standalone console application that exits with **0 when every
check passed** and with the number of failed checks otherwise, so the suite
needs no test framework and plugs into any CI step that looks at exit codes.

## Running

```powershell
pwsh -File RunTests.ps1                  # newest installed compiler, Win32 and Win64
pwsh -File RunTests.ps1 -AllCompilers    # every installation that was found
pwsh -File RunTests.ps1 -Only 23.0       # one specific installation
pwsh -File RunTests.ps1 -Platforms Win32 # one platform only
pwsh -File RunTests.ps1 -Quick           # shorter stress runs (for a quick check)
pwsh -File RunTests.ps1 -PurePascal      # build FastMM5 without assembler (its Pascal code paths)
pwsh -File RunTests.ps1 -VerboseOutput   # print the full output of every test
pwsh -File RunTests.ps1 -ListCompilers   # only report what was found, run nothing
pwsh -File RunTests.ps1 -TimeoutSeconds 600  # time limit per test run (default 300, 0 = none)
```

A test run that does not finish within the time limit is killed and counted as
failed, with the last lines of its output, so a deadlock or a crash dialog fails
the run instead of hanging it.

`-PurePascal` builds every test (and test library) with `-DPurePascal`, so that
FastMM5 uses its Pascal code instead of its assembler. That is the code Windows on
ARM (Arm64EC) builds always use, so on an x86 machine this is the way to test it.
The output and the summary then show the targets as "Win32 PurePascal" and
"Win64 PurePascal". To test both, run the script twice.

Nothing needs to be configured: the installed Delphi versions are read from the
registry (and from `%EmbarcaderoRoot%` if that is set), and the newest one is
used. `-ListCompilers` shows what was found, with the compiler version of each,
which is the number the `CompilerVersion` guards in the sources refer to:

```
Delphi installations found (* = selected):
  * 23.0 (compiler version 29)  C:\Program Files (x86)\Embarcadero\Studio\23.0
    22.0 (compiler version 28)  C:\Program Files (x86)\Embarcadero\Studio\22.0
```

To pin the list instead - other install locations, a specific set of versions, or
a machine where the registry cannot be read - put a `CompilerPaths.txt` next to
the script with one installation root per line. All entries in it are used, so
this doubles as "run against exactly these". The file is in `.gitignore`, so a
local setup never shows up as a change.

```
# One Delphi installation root per line, optionally "Name = Path".
# The name is what -Only matches; without one the folder name is used.
Athens  = C:\Program Files (x86)\Embarcadero\Studio\23.0
%ProgramFiles(x86)%\Embarcadero\Studio\22.0
```

The exit code of the script is the number of failed test runs.

A single test can also be built and run by hand:

```
dcc32 -B -U..;<lib\win32\release> -NSSystem;System.Win;Winapi;Vcl FastMM5Test_DebugMode.dpr
FastMM5Test_DebugMode.exe
```

Compile from within the `Tests` directory - older compilers resolve the
`in 'FastMM_TestUtils.pas'` clause relative to the current directory.

`FastMM5Test_StackTraces` also needs the debug support library. The script
builds it from `FullDebugMode DLL` for each target, with `-DModuleAndOffsetOnly`
so that the JCL is not needed, into a `DebugSupportLibrary` directory of its own
(so that the other tests do not load it when they enter debug mode), and passes
its path to the test. Run by hand, the test takes the path as its parameter, or
loads the library by its default name.

`FastMM5Test_LastError` needs `FastMM5Test_LastErrorLibrary`, a library with
FastMM5 as its own memory manager. The script builds it from the `.dpr` of that
name in this directory, like a test, and passes its path to the test. Run by
hand, build the library the same way and pass its path as the parameter.

`FastMM5Test_EarlyDebugMode` is built with
`-DFastMM_DisableAutomaticInstall` as well (the `defines` of its entry in the
script), so that it can enter debug mode before it installs FastMM5. Built by
hand without that define, FastMM5 is already installed when the test starts,
and the test fails.

## The tests

| Program | What it covers |
|---|---|
| `FastMM5Test_DebugMode.dpr` | Smoke test: entering and leaving debug mode, allocating, writing, reallocating and freeing in both modes, and the allocated byte count returning to its starting value. |
| `FastMM5Test_SizeClasses.dpr` | Every size class from 1 byte to 2 MB, plus reallocations across the class boundaries, each verified by a size dependent fill pattern. |
| `FastMM5Test_UsagePerSizeClass.dpr` | Churns each size class in turn and asserts that nothing stays allocated and that the committed address space does not keep growing from phase to phase. |
| `FastMM5Test_ModeTransition.dpr` | The contract of the debug and erase mode switches (issue #85): the nesting counter follows the calls, not their success, so a failed Begin still has to be balanced with an End. Guards against the "roll back on failure" idea, which drives the counter negative under correct usage. |
| `FastMM5Test_EraseModes.dpr` | The erase modes: while active, every block handed out is filled with $90 and every block given back with $80, including the blocks ReallocMem allocates and frees when it moves a block. Also checks that in place resizes stay in place, and runs random reallocations across all size classes with both modes active, verifying that no data is lost. Parameter: the number of iterations of the random reallocations. |
| `FastMM5Test_DoubleFree.dpr` | Double free handling (issue #73): the second free must be rejected *and* must leave the pending free list intact, in particular without the block ending up pointing at itself. Uses a walker thread that sleeps on the block under test to force the pending free path deterministically, and checks that both frees did take that path. Parameter: the block size. The script runs it with a small (2000), a medium (50000) and a large (1000000) block, since each size class has its own double free guard. |
| `FastMM5Test_ScanCoverage.dpr` | `FastMM_ScanDebugBlocksForCorruption` must detect a corrupted header checksum, an overrun into the debug footer and a write into a freed block - for small, medium and large blocks (issue #102, where the small block cases silently stopped being detected). |
| `FastMM5Test_ScanRace.dpr` | The other direction: while threads churn small debug blocks, a scanning thread must not report corruption that is not there, and must not crash. |
| `FastMM5Test_ScanHeaderBounds.dpr` | Corrupts the size fields in the debug header (`UserSize`, `StackTraceEntryCount`), which is what decides where the scan reads. Each case must produce a clean corruption report rather than an access violation. |
| `FastMM5Test_LeakCheckTimeout.dpr` | Threads that never release the locks of small block managers (in a library, threads that `ExitProcess` ended while they held the locks) must not make a walk, or the leak check at shutdown, wait the lock timeout once for every span or every manager: the lock timeout is the total time that a walk waits for locks. The leak check must also report that it skipped blocks (issue #113). The test suspends two threads while each holds the lock of a manager with many spans, and checks that a walk takes one lock timeout in total. It then runs itself as a child process, to time the leak check at shutdown and read the leak summary it logs: once with another leak, which the leak check finds (the summary must contain `FastMM_MemoryLeakSummaryMessage_IncompleteWarning`), and once without (`FastMM_MemoryLeakCheckIncompleteMessage` must be logged instead). No parameters. |
| `FastMM5Test_LeakCheckBadHeader.dpr` | A leaked debug block whose header was overwritten (by an underrun of the block, for example) must not make the leak check at shutdown fail or read past the block (issue #113): the leak check reports it as the block that contains it, without its debug information. The test runs itself as a child process that leaks an intact small debug block, a small one with a 4 byte underrun, a small one with a stack trace entry count of 255 and a medium one with an overwritten user size, and checks that the process exits normally and that the leak check reports the intact block with its user size and debug information, and the others with the size of the whole block and without debug information. No parameters. |
| `FastMM5Test_StateSizeClasses.dpr` | `FastMM_GetMemoryManagerState` must count every small block, and its span, under its own size class, also after `FastMM_EnterMinimumAddressAlignment` has left that size class out of the allocation request lookup (issue #113). The test allocates blocks of the 48 byte size class, raises the minimum alignment to 64 bytes, and checks that the state still counts those blocks and their spans under the 48 byte class, and not under the 64 byte class. No parameters. |
| `FastMM5Test_MultiThreadStress.dpr` | Multithreaded allocation stress with optional cross thread frees through a lock free mailbox; asserts content integrity (also of the blocks that are freed by another thread, which are checked before they are freed) and the closing balance. Parameters: `Threads Iterations MaxBlockSize DebugMode CrossThreadFree`. The script runs it in debug mode, in normal mode, and in normal mode with blocks of up to 1 MB, so that large blocks (larger than about 546 KB) are included. |
| `FastMM5Test_StackTraces.dpr` | The raw and frame based stack traces of the debug support library must report a known call chain in order, and FastMM5 must record it in the allocation and free stack traces of a debug block. Run from a callback of a system library and from a routine whose local buffer still holds the return addresses of earlier calls, the call chain must be followed by exactly its callers, both in the library's stack traces and in FastMM5's (the 32-bit raw stack trace used to report the stale return addresses too). The 64-bit build is based above 4GB and also checks that the stack trace includes the system library frames, both of which the 64-bit raw stack trace used to miss. Parameter: the path of the debug support library. |
| `FastMM5Test_LastError.dpr` | `GetMem`, `ReallocMem` and `FreeMem` must not change the last error code, for small, medium and large blocks, on the main thread and on a new thread (whose first small block allocation assigns it a small block arena). Runs in the program and in `FastMM5Test_LastErrorLibrary`, a library with FastMM5 as its own memory manager: with the classic compilers a library reads a threadvar through `TlsGetValue`, which resets the last error code, so this is where the Pascal code (`-PurePascal`) needs care. The library is then unloaded while a thread that used it is still running, and the thread must end normally: FastMM5 uses fiber local storage to notice threads ending, and must free its slot when the library is unloaded. The check itself is in `FastMM5Test_LastErrorCheck.pas`. Parameter: the path of the library. |
| `FastMM5Test_StrategySwitch.dpr` | Only `mmosOptimizeForSpeed` switches small block arena affinity on, and only outside debug mode. The strategy may be changed, and debug mode entered and left, by any thread at any time. The main thread switches between the three strategies about every 100 microseconds, enters or leaves debug mode on every 16th switch, and changes the number of small block arenas (`FastMM_SetSmallBlockArenaCount`) on every 8th, from 1 up to the maximum and back to 1, while worker threads allocate, reallocate and free small and medium blocks with a size dependent fill pattern, and a spawner thread keeps starting short lived threads (which are assigned arenas and counted, and end again). Asserts that the default number of small block arenas is `CFastMM_DefaultSmallBlockArenaCount`, that `FastMM_SetSmallBlockArenaCount` limits the number to the range 1 to `CFastMM_MaxSmallBlockArenaCount`, that changing the strategy leaves the number as it is, that every block keeps its content, that the allocated byte count returns to its starting value, that the TLS slot FastMM5 allocated at startup is kept while the strategy changes (the Pascal code has no TLS slot, so that check holds trivially with `-PurePascal`), and that in debug mode a thread reuses the small block spans another thread emptied, instead of filling new ones in an arena of its own. Parameters: `DurationMilliseconds WorkerThreads`. The script runs it for 5 seconds with 8 workers, 1 second with `-Quick`. |
| `FastMM5Test_EarlyDebugMode.dpr` | An application that installs FastMM5 itself (`FastMM_DisableAutomaticInstall`) may enter debug mode before it calls `FastMM_Initialize`. Asserts that FastMM5 is then installed in debug mode with `mmosOptimizeForSpeed`, and that small block arena affinity is off from the start:  a thread reuses the small block spans another thread emptied, instead of filling new ones in an arena of its own (the check in `FastMM5Test_DebugModeSpanReuse.pas`, which `FastMM5Test_StrategySwitch` runs too). `FastMM5Test_EarlyDebugModeInit.pas` enters debug mode and installs FastMM5 in its initialization section, before `SysUtils` allocates anything. (A test whose name contains "install" or "setup" would need elevation:  Windows takes it for an installer.) No parameters. |

`FastMM_TestUtils.pas` holds the shared scaffolding: the assertions, the failure
counter and the exit code convention. It also silences message boxes and the
event log file, because several tests corrupt blocks on purpose and a modal
dialog would hang an unattended run.

## Notes for writing further tests

Two things cost time to work out and are easy to trip over again:

* **Corrupting a *freed* small block is not observable.** The block sits in the
  debug free queue and is a candidate for the next allocation of that size. When
  the scan reports the corruption it raises an exception, and raising allocates
  the exception object - which hands out exactly that block, so the corruption is
  detected again while an exception is already in flight and the process dies
  before any handler runs. That is the memory manager doing its job; the test
  simply cannot see it. Use medium or large blocks for freed block cases.
* **A corruption test that uses a large block proves nothing about small
  blocks.** The walk treats the three size classes differently, which is exactly
  how issue #102 stayed unnoticed. Every corruption test here therefore runs
  across all three classes.

## Compiler support

The tests build with Delphi XE3 and later, matching FastMM5 itself. Verified on
Win32 and Win64 with Delphi 11.3 Alexandria: 42 of 42 runs pass. Earlier versions
of the suite were also verified with Delphi 10 Seattle, 12.3 Athens and 13.1.

Only the Embarcadero era versions are found automatically, since those are the
ones that register themselves under `Embarcadero\BDS`. Anything older can be
listed in `CompilerPaths.txt`.

The version guards in the sources (`{$if CompilerVersion >= ...}`) are there so
that the same files also work in forks that support older compilers; on XE3 and
later they are inert.
