{ Integers narrower than C's int through cdecl procedural values, both ways: an argument passed through one
  (it may hold a C routine) and the result of a Pascal callback are extended to 32 bits by their Pascal
  type, as the other side may rely on; the C side is Inputs/cdeclnarrow.c.
  REQUIRES: cc
  UNSUPPORTED: system-windows
  RUN: mkdir -p %t.d && %cc -O2 -c %S/Inputs/cdeclnarrow.c -o %t.d/cdeclnarrow.o && ar rcs %t.d/libcdeclnarrow.a %t.d/cdeclnarrow.o
  RUN: %p3 --mode=objfpc %s -L%t.d -o %t
  RUN: %t | diff - %S/cdecl-narrow.expected
  RUN: %p3 --mode=objfpc -O2 %s -L%t.d -o %t.fast
  RUN: %t.fast | diff - %S/cdecl-narrow.expected
}
program cdeclnarrow;
type
  TColor = (Red, Green, Blue);
  TPickSmall = function(W: longint; V: smallint): int64; cdecl;
  TPickWord = function(W: longint; V: word): int64; cdecl;
  TPickShort = function(W: longint; V: shortint): int64; cdecl;
  TPickByte = function(W: longint; V: byte): int64; cdecl;
  TPickChar = function(W: longint; V: char): int64; cdecl;
  TPickBool = function(W: longint; V: boolean): int64; cdecl;
  TPickColor = function(W: longint; V: TColor): int64; cdecl;
  TSmall = function(X: longint): smallint; cdecl;
  TWord = function(X: longint): word; cdecl;
  TShort = function(X: longint): shortint; cdecl;
  TByte = function(X: longint): byte; cdecl;

function CPickSmall(W: longint; V: smallint): int64; cdecl; external 'cdeclnarrow' name 'cn_pick';
function CPickWord(W: longint; V: word): int64; cdecl; external 'cdeclnarrow' name 'cn_pick';
function CPickShort(W: longint; V: shortint): int64; cdecl; external 'cdeclnarrow' name 'cn_pick';
function CPickByte(W: longint; V: byte): int64; cdecl; external 'cdeclnarrow' name 'cn_pick';
function CPickChar(W: longint; V: char): int64; cdecl; external 'cdeclnarrow' name 'cn_pick';
function CPickBool(W: longint; V: boolean): int64; cdecl; external 'cdeclnarrow' name 'cn_pick';
function CPickColor(W: longint; V: TColor): int64; cdecl; external 'cdeclnarrow' name 'cn_pick';
function CallSmall(F: TSmall; X: longint): int64; cdecl; external 'cdeclnarrow' name 'cn_small';
function CallWord(F: TWord; X: longint): int64; cdecl; external 'cdeclnarrow' name 'cn_word';
function CallShort(F: TShort; X: longint): int64; cdecl; external 'cdeclnarrow' name 'cn_short';
function CallByte(F: TByte; X: longint): int64; cdecl; external 'cdeclnarrow' name 'cn_byte';

{$R-}{$Q-}
function Small(X: longint): smallint; cdecl;
begin
  Small := smallint(X * 3);
end;

function Word_(X: longint): word; cdecl;
begin
  Word_ := word(X * 3);
end;

function Short(X: longint): shortint; cdecl;
begin
  Short := shortint(X * 3);
end;

function Byte_(X: longint): byte; cdecl;
begin
  Byte_ := byte(X * 3);
end;

function Mine(W: longint; V: smallint): int64; cdecl;
begin
  Mine := W * 1000000 + V;
end;

var
  PS: TPickSmall;
  PW: TPickWord;
  PH: TPickShort;
  PB: TPickByte;
  PC: TPickChar;
  PT: TPickBool;
  PE: TPickColor;
  S: TSmall;
  X: longint;
begin
  PS := @CPickSmall;
  PW := @CPickWord;
  PH := @CPickShort;
  PB := @CPickByte;
  PC := @CPickChar;
  PT := @CPickBool;
  PE := @CPickColor;
  { (bits above the narrow type's, left in the register if nobody extends) }
  X := (ParamCount + 2) * 65536 - 3;
  writeln(PS(1, smallint(X)), ' ', PW(1, word(X)), ' ', PH(1, shortint(X)), ' ', PB(1, byte(X)));
  writeln(PC(1, char(X)), ' ', PT(1, X > 0), ' ', PE(1, Blue));
  { a call's arguments may be calls: through a value, and not }
  S := @Small;
  writeln(PS(2, S(X)), ' ', PS(Small(1), Small(X)), ' ', PS(longint(PW(0, word(X))) - 65532, smallint(X)));
  PS := @Mine;
  writeln(PS(1, smallint(X)));
  writeln(CallSmall(@Small, 50001), ' ', CallWord(@Word_, 50001), ' ', CallShort(@Short, 50001), ' ',
          CallByte(@Byte_, 50001));
end.
