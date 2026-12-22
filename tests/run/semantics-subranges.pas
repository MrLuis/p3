// The rules of docs/verification-semantics.md about subranges (T2, T3, A10, R1): a subrange is
// computed in its host type, LongInt when its range fits and Int64 otherwise, always signed.
// The errors of a subrange are in semantics-errors.pas.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t.o2 && %t.o2 | FileCheck %s
program semanticssubranges;
type
  Small = 3..9;
  Byteish = 0..200;
  Long = 0..70000;
  Wide = 100..4000000000;
  Whole = 0..4294967295;
var
  s: Small;
  b: Byteish;
  l: Long;
  w: Wide;
  f: Whole;
  c: Cardinal;
  q: Int64;
begin
  s := 9; b := 200; l := 70000; w := 4000000000; f := 4294967295; c := 7;
  // T2: a subrange whose range fits LongInt is computed in LongInt, so this wraps in 32 bits ...
{$Q-}
  WriteLn('T2s ', b * 100000000, ' ', l * 100000, ' ', s * 100000000);
  // CHECK: T2s -1474836480 -1589934592 900000000
  // ... and one that does not is computed in Int64: it does not (a Whole is not a Cardinal).
  WriteLn('T2w ', w + w, ' ', f + f, ' ', f - 4294967296, ' ', w shl 5);
  // CHECK: T2w 8000000000 8589934590 -1 128000000000
  // T3: a subrange is signed, so with a Cardinal the operation is an Int64 one, however high its
  // lowest value: 3 - 7 is -4, not 4294967292.
  s := 3;
  WriteLn('T3s ', s - c, ' ', f - c, ' ', b - c - 200);
  // CHECK: T3s -4 4294967288 -7
  // A10: not is done in the host type.
  WriteLn('A10s ', not b, ' ', not w, ' ', not s);
  // CHECK: A10s -201 -4000000001 -4
{$Q+}
  // R1: with {$R-} nothing is checked and the value wraps in the host type.
{$R-}
  q := 5000000000; s := q; b := q;
  WriteLn('R1u ', s, ' ', b);
  // CHECK: R1u 705032704 705032704
end.
