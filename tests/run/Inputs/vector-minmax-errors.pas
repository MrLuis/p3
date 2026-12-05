program vectorminmaxerrors;
type
  TB16 = vector[16] of Byte;
  TI4 = vector[4] of Integer;
  TMask4 = vector[4] of Boolean;
  TBool4 = vector[4] of Boolean;
var
  V: TB16;
  W: TI4;
  I: Integer;
  M4: TMask4;
  B4: TBool4;
begin
  V := VectorSelect(V, V, V);
  V := VectorSelect(V = 1, I, I);
  V := VectorSelect(M4, V, V);
  V := VectorMin(V, W);
  I := VectorMax(I, I);
  B4 := VectorMin(B4, B4);
  V := VectorAbs(V);
  V := VectorMax(V);
end.
