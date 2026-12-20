// The bug: Swap makes d another array than e
program arrshared;
var d, o: array of Integer;

procedure Swap;
begin
  d := o;
end;

procedure ArrShared;
  requires (Length(d) = 1) and (Length(o) = 1);
var e: array of Integer;
begin
  e := d;
  Swap;
  Assert(e[0] = d[0]);
end;

begin
end.
