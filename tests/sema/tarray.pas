// TArray<T>: what is refused.
// RUN: not %p3 --mode=objfpc --check %s 2>&1 | FileCheck %s
// RUN: not %p3 --mode=tp --check %S/Inputs/tarray/tp.pas 2>&1 | FileCheck --check-prefix=TP %s
// TP: tp.pas:2:14: error:
program p;
var
  // CHECK: :[[@LINE+1]]:13: error: the elements of a dynamic array cannot be files
  A: TArray<text>;
  // CHECK: :[[@LINE+1]]:6: error: 'TArray' is not a generic type with 2 type parameters
  B: TArray<integer, char>;
  // CHECK: :[[@LINE+1]]:6: error: 'TArray' is a generic; give its type arguments: specialize TArray<...>
  C: TArray;
  D: TArray<integer>;
  E: TArray<char>;
begin
  // CHECK: :[[@LINE+1]]:5: error: assigning to 'array of integer' from incompatible type 'array of char'
  D := E;
end.
