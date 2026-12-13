{ CompareText and SameText: the sign of the result for 300,000 random pairs
  (lengths 0 to 79, capitals and small letters swapped here and there, one
  byte changed, a tail added), and the pairs that matter for the 16-byte
  blocks: a difference in case before, inside and after a block, at the
  last byte, and a prefix. Output identical to Free Pascal 3.2.2's
  (fpc -Mobjfpc -Sh-): CompareText orders by the capitals, so [ \ ] ^ _ and
  the backtick come after all the letters. Every pair of single bytes too.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/rtl-comparetext.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/rtl-comparetext.expected
}
program rtlcomparetext;
{$H+}{$Q-}{$R-}
uses sysutils;

var
  seed: QWord = 88172645463325252;

function Rnd(n: Integer): Integer;
begin
  seed := seed xor (seed shl 13);
  seed := seed xor (seed shr 7);
  seed := seed xor (seed shl 17);
  Result := Integer((seed shr 11) mod QWord(n));
end;

function Swap(const s: string; pct: Integer): string;
var
  i: Integer;
  c: char;
begin
  Result := s;
  for i := 1 to Length(Result) do
    if Rnd(100) < pct then
    begin
      c := Result[i];
      if (c >= 'a') and (c <= 'z') then
        Result[i] := Chr(Ord(c) - 32)
      else if (c >= 'A') and (c <= 'Z') then
        Result[i] := Chr(Ord(c) + 32);
    end;
end;

function Pick: char;
begin
  Result := Chr(32 + Rnd(95));
end;

function Sign(r: Integer): Integer;
begin
  if r > 0 then Result := 1 else if r < 0 then Result := -1 else Result := 0;
end;

procedure Show(const a, b: string);
begin
  Writeln(Length(a), ' ', Length(b), ' ', Sign(CompareText(a, b)), ' ',
          Sign(CompareText(b, a)), ' ', SameText(a, b));
end;

var
  i, j, k, n, h, r: Integer;
  a, b, base: string;
begin
  base := 'The Quick Brown Fox Jumps Over The Lazy Dog 0123456789 abcdefghijklmnopqrstuvwxyz';
  Show('', '');
  Show('a', 'A');
  Show('abc', 'abd');
  for n := 14 to 20 do
    Show(Swap(Copy(base, 1, n), 100), Copy(base, 1, n));
  Show(Swap(base, 100), base);
  Show(Swap(base, 100), base + 'x');
  Show(Swap(Copy(base, 1, 33), 100), Copy(base, 1, 32));
  for j := 1 to Length(base) do
  begin
    a := base;
    b := Swap(base, 100);
    b[j] := '#';
    Show(a, b);
    b[j] := '_';
    Show(a, b);
    Show(Swap(base, 30), Copy(base, 1, j));
  end;
  { every pair of single bytes: a hash of the signs of each row }
  for i := 0 to 255 do
  begin
    h := 0;
    for j := 0 to 255 do
      h := (h * 3 + Sign(CompareText(Chr(i), Chr(j))) + 1) and $FFFFFF;
    Writeln('row ', i, ' ', h);
  end;
  h := 0;
  for i := 1 to 300000 do
  begin
    n := Rnd(80);
    SetLength(a, n);
    for j := 1 to n do
      a[j] := Pick;
    b := Swap(a, Rnd(3) * 50);
    if (n > 0) and (Rnd(3) = 0) then
    begin
      k := 1 + Rnd(n);
      b[k] := Pick;
    end;
    if Rnd(10) = 0 then
      b := b + 'x';
    r := Sign(CompareText(a, b));
    if SameText(a, b) <> (r = 0) then
      Writeln('SameText differs at ', i);
    h := (h * 31 + r + 2) and $FFFFFF;
  end;
  Writeln('hash ', h);
end.
