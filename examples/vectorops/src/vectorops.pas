program vectorops;
{ The lane operations of p3's vectors, on six small jobs, each by a scalar
  loop and by 128-bit vectors (every x86-64 and AArch64 processor has them,
  so the program needs no option):

    1. clamp 1M singles to a range         VectorMin, VectorMax
    2. the sum of |x| of 1M integers       VectorAbs, VectorSum
    3. the length of 64K points (x, y)     VectorFma, VectorSqrt
    4. zero the pixels below a threshold   VectorSelect, VectorAny, VectorAll
    5. swap the bytes of 256K words        VectorShuffle (one source)
    6. interleave two channels of singles  VectorShuffle (two sources)

  The numbers are whole, so every answer is exact whatever the order of the
  additions or the rounding of a product, and the program checks that the
  scalar loop and the vectors agree before it times them. Try
      p3 -O2 && bin/vectorops
  and, for 256-bit registers where the processor has them, build with
      p3 -O2 -mcpu=x86-64-v3 }
uses sysutils;

const
  FloatCount = 1 shl 20;
  IntCount = 1 shl 20;
  PointCount = 1 shl 16;
  PixelCount = 1 shl 20;
  WordCount = 1 shl 18;
  FrameCount = 1 shl 18;

type
  TS4 = vector[4] of Single;
  TI4 = vector[4] of LongInt;
  TB16 = vector[16] of Byte;

var
  Seed: QWord;
  Floats, Clamped: array[0..FloatCount - 1] of Single;
  Ints: array[0..IntCount - 1] of LongInt;
  PX, PY, Len: array[0..PointCount - 1] of Single;
  Pixels, Kept: array[0..PixelCount - 1] of Byte;
  Words, Swapped: array[0..WordCount - 1] of Cardinal;
  Left, Right: array[0..FrameCount - 1] of Single;
  Stereo: array[0..2 * FrameCount - 1] of Single;
  Sunk: Double;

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

{ ---- 1. clamp: VectorMin and VectorMax, the scalar Lo and Hi broadcast ---- }

procedure ClampScalar(lo, hi: Single);
var
  i: longint;
  x: Single;
begin
  for i := 0 to FloatCount - 1 do
  begin
    x := Floats[i];
    if x < lo then x := lo;
    if x > hi then x := hi;
    Clamped[i] := x;
  end;
end;

procedure ClampVector(lo, hi: Single);
var
  i: longint;
begin
  i := 0;
  while i + 4 <= FloatCount do
  begin
    VectorStore(@Clamped[i], VectorMax(VectorMin(VectorLoad(TS4, @Floats[i]), hi), lo));
    i := i + 4;
  end;
end;

{ ---- 2. the sum of absolute values ---- }

function AbsSumScalar: Int64;
var
  i: longint;
  s: Int64;
begin
  s := 0;
  for i := 0 to IntCount - 1 do
    s := s + abs(Ints[i]);
  AbsSumScalar := s;
end;

function AbsSumVector: Int64;
var
  i: longint;
  s: Int64;
begin
  s := 0;
  i := 0;
  while i + 4 <= IntCount do
  begin
    { the sum of four lanes is an Int64: it cannot overflow a lane }
    s := s + VectorSum(VectorAbs(VectorLoad(TI4, @Ints[i])));
    i := i + 4;
  end;
  AbsSumVector := s;
end;

{ ---- 3. the length of points: sqrt(x * x + y * y) ---- }

procedure LengthScalar;
var
  i: longint;
begin
  for i := 0 to PointCount - 1 do
    Len[i] := Sqrt(PX[i] * PX[i] + PY[i] * PY[i]);
end;

procedure LengthVector;
var
  i: longint;
  x, y: TS4;
begin
  i := 0;
  while i + 4 <= PointCount do
  begin
    x := VectorLoad(TS4, @PX[i]);
    y := VectorLoad(TS4, @PY[i]);
    { x * x + y * y with one rounding: a fused multiply-add of x, x and y * y }
    VectorStore(@Len[i], VectorSqrt(VectorFma(x, x, y * y)));
    i := i + 4;
  end;
end;

{ ---- 4. threshold: zero the pixels at or below a level, skipping dark blocks ---- }

function ThresholdScalar(level: Byte): longint;
var
  i: longint;
begin
  for i := 0 to PixelCount - 1 do
    if Pixels[i] > level then
      Kept[i] := Pixels[i]
    else
      Kept[i] := 0;
  ThresholdScalar := 0;
