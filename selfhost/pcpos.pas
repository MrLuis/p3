{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcpos;
{$H+} { strings of any length (DIALECT.md section 2) }
{ Positions of the language server: between a byte offset in a text and the
  line and character an editor means, in UTF-8 or UTF-16 units, and between
  file URIs and paths. The Pascal counterpart of src/lsp/Positions.cpp. }

interface

uses pcsys, pcutil;

type
  TPosition = record
    line, character: longint; { 0-based; characters in the encoding's units }
  end;

{ The position of byte offset of the n bytes at text (past the end: the end);
  utf16 selects the units. }
function positionAt(text: PCharArray; n, offset: int64; utf16: boolean): TPosition;

{ The byte offset of p in the text; a position past the end of its line is the
  end of the line, one past the last line the end of the text. }
function offsetAt(text: PCharArray; n: int64; p: TPosition; utf16: boolean): int64;

{ file:///a/b%20c.pas <-> /a/b c.pas (and file:///C:/x <-> C:/x). uriToPath
  returns false for a URI that is not a file: one. }
function uriToPath(const uri: string; var path: string): boolean;
function pathToUri(const path: string): string;

implementation

{ the length in bytes of the UTF-8 sequence that starts with byte c (1 for a
  byte that cannot start one) }
function sequenceLength(c: longint): longint;
begin
  if (c >= $F0) and (c < $F8) then
    sequenceLength := 4
  else if c >= $E0 then
  begin
    if c < $F0 then
      sequenceLength := 3
    else
      sequenceLength := 1;
  end
  else if c >= $C2 then
  begin
    if c < $E0 then
      sequenceLength := 2
    else
      sequenceLength := 1;
  end
  else
    sequenceLength := 1;
end;

{ the units a sequence of len bytes takes }
function unitsOf(len: longint; utf16: boolean): longint;
begin
  if not utf16 then
    unitsOf := len
  else if len = 4 then
    unitsOf := 2
  else
    unitsOf := 1;
end;

function positionAt(text: PCharArray; n, offset: int64; utf16: boolean): TPosition;
var
  p: TPosition;
  lineStart, i: int64;
  len: int64;
begin
  if offset > n then
    offset := n;
  p.line := 0;
  p.character := 0;
  lineStart := 0;
  i := 0;
  while i < offset do
  begin
    if text^[i] = #10 then
    begin
      p.line := p.line + 1;
      lineStart := i + 1;
    end;
    i := i + 1;
  end;
  i := lineStart;
  while i < offset do
  begin
    len := sequenceLength(ord(text^[i]));
    if len > n - i then
      len := n - i;
    if (text^[i] = #13) and (i + 1 < n) and (text^[i + 1] = #10) then
      break; { a CR before LF is part of the line end }
    if i + len > offset then
      break; { the offset is inside a sequence: its start }
    p.character := p.character + unitsOf(len, utf16);
    i := i + len;
  end;
  positionAt := p;
end;

function offsetAt(text: PCharArray; n: int64; p: TPosition; utf16: boolean): int64;
var
  i, len: int64;
  l, col: longint;
begin
  i := 0;
  for l := 1 to p.line do
  begin
    while (i < n) and (text^[i] <> #10) do
      i := i + 1;
    if i >= n then
      exit(n);
    i := i + 1;
  end;
  col := 0;
  while (i < n) and (col < p.character) do
  begin
    if (text^[i] = #10) or ((text^[i] = #13) and (i + 1 < n) and (text^[i + 1] = #10)) then
      break;
    len := sequenceLength(ord(text^[i]));
    if len > n - i then
      len := n - i;
    col := col + unitsOf(len, utf16);
    i := i + len;
  end;
  offsetAt := i;
end;

function hexValue(c: char): longint;
begin
  if (c >= '0') and (c <= '9') then
    hexValue := ord(c) - ord('0')
  else if (c >= 'a') and (c <= 'f') then
    hexValue := ord(c) - ord('a') + 10
  else if (c >= 'A') and (c <= 'F') then
    hexValue := ord(c) - ord('A') + 10
  else
    hexValue := -1;
end;

function isLetter(c: char): boolean;
begin
  isLetter := ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z'));
end;

function uriToPath(const uri: string; var path: string): boolean;
var
  rest, o: string;
  i, slash: longint;
begin
  uriToPath := false;
  if copy(uri, 1, 7) <> 'file://' then
    exit;
  rest := copy(uri, 8, length(uri));
  { file://host/path: only an empty host or localhost }
  if copy(rest, 1, 1) <> '/' then
  begin
    slash := pos('/', rest);
    if slash = 0 then
      exit;
    if copy(rest, 1, slash - 1) <> 'localhost' then
      exit;
    rest := copy(rest, slash, length(rest));
  end;
  o := '';
  i := 1;
  while i <= length(rest) do
  begin
    if (rest[i] = '%') and (i + 2 <= length(rest)) and (hexValue(rest[i + 1]) >= 0) and
       (hexValue(rest[i + 2]) >= 0) then
    begin
      o := o + chr(hexValue(rest[i + 1]) * 16 + hexValue(rest[i + 2]));
      i := i + 3;
    end
    else
    begin
      o := o + rest[i];
      i := i + 1;
    end;
  end;
  { /C:/x is a Windows path }
  if (length(o) >= 3) and (o[1] = '/') and (o[3] = ':') and isLetter(o[2]) then
    o := copy(o, 2, length(o));
  path := o;
  uriToPath := true;
end;

function pathToUri(const path: string): string;
const
  hex = '0123456789ABCDEF';
var
  p, o: string;
  i: longint;
  c: char;
  plain: boolean;
begin
  p := path;
  for i := 1 to length(p) do
    if p[i] = '\' then
      p[i] := '/';
  o := 'file://';
  if (length(p) > 0) and (p[1] <> '/') then
    o := o + '/'; { C:/x -> file:///C:/x }
  for i := 1 to length(p) do
  begin
    c := p[i];
    plain := isLetter(c) or ((c >= '0') and (c <= '9')) or (c = '/') or (c = '-') or
             (c = '_') or (c = '.') or (c = '~') or (c = ':');
    if plain then
      o := o + c
    else
      o := o + '%' + hex[ord(c) div 16 + 1] + hex[ord(c) mod 16 + 1];
  end;
  pathToUri := o;
end;

end.
