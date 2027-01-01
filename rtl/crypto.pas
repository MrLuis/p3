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

uses hashes;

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

{ ---- X25519 key agreement (RFC 7748) ----
  Private and public keys are 32 bytes. X25519Shared returns false (with
  shared = '') when peerPub is a low-order point that yields the all-zero
  shared secret. }
function X25519PublicKey(const privKey: string): string;
function X25519Shared(const privKey, peerPub: string; var shared: string): boolean;

{ ---- Ed25519 signatures (RFC 8032) ----
  seed and public keys are 32 bytes; signatures are 64 bytes. Verify
  refuses non-canonical encodings and S >= L. }
function Ed25519PublicKey(const seed: string): string;
function Ed25519Sign(const seed, msg: string): string;
function Ed25519Verify(const pubKey, msg, sig: string): boolean;

{ ---- NIST P-256 (secp256r1) & P-384 (secp384r1) ECDH and ECDSA ----
  Private keys are big-endian scalars (32 bytes for P-256, 48 for P-384)
  in 1..n-1. Public keys are uncompressed SEC1 points: $04 || X || Y
  (65 bytes for P-256, 97 for P-384). EcdsaP256Sign uses deterministic
  RFC 6979 nonces (HMAC-SHA-256) and returns an ASN.1 DER SEQUENCE (r, s)
  signature, as TLS 1.3 and X.509 expect; Verify takes strict DER. }
function P256PublicKey(const privKey: string): string;
function P256Shared(const privKey, peerPub: string; var shared: string): boolean;
function EcdsaRawToDer(const rawSig: string): string;
function EcdsaDerToRaw(const derSig: string; coordLen: longint; var rawSig: string): boolean;
function EcdsaP256Sign(const privKey, digest32: string): string;
function EcdsaP256Verify(const pubKey, digest32, derSig: string): boolean;
function P384PublicKey(const privKey: string): string;
function EcdsaP384Verify(const pubKey, digest48, derSig: string): boolean;

