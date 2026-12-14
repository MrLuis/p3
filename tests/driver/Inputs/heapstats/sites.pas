{$heapstats debug}
program sites;
uses sysutils;
type TThing = class(TObject) x: longint; end;
var keep: pointer; thing: TThing;
procedure LeakOne;
begin
  unsafe GetMem(keep, 24); end;
end;
procedure LeakTwo;
begin
  thing := TThing.Create;
  LeakOne;
end;
begin
  LeakTwo;
  writeln('done');
end.
