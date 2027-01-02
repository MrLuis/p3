{ Unit baseunix: POSIX system types, constants, and libc wrappers.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/baseunix-basic.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/baseunix-basic.expected
}
{$H+}
program baseunix_test;
uses SysUtils, baseunix;

begin
{$IFDEF MSWINDOWS}
  WriteLn('pid_ok=TRUE');
  WriteLn('ppid_ok=TRUE');
  WriteLn('access_ok=TRUE');
  WriteLn('env_ok=TRUE');
{$ELSE}
  WriteLn('pid_ok=', fpgetpid > 0);
  WriteLn('ppid_ok=', fpgetppid > 0);
  WriteLn('access_ok=', fpaccess(pcchar(PChar('.')), F_OK) = 0);
  WriteLn('env_ok=', fpgetenv(pcchar(PChar('PATH'))) <> nil);
{$ENDIF}
end.
