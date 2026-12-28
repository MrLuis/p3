{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's Uuid: RFC 9562 UUIDs, held in a TGUID (predeclared; the text form of
  SysUtils' GUIDToString is the braced upper case one of Free Pascal, this
  unit's is the RFC's: lower case, no braces, 8-4-4-4-12).

  The 16 bytes of a UUID are in network order, as the text reads them: the
  TGUID fields D1, D2 and D3 hold the first 8 bytes as numbers, so comparing
  the fields in order (UuidCompare) is comparing the bytes.

  UuidV4: random. UuidV7: the 48 bits of the Unix time in milliseconds first,
  then random bits, so that ids made later sort after those made earlier;
  two ids made in the same millisecond are in no particular order (no
  counter is kept: that would need state shared by all threads). Random bits
  come from the operating system (runtime/sys.c); if there are none, an
  Exception is raised.

  UuidV3 and UuidV5 are the same UUID for the same namespace and name, on
  every machine: the MD5 or the SHA-1 of the namespace's 16 bytes followed by
  the name's bytes, cut to 128 bits (RFC 9562, section 5.3 and 5.5). Use
  UuidV5; version 3 is for the ids that already exist. The namespaces of the
  RFC are UuidNsDns, UuidNsUrl, UuidNsOid and UuidNsX500; any UUID will do as
  a namespace of your own.

    UuidToStr(UuidV5(UuidNsDns, 'python.org')) = '886313e1-3b8a-5372-9b90-0c9aee199e5d' }
unit uuid;

{$H+}

interface

uses sysutils, hashes;

{ A random (version 4) UUID. }
function UuidV4: TGUID;
{ A time-ordered (version 7) UUID, made now. }
function UuidV7: TGUID;
{ A name-based UUID: version 3 (MD5) and version 5 (SHA-1) of the name's
  bytes within the namespace ns. }
function UuidV3(const ns: TGUID; const name: string): TGUID;
function UuidV5(const ns: TGUID; const name: string): TGUID;
{ The namespaces of RFC 9562, appendix B: for a domain name, a URL, an ISO
  OID and an X.500 DN. }
function UuidNsDns: TGUID;
function UuidNsUrl: TGUID;
function UuidNsOid: TGUID;
function UuidNsX500: TGUID;
{ All zero bits; all one bits. }
function NilUuid: TGUID;
function MaxUuid: TGUID;

{ The version (the top four bits of the 7th byte): 4 for UuidV4, 7 for
  UuidV7. }
