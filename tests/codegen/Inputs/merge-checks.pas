{ Checks of neighbouring indexes in a loop (R18c): see ../merge-checks.test. }
program mergechecks;

type
  TBytes = array of byte;

{ Two indexes into one array, and stores between the checks. }
[NoInline]
procedure CopyThree(var d: array of byte; o, s: int64; n: longint);
begin
  while n > 0 do
  begin
    d[o] := d[s];
    d[o + 1] := d[s + 1];
    d[o + 2] := d[s + 2];
    o := o + 3;
    s := s + 3;
    n := n - 1;
  end;
end;

{ A 32-bit index: its additions are checked in 32 bits. }
[NoInline]
function Words(const a: array of byte; p, n: longint): int64;
var
  x: int64;
begin
  x := 0;
  while n > 0 do
  begin
    x := (x + a[p] + a[p + 1] * 256 + a[p + 2] * 65536) mod 1000003;
    p := p + a[p + 3];
    n := n - 1;
  end;
  Words := x;
end;

{ Not in a loop: the copy would cost more than it gives. }
[NoInline]
function Once(const a: array of byte; p: int64): longint;
begin
  Once := a[p] + a[p + 1] + a[p + 2] + a[p + 3];
end;

var
  b: TBytes;
  i, k: longint;
begin
  k := ParamCount;
  SetLength(b, 40 + k);
  for i := 0 to High(b) do
    b[i] := i mod 7;
  CopyThree(b, 10 + k, 1 + k, 5 + k);
  CopyThree(b, 37 + k, k, 1 + k); { up to the last element }
  for i := 0 to High(b) do
    Write(b[i]);
  WriteLn;
  WriteLn(Words(b, k, 9 + k), ' ', Words(b, 36 + k, 1 + k), ' ', Once(b, 36 + k));
end.
