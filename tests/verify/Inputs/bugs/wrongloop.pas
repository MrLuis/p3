// The bug: the loop stops one early
program wrongloopbug;
function WrongLoop(n: Integer): Integer;
  requires (n > 0) and (n < 100);
  ensures Result = n;
var i: Integer;
begin
  i := 0;
  while i < n - 1 do
    Inc(i);
  WrongLoop := i;
end;
begin
end.
