{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's StrUtils: Free Pascal's names and results, on ansistrings. Written
  in the Turbo dialect so that every mode with units can use it. PosEx from
  the start of the string (two parameters) needs --mode=objfpc (overloading). }
unit strutils;

{$H+}

interface

{ (for the 32-byte AVX2 passes inside; see sysutils) }
uses cpu, simdscan;

function ReverseString(const s: string): string;
function LeftStr(const s: string; count: longint): string;
function RightStr(const s: string; count: longint): string;
function MidStr(const s: string; start, count: longint): string;
function DupeString(const s: string; count: longint): string;
function PadLeft(const s: string; n: longint): string;
function PadRight(const s: string; n: longint): string;
function AddChar(c: char; const s: string; n: longint): string;
function AddCharR(c: char; const s: string; n: longint): string;
function StartsStr(const sub, s: string): boolean;
function EndsStr(const sub, s: string): boolean;
function StartsText(const sub, s: string): boolean;
function EndsText(const sub, s: string): boolean;
function ContainsStr(const s, sub: string): boolean;
function ContainsText(const s, sub: string): boolean;
function AnsiStartsStr(const sub, s: string): boolean;
function AnsiEndsStr(const sub, s: string): boolean;
function AnsiContainsStr(const s, sub: string): boolean;
function PosEx(const sub, s: string; offset: longint): longint;
function ReplaceStr(const s, from, into: string): string;
function ReplaceText(const s, from, into: string): string;
function StuffString(const s: string; start, count: longint; const sub: string): string;
function Copy2Symb(const s: string; symb: char): string;
function Hex2Dec(const s: string): longint;
function Dec2Numb(n: int64; len, base: byte): string;
function IntToBin(value: int64; digits: longint): string;
function IndexStr(const text: string; const values: array of string): longint;
function IndexText(const text: string; const values: array of string): longint;
function MatchStr(const text: string; const values: array of string): boolean;
function MatchText(const text: string; const values: array of string): boolean;
function AnsiIndexStr(const text: string; const values: array of string): longint;
function AnsiIndexText(const text: string; const values: array of string): longint;
function AnsiMatchStr(const text: string; const values: array of string): boolean;
function AnsiMatchText(const text: string; const values: array of string): boolean;
{$IFDEF P3_OBJFPC}
function PosEx(const sub, s: string): longint;
{$ENDIF}

implementation

uses sysutils;

type
  { 16 bytes of a string at once (SIMD: SSE2, NEON; and 32 first with AVX2,
    simdscan) }
  TScan16 = vector[16] of byte;

{ Makes the result once and writes it through a pointer, reading s from
  its end (docs/strutils-review.md ST-7). }
{$push}{$R-}{$Q-}
function ReverseString(const s: string): string;
var
  i, n: longint;
  stack: array[0..255] of char;
  dyn: array of char;
begin
  n := length(s);
  if n = 0 then
  begin
    ReverseString := '';
    exit;
  end;
  if n <= 256 then
  begin
    for i := 0 to n - 1 do
      stack[i] := s[n - i];
    ReverseString := SpanToString(stack[0..n - 1]);
    exit;
  end;
  SetLength(dyn, n);
  for i := 0 to n - 1 do
    dyn[i] := s[n - i];
  ReverseString := SpanToString(dyn);
end;
{$pop}

function LeftStr(const s: string; count: longint): string;
  ensures (count <= 0) implies (Result = '');
  ensures (count >= Length(s)) implies (Length(Result) = Length(s));
  ensures ((count >= 0) and (count <= Length(s))) implies (Length(Result) = count);
  ensures forall i in 1..Length(Result): Result[i] = s[i];
  modifies nothing;
begin
  if count <= 0 then
    LeftStr := ''
  else
    LeftStr := copy(s, 1, count);
end;

