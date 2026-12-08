program main;
{$H+}
uses sysutils, xml, catalog;
var
  B, B2: TBook;
  Sh, Sh2: TShelf;
  S: string;
begin
  B.Id := 42;
  B.InStock := True;
  B.Fmt := Hardcover;
  B.Title := 'Pascal & <LLVM>';
  B.BigIsbn := QWord(18446744073709551615);
  B.Price.Currency := 'USD';
  B.Price.Amount := 39.5;
  SetLength(B.Tags, 2);
  B.Tags[0] := 'compilers';
  B.Tags[1] := 'simd';
  B.Scratch := nil;

  S := B.ToXml(False);
  WriteLn(S);
  B2 := TBook.FromXml(S);
  WriteLn(B2.ToXml(False) = S, ' ', B2.Title, ' ', B2.Fmt = Hardcover,
          ' ', B2.Price.Currency, ' ', B2.Price.Amount:0:1, ' ',
          Length(B2.Tags), ' ', B2.Tags[1], ' ', B2.BigIsbn);

  { Unknown attributes and unknown child subtrees skipped; missing fields zeroed }
  B2 := TBook.FromXml(
    '<book id="7" extra="ignored" fmt="Ebook">' +
    '  <unknown><deep a="1">skip</deep></unknown>' +
    '  <Title>Minimal</Title>' +
    '</book>');
  WriteLn(B2.Id, ' ', B2.Title, ' ', B2.Fmt = Ebook, ' ', B2.InStock, ' ', Length(B2.Tags));

  { Classes, nested nil omission, and repeated unwrapped <book> elements }
  Sh := TShelf.Create;
  Sh.Section := 'CS';
  Sh.Parent := TShelf.Create;
  Sh.Parent.Section := 'Science';
  Sh.Parent.Parent := nil;
  SetLength(Sh.Books, 1);
  Sh.Books[0] := B;
  WriteLn(Sh.ToXml(True));
  Sh2 := TShelf.FromXml(Sh.ToXml(False));
  WriteLn(Sh2.Section, ' ', Sh2.Parent.Section, ' ', Sh2.Parent.Parent = nil,
          ' ', Sh2.Books[0].Price.Currency);
end.
