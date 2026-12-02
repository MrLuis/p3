{ Value-semantic records (SH6): a with copy's values can run code that
  writes variables (a function with a var parameter), and the analyses of
  the code generator must see that (they once did not look inside a with
  copy: the range of i was believed to stay as it was, so a bounds check was
  dropped, or a branch folded the wrong way).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/records-with-analysis.expected
  RUN: not %t index 2>&1 | FileCheck %s
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/records-with-analysis.expected
  RUN: not %t.O2 index 2>&1 | FileCheck %s
  CHECK: Runtime error: array index out of bounds
}
program recordsWithAnalysis;

type
  TPoint = record readonly
    X, Y: Integer;
  end;

const
  Origin: TPoint = (X: 0; Y: 0);

function Next(var n: Integer): Integer;
begin
  n := n + 1;
  Result := n;
end;

{ i is 0 before the with copy and 1 after it: not known to be 0 }
procedure Folded;
var
  i: Integer;
  p: TPoint;
begin
  p := Origin;
  i := 0;
  p := p with (X: Next(i));
  if i = 0 then
    WriteLn('i is still 0')
  else
    WriteLn('i is ', i);
  WriteLn(p.X);
end;

{ the index grows in the loop, in the with copy only }
procedure Index;
var
  a: array[0..3] of Integer;
  i, k: Integer;
  p: TPoint;
begin
  p := Origin;
  i := 0;
  for k := 1 to 10 do
  begin
    p := p with (X: Next(i));
    a[i] := k;
  end;
  WriteLn('not reached: ', i);
end;

begin
  if (ParamCount > 0) and (ParamStr(1) = 'index') then
    Index
  else
    Folded;
end.
