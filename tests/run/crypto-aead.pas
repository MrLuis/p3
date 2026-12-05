{ The crypto unit: ChaCha20, Poly1305, ChaCha20-Poly1305 and AES-GCM (keys of
  16, 24 and 32 bytes) against the cryptography package for Python (the
  expected output is from it) at the edges of the blocks (0, 1, 15, 16, 17,
  63, 64, 65, 200 bytes of data and of additional data), then: open undoes
  seal, and a changed byte anywhere (data, tag, additional data, nonce, key)
  is refused with nothing handed out.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/crypto-aead.expected
  RUN: %p3 --mode=tp %s -o %t.tp
  RUN: %t.tp | diff - %S/crypto-aead.expected
}
{$H+}
program cryptotest;
uses hashes, crypto;

const
  Lens: array[0..8] of longint = (0, 1, 15, 16, 17, 63, 64, 65, 200);

var
  i, j, bad: longint;
  key16, key24, key32, nonce, aad, msg, sealed, back, s: string;
  ok: boolean;

function Pat(n, mul: longint): string;
var
  r: string;
  i: longint;
begin
  SetLength(r, n);
  for i := 1 to n do
    r[i] := chr(((i - 1) * mul + 5) and 255);
  Pat := r;
end;

function Flip(const s: string; at: longint): string;
var
  r: string;
begin
  r := s;
  r[at] := chr(ord(r[at]) xor 1);
  Flip := r;
end;

begin
  key16 := Pat(16, 3);
  key24 := Pat(24, 5);
  key32 := Pat(32, 7);
  nonce := Pat(12, 11);
  for i := 0 to 8 do
  begin
    msg := Pat(Lens[i], 13);
    aad := Pat(Lens[8 - i], 17);
    writeln(Lens[i], ' chacha ', StrToHex(ChaCha20Xor(key32, nonce, 7, msg)));
    writeln(Lens[i], ' poly ', StrToHex(Poly1305Mac(key32, msg)));
    writeln(Lens[i], ' cc20p1305 ', StrToHex(ChaCha20Poly1305Seal(key32, nonce, aad, msg)));
    writeln(Lens[i], ' gcm128 ', StrToHex(AesGcmSeal(key16, nonce, aad, msg)));
    writeln(Lens[i], ' gcm192 ', StrToHex(AesGcmSeal(key24, nonce, aad, msg)));
    writeln(Lens[i], ' gcm256 ', StrToHex(AesGcmSeal(key32, nonce, aad, msg)));
  end;

  { open undoes seal; and any change is refused }
  bad := 0;
  for i := 0 to 8 do
  begin
    msg := Pat(Lens[i], 13);
    aad := Pat(Lens[i], 17);
    for j := 0 to 1 do
    begin
      if j = 0 then
        sealed := ChaCha20Poly1305Seal(key32, nonce, aad, msg)
      else
        sealed := AesGcmSeal(key24, nonce, aad, msg);
      if j = 0 then
        ok := ChaCha20Poly1305Open(key32, nonce, aad, sealed, back)
      else
        ok := AesGcmOpen(key24, nonce, aad, sealed, back);
      if not ok or (back <> msg) then
        bad := bad + 1;
      { a changed byte of the data (when there is some), of the tag }
      s := sealed;
      if length(s) > 0 then
      begin
        if j = 0 then
          ok := ChaCha20Poly1305Open(key32, nonce, aad, Flip(s, 1), back)
        else
          ok := AesGcmOpen(key24, nonce, aad, Flip(s, 1), back);
        if ok or (back <> '') then
          bad := bad + 1;
        if j = 0 then
          ok := ChaCha20Poly1305Open(key32, nonce, aad, Flip(s, length(s)), back)
        else
          ok := AesGcmOpen(key24, nonce, aad, Flip(s, length(s)), back);
        if ok or (back <> '') then
          bad := bad + 1;
        { shorter than a tag, and one byte short }
        if j = 0 then
          ok := ChaCha20Poly1305Open(key32, nonce, aad, Copy(s, 1, 15), back)
        else
          ok := AesGcmOpen(key24, nonce, aad, Copy(s, 1, 15), back);
        if ok then
          bad := bad + 1;
        if j = 0 then
          ok := ChaCha20Poly1305Open(key32, nonce, aad, Copy(s, 1, length(s) - 1), back)
        else
          ok := AesGcmOpen(key24, nonce, aad, Copy(s, 1, length(s) - 1), back);
        if ok then
          bad := bad + 1;
      end;
      { the additional data, the nonce and the key differ }
      if j = 0 then
      begin
        if ChaCha20Poly1305Open(key32, nonce, aad + 'x', sealed, back) then bad := bad + 1;
        if ChaCha20Poly1305Open(key32, Flip(nonce, 12), aad, sealed, back) then bad := bad + 1;
        if ChaCha20Poly1305Open(Flip(key32, 32), nonce, aad, sealed, back) then bad := bad + 1;
      end
      else
      begin
        if AesGcmOpen(key24, nonce, aad + 'x', sealed, back) then bad := bad + 1;
        if AesGcmOpen(key24, Flip(nonce, 12), aad, sealed, back) then bad := bad + 1;
        if AesGcmOpen(Flip(key24, 24), nonce, aad, sealed, back) then bad := bad + 1;
      end;
    end;
  end;
  writeln('failures ', bad);

  { fresh random keys and nonces round trip }
  bad := 0;
  for i := 1 to 50 do
  begin
    s := RandomBytes(32);
    nonce := RandomBytes(12);
    msg := RandomBytes(RandomUInt32Below(300));
    sealed := ChaCha20Poly1305Seal(s, nonce, 'hdr', msg);
    if not ChaCha20Poly1305Open(s, nonce, 'hdr', sealed, back) or (back <> msg) then bad := bad + 1;
    sealed := AesGcmSeal(s, nonce, 'hdr', msg);
    if not AesGcmOpen(s, nonce, 'hdr', sealed, back) or (back <> msg) then bad := bad + 1;
  end;
  writeln('random ', bad);
end.
