// The bug: a loop that does not run says nothing about what follows
program emptyforbug;
procedure EmptyFor(n: Integer);
  requires n = 0;
var k, t: Integer;
begin
  t := 0;
  for k := 0 downto 1 do
    t := 3;
  Assert(t = 3);
end;
begin
end.
