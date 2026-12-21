// The bug: Break leaves before the count is complete
program loopbreakbug;
function LoopBreak(n: Integer): Integer;
  requires (n >= 0) and (n < 100);
  ensures Result = n;
var i: Integer;
begin
  i := 0;
  while i < n do
  begin
    invariant (i >= 0) and (i <= n);
    decreases n - i;
    if i = 7 then
      break;
    Inc(i);
  end;
  LoopBreak := i;
end;
begin
end.
