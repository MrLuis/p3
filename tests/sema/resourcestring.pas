// The section `resourcestring`: what is refused.
// RUN: not %p3 --mode=objfpc --check %s 2>&1 | FileCheck %s
// RUN: printf 'program p;\nresourcestring\n  A: string = 5;\nbegin\nend.\n' > %t.pas
// RUN: not %p3 --mode=objfpc --check %t.pas 2>&1 | FileCheck %s --check-prefix=TYPED
// TYPED: :3:4: error: expected '=' after the name of a resource string
program p;
var
  V: ansistring;
resourcestring
  Good = 'text';
  // CHECK-DAG: :[[@LINE+1]]:10: error: cannot initialize 'ansistring' with a value of type 'integer'
  Bad1 = 5;
  // CHECK-DAG: :[[@LINE+1]]:10: error: resource string must be a constant
  Bad2 = V;
var
  C: char;
procedure Change(var S: ansistring);
begin
  S := '';
end;
begin
  // CHECK-DAG: :[[@LINE+1]]:3: error: cannot modify constant 'Good'
  Good := 'other';
  // CHECK-DAG: :[[@LINE+1]]:10: error: cannot modify constant 'Good'
  Change(Good);
  // CHECK-DAG: :[[@LINE+1]]:5: error: assigning to 'char' from incompatible type 'ansistring'
  C := Good;
end.
