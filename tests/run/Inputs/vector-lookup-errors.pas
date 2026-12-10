program vectorlookuperrors;
type
  TB16 = vector[16] of Byte;
  TB8 = vector[8] of Byte;
  TI4 = vector[4] of LongInt;
  TF4 = vector[4] of Single;
  TBo4 = vector[4] of Boolean;
var
  B: TB16;
  C: TB8;
  V: TI4;
  F: TF4;
  O: TBo4;
  I: Integer;
begin
  B := VectorLookup16(B, B);
  B := VectorLookup16(C, C);
  B := VectorLookup16(V, V);
  B := VectorLookup16(B, C);
  B := VectorLookup16(I, B);
  B := VectorLookup16(B);
  I := VectorDot(V, F);
  I := VectorDot(I, I);
  I := VectorDot(O, O);
  I := VectorDot(V);
end.
