// invariant and decreases at the start of a loop body, checked with
// {$contracts on}: the invariant as each iteration starts; the measure not
// negative and smaller than the time before. The words stay usable as names.
// RUN: %p3 --mode=objfpc %s -o %t
// RUN: %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t.o2
// RUN: %t.o2 | FileCheck %s
program loopclauses;
{$H+}
{$contracts on}
var
  Evaluated: Integer;

function Note(b: Boolean): Boolean;
begin Inc(Evaluated); Result := b; end;

function Sum(n: Integer): Integer;
var i, s: Integer;
begin
  i := 0; s := 0;
  while i < n do
  begin
    invariant Note((i >= 0) and (i <= n));
    decreases n - i;
    Inc(i);
    if i = 2 then continue;
    s := s + i;
  end;
  for i := 1 to 3 do
  begin
    invariant i <= 3;
    s := s + 0;
  end;
  Result := s;
end;

procedure Twice;
var k, round: Integer;
begin
  for round := 1 to 2 do
  begin
    k := 3;
    repeat
      decreases k;
      Dec(k)
    until k = 0;
  end;
  WriteLn('twice ok');
end;

procedure Stuck;
var i: Integer;
begin
  i := 0;
  while i < 10 do
  begin
    decreases 10 - i;
    if i < 3 then Inc(i);
  end;
end;

procedure Negative;
var i: Integer;
begin
  i := 3;
  repeat
    decreases i;
    Dec(i);
  until i < -5;
end;

procedure Wrong;
var i: Integer;
begin
  for i := 1 to 5 do
  begin
    invariant i < 4;
    Write(i);
  end;
end;

procedure Attempt(n: Integer);
begin
  try
    case n of
      1: Stuck;
      2: Negative;
      3: Wrong;
    end;
  except
    on E: EAssertionFailed do WriteLn(' ', E.Message);
  end;
end;

var
  i: Integer;
  invariant: Integer;
begin
  invariant := 3;
  while invariant > 0 do
  begin
    invariant := invariant - 1;
  end;
  WriteLn(Sum(4), ' ', Evaluated);
  Twice;
  for i := 1 to 3 do Attempt(i);
  i := 0;
  while i < 2 do
  begin
    decreases 2 - i;
    Inc(i);
  end;
  WriteLn('end ', invariant, ' ', i);
end.

// CHECK:      8 4
// CHECK-NEXT: twice ok
// CHECK-NEXT: Loop measure did not decrease (loop-clauses.pas, line [[#]])
// CHECK-NEXT: Loop measure did not decrease (loop-clauses.pas, line [[#]])
// CHECK-NEXT: 123 Loop invariant failed (loop-clauses.pas, line [[#]])
// CHECK-NEXT: end 0 2
