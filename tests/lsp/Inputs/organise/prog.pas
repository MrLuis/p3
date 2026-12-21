program prog;
{$modeswitch typehelpers}

uses ubeta, sysutils, ualpha, uinit, uhelp, math;

var
  n: longint;
begin
  n := 4;
  writeln(Alpha + Beta, n.Twice);
end.
