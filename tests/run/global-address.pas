// Constant addresses inside global variables, dereferenced and compared with nil.
// The compilers must also leave out the same nil checks (selfhost/parity.test
// compares the code of this file).
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc --emit-llvm %s -o - | FileCheck %s --check-prefix=IR
// IR-NOT: icmp {{eq|ne}} ptr getelementptr inbounds ([8 x i8], ptr @pas.h
// IR-NOT: icmp {{eq|ne}} ptr null
program globaladdr;
type
  TRec = record A, B: integer; C: array[1..3] of word; end;
  PInt = ^integer;
var
  H: array[0..7] of byte;
  R: TRec;
  M: array[1..3, 1..4] of integer;
  P: pointer;
  I: integer;
begin
  for I := 0 to 7 do
    H[I] := 0;
  H[2] := 7;
  R.B := 3;
  R.C[2] := 9;
  M[2, 3] := 4;
  M[2, 1] := 6;
  // CHECK: 0 7 0
  writeln(PWord(@H[0])^, ' ', PWord(@H[2])^, ' ', PWord(@H[6])^);
  // CHECK-NEXT: 0 3 9
  writeln(PInt(@R)^, ' ', PInt(@R.B)^, ' ', PWord(@R.C[2])^);
  // CHECK-NEXT: 4 6
  writeln(PInt(@M[2, 3])^, ' ', PInt(@M[2])^);
  PWord(@H[4])^ := 5;
  Inc(PInt(@R.B)^);
  P := @H[3];
  // CHECK-NEXT: FALSE FALSE TRUE FALSE TRUE FALSE
  writeln(@H[3] = nil, ' ', nil = @H[3], ' ', @H[3] <> nil, ' ', P = nil, ' ', Assigned(P), ' ', pointer(@R.B) = nil);
  I := 2;
  // CHECK-NEXT: 7 5 0 4
  writeln(PWord(@H[I])^, ' ', (PWord(@H[2]) + 1)^, ' ', PByte(@H[8 - 1])^, ' ', R.B);
end.
