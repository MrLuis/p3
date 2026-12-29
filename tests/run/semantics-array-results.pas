// What a function that returns a static array gives (rule O13 of
// docs/verification-semantics.md): an array of its own. While the function
// fills it, the variable that will get it keeps its elements, also when the
// function reads that variable by its name or as its argument.
// RUN: %p3 --mode=objfpc -O0 %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t2 && %t2 | FileCheck %s
program semanticsarrayresults;
type
  TRow = array[0..3] of Integer;
  TBig = array[0..99] of Int64;
  TGrid = array[0..2] of TRow;
  TBox = class
    R: TRow;
    function Turned: TRow;
  end;
var
  G: TRow;
  B: TBig;
  M: TGrid;
  X: TBox;

function Turn(const A: TRow): TRow;
var
  I: Integer;
begin
  for I := 0 to 3 do
    Result[I] := A[3 - I];
end;

function TurnG: TRow;
var
  I: Integer;
begin
  for I := 0 to 3 do
    Result[I] := G[3 - I];
end;

{ (what it changes after the copy is not in the result) }
function Taken: TRow;
begin
  Result := G;
  G[0] := 100;
end;

function TurnB(const A: TBig): TBig;
var
  I: Integer;
begin
  for I := 0 to 99 do
    Result[I] := A[99 - I];
end;

function TBox.Turned: TRow;
var
  I: Integer;
begin
  for I := 0 to 3 do
    Result[I] := R[3 - I];
end;

function Fails(const A: TRow): TRow;
begin
  Result[0] := 55;
  Result[1] := 1 div (A[0] - A[0]);
end;

function Sum(const A: array of Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(A) do
    Result := Result * 10 + A[I];
end;

procedure Show(const A: TRow);
begin
  WriteLn(A[0], ' ', A[1], ' ', A[2], ' ', A[3]);
end;

var
  I: Integer;
begin
  for I := 0 to 3 do
    G[I] := I;
  G := Turn(G);
  Show(G); // CHECK: 3 2 1 0
  G := TurnG;
  Show(G); // CHECK-NEXT: 0 1 2 3
  G := Taken;
  Show(G); // CHECK-NEXT: 0 1 2 3
  WriteLn(Sum(Taken), ' ', G[0]); // CHECK-NEXT: 123 100
  for I := 0 to 99 do
    B[I] := I;
  B := TurnB(B);
  WriteLn(B[0], ' ', B[50], ' ', B[99]); // CHECK-NEXT: 99 49 0
  G[0] := 0;
  M[1] := G;
  M[1] := Turn(M[1]);
  Show(M[1]); // CHECK-NEXT: 3 2 1 0
  X := TBox.Create;
  X.R := G;
  X.R := X.Turned;
  Show(X.R); // CHECK-NEXT: 3 2 1 0
  X.Free;
  try
    G := Fails(G);
  except
    WriteLn('stopped');
  end;
  Show(G);
  // CHECK-NEXT: stopped
  // CHECK-NEXT: 0 1 2 3
end.
