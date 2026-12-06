program app;
uses shapes;
var
  s: TShape;
  p: TPoint;
  c: TColor;

procedure Show(const Title: string; Count: integer);
var
  line: string;
begin
  line := Title;
  writeln(line, Count);
end;

begin
  s := TShape.Create('x');
  p.X := Add(1, 2);
  c := Green;
  Show('a', 1);
  writeln(s.Name, p.X, s.Area);
end.
