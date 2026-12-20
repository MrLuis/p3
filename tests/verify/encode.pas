// The verification conditions of routines with contracts and without: run
// under z3 they find the seeded overflow, range, division and contract bugs.
// REQUIRES: p3-cpp
// RUN: %p3 --mode=objfpc --emit-smt %s > %t.smt2
// RUN: %p3 --mode=objfpc --emit-smt %s | diff %t.smt2 -
// RUN: FileCheck %s --check-prefix=TEXT < %t.smt2
program encode;
procedure Withdraw(var Balance: Integer; Amount: Integer);
  requires (Amount > 0) and (Amount <= Balance);
  ensures Balance = old(Balance) - Amount;
  ensures Balance > 0;
begin
  Balance := Balance - Amount;
end;

function Mid(lo, hi: Integer): Integer;
  requires (0 <= lo) and (lo <= hi);
  ensures (lo <= Result) and (Result <= hi);
begin
  Mid := lo + (hi - lo) div 2;
end;

function BadMid(lo, hi: Integer): Integer;
  requires (0 <= lo) and (lo <= hi);
begin
  BadMid := (lo + hi) div 2;
end;

type TSmall = 0..10;
var Total: Integer;

function Clamp(x: Integer): TSmall;
  ensures (Result >= 0) and (Result <= 10);
begin
  if x < 0 then Exit(0);
  if x > 10 then x := 10
  else if x = 3 then Inc(x);
  Clamp := x;
end;

procedure Div0(a, b: Integer; var q: Integer);
begin
  if (b <> 0) and (a div b > 0) then q := a mod b
  else q := a div b;
  Assert(q <= a);
end;

procedure Loop;
begin
  while Total > 0 do Total := Total - 1;
end;

begin
end.

// TEXT: ; routine Withdraw
// TEXT: ; assumes: var parameters are different variables
// TEXT: (declare-const balance.0 Int)
// TEXT: ; routine Loop
// TEXT-NEXT: ; unknown: a 'while' loop (line [[#]])
// TEXT: ; routine (main program)
// TEXT-NEXT: ; unknown:
