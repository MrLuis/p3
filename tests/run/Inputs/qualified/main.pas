program main;
uses shapes, counter;
type
  TTwin = record
    shapes: longint; { a field named like a unit }
  end;
var
  b: shapes.TBox;
  n: longint;
  t: TTwin;
procedure Local;
var
  counter: TTwin; { hides the unit: counter.shapes is a field }
begin
  counter.shapes := 7;
  writeln('hidden: ', counter.shapes);
end;
begin
  b.W := 3;
  b.H := Sides;
  shapes.Count := 10;
  shapes.Bump;
  counter.Count := 20;
  writeln(shapes.Area(b), ' ', shapes.Sides, ' ', shapes.Count, ' ', counter.Count);
  { the same name in two units: the qualifier tells them apart }
  n := shapes.Twice(5);
  writeln(n, ' ', counter.Twice(5), ' ', Twice(5));
  t.shapes := 1;
  writeln(t.shapes);
  Local;
end.
