{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's Hashes: SHA-1 and SHA-256 (FIPS 180-4), and base64 (RFC 4648,
  section 4: the standard alphabet, with '=' padding). Written in the Turbo
  dialect, as SysUtils is, so that every mode with units can use it.

  A digest is a fixed array of bytes; Sha1Hex and Sha256Hex give the lower
  case hex text most programs want. For data that comes in pieces (a file,
  a stream), a context: Init, then Update as often as needed, then Final.

    Sha256Hex('abc') = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
    Base64Encode('hello') = 'aGVsbG8='

  SHA-1 is broken for collision resistance: it is here for the protocols
  that name it (the WebSocket handshake, UUID version 5, Git), not for new
  signatures or passwords. Neither hash is a password hash. }
unit hashes;

{$H+}

interface

type
  THashBlock = array[0..63] of byte;
  TSha1Digest = array[0..19] of byte;
  TSha256Digest = array[0..31] of byte;

  TSha1Context = record
    h: array[0..4] of cardinal;
    buf: THashBlock;
    bufLen: longint;
    total: qword;        { bytes so far }
  end;

  TSha256Context = record
    h: array[0..7] of cardinal;
    buf: THashBlock;
    bufLen: longint;
    total: qword;
  end;

{ SHA-1 }
procedure Sha1Init(var c: TSha1Context);
procedure Sha1Update(var c: TSha1Context; p: pointer; n: int64);
procedure Sha1UpdateStr(var c: TSha1Context; const s: string);
procedure Sha1Final(var c: TSha1Context; var d: TSha1Digest);
function Sha1(const s: string): TSha1Digest;
function Sha1Hex(const s: string): string;

{ SHA-256 }
procedure Sha256Init(var c: TSha256Context);
procedure Sha256Update(var c: TSha256Context; p: pointer; n: int64);
procedure Sha256UpdateStr(var c: TSha256Context; const s: string);
procedure Sha256Final(var c: TSha256Context; var d: TSha256Digest);
function Sha256(const s: string): TSha256Digest;
function Sha256Hex(const s: string): string;

{ bytes as lower case hex; bytes as a string of those bytes (to base64 a
  digest, say) }
function BytesToHex(const b: array of byte): string;
function BytesToStr(const b: array of byte): string;

{ base64 }
function Base64Encode(const s: string): string;
{ false for text that is not base64 (a character outside the alphabet, a
  length that is not a multiple of 4, '=' other than at the end, bits set
  in the padding); r is then '' }
function Base64Decode(const s: string; var r: string): boolean;

implementation

{$R-}{$Q-}

const
  HexDigits: string = '0123456789abcdef';
  B64: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

function rol(x: cardinal; n: longint): cardinal;
begin
  rol := (x shl n) or (x shr (32 - n));
end;

function ror(x: cardinal; n: longint): cardinal;
begin
  ror := (x shr n) or (x shl (32 - n));
end;

function be32(const b: THashBlock; i: longint): cardinal;
begin
  be32 := (cardinal(b[i]) shl 24) or (cardinal(b[i + 1]) shl 16) or
          (cardinal(b[i + 2]) shl 8) or cardinal(b[i + 3]);
end;

{ ---- SHA-1 ---- }

procedure sha1Block(var c: TSha1Context; const b: THashBlock);
var
  w: array[0..79] of cardinal;
  a, bb, cc, d, e, f, k, t: cardinal;
  i: longint;
begin
  for i := 0 to 15 do
    w[i] := be32(b, i * 4);
  for i := 16 to 79 do
    w[i] := rol(w[i - 3] xor w[i - 8] xor w[i - 14] xor w[i - 16], 1);
  a := c.h[0]; bb := c.h[1]; cc := c.h[2]; d := c.h[3]; e := c.h[4];
  for i := 0 to 79 do
  begin
    if i < 20 then
    begin
      f := (bb and cc) or ((not bb) and d);
      k := $5A827999;
    end
    else if i < 40 then
    begin
      f := bb xor cc xor d;
      k := $6ED9EBA1;
    end
    else if i < 60 then
    begin
      f := (bb and cc) or (bb and d) or (cc and d);
      k := $8F1BBCDC;
    end
    else
    begin
      f := bb xor cc xor d;
      k := $CA62C1D6;
    end;
    t := rol(a, 5) + f + e + k + w[i];
    e := d; d := cc; cc := rol(bb, 30); bb := a; a := t;
  end;
  c.h[0] := c.h[0] + a; c.h[1] := c.h[1] + bb; c.h[2] := c.h[2] + cc;
  c.h[3] := c.h[3] + d; c.h[4] := c.h[4] + e;
