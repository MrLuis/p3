program vectormemoryerrors;
type
  TB16 = vector[16] of Byte;
  T3 = vector[3] of Byte;
  TArr = array[0..31] of Byte;
  TWide = array[0..31] of Integer;
  TReals = array[0..7] of Double;
  TBits = bitpacked array[0..127] of Boolean;
var
  V: TB16;
  W: T3;
  A: TArr;
  Wide: TWide;
  Reals: TReals;
  Bits: TBits;
  S: AnsiString;
  Short: string[40];
  I: Integer;
  R: Double;

function MakeArray: TArr;
begin
  MakeArray := A
end;

function MakeString: AnsiString;
begin
  MakeString := S
end;

procedure Writes(const CA: TArr; const CS: AnsiString;
  RO: specialize TReadOnlySpan<Byte>);
begin
  VectorStore(@I, V, V);
  VectorStore(Short, 0, V);
  VectorStore(RO, 0, V);
  VectorStore(Bits, 0, V);
  VectorStore(MakeString, 0, V);
  VectorStore(MakeArray, 0, V);
  VectorStore(CA, 0, V);
  VectorStore(CS, 0, V);
  VectorStore(Wide, 0, W);
  VectorStore(A, R, V);
  VectorStore(A, 0, I)
end;

procedure Reads;
begin
  V := VectorLoad(TB16, I, 0);
  V := VectorLoad(TB16, Bits, 0);
  W := VectorLoad(T3, Reals, 0);
  V := VectorLoad(TB16, A, R)
end;

begin
end.
