// The bug: 101 reaches the subrange
program offbyonebug;
type TPercent = 0..100;
function OffByOne(n: Integer): TPercent;
  requires (n >= 0) and (n <= 101);
begin
  OffByOne := n;
end;
begin
end.
