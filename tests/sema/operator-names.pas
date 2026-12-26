// Delphi's names of the operators: two that mean one symbol are one operator, and what
// p3 does not have is refused with the list.
// RUN: not %p3 --mode=objfpc --check %s 2>&1 | FileCheck %s
// RUN: sed -e 's/BitwiseAnd/Include/' %s > %t.pas
// RUN: not %p3 --mode=objfpc --check %t.pas 2>&1 | FileCheck --check-prefix=NAME %s
// NAME: :13:20: error: expected an operator (+, {{.*}}Copy) or its Delphi name (Add, Subtract, Implicit, ...)
// CHECK: :[[@LINE+6]]:20: error: redefinition of 'operator BitwiseAnd' (overloads must differ in their parameters)
program p;
{$modeswitch advancedrecords}
type
  TR = record
    class operator LogicalAnd(const A, B: TR): TR;
    class operator BitwiseAnd(const A, B: TR): TR;
  end;
begin
end.
