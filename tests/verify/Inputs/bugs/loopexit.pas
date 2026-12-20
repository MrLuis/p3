// The bug: the invariant holds in the loop, not the ensures after it
program loopexitbug;
function LoopExit(n: Integer): Integer;
  requires (n > 0) and (n < 100);
  ensures Result = n;
var i: Integer;
begin
  for i := 1 to n - 1 do
  begin
    invariant i >= 1;
  end;
  LoopExit := n - 1;
end;
begin
end.
