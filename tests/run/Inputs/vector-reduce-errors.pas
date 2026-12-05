program vectorreduceerrors;
type
  TB16 = vector[16] of Byte;
  TBool4 = vector[4] of Boolean;
var
  V: TB16;
  B4: TBool4;
  I: Integer;
  Q: QWord;
  T: Boolean;
begin
  Q := VectorSum(I);
  Q := VectorSum(B4);
  T := VectorAny(V);
  T := VectorAll(I);
  T := VectorAny(V = 1, V = 2);
end.
