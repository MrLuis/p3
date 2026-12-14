{$heapstats debug}
program freedfree;
uses sysutils;
type TThing = class(TObject) x: longint; end;
var o: TThing;
begin
  o := TThing.Create;
  o.Free;
  writeln('freed once');
  o.Free;
  writeln('not reached');
end.
