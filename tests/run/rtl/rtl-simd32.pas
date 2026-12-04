{ The 32-byte AVX2 passes (rtl/simdscan.pas) against byte-by-byte
  references, on texts long enough for them (128 bytes and more) with the
  interesting bytes at every offset of the blocks: PosEx, StringReplace and
  Pos, CompareStr, CompareText, UpperCase, LowerCase. Each battery runs with
  the processor's AVX2 (where it has it: the passes run) and again with
  AVX2 turned off (CpuDisable: the 16-byte code), so both are checked on
  every machine, and a pass that disagrees with the reference shows as
  wrong in only one of them. objfpc, -O0 and -O2.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | FileCheck %s
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | FileCheck %s
  CHECK: search: 0 wrong
  CHECK: compare: 0 wrong
  CHECK: case: 0 wrong
  CHECK: search, avx2 off: 0 wrong
  CHECK: compare, avx2 off: 0 wrong
  CHECK: case, avx2 off: 0 wrong
}
program rtlsimd32;
{$H+}
uses sysutils, strutils, cpu;

var
  Seed: QWord;

function Next(N: longint): longint;
begin
  {$Q-}{$R-}
  Seed := Seed * 6364136223846793005 + 1442695040888963407;
  Next := longint((Seed shr 33) mod QWord(N));
  {$Q+}{$R+}
end;

{ a text of n bytes from a small alphabet (so that needles match) }
function RandomText(n: longint; const alphabet: string): string;
var
  r: string;
  i: longint;
begin
  r := '';
  for i := 1 to n do
    r := r + alphabet[1 + Next(length(alphabet))];
  RandomText := r;
end;

function RefPos(const sub, s: string; start: longint): longint;
var
  i, j: longint;
  ok: boolean;
begin
  RefPos := 0;
  for i := start to length(s) - length(sub) + 1 do
  begin
    ok := true;
    for j := 1 to length(sub) do
      if s[i + j - 1] <> sub[j] then
        ok := false;
    if ok then
    begin
      RefPos := i;
      exit;
    end;
  end;
end;

function RefReplace(const s, sub, into: string): string;
var
  r: string;
  i, p: longint;
begin
  r := '';
  i := 1;
  p := RefPos(sub, s, i);
  while p > 0 do
  begin
    r := r + copy(s, i, p - i) + into;
    i := p + length(sub);
    p := RefPos(sub, s, i);
  end;
  RefReplace := r + copy(s, i, length(s));
end;

function Sign(x: longint): longint;
begin
  if x < 0 then Sign := -1 else if x > 0 then Sign := 1 else Sign := 0;
end;

function RefCompare(const a, b: string; ignoreCase: boolean): longint;
var
  i, n: longint;
  ca, cb: char;
begin
  n := length(a);
  if length(b) < n then
    n := length(b);
  for i := 1 to n do
  begin
    ca := a[i];
    cb := b[i];
    if ignoreCase then
    begin
      if (ca >= 'A') and (ca <= 'Z') then ca := chr(ord(ca) + 32);
      if (cb >= 'A') and (cb <= 'Z') then cb := chr(ord(cb) + 32);
    end;
    if ca <> cb then
    begin
      RefCompare := ord(ca) - ord(cb);
      exit;
    end;
  end;
  RefCompare := length(a) - length(b);
end;

function RefCase(const s: string; upper: boolean): string;
var
  r: string;
  i: longint;
begin
  r := s;
  for i := 1 to length(r) do
    if upper and (r[i] >= 'a') and (r[i] <= 'z') then
      r[i] := chr(ord(r[i]) - 32)
    else if not upper and (r[i] >= 'A') and (r[i] <= 'Z') then
      r[i] := chr(ord(r[i]) + 32);
  RefCase := r;
end;


{ the three batteries, with the checks' names in tag }
procedure Battery(const tag: string);
var
  i, n, k, start, bad: longint;
  s, sub, t, u: string;
begin
  Seed := 77;
  bad := 0;
  for i := 1 to 3000 do
  begin
    n := 100 + Next(340);
    s := RandomText(n, 'abcab' + chr(200));
    sub := RandomText(1 + Next(40), 'abc');
    if Next(2) = 0 then
    begin
      { the needle planted somewhere, so that matches fall at every offset }
      k := 1 + Next(n);
      s := copy(s, 1, k - 1) + sub + copy(s, k + length(sub), n);
    end;
    start := 1 + Next(n + 1);
    if PosEx(sub, s, start) <> RefPos(sub, s, start) then
      bad := bad + 1;
    if Pos(sub, s) <> RefPos(sub, s, 1) then
      bad := bad + 1;
    if i mod 4 = 0 then
      if StringReplace(s, sub, '#', [rfReplaceAll]) <> RefReplace(s, sub, '#') then
        bad := bad + 1;
  end;
  writeln('search', tag, ': ', bad, ' wrong');

  bad := 0;
  for i := 1 to 4000 do
  begin
    n := 100 + Next(300);
    s := RandomText(n, 'aAbBz');
    t := copy(s, 1, n);
    if Next(4) > 0 then
    begin
      { one byte changed, at any offset: before, in and after the blocks }
      k := 1 + Next(n);
      t[k] := RandomText(1, 'aAbBz09')[1];
    end;
    case Next(5) of
      0: t := t + 'x';
      1: t := copy(t, 1, n - 1 - Next(40));
    end;
    if Sign(CompareStr(s, t)) <> Sign(RefCompare(s, t, false)) then
      bad := bad + 1;
    if Sign(CompareText(s, t)) <> Sign(RefCompare(s, t, true)) then
      bad := bad + 1;
    if SameText(s, t) <> (RefCompare(s, t, true) = 0) then
      bad := bad + 1;
  end;
  writeln('compare', tag, ': ', bad, ' wrong');

  bad := 0;
  for i := 1 to 4000 do
  begin
    n := 100 + Next(400);
    if Next(2) = 0 then
      s := RandomText(n, 'aZ09 _@[`{' + chr(225))
    else
    begin
      { nothing to change, but for one letter planted anywhere }
      s := RandomText(n, '09 _@[`{' + chr(225));
      if Next(4) > 0 then
      begin
        k := 1 + Next(n);
        s[k] := RandomText(1, 'aZ')[1];
      end;
    end;
    t := copy(s, 1, n); { (its own copy: s must stay as it is) }
    u := UpperCase(s);
    if u <> RefCase(t, true) then
      bad := bad + 1;
    if LowerCase(s) <> RefCase(t, false) then
      bad := bad + 1;
    if LowerCase(u) <> RefCase(t, false) then
      bad := bad + 1;
    if s <> t then
      bad := bad + 1;
  end;
  writeln('case', tag, ': ', bad, ' wrong');
end;

begin
  Battery('');
  CpuDisable(cfAVX2);
  Battery(', avx2 off');
  CpuReset;
  if ParamCount > 0 then
    if CpuHas(cfAVX2) then
      writeln('avx2 passes: used')
    else
      writeln('avx2 passes: not on this processor');
end.
