{ A slice without its ']' (frontend.test: found by utils/selfhost-fuzz.py). }
program slicebracket;
var
  a: array[1..8] of integer;
begin
  inc(a[1..2);
end.
