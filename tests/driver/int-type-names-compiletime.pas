{ Compiletime functions that take and give Int8 to UInt32.
  RUN: rm -rf %t.gen
  RUN: %p3 --mode=objfpc --generated-dir=%t.gen %s -o %t && %t | FileCheck %s
}
program intnamesct;
type
  TPair = record
    A: Int16;
    B: UInt16;
  end;

function Square(N: Int32): Int32; compiletime;
begin
  Square := N * N;
end;

function Flip(N: UInt8): UInt8; compiletime;
begin
  Flip := 255 - N;
end;

function Pair(N: Int8): TPair; compiletime;
begin
  Result.A := N;
  Result.B := -N;
end;

function Top: UInt32; compiletime;
begin
  Top := High(UInt32);
end;

const
  S = Square(-9);
  F = Flip(55);
  P = Pair(-100);
  T = Top();
begin
  writeln(S, ' ', F, ' ', P.A, ' ', P.B, ' ', T);
end.
{ CHECK: 81 200 -100 100 4294967295
}
