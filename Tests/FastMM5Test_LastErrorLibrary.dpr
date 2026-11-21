{A library with FastMM5 as its own memory manager, for FastMM5Test_LastError.  It exports the check of
 FastMM5Test_LastErrorCheck, so that the check runs with this library's memory manager.}

library FastMM5Test_LastErrorLibrary;

uses
  FastMM5,
  FastMM5Test_LastErrorCheck in 'FastMM5Test_LastErrorCheck.pas';

exports
  CountLastErrorChanges;

begin
end.
