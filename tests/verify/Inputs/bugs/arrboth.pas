// The bug: a and b are one array
program arrboth;
type TArr = array[1..2] of Integer;

procedure Both(var a: TArr; const b: TArr);
  requires b[1] = 1;
  ensures b[1] = 1;
begin
  a[2] := 0;
end;

procedure ArrBoth;
var l: TArr;
begin
  l[1] := 1;
  Both(l, l);
end;

begin
end.