{ ---- RSA signatures (RFC 8017: PKCS#1 v1.5 and RSASSA-PSS, up to 4096 bits) ----
  modulus, exponent, privExponent and sig are big-endian unsigned byte
  strings (modulus stripped of leading zero bytes or matching sig's length).
  alg is haSha256, haSha384 or haSha512. In RsaVerifyPss, saltLen = -1 means
  HashSize(alg) (what TLS 1.3 rsa_pss_rsae_* uses). }
function RsaVerifyPkcs1(alg: THashAlg; const modulus, exponent, msg, sig: string): boolean;
function RsaVerifyPss(alg: THashAlg; const modulus, exponent, msg, sig: string;
  saltLen: longint): boolean;
function RsaSignPss(alg: THashAlg; const modulus, privExponent, msg: string): string;

implementation

{$R-}{$Q-}

procedure rt_error(msg: pchar); cdecl; external name '__pas_runtime_error';

procedure fail(const msg: string);
  ensures false;   { (it always raises, or ends the program) }
  modifies nothing;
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
  modifies nothing;
begin
  rol := (x shl n) or (x shr (32 - n));
end;

function le32s(const s: string; i: longint): cardinal;
  requires (i >= 1) and (i <= length(s) - 3);
  modifies nothing;
begin
  le32s := cardinal(ord(s[i])) or (cardinal(ord(s[i + 1])) shl 8) or
           (cardinal(ord(s[i + 2])) shl 16) or (cardinal(ord(s[i + 3])) shl 24);
end;

procedure putLe32(var s: string; i: longint; v: cardinal);
  requires (i >= 1) and (i <= length(s) - 3);
  ensures length(s) = old(length(s));
  modifies nothing;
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
  requires (a in [0..15]) and (b in [0..15]) and (c in [0..15]) and (d in [0..15]);
  modifies nothing;
begin
  x[a] := x[a] + x[b]; x[d] := rol(x[d] xor x[a], 16);
  x[c] := x[c] + x[d]; x[b] := rol(x[b] xor x[c], 12);
  x[a] := x[a] + x[b]; x[d] := rol(x[d] xor x[a], 8);
  x[c] := x[c] + x[d]; x[b] := rol(x[b] xor x[c], 7);
end;

{ the 64 byte block for a counter }
procedure chachaBlock(const key, nonce: string; counter: cardinal; var out: string);
  requires (length(key) = 32) and (length(nonce) = 12);
  ensures length(out) = 64;
  modifies nothing;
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
  begin
    invariant length(out) = 64;
    putLe32(out, 1 + 4 * i, x[i] + st[i]);
  end;
end;

function ChaCha20Xor(const key, nonce: string; counter: cardinal;
  const data: string): string;
  ensures ((length(key) = 32) and (length(nonce) = 12)) implies (length(Result) = length(data));
var
  r, blk: string;
  i, n, k, m: longint;
begin
  if length(key) <> 32 then
  begin
    fail('ChaCha20: the key is 32 bytes');
    exit('');
  end;
  if length(nonce) <> 12 then
  begin
    fail('ChaCha20: the nonce is 12 bytes');
    exit('');
  end;
  n := length(data);
  SetLength(r, n);
  i := 0; { how many bytes are done }
  while i < n do
  begin
    invariant (i >= 0) and (i <= n) and (length(r) = n);
    decreases n - i;
    chachaBlock(key, nonce, counter, blk);
    counter := counter + 1;
    k := n - i;
    if k > 64 then
      k := 64;
    for m := 1 to k do
    begin
      invariant length(r) = n;
      r[i + m] := chr((ord(data[i + m]) xor ord(blk[m])) and 255);
    end;
    i := i + k;
  end;
  ChaCha20Xor := r;
end;

{ ---- Poly1305: 26 bit limbs, products in 64 bits ---- }

function Poly1305Mac(const key, msg: string): string;
  ensures (length(key) = 32) implies (length(Result) = 16);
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
    requires (o >= 0) and (o <= 12);
    modifies nothing;
  begin
    w := qword(b[o]) or (qword(b[o + 1]) shl 8) or (qword(b[o + 2]) shl 16) or
         (qword(b[o + 3]) shl 24);
  end;

begin
  if length(key) <> 32 then
  begin
    fail('Poly1305: the key is 32 bytes');
    exit('');
  end;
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
  pos := 0; { how many bytes are done }
  while pos < n do
  begin
    invariant (pos >= 0) and (pos <= n);
    decreases n - pos;
    k := n - pos;
    if k >= 16 then
    begin
      k := 16;
      hibit := qword(1) shl 24;
      for i := 0 to 15 do
        b[i] := ord(msg[pos + 1 + i]);
    end
    else
    begin
      hibit := 0;
      for i := 0 to 15 do
        b[i] := 0;
      for i := 0 to k - 1 do
        b[i] := ord(msg[pos + 1 + i]);
      b[k] := 1;
    end;
    pos := pos + k;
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
  requires (n >= 0) and (n <= 32);
  ensures length(Result) = n;
  modifies nothing;
var
  s: string;
  i: longint;
begin
  SetLength(s, n);
  for i := 1 to n do
  begin
    invariant length(s) = n;
    s[i] := #0;
  end;
  zeros := s;
end;

{ n zero bytes to bring a length up to a multiple of 16 }
function pad16(n: longint): string;
begin
  pad16 := zeros((16 - n mod 16) mod 16);
end;

function le64str(n: int64): string;
  ensures length(Result) = 8;
  modifies nothing;
var
  s: string;
  i: longint;
begin
  SetLength(s, 8);
  for i := 0 to 7 do
  begin
    invariant length(s) = 8;
    s[i + 1] := chr((n shr (8 * i)) and 255);
  end;
  le64str := s;
end;

function be64str(n: int64): string;
  ensures length(Result) = 8;
  modifies nothing;
var
  s: string;
  i: longint;
begin
  SetLength(s, 8);
  for i := 0 to 7 do
  begin
    invariant length(s) = 8;
    s[8 - i] := chr((n shr (8 * i)) and 255);
  end;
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
  modifies nothing;
begin
  subWord := (cardinal(Sbox[x shr 24]) shl 24) or
             (cardinal(Sbox[(x shr 16) and 255]) shl 16) or
             (cardinal(Sbox[(x shr 8) and 255]) shl 8) or cardinal(Sbox[x and 255]);
end;

procedure aesExpand(const key: string; var k: TAesKey);
  requires (length(key) = 16) or (length(key) = 24) or (length(key) = 32);
  ensures (k.rounds >= 10) and (k.rounds <= 14);
  modifies nothing;
var
  nk, i: longint;
  t, rcon: cardinal;
begin
  nk := length(key) div 4;
  for i := 0 to nk - 1 do
  begin
    k.w[i] := (cardinal(ord(key[4 * i + 1])) shl 24) or (cardinal(ord(key[4 * i + 2])) shl 16) or
              (cardinal(ord(key[4 * i + 3])) shl 8) or cardinal(ord(key[4 * i + 4]));
  end;
  rcon := 1;
  for i := nk to 4 * (nk + 7) - 1 do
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
  k.rounds := nk + 6;
end;

function xtime(a: longint): longint;
  ensures (Result >= 0) and (Result <= 255);
  modifies nothing;
begin
  a := a shl 1;
  xtime := (a xor ((a shr 8) * $11B)) and 255;
end;

procedure addRoundKey(var s: TAesBlock; const k: TAesKey; round: longint);
  requires (round >= 0) and (round <= 14);
  modifies nothing;
var
  c: longint;
  w: cardinal;
begin
  for c := 0 to 3 do
  begin
    w := k.w[4 * round + c];
    s[4 * c] := (s[4 * c] xor byte(w shr 24)) and 255;
    s[4 * c + 1] := (s[4 * c + 1] xor byte(w shr 16)) and 255;
    s[4 * c + 2] := (s[4 * c + 2] xor byte(w shr 8)) and 255;
    s[4 * c + 3] := (s[4 * c + 3] xor byte(w)) and 255;
  end;
end;

procedure aesEncrypt(const k: TAesKey; var s: TAesBlock);
  requires (k.rounds >= 1) and (k.rounds <= 14);
  modifies nothing;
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
        s[4 * c] := (xtime(a0) xor (xtime(a1) xor a1) xor a2 xor a3) and 255;
        s[4 * c + 1] := (a0 xor xtime(a1) xor (xtime(a2) xor a2) xor a3) and 255;
        s[4 * c + 2] := (a0 xor a1 xor xtime(a2) xor (xtime(a3) xor a3)) and 255;
        s[4 * c + 3] := ((xtime(a0) xor a0) xor a1 xor a2 xor xtime(a3)) and 255;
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
  modifies nothing;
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
  modifies nothing;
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
  modifies nothing;
var
  b: TAesBlock;
  pos, i, k: longint;
  g: TGf;
begin
  pos := 0; { how many bytes are done }
  while pos < length(s) do
  begin
    invariant (pos >= 0) and (pos <= length(s));
    decreases length(s) - pos;
    k := length(s) - pos;
    if k > 16 then
      k := 16;
    for i := 0 to 15 do
      b[i] := 0;
    for i := 0 to k - 1 do
      b[i] := ord(s[pos + 1 + i]);
    g := blockToGf(b);
    y.hi := y.hi xor g.hi;
    y.lo := y.lo xor g.lo;
    y := gfMul(y, h);
    pos := pos + k;
  end;
end;

{ The xor of two bytes is a byte: proved here by itself. Among the strings and
  arrays of gcmTag the solver sometimes ran out of time for it. }
function xorByte(a, b: byte): byte;
  modifies nothing;
begin
  xorByte := a xor b;
end;

function gcmTag(const k: TAesKey; const h: TGf; const nonce, aad, ct: string): string;
  requires (k.rounds >= 1) and (k.rounds <= 14) and (length(nonce) = 12);
  ensures length(Result) = 16;
  modifies nothing;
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
  begin
    invariant length(t) = 16;
    t[i] := chr(xorByte(ord(s[i]), b[i - 1]));
  end;
  gcmTag := t;
end;

{ CTR from counter 2 (counter 1 is the tag's) }
function gcmCtr(const k: TAesKey; const nonce, data: string): string;
  requires (k.rounds >= 1) and (k.rounds <= 14) and (length(nonce) = 12);
  ensures length(Result) = length(data);
  modifies nothing;
var
  r: string;
  b: TAesBlock;
  ctr: cardinal;
  i, pos, n, m: longint;
begin
  n := length(data);
  SetLength(r, n);
  ctr := 2;
  pos := 0; { how many bytes are done }
  while pos < n do
  begin
    invariant (pos >= 0) and (pos <= n) and (length(r) = n);
    decreases n - pos;
    for i := 0 to 11 do
      b[i] := ord(nonce[i + 1]);
    b[12] := byte(ctr shr 24); b[13] := byte(ctr shr 16);
    b[14] := byte(ctr shr 8); b[15] := byte(ctr);
    aesEncrypt(k, b);
    ctr := ctr + 1;
    m := n - pos;
    if m > 16 then
      m := 16;
    for i := 1 to m do
    begin
      invariant length(r) = n;
      r[pos + i] := chr(ord(data[pos + i]) xor b[i - 1]);
    end;
    pos := pos + m;
  end;
  gcmCtr := r;
end;

{ fails unless the sizes of the key and the nonce are right }
function gcmSizesOk(const key, nonce: string): boolean;
  ensures Result implies (length(nonce) = 12);
  ensures Result implies ((length(key) = 16) or (length(key) = 24) or (length(key) = 32));
  modifies nothing;
begin
  gcmSizesOk := false;
  if length(nonce) <> 12 then
    fail('AES-GCM: the nonce is 12 bytes')
  else if (length(key) <> 16) and (length(key) <> 24) and (length(key) <> 32) then
    fail('AES: the key is 16, 24 or 32 bytes')
  else
    gcmSizesOk := true;
end;

procedure gcmSetup(const key: string; var k: TAesKey; var h: TGf);
  requires (length(key) = 16) or (length(key) = 24) or (length(key) = 32);
  ensures (k.rounds >= 10) and (k.rounds <= 14);
  modifies nothing;
var
  b: TAesBlock;
  i: longint;
begin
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
  if not gcmSizesOk(key, nonce) then
    exit('');
  gcmSetup(key, k, h);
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
  if not gcmSizesOk(key, nonce) then
    exit;
  gcmSetup(key, k, h);
  if length(sealed) < TagLen then
    exit;
  ct := Copy(sealed, 1, length(sealed) - TagLen);
  if not ConstantTimeEquals(gcmTag(k, h, nonce, aad, ct),
                            Copy(sealed, length(sealed) - TagLen + 1, TagLen)) then
    exit;
  plain := gcmCtr(k, nonce, ct);
  AesGcmOpen := true;
end;

{ ============================================================================
  Curve25519 (X25519, RFC 7748) and Ed25519 (RFC 8032) over GF(2^255 - 19)
  ============================================================================ }

type
  TFe25519 = array[0..15] of int64;
  TEdPoint = record
    x, y, z, t: TFe25519;
  end;

const
  FeZero: TFe25519 = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);
  FeOne: TFe25519 = (1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);
  Fe121665: TFe25519 = ($DB41, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);
  FeEdD: TFe25519 = (
    $78A3, $1359, $4DCA, $75EB, $D8AB, $4141, $0A4D, $0070,
    $E898, $7779, $4079, $8CC7, $FE73, $2B6F, $6CEE, $5203);
  FeEd2D: TFe25519 = (
    $F159, $26B2, $9B94, $EBD6, $B156, $8283, $149A, $00E0,
    $D130, $EEF3, $80F2, $198E, $FCE7, $56DF, $D9DC, $2406);
  FeSqrtM1: TFe25519 = (
    $A0B0, $4A0E, $1B27, $C4EE, $E478, $AD2F, $1806, $2F43,
    $D7A7, $3DFB, $0099, $2B4D, $DF0B, $4FC1, $2480, $2B83);
  FeEdBx: TFe25519 = (
    $D51A, $8F25, $2D60, $C956, $A7B2, $9525, $C760, $692C,
    $DC5C, $FDD6, $E231, $C0A4, $53FE, $CD6E, $36D3, $2169);
  FeEdBy: TFe25519 = (
    $6658, $6666, $6666, $6666, $6666, $6666, $6666, $6666,
    $6666, $6666, $6666, $6666, $6666, $6666, $6666, $6666);

{ Branchless floor(v / 65536) for v in [-2^48, 2^48): Pascal shr is logical }
function sar16(v: int64): int64;
const
  Bias = int64(1) shl 48;
  BiasShift = int64(1) shl 32;
begin
  sar16 := int64(qword(v + Bias) shr 16) - BiasShift;
end;

function sar15(v: int64): int64;
const
  Bias = int64(1) shl 48;
  BiasShift = int64(1) shl 33;
begin
  sar15 := int64(qword(v + Bias) shr 15) - BiasShift;
end;

procedure feCarry(var o: TFe25519);
var
  i: longint;
  c: int64;
begin
  for i := 0 to 14 do
  begin
    c := sar16(o[i]);
    o[i] := o[i] - (c shl 16);
    o[i + 1] := o[i + 1] + c;
  end;
  c := sar15(o[15]);
  o[15] := o[15] - (c shl 15);
  o[0] := o[0] + 19 * c;
end;

procedure feSwap(var p, q: TFe25519; b: int64);
var
  i: longint;
  mask, t: int64;
begin
  mask := -b;
  for i := 0 to 15 do
  begin
    t := mask and (p[i] xor q[i]);
    p[i] := p[i] xor t;
    q[i] := q[i] xor t;
  end;
end;

procedure feAdd(var o: TFe25519; const a, b: TFe25519);
var
  i: longint;
begin
  for i := 0 to 15 do
    o[i] := a[i] + b[i];
end;

procedure feSub(var o: TFe25519; const a, b: TFe25519);
var
  i: longint;
begin
  for i := 0 to 15 do
    o[i] := a[i] - b[i];
end;

procedure feMul(var o: TFe25519; const a, b: TFe25519);
var
  t: array[0..30] of int64;
  i, j: longint;
  r: TFe25519;
begin
  for i := 0 to 30 do
    t[i] := 0;
  for i := 0 to 15 do
    for j := 0 to 15 do
      t[i + j] := t[i + j] + a[i] * b[j];
  for i := 0 to 14 do
    t[i] := t[i] + 38 * t[i + 16];
  for i := 0 to 15 do
    r[i] := t[i];
  feCarry(r);
  feCarry(r);
  o := r;
end;

procedure feSq(var o: TFe25519; const a: TFe25519);
begin
  feMul(o, a, a);
end;

procedure feInv(var o: TFe25519; const a: TFe25519);
var
  c: TFe25519;
  i: longint;
begin
  c := a;
  for i := 253 downto 0 do
  begin
    feSq(c, c);
    if (i <> 2) and (i <> 4) then
      feMul(c, c, a);
  end;
  o := c;
end;

procedure fePow2523(var o: TFe25519; const a: TFe25519);
var
  c: TFe25519;
  i: longint;
begin
  c := a;
  for i := 250 downto 0 do
  begin
    feSq(c, c);
    if i <> 1 then
      feMul(c, c, a);
  end;
  o := c;
end;

procedure feUnpack25519(var o: TFe25519; const s: string; maskTop: boolean);
  requires length(s) >= 32;
  modifies nothing;
var
  i: longint;
begin
  for i := 0 to 15 do
    o[i] := int64(ord(s[2 * i + 1])) or (int64(ord(s[2 * i + 2])) shl 8);
  if maskTop then
    o[15] := o[15] and $7FFF;
end;

function fePack25519(const n: TFe25519): string;
  ensures length(Result) = 32;
var
  t, m: TFe25519;
  i, j: longint;
  b, mask: int64;
  r: string;
begin
  t := n;
  feCarry(t);
  feCarry(t);
  feCarry(t);
  for j := 1 to 2 do
  begin
    m[0] := t[0] - $FFED;
    for i := 1 to 14 do
    begin
      m[i] := t[i] - $FFFF - (-sar16(m[i - 1]));
      m[i - 1] := m[i - 1] and $FFFF;
    end;
    m[15] := t[15] - $7FFF - (-sar16(m[14]));
    b := -sar16(m[15]);
    m[14] := m[14] and $FFFF;
    m[15] := m[15] and $7FFF;
    mask := -(1 - b);
    for i := 0 to 15 do
      t[i] := (t[i] and (not mask)) or (m[i] and mask);
  end;
  SetLength(r, 32);
  for i := 0 to 15 do
  begin
    r[2 * i + 1] := chr(t[i] and 255);
    r[2 * i + 2] := chr((t[i] shr 8) and 255);
  end;
  fePack25519 := r;
end;

function x25519Raw(const scalar32, point32: string): string;
var
  k: array[0..31] of byte;
  x1, x2, z2, x3, z3, a, aa, b, bb, e, c, d, da, cb, t1, t2: TFe25519;
  i: longint;
  swap, bit: int64;
begin
  for i := 0 to 31 do
    k[i] := ord(scalar32[i + 1]);
  k[0] := k[0] and 248;
  k[31] := (k[31] and 127) or 64;
  feUnpack25519(x1, point32, true);
  x2 := FeOne;
  z2 := FeZero;
  x3 := x1;
  z3 := FeOne;
  swap := 0;
  for i := 254 downto 0 do
  begin
    bit := (k[i shr 3] shr (i and 7)) and 1;
    swap := swap xor bit;
    feSwap(x2, x3, swap);
    feSwap(z2, z3, swap);
    swap := bit;

    feAdd(a, x2, z2);
    feSq(aa, a);
    feSub(b, x2, z2);
    feSq(bb, b);
    feSub(e, aa, bb);
    feAdd(c, x3, z3);
    feSub(d, x3, z3);
    feMul(da, d, a);
    feMul(cb, c, b);
    feAdd(t1, da, cb);
    feSq(x3, t1);
    feSub(t1, da, cb);
    feSq(t2, t1);
    feMul(z3, x1, t2);
    feMul(x2, aa, bb);
    feMul(t1, Fe121665, e);
    feAdd(t2, aa, t1);
    feMul(z2, e, t2);
  end;
  feSwap(x2, x3, swap);
  feSwap(z2, z3, swap);
  feInv(z2, z2);
  feMul(x2, x2, z2);
  x25519Raw := fePack25519(x2);
end;

function X25519PublicKey(const privKey: string): string;
var
  base: string;
  i: longint;
begin
  if length(privKey) <> 32 then
    fail('X25519: the private key is 32 bytes');
  SetLength(base, 32);
  base[1] := #9;
  for i := 2 to 32 do
    base[i] := #0;
  X25519PublicKey := x25519Raw(privKey, base);
end;

function X25519Shared(const privKey, peerPub: string; var shared: string): boolean;
var
  res, zero: string;
  i: longint;
begin
  X25519Shared := false;
  shared := '';
  if (length(privKey) <> 32) or (length(peerPub) <> 32) then
    fail('X25519: keys are 32 bytes');
  res := x25519Raw(privKey, peerPub);
  SetLength(zero, 32);
  for i := 1 to 32 do
    zero[i] := #0;
  if ConstantTimeEquals(res, zero) then
    exit;
  shared := res;
  X25519Shared := true;
end;

procedure edPointSwap(var p, q: TEdPoint; b: int64);
begin
  feSwap(p.x, q.x, b);
  feSwap(p.y, q.y, b);
  feSwap(p.z, q.z, b);
  feSwap(p.t, q.t, b);
end;

procedure edAdd(var outP: TEdPoint; const p, q: TEdPoint);
var
  a, b, c, d, e, f, g, h, t1, t2: TFe25519;
  r: TEdPoint;
begin
  feSub(t1, p.y, p.x);
  feSub(t2, q.y, q.x);
  feMul(a, t1, t2);
  feAdd(t1, p.y, p.x);
  feAdd(t2, q.y, q.x);
  feMul(b, t1, t2);
  feMul(t1, p.t, q.t);
  feMul(c, t1, FeEd2D);
  feMul(t1, p.z, q.z);
  feAdd(d, t1, t1);
  feSub(e, b, a);
  feSub(f, d, c);
  feAdd(g, d, c);
  feAdd(h, b, a);
  feMul(r.x, e, f);
  feMul(r.y, g, h);
  feMul(r.t, e, h);
  feMul(r.z, f, g);
  outP := r;
end;

procedure edScalarMul(var outP: TEdPoint; const baseP: TEdPoint; const scalarLE: string);
var
  q, sum: TEdPoint;
  i: longint;
  bit: int64;
begin
  q.x := FeZero;
  q.y := FeOne;
  q.z := FeOne;
  q.t := FeZero;
  for i := 255 downto 0 do
  begin
    edAdd(q, q, q);
    edAdd(sum, q, baseP);
    bit := (ord(scalarLE[(i shr 3) + 1]) shr (i and 7)) and 1;
    edPointSwap(q, sum, bit);
  end;
  outP := q;
end;

function edPack(const p: TEdPoint): string;
var
  zi, tx, ty: TFe25519;
  xb, yb: string;
begin
  feInv(zi, p.z);
  feMul(tx, p.x, zi);
  feMul(ty, p.y, zi);
  xb := fePack25519(tx);
  yb := fePack25519(ty);
  yb[32] := chr((ord(yb[32]) or ((ord(xb[1]) and 1) shl 7)) and 255);
  edPack := yb;
end;

function edUnpack(const s: string; var outP: TEdPoint): boolean;
var
  y, y2, u, v, v3, v7, uv7, x, vx2, chk: TFe25519;
  yClean, xb, zero: string;
  signBit, i: longint;
begin
  edUnpack := false;
  if length(s) <> 32 then
    exit;
  signBit := (ord(s[32]) shr 7) and 1;
  yClean := s;
  yClean[32] := chr(ord(yClean[32]) and $7F);
  feUnpack25519(y, yClean, false);
  if not ConstantTimeEquals(fePack25519(y), yClean) then
    exit; { non-canonical y >= p }
  feSq(y2, y);
  feSub(u, y2, FeOne);
  feMul(v, y2, FeEdD);
  feAdd(v, v, FeOne);

  feSq(v3, v);
  feMul(v3, v3, v);
  feSq(v7, v3);
  feMul(v7, v7, v);
  feMul(uv7, u, v7);
  fePow2523(x, uv7);
  feMul(x, x, v3);
  feMul(x, x, u);

  feSq(vx2, x);
  feMul(vx2, vx2, v);
  feSub(chk, vx2, u);
  SetLength(zero, 32);
  for i := 1 to 32 do
    zero[i] := #0;
  if not ConstantTimeEquals(fePack25519(chk), zero) then
  begin
    feAdd(chk, vx2, u);
    if not ConstantTimeEquals(fePack25519(chk), zero) then
      exit;
    feMul(x, x, FeSqrtM1);
  end;
  xb := fePack25519(x);
  if ConstantTimeEquals(xb, zero) and (signBit = 1) then
    exit;
  if (ord(xb[1]) and 1) <> signBit then
    feSub(x, FeZero, x);
  outP.x := x;
  outP.y := y;
  outP.z := FeOne;
  feMul(outP.t, x, y);
  edUnpack := true;
end;

{ ============================================================================
  Big unsigned integers and Montgomery arithmetic (up to 4096 bits)
  ============================================================================ }

const
  MaxLimbs = 136;

type
  TBigLimbs = array[0..MaxLimbs - 1] of cardinal;

procedure bigZero(var a: TBigLimbs; k: longint);
  requires (k >= 0) and (k <= MaxLimbs);
  modifies nothing;
var
  i: longint;
begin
  for i := 0 to k - 1 do
    a[i] := 0;
end;

function bigIsZero(const a: TBigLimbs; k: longint): boolean;
  requires (k >= 0) and (k <= MaxLimbs);
  modifies nothing;
var
  i: longint;
  acc: cardinal;
begin
  acc := 0;
  for i := 0 to k - 1 do
    acc := acc or a[i];
  bigIsZero := acc = 0;
end;

{ -1 if a < b, 0 if a = b, 1 if a > b }
function bigCmp(const a, b: TBigLimbs; k: longint): longint;
  requires (k >= 0) and (k <= MaxLimbs);
  modifies nothing;
var
  i: longint;
begin
  for i := k - 1 downto 0 do
    if a[i] <> b[i] then
    begin
      if a[i] < b[i] then
        exit(-1)
      else
        exit(1);
    end;
  bigCmp := 0;
end;

function bigAdd(var outA: TBigLimbs; const a, b: TBigLimbs; k: longint): cardinal;
  requires (k >= 0) and (k <= MaxLimbs);
  modifies nothing;
var
  i: longint;
  c: qword;
begin
  c := 0;
  for i := 0 to k - 1 do
  begin
    c := c + qword(a[i]) + qword(b[i]);
    outA[i] := cardinal(c and $FFFFFFFF);
    c := c shr 32;
  end;
  bigAdd := cardinal(c);
end;

function bigSub(var outA: TBigLimbs; const a, b: TBigLimbs; k: longint): cardinal;
  requires (k >= 0) and (k <= MaxLimbs);
  modifies nothing;
var
  i: longint;
  borrow, ai, bi: qword;
begin
  borrow := 0;
  for i := 0 to k - 1 do
  begin
    ai := qword(a[i]);
    bi := qword(b[i]) + borrow;
    outA[i] := cardinal((ai - bi) and $FFFFFFFF);
    if ai < bi then
      borrow := 1
    else
      borrow := 0;
  end;
  bigSub := cardinal(borrow);
end;

procedure bigCondMove(var dst: TBigLimbs; const src: TBigLimbs; k: longint; moveIt: cardinal);
  requires (k >= 0) and (k <= MaxLimbs);
  modifies nothing;
var
  i: longint;
  mask: cardinal;
begin
  mask := cardinal(0 - (moveIt and 1));
  for i := 0 to k - 1 do
    dst[i] := (dst[i] and (not mask)) or (src[i] and mask);
end;

procedure bigModAdd(var outA: TBigLimbs; const a, b, modN: TBigLimbs; k: longint);
  requires (k >= 0) and (k <= MaxLimbs);
  modifies nothing;
var
  sum, diff: TBigLimbs;
  carry, borrow: cardinal;
begin
  carry := bigAdd(sum, a, b, k);
  borrow := bigSub(diff, sum, modN, k);
  { keep diff when carry = 1 or borrow = 0 }
  bigCondMove(sum, diff, k, carry or (1 - borrow));
  outA := sum;
end;

procedure bigModSub(var outA: TBigLimbs; const a, b, modN: TBigLimbs; k: longint);
  requires (k >= 0) and (k <= MaxLimbs);
  modifies nothing;
var
  diff, fixed: TBigLimbs;
  borrow: cardinal;
begin
  borrow := bigSub(diff, a, b, k);
  bigAdd(fixed, diff, modN, k);
  bigCondMove(diff, fixed, k, borrow);
  outA := diff;
end;

procedure bigFromBytesBE(const s: string; var outA: TBigLimbs; k: longint);
  requires (k >= 0) and (k <= MaxLimbs);
  modifies nothing;
var
  i, idx, shift, limbIdx, n: longint;
begin
  bigZero(outA, k);
  n := length(s);
  for i := 0 to n - 1 do
  begin
    idx := n - i;
    limbIdx := i shr 2;
    shift := (i and 3) shl 3;
    if limbIdx < k then
      outA[limbIdx] := outA[limbIdx] or (cardinal(ord(s[idx])) shl shift);
  end;
end;

function bigToBytesBE(const a: TBigLimbs; byteLen: longint): string;
  requires byteLen >= 0;
  ensures length(Result) = byteLen;
  modifies nothing;
var
  r: string;
  i, limbIdx, shift: longint;
  v: cardinal;
begin
  SetLength(r, byteLen);
  for i := 0 to byteLen - 1 do
  begin
    invariant length(r) = byteLen;
    limbIdx := i shr 2;
    shift := (i and 3) shl 3;
    if limbIdx < MaxLimbs then
      v := (a[limbIdx] shr shift) and 255
    else
      v := 0;
    r[byteLen - i] := chr(v);
  end;
  bigToBytesBE := r;
end;

procedure bigFromBytesLE(const s: string; var outA: TBigLimbs; k: longint);
  requires (k >= 0) and (k <= MaxLimbs);
  modifies nothing;
var
  i, limbIdx, shift, n: longint;
begin
  bigZero(outA, k);
  n := length(s);
  for i := 0 to n - 1 do
  begin
    limbIdx := i shr 2;
    shift := (i and 3) shl 3;
    if limbIdx < k then
      outA[limbIdx] := outA[limbIdx] or (cardinal(ord(s[i + 1])) shl shift);
  end;
end;

function bigToBytesLE(const a: TBigLimbs; byteLen: longint): string;
  requires (byteLen >= 0) and (byteLen <= 4 * MaxLimbs);
  ensures length(Result) = byteLen;
  modifies nothing;
var
  r: string;
  i, limbIdx, shift: longint;
begin
  SetLength(r, byteLen);
  for i := 0 to byteLen - 1 do
  begin
    invariant length(r) = byteLen;
    limbIdx := i shr 2;
    shift := (i and 3) shl 3;
    r[i + 1] := chr((a[limbIdx] shr shift) and 255);
  end;
  bigToBytesLE := r;
end;

{ Bitwise reduction of an nBits-bit unsigned integer x modulo modN (k limbs) }
procedure bigModBits(const x: TBigLimbs; nBits: longint; const modN: TBigLimbs;
  k: longint; var rem: TBigLimbs);
  requires (k >= 0) and (k <= MaxLimbs);
  requires (nBits >= 0) and (nBits <= 32 * MaxLimbs);
  modifies nothing;
var
  i, j: longint;
  bit, carry, borrow: cardinal;
  c: qword;
  diff: TBigLimbs;
begin
  bigZero(rem, k);
  for i := nBits - 1 downto 0 do
  begin
    bit := (x[i shr 5] shr (i and 31)) and 1;
    c := bit;
    for j := 0 to k - 1 do
    begin
      c := c + (qword(rem[j]) shl 1);
      rem[j] := cardinal(c and $FFFFFFFF);
      c := c shr 32;
    end;
    carry := cardinal(c);
    borrow := bigSub(diff, rem, modN, k);
    bigCondMove(rem, diff, k, carry or (1 - borrow));
  end;
end;

{ -modN[0]^(-1) mod 2^32, for odd modN }
function montN0Inv(n0: cardinal): cardinal;
  modifies nothing;
var
  inv: cardinal;
  i: longint;
begin
  inv := 1;
  for i := 1 to 5 do
    inv := cardinal(qword(inv) * (qword(2) - qword(n0) * qword(inv)));
  montN0Inv := cardinal(qword(0) - qword(inv));
end;

{ R^2 mod modN, where R = 2^(32*k) }
procedure montR2(const modN: TBigLimbs; k: longint; var r2: TBigLimbs);
  requires (k >= 1) and (k <= MaxLimbs);
  modifies nothing;
var
  i: longint;
begin
  bigZero(r2, k);
  r2[0] := 1;
  { first reduce 1 mod modN (already < modN since modN > 1), then 64*k doublings }
  for i := 1 to 64 * k do
    bigModAdd(r2, r2, r2, modN, k);
end;

procedure montMul(var outA: TBigLimbs; const a, b, modN: TBigLimbs;
  n0inv: cardinal; k: longint);
  requires (k >= 1) and (k <= MaxLimbs);
  modifies nothing;
var
  t: array[0..MaxLimbs + 1] of cardinal;
  i, j: longint;
  c, m: qword;
  res, diff: TBigLimbs;
  borrow, hi: cardinal;
begin
  for i := 0 to k + 1 do
    t[i] := 0;
  for i := 0 to k - 1 do
  begin
    c := 0;
    for j := 0 to k - 1 do
    begin
      c := c + qword(t[j]) + qword(a[j]) * qword(b[i]);
      t[j] := cardinal(c and $FFFFFFFF);
      c := c shr 32;
    end;
    c := c + qword(t[k]);
    t[k] := cardinal(c and $FFFFFFFF);
    t[k + 1] := cardinal(c shr 32);

    m := (qword(t[0]) * qword(n0inv)) and $FFFFFFFF;
    c := (qword(t[0]) + m * qword(modN[0])) shr 32;
    for j := 0 to k - 2 do
    begin
      c := c + qword(t[j + 1]) + m * qword(modN[j + 1]);
      t[j] := cardinal(c and $FFFFFFFF);
      c := c shr 32;
    end;
    c := c + qword(t[k]);
    t[k - 1] := cardinal(c and $FFFFFFFF);
    t[k] := t[k + 1] + cardinal(c shr 32);
    t[k + 1] := 0;
  end;
  for i := 0 to k - 1 do
    res[i] := t[i];
  hi := t[k];
  borrow := bigSub(diff, res, modN, k);
  bigCondMove(res, diff, k, hi or (1 - borrow));
  outA := res;
end;

procedure montTo(var outA: TBigLimbs; const a, r2, modN: TBigLimbs;
  n0inv: cardinal; k: longint);
  requires (k >= 1) and (k <= MaxLimbs);
  modifies nothing;
begin
  montMul(outA, a, r2, modN, n0inv, k);
end;

procedure montFrom(var outA: TBigLimbs; const a, modN: TBigLimbs;
  n0inv: cardinal; k: longint);
  requires (k >= 1) and (k <= MaxLimbs);
  modifies nothing;
var
  one: TBigLimbs;
begin
  bigZero(one, k);
  one[0] := 1;
  montMul(outA, a, one, modN, n0inv, k);
end;

{ base^exp mod modN (modN odd, base < modN), exp has expBits bits }
procedure montModExp(var outA: TBigLimbs; const base, exp: TBigLimbs;
  expBits: longint; const modN, r2: TBigLimbs; n0inv: cardinal; k: longint);
  requires (k >= 1) and (k <= MaxLimbs);
  requires (expBits >= 0) and (expBits <= 32 * MaxLimbs);
  modifies nothing;
var
  acc, bMont, prod, one: TBigLimbs;
  i: longint;
  bit: cardinal;
begin
  bigZero(one, k);
  one[0] := 1;
  montTo(acc, one, r2, modN, n0inv, k);
  montTo(bMont, base, r2, modN, n0inv, k);
  for i := expBits - 1 downto 0 do
  begin
    montMul(acc, acc, acc, modN, n0inv, k);
    montMul(prod, acc, bMont, modN, n0inv, k);
    bit := (exp[i shr 5] shr (i and 31)) and 1;
    bigCondMove(acc, prod, k, bit);
  end;
  montFrom(outA, acc, modN, n0inv, k);
end;

{ a^(p-2) mod p for prime p }
procedure primeModInv(var outA: TBigLimbs; const a, p, r2: TBigLimbs;
  n0inv: cardinal; k: longint);
  requires (k >= 1) and (k <= MaxLimbs);
  modifies nothing;
var
  two, pm2: TBigLimbs;
begin
  bigZero(two, k);
  two[0] := 2;
  bigSub(pm2, p, two, k);
  montModExp(outA, a, pm2, k * 32, p, r2, n0inv, k);
end;

{ ---- Ed25519 scalar arithmetic mod L and Sign / Verify ---- }

const
  EdLLimbs: array[0..7] of cardinal = (
    $5CF5D3ED, $5812631A, $A2F79CD6, $14DEF9DE,
    $00000000, $00000000, $00000000, $10000000);

procedure edLoadL(var l: TBigLimbs);
var
  i: longint;
begin
  bigZero(l, 16);
  for i := 0 to 7 do
    l[i] := EdLLimbs[i];
end;

function edReduce64LE(const bytes64: string): string;
var
  x, l, rem: TBigLimbs;
begin
  bigFromBytesLE(bytes64, x, 16);
  edLoadL(l);
  bigModBits(x, 512, l, 8, rem);
  edReduce64LE := bigToBytesLE(rem, 32);
end;

function Ed25519PublicKey(const seed: string): string;
var
  d: TSha512Digest;
  aBytes: string;
  i: longint;
  baseP, pubP: TEdPoint;
begin
  if length(seed) <> 32 then
    fail('Ed25519: the seed is 32 bytes');
  d := Sha512(seed);
  d[0] := d[0] and 248;
  d[31] := (d[31] and 127) or 64;
  SetLength(aBytes, 32);
  for i := 0 to 31 do
    aBytes[i + 1] := chr(d[i]);
  baseP.x := FeEdBx;
  baseP.y := FeEdBy;
  baseP.z := FeOne;
  feMul(baseP.t, FeEdBx, FeEdBy);
  edScalarMul(pubP, baseP, aBytes);
  Ed25519PublicKey := edPack(pubP);
end;

function Ed25519Sign(const seed, msg: string): string;
var
  d: TSha512Digest;
  aBytes, prefix, pubBytes, rScalar, rBytes, kScalar: string;
  i, j: longint;
  baseP, rP, pubP: TEdPoint;
  rLimb, kLimb, aLimb, prod, lLimb, sRem: TBigLimbs;
  c: qword;
begin
  if length(seed) <> 32 then
    fail('Ed25519: the seed is 32 bytes');
  d := Sha512(seed);
  d[0] := d[0] and 248;
  d[31] := (d[31] and 127) or 64;
  SetLength(aBytes, 32);
  SetLength(prefix, 32);
  for i := 0 to 31 do
  begin
    aBytes[i + 1] := chr(d[i]);
    prefix[i + 1] := chr(d[32 + i]);
  end;
  baseP.x := FeEdBx;
  baseP.y := FeEdBy;
  baseP.z := FeOne;
  feMul(baseP.t, FeEdBx, FeEdBy);
  edScalarMul(pubP, baseP, aBytes);
  pubBytes := edPack(pubP);

  rScalar := edReduce64LE(BytesToStr(Sha512(prefix + msg)));
  edScalarMul(rP, baseP, rScalar);
  rBytes := edPack(rP);

  kScalar := edReduce64LE(BytesToStr(Sha512(rBytes + pubBytes + msg)));
  bigFromBytesLE(rScalar, rLimb, 16);
  bigFromBytesLE(kScalar, kLimb, 8);
  bigFromBytesLE(aBytes, aLimb, 8);
  bigZero(prod, 16);
  for i := 0 to 7 do
    prod[i] := rLimb[i];
  for i := 0 to 7 do
  begin
    c := 0;
    for j := 0 to 7 do
    begin
      c := c + qword(prod[i + j]) + qword(kLimb[i]) * qword(aLimb[j]);
      prod[i + j] := cardinal(c and $FFFFFFFF);
      c := c shr 32;
    end;
    prod[i + 8] := prod[i + 8] + cardinal(c);
  end;
  edLoadL(lLimb);
  bigModBits(prod, 512, lLimb, 8, sRem);
  Ed25519Sign := rBytes + bigToBytesLE(sRem, 32);
end;

function Ed25519Verify(const pubKey, msg, sig: string): boolean;
var
  rBytes, sBytes, kScalar: string;
  sLimb, lLimb: TBigLimbs;
  aP, rCheck, baseP, sbP, kaP, negA, lhs: TEdPoint;
begin
  Ed25519Verify := false;
  if (length(pubKey) <> 32) or (length(sig) <> 64) then
    exit;
  rBytes := Copy(sig, 1, 32);
  sBytes := Copy(sig, 33, 32);
  bigFromBytesLE(sBytes, sLimb, 8);
  edLoadL(lLimb);
  if bigCmp(sLimb, lLimb, 8) >= 0 then
    exit; { RFC 8032: refuse S >= L }
  if not edUnpack(pubKey, aP) then
    exit;
  if not edUnpack(rBytes, rCheck) then
    exit;
  kScalar := edReduce64LE(BytesToStr(Sha512(rBytes + pubKey + msg)));

  baseP.x := FeEdBx;
  baseP.y := FeEdBy;
  baseP.z := FeOne;
  feMul(baseP.t, FeEdBx, FeEdBy);
  edScalarMul(sbP, baseP, sBytes);

  feSub(negA.x, FeZero, aP.x);
  negA.y := aP.y;
  negA.z := aP.z;
  feSub(negA.t, FeZero, aP.t);
  edScalarMul(kaP, negA, kScalar);
  edAdd(lhs, sbP, kaP);
  Ed25519Verify := ConstantTimeEquals(edPack(lhs), rBytes);
end;

{ ============================================================================
  NIST P-256 and P-384 (Weierstrass y^2 = x^3 - 3x + b mod p)
  ============================================================================ }

type
  TEcCurve = record
    k: longint;          { 8 for P-256, 12 for P-384 }
    byteLen: longint;    { 32 or 48 }
    p, n, b, gx, gy: TBigLimbs;
    pR2, nR2, oneMont: TBigLimbs;
    pInv, nInv: cardinal;
  end;

  TJacPoint = record
    x, y, z: TBigLimbs;  { in Montgomery representation mod p; z = 0 is infinity }
  end;

const
  P256P: array[0..7] of cardinal = (
    $FFFFFFFF, $FFFFFFFF, $FFFFFFFF, $00000000,
    $00000000, $00000000, $00000001, $FFFFFFFF);
  P256N: array[0..7] of cardinal = (
    $FC632551, $F3B9CAC2, $A7179E84, $BCE6FAAD,
    $FFFFFFFF, $FFFFFFFF, $00000000, $FFFFFFFF);
  P256B: array[0..7] of cardinal = (
    $27D2604B, $3BCE3C3E, $CC53B0F6, $651D06B0,
    $769886BC, $B3EBBD55, $AA3A93E7, $5AC635D8);
  P256GX: array[0..7] of cardinal = (
    $D898C296, $F4A13945, $2DEB33A0, $77037D81,
    $63A440F2, $F8BCE6E5, $E12C4247, $6B17D1F2);
  P256GY: array[0..7] of cardinal = (
    $37BF51F5, $CBB64068, $6B315ECE, $2BCE3357,
    $7C0F9E16, $8EE7EB4A, $FE1A7F9B, $4FE342E2);

  P384P: array[0..11] of cardinal = (
    $FFFFFFFF, $00000000, $00000000, $FFFFFFFF,
    $FFFFFFFE, $FFFFFFFF, $FFFFFFFF, $FFFFFFFF,
    $FFFFFFFF, $FFFFFFFF, $FFFFFFFF, $FFFFFFFF);
  P384N: array[0..11] of cardinal = (
    $CCC52973, $ECEC196A, $48B0A77A, $581A0DB2,
    $F4372DDF, $C7634D81, $FFFFFFFF, $FFFFFFFF,
    $FFFFFFFF, $FFFFFFFF, $FFFFFFFF, $FFFFFFFF);
  P384B: array[0..11] of cardinal = (
    $D3EC2AEF, $2A85C8ED, $8A2ED19D, $C656398D,
    $5013875A, $0314088F, $FE814112, $181D9C6E,
    $E3F82D19, $988E056B, $E23EE7E4, $B3312FA7);
  P384GX: array[0..11] of cardinal = (
    $72760AB7, $3A545E38, $BF55296C, $5502F25D,
    $82542A38, $59F741E0, $8BA79B98, $6E1D3B62,
    $F320AD74, $8EB1C71E, $BE8B0537, $AA87CA22);
  P384GY: array[0..11] of cardinal = (
    $90EA0E5F, $7A431D7C, $1D7E819D, $0A60B1CE,
    $B5F0B8C0, $E9DA3113, $289A147C, $F8F41DBD,
    $9292DC29, $5D9E98BF, $96262C6F, $3617DE4A);

procedure initP256(var c: TEcCurve);
  ensures (c.k = 8) and (c.byteLen = 32);
  modifies nothing;
var
  i: longint;
  one: TBigLimbs;
begin
  bigZero(c.p, 8); bigZero(c.n, 8); bigZero(c.b, 8);
  bigZero(c.gx, 8); bigZero(c.gy, 8);
  for i := 0 to 7 do
  begin
    c.p[i] := P256P[i];
    c.n[i] := P256N[i];
    c.b[i] := P256B[i];
    c.gx[i] := P256GX[i];
    c.gy[i] := P256GY[i];
  end;
  c.pInv := montN0Inv(c.p[0]);
  c.nInv := montN0Inv(c.n[0]);
  montR2(c.p, 8, c.pR2);
  montR2(c.n, 8, c.nR2);
  bigZero(one, 8);
  one[0] := 1;
  montTo(c.oneMont, one, c.pR2, c.p, c.pInv, 8);
  c.k := 8;
  c.byteLen := 32;
end;

procedure initP384(var c: TEcCurve);
  ensures (c.k = 12) and (c.byteLen = 48);
  modifies nothing;
var
  i: longint;
  one: TBigLimbs;
begin
  bigZero(c.p, 12); bigZero(c.n, 12); bigZero(c.b, 12);
  bigZero(c.gx, 12); bigZero(c.gy, 12);
  for i := 0 to 11 do
  begin
    c.p[i] := P384P[i];
    c.n[i] := P384N[i];
    c.b[i] := P384B[i];
    c.gx[i] := P384GX[i];
    c.gy[i] := P384GY[i];
  end;
  c.pInv := montN0Inv(c.p[0]);
  c.nInv := montN0Inv(c.n[0]);
  montR2(c.p, 12, c.pR2);
  montR2(c.n, 12, c.nR2);
  bigZero(one, 12);
  one[0] := 1;
  montTo(c.oneMont, one, c.pR2, c.p, c.pInv, 12);
  c.k := 12;
  c.byteLen := 48;
end;

procedure jacSetInf(var p: TJacPoint; k: longint);
  requires (k >= 0) and (k <= MaxLimbs);
  modifies nothing;
begin
  bigZero(p.x, k);
  bigZero(p.y, k);
  bigZero(p.z, k);
end;

procedure jacCondMove(var dst: TJacPoint; const src: TJacPoint; k: longint; moveIt: cardinal);
  requires (k >= 0) and (k <= MaxLimbs);
  modifies nothing;
begin
  bigCondMove(dst.x, src.x, k, moveIt);
  bigCondMove(dst.y, src.y, k, moveIt);
  bigCondMove(dst.z, src.z, k, moveIt);
end;

procedure jacDouble(const c: TEcCurve; const p: TJacPoint; var outP: TJacPoint);
  requires (c.k >= 1) and (c.k <= MaxLimbs) and (c.byteLen >= 0) and (c.byteLen <= 4 * MaxLimbs);
  modifies nothing;
var
  delta, gamma, beta, t1, t2, alpha, x3, y3, z3, fourBeta, eightBeta, g2: TBigLimbs;
  r: TJacPoint;
begin
  if bigIsZero(p.z, c.k) or bigIsZero(p.y, c.k) then
  begin
    jacSetInf(outP, c.k);
    exit;
  end;
  montMul(delta, p.z, p.z, c.p, c.pInv, c.k);
  montMul(gamma, p.y, p.y, c.p, c.pInv, c.k);
  montMul(beta, p.x, gamma, c.p, c.pInv, c.k);

  bigModSub(t1, p.x, delta, c.p, c.k);
  bigModAdd(t2, p.x, delta, c.p, c.k);
  montMul(alpha, t1, t2, c.p, c.pInv, c.k);
  bigModAdd(t1, alpha, alpha, c.p, c.k);
  bigModAdd(alpha, t1, alpha, c.p, c.k);

  bigModAdd(t1, beta, beta, c.p, c.k);
  bigModAdd(fourBeta, t1, t1, c.p, c.k);
  bigModAdd(eightBeta, fourBeta, fourBeta, c.p, c.k);

  montMul(x3, alpha, alpha, c.p, c.pInv, c.k);
  bigModSub(x3, x3, eightBeta, c.p, c.k);

  bigModAdd(t1, p.y, p.z, c.p, c.k);
  montMul(z3, t1, t1, c.p, c.pInv, c.k);
  bigModSub(z3, z3, gamma, c.p, c.k);
  bigModSub(z3, z3, delta, c.p, c.k);

  bigModSub(t1, fourBeta, x3, c.p, c.k);
  montMul(y3, alpha, t1, c.p, c.pInv, c.k);
  montMul(g2, gamma, gamma, c.p, c.pInv, c.k);
  bigModAdd(g2, g2, g2, c.p, c.k);
  bigModAdd(g2, g2, g2, c.p, c.k);
  bigModAdd(g2, g2, g2, c.p, c.k);
  bigModSub(y3, y3, g2, c.p, c.k);

  r.x := x3;
  r.y := y3;
  r.z := z3;
  outP := r;
end;

procedure jacAdd(const c: TEcCurve; const p, q: TJacPoint; var outP: TJacPoint);
  requires (c.k >= 1) and (c.k <= MaxLimbs) and (c.byteLen >= 0) and (c.byteLen <= 4 * MaxLimbs);
  modifies nothing;
var
  z1z1, z2z2, u1, u2, s1, s2, h, i, j, r, v, x3, y3, z3, t1, t2: TBigLimbs;
  res: TJacPoint;
begin
  if bigIsZero(p.z, c.k) then
  begin
    outP := q;
    exit;
  end;
  if bigIsZero(q.z, c.k) then
  begin
    outP := p;
    exit;
  end;
  montMul(z1z1, p.z, p.z, c.p, c.pInv, c.k);
  montMul(z2z2, q.z, q.z, c.p, c.pInv, c.k);
  montMul(u1, p.x, z2z2, c.p, c.pInv, c.k);
  montMul(u2, q.x, z1z1, c.p, c.pInv, c.k);
  montMul(t1, q.z, z2z2, c.p, c.pInv, c.k);
  montMul(s1, p.y, t1, c.p, c.pInv, c.k);
  montMul(t1, p.z, z1z1, c.p, c.pInv, c.k);
  montMul(s2, q.y, t1, c.p, c.pInv, c.k);

  bigModSub(h, u2, u1, c.p, c.k);
  bigModSub(r, s2, s1, c.p, c.k);
  if bigIsZero(h, c.k) then
  begin
    if bigIsZero(r, c.k) then
      jacDouble(c, p, outP)
    else
      jacSetInf(outP, c.k);
    exit;
  end;
  bigModAdd(r, r, r, c.p, c.k);
  bigModAdd(t1, h, h, c.p, c.k);
  montMul(i, t1, t1, c.p, c.pInv, c.k);
  montMul(j, h, i, c.p, c.pInv, c.k);
  montMul(v, u1, i, c.p, c.pInv, c.k);

  montMul(x3, r, r, c.p, c.pInv, c.k);
  bigModSub(x3, x3, j, c.p, c.k);
  bigModSub(x3, x3, v, c.p, c.k);
  bigModSub(x3, x3, v, c.p, c.k);

  bigModSub(t1, v, x3, c.p, c.k);
  montMul(y3, r, t1, c.p, c.pInv, c.k);
  montMul(t2, s1, j, c.p, c.pInv, c.k);
  bigModAdd(t2, t2, t2, c.p, c.k);
  bigModSub(y3, y3, t2, c.p, c.k);

  bigModAdd(t1, p.z, q.z, c.p, c.k);
  montMul(z3, t1, t1, c.p, c.pInv, c.k);
  bigModSub(z3, z3, z1z1, c.p, c.k);
  bigModSub(z3, z3, z2z2, c.p, c.k);
  montMul(z3, z3, h, c.p, c.pInv, c.k);

  res.x := x3;
  res.y := y3;
  res.z := z3;
  outP := res;
end;

procedure ecScalarMul(const c: TEcCurve; const baseP: TJacPoint;
  const scalar: TBigLimbs; var outP: TJacPoint);
  requires (c.k >= 1) and (c.k <= MaxLimbs) and (c.byteLen >= 0) and (c.byteLen <= 4 * MaxLimbs);
  modifies nothing;
var
  q, sum: TJacPoint;
  i: longint;
  bit: cardinal;
begin
  jacSetInf(q, c.k);
  for i := c.k * 32 - 1 downto 0 do
  begin
    jacDouble(c, q, q);
    jacAdd(c, q, baseP, sum);
    bit := (scalar[i shr 5] shr (i and 31)) and 1;
    jacCondMove(q, sum, c.k, bit);
  end;
  outP := q;
end;

function ecToAffine(const c: TEcCurve; const p: TJacPoint;
  var ax, ay: TBigLimbs): boolean;
  requires (c.k >= 1) and (c.k <= MaxLimbs) and (c.byteLen >= 0) and (c.byteLen <= 4 * MaxLimbs);
  modifies nothing;
var
  zNorm, zInv, zInvMont, z2, z3, xm, ym: TBigLimbs;
begin
  if bigIsZero(p.z, c.k) then
    exit(false);
  montFrom(zNorm, p.z, c.p, c.pInv, c.k);
  if bigIsZero(zNorm, c.k) then
    exit(false);
  primeModInv(zInv, zNorm, c.p, c.pR2, c.pInv, c.k);
  montTo(zInvMont, zInv, c.pR2, c.p, c.pInv, c.k);
  montMul(z2, zInvMont, zInvMont, c.p, c.pInv, c.k);
  montMul(z3, z2, zInvMont, c.p, c.pInv, c.k);
  montMul(xm, p.x, z2, c.p, c.pInv, c.k);
  montMul(ym, p.y, z3, c.p, c.pInv, c.k);
  montFrom(ax, xm, c.p, c.pInv, c.k);
  montFrom(ay, ym, c.p, c.pInv, c.k);
  ecToAffine := true;
end;

procedure ecBasePoint(const c: TEcCurve; var g: TJacPoint);
  requires (c.k >= 1) and (c.k <= MaxLimbs) and (c.byteLen >= 0) and (c.byteLen <= 4 * MaxLimbs);
  modifies nothing;
begin
  montTo(g.x, c.gx, c.pR2, c.p, c.pInv, c.k);
  montTo(g.y, c.gy, c.pR2, c.p, c.pInv, c.k);
  g.z := c.oneMont;
end;

function ecDecodePublic(const c: TEcCurve; const pub: string; var outP: TJacPoint): boolean;
  requires (c.k >= 1) and (c.k <= MaxLimbs) and (c.byteLen >= 0) and (c.byteLen <= 4 * MaxLimbs);
  modifies nothing;
var
  ax, ay, xm, ym, bMont, lhs, rhs, x2, x3, threeX: TBigLimbs;
begin
  ecDecodePublic := false;
  if (length(pub) <> 1 + 2 * c.byteLen) or (ord(pub[1]) <> $04) then
    exit;
  bigFromBytesBE(Copy(pub, 2, c.byteLen), ax, c.k);
  bigFromBytesBE(Copy(pub, 2 + c.byteLen, c.byteLen), ay, c.k);
  if (bigCmp(ax, c.p, c.k) >= 0) or (bigCmp(ay, c.p, c.k) >= 0) then
    exit;
  montTo(xm, ax, c.pR2, c.p, c.pInv, c.k);
  montTo(ym, ay, c.pR2, c.p, c.pInv, c.k);
  montTo(bMont, c.b, c.pR2, c.p, c.pInv, c.k);

  montMul(lhs, ym, ym, c.p, c.pInv, c.k);
  montMul(x2, xm, xm, c.p, c.pInv, c.k);
  montMul(x3, x2, xm, c.p, c.pInv, c.k);
  bigModAdd(threeX, xm, xm, c.p, c.k);
  bigModAdd(threeX, threeX, xm, c.p, c.k);
  bigModSub(rhs, x3, threeX, c.p, c.k);
  bigModAdd(rhs, rhs, bMont, c.p, c.k);
  if bigCmp(lhs, rhs, c.k) <> 0 then
    exit; { point is not on the curve }

  outP.x := xm;
  outP.y := ym;
  outP.z := c.oneMont;
  ecDecodePublic := true;
end;

function ecPublicKey(const c: TEcCurve; const privKey: string): string;
  requires (c.k >= 1) and (c.k <= MaxLimbs) and (c.byteLen >= 0) and (c.byteLen <= 4 * MaxLimbs);
var
  d, ax, ay: TBigLimbs;
  g, q: TJacPoint;
begin
  if length(privKey) <> c.byteLen then
  begin
    fail('EC: wrong private key length');
    exit('');
  end;
  bigFromBytesBE(privKey, d, c.k);
  if bigIsZero(d, c.k) or (bigCmp(d, c.n, c.k) >= 0) then
    fail('EC: private key out of range 1..n-1');
  ecBasePoint(c, g);
  ecScalarMul(c, g, d, q);
  if not ecToAffine(c, q, ax, ay) then
    fail('EC: invalid public point');
  ecPublicKey := #$04 + bigToBytesBE(ax, c.byteLen) + bigToBytesBE(ay, c.byteLen);
end;

function P256PublicKey(const privKey: string): string;
var
  c: TEcCurve;
begin
  initP256(c);
  P256PublicKey := ecPublicKey(c, privKey);
end;

function P384PublicKey(const privKey: string): string;
var
  c: TEcCurve;
begin
  initP384(c);
  P384PublicKey := ecPublicKey(c, privKey);
end;

function P256Shared(const privKey, peerPub: string; var shared: string): boolean;
var
  c: TEcCurve;
  d, ax, ay: TBigLimbs;
  peerP, resP: TJacPoint;
begin
  P256Shared := false;
  shared := '';
  initP256(c);
  if length(privKey) <> 32 then
    fail('P-256: private key is 32 bytes');
  bigFromBytesBE(privKey, d, 8);
  if bigIsZero(d, 8) or (bigCmp(d, c.n, 8) >= 0) then
    exit;
  if not ecDecodePublic(c, peerPub, peerP) then
    exit;
  ecScalarMul(c, peerP, d, resP);
  if not ecToAffine(c, resP, ax, ay) then
    exit;
  shared := bigToBytesBE(ax, 32);
  P256Shared := true;
end;

function derEncodeInt(const beBytes: string): string;
  requires (length(beBytes) >= 1) and (length(beBytes) <= 252);
  ensures (length(Result) >= 3) and (length(Result) <= length(beBytes) + 4);
  ensures (length(beBytes) <= 126) implies (length(Result) <= length(beBytes) + 3);
  modifies nothing;
var
  i, n: longint;
  body: string;
begin
  n := length(beBytes);
  i := 1;
  while (i < n) and (ord(beBytes[i]) = 0) do
  begin
    invariant (i >= 1) and (i <= n);
    decreases n - i;
    i := i + 1;
  end;
  body := Copy(beBytes, i, n - i + 1);
  if (ord(body[1]) and $80) <> 0 then
    body := #0 + body;
  if length(body) >= 128 then
    derEncodeInt := #$02 + #$81 + chr(length(body)) + body
  else
    derEncodeInt := #$02 + chr(length(body)) + body;
end;

function EcdsaRawToDer(const rawSig: string): string;
var
  half: longint;
  inner: string;
begin
  if (length(rawSig) < 2) or ((length(rawSig) and 1) <> 0) then
  begin
    fail('ECDSA: raw signature length must be even');
    exit('');
  end;
  if length(rawSig) > 248 then { (P-521 has 132) more needs a length of two bytes }
  begin
    fail('ECDSA: the raw signature is too long');
    exit('');
  end;
  half := length(rawSig) shr 1;
  inner := derEncodeInt(Copy(rawSig, 1, half)) +
           derEncodeInt(Copy(rawSig, half + 1, half));
  if length(inner) >= 128 then
    EcdsaRawToDer := #$30 + #$81 + chr(length(inner)) + inner
  else
    EcdsaRawToDer := #$30 + chr(length(inner)) + inner;
end;

function derReadLen(const s: string; var pos: longint; var len: longint): boolean;
  requires (pos >= 1) and (length(s) < maxint);
  ensures pos >= old(pos);
  ensures Result implies ((len >= 0) and (len <= 65535) and (pos <= length(s) + 1));
  modifies nothing;
var
  b, numBytes, i, v: longint;
begin
  derReadLen := false;
  if pos > length(s) then
    exit;
  b := ord(s[pos]);
  pos := pos + 1;
  if b < 128 then
  begin
    len := b;
    exit(true);
  end;
  numBytes := b and $7F;
  if (numBytes = 0) or (numBytes > 2) or (numBytes > length(s) - pos + 1) then
    exit;
  if ord(s[pos]) = 0 then
    exit; { non-minimal length }
  v := 0;
  for i := 1 to numBytes do
  begin
    invariant (pos >= old(pos) + i) and (pos <= length(s) - (numBytes - i));
    invariant (v >= 0) and ((i = 1) implies (v = 0)) and ((i = 2) implies (v <= 255));
    v := v * 256 + ord(s[pos]);
    pos := pos + 1;
  end;
  if v < 128 then
    exit; { non-minimal length }
  len := v;
  derReadLen := true;
end;

function derReadPositiveInt(const s: string; var pos: longint; coordLen: longint;
  var outFixed: string): boolean;
  requires (pos >= 1) and (length(s) < maxint);
  ensures pos >= old(pos);
  ensures Result implies ((coordLen >= 1) and (length(outFixed) = coordLen));
  modifies nothing;
var
  len, i, pad: longint;
  raw: string;
begin
  derReadPositiveInt := false;
  if (pos > length(s)) or (ord(s[pos]) <> $02) then
    exit;
  pos := pos + 1;
  if not derReadLen(s, pos, len) then
    exit;
  if (len <= 0) or (len > length(s) - pos + 1) then
    exit;
  if (ord(s[pos]) and $80) <> 0 then
    exit; { negative integer }
  if (len > 1) and (ord(s[pos]) = 0) and ((ord(s[pos + 1]) and $80) = 0) then
    exit; { non-minimal leading zero }
  raw := Copy(s, pos, len);
  pos := pos + len;
  if (length(raw) > 1) and (ord(raw[1]) = 0) then
    raw := Copy(raw, 2, length(raw) - 1);
  if length(raw) > coordLen then
    exit;
  pad := coordLen - length(raw);
  SetLength(outFixed, coordLen);
  for i := 1 to pad do
  begin
    invariant length(outFixed) = coordLen;
    outFixed[i] := #0;
  end;
  for i := 1 to length(raw) do
  begin
    invariant length(outFixed) = coordLen;
    outFixed[pad + i] := raw[i];
  end;
  derReadPositiveInt := true;
end;

function EcdsaDerToRaw(const derSig: string; coordLen: longint; var rawSig: string): boolean;
  modifies nothing;
var
  pos, seqLen: longint;
  rStr, sStr: string;
begin
  EcdsaDerToRaw := false;
  rawSig := '';
  pos := 1;
  { (derReadLen takes lengths of up to two bytes) }
  if (length(derSig) < 8) or (length(derSig) > 4 + 65535) or (ord(derSig[pos]) <> $30) then
    exit;
  pos := pos + 1;
  if not derReadLen(derSig, pos, seqLen) then
    exit;
  if pos + seqLen - 1 <> length(derSig) then
    exit;
  if not derReadPositiveInt(derSig, pos, coordLen, rStr) then
    exit;
  if not derReadPositiveInt(derSig, pos, coordLen, sStr) then
    exit;
  if pos <> length(derSig) + 1 then
    exit;
  rawSig := rStr + sStr;
  EcdsaDerToRaw := true;
end;

function ecdsaVerifyCurve(const c: TEcCurve; const pubKey, digest, derSig: string): boolean;
  requires (c.k >= 1) and (c.k <= MaxLimbs) and (c.byteLen >= 0) and (c.byteLen <= 4 * MaxLimbs);
var
  rawSig: string;
  r, s, z, zRaw, sInv, sInvM, zM, rM, u1M, u2M, u1, u2, rx, ry, rxModN: TBigLimbs;
  pubP, gP, p1, p2, sumP: TJacPoint;
begin
  ecdsaVerifyCurve := false;
  if length(digest) <> c.byteLen then
    exit;
  if not EcdsaDerToRaw(derSig, c.byteLen, rawSig) then
    exit;
  bigFromBytesBE(Copy(rawSig, 1, c.byteLen), r, c.k);
  bigFromBytesBE(Copy(rawSig, c.byteLen + 1, c.byteLen), s, c.k);
  if bigIsZero(r, c.k) or (bigCmp(r, c.n, c.k) >= 0) then
    exit;
  if bigIsZero(s, c.k) or (bigCmp(s, c.n, c.k) >= 0) then
    exit;
  if not ecDecodePublic(c, pubKey, pubP) then
    exit;
  bigFromBytesBE(digest, zRaw, c.k);
  bigModBits(zRaw, c.k * 32, c.n, c.k, z);

  primeModInv(sInv, s, c.n, c.nR2, c.nInv, c.k);
  montTo(sInvM, sInv, c.nR2, c.n, c.nInv, c.k);
  montTo(zM, z, c.nR2, c.n, c.nInv, c.k);
  montTo(rM, r, c.nR2, c.n, c.nInv, c.k);
  montMul(u1M, zM, sInvM, c.n, c.nInv, c.k);
  montMul(u2M, rM, sInvM, c.n, c.nInv, c.k);
  montFrom(u1, u1M, c.n, c.nInv, c.k);
  montFrom(u2, u2M, c.n, c.nInv, c.k);

  ecBasePoint(c, gP);
  ecScalarMul(c, gP, u1, p1);
  ecScalarMul(c, pubP, u2, p2);
  jacAdd(c, p1, p2, sumP);
  if not ecToAffine(c, sumP, rx, ry) then
    exit;
  bigModBits(rx, c.k * 32, c.n, c.k, rxModN);
  ecdsaVerifyCurve := bigCmp(rxModN, r, c.k) = 0;
end;

function EcdsaP256Verify(const pubKey, digest32, derSig: string): boolean;
var
  c: TEcCurve;
begin
  initP256(c);
  EcdsaP256Verify := ecdsaVerifyCurve(c, pubKey, digest32, derSig);
end;

function EcdsaP384Verify(const pubKey, digest48, derSig: string): boolean;
var
  c: TEcCurve;
begin
  initP384(c);
  EcdsaP384Verify := ecdsaVerifyCurve(c, pubKey, digest48, derSig);
end;

function EcdsaP256Sign(const privKey, digest32: string): string;
var
  c: TEcCurve;
  d, zRaw, z, kLimb, rx, ry, r, kInv, kInvM, dM, rM, zM, rdM, sumM, sM, s: TBigLimbs;
  v, kMac, h1Bytes: string;
  i: longint;
  gP, rP: TJacPoint;
begin
  if (length(privKey) <> 32) or (length(digest32) <> 32) then
    fail('ECDSA P-256: private key and digest are 32 bytes');
  initP256(c);
  bigFromBytesBE(privKey, d, 8);
  if bigIsZero(d, 8) or (bigCmp(d, c.n, 8) >= 0) then
    fail('ECDSA P-256: private key out of range 1..n-1');
  bigFromBytesBE(digest32, zRaw, 8);
  bigModBits(zRaw, 256, c.n, 8, z);
  h1Bytes := bigToBytesBE(z, 32);

  { RFC 6979 deterministic k generation with HMAC-SHA-256 }
  SetLength(v, 32);
  SetLength(kMac, 32);
  for i := 1 to 32 do
  begin
    v[i] := #$01;
    kMac[i] := #$00;
  end;
  kMac := HmacBytes(haSha256, kMac, v + #$00 + privKey + h1Bytes);
  v := HmacBytes(haSha256, kMac, v);
  kMac := HmacBytes(haSha256, kMac, v + #$01 + privKey + h1Bytes);
  v := HmacBytes(haSha256, kMac, v);

  ecBasePoint(c, gP);
  while true do
  begin
    v := HmacBytes(haSha256, kMac, v);
    bigFromBytesBE(v, kLimb, 8);
    if not bigIsZero(kLimb, 8) and (bigCmp(kLimb, c.n, 8) < 0) then
    begin
      ecScalarMul(c, gP, kLimb, rP);
      if ecToAffine(c, rP, rx, ry) then
      begin
        bigModBits(rx, 256, c.n, 8, r);
        if not bigIsZero(r, 8) then
        begin
          primeModInv(kInv, kLimb, c.n, c.nR2, c.nInv, 8);
          montTo(kInvM, kInv, c.nR2, c.n, c.nInv, 8);
          montTo(dM, d, c.nR2, c.n, c.nInv, 8);
          montTo(rM, r, c.nR2, c.n, c.nInv, 8);
          montTo(zM, z, c.nR2, c.n, c.nInv, 8);
          montMul(rdM, rM, dM, c.n, c.nInv, 8);
          bigModAdd(sumM, zM, rdM, c.n, 8);
          montMul(sM, kInvM, sumM, c.n, c.nInv, 8);
          montFrom(s, sM, c.n, c.nInv, 8);
          if not bigIsZero(s, 8) then
          begin
            EcdsaP256Sign := EcdsaRawToDer(bigToBytesBE(r, 32) + bigToBytesBE(s, 32));
            exit;
          end;
        end;
      end;
    end;
    kMac := HmacBytes(haSha256, kMac, v + #$00);
    v := HmacBytes(haSha256, kMac, v);
  end;
end;

{ ============================================================================
  RSA (RFC 8017: RSASSA-PKCS1-v1_5 and RSASSA-PSS, up to 4096 bits)
  ============================================================================ }

function stripLeadingZeros(const s: string): string;
  ensures (length(Result) <= length(s)) and ((length(s) > 0) implies (length(Result) > 0));
  ensures (length(Result) > 1) implies (Result[1] <> #0);
  modifies nothing;
var
  i, n: longint;
begin
  n := length(s);
  i := 1;
  while (i < n) and (ord(s[i]) = 0) do
  begin
    invariant (i >= 1) and ((n > 0) implies (i <= n)) and ((n = 0) implies (i = 1));
    decreases n - i;
    i := i + 1;
  end;
  stripLeadingZeros := Copy(s, i, n - i + 1);
end;

function rsaBitLen(const modBytes: string): longint;
  requires length(modBytes) <= 4 * MaxLimbs;
  ensures (Result >= 0) and (Result <= 8 * length(modBytes));
  ensures ((length(modBytes) > 0) and (modBytes[1] <> #0)) implies (Result > 8 * (length(modBytes) - 1));
  modifies nothing;
var
  b, bits: longint;
begin
  if modBytes = '' then
    exit(0);
  b := ord(modBytes[1]);
  if b = 0 then
    exit(0);
  bits := 8; { of the first byte }
  while (bits > 1) and (b < 128) do
  begin
    invariant (bits >= 1) and (bits <= 8);
    decreases bits;
    bits := bits - 1;
    b := b * 2;
  end;
  rsaBitLen := (length(modBytes) - 1) * 8 + bits;
end;

function rsaRawPublic(const modulus, exponent, sig: string;
  var em: string; var modBits: longint): boolean;
  ensures Result implies ((length(em) >= 64) and (length(em) <= 4 * MaxLimbs));
  ensures Result implies ((modBits > 8 * (length(em) - 1)) and (modBits <= 8 * length(em)));
  modifies nothing;
var
  modClean, expClean: string;
  modLen, k, expBits: longint;
  nLimb, eLimb, sLimb, r2, mLimb: TBigLimbs;
  nInv: cardinal;
begin
  rsaRawPublic := false;
  em := '';
  modClean := stripLeadingZeros(modulus);
  expClean := stripLeadingZeros(exponent);
  modLen := length(modClean);
  modBits := 0;
  if (modLen < 64) or (modLen > (MaxLimbs - 2) * 4) or
     (length(sig) <> modLen) or (expClean = '') or (length(expClean) > modLen) then
    exit;
  modBits := rsaBitLen(modClean);
  if (ord(modClean[modLen]) and 1) = 0 then
    exit; { RSA modulus must be odd }
  k := (modLen + 3) shr 2;
  bigFromBytesBE(modClean, nLimb, k);
  bigFromBytesBE(sig, sLimb, k);
  if bigCmp(sLimb, nLimb, k) >= 0 then
    exit;
  bigFromBytesBE(expClean, eLimb, k);
  expBits := rsaBitLen(expClean);
  if expBits <= 0 then
    exit;
  nInv := montN0Inv(nLimb[0]);
  montR2(nLimb, k, r2);
  montModExp(mLimb, sLimb, eLimb, expBits, nLimb, r2, nInv, k);
  em := bigToBytesBE(mLimb, modLen);
  rsaRawPublic := true;
end;

function RsaVerifyPkcs1(alg: THashAlg; const modulus, exponent, msg, sig: string): boolean;
var
  em, mHash, t, expected: string;
  modBits, hLen, oidByte, emLen, psLen, i: longint;
begin
  RsaVerifyPkcs1 := false;
  case alg of
    haSha256: oidByte := 1;
    haSha384: oidByte := 2;
    haSha512: oidByte := 3;
  else
    exit;
  end;
  if not rsaRawPublic(modulus, exponent, sig, em, modBits) then
    exit;
  mHash := HashBytes(alg, msg);
  hLen := length(mHash);
  if hLen > 64 then
    exit; { (no hash is longer) }
  t := #$30 + chr(17 + hLen) + #$30#$0D#$06#$09#$60#$86#$48#$01#$65#$03#$04#$02 +
       chr(oidByte) + #$05#$00#$04 + chr(hLen) + mHash;
  emLen := length(em);
  if emLen < length(t) + 11 then
    exit;
  psLen := emLen - length(t) - 3;
  SetLength(expected, 3 + psLen);
  expected[1] := #$00;
  expected[2] := #$01;
  for i := 1 to psLen do
  begin
    invariant length(expected) = 3 + psLen;
    expected[2 + i] := #$FF;
  end;
  expected[3 + psLen] := #$00;
  expected := expected + t;
  RsaVerifyPkcs1 := ConstantTimeEquals(em, expected);
end;

function mgf1(alg: THashAlg; const seed: string; maskLen: longint): string;
  requires (maskLen >= 0) and (maskLen <= 4 * MaxLimbs);
  ensures length(Result) = maskLen;
var
  outStr, ctr: string;
  c: cardinal;
begin
  outStr := '';
  SetLength(ctr, 4);
  c := 0;
  while length(outStr) < maskLen do
  begin
    invariant length(ctr) = 4;
    ctr[1] := chr((c shr 24) and 255);
    ctr[2] := chr((c shr 16) and 255);
    ctr[3] := chr((c shr 8) and 255);
    ctr[4] := chr(c and 255);
    outStr := outStr + HashBytes(alg, seed + ctr);
    c := c + 1;
  end;
  mgf1 := Copy(outStr, 1, maskLen);
end;

function RsaVerifyPss(alg: THashAlg; const modulus, exponent, msg, sig: string;
  saltLen: longint): boolean;
var
  em, mHash, h, dbMask, db, salt, zeros8, hPrime: string;
  modBits, emBits, emLen, hLen, sLen, topUnused, topMask, dbLen, i: longint;
begin
  RsaVerifyPss := false;
  if not (alg in [haSha256, haSha384, haSha512]) then
    exit;
  if not rsaRawPublic(modulus, exponent, sig, em, modBits) then
    exit;
  emBits := modBits - 1;
  emLen := (emBits + 7) shr 3;
  if emLen < length(em) then
  begin
    { when modBits = 8*k + 1, emLen = length(em) - 1 and em[1] must be 0 }
    for i := 1 to length(em) - emLen do
      if ord(em[i]) <> 0 then
        exit;
    em := Copy(em, length(em) - emLen + 1, emLen);
  end;
  hLen := HashSize(alg);
  if saltLen = -1 then
    sLen := hLen
  else
    sLen := saltLen;
  if (hLen < 0) or (hLen > 64) or (sLen < 0) or (sLen > emLen - hLen - 2) then
    exit;
  if ord(em[emLen]) <> $BC then
    exit;
  topUnused := 8 * emLen - emBits;
  topMask := ($FF shl (8 - topUnused)) and $FF;
  if (topUnused > 0) and ((ord(em[1]) and topMask) <> 0) then
    exit;
  dbLen := emLen - hLen - 1;
  h := Copy(em, dbLen + 1, hLen);
  dbMask := mgf1(alg, h, dbLen);
  SetLength(db, dbLen);
  for i := 1 to dbLen do
  begin
    invariant length(db) = dbLen;
    db[i] := chr((ord(em[i]) xor ord(dbMask[i])) and 255);
  end;
  if topUnused > 0 then
    db[1] := chr(ord(db[1]) and ($FF shr topUnused));
  for i := 1 to dbLen - sLen - 1 do
    if ord(db[i]) <> 0 then
      exit;
  if ord(db[dbLen - sLen]) <> $01 then
    exit;
  salt := Copy(db, dbLen - sLen + 1, sLen);
  mHash := HashBytes(alg, msg);
  zeros8 := #0#0#0#0#0#0#0#0;
  hPrime := HashBytes(alg, zeros8 + mHash + salt);
  RsaVerifyPss := ConstantTimeEquals(h, hPrime);
end;

function RsaSignPss(alg: THashAlg; const modulus, privExponent, msg: string): string;
var
  modClean, dClean, mHash, salt, zeros8, h, db, dbMask, maskedDb, em: string;
  modLen, modBits, emBits, emLen, hLen, sLen, dbLen, topUnused, k, dBits, i: longint;
  nLimb, dLimb, mLimb, r2, sLimb: TBigLimbs;
  nInv: cardinal;
begin
  if not (alg in [haSha256, haSha384, haSha512]) then
  begin
    fail('RSA-PSS: unsupported hash algorithm');
    exit('');
  end;
  modClean := stripLeadingZeros(modulus);
  dClean := stripLeadingZeros(privExponent);
  modLen := length(modClean);
  k := (modLen + 3) shr 2;
  { (a private exponent is smaller than the modulus) }
  if (modLen < 64) or (modLen > (MaxLimbs - 2) * 4) or (dClean = '') or
     (length(dClean) > 4 * k) or ((ord(modClean[modLen]) and 1) = 0) then
  begin
    fail('RSA-PSS: invalid modulus or private exponent');
    exit('');
  end;
  modBits := rsaBitLen(modClean);
  emBits := modBits - 1;
  emLen := (emBits + 7) shr 3;
  hLen := HashSize(alg);
  sLen := hLen;
  if (hLen < 0) or (hLen > 64) or (emLen < hLen + sLen + 2) then
  begin
    fail('RSA-PSS: modulus too short for hash and salt');
    exit('');
  end;
  mHash := HashBytes(alg, msg);
  salt := RandomBytes(sLen);
  if length(salt) <> sLen then
  begin
    fail('RSA-PSS: no random salt');
    exit('');
  end;
  zeros8 := #0#0#0#0#0#0#0#0;
  h := HashBytes(alg, zeros8 + mHash + salt);
  dbLen := emLen - hLen - 1;
  SetLength(db, dbLen);
  for i := 1 to dbLen - sLen - 1 do
  begin
    invariant length(db) = dbLen;
    db[i] := #0;
  end;
  db[dbLen - sLen] := #$01;
  for i := 1 to sLen do
  begin
    invariant length(db) = dbLen;
    db[dbLen - sLen + i] := salt[i];
  end;
  dbMask := mgf1(alg, h, dbLen);
  SetLength(maskedDb, dbLen);
  for i := 1 to dbLen do
  begin
    invariant length(maskedDb) = dbLen;
    maskedDb[i] := chr((ord(db[i]) xor ord(dbMask[i])) and 255);
  end;
  topUnused := 8 * emLen - emBits;
  if topUnused > 0 then
    maskedDb[1] := chr(ord(maskedDb[1]) and ($FF shr topUnused));
  em := maskedDb + h + #$BC;
  while length(em) < modLen do
    em := #0 + em;

  bigFromBytesBE(modClean, nLimb, k);
  bigFromBytesBE(dClean, dLimb, k);
  bigFromBytesBE(em, mLimb, k);
  dBits := rsaBitLen(dClean);
  nInv := montN0Inv(nLimb[0]);
  montR2(nLimb, k, r2);
  montModExp(sLimb, mLimb, dLimb, dBits, nLimb, r2, nInv, k);
  RsaSignPss := bigToBytesBE(sLimb, modLen);
end;

end.
