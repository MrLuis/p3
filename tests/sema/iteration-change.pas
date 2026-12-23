// H7: a variable that a `for x in V` loop is going through, and that its body
// changes (assigned, SetLength, Delete, Insert, a var argument), is reported under
// --Wunsafe (--safe=checked): the loop holds the array as it was when it began, which
// the change may free. Leaving the loop at once (Break, Exit) is the safe way and is
// not reported; nor is a change to an element, or to another variable.
// RUN: %p3 --mode=objfpc --Wunsafe -fsyntax-only %s 2>&1 | FileCheck %s
// RUN: %p3 --mode=objfpc -fsyntax-only %s 2>&1 | not grep 'may change'
// RUN: %p3 --mode=objfpc --safe=checked -fsyntax-only %s 2>&1 | FileCheck %s
program iterationchange;
var
  a, b: array of longint;
  s: AnsiString;
  x, n: longint;
  c: char;

procedure Grow(var v: array of longint); begin end;

begin
  for x in a do
  begin
    SetLength(a, 100); // CHECK: iteration-change.pas:[[#@LINE]]:15: warning: 'a' may change while a 'for ... in' loop goes through it [-Wunsafe]
    a := b; // CHECK: iteration-change.pas:[[#@LINE]]:5: warning: 'a' may change
    n := x;
  end;
  for c in s do
  begin
    Delete(s, 1, 1); // CHECK: iteration-change.pas:[[#@LINE]]:12: warning: 's' may change
    Insert('x', s, 1); // CHECK: iteration-change.pas:[[#@LINE]]:17: warning: 's' may change
    s := s + 'y'; // CHECK: iteration-change.pas:[[#@LINE]]:5: warning: 's' may change
  end;
  // not reported:
  for x in a do
  begin
    a[0] := x;
    SetLength(b, 5);
    b := a;
    if x = 1 then
    begin
      SetLength(a, 1);
      break;
    end;
  end;
  for x in a do
    if x = 2 then
    begin
      a := b;
      exit;
    end;
  for x in a do
    n := n + x;
  SetLength(a, 3);
  a := b;
end.
