// RUN: not %p3 --mode=objfpc %s -o %t 2>&1 | FileCheck %s
program loopclauses;
var
  i: Integer;
  t: string;
begin
  i := 0;
  while i < 1 do
  begin
    invariant i + 1;
    decreases t;
    Inc(i);
  end;
end.

// CHECK: loop-clauses.pas:10:15: error: 'invariant' expects a Boolean, not 'integer'
// CHECK: loop-clauses.pas:11:15: error: 'decreases' expects an integer, not
