// The rules of docs/verification-semantics.md about order (O1-O6).
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=tp -O2 %s -o %t.tp && %t.tp | FileCheck %s
program semanticsorder;
type
  TRec = record f: Integer end;
var
  x, i, n: Integer;
  a: array[1..3] of Integer;
  recs: array[1..3] of TRec;

function L: Integer; begin Write('left '); L := 7; end;
function R: Integer; begin Write('right '); R := 2; end;
function Idx: Integer; begin Write('index '); Idx := 1; end;
function Yes: Boolean; begin Write('evaluated '); Yes := True; end;
procedure Two(p, q: Integer); begin WriteLn(p, ' ', q); end;
procedure Same(var p, q: Integer); begin p := 1; q := 2; WriteLn('O6 ', p); end;

begin
  Write('O1 '); WriteLn(L - R);
  // CHECK: O1 left right 5
  Write('O1 '); Two(L, R);
  // CHECK: O1 left right 7 2
  Write('O2 '); a[Idx] := L; WriteLn;
  // CHECK: O2 left index
  Write('O2 '); recs[Idx].f := R; WriteLn;
  // CHECK: O2 right index
  x := 0;
{$B+}
  Write('O3 ');
  if (x > 0) and Yes then;
  if (x = 0) or Yes then;
  WriteLn('.');
  // CHECK: O3 .
  n := 3;
  x := 0;
  for i := 1 to n do
  begin
    n := 10;
    Inc(x);
  end;
  WriteLn('O4 ', x);
  // CHECK: O4 3
  x := 0;
  for i := maxint - 2 to maxint do
    Inc(x);
  WriteLn('O4 ', x);
  // CHECK: O4 3
  x := 5;
  case x of
    1: WriteLn('one');
  end;
  WriteLn('O5 after');
  // CHECK-NEXT: O5 after
  Same(x, x);
  // CHECK: O6 2
end.
