{ Int8, Int16, Int32, UInt8, UInt16 and UInt32: Free Pascal's names for
  ShortInt, SmallInt, LongInt, Byte, Word and Cardinal, with their pointer
  types. They are the same types: for var parameters, overloads, generic
  instances and type helpers. The output is identical to Free Pascal 3.2.2's
  (fpc -Mobjfpc).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/int-type-names.expected
  RUN: %p3 --mode=objfpc -O2 -g %s -o %t.O2
  RUN: %t.O2 | diff - %S/int-type-names.expected
}
program inttypenames;
{$H+}
{$modeswitch typehelpers}

type
  TIndex = array[Int8] of Int16;
  TSmall = set of UInt8;
  TPacked = packed record
    A: Int8;
    B: UInt16;
    C: Int32;
    D: UInt8;
    E: Int16;
    F: UInt32;
  end;

  generic TBox<T> = class
    Value: T;
    procedure Put(const V: T);
  end;
  TLongBox = specialize TBox<LongInt>;
  TInt32Box = specialize TBox<Int32>;

  TLongHelper = type helper for LongInt
    function Doubled: LongInt;
  end;

procedure TBox.Put(const V: T);
begin
  Value := V;
end;

function TLongHelper.Doubled: LongInt;
begin
  Doubled := Self * 2;
end;

procedure Which(V: ShortInt); overload;
begin
  writeln('shortint ', V);
end;

procedure Which(V: Byte); overload;
begin
  writeln('byte ', V);
end;

procedure Which(V: SmallInt); overload;
begin
  writeln('smallint ', V);
end;

procedure Which(V: Word); overload;
begin
  writeln('word ', V);
end;

procedure Which(V: LongInt); overload;
begin
  writeln('longint ', V);
end;

procedure Which(V: LongWord); overload;
begin
  writeln('longword ', V);
end;

procedure Which(V: Int64); overload;
begin
  writeln('int64 ', V);
end;

{ the exact types of var parameters }
procedure Bump(var A: ShortInt; var B: SmallInt; var C: LongInt; var D: Byte;
               var E: Word; var F: LongWord);
begin
  Inc(A);
  Inc(B);
  Inc(C);
  Inc(D);
  Inc(E);
  Inc(F);
end;

function Kind(V: Int8): string;
begin
  case V of
    Low(Int8)..-1: Kind := 'negative';
    0: Kind := 'zero';
    1..High(Int8): Kind := 'positive';
  end;
end;

const
  Table: array[0..2] of UInt16 = (1, 40000, 65535);

var
  I8: Int8;
  I16: Int16;
  I32: Int32;
  U8: UInt8;
  U16: UInt16;
  U32: UInt32;
  L: LongInt;
  X: TIndex;
  S: TSmall;
  Box: TLongBox;
  P8: PInt8;
  P16: PInt16;
  P32: PInt32;
  Q8: PUInt8;
  Q16: PUInt16;
  Q32: PUInt32;
  PL: PLongInt;
  PB: PByte;
begin
  writeln(SizeOf(Int8), SizeOf(UInt8), SizeOf(Int16), SizeOf(UInt16),
          SizeOf(Int32), SizeOf(UInt32), ' ', SizeOf(TPacked));
  writeln(Low(Int8), ' ', High(Int8), ' ', Low(UInt8), ' ', High(UInt8));
  writeln(Low(Int16), ' ', High(Int16), ' ', Low(UInt16), ' ', High(UInt16));
  writeln(Low(Int32), ' ', High(Int32), ' ', Low(UInt32), ' ', High(UInt32));

  { casts keep the low bits and sign- or zero-extend them }
  L := -60000;
  {$R-}
  writeln(Int8(L), ' ', UInt8(L), ' ', Int16(L), ' ', UInt16(L), ' ',
          Int32(L), ' ', UInt32(L));

  I8 := -1;
  I16 := -1;
  I32 := -1;
  U8 := 1;
  U16 := 1;
  U32 := 1;
  Which(I8);
  Which(I16);
  Which(I32);
  Which(U8);
  Which(U16);
  Which(U32);
  Bump(I8, I16, I32, U8, U16, U32);
  writeln(I8, I16, I32, U8, U16, U32);

  writeln(Kind(-5), ' ', Kind(0), ' ', Kind(127));
  for I8 := Low(X) to High(X) do
    X[I8] := I8 * 2;
  writeln(Length(X), ' ', X[-128], ' ', X[127]);
  S := [UInt8(1), 200..202];
  writeln(201 in S, ' ', 199 in S);
  writeln(Table[1] + Table[2]);

  { one generic instance, and the helper of LongInt }
  Box := TInt32Box.Create;
  I32 := 21;
  Box.Put(I32);
  writeln(Box.Value, ' ', I32.Doubled);
  Box.Free;

  P8 := @I8;
  I8 := -7;
  P16 := @I16;
  I16 := -700;
  P32 := @I32;
  I32 := -70000;
  Q8 := @U8;
  U8 := 200;
  Q16 := @U16;
  U16 := 50000;
  Q32 := @U32;
  U32 := 3000000000;
  writeln(P8^, ' ', P16^, ' ', P32^, ' ', Q8^, ' ', Q16^, ' ', Q32^);
  PL := P32;
  PB := Q8;
  writeln(PL^, ' ', PB^);
end.
