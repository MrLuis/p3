{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcsplice;
{$H+} { strings of any length (DIALECT.md section 2) }
{ Text the compiler put into a source it read (the code a source generator
  wrote, included as a file): where it is in the text as spliced. A tool that shows
  the source as written (the language server) maps offsets across these. The
  counterpart of SpliceRange in include/p3/Driver/Driver.h. }

interface

uses pcutil;

{ Records that len bytes at offset of the file path (absolute) were spliced
  in; ranges are added in order of offset. }
procedure spliceAddRange(const path: string; offset, len: longint);
{ Does the file have splices? }
function spliceHas(const path: string): boolean;
{ An offset of the spliced text, as an offset of the text as written. }
function spliceToOriginal(const path: string; offset: longint): longint;
{ The text of the file without what was spliced into it. }
function spliceWithout(const path, text: string): string;

implementation

const
  maxRanges = 4;

type
  PEntry = ^TEntry;
  TEntry = record
    path: PName;
    n: longint;
    off, len: array[0..maxRanges - 1] of longint;
  end;

var
  entries: TPtrList; { of PEntry }
  ready: boolean;

function find(const path: string): PEntry;
var
  i: longint;
  p: PName;
begin
  find := nil;
  if not ready then
    exit;
  p := intern(path);
  for i := 0 to entries.count - 1 do
    if PEntry(listGet(entries, i))^.path = p then
      exit(PEntry(listGet(entries, i)));
end;

procedure spliceAddRange(const path: string; offset, len: longint);
var
  e: PEntry;
begin
  if not ready then
  begin
    listInit(entries);
    ready := true;
  end;
  e := find(path);
  if e = nil then
  begin
    e := PEntry(arenaAlloc(sizeof(TEntry)));
    e^.path := intern(path);
    e^.n := 0;
    listAdd(entries, e);
  end;
  if e^.n < maxRanges then
  begin
    e^.off[e^.n] := offset;
    e^.len[e^.n] := len;
    e^.n := e^.n + 1;
  end;
end;

function spliceHas(const path: string): boolean;
begin
  spliceHas := find(path) <> nil;
end;

function spliceToOriginal(const path: string; offset: longint): longint;
var
  e: PEntry;
  i, removed: longint;
begin
  e := find(path);
  if e = nil then
    exit(offset);
  removed := 0;
  for i := 0 to e^.n - 1 do
  begin
    if offset >= e^.off[i] + e^.len[i] then
      removed := removed + e^.len[i]
    else if offset >= e^.off[i] then
      exit(e^.off[i] - removed);
  end;
  spliceToOriginal := offset - removed;
end;

function spliceWithout(const path, text: string): string;
var
  e: PEntry;
  i, at: longint;
  r: string;
begin
  e := find(path);
  if e = nil then
    exit(text);
  r := '';
  at := 0;
  for i := 0 to e^.n - 1 do
  begin
    if (e^.off[i] < at) or (e^.off[i] + e^.len[i] > length(text)) then
      continue;
    r := r + copy(text, at + 1, e^.off[i] - at);
    at := e^.off[i] + e^.len[i];
  end;
  spliceWithout := r + copy(text, at + 1, length(text));
end;

end.
