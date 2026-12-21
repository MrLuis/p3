// The bug: Exit leaves before the ensures is true
program earlyexitbug;
function EarlyExit(n: Integer): Integer;
  ensures Result >= 0;
begin
  if n < -5 then
    Exit(n);
  EarlyExit := 0;
end;
begin
end.
