{ A unit's Int32, UInt8 and PInt8 hide the predeclared ones, and so does the
  program's Int16. }
program useunit;

uses sizes;

type
  Int16 = -3..3;

var
  V: Int32;
  R: UInt8;
  P: PInt8;
  S: Int16;
  U: UInt16;
begin
  V := Count(5);
  writeln(Ord(V), ' ', Ord(High(Int32)));
  R.Low := 1000;
  R.High := 2000;
  P := @R;
  writeln(P^.High - P^.Low);
  S := High(Int16);
  U := High(UInt16);
  writeln(S, ' ', U);
end.
