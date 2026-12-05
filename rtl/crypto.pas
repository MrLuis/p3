{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's Crypto: authenticated encryption in software, written in the Turbo
  dialect (as Hashes is) so that every mode with units can use it.

    ChaCha20-Poly1305 (RFC 8439): ChaCha20Poly1305Seal, ChaCha20Poly1305Open
    AES-GCM (NIST SP 800-38D), keys of 16, 24 or 32 bytes: AesGcmSeal, AesGcmOpen
    the pieces: ChaCha20Xor (the stream cipher), Poly1305Mac (the one-time MAC)

  Keys, nonces and data are strings of bytes, as in Hashes. Seal gives the
  ciphertext followed by the 16 bytes of the tag; Open takes that and
  returns false, with plain = '', if the tag is wrong (the data was changed,
  or the key, nonce or additional data differ): nothing of an unauthenticated
  message is ever handed out. The tag is compared in constant time.

  What the caller must do:
    - NEVER use one nonce twice with one key: with either cipher that gives
      away the plain text and lets forgeries through. 12 random bytes
      (RandomBytes in Hashes) are safe for about 2^32 messages per key;
      a counter is safe for any number.
    - The additional data (aad) is authenticated, not encrypted: headers,
      ids, anything that must not be swapped between messages.
  Both ciphers here use only adds, rotates, xors and the S-box lookups of
  AES: ChaCha20-Poly1305 has no table lookups that depend on the key, AES-GCM
  does (the S-box), which is a cache-timing risk on machines that share a
  cache with an attacker. Where that matters, prefer ChaCha20-Poly1305. A
  wrong key length, nonce length or sealed text shorter than a tag fails (an
  Exception in --mode=objfpc, a runtime error in --mode=tp), except that Open
  gives false for a sealed text shorter than a tag. }
unit crypto;

{$H+}

interface

{ key: 32 bytes, nonce: 12 bytes; counter: the block to begin with (RFC 8439
  uses 1 for the data of a message). The same call encrypts and decrypts. }
function ChaCha20Xor(const key, nonce: string; counter: cardinal;
  const data: string): string;

{ the 16 byte tag of msg under a 32 byte one-time key; each key once }
function Poly1305Mac(const key, msg: string): string;

function ChaCha20Poly1305Seal(const key, nonce, aad, plain: string): string;
function ChaCha20Poly1305Open(const key, nonce, aad, sealed: string;
  var plain: string): boolean;

{ the nonce is 12 bytes (the length every protocol uses) }
function AesGcmSeal(const key, nonce, aad, plain: string): string;
function AesGcmOpen(const key, nonce, aad, sealed: string;
  var plain: string): boolean;

implementation

uses hashes;

{$R-}{$Q-}

procedure rt_error(msg: pchar); cdecl; external name '__pas_runtime_error';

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

function rol(x: cardinal; n: longint): cardinal;
begin
  rol := (x shl n) or (x shr (32 - n));
end;

function le32s(const s: string; i: longint): cardinal;
begin
  le32s := cardinal(ord(s[i])) or (cardinal(ord(s[i + 1])) shl 8) or
           (cardinal(ord(s[i + 2])) shl 16) or (cardinal(ord(s[i + 3])) shl 24);
end;

procedure putLe32(var s: string; i: longint; v: cardinal);
begin
  s[i] := chr(v and 255);
  s[i + 1] := chr((v shr 8) and 255);
  s[i + 2] := chr((v shr 16) and 255);
  s[i + 3] := chr((v shr 24) and 255);
end;

{ ---- ChaCha20 ---- }

type
  TWords16 = array[0..15] of cardinal;

procedure quarter(var x: TWords16; a, b, c, d: longint);
begin
  x[a] := x[a] + x[b]; x[d] := rol(x[d] xor x[a], 16);
  x[c] := x[c] + x[d]; x[b] := rol(x[b] xor x[c], 12);
  x[a] := x[a] + x[b]; x[d] := rol(x[d] xor x[a], 8);
  x[c] := x[c] + x[d]; x[b] := rol(x[b] xor x[c], 7);
end;

{ the 64 byte block for a counter }
procedure chachaBlock(const key, nonce: string; counter: cardinal; var out: string);
var
  st, x: TWords16;
  i: longint;
