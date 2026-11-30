{ Found by utils/selfhost-fuzz.py; frontend.test checks that both compilers
  say the same. A slice with a bound that does not check is itself an error,
  so inc says nothing about it; a bound that is not an integer. }
program sliceerrors;
var
  a: array[1..8] of integer;
  x: real;
begin
  inc(a[..unknown]);
  inc(a[unknown..]);
  inc(a[x..2]);
end.
