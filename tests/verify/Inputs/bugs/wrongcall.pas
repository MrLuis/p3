// The bug: the callee can fail
program wrongcallbug;
function Half(n: Integer): Integer;
begin
  Half := n div 2;
end;
function WrongCall(n: Integer): Integer;
  ensures Result = n;
begin
  WrongCall := Half(n);
end;
begin
end.
