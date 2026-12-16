{ Neighbour access in dynamic arrays: a[i - 1], a[i], a[i + 1] in one loop (a
  blur), and a difference in a loop that counts down. The range checks of
  all the indices of an array are made once, before the loop (G4 of
  localdocs/todo.md). }
program stencil;
type
  TInts = array of longint;

const
  N = 1000000;
  Rounds = 1500;

procedure Fill(var a: TInts);
var
  i: longint;
begin
  SetLength(a, N);
  for i := 0 to N - 1 do
    a[i] := i * 3 mod 17;
end;

{ d[i] := (s[i - 1] + s[i] + s[i + 1]) div 3, Rounds times. }
function Blur(const s: TInts; var d: TInts): int64;
var
  i, r: longint;
  total: int64;
begin
  for r := 1 to Rounds do
    for i := 1 to N - 2 do
      d[i] := (s[i - 1] + s[i] + s[i + 1]) div 3;
  total := 0;
  for i := 0 to N - 1 do
    total := total + d[i];
  Blur := total;
end;

{ A difference, counting down, two apart. }
function Diff(const s: TInts; var d: TInts): int64;
var
  i, r: longint;
  total: int64;
begin
  for r := 1 to Rounds div 2 do
    for i := N - 3 downto 2 do
      d[i] := s[i + 2] - s[i - 2];
  total := 0;
  for i := 0 to N - 1 do
    total := total + d[i];
  Diff := total;
end;

var
  s, d: TInts;
begin
  Fill(s);
  SetLength(d, N);
  writeln(Blur(s, d));
  writeln(Diff(s, d));
end.
