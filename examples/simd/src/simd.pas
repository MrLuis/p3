program simd;
{ SIMD in p3, in three steps, on three small jobs: counting the bytes equal to
  one value, and the dot product of two arrays of doubles and of two arrays
  of singles (32-bit floats, eight to a ymm register).

    1. scalar: a plain loop.
    2. vector[16] of Byte, vector[2] of Double: 16 bytes (SSE2, NEON), two
       doubles at a time. Every x86-64 and AArch64 processor has them, so
       the program needs no option and no test.
    3. vector[32] of Byte, vector[4] of Double, vector[8] of Single: 32
       bytes, four doubles and eight singles, one ymm register with AVX2. The program is built for the generic
       CPU, and these two routines are marked [Target('avx2')], so that they
       may use AVX2 whatever it is built for; CpuHas(cfAVX2) tells, as the
       program runs, whether this processor has it. Where it has not (or on
       an ARM processor, where the mark does nothing) the same two
       functions run as two 128-bit operations per vector.

  The program prints what each way gives (all must agree), and then how
  long each takes. Nothing to pass; try
      p3 -O2 && bin/simd
  and, to see the AVX2 routines turned off on a machine that has it,
      bin/simd off }
uses sysutils, cpu;

const
  ByteCount = 1 shl 20;   { 1 MB }
  DoubleCount = 1 shl 14; { 128 KB each, in the cache }

type
  TB16 = vector[16] of Byte;
  TB32 = vector[32] of Byte;
  TD2 = vector[2] of Double;
  TD4 = vector[4] of Double;
  TS4 = vector[4] of Single;
  TS8 = vector[8] of Single;
  TBytes = array[0..ByteCount - 1] of Byte;
  TDoubles = array[0..DoubleCount - 1] of Double;
  TSingles = array[0..DoubleCount - 1] of Single;

var
  Bytes: TBytes;
  X, Y: TDoubles;
  FX, FY: TSingles;
  Seed: QWord;

function c_clock: Int64; cdecl; external 'c' name 'clock';

function Now: Double;
begin
  Now := c_clock / 1000000;
end;

function Next: longint;
begin
  {$Q-}{$R-}
  Seed := Seed * 6364136223846793005 + 1442695040888963407;
  Next := longint((Seed shr 33) and $7FFFFFFF);
  {$Q+}{$R+}
end;

{ ---- counting the bytes equal to c ---- }

function CountScalar(c: Byte): longint;
var
  i, n: longint;
begin
  n := 0;
  for i := 0 to ByteCount - 1 do
    if Bytes[i] = c then
      n := n + 1;
  CountScalar := n;
end;

{ VectorLoad reads 16 bytes; v = c is a vector of 16 booleans, VectorMask
  makes it a number with a bit per lane, PopCnt counts the bits. }
function Count16(c: Byte): longint;
var
  i, n: longint;
  v: TB16;
begin
  n := 0;
  i := 0;
  while i + 16 <= ByteCount do
  begin
    v := VectorLoad(TB16, @Bytes[i]);
    n := n + PopCnt(VectorMask(v = c));
    i := i + 16;
  end;
  while i < ByteCount do
  begin
    if Bytes[i] = c then
      n := n + 1;
    i := i + 1;
  end;
  Count16 := n;
end;

{ The same with 32 bytes: one AVX2 instruction where the processor has it. }
[Target('avx2')]
function Count32(c: Byte): longint;
var
  i, n: longint;
  v: TB32;
begin
  n := 0;
  i := 0;
  while i + 32 <= ByteCount do
  begin
    v := VectorLoad(TB32, @Bytes[i]);
    n := n + PopCnt(VectorMask(v = c));
    i := i + 32;
  end;
  while i < ByteCount do
  begin
    if Bytes[i] = c then
      n := n + 1;
    i := i + 1;
  end;
  Count32 := n;
end;

