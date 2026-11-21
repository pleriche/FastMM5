{Used by FastMM5Test_EarlyDebugMode:  enters debug mode, and then installs FastMM5, in its initialization section.

 It must come right after FastMM5 in the uses clause of the program, before any unit that allocates memory in its
 initialization section (such as SysUtils):  FastMM5 can only be installed while nothing has been allocated through
 the default memory manager.  The program is built with FastMM_DisableAutomaticInstall, so FastMM5 does not install
 itself.  It is not uninstalled either (FastMM_Finalize is not called), but stays installed until the process ends.}

unit FastMM5Test_EarlyDebugModeInit;

interface

var
  {What FastMM_EnterDebugMode returned:  False, since FastMM5 was not installed yet.}
  GEnterDebugModeResult: Boolean;
  {What FastMM_Initialize returned.}
  GInitializeResult: Boolean;

implementation

uses
  FastMM5;

initialization
  GEnterDebugModeResult := FastMM_EnterDebugMode;
  GInitializeResult := FastMM_Initialize;
end.
