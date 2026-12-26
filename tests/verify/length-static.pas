{ Length of a static array in a proof: the number of elements of its first
  dimension (O8 of docs/verification-semantics.md; the compiled program
  agrees in tests/run/semantics-arrays.pas).
  REQUIRES: z3
  RUN: not %p3-project verify --mode=objfpc %s | FileCheck %s
  CHECK: proved   Put (
  CHECK: proved   Row (
  CHECK: failed   Wrong: ensures
}
program v;
type
  T = array[2..6] of Integer;
  TGrid = array[1..3, 0..7] of Integer;
procedure Put(var A: T; I: Integer);
  requires (I >= 0) and (I < Length(A));
  ensures Length(A) = High(A) - Low(A) + 1;
begin
  A[Low(A) + I] := 1;
end;
procedure Row(var G: TGrid; I: Integer);
  requires (I >= 1) and (I <= Length(G));
  ensures Length(G) = 3;
begin
  G[I][0] := 1;
end;
procedure Wrong(var A: T);
  ensures Length(A) = 4;
begin
end;
begin
end.
