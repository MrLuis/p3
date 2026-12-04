program ExternNarrowArgs;

{ C routines with arguments narrower than int, and wider ones: the
  narrow ones are extended to 32 bits by the caller (signed types
  signext, the others zeroext). }
function c16(a: smallint; b: word): smallint; cdecl; external name 'c16sym';
procedure c8(a: shortint; b: byte; c: char; d: byte); cdecl; external name 'c8sym';
procedure cwide(a: longint; b: int64; p: pointer); cdecl; external name 'cwidesym';

var
  x: smallint;
begin
  x := c16(-3, 7);
  c8(-1, 200, 'a', 3);
  cwide(1, 2, nil);
end.
