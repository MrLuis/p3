program expoff;
uses sysutils;
var a: pointer;
begin
  unsafe GetMem(a, 100); end;
  writeln(RegisterExpectedMemoryLeak(a), ' ', UnregisterExpectedMemoryLeak(a));
  unsafe FreeMem(a); end;
end.
