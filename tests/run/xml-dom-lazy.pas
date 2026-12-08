(* Unit xml: TXmlDocument / TXmlNode arena DOM (parsing, zero-copy writeback,
   Node['child'], Node[idx], Node['@attr'], Path, iterators, 500-child hash
   lookup table, mutation, compact and pretty TXmlWriter), and TXmlLazy
   (XmlGet, XmlGetPath, XmlLazyElements, and 1,500-document 16-byte SIMD Skip
   stress test).
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/xml-dom-lazy.expected
   RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
   RUN: %t.fast | diff - %S/xml-dom-lazy.expected
*)
program xmldomlazy;
{$H+}
uses sysutils, xml;

const
  CatalogXml =
    '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    '<catalog xmlns="http://example.com/cat" xmlns:m="http://example.com/meta">'#10 +
    '  <book id="101" m:featured="true">'#10 +
    '    <title>Pascal &amp; Compilers</title>'#10 +
    '    <price currency="USD">29.5</price>'#10 +
    '  </book>'#10 +
    '  <book id="202" m:featured="false">'#10 +
    '    <title>SIMD Vectors</title>'#10 +
    '    <price currency="EUR">42</price>'#10 +
    '    <empty/>'#10 +
    '  </book>'#10 +
    '</catalog>';

procedure TestDomAndWriter;
var
  Doc, Built, ReParsed: TXmlDocument;
  B, Root, Item: TXmlNode;
  A: TXmlAttr;
  SumIds, I, Miss: Integer;
begin
  Doc := XmlParse(CatalogXml, [xroIgnoreWhitespace]);
  try
    WriteLn('root=', Doc.Root.Name, ' ns=', Doc.Root.NamespaceUri,
            ' count=', Doc.Root.ElementCount);
    WriteLn('b0_id=', Doc.Root['book']['@id'].AsInt64,
            ' b0_title=', Doc.Root['book']['title'].Text,
            ' b0_price=', Doc.Root['book']['price'].AsDouble:0:1,
            ' b0_cur=', Doc.Root['book']['price'].Attr('currency'));
    WriteLn('b1_path_title=', Doc.Root.Path('/catalog/book[1]/title').Text,
            ' b1_path_id=', Doc.Root.Path('book[1]/@id').AsInt64,
            ' b1_feat_ns=', Doc.Root[1]['@m:featured'].NamespaceUri,
            ' missing=', Doc.Root['nope']['@x'].Exists,
            ' def=', Doc.Root['nope'].AsInt64Def(-7));

    SumIds := 0;
    for B in XmlElementsNamed(Doc.Root, 'book') do
      SumIds := SumIds + Integer(B['@id'].AsInt64);
    WriteLn('iter sum ids=', SumIds);

    for A in XmlAttrs(Doc.Root[0]) do
      WriteLn('attr ', A.Name, '=', A.Value);
  finally
    Doc.Free;
  end;

  { Build, mutate, pretty-print, and round-trip }
  Built := TXmlDocument.Create;
  try
    Built.HasDeclaration := True;
    Root := Built.SetRootElement('order');
    Root.SetAttr('id', 99);
    Root.SetAttr('paid', True);
    Root.AddComment(' first item ');
    Item := Root.AddElement('item');
    Item.SetAttr('sku', 'A&B"1');
    Item.AddElement('name', 'Widget <Pro>');
    Item.AddElement('qty', '3');
    Item.AddCData('raw <tag> & stuff');
    Root.AddElement('temp', 'drop-me');
    Root.RemoveChild(2);
    WriteLn('--- pretty ---');
    WriteLn(Built.ToXml(True));
    ReParsed := XmlParse(Built.ToXml(False));
    try
      WriteLn('roundtrip sku=', ReParsed.Root['item'].Attr('sku'),
              ' qty=', ReParsed.Root['item']['qty'].AsInt64,
              ' paid=', ReParsed.Root['@paid'].AsBoolean);
    finally
      ReParsed.Free;
    end;
  finally
    Built.Free;
  end;

  { 500 distinct child elements -> exercises open-addressed child hash slots }
  Built := TXmlDocument.Create;
  try
    Root := Built.SetRootElement('big');
    for I := 0 to 499 do
      Root.AddElement('k' + IntToStr(I), IntToStr(I * 3));
    Miss := 0;
    for I := 499 downto 0 do
      if Root['k' + IntToStr(I)].AsInt64 <> Int64(I) * 3 then
        Inc(Miss);
    if Root['k_absent'].Exists then
      Inc(Miss);
    WriteLn('big 500 lookup misses: ', Miss);
  finally
    Built.Free;
  end;
end;

procedure TestLazyAndSkipStress;
const
  Pieces: array[0..7] of string = (
    'plain',
    'a &amp; b &lt; c &gt; d',
    '<sub a="1 > 0" b=''x &lt; 2 &amp; > 0''/>',
    '<!-- <not-a-tag> & </book> -->',
    '<![CDATA[<book><fake/></book>]]>',
    '<?pi <tag> "quotes" ?>',
    '<nest><inner k="v">hello</inner></nest>',
    '0123456789abcdef0123456789'
  );
var
  L, Sub: TXmlLazy;
  SubDoc: TXmlDocument;
  Count: Integer;
  Seed: QWord;
  I, J, N, Bad: Integer;
  XmlStr: string;

  function NextRand(M: Integer): Integer;
  begin
    {$Q-}{$R-}
    Seed := Seed * QWord(6364136223846793005) + QWord(1442695040888963407);
    Result := Integer((Seed shr 33) mod QWord(M));
    {$Q+}{$R+}
  end;

begin
  WriteLn('lazy title1=', XmlGet(CatalogXml, ['book[1]', 'title']).Text,
          ' lazy price0=', XmlGetPath(CatalogXml, '/catalog/book[0]/price').AsDouble:0:1,
          ' lazy attr=', XmlGetPath(CatalogXml, '/catalog/book[1]/@id').AsInt64,
          ' lazy miss=', XmlGetPath(CatalogXml, '/catalog/book[9]/title').Exists);

  Count := 0;
  for L in XmlLazyElements(CatalogXml, 'book') do
  begin
    Inc(Count);
    Sub := L.Get(['price']);
    WriteLn('lazy iter ', L.Attr('id'), ' -> ', Sub.Attr('currency'), ' ', Sub.Text);
  end;
  SubDoc := XmlGet(CatalogXml, ['book[0]']).Parse;
  try
    WriteLn('lazy parse root=', SubDoc.Root.Name, ' id=', SubDoc.Root.Attr('id'));
  finally
    SubDoc.Free;
  end;

  { 1,500 randomized documents testing 16-byte SIMD Skip across comments,
    CDATA, PIs, nested tags, and '>' inside quoted attributes }
  Seed := 17;
  Bad := 0;
  for I := 1 to 1500 do
  begin
    XmlStr := '<root><skip>';
    N := 1 + NextRand(12);
    for J := 1 to N do
      XmlStr := XmlStr + Pieces[NextRand(High(Pieces) + 1)];
    XmlStr := XmlStr + '</skip><target v="' + IntToStr(I) + '">' +
              IntToStr(I * 7) + '</target></root>';
    if (XmlGet(XmlStr, ['target']).AsInt64 <> Int64(I) * 7) or
       (XmlGetPath(XmlStr, '/root/target/@v').AsInt64 <> I) then
      Inc(Bad);
  end;
  WriteLn('lazy skip stress bad: ', Bad);
end;

begin
  TestDomAndWriter;
  TestLazyAndSkipStress;
end.
