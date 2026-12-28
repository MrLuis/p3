program errors;
type
  [Verified]
  TRec = record x: longint; end;
  TShape = class
    [Verified]
    function Area: longint; virtual; abstract;
  end;

[Verified('yes')]
procedure Args; begin end;

[Verified]
procedure Outside; cdecl; external 'c' name 'abort';

[Verified]
procedure Later; forward;

procedure Later; begin end;

[Verified] [NoInline]
procedure Fine; begin end;

begin
  Args; Later; Fine;
end.
