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

  Version 3 and 5 (names, hashed with MD5 and SHA-1) are not here. }
unit uuid;

{$H+}

interface

uses sysutils;

{ A random (version 4) UUID. }
function UuidV4: TGUID;
{ A time-ordered (version 7) UUID, made now. }
function UuidV7: TGUID;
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

function randomGuid: TGUID;
var
  g: TGUID;
begin
  if CreateGUID(g) <> 0 then
    raise Exception.Create('no random bytes from the operating system');
  randomGuid := g;
end;

function UuidV4: TGUID;
begin
  UuidV4 := randomGuid; { CreateGUID makes version 4, variant 2 }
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
begin
  UuidVersion := u.D3 shr 12;
end;

function UuidVariant(const u: TGUID): longint;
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
    if a.D4[i] <> b.D4[i] then
    begin
      if a.D4[i] < b.D4[i] then
        UuidCompare := -1
      else
        UuidCompare := 1;
      exit;
    end;
end;

function UuidIsNil(const u: TGUID): boolean;
begin
  UuidIsNil := UuidCompare(u, NilUuid) = 0;
end;

end.
