{Shared by FastMM5Test_LastError and FastMM5Test_LastErrorLibrary:  counts how often GetMem, ReallocMem and FreeMem
 change the last error code.  It uses whichever memory manager the module it is linked into has.}

unit FastMM5Test_LastErrorCheck;

interface

type
  {The number of calls after which the last error code had changed.}
  TLastErrorChanges = record
    GetMemChanges: Integer;
    ReallocMemChanges: Integer;
    FreeMemChanges: Integer;
  end;

{Allocates, reallocates and frees AIterations blocks, setting the last error code to a different value before each
 call and counting the calls after which it had changed.  Most blocks are small blocks, every 8th is a medium block and
 every 64th a large block (large blocks are slow to allocate), and the reallocations move blocks between the classes.}
procedure CountLastErrorChanges(AIterations: Integer; var AChanges: TLastErrorChanges); stdcall;

implementation

uses
  {$if CompilerVersion >= 23}Winapi.Windows{$else}Windows{$ifend};

const
  {A value that no API call sets, so that a change cannot go unnoticed.}
  CFirstLastErrorValue = $5EC00000;

function GetBlockSize(AIteration: Integer): Integer;
begin
  if AIteration and 63 = 0 then
    Result := 600000 + (AIteration and 4095)
  else if AIteration and 7 = 0 then
    Result := 3000 + (AIteration and 65535)
  else
    Result := 8 + (AIteration and 1023);
end;

procedure CountLastErrorChanges(AIterations: Integer; var AChanges: TLastErrorChanges);
var
  i: Integer;
  LPointer: Pointer;
  LValue: Cardinal;
begin
  AChanges.GetMemChanges := 0;
  AChanges.ReallocMemChanges := 0;
  AChanges.FreeMemChanges := 0;
  for i := 1 to AIterations do
  begin
    LValue := CFirstLastErrorValue + Cardinal(i) * 4;

    SetLastError(LValue);
    GetMem(LPointer, GetBlockSize(i));
    if GetLastError <> LValue then
      Inc(AChanges.GetMemChanges);

    SetLastError(LValue + 1);
    ReallocMem(LPointer, GetBlockSize(i * 7 + 3));
    if GetLastError <> LValue + 1 then
      Inc(AChanges.ReallocMemChanges);

    SetLastError(LValue + 2);
    FreeMem(LPointer);
    if GetLastError <> LValue + 2 then
      Inc(AChanges.FreeMemChanges);
  end;
end;

end.
