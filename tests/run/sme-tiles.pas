{ The matrix extension (SME): ZA tiles in streaming routines, run under
  qemu-user at several streaming vector lengths: the answers do not depend on
  the length. Outer products (TileMopa/TileMops) into tile 0, rows moved with
  TileLoadRow/TileStoreRow, TileZero.
  REQUIRES: qemu-sme, qemu-sve, llvm-target-aarch64
  RUN: %p3 --mode=objfpc --target=aarch64-linux-gnu -mattr=+sme -O2 %s -o %t.a64
  RUN: qemu-aarch64 -cpu max,sme=on,sme128=on %t.a64 | diff - %S/sme-tiles.expected
  RUN: qemu-aarch64 -cpu max,sme=on,sme256=on %t.a64 | diff - %S/sme-tiles.expected
  RUN: qemu-aarch64 -cpu max,sme=on,sme512=on %t.a64 | diff - %S/sme-tiles.expected
  RUN: %p3 --mode=objfpc --target=aarch64-linux-gnu -mattr=+sme %s -o %t.a64.o0
  RUN: qemu-aarch64 -cpu max,sme=on,sme256=on %t.a64.o0 | diff - %S/sme-tiles.expected
}
program smetiles;

type
  TF = vector[*] of Single;
  TM = vector[*4] of Boolean;
  PSingle = ^Single;

var
  a, b: array[0..63] of Single;
  c, d: array[0..4095] of Single;

[Streaming]
function Svl: Int64;
begin
  Svl := VectorLen(TF);
end;

{ c[r * n + k] := a[r] * b[k] (n = Svl): one outer product }
[Streaming, NewZA]
procedure Outer(pa, pb, pc: PSingle; sub: Boolean);
var
  pg: TM;
  va, vb: TF;
  r, n: Int64;
begin
  n := VectorLen(TF);
  pg := VectorWhile(TF, 0, n);
  va := VectorLoad(TF, pa, pg);
  vb := VectorLoad(TF, pb, pg);
  TileZero;
  if sub then
    TileMops(0, pg, pg, va, vb)
  else
    TileMopa(0, pg, pg, va, vb);
  for r := 0 to n - 1 do
    TileStoreRow(0, r, pg, @pc[r * n]);
end;

{ the rows of src into tile 1, then an outer product added to them, out }
[LocallyStreaming, NewZA]
procedure Accumulate(src, pa, pb, pc: PSingle);
var
  pg: TM;
  va, vb: TF;
  r, n: Int64;
begin
  n := VectorLen(TF);
  pg := VectorWhile(TF, 0, n);
  va := VectorLoad(TF, pa, pg);
  vb := VectorLoad(TF, pb, pg);
  TileZero;
  for r := 0 to n - 1 do
    TileLoadRow(1, r, pg, @src[r * n]);
  TileMopa(1, pg, pg, va, vb);
  for r := 0 to n - 1 do
    TileStoreRow(1, r, pg, @pc[r * n]);
end;

var
  n, i, k, bad, bad2, bad3: longint;
begin
  n := Svl;
  for i := 0 to 63 do
  begin
    a[i] := i + 1;
    b[i] := 2 * i + 1;
  end;
  Outer(@a[0], @b[0], @c[0], False);
  bad := 0;
  for i := 0 to n - 1 do
    for k := 0 to n - 1 do
      if c[i * n + k] <> a[i] * b[k] then
        bad := bad + 1;
  writeln('outer: bad ', bad, ' c[1,2]=', c[n + 2]:0:1);
  Outer(@a[0], @b[0], @d[0], True);
  bad2 := 0;
  for i := 0 to n - 1 do
    for k := 0 to n - 1 do
      if d[i * n + k] <> -(a[i] * b[k]) then
        bad2 := bad2 + 1;
  writeln('mops: bad ', bad2, ' d[1,2]=', d[n + 2]:0:1);
  Accumulate(@c[0], @a[0], @b[0], @d[0]);
  bad3 := 0;
  for i := 0 to n - 1 do
    for k := 0 to n - 1 do
      if d[i * n + k] <> 2 * (a[i] * b[k]) then
        bad3 := bad3 + 1;
  writeln('accumulate: bad ', bad3, ' d[1,2]=', d[n + 2]:0:1);
end.
