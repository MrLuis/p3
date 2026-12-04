{ Run-time dispatch: a routine marked [Target('avx2')] and a generic one with
  the same body, and CpuHas(cfAVX2) choosing between them. The program is
  built for the generic CPU (no -mcpu), yet runs the AVX2 routine where the
  processor has it, and everywhere gives the same answers as a plain loop.
  Which one ran is printed when the program has an argument
  (cpu-dispatch-avx2.test checks it).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/cpu-dispatch.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/cpu-dispatch.expected
  }
{$H+}
program cpu_dispatch;
uses cpu;

type
  TB32 = vector[32] of Byte;

var
  Data: array[0..4095] of Byte;
  Seed: qword;

function NextByte: Byte;
begin
  {$Q-}{$R-}
  Seed := Seed * 6364136223846793005 + 1442695040888963407;
  NextByte := Byte((Seed shr 33) mod 7);
  {$Q+}{$R+}
end;

{ the bytes equal to c in the first n, 32 at a time, the rest one by one }
[Target('avx2')]
function CountAvx2(n: longint; c: Byte): longint;
var
  i, cnt: longint;
  v: TB32;
begin
  cnt := 0;
  i := 0;
  while i + 32 <= n do
  begin
    v := VectorLoad(TB32, @Data[i]);
    cnt := cnt + PopCnt(VectorMask(v = c));
    i := i + 32;
  end;
  while i < n do
  begin
    if Data[i] = c then
      cnt := cnt + 1;
    i := i + 1;
  end;
  CountAvx2 := cnt;
end;

function CountGeneric(n: longint; c: Byte): longint;
var
  i, cnt: longint;
  v: TB32;
begin
  cnt := 0;
  i := 0;
  while i + 32 <= n do
  begin
    v := VectorLoad(TB32, @Data[i]);
    cnt := cnt + PopCnt(VectorMask(v = c));
    i := i + 32;
  end;
  while i < n do
  begin
    if Data[i] = c then
      cnt := cnt + 1;
    i := i + 1;
  end;
  CountGeneric := cnt;
end;

function Count(n: longint; c: Byte): longint;
begin
  if CpuHas(cfAVX2) then
    Count := CountAvx2(n, c)
  else
    Count := CountGeneric(n, c);
end;

function CountPlain(n: longint; c: Byte): longint;
var
  i, cnt: longint;
begin
  cnt := 0;
  for i := 0 to n - 1 do
    if Data[i] = c then
      cnt := cnt + 1;
  CountPlain := cnt;
end;

var
  i, n, wrong, total: longint;
  c: Byte;
begin
  Seed := 12345;
  for i := 0 to High(Data) do
    Data[i] := NextByte;
  wrong := 0;
  total := 0;
  for n := 0 to 100 do
    for c := 0 to 6 do
      if Count(n, c) <> CountPlain(n, c) then
        wrong := wrong + 1;
  for n := 4000 to 4096 do
    for c := 0 to 6 do
    begin
      if Count(n, c) <> CountPlain(n, c) then
        wrong := wrong + 1;
      { (the AVX2 routine only where the processor has AVX2) }
      if CpuHas(cfAVX2) and (CountAvx2(n, c) <> CountGeneric(n, c)) then
        wrong := wrong + 1;
    end;
  for c := 0 to 6 do
    total := total + Count(4096, c);
  writeln('wrong: ', wrong);
  writeln('every byte counted once: ', total = 4096);
  writeln('count of 3: ', Count(4096, 3), ' ',
          CountPlain(4096, 3));
  if ParamCount > 0 then
    if CpuHas(cfAVX2) then
      writeln('path: avx2')
    else
      writeln('path: generic');
end.
