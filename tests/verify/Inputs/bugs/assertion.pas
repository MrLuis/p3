// The bug: the Assert does not hold for 0
program assertionbug;
procedure Assertion(n: Integer);
  requires n >= 0;
begin
  Assert(n > 0);
end;
begin
end.
