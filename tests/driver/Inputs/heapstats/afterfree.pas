{$heapstats debug}
program afterfree;
uses sysutils;
var p, q: pointer; c: PChar; i: longint;
begin
  unsafe
    GetMem(p, 64);
    c := PChar(p);
    FreeMem(p);
    c[3] := 'x';
    writeln('written after the free');
    for i := 1 to 6000 do
    begin
      GetMem(q, 16);
      FreeMem(q);
    end;
  end;
  writeln('not reached');
end.
