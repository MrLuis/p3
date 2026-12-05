{ The name-based UUIDs of the uuid unit (RFC 9562, versions 3 and 5): the same
  namespace and name give the same UUID, here the ones Python's uuid module
  gives (the expected output is from it), for the four namespaces of the RFC,
  a namespace of one's own, the empty name, and a name of binary bytes.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/rtl-uuid-names.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/rtl-uuid-names.expected
}
program rtluuidnames;
uses sysutils, uuid;

var
  mine, u: TGUID;

procedure Show(const label_: string; const ns: TGUID; const name: string);
begin
  u := UuidV3(ns, name);
  write(label_, ' v3 ', UuidToStr(u), ' ', UuidVersion(u), UuidVariant(u));
  u := UuidV5(ns, name);
  writeln(' v5 ', UuidToStr(u), ' ', UuidVersion(u), UuidVariant(u));
end;

begin
  writeln(UuidToStr(UuidNsDns), ' ', UuidToStr(UuidNsUrl), ' ', UuidToStr(UuidNsOid),
    ' ', UuidToStr(UuidNsX500));
  Show('dns', UuidNsDns, 'python.org');
  Show('dns', UuidNsDns, 'www.example.com');
  Show('dns', UuidNsDns, '');
  Show('url', UuidNsUrl, 'https://example.com/a?b=c');
  Show('oid', UuidNsOid, '1.3.6.1.4.1');
  Show('x500', UuidNsX500, 'CN=Test, O=Example');
  mine := StrToUuid('f81d4fae-7dec-11d0-a765-00a0c91e6bf6');
  Show('mine', mine, 'one');
  Show('mine', mine, 'two');
  Show('mine', mine, #0#1#254#255);
  Show('mine', mine, 'a name that is longer than one block of the hash, so that the hashing needs two blocks at least');
end.
