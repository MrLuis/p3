{ Unit arena: blocks taken from chunks and given back all at once.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/arenablocks.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/arenablocks.expected
}
{$H+}
{$heapstats debug}
program arenat;
uses SysUtils, arena;

type
  PNode = ^TNode;
  TNode = record
    Value: Integer;
    Next: PNode;
  end;

  TNamed = record
    Name: string;
  end;
  PNamed = ^TNamed;

function Address(P: Pointer): PtrUInt;
begin
  unsafe
    Result := PtrUInt(PArenaByte(P) - PArenaByte(nil));
  end;
end;

function AllZero(P: PArenaByte; N: Integer): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 0 to N - 1 do
    if P[I] <> 0 then
      Result := False;
end;

procedure Blocks;
var
  A: TArena;
  Head, N: PNode;
  I, Sum: Integer;
begin
  A := TArena.Create(256);
  defer A.Free;
  WriteLn('empty: ', A.Used, ' ', A.Reserved);
  Head := nil;
  for I := 1 to 100 do
  begin
    N := specialize ArenaNew<PNode>(A);
    N^.Value := I;
    N^.Next := Head;
    Head := N;
  end;
  Sum := 0;
  N := Head;
  while N <> nil do
  begin
    Sum := Sum + N^.Value;
    N := N^.Next;
  end;
  WriteLn('sum: ', Sum);
  WriteLn('used: ', A.Used = 100 * SizeOf(TNode));
  WriteLn('several chunks: ', A.Reserved > 256);
end;

procedure Alignment;
var
  A: TArena;
  Al, I: Integer;
  Ok: Boolean;
begin
  A := TArena.Create(128);
  defer A.Free;
  Ok := True;
  Al := 1;
  while Al <= 4096 do
  begin
    for I := 1 to 3 do
    begin
      A.Alloc(1, 1);
      if Address(A.Alloc(I, Al)) mod PtrUInt(Al) <> 0 then
        Ok := False;
    end;
    Al := Al * 2;
  end;
  WriteLn('aligned: ', Ok);
  WriteLn('default: ', Address(A.Alloc(3)) mod ArenaAlign = 0);
  WriteLn('empty blocks differ: ', A.Alloc(0) <> A.Alloc(0));
end;

procedure Reuse;
var
  A: TArena;
  First, P: PArenaByte;
  Held: PtrUInt;
  I, Round: Integer;
  Zero, Kept: Boolean;
begin
  A := TArena.Create(512);
  defer A.Free;
  First := A.Alloc(100);
  FillChar(First^, 100, 255);
  { larger than a chunk }
  P := A.Alloc(10000);
  Zero := AllZero(P, 10000);
  FillChar(P^, 10000, 255);
  for I := 1 to 20 do
    FillChar(PArenaByte(A.Alloc(100))^, 100, 255);
  Held := A.Reserved;
  Kept := True;
  for Round := 1 to 3 do
  begin
    A.Reset;
    if A.Used <> 0 then
      Kept := False;
    P := A.Alloc(100);
    if P <> First then
      Kept := False;
    Zero := Zero and AllZero(P, 100);
    P := A.Alloc(10000);
    Zero := Zero and AllZero(P, 10000);
    for I := 1 to 20 do
      Zero := Zero and AllZero(A.Alloc(100), 100);
  end;
  WriteLn('zeroed: ', Zero);
  WriteLn('same memory: ', Kept);
  WriteLn('no growth: ', A.Reserved = Held);
end;

procedure Managed;
var
  A: TArena;
  R: PNamed;
  S: string;
begin
  A := TArena.Create;
  defer A.Free;
  R := specialize ArenaNew<PNamed>(A);
  S := 'bos';
  R^.Name := S + 's';
  WriteLn('name: ', R^.Name);
  { the arena does not release it: the program does }
  R^.Name := '';
end;

{ Poison: what Reset drops reads as ArenaPoison, in every chunk used, and the
  next blocks are zeroed as ever. }
procedure Poisoned;
var
  A: TArena;
  P: array[0..9] of PArenaByte;
  I, J, Round: Integer;
  Dead, Zero: Boolean;
begin
  A := TArena.Create(256);
  defer A.Free;
  WriteLn('off by default: ', not A.Poison);
  A.Poison := True;
  A.Reset;                  { nothing to fill yet }
  Dead := True;
  Zero := True;
  for Round := 1 to 3 do
  begin
    for I := 0 to 9 do
    begin
      P[I] := A.Alloc(100);
      Zero := Zero and AllZero(P[I], 100);
      FillChar(P[I]^, 100, 1);
    end;
    A.Reset;
    { a stale read, on purpose }
    for I := 0 to 9 do
      for J := 0 to 99 do
        if P[I][J] <> ArenaPoison then
          Dead := False;
  end;
  WriteLn('poisoned: ', Dead);
  WriteLn('zeroed again: ', Zero);
end;

procedure Refused(Size, Align: PtrInt);
var
  A: TArena;
begin
  A := TArena.Create;
  defer A.Free;
  try
    A.Alloc(Size, Align);
    WriteLn('accepted');
  except
    on E: EArena do
      WriteLn(E.Message);
  end;
end;

begin
  Blocks;
  Alignment;
  Reuse;
  Managed;
  Poisoned;
  Refused(-1, 8);
  Refused(High(PtrInt), 8);
  Refused(8, 3);
  Refused(8, 0);
  try
    TArena.Create(0).Free;
  except
    on E: EArena do
      WriteLn(E.Message);
  end;
end.
