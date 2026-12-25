{ Accumulators whose step is a value and not a constant (R15b): what the
  step's storage type can hold, times the most the loop can run, bounds the
  sum. Each routine's sum is either proven (no overflow check, nsw) or must
  stay checked. }
program accumulators;

type
  TInts = array of longint;
  TQuads = array of int64;
  TSmall = 0..15;
  TSmalls = array of TSmall;
  TItem = record
    count: word;
  end;
  TItems = array[0..99] of TItem;

{ At most 2^31 times something within 2^31. }
function sum(const a: TInts): int64;
var i: longint; total: int64;
begin
  total := 0;
  for i := 0 to high(a) do
    total := total + a[i];
  sum := total;
end;

{ Counting down, subtracting, the other way round, two terms, in an if. }
function shapes(const a, b: TInts; n: longint): int64;
var i: longint; x, y, z: int64;
begin
  x := 5;
  y := -7;
  z := 0;
  for i := n downto 0 do
  begin
    x := x - a[i];
    y := a[i] + y;
    if a[i] > b[i] then
      z := z + a[i] - (b[i] + n);
  end;
  shapes := x + y * 2 + z;
end;

{ 100 words fit in a longint. }
function fields(const t: TItems): longint;
var i, x: longint;
begin
  x := 0;
  for i := 0 to 99 do
    x := x + t[i].count;
  fields := x;
end;

{ A count, in a loop with an unknown limit. }
function counted(const a: TInts; n: longint): int64;
var i: longint; k: int64;
begin
  k := 0;
  for i := 1 to n do
    if a[i - 1] > 0 then
      k := k + 1;
  counted := k;
end;

{ The start is unknown too: up to 2^32 times. }
function bothends(const a: TInts; m, n: longint): int64;
var i: longint; total: int64;
begin
  total := 0;
  for i := m to n do
    total := total + a[i];
  bothends := total;
end;

{ A limit of 64 bits is checked against the loop variable's type... }
function limited(const a: TInts; n: int64): int64;
var i: longint; total: int64;
begin
  total := 0;
  for i := 0 to n do
    total := total + a[i];
  limited := total;
end;

{ ...and may wrap where it is not: then the loop runs up to 2^32 times. }
{$R-}
function wrapped(const a: TInts; n: int64): int64;
var i: longint; total: int64;
begin
  total := 0;
  for i := 0 to n do
    total := total + a[i];
  wrapped := total;
end;
{$R+}

{ Steps of 64 bits: no bound. }
function quads(const a: TQuads): int64;
var i: longint; total: int64;
begin
  total := 0;
  for i := 0 to high(a) do
    total := total + a[i];
  quads := total;
end;

{ A loop that may run 2^63 times. }
function longloop(const a: TInts; n: int64): int64;
var i, total: int64;
begin
  total := 0;
  for i := 0 to n do
    total := total + a[0];
  longloop := total;
end;

{ A sum as narrow as its terms. }
function narrow(const a: TInts): longint;
var i, total: longint;
begin
  total := 0;
  for i := 0 to 9 do
    total := total + a[i];
  narrow := total;
end;

{ 0..15 is declared, but a byte is what is stored (H14): 200 of them need
  more than a smallint. }
function declared(const a: TSmalls): smallint;
var i: longint; x: smallint;
begin
  x := 0;
  for i := 0 to 199 do
    x := x + a[i];
  declared := x;
end;

{ The step is the sum itself: it doubles. }
function doubling(n: longint): int64;
var i: longint; x: int64;
begin
  x := 1;
  for i := 1 to n do
    x := x + x;
  doubling := x;
end;

{ The step is a variable the loop writes: what it was before says nothing. }
function moving(const a: TInts): longint;
var i, x, d: longint;
begin
  x := 0;
  d := 1;
  for i := 0 to 9 do
  begin
    x := x + d;
    d := a[i];
  end;
  moving := x;
end;

var
  a, b: TInts;
  q: TQuads;
  s: TSmalls;
  t: TItems;
  i: longint;
begin
  setlength(a, 200);
  setlength(b, 200);
  setlength(q, 200);
  setlength(s, 200);
  for i := 0 to 199 do
  begin
    a[i] := i * 1000 - 7;
    b[i] := 100000 - i;
    q[i] := i;
    s[i] := i mod 16;
    if i < 100 then
      t[i].count := 65535 - i;
  end;
  writeln(sum(a), ' ', shapes(a, b, 199), ' ', fields(t), ' ', counted(a, 200),
          ' ', bothends(a, 3, 5), ' ', limited(a, 9), ' ', wrapped(a, 9), ' ', quads(q), ' ', longloop(a, 9), ' ',
          narrow(a), ' ', declared(s), ' ', doubling(40), ' ', moving(a));
end.
