// The bug: a[1] is changed; old() inside forall sees the start
program arrold;
type TArr = array[1..4] of Integer;

procedure ArrOld(var a: TArr);
  ensures forall i in 1..4: a[i] = old(a[i]);
var i: Integer;
begin
  i := 1;
  a[i] := 7;
end;

begin
end.
