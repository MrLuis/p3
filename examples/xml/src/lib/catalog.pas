unit catalog;
{ The records of data/catalog.xml, read and written by the code the library's
  xml generator writes for the types marked [Xml]. }
{$H+}
{$modeswitch advancedrecords}
interface

uses xml;

type
  [Xml]
  TFormat = (Hardcover, Paperback, Ebook);

  [Xml('price')]
  TPrice = partial record
    [XmlAttr('currency')] Currency: string;
    [XmlText] Amount: Double;
  end;

  [Xml('book')]
  TBook = partial record
    [XmlAttr('id')] Id: Int64;
    [XmlAttr('format')] Format: TFormat;
    title: string;
    author: string;
    year: Integer;
    price: TPrice;
    [XmlName('tag')] [XmlWrap('tags')] Tags: array of string;
    [Skip] Selected: Boolean;
  end;

  [Xml('catalog')]
  TCatalog = partial record
    [XmlAttr('section')] Section: string;
    [XmlName('book')] Books: array of TBook;
  end;

implementation

end.
