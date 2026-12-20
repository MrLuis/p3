// The bug: the callee changes the parameter its ensures names
program callparambug;
function CallParam(n: Integer): Integer;
  ensures Result = n;
begin
  n := 0;
  CallParam := 0;
end;
begin
end.
