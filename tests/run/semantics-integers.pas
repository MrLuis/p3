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
end.
