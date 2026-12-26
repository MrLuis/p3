// The byte-order functions take one integer.
// RUN: not %p3 --mode=objfpc --check %s 2>&1 | FileCheck %s
// RUN: not %p3 --mode=iso --check %S/Inputs/byte-order-iso.pas 2>&1 | FileCheck --check-prefix=ISO %s
// ISO: byte-order-iso.pas:3:12: error: use of undeclared identifier 'BEtoN'
program p;
type
  TSmall = 1..60000;
var
  r: real;
  s: TSmall;
  w: word;
  i: longint;
begin
  s := 1;
  i := BEtoN(s); { a subrange: its base type }
  // CHECK: :[[@LINE+1]]:14: error: 'BEtoN' expects an integer, not 'real'
  r := BEtoN(r);
  // CHECK: :[[@LINE+1]]:13: error: 'SwapEndian' expects 1 argument
  w := word(SwapEndian(i, i));
  // CHECK: :[[@LINE+1]]:14: error: 'NtoLE' expects an integer, not 'char'
  w := NtoLE('a');
end.
