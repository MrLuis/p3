{ VectorSqrt, VectorFma and VectorShuffle. Sqrt against the scalar one (lanes
  of 0, perfect squares, a negative one that is a NaN); Fma against a
  product that is not rounded before the sum (1 + 2^-27)(1 - 2^-27) - 1 is
  -2^-54 where the loop's a*b+c is 0, for doubles, and the same for singles
  at 2^-13; a scalar operand is broadcast. Shuffle: reverse, interleave of
  two vectors, a broadcast, a rotation, one lane taken from each source, a
  64-lane byte reverse, and the lanes of a mask, against the lanes read one
  by one. The same under -O2 and in --mode=tp.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/vector-fma-shuffle.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/vector-fma-shuffle.expected
  RUN: %p3 --mode=tp %s -o %t.tp
  RUN: %t.tp | diff - %S/vector-fma-shuffle.expected
  RUN: not %p3 --mode=objfpc -c %S/Inputs/vector-fma-shuffle-errors.pas -o %t.o 2>&1 | FileCheck %s
  CHECK: 'VectorSqrt' expects lanes that are reals, not 'TI4'
  CHECK: 'VectorFma' expects lanes that are reals, not 'TI4'
  CHECK: 'VectorShuffle' expects a vector, not 'integer'
  CHECK: 'VectorShuffle' expects 4 lane indices (the lanes of 'TF4'), not 3
  CHECK: lane index 4 is out of range 0..3
  CHECK: lane index 8 is out of range 0..7
  CHECK: a lane index must be a constant
  CHECK: 'VectorShuffle' expects a second vector of 'TF4', not 'TI4'
}
program vectorfmashuffle;

type
  TF4 = vector[4] of Single;
  TD2 = vector[2] of Double;
  TB8 = vector[8] of Byte;
  TB64 = vector[64] of Byte;

var
  fa, fb, fr: array[0..3] of Single;
  da, db, dc, dr: array[0..1] of Double;
  ba, bb, br: array[0..7] of Byte;
  big, bigr: array[0..63] of Byte;
  i, bad: longint;
  x, y, z: Double;
  s1, s2, s3: Single;
  vf, wf: TF4;
  vb, wb: TB8;

procedure Check(const what: string; ok: boolean);
begin
  if not ok then
  begin
    bad := bad + 1;
    writeln('FAILED ', what);
  end;
end;

