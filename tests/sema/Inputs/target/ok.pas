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

[Target('sve2', 'sme2')]
procedure D;
begin
end;

[Target('sme, sme-f64f64, sme-i16i64')]
procedure E;
begin
end;

begin
  A; B; C;
  if False then begin D; E; end;
end.
