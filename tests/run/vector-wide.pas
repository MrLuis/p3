{ Vectors wider than 16 bytes (vector[32] and vector[64] of Byte, vector[8] of
  Double) against scalar loops, on random data: a byte count with VectorMask
  and PopCnt, a sum and a dot product. They give the same answers whatever the
  target CPU offers: SSE2 or NEON by default, AVX2 with -mcpu=x86-64-v3,
  AVX-512 with x86-64-v4. The AVX builds only run where the CPU has the
  features (lit features avx2 and avx512).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/vector-wide.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/vector-wide.expected
}
program vectorwide;
{$H+}

type
  TB16 = vector[16] of Byte;
  TB32 = vector[32] of Byte;
  TB64 = vector[64] of Byte;
  TD4 = vector[4] of Double;
  TD8 = vector[8] of Double;

const
  N = 4096; { bytes; a multiple of 64 }

var
  Seed: QWord;
  Data: array[0..N - 1] of Byte;
  X, Y: array[0..255] of Double;

function Next: longint;
begin
  {$Q-}{$R-}
  Seed := Seed * 6364136223846793005 + 1442695040888963407;
  Next := longint(Seed shr 33);
  {$Q+}{$R+}
end;

function Count16(c: Byte): longint;
var
  i, cnt: longint;
  v: TB16;
begin
  cnt := 0;
  i := 0;
  while i < N do
  begin
    v := VectorLoad(TB16, @Data[i]);
    cnt := cnt + PopCnt(VectorMask(v = c));
    i := i + 16;
  end;
  Count16 := cnt;
end;

function Count32(c: Byte): longint;
var
  i, cnt: longint;
  v: TB32;
begin
  cnt := 0;
  i := 0;
  while i < N do
  begin
    v := VectorLoad(TB32, @Data[i]);
    cnt := cnt + PopCnt(VectorMask(v = c));
    i := i + 32;
  end;
  Count32 := cnt;
end;

function Count64(c: Byte): longint;
var
  i, cnt: longint;
  v: TB64;
begin
  cnt := 0;
  i := 0;
  while i < N do
  begin
    v := VectorLoad(TB64, @Data[i]);
    cnt := cnt + PopCnt(VectorMask(v = c));
    i := i + 64;
  end;
  Count64 := cnt;
end;

function CountScalar(c: Byte): longint;
var
  i, cnt: longint;
begin
  cnt := 0;
  for i := 0 to N - 1 do
    if Data[i] = c then
      cnt := cnt + 1;
  CountScalar := cnt;
end;

{ the first position of c in a block of 64 bytes, by the mask's lowest bit }
function First64(i: longint; c: Byte): longint;
var
  v: TB64;
  m: QWord;
begin
  v := VectorLoad(TB64, @Data[i]);
  m := VectorMask(v = c);
  if m = 0 then
    First64 := -1
  else
    First64 := CountTrailingZeros(m);
end;

function FirstScalar(i: longint; c: Byte): longint;
var
  k: longint;
begin
  FirstScalar := -1;
  for k := 0 to 63 do
    if Data[i + k] = c then
      exit(k);
end;

function Dot4: Double;
var
  i: longint;
  a, b, s: TD4;
begin
  a := VectorLoad(TD4, @X[0]);
  s := a - a; { zero }
  i := 0;
  while i < 256 do
  begin
    a := VectorLoad(TD4, @X[i]);
    b := VectorLoad(TD4, @Y[i]);
    s := s + a * b;
    i := i + 4;
  end;
  Dot4 := s[1] + s[2] + s[3] + s[4];
end;

function Dot8: Double;
var
  i: longint;
  a, b, s: TD8;
begin
  a := VectorLoad(TD8, @X[0]);
  s := a - a; { zero }
  i := 0;
  while i < 256 do
  begin
    a := VectorLoad(TD8, @X[i]);
    b := VectorLoad(TD8, @Y[i]);
    s := s + a * b;
    i := i + 8;
  end;
  Dot8 := s[1] + s[2] + s[3] + s[4] + s[5] + s[6] + s[7] + s[8];
end;

function DotScalar: Double;
var
  i: longint;
  s: Double;
begin
  s := 0;
  for i := 0 to 255 do
    s := s + X[i] * Y[i];
  DotScalar := s;
end;

var
  i, c, wrong: longint;
begin
  Seed := 12345;
  for i := 0 to N - 1 do
    Data[i] := Byte(Next mod 7 + 1); { 1 to 7: every value is common }
  { whole numbers, so that the sums do not depend on the order of the adds }
  for i := 0 to 255 do
  begin
    X[i] := Next mod 100;
    Y[i] := Next mod 100 - 50;
  end;

  wrong := 0;
  for c := 0 to 8 do
    if (Count16(c) <> CountScalar(c)) or (Count32(c) <> CountScalar(c)) or
       (Count64(c) <> CountScalar(c)) then
      wrong := wrong + 1;
  writeln('count: ', wrong, ' wrong, bytes equal to 3: ', Count64(3));

  wrong := 0;
  i := 0;
  while i < N do
  begin
    for c := 0 to 8 do
      if First64(i, c) <> FirstScalar(i, c) then
        wrong := wrong + 1;
    i := i + 64;
  end;
  writeln('first: ', wrong, ' wrong');

  writeln('dot: ', Dot4 = DotScalar, ' ', Dot8 = DotScalar, ' ', DotScalar:0:1);
end.
