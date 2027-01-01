{ One C name declared by several external routines, with other parameters or results (as objc_msgSend,
  ioctl and fcntl need): each call passes its arguments as its own declaration says, whatever the others
  say and whichever comes first; the C side is Inputs/signatures.c.
  REQUIRES: cc
  UNSUPPORTED: system-windows
  RUN: mkdir -p %t.d && %cc -O2 -c %S/Inputs/signatures.c -o %t.d/signatures.o && ar rcs %t.d/libsignatures.a %t.d/signatures.o
  RUN: %p3 --mode=objfpc -I %S/Inputs %s -L%t.d -o %t
  RUN: %t | diff - %S/external-signatures.expected
  RUN: %p3 --mode=objfpc -O2 -I %S/Inputs %s -L%t.d -o %t.fast
  RUN: %t.fast | diff - %S/external-signatures.expected
}
program externalsignatures;
uses signaturesunit;
type
  TBig = record
    a, b, c: int64;
  end;

{ the same registers, another sign }
function PickWord(W: longint; V: word): int64; cdecl; external 'signatures' name 'sig_pick';
function PickSmall(W: longint; V: smallint): int64; cdecl; external 'signatures' name 'sig_pick';
function PickByte(W: longint; V: byte): int64; cdecl; external 'signatures' name 'sig_pick';
function PickShort(W: longint; V: shortint): int64; cdecl; external 'signatures' name 'sig_pick';
function PickBool(W: longint; V: boolean): int64; cdecl; external 'signatures' name 'sig_pick';
function PickLong(W, V: longint): int64; cdecl; external 'signatures' name 'sig_pick';

{ a pointer, and a record returned in memory: both one pointer }
procedure Note(P: Pointer); cdecl; external 'signatures' name 'sig_note';
function NoteBig: TBig; cdecl; external 'signatures' name 'sig_note';
function Seen: int64; cdecl; external 'signatures' name 'sig_seen';
procedure BigP(P: Pointer); cdecl; external 'signatures' name 'sig_big';
function Big: TBig; cdecl; external 'signatures' name 'sig_big';

{ without and with variadic arguments; more parameters, some narrow }
function SumNone(N: longint): int64; cdecl; external 'signatures' name 'sig_sum';
function Sum(N: longint): int64; cdecl; varargs; external 'signatures' name 'sig_sum';
function SeenMore(P: Pointer; B: boolean; S: shortint): int64; cdecl; external 'signatures' name 'sig_seen';

var
  s: smallint;
  w: word;
  b: byte;
  h: shortint;
  t: boolean;
  v: int64;
  r: TBig;
begin
  s := -3;
  w := 65533;
  b := 253;
  h := -3;
  t := true;
  writeln(PickWord(1, w), ' ', PickSmall(1, s), ' ', PickByte(1, b), ' ', PickShort(1, h), ' ',
          PickBool(1, t), ' ', PickLong(1, -3));
  writeln(UnitPick(2, h), ' ', ViaUnit(h));
  v := 77;
  Note(@v);
  writeln(Seen, ' ', SeenMore(nil, t, h));
  r := Big;
  writeln(r.a, ' ', r.b, ' ', r.c);
  writeln(SumNone(0), ' ', Sum(3, int64(1), int64(2), int64(3)));
end.