end;

{ returns the number of blocks of 16 that had no pixel above the level }
function ThresholdVector(level: Byte): longint;
var
  i, dark: longint;
  v: TB16;
begin
  dark := 0;
  i := 0;
  while i + 16 <= PixelCount do
  begin
    v := VectorLoad(TB16, @Pixels[i]);
    if VectorAll(v <= level) then
    begin
      VectorStore(@Kept[i], v - v); { all zero: no select needed }
      dark := dark + 1;
    end
    else if VectorAny(v <= level) then
      VectorStore(@Kept[i], VectorSelect(v > level, v, 0)) { a mixed block }
    else
      VectorStore(@Kept[i], v); { all bright }
    i := i + 16;
  end;
  ThresholdVector := dark;
end;

{ ---- 5. byte swap of 32-bit words: one source, constant lane indices ---- }

procedure SwapScalar;
var
  i: longint;
  w: Cardinal;
begin
  for i := 0 to WordCount - 1 do
  begin
    w := Words[i];
    Swapped[i] := (w shr 24) or ((w shr 8) and $FF00) or ((w shl 8) and $FF0000) or (w shl 24);
  end;
end;

procedure SwapVector;
var
  i: longint;
  v: TB16;
begin
  i := 0;
  while i + 4 <= WordCount do
  begin
    v := VectorLoad(TB16, @Words[i]);
    VectorStore(@Swapped[i], VectorShuffle(v, 3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12));
    i := i + 4;
  end;
end;

{ ---- 6. interleave two channels: two sources, indices 0..3 from the first
  and 4..7 from the second ---- }

procedure InterleaveScalar;
var
  i: longint;
begin
  for i := 0 to FrameCount - 1 do
  begin
    Stereo[2 * i] := Left[i];
    Stereo[2 * i + 1] := Right[i];
  end;
end;

procedure InterleaveVector;
var
  i: longint;
  l, r: TS4;
begin
  i := 0;
  while i + 4 <= FrameCount do
  begin
    l := VectorLoad(TS4, @Left[i]);
    r := VectorLoad(TS4, @Right[i]);
    VectorStore(@Stereo[2 * i], VectorShuffle(l, r, 0, 4, 1, 5));
    VectorStore(@Stereo[2 * i + 4], VectorShuffle(l, r, 2, 6, 3, 7));
    i := i + 4;
  end;
end;

{ ---- the checks and the timings ---- }

type
  TJob = procedure;

function Best(job: TJob): Double;
var
  r: longint;
  t0, t, b: Double;
begin
  b := 1e30;
  for r := 1 to 7 do
  begin
    t0 := Now;
    job;
    t := Now - t0;
    if t < b then
      b := t;
  end;
  Best := b * 1e6;
end;

