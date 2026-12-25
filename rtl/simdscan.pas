{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's Simdscan: INTERNAL, for sysutils and strutils (it is not part of Free
  Pascal's API and may change; do not use it from a program).

  The 32-byte AVX2 passes of the long-input scans (PosEx, CompareStr,
  CompareText, UpperCase, LowerCase). Each function is marked
  [Target('avx2')], so the program is built for the generic CPU and still
  runs these where the processor has AVX2: the caller tests CpuHas(cfAVX2)
  and the length (MinLength bytes or more: for less the call is not worth
  it, and the 16-byte code is as fast), and calls it only then.

  Each takes the work as far as whole 32-byte blocks go and returns the
  index where the caller's own 16-byte code goes on (from there it finds
  what is left, or the exact byte that stopped the pass: the 16-byte code
  loads the block that holds it and sees it first). The 16-byte code is the
  reference these are tested against (tests/run/rtl/rtl-simd32.pas, with
  AVX2 on and off). }
unit simdscan;

{$H+}

interface

uses cpu;

const
  { the inputs the AVX2 pass is for: two blocks or more }
  MinLength = 128;

type
  { 32 bytes at once: one ymm register with AVX2, two xmm without }
  TScan32 = vector[32] of byte;

{ From index i (from 0), 32 bytes at a time: the index of the first byte that
  differs in a block of a and b (both n bytes or longer) that differs, or
  where the whole blocks end. }
function EqualPrefix32(const a, b: string; n, i: longint): longint;

{ From index i (from 1) of s (n bytes): the index of the first byte in
  lo..hi if it is in a whole block, else where the whole blocks end. }
function FindInRange32(const s: string; i, n: longint; lo, hi: byte): longint;

{ In buf (n bytes, from index 0), from index j: the letters lo..hi lose 32
  (down) or gain 32, 32 bytes at a time; returns where the whole blocks end. }
function ChangeCase32(var buf: array of char; j, n: longint; lo, hi: byte;
                      down: boolean): longint;

{ Where sub (m bytes, not empty) is in s at or after index i (from 1), among
  the starts up to last: found is its index, or 0 if it was not in a whole
  block of starts, and then the result is where those blocks end. }
function Find32(const sub, s: string; m, i, last: longint;
                var found: longint): longint;

{ Find32 where the processor has AVX2 (the result is i, and found 0, where
  not): for the callers that cannot say that themselves without growing, and
  so being expanded into their callers' callers. }
function FindWide(const sub, s: string; m, i, last: longint;
                  var found: longint): longint;

implementation

{ (no range checks: the callers keep the indexes within both strings) }
{$R-}{$Q-}

[Target('avx2')]
function EqualPrefix32(const a, b: string; n, i: longint): longint;
var
  mask: QWord;
begin
  while i <= n - 32 do
  begin
    mask := VectorMask(VectorLoad(TScan32, a, 1 + i) <>
                       VectorLoad(TScan32, b, 1 + i));
    if mask <> 0 then
    begin
      EqualPrefix32 := i + CountTrailingZeros(mask);
      exit;
    end;
    i := i + 32;
  end;
  EqualPrefix32 := i;
end;

[Target('avx2')]
function FindInRange32(const s: string; i, n: longint; lo, hi: byte): longint;
var
  v: TScan32;
  mask: QWord;
begin
  while i <= n - 31 do
  begin
    v := VectorLoad(TScan32, s, i);
    mask := VectorMask((v >= lo) and (v <= hi));
    if mask <> 0 then
    begin
      FindInRange32 := i + CountTrailingZeros(mask);
      exit;
    end;
    i := i + 32;
  end;
  FindInRange32 := i;
end;

[Target('avx2')]
function ChangeCase32(var buf: array of char; j, n: longint; lo, hi: byte;
                      down: boolean): longint;
var
  v: TScan32;
begin
  if down then
    while j <= n - 32 do
    begin
      v := VectorLoad(TScan32, buf, j);
      v := v - TScan32((v >= lo) and (v <= hi)) * 32;
      VectorStore(buf, j, v);
      j := j + 32;
    end
  else
    while j <= n - 32 do
    begin
      v := VectorLoad(TScan32, buf, j);
      v := v + TScan32((v >= lo) and (v <= hi)) * 32;
      VectorStore(buf, j, v);
      j := j + 32;
    end;
  ChangeCase32 := j;
end;

[Target('avx2')]
function Find32(const sub, s: string; m, i, last: longint;
                var found: longint): longint;
var
  j, k: longint;
  mask: QWord;
  first, final: byte;
begin
  found := 0;
  first := ord(sub[1]);
  final := ord(sub[m]);
  { 32 starts at a time: those whose first and last bytes are sub's (last
    can be maxint: i + 32 stays within it) }
  while i < last - 31 do
  begin
    mask := VectorMask((VectorLoad(TScan32, s, i) = first) and
                       (VectorLoad(TScan32, s, i + m - 1) = final));
    while mask <> 0 do
    begin
      k := i + CountTrailingZeros(mask);
      j := 1;
      while (j < m - 1) and (s[k + j] = sub[1 + j]) do
        j := j + 1;
      if j >= m - 1 then
      begin
        found := k;
        Find32 := i;
        exit;
      end;
      mask := mask and (mask - 1);
    end;
    i := i + 32;
  end;
  Find32 := i;
end;

[NoInline]
function FindWide(const sub, s: string; m, i, last: longint;
                  var found: longint): longint;
begin
  found := 0;
  if CpuHas(cfAVX2) then
    FindWide := Find32(sub, s, m, i, last, found)
  else
    FindWide := i;
end;

end.
