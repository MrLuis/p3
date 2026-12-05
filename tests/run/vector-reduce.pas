{ VectorSum, VectorAny, VectorAll: against scalar loops on random data. The
  sum of integer lanes is wide (an int64 for signed lanes, a qword for
  unsigned ones: sixteen 255s are 4080), of real lanes in lane order and in
  the lane type; Any and All on masks of 16 and 64 lanes, with all lanes
  false, all true and one different. The same under -O2 and in --mode=tp.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/vector-reduce.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/vector-reduce.expected
  RUN: %p3 --mode=tp %s -o %t.tp
  RUN: %t.tp | diff - %S/vector-reduce.expected
  RUN: not %p3 --mode=objfpc -c %S/Inputs/vector-reduce-errors.pas -o %t.o 2>&1 | FileCheck %s
  CHECK: 'VectorSum' expects a vector of integers or reals, not 'integer'
  CHECK: 'VectorSum' expects a vector of integers or reals, not 'TBool4'
  CHECK: 'VectorAny' expects a vector of booleans (a comparison of vectors), not 'TB16'
  CHECK: 'VectorAll' expects a vector of booleans (a comparison of vectors), not 'integer'
  CHECK: 'VectorAny' expects 1 argument
}
program vectorreduce;

type
  TB16 = vector[16] of Byte;
  TS16 = vector[16] of ShortInt;
  TI4 = vector[4] of LongInt;
  TU4 = vector[4] of Cardinal;
  TF8 = vector[8] of Single;
  TD2 = vector[2] of Double;
  TB64 = vector[64] of Byte;

var
  seed: cardinal;
  bad, round: longint;
  bs: array[0..15] of Byte;
  ss: array[0..15] of ShortInt;
  is_: array[0..3] of LongInt;
  us: array[0..3] of Cardinal;
  fs: array[0..7] of Single;
  ds: array[0..1] of Double;
  big: array[0..63] of Byte;

function Rnd: cardinal;
begin
  {$Q-}{$R-}
  seed := seed * 1664525 + 1013904223;
  Rnd := seed shr 8;
  {$Q+}{$R+}
end;

procedure Check(const what: string; ok: boolean);
begin
  if not ok then
  begin
    bad := bad + 1;
    writeln('FAILED ', what, ' round ', round);
  end;
end;

procedure Sums;
var
  j: longint;
  sb: int64;
  sq: qword;
  sf: Single;
  sd: Double;
begin
  for j := 0 to 15 do
  begin
    bs[j] := Rnd and 255;
    ss[j] := ShortInt(Rnd and 255);
  end;
  for j := 0 to 3 do
  begin
    is_[j] := LongInt(Rnd shl 7) xor LongInt(Rnd);
    us[j] := (Rnd shl 8) xor Rnd;
  end;
  for j := 0 to 7 do
    fs[j] := (Rnd mod 2001) / 7.0 - 140;
  for j := 0 to 1 do
    ds[j] := (Rnd mod 2001) / 7.0 - 140;
  sq := 0;
  for j := 0 to 15 do sq := sq + bs[j];
  Check('byte sum', VectorSum(VectorLoad(TB16, @bs[0])) = sq);
  sb := 0;
  for j := 0 to 15 do sb := sb + ss[j];
  Check('shortint sum', VectorSum(VectorLoad(TS16, @ss[0])) = sb);
  sb := 0;
  for j := 0 to 3 do sb := sb + is_[j];
  Check('longint sum', VectorSum(VectorLoad(TI4, @is_[0])) = sb);
  sq := 0;
  for j := 0 to 3 do sq := sq + us[j];
  Check('cardinal sum', VectorSum(VectorLoad(TU4, @us[0])) = sq);
  sf := 0;
  for j := 0 to 7 do sf := sf + fs[j];
  Check('single sum', VectorSum(VectorLoad(TF8, @fs[0])) = sf);
  sd := 0;
  for j := 0 to 1 do sd := sd + ds[j];
  Check('double sum', VectorSum(VectorLoad(TD2, @ds[0])) = sd);
end;

procedure Masks;
var
  j, k, n: longint;
  anyT, allT: boolean;
begin
  for j := 0 to 15 do bs[j] := Rnd and 3;
  anyT := false;
  allT := true;
  for j := 0 to 15 do
  begin
    if bs[j] > 1 then anyT := true;
    if bs[j] <= 1 then allT := false;
  end;
  Check('any 16', VectorAny(VectorLoad(TB16, @bs[0]) > 1) = anyT);
  Check('all 16', VectorAll(VectorLoad(TB16, @bs[0]) > 1) = allT);
  for n := 0 to 63 do big[n] := 0;
  Check('any 64 none', not VectorAny(VectorLoad(TB64, @big[0]) > 0));
  Check('all 64 none', not VectorAll(VectorLoad(TB64, @big[0]) > 0));
  k := Rnd mod 64;
  big[k] := 1;
  Check('any 64 one', VectorAny(VectorLoad(TB64, @big[0]) > 0));
  Check('all 64 one', not VectorAll(VectorLoad(TB64, @big[0]) > 0));
  for n := 0 to 63 do big[n] := 1;
  Check('all 64 all', VectorAll(VectorLoad(TB64, @big[0]) > 0));
  big[k] := 0;
  Check('all 64 one off', not VectorAll(VectorLoad(TB64, @big[0]) > 0));
  Check('any 64 one off', VectorAny(VectorLoad(TB64, @big[0]) > 0));
end;

begin
  seed := 4242;
  bad := 0;
  for round := 1 to 300 do
  begin
    Sums;
    Masks;
  end;
  writeln('random rounds, failures: ', bad);
  { the edges: wide sums, the lane order of a real sum, an empty-looking mask }
  for round := 0 to 15 do bs[round] := 255;
  writeln(VectorSum(VectorLoad(TB16, @bs[0])));
  for round := 0 to 15 do ss[round] := -128;
  writeln(VectorSum(VectorLoad(TS16, @ss[0])));
  is_[0] := 2147483647; is_[1] := 2147483647; is_[2] := 1; is_[3] := 0;
  writeln(VectorSum(VectorLoad(TI4, @is_[0])));
  ds[0] := 1e16; ds[1] := 1;
  writeln(VectorSum(VectorLoad(TD2, @ds[0])) = 1e16);
  writeln(VectorAny(VectorLoad(TB16, @bs[0]) = 0), ' ', VectorAll(VectorLoad(TB16, @bs[0]) = 255));
end.
