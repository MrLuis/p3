{ TArray<T>, the built-in generic dynamic array: with 'specialize' (Free
  Pascal) or without (Delphi), the same type as 'array of T'.
  RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2 && %t.O2 | FileCheck %s
}
program tarraytest;
{$modeswitch advancedrecords}
type
  TInts = TArray<integer>;
  TPoint = record
    X, Y: integer;
    Tags: TArray<ansistring>;
  end;
  generic TStack<T> = class
    Items: TArray<T>;
    procedure Push(const V: T);
    function All: TArray<T>;
  end;
  TVisit = procedure(const A: TArray<integer>);
var
  A: TArray<integer>;
  B: specialize TArray<integer>;
  C: array of integer;
  D: TInts;
  Grid: TArray<TArray<char>>;
  P: TArray<TPoint>;
  S: specialize TStack<double>;
  V: TVisit;
  I: integer;
procedure TStack.Push(const V: T);
begin
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := V;
end;
function TStack.All: TArray<T>;
begin
  Result := Items;
end;
function Make(N: integer): TArray<integer>;
var
  K: integer;
begin
  SetLength(Result, N);
  for K := 0 to N - 1 do
    Result[K] := K * K;
end;
procedure Show(const X: TArray<integer>);
var
  K: integer;
begin
  for K in X do
    write(K, ' ');
  writeln;
end;
procedure Grow(var X: TArray<integer>);
begin
  SetLength(X, Length(X) + 1);
  X[High(X)] := 99;
end;
generic function Last<T>(const X: TArray<T>): T;
begin
  Result := X[High(X)];
end;
generic function Count<T>(const X: TArray<TArray<T>>): integer;
var
  Row: TArray<T>;
begin
  Result := 0;
  for Row in X do
    Result := Result + Length(Row);
end;
begin
  A := [1, 2, 3];
  B := A;
  C := B;
  D := C;
  Grow(C);
  Show(A);
  Show(C);
  Show(Make(5));
  writeln(Length(D), ' ', Last(A), ' ', Last(Make(4)), ' ', specialize Last<integer>(C));
  SetLength(Grid, 2, 3);
  Grid[1][2] := 'z';
  writeln(Grid[1, 2], ' ', specialize Count<char>(Grid));
  SetLength(P, 2);
  P[1].X := 7;
  P[1].Tags := ['a', 'bc'];
  writeln(P[1].X, ' ', P[1].Tags[1]);
  S := specialize TStack<double>.Create;
  S.Push(1.5);
  S.Push(2.5);
  writeln(Length(S.All), ' ', S.All[1]:0:1);
  S.Free;
  V := @Show;
  V(D);
  for I := Low(A) to High(A) do
    A[I] := -A[I];
  Show(A);
  A := nil;
  writeln(Length(A), ' ', A = nil);
end.
{ CHECK: 1 2 3
  CHECK-NEXT: 1 2 3 99
  CHECK-NEXT: 0 1 4 9 16
  CHECK-NEXT: 3 3 9 99
  CHECK-NEXT: z 6
  CHECK-NEXT: 7 bc
  CHECK-NEXT: 2 2.5
  CHECK-NEXT: 1 2 3
  CHECK-NEXT: -1 -2 -3
  CHECK-NEXT: 0 TRUE
}
