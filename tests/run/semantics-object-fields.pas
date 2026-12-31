// The fields of objects that a routine is given (O21 of
// docs/verification-semantics.md): what p3 verify relies on is printed here.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 -fcontracts %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -dNILFIELD %s -o %t && not %t 2>&1 | FileCheck %s --check-prefix=NILFIELD
// RUN: %p3 --mode=objfpc -dNILTEXT %s -o %t && not %t 2>&1 | FileCheck %s --check-prefix=NILFIELD
// RUN: %p3 --mode=objfpc -dNILITEM %s -o %t && not %t 2>&1 | FileCheck %s --check-prefix=NILFIELD
program semanticsobjectfields;
{$H+}
type
  TDigit = 1..9;
  TBox = class
  private
    FSize: Integer;
  public
    Next: TBox;
    Name: string;
    Look: array[0..3] of Integer;
    Digits: array[0..1] of TDigit;
    List: array of Integer;
    constructor Create(O: TBox);
    function Bump: Integer;
    procedure Put(O: TBox);
    property Size: Integer read FSize write FSize;
  end;
  TBig = class(TBox)
  end;
var
  A, B: TBox;
  D: TBig;
  S: string;
  L: array of Integer;

constructor TBox.Create(O: TBox);
begin
  // All zeros, also where the type does not hold 0, and also when it is read
  // through another variable.
  WriteLn('O21a ', Self.FSize, ' ', Ord(Self.Digits[0]), ' ', Length(Self.Name));
end;

function TBox.Bump: Integer;
begin
  Look[0] := 5;
  FSize := FSize + 1;
  Bump := 0;
end;

procedure TBox.Put(O: TBox);
begin
  FSize := 2;
  Name := 'ab';
  SetLength(List, 3);
  WriteLn('O21b ', O.FSize, ' ', O.Size, ' ', O.Name, ' ', Length(O.List));
end;

procedure Store(O: TBox);
begin
  O.FSize := 40;
end;

function Get(O: TBox): Integer;
begin
  Get := O.FSize;
end;

begin
  A := TBox.Create(nil);
  // CHECK: O21a 0 0 0
  B := TBox.Create(A);
  // CHECK-NEXT: O21a 0 0 0
  // Two names for one object: a store through one is read through the other.
  // Another object keeps its own.
  A.Put(A);
  // CHECK-NEXT: O21b 2 2 ab 3
  A.Put(B);
  // CHECK-NEXT: O21b 0 0  0
  // A call can change a field of any object that it can reach.
  B.Next := A;
  Store(B.Next);
  WriteLn('O21c ', A.FSize, ' ', B.Next.FSize, ' ', B.FSize);
  // CHECK-NEXT: O21c 40 40 0
  // A number is read when it is evaluated, before a call that follows it; the
  // object of an array element before the index, the element after it.
  A.Look[0] := 1;
  WriteLn('O21d ', A.FSize + A.Bump + A.FSize, ' ', A.Look[A.Bump]);
  // CHECK-NEXT: O21d 81 5
  // The field that a class gets from its parent is the same field.
  D := TBig.Create(nil);
  // CHECK-NEXT: O21a 0 0 0
  D.FSize := 6;
  B.Next := D;
  WriteLn('O21e ', B.Next.FSize, ' ', Get(D));
  // CHECK-NEXT: O21e 6 6
  // A string is a value, a dynamic array the same array.
  S := A.Name;
  L := A.List;
  S[1] := 'x';
  L[0] := 9;
  WriteLn('O21f ', A.Name, ' ', A.List[0]);
  // CHECK-NEXT: O21f ab 9
  // Of nil there is none.
  B.Next := nil;
  Flush(Output);
  {$ifdef NILFIELD}
  WriteLn(B.Next.Size);
  {$endif}
  {$ifdef NILTEXT}
  WriteLn(Length(B.Next.Name));
  {$endif}
  {$ifdef NILITEM}
  WriteLn(B.Next.Look[1]);
  {$endif}
  // NILFIELD: O21f
  // NILFIELD: use of a nil object reference
  WriteLn('O21g ', B.Next = nil);
  // CHECK-NEXT: O21g TRUE
  A.Free;
  B.Free;
  D.Free;
end.
