// Single (rule F7 of docs/verification-semantics.md): which format an operation
// works in, and that a number is rounded once on its way to a Single.
// RUN: %p3 --mode=objfpc -O0 %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t2 && %t2 | FileCheck %s
program semanticssingles;
{$Q-}
var
  S, T: Single;
  D: Double;
  N: Integer;
  I: Int64;
  Q: QWord;

begin
  S := 0.1;
  D := 0.1;
  // a constant takes the width of the other operand, a Double does not
  // CHECK: 1: TRUE FALSE TRUE TRUE
  WriteLn('1: ', S = 0.1, ' ', S = D, ' ', Double(S) > D, ' ', Single(D) = S);
  // two Singles: a Single, rounded at each step (2^24 + 1 is not one)
  S := 16777216;
  T := 1;
  // CHECK: 2: TRUE FALSE
  WriteLn('2: ', (S + T) - S = 0, ' ', (Double(S) + T) - S = 0);
  // a Single and an integer: a Single. The integer is rounded first.
  N := 16777217;
  T := 1;
  // CHECK: 3: TRUE FALSE
  WriteLn('3: ', T * N = S, ' ', Double(T) * N = S);
  // two integers: a Double, rounded to a Single when it is stored
  N := 1;
  T := N / 3;
  D := N / 3;
  // CHECK: 4: FALSE TRUE
  WriteLn('4: ', Double(T) = D, ' ', T = Single(D));
  // an Int64 is rounded once: through a Double it would go down
  I := 9007199791611905;
  S := I;
  D := I;
  T := D;
  // CHECK: 5: 9007200328482816 9007199254740992
  WriteLn('5: ', Trunc(S), ' ', Trunc(T));
  Q := QWord(1) shl 63;
  S := Q;
  D := S;
  // CHECK: 6: TRUE
  WriteLn('6: ', D = 9223372036854775808.0);
  // too large for a Single: an infinity, and no error
  S := 3e38;
  T := S * 10;
  D := Double(S) * 10;
  // CHECK: 7: TRUE TRUE
  WriteLn('7: ', T > S, ' ', T - T <> T - T);
  // CHECK: 8: TRUE FALSE
  WriteLn('8: ', D < 1e40, ' ', T < Single(1e38));
  // Sqrt of a Single: that of the Double, rounded
  S := 2;
  T := Sqrt(S);
  D := 2;
  // CHECK: 9: TRUE
  WriteLn('9: ', T = Single(Sqrt(D)));
end.