function RightStr(const s: string; count: longint): string;
  ensures (count <= 0) implies (Result = '');
  ensures (count >= Length(s)) implies (Length(Result) = Length(s));
  ensures ((count >= 0) and (count <= Length(s))) implies (Length(Result) = count);
  ensures forall i in 1..Length(Result): Result[i] = s[Length(s) - Length(Result) + i];
  modifies nothing;
begin
  if count <= 0 then
    RightStr := ''
  else if count >= length(s) then
    RightStr := s
  else
    RightStr := copy(s, length(s) - count + 1, count);
end;

function MidStr(const s: string; start, count: longint): string;
  ensures (Length(Result) <= Length(s)) and ((count >= 0) implies (Length(Result) <= count));
  ensures ((start >= 1) and (start <= Length(s)) and (count >= 0) and
    (count <= Length(s) - start + 1)) implies (Length(Result) = count);
  ensures (start >= 1) implies
    (forall i in 1..Length(Result): Result[i] = s[start + i - 1]);
  modifies nothing;
begin
  if (count <= 0) or (start > length(s)) then
    MidStr := ''
  else if start < 1 then
    MidStr := copy(s, 1, count)
  else
    MidStr := copy(s, start, count);
end;

{ Makes the result once at its full length, moves s into the start, then
  doubles the filled part each step: log2(count) moves
  (docs/strutils-review.md ST-4). }
{$push}{$R-}{$Q-}
function DupeString(const s: string; count: longint): string;
var
  n, total, done, k: longint;
  stack: array[0..255] of char;
  buf: array of char;
begin
  n := length(s);
  if (count <= 0) or (n = 0) then
  begin
    DupeString := '';
    exit;
  end;
  if count = 1 then
  begin
    DupeString := s;
    exit;
  end;
  { (a result past maxint is an overflow, not a short buffer) }
  {$push}{$Q+}
  total := n * count;
  {$pop}
  if total <= 256 then
  begin
    if n = 1 then
      SpanFill(stack[0..total - 1], s[1])
    else
    begin
      SpanCopy(s, stack[0..n - 1]);
      done := n;
      while done < total do
      begin
        k := done;
        if k > total - done then
          k := total - done;
        SpanCopy(stack[0..k - 1], stack[done..done + k - 1]);
        done := done + k;
      end;
    end;
    DupeString := SpanToString(stack[0..total - 1]);
    exit;
  end;
  SetLength(buf, total);
  if n = 1 then
    SpanFill(buf, s[1])
  else
  begin
    SpanCopy(s, buf[0..n - 1]);
    done := n;
    while done < total do
    begin
      k := done;
      if k > total - done then
        k := total - done;
      SpanCopy(buf[0..k - 1], buf[done..done + k - 1]);
      done := done + k;
    end;
  end;
  DupeString := SpanToString(buf);
end;

{ AddChar and AddCharR make the result once at its full length, fill the
  pad and move s into place; s itself when there is nothing to add
  (docs/strutils-review.md ST-2). }
function AddChar(c: char; const s: string; n: longint): string;
var
  k, sl: longint;
  stack: array[0..255] of char;
  buf: array of char;
begin
  sl := length(s);
  if n <= sl then
  begin
    AddChar := s;
    exit;
  end;
  k := n - sl;
  if n <= 256 then
  begin
    SpanFill(stack[0..k - 1], c);
    if sl > 0 then
      SpanCopy(s, stack[k..n - 1]);
    AddChar := SpanToString(stack[0..n - 1]);
    exit;
  end;
  SetLength(buf, n);
  SpanFill(buf[0..k - 1], c);
  if sl > 0 then
    SpanCopy(s, buf[k..n - 1]);
  AddChar := SpanToString(buf);
end;

function AddCharR(c: char; const s: string; n: longint): string;
var
  k, sl: longint;
  stack: array[0..255] of char;
  buf: array of char;
