// The bug: a local that only one path gives a value, then a loop
program loopuninitbug;
procedure LoopUninit(c: Boolean);
var k: 0..10; i: Integer;
begin
  if c then
    k := 1;
  i := 0;
  while i < 3 do
  begin
    invariant i >= 0;
    if i = 5 then
      k := 2;
    Inc(i);
  end;
  i := 100 div (k + 1);
end;
begin
end.
