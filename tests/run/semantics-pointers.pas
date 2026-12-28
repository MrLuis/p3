// Pointers and objects as values (O16 of docs/verification-semantics.md): what
// p3 verify relies on is printed here.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 -fcontracts %s -o %t && %t | FileCheck %s
program semanticspointers;
{$H+}
type
  PInt = ^Integer;
  TBase = class
    Val: Integer;
    Next: TBase;
    constructor Create;
    function Me: TBase;
  end;
  TDerived = class(TBase)
  end;
  TPair = record
    P: PInt;
    O: TBase;
  end;
var
  A, B, G: TBase;
  D: TDerived;
  P, Q: PInt;
  U: Pointer;
  S, T: string;
  C1, C2: PChar;
  R1, R2: TPair;
  L: array[1..3] of TBase;

constructor TBase.Create;
begin
  WriteLn('O16a ', Next = nil, ' ', Assigned(Next));
  Val := 7;
end;

function TBase.Me: TBase;
begin
  Me := Self;
end;

procedure Clear;
begin
  G := nil;
end;

procedure Other(O: TBase);
begin
  O.Val := 8; // (the object, not the variable)
  O := nil;
end;

procedure Reset(var O: TBase);
begin
  O := nil;
end;

begin
  // A field of a new object is nil before its constructor runs.
  A := TBase.Create;
  // CHECK: O16a TRUE FALSE
  // = tells whether they are the same object or address, not equal ones.
  B := A;
  WriteLn('O16b ', A = B, ' ', A <> nil, ' ', Assigned(B), ' ', A.Me = A);
  // CHECK-NEXT: O16b TRUE TRUE TRUE TRUE
  New(P); New(Q);
  P^ := 1; Q^ := 1;
  WriteLn('O16c ', P = Q, ' ', P <> nil);
  // CHECK-NEXT: O16c FALSE TRUE
  S := 'abc'; T := 'ab'; T := T + 'c';
  C1 := PChar(S); C2 := PChar(T);
  WriteLn('O16d ', C1 = C2, ' ', S = T);
  // CHECK-NEXT: O16d FALSE TRUE
  // Another type of pointer is the same address.
  U := P;
  WriteLn('O16e ', U = Pointer(P), ' ', PInt(U) = P);
  // CHECK-NEXT: O16e TRUE TRUE
  // An object of a derived class is the same one as its base class.
  D := TDerived.Create;
  // CHECK-NEXT: O16a TRUE FALSE
  G := D;
  WriteLn('O16f ', G = D);
  // CHECK-NEXT: O16f TRUE
  // What is done to an object, or to what a pointer points to, does not change
  // the variable; a routine can change a global one.
  Other(A);
  WriteLn('O16g ', A = B, ' ', A.Val);
  // CHECK-NEXT: O16g TRUE 8
  Clear;
  WriteLn('O16h ', G = nil);
  // CHECK-NEXT: O16h TRUE
  G := A;
  Reset(G);
  WriteLn('O16i ', G = nil, ' ', A = nil);
  // CHECK-NEXT: O16i TRUE FALSE
  // Records and arrays copy them.
  R1.P := P; R1.O := A;
  R2 := R1;
  R1.P := nil;
  L[1] := A; L[2] := nil;
  WriteLn('O16j ', R2.P = P, ' ', R2.O = A, ' ', L[1] = A, ' ', L[2] = nil);
  // CHECK-NEXT: O16j TRUE TRUE TRUE TRUE
  // Freeing leaves the variables as they are.
  A.Free;
  Dispose(P);
  WriteLn('O16k ', A = B, ' ', A = nil, ' ', P = nil);
  // CHECK-NEXT: O16k TRUE FALSE FALSE
  Dispose(Q);
  D.Free;
end.
