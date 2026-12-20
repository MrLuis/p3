// The bug: a and b are one record
program recboth;
type TPoint = record x: Integer; end;

procedure Both(var a: TPoint; const b: TPoint);
  requires b.x = 1;
  ensures b.x = 1;
begin
  a.x := 0;
end;

procedure RecBoth;
var p: TPoint;
begin
  p.x := 1;
  Both(p, p);
end;

begin
end.
