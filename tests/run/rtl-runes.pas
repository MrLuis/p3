{ Runes (unit runes, objfpc): a string's bytes are UTF-8, so Length counts
  bytes; S.Runes and S.CodePoints iterate whole characters without
  allocating, S.RuneCount counts them, S.IsValidUtf8 checks the bytes, and
  S.SliceRunes cuts at character boundaries. A byte that is not valid UTF-8
  is a rune of one byte, U+FFFD.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/rtl-runes.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/rtl-runes.expected
  RUN: %p3 --mode=objfpc -fseparate-units %s -o %t.sep
  RUN: %t.sep | diff - %S/rtl-runes.expected
}
{$H+}
program runestest;

uses sysutils, runes;

procedure Show(const Title, S: string);
var
  R: TRuneInfo;
  Line: string;
begin
  Line := '';
  for R in S.Runes do
    Line := Line + ' ' + IntToStr(R.Offset) + ':' + IntToStr(R.ByteLen) + ':' +
            IntToStr(R.CodePoint);
  WriteLn(Title, ' bytes=', Length(S), ' runes=', S.RuneCount, ' valid=',
          S.IsValidUtf8, Line);
end;

var
  S, Joined: string;
  C: TRune;
  Sum, I: longint;
begin
  Show('empty', '');
  Show('ascii', 'abc');
  Show('mixed', 'h' + #$C3#$A9 + #$E2#$9C#$93 + #$F0#$9F#$98#$80 + 'x');
  Show('bad1', 'a' + #$C3);                 // truncated at the end
  Show('bad2', #$C0#$80);                   // overlong
  Show('bad3', #$ED#$A0#$80);               // a surrogate
  Show('bad4', #$F4#$90#$80#$80);           // above U+10FFFF
  Show('bad5', #$80 + 'z');                 // a stray continuation byte
  Show('fffd', #$EF#$BF#$BD);               // a real U+FFFD is valid

  S := 'h' + #$C3#$A9 + #$E2#$9C#$93 + #$F0#$9F#$98#$80 + 'x';
  Sum := 0;
  for C in S.CodePoints do
    Sum := Sum + C;
  WriteLn('sum ', Sum);

  // slicing never cuts a character
  WriteLn('[', S.SliceRunes(0, 2), '][', S.SliceRunes(1, 2), '][',
          S.SliceRunes(3), '][', S.SliceRunes(4, 99), '][', S.SliceRunes(5), '][',
          S.SliceRunes(0, 0), '][', S.SliceRunes(2, -1), '][',
          S.SliceRunes(-3, 2), ']');
  WriteLn(Length(S.SliceRunes(1, 3)));

  // building from runes
  Joined := '';
  for I := 0 to 4 do
    Joined := Joined + RuneToString(Ord(S.SliceRunes(I, 1)[1]) mod 256);
  WriteLn(Length(Joined) > 0);
  WriteLn(RuneToString($E9) = #$C3#$A9, ' ', RuneToString($1F600) = #$F0#$9F#$98#$80,
          ' ', RuneToString($D800) = #$EF#$BF#$BD);
end.
