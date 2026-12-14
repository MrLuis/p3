{$heapstats debug}
program overrun;
uses sysutils;
var p: pointer; c: PChar;
begin
  unsafe
    GetMem(p, 10);
    c := PChar(p);
    c[9] := 'a';
    FreeMem(p);
    writeln('inside the block: fine');
    GetMem(p, 10);
    c := PChar(p);
    c[10] := 'b';
    FreeMem(p);
  end;
  writeln('not reached');
end.
