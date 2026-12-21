// The bug: a[9]
program arrindex;
type TArr = array[1..8] of Integer;

procedure ArrIndex(var a: TArr);
var k: Integer;
begin
  for k := 1 to 8 do
    a[k + 1] := 0;
end;

begin
end.
