// The bug: a typed constant keeps its value: the second call gives 2
program typedconstbug;
function TypedConst: Integer;
  ensures Result = 1;
const n: Integer = 0;
begin
  n := n + 1;
  TypedConst := n;
end;
begin
end.
