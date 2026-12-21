// The bug: the array is not sorted
program arrrequires;
type TArr = array[1..3] of Integer;

procedure Sorted(const a: TArr);
  requires forall i in 1..2: a[i] <= a[i + 1];
begin
end;

procedure ArrRequires;
var l: TArr;
begin
  l[1] := 2;
  l[2] := 1;
  l[3] := 3;
  Sorted(l);
end;

begin
end.
