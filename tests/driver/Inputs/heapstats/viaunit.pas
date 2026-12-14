program viaunit;
uses sysutils, counted;
var p: pointer;
begin
  unsafe
    GetMem(p, 1000);
  end;
  writeln(GetFPCHeapStatus.CurrHeapUsed >= 1000);
  unsafe
    FreeMem(p);
  end;
end.