end;

procedure Sha1Init(var c: TSha1Context);
begin
  c.h[0] := $67452301; c.h[1] := $EFCDAB89; c.h[2] := $98BADCFE;
  c.h[3] := $10325476; c.h[4] := $C3D2E1F0;
  c.bufLen := 0;
  c.total := 0;
end;

procedure Sha1Update(var c: TSha1Context; p: pointer; n: int64);
var
  src: PChar;
  take: longint;
  blk: THashBlock;
begin
  src := PChar(p);
  c.total := c.total + qword(n);
  while n > 0 do
  begin
    if (c.bufLen = 0) and (n >= 64) then
    begin
      Move(src^, blk, 64);
      sha1Block(c, blk);
      src := src + 64;
      n := n - 64;
      continue;
    end;
    take := 64 - c.bufLen;
    if take > n then
      take := longint(n);
    Move(src^, c.buf[c.bufLen], take);
    c.bufLen := c.bufLen + take;
    src := src + take;
    n := n - take;
    if c.bufLen = 64 then
    begin
      sha1Block(c, c.buf);
      c.bufLen := 0;
    end;
  end;
end;

procedure Sha1UpdateStr(var c: TSha1Context; const s: string);
begin
  if length(s) > 0 then
    Sha1Update(c, @s[1], length(s));
end;

procedure Sha1Final(var c: TSha1Context; var d: TSha1Digest);
var
  bits: qword;
  i: longint;
begin
  bits := c.total * 8;
  c.buf[c.bufLen] := $80;
  c.bufLen := c.bufLen + 1;
  if c.bufLen > 56 then
  begin
    for i := c.bufLen to 63 do
      c.buf[i] := 0;
    sha1Block(c, c.buf);
    c.bufLen := 0;
  end;
  for i := c.bufLen to 55 do
    c.buf[i] := 0;
  for i := 0 to 7 do
    c.buf[56 + i] := byte(bits shr (56 - 8 * i));
  sha1Block(c, c.buf);
  for i := 0 to 19 do
    d[i] := byte(c.h[i div 4] shr (24 - 8 * (i mod 4)));
  Sha1Init(c);
end;

function Sha1(const s: string): TSha1Digest;
var
  c: TSha1Context;
  d: TSha1Digest;
begin
  Sha1Init(c);
  Sha1UpdateStr(c, s);
  Sha1Final(c, d);
  Sha1 := d;
end;

function Sha1Hex(const s: string): string;
begin
  Sha1Hex := BytesToHex(Sha1(s));
end;

{ ---- SHA-256 ---- }

const
  K256: array[0..63] of cardinal = (
    $428a2f98, $71374491, $b5c0fbcf, $e9b5dba5, $3956c25b, $59f111f1, $923f82a4, $ab1c5ed5,
    $d807aa98, $12835b01, $243185be, $550c7dc3, $72be5d74, $80deb1fe, $9bdc06a7, $c19bf174,
    $e49b69c1, $efbe4786, $0fc19dc6, $240ca1cc, $2de92c6f, $4a7484aa, $5cb0a9dc, $76f988da,
    $983e5152, $a831c66d, $b00327c8, $bf597fc7, $c6e00bf3, $d5a79147, $06ca6351, $14292967,
    $27b70a85, $2e1b2138, $4d2c6dfc, $53380d13, $650a7354, $766a0abb, $81c2c92e, $92722c85,
    $a2bfe8a1, $a81a664b, $c24b8b70, $c76c51a3, $d192e819, $d6990624, $f40e3585, $106aa070,
    $19a4c116, $1e376c08, $2748774c, $34b0bcb5, $391c0cb3, $4ed8aa4a, $5b9cca4f, $682e6ff3,
    $748f82ee, $78a5636f, $84c87814, $8cc70208, $90befffa, $a4506ceb, $bef9a3f7, $c67178f2);

