program ok;
{ the forms of the attribute: one feature, several, a list in one string }
[Target('avx2')]
procedure A;
begin
end;

[Target('avx2', 'fma')]
procedure B;
begin
end;

[Target('avx2, FMA')]
procedure C;
begin
end;

begin
  A; B; C;
end.
