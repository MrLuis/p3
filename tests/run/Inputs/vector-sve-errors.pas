program vectorsveerrors;
type
  TF = vector[*] of Single;
  TI = vector[*] of LongInt;
  TBad = vector[*3] of Single;
  TRec = record v: TF; end;
  TArr = array[0..3] of TF;
var
  G: TF;
  F: TF;
  V: TI;
  Fx: vector[4] of Single;
  I: Int64;
  Buf: array[0..63] of Single;
begin
  F := V;
  F := Fx;
  Fx := F;
  I := VectorMask(F > 0);
  F := VectorShuffle(F, 0, 1, 2, 3);
  I := F[1];
  F := VectorLoad(TF, Buf, I);
  VectorStore(Buf, I, F);
  F := VectorLoad(TF, @Buf[0], F > 0);
end.
