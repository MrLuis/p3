program main;
{$H+}
uses shapes;
var P: TPoint;
begin
  FillChar(P, SizeOf(P), 0);
  WriteLn(P.ToJson, ' ', F);
end.
