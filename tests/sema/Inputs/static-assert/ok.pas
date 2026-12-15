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
{ a one-character message }
static assert(Count = 3, 'm');

{ lengths and comparisons of constant strings, ordered by bytes, a prefix
  first, as when the program runs }
const
  Name = 'abc';
  One = 'c';
  None = '';
  Mark = ';';
static assert(Count = 3, Mark);
static assert((Length(Name) = 3) and (Length(One) = 1) and (Length(None) = 0));
static assert(Length(Name + 'de') = 5);
static assert((Name = 'abc') and (Name <> 'abd') and (Name <> 'ab'));
static assert((Name < 'abd') and (Name < 'abcd') and (Name > 'ab'));
static assert((Name <= Name) and (Name >= Name) and (None < Name));
static assert((Name < One) and (One > Name) and (One <> Name) and (Name > 'a'));
static assert((None = '') and ('ab' < 'b'));
static assert('é' > 'z', 'bytes are unsigned');
type
  TBytes = array[1..Length(Name)] of byte;
static assert(High(TBytes) = 3);

{ in a generic routine: checked for each specialization }
generic procedure Small<T>;
const
  Limit = 256;
static assert(Ord(High(T)) < Limit, 'T is too big');
begin
end;

procedure P;
const
  K = 7;
static assert(K mod 2 = 1, 'K must be odd');
begin
  writeln(K);
end;

begin
  specialize Small<byte>();
  specialize Small<TColor>();
  P;
  writeln(Count);
end.
