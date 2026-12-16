program args;
[NoOwnerEffects('yes')]
procedure P; cdecl; external name 'p_x';
begin
  P;
end.
