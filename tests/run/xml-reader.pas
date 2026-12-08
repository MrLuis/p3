(* Unit xml: TXmlReader pull parser — prolog (BOM, XML declaration, DOCTYPE,
   PI, comments), namespaces, attributes (attribute-value whitespace
   normalization vs character references), entities (&lt;&gt;&amp;&quot;&apos;,
   decimal and hex character references including 4-byte UTF-8), CDATA,
   CRLF/CR end-of-line normalization, 16-byte SIMD boundary lengths, and
   well-formedness / security error diagnostics with exact line and column.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/xml-reader.expected
   RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
   RUN: %t.fast | diff - %S/xml-reader.expected
*)
program xmlreader;
{$H+}
uses sysutils, xml;

procedure CheckInvalid(const LabelName, Src: string);
var
  R: TXmlReader;
begin
  R := TXmlReader.Create(Src);
  try
    try
      while R.Read do
        ;
      WriteLn(LabelName, ': ACCEPTED (BUG)');
    except
      on E: EXmlError do
        WriteLn(LabelName, ': L', E.Line, ':C', E.Column, ' ', E.Reason);
    end;
  finally
    R.Free;
  end;
end;

procedure TestTokensAndNamespaces;
const
  Doc =
    #$EF#$BB#$BF +
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'#10 +
    '<!DOCTYPE library [ <!-- internal subset comment --> ]>'#10 +
    '<?style type="text/xsl"?>'#10 +
    '<!-- top comment -->'#10 +
    '<library xmlns="http://example.com/lib" xmlns:dc="http://purl.org/dc/elements/1.1/">'#10 +
    '  <book id="42" raw="a'#9'b'#10'c&#10;d" dc:lang="en">'#10 +
    '    <dc:title>Ada &amp; &lt;Analytical&gt; &#69;ngine &#x1F680;</dc:title>'#10 +
    '    <note><![CDATA[x < y && z > 0]]></note>'#10 +
    '    <empty flag="true"/>'#10 +
    '  </book>'#10 +
    '</library>';
var
  R: TXmlReader;
begin
  R := TXmlReader.Create(Doc, [xroIgnoreWhitespace]);
  try
    while R.Read do
    begin
      case R.Token of
        xtDeclaration:
          WriteLn('DECL ver=', R.Version, ' enc=', R.Encoding, ' sa=', R.Standalone);
        xtDoctype:
          WriteLn('DOCTYPE ', R.Name);
        xtPI:
          WriteLn('PI ', R.Name, ' [', R.AsString, ']');
        xtComment:
          WriteLn('COMMENT [', Trim(R.AsString), ']');
        xtStartElement:
          begin
            WriteLn('START ', R.Name, ' local=', R.LocalName, ' pfx=', R.Prefix,
                    ' ns=', R.NamespaceUri, ' empty=', R.IsEmptyElement,
                    ' attrs=', R.AttrCount);
            if R.NameEquals('book') then
            begin
              WriteLn('  id=', R.AttrInt64('id'),
                      ' raw_len=', Length(R.Attr('raw')),
                      ' raw_lf=', Ord(R.Attr('raw')[6]) = 10,
                      ' raw_tab_sp=', R.Attr('raw')[2] = ' ',
                      ' dc:lang=', R.Attr('dc:lang'),
                      ' ns0=', R.AttrNamespaceUri(0),
                      ' ns2=', R.AttrNamespaceUri(2));
            end
            else if R.NameEquals('empty') then
              WriteLn('  flag=', R.AttrBoolean('flag'));
          end;
        xtEndElement:
          WriteLn('END ', R.Name, ' ns=', R.NamespaceUri);
        xtText:
          WriteLn('TEXT [', R.AsString, ']');
        xtCData:
          WriteLn('CDATA [', R.AsString, ']');
      end;
    end;
  finally
    R.Free;
  end;
end;

function MakePad(N: Integer): string;
var
  I: Integer;
begin
  SetLength(Result, N);
  for I := 1 to N do
    Result[I] := 'x';
end;

procedure TestSimdEdgesAndEol;
var
  I, Bad: Integer;
  Pad, Src, OutStr: string;
  R: TXmlReader;
begin
  Bad := 0;
  for I := 0 to 80 do
  begin
    Pad := MakePad(I);
    Src := '<r a="' + Pad + '&quot;' + Pad + '">' +
           Pad + #13#10 + 'mid' + #13 + '&amp;' + Pad + '</r>';
    R := TXmlReader.Create(Src);
    try
      if not R.Read or (R.Token <> xtStartElement) then Inc(Bad);
      if R.Attr('a') <> (Pad + '"' + Pad) then Inc(Bad);
      OutStr := R.ReadElementText;
      if OutStr <> (Pad + #10 + 'mid' + #10 + '&' + Pad) then Inc(Bad);
    finally
      R.Free;
    end;
  end;
  WriteLn('simd edges bad: ', Bad);
end;

begin
  TestTokensAndNamespaces;
  TestSimdEdgesAndEol;

  CheckInvalid('mismatch', '<a><b></a>');
  CheckInvalid('unclosed', '<root>'#10'  <child>text');
  CheckInvalid('dup-attr', '<a x="1" y="2" x="3"/>');
  CheckInvalid('lt-in-attr', '<a x="1 < 2"/>');
  CheckInvalid('bad-comment', '<a><!-- no -- double --></a>');
  CheckInvalid('cdata-end-in-text', '<a>bad ]]> here</a>');
  CheckInvalid('unknown-entity', '<a>&mystery;</a>');
  CheckInvalid('surrogate-ref', '<a>&#xD800;</a>');
  CheckInvalid('zero-ref', '<a>&#0;</a>');
  CheckInvalid('dtd-entity', '<!DOCTYPE a [ <!ENTITY x "boom"> ]><a/>');
  CheckInvalid('two-roots', '<a/><b/>');
  CheckInvalid('late-decl', '<a/><?xml version="1.0"?>');
  WriteLn('valid check: ', XmlValid('<ok a="1">hi</ok>'), ' ', XmlValid('<a></b>'));
end.
