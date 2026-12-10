program VectorLookupAsm;
{ VectorLookup16 and VectorDot on data only known at run time, so that
  nothing folds away. }
type
  TB16 = vector[16] of Byte;
  TS16 = vector[16] of ShortInt;

procedure Lookup(t, i, z: pointer);
begin
  VectorStore(z, VectorLookup16(VectorLoad(TB16, t), VectorLoad(TB16, i)));
end;

function DotU(x, y: pointer): QWord;
begin
  DotU := VectorDot(VectorLoad(TB16, x), VectorLoad(TB16, y));
end;

function DotS(x, y: pointer): Int64;
begin
  DotS := VectorDot(VectorLoad(TS16, x), VectorLoad(TS16, y));
end;

var
  a, b, c: array[0..15] of Byte;
  i: Integer;
begin
  for i := 0 to 15 do
  begin
    a[i] := i * 3 + ParamCount;
    b[i] := i + 9 + ParamCount;
  end;
  Lookup(@a, @b, @c);
  writeln(c[0], ' ', DotU(@a, @b), ' ', DotS(@a, @b));
end.
