// The rule of docs/verification-semantics.md about dynamic arrays (O18).
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t.o2 && %t.o2 | FileCheck %s
// RUN: %p3 --mode=objfpc -dNEGATIVE %s -o %t.neg
// RUN: not %t.neg 2>&1 | FileCheck %s --check-prefix=NEGATIVE
// RUN: %p3 --mode=objfpc -dLONG %s -o %t.long
// RUN: not %t.long 2>&1 | FileCheck %s --check-prefix=LONG
program semanticsdynamicarrays;
type
  TInts = array of Integer;
  TReals = array of Double;
  TFlags = array of Boolean;
  TSmall = array of 5..9;
var
  a, b, g: TInts;
  d: TReals;
  f: TFlags;
  s: TSmall;
  e: array of record end;
  n: Integer;
  m: Int64;

function Never: TInts;
begin
end;

function Twice(k: Integer): TInts;
begin
  // The result starts empty at every call.
  if k = 1 then SetLength(Result, 3);
end;

procedure ByValue(x: TInts);
begin
  // A value parameter is the caller's array.
  x[0] := 70;
  SetLength(x, Length(x));
  x[0] := 71;
end;

procedure ByConst(const x: TInts);
begin
  x[1] := 80;
end;

procedure ByVar(var x: TInts);
begin
  SetLength(x, 1);
  x[0] := 90;
end;

procedure Open(var x: array of Integer);
begin
  x[0] := 95;
end;

begin
  // A variable starts empty; new elements are 0, 0.0 and False, also where the type has no 0.
  WriteLn('O18a ', Length(a), ' ', High(a));
  // CHECK: O18a 0 -1
  SetLength(a, 2); SetLength(d, 2); SetLength(f, 2); SetLength(s, 2);
  WriteLn('O18b ', a[1], ' ', d[1] = 0.0, ' ', f[1], ' ', Ord(s[1]));
  // CHECK: O18b 0 TRUE FALSE 0
  // An assignment shares the elements.
  a[0] := 1; b := a; b[0] := 2;
  WriteLn('O18c ', a[0]);
  // CHECK: O18c 2
  // SetLength gives the variable an array of its own, with the elements that fit, even
  // when the length stays the same; the other variable keeps the old one.
  SetLength(b, 2); b[0] := 3;
  WriteLn('O18d ', a[0], ' ', b[0]);
  // CHECK: O18d 2 3
  b[1] := 4; SetLength(b, 1); SetLength(b, 3);
  WriteLn('O18e ', b[0], ' ', b[1], ' ', b[2]);
  // CHECK: O18e 3 0 0
  // What a routine does to its parameter.
  SetLength(a, 2);
  ByValue(a); ByConst(a);
  WriteLn('O18f ', a[0], ' ', a[1]);
  // CHECK: O18f 70 80
  g := a; Open(a);
  WriteLn('O18g ', g[0]);
  // CHECK: O18g 95
  ByVar(a);
  WriteLn('O18h ', Length(a), ' ', a[0], ' ', Length(g), ' ', g[0]);
  // CHECK: O18h 1 90 2 95
  // nil is an empty array, and so is what a function that sets no result gives.
  a := nil;
  WriteLn('O18i ', Length(a), ' ', High(a), ' ', Length(Never), ' ', Length(Twice(1)), ' ',
          Length(Twice(2)));
  // CHECK: O18i 0 -1 0 3 0
  n := -1;
{$IFDEF NEGATIVE}
  SetLength(a, n);
{$ENDIF}
  // NEGATIVE: Runtime error: invalid length of a dynamic array
  // An array can have more elements than a LongInt counts; its Length and High stop.
  m := 4294967298;
  SetLength(e, m); SetLength(e, m div m);
  WriteLn('O18j ', Length(e));
  // CHECK: O18j 1
{$IFDEF LONG}
  SetLength(e, m); WriteLn('long ', Length(e));
{$ENDIF}
  // LONG: O18j 1
  // LONG-NEXT: Runtime error: the length of an array does not fit a longint
end.
