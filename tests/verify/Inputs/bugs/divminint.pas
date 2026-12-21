// The bug: the lowest Integer div -1 overflows
program divminintbug;
function DivMinInt(a, b: Integer): Integer;
  requires b <> 0;
begin
  DivMinInt := a div b;
end;
begin
end.
