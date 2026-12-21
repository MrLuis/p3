program prog;

function Total(n: longint): longint;
var
  i, s: longint;

  function Twice(x: longint): longint;
  begin
    Twice := 2 * x;
  end;

begin
  s := 0;
  for i := 1 to n do
  begin
    if i > 10 then break;
    s := s + Twice(i);
    writeln(i);
  end;
  Total := s;
end;

procedure Early(n: longint);
begin
  if n < 0 then
    exit;
  writeln(n);
end;

var
  k: longint;
begin
  k := Total(3);
  writeln(k);
  writeln('done');
  Early(k);
end.
