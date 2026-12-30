(* nethttp2: HPACK. The examples of RFC 7541, appendix C, decoded (with the
   size of the table after each) and, those the encoder writes the same way,
   encoded; every byte through the Huffman code; blocks that are not valid;
   table size changes; a small block that stands for a huge list; what is
   never indexed; random lists through an encoder and a decoder that stay in
   step, and random blocks, which a decoder takes or refuses but survives.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/nethttp2-hpack.expected
*)
{$H+}
program nethttp2_hpack;
uses sysutils, nethttp2;

function Hex(const S: string): string;
const
  Digits = '0123456789abcdef';
var
  i: Integer;
begin
  Result := '';
  for i := 1 to Length(S) do
    Result := Result + Digits[Ord(S[i]) shr 4 + 1] + Digits[Ord(S[i]) and 15 + 1];
end;

function Raw(const H: string): string;
var
  i: Integer;
begin
  SetLength(Result, Length(H) div 2);
  for i := 1 to Length(Result) do
    Result[i] := Chr(StrToInt('$' + Copy(H, i * 2 - 1, 2)));
end;

procedure Show(D: THpackDecoder; const What, Block: string);
var
  h: THttp2Headers;
  i: Integer;
begin
  case D.Decode(Raw(Block), h) of
    hrOk:
      begin
        Writeln(What, ': table ', D.Table.Size, ' in ', D.Table.Count);
        for i := 0 to High(h) do
          Writeln('  ', h[i].Name, ': ', h[i].Value, (if h[i].Sensitive then ' (sensitive)' else ''));
      end;
    hrTooLarge: Writeln(What, ': too large, table ', D.Table.Size);
    hrBad: Writeln(What, ': bad: ', D.Error);
  end;
end;

{ one block for a fresh decoder }
procedure One(const What, Block: string);
var
  d: THpackDecoder;
begin
  d := THpackDecoder.Create;
  Show(d, What, Block);
  d.Free;
end;

procedure Three(const What: string; TableSize: Integer; const A, B, C: string);
var
  d: THpackDecoder;
begin
  d := THpackDecoder.Create;
  if TableSize <> HpackDefaultTableSize then
    d.Table.SetMaxSize(TableSize);
  Show(d, What + '.1', A);
  Show(d, What + '.2', B);
  Show(d, What + '.3', C);
  d.Free;
end;

procedure Integers;

  procedure Int(Bits, V: Integer);
  var
    b: THttp2Buffer;
    s: string;
    p, got: Integer;
    ok: Boolean;
  begin
    b.Clear;
    HpackWriteInt(b, 0, Bits, V);
    s := b.Take;
    p := 1;
    ok := HpackReadInt(s, p, Bits, got);
    Writeln('int ', V, ' in ', Bits, ' bits: ', Hex(s), ' ', ok and (got = V) and (p = Length(s) + 1));
  end;

  procedure BadInt(const H: string);
  var
    p, v: Integer;
  begin
    p := 1;
    Writeln('int ', H, ': ', HpackReadInt(Raw(H), p, 5, v));
  end;

begin
  Int(5, 10);                            { C.1.1 }
  Int(5, 1337);                          { C.1.2 }
  Int(8, 42);                            { C.1.3 }
  Int(5, 30);
  Int(5, 31);
  Int(7, 127);
  Int(7, 254);
  Int(7, 255);
  Int(4, 268435455);
  BadInt('');
  BadInt('1f');
  BadInt('1f80');
  BadInt('1f808080');
  BadInt('1f80808000');
  BadInt('1fffffffff0f');                { past 2^28: refused }
end;

procedure Huffman;
var
  s, back, code: string;
  i, wrong: Integer;
begin
  wrong := 0;
  s := '';
  for i := 0 to 255 do
  begin
    s := s + Chr(i);
    code := HpackHuffmanEncode(Chr(i));
    if not HpackHuffmanDecode(code, 1, Length(code), back) or (back <> Chr(i)) then
      wrong := wrong + 1;
    code := HpackHuffmanEncode(s);
    if not HpackHuffmanDecode(code, 1, Length(code), back) or (back <> s) then
      wrong := wrong + 1;
  end;
  Writeln('huffman: ', wrong, ' wrong; all bytes take ', Length(HpackHuffmanEncode(s)));
  Writeln('huffman: www.example.com ', Hex(HpackHuffmanEncode('www.example.com')));
  Writeln('huffman: empty ', HpackHuffmanDecode('', 1, 0, back));
  { 'a' is 00011: padded with zeros; with a whole byte of ones; EOS itself }
  Writeln('huffman: zeros ', HpackHuffmanDecode(Raw('18'), 1, 1, back));
  Writeln('huffman: ones ', HpackHuffmanDecode(Raw('1f'), 1, 1, back), ' ', back);
  Writeln('huffman: 8 more ones ', HpackHuffmanDecode(Raw('1fff'), 1, 2, back));
  Writeln('huffman: EOS ', HpackHuffmanDecode(Raw('ffffffff'), 1, 4, back));
  Writeln('huffman: EOS, then a ', HpackHuffmanDecode(Raw('fffffffc7f'), 1, 5, back));
  Writeln('huffman: cut code ', HpackHuffmanDecode(Raw('fffa'), 1, 2, back));
