// The bug: one branch gives no result
program noresultbug;
function NoResult(n: Integer): Integer;
  ensures Result = 1;
begin
  if n > 0 then
    NoResult := 1;
end;
begin
end.
