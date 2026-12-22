program spanvartemp;
{$H+}
type
  TText = specialize TReadOnlySpan<Char>;

procedure Fill(var s: TText; const t: string);
begin
  s := t[1..2];
end;

procedure Both(const t: string; var s: TText; const u: string);
begin
  s := u[1..1];
end;

function Make: string;
begin
  Make := 'x' + 'y';
end;

procedure Use;
var
  s: TText;
  n: string;
begin
  n := 'abc';
  Fill(s, n + 'd');
  Fill(s, Make);
  Fill(s, Make());
  Both(n, s, Make);
  Fill(s, n);
  Fill(s, 'literal');
  WriteLn(s[0]);
end;

begin
  Use;
end.
