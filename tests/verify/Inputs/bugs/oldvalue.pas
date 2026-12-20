// The bug: old(n) is the value before, not after
program oldvaluebug;
procedure OldValue(var n: Integer);
  requires (n >= 0) and (n < 10);
  ensures n = old(n);
begin
  Inc(n);
end;
begin
end.
