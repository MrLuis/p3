{ Unit yaml: parse, read (V['a'][0], Path, iterators), the core schema,
  anchors, several documents, change, write, the events and errors.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/yaml-dom.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/yaml-dom.expected
  (and with the contracts of the unit: no member of a node is nil)
  RUN: %p3 --mode=objfpc -fcontracts %s -o %t.contracts
  RUN: %t.contracts | diff - %S/yaml-dom.expected
}
program yamltest;
{$H+}
uses sysutils, yaml;

const
  NL = #10;

procedure Bad(const S: string);
begin
  try
    YamlParse(S).Free;
    WriteLn('accepted: ', S);
  except
    on E: EYamlError do
      WriteLn(E.Message);
  end;
end;

var
  Sample, Text: string;
  D, D2: TYamlDocument;
  Docs: TYamlDocuments;
  V, T, E: TYamlValue;
  M: TYamlMember;
  R: TYamlReader;
  I: Integer;
begin
  Sample :=
    '%YAML 1.2' + NL +
    '---' + NL +
    '# a sample' + NL +
    'name: shop' + NL +
    'version: 1.10' + NL +
    'ports: [80, 0x1F, 0o17, -5]' + NL +
    'flags: {on: yes, ok: True, none: ~, ratio: .5, big: .inf}' + NL +
    'quoted: "a\tb é' + NL +
    '  folded"' + NL +
    'single: ''it''''s''' + NL +
    'script: |' + NL +
    '  line one' + NL +
    '    indented' + NL +
    'folded: >-' + NL +
    '  one' + NL +
    '  two' + NL +
    NL +
    '  three' + NL +
    'base: &base' + NL +
    '  retries: 3' + NL +
    '  hosts:' + NL +
    '  - name: a' + NL +
    '    up: true' + NL +
    '  - - nested' + NL +
    'copy: *base' + NL +
    'point: !point [1, 2]' + NL +
    'text: !!str 12' + NL +
    '? [a, b]' + NL +
    ': pair' + NL;
  D := YamlParse(Sample);
  V := D.Root;
  WriteLn(V['name'].AsString, ' ', V['version'].AsDouble:0:2, ' ', V['version'].AsText,
          ' ', V['ports'][1].AsInt64, ' ', V['ports'][2].AsInt64, ' ',
          V['ports'][3].AsInt64);
  WriteLn(V['flags']['on'].AsString, ' ', V['flags']['ok'].AsBoolean, ' ',
          V['flags']['none'].IsNull, ' ', V['flags']['ratio'].AsDouble:0:1);
  WriteLn(V['quoted'].AsString = 'a'#9'b '#$C3#$A9' folded', ' ', V['single'].AsString);
  Write(V['script'].AsString);
  WriteLn(V['folded'].AsString);
  WriteLn(V.Path('base.hosts.0.name').AsString, ' ', V.Path('copy.retries').AsInt64,
          ' ', V['point'].Tag, ' ', V['text'].IsString, ' ', V['nope']['x'][0].Exists);
  for M in YamlMembers(V['base']) do
    Write(M.Key, ' ');
  for E in YamlItems(V['ports']) do
    Write(E.AsInt64, ' ');
  WriteLn;

  { written, and read back to the same text }
  Text := D.ToYaml;
  Write(Text);
  D2 := YamlParse(Text);
  WriteLn(D2.ToYaml = Text);
  D2.Free;

  { an alias is the same value; Put copies }
  V['base'].Put('retries', 5);
  WriteLn(V['copy']['retries'].AsInt64);
  D2 := TYamlDocument.Create;
  T := D2.RootMapping;
  T.Put('copied', V['base']['hosts'][0]);
  T.Put('multi', 'a' + NL + 'b');
  T.Put('kept', 'x' + NL + NL);
  T.Put('looks', '1.10');
  T.Put('yes', 'yes');
  T.Put('colon: here', '- not a list');
  T.PutNull('none');
  T.PutMapping('empty');
  T.PutSequence('list').AddMapping.Put('k', 1);
  T['list'].AddSequence;
  WriteLn(T.Delete('none'), ' ', T.Delete('none'));
  T['list'].Remove(1);
  Write(D2.ToYaml);
  D2.Free;
  D.Free;

  Docs := YamlParseAll('--- 1' + NL + '---' + NL + 'a: 2' + NL + '...' + NL + '[3]' + NL);
  for I := 0 to High(Docs) do
  begin
    Write(Docs[I].ToYaml);
    Docs[I].Free;
  end;

  R := TYamlReader.Create('&x [a, *y]');
  while R.Read do
    Write(Ord(R.Kind), ':', R.Value, R.Anchor, ' ');
  WriteLn;
  R.Free;

  Bad('a: 1' + NL + 'a: 2');
  Bad('1: a' + NL + '0x1: b');
  Bad('a: &x [*x]');
  Bad('a: *nowhere');
  Bad('a: b: c');
  Bad('a:' + NL + #9 + 'b: 1');
  Bad('a: [1,');
  Bad('a: "open');
  Bad('a: 99999999999999999999');
  Bad('a: !!int x');
  Bad('--- 1' + NL + '--- 2');
  Bad('a: ' + #1);
  Bad('a: ' + #$FF);
  Text := '';
  for I := 1 to 300 do
    Text := Text + '[';
  Bad(Text);
  WriteLn(YamlValid(''), ' ', YamlValid(']'), ' ', YamlQuote('a b'), ' ',
          YamlQuote('no'), ' ', YamlFloat(1e300 * 1e300));
end.
