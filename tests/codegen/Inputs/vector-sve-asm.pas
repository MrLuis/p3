program VectorSveAsm;
{ A loop over n singles with the scalable vectors of SVE: the loop mask
  (whilelo), masked loads and stores, a fused multiply-add, and the vector
  length (cntw) as the step. }
type
  TF = vector[*] of Single;
  TI = vector[*] of LongInt;
  TM = vector[*4] of Boolean;

procedure Saxpy(n: Int64; k: Single; x, y, z: pointer);
var
  i: Int64;
  m: TM;
begin
  i := 0;
  while i < n do
  begin
    m := VectorWhile(TF, i, n);
    VectorStore(z, VectorFma(VectorLoad(TF, x, m), k, VectorLoad(TF, y, m)), m);
    i := i + VectorLen(TF);
  end;
end;

function SumAbs(n: Int64; x: pointer): Int64;
var
  i, s: Int64;
  m: TM;
begin
  s := 0;
  i := 0;
  while i < n do
  begin
    m := VectorWhile(TI, i, n);
    s := s + VectorSum(VectorAbs(VectorLoad(TI, x, m)));
    i := i + VectorLen(TI);
  end;
  SumAbs := s;
end;

var
  a, b, c: array[0..99] of Single;
  ia: array[0..99] of LongInt;
  j: longint;
begin
  for j := 0 to 99 do
  begin
    a[j] := j * ParamCount;
    b[j] := 1;
    ia[j] := j - ParamCount;
  end;
  Saxpy(100, 2, @a, @b, @c);
  writeln(c[7]:0:1, ' ', SumAbs(100, @ia));
end.
