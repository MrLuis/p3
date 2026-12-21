{ A routine's address in parentheses, (@f), assigned to a procedural
  variable: the routine's value, as @f gives it. It was taken for a value
  with an address: the C++ compiler crashed and the self-hosted one made a
  program that did.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | FileCheck %s
  CHECK: show 1
  CHECK-NEXT: show 2
  CHECK-NEXT: set
  CHECK-NEXT: function 7
  CHECK-NEXT: nil
}
program parenroutineaddr;

type
  TP = procedure(N: Integer);
  TF = function: Integer;

var
  F: TP;
  H: TF;

procedure Show(N: Integer);
begin
  WriteLn('show ', N);
end;

function Seven: Integer;
begin
  Seven := 7;
end;

begin
  F := (@Show);
  F(1);
  F := ((@Show));
  F(2);
  if Assigned(F) then
    WriteLn('set');
  H := (@Seven);
  WriteLn('function ', H());
  F := (nil);
  if not Assigned(F) then
    WriteLn('nil');
end.
