// The bug: b keeps the value a had
program reccopy;
type TPoint = record x, y: Integer; end;

procedure RecCopy;
var a, b: TPoint;
begin
  a.x := 1;
  a.y := 1;
  b := a;
  a.x := 2;
  Assert(b.x = 2);
end;

begin
end.
