program errors;
type
  [AlwaysInline]
  TRec = record x: longint; end;

[AlwaysInline(1)]
procedure Args; begin end;

[AlwaysInline]
procedure Outside; cdecl; external 'c' name 'abort';

[NoInline] [AlwaysInline]
procedure Both; begin end;

[AlwaysInline] [Target('avx2')]
procedure Wide; begin end;

[Target('avx2')]
procedure Later; forward;

[AlwaysInline]
procedure Later; begin end;

[AlwaysInline]
procedure Fine; inline; begin end;

begin
  Args; Both; Wide; Later; Fine;
end.
