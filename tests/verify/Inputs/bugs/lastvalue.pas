// The bug: Succ of the last value
program lastvaluebug;
type TColor = (red, green, blue);
function LastValue(c: TColor): TColor;
begin
  LastValue := Succ(c);
end;
begin
end.
