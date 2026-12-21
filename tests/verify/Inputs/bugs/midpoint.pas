// The bug: (lo + hi) overflows for a valid pair
program midpointbug;
function Midpoint(lo, hi: Integer): Integer;
  requires (lo >= 0) and (lo <= hi);
begin
  Midpoint := (lo + hi) div 2;
end;
begin
end.