procedure sha256Block(var c: TSha256Context; const b: THashBlock);
var
  w: array[0..63] of cardinal;
  a, bb, cc, d, e, f, g, h, s0, s1, t1, t2: cardinal;
  i: longint;
begin
  for i := 0 to 15 do
    w[i] := be32(b, i * 4);
  for i := 16 to 63 do
  begin
    s0 := ror(w[i - 15], 7) xor ror(w[i - 15], 18) xor (w[i - 15] shr 3);
    s1 := ror(w[i - 2], 17) xor ror(w[i - 2], 19) xor (w[i - 2] shr 10);
    w[i] := w[i - 16] + s0 + w[i - 7] + s1;
  end;
  a := c.h[0]; bb := c.h[1]; cc := c.h[2]; d := c.h[3];
  e := c.h[4]; f := c.h[5]; g := c.h[6]; h := c.h[7];
  for i := 0 to 63 do
  begin
    s1 := ror(e, 6) xor ror(e, 11) xor ror(e, 25);
    t1 := h + s1 + ((e and f) xor ((not e) and g)) + K256[i] + w[i];
    s0 := ror(a, 2) xor ror(a, 13) xor ror(a, 22);
    t2 := s0 + ((a and bb) xor (a and cc) xor (bb and cc));
    h := g; g := f; f := e; e := d + t1;
    d := cc; cc := bb; bb := a; a := t1 + t2;
  end;
  c.h[0] := c.h[0] + a; c.h[1] := c.h[1] + bb; c.h[2] := c.h[2] + cc; c.h[3] := c.h[3] + d;
  c.h[4] := c.h[4] + e; c.h[5] := c.h[5] + f; c.h[6] := c.h[6] + g; c.h[7] := c.h[7] + h;
end;

procedure Sha256Init(var c: TSha256Context);
begin
  c.h[0] := $6a09e667; c.h[1] := $bb67ae85; c.h[2] := $3c6ef372; c.h[3] := $a54ff53a;
  c.h[4] := $510e527f; c.h[5] := $9b05688c; c.h[6] := $1f83d9ab; c.h[7] := $5be0cd19;
  c.bufLen := 0;
  c.total := 0;
end;

procedure Sha256Update(var c: TSha256Context; p: pointer; n: int64);
var
  src: PChar;
  take: longint;
  blk: THashBlock;
begin
  src := PChar(p);
  c.total := c.total + qword(n);
  while n > 0 do
  begin
    if (c.bufLen = 0) and (n >= 64) then
    begin
      Move(src^, blk, 64);
      sha256Block(c, blk);
      src := src + 64;
      n := n - 64;
      continue;
    end;
    take := 64 - c.bufLen;
    if take > n then
      take := longint(n);
    Move(src^, c.buf[c.bufLen], take);
    c.bufLen := c.bufLen + take;
    src := src + take;
    n := n - take;
    if c.bufLen = 64 then
    begin
      sha256Block(c, c.buf);
      c.bufLen := 0;
    end;
  end;
end;

procedure Sha256UpdateStr(var c: TSha256Context; const s: string);
begin
  if length(s) > 0 then
    Sha256Update(c, @s[1], length(s));
end;

procedure Sha256Final(var c: TSha256Context; var d: TSha256Digest);
var
  bits: qword;
  i: longint;
begin
  bits := c.total * 8;
  c.buf[c.bufLen] := $80;
  c.bufLen := c.bufLen + 1;
  if c.bufLen > 56 then
  begin
    for i := c.bufLen to 63 do
      c.buf[i] := 0;
    sha256Block(c, c.buf);
    c.bufLen := 0;
  end;
  for i := c.bufLen to 55 do
    c.buf[i] := 0;
  for i := 0 to 7 do
    c.buf[56 + i] := byte(bits shr (56 - 8 * i));
  sha256Block(c, c.buf);
  for i := 0 to 31 do
    d[i] := byte(c.h[i div 4] shr (24 - 8 * (i mod 4)));
  Sha256Init(c);
