// The bug: the result has the length of d, not 0
program arrexit;
var d: array of Integer;

type TDyn = array of Integer;

function ArrExit: TDyn;
  requires Length(d) = 2;
  ensures Length(Result) = 0;
begin
  Exit(d);
end;

begin
end.
