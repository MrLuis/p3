program spansubrangeerrors;
type
  TLetter = 'a'..'z';
  TLetters = specialize TReadOnlySpan<TLetter>;
var
  S: AnsiString;
  Short: string[8];

procedure Take(X: TLetters);
begin
end;

procedure Run;
var
  R: TLetters;
  Letters: array[0..3] of TLetter;
begin
  { an array of the subrange itself is fine }
  R := Letters;
  Take(Letters);
  R := S;
  R := Short;
  R := 'AB1';
  Take(S);
  Take('AB1');
  SpanCopy(S, Letters)
end;

begin
end.