procedure Row(const Name: string; us, base: Double);
begin
  { (a clock that ticks in milliseconds, as Windows' does, can say 0) }
  if us > 0 then
    writeln(Format('  %-24s %10.1f us  %5.1fx', [Name, us, base / us]))
  else
    writeln(Format('  %-24s %10.1f us', [Name, us]));
end;

procedure ClampLoop1; begin ClampScalar(-50, 50); end;
procedure ClampLoop2; begin ClampVector(-50, 50); end;
procedure AbsLoop1; begin Sunk := Sunk + AbsSumScalar; end;
procedure AbsLoop2; begin Sunk := Sunk + AbsSumVector; end;
procedure ThreshLoop1; begin ThresholdScalar(100); end;
procedure ThreshLoop2; begin ThresholdVector(100); end;

procedure Verdict(const what: string; ok: boolean);
begin
  if ok then
    writeln(what, ' agree')
  else
    writeln(what, ' DIFFER');
end;

var
  i: longint;
  ok: boolean;
  t0, t1: Double;
  dark: longint;
  sumA, sumB: Int64;
begin
  Seed := 2024;
  for i := 0 to FloatCount - 1 do
    Floats[i] := (Next mod 201) - 100;     { whole numbers, -100..100 }
  for i := 0 to IntCount - 1 do
    Ints[i] := (Next mod 20001) - 10000;
  for i := 0 to PointCount - 1 do
  begin
    PX[i] := Next mod 201;
    PY[i] := Next mod 201;
  end;
  for i := 0 to PixelCount - 1 do
    if (i mod 4096) < 512 then               { a bright strip, then dark }
      Pixels[i] := Next mod 256
    else
      Pixels[i] := Next mod 60;              { dim: at or below 100 }
  for i := 0 to WordCount - 1 do
    Words[i] := Cardinal(Next) * 2 + Cardinal(Next and 1);
  for i := 0 to FrameCount - 1 do
  begin
    Left[i] := Next mod 1000;
    Right[i] := Next mod 1000;
  end;

  ClampScalar(-50, 50);
  ClampVector(-50, 50);
  ok := true;
  for i := 0 to FloatCount - 1 do
  begin
    if (Clamped[i] < -50) or (Clamped[i] > 50) then
      ok := false;
    if (Floats[i] >= -50) and (Floats[i] <= 50) and (Clamped[i] <> Floats[i]) then
      ok := false;
  end;
  ClampScalar(-50, 50);
  t0 := 0;
  for i := 0 to FloatCount - 1 do
    t0 := t0 + Clamped[i];
  ClampVector(-50, 50);
  t1 := 0;
  for i := 0 to FloatCount - 1 do
    t1 := t1 + Clamped[i];
  writeln('clamp: sum of the clamped values ', Format('%.0f', [t0]));
  Verdict('clamps', ok and (t0 = t1));

  sumA := AbsSumScalar;
  sumB := AbsSumVector;
  writeln('sum of |x|: ', sumA);
  Verdict('abs sums', sumA = sumB);

  LengthScalar;
  t0 := 0;
  for i := 0 to PointCount - 1 do
    t0 := t0 + Len[i];
  LengthVector;
  t1 := 0;
  for i := 0 to PointCount - 1 do
    t1 := t1 + Len[i];
  writeln('sum of the lengths: ', Format('%.0f', [t0]));
  Verdict('lengths', t0 = t1);

  ThresholdScalar(100);
  sumA := 0;
  for i := 0 to PixelCount - 1 do
    sumA := sumA + Kept[i];
  dark := ThresholdVector(100);
  sumB := 0;
  for i := 0 to PixelCount - 1 do
    sumB := sumB + Kept[i];
  writeln('thresholded pixel sum: ', sumA, ', dark blocks of 16: ', dark);
  Verdict('thresholds', sumA = sumB);

  SwapScalar;
  sumA := 0;
  for i := 0 to WordCount - 1 do
    sumA := sumA + (Swapped[i] xor Cardinal(i));
  SwapVector;
  sumB := 0;
  for i := 0 to WordCount - 1 do
    sumB := sumB + (Swapped[i] xor Cardinal(i));
  writeln('byte-swapped words checksum: ', sumA);
  Verdict('byte swaps', sumA = sumB);

  InterleaveScalar;
  t0 := 0;
  for i := 0 to 2 * FrameCount - 1 do
    t0 := t0 + Stereo[i] * (1 + (i and 1));
  InterleaveVector;
  t1 := 0;
  for i := 0 to 2 * FrameCount - 1 do
    t1 := t1 + Stereo[i] * (1 + (i and 1));
  writeln('interleaved checksum: ', Format('%.0f', [t0]));
  Verdict('interleaves', t0 = t1);

  writeln;
  writeln('clamp 1M singles to -50..50:');
  t0 := Best(@ClampLoop1);
  Row('scalar loop', t0, t0);
  Row('VectorMin, VectorMax', Best(@ClampLoop2), t0);
  writeln;
  writeln('sum of |x| of 1M integers:');
  t0 := Best(@AbsLoop1);
  Row('scalar loop', t0, t0);
  Row('VectorAbs, VectorSum', Best(@AbsLoop2), t0);
  writeln;
  writeln('length of 64K points:');
  t0 := Best(@LengthScalar);
  Row('scalar loop', t0, t0);
  Row('VectorFma, VectorSqrt', Best(@LengthVector), t0);
  writeln;
  writeln('zero the pixels at or below 100, 1 MB, mostly dark:');
  t0 := Best(@ThreshLoop1);
  Row('scalar loop', t0, t0);
  Row('VectorSelect, Any, All', Best(@ThreshLoop2), t0);
  writeln;
  writeln('swap the bytes of 256K words:');
  t0 := Best(@SwapScalar);
  Row('scalar loop', t0, t0);
  Row('VectorShuffle', Best(@SwapVector), t0);
  writeln;
  writeln('interleave two channels of 256K singles:');
  t0 := Best(@InterleaveScalar);
  Row('scalar loop', t0, t0);
  Row('VectorShuffle, two sources', Best(@InterleaveVector), t0);
  if Sunk = 42 then
    writeln;
end.
