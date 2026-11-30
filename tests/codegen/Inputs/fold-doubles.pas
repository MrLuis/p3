{ Constant conversions that IRBuilder folds: unsigned 64-bit integers to
  real (rounding), and between the bits of a double and int64, with
  infinities and NaNs. For tests/selfhost/parity.test. }
program fold;
var d: real; q: qword; b: int64;
begin
  d := qword(0); writeln(d);
  d := qword(1); writeln(d);
  d := qword(9223372036854775807); writeln(d);
  d := qword(9223372036854775808); writeln(d);
  d := qword(9223372036854775809); writeln(d);
  d := qword(9223372036854776832); writeln(d);
  d := qword(9223372036854776833); writeln(d);
  d := qword(9223372036854778880); writeln(d);
  d := qword(18446744073709549568); writeln(d);
  d := qword(18446744073709550591); writeln(d);
  d := qword(18446744073709550592); writeln(d);
  d := qword(18446744073709551615); writeln(d);
  d := BitsToDouble(0); b := DoubleToBits(d); writeln(b);
  d := BitsToDouble(1); b := DoubleToBits(d); writeln(b);
  d := BitsToDouble(4615063718147915776); b := DoubleToBits(d); writeln(b);
  d := BitsToDouble(9218868437227405312); b := DoubleToBits(d); writeln(b);
  d := BitsToDouble(9221120237041090560); b := DoubleToBits(d); writeln(b);
  d := BitsToDouble(9218868437227405313); b := DoubleToBits(d); writeln(b);
  d := BitsToDouble(-1); b := DoubleToBits(d); writeln(b);
  d := BitsToDouble(-9223372036854775808); b := DoubleToBits(d); writeln(b);
  d := BitsToDouble(4503599627370495); b := DoubleToBits(d); writeln(b);
  b := DoubleToBits(0.0); writeln(b);
  b := DoubleToBits(-0.0); writeln(b);
  b := DoubleToBits(1.5); writeln(b);
  b := DoubleToBits(1.0e308); writeln(b);
  b := DoubleToBits(-2.25); writeln(b);
  d := BitsToDouble(-4503599627370496); b := DoubleToBits(d); writeln(b);
  d := BitsToDouble(-2251799813685248); b := DoubleToBits(d); writeln(b);
  d := BitsToDouble(9221120237041090561); b := DoubleToBits(d); writeln(b);
  d := BitsToDouble(-4503599627370495); b := DoubleToBits(d); writeln(b);
end.
