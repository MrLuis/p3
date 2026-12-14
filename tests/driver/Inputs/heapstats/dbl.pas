{$heapstats debug}
program dbl;
uses sysutils;
var p: pointer;
begin
  unsafe
    GetMem(p, 100);
    FreeMem(p);
    writeln('freed once');
    FreeMem(p);
  end;
  writeln('not reached');
end.
