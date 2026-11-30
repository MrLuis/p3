{ Found by utils/selfhost-fuzz.py; frontend.test checks that both compilers
  name the type the same: the lower bound is unsigned. }
program qwordbound;
var
  a: array[18446744073709551615..3] of integer;
  i: integer;
begin
  i := a;
end.
