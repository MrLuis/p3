// The bug: the callee changes the field
program reccall;
type TPoint = record x, y: Integer; end;

procedure Clear(var p: TPoint);
  ensures p.x = 0;
begin
  p.x := 0;
end;

procedure RecCall;
var a: TPoint;
begin
  a.x := 5;
  Clear(a);
  Assert(a.x = 5);
end;

begin
end.
