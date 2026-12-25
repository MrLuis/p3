(* Neighbouring elements at the ends of an array and of the index's type
  (R18c). Where their merged check fails, the program must stop at the same
  place, with the same elements stored, as with the checks one by one. The
  number of arguments chooses the case; the array is printed at exit.
  RUN: %p3 --mode=objfpc -O0 %s -o %t
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %p3 --mode=objfpc -O2 -fno-check-elision %s -o %t.all
  RUN: %t | FileCheck %s
  RUN: %t.fast | FileCheck %s
  RUN: %t.all | FileCheck %s
  RUN: not %t x > %t.PAST 2>&1
  RUN: FileCheck %s --check-prefix=PAST < %t.PAST
  RUN: not %t.fast x > %t.fast.PAST 2>&1
  RUN: FileCheck %s --check-prefix=PAST < %t.fast.PAST
  RUN: not %t.all x > %t.all.PAST 2>&1
  RUN: FileCheck %s --check-prefix=PAST < %t.all.PAST
  RUN: not %t x x > %t.NEG 2>&1
  RUN: FileCheck %s --check-prefix=NEG < %t.NEG
  RUN: not %t.fast x x > %t.fast.NEG 2>&1
  RUN: FileCheck %s --check-prefix=NEG < %t.fast.NEG
  RUN: not %t.all x x > %t.all.NEG 2>&1
  RUN: FileCheck %s --check-prefix=NEG < %t.all.NEG
  RUN: not %t x x x > %t.OTHER 2>&1
  RUN: FileCheck %s --check-prefix=OTHER < %t.OTHER
  RUN: not %t.fast x x x > %t.fast.OTHER 2>&1
  RUN: FileCheck %s --check-prefix=OTHER < %t.fast.OTHER
  RUN: not %t.all x x x > %t.all.OTHER 2>&1
  RUN: FileCheck %s --check-prefix=OTHER < %t.all.OTHER
  RUN: not %t x x x x > %t.WRAP 2>&1
  RUN: FileCheck %s --check-prefix=WRAP < %t.WRAP
  RUN: not %t.fast x x x x > %t.fast.WRAP 2>&1
  RUN: FileCheck %s --check-prefix=WRAP < %t.fast.WRAP
  RUN: not %t.all x x x x > %t.all.WRAP 2>&1
  RUN: FileCheck %s --check-prefix=WRAP < %t.all.WRAP
  RUN: not %t x x x x x > %t.OVER 2>&1
  RUN: FileCheck %s --check-prefix=OVER < %t.OVER
  RUN: not %t.fast x x x x x > %t.fast.OVER 2>&1
  RUN: FileCheck %s --check-prefix=OVER < %t.fast.OVER
  RUN: not %t.all x x x x x > %t.all.OVER 2>&1
  RUN: FileCheck %s --check-prefix=OVER < %t.all.OVER
  RUN: not %t x x x x x x > %t.FIRST 2>&1
  RUN: FileCheck %s --check-prefix=FIRST < %t.FIRST
  RUN: not %t.fast x x x x x x > %t.fast.FIRST 2>&1
  RUN: FileCheck %s --check-prefix=FIRST < %t.fast.FIRST
  RUN: not %t.all x x x x x x > %t.all.FIRST 2>&1
  RUN: FileCheck %s --check-prefix=FIRST < %t.all.FIRST
  RUN: not %t x x x x x x x > %t.BELOW 2>&1
  RUN: FileCheck %s --check-prefix=BELOW < %t.BELOW
  RUN: not %t.fast x x x x x x x > %t.fast.BELOW 2>&1
  RUN: FileCheck %s --check-prefix=BELOW < %t.fast.BELOW
  RUN: not %t.all x x x x x x x > %t.all.BELOW 2>&1
  RUN: FileCheck %s --check-prefix=BELOW < %t.all.BELOW
  CHECK: 1 2 3 4 1 2 3 4 1 2 3 4 bye
  PAST-DAG: array index out of bounds at {{.*}}merge-checks-edge.pas:97:
  PAST-DAG: 0 0 1 2 3 4 1 2 3 4 1 2 bye
  NEG-DAG: array index out of bounds at {{.*}}merge-checks-edge.pas:95:
  NEG-DAG: 0 0 0 0 1 2 3 4 0 0 0 0 bye
  OTHER-DAG: array index out of bounds at {{.*}}merge-checks-edge.pas:113:
  OTHER-DAG: 1 2 3 1 2 1 2 3 0 0 1 2 bye
  WRAP-DAG: array index out of bounds at {{.*}}merge-checks-edge.pas:95:
  WRAP-DAG: 1 2 3 4 0 0 0 0 0 0 0 0 bye
  OVER-DAG: EIntOverflow {{.*}}merge-checks-edge.pas:127:
  OVER-DAG: 0 0 0 0 0 0 0 0 0 0 0 0 bye
  FIRST-DAG: array index out of bounds at {{.*}}merge-checks-edge.pas:114:
  FIRST-DAG: 1 2 3 1 2 3 2 3 0 0 1 2 bye
  BELOW-DAG: array index out of bounds at {{.*}}merge-checks-edge.pas:109:
  BELOW-DAG: 0 0 0 0 1 2 3 0 1 2 3 0 bye
*)
program mergechecksedge;

type
  TBye = procedure; cdecl;

function c_atexit(p: TBye): longint; cdecl; external name 'atexit';

var
  b: array of byte;
  zero: longint;

procedure Bye; cdecl;
var
  i: longint;
begin
  for i := 0 to High(b) do
    Write(b[i], ' ');
  WriteLn('bye');
  Flush(Output);
end;

[NoInline]
procedure Fours(var a: array of byte; k, step, rounds: longint);
begin
  while rounds > 0 do
  begin
    a[k] := 1;
    a[k + 1] := 2;
    a[k + 2] := 3;
    a[k + 3] := 4;
    k := k + step;
    rounds := rounds - 1;
  end;
end;

[NoInline]
procedure Pairs(var a: array of byte; k, m, kstep, mstep: int64; rounds: longint);
begin
  while rounds > 0 do
  begin
    a[k] := 1;
    a[m] := 1;
    a[k + 1] := 2;
    a[m + 1] := 2;
    a[m + 2] := 3;
    a[k + 2] := 3;
    k := k + kstep;
    m := m + mstep;
    rounds := rounds - 1;
  end;
end;

{ The largest offset first: its addition fails before any index does. }
[NoInline]
procedure Backwards(var a: array of byte; k, rounds: longint);
begin
  while rounds > 0 do
  begin
    a[k + 3] := 4;
    a[k + 2] := 3;
    a[k + 1] := 2;
    a[k] := 1;
    k := k + 4;
    rounds := rounds - 1;
  end;
end;

begin
  { 0, which the compiler does not know }
  zero := c_atexit(@Bye);
  SetLength(b, 12);
  case ParamCount of
    0: Fours(b, zero, 4 + zero, 3 + zero);
    1: Fours(b, 2 + zero, 4 + zero, 3 + zero);
    2: Fours(b, 4 + zero, zero - 5, 2 + zero);
    3: Pairs(b, zero, 5 + zero, 3 + zero, 5 + zero, 2 + zero);
    4: Fours(b, zero, High(longint) - 4 + zero, 2 + zero);
    5: Backwards(b, High(longint) - 2 + zero, 1 + zero);
    6: Pairs(b, 5 + zero, zero, 5 + zero, 3 + zero, 2 + zero);
    7: Pairs(b, 4 + zero, 8 + zero, zero - 5, zero - 3, 2 + zero);
  end;
end.