end;

procedure Encoding;
var
  e: THpackEncoder;
  a: array of THttp2Header;
begin
  { C.4: the same bytes }
  e := THpackEncoder.Create;
  a := [Http2Header(':method', 'GET'), Http2Header(':scheme', 'http'), Http2Header(':path', '/'),
        Http2Header(':authority', 'www.example.com')];
  Writeln('C.4.1 ', Hex(e.Encode(a)) = '828684418cf1e3c2e5f23a6ba0ab90f4ff');
  a := [Http2Header(':method', 'GET'), Http2Header(':scheme', 'http'), Http2Header(':path', '/'),
        Http2Header(':authority', 'www.example.com'), Http2Header('cache-control', 'no-cache')];
  Writeln('C.4.2 ', Hex(e.Encode(a)) = '828684be5886a8eb10649cbf');
  a := [Http2Header(':method', 'GET'), Http2Header(':scheme', 'https'), Http2Header(':path', '/index.html'),
        Http2Header(':authority', 'www.example.com'), Http2Header('custom-key', 'custom-value')];
  Writeln('C.4.3 ', Hex(e.Encode(a)) = '828785bf408825a849e95ba97d7f8925a849e95bb8e8b4bf');
  Writeln('C.4 table ', e.Table.Size);
  { in no table }
  a := [Http2Header('authorization', 'Bearer abc'), Http2Header('x-token', 'abc', true),
        Http2Header('cookie', 'id=1'), Http2Header('content-length', '10')];
  One('secrets', Hex(e.Encode(a)));
  Writeln('secrets: table still ', e.Table.Size);
  { smaller, then larger, before the next block: both are announced }
  e.SetPeerTableSize(100);
  e.SetPeerTableSize(1000);
  a := [Http2Header(':method', 'GET')];
  Writeln('sizes 100, 1000: ', Hex(e.Encode(a)), ' table ', e.Table.Size);
  Writeln('then: ', Hex(e.Encode(a)));
  e.SetPeerTableSize(1 shl 30);
  Writeln('size 2^30: ', Hex(e.Encode(a)), ' (4096)');
  e.SetPeerTableSize(0);
  a := [Http2Header('x', 'y')];
  Writeln('size 0: ', Hex(e.Encode(a)), ' ', Hex(e.Encode(a)), ' table ', e.Table.Size);
  e.Free;
end;

procedure Limits;
var
  d: THpackDecoder;
  e: THpackEncoder;
  a: array of THttp2Header;
  big, block: string;
  h: THttp2Headers;
  r: THpackResult;
begin
  { SETTINGS made the table smaller: the peer has to say so first }
  d := THpackDecoder.Create;
  Show(d, 'an entry', '400a637573746f6d2d6b65790d637573746f6d2d686561646572');
  d.SetTableSize(50);
  Show(d, 'smaller, not said', 'be');
  Show(d, 'smaller, said', '3f1382');
  Show(d, 'the entry is gone', 'be');
  Show(d, 'more than allowed', '3f1482');
  d.Free;
  { 4 KB in the table, then named by 5000 bytes: 20 MB }
  d := THpackDecoder.Create(10000);
  e := THpackEncoder.Create;
  SetLength(big, 1900);
  FillChar(big[1], Length(big), 'v');
  a := [Http2Header('x-big', big)];
  Writeln('bomb: first ', d.Decode(e.Encode(a), h) = hrOk, ' ', Length(h));
  SetLength(block, 5000);
  FillChar(block[1], Length(block), Chr($BE));
  r := d.Decode(block, h);
  Writeln('bomb: ', r = hrTooLarge, ' kept ', Length(h));
  Writeln('bomb: goes on ', d.Decode(e.Encode(a), h) = hrOk, ' ', Length(h));
  e.Free;
  d.Free;
end;

var
  Seed: Cardinal = 12345;

function Rnd(N: Integer): Integer;
begin
  Seed := Cardinal((QWord(Seed) * 1103515245 + 12345) and $7FFFFFFF);
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

function RandomText(N: Integer): string;
var
  i: Integer;
begin
  SetLength(Result, N);
  for i := 1 to N do
    if Rnd(8) = 0 then
      Result[i] := Chr(Rnd(256))
    else
      Result[i] := Chr(97 + Rnd(26));
end;

procedure RandomLists;
var
  e: THpackEncoder;
  d: THpackDecoder;
  names, values: array[0..39] of string;
  a: array of THttp2Header;
  h: THttp2Headers;
  round, i, wrong, n: Integer;
  same: Boolean;
