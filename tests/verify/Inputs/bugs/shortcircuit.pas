// The bug: the division is evaluated first
program shortcircuitbug;
function ShortCircuit(a, b: Integer): Boolean;
  requires (a >= 0) and (b >= 0);
begin
  ShortCircuit := (a div b > 0) and (b <> 0);
end;
begin
end.
