{ The hashes unit: SHA-1 and SHA-256 on the FIPS 180 examples, a million
  'a's, and lengths at the edges of the padding (55, 56, 63, 64, 65 bytes:
  one or two final blocks), fed whole and in pieces; base64 on RFC 4648's
  examples, binary bytes, and the texts it refuses.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/hashes-vectors.expected
  RUN: %p3 --mode=tp %s -o %t.tp
  RUN: %t.tp | diff - %S/hashes-vectors.expected
}
{$H+}
program hashtest;
uses hashes;

var
  i, n: longint;
  s, r: string;
  c1: TSha1Context;
  c2: TSha256Context;
  d1: TSha1Digest;
  d2: TSha256Digest;
  ok: boolean;

procedure Both(const name, s: string);
begin
  writeln(name);
  writeln('  sha1   ', Sha1Hex(s));
  writeln('  sha256 ', Sha256Hex(s));
end;

procedure Dec(const s: string);
begin
  ok := Base64Decode(s, r);
  if ok then
    writeln('decode ''', s, ''' = ''', r, '''')
  else
    writeln('decode ''', s, ''' refused');
end;

begin
  Both('empty', '');
  Both('abc', 'abc');
  Both('448 bits', 'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq');
  Both('896 bits', 'abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu');

  { a million 'a's, in pieces of 1000 }
  s := '';
  for i := 1 to 1000 do
    s := s + 'a';
  Sha1Init(c1);
  Sha256Init(c2);
  for i := 1 to 1000 do
  begin
    Sha1UpdateStr(c1, s);
    Sha256UpdateStr(c2, s);
  end;
  Sha1Final(c1, d1);
  Sha256Final(c2, d2);
  writeln('million a');
  writeln('  sha1   ', BytesToHex(d1));
  writeln('  sha256 ', BytesToHex(d2));

  { the padding edges: whole, and byte by byte, must agree }
  for n := 54 to 66 do
  begin
    s := '';
    for i := 1 to n do
      s := s + chr(ord('a') + i mod 26);
    Sha256Init(c2);
    for i := 1 to n do
      Sha256Update(c2, @s[i], 1);
    Sha256Final(c2, d2);
    Sha1Init(c1);
    for i := 1 to n do
      Sha1Update(c1, @s[i], 1);
    Sha1Final(c1, d1);
    writeln(n:3, ' ', Copy(Sha1Hex(s), 1, 16), ' ', Copy(Sha256Hex(s), 1, 16), ' ',
      (BytesToHex(d1) = Sha1Hex(s)) and (BytesToHex(d2) = Sha256Hex(s)));
  end;

  { the WebSocket handshake's example (RFC 6455, section 1.3) }
  writeln('accept ', Base64Encode(BytesToStr(Sha1('dGhlIHNhbXBsZSBub25jZQ==' +
    '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'))));

  { base64: RFC 4648, section 10 }
  writeln('''', Base64Encode(''), ''' ''', Base64Encode('f'), ''' ''', Base64Encode('fo'), ''' ''',
    Base64Encode('foo'), ''' ''', Base64Encode('foob'), ''' ''', Base64Encode('fooba'), ''' ''',
    Base64Encode('foobar'), '''');
  Dec('');
  Dec('Zg==');
  Dec('Zm8=');
  Dec('Zm9vYmFy');
  s := '';
  for i := 0 to 255 do
    s := s + chr(i);
  ok := Base64Decode(Base64Encode(s), r);
  writeln('256 bytes round trip ', ok and (r = s), ' ', length(Base64Encode(s)));
  Dec('Zg=');
  Dec('Zg=a');
  Dec('Z===');
  Dec('Zh==');
  Dec('Zm9v YmFy');
  Dec('Zm9v*mFy');
end.
