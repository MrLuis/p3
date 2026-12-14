program negsize;
uses sysutils;
var p: pointer; n: int64;
begin
  unsafe
    GetMem(p, 0);
    writeln('getmem 0: ', p <> nil);
    FreeMem(p);
    p := nil;
    ReallocMem(p, 0);
    ReallocMem(p, 8);
    ReallocMem(p, 0);
    writeln('realloc 0: ', p = nil);
    n := -1;
    GetMem(p, n);
  end;
  writeln('not reached');
end.
