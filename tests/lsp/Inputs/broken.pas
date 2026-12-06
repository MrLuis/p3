program broken;
var count: integer;
procedure bump(n: integer);
begin
  count := count + n
end;
begin
  bump(1);
  count := ;
  bump(2);
  writeln(count)
end.
