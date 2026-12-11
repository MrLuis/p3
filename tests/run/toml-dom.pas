{ Unit toml: parse, read (V['a'][0], Path, iterators), change, write, the
  pull reader and errors.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/toml-dom.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/toml-dom.expected
}
program tomltest;
{$H+}
uses sysutils, toml;

const
  NL = #10;

procedure Bad(const S: string);
begin
  try
    TomlParse(S).Free;
    WriteLn('accepted: ', S);
  except
    on E: ETomlError do
      WriteLn(E.Message);
  end;
end;

var
  Sample, Text: string;
  D, D2: TTomlDocument;
  V, T, E: TTomlValue;
  M: TTomlMember;
  R: TTomlReader;
  I: Integer;
begin
  Sample :=
    '# a sample' + NL +
    'title = "TOML \u00e9\t!"' + NL +
    'ratio = -1_0.5e1' + NL +
    'flags = [0xFF, 0o7, 0b101, +1_000, inf, -inf, nan,]' + NL +
    'when = 1979-05-27 07:32:00.5-07:00' + NL +
    'day = 2000-02-29' + NL +
    'at = 23:59:59' + NL +
    'text = """' + NL + 'one \' + NL + '   two' + NL + 'three"""""' + NL +
    'raw = ''C:\temp''' + NL +
    'point = { x = 1, y.z = 2 }' + NL +
    '[servers.alpha]' + NL +
    'ip = "10.0.0.1"' + NL +
    '[servers]' + NL +
    'count = 1' + NL +
    '[[products]]' + NL +
    'name = "Hammer"' + NL +
    '[[products]]' + NL +
    '"odd key" = true' + NL +
    '[products.size]' + NL +
    'w = 2' + NL;
  D := TomlParse(Sample);
  V := D.Root;
  WriteLn(V['title'].AsString = 'TOML ' + #$C3#$A9#9'!');
  WriteLn(V['ratio'].AsDouble:0:1, ' ', V['flags'][0].AsInt64, ' ',
          V['flags'][1].AsInt64, ' ', V['flags'][2].AsInt64, ' ',
          V['flags'][3].AsInt64, ' ', V['flags'].Count);
  WriteLn(TomlDateTimeStr(V['when'].Kind, V['when'].AsDateTime), ' ',
          V['when'].AsDateTime.OffsetMinutes, ' ',
          TomlDateTimeStr(V['day'].Kind, V['day'].AsDateTime), ' ',
          V['at'].AsDateTime.Second);
  WriteLn(V['text'].AsString);
  WriteLn(V['raw'].AsString, ' ', V.Path('point.y.z').AsInt64, ' ',
          V.Path('servers.alpha.ip').AsString, ' ',
          V.Path('products.1."odd key"').AsBoolean, ' ',
          V['products'][1]['size']['w'].AsInt64);
  WriteLn(V['nope'].Exists, ' ', V['nope']['deeper'][0].Exists, ' ',
          V['ratio'].AsStringDef('none'), ' ', V['title'].AsInt64Def(-1));
  for M in TomlMembers(V['servers']) do
    Write(M.Key, ' ');
  for E in TomlItems(V['products']) do
    Write(E.Count, ' ');
  WriteLn;

  { written, and read back to the same text }
  Text := D.ToToml;
  Write(Text);
  D2 := TomlParse(Text);
  WriteLn(D2.ToToml = Text);
  D2.Free;

  { changes }
  V.Put('title', 'new');
  V.Put('extra', 7);
  V['flags'].Remove(0);
  V['flags'].Add('last');
  WriteLn(V.Delete('text'), ' ', V.Delete('text'));
  T := V.PutTable('owner');
  T.Put('copy', V['point']);
  T.PutArray('empty');
  T.PutTable('nothing');
  V['products'].AddTable.Put('name', 'Nail');
  D2 := TTomlDocument.Create;
  D2.Root.Put('title', V['title']);
  D2.Root.Put('products', V['products']);
  D2.Root.Put('owner', T);
  Write(D2.ToToml);
  D2.Free;
  WriteLn(V['point'].ToToml);
  D.Free;

  { the pull reader }
  R := TTomlReader.Create('a.b = [1, {c = 2}]' + NL + '[[t]]');
  while R.Read do
  begin
    Write(Ord(R.Token));
    if R.Token in [ttKey, ttTable, ttArrayTable] then
      for I := 0 to High(R.Key) do
        Write(':', R.Key[I]);
    Write(' ');
  end;
  WriteLn;
  R.Free;

  { errors }
  Bad('a = 1' + NL + 'a = 2');
  Bad('[a]' + NL + '[a]');
  Bad('a = {}' + NL + '[a.b]');
  Bad('a = []' + NL + '[[a]]');
  Bad('[a.b]' + NL + '[a]' + NL + 'b.c = 1');
  Bad('a.b = 1' + NL + '[a]');
  Bad('a = 01');
  Bad('a = 1__0');
  Bad('a = 9223372036854775808');
  Bad('a = 1979-02-29');
  Bad('a = "open');
  Bad('a = 1 b = 2');
  Bad('a = {x = 1,}');
  Bad('a = "' + #1 + '"');
  Bad('a = "' + #$FF + '"');
  Text := 'a = ';
  for I := 1 to 200 do
    Text := Text + '[';
  Bad(Text);
  WriteLn(TomlValid(''), ' ', TomlValid('='), ' ', TomlQuoteKey('a b'), ' ',
          TomlQuoteKey('a-b'));
end.
