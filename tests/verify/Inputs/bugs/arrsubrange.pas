// The bug: 101 into a subrange element with range checks off
program arrsubrange;
type TSmall = array[0..2] of 0..10;

{$R-}
procedure ArrSubrange(var s: TSmall; n: Integer);
begin
  s[0] := n;
  Assert(s[0] <= 10);
end;

begin
end.
