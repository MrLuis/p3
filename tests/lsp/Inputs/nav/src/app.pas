program app;
uses shapes;
var
  s: TShape;
  p: TPoint;
  c: TColor;
begin
  s := TShape.Create('x');
  p.X := Add(1, 2);
  c := Green;
  writeln(s.Name, p.X, s.Area);
end.
