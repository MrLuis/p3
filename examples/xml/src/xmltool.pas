program xmltool;
{ A small XML tool on unit xml (see README.md):

    xmltool pretty FILE          the document, indented
    xmltool compact FILE         the document on one line
    xmltool get FILE PATH        one element or attribute (/a/b[0]/@id), found
                                 without parsing the rest of the file
    xmltool check FILE           valid XML 1.0, or where it is not
    xmltool stats FILE           what the document holds
    xmltool catalog FILE         data/catalog.xml as records (typed) }
{$H+}
uses sysutils, xml, catalog;

function LoadFile(const Path: string): string;
var
  F: file;
  S: string;
begin
  if not FileExists(Path) then
  begin
    WriteLn('xmltool: cannot open ''', Path, '''');
    Halt(1);
  end;
  Assign(F, Path);
  Reset(F, 1);
  SetLength(S, FileSize(F));
  if Length(S) > 0 then
    BlockRead(F, S[1], Length(S));
  Close(F);
  Result := S;
end;

procedure Usage;
begin
  WriteLn('usage: xmltool pretty|compact|check|stats|catalog FILE');
  WriteLn('       xmltool get FILE /path/to/node');
  Halt(2);
end;

procedure WalkStats(const N: TXmlNode; Depth: Integer;
                    var Counts: array of Integer;
                    var AttrTotal, Deepest: Integer);
var
  C: TXmlNode;
begin
  Inc(Counts[Ord(N.Kind)]);
  if N.IsElement then
  begin
    Inc(AttrTotal, N.AttrCount);
    if Depth > Deepest then
      Deepest := Depth;
    for C in XmlChildren(N) do
      WalkStats(C, Depth + 1, Counts, AttrTotal, Deepest);
  end;
end;

procedure Stats(const Text: string);
const
  Names: array[TXmlKind] of string = ('element', 'text', 'cdata', 'comment', 'pi');
var
  D: TXmlDocument;
  Counts: array[0..4] of Integer;
  AttrTotal, Deepest, I: Integer;
  K: TXmlKind;
begin
  D := XmlParse(Text, [xroIgnoreWhitespace]);
  try
    FillChar(Counts, SizeOf(Counts), 0);
    AttrTotal := 0;
    Deepest := 0;
    for I := 0 to D.TopCount - 1 do
      WalkStats(D.TopAt(I), 1, Counts, AttrTotal, Deepest);
    for K := Low(TXmlKind) to High(TXmlKind) do
      WriteLn(Names[K]:8, ' ', Counts[Ord(K)]);
    WriteLn('attr':8, ' ', AttrTotal);
    WriteLn('depth':8, ' ', Deepest);
  finally
    D.Free;
  end;
end;

procedure ShowCatalog(const Text: string);
var
  C: TCatalog;
  B: TBook;
  I: Integer;
begin
  C := TCatalog.FromXml(Text);
  WriteLn(C.Section, ': ', Length(C.Books), ' books');
  for B in C.Books do
  begin
    Write('  #', B.Id, ' ', B.Title, ' — ', B.Author, ' (', B.Year, ', ',
          B.Format.ToString, ', ', B.Price.Currency, ' ', B.Price.Amount:0:2, ')');
    for I := 0 to High(B.Tags) do
      Write(' [', B.Tags[I], ']');
    WriteLn;
  end;
  { changed, and written back }
  C.Books[High(C.Books)].Format := Hardcover;
  WriteLn(C.Books[High(C.Books)].ToXml);
end;

var
  Cmd, Text: string;
  D: TXmlDocument;
  L: TXmlLazy;
begin
  if ParamCount < 2 then
    Usage;
  Cmd := ParamStr(1);
  Text := LoadFile(ParamStr(2));
  try
    if (Cmd = 'pretty') or (Cmd = 'compact') then
    begin
      D := XmlParse(Text, [xroIgnoreWhitespace]);
      WriteLn(D.ToXml(Cmd = 'pretty'));
      D.Free;
    end
    else if Cmd = 'get' then
    begin
      if ParamCount < 3 then
        Usage;
      L := XmlGetPath(Text, ParamStr(3));
      if not L.Exists then
      begin
        WriteLn('xmltool: no node at ', ParamStr(3));
        Halt(1);
      end;
      if L.IsAttribute then
        WriteLn(L.Text)
      else
        WriteLn(L.Raw);
    end
    else if Cmd = 'check' then
    begin
      D := XmlParse(Text);
      D.Free;
      WriteLn(ParamStr(2), ': valid XML');
    end
    else if Cmd = 'stats' then
      Stats(Text)
    else if Cmd = 'catalog' then
      ShowCatalog(Text)
    else
      Usage;
  except
    on E: EXmlError do
    begin
      WriteLn(ParamStr(2), ':', E.Line, ':', E.Column, ': ', E.Reason);
      Halt(1);
    end;
  end;
end.
