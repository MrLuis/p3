// The rules of docs/verification-semantics.md that are errors: A4-A6, A13, R1, T3,
// T4. Each run takes one.
// RUN: %p3 --mode=objfpc %s -o %t
// RUN: not %t 1 2>&1 | FileCheck %s --check-prefix=OVERFLOW
// RUN: not %t 2 2>&1 | FileCheck %s --check-prefix=OVERFLOW
// RUN: not %t 3 2>&1 | FileCheck %s --check-prefix=OVERFLOW
// RUN: not %t 4 2>&1 | FileCheck %s --check-prefix=ZERO
// RUN: not %t 5 2>&1 | FileCheck %s --check-prefix=OVERFLOW
// RUN: not %t 6 2>&1 | FileCheck %s --check-prefix=OVERFLOW
// RUN: not %t 7 2>&1 | FileCheck %s --check-prefix=OVERFLOW
// RUN: not %t 8 2>&1 | FileCheck %s --check-prefix=RANGE
// RUN: not %t 9 2>&1 | FileCheck %s --check-prefix=RANGE
// RUN: not %t 10 2>&1 | FileCheck %s --check-prefix=BOUNDS
// RUN: not %t 11 2>&1 | FileCheck %s --check-prefix=RANGE
// RUN: not %t 12 2>&1 | FileCheck %s --check-prefix=RANGE
// RUN: not %t 13 2>&1 | FileCheck %s --check-prefix=OVERFLOW
// RUN: not %t 14 2>&1 | FileCheck %s --check-prefix=RANGE
// RUN: not %t 15 2>&1 | FileCheck %s --check-prefix=SUCC
// RUN: not %t 16 2>&1 | FileCheck %s --check-prefix=PRED
// RUN: not %t 17 2>&1 | FileCheck %s --check-prefix=CHR
// RUN: not %t 18 2>&1 | FileCheck %s --check-prefix=BOUNDS
// RUN: not %t 19 2>&1 | FileCheck %s --check-prefix=RANGE
// RUN: not %t 20 2>&1 | FileCheck %s --check-prefix=ZERO
// RUN: not %t 21 2>&1 | FileCheck %s --check-prefix=BOUNDS
// RUN: not %t 22 2>&1 | FileCheck %s --check-prefix=BOUNDS
// RUN: not %t 23 2>&1 | FileCheck %s --check-prefix=STRING
// RUN: not %t 24 2>&1 | FileCheck %s --check-prefix=STRING
// RUN: not %t 25 2>&1 | FileCheck %s --check-prefix=ZERO
// RUN: not %t 26 2>&1 | FileCheck %s --check-prefix=OVERFLOW
// RUN: not %t 27 2>&1 | FileCheck %s --check-prefix=RANGE
// OVERFLOW: EIntOverflow
// ZERO: EDivByZero
// RANGE: value out of range
// SUCC: 'succ' of the last value of its type
// PRED: 'pred' of the first value of its type
// CHR: 'chr' argument out of range
// BOUNDS: array index out of bounds
// STRING: string index out of bounds
program semanticserrors;
uses sysutils;
type
  Small = 3..9;
  Wide = 100..4000000000;
  Color = (red, green, blue);
var
  x, y: Integer;
  t: 1..10;
  c: Cardinal;
  q: Int64;
  a: array[1..3] of Integer;
  sm: Small;
  wd: Wide;
  col: Color;
  ch: Char;
  bytes: array[1..5] of Byte;
  mat: array[1..3, 0..4] of Integer;
  str: AnsiString;
  b: Byte;
begin
  case StrToInt(ParamStr(1)) of
    1: begin c := 3000000000; WriteLn(c * c) end;              // T3
    2: begin x := 100000; q := x * x; WriteLn(q) end;          // T4
    3: begin x := Low(Integer); y := -1;                       // A5
         {$Q-} WriteLn(x div y) {$Q+} end;
    4: begin x := 5; y := 0; {$R-}{$Q-} WriteLn(x mod y) {$R+}{$Q+} end; // A4
    5: begin x := maxint; WriteLn(x + 1 > x) end;              // A6
    6: begin x := Low(Integer); WriteLn(Abs(x)) end;           // A6
    7: begin x := 100000; WriteLn(Sqr(x)) end;                 // A6
    8: begin x := 11; t := x; WriteLn(t) end;                  // R1
    9: begin x := -1; c := x; WriteLn(c) end;                  // R1
    10: begin x := 4; a[x] := 1; WriteLn(a[1]) end;            // R1
    11: begin q := 150; sm := q; WriteLn(sm) end;              // R1, a subrange
    12: begin sm := 5; sm := sm * 2; WriteLn(sm) end;          // R1
    13: begin sm := 9; Inc(sm); WriteLn(sm) end;               // A13, LongInt host
    14: begin wd := 100; Dec(wd); WriteLn(wd) end;             // A13, Int64 host
    15: begin col := blue; col := Succ(col); WriteLn(Ord(col)) end; // O7
    16: begin ch := #0; ch := Pred(ch); WriteLn(Ord(ch)) end;   // O7
    17: begin x := 256; ch := Chr(x); WriteLn(Ord(ch)) end;     // O7
    18: begin x := 7; bytes[x] := 1; WriteLn(bytes[1]) end;     // O8
    19: begin x := 7; bytes[x] := 300 end;                     // O8: the value is checked first
    20: begin x := 7; y := 0; bytes[x] := x div y end;         // O8: the value is evaluated first
    21: begin x := 7; y := 0; mat[x, x div y] := 1 end;        // O8: each index is checked at once
    22: begin x := 7; y := 0; Inc(bytes[x], x div y) end;      // O8: Inc takes the place first
    23: begin str := 'abc'; x := 4; ch := str[x]; WriteLn(ch) end; // S3
    24: begin str := 'abc'; x := 0; str[x] := 'z'; WriteLn(str) end; // S3
    25: begin str := 'abc'; x := 4; y := 0; str[x] := Chr(x div y) end; // S3: the value first
    26: begin x := 300; checked b := x end; WriteLn(b) end;    // C1: a number that does not fit
    27: begin x := 300; checked t := x end; WriteLn(t) end; // C1: a subrange keeps its range error
  end;
end.
