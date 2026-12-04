program nonliteral;
const
  Feature = 'avx2';
[Target(Feature)]
procedure A;
begin
end;
[Target]
procedure B;
begin
end;
begin
  A; B;
end.
