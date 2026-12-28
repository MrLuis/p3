// Methods and the fields of Self (O12 of docs/verification-semantics.md): what
// p3 verify relies on is printed here.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 -fcontracts %s -o %t && %t | FileCheck %s
program semanticsmethods;
{$H+}
type
  TBase = class
    FTag: Integer;
    constructor Create(N: Integer);
    procedure Mark; virtual;
    procedure Run;
    procedure Same;
  end;
  TItem = class(TBase)
    FCount: Integer;
    FBuf: array[1..3] of Integer;
    property Count: Integer read FCount write FCount;
    procedure Mark; override;
    procedure Both;
    procedure Bare(N: Integer);
    procedure Step(N: Integer);
    procedure Keep(var N: Integer);
    procedure Quiet;
    procedure Wipe(const A: array of Integer);
    function Bump: Integer;
    procedure Calls;
    procedure Nested;
    procedure Same;
  end;
var
  Item: TItem;

constructor TBase.Create(N: Integer); begin FTag := N; end;
procedure TBase.Mark; begin FTag := 1; end;
procedure TBase.Run; begin Mark; end;
procedure TBase.Same; begin FTag := 100; end;

procedure Outside;
begin
  Item.FCount := 77;
end;

procedure TItem.Mark; begin FTag := 2; end;
procedure TItem.Both; begin inherited Mark; Write(FTag, ' '); Self.Mark; WriteLn(FTag); end;
procedure TItem.Same; begin FTag := 200; end;
procedure TItem.Step(N: Integer);
  requires FCount >= 0;
  ensures FCount = old(FCount) + N;
  modifies FCount;
begin
  Inc(FCount, N);
end;
procedure TItem.Bare(N: Integer); begin Step(N); Self.Step(N); WriteLn(FCount, ' ', Count, ' ', Self.Count); end;
procedure TItem.Keep(var N: Integer); begin FCount := 1; N := 2; WriteLn(FCount); end;
procedure TItem.Quiet; begin end;
procedure TItem.Wipe(const A: array of Integer); begin FBuf[1] := 0; WriteLn(A[0]); end;
function TItem.Bump: Integer; begin FCount := 9; FBuf[1] := 9; Bump := 1; end;
procedure TItem.Calls;
begin
  FCount := 5; Outside; Write(FCount, ' ');
  FCount := 5; Write(FCount + Bump, ' ', FCount, ' ');
  FBuf[1] := 5; Write(FBuf[Bump], ' ');
  FCount := 5; Count := Count + 1; Quiet; WriteLn(FCount);
end;
procedure TItem.Nested;
  procedure Inner;
  begin
    FCount := 8;
  end;
begin
  FCount := 5; Inner; WriteLn(FCount);
end;

begin
  // A new object is all zeros before its constructor runs.
  Item := TItem.Create(4);
  WriteLn('O12c ', Item.FTag, ' ', Item.FCount, ' ', Item.FBuf[3]);
  // CHECK: O12c 4 0 0
  // A constructor that is called on an object that exists does not clear it.
  Item.FCount := 3; Item.Create(6);
  WriteLn('O12k ', Item.FTag, ' ', Item.FCount);
  // CHECK-NEXT: O12k 6 3
  // inherited calls the parent's method; a virtual method is the object's.
  Write('O12i '); Item.Both;
  // CHECK-NEXT: O12i 1 2
  TBase(Item).Run; Write('O12v ', Item.FTag);
  // (one that is not virtual: that of the class it is written in)
  TBase(Item).Same; Write(' ', Item.FTag); Item.Same; WriteLn(' ', Item.FTag);
  // CHECK-NEXT: O12v 2 100 200
  // F, Self.F and a property that is a field are the same place.
  Item.FCount := 1; Write('O12p '); Item.Bare(2);
  // CHECK-NEXT: O12p 5 5 5
  // A routine can change a field through another name of the object, and so can
  // a method; a field is read when it is evaluated, an element after its index.
  Write('O12o '); Item.Calls;
  // CHECK-NEXT: O12o 77 6 9 9 6
  Write('O12n '); Item.Nested;
  // CHECK-NEXT: O12n 8
  // A var parameter can be a field (assumed not to be, as with globals: O6).
  Write('O12a '); Item.Keep(Item.FCount);
  // CHECK-NEXT: O12a 2
  // A const parameter that is an array is not a copy: a field given to a method
  // that changes the field changes too (refused, by what the method modifies).
  Item.FBuf[1] := 5; Write('O12b '); Item.Wipe(Item.FBuf);
  // CHECK-NEXT: O12b 0
  Item.Free;
end.
