{
The rules of docs/verification-semantics.md in ISO mode: T1, A1, A3.
RUN: %p3 %s -o %t && not %t 2>&1 | FileCheck %s
}
program semanticsiso(output);
var
  i, j: Integer;
begin
  i := -7; j := 2;
  writeln('T1 ', maxint);
  writeln('A1 ', i div j);
  writeln('A3 ', i mod j);
  j := -2;
  writeln(i mod j);
end.
{
CHECK: T1 2147483647
CHECK: A1 -3
CHECK: A3 1
CHECK: 'mod' by zero or a negative number
}
