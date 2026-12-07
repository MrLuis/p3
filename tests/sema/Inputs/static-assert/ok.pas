program ok;
{ static assert: checked while compiling; a true one costs nothing }
type
  TColor = (Red, Green, Blue);
const
  Count = Ord(High(TColor)) + 1;
static assert(Count = 3, 'TColor changed');
static assert(High(byte) = 255);
static assert(Ord('A') = 65);
static assert((Count > 2) and not (Count > 10), 'a boolean expression');

procedure P;
const
  K = 7;
static assert(K mod 2 = 1, 'K must be odd');
begin
  writeln(K);
end;

begin
  P;
  writeln(Count);
end.
