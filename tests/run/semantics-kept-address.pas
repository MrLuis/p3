// The address of what a routine gets by reference (O15 of
// docs/verification-semantics.md): what p3 verify relies on is printed here.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 -fcontracts %s -o %t && %t | FileCheck %s
program semanticskeptaddress;
{$H+}
type
  PInt = ^Integer;
  TA = array[0..3] of Integer;
  PA = ^TA;
  TR = record
    A, B: Integer;
  end;
  PR = ^TR;
var
  GP: PInt;
  GA: PA;
  GR: PR;

procedure Keep(var X: Integer);
begin
  GP := @X;
end;

procedure KeepA(const X: TA);
begin
  GA := @X;
end;

procedure KeepR(const X: TR);
begin
  GR := @X;
end;

procedure KeepOpen(const X: array of Integer);
begin
  GP := @X[1];
end;

function Where(var X: Integer): PInt;
begin
  Where := @X;
end;

procedure Poke;
begin
  if GP <> nil then
    GP^ := 5;
end;

procedure Put(P: PInt);
begin
  P^ := 7;
end;

procedure Test;
var
  X, I: Integer;
  A: TA;
  R: TR;
begin
  X := 0;
  Keep(X);
  X := 1;
  Poke;
  WriteLn('O15a ', X);
  Put(Where(X));
  WriteLn('O15b ', X);
  A[0] := 1; A[1] := 1;
  KeepA(A);
  GA^[0] := 6;
  KeepOpen(A);
  Poke;
  WriteLn('O15c ', A[0], ' ', A[1]);
  R.A := 1; R.B := 1;
  KeepR(R);
  GR^.B := 8;
  WriteLn('O15d ', R.A, ' ', R.B);
  // In a loop the call that keeps it can come after the one that stores.
  GP := nil;
  for I := 1 to 2 do
  begin
    X := 1;
    Poke;
    WriteLn('O15e ', X);
    Keep(X);
  end;
end;

begin
  Test;
  // CHECK: O15a 5
  // CHECK-NEXT: O15b 7
  // CHECK-NEXT: O15c 6 5
  // CHECK-NEXT: O15d 1 8
  // CHECK-NEXT: O15e 1
  // CHECK-NEXT: O15e 5
end.
