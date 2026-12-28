// Operands that a later operand changes (O11 of docs/verification-semantics.md).
// p3 verify relies on what is printed here; what the rule says is not defined
// (a whole array, record or string that a call changes while it is in use) is not.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t && %t | FileCheck %s
program semanticsoperands;
{$H+}
type
  TPair = record
    f, g: Integer;
  end;
var
  i: Integer;
  r: TPair;
  a: array[1..3] of Integer;
  m: array[1..2, 1..2] of Integer;
  s: string;

function N: Integer;
begin
  i := 9; r.f := 9; a[1] := 9; m[1, 1] := 9; s[1] := 'Y';
  N := 1;
end;

function F: string;
begin
  s[1] := 'X';
  F := '!';
end;

function First(k, l: Integer): Integer;
begin
  First := k;
end;

function FirstC(const k: Integer; l: Integer): Integer;
begin
  FirstC := k;
end;

procedure Reset;
begin
  i := 1; r.f := 1; r.g := 1; a[1] := 1; a[2] := 1; m[1, 1] := 1; m[1, 2] := 1;
  s := 'ab'; s := s + 'c'; // (a string of its own, not a literal)
end;

begin
  // A number, a field, an element and a character are read when they are evaluated.
  Reset; Write('O11n ', i + N); Reset; Write(' ', r.f + N); Reset; Write(' ', a[1] + N);
  Reset; Write(' ', First(i, N)); Reset; Write(' ', FirstC(i, N));
  Reset; WriteLn(' ', s[1] = Chr(96 + N));
  // CHECK: O11n 2 2 2 1 1 TRUE
  // The elements of an array are read after the index.
  Reset; Write('O11e ', a[N]); Reset; WriteLn(' ', m[N, N]);
  // CHECK-NEXT: O11e 9 9
  // A store goes into the array as it is after the index.
  Reset; a[N + 1] := 5; Write('O11s ', a[1], a[2]); Reset; m[N, N + 1] := 5; WriteLn(' ', m[1, 1], m[1, 2]);
  // CHECK-NEXT: O11s 95 95
  // What an operation made is not the variable that it was made of.
  Reset; Write('O11m ', Copy(s, 1, 3) + F); Reset; Write(' ', (s + '') + F); Reset; Write(' ', Concat(s, '') + F);
  Reset; WriteLn(' ', (s + 'd') + F, ' ', s);
  // CHECK-NEXT: O11m abc! abc! abc! abcd! Xbc
  // A string that is changed is the one that Delete, Insert and SetLength find.
  Reset; Delete(s, N + 1, 1); Write('O11d ', s); Reset; Insert('-', s, N + 1); Write(' ', s);
  Reset; SetLength(s, N + 1); WriteLn(' ', s);
  // CHECK-NEXT: O11d Yc Y-bc Yb
end.
