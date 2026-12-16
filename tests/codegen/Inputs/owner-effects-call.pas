program ownereffectscall;
{$mode objfpc}{$H+}
type
  TItem = record s: string; end;
  PItems = ^TItem;
  TBox = class
    Items: PItems;
    function Plain(const a: string): longint;
    function Unknown(const a: string): longint;
  end;

{ the processor's word: it never frees or sets a string }
[NoOwnerEffects]
function cpu_word: QWord; cdecl; external name 'cpu_word_x';
procedure other_c; cdecl; external name 'other_c_x';

var Cache: QWord;

function Mask: QWord;
begin
  if Cache = 0 then
    Cache := cpu_word or (QWord(1) shl 63); { a call without (), a typecast }
  Mask := Cache;
end;

function Len(const a: string): longint;
begin
  Len := length(a) + longint(Mask and 1);
end;

function Other(const a: string): longint;
begin
  other_c;
  Other := length(a);
end;

function TBox.Plain(const a: string): longint;
begin
  Plain := Len(Items^.s) + length(a);
end;

function TBox.Unknown(const a: string): longint;
begin
  Unknown := Other(Items^.s) + length(a);
end;

var b: TBox;
begin
  b := TBox.Create;
  writeln(b.Plain('x'), b.Unknown('y'));
end.
