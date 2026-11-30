{ A loop LLVM vectorizes and neighbouring stores it joins (SLP), for
  optimize.test. }
{$R-}{$Q-}
program pipeline;

type
  TPair = record
    a, b: int64;
  end;

var
  v: array[0..999] of longint;
  i, n: longint;
  p: ^TPair;

function Sum(count: longint): longint;
var
  k, s: longint;
begin
  s := 0;
  for k := 0 to count - 1 do
    s := s + v[k];
  Sum := s;
end;

begin
  read(n);
  for i := 0 to 999 do
    v[i] := i * n;
  new(p);
  p^.a := 1;
  p^.b := 3;
  writeln(Sum(n), p^.a + p^.b);
  writeln(p^.a);
end.
