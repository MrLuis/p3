// The bug: a local that was never assigned
program uninitializedbug;
function Uninitialized(n: Integer): Integer;
  requires (n >= 0) and (n <= 10);
var k: 0..10;
begin
  if n > 0 then
    k := n;
  Uninitialized := 100 div (k + 1);
end;
begin
end.
