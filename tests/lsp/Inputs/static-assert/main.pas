program main;
const
  Size = 8;
static assert(Size = 8);
type
  TRec = record
    a: array[1..Size] of byte;
    static assert(SizeOf(TRec) = Size);
  end;
  TObj = class
    static assert(Size > 0);
  end;
begin
  static assert(Size < 9);
  static assert(OffsetOf(TRec, a) = 0);
end.
