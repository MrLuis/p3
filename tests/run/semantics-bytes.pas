// The rules of docs/verification-semantics.md about FillChar and Move (M1, M2), and rows of
// arrays of arrays (O8).
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t.o2 && %t.o2 | FileCheck %s
program semanticsbytes;
type
  TRow = array[1..2] of Word;
  TR = record x: Integer; a: array[1..5] of Byte end;
var
  n: array[0..2] of TRow;
  row: TRow;
  w: array[0..3] of Word;
  a: array[1..5] of Byte;
  r: TR;
  i: Integer;
  d: array of Integer;
  p: Int64;
begin
  // A row of an array of arrays is an array: copied, both ways.
  n[1, 2] := 65535;
  row := n[1]; row[1] := 3; n[0] := row; row[1] := 4;
  WriteLn('O8r ', n[1][1], ' ', n[0][1], ' ', n[0][2]);
  // CHECK: O8r 0 3 65535
  // FillChar writes bytes: a value is cut to one, a count is in bytes, and a count below
  // zero does nothing.
  for i := 0 to 3 do w[i] := i + 1;
  a[3] := 201; a[4] := 100; r.x := 5; r.a[2] := 6;
  FillChar(w[1], 2 * SizeOf(w[1]), 0); FillChar(a, 2, 258); FillChar(a[4], -1, 9);
  WriteLn('M1 ', w[0], w[1], w[2], w[3], ' ', a[1], a[2], ' ', a[3], ' ', a[4]);
  // CHECK: M1 1004 22 201 100
  FillChar(r, SizeOf(r), 0);
  WriteLn('M1r ', r.x, r.a[2]);
  // CHECK: M1r 00
  // Move copies as if all of the source were read before any of it is written.
  for i := 0 to 3 do w[i] := i + 1;
  Move(w[0], w[1], 3 * SizeOf(w[0])); Move(w[3], w[0], -2);
  WriteLn('M2 ', w[0], w[1], w[2], w[3]);
  // CHECK: M2 1123
  Move(w[1], w[0], 3 * SizeOf(w[0]));
  WriteLn('M2b ', w[0], w[1], w[2], w[3]);
  // CHECK: M2b 1233
  // The bytes of a dynamic array variable are a pointer, not its elements (here all 0).
  SetLength(d, 2); p := 0;
  Move(d, p, SizeOf(d));
  WriteLn('M2d ', p <> 0, ' ', d[0], d[1]);
  // CHECK: M2d TRUE 00
end.
