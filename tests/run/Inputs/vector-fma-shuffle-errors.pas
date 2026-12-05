program vectorfmashuffleerrors;
type
  TF4 = vector[4] of Single;
  TI4 = vector[4] of LongInt;
var
  F: TF4;
  V: TI4;
  I: Integer;
  K: Integer;
begin
  V := VectorSqrt(V);
  V := VectorFma(V, V, V);
  F := VectorShuffle(I, 0, 1, 2, 3);
  F := VectorShuffle(F, 0, 1, 2);
  F := VectorShuffle(F, 0, 1, 2, 4);
  F := VectorShuffle(F, F, 0, 1, 2, 8);
  F := VectorShuffle(F, 0, 1, 2, K);
  F := VectorShuffle(F, V, 0, 1, 2, 3);
end.
