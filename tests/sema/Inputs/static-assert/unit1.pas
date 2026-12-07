unit unit1;
interface
const
  Size = 16;
static assert(Size = 16, 'fine');
static assert(Size > 100, 'the interface size is too small');
implementation
const
  Mask = Size - 1;
static assert(Mask = 0, 'the implementation mask');
end.
