// The bug: nor an absolute value
program absolutebug;
function Absolute(a: Integer): Integer;
  ensures Result >= 0;
begin
  Absolute := Abs(a);
end;
begin
end.
