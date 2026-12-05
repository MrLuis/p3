{ VectorSelect, VectorMin, VectorMax, VectorAbs: lane by lane against scalar
  loops on random data, for byte, shortint, integer, cardinal, single and double
  lanes (vectors of 16, 4, 8 and 2 lanes), with a scalar operand broadcast;
  the edges (the most negative lane's abs, NaN lanes, -0.0), and the
  comparisons that make a mask. The same under -O2, and in --mode=tp.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/vector-minmax.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/vector-minmax.expected
  RUN: %p3 --mode=tp %s -o %t.tp
  RUN: %t.tp | diff - %S/vector-minmax.expected
  RUN: not %p3 --mode=objfpc -c %S/Inputs/vector-minmax-errors.pas -o %t.o 2>&1 | FileCheck %s
  CHECK: 'VectorSelect' expects a vector of booleans (a comparison of vectors) first, not 'TB16'
  CHECK: 'VectorSelect' expects a vector among its values, not 'integer'
  CHECK: 'VectorSelect' expects a mask of 16 lanes, not 'TMask4'
  CHECK: 'VectorMin' expects 'TB16' or a value of its lanes' type here, not 'TI4'
  CHECK: 'VectorMax' expects a vector among its operands, not 'integer'
  CHECK: 'VectorMin' expects lanes that are numbers, not booleans: 'TBool4'
  CHECK: 'VectorAbs' expects lanes that are signed integers or reals, not 'TB16'
  CHECK: 'VectorMax' expects 2 arguments
}
program vectorminmax;

type
  TB16 = vector[16] of Byte;
  TS16 = vector[16] of ShortInt;
  TI4 = vector[4] of LongInt;
  TU4 = vector[4] of Cardinal;
  TF8 = vector[8] of Single;
  TD2 = vector[2] of Double;

var
  seed: cardinal;
  bad, round: longint;
  bs, bt, br: array[0..15] of Byte;
  ss, st, sr: array[0..15] of ShortInt;
  is_, it, ir: array[0..3] of LongInt;
  us, ut, ur: array[0..3] of Cardinal;
  fs, ft, fr: array[0..7] of Single;
  ds, dt, dr: array[0..1] of Double;
  vb, wb: TB16;
  vs, ws: TS16;
  vi, wi: TI4;
  vu, wu: TU4;
  vf, wf: TF8;
  vd, wd: TD2;
  i: longint;

function Rnd: cardinal;
begin
  {$Q-}{$R-}
  seed := seed * 1664525 + 1013904223;
  Rnd := seed shr 8;
  {$Q+}{$R+}
end;

procedure Fill;
var
  j: longint;
begin
  for j := 0 to 15 do
  begin
    bs[j] := Rnd and 255; bt[j] := Rnd and 255;
    ss[j] := ShortInt(Rnd and 255); st[j] := ShortInt(Rnd and 255);
  end;
  for j := 0 to 3 do
  begin
    is_[j] := LongInt(Rnd) - 8000000; it[j] := LongInt(Rnd) - 8000000;
  end;
  for j := 0 to 3 do
  begin
    us[j] := (Rnd shl 8) xor Rnd; ut[j] := (Rnd shl 8) xor Rnd;
  end;
  for j := 0 to 1 do
  begin
    ds[j] := (Rnd mod 2001) / 7.0 - 140; dt[j] := (Rnd mod 2001) / 7.0 - 140;
  end;
  for j := 0 to 7 do
  begin
    fs[j] := (Rnd mod 2001) / 7.0 - 140; ft[j] := (Rnd mod 2001) / 7.0 - 140;
  end;
end;

procedure Check(const what: string; ok: boolean);
begin
  if not ok then
  begin
    bad := bad + 1;
    writeln('FAILED ', what, ' round ', round);
  end;
end;

function MinI(a, b: int64): int64; begin if a < b then MinI := a else MinI := b; end;
function MaxI(a, b: int64): int64; begin if a > b then MaxI := a else MaxI := b; end;
function MinQ(a, b: cardinal): cardinal; begin if a < b then MinQ := a else MinQ := b; end;
function MaxQ(a, b: cardinal): cardinal; begin if a > b then MaxQ := a else MaxQ := b; end;
function MinD(a, b: double): double; begin if a < b then MinD := a else MinD := b; end;
function MaxD(a, b: double): double; begin if a > b then MaxD := a else MaxD := b; end;

procedure Bytes;
var
  j: longint;
  ok: boolean;
begin
  vb := VectorLoad(TB16, @bs[0]); wb := VectorLoad(TB16, @bt[0]);
  VectorStore(@br[0], VectorMin(vb, wb));
  ok := true;
  for j := 0 to 15 do ok := ok and (br[j] = MinI(bs[j], bt[j]));
  Check('byte min', ok);
  VectorStore(@br[0], VectorMax(vb, wb));
  ok := true;
  for j := 0 to 15 do ok := ok and (br[j] = MaxI(bs[j], bt[j]));
  Check('byte max', ok);
  VectorStore(@br[0], VectorMax(vb, 100));
  ok := true;
  for j := 0 to 15 do ok := ok and (br[j] = MaxI(bs[j], 100));
  Check('byte max scalar', ok);
  VectorStore(@br[0], VectorMin(200, wb));
  ok := true;
  for j := 0 to 15 do ok := ok and (br[j] = MinI(200, bt[j]));
  Check('scalar byte min', ok);
  VectorStore(@br[0], VectorSelect(vb > wb, vb, wb));
  ok := true;
  for j := 0 to 15 do ok := ok and (br[j] = MaxI(bs[j], bt[j]));
  Check('byte select', ok);
  VectorStore(@br[0], VectorSelect(vb < 128, vb, 0));
  ok := true;
  for j := 0 to 15 do
    ok := ok and ((bs[j] < 128) and (br[j] = bs[j]) or (bs[j] >= 128) and (br[j] = 0));
  Check('byte select scalar', ok);
  VectorStore(@br[0], VectorSelect(vb < wb, 1, wb));
  ok := true;
  for j := 0 to 15 do
    ok := ok and ((bs[j] < bt[j]) and (br[j] = 1) or (bs[j] >= bt[j]) and (br[j] = bt[j]));
  Check('byte select scalar first', ok);
end;

procedure Shorts;
var
  j: longint;
  ok: boolean;
begin
  vs := VectorLoad(TS16, @ss[0]); ws := VectorLoad(TS16, @st[0]);
  VectorStore(@sr[0], VectorMin(vs, ws));
  ok := true;
  for j := 0 to 15 do ok := ok and (sr[j] = MinI(ss[j], st[j]));
  Check('shortint min', ok);
  VectorStore(@sr[0], VectorMax(vs, ws));
  ok := true;
  for j := 0 to 15 do ok := ok and (sr[j] = MaxI(ss[j], st[j]));
  Check('shortint max', ok);
  VectorStore(@sr[0], VectorAbs(vs));
  ok := true;
  for j := 0 to 15 do
    if ss[j] = -128 then ok := ok and (sr[j] = -128)
    else ok := ok and (sr[j] = abs(ss[j]));
  Check('shortint abs', ok);
end;

procedure Ints;
var
  j: longint;
  ok: boolean;
begin
  vi := VectorLoad(TI4, @is_[0]); wi := VectorLoad(TI4, @it[0]);
  VectorStore(@ir[0], VectorMin(vi, wi));
  ok := true;
  for j := 0 to 3 do ok := ok and (ir[j] = MinI(is_[j], it[j]));
  Check('integer min', ok);
  VectorStore(@ir[0], VectorMax(vi, wi));
  ok := true;
  for j := 0 to 3 do ok := ok and (ir[j] = MaxI(is_[j], it[j]));
  Check('integer max', ok);
  VectorStore(@ir[0], VectorAbs(vi));
  ok := true;
  for j := 0 to 3 do ok := ok and (ir[j] = abs(is_[j]));
  Check('integer abs', ok);
  VectorStore(@ir[0], VectorMax(VectorMin(vi, 1000), -1000)); { clamp }
  ok := true;
  for j := 0 to 3 do ok := ok and (ir[j] = MaxI(MinI(is_[j], 1000), -1000));
  Check('integer clamp', ok);
  VectorStore(@ir[0], VectorSelect(vi < 0, 0 - vi, vi));
  ok := true;
  for j := 0 to 3 do ok := ok and (ir[j] = abs(is_[j]));
  Check('integer select', ok);
end;

procedure Cards;
var
  j: longint;
  ok: boolean;
begin
  vu := VectorLoad(TU4, @us[0]); wu := VectorLoad(TU4, @ut[0]);
  VectorStore(@ur[0], VectorMin(vu, wu));
  ok := true;
  for j := 0 to 3 do ok := ok and (ur[j] = MinQ(us[j], ut[j]));
  Check('cardinal min', ok);
  VectorStore(@ur[0], VectorMax(vu, wu));
  ok := true;
  for j := 0 to 3 do ok := ok and (ur[j] = MaxQ(us[j], ut[j]));
  Check('cardinal max', ok);
end;

procedure Floats;
var
  j: longint;
  ok: boolean;
begin
  vf := VectorLoad(TF8, @fs[0]); wf := VectorLoad(TF8, @ft[0]);
  VectorStore(@fr[0], VectorMin(vf, wf));
  ok := true;
  for j := 0 to 7 do ok := ok and (fr[j] = MinD(fs[j], ft[j]));
  Check('single min', ok);
  VectorStore(@fr[0], VectorMax(vf, wf));
  ok := true;
  for j := 0 to 7 do ok := ok and (fr[j] = MaxD(fs[j], ft[j]));
  Check('single max', ok);
  VectorStore(@fr[0], VectorAbs(vf));
  ok := true;
  for j := 0 to 7 do ok := ok and (fr[j] = abs(fs[j]));
  Check('single abs', ok);
  VectorStore(@fr[0], VectorMax(vf, 0));
  ok := true;
  for j := 0 to 7 do ok := ok and (fr[j] = MaxD(fs[j], 0));
  Check('single relu', ok);
  VectorStore(@fr[0], VectorSelect(vf < wf, vf, wf));
  ok := true;
  for j := 0 to 7 do ok := ok and (fr[j] = MinD(fs[j], ft[j]));
  Check('single select', ok);
  vd := VectorLoad(TD2, @ds[0]); wd := VectorLoad(TD2, @dt[0]);
  VectorStore(@dr[0], VectorMin(vd, wd));
  ok := true;
  for j := 0 to 1 do ok := ok and (dr[j] = MinD(ds[j], dt[j]));
  Check('double min', ok);
  VectorStore(@dr[0], VectorMax(vd, wd));
  ok := true;
  for j := 0 to 1 do ok := ok and (dr[j] = MaxD(ds[j], dt[j]));
  Check('double max', ok);
  VectorStore(@dr[0], VectorAbs(vd));
  ok := true;
  for j := 0 to 1 do ok := ok and (dr[j] = abs(ds[j]));
  Check('double abs', ok);
end;

begin
  seed := 12345;
  bad := 0;
  for round := 1 to 200 do
  begin
    Fill;
    Bytes;
    Shorts;
    Ints;
    Cards;
    Floats;
  end;
  writeln('random rounds, failures: ', bad);

  { edges: the most negative lane stays, NaN loses to the other operand
    in Min and Max, which pick b unless a < b (a > b), and abs clears the sign
    of -0.0 (bit 63 of the lane is printed) }
  is_[0] := -2147483647 - 1; is_[1] := 5; is_[2] := -5; is_[3] := 0;
  vi := VectorLoad(TI4, @is_[0]);
  VectorStore(@ir[0], VectorAbs(vi));
  writeln(ir[0], ' ', ir[1], ' ', ir[2], ' ', ir[3]);
  ds[0] := BitsToDouble($7FF8000000000000); ds[1] := -0.0;
  dt[0] := 1.5; dt[1] := 0.0;
  vd := VectorLoad(TD2, @ds[0]); wd := VectorLoad(TD2, @dt[0]);
  VectorStore(@dr[0], VectorMin(vd, wd));
  writeln(dr[0], ' ', DoubleToBits(dr[1]) shr 63);
  VectorStore(@dr[0], VectorMin(wd, vd));
  writeln(dr[0] = dr[0], ' ', DoubleToBits(dr[1]) shr 63);
  VectorStore(@dr[0], VectorMax(vd, wd));
  writeln(dr[0], ' ', DoubleToBits(dr[1]) shr 63);
  VectorStore(@dr[0], VectorAbs(vd));
  writeln(dr[0] = dr[0], ' ', DoubleToBits(dr[1]) shr 63);
  { a mask built by comparing, used by VectorMask afterwards }
  bs[0] := 1; bs[1] := 9; bs[2] := 9; bs[3] := 1;
  for i := 4 to 15 do bs[i] := 0;
  vb := VectorLoad(TB16, @bs[0]);
  writeln(VectorMask(VectorSelect(vb > 5, vb > 8, vb < 1)));
end.
