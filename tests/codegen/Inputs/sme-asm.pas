program smeasm;
type
  TF = vector[*] of Single;
  TM = vector[*4] of Boolean;
  PSingle = ^Single;

[Streaming, NewZA]
procedure Outer(pa, pb, pc: PSingle; n: Int64);
var
  pg: TM;
  va, vb: TF;
  r: Int64;
begin
  pg := VectorWhile(TF, 0, n);
  va := VectorLoad(TF, pa, pg);
  vb := VectorLoad(TF, pb, pg);
  TileZero;
  TileMopa(0, pg, pg, va, vb);
  for r := 0 to n - 1 do
    TileStoreRow(0, r, pg, @pc[r * n]);
end;

var
  a, b: array[0..15] of Single;
  c: array[0..255] of Single;
begin
  Outer(@a[0], @b[0], @c[0], 4);
end.
