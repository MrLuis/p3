program main;
uses shapes, math;
var
  sq: TSquare;
  total: double;
  c: TColor;
begin
  sq := TSquare.Create('sq');
  sq.Side := 2;
  total := sq.Area + Twice(3) + Power(2, 3);
  c := Green;
  writeln(sq.Describe('x'), ' ', total:0:1, ' ', sq.Name);
end.
