{ SetLength(keep[i], n) and keep[i][j] := x in a loop over an array of dynamic
  arrays: the element access must use keep[i]'s data, not the hoisted data of
  keep (it used to write into keep's own memory).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/dynarray-nested-loop-hoist.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/dynarray-nested-loop-hoist.expected
}
program dynarraynestedloophoist;
{$H+}
type
  TInts = array of Integer;
  TMany = array of TInts;

procedure Run;
var
  keep: TMany;
  i, j, total: Integer;
begin
  SetLength(keep, 4);
  for i := 0 to 3 do
  begin
    SetLength(keep[i], 8);
    keep[i][1] := 10 + i;
    for j := 0 to 7 do
      keep[i][j] := keep[i][j] + j;
  end;
  total := 0;
  for i := 0 to 3 do
    for j := 0 to 7 do
      total := total + keep[i][j];
  WriteLn(keep[3][1], ' ', Length(keep[2]), ' ', total);
end;

begin
  Run;
end.
