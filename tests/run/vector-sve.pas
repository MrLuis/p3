{ Scalable vectors (vector[*] of T: SVE), run under qemu-user at several
  vector lengths: the answers do not depend on the length. A loop of
  VectorWhile masks, VectorLoad/VectorStore with a mask over a length that
  is no multiple of any vector length (the tail), VectorFma, min/max/abs,
  VectorSelect, VectorSum, VectorAny/VectorAll and VectorLen.
  REQUIRES: qemu-sve, llvm-target-aarch64
  RUN: %p3 --mode=objfpc --target=aarch64-linux-gnu -mattr=+sve -O2 %s -o %t.a64
  RUN: qemu-aarch64 -cpu max,sve-default-vector-length=-1,sve128=on %t.a64 | diff - %S/vector-sve.expected
  RUN: qemu-aarch64 -cpu max,sve-default-vector-length=-1,sve256=on %t.a64 | diff - %S/vector-sve.expected
  RUN: qemu-aarch64 -cpu max,sve-default-vector-length=-1,sve512=on %t.a64 | diff - %S/vector-sve.expected
  RUN: %p3 --mode=objfpc --target=aarch64-linux-gnu -mattr=+sve %s -o %t.a64.o0
  RUN: qemu-aarch64 -cpu max,sve-default-vector-length=-1,sve256=on %t.a64.o0 | diff - %S/vector-sve.expected
}
program vectorsve;

type
  TF = vector[*] of Single;
  TI = vector[*] of LongInt;
  TD = vector[*] of Double;
  TBool4 = vector[*4] of Boolean;

const
  N = 103; { no multiple of 4, 8, 16 or 32 }

var
  a, b, r: array[0..N - 1] of Single;
  ia: array[0..N - 1] of LongInt;
  ir: array[0..N - 1] of LongInt;
  da, dr: array[0..N - 1] of Double;
  i, bad: longint;
  sum: Int64;

procedure Check(const what: string; ok: boolean);
begin
  if not ok then
  begin
    bad := bad + 1;
    writeln('FAILED ', what);
  end;
end;

{ r := k * a + b over N, masked at the tail }
procedure Saxpy(k: Single);
var
  j: Int64;
  vx, vy: TF;
  m: TBool4;
begin
  j := 0;
  while j < N do
  begin
    m := VectorWhile(TF, j, N);
    vx := VectorLoad(TF, @a[j], m);
    vy := VectorLoad(TF, @b[j], m);
    VectorStore(@r[j], VectorFma(vx, k, vy), m);
    j := j + VectorLen(TF);
  end;
end;

{ clamp, then the absolute value, of the integers }
procedure ClampAbs(lo, hi: LongInt);
var
  j: Int64;
  v: TI;
  m: vector[*4] of Boolean;
begin
  j := 0;
  while j < N do
  begin
    m := VectorWhile(TI, j, N);
    v := VectorLoad(TI, @ia[j], m);
    VectorStore(@ir[j], VectorAbs(VectorMax(VectorMin(v, hi), lo)), m);
    j := j + VectorLen(TI);
  end;
end;

{ sum of the positive entries: select, then the sum of the active lanes }
function SumPositive: Int64;
var
  j: Int64;
  v: TI;
  m: vector[*4] of Boolean;
  s: Int64;
begin
  s := 0;
  j := 0;
  while j < N do
  begin
    m := VectorWhile(TI, j, N);
    v := VectorLoad(TI, @ia[j], m); { the lanes beyond N are 0 }
    s := s + VectorSum(VectorSelect(v > 0, v, 0));
    j := j + VectorLen(TI);
  end;
  SumPositive := s;
end;

{ doubles: the square root of the squares of the lanes, and whether any/all }
function CountAnyAll(var anyBig, allSmall: boolean): longint;
var
  j: Int64;
  v: TD;
  m: vector[*2] of Boolean;
  big, small: boolean;
  c: longint;
begin
  c := 0;
  big := false;
  small := true;
  j := 0;
  while j < N do
  begin
    m := VectorWhile(TD, j, N);
    v := VectorLoad(TD, @da[j], m);
    VectorStore(@dr[j], VectorSqrt(v * v), m);
    if VectorAny(v > 100) then big := true;
    if not VectorAll(v < 1000) then small := false;
    c := c + 1;
    j := j + VectorLen(TD);
  end;
  anyBig := big;
  allSmall := small;
  CountAnyAll := c;
end;

var
  anyBig, allSmall: boolean;
  blocks: longint;
begin
  bad := 0;
  for i := 0 to N - 1 do
  begin
    a[i] := i;
    b[i] := 1;
    ia[i] := (i * 37) mod 101 - 50;
    da[i] := i - 40;
  end;
  Saxpy(2);
  for i := 0 to N - 1 do Check('saxpy', r[i] = 2 * i + 1);
  writeln(r[0]:0:1, ' ', r[N - 1]:0:1);

  ClampAbs(-20, 30);
  for i := 0 to N - 1 do
  begin
    if ia[i] < -20 then Check('clamp lo', ir[i] = 20)
    else if ia[i] > 30 then Check('clamp hi', ir[i] = 30)
    else Check('clamp in', ir[i] = abs(ia[i]));
  end;
  writeln(ir[0], ' ', ir[1], ' ', ir[2], ' ', ir[N - 1]);

  sum := 0;
  for i := 0 to N - 1 do
    if ia[i] > 0 then sum := sum + ia[i];
  Check('sum positive', SumPositive = sum);
  writeln(SumPositive);

  blocks := CountAnyAll(anyBig, allSmall);
  for i := 0 to N - 1 do Check('sqrt', dr[i] = abs(da[i]));
  writeln(anyBig, ' ', allSmall, ' ', dr[0]:0:1, ' ', dr[N - 1]:0:1);
  Check('lanes are a multiple of the least', VectorLen(TF) mod 4 = 0);
  Check('lanes of doubles half', VectorLen(TD) * 2 = VectorLen(TF));
  Check('vector length is a power of two', (VectorLen(TF) and (VectorLen(TF) - 1)) = 0);
  Check('loop count', blocks = (N + VectorLen(TD) - 1) div VectorLen(TD));
  writeln('failures: ', bad);
end.
