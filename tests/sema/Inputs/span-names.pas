program spannames;
type
  TSpan = integer;
  TNested = specialize TSpan<specialize TSpan<char>>;
  TFiles = specialize TReadOnlySpan<text>;
  TTwo = specialize TSpan<integer, char>;
  TInts = specialize TSpan<integer>;
var
  G: TInts;
const
  K: TInts = nil;

function TReadOnlySpan(const S: specialize TReadOnlySpan<char>): integer;
var
  T: specialize TReadOnlySpan<char>;
begin
  T := S;
  Result := Length(T);
end;

procedure P;
const
  L: TInts = nil;
var
  X: TSpan;
begin
  X := TReadOnlySpan('abc');
  X := Missing;
end;

begin
end.
