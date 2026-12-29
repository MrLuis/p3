// The clauses in the AST, with old().
// RUN: %p3 --mode=objfpc --emit-ast %s | FileCheck %s
// (a decreases is not run, also with contracts on)
// RUN: %p3 --mode=objfpc -fcontracts %s -o %t && %t
program contractsast;

procedure Store(var v: Integer);
  requires v >= 0;
  ensures v = old(v) + 1;
begin
  v := v + 1;
end;

// CHECK:      Requires
// CHECK-NEXT: BinaryExpr '>=' : boolean
// CHECK:      Ensures
// CHECK-NEXT: BinaryExpr '=' : boolean
// CHECK:      UnaryExpr 'old' : integer
// CHECK:      Decreases
// CHECK-NEXT: BinaryExpr '-' : integer
procedure Down(v: Integer);
  decreases v - 1;
begin
  if v > -3 then
    Down(v - 1);
end;

var
  n: Integer;
begin
  n := 1;
  Store(n);
  Down(n);
end.
