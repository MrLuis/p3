program VectorWideAsm;
{ Byte compares at 16, 32 and 64 lanes and double arithmetic at 4 and 8 lanes
  on data only known at run time, so that nothing folds away. }
type
  TB16 = vector[16] of Byte;
  TB32 = vector[32] of Byte;
  TB64 = vector[64] of Byte;
  TD4 = vector[4] of Double;
  TD8 = vector[8] of Double;

function Find16(p: pointer; c: Byte): longint;
var a: TB16;
begin
  a := VectorLoad(TB16, p);
  Find16 := VectorMask(a = c);
end;

function Find32(p: pointer; c: Byte): longint;
var a: TB32;
begin
  a := VectorLoad(TB32, p);
  Find32 := VectorMask(a = c);
end;

function Find64(p: pointer; c: Byte): qword;
var a: TB64;
begin
  a := VectorLoad(TB64, p);
  Find64 := VectorMask(a = c);
end;

procedure MulAdd4(x, y, z: pointer);
var a, b: TD4;
begin
  a := VectorLoad(TD4, x);
  b := VectorLoad(TD4, y);
  VectorStore(z, a * b + a);
end;

procedure MulAdd8(x, y, z: pointer);
var a, b: TD8;
begin
  a := VectorLoad(TD8, x);
  b := VectorLoad(TD8, y);
  VectorStore(z, a * b + a);
end;

var
  buf: array[0..255] of Byte;
  d, e: array[0..15] of Double;
  i: longint;
  sum: Double;
begin
  for i := 0 to 255 do
    buf[i] := Byte(i * ParamCount + 1);
  for i := 0 to 15 do
    d[i] := ParamCount + i;
  for i := 0 to 15 do
    e[i] := ParamCount * i;
  writeln(Find16(@buf, Byte(ParamCount)), ' ', Find32(@buf, Byte(ParamCount)), ' ',
          Find64(@buf, Byte(ParamCount)));
  MulAdd4(@d, @e, @d);
  MulAdd8(@d[8], @e[8], @d[8]);
  sum := 0;
  for i := 0 to 15 do
    sum := sum + d[i];
  writeln(sum);
end.
