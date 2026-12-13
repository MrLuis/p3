{ StringReplace with rfIgnoreCase: a needle found at every offset of the
  16-byte blocks of the text, at the start and the very end, with capitals
  and small letters mixed in either, and many random texts (the replaced
  text is compared by length and a hash). Output identical to Free Pascal
  3.2.2's (fpc -Mobjfpc -Sh-).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/rtl-replace-ignorecase.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/rtl-replace-ignorecase.expected
}
program rtlreplaceignorecase;
{$H+}{$Q-}{$R-}
uses sysutils;

var
  seed: QWord = 88172645463325252;
  hash: QWord = 14695981039346656037;

function Rnd(n: Integer): Integer;
begin
  seed := seed xor (seed shl 13);
  seed := seed xor (seed shr 7);
  seed := seed xor (seed shl 17);
  Result := Integer((seed shr 11) mod QWord(n));
end;

procedure Mix(const s: string);
var
  i: Integer;
begin
  for i := 1 to Length(s) do
    hash := (hash xor Ord(s[i])) * 1099511628211;
  hash := (hash xor 255) * 1099511628211;
end;

function Letters(n: Integer): string;
var
  i: Integer;
begin
  SetLength(Result, n);
  for i := 1 to n do
    Result[i] := Chr(97 + Rnd(4));
end;

function Mixed(const s: string): string;
var
  i: Integer;
begin
  Result := s;
  for i := 1 to Length(Result) do
    if Rnd(2) = 0 then
      Result[i] := UpCase(Result[i]);
end;

var
  i, k, n, count: Integer;
  text, needle, r: string;
begin
  { the needle at every offset of a text of 70 bytes }
  for n := 1 to 8 do
  begin
    needle := Mixed(Copy('qxzjkvwy', 1, n));
    count := 0;
    for i := 0 to 70 - n do
    begin
      text := Letters(70);
      for k := 1 to 70 do
        if Rnd(3) = 0 then text[k] := 'a';
      Move(needle[1], text[1 + i], n);
      r := StringReplace(text, LowerCase(needle), '#', [rfIgnoreCase]);
      if Pos('#', r) = 1 + i then count := count + 1;
      r := StringReplace(Mixed(text), UpperCase(needle), '<>', [rfReplaceAll, rfIgnoreCase]);
      Mix(r);
    end;
    Writeln(n, ' ', count);
  end;
  { random texts and needles over a small alphabet }
  for i := 1 to 20000 do
  begin
    text := Mixed(Letters(Rnd(120)));
    needle := Mixed(Letters(1 + Rnd(4)));
    r := StringReplace(text, needle, '[x]', [rfReplaceAll, rfIgnoreCase]);
    Mix(r);
    r := StringReplace(text, needle, '', [rfIgnoreCase]);
    Mix(r);
  end;
  Writeln('hash ', hash);
end.
