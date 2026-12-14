{$heapstats debug}
program interior;
uses sysutils;
var p: pointer; c: PChar;
begin
  unsafe
    GetMem(p, 100);
    c := PChar(p) + 8;
    FreeMem(c);
  end;
  writeln('not reached');
end.
