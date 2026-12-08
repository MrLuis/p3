# xml demo

`xmltool`, a small command on p3's **`xml` unit** (after Rust's
[quick-xml](https://github.com/tafia/quick-xml) and
[roxmltree](https://github.com/RazrFalcon/roxmltree)): a document parsed and
written back, one element or attribute found without parsing the rest, errors
with their line and column, and records read and written by code that the
library's xml generator writes at build time (no run-time type information).

```sh
cd examples/xml
../../build-mac/bin/p3                      # (or p3) builds bin/xmltool
bin/xmltool catalog data/catalog.xml        # typed: the records of catalog.xml
bin/xmltool get data/catalog.xml '/catalog/book[1]/author'
bin/xmltool get data/catalog.xml '/catalog/book[1]/@id'
bin/xmltool pretty data/catalog.xml
bin/xmltool stats data/catalog.xml
bin/xmltool check broken.xml                # broken.xml:2:7: closing tag 'a' does not match 'b'
```

```
compilers: 3 books
  #101 Algorithms & Data Structures — Niklaus Wirth (1976, Hardcover, USD 44.50) [Pascal] [algorithms]
  #102 Notes on the <Analytical Engine> — Ada Lovelace (1843, Paperback, GBP 29.00) [computing]
  #103 Compiler Construction — Grace Hopper (1952, Ebook, USD 19.95)
<book id="103" format="Hardcover"><title>Compiler Construction</title><author>Grace Hopper</author><year>1952</year><price currency="USD">19.95</price><tags/></book>
```

## What it shows

- `XmlParse(Text, [xroIgnoreWhitespace])` and `D.ToXml(Pretty)` — `pretty`,
  `compact`, `check`: an arena-allocated DOM document, and its XML text back.
- `XmlGetPath(Text, '/catalog/book[1]/author')` and `'/catalog/book[1]/@id'` —
  `get`: one element or attribute, skipping unvisited subtrees 16 bytes at a
  time with SIMD vectors.
- `for C in XmlChildren(N)`, `N.Kind`, `N.AttrCount` — `stats`: a walk over a
  document.
- `[Xml]` on the types of `src/lib/catalog.pas`, with `"generators": ["xml"]`
  in `p3.json` — `catalog`: `TCatalog.FromXml(Text)` reads straight into the
  records (`B.Format`, an enumeration read by name; `B.Price`, an attribute +
  `[XmlText]` value; `B.Tags`, a wrapped `[XmlWrap('tags')]` dynamic array),
  and `B.ToXml` writes one back.
- `EXmlError` — its `Line`, `Column` and `Reason`.

The generated code is in `gen/` (`catalog-*.intf.inc`, `catalog-*.impl.inc`).