begin
  bad := 0;
  { sqrt }
  fa[0] := 0; fa[1] := 1; fa[2] := 2; fa[3] := 6.25;
  VectorStore(@fr[0], VectorSqrt(VectorLoad(TF4, @fa[0])));
  for i := 0 to 3 do Check('single sqrt', fr[i] = Sqrt(fa[i]));
  writeln(fr[0]:0:4, ' ', fr[1]:0:4, ' ', fr[2]:0:4, ' ', fr[3]:0:4);
  fa[0] := -1; fa[1] := 1e10; fa[2] := 0.25; fa[3] := 144;
  VectorStore(@fr[0], VectorSqrt(VectorLoad(TF4, @fa[0])));
  Check('negative sqrt is a NaN', fr[0] <> fr[0]);
  for i := 1 to 3 do Check('single sqrt 2', fr[i] = Sqrt(fa[i]));
  da[0] := 2; da[1] := 3;
  VectorStore(@dr[0], VectorSqrt(VectorLoad(TD2, @da[0])));
  for i := 0 to 1 do Check('double sqrt', dr[i] = Sqrt(da[i]));
  writeln(dr[0]:0:15, ' ', dr[1]:0:15);

  { fma: the product is not rounded before the addition }
  x := 1 + 1 / 134217728;  { 1 + 2^-27 }
  y := 1 - 1 / 134217728;  { 1 - 2^-27 }
  da[0] := x; da[1] := 3; db[0] := y; db[1] := 4; dc[0] := -1; dc[1] := 5;
  VectorStore(@dr[0], VectorFma(VectorLoad(TD2, @da[0]), VectorLoad(TD2, @db[0]),
                               VectorLoad(TD2, @dc[0])));
  z := x * y + dc[0];
  writeln(dr[0] = -1 / 18014398509481984, ' ', z = 0, ' ', dr[1]:0:1); { -2^-54, 0, 17 }
  s1 := 1 + 1 / 8192; { 1 + 2^-13 }
  fa[0] := s1; fb[0] := s1; fa[1] := 2; fb[1] := 3; fa[2] := 0.5; fb[2] := 8; fa[3] := -1; fb[3] := -1;
  s2 := 1 + 1 / 4096; { 1 + 2^-12 }
  vf := VectorLoad(TF4, @fa[0]); wf := VectorLoad(TF4, @fb[0]);
  VectorStore(@fr[0], VectorFma(vf, wf, -s2));
  s3 := s1 * s1 - s2;
  writeln(fr[0] = 1 / 67108864, ' ', s3 = 0, ' ', fr[1]:0:2, ' ', fr[2]:0:2, ' ', fr[3]:0:2);
  { a scalar beside the vectors is broadcast }
  VectorStore(@fr[0], VectorFma(vf, 2, 1));
  writeln(fr[0] > 3, ' ', fr[1]:0:2, ' ', fr[2]:0:2, ' ', fr[3]:0:2);
  VectorStore(@fr[0], VectorFma(10, vf, wf));
  writeln(fr[1]:0:2, ' ', fr[2]:0:2, ' ', fr[3]:0:2);

  { shuffle }
  for i := 0 to 7 do begin ba[i] := i; bb[i] := 10 + i; end;
  vb := VectorLoad(TB8, @ba[0]); wb := VectorLoad(TB8, @bb[0]);
  VectorStore(@br[0], VectorShuffle(vb, 7, 6, 5, 4, 3, 2, 1, 0));
  for i := 0 to 7 do Check('reverse', br[i] = ba[7 - i]);
  VectorStore(@br[0], VectorShuffle(vb, wb, 0, 8, 1, 9, 2, 10, 3, 11));
  for i := 0 to 3 do
  begin
    Check('interleave a', br[2 * i] = ba[i]);
    Check('interleave b', br[2 * i + 1] = bb[i]);
  end;
  VectorStore(@br[0], VectorShuffle(vb, 3, 3, 3, 3, 3, 3, 3, 3));
  for i := 0 to 7 do Check('broadcast', br[i] = 3);
  VectorStore(@br[0], VectorShuffle(vb, 1, 2, 3, 4, 5, 6, 7, 0));
  for i := 0 to 7 do Check('rotate', br[i] = ba[(i + 1) mod 8]);
  VectorStore(@br[0], VectorShuffle(vb, wb, 0, 15, 2, 13, 4, 11, 6, 9));
  for i := 0 to 7 do
    if odd(i) then Check('pick b', br[i] = bb[8 - i]) else Check('pick a', br[i] = ba[i]);
  VectorStore(@br[0], VectorShuffle(vb, vb, 0, 1, 2, 3, 4, 5, 6, 7));
  for i := 0 to 7 do Check('identity', br[i] = ba[i]);
  for i := 0 to 7 do write(br[i], ' ');
  writeln;
  VectorStore(@br[0], VectorShuffle(vb, wb, 15, 14, 13, 12, 3, 2, 1, 0));
  for i := 0 to 7 do write(br[i], ' ');
  writeln;
  VectorStore(@fr[0], VectorShuffle(vf, 3, 2, 1, 0));
  for i := 0 to 3 do Check('single reverse', fr[i] = fa[3 - i]);
  VectorStore(@fr[0], VectorShuffle(vf, wf, 4, 5, 0, 1));
  Check('single halves', (fr[0] = fb[0]) and (fr[1] = fb[1]) and (fr[2] = fa[0]) and (fr[3] = fa[1]));
  for i := 0 to 63 do big[i] := i * 3 + 1;
  VectorStore(@bigr[0], VectorShuffle(VectorLoad(TB64, @big[0]),
    63, 62, 61, 60, 59, 58, 57, 56, 55, 54, 53, 52, 51, 50, 49, 48,
    47, 46, 45, 44, 43, 42, 41, 40, 39, 38, 37, 36, 35, 34, 33, 32,
    31, 30, 29, 28, 27, 26, 25, 24, 23, 22, 21, 20, 19, 18, 17, 16,
    15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0));
  for i := 0 to 63 do Check('64 reverse', bigr[i] = big[63 - i]);
  { the lanes of a mask }
  writeln(VectorMask(VectorShuffle(vb > 5, 7, 6, 5, 4, 3, 2, 1, 0)));
  writeln(VectorMask(VectorShuffle(vb > 5, wb > 12, 6, 7, 8, 9, 10, 11, 12, 13)));
  writeln('failures: ', bad);
end.
