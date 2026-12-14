{$heapstats debug}
program scan;
uses sysutils;
var p, q: pointer; c: PChar; mode: string;
begin
  mode := ParamStr(1);
  unsafe
    GetMem(p, 10);
    GetMem(q, 64);
    c := PChar(p);
    c[9] := 'a';                    { inside the block }
    ScanMemoryPoolForCorruptions;   { nothing wrong }
    writeln('scan 1 fine');
    if mode = 'over' then
      c[10] := 'b'                  { past the end }
    else if mode = 'after' then begin
      c := PChar(q);
      FreeMem(q);
      c[5] := 'x';                  { into a freed block }
    end;
    ScanMemoryPoolForCorruptions;
    writeln('scan 2 fine');
  end;
end.
