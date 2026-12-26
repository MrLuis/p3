// The rules of docs/verification-semantics.md about arrays and records (O8): several
// dimensions, nested records and arrays, copying a whole array or record, Low, High and Length, and
// the places Inc and Dec work on. The errors (an index outside the bounds, and which of
// several errors comes first) are in semantics-errors.pas.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t.o2 && %t.o2 | FileCheck %s
program semanticsarrays;
type
  TA = array[1..5] of Byte;
  TM = array[1..3, 0..4] of Integer;
  TN = array[0..2] of array[1..2] of Word;
  TR = record x: Integer; a: TA end;
  TQ = array[-2..2] of record f: Int64 end;
var
  a, b: TA;
  m: TM;
  n: TN;
  r, r2: TR;
  q: TQ;
  i: Integer;
begin
  i := 3;
  a[i] := 200; a[i + 1] := a[i] div 2;
  m[2, 3] := 7; m[i][1] := m[2][3] * 3;
  n[1, 2] := 65535; n[2][1] := n[1][2] - 1;
  WriteLn('O8 ', a[3], ' ', a[4], ' ', m[2, 3], ' ', m[3, 1], ' ', n[1][2], ' ', n[2, 1]);
  // CHECK: O8 200 100 7 21 65535 65534
  // A record or an array assigned is copied: changing one does not change the other.
  r.x := -5; r.a[2] := 9; r2 := r; r2.a[2] := 10; b := a; b[3] := 1;
  WriteLn('O8c ', r.x, ' ', r.a[2], ' ', r2.a[2], ' ', a[3], ' ', b[3]);
  // CHECK: O8c -5 9 10 200 1
  q[-2].f := 1 shl 40; q[i - 2].f := q[-2].f + 1;
  Inc(a[i]); Inc(r.x, 100); Dec(m[1, 1], 5);
  WriteLn('O8i ', a[3], ' ', r.x, ' ', m[1, 1], ' ', q[-2].f, ' ', q[1].f);
  // CHECK: O8i 201 95 -5 256 257
  WriteLn('O8b ', Low(a), ' ', High(a), ' ', Low(m), ' ', High(m), ' ', Low(q), ' ', High(q));
  // CHECK: O8b 1 5 1 3 -2 2
  WriteLn('O8l ', Length(a), ' ', Length(m), ' ', Length(m[1]), ' ', Length(q), ' ', Length(r.a));
  // CHECK: O8l 5 3 5 5 5
end.