begin
  e := THpackEncoder.Create;
  d := THpackDecoder.Create(1000000);
  for i := 0 to 39 do
  begin
    names[i] := RandomText(1 + Rnd(30));
    values[i] := RandomText(Rnd(200));
  end;
  names[0] := 'content-type';
  names[1] := ':path';
  names[2] := 'etag';
  wrong := 0;
  for round := 1 to 4000 do
  begin
    if Rnd(50) = 0 then
    begin
      n := Rnd(5000);
      d.SetTableSize(n);
      e.SetPeerTableSize(n);
    end;
    if Rnd(10) = 0 then
      values[Rnd(40)] := RandomText(Rnd(3000));
    SetLength(a, Rnd(20));
    for i := 0 to High(a) do
      a[i] := Http2Header(names[Rnd(40)], values[Rnd(40)], Rnd(20) = 0);
    same := (d.Decode(e.Encode(a), h) = hrOk) and (Length(h) = Length(a)) and
            (e.Table.Size = d.Table.Size) and (e.Table.Count = d.Table.Count);
    if same then
      for i := 0 to High(a) do
        if (h[i].Name <> a[i].Name) or (h[i].Value <> a[i].Value) or
           (a[i].Sensitive and not h[i].Sensitive) then
          same := false;
    if not same then
      wrong := wrong + 1;
  end;
  Writeln('random lists: ', wrong, ' wrong of 4000');
  e.Free;
  d.Free;
end;

procedure RandomBlocks;
var
  d: THpackDecoder;
  h: THttp2Headers;
  round, i, k, n: Integer;
  valid, s: string;
begin
  valid := Raw('828684418cf1e3c2e5f23a6ba0ab90f4ff400a637573746f6d2d6b65790c637573746f6d2d76616c7565be');
  n := 0;
  d := THpackDecoder.Create(1000);
  for round := 1 to 30000 do
  begin
    if round mod 2 = 0 then
      s := RandomText(Rnd(40))
    else
    begin
      s := valid;
      for i := 0 to Rnd(4) do
      begin
        k := 1 + Rnd(Length(s));
        s[k] := Chr(Rnd(256));
      end;
      SetLength(s, 1 + Rnd(Length(s)));
    end;
    if d.Decode(s, h) <> hrBad then
      n := n + 1;
    if (d.Table.Size > d.Table.MaxSize) or (d.Table.Size < 0) then
      Writeln('random blocks: table of ', d.Table.Size);
  end;
  Writeln('random blocks: done, some taken: ', n > 0, ', some refused: ', n < 30000);
  d.Free;
end;

begin
  Integers;
  Huffman;
  One('C.2.1', '400a637573746f6d2d6b65790d637573746f6d2d686561646572');
  One('C.2.2', '040c2f73616d706c652f70617468');
  One('C.2.3', '100870617373776f726406736563726574');
  One('C.2.4', '82');
  Three('C.3', 4096, '828684410f7777772e6578616d706c652e636f6d',
    '828684be58086e6f2d6361636865',
    '828785bf400a637573746f6d2d6b65790c637573746f6d2d76616c7565');
  Three('C.4', 4096, '828684418cf1e3c2e5f23a6ba0ab90f4ff', '828684be5886a8eb10649cbf',
    '828785bf408825a849e95ba97d7f8925a849e95bb8e8b4bf');
  Three('C.5', 256,
    '4803333032580770726976617465611d4d6f6e2c203231204f637420323031332032303a31333a323120474d54' +
    '6e1768747470733a2f2f7777772e6578616d706c652e636f6d',
    '4803333037c1c0bf',
    '88c1611d4d6f6e2c203231204f637420323031332032303a31333a323220474d54c05a04677a6970' +
    '7738666f6f3d4153444a4b48514b425a584f5157454f50495541585157454f49553b206d61782d61' +
    '67653d333630303b2076657273696f6e3d31');
  Three('C.6', 256,
    '488264025885aec3771a4b6196d07abe941054d444a8200595040b8166e082a62d1bff6e919d29ad' +
    '171863c78f0b97c8e9ae82ae43d3',
    '4883640effc1c0bf',
    '88c16196d07abe941054d444a8200595040b8166e084a62d1bffc05a839bd9ab77ad94e7821dd7f2' +
    'e6c7b335dfdfcd5b3960d5af27087f3672c1ab270fb5291f9587316065c003ed4ee5b1063d5007');
  Encoding;
  { not valid }
  One('index 0', '80');
  One('index 62 of nothing', 'be');
  One('integer cut', 'ff');
  One('integer too long', 'ffffffffffff7f');
  One('name cut', '400a6375');
  One('no value', '4001');
  One('value cut', '4001610a62');
  One('huffman padding', '4001618118');
  One('late size update', '8220');
  One('size over the limit', '3fe21f');
  One('size at the limit', '3fe11f82');
  One('empty block', '');
  Limits;
  RandomLists;
  RandomBlocks;
end.
