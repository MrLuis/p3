// The bug: b may be 0
program divzerobug;
function DivZero(a, b: Integer): Integer;
  requires (a >= 0) and (b >= 0);
begin
  DivZero := a div b;
end;
begin
end.
