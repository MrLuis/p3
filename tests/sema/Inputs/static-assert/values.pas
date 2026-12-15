program values;
{ the values of a failed comparison, in a note }
type
  TColor = (Red, Green, Blue);
  TRec = record a, b, c: longint; end;
const
  N = 24;
  Name = 'it''s';
static assert(SizeOf(TRec) = 16, 'TRec grew');
static assert((N < 3));
static assert(Red >= Blue);
static assert(Succ(Red) <> Green);
static assert('a' = 'b');
static assert(#10 > 'z');
static assert(true = false);
static assert(Name = 'its');
static assert('' <> '');
static assert(Name + #9#9 = 'x'#13'y');
static assert(1.5 = 2);
static assert(0.1 + 0.2 = 0.3);
static assert(1e308 * 10 < 0);
static assert(-(1e308 * 10) > 0);
static assert(High(qword) < 1);
static assert(-5 > 5);
static assert(widechar(1000) = 'a');
static assert(widechar(65) = 'B');
static assert(#200 = 'a');
static assert(high(int64) = low(int64));
{ no note: not a comparison }
static assert((N > 0) and (N < 3));
static assert(not (N = 24));
static assert(false);
generic procedure G<T>;
begin
  static assert(SizeOf(T) <= 4, 'G of a big T');
end;
type
  generic TBox<T> = class
    static assert(SizeOf(T) = 1, 'box');
  end;
var x: specialize TBox<int64>;
begin
  specialize G<int64>();
end.