{ The AVX2 routine must not run on a processor without AVX2 (illegal
  instruction), and a call to it is not expanded into a caller that is not
  marked: so the choice sits here, once per call, not per block. }
function CountWide(c: Byte): longint;
begin
  if CpuHas(cfAVX2) then
    CountWide := Count32(c)
  else
    CountWide := Count16(c);
end;

{ ---- the dot product ---- }

function DotScalar: Double;
var
  i: longint;
  s: Double;
begin
  s := 0;
  for i := 0 to DoubleCount - 1 do
    s := s + X[i] * Y[i];
  DotScalar := s;
end;

{ Lanes add and multiply as numbers do; v[1]..v[2] are the lanes. }
function Dot2: Double;
var
  i: longint;
  a, b, acc: TD2;
begin
  acc := VectorLoad(TD2, @X[0]) * 0;
  i := 0;
  while i + 2 <= DoubleCount do
  begin
    a := VectorLoad(TD2, @X[i]);
    b := VectorLoad(TD2, @Y[i]);
    acc := acc + a * b;
    i := i + 2;
  end;
  Dot2 := acc[1] + acc[2];
end;

[Target('avx2')]
function Dot4: Double;
var
  i: longint;
  a, b, acc: TD4;
begin
  acc := VectorLoad(TD4, @X[0]) * 0;
  i := 0;
  while i + 4 <= DoubleCount do
  begin
    a := VectorLoad(TD4, @X[i]);
    b := VectorLoad(TD4, @Y[i]);
    acc := acc + a * b;
    i := i + 4;
  end;
  Dot4 := (acc[1] + acc[2]) + (acc[3] + acc[4]);
end;

function DotWide: Double;
begin
  if CpuHas(cfAVX2) then
    DotWide := Dot4
  else
    DotWide := Dot2;
end;

{ ---- the same dot product on singles: twice the lanes per register ---- }

function DotScalarS: Single;
var
  i: longint;
  s: Single;
begin
  s := 0;
  for i := 0 to DoubleCount - 1 do
    s := s + FX[i] * FY[i];
  DotScalarS := s;
end;

function Dot4S: Single;
var
  i: longint;
  a, b, acc: TS4;
begin
  acc := VectorLoad(TS4, @FX[0]) * 0;
  i := 0;
  while i + 4 <= DoubleCount do
  begin
    a := VectorLoad(TS4, @FX[i]);
    b := VectorLoad(TS4, @FY[i]);
    acc := acc + a * b;
    i := i + 4;
  end;
  Dot4S := (acc[1] + acc[2]) + (acc[3] + acc[4]);
end;

[Target('avx2')]
function Dot8S: Single;
var
  i: longint;
  a, b, acc: TS8;
begin
  acc := VectorLoad(TS8, @FX[0]) * 0;
  i := 0;
  while i + 8 <= DoubleCount do
  begin
    a := VectorLoad(TS8, @FX[i]);
    b := VectorLoad(TS8, @FY[i]);
    acc := acc + a * b;
    i := i + 8;
  end;
  Dot8S := ((acc[1] + acc[2]) + (acc[3] + acc[4])) +
           ((acc[5] + acc[6]) + (acc[7] + acc[8]));
end;

function DotWideS: Single;
begin
  if CpuHas(cfAVX2) then
    DotWideS := Dot8S
  else
    DotWideS := Dot4S;
end;

{ ---- the timing: the best of 7 rounds, in microseconds per call ---- }

type
  TCountFn = function(c: Byte): longint;
  TDotFn = function: Double;
  TDotSFn = function: Single;

var
  Sunk: Double;

function TimeCount(f: TCountFn): Double;
var
  t, best: Double;
  r, i: longint;
begin
  best := 1e9;
  for r := 1 to 7 do
  begin
    t := Now;
    for i := 1 to 50 do
      Sunk := Sunk + f(3);
    t := (Now - t) / 50;
    if t < best then
      best := t;
  end;
  TimeCount := best * 1e6;