begin
  st[0] := $61707865; st[1] := $3320646E; st[2] := $79622D32; st[3] := $6B206574;
  for i := 0 to 7 do
    st[4 + i] := le32s(key, 1 + 4 * i);
  st[12] := counter;
  for i := 0 to 2 do
    st[13 + i] := le32s(nonce, 1 + 4 * i);
  x := st;
  for i := 1 to 10 do
  begin
    quarter(x, 0, 4, 8, 12); quarter(x, 1, 5, 9, 13);
    quarter(x, 2, 6, 10, 14); quarter(x, 3, 7, 11, 15);
    quarter(x, 0, 5, 10, 15); quarter(x, 1, 6, 11, 12);
    quarter(x, 2, 7, 8, 13); quarter(x, 3, 4, 9, 14);
  end;
  SetLength(out, 64);
  for i := 0 to 15 do
    putLe32(out, 1 + 4 * i, x[i] + st[i]);
end;

function ChaCha20Xor(const key, nonce: string; counter: cardinal;
  const data: string): string;
var
  r, blk: string;
  i, n, k, m: longint;
begin
  if length(key) <> 32 then
    fail('ChaCha20: the key is 32 bytes');
  if length(nonce) <> 12 then
    fail('ChaCha20: the nonce is 12 bytes');
  n := length(data);
  SetLength(r, n);
  i := 1;
  while i <= n do
  begin
    chachaBlock(key, nonce, counter, blk);
    counter := counter + 1;
    k := n - i + 1;
    if k > 64 then
      k := 64;
    for m := 1 to k do
    begin
      r[i] := chr(ord(data[i]) xor ord(blk[m]));
      i := i + 1;
    end;
  end;
  ChaCha20Xor := r;
end;

{ ---- Poly1305: 26 bit limbs, products in 64 bits ---- }

function Poly1305Mac(const key, msg: string): string;
var
  r0, r1, r2, r3, r4, s1, s2, s3, s4: qword;
  h0, h1, h2, h3, h4: qword;
  d0, d1, d2, d3, d4, c: qword;
  g0, g1, g2, g3, g4, mask: qword;
  b: array[0..15] of byte;
  i, n, k, pos: longint;
  hibit: qword;
  f: qword;
  t0, t1, t2, t3: qword;
  r: string;

  function w(o: longint): qword;
  begin
    w := qword(b[o]) or (qword(b[o + 1]) shl 8) or (qword(b[o + 2]) shl 16) or
         (qword(b[o + 3]) shl 24);
  end;

