{Debug mode entered before FastMM5 is installed.

 An application that installs FastMM5 itself (FastMM_DisableAutomaticInstall) may enter debug mode first.
 FastMM_EnterDebugMode then only counts the request, and FastMM_Initialize installs the debug mode entry points.
 Small block arena affinity must be off from the start, as it is when debug mode is entered later:  Debug mode never
 frees small block spans, so with affinity every arena would keep the spans that its threads filled.

 What is asserted:  FastMM5 is installed in debug mode, with the optimization strategy mmosOptimizeForSpeed, and a
 thread reuses the small block spans that another thread has emptied, instead of filling new ones in an arena of its
 own (FastMM5Test_DebugModeSpanReuse).  Debug mode can then be left.

 Built with FastMM_DisableAutomaticInstall (RunTests.ps1 passes it).  FastMM5Test_EarlyDebugModeInit enters debug mode
 and installs FastMM5 in its initialization section, before SysUtils allocates anything.  The name has no "install" or
 "setup" in it:  Windows takes a program with such a name for an installer, and will only start it elevated.

 Parameters:  none}

program FastMM5Test_EarlyDebugMode;

{$APPTYPE CONSOLE}

uses
  FastMM5,
  FastMM5Test_EarlyDebugModeInit in 'FastMM5Test_EarlyDebugModeInit.pas',
  {$if CompilerVersion >= 23}System.SysUtils{$else}SysUtils{$ifend},
  FastMM_TestUtils in 'FastMM_TestUtils.pas',
  FastMM5Test_DebugModeSpanReuse in 'FastMM5Test_DebugModeSpanReuse.pas';

begin
  TestsBegin('FastMM5 debug mode entered before installation');

  Section('Installation');
  Info(Format('FastMM_EnterDebugMode before installation returned %s', [BoolToStr(GEnterDebugModeResult, True)]));
  Check(GInitializeResult, 'FastMM_Initialize installed FastMM5');
  Check(FastMM_GetInstallationState = mmisInstalled, 'FastMM5 is the memory manager');
  Check(FastMM_DebugModeActive, 'debug mode is active');
  Check(FastMM_GetCurrentOptimizationStrategy = mmosOptimizeForSpeed,
    'the optimization strategy is mmosOptimizeForSpeed');

  Section('Arena affinity is off');
  CheckDebugModeThreadsReuseSpans;

  Section('Leaving debug mode');
  Check(FastMM_ExitDebugMode, 'FastMM_ExitDebugMode succeeds');
  Check(not FastMM_DebugModeActive, 'debug mode is no longer active');

  TestsEnd;
end.
