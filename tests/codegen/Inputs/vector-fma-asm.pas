program VectorFmaAsm;
{ Sqrt, fused multiply-add and shuffles of vectors on data only known at run
  time: 4 singles, 2 doubles, 16 bytes. }
type
  TF4 = vector[4] of Single;
  TD2 = vector[2] of Double;
  TB16 = vector[16] of Byte;

procedure Sqrt4(x, z: pointer);
begin
  VectorStore(z, VectorSqrt(VectorLoad(TF4, x)));
end;

procedure Sqrt2(x, z: pointer);
begin
  VectorStore(z, VectorSqrt(VectorLoad(TD2, x)));
end;

procedure Fma4(x, y, w, z: pointer);
begin
  VectorStore(z, VectorFma(VectorLoad(TF4, x), VectorLoad(TF4, y), VectorLoad(TF4, w)));
end;

procedure Rev4(x, z: pointer);
begin
  VectorStore(z, VectorShuffle(VectorLoad(TF4, x), 3, 2, 1, 0));
end;

procedure Zip16(x, y, z: pointer);
begin
  VectorStore(z, VectorShuffle(VectorLoad(TB16, x), VectorLoad(TB16, y),
    0, 16, 1, 17, 2, 18, 3, 19, 4, 20, 5, 21, 6, 22, 7, 23));
end;

var
  a, b, c: array[0..63] of Byte;
  r: array[1..5, 0..15] of Byte;
  i, j: longint;
  sum: longint;
begin
  for i := 0 to 63 do
  begin
    a[i] := Byte(i * ParamCount + 3);
    b[i] := Byte(i * 7 + ParamCount);
    c[i] := Byte(i * 5 + 1);
  end;
  Sqrt4(@a, @r[1]);
  Sqrt2(@a, @r[2]);
  Fma4(@a, @b, @c, @r[3]);
  Rev4(@a, @r[4]);
  Zip16(@a, @b, @r[5]);
  sum := 0;
  for j := 1 to 5 do
    for i := 0 to 15 do
      sum := sum + r[j, i] * j;
  writeln(sum);
end.