end;

function TimeDot(f: TDotFn): Double;
var
  t, best: Double;
  r, i: longint;
begin
  best := 1e9;
  for r := 1 to 7 do
  begin
    t := Now;
    for i := 1 to 2000 do
      Sunk := Sunk + f();
    t := (Now - t) / 2000;
    if t < best then
      best := t;
  end;
  TimeDot := best * 1e6;
end;

function TimeDotS(f: TDotSFn): Double;
var
  t, best: Double;
  r, i: longint;
begin
  best := 1e9;
  for r := 1 to 7 do
  begin
    t := Now;
    for i := 1 to 2000 do
      Sunk := Sunk + f();
    t := (Now - t) / 2000;
    if t < best then
      best := t;
  end;
  TimeDotS := best * 1e6;
end;

procedure Row(const Name: string; us, base: Double);
begin
  writeln(Format('  %-24s %9.2f us  %5.1fx', [Name, us, base / us]));
end;

var
  i: longint;
  c: Byte;
  want: longint;
  dwant, dgot: Double;
  agree: boolean;
  t0, t1, t2, d0, d1, d2: Double;
begin
  Seed := 2024;
  for i := 0 to ByteCount - 1 do
    Bytes[i] := Byte(Next mod 7);
  for i := 0 to DoubleCount - 1 do
  begin
    { whole numbers: the sums are exact whatever the order of the additions }
    X[i] := Next mod 8;
    Y[i] := Next mod 8;
    FX[i] := X[i];
    FY[i] := Y[i];
  end;
  if ParamCount > 0 then
    CpuDisable(cfAVX2);

  if CpuHas(cfAVX2) then
    writeln('processor: AVX2 in use')
  else
    writeln('processor: no AVX2 in use (generic vectors only)');

  agree := true;
  for c := 0 to 6 do
  begin
    want := CountScalar(c);
    if (Count16(c) <> want) or (CountWide(c) <> want) then
      agree := false;
  end;
  writeln('count of 3: ', CountScalar(3));
  if agree then
    writeln('counts agree')
  else
    writeln('counts DIFFER');

  dwant := DotScalar;
  dgot := Dot2;
  agree := dgot = dwant;
  dgot := DotWide;
  agree := agree and (dgot = dwant);
  writeln('dot product: ', Format('%.0f', [dwant]));
  if agree then
    writeln('dot products agree')
  else
    writeln('dot products DIFFER');

  agree := (DotScalarS = dwant) and (Dot4S = dwant) and (DotWideS = dwant);
  writeln('single dot product: ', Format('%.0f', [DotScalarS]));
  if agree then
    writeln('single dot products agree')
  else
    writeln('single dot products DIFFER');

  writeln;
  writeln('count the bytes equal to a value, 1 MB:');
  t0 := TimeCount(@CountScalar);
  Row('scalar loop', t0, t0);
  t1 := TimeCount(@Count16);
  Row('vector[16] of Byte', t1, t0);
  t2 := TimeCount(@CountWide);
  Row('vector[32], dispatched', t2, t0);
  writeln;
  writeln('dot product of two arrays of 16384 doubles:');
  d0 := TimeDot(@DotScalar);
  Row('scalar loop', d0, d0);
  d1 := TimeDot(@Dot2);
  Row('vector[2] of Double', d1, d0);
  d2 := TimeDot(@DotWide);
  Row('vector[4], dispatched', d2, d0);
  writeln;
  writeln('the same on two arrays of 16384 singles:');
  d0 := TimeDotS(@DotScalarS);
  Row('scalar loop', d0, d0);
  d1 := TimeDotS(@Dot4S);
  Row('vector[4] of Single', d1, d0);
  d2 := TimeDotS(@DotWideS);
  Row('vector[8], dispatched', d2, d0);
  if Sunk = 42 then
    writeln;
end.
