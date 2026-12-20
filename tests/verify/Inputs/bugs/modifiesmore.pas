// The bug: changes a global its modifies clause does not name
program modifiesmorebug;
var A, B: Integer;
procedure ModifiesMore;
  modifies A;
begin
  B := 1;
end;
begin
end.