end;

function Sha256(const s: string): TSha256Digest;
var
  c: TSha256Context;
  d: TSha256Digest;
begin
  Sha256Init(c);
  Sha256UpdateStr(c, s);
  Sha256Final(c, d);
  Sha256 := d;
end;

function Sha256Hex(const s: string): string;
begin
  Sha256Hex := BytesToHex(Sha256(s));
end;

{ ---- bytes ---- }

function BytesToHex(const b: array of byte): string;
var
  r: string;
  i: longint;
begin
  SetLength(r, 2 * length(b));
  for i := 0 to high(b) do
  begin
    r[2 * i + 1] := HexDigits[(b[i] shr 4) + 1];
    r[2 * i + 2] := HexDigits[(b[i] and 15) + 1];
  end;
  BytesToHex := r;
end;

function BytesToStr(const b: array of byte): string;
var
  r: string;
  i: longint;
begin
  SetLength(r, length(b));
  for i := 0 to high(b) do
    r[i + 1] := chr(b[i]);
  BytesToStr := r;
end;

{ ---- base64 ---- }

function Base64Encode(const s: string): string;
var
  r: string;
  i, n, o: longint;
  v: cardinal;
begin
  n := length(s);
  SetLength(r, ((n + 2) div 3) * 4);
  i := 1;
  o := 1;
  while i <= n do
  begin
    v := cardinal(ord(s[i])) shl 16;
    if i + 1 <= n then v := v or (cardinal(ord(s[i + 1])) shl 8);
    if i + 2 <= n then v := v or cardinal(ord(s[i + 2]));
    r[o] := B64[((v shr 18) and 63) + 1];
    r[o + 1] := B64[((v shr 12) and 63) + 1];
    if i + 1 <= n then r[o + 2] := B64[((v shr 6) and 63) + 1] else r[o + 2] := '=';
    if i + 2 <= n then r[o + 3] := B64[(v and 63) + 1] else r[o + 3] := '=';
    i := i + 3;
    o := o + 4;
  end;
  Base64Encode := r;
end;

function b64Value(c: char): longint;
begin
  case c of
    'A'..'Z': b64Value := ord(c) - ord('A');
    'a'..'z': b64Value := ord(c) - ord('a') + 26;
    '0'..'9': b64Value := ord(c) - ord('0') + 52;
    '+': b64Value := 62;
    '/': b64Value := 63;
  else
    b64Value := -1;
  end;
end;

function Base64Decode(const s: string; var r: string): boolean;
var
  n, pad, i, o, k, v: longint;
  acc: cardinal;
begin
  Base64Decode := false;
  r := '';
  n := length(s);
  if n mod 4 <> 0 then
    exit;
  pad := 0;
  if (n > 0) and (s[n] = '=') then pad := 1;
  if (pad = 1) and (s[n - 1] = '=') then pad := 2;
  SetLength(r, (n div 4) * 3 - pad);
  o := 1;
  i := 1;
  while i <= n do
  begin
    acc := 0;
    for k := 0 to 3 do
    begin
      if (i + k > n - pad) then
        v := 0                     { padding }
      else
      begin
        v := b64Value(s[i + k]);
        if v < 0 then
        begin
          r := '';
          exit;
        end;
      end;
      acc := (acc shl 6) or cardinal(v);
    end;
    if o <= length(r) then r[o] := chr((acc shr 16) and 255);
    if o + 1 <= length(r) then r[o + 1] := chr((acc shr 8) and 255);
    if o + 2 <= length(r) then r[o + 2] := chr(acc and 255);
    o := o + 3;
    i := i + 4;
  end;
  { the bits under the padding must be zero (RFC 4648, section 3.5) }
  if ((pad = 1) and ((acc and $FF) <> 0)) or ((pad = 2) and ((acc and $FFFF) <> 0)) then
  begin
    r := '';
    exit;
  end;
  Base64Decode := true;
end;

end.
