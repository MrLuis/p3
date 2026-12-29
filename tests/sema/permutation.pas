// permutation(A, B) is a word only in a contract or a loop clause, and only
// where nothing else has the name. Its arguments are two arrays of the same
// element type; there, and only there, old takes a whole array.
// RUN: not %p3 --mode=objfpc %s 2>&1 | FileCheck %s
// RUN: %p3 --mode=objfpc -dOWN -fcontracts %s -o %t && %t | FileCheck %s --check-prefix=OWN
program permutations;
type
  TRow = array[1..3] of Integer;
  TReals = array[1..3] of Double;
{$IFDEF OWN}
function Permutation(const A, B: TRow): Boolean;
begin
  WriteLn('own');
  Result := A[1] = B[1];
end;
procedure P(var A: TRow; const B: TRow);
  requires permutation(A, B);
begin
end;
{$ELSE}
procedure P(var A: TRow; const B: array of Integer; const C: TReals; N: Integer);
  // (allowed)
  ensures permutation(A, B) and permutation(old(A), (old(A)));
  // CHECK: :[[#@LINE+1]]:11: error: 'permutation' expects two arrays
  ensures permutation(A);
  // CHECK: :[[#@LINE+1]]:11: error: 'permutation' expects arrays of the same element type, not 'integer' and 'real'
  ensures permutation(A, C);
  // CHECK: :[[#@LINE+1]]:26: error: 'permutation' expects an array, not 'integer'
  ensures permutation(A, N);
  // CHECK: :[[#@LINE+1]]:11: error: 'old' of a value of type 'TRow' is not supported
  ensures old(A)[1] = 1;
begin
  // CHECK: :[[#@LINE+1]]:6: error: use of undeclared identifier 'permutation'
  if permutation(A, B) then
    A[1] := 2;
end;
{$ENDIF}
var
  R: TRow;
begin
  {$IFDEF OWN}
  P(R, R); // OWN: own
  {$ENDIF}
end.
