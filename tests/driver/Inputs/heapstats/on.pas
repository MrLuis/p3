{$heapstats on}
program on;
uses sysutils;
var p: pointer;
begin
  unsafe
    GetMem(p, 1000);
  end;
  writeln(GetFPCHeapStatus.CurrHeapUsed >= 1000);
  unsafe
    FreeMem(p);
  end;
  writeln(GetFPCHeapStatus.CurrHeapUsed);
end.
