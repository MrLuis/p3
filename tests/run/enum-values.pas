{ Enumeration values with a number, (A = 5, B, C = 2), as in Free Pascal and
  Delphi: a value without one has the next after the value before. The numbers
  can be negative, repeat, be in any order and leave gaps.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/enum-values.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/enum-values.expected
  RUN: %p3 --mode=objfpc -O2 --fno-range-checks --fno-overflow-checks %s -o %t.unchecked
  RUN: %t.unchecked | diff - %S/enum-values.expected
}
program enumvalues;

const
  Base = 100;

type
  TStatus = (Auto = 0, Other = 1);
  TLevel = (Low1 = 1, Low2, High1 = $10, High2);
  TSign = (Minus = -2, MinusOne, Zero, Plus = 5);
  TOrder = (Five = 5, Two = 2, Three, AlsoFive = 5);
  TExpr = (E0 = Base + 1, E1 = Ord(E0) * 2, E2 = E0, E3 := 7, E4 = 1 shl 20);
  TWide = (Least = -2147483648, Greatest = 2147483647);
  TBits = (Bit0 = 0, Bit3 = 3, Bit7 = 7);
  TBitSet = set of TBits;
  TLevelSet = set of TLevel;
  TFewSigns = MinusOne..Zero;
  TPackedRec = bitpacked record
    S: TSign;
    L: TLevel;
    B: TBits;
  end;

  THolder = class
  public type
    TKind = (kNone = -1, kFirst = 10, kSecond);
  public
    Kind: TKind;
  end;

{$scopedenums on}
  TColor = (Red = 1, Green = 2, Blue = 4);
{$scopedenums off}

const
  Names: array[TStatus] of string[8] = ('auto', 'other');
  Signs: array[TSign] of longint = (20, 10, 0, 1, 2, 3, 4, 50);
  First: TSign = Minus;

function NameOf(L: TLevel): string;
begin
  case L of
    Low1..Low2: Result := 'low';
    High1: Result := 'high1';
    High2: Result := 'high2';
  else
    Result := 'none';
  end;
end;

{ Every value has an arm: the numbers in the gaps need none. }
function Weight(S: TSign): longint;
begin
  Result := case S of Minus: 1; MinusOne: 2; Zero: 3; Plus: 4; end;
end;

function Same(A: TSign; B: longint): boolean;
begin
  Result := Ord(A) = B;
end;

var
  L: TLevel;
  S, S2: TSign;
  N: longint;
  I64: int64;
  Bits: TBitSet;
  Levels: TLevelSet;
  B: TBits;
  P: TPackedRec;
  H: THolder;
  A: array[TSign] of byte;
  D: array of TSign;
  Few: TFewSigns;
begin
  writeln(Ord(Auto), ' ', Ord(Other), ' ', Names[Other], ' ', Succ(Auto));
  writeln(Ord(Low2), ' ', Ord(High1), ' ', Ord(High2), ' ', High2);
  writeln(Ord(Minus), ' ', Ord(MinusOne), ' ', Ord(Zero), ' ', Ord(Plus));
  writeln(Ord(Low(TSign)), ' ', Ord(High(TSign)), ' ', Low(TOrder), ' ', High(TOrder));
  writeln(Ord(E0), ' ', Ord(E1), ' ', Ord(E2), ' ', Ord(E3), ' ', Ord(E4));
  writeln(Ord(Least), ' ', Ord(Greatest), ' ', Least, ' ', Greatest);
  writeln(SizeOf(TSign), ' ', SizeOf(TPackedRec), ' ', SizeOf(TBitSet));

  { a repeated number: the first of its names }
  writeln(AlsoFive, ' ', E2, ' ', Five = AlsoFive);

  { negative numbers in variables: order, conversion, arrays }
  S := Minus;
  S2 := Plus;
  N := Ord(S);
  I64 := Ord(S);
  writeln(N, ' ', I64, ' ', S < S2, ' ', S > Zero, ' ', S:10, '|');
  writeln(Same(S, -2), ' ', Same(TSign(-1), -1), ' ', TSign(N));
  writeln(Signs[S], ' ', Signs[Plus], ' ', SizeOf(A), ' ', First);
  for S := Low(TSign) to High(TSign) do
    A[S] := Ord(S) + 2;
  N := 0;
  for S := High(TSign) downto Low(TSign) do
    N := N * 2 + A[S];
  writeln(N);
  SetLength(D, 2);
  D[1] := MinusOne;
  writeln(D[1], ' ', Weight(D[1]), ' ', Weight(Plus));
  for Few in TFewSigns do
    write(Few, ' ');
  writeln;

  { a case }
  L := High1;
  writeln(NameOf(Low2), ' ', NameOf(L), ' ', NameOf(High2), ' ', NameOf(TLevel(9)));

  { sets: the numbers are the members }
  Bits := [Bit0, Bit7];
  Bits := Bits + [Bit3] - [Bit0];
  for B in Bits do
    write(B, ' ');
  writeln(Bit7 in Bits, ' ', Bit0 in Bits);
  Levels := [Low1..High1];
  writeln(High1 in Levels, ' ', High2 in Levels);

  { bitpacked fields, a negative one too }
  P.S := MinusOne;
  P.L := High2;
  P.B := Bit7;
  writeln(P.S, ' ', P.L, ' ', P.B, ' ', Ord(P.S));

  { nested in a class, and scoped }
  H := THolder.Create;
  H.Kind := THolder.kSecond;
  writeln(H.Kind, ' ', Ord(H.Kind), ' ', Ord(THolder.TKind.kNone));
  H.Free;
  writeln(Ord(TColor.Green) or Ord(TColor.Blue), ' ', TColor.Blue);
end.
