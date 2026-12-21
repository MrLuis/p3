// The clauses in the AST, with old().
// RUN: %p3 --mode=objfpc --emit-ast %s | FileCheck %s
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
var
  n: Integer;
begin
  n := 1;
  Store(n);
end.
