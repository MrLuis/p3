// The rule of docs/verification-semantics.md about the variables of a program (O19).
// tests/verify/main-program.test proves the same facts.
// RUN: %p3 --mode=objfpc %s -o %t
// RUN: %t | FileCheck %s
{$H+}
program semanticsprogram;

type
  TDigit = 1..9;
  TFrom5 = (eFive = 5, eSix);
  TInts = array of Integer;
  TPoint = record X: Integer; Ok: Boolean; D: array[1..2] of TDigit; end;
  TThing = class
    N: Integer;
  end;
  TEarly = class
    class constructor Create;
  end;

var
  I: Integer;
  B: Boolean;
  R: Double;
  C: Char;
  S: string;
  P: ^Integer;
  A: TInts;
  T: TThing;
  Pt: TPoint;
  D: TDigit;
  E: TFrom5;
  M: array[0..1, 0..1] of Integer;
  Seven: Integer = 7;
  Set_: Integer;

class constructor TEarly.Create;
begin
  Set_ := 9;
end;

begin
  WriteLn(I, ' ', B, ' ', R = 0, ' ', Ord(C), ' ', Length(S), ' ', P = nil, ' ',
          Length(A), ' ', T = nil, ' ', M[1, 1]);
  // CHECK: 0 FALSE TRUE 0 0 TRUE 0 TRUE 0
  WriteLn(Pt.X, ' ', Pt.Ok, ' ', Pt.D[2], ' ', D, ' ', Ord(E));
  // CHECK-NEXT: 0 FALSE 0 0 0
  WriteLn(Seven, ' ', Set_);
  // CHECK-NEXT: 7 9
end.