function UuidVersion(const u: TGUID): longint;
{ The variant, from the top bits of the 9th byte: 0 (NCS, reserved), 2 (this
  RFC's: the ones UuidV4 and UuidV7 make), 6 (Microsoft), 7 (reserved). }
function UuidVariant(const u: TGUID): longint;
{ The Unix time in milliseconds a version 7 UUID holds (0 for others). }
function UuidTimeMs(const u: TGUID): int64;

{ Lower case, without braces: 'f81d4fae-7dec-11d0-a765-00a0c91e6bf6'. }
function UuidToStr(const u: TGUID): string;
{ Reads that, and also the braced form and 32 digits without hyphens, in
  either case. StrToUuid raises EConvertError. }
function TryStrToUuid(const s: string; var u: TGUID): boolean;
function StrToUuid(const s: string): TGUID;

{ -1, 0 or 1: byte by byte, so version 7 UUIDs sort by their time. }
function UuidCompare(const a, b: TGUID): longint;
function UuidIsNil(const u: TGUID): boolean;

implementation

function sys_unix_ms: int64; cdecl; external name '__pas_sys_unix_ms';

{ 122 random bits (RandomFill, in hashes) with the version 4 and the
  variant 2 bits set }
function randomGuid: TGUID;
var
  g: TGUID;
begin
  RandomFill(g, SizeOf(g));
  g.D3 := (g.D3 and $0FFF) or $4000;
  g.D4[0] := (g.D4[0] and $3F) or $80;
  randomGuid := g;
end;

function UuidV4: TGUID;
begin
  UuidV4 := randomGuid;
end;

{ the 16 bytes of the UUID, in the order the text reads them }
function guidBytes(const u: TGUID): string;
  ensures length(result) = 16;
  modifies nothing;
var
  s: string;
  i: longint;
begin
  SetLength(s, 16);
  for i := 0 to 3 do
    s[i + 1] := chr((u.D1 shr (24 - 8 * i)) and 255);
  s[5] := chr(u.D2 shr 8);
  s[6] := chr(u.D2 and 255);
  s[7] := chr(u.D3 shr 8);
  s[8] := chr(u.D3 and 255);
  for i := 0 to 7 do
    s[9 + i] := chr(u.D4[i]);
  guidBytes := s;
end;

{ the first 16 bytes of a digest, with the version and the variant 2 set }
function nameGuid(const digest: string; version: longint): TGUID;
  requires (length(digest) >= 16) and (version >= 0) and (version <= 15);
  ensures result.D3 div 4096 = version;
  ensures (result.D4[0] >= $80) and (result.D4[0] <= $BF);
  modifies nothing;
var
  g: TGUID;
  i: longint;
begin
  g.D1 := (longword(ord(digest[1])) shl 24) or (longword(ord(digest[2])) shl 16) or
          (longword(ord(digest[3])) shl 8) or longword(ord(digest[4]));
  g.D2 := word((ord(digest[5]) shl 8) or ord(digest[6]));
  g.D3 := word((ord(digest[7]) shl 8) or ord(digest[8]));
  g.D3 := (g.D3 and $0FFF) + version * $1000; { (no bit in both) }
  for i := 0 to 7 do
    g.D4[i] := ord(digest[9 + i]);
  g.D4[0] := (g.D4[0] and $3F) or $80;
  nameGuid := g;
end;

function UuidV3(const ns: TGUID; const name: string): TGUID;
begin
  UuidV3 := nameGuid(HashBytes(haMd5, guidBytes(ns) + name), 3);
end;

function UuidV5(const ns: TGUID; const name: string): TGUID;
begin
  UuidV5 := nameGuid(HashBytes(haSha1, guidBytes(ns) + name), 5);
end;

function UuidNsDns: TGUID;
begin
  UuidNsDns := StrToUuid('6ba7b810-9dad-11d1-80b4-00c04fd430c8');
end;

function UuidNsUrl: TGUID;
begin
  UuidNsUrl := StrToUuid('6ba7b811-9dad-11d1-80b4-00c04fd430c8');
end;

function UuidNsOid: TGUID;
begin
  UuidNsOid := StrToUuid('6ba7b812-9dad-11d1-80b4-00c04fd430c8');
end;

function UuidNsX500: TGUID;
begin
  UuidNsX500 := StrToUuid('6ba7b814-9dad-11d1-80b4-00c04fd430c8');
end;

function UuidV7: TGUID;
var
  g: TGUID;
  ms: int64;
begin
  g := randomGuid; { the random bits; variant 2 already set }
  ms := sys_unix_ms;
  g.D1 := longword((ms shr 16) and $FFFFFFFF);
  g.D2 := word(ms and $FFFF);
  g.D3 := (g.D3 and $0FFF) or $7000;
  UuidV7 := g;
end;

function NilUuid: TGUID;
  ensures (result.D1 = 0) and (result.D2 = 0) and (result.D3 = 0);
  ensures forall i in 0..7: result.D4[i] = 0;
  modifies nothing;
var
  g: TGUID;
begin
  FillChar(g, SizeOf(g), 0);
  NilUuid := g;
end;

function MaxUuid: TGUID;
var
  g: TGUID;
begin
  FillChar(g, SizeOf(g), 255);
  MaxUuid := g;
end;

function UuidVersion(const u: TGUID): longint;
  ensures (result = u.D3 div 4096) and (result >= 0) and (result <= 15);
  modifies nothing;
begin
  UuidVersion := u.D3 shr 12;
end;

function UuidVariant(const u: TGUID): longint;
  ensures (result = 0) or (result = 2) or (result = 6) or (result = 7);
  ensures (result = 2) = ((u.D4[0] >= $80) and (u.D4[0] <= $BF));
  modifies nothing;
var
  top: longint;
begin
  top := u.D4[0] shr 5; { three bits }
  if top < 4 then
    UuidVariant := 0
  else if top < 6 then
    UuidVariant := 2
  else if top = 6 then
    UuidVariant := 6
  else
    UuidVariant := 7;
end;

function UuidTimeMs(const u: TGUID): int64;
  ensures (result >= 0) and (result <= $FFFFFFFFFFFF);
  ensures (u.D3 div 4096 <> 7) implies (result = 0);
  modifies nothing;
begin
  if UuidVersion(u) = 7 then
    UuidTimeMs := (int64(u.D1) shl 16) or u.D2
  else
    UuidTimeMs := 0;
end;

function UuidToStr(const u: TGUID): string;
begin
  UuidToStr := LowerCase(Copy(GUIDToString(u), 2, 36));
end;

function TryStrToUuid(const s: string; var u: TGUID): boolean;
var
  t: string;
begin
  t := s;
  if (Length(t) = 38) and (t[1] = '{') and (t[38] = '}') then
    t := Copy(t, 2, 36);
  if Length(t) = 32 then
    t := Copy(t, 1, 8) + '-' + Copy(t, 9, 4) + '-' + Copy(t, 13, 4) + '-' +
         Copy(t, 17, 4) + '-' + Copy(t, 21, 12);
  TryStrToUuid := (Length(t) = 36) and TryStringToGUID('{' + t + '}', u);
end;

function StrToUuid(const s: string): TGUID;
var
  g: TGUID;
begin
  if not TryStrToUuid(s, g) then
    raise EConvertError.Create('"' + s + '" is not a valid UUID value');
  StrToUuid := g;
end;

function UuidCompare(const a, b: TGUID): longint;
  ensures (result >= -1) and (result <= 1);
  ensures (result = 0) = ((a.D1 = b.D1) and (a.D2 = b.D2) and (a.D3 = b.D3) and
                          (forall i in 0..7: a.D4[i] = b.D4[i]));
  modifies nothing;
var
  i: longint;
begin
  UuidCompare := 0;
  if a.D1 <> b.D1 then
  begin
    if a.D1 < b.D1 then
      UuidCompare := -1
    else
      UuidCompare := 1;
    exit;
  end;
  if a.D2 <> b.D2 then
  begin
    if a.D2 < b.D2 then
      UuidCompare := -1
    else
      UuidCompare := 1;
    exit;
  end;
  if a.D3 <> b.D3 then
  begin
    if a.D3 < b.D3 then
      UuidCompare := -1
    else
      UuidCompare := 1;
    exit;
  end;
  for i := 0 to 7 do
  begin
    invariant result = 0;
    invariant forall k in 0..i - 1: a.D4[k] = b.D4[k];
    if a.D4[i] <> b.D4[i] then
    begin
      if a.D4[i] < b.D4[i] then
        UuidCompare := -1
      else
        UuidCompare := 1;
      exit;
    end;
  end;
end;

function UuidIsNil(const u: TGUID): boolean;
  ensures result = ((u.D1 = 0) and (u.D2 = 0) and (u.D3 = 0) and
                    (forall i in 0..7: u.D4[i] = 0));
  modifies nothing;
begin
  UuidIsNil := UuidCompare(u, NilUuid) = 0;
end;

end.
