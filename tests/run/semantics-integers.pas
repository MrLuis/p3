// The rules of docs/verification-semantics.md about values (T1-T5, A1, A2,
// A7-A11, R1 off), in tp and objfpc.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=tp -O2 %s -o %t.tp && %t.tp | FileCheck %s
program semanticsintegers;
var
  i, j, x: Integer;
  b: Byte;
  s: ShortInt;
  w: Word;
  c: Cardinal;
  q: Int64;
  qw: QWord;
begin
  WriteLn('T1 ', maxint, ' ', SizeOf(Integer));
  // CHECK: T1 2147483647 4
  b := 200; s := 100; w := 60000;
  WriteLn('T2 ', b + b, ' ', s + s, ' ', w * 2);
  // CHECK: T2 400 200 120000
  c := 3000000000; x := -1;
  WriteLn('T3 ', c > x, ' ', c + x);
  // CHECK: T3 TRUE 2999999999
  q := 300; b := Byte(q); w := Word(q * 300);
  WriteLn('T5 ', b, ' ', ShortInt(q), ' ', w, ' ', Cardinal(-q));
  // CHECK: T5 44 44 24464 4294966996
  b := 5;
  WriteLn('A11 ', not b, ' ', not w);
  // CHECK: A11 250 41071
  x := 100000; q := Int64(x) * x;
  WriteLn('T4 ', q);
  // CHECK: T4 10000000000
  i := -7; j := 2;
  WriteLn('A1 ', i div j, ' ', 7 div (-j));
  // CHECK: A1 -3 -3
  x := -1;
  WriteLn('A2 ', i mod j, ' ', 7 mod (-j), ' ', i mod x);
  // CHECK: A2 -1 1 0
  x := maxint;
{$Q-}
  WriteLn('A7 ', x + 1);
{$Q+}
  // CHECK: A7 -2147483648
  s := -1; q := -7;
  WriteLn('A8 ', i shr 1, ' ', s shr 1, ' ', q shr 1);
  // CHECK: A8 2147483644 2147483647 9223372036854775804
  x := 33;
  WriteLn('A9 ', 1 shl x, ' ', j shl 31);
  // CHECK: A9 2 0
  x := 6;
  WriteLn('A10 ', x and 3, ' ', x or 9, ' ', x xor 1, ' ', not x);
  // CHECK: A10 2 15 7 -7
  x := -1;
{$R-}
  c := x;
{$R+}
  WriteLn('R1 ', c);
  // CHECK: R1 4294967295
  // T3: a Cardinal with an unsigned operand, even a Word, is a Cardinal sum: with {$Q-} it wraps
  // as one (4294907299), not as an Int64 one (-59997).
  c := 3; w := 60000;
{$Q-}
  WriteLn('T3w ', c - w);
{$Q+}
  // CHECK: T3w 4294907299
  // T3: a QWord and an Int64 variable make an Int64 sum.
  qw := 18446744073709551615; q := 5;
  WriteLn('T3v ', qw + q);
  // CHECK: T3v 4
  // T6: the operation type of a constant comes from its fold (64 bits, not wrapped), the value
  // from the program's arithmetic: Sqr(131070) folds to 17179344900 (too big for a Cardinal, so
  // an Int64 sum) and has the value -524284; Sqr(46341) folds to 2147488281 and has the value
  // -2147479015, but the comparison is of Cardinals (FALSE; an Int64 one would be TRUE); and
  // -128 mod 5 folds to 2 (a Cardinal sum) and has the value -3, so the sum wraps to 0.
  c := 3;
{$Q-}
  WriteLn('T6 ', c + Sqr(131070), ' ', c > Sqr(46341), ' ', c + (-128 mod 5));
{$Q+}
  // CHECK: T6 -524281 FALSE 0
  // A6: the minus of a Cardinal or a QWord is done in Int64 (a QWord is first read as Int64).
  c := 5;
  WriteLn('A6n ', -c, ' ', -qw);
  // CHECK: A6n -5 1
  // A7: with {$Q-} alone Inc and Dec wrap only a 64-bit variable; with {$R-} too any wraps.
  q := 9223372036854775807;
{$Q-}
  Inc(q);
  WriteLn('A7a ', q);
  // CHECK: A7a -9223372036854775808
{$R-}
  b := 255;
  Inc(b);
  WriteLn('A7c ', b);
  // CHECK: A7c 0
{$R+}
{$Q+}
  // A6: Inc(v, n) of a 64-bit variable is done in v's type, n taken as an Int64 (here -1 is the
  // QWord 2^64 - 1 for Inc(qw, q), where qw + q is an Int64 sum).
  qw := 0; q := -1;
  Inc(qw, q);
  WriteLn('A6i ', qw);
  // CHECK: A6i 18446744073709551615
end.
