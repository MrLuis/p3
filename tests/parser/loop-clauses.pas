// RUN: not %p3 --mode=objfpc %s -o %t 2>&1 | FileCheck %s
program loopclauses;
var
  i: Integer;
begin
  for i := 1 to 2 do
  begin
    decreases i;
  end;
  invariant i > 0;
  if i > 0 then decreases i;
end.

// CHECK: loop-clauses.pas:8:5: error: 'decreases' is for 'while' and 'repeat': a 'for' loop always ends
// CHECK: loop-clauses.pas:10:3: error: 'invariant' is only allowed at the start of a loop's body
// CHECK: loop-clauses.pas:11:17: error: 'decreases' is only allowed at the start of a loop's body
