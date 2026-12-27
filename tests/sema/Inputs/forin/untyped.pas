program untyped;
type
  TNoMove = class end;
  TC = class function GetEnumerator: TNoMove; end;
function TC.GetEnumerator: TNoMove; begin result := nil end;
var c: TC;
begin
  for var x in c do writeln(1);
  for var y in [] do writeln(2);
end.
