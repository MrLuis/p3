// forall and implies in ordinary code (rule M3 of docs/verification-semantics.md), a contract
// that calls a function with a forall, and old() in an invariant.
// RUN: %p3 --mode=objfpc %s -o %t
// RUN: not %t > %t.txt 2> %t.err
// RUN: FileCheck %s < %t.txt
// RUN: FileCheck %s --check-prefix=ERR < %t.err
// RUN: %p3 --mode=objfpc -O2 --fcontracts %s -o %t.o2
// RUN: not %t.o2 > %t.o2.txt 2> %t.o2.err
// RUN: FileCheck %s < %t.o2.txt
// RUN: FileCheck %s --check-prefix=ERR < %t.o2.err
program forallrun;
type
  TTab = record L: array[0..3] of SmallInt; T: array[0..1] of array[0..2] of Byte; end;
var
  T: TTab; I, N, Total: Integer; S: array[0..2] of AnsiString;

function Side(X: Integer): Boolean;
begin Inc(N); Side := X < 3; end;

function Small(X: Integer): Boolean;
begin
  Small := (X >= -5) and (X <= 7);
end;

function Valid(const T: TTab; Max: Integer): Boolean;
begin
  Valid := (forall i in 0..3: (T.L[i] >= 0) implies (T.L[i] * 2 <= Max)) and
           (forall i in 0..1: forall j in 0..2: T.T[i][j] < 4);
end;

procedure Work(var T: TTab; K: Integer);
  requires Valid(T, 14);
  requires (K >= 0) and (K <= 3);
  modifies nothing;
  ensures Valid(T, 14);
  ensures Small(T.L[K]);
begin
  T.L[K] := 7;
end;

procedure Count(var X: Integer; By: Integer);
  requires (By >= 0) and (By <= 100) and (X >= 0) and (X <= 100);
  modifies Total;
  ensures X = old(X) + By;
var J: Integer;
begin
  for J := 1 to By do
  begin
    invariant X = old(X) + J - 1;
    invariant Total = old(Total);
    X := X + 1;
  end;
  J := 0;
  while J < By do
  begin
    invariant (J >= 0) and (J <= By);
    invariant X = old(X + By);
    decreases By - J;
    J := J + 1;
  end;
end;

begin
  if forall k in 5..4: k = 99 then WriteLn('empty');
  // CHECK: empty
  N := 0;
  if not (forall k in 1..10: Side(k)) then WriteLn('stopped after ', N);
  // CHECK-NEXT: stopped after 3
  for I := 0 to 3 do T.L[I] := I;
  WriteLn(Valid(T, 6), Valid(T, 5));
  // CHECK-NEXT: TRUEFALSE
  T.T[1][2] := 4;
  WriteLn(Valid(T, 6));
  // CHECK-NEXT: FALSE
  T.T[1][2] := 3;
  Work(T, 2);
  S[0] := 'a'; S[1] := 'b'; S[2] := 'c';
  WriteLn(forall k in 0..2: S[k] + 'x' = Chr(97 + k) + 'x');
  // CHECK-NEXT: TRUE
  I := 5; Count(I, 10); WriteLn(I);
  // CHECK-NEXT: 15
  WriteLn(forall k in 2147483646..2147483647: k > 0);
  // CHECK-NEXT: TRUE
  WriteLn((I > 3) implies (I > 20), ' ', forall k in 0..2: forall j in k..2: j >= k);
  // CHECK-NEXT: FALSE TRUE
  WriteLn(forall k in 0..Total + 5000000000: k >= 0);
  // ERR: value out of range at {{.*}}forall.pas:[[@LINE-1]]
end.
