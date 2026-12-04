{ [Target('avx2')] on one routine: it may use AVX2 though the program is
  built for the generic CPU. The same body without it stays on SSE2. }
program targetattribute;

type
  V32 = vector[32] of Byte;

var
  data: array[0..127] of Byte;

[Target('avx2')]
function CountWide(p: pointer; n: longint): longint;
var
  i, c: longint;
  v: V32;
begin
  c := 0;
  i := 0;
  while i + 32 <= n do
  begin
    v := VectorLoad(V32, p + i);
    c := c + PopCnt(VectorMask(v = Byte(3)));
    i := i + 32;
  end;
  CountWide := c;
end;

function CountPlain(p: pointer; n: longint): longint;
var
  i, c: longint;
  v: V32;
begin
  c := 0;
  i := 0;
  while i + 32 <= n do
  begin
    v := VectorLoad(V32, p + i);
    c := c + PopCnt(VectorMask(v = Byte(3)));
    i := i + 32;
  end;
  CountPlain := c;
end;

var
  i: longint;
begin
  for i := 0 to 127 do
    data[i] := i mod 5;
  writeln(CountWide(@data, 128), ' ', CountPlain(@data, 128));
end.
