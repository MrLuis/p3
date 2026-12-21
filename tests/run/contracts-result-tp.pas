{ Result names the function's result in an ensures in --mode=tp too.
  RUN: %p3 --mode=tp --fcontracts %s -o %t
  RUN: not %t 2>&1 | FileCheck %s
  CHECK: 6
  CHECK-NEXT: Postcondition of Wrong failed
}
program contractsresulttp;
function Twice(n: integer): integer;
  ensures Result = 2 * n;
begin
  Twice := n * 2;
end;
function Wrong(n: integer): integer;
  ensures Result > n;
begin
  Wrong := n;
end;
begin
  writeln(Twice(3));
  writeln(Wrong(1));
end.
