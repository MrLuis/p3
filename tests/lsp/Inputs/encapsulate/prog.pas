program prog;

uses shapes;

var
  c: TCounter;

procedure Show(var n: string);
begin
  writeln(n);
end;

begin
  c := TCounter.Create;
  c.count := 3;
  c.Bump;
  writeln(c.count, c.Twice);
  Show(c.name);
end.
