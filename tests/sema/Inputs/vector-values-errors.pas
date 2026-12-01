program vectorvalueserrors;
type
  TLetter = 'a'..'z';
  TColor = (red, green, blue);
  TBadSubrange = vector[4] of TLetter;
  TBadEnum = vector[4] of TColor;
  TBytes = vector[4] of Byte;
  TMask = vector[4] of Boolean;
  TOne = vector[1] of Integer;
var
  Letters: array[0..3] of TLetter;
  Digits: array[0..3] of 0..9;
  Colors: array[0..3] of TColor;
  Flags: array[0..3] of Boolean;
  Bytes: array[0..3] of Byte;
  B: TBytes;
  M: TMask;
  One: TOne;
begin
  VectorStore(Letters, 0, B);
  VectorStore(Digits, 0, B);
  VectorStore(Colors, 0, One);
  VectorStore(Flags, 0, B);
  { any value of these is valid, and a mask's lanes are booleans }
  VectorStore(Bytes, 0, B);
  VectorStore(Bytes, 0, M);
  VectorStore(Flags, 0, M);
  M := VectorLoad(TMask, Bytes, 0);
  M := VectorLoad(TMask, @Bytes[0]);
  M := M + M;
  M := M - True;
  M := M * M;
  { a mask as numbers: convert it first }
  B := TBytes(M) + 1;
  M := (B > 1) and not M
end.
