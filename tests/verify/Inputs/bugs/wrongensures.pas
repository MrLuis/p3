// The bug: true except at the limit
program wrongensuresbug;
function WrongEnsures(n: Integer): Integer;
  requires (n >= 0) and (n <= 10);
  ensures Result > n;
begin
  if n < 10 then
    WrongEnsures := n + 1
  else
    WrongEnsures := n;
end;
begin
end.
