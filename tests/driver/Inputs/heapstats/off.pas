program off;
uses sysutils;
var p: pointer;
begin
  unsafe
    GetMem(p, 1000);
  end;
  writeln(GetFPCHeapStatus.CurrHeapUsed);
  unsafe
    FreeMem(p);
  end;
end.