begin
  if length(key) <> 32 then
    fail('Poly1305: the key is 32 bytes');
  for i := 0 to 15 do
    b[i] := ord(key[i + 1]);
  r0 := w(0) and $3FFFFFF;
  r1 := (w(3) shr 2) and $3FFFF03;
  r2 := (w(6) shr 4) and $3FFC0FF;
  r3 := (w(9) shr 6) and $3F03FFF;
  r4 := (w(12) shr 8) and $00FFFFF;
  s1 := r1 * 5; s2 := r2 * 5; s3 := r3 * 5; s4 := r4 * 5;
  h0 := 0; h1 := 0; h2 := 0; h3 := 0; h4 := 0;
  n := length(msg);
  pos := 1;
  while pos <= n do
  begin
    k := n - pos + 1;
    if k >= 16 then
    begin
      k := 16;
      hibit := qword(1) shl 24;
      for i := 0 to 15 do
        b[i] := ord(msg[pos + i]);
    end
    else
    begin
      hibit := 0;
      for i := 0 to 15 do
        b[i] := 0;
      for i := 0 to k - 1 do
        b[i] := ord(msg[pos + i]);
      b[k] := 1;
    end;
    pos := pos + 16;
    h0 := h0 + (w(0) and $3FFFFFF);
    h1 := h1 + ((w(3) shr 2) and $3FFFFFF);
    h2 := h2 + ((w(6) shr 4) and $3FFFFFF);
    h3 := h3 + ((w(9) shr 6) and $3FFFFFF);
    h4 := h4 + ((w(12) shr 8) or hibit);
    d0 := h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1;
    d1 := h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2;
    d2 := h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3;
    d3 := h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4;
    d4 := h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0;
    c := d0 shr 26; h0 := d0 and $3FFFFFF;
    d1 := d1 + c; c := d1 shr 26; h1 := d1 and $3FFFFFF;
    d2 := d2 + c; c := d2 shr 26; h2 := d2 and $3FFFFFF;
    d3 := d3 + c; c := d3 shr 26; h3 := d3 and $3FFFFFF;
    d4 := d4 + c; c := d4 shr 26; h4 := d4 and $3FFFFFF;
    h0 := h0 + c * 5; c := h0 shr 26; h0 := h0 and $3FFFFFF;
    h1 := h1 + c;
  end;
  { fully carry h }
  c := h1 shr 26; h1 := h1 and $3FFFFFF;
  h2 := h2 + c; c := h2 shr 26; h2 := h2 and $3FFFFFF;
  h3 := h3 + c; c := h3 shr 26; h3 := h3 and $3FFFFFF;
  h4 := h4 + c; c := h4 shr 26; h4 := h4 and $3FFFFFF;
  h0 := h0 + c * 5; c := h0 shr 26; h0 := h0 and $3FFFFFF;
  h1 := h1 + c;
  { h - p: g = h + 5 - 2^130 }
  g0 := h0 + 5; c := g0 shr 26; g0 := g0 and $3FFFFFF;
  g1 := h1 + c; c := g1 shr 26; g1 := g1 and $3FFFFFF;
  g2 := h2 + c; c := g2 shr 26; g2 := g2 and $3FFFFFF;
  g3 := h3 + c; c := g3 shr 26; g3 := g3 and $3FFFFFF;
  g4 := (h4 + c) - (qword(1) shl 26);
  { g4's top bit is set when h < p: keep h; else keep g }
  mask := (g4 shr 63) - 1;
  g0 := g0 and mask; g1 := g1 and mask; g2 := g2 and mask;
  g3 := g3 and mask; g4 := g4 and mask;
  mask := not mask;
  h0 := (h0 and mask) or g0;
  h1 := (h1 and mask) or g1;
  h2 := (h2 and mask) or g2;
  h3 := (h3 and mask) or g3;
  h4 := (h4 and mask) or (g4 and $3FFFFFF);
  { h as four 32 bit words, plus the key's second half }
  t0 := (h0 or (h1 shl 26)) and $FFFFFFFF;
  t1 := ((h1 shr 6) or (h2 shl 20)) and $FFFFFFFF;
  t2 := ((h2 shr 12) or (h3 shl 14)) and $FFFFFFFF;
  t3 := ((h3 shr 18) or (h4 shl 8)) and $FFFFFFFF;
  f := t0 + le32s(key, 17);
  t0 := f and $FFFFFFFF;
  f := t1 + le32s(key, 21) + (f shr 32);
  t1 := f and $FFFFFFFF;
  f := t2 + le32s(key, 25) + (f shr 32);
  t2 := f and $FFFFFFFF;
  f := t3 + le32s(key, 29) + (f shr 32);
  t3 := f and $FFFFFFFF;
  SetLength(r, 16);
  putLe32(r, 1, cardinal(t0));
  putLe32(r, 5, cardinal(t1));
  putLe32(r, 9, cardinal(t2));
  putLe32(r, 13, cardinal(t3));
  Poly1305Mac := r;
end;

{ ---- the AEAD pieces both ciphers share ---- }

const
  TagLen = 16;

function zeros(n: longint): string;
var
  s: string;
begin
  SetLength(s, n);
  if n > 0 then
    FillChar(s[1], n, 0);
  zeros := s;
end;

{ n zero bytes to bring a length up to a multiple of 16 }
function pad16(n: longint): string;
begin
  pad16 := zeros((16 - n mod 16) mod 16);
end;

function le64str(n: int64): string;
var
  s: string;
  i: longint;
begin
  SetLength(s, 8);
  for i := 0 to 7 do
    s[i + 1] := chr((n shr (8 * i)) and 255);
  le64str := s;
end;

function be64str(n: int64): string;
var
  s: string;
  i: longint;
begin
  SetLength(s, 8);
  for i := 0 to 7 do
    s[8 - i] := chr((n shr (8 * i)) and 255);
  be64str := s;
end;

function chachaTag(const key, nonce, aad, ct: string): string;
var
  otk: string;
begin
  otk := ChaCha20Xor(key, nonce, 0, zeros(32));
  chachaTag := Poly1305Mac(otk, aad + pad16(length(aad)) + ct + pad16(length(ct)) +
    le64str(length(aad)) + le64str(length(ct)));
end;

function ChaCha20Poly1305Seal(const key, nonce, aad, plain: string): string;
var
  ct: string;
begin
  ct := ChaCha20Xor(key, nonce, 1, plain);
  ChaCha20Poly1305Seal := ct + chachaTag(key, nonce, aad, ct);
end;

function ChaCha20Poly1305Open(const key, nonce, aad, sealed: string;
  var plain: string): boolean;
var
  ct: string;
begin
  ChaCha20Poly1305Open := false;
  plain := '';
  if length(sealed) < TagLen then
    exit;
  ct := Copy(sealed, 1, length(sealed) - TagLen);
  if not ConstantTimeEquals(chachaTag(key, nonce, aad, ct),
                            Copy(sealed, length(sealed) - TagLen + 1, TagLen)) then
    exit;
  plain := ChaCha20Xor(key, nonce, 1, ct);
  ChaCha20Poly1305Open := true;
end;

{ ---- AES (encryption only: GCM runs the cipher forwards) ---- }

const
  Sbox: array[0..255] of byte = (
    $63, $7C, $77, $7B, $F2, $6B, $6F, $C5, $30, $01, $67, $2B, $FE, $D7, $AB, $76,
    $CA, $82, $C9, $7D, $FA, $59, $47, $F0, $AD, $D4, $A2, $AF, $9C, $A4, $72, $C0,
    $B7, $FD, $93, $26, $36, $3F, $F7, $CC, $34, $A5, $E5, $F1, $71, $D8, $31, $15,
    $04, $C7, $23, $C3, $18, $96, $05, $9A, $07, $12, $80, $E2, $EB, $27, $B2, $75,
    $09, $83, $2C, $1A, $1B, $6E, $5A, $A0, $52, $3B, $D6, $B3, $29, $E3, $2F, $84,
    $53, $D1, $00, $ED, $20, $FC, $B1, $5B, $6A, $CB, $BE, $39, $4A, $4C, $58, $CF,
    $D0, $EF, $AA, $FB, $43, $4D, $33, $85, $45, $F9, $02, $7F, $50, $3C, $9F, $A8,
    $51, $A3, $40, $8F, $92, $9D, $38, $F5, $BC, $B6, $DA, $21, $10, $FF, $F3, $D2,
    $CD, $0C, $13, $EC, $5F, $97, $44, $17, $C4, $A7, $7E, $3D, $64, $5D, $19, $73,
    $60, $81, $4F, $DC, $22, $2A, $90, $88, $46, $EE, $B8, $14, $DE, $5E, $0B, $DB,
    $E0, $32, $3A, $0A, $49, $06, $24, $5C, $C2, $D3, $AC, $62, $91, $95, $E4, $79,
    $E7, $C8, $37, $6D, $8D, $D5, $4E, $A9, $6C, $56, $F4, $EA, $65, $7A, $AE, $08,
    $BA, $78, $25, $2E, $1C, $A6, $B4, $C6, $E8, $DD, $74, $1F, $4B, $BD, $8B, $8A,
    $70, $3E, $B5, $66, $48, $03, $F6, $0E, $61, $35, $57, $B9, $86, $C1, $1D, $9E,
    $E1, $F8, $98, $11, $69, $D9, $8E, $94, $9B, $1E, $87, $E9, $CE, $55, $28, $DF,
    $8C, $A1, $89, $0D, $BF, $E6, $42, $68, $41, $99, $2D, $0F, $B0, $54, $BB, $16);

type
  TAesKey = record
    rounds: longint;
    w: array[0..59] of cardinal;   { the round keys as words, big endian }
  end;
  TAesBlock = array[0..15] of byte;

function subWord(x: cardinal): cardinal;
begin
  subWord := (cardinal(Sbox[x shr 24]) shl 24) or
             (cardinal(Sbox[(x shr 16) and 255]) shl 16) or
             (cardinal(Sbox[(x shr 8) and 255]) shl 8) or cardinal(Sbox[x and 255]);
end;

procedure aesExpand(const key: string; var k: TAesKey);
var
  nk, i: longint;
  t, rcon: cardinal;
begin
  nk := length(key) div 4;
  if (length(key) <> 16) and (length(key) <> 24) and (length(key) <> 32) then
    fail('AES: the key is 16, 24 or 32 bytes');
  k.rounds := nk + 6;
  for i := 0 to nk - 1 do
    k.w[i] := (cardinal(ord(key[4 * i + 1])) shl 24) or (cardinal(ord(key[4 * i + 2])) shl 16) or
              (cardinal(ord(key[4 * i + 3])) shl 8) or cardinal(ord(key[4 * i + 4]));
  rcon := 1;
  for i := nk to 4 * (k.rounds + 1) - 1 do
  begin
    t := k.w[i - 1];
    if i mod nk = 0 then
    begin
      t := subWord((t shl 8) or (t shr 24)) xor (rcon shl 24);
      rcon := rcon shl 1;
      if rcon > 255 then
        rcon := rcon xor $11B;
    end
    else if (nk > 6) and (i mod nk = 4) then
      t := subWord(t);
    k.w[i] := k.w[i - nk] xor t;
  end;
end;

function xtime(a: longint): longint;
begin
  a := a shl 1;
  xtime := (a xor ((a shr 8) * $11B)) and 255;
end;

procedure addRoundKey(var s: TAesBlock; const k: TAesKey; round: longint);
var
  c: longint;
  w: cardinal;
begin
  for c := 0 to 3 do
  begin
    w := k.w[4 * round + c];
    s[4 * c] := s[4 * c] xor byte(w shr 24);
    s[4 * c + 1] := s[4 * c + 1] xor byte(w shr 16);
    s[4 * c + 2] := s[4 * c + 2] xor byte(w shr 8);
    s[4 * c + 3] := s[4 * c + 3] xor byte(w);
  end;
end;

procedure aesEncrypt(const k: TAesKey; var s: TAesBlock);
var
  t: TAesBlock;
  r, i, c: longint;
  a0, a1, a2, a3: longint;
begin
  addRoundKey(s, k, 0);
  for r := 1 to k.rounds do
  begin
    { SubBytes and ShiftRows: byte (row i, column c) comes from column c + i }
    for c := 0 to 3 do
      for i := 0 to 3 do
        t[4 * c + i] := Sbox[s[4 * ((c + i) mod 4) + i]];
    if r < k.rounds then
      for c := 0 to 3 do
      begin
        a0 := t[4 * c]; a1 := t[4 * c + 1]; a2 := t[4 * c + 2]; a3 := t[4 * c + 3];
        s[4 * c] := xtime(a0) xor (xtime(a1) xor a1) xor a2 xor a3;
        s[4 * c + 1] := a0 xor xtime(a1) xor (xtime(a2) xor a2) xor a3;
        s[4 * c + 2] := a0 xor a1 xor xtime(a2) xor (xtime(a3) xor a3);
        s[4 * c + 3] := (xtime(a0) xor a0) xor a1 xor a2 xor xtime(a3);
      end
    else
      s := t;
    addRoundKey(s, k, r);
  end;
end;

{ ---- GCM ---- }

type
  TGf = record
    hi, lo: qword;   { a 128 bit block, big endian: hi holds the first 8 bytes }
  end;

function blockToGf(const b: TAesBlock): TGf;
var
  i: longint;
  g: TGf;
begin
  g.hi := 0;
  g.lo := 0;
  for i := 0 to 7 do
  begin
    g.hi := (g.hi shl 8) or b[i];
    g.lo := (g.lo shl 8) or b[8 + i];
  end;
  blockToGf := g;
end;

{ x * h in GF(2^128) with GCM's bit order, the same steps whatever the bits }
function gfMul(const x, h: TGf): TGf;
var
  z, v: TGf;
  i: longint;
  m: qword;
  bit: qword;
begin
  z.hi := 0;
  z.lo := 0;
  v := h;
  for i := 0 to 127 do
  begin
    if i < 64 then
      bit := (x.hi shr (63 - i)) and 1
    else
      bit := (x.lo shr (127 - i)) and 1;
    m := qword(0) - bit;
    z.hi := z.hi xor (v.hi and m);
    z.lo := z.lo xor (v.lo and m);
    m := qword(0) - (v.lo and 1);
    v.lo := (v.lo shr 1) or (v.hi shl 63);
    v.hi := (v.hi shr 1) xor (m and qword($E100000000000000));
  end;
  gfMul := z;
end;

{ y := (y xor the 16 bytes at s[pos]) * h, the last block padded with zeros }
procedure ghashData(var y: TGf; const h: TGf; const s: string);
var
  b: TAesBlock;
  pos, i, k: longint;
  g: TGf;
begin
  pos := 1;
  while pos <= length(s) do
  begin
    k := length(s) - pos + 1;
    if k > 16 then
      k := 16;
    for i := 0 to 15 do
      b[i] := 0;
    for i := 0 to k - 1 do
      b[i] := ord(s[pos + i]);
    g := blockToGf(b);
    y.hi := y.hi xor g.hi;
    y.lo := y.lo xor g.lo;
    y := gfMul(y, h);
    pos := pos + 16;
  end;
end;

function gcmTag(const k: TAesKey; const h: TGf; const nonce, aad, ct: string): string;
var
  y: TGf;
  b: TAesBlock;
  i: longint;
  s, lens: string;
  t: string;
begin
  y.hi := 0;
  y.lo := 0;
  ghashData(y, h, aad);
  ghashData(y, h, ct);
  lens := be64str(int64(length(aad)) * 8) + be64str(int64(length(ct)) * 8);
  ghashData(y, h, lens);
  { E(K, J0) xor the hash, J0 = nonce, 1 }
  for i := 0 to 11 do
    b[i] := ord(nonce[i + 1]);
  b[12] := 0; b[13] := 0; b[14] := 0; b[15] := 1;
  aesEncrypt(k, b);
  SetLength(t, 16);
  s := be64str(int64(y.hi)) + be64str(int64(y.lo));
  for i := 1 to 16 do
    t[i] := chr(ord(s[i]) xor b[i - 1]);
  gcmTag := t;
end;

{ CTR from counter 2 (counter 1 is the tag's) }
function gcmCtr(const k: TAesKey; const nonce, data: string): string;
var
  r: string;
  b: TAesBlock;
  ctr: cardinal;
  i, pos, n: longint;
begin
  n := length(data);
  SetLength(r, n);
  ctr := 2;
  pos := 1;
  while pos <= n do
  begin
    for i := 0 to 11 do
      b[i] := ord(nonce[i + 1]);
    b[12] := byte(ctr shr 24); b[13] := byte(ctr shr 16);
    b[14] := byte(ctr shr 8); b[15] := byte(ctr);
    aesEncrypt(k, b);
    ctr := ctr + 1;
    for i := 0 to 15 do
      if pos + i <= n then
        r[pos + i] := chr(ord(data[pos + i]) xor b[i]);
    pos := pos + 16;
  end;
  gcmCtr := r;
end;

procedure gcmSetup(const key, nonce: string; var k: TAesKey; var h: TGf);
var
  b: TAesBlock;
  i: longint;
begin
  if length(nonce) <> 12 then
    fail('AES-GCM: the nonce is 12 bytes');
  aesExpand(key, k);
  for i := 0 to 15 do
    b[i] := 0;
  aesEncrypt(k, b);
  h := blockToGf(b);
end;

function AesGcmSeal(const key, nonce, aad, plain: string): string;
var
  k: TAesKey;
  h: TGf;
  ct: string;
begin
  gcmSetup(key, nonce, k, h);
  ct := gcmCtr(k, nonce, plain);
  AesGcmSeal := ct + gcmTag(k, h, nonce, aad, ct);
end;

function AesGcmOpen(const key, nonce, aad, sealed: string;
  var plain: string): boolean;
var
  k: TAesKey;
  h: TGf;
  ct: string;
begin
  AesGcmOpen := false;
  plain := '';
  gcmSetup(key, nonce, k, h);
  if length(sealed) < TagLen then
    exit;
  ct := Copy(sealed, 1, length(sealed) - TagLen);
  if not ConstantTimeEquals(gcmTag(k, h, nonce, aad, ct),
                            Copy(sealed, length(sealed) - TagLen + 1, TagLen)) then
    exit;
  plain := gcmCtr(k, nonce, ct);
  AesGcmOpen := true;
end;

end.