begin
  sl := length(s);
  if n <= sl then
  begin
    AddCharR := s;
    exit;
  end;
  k := n - sl;
  if n <= 256 then
  begin
    if sl > 0 then
      SpanCopy(s, stack[0..sl - 1]);
    SpanFill(stack[sl..n - 1], c);
    AddCharR := SpanToString(stack[0..n - 1]);
    exit;
  end;
  SetLength(buf, n);
  if sl > 0 then
    SpanCopy(s, buf[0..sl - 1]);
  SpanFill(buf[sl..n - 1], c);
  AddCharR := SpanToString(buf);
end;
{$pop}

function PadLeft(const s: string; n: longint): string;
begin
  PadLeft := AddChar(' ', s, n);
end;

function PadRight(const s: string; n: longint): string;
begin
  PadRight := AddCharR(' ', s, n);
end;

function strAt(const sub, s: string; at: longint): boolean;
var
  i, n: longint;
begin
  n := length(sub);
  i := 0;
  while i <= n - 16 do
  begin
    if VectorMask(VectorLoad(TScan16, sub, 1 + i) <>
                  VectorLoad(TScan16, s, at + i)) <> 0 then
      exit(false);
    i := i + 16;
  end;
  while (i < n) and (sub[1 + i] = s[at + i]) do
    i := i + 1;
  strAt := i = n;
end;

{ strAt without case (ASCII): a pair is lowercased only where it differs,
  as in CompareText; no string is made (docs/strutils-review.md ST-5). }
function textAt(const sub, s: string; at: longint): boolean;
  requires (at >= 1) and (Length(sub) <= Length(s) - at + 1);
var
  i, n: longint;
  ca, cb: char;
begin
  textAt := false;
  n := length(sub);
  for i := 0 to n - 1 do
  begin
    ca := sub[1 + i];
    cb := s[at + i];
    if ca <> cb then
    begin
      if (ca >= 'A') and (ca <= 'Z') then
        ca := chr(ord(ca) + 32);
      if (cb >= 'A') and (cb <= 'Z') then
        cb := chr(ord(cb) + 32);
      if ca <> cb then
        exit;
    end;
  end;
  textAt := true;
end;

function StartsStr(const sub, s: string): boolean;
begin
  StartsStr := (length(sub) <= length(s)) and strAt(sub, s, 1);
end;

function EndsStr(const sub, s: string): boolean;
begin
  { (without sub = '' the + 1 cannot pass maxint) }
  EndsStr := (sub = '') or ((length(sub) <= length(s)) and
    strAt(sub, s, length(s) - length(sub) + 1));
end;

function StartsText(const sub, s: string): boolean;
begin
  StartsText := (length(sub) <= length(s)) and textAt(sub, s, 1);
end;

function EndsText(const sub, s: string): boolean;
begin
  EndsText := (sub = '') or ((length(sub) <= length(s)) and
    textAt(sub, s, length(s) - length(sub) + 1));
end;

function ContainsStr(const s, sub: string): boolean;
begin
  ContainsStr := (sub <> '') and (pos(sub, s) > 0);
end;

{ Scans s in place for the first character of sub in either case, then
  compares the rest from the second character, lower-folding a pair only
  where it differs, through two PChars made once: no string and no helper
  call at a candidate, whose first character has already matched
  (docs/strutils-review.md ST-10, ST-13). }
function ContainsText(const s, sub: string): boolean;
var
  i, j, last, n: longint;
  lo, up, ca, cb, sc: char;
  ok: boolean;
begin
  ContainsText := false;
  n := length(sub);
  if n = 0 then
    exit;
  last := length(s) - n + 1;
  if last < 1 then
    exit;
  lo := sub[1];
  if (lo >= 'A') and (lo <= 'Z') then
    lo := chr(ord(lo) + 32);
  up := lo;
  if (lo >= 'a') and (lo <= 'z') then
    up := chr(ord(lo) - 32);
  for i := 1 to last do
  begin
    sc := s[i];
    if (sc = lo) or (sc = up) then
    begin
      ok := true;
      for j := 1 to n - 1 do
      begin
        ca := sub[1 + j];
        cb := s[i + j];
        if ca <> cb then
        begin
          if (ca >= 'A') and (ca <= 'Z') then
            ca := chr(ord(ca) + 32);
          if (cb >= 'A') and (cb <= 'Z') then
            cb := chr(ord(cb) + 32);
          if ca <> cb then
          begin
            ok := false;
            break;
          end;
        end;
      end;
      if ok then
      begin
        ContainsText := true;
        exit;
      end;
    end;
  end;
