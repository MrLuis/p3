program usetexts;
{$H+}
uses texts;
var
  A: AnsiString;
  U: TText;
  L: TTexts;
  P: PText;
begin
  A := 'a';
  U := Both(A, 'b');
  Grow(U);
  Kind(U);
  Kind(A);
  Kind(Nothing);
  Kind(Copy(Nothing, 1, 1) + U);
  SetLength(L, 1);
  L[0] := U;
  P := @U;
  Grow(P^, '*');
  WriteLn(L[0], ' ', U);
end.
