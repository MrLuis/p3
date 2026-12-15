{ OffsetOf(T, Field) is a constant: Sema's value is the field's offset at run
  time, in plain, packed, variant, packrecords, advanced and generic
  records. The expected offsets are a 64-bit target's.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/offsetof.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/offsetof.expected
}
program offsetof_fields;
{$modeswitch advancedrecords}
type
  TRec = record a: byte; b: longint; c: word; d: int64; p: pointer; e: byte; end;
  TPack = packed record a: byte; b: longint; c: word; end;
  TVar = record
    k: byte;
    case tag: boolean of
      true: (i: longint; j: word);
      false: (x: double);
  end;
{$packrecords 2}
  TTwo = record a: byte; b: longint; case byte of 0: (c: byte; d: int64); 1: (e: word) end;
{$packrecords default}
  TAdv = record
    a: byte;
    b: string;
    procedure M;
    static assert(SizeOf(pointer) >= 4);
  end;
  generic TBox<T> = record
    head: byte;
    item: T;
    static assert(OffsetOf(TBox, item) > 0);
  end;
const
  OffB = OffsetOf(TRec, b);
var
  v: TRec;
  buf: array[0..OffsetOf(TRec, d)] of byte;
static assert(OffsetOf(TPack, c) = 5, 'wire format');
static assert(OffsetOf(TRec, a) = 0);
static assert(OffsetOf(TRec, B) = 4);

procedure TAdv.M; begin end;

generic procedure G<T>;
type TW = record a: T; z: byte; end;
begin
  static assert(OffsetOf(TW, z) <= 4, 'T too big');
  writeln(OffsetOf(TW, z));
end;

procedure Nested;
var local: TVar;
  procedure Inner;
  begin
    writeln(OffsetOf(local, j), ' ', offsetof(TVar, x));
  end;
begin
  Inner;
end;

var
  bx: specialize TBox<int64>;
  i: int64;
begin
  writeln(OffB, ' ', High(buf), ' ', OffsetOf(v, c), ' ', OffsetOf(v, p), ' ', OffsetOf(TRec, e));
  writeln(OffsetOf(TVar, tag), ' ', OffsetOf(TVar, i), ' ', OffsetOf(TVar, x));
  writeln(OffsetOf(TTwo, b), ' ', OffsetOf(TTwo, c), ' ', OffsetOf(TTwo, d), ' ', OffsetOf(TTwo, e));
  writeln(OffsetOf(TAdv, b), ' ', OffsetOf(bx, item));
  i := OffsetOf(v, d) + 1;
  writeln(i, ' ', PointerAddress(@v.d) - PointerAddress(@v));
  specialize G<word>();
  Nested;
end.
