// The bug: the loop writes every element
program arrforget;
type TArr = array[1..8] of Integer;

procedure ArrForget(var a: TArr);
  requires a[1] = 7;
  ensures a[1] = 7;
var i: Integer;
begin
  for i := 1 to 8 do
    a[i] := 0;
end;

begin
end.
