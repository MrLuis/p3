{ Length of a static array: the number of elements of its first dimension, a
  constant, of a value or a type, as in Free Pascal (its output is the same).
  The array is not evaluated.
  RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2 && %t.O2 | FileCheck %s
}
program lengthstatic;
type
  TColor = (Red, Green, Blue);
  TThree = array[1..3] of integer;
  TGrid = array[0..1, 5..9] of byte;
  TOuter = class
  type
    TInner = array[-2..2] of char;
  end;
const
  N = Length(TThree);
  Names: array[TColor] of string[5] = ('red', 'green', 'blue');
type
  TSame = array[1..Length(TGrid)] of integer;
var
  A: array[1..3] of integer;
  T: TThree;
  G: TGrid;
  B: array[boolean] of integer;
  C: array[char] of byte;
  Text: array[2..5] of char;
  P: packed array[1..4] of char;
  S: TSame;
  D: array of TThree;
  Q: ^TThree;
  I, Sum: integer;
function F: TThree;
begin
  writeln('called');
  Result := T;
end;
procedure Count(const X: TThree; var Y: TGrid);
begin
  writeln(Length(X), ' ', Length(Y), ' ', Length(Y[0]));
end;
begin
  writeln(Length(A), ' ', Length(T), ' ', High(A), ' ', N);
  writeln(Length(G), ' ', Length(G[1]), ' ', Length(B), ' ', Length(C));
  Text[2] := #0;
  P := 'abcd';
  writeln(Length(Text), ' ', Length(P), ' ', Length(Names), ' ', Length(Names[Green]));
  writeln(Length(TOuter.TInner), ' ', Length(S), ' ', Length(F));
  SetLength(D, 2);
  Q := @T;
  writeln(Length(D), ' ', Length(D[0]), ' ', Length(Q^));
  Count(T, G);
  Sum := 0;
  for I := 0 to Length(A) - 1 do
  begin
    A[Low(A) + I] := I;
    Sum := Sum + A[Low(A) + I];
  end;
  writeln(Sum);
end.
{ CHECK: 3 3 3 3
  CHECK-NEXT: 2 5 2 256
  CHECK-NEXT: 4 4 3 5
  CHECK-NEXT: 5 2 3
  CHECK-NEXT: 2 3 3
  CHECK-NEXT: 3 2 5
  CHECK-NEXT: 3
}
