// The bug: the square of a large number overflows
program squarebug;
function Square(a: Integer): Integer;
  requires a >= 0;
begin
  Square := Sqr(a);
end;
begin
end.
