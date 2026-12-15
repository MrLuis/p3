program sizeofs;
{ SizeOf in a static assert: sizes that are the same on every target }
type
  TPlain = record x: byte; y: longint; z: byte; end;
  TPacked = packed record x: byte; y: longint; z: byte; end;
const
  Size = SizeOf(TPacked);
static assert(SizeOf(TPlain) = 12, 'TPlain changed');
static assert(Size = 6);
static assert(SizeOf(longint) = 4);
var
  V: array[1..SizeOf(TPlain)] of byte;
static assert(SizeOf(V) = 12);
static assert(SizeOf(V[1]) = 1);

generic procedure Small<T>;
static assert(SizeOf(T) <= 4, 'T is too big');
begin
end;

begin
  specialize Small<longint>();
  specialize Small<byte>();
end.
