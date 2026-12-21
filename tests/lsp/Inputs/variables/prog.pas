program prog;

function Area(w, h: longint): longint;
var
  scale: longint;
begin
  scale := 2;
  writeln(w * h + 1);
  Area := w * h * scale;
end;

procedure Show(n: longint);
var
  a, twice, b: longint;
begin
  a := n;
  b := a;
  twice := n + n;
  writeln(twice, a, b);
  var half := n div 2;
  writeln(half);
  writeln(half * 3);
  if n > 0 then
    writeln(n * 7);
  while n * 2 > 10 do
    n := n - 1;
end;

procedure Again(n: longint);
var
  k: longint;
begin
  k := n + 1;
  n := 0;
  writeln(k);
end;

begin
  writeln(Area(2, 3));
  Show(4);
  Again(1);
end.
