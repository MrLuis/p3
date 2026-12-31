// Storing in the fields of objects (O22 of docs/verification-semantics.md):
// what p3 verify relies on is printed here.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 -fcontracts %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -dNILSTORE %s -o %t && not %t 2>&1 | FileCheck %s --check-prefix=NIL
// RUN: %p3 --mode=objfpc -dNILINC %s -o %t && not %t 2>&1 | FileCheck %s --check-prefix=NIL
// RUN: %p3 --mode=objfpc -dNILVAR %s -o %t && not %t 2>&1 | FileCheck %s --check-prefix=NIL
program semanticsobjectstores;
{$H+}
uses SysUtils;
type
  TInts = array of Integer;
  TLook = array[0..3] of Integer;
  TBox = class
    Size: Integer;
    Name: string;
    Look: TLook;
    List: TInts;
    Next: TBox;
    procedure Put(O: TBox);
  end;
var
  A, B, G: TBox;

procedure Reset;
begin
  A.Size := 1; B.Size := 1;
  A.Name := 'abc'; B.Name := 'abc';
  FillChar(A.Look, SizeOf(A.Look), 0); FillChar(B.Look, SizeOf(B.Look), 0);
  SetLength(A.List, 1); SetLength(B.List, 1);
  G := A;
end;

procedure Show(const S: string);
begin
  WriteLn(S, ' A ', A.Size, ' ', A.Name, ' ', A.Look[0], A.Look[1], ' ', Length(A.List),
          ' B ', B.Size, ' ', B.Name, ' ', B.Look[0], B.Look[1], ' ', Length(B.List));
end;

{ N, and G is the other object from here on }
function Swap(N: Integer): Integer;
begin
  if G = A then G := B else G := A;
  Swap := N;
end;

function SwapText: string;
begin
  SwapText := 'x' + Chr(Swap(121));
end;

procedure TBox.Put(O: TBox);
begin
  Size := 2;
  O.Size := 3;
  O.Name := O.Name + 'd';
  WriteLn('O22a ', Size, ' ', Name);
end;

procedure SetTo(var V: Integer; N: Integer);
begin
  V := N;
end;

procedure SetAndFail(var V: Integer);
begin
  V := 8;
  raise Exception.Create('stop');
end;

procedure Tail(O: TBox);
  requires (O <> nil) and (O.Next <> nil);
  modifies O.Next.Size, O.Next;
begin
  O.Next.Size := 4;
  O.Next := nil;
end;

begin
  A := TBox.Create;
  B := TBox.Create;
  // A store through one name of an object is one through all of them, and
  // changes no other object.
  Reset;
  A.Put(A);
  // CHECK: O22a 3 abcd
  A.Put(B);
  // CHECK-NEXT: O22a 2 abcd
  Show('O22b');
  // CHECK-NEXT: O22b A 2 abcd 00 1 B 3 abcd 00 1

  // The value is evaluated before the object that gets it...
  Reset;
  G.Size := Swap(5);
  Show('O22c');
  // CHECK-NEXT: O22c A 1 abc 00 1 B 5 abc 00 1
  Reset;
  G.Name := SwapText;
  Show('O22d');
  // CHECK-NEXT: O22d A 1 abc 00 1 B 1 xy 00 1
  Reset;
  G.Look[1] := Swap(6);
  Show('O22e');
  // CHECK-NEXT: O22e A 1 abc 00 1 B 1 abc 06 1
  // ... and the object before the index of an element.
  Reset;
  G.Look[Swap(1)] := 7;
  Show('O22f');
  // CHECK-NEXT: O22f A 1 abc 07 1 B 1 abc 00 1
  // The object that Inc, SetLength, Insert, Delete and FillChar change, and that
  // of a var argument, is the one from before the other arguments.
  Reset;
  Inc(G.Size, Swap(5));
  SetTo(G.Size, Swap(9));
  Show('O22g');
  // CHECK-NEXT: O22g A 6 abc 00 1 B 9 abc 00 1
  Reset;
  SetLength(G.Name, Swap(2));
  SetLength(G.List, Swap(2));
  Show('O22h');
  // CHECK-NEXT: O22h A 1 ab 00 1 B 1 abc 00 2
  Reset;
  Insert('x', G.Name, Swap(1));
  Delete(G.Name, Swap(1), 2);
  Show('O22i');
  // CHECK-NEXT: O22i A 1 xabc 00 1 B 1 c 00 1
  Reset;
  A.Look[0] := 1;
  FillChar(G.Look, Swap(16), 0);
  Show('O22j');
  // CHECK-NEXT: O22j A 1 abc 00 1 B 1 abc 00 1

  // What a var parameter got is in the field also when the call raises.
  Reset;
  try
    SetAndFail(G.Size);
  except
    Show('O22k');
  end;
  // CHECK-NEXT: O22k A 8 abc 00 1 B 1 abc 00 1

  // An array is copied, a dynamic array is the same one until SetLength.
  Reset;
  A.Look[1] := 5;
  B.Look := A.Look;
  A.Look[1] := 6;
  A.List[0] := 1;
  B.List := A.List;
  A.List[0] := 2;
  WriteLn('O22l ', B.Look[1], ' ', B.List[0]);
  // CHECK-NEXT: O22l 5 2
  SetLength(A.List, 1);
  A.List[0] := 3;
  WriteLn('O22m ', B.List[0]);
  // CHECK-NEXT: O22m 2

  // `modifies O.Next.Size` is about the object that O.Next was at the start.
  A.Next := B;
  Tail(A);
  WriteLn('O22n ', B.Size, ' ', A.Next = nil);
  // CHECK-NEXT: O22n 4 TRUE

  Flush(Output);
  G := nil;
  {$ifdef NILSTORE}
  G.Size := 1;
  {$endif}
  {$ifdef NILINC}
  Inc(G.Size);
  {$endif}
  {$ifdef NILVAR}
  SetTo(G.Size, 1);
  {$endif}
  // NIL: O22n
  // NIL: use of a nil object reference
  A.Free;
  B.Free;
end.
