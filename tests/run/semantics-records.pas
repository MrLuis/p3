// The rules of docs/verification-semantics.md about the record a function returns (O13) and
// about records with variants (O14). tests/verify/record-results.test proves the same facts.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t.o2 && %t.o2 | FileCheck %s
program semanticsrecords;
type
  TPoint = record X, Y: Integer; end;
  TBig = record A: array[0..15] of Int64; end;
  TBits = record
    Kind: Integer;
    case Integer of
      0: (Whole: Cardinal; Rest: Word);
      1: (Same: Cardinal; Also: Word; More: Byte);
  end;
var
  Home, P: TPoint;
  Big: TBig;
  B, C: TBits;
  G: TGUID;
  I: Integer;
// Each writes its result before it is done reading its argument or the global.
function Swap(const P: TPoint): TPoint;
begin Result.X := P.Y; Result.Y := P.X; end;
function FromHome: TPoint;
begin Result.X := 9; Result.Y := Home.X; end;
function Reversed(const T: TBig): TBig;
var I: Integer;
begin for I := 0 to 15 do Result.A[I] := T.A[15 - I]; end;
begin
  P.X := 1; P.Y := 2;
  P := Swap(P);
  // CHECK: 2 1
  WriteLn(P.X, ' ', P.Y);
  Home := P; Home := FromHome;
  // CHECK-NEXT: 9 2
  WriteLn(Home.X, ' ', Home.Y);
  for I := 0 to 15 do Big.A[I] := I;
  Big := Reversed(Big);
  // CHECK-NEXT: 15 8 7 0
  WriteLn(Big.A[0], ' ', Big.A[7], ' ', Big.A[8], ' ', Big.A[15]);
  // A call used as an argument, twice.
  P := Swap(Swap(P));
  // CHECK-NEXT: 2 1
  WriteLn(P.X, ' ', P.Y);
  // The same fields of two variants are one field; the fixed part is apart from them.
  B.Kind := 3; B.Whole := 70000; B.Rest := 9;
  // CHECK-NEXT: 70000 9
  WriteLn(B.Same, ' ', B.Also);
  B.Same := 5; C := B;
  // CHECK-NEXT: 3 5 9
  WriteLn(C.Kind, ' ', C.Whole, ' ', C.Also);
  FillChar(G, SizeOf(G), 0);
  G.D1 := 4000000000; G.D2 := 2; G.D3 := 3; G.D4[7] := 4;
  // CHECK-NEXT: 4000000000 2 3 0 4
  WriteLn(G.Data1, ' ', G.Data2, ' ', G.Data3, ' ', G.Data4[0], ' ', G.Data4[7]);
end.
