// The bug: a callee changes the length of d
program arrgrow;
var d: array of Integer;

procedure Grow;
  modifies d;
begin
  SetLength(d, 5);
end;

procedure ArrGrow;
  requires Length(d) = 2;
begin
  Grow;
  Assert(Length(d) = 2);
end;

begin
end.
