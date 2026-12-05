{ The hashes unit, the second part: MD5, SHA-384 and SHA-512 at the edges of
  their padding (one or two final blocks), HMAC with every hash and keys
  longer than a block, PBKDF2 and HKDF (RFC 6070 and 5869 cases), CRC-32,
  CRC-32C, Adler-32, FNV-1a and xxHash, hex and base64url, constant-time
  comparison, and the random bytes (only what is not random is printed).
  The expected output was made with Python's hashlib, hmac, zlib and
  xxhash, and the cryptography package, not with this unit.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/hashes-more.expected
  RUN: %p3 --mode=tp %s -o %t.tp
  RUN: %t.tp | diff - %S/hashes-more.expected
}
{$H+}
program hashmore;
uses hashes;

const
  Lens: array[0..17] of longint = (0, 1, 3, 55, 56, 63, 64, 65, 111, 112, 113,
    119, 120, 127, 128, 129, 200, 1000);
  HexCases: array[0..6] of string = ('', '00', '00fF7a', '0', 'zz', '0g', 'abc');
  UrlCases: array[0..12] of string = ('', '-_-_', '-__-_w', 'Zg', 'Zm8', 'Zm9v',
    'Zm9vYg', 'Z', 'Zm9vY', 'Zg==', 'Zm+/', 'Zm_-', 'Zm 9');
  XLens: array[0..13] of longint = (0, 1, 3, 4, 5, 15, 16, 17, 31, 32, 33, 63,
    100, 1000);

var
  i, j: longint;
  s, r, key: string;
  ok: boolean;
  alg: THashAlg;
  c5: TSha512Context;
  c3: TSha512Context;
  d3: TSha384Digest;
  d5: TSha512Digest;
  cm: TMd5Context;
  dm: TMd5Digest;
  crc: cardinal;
  seen: array[0..9] of longint;
  k: cardinal;

function Pat(n: longint): string;
var
  r: string;
  i: longint;
begin
  SetLength(r, n);
  for i := 1 to n do
    r[i] := chr(((i - 1) * 7 + 3) and 255);
  Pat := r;
end;

function AlgName(a: THashAlg): string;
begin
  case a of
    haMd5: AlgName := 'md5';
    haSha1: AlgName := 'sha1';
    haSha256: AlgName := 'sha256';
    haSha384: AlgName := 'sha384';
  else
    AlgName := 'sha512';
  end;
end;

