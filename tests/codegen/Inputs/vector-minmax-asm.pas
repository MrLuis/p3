program VectorMinMaxAsm;
{ Lane min, max, abs and select on data only known at run time, so that
  nothing folds away: bytes (16 lanes), integers (4), singles (4), and 32
  bytes (AVX2's ymm). }
type
  TB16 = vector[16] of Byte;
  TB32 = vector[32] of Byte;
  TI4 = vector[4] of LongInt;
  TF4 = vector[4] of Single;

procedure MinB(x, y, z: pointer);
begin
  VectorStore(z, VectorMin(VectorLoad(TB16, x), VectorLoad(TB16, y)));
end;

procedure MaxI(x, y, z: pointer);
begin
  VectorStore(z, VectorMax(VectorLoad(TI4, x), VectorLoad(TI4, y)));
end;

procedure AbsI(x, z: pointer);
begin
  VectorStore(z, VectorAbs(VectorLoad(TI4, x)));
end;

procedure AbsF(x, z: pointer);
begin
  VectorStore(z, VectorAbs(VectorLoad(TF4, x)));
end;

procedure MaxF(x, y, z: pointer);
begin
  VectorStore(z, VectorMax(VectorLoad(TF4, x), VectorLoad(TF4, y)));
end;

procedure SelB(x, y, z: pointer);
var a, b: TB16;
begin
  a := VectorLoad(TB16, x);
  b := VectorLoad(TB16, y);
  VectorStore(z, VectorSelect(a > 100, a, b));
end;

procedure MinB32(x, y, z: pointer);
begin
  VectorStore(z, VectorMin(VectorLoad(TB32, x), VectorLoad(TB32, y)));
end;

var
  a, b: array[0..63] of Byte;
  c: array[1..7, 0..63] of Byte;
  i, j: longint;
  sum: longint;
begin
  for i := 0 to 63 do
  begin
    a[i] := Byte(i * ParamCount + 3);
    b[i] := Byte(i * 7 + ParamCount);
  end;
  MinB(@a, @b, @c[1]);
  MaxI(@a, @b, @c[2]);
  AbsI(@a, @c[3]);
  AbsF(@a, @c[4]);
  MaxF(@a, @b, @c[5]);
  SelB(@a, @b, @c[6]);
  MinB32(@a, @b, @c[7]);
  sum := 0;
  for j := 1 to 7 do
    for i := 0 to 63 do
      sum := sum + c[j, i] * j;
  writeln(sum);
end.
