// The bug: -1 < q is false: the comparison is unsigned
program qwordcomparebug;
function QWordCompare(i: Integer): Integer;
  requires i = -1;
  ensures Result = 1;
var q: QWord;
begin
  q := 5;
  if i < q then
    QWordCompare := 1
  else
    QWordCompare := 0;
end;
begin
end.
