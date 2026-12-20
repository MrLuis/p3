// The bug: the callee changes the global record
program recglobal;
type TPoint = record x: Integer; end;
var g: TPoint;

procedure Zero;
  modifies g;
  ensures g.x = 0;
begin
  g.x := 0;
end;

procedure RecGlobal;
  modifies g;
  ensures g.x = old(g.x);
begin
  Zero;
end;

begin
end.
