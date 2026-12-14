{$heapstats debug}
program freesites;
uses sysutils;
procedure Make(var p: pointer);
begin
  unsafe GetMem(p, 24); end;
end;
procedure First(p: pointer);
begin
  unsafe FreeMem(p); end;
end;
procedure Second(p: pointer);
begin
  unsafe FreeMem(p); end;
end;
var p: pointer;
begin
  Make(p);
  First(p);
  Second(p);
end.
