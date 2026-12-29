{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's Hashes: MD5, SHA-1, SHA-256, SHA-384 and SHA-512, HMAC, PBKDF2 and
  HKDF, CRC-32, CRC-32C, Adler-32, FNV-1a, xxHash, base64 (RFC 4648: the
  standard alphabet with '=' padding, and base64url), hex, a constant-time
  comparison, and random bytes from the operating system. Written in the
  Turbo dialect, as SysUtils is, so that every mode with units can use it.
  (Authenticated encryption is in the unit crypto.)

  A digest is a fixed array of bytes; Sha256Hex and the like give the lower
  case hex text most programs want. For data that comes in pieces (a file,
  a stream), a context: Init, then Update as often as needed, then Final.
  Where the hash is a parameter (HMAC, the key derivations) it is named by a
  THashAlg, and keys, MACs and derived keys are strings of raw bytes.

    Sha256Hex('abc') = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
    Base64Encode('hello') = 'aGVsbG8='
    HmacHex(haSha256, 'key', 'msg')

  MD5 and SHA-1 are broken for collision resistance: they are here for the
  protocols that name them (the WebSocket handshake, UUID versions 3 and 5,
  Git), not for new signatures or passwords. No plain hash is a password
  hash: use Pbkdf2 with many iterations. The CRCs, Adler-32, FNV and xxHash
  find accidents; they do not stop forgery. The values are the reference
  ones (checked against Python's hashlib, zlib, xxhash), the same on every
  machine. }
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


{ MD5 (RFC 1321). Broken: here for UUID versions 3, old checksums and
  protocols that name it, never for security. }
type
  TMd5Digest = array[0..15] of byte;
  TMd5Context = record
    h: array[0..3] of cardinal;
    buf: THashBlock;
    bufLen: longint;
    total: qword;
  end;

procedure Md5Init(var c: TMd5Context);
procedure Md5Update(var c: TMd5Context; p: pointer; n: int64);
procedure Md5UpdateStr(var c: TMd5Context; const s: string);
procedure Md5Final(var c: TMd5Context; var d: TMd5Digest);
function Md5(const s: string): TMd5Digest;
function Md5Hex(const s: string): string;

{ SHA-512 and SHA-384 (FIPS 180-4); both use the one context, the two
  differ in the start values and in the 48 bytes of SHA-384's digest. }
type
  THash128Block = array[0..127] of byte;
  TSha512Digest = array[0..63] of byte;
  TSha384Digest = array[0..47] of byte;
  TSha512Context = record
    h: array[0..7] of qword;
    buf: THash128Block;
    bufLen: longint;
    total: qword;
  end;

procedure Sha512Init(var c: TSha512Context);
procedure Sha512Update(var c: TSha512Context; p: pointer; n: int64);
procedure Sha512UpdateStr(var c: TSha512Context; const s: string);
procedure Sha512Final(var c: TSha512Context; var d: TSha512Digest);
function Sha512(const s: string): TSha512Digest;
function Sha512Hex(const s: string): string;

procedure Sha384Init(var c: TSha512Context);
procedure Sha384Update(var c: TSha512Context; p: pointer; n: int64);
procedure Sha384UpdateStr(var c: TSha512Context; const s: string);
procedure Sha384Final(var c: TSha512Context; var d: TSha384Digest);
function Sha384(const s: string): TSha384Digest;
function Sha384Hex(const s: string): string;

{ The hash by name, for HMAC and the key derivation below. Results are
  strings of the raw bytes (BytesToHex does not take a string: use
  StrToHex), as Base64Encode takes them. }
type
  THashAlg = (haMd5, haSha1, haSha256, haSha384, haSha512);

function HashSize(alg: THashAlg): longint;       { 16, 20, 32, 48, 64 }
function HashBlockSize(alg: THashAlg): longint;  { 64, 64, 64, 128, 128 }
function HashBytes(alg: THashAlg; const s: string): string;
function HashHex(alg: THashAlg; const s: string): string;

{ HMAC (RFC 2104, FIPS 198-1): the raw MAC bytes. The key may be any length.
  Compare a MAC you were sent with ConstantTimeEquals, never with =. }
function HmacBytes(alg: THashAlg; const key, msg: string): string;
function HmacHex(alg: THashAlg; const key, msg: string): string;

{ PBKDF2 (RFC 8018) with HMAC of alg: dkLen raw bytes. iterations >= 1 and
  dkLen >= 0 or it fails (an Exception in --mode=objfpc, a runtime error
  in --mode=tp, as SysUtils' conversions do). For passwords use at least 600000
  iterations of SHA-256 (OWASP, 2023); the salt is random (RandomBytes) and
  stored with the result. }
function Pbkdf2(alg: THashAlg; const password, salt: string;
  iterations, dkLen: longint): string;

{ HKDF (RFC 5869). Extract makes the pseudo-random key from the input key
  material; Expand makes len bytes of it (at most 255 times HashSize, or it
  fails as Pbkdf2 does); Hkdf does both. An empty salt means HashSize zero bytes. }
function HkdfExtract(alg: THashAlg; const salt, ikm: string): string;
function HkdfExpand(alg: THashAlg; const prk, info: string; len: longint): string;
function Hkdf(alg: THashAlg; const ikm, salt, info: string; len: longint): string;

{ true when a and b hold the same bytes; takes the same time whatever the
  bytes are (the lengths are not secret). }
function ConstantTimeEquals(const a, b: string): boolean;

{ the bytes of a string as lower case hex, and back (either case; false for
  an odd length or a character that is not a hex digit, r then '') }
function StrToHex(const s: string): string;
function HexDecode(const s: string; var r: string): boolean;

{ base64url (RFC 4648, section 5): '-' and '_' for '+' and '/', no padding.
  Base64UrlDecode refuses '+', '/', '=' and a length of 1 mod 4 }
function Base64UrlEncode(const s: string): string;
function Base64UrlDecode(const s: string; var r: string): boolean;

{ Checksums. The crc argument of the Update forms is the value so far (0 to
  begin; Adler-32: 1), so a file can be checksummed in pieces:
  Crc32Update(Crc32Update(0, a, na), b, nb) = Crc32 of a followed by b.
  CRC-32 is the one of zip, gzip and PNG (polynomial $EDB88320, reflected);
  CRC-32C (Castagnoli) is the one of iSCSI, ext4 and SCTP. Neither guards
  against someone forging data: they find accidents. }
function Crc32Update(crc: cardinal; p: pointer; n: int64): cardinal;
function Crc32(const s: string): cardinal;
function Crc32cUpdate(crc: cardinal; p: pointer; n: int64): cardinal;
function Crc32c(const s: string): cardinal;
function Adler32Update(adler: cardinal; p: pointer; n: int64): cardinal;
function Adler32(const s: string): cardinal;

{ Fast hashes for tables and sharding, not for security. FNV-1a, and xxHash
  (xxh32 and xxh64) with a seed; the values are the reference ones, and the
  same on every machine. }
function Fnv1a32(const s: string): cardinal;
function Fnv1a64(const s: string): qword;
function Xxh32Buf(p: pointer; n: int64; seed: cardinal): cardinal;
function Xxh32(const s: string; seed: cardinal): cardinal;
function Xxh64Buf(p: pointer; n: int64; seed: qword): qword;
function Xxh64(const s: string; seed: qword): qword;

{ Random bytes from the operating system (getentropy, RtlGenRandom): fit for
  keys, nonces, salts and tokens. It fails as Pbkdf2 does if there are none.
  RandomUInt32Below(n) is uniform in 0..n-1 (n = 0 gives 0), without the
  bias of "random mod n". }
procedure RandomFill(var buf; n: longint);
function RandomBytes(n: longint): string;
function RandomHex(n: longint): string;     { n random bytes: 2n digits }
function RandomUInt32: cardinal;
function RandomUInt64: qword;
function RandomUInt32Below(n: cardinal): cardinal;


implementation

{$R-}{$Q-}

procedure rt_error(msg: pchar); cdecl; external name '__pas_runtime_error';

{ an Exception in --mode=objfpc; a runtime error where there are none }
procedure fail(const msg: string);
{$IFDEF P3_OBJFPC}
begin
  raise Exception.Create(msg);
end;
{$ELSE}
begin
  rt_error(pchar(msg));
end;
{$ENDIF}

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
  ensures length(result) = length(b);
  modifies nothing;
var
  r: string;
  i: longint;
begin
  SetLength(r, length(b));
  for i := 0 to high(b) do
  begin
    invariant length(r) = length(b);
    r[i + 1] := chr(b[i]);
  end;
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

{ ---- MD5 ---- }

const
  Md5K: array[0..63] of cardinal = (
    $D76AA478, $E8C7B756, $242070DB, $C1BDCEEE,
    $F57C0FAF, $4787C62A, $A8304613, $FD469501,
    $698098D8, $8B44F7AF, $FFFF5BB1, $895CD7BE,
    $6B901122, $FD987193, $A679438E, $49B40821,
    $F61E2562, $C040B340, $265E5A51, $E9B6C7AA,
    $D62F105D, $02441453, $D8A1E681, $E7D3FBC8,
    $21E1CDE6, $C33707D6, $F4D50D87, $455A14ED,
    $A9E3E905, $FCEFA3F8, $676F02D9, $8D2A4C8A,
    $FFFA3942, $8771F681, $6D9D6122, $FDE5380C,
    $A4BEEA44, $4BDECFA9, $F6BB4B60, $BEBFBC70,
    $289B7EC6, $EAA127FA, $D4EF3085, $04881D05,
    $D9D4D039, $E6DB99E5, $1FA27CF8, $C4AC5665,
    $F4292244, $432AFF97, $AB9423A7, $FC93A039,
    $655B59C3, $8F0CCC92, $FFEFF47D, $85845DD1,
    $6FA87E4F, $FE2CE6E0, $A3014314, $4E0811A1,
    $F7537E82, $BD3AF235, $2AD7D2BB, $EB86D391);
  Md5S: array[0..63] of byte = (
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21);

function le32(const b: THashBlock; i: longint): cardinal;
begin
  le32 := cardinal(b[i]) or (cardinal(b[i + 1]) shl 8) or
          (cardinal(b[i + 2]) shl 16) or (cardinal(b[i + 3]) shl 24);
end;

procedure md5Block(var c: TMd5Context; const b: THashBlock);
var
  x: array[0..15] of cardinal;
  a, bb, cc, d, f, t: cardinal;
  g, i: longint;
begin
  for i := 0 to 15 do
    x[i] := le32(b, i * 4);
  a := c.h[0]; bb := c.h[1]; cc := c.h[2]; d := c.h[3];
  for i := 0 to 63 do
  begin
    if i < 16 then
    begin
      f := (bb and cc) or ((not bb) and d);
      g := i;
    end
    else if i < 32 then
    begin
      f := (d and bb) or ((not d) and cc);
      g := (5 * i + 1) mod 16;
    end
    else if i < 48 then
    begin
      f := bb xor cc xor d;
      g := (3 * i + 5) mod 16;
    end
    else
    begin
      f := cc xor (bb or (not d));
      g := (7 * i) mod 16;
    end;
    t := d;
    d := cc;
    cc := bb;
    bb := bb + rol(a + f + Md5K[i] + x[g], Md5S[i]);
    a := t;
  end;
  c.h[0] := c.h[0] + a; c.h[1] := c.h[1] + bb;
  c.h[2] := c.h[2] + cc; c.h[3] := c.h[3] + d;
end;

procedure Md5Init(var c: TMd5Context);
begin
  c.h[0] := $67452301;
  c.h[1] := $EFCDAB89;
  c.h[2] := $98BADCFE;
  c.h[3] := $10325476;
  c.bufLen := 0;
  c.total := 0;
end;

procedure Md5Update(var c: TMd5Context; p: pointer; n: int64);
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
      md5Block(c, blk);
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
      md5Block(c, c.buf);
      c.bufLen := 0;
    end;
  end;
end;

procedure Md5UpdateStr(var c: TMd5Context; const s: string);
begin
  if length(s) > 0 then
    Md5Update(c, @s[1], length(s));
end;

procedure Md5Final(var c: TMd5Context; var d: TMd5Digest);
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
    md5Block(c, c.buf);
    c.bufLen := 0;
  end;
  for i := c.bufLen to 55 do
    c.buf[i] := 0;
  for i := 0 to 7 do
    c.buf[56 + i] := byte(bits shr (8 * i));
  md5Block(c, c.buf);
  for i := 0 to 15 do
    d[i] := byte(c.h[i div 4] shr (8 * (i mod 4)));
  Md5Init(c);
end;

function Md5(const s: string): TMd5Digest;
var
  c: TMd5Context;
  d: TMd5Digest;
begin
  Md5Init(c);
  Md5UpdateStr(c, s);
  Md5Final(c, d);
  Md5 := d;
end;

function Md5Hex(const s: string): string;
begin
  Md5Hex := BytesToHex(Md5(s));
end;

{ ---- SHA-512 and SHA-384 ---- }

const
  K512: array[0..79] of qword = (
    $428A2F98D728AE22, $7137449123EF65CD,
    qword($B5C0FBCFEC4D3B2F), qword($E9B5DBA58189DBBC),
    $3956C25BF348B538, $59F111F1B605D019,
    qword($923F82A4AF194F9B), qword($AB1C5ED5DA6D8118),
    qword($D807AA98A3030242), $12835B0145706FBE,
    $243185BE4EE4B28C, $550C7DC3D5FFB4E2,
    $72BE5D74F27B896F, qword($80DEB1FE3B1696B1),
    qword($9BDC06A725C71235), qword($C19BF174CF692694),
    qword($E49B69C19EF14AD2), qword($EFBE4786384F25E3),
    $0FC19DC68B8CD5B5, $240CA1CC77AC9C65,
    $2DE92C6F592B0275, $4A7484AA6EA6E483,
    $5CB0A9DCBD41FBD4, $76F988DA831153B5,
    qword($983E5152EE66DFAB), qword($A831C66D2DB43210),
    qword($B00327C898FB213F), qword($BF597FC7BEEF0EE4),
    qword($C6E00BF33DA88FC2), qword($D5A79147930AA725),
    $06CA6351E003826F, $142929670A0E6E70,
    $27B70A8546D22FFC, $2E1B21385C26C926,
    $4D2C6DFC5AC42AED, $53380D139D95B3DF,
    $650A73548BAF63DE, $766A0ABB3C77B2A8,
    qword($81C2C92E47EDAEE6), qword($92722C851482353B),
    qword($A2BFE8A14CF10364), qword($A81A664BBC423001),
    qword($C24B8B70D0F89791), qword($C76C51A30654BE30),
    qword($D192E819D6EF5218), qword($D69906245565A910),
    qword($F40E35855771202A), $106AA07032BBD1B8,
    $19A4C116B8D2D0C8, $1E376C085141AB53,
    $2748774CDF8EEB99, $34B0BCB5E19B48A8,
    $391C0CB3C5C95A63, $4ED8AA4AE3418ACB,
    $5B9CCA4F7763E373, $682E6FF3D6B2B8A3,
    $748F82EE5DEFB2FC, $78A5636F43172F60,
    qword($84C87814A1F0AB72), qword($8CC702081A6439EC),
    qword($90BEFFFA23631E28), qword($A4506CEBDE82BDE9),
    qword($BEF9A3F7B2C67915), qword($C67178F2E372532B),
    qword($CA273ECEEA26619C), qword($D186B8C721C0C207),
    qword($EADA7DD6CDE0EB1E), qword($F57D4F7FEE6ED178),
    $06F067AA72176FBA, $0A637DC5A2C898A6,
    $113F9804BEF90DAE, $1B710B35131C471B,
    $28DB77F523047D84, $32CAAB7B40C72493,
    $3C9EBE0A15C9BEBC, $431D67C49C100D4C,
    $4CC5D4BECB3E42B6, $597F299CFC657E2A,
    $5FCB6FAB3AD6FAEC, $6C44198C4A475817);

function ror64(x: qword; n: longint): qword;
begin
  ror64 := (x shr n) or (x shl (64 - n));
end;

function rol64(x: qword; n: longint): qword;
begin
  rol64 := (x shl n) or (x shr (64 - n));
end;

procedure sha512Block(var c: TSha512Context; const b: THash128Block);
var
  w: array[0..79] of qword;
  a, bb, cc, d, e, f, g, h, t1, t2, s0, s1: qword;
  i, j: longint;
begin
  for i := 0 to 15 do
  begin
    t1 := 0;
    for j := 0 to 7 do
      t1 := (t1 shl 8) or b[i * 8 + j];
    w[i] := t1;
  end;
  for i := 16 to 79 do
  begin
    s0 := ror64(w[i - 15], 1) xor ror64(w[i - 15], 8) xor (w[i - 15] shr 7);
    s1 := ror64(w[i - 2], 19) xor ror64(w[i - 2], 61) xor (w[i - 2] shr 6);
    w[i] := w[i - 16] + s0 + w[i - 7] + s1;
  end;
  a := c.h[0]; bb := c.h[1]; cc := c.h[2]; d := c.h[3];
  e := c.h[4]; f := c.h[5]; g := c.h[6]; h := c.h[7];
  for i := 0 to 79 do
  begin
    s1 := ror64(e, 14) xor ror64(e, 18) xor ror64(e, 41);
    t1 := h + s1 + ((e and f) xor ((not e) and g)) + K512[i] + w[i];
    s0 := ror64(a, 28) xor ror64(a, 34) xor ror64(a, 39);
    t2 := s0 + ((a and bb) xor (a and cc) xor (bb and cc));
    h := g; g := f; f := e; e := d + t1;
    d := cc; cc := bb; bb := a; a := t1 + t2;
  end;
  c.h[0] := c.h[0] + a; c.h[1] := c.h[1] + bb; c.h[2] := c.h[2] + cc;
  c.h[3] := c.h[3] + d; c.h[4] := c.h[4] + e; c.h[5] := c.h[5] + f;
  c.h[6] := c.h[6] + g; c.h[7] := c.h[7] + h;
end;

procedure Sha512Init(var c: TSha512Context);
begin
  c.h[0] := $6A09E667F3BCC908;
  c.h[1] := qword($BB67AE8584CAA73B);
  c.h[2] := $3C6EF372FE94F82B;
  c.h[3] := qword($A54FF53A5F1D36F1);
  c.h[4] := $510E527FADE682D1;
  c.h[5] := qword($9B05688C2B3E6C1F);
  c.h[6] := $1F83D9ABFB41BD6B;
  c.h[7] := $5BE0CD19137E2179;
  c.bufLen := 0;
  c.total := 0;
end;

procedure Sha384Init(var c: TSha512Context);
begin
  c.h[0] := qword($CBBB9D5DC1059ED8);
  c.h[1] := $629A292A367CD507;
  c.h[2] := qword($9159015A3070DD17);
  c.h[3] := $152FECD8F70E5939;
  c.h[4] := $67332667FFC00B31;
  c.h[5] := qword($8EB44A8768581511);
  c.h[6] := qword($DB0C2E0D64F98FA7);
  c.h[7] := $47B5481DBEFA4FA4;
  c.bufLen := 0;
  c.total := 0;
end;

procedure Sha512Update(var c: TSha512Context; p: pointer; n: int64);
var
  src: PChar;
  take: longint;
  blk: THash128Block;
begin
  src := PChar(p);
  c.total := c.total + qword(n);
  while n > 0 do
  begin
    if (c.bufLen = 0) and (n >= 128) then
    begin
      Move(src^, blk, 128);
      sha512Block(c, blk);
      src := src + 128;
      n := n - 128;
      continue;
    end;
    take := 128 - c.bufLen;
    if take > n then
      take := longint(n);
    Move(src^, c.buf[c.bufLen], take);
    c.bufLen := c.bufLen + take;
    src := src + take;
    n := n - take;
    if c.bufLen = 128 then
    begin
      sha512Block(c, c.buf);
      c.bufLen := 0;
    end;
  end;
end;

procedure Sha512UpdateStr(var c: TSha512Context; const s: string);
begin
  if length(s) > 0 then
    Sha512Update(c, @s[1], length(s));
end;

procedure Sha384Update(var c: TSha512Context; p: pointer; n: int64);
begin
  Sha512Update(c, p, n);
end;

procedure Sha384UpdateStr(var c: TSha512Context; const s: string);
begin
  Sha512UpdateStr(c, s);
end;

{ pads and runs the last block(s); the 8 words are then in c.h }
procedure sha512Finish(var c: TSha512Context);
var
  hi, lo: qword;
  i: longint;
begin
  lo := c.total shl 3;
  hi := c.total shr 61;
  c.buf[c.bufLen] := $80;
  c.bufLen := c.bufLen + 1;
  if c.bufLen > 112 then
  begin
    for i := c.bufLen to 127 do
      c.buf[i] := 0;
    sha512Block(c, c.buf);
    c.bufLen := 0;
  end;
  for i := c.bufLen to 111 do
    c.buf[i] := 0;
  for i := 0 to 7 do
  begin
    c.buf[112 + i] := byte(hi shr (56 - 8 * i));
    c.buf[120 + i] := byte(lo shr (56 - 8 * i));
  end;
  sha512Block(c, c.buf);
end;

procedure Sha512Final(var c: TSha512Context; var d: TSha512Digest);
var
  i: longint;
begin
  sha512Finish(c);
  for i := 0 to 63 do
    d[i] := byte(c.h[i div 8] shr (56 - 8 * (i mod 8)));
  Sha512Init(c);
end;

procedure Sha384Final(var c: TSha512Context; var d: TSha384Digest);
var
  i: longint;
begin
  sha512Finish(c);
  for i := 0 to 47 do
    d[i] := byte(c.h[i div 8] shr (56 - 8 * (i mod 8)));
  Sha384Init(c);
end;

function Sha512(const s: string): TSha512Digest;
var
  c: TSha512Context;
  d: TSha512Digest;
begin
  Sha512Init(c);
  Sha512UpdateStr(c, s);
  Sha512Final(c, d);
  Sha512 := d;
end;

function Sha512Hex(const s: string): string;
begin
  Sha512Hex := BytesToHex(Sha512(s));
end;

function Sha384(const s: string): TSha384Digest;
var
  c: TSha512Context;
  d: TSha384Digest;
begin
  Sha384Init(c);
  Sha384UpdateStr(c, s);
  Sha384Final(c, d);
  Sha384 := d;
end;

function Sha384Hex(const s: string): string;
begin
  Sha384Hex := BytesToHex(Sha384(s));
end;

{ ---- the hash by name; HMAC, PBKDF2, HKDF ---- }

function HashSize(alg: THashAlg): longint;
begin
  case alg of
    haMd5: HashSize := 16;
    haSha1: HashSize := 20;
    haSha256: HashSize := 32;
    haSha384: HashSize := 48;
  else
    HashSize := 64;
  end;
end;

function HashBlockSize(alg: THashAlg): longint;
begin
  if (alg = haSha384) or (alg = haSha512) then
    HashBlockSize := 128
  else
    HashBlockSize := 64;
end;

function HashBytes(alg: THashAlg; const s: string): string;
  ensures length(result) >= 16;
var
  d16: TMd5Digest;
  d20: TSha1Digest;
  d32: TSha256Digest;
  d48: TSha384Digest;
  d64: TSha512Digest;
begin
  case alg of
    haMd5:
      begin
        d16 := Md5(s);
        HashBytes := BytesToStr(d16);
      end;
    haSha1:
      begin
        d20 := Sha1(s);
        HashBytes := BytesToStr(d20);
      end;
    haSha256:
      begin
        d32 := Sha256(s);
        HashBytes := BytesToStr(d32);
      end;
    haSha384:
      begin
        d48 := Sha384(s);
        HashBytes := BytesToStr(d48);
      end;
  else
    d64 := Sha512(s);
    HashBytes := BytesToStr(d64);
  end;
end;

function StrToHex(const s: string): string;
var
  r: string;
  i: longint;
begin
  SetLength(r, 2 * length(s));
  for i := 1 to length(s) do
  begin
    r[2 * i - 1] := HexDigits[(ord(s[i]) shr 4) + 1];
    r[2 * i] := HexDigits[(ord(s[i]) and 15) + 1];
  end;
  StrToHex := r;
end;

function HashHex(alg: THashAlg; const s: string): string;
begin
  HashHex := StrToHex(HashBytes(alg, s));
end;

{ the key padded with zeros to a block (hashed first when longer), xor
  the two pad bytes }
procedure hmacPads(alg: THashAlg; const key: string; var ipad, opad: string);
var
  bs, i, b: longint;
  k: string;
begin
  bs := HashBlockSize(alg);
  if length(key) > bs then
    k := HashBytes(alg, key)
  else
    k := key;
  SetLength(ipad, bs);
  SetLength(opad, bs);
  for i := 1 to bs do
  begin
    if i <= length(k) then
      b := ord(k[i])
    else
      b := 0;
    ipad[i] := chr(b xor $36);
    opad[i] := chr(b xor $5C);
  end;
end;

function hmacWith(alg: THashAlg; const ipad, opad, msg: string): string;
begin
  hmacWith := HashBytes(alg, opad + HashBytes(alg, ipad + msg));
end;

function HmacBytes(alg: THashAlg; const key, msg: string): string;
var
  ipad, opad: string;
begin
  hmacPads(alg, key, ipad, opad);
  HmacBytes := hmacWith(alg, ipad, opad, msg);
end;

function HmacHex(alg: THashAlg; const key, msg: string): string;
begin
  HmacHex := StrToHex(HmacBytes(alg, key, msg));
end;

function Pbkdf2(alg: THashAlg; const password, salt: string;
  iterations, dkLen: longint): string;
var
  ipad, opad, u, t, r, counter: string;
  hl, blocks, i, j, k: longint;
begin
  if (iterations < 1) or (dkLen < 0) then
    fail('Pbkdf2: iterations must be at least 1 and the length not negative');
  hmacPads(alg, password, ipad, opad);
  hl := HashSize(alg);
  blocks := (dkLen + hl - 1) div hl;
  r := '';
  SetLength(counter, 4);
  for i := 1 to blocks do
  begin
    counter[1] := chr((i shr 24) and 255);
    counter[2] := chr((i shr 16) and 255);
    counter[3] := chr((i shr 8) and 255);
    counter[4] := chr(i and 255);
    u := hmacWith(alg, ipad, opad, salt + counter);
    t := u;
    for j := 2 to iterations do
    begin
      u := hmacWith(alg, ipad, opad, u);
      for k := 1 to hl do
        t[k] := chr(ord(t[k]) xor ord(u[k]));
    end;
    r := r + t;
  end;
  SetLength(r, dkLen);
  Pbkdf2 := r;
end;

function HkdfExtract(alg: THashAlg; const salt, ikm: string): string;
var
  s: string;
begin
  s := salt;
  if length(s) = 0 then
  begin
    SetLength(s, HashSize(alg));
    FillChar(s[1], length(s), 0);
  end;
  HkdfExtract := HmacBytes(alg, s, ikm);
end;

function HkdfExpand(alg: THashAlg; const prk, info: string; len: longint): string;
var
  ipad, opad, t, r: string;
  i, n: longint;
begin
  if (len < 0) or (len > 255 * HashSize(alg)) then
    fail('HkdfExpand: the length is more than 255 hashes');
  hmacPads(alg, prk, ipad, opad);
  n := (len + HashSize(alg) - 1) div HashSize(alg);
  t := '';
  r := '';
  for i := 1 to n do
  begin
    t := hmacWith(alg, ipad, opad, t + info + chr(i));
    r := r + t;
  end;
  SetLength(r, len);
  HkdfExpand := r;
end;

function Hkdf(alg: THashAlg; const ikm, salt, info: string; len: longint): string;
begin
  Hkdf := HkdfExpand(alg, HkdfExtract(alg, salt, ikm), info, len);
end;

function ConstantTimeEquals(const a, b: string): boolean;
var
  i: longint;
  diff: longint;
begin
  if length(a) <> length(b) then
  begin
    ConstantTimeEquals := false;
    exit;
  end;
  diff := 0;
  for i := 1 to length(a) do
    diff := diff or (ord(a[i]) xor ord(b[i]));
  ConstantTimeEquals := diff = 0;
end;

function hexValue(c: char): longint;
begin
  case c of
    '0'..'9': hexValue := ord(c) - ord('0');
    'a'..'f': hexValue := ord(c) - ord('a') + 10;
    'A'..'F': hexValue := ord(c) - ord('A') + 10;
  else
    hexValue := -1;
  end;
end;

function HexDecode(const s: string; var r: string): boolean;
var
  i, hi, lo: longint;
begin
  HexDecode := false;
  r := '';
  if odd(length(s)) then
    exit;
  SetLength(r, length(s) div 2);
  for i := 1 to length(s) div 2 do
  begin
    hi := hexValue(s[2 * i - 1]);
    lo := hexValue(s[2 * i]);
    if (hi < 0) or (lo < 0) then
    begin
      r := '';
      exit;
    end;
    r[i] := chr(hi * 16 + lo);
  end;
  HexDecode := true;
end;

function Base64UrlEncode(const s: string): string;
var
  r: string;
  i, n: longint;
begin
  r := Base64Encode(s);
  n := length(r);
  while (n > 0) and (r[n] = '=') do
    n := n - 1;
  SetLength(r, n);
  for i := 1 to n do
    if r[i] = '+' then
      r[i] := '-'
    else if r[i] = '/' then
      r[i] := '_';
  Base64UrlEncode := r;
end;

function Base64UrlDecode(const s: string; var r: string): boolean;
var
  t: string;
  i: longint;
begin
  Base64UrlDecode := false;
  r := '';
  if length(s) mod 4 = 1 then
    exit;
  t := s;
  for i := 1 to length(t) do
    case t[i] of
      '+', '/', '=': exit;
      '-': t[i] := '+';
      '_': t[i] := '/';
    end;
  while length(t) mod 4 <> 0 do
    t := t + '=';
  Base64UrlDecode := Base64Decode(t, r);
end;

{ ---- checksums ---- }

var
  crcTab: array[0..255] of cardinal;
  crcTabC: array[0..255] of cardinal;

procedure makeCrcTables;
var
  i, k: longint;
  c, d: cardinal;
begin
  for i := 0 to 255 do
  begin
    c := cardinal(i);
    d := cardinal(i);
    for k := 1 to 8 do
    begin
      if (c and 1) <> 0 then c := (c shr 1) xor $EDB88320 else c := c shr 1;
      if (d and 1) <> 0 then d := (d shr 1) xor $82F63B78 else d := d shr 1;
    end;
    crcTab[i] := c;
    crcTabC[i] := d;
  end;
end;

function Crc32Update(crc: cardinal; p: pointer; n: int64): cardinal;
var
  src: PChar;
  c: cardinal;
begin
  src := PChar(p);
  c := crc xor $FFFFFFFF;
  while n > 0 do
  begin
    c := crcTab[(c xor cardinal(ord(src^))) and 255] xor (c shr 8);
    src := src + 1;
    n := n - 1;
  end;
  Crc32Update := c xor $FFFFFFFF;
end;

function Crc32(const s: string): cardinal;
begin
  if length(s) = 0 then
    Crc32 := 0
  else
    Crc32 := Crc32Update(0, @s[1], length(s));
end;

function Crc32cUpdate(crc: cardinal; p: pointer; n: int64): cardinal;
var
  src: PChar;
  c: cardinal;
begin
  src := PChar(p);
  c := crc xor $FFFFFFFF;
  while n > 0 do
  begin
    c := crcTabC[(c xor cardinal(ord(src^))) and 255] xor (c shr 8);
    src := src + 1;
    n := n - 1;
  end;
  Crc32cUpdate := c xor $FFFFFFFF;
end;

function Crc32c(const s: string): cardinal;
begin
  if length(s) = 0 then
    Crc32c := 0
  else
    Crc32c := Crc32cUpdate(0, @s[1], length(s));
end;

function Adler32Update(adler: cardinal; p: pointer; n: int64): cardinal;
var
  src: PChar;
  a, b: cardinal;
  k: longint;
begin
  src := PChar(p);
  a := adler and $FFFF;
  b := adler shr 16;
  while n > 0 do
  begin
    k := 5552; { the most bytes before b can overflow 32 bits }
    if k > n then
      k := longint(n);
    n := n - k;
    while k > 0 do
    begin
      a := a + cardinal(ord(src^));
      b := b + a;
      src := src + 1;
      k := k - 1;
    end;
    a := a mod 65521;
    b := b mod 65521;
  end;
  Adler32Update := (b shl 16) or a;
end;

function Adler32(const s: string): cardinal;
begin
  if length(s) = 0 then
    Adler32 := 1
  else
    Adler32 := Adler32Update(1, @s[1], length(s));
end;

{ ---- FNV-1a and xxHash ---- }

function Fnv1a32(const s: string): cardinal;
var
  h: cardinal;
  i: longint;
begin
  h := $811C9DC5;
  for i := 1 to length(s) do
    h := (h xor cardinal(ord(s[i]))) * $01000193;
  Fnv1a32 := h;
end;

function Fnv1a64(const s: string): qword;
var
  h: qword;
  i: longint;
begin
  h := qword($CBF29CE484222325);
  for i := 1 to length(s) do
    h := (h xor qword(ord(s[i]))) * $100000001B3;
  Fnv1a64 := h;
end;

const
  X32P1 = $9E3779B1;
  X32P2 = $85EBCA77;
  X32P3 = $C2B2AE3D;
  X32P4 = $27D4EB2F;
  X32P5 = $165667B1;

function rd32(src: PChar): cardinal;
var
  x: cardinal;
begin
  Move(src^, x, 4);
  rd32 := x;
end;

function rd64(src: PChar): qword;
var
  x: qword;
begin
  Move(src^, x, 8);
  rd64 := x;
end;

function x32round(acc, v: cardinal): cardinal;
begin
  x32round := rol(acc + v * X32P2, 13) * X32P1;
end;

function Xxh32Buf(p: pointer; n: int64; seed: cardinal): cardinal;
var
  src: PChar;
  len: int64;
  h, v1, v2, v3, v4: cardinal;
begin
  src := PChar(p);
  len := n;
  if n >= 16 then
  begin
    v1 := seed + X32P1 + X32P2;
    v2 := seed + X32P2;
    v3 := seed;
    v4 := seed - X32P1;
    while n >= 16 do
    begin
      v1 := x32round(v1, rd32(src));
      v2 := x32round(v2, rd32(src + 4));
      v3 := x32round(v3, rd32(src + 8));
      v4 := x32round(v4, rd32(src + 12));
      src := src + 16;
      n := n - 16;
    end;
    h := rol(v1, 1) + rol(v2, 7) + rol(v3, 12) + rol(v4, 18);
  end
  else
    h := seed + X32P5;
  h := h + cardinal(len);
  while n >= 4 do
  begin
    h := rol(h + rd32(src) * X32P3, 17) * X32P4;
    src := src + 4;
    n := n - 4;
  end;
  while n > 0 do
  begin
    h := rol(h + cardinal(ord(src^)) * X32P5, 11) * X32P1;
    src := src + 1;
    n := n - 1;
  end;
  h := h xor (h shr 15);
  h := h * X32P2;
  h := h xor (h shr 13);
  h := h * X32P3;
  h := h xor (h shr 16);
  Xxh32Buf := h;
end;

function Xxh32(const s: string; seed: cardinal): cardinal;
begin
  if length(s) = 0 then
    Xxh32 := Xxh32Buf(nil, 0, seed)
  else
    Xxh32 := Xxh32Buf(@s[1], length(s), seed);
end;

const
  X64P1: qword = qword($9E3779B185EBCA87);
  X64P2: qword = qword($C2B2AE3D27D4EB4F);
  X64P3 = $165667B19E3779F9;
  X64P4: qword = qword($85EBCA77C2B2AE63);
  X64P5 = $27D4EB2F165667C5;

function x64round(acc, v: qword): qword;
begin
  x64round := rol64(acc + v * X64P2, 31) * X64P1;
end;

function x64merge(acc, v: qword): qword;
begin
  x64merge := (acc xor x64round(0, v)) * X64P1 + X64P4;
end;

function Xxh64Buf(p: pointer; n: int64; seed: qword): qword;
var
  src: PChar;
  len: int64;
  h, v1, v2, v3, v4: qword;
begin
  src := PChar(p);
  len := n;
  if n >= 32 then
  begin
    v1 := seed + X64P1 + X64P2;
    v2 := seed + X64P2;
    v3 := seed;
    v4 := seed - X64P1;
    while n >= 32 do
    begin
      v1 := x64round(v1, rd64(src));
      v2 := x64round(v2, rd64(src + 8));
      v3 := x64round(v3, rd64(src + 16));
      v4 := x64round(v4, rd64(src + 24));
      src := src + 32;
      n := n - 32;
    end;
    h := rol64(v1, 1) + rol64(v2, 7) + rol64(v3, 12) + rol64(v4, 18);
    h := x64merge(h, v1);
    h := x64merge(h, v2);
    h := x64merge(h, v3);
    h := x64merge(h, v4);
  end
  else
    h := seed + X64P5;
  h := h + qword(len);
  while n >= 8 do
  begin
    h := rol64(h xor x64round(0, rd64(src)), 27) * X64P1 + X64P4;
    src := src + 8;
    n := n - 8;
  end;
  if n >= 4 then
  begin
    h := rol64(h xor (qword(rd32(src)) * X64P1), 23) * X64P2 + X64P3;
    src := src + 4;
    n := n - 4;
  end;
  while n > 0 do
  begin
    h := rol64(h xor (qword(ord(src^)) * X64P5), 11) * X64P1;
    src := src + 1;
    n := n - 1;
  end;
  h := h xor (h shr 33);
  h := h * X64P2;
  h := h xor (h shr 29);
  h := h * X64P3;
  h := h xor (h shr 32);
  Xxh64Buf := h;
end;

function Xxh64(const s: string; seed: qword): qword;
begin
  if length(s) = 0 then
    Xxh64 := Xxh64Buf(nil, 0, seed)
  else
    Xxh64 := Xxh64Buf(@s[1], length(s), seed);
end;

{ ---- random ---- }

function osRandomBytes(var buf; n: longint): longint; cdecl; external name '__pas_sys_random_bytes';

procedure RandomFill(var buf; n: longint);
begin
  if n <= 0 then
    exit;
  if osRandomBytes(buf, n) = 0 then
    fail('no random bytes from the operating system');
end;

function RandomBytes(n: longint): string;
var
  r: string;
begin
  if n <= 0 then
  begin
    RandomBytes := '';
    exit;
  end;
  SetLength(r, n);
  RandomFill(r[1], n);
  RandomBytes := r;
end;

function RandomHex(n: longint): string;
begin
  RandomHex := StrToHex(RandomBytes(n));
end;

function RandomUInt32: cardinal;
var
  x: cardinal;
begin
  RandomFill(x, 4);
  RandomUInt32 := x;
end;

function RandomUInt64: qword;
var
  x: qword;
begin
  RandomFill(x, 8);
  RandomUInt64 := x;
end;

function RandomUInt32Below(n: cardinal): cardinal;
var
  limit, v: cardinal;
begin
  if n = 0 then
  begin
    RandomUInt32Below := 0;
    exit;
  end;
  limit := (cardinal(0) - n) mod n; { 2^32 mod n: values below it are the biased ones }
  repeat
    v := RandomUInt32;
  until v >= limit;
  RandomUInt32Below := v mod n;
end;

initialization
  makeCrcTables;

end.
