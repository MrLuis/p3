program offsetof_errors;
type
  TRec = record a: byte; b: longint; end;
  TBit = bitpacked record a: 0..3; b: 0..3; end;
  TCls = class x: longint; end;
var v: TRec; n: longint;
static assert(OffsetOf(TRec, b) = 1, 'moved');
const
  A = OffsetOf(TBit, b);
  C = OffsetOf(TCls, x);
  D = OffsetOf(longint, x);
  E = OffsetOf(TRec, zz);
  F = OffsetOf(TRec, a + 1);
  G = OffsetOf(TRec);
  H = OffsetOf(TRec, a, b);
  I = OffsetOf(Nope, a);
  J = OffsetOf(TRec, v.a);
  K = OffsetOf(TRec, (b));
begin
  n := OffsetOf(TRec, zz);
  OffsetOf(TRec, a) := 1;
  OffsetOf(TRec, a);
end.
