unit catalog;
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

  { a named array: written as the array it is }
  TTagList = array of string;

  [Xml('book')]
  TBook = partial record
    [XmlAttr('id')] Id: Int64;
    [XmlAttr('in_stock')] InStock: Boolean;
    [XmlAttr('fmt')] Fmt: TFormat;
    Title: string;
    BigIsbn: QWord;
    Price: TPrice;
    [XmlName('tag')] [XmlWrap('tags')] Tags: TTagList;
    [Skip] Scratch: Pointer;
  end;

  [Xml('shelf')]
  TShelf = partial class
  public
    [XmlAttr('section')] Section: string;
    Parent: TShelf;
    [XmlName('book')] Books: array of TBook;
  end;

implementation

end.