end;

function AnsiStartsStr(const sub, s: string): boolean;
begin
  AnsiStartsStr := StartsStr(sub, s);
end;

function AnsiEndsStr(const sub, s: string): boolean;
begin
  AnsiEndsStr := EndsStr(sub, s);
end;

function AnsiContainsStr(const s, sub: string): boolean;
begin
  AnsiContainsStr := ContainsStr(s, sub);
end;

{ The position of the first sub in s at or after start; 0 if none (sub is
  not empty). The same search as sysutils' own posFrom, kept in step at
  both ends (ST-1, ST-14): strutils uses sysutils, and no helper is
  exported from it than Free Pascal's names. In place through two PChars,
  as posFrom is (SU-8, of sysutils-review.md). }
{$push}{$R-}{$Q-}
{ The starts from i to last, 16 at a time (first and last bytes) and then one
  by one; m is sub's length. }
{$inline on}
function findScan(const sub, s: string; m, i, last: longint): longint; inline;
var
  j, k: longint;
  mask: QWord;
  first, final: byte;
  fc: char;
begin
  findScan := 0;
  fc := sub[1];
  first := ord(fc);
  final := ord(sub[m]);
  { 16 starts at a time: those whose first and last bytes are sub's }
  while i <= last - 15 do
  begin
    mask := VectorMask((VectorLoad(TScan16, s, i) = first) and
                       (VectorLoad(TScan16, s, i + m - 1) = final));
    while mask <> 0 do
    begin
      k := i + CountTrailingZeros(mask);
      j := 1;
      while (j < m - 1) and (s[k + j] = sub[1 + j]) do
        j := j + 1;
      if j >= m - 1 then
      begin
        findScan := k;
        exit;
      end;
      mask := mask and (mask - 1);
    end;
    { (last can be maxint) }
    if last - i < 16 then
      exit;
    i := i + 16;
  end;
  { the last starts one by one }
  for i := i to last do
    if s[i] = fc then
    begin
      j := 1;
      while (j < m) and (s[i + j] = sub[1 + j]) do
        j := j + 1;
      if j = m then
      begin
        findScan := i;
        exit;
      end;
    end;
end;

{ From 128 starts on: the 32-byte passes where the processor has AVX2, then
  findScan. }
[NoInline]
function findAvx2Start(const sub, s: string; m, i, last: longint): longint;
var
  k: longint;
begin
  i := FindWide(sub, s, m, i, last, k);
  if k > 0 then
    findAvx2Start := k
  else
    findAvx2Start := findScan(sub, s, m, i, last);
end;

function findFrom(const sub, s: string; start: longint): longint;
var
  m, last: longint;
begin
  findFrom := 0;
  m := length(sub);
  if m = 0 then
    exit;
  last := length(s) - m + 1;
  { nowhere to start (and what follows can take from last without wrapping) }
  if start > last then
    exit;
  if last - start >= MinLength - 1 then
    findFrom := findAvx2Start(sub, s, m, start, last)
  else
    findFrom := findScan(sub, s, m, start, last);
end;
{$pop}

{ Searches s in place from offset: no copy of the rest of the string, so a
  scan that goes on from each match is linear (docs/strutils-review.md
  ST-1). }
function PosEx(const sub, s: string; offset: longint): longint;
begin
  PosEx := 0;
  if (offset < 1) or (offset > length(s)) or (sub = '') then
    exit;
  PosEx := findFrom(sub, s, offset);
end;

{$IFDEF P3_OBJFPC}
function PosEx(const sub, s: string): longint;
begin
  PosEx := PosEx(sub, s, 1);
end;
{$ENDIF}

function ReplaceStr(const s, from, into: string): string;
begin
  ReplaceStr := StringReplace(s, from, into, [rfReplaceAll]);
end;

function ReplaceText(const s, from, into: string): string;
begin
  ReplaceText := StringReplace(s, from, into, [rfReplaceAll, rfIgnoreCase]);
end;

{ copy(s, 1, start - 1) + sub + copy(s, start + count, ...), made once:
  the two parts of s are clamped as copy clamps them and moved into place
  with sub between (docs/strutils-review.md ST-8). The head arrives
  already in place: the result borrows s and setlength keeps s's own
  first characters, so only sub and the tail move, and setlength clears
  at most what the tail moves over (docs/strutils-review.md ST-11). }
{$push}{$R-}{$Q-}
function StuffString(const s: string; start, count: longint; const sub: string): string;
var
  n, head, from, tail, m: longint;
  next: int64;
  stack: array[0..255] of char;
  buf: array of char;
begin
  n := length(s);
  if start < 1 then
    head := 0
  else if start > n then
    head := n
  else
    head := start - 1;
  { (in 64 bits: count can be maxint, for the rest of s) }
  next := int64(start) + count;
  if next < 1 then
    next := 1;
  if next > n then
    tail := 0
  else
    tail := n - next + 1;
  from := n - tail + 1;
  m := length(sub);
  { (a result past maxint is an overflow, not a short buffer) }
  {$push}{$Q+}
  n := head + m + tail;
  {$pop}
  if n = 0 then
  begin
    StuffString := '';
    exit;
  end;
  if n <= 256 then
  begin
    if head > 0 then
      SpanCopy(s[1..head], stack[0..head - 1]);
    if m > 0 then
      SpanCopy(sub, stack[head..head + m - 1]);
    if tail > 0 then
      SpanCopy(s[from..from + tail - 1], stack[head + m..n - 1]);
    StuffString := SpanToString(stack[0..n - 1]);
    exit;
  end;
  SetLength(buf, n);
  if head > 0 then
    SpanCopy(s[1..head], buf[0..head - 1]);
  if m > 0 then
    SpanCopy(sub, buf[head..head + m - 1]);
  if tail > 0 then
    SpanCopy(s[from..from + tail - 1], buf[head + m..n - 1]);
  StuffString := SpanToString(buf);
end;
{$pop}

function Copy2Symb(const s: string; symb: char): string;
var
  p: longint;
begin
  p := pos(symb, s);
  if p = 0 then
    Copy2Symb := s
  else
    Copy2Symb := copy(s, 1, p - 1);
end;

function IndexStr(const text: string; const values: array of string): longint;
var
  i: longint;
begin
  IndexStr := -1;
  for i := 0 to high(values) do
    if values[i] = text then
    begin
      IndexStr := i;
      exit;
    end;
end;

function IndexText(const text: string; const values: array of string): longint;
var
  i: longint;
begin
  IndexText := -1;
  for i := 0 to high(values) do
    if SameText(values[i], text) then
    begin
      IndexText := i;
      exit;
    end;
end;

function MatchStr(const text: string; const values: array of string): boolean;
begin
  MatchStr := IndexStr(text, values) >= 0;
end;

function MatchText(const text: string; const values: array of string): boolean;
begin
  MatchText := IndexText(text, values) >= 0;
end;

function AnsiIndexStr(const text: string; const values: array of string): longint;
begin
  AnsiIndexStr := IndexStr(text, values);
end;

function AnsiIndexText(const text: string; const values: array of string): longint;
begin
  AnsiIndexText := IndexText(text, values);
end;

function AnsiMatchStr(const text: string; const values: array of string): boolean;
begin
  AnsiMatchStr := MatchStr(text, values);
end;

function AnsiMatchText(const text: string; const values: array of string): boolean;
begin
  AnsiMatchText := MatchText(text, values);
end;

{ The value of s as hexadecimal, made without a '$' + s string: when s
  starts with $ it is StrToInt's as it is; otherwise its digits are taken
  in place, on the negative side, as StrToInt's parse builds them, and the
  answer is TryStrToInt's same longint range. Anything the digits loop
  refuses goes to StrToInt('$' + s), which fails with the same '$' + s
  named in its message as before (docs/strutils-review.md ST-12). }
function Hex2Dec(const s: string): longint;
const
  lowest = -9223372036854775807 - 1;
var
  i: longint;
  c: char;
  d: longint;
  ok: boolean;
  v: int64;
begin
  if (s <> '') and (s[1] = '$') then
  begin
    Hex2Dec := StrToInt(s);
    exit;
  end;
  if s = '' then
  begin
    Hex2Dec := StrToInt('$' + s);
    exit;
  end;
  v := 0;
  ok := true;
  for i := 1 to length(s) do
  begin
    invariant v <= 0; { (minus the number: lowest has no positive) }
    c := s[i];
    if (c >= '0') and (c <= '9') then
      d := ord(c) - ord('0')
    else if (c >= 'a') and (c <= 'f') then
      d := ord(c) - (ord('a') - 10)
    else if (c >= 'A') and (c <= 'F') then
      d := ord(c) - (ord('A') - 10)
    else
    begin
      ok := false;
      break;
    end;
    if v < (lowest + d) div 16 then
    begin
      ok := false;
      break;
    end;
    v := v * 16 - d;
  end;
  if ok and (v <> lowest) and (-v >= -2147483647 - 1) and (-v <= 2147483647) then
    Hex2Dec := -v
  else
    Hex2Dec := StrToInt('$' + s);
end;

function Dec2Numb(n: int64; len, base: byte): string;
const
  digits: string[36] = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
var
  buf: array[0..63] of char;
  dyn: array of char;
  at, k, total: longint;
begin
  { the digits from the end of buf (base 2 needs 63), then the result made
    once with the zero padding in front (docs/strutils-review.md ST-9) }
  at := 64;
  while (n > 0) and (at > 0) do
  begin
    at := at - 1;
    buf[at] := digits[n mod base + 1];
    n := n div base;
  end;
  k := 64 - at;
  total := len;
  if total < k then
    total := k;
  if total = 0 then
  begin
    Dec2Numb := '';
    exit;
  end;
  if total <= 64 then
  begin
    if total > k then
      SpanFill(buf[64 - total..at - 1], '0');
    Dec2Numb := SpanToString(buf[64 - total..63]);
    exit;
  end;
  SetLength(dyn, total);
  SpanFill(dyn[0..total - k - 1], '0');
  if k > 0 then
    SpanCopy(buf[at..63], dyn[total - k..total - 1]);
  Dec2Numb := SpanToString(dyn);
end;

{ Makes the result once and writes the bits from the last digit back,
  digits past the 64th are '0', as in Free Pascal
  (docs/strutils-review.md ST-3). }
function IntToBin(value: int64; digits: longint): string;
var
  i, bits: longint;
  buf: array[0..127] of char;
  dyn: array of char;
begin
  if digits <= 0 then
  begin
    IntToBin := '';
    exit;
  end;
  bits := digits;
  if bits > 64 then
    bits := 64;
  if digits <= 128 then
  begin
    if digits > bits then
      SpanFill(buf[0..digits - bits - 1], '0');
    for i := digits - 1 downto digits - bits do
    begin
      if value and 1 = 1 then
        buf[i] := '1'
      else
        buf[i] := '0';
      value := value shr 1;
    end;
    IntToBin := SpanToString(buf[0..digits - 1]);
    exit;
  end;
  SetLength(dyn, digits);
  SpanFill(dyn[0..digits - bits - 1], '0');
  for i := digits - 1 downto digits - bits do
  begin
    if value and 1 = 1 then
      dyn[i] := '1'
    else
      dyn[i] := '0';
    value := value shr 1;
  end;
  IntToBin := SpanToString(dyn);
end;

end.