begin
  { MD5, SHA-384, SHA-512 }
  writeln(Md5Hex(''));
  writeln(Md5Hex('abc'));
  writeln(Sha384Hex('abc'));
  writeln(Sha512Hex('abc'));
  for i := 0 to 17 do
  begin
    s := Pat(Lens[i]);
    writeln(Lens[i], ' ', Md5Hex(s), ' ', Sha384Hex(s), ' ', Sha512Hex(s));
  end;
  { in pieces: 1000 bytes in 7-byte steps }
  s := Pat(1000);
  Md5Init(cm); Sha512Init(c5); Sha384Init(c3);
  i := 1;
  while i <= 1000 do
  begin
    j := 7;
    if i + j - 1 > 1000 then j := 1001 - i;
    Md5Update(cm, @s[i], j);
    Sha512Update(c5, @s[i], j);
    Sha384Update(c3, @s[i], j);
    i := i + 7;
  end;
  Md5Final(cm, dm); Sha512Final(c5, d5); Sha384Final(c3, d3);
  writeln('pieces ', BytesToHex(dm) = Md5Hex(s), ' ', BytesToHex(d5) = Sha512Hex(s),
    ' ', BytesToHex(d3) = Sha384Hex(s));
  { a million 'a's, SHA-512 }
  Sha512Init(c5);
  s := '';
  for i := 1 to 1000 do s := s + 'aaaaaaaaaa';
  for i := 1 to 100 do
    Sha512UpdateStr(c5, s);
  Sha512Final(c5, d5);
  writeln('million a ', BytesToHex(d5));

  { HMAC: short key, a key of one block, a key longer than a block }
  for alg := haMd5 to haSha512 do
  begin
    writeln(AlgName(alg), ' ', HashSize(alg), ' ', HashBlockSize(alg), ' ', HashHex(alg, 'abc'));
    writeln('  ', HmacHex(alg, 'key', 'The quick brown fox jumps over the lazy dog'));
    writeln('  ', HmacHex(alg, '', ''));
    writeln('  ', HmacHex(alg, Pat(64), 'block key'));
    writeln('  ', HmacHex(alg, Pat(131), 'a key longer than a block'));
  end;

  { PBKDF2: RFC 6070 for SHA-1, and the others against hashlib }
  writeln(StrToHex(Pbkdf2(haSha1, 'password', 'salt', 1, 20)));
  writeln(StrToHex(Pbkdf2(haSha1, 'password', 'salt', 4096, 20)));
  writeln(StrToHex(Pbkdf2(haSha1, 'passwordPASSWORDpassword', 'saltSALTsaltSALTsaltSALTsaltSALTsalt', 4096, 25)));
  writeln(StrToHex(Pbkdf2(haSha256, 'password', 'salt', 1, 32)));
  writeln(StrToHex(Pbkdf2(haSha256, 'password', 'salt', 1000, 70)));
  writeln(StrToHex(Pbkdf2(haSha512, 'password', 'salt', 1000, 100)));
  writeln(StrToHex(Pbkdf2(haMd5, 'pw', 'na', 3, 40)));
  writeln(StrToHex(Pbkdf2(haSha384, 'pw', 'na', 3, 0)), '|');

  { HKDF: RFC 5869 test case 1 (SHA-256), then no salt, no info, SHA-512 }
  ok := HexDecode('0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b', key);
  ok := ok and HexDecode('000102030405060708090a0b0c', s);
  ok := ok and HexDecode('f0f1f2f3f4f5f6f7f8f9', r);
  writeln(ok);
  writeln(StrToHex(HkdfExtract(haSha256, s, key)));
  writeln(StrToHex(Hkdf(haSha256, key, s, r, 42)));
  writeln(StrToHex(Hkdf(haSha256, key, '', '', 42)));
  writeln(StrToHex(Hkdf(haSha512, 'input', 'salt', 'info', 150)));

  { checksums }
  writeln(Crc32(''), ' ', Crc32('123456789'), ' ', Crc32c(''), ' ', Crc32c('123456789'),
    ' ', Adler32(''), ' ', Adler32('Wikipedia'));
  for i := 0 to 17 do
  begin
    s := Pat(Lens[i]);
    writeln(Lens[i], ' ', Crc32(s), ' ', Crc32c(s), ' ', Adler32(s));
  end;
  s := Pat(20000);
  writeln('adler 20000 ', Adler32(s));
  crc := Crc32Update(0, @s[1], 7000);
  crc := Crc32Update(crc, @s[7001], 13000);
  writeln('pieces ', crc = Crc32(s));
  crc := Crc32cUpdate(Crc32cUpdate(0, @s[1], 1), @s[2], 19999);
  writeln('pieces ', crc = Crc32c(s));
  crc := Adler32Update(Adler32Update(1, @s[1], 6000), @s[6001], 14000);
  writeln('pieces ', crc = Adler32(s));

  { FNV-1a and xxHash }
  writeln(Fnv1a32(''), ' ', Fnv1a32('a'), ' ', Fnv1a32('foobar'));
  writeln(Fnv1a64(''), ' ', Fnv1a64('a'), ' ', Fnv1a64('foobar'));
  for i := 0 to 13 do
  begin
    s := Pat(XLens[i]);
    writeln(XLens[i], ' ', Fnv1a32(s), ' ', Fnv1a64(s), ' ', Xxh32(s, 0), ' ',
      Xxh32(s, 12345), ' ', Xxh64(s, 0), ' ', Xxh64(s, qword($9E3779B97F4A7C15)));
  end;

  { hex and base64url }
  writeln(StrToHex(#0#1#254#255'Az'));
  for i := 0 to 6 do
  begin
    s := HexCases[i];
    ok := HexDecode(s, r);
    writeln('hex ''', s, ''' ', ok, ' ', StrToHex(r));
  end;
  s := #251#255#254#253#252;
  writeln(Base64Encode(s), ' ', Base64UrlEncode(s));
  for i := 0 to 12 do
  begin
    key := UrlCases[i];
    ok := Base64UrlDecode(key, r);
    writeln('b64url ''', key, ''' ', ok, ' ', StrToHex(r));
  end;
  for i := 0 to 300 do
  begin
    s := Pat(i);
    if not Base64UrlDecode(Base64UrlEncode(s), r) or (r <> s) then
      writeln('b64url round trip failed ', i);
  end;

  { constant-time comparison }
  writeln(ConstantTimeEquals('', ''), ' ', ConstantTimeEquals('abc', 'abc'), ' ',
    ConstantTimeEquals('abc', 'abd'), ' ', ConstantTimeEquals('abc', 'ab'), ' ',
    ConstantTimeEquals('abc', 'xbc'), ' ', ConstantTimeEquals(Pat(500), Pat(500)));

  { random: the lengths, and that it is not constant }
  writeln(length(RandomBytes(0)), ' ', length(RandomBytes(1)), ' ', length(RandomBytes(5000)),
    ' ', length(RandomHex(16)), ' ', RandomBytes(32) <> RandomBytes(32),
    ' ', RandomUInt64 <> RandomUInt64);
  for i := 0 to 9 do seen[i] := 0;
  for i := 1 to 5000 do
  begin
    k := RandomUInt32Below(10);
    if k > 9 then
      writeln('out of range')
    else
      seen[k] := seen[k] + 1;
  end;
  ok := true;
  for i := 0 to 9 do
    if (seen[i] < 350) or (seen[i] > 650) then ok := false;
  writeln('below ', ok, ' ', RandomUInt32Below(0), ' ', RandomUInt32Below(1));
end.
