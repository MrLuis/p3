{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcindex;
{$H+} { strings of any length (DIALECT.md section 2) }
{ The symbol index of an analysis, for the language server: after Sema, a
  walk over the checked tree records every declaration and every use of one
  (with the declaration Sema resolved it to), as plain data: byte ranges in
  the files' text, which the index keeps a copy of. The counterpart of
  src/lsp/Index.cpp, and its dump (p3-lsp --dump-index) must read the same.

  The index is built in the compiler's process (p3 --lsp-analyze) and handed
  to the server as JSON (indexToJson, indexFromJson). }

interface

uses pcsys, pcutil, pcjson, pcdiag, pcast, pctypes, pcproject, pcsplice;

type
  TSymKind = (skProgram, skUnit, skRoutine, skMethod, skConstructor, skVar,
              skParam, skConst, skType, skClass, skRecord, skInterface, skEnum,
              skEnumMember, skField, skProperty, skLabel);

  PSymbol = ^TSymbol;
  TSymbol = record
    name: string;
    kind: TSymKind;
    file_: longint;
    nameBegin, nameEnd: longint; { the name where it is declared }
    { the declaration as far as the tree tells: from its name to the end of
      what it contains (a routine's body, a type's members) or of its line }
    begin_, end_: longint;
    detail: string; { the signature, for hover }
    doc: string;    { the comment right above it }
    parent: longint; { the type or routine it is a member of (the outline) }
    inOutline: boolean;
    overrides: longint; { the method it overrides, or -1 }
  end;

  { a label the editor shows in the text: the type of a variable or lambda
    parameter that was not written, the conversion applied }
  PHint = ^THint;
  THint = record
    file_, offset: longint;
    label_: string;
    padLeft, isType: boolean;
  end;

  PReference = ^TReference;
  TReference = record
    file_, begin_, end_: longint;
    sym: longint;
    { a name found through a with statement: where its record expression
      begins (in the same file), else -1 }
    with_: longint;
  end;

  TSymbolIndex = record
    files: TPtrList;   { of PName: absolute paths }
    texts: TPtrList;   { of PStrBox: their text, as analysed }
    symbols: TPtrList; { of PSymbol }
    refs: TPtrList;    { of PReference, sorted by (file, begin) }
    hints: TPtrList;   { of PHint, sorted by (file, offset) }
    { where the units came from: the unit library (not the project's own, so
      not to be edited), and the directories `uses` searched before it }
    libraryDir: string;
    searchDirs: TPtrList; { of PName }
  end;
  PSymbolIndex = ^TSymbolIndex;

  PStrBox = ^TStrBox;
  TStrBox = record
    s: string;
  end;

{ Builds the index of a checked program or unit (root) and the units it uses. }
function buildIndex(root: PDecl; const units: TPtrList): PSymbolIndex;

{ The directories the next buildIndex records as where units come from: those
  `uses` searches, the unit library last (of PName). }
procedure indexSetDirs(const dirs: TPtrList);
function indexLibraryDir(idx: PSymbolIndex): string;
function indexNumSearchDirs(idx: PSymbolIndex): longint;
function indexSearchDir(idx: PSymbolIndex; i: longint): string;

{ What a tool that is not the index needs of the walk that builds it
  (completion: pccomplete.pas): every use of a name (with what Sema resolved
  it to) and every expression, as buildIndex sees them. The counterpart of
  forEachRef and forEachExpr of src/lsp/Index.cpp. }
type
  TIndexRefHook = procedure(const id: TIdent; d: PDecl);
  TIndexExprHook = procedure(e: PNode);

procedure indexWalk(root: PDecl; const units: TPtrList; onRef: TIndexRefHook;
                    onExpr: TIndexExprHook; useRef, useExpr: boolean);

{ The kind the index gives a declaration, and the name of a type as the
  index writes it. }
function indexKindOf(d: PDecl): TSymKind;
function indexTypeName(t: PType): string;

{ The index as text, for tests: the declarations, then the uses with the
  place they resolve to (file:line:column, 1-based). }
function dumpIndex(idx: PSymbolIndex): string;

function indexToJson(idx: PSymbolIndex): PJVal;
function indexFromJson(v: PJVal): PSymbolIndex;

function indexText(idx: PSymbolIndex; file_: longint): string;
function indexFileName(idx: PSymbolIndex; file_: longint): string;
function indexFileOf(idx: PSymbolIndex; const path: string): longint;
function indexSymbol(idx: PSymbolIndex; i: longint): PSymbol;
function indexNumSymbols(idx: PSymbolIndex): longint;
function indexNumRefs(idx: PSymbolIndex): longint;
function indexHint(idx: PSymbolIndex; i: longint): PHint;
function indexNumHints(idx: PSymbolIndex): longint;
function indexRef(idx: PSymbolIndex; i: longint): PReference;
{ The use of a symbol at byte offset of a file, or nil. }
function indexReferenceAt(idx: PSymbolIndex; file_, offset: longint): PReference;
{ The symbol whose declared name is at offset, or -1. }
function indexDeclarationAt(idx: PSymbolIndex; file_, offset: longint): longint;

implementation

const
  kindNames: array[0..16] of string = (
    'program', 'unit', 'routine', 'method', 'constructor', 'var', 'param',
    'const', 'type', 'class', 'record', 'interface', 'enum', 'enummember',
    'field', 'property', 'label');

{ --- Text helpers (0-based offsets into a string) --- }

function isWordChar(c: char): boolean;
begin
  isWordChar := ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or
                ((c >= '0') and (c <= '9')) or (c = '_');
end;

function lowerChar(c: char): char;
begin
  if (c >= 'A') and (c <= 'Z') then
    lowerChar := chr(ord(c) + 32)
  else
    lowerChar := c;
end;

function lowerStr(const s: string): string;
var
  i: longint;
  r: string;
begin
  r := '';
  for i := 1 to length(s) do
    r := r + lowerChar(s[i]);
  lowerStr := r;
end;

function isSpaceChar(c: char): boolean;
begin
  isSpaceChar := (c = ' ') or (c = #9) or (c = #13) or (c = #10);
end;

{ the text from b to e (0-based, e exclusive) }
function slice(const t: string; b, e: longint): string;
begin
  if b < 0 then
    b := 0;
  if e > length(t) then
    e := length(t);
  if e <= b then
    slice := ''
  else
    slice := copy(t, b + 1, e - b);
end;

function trimStr(const s: string): string;
var
  b, e: longint;
begin
  b := 1;
  e := length(s);
  while (b <= e) and isSpaceChar(s[b]) do
    b := b + 1;
  while (e >= b) and isSpaceChar(s[e]) do
    e := e - 1;
  trimStr := copy(s, b, e - b + 1);
end;

{ runs of white space become one space; the ends are trimmed }
function collapse(const s: string): string;
var
  r: string;
  i: longint;
  space: boolean;
  c: char;
begin
  r := '';
  space := false;
  for i := 1 to length(s) do
  begin
    c := s[i];
    if (c = ' ') or (c = #9) or (c = #13) or (c = #10) then
    begin
      space := r <> '';
      continue;
    end;
    if space then
      r := r + ' ';
    space := false;
    r := r + c;
  end;
  collapse := r;
end;

{ the text from b to the first ';' outside parentheses (or to the end of the
  line when oneLine), at most 300 bytes }
function headerFrom(const t: string; b: longint; oneLine: boolean): string;
var
  depth, i: longint;
  c: char;
begin
  depth := 0;
  i := b;
  while (i < length(t)) and (i - b < 300) do
  begin
    c := t[i + 1];
    if (c = '(') or (c = '[') then
      depth := depth + 1
    else if (c = ')') or (c = ']') then
      depth := depth - 1
    else if (c = ';') and (depth <= 0) then
      break
    else if oneLine and (c = #10) then
      break;
    i := i + 1;
  end;
  headerFrom := collapse(slice(t, b, i));
end;

{ where the line before position p (0-based) starts: the last #10 before p, +1 }
function lineStartBefore(const t: string; p: longint): longint;
var
  i: longint;
begin
  i := p - 1;
  if i >= length(t) then
    i := length(t) - 1;
  while (i >= 0) and (t[i + 1] <> #10) do
    i := i - 1;
  lineStartBefore := i + 1;
end;

function startsWith(const s, prefix: string): boolean;
begin
  startsWith := copy(s, 1, length(prefix)) = prefix;
end;

function endsWith(const s, suffix: string): boolean;
begin
  endsWith := (length(s) >= length(suffix)) and
              (copy(s, length(s) - length(suffix) + 1, length(suffix)) = suffix);
end;

{ the comment right above the line of offset: // lines, or one brace or
  paren-star block (not a directive), with no blank line between }
function docAbove(const t: string; offset: longint): string;
var
  lines: TPtrList; { of PName: the lines found, last first }
  lineStart, endPos, prevEnd, prevStart, i, close_, open_, bs: longint;
  l, body, r, lineText: string;
  brace: boolean;
  parts: string;
begin
  listInit(lines);
  lineStart := lineStartBefore(t, offset);
  endPos := lineStart;
  while endPos > 0 do
  begin
    prevEnd := endPos - 1; { the line feed }
    prevStart := lineStartBefore(t, prevEnd);
    lineText := slice(t, prevStart, prevEnd);
    l := trimStr(lineText);
    if startsWith(l, '//') then
    begin
      l := copy(l, 3, length(l));
      while startsWith(l, '/') do
        l := copy(l, 2, length(l));
      listAdd(lines, intern(trimStr(l)));
      endPos := prevStart;
      if prevStart = 0 then
        break;
      continue;
    end;
    if (lines.count = 0) and (endsWith(l, '}') or endsWith(l, '*)')) then
    begin
      brace := endsWith(l, '}');
      { the closing character's place in the line }
      close_ := -1;
      for i := length(lineText) downto 1 do
        if (brace and (lineText[i] = '}')) or (not brace and (lineText[i] = '*')) then
        begin
          close_ := prevStart + i - 1;
          break;
        end;
      if close_ < 0 then
        break;
      open_ := -1;
      if brace then
      begin
        for i := close_ downto 0 do
          if t[i + 1] = '{' then
          begin
            open_ := i;
            break;
          end;
      end
      else
      begin
        for i := close_ - 1 downto 0 do
          if (t[i + 1] = '(') and (i + 1 < length(t)) and (t[i + 2] = '*') then
          begin
            open_ := i;
            break;
          end;
      end;
      if open_ < 0 then
        break;
      if pos('$', slice(t, open_, open_ + 3)) > 0 then
        break;
      if brace then
        body := trimStr(slice(t, open_ + 1, close_))
      else
        body := trimStr(slice(t, open_ + 2, close_));
      { the block must start its line }
      bs := lineStartBefore(t, open_);
      if trimStr(slice(t, bs, open_)) <> '' then
        break;
      r := '';
      parts := '';
      for i := 1 to length(body) do
      begin
        if body[i] = #10 then
        begin
          if r <> '' then
            r := r + #10;
          r := r + trimStr(parts);
          parts := '';
        end
        else
          parts := parts + body[i];
      end;
      { the last line (and the first, when there is no line feed) }
      if r <> '' then
        r := r + #10;
      r := r + trimStr(parts);
      listFree(lines);
      exit(r);
    end;
    break;
  end;
  r := '';
  for i := 0 to lines.count - 1 do
  begin
    { last found is the first line of the comment }
    if r <> '' then
      r := r + #10;
    r := r + nameStr(PName(listGet(lines, lines.count - 1 - i)));
  end;
  listFree(lines);
  docAbove := r;
end;

{ --- The builder --- }

type
  TBuilder = record
    idx: PSymbolIndex;
    fileMap: TIntMap;  { by file id (pcdiag): the index's file number + 1 }
    symAt: TIntMap;    { (file, offset) -> symbol number + 1 }
    refAt: TIntMap;
    classDecl: TIntMap;  { by type id: its declaration (PDecl) }
    typeByName: TIntMap; { by name id: the type declared so far }
    unitByName: TIntMap; { by name id: the unit }
    inInterface: boolean;
    pending: TPtrList; { of PIdent: pointer targets declared further on }
  end;

var
  b: TBuilder;
  hookRef: TIndexRefHook;
  hookExpr: TIndexExprHook;
  hookRefOn, hookExprOn: boolean;
  givenDirs: TPtrList;
  haveDirs: boolean;

type
  PIntBox = ^TIntBox;
  TIntBox = record
    v: longint;
  end;

procedure putInt(var m: TIntMap; key: int64; v: longint);
var
  box: PIntBox;
begin
  box := PIntBox(arenaAlloc(sizeof(TIntBox)));
  box^.v := v;
  mapPut(m, key, box);
end;

function getInt(const m: TIntMap; key: int64): longint;
begin
  getInt := PIntBox(mapGet(m, key))^.v;
end;

function textOf(file_: longint): string;
begin
  textOf := PStrBox(listGet(b.idx^.texts, file_))^.s;
end;

function isPredeclared(d: PDecl): boolean;
begin
  isPredeclared := (d^.loc = noLoc) or (d^.kind = dkBuiltin);
end;

{ the file number and offset of l; false if it is in no file }
function locate(l: TLoc; var file_, off: longint): boolean;
var
  fid, k: longint;
  data: PCharArray;
  n, i: int64;
  box: PStrBox;
  s: string;
begin
  locate := false;
  if l = noLoc then
    exit;
  fid := smFileOf(l);
  if fid = 0 then
    exit;
  if not mapHas(b.fileMap, fid) then
  begin
    data := smFileData(fid);
    n := smFileLen(fid);
    setlength(s, n);
    for i := 0 to n - 1 do
      s[i + 1] := data^[i];
    box := PStrBox(arenaAlloc(sizeof(TStrBox)));
    box^.s := spliceWithout(absolutePath(smFileName(fid)), s); { the file as written }
    listAdd(b.idx^.texts, box);
    listAdd(b.idx^.files, intern(absolutePath(smFileName(fid))));
    putInt(b.fileMap, fid, b.idx^.files.count);
  end;
  k := getInt(b.fileMap, fid);
  file_ := k - 1;
  off := l - smFileStart(fid);
  if spliceHas(nameStr(PName(listGet(b.idx^.files, file_)))) then
    off := spliceToOriginal(nameStr(PName(listGet(b.idx^.files, file_))), off);
  locate := true;
end;

{ is name written at off of file_? (nodes the compiler made have a location
  but not the text) }
function spelled(file_, off: longint; n: PName): boolean;
var
  t: string;
  i: longint;
begin
  spelled := false;
  if (n = nil) or (n^.len = 0) then
    exit;
  t := textOf(file_);
  if off + n^.len > length(t) then
    exit;
  for i := 0 to n^.len - 1 do
    if lowerChar(t[off + i + 1]) <> lowerChar(n^.chars^[i]) then
      exit;
  spelled := true;
end;

function pairKey(file_, off: longint): int64;
begin
  pairKey := (int64(file_) shl 32) or int64(off);
end;

function typeNameStr(t: PType): string;
var
  buf: TBuf;
  i: int64;
  s: string;
begin
  if t = nil then
    exit('?');
  bufInit(buf);
  bufAddTypeName(buf, t);
  s := '';
  for i := 0 to buf.len - 1 do
    s := s + buf.data^[i];
  bufFree(buf);
  typeNameStr := s;
end;

function spellingOf(d: PDecl): string;
begin
  if d^.ident.spelling <> nil then
    spellingOf := nameStr(d^.ident.spelling)
  else if d^.ident.name <> nil then
    spellingOf := nameStr(d^.ident.name)
  else
    spellingOf := '';
end;

function kindOf(d: PDecl): TSymKind;
begin
  case d^.kind of
    dkProgram: kindOf := skProgram;
    dkUnit: kindOf := skUnit;
    dkVar:
      if d^.varKind = vkVariable then
        kindOf := skVar
      else
        kindOf := skParam;
    dkConst:
      { an enumeration's value has no initializer in the tree }
      if (d^.constInit = nil) and (d^.constType <> nil) then
        kindOf := skEnumMember
      else
        kindOf := skConst;
    dkType:
      begin
        kindOf := skType;
        if d^.typeSpec <> nil then
          case d^.typeSpec^.kind of
            tsClass: kindOf := skClass;
            tsRecord: kindOf := skRecord;
            tsInterface: kindOf := skInterface;
            tsEnum: kindOf := skEnum;
          else
            kindOf := skType;
          end;
      end;
    dkField: kindOf := skField;
    dkRoutine:
      if d^.methodKind = mtConstructor then
        kindOf := skConstructor
      else if d^.methodKind <> mtNone then
        kindOf := skMethod
      else
        kindOf := skRoutine;
    dkProperty: kindOf := skProperty;
    dkLabel: kindOf := skLabel;
  else
    kindOf := skVar;
  end;
end;

function detailOf(d: PDecl; file_, nameBegin: longint): string;
var
  t, name, kw, k: string;
  bb, kk, ks, i: longint;
begin
  t := textOf(file_);
  name := spellingOf(d);
  case d^.kind of
    dkProgram: detailOf := 'program ' + name;
    dkUnit: detailOf := 'unit ' + name;
    dkRoutine:
      begin
        { from the keyword before the (qualified) name }
        bb := nameBegin;
        while (bb > 0) and (isWordChar(t[bb]) or (t[bb] = '.')) do
          bb := bb - 1;
        kk := bb;
        while (kk > 0) and ((t[kk] = ' ') or (t[kk] = #9)) do
          kk := kk - 1;
        ks := kk;
        while (ks > 0) and isWordChar(t[ks]) do
          ks := ks - 1;
        kw := slice(t, ks, kk);
        detailOf := headerFrom(t, bb, true);
        for i := 0 to 5 do
        begin
          case i of
            0: k := 'procedure';
            1: k := 'function';
            2: k := 'constructor';
            3: k := 'destructor';
            4: k := 'operator';
          else
            k := 'iterator';
          end;
          if length(kw) = length(k) then
            if lowerStr(kw) = k then
            begin
              detailOf := collapse(kw) + ' ' + headerFrom(t, bb, true);
              break;
            end;
        end;
      end;
    dkVar:
      begin
        case d^.varKind of
          vkVariable: k := 'var';
          vkVarParam: k := 'var parameter';
          vkConstParam: k := 'const parameter';
        else
          k := 'parameter';
        end;
        detailOf := '(' + k + ') ' + name + ': ' + typeNameStr(d^.varType);
      end;
    dkField: detailOf := '(field) ' + name + ': ' + typeNameStr(d^.fieldType);
    dkProperty: detailOf := '(property) ' + name + ': ' + typeNameStr(d^.propType);
    dkConst:
      if (d^.constInit = nil) and (d^.constType <> nil) then
        detailOf := '(enum member) ' + name + ': ' + typeNameStr(d^.constType)
      else
        detailOf := 'const ' + headerFrom(t, nameBegin, true);
    dkType: detailOf := 'type ' + headerFrom(t, nameBegin, true);
    dkLabel: detailOf := 'label ' + name;
  else
    detailOf := name;
  end;
end;

function newSymbol(const name: string; kind: TSymKind; file_, nb, ne: longint): longint;
var
  s: PSymbol;
begin
  s := PSymbol(arenaAlloc(sizeof(TSymbol)));
  s^.name := name;
  s^.kind := kind;
  s^.file_ := file_;
  s^.nameBegin := nb;
  s^.nameEnd := ne;
  s^.begin_ := nb;
  s^.end_ := ne;
  s^.parent := -1;
  s^.overrides := -1;
  listAdd(b.idx^.symbols, s);
  putInt(b.symAt, pairKey(file_, nb), b.idx^.symbols.count);
  newSymbol := b.idx^.symbols.count - 1;
end;

function sym(i: longint): PSymbol;
begin
  sym := PSymbol(listGet(b.idx^.symbols, i));
end;

{ the symbol for d, made if it is new; -1 for what has no place in a file
  (predeclared names, nodes the compiler made) }
function symbolFor(d: PDecl): longint;
var
  file_, off, n: longint;
  nameLoc: TLoc;
  sp: PName;
  s: PSymbol;
  t: string;
begin
  symbolFor := -1;
  if (d = nil) or isPredeclared(d) or (d^.ident.name = nil) then
    exit;
  sp := d^.ident.spelling;
  if sp = nil then
    sp := d^.ident.name;
  { the name's own location; the declaration's may be its keyword's }
  nameLoc := d^.ident.loc;
  if nameLoc = noLoc then
    nameLoc := d^.loc;
  if not locate(nameLoc, file_, off) or not spelled(file_, off, sp) then
    exit;
  if mapHas(b.symAt, pairKey(file_, off)) then
  begin
    symbolFor := getInt(b.symAt, pairKey(file_, off)) - 1;
    exit;
  end;
  n := newSymbol(nameStr(sp), kindOf(d), file_, off, off + sp^.len);
  s := sym(n);
  t := textOf(file_);
  s^.detail := detailOf(d, file_, off);
  if s^.kind <> skParam then { (a parameter is on its routine's line) }
    s^.doc := docAbove(t, off);
  symbolFor := n;
end;

procedure extendTo(i: longint; off: longint);
begin
  if (i >= 0) and (off > sym(i)^.end_) then
    sym(i)^.end_ := off;
end;

procedure extendLoc(i: longint; l: TLoc);
var
  file_, off: longint;
begin
  if (i < 0) or (l = noLoc) then
    exit;
  if not locate(l, file_, off) then
    exit;
  if (file_ = sym(i)^.file_) and (off > sym(i)^.end_) then
    sym(i)^.end_ := off;
end;

{ a declaration in the outline, under parent }
function define(d: PDecl; parent: longint): longint;
var
  i: longint;
begin
  i := symbolFor(d);
  define := i;
  if i < 0 then
    exit;
  if not sym(i)^.inOutline then
  begin
    sym(i)^.inOutline := true;
    sym(i)^.parent := parent;
  end;
end;

{ a declaration the tree keeps only as a name (an enumeration's value) }
procedure defineName(const id: TIdent; kind: TSymKind; const detail: string; parent: longint);
var
  file_, off, n: longint;
  s: PSymbol;
  sp: PName;
begin
  sp := id.spelling;
  if sp = nil then
    sp := id.name;
  if not locate(id.loc, file_, off) or not spelled(file_, off, sp) then
    exit;
  if mapHas(b.symAt, pairKey(file_, off)) then
    n := getInt(b.symAt, pairKey(file_, off)) - 1
  else
    n := newSymbol(nameStr(sp), skVar, file_, off, off + sp^.len);
  s := sym(n);
  s^.kind := kind;
  s^.detail := detail;
  if not s^.inOutline then
  begin
    s^.inOutline := true;
    s^.parent := parent;
  end;
end;

{ A hint at loc plus add bytes. }
procedure addHint(loc: TLoc; add: longint; const label_: string; padLeft, isType: boolean);
var
  file_, off: longint;
  h: PHint;
begin
  if not locate(loc, file_, off) then
    exit;
  h := PHint(arenaAlloc(sizeof(THint)));
  h^.file_ := file_;
  h^.offset := off + add;
  h^.label_ := label_;
  h^.padLeft := padLeft;
  h^.isType := isType;
  listAdd(b.idx^.hints, h);
end;

{ `: T` after a name written without a type }
procedure typeHint(v: PDecl);
var
  n: string;
  sp: PName;
begin
  if (v = nil) or (v^.varSpec <> nil) or (v^.varType = nil) or not identValid(v^.ident) then
    exit;
  n := typeNameStr(v^.varType);
  if (n = '') or (n = '?') then
    exit;
  sp := v^.ident.spelling;
  if sp = nil then
    sp := v^.ident.name;
  addHint(v^.ident.loc, sp^.len, ': ' + n, false, true);
end;

procedure refWith(const id: TIdent; d: PDecl; w: PWithContext);
var
  s, file_, off, wf, wo, len, dot, us: longint;
  sp, up, mem: PName;
  r: PReference;
  spell: string;
begin
  if not identValid(id) then
    exit;
  if hookRefOn then
    hookRef(id, d);
  if d = nil then
    exit;
  s := symbolFor(d);
  if s < 0 then
    exit;
  sp := id.spelling;
  if sp = nil then
    sp := id.name;
  if not locate(id.loc, file_, off) or not spelled(file_, off, sp) then
    exit;
  len := sp^.len;
  { unit.name: the unit's name, a use of the unit; then the name }
  if nameSplitQualified(id.name, up, mem) then
  begin
    spell := nameStr(sp);
    dot := length(spell);
    while (dot > 0) and (spell[dot] <> '.') do
      dot := dot - 1;
    if dot = 0 then
      exit;
    if mapHas(b.unitByName, up^.id) then
    begin
      us := symbolFor(PDecl(mapGet(b.unitByName, up^.id)));
      if (us >= 0) and not mapHas(b.refAt, pairKey(file_, off)) then
      begin
        putInt(b.refAt, pairKey(file_, off), 1);
        r := PReference(arenaAlloc(sizeof(TReference)));
        r^.file_ := file_;
        r^.begin_ := off;
        r^.end_ := off + dot - 1;
        r^.sym := us;
        r^.with_ := -1;
        listAdd(b.idx^.refs, r);
      end;
    end;
    off := off + dot;
    len := length(spell) - dot;
  end;
  if mapHas(b.refAt, pairKey(file_, off)) then
    exit;
  putInt(b.refAt, pairKey(file_, off), 1);
  r := PReference(arenaAlloc(sizeof(TReference)));
  r^.file_ := file_;
  r^.begin_ := off;
  r^.end_ := off + len;
  r^.sym := s;
  r^.with_ := -1;
  if (w <> nil) and not w^.isSelf and (w^.rec <> nil) then
    if locate(nodeRange(w^.rec).b, wf, wo) and (wf = file_) then
      r^.with_ := wo;
  listAdd(b.idx^.refs, r);
end;

procedure ref(const id: TIdent; d: PDecl);
begin
  refWith(id, d, nil);
end;

function declOfType(t: PType): PDecl;
begin
  declOfType := nil;
  if (t <> nil) and mapHas(b.classDecl, t^.id) then
    declOfType := PDecl(mapGet(b.classDecl, t^.id));
end;

function declByTypeName(n: PName): PDecl;
begin
  declByTypeName := nil;
  if (n <> nil) and mapHas(b.typeByName, n^.id) then
    declByTypeName := PDecl(mapGet(b.typeByName, n^.id));
end;

{ the declaration a type's name written in a type specification names }
function declOfNamed(const id: TIdent; t: PType): PDecl;
var
  d: PDecl;
begin
  d := declOfType(t);
  if (d <> nil) and (d^.ident.name = id.name) then
    exit(d);
  declOfNamed := declByTypeName(id.name);
end;

{ --- Tree walk --- }

procedure typeSpec(ts: PTypeSpec; parent: longint); forward;
procedure expr(e: PNode); forward;
procedure stmt(s: PNode); forward;
procedure decl(d: PDecl; parent: longint); forward;
procedure block(blk: PBlock; parent: longint); forward;

procedure staticAssert(a: PStaticAssert);
begin
  expr(a^.cond);
  expr(a^.msg);
end;

procedure staticAsserts(const l: TPtrList);
var
  i: longint;
begin
  for i := 0 to l.count - 1 do
    staticAssert(PStaticAssert(listGet(l, i)));
end;

procedure stmts(const l: TPtrList);
var
  i: longint;
begin
  for i := 0 to l.count - 1 do
    stmt(PNode(listGet(l, i)));
end;

procedure exprs(const l: TPtrList);
var
  i: longint;
begin
  for i := 0 to l.count - 1 do
    expr(PNode(listGet(l, i)));
end;

procedure typeSpecs(const l: TPtrList);
var
  i: longint;
begin
  for i := 0 to l.count - 1 do
    typeSpec(PTypeSpec(listGet(l, i)), -1);
end;

procedure fields(fl: PFieldList; parent: longint);
var
  i, j, k: longint;
  vp: PVariantPart;
  v: PVariant;
  cl: PCaseLabel;
begin
  if fl = nil then
    exit;
  for i := 0 to fl^.fixed.count - 1 do
    decl(PDecl(listGet(fl^.fixed, i)), parent);
  vp := fl^.variant;
  if vp <> nil then
  begin
    if vp^.tag <> nil then
      decl(vp^.tag, parent);
    typeSpec(vp^.tagSpec, -1);
    for j := 0 to vp^.variants.count - 1 do
    begin
      v := PVariant(listGet(vp^.variants, j));
      for k := 0 to v^.labels.count - 1 do
      begin
        cl := PCaseLabel(listGet(v^.labels, k));
        expr(cl^.lo);
        expr(cl^.hi);
      end;
      fields(v^.fields, parent);
    end;
  end;
end;

procedure members(const l: TPtrList; parent: longint);
var
  i: longint;
begin
  for i := 0 to l.count - 1 do
    decl(PDecl(listGet(l, i)), parent);
end;

procedure typeSpec(ts: PTypeSpec; parent: longint);
var
  i: longint;
  p: PDecl;
begin
  if ts = nil then
    exit;
  case ts^.kind of
    tsNamed:
      if ts^.tquals.count = 0 then
        ref(ts^.tname, declOfNamed(ts^.tname, ts^.resolved))
      else { TOuter.TInner }
        for i := 0 to ts^.tqualDecls.count - 1 do
          if i < ts^.tquals.count then
            ref(PIdent(listGet(ts^.tquals, i))^, PDecl(listGet(ts^.tqualDecls, i)))
          else
            ref(ts^.tname, PDecl(listGet(ts^.tqualDecls, i)));
    tsPointer:
      begin
        p := declOfNamed(ts^.tname, nil);
        if p <> nil then
          ref(ts^.tname, p)
        else
          { a forward pointer (^TNode before TNode): once the module is read }
          listAdd(b.pending, @ts^.tname);
      end;
    tsTuple: typeSpecs(ts^.tupSpecs);
    tsEnum:
      for i := 0 to ts^.enumNumbers.count - 1 do
        if listGet(ts^.enumNumbers, i) <> nil then
          expr(PNode(listGet(ts^.enumNumbers, i)));
    tsSubrange:
      begin
        expr(ts^.lo);
        expr(ts^.hi);
      end;
    tsArray:
      begin
        typeSpecs(ts^.indexes);
        typeSpec(ts^.element, -1);
      end;
    tsRecord:
      begin
        fields(ts^.fields, parent);
        members(ts^.recMembers, parent);
        staticAsserts(ts^.recAsserts);
      end;
    tsRoutine:
      begin
        for i := 0 to ts^.rtParams.count - 1 do
        begin
          { (named in the type: a declaration, not in the outline) }
          p := PDecl(listGet(ts^.rtParams, i));
          symbolFor(p);
          typeSpec(p^.varSpec, -1);
        end;
        typeSpec(ts^.rtResult, -1);
      end;
    tsString: expr(ts^.maxLen);
    tsDynArray: typeSpec(ts^.dynSpec, -1);
    tsSpecialize:
      begin
        { (Sema does not keep what the generic's name is: the type of that name) }
        ref(ts^.spName, declByTypeName(ts^.spName.name));
        typeSpecs(ts^.spArgs);
      end;
    tsAsync: typeSpec(ts^.asyncInner, -1);
    tsOpenArray: typeSpec(ts^.openSpec, -1);
    tsFile, tsSet: typeSpec(ts^.elemSpec, -1);
    tsVector:
      begin
        typeSpec(ts^.vecSpec, -1);
        expr(ts^.vecCount);
      end;
    tsClass:
      begin
        typeSpec(ts^.classParentSpec, -1);
        typeSpecs(ts^.classIntfSpecs);
        members(ts^.memberList, parent);
        staticAsserts(ts^.classAsserts);
      end;
    tsHelper:
      begin
        typeSpec(ts^.helperFor, -1);
        members(ts^.helperMembers, parent);
      end;
    tsInterface:
      begin
        typeSpec(ts^.intfParentSpec, -1);
        members(ts^.intfMemberList, parent);
      end;
  else
    ;
  end;
end;

procedure routineDecl(r: PDecl; parent: longint);
var
  decl0, impl: PDecl;
  implements: boolean;
  s, i, endPos, depth: longint;
  t: string;
  ownBody: boolean;
  saved: boolean;
  c: PType;
  slot: longint;
  vt: PDecl;
  cd: PDecl;
begin
  { an implementation of a declared routine or method is that declaration's
    body, not a symbol of its own }
  decl0 := r^.canonical;
  implements := (decl0 <> nil) and (decl0 <> r);
  s := -1;
  if implements then
  begin
    i := 0;
    while (i < r^.params.count) and (i < decl0^.params.count) do
    begin
      ref(PDecl(listGet(r^.params, i))^.ident, PDecl(listGet(decl0^.params, i)));
      i := i + 1;
    end;
    ref(r^.ident, decl0);
    if identValid(r^.methodClassName) then
    begin
      cd := declOfType(r^.ownerClass);
      if cd = nil then
        cd := declByTypeName(r^.methodClassName.name);
      ref(r^.methodClassName, cd);
    end;
  end
  else
    s := define(r, parent);
  if s >= 0 then
  begin
    { the heading: to its ';' }
    endPos := sym(s)^.nameBegin;
    t := textOf(sym(s)^.file_);
    depth := 0;
    i := endPos;
    while (i < length(t)) and (i - endPos < 400) do
    begin
      if t[i + 1] = '(' then
        depth := depth + 1
      else if t[i + 1] = ')' then
        depth := depth - 1
      else if (t[i + 1] = ';') and (depth <= 0) then
      begin
        endPos := i + 1;
        break;
      end;
      i := i + 1;
    end;
    extendTo(s, endPos);
  end;
  for i := 0 to r^.params.count - 1 do
  begin
    if not implements then
      define(PDecl(listGet(r^.params, i)), s);
    typeSpec(PDecl(listGet(r^.params, i))^.varSpec, -1);
    expr(PDecl(listGet(r^.params, i))^.paramDefault);
  end;
  typeSpec(r^.resultSpec, -1);
  { (a heading in a unit's interface, or a method in its class, has the body
    of its implementation, far from it: the range stays the heading's) }
  ownBody := implements or (not b.inInterface and (r^.methodKind = mtNone) and not r^.isForward);
  if r^.body <> nil then
  begin
    saved := b.inInterface;
    b.inInterface := false;
    if implements then
      block(r^.body, -1)
    else
      block(r^.body, s);
    b.inInterface := saved;
    if (r^.body^.body <> nil) and not implements and ownBody then
      extendLoc(s, r^.body^.body^.e);
  end;
  { an override: the method of the parent class in the same virtual slot }
  if (s >= 0) and r^.isOverride and (r^.vmtIndex >= 0) and (r^.ownerClass <> nil) then
  begin
    c := r^.ownerClass;
    if (c^.kind = tyClass) and (c^.classParent <> nil) then
    begin
      slot := r^.vmtIndex;
      if slot < c^.classParent^.classVTable.count then
      begin
        vt := PDecl(listGet(c^.classParent^.classVTable, slot));
        if vt <> r then
          sym(s)^.overrides := symbolFor(vt);
      end;
    end;
  end;
  if (s >= 0) and (parent >= 0) then
    extendTo(parent, sym(s)^.end_);
  impl := r^.implDecl;
  if (impl <> nil) and (impl <> r) then
  begin
    { a method declared in a class, implemented below }
    ref(impl^.ident, r);
    for i := 0 to impl^.params.count - 1 do
      if i < r^.params.count then
        ref(PDecl(listGet(impl^.params, i))^.ident, PDecl(listGet(r^.params, i)));
    if identValid(impl^.methodClassName) then
    begin
      cd := declOfType(r^.ownerClass);
      if cd = nil then
        cd := declByTypeName(impl^.methodClassName.name);
      ref(impl^.methodClassName, cd);
    end;
  end;
end;

procedure decl(d: PDecl; parent: longint);
var
  s, i: longint;
  es: PTypeSpec;
  id: PIdent;
  cd: PDecl;
begin
  if d = nil then
    exit;
  case d^.kind of
    dkVar:
      begin
        define(d, parent);
        typeSpec(d^.varSpec, -1);
        expr(d^.init);
        expr(d^.paramDefault);
        expr(d^.absTarget);
      end;
    dkConst:
      begin
        define(d, parent);
        expr(d^.constInit);
      end;
    dkType:
      begin
        s := define(d, parent);
        if d^.declType <> nil then
          mapPut(b.classDecl, d^.declType^.id, d);
        if (s >= 0) and (d^.ident.name <> nil) then
          if not mapHas(b.typeByName, d^.ident.name^.id) then
            mapPut(b.typeByName, d^.ident.name^.id, d);
        es := d^.typeSpec;
        if (es <> nil) and (es^.kind = tsEnum) then
          for i := 0 to es^.enumNames.count - 1 do
          begin
            id := PIdent(listGet(es^.enumNames, i));
            defineName(id^, skEnumMember,
                       '(enum member) ' + nameStr(id^.spelling) + ': ' + spellingOf(d), s);
          end;
        typeSpec(es, s);
        if (es <> nil) and (es^.kind = tsClass) and identValid(es^.parentName) and
           (d^.declType <> nil) and (d^.declType^.kind = tyClass) then
        begin
          cd := declOfType(d^.declType^.classParent);
          ref(es^.parentName, cd);
        end;
        if es <> nil then
          extendLoc(s, es^.e);
        if (s >= 0) and (parent >= 0) then
          extendTo(parent, sym(s)^.end_);
      end;
    dkField:
      begin
        define(d, parent);
        typeSpec(d^.fieldSpec, -1);
      end;
    dkProperty:
      begin
        define(d, parent);
        typeSpec(d^.propSpec, -1);
        ref(d^.readName, d^.readDecl);
        ref(d^.writeName, d^.writeDecl);
        for i := 0 to d^.propParams.count - 1 do
          typeSpec(PDecl(listGet(d^.propParams, i))^.varSpec, -1);
        expr(d^.propIndex);
        expr(d^.propDefaultValue);
      end;
    dkRoutine: routineDecl(d, parent);
    dkLabel: define(d, parent);
  else
    ;
  end;
end;

procedure block(blk: PBlock; parent: longint);
var
  i: longint;
begin
  if blk = nil then
    exit;
  for i := 0 to blk^.decls.count - 1 do
    decl(PDecl(listGet(blk^.decls, i)), parent);
  staticAsserts(blk^.asserts);
  if blk^.body <> nil then
    stmt(blk^.body);
end;

procedure args(const l: TPtrList; callee: PDecl);
var
  i, k: longint;
  a: PNode;
  p: PDecl;
begin
  for i := 0 to l.count - 1 do
  begin
    a := PNode(listGet(l, i));
    if (a <> nil) and (a^.kind = nkNamedArg) and (callee <> nil) and
       (callee^.kind = dkRoutine) then
      for k := 0 to callee^.params.count - 1 do
      begin
        p := PDecl(listGet(callee^.params, k));
        if p^.ident.name = a^.naName.name then
        begin
          ref(a^.naName, p);
          break;
        end;
      end;
    expr(a);
  end;
end;

procedure stmt(s: PNode);
var
  i, j: longint;
  arm: PCaseArm;
  cl: PCaseLabel;
  h: PExceptHandler;
  wc: PWithContext;
  cd: PDecl;
begin
  if s = nil then
    exit;
  case s^.kind of
    nkEmpty:
      if s^.assertion <> nil then
        staticAssert(s^.assertion);
    nkCompound: stmts(s^.stmts);
    nkProcCall:
      if s^.asmBlock <> nil then { the names in it, not a call of "asm" }
        for i := 0 to s^.asmBlock^.refs.count - 1 do
          expr(PNode(listGet(s^.asmBlock^.refs, i)))
      else
      begin
        refWith(s^.callee, s^.callDecl, s^.callWith);
        expr(s^.callValue);
        typeSpecs(s^.typeArgs);
        args(s^.args, s^.callDecl);
      end;
    nkAssign:
      begin
        expr(s^.target);
        expr(s^.value);
      end;
    nkIf, nkWhile:
      begin
        expr(s^.cond);
        stmt(s^.thenStmt);
        stmt(s^.elseStmt);
      end;
    nkRepeat:
      begin
        stmts(s^.stmts);
        expr(s^.untilCond);
      end;
    nkFor:
      begin
        if s^.forInline <> nil then
        begin
          define(s^.forInline, -1);
          typeSpec(s^.forInline^.varSpec, -1);
        end;
        expr(s^.forVar);
        expr(s^.forInit);
        expr(s^.forFinal);
        stmt(s^.forBody);
      end;
    nkForIn:
      begin
        if s^.inInline <> nil then
        begin
          define(s^.inInline, -1);
          typeSpec(s^.inInline^.varSpec, -1);
        end;
        expr(s^.inVar);
        expr(s^.inColl);
        stmt(s^.inBody);
      end;
    nkCase:
      begin
        expr(s^.selector);
        for i := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, i));
          for j := 0 to arm^.labels.count - 1 do
          begin
            cl := PCaseLabel(listGet(arm^.labels, j));
            expr(cl^.lo);
            expr(cl^.hi);
          end;
          expr(arm^.guard);
          stmt(arm^.body);
        end;
        stmts(s^.elseBody);
      end;
    nkWith:
      begin
        for i := 0 to s^.withRecords.count - 1 do
        begin
          wc := PWithContext(listGet(s^.withRecords, i));
          expr(wc^.rec);
        end;
        stmt(s^.withBody);
      end;
    nkIndirectCallStmt: expr(s^.calleeExpr);
    nkLabeled:
      begin
        ref(s^.lbl, s^.lblDecl);
        stmt(s^.lblBody);
      end;
    nkGoto: ref(s^.lbl, s^.lblDecl);
    nkTry:
      begin
        stmts(s^.tryBody);
        for i := 0 to s^.handlers.count - 1 do
        begin
          h := PExceptHandler(listGet(s^.handlers, i));
          if h^.hVar <> nil then
            define(h^.hVar, -1);
          if h^.hClass <> nil then
          begin
            cd := declOfType(h^.hClass);
            ref(h^.hClassName, cd);
          end;
          stmt(h^.hBody);
        end;
        stmts(s^.partBody);
      end;
    nkRaise:
      begin
        expr(s^.raiseObj);
        expr(s^.raiseAddr);
        expr(s^.raiseFrame);
      end;
    nkVarDecl:
      begin
        for i := 0 to s^.vdVars.count - 1 do
        begin
          define(PDecl(listGet(s^.vdVars, i)), -1);
          typeSpec(PDecl(listGet(s^.vdVars, i))^.varSpec, -1);
          typeHint(PDecl(listGet(s^.vdVars, i)));
        end;
        expr(s^.vdInit);
      end;
    nkExprStmt: expr(s^.exprStmtExpr);
    nkScope:
      begin
        expr(s^.scopeToken);
        stmts(s^.scopeBody);
      end;
    nkYield: expr(s^.yieldValue);
    nkDetached:
      begin
        expr(s^.detHandler);
        expr(s^.detCall);
      end;
    nkDestructure:
      begin
        exprs(s^.dsTargets);
        for i := 0 to s^.dsVars.count - 1 do
        begin
          define(PDecl(listGet(s^.dsVars, i)), -1);
          typeSpec(PDecl(listGet(s^.dsVars, i))^.varSpec, -1);
        end;
        expr(s^.dsValue);
      end;
  else
    ;
  end;
end;

procedure expr(e: PNode);
var
  i, j: longint;
  el: PSetElement;
  ag: PAggElement;
  rt: PType;
  caseArm: PCaseArm;
  caseLabel: PCaseLabel;
begin
  if e = nil then
    exit;
  if hookExprOn then
    hookExpr(e);
  if (e^.convOp <> nil) and (e^.typ <> nil) and (e^.e <> noLoc) then
    addHint(e^.e, 0, #$E2#$86#$92' ' + typeNameStr(e^.typ), true, false);
  case e^.kind of
    nkNameRef: refWith(e^.ref, e^.refDecl, e^.refWith);
    nkAddrOf:
      begin
        if e^.addrLambda <> nil then
          for i := 0 to e^.addrLambda^.params.count - 1 do
            typeHint(PDecl(listGet(e^.addrLambda^.params, i)));
        expr(e^.inner);
      end;
    nkParen, nkDeref, nkMove: expr(e^.inner);
    nkUnary: expr(e^.operand);
    nkBinary:
      begin
        expr(e^.lhs);
        expr(e^.rhs);
      end;
    nkCall:
      begin
        refWith(e^.callee, e^.callDecl, e^.callWith);
        expr(e^.callValue);
        typeSpecs(e^.typeArgs);
        args(e^.args, e^.callDecl);
      end;
    nkTemplate: exprs(e^.tmplParts);
    nkNamedArg: expr(e^.naValue);
    nkFormatted:
      begin
        expr(e^.fmtValue);
        expr(e^.fmtWidth);
        expr(e^.fmtPrecision);
      end;
    nkIndex:
      begin
        expr(e^.base);
        expr(e^.index);
      end;
    nkSlice:
      begin
        expr(e^.sliceBase);
        expr(e^.sliceLo);
        expr(e^.sliceHi);
      end;
    nkField:
      begin
        expr(e^.base);
        ref(e^.fieldName, e^.fieldDecl);
        typeSpecs(e^.fieldTypeArgs);
      end;
    nkSetCtor:
      for i := 0 to e^.setElems.count - 1 do
      begin
        el := PSetElement(listGet(e^.setElems, i));
        expr(el^.lo);
        expr(el^.hi);
      end;
    nkTuple: exprs(e^.tupElems);
    nkAwait: expr(e^.awaitOperand);
    nkPropagate: expr(e^.propOperand);
    nkSpawn: expr(e^.spawnCall);
    nkCondExpr:
      begin
        expr(e^.ceCond);
        expr(e^.ceThen);
        expr(e^.ceElse);
      end;
    nkCaseExpr:
      begin
        expr(e^.cxSelector);
        for i := 0 to e^.cxArms.count - 1 do
        begin
          caseArm := PCaseArm(listGet(e^.cxArms, i));
          for j := 0 to caseArm^.labels.count - 1 do
          begin
            caseLabel := PCaseLabel(listGet(caseArm^.labels, j));
            expr(caseLabel^.lo);
            expr(caseLabel^.hi);
          end;
          expr(caseArm^.guard);
          expr(caseArm^.value);
        end;
        expr(e^.cxElse);
      end;
    nkSafeNav:
      begin
        expr(e^.navBase);
        expr(e^.navAccess);
      end;
    nkCoalesce:
      begin
        expr(e^.coLeft);
        expr(e^.coRight);
      end;
    nkAggregate:
      begin
        rt := e^.typ;
        for i := 0 to e^.aggElems.count - 1 do
        begin
          ag := PAggElement(listGet(e^.aggElems, i));
          if (rt <> nil) and (rt^.kind = tyRecord) then
            ref(ag^.field, findField(rt, ag^.field.name));
          expr(ag^.value);
        end;
      end;
    nkWithCopy:
      begin
        expr(e^.withBase);
        for i := 0 to e^.withElems.count - 1 do
        begin
          ag := PAggElement(listGet(e^.withElems, i));
          if i < e^.withFields.count then
            ref(ag^.field, PDecl(listGet(e^.withFields, i)));
          expr(ag^.value);
        end;
      end;
    nkInherited: ref(e^.inhName, e^.inhMethod);
    nkIndirectCall:
      begin
        expr(e^.calleeExpr);
        exprs(e^.args);
      end;
  else
    ;
  end;
end;

procedure usesList(const l: TPtrList);
var
  i: longint;
  id: PIdent;
begin
  for i := 0 to l.count - 1 do
  begin
    id := PIdent(listGet(l, i));
    if (id^.name <> nil) and mapHas(b.unitByName, id^.name^.id) then
      ref(id^, PDecl(mapGet(b.unitByName, id^.name^.id)));
  end;
end;

procedure resolvePending;
var
  i: longint;
  id: PIdent;
begin
  for i := 0 to b.pending.count - 1 do
  begin
    id := PIdent(listGet(b.pending, i));
    ref(id^, declByTypeName(id^.name));
  end;
  listClear(b.pending);
end;

procedure rootDecl(r: PDecl);
var
  s: longint;
begin
  s := define(r, -1);
  if r^.kind = dkProgram then
  begin
    usesList(r^.progUses);
    block(r^.progBlock, s);
    if (r^.progBlock <> nil) and (r^.progBlock^.body <> nil) then
      extendLoc(s, r^.progBlock^.body^.e);
  end
  else if r^.kind = dkUnit then
  begin
    usesList(r^.ifaceUses);
    usesList(r^.implUses);
    b.inInterface := true;
    block(r^.iface, s);
    b.inInterface := false;
    block(r^.impl, s);
    if (r^.iface <> nil) and (r^.iface^.body <> nil) then
      extendLoc(s, r^.iface^.body^.e);
    if (r^.impl <> nil) and (r^.impl^.body <> nil) then
      extendLoc(s, r^.impl^.body^.e);
  end;
  resolvePending;
end;

{ sorts the references by (file, begin), keeping the order of equal ones }
procedure sortRefs(var l: TPtrList);
var
  i, j: longint;
  r: PReference;
begin
  for i := 1 to l.count - 1 do
  begin
    r := PReference(listGet(l, i));
    j := i - 1;
    while (j >= 0) and ((PReference(listGet(l, j))^.file_ > r^.file_) or
          ((PReference(listGet(l, j))^.file_ = r^.file_) and
           (PReference(listGet(l, j))^.begin_ > r^.begin_))) do
    begin
      listSet(l, j + 1, listGet(l, j));
      j := j - 1;
    end;
    listSet(l, j + 1, r);
  end;
end;

{ sorts the hints by (file, offset), and drops a repeated one }
procedure sortHints(var l: TPtrList);
var
  i, j, n: longint;
  h, p: PHint;
begin
  for i := 1 to l.count - 1 do
  begin
    h := PHint(listGet(l, i));
    j := i - 1;
    while (j >= 0) and ((PHint(listGet(l, j))^.file_ > h^.file_) or
          ((PHint(listGet(l, j))^.file_ = h^.file_) and (PHint(listGet(l, j))^.offset > h^.offset))) do
    begin
      listSet(l, j + 1, listGet(l, j));
      j := j - 1;
    end;
    listSet(l, j + 1, h);
  end;
  n := 0;
  p := nil;
  for i := 0 to l.count - 1 do
  begin
    h := PHint(listGet(l, i));
    if (p <> nil) and (p^.file_ = h^.file_) and (p^.offset = h^.offset) and (p^.label_ = h^.label_) then
      continue;
    listSet(l, n, h);
    n := n + 1;
    p := h;
  end;
  l.count := n;
end;

procedure indexSetDirs(const dirs: TPtrList);
begin
  givenDirs := dirs;
  haveDirs := true;
end;

function indexLibraryDir(idx: PSymbolIndex): string;
begin
  indexLibraryDir := idx^.libraryDir;
end;

function indexNumSearchDirs(idx: PSymbolIndex): longint;
begin
  indexNumSearchDirs := idx^.searchDirs.count;
end;

function indexSearchDir(idx: PSymbolIndex; i: longint): string;
begin
  indexSearchDir := nameStr(PName(listGet(idx^.searchDirs, i)));
end;

function buildIndex(root: PDecl; const units: TPtrList): PSymbolIndex;
var
  i: longint;
  u: PDecl;
begin
  b.idx := PSymbolIndex(arenaAlloc(sizeof(TSymbolIndex)));
  listInit(b.idx^.searchDirs);
  b.idx^.libraryDir := '';
  if haveDirs and (givenDirs.count > 0) then
  begin
    b.idx^.libraryDir := absolutePath(nameStr(PName(listGet(givenDirs, givenDirs.count - 1))));
    for i := 0 to givenDirs.count - 2 do
      listAdd(b.idx^.searchDirs, intern(absolutePath(nameStr(PName(listGet(givenDirs, i))))));
  end;
  listInit(b.idx^.files);
  listInit(b.idx^.texts);
  listInit(b.idx^.symbols);
  listInit(b.idx^.refs);
  listInit(b.idx^.hints);
  mapInit(b.fileMap);
  mapInit(b.symAt);
  mapInit(b.refAt);
  mapInit(b.classDecl);
  mapInit(b.typeByName);
  mapInit(b.unitByName);
  b.inInterface := false;
  listInit(b.pending);
  for i := 0 to units.count - 1 do
  begin
    u := PDecl(listGet(units, i));
    mapPut(b.unitByName, u^.ident.name^.id, u);
  end;
  if (root^.kind = dkUnit) and (root^.ident.name <> nil) then
    mapPut(b.unitByName, root^.ident.name^.id, root);
  for i := 0 to units.count - 1 do
    rootDecl(PDecl(listGet(units, i)));
  rootDecl(root);
  sortRefs(b.idx^.refs);
  sortHints(b.idx^.hints);
  buildIndex := b.idx;
end;

procedure indexWalk(root: PDecl; const units: TPtrList; onRef: TIndexRefHook;
                    onExpr: TIndexExprHook; useRef, useExpr: boolean);
begin
  hookRef := onRef;
  hookExpr := onExpr;
  hookRefOn := useRef;
  hookExprOn := useExpr;
  buildIndex(root, units);
  hookRefOn := false;
  hookExprOn := false;
end;

function indexKindOf(d: PDecl): TSymKind;
begin
  indexKindOf := kindOf(d);
end;

function indexTypeName(t: PType): string;
begin
  indexTypeName := typeNameStr(t);
end;

{ --- Queries --- }

function indexNumHints(idx: PSymbolIndex): longint;
begin
  indexNumHints := idx^.hints.count;
end;

function indexHint(idx: PSymbolIndex; i: longint): PHint;
begin
  indexHint := PHint(listGet(idx^.hints, i));
end;

function indexText(idx: PSymbolIndex; file_: longint): string;
begin
  indexText := PStrBox(listGet(idx^.texts, file_))^.s;
end;

function indexFileName(idx: PSymbolIndex; file_: longint): string;
begin
  indexFileName := nameStr(PName(listGet(idx^.files, file_)));
end;

function indexFileOf(idx: PSymbolIndex; const path: string): longint;
var
  i: longint;
begin
  for i := 0 to idx^.files.count - 1 do
    if nameStr(PName(listGet(idx^.files, i))) = path then
      exit(i);
  indexFileOf := -1;
end;

function indexSymbol(idx: PSymbolIndex; i: longint): PSymbol;
begin
  indexSymbol := PSymbol(listGet(idx^.symbols, i));
end;

function indexNumSymbols(idx: PSymbolIndex): longint;
begin
  indexNumSymbols := idx^.symbols.count;
end;

function indexNumRefs(idx: PSymbolIndex): longint;
begin
  indexNumRefs := idx^.refs.count;
end;

function indexRef(idx: PSymbolIndex; i: longint): PReference;
begin
  indexRef := PReference(listGet(idx^.refs, i));
end;

function indexReferenceAt(idx: PSymbolIndex; file_, offset: longint): PReference;
var
  lo, hi, mid: longint;
  r: PReference;
begin
  indexReferenceAt := nil;
  { the last reference that begins at or before offset }
  lo := 0;
  hi := idx^.refs.count;
  while lo < hi do
  begin
    mid := (lo + hi) div 2;
    r := PReference(listGet(idx^.refs, mid));
    if (r^.file_ < file_) or ((r^.file_ = file_) and (r^.begin_ <= offset)) then
      lo := mid + 1
    else
      hi := mid;
  end;
  if lo = 0 then
    exit;
  r := PReference(listGet(idx^.refs, lo - 1));
  if (r^.file_ = file_) and (r^.begin_ <= offset) and (offset <= r^.end_) then
    indexReferenceAt := r;
end;

function indexDeclarationAt(idx: PSymbolIndex; file_, offset: longint): longint;
var
  i: longint;
  s: PSymbol;
begin
  for i := 0 to idx^.symbols.count - 1 do
  begin
    s := PSymbol(listGet(idx^.symbols, i));
    if (s^.file_ = file_) and (s^.nameBegin <= offset) and (offset <= s^.nameEnd) then
      exit(i);
  end;
  indexDeclarationAt := -1;
end;

{ --- The dump --- }

function whereStr(idx: PSymbolIndex; file_, off: longint): string;
var
  t, path: string;
  i, line, col, lineStart, sep: longint;
begin
  t := indexText(idx, file_);
  line := 1;
  lineStart := 0;
  for i := 0 to off - 1 do
    if (i < length(t)) and (t[i + 1] = #10) then
    begin
      line := line + 1;
      lineStart := i + 1;
    end;
  col := 1 + off - lineStart;
  path := indexFileName(idx, file_);
  sep := sysLastPathSep(path);
  path := copy(path, sep + 1, length(path));
  whereStr := path + ':' + intToStr(line) + ':' + intToStr(col);
end;

function dumpIndex(idx: PSymbolIndex): string;
var
  i, k: longint;
  s: PSymbol;
  r: PReference;
  out_, d: string;
begin
  out_ := '';
  for i := 0 to idx^.symbols.count - 1 do
  begin
    s := PSymbol(listGet(idx^.symbols, i));
    out_ := out_ + 'def ' + kindNames[ord(s^.kind)] + ' ' + s^.name + ' ' +
            whereStr(idx, s^.file_, s^.nameBegin);
    if (s^.parent >= 0) and s^.inOutline then
      out_ := out_ + ' in ' + PSymbol(listGet(idx^.symbols, s^.parent))^.name;
    out_ := out_ + ' | ' + s^.detail;
    if s^.doc <> '' then
    begin
      d := s^.doc;
      for k := 1 to length(d) do
        if d[k] = #10 then
          d[k] := '/';
      out_ := out_ + ' | ' + d;
    end;
    out_ := out_ + #10;
  end;
  for i := 0 to idx^.refs.count - 1 do
  begin
    r := PReference(listGet(idx^.refs, i));
    s := PSymbol(listGet(idx^.symbols, r^.sym));
    out_ := out_ + 'ref ' + whereStr(idx, r^.file_, r^.begin_) + ' ' +
            slice(indexText(idx, r^.file_), r^.begin_, r^.end_) + ' -> ' +
            whereStr(idx, s^.file_, s^.nameBegin) + #10;
  end;
  dumpIndex := out_;
end;

{ --- JSON --- }

function indexToJson(idx: PSymbolIndex): PJVal;
var
  o, a, e, r: PJVal;
  i: longint;
  s: PSymbol;
  rf: PReference;
begin
  o := jObj;
  a := jArr;
  for i := 0 to idx^.files.count - 1 do
    jAdd(a, jStr(indexFileName(idx, i)));
  jSet(o, 'files', a);
  a := jArr;
  for i := 0 to idx^.texts.count - 1 do
    jAdd(a, jStr(indexText(idx, i)));
  jSet(o, 'texts', a);
  a := jArr;
  for i := 0 to idx^.symbols.count - 1 do
  begin
    s := PSymbol(listGet(idx^.symbols, i));
    e := jObj;
    jSet(e, 'name', jStr(s^.name));
    jSet(e, 'kind', jInt(ord(s^.kind)));
    jSet(e, 'file', jInt(s^.file_));
    jSet(e, 'nb', jInt(s^.nameBegin));
    jSet(e, 'ne', jInt(s^.nameEnd));
    jSet(e, 'b', jInt(s^.begin_));
    jSet(e, 'e', jInt(s^.end_));
    jSet(e, 'detail', jStr(s^.detail));
    jSet(e, 'doc', jStr(s^.doc));
    jSet(e, 'parent', jInt(s^.parent));
    jSet(e, 'outline', jBool(s^.inOutline));
    jSet(e, 'overrides', jInt(s^.overrides));
    jAdd(a, e);
  end;
  jSet(o, 'symbols', a);
  a := jArr;
  for i := 0 to idx^.refs.count - 1 do
  begin
    rf := PReference(listGet(idx^.refs, i));
    r := jArr;
    jAdd(r, jInt(rf^.file_));
    jAdd(r, jInt(rf^.begin_));
    jAdd(r, jInt(rf^.end_));
    jAdd(r, jInt(rf^.sym));
    if rf^.with_ >= 0 then
      jAdd(r, jInt(rf^.with_));
    jAdd(a, r);
  end;
  jSet(o, 'refs', a);
  a := jArr;
  for i := 0 to idx^.hints.count - 1 do
  begin
    r := jArr;
    jAdd(r, jInt(PHint(listGet(idx^.hints, i))^.file_));
    jAdd(r, jInt(PHint(listGet(idx^.hints, i))^.offset));
    jAdd(r, jStr(PHint(listGet(idx^.hints, i))^.label_));
    jAdd(r, jBool(PHint(listGet(idx^.hints, i))^.padLeft));
    jAdd(r, jBool(PHint(listGet(idx^.hints, i))^.isType));
    jAdd(a, r);
  end;
  jSet(o, 'hints', a);
  jSet(o, 'library', jStr(idx^.libraryDir));
  a := jArr;
  for i := 0 to idx^.searchDirs.count - 1 do
    jAdd(a, jStr(indexSearchDir(idx, i)));
  jSet(o, 'dirs', a);
  indexToJson := o;
end;

function indexFromJson(v: PJVal): PSymbolIndex;
var
  idx: PSymbolIndex;
  a, e, r: PJVal;
  i: longint;
  s: PSymbol;
  rf: PReference;
  hn: PHint;
  box: PStrBox;
begin
  idx := PSymbolIndex(arenaAlloc(sizeof(TSymbolIndex)));
  listInit(idx^.files);
  listInit(idx^.texts);
  listInit(idx^.symbols);
  listInit(idx^.refs);
  listInit(idx^.searchDirs);
  listInit(idx^.hints);
  a := jGet(v, 'hints');
  for i := 0 to jCount(a) - 1 do
  begin
    r := PJVal(listGet(a^.items, i));
    hn := PHint(arenaAlloc(sizeof(THint)));
    hn^.file_ := jAsInt(PJVal(listGet(r^.items, 0)), 0);
    hn^.offset := jAsInt(PJVal(listGet(r^.items, 1)), 0);
    hn^.label_ := jAsString(PJVal(listGet(r^.items, 2)), '');
    hn^.padLeft := jAsBool(PJVal(listGet(r^.items, 3)), false);
    hn^.isType := jAsBool(PJVal(listGet(r^.items, 4)), true);
    listAdd(idx^.hints, hn);
  end;
  idx^.libraryDir := jAsString(jGet(v, 'library'), '');
  a := jGet(v, 'dirs');
  for i := 0 to jCount(a) - 1 do
    listAdd(idx^.searchDirs, intern(jAsString(PJVal(listGet(a^.items, i)), '')));
  indexFromJson := idx;
  a := jGet(v, 'files');
  for i := 0 to jCount(a) - 1 do
    listAdd(idx^.files, intern(jAsString(PJVal(listGet(a^.items, i)), '')));
  a := jGet(v, 'texts');
  for i := 0 to jCount(a) - 1 do
  begin
    box := PStrBox(arenaAlloc(sizeof(TStrBox)));
    box^.s := jAsString(PJVal(listGet(a^.items, i)), '');
    listAdd(idx^.texts, box);
  end;
  a := jGet(v, 'symbols');
  for i := 0 to jCount(a) - 1 do
  begin
    e := PJVal(listGet(a^.items, i));
    s := PSymbol(arenaAlloc(sizeof(TSymbol)));
    s^.name := jAsString(jGet(e, 'name'), '');
    s^.kind := TSymKind(jAsInt(jGet(e, 'kind'), 0));
    s^.file_ := jAsInt(jGet(e, 'file'), 0);
    s^.nameBegin := jAsInt(jGet(e, 'nb'), 0);
    s^.nameEnd := jAsInt(jGet(e, 'ne'), 0);
    s^.begin_ := jAsInt(jGet(e, 'b'), 0);
    s^.end_ := jAsInt(jGet(e, 'e'), 0);
    s^.detail := jAsString(jGet(e, 'detail'), '');
    s^.doc := jAsString(jGet(e, 'doc'), '');
    s^.parent := jAsInt(jGet(e, 'parent'), -1);
    s^.inOutline := jAsBool(jGet(e, 'outline'), false);
    s^.overrides := jAsInt(jGet(e, 'overrides'), -1);
    listAdd(idx^.symbols, s);
  end;
  a := jGet(v, 'refs');
  for i := 0 to jCount(a) - 1 do
  begin
    r := PJVal(listGet(a^.items, i));
    rf := PReference(arenaAlloc(sizeof(TReference)));
    rf^.file_ := jAsInt(PJVal(listGet(r^.items, 0)), 0);
    rf^.begin_ := jAsInt(PJVal(listGet(r^.items, 1)), 0);
    rf^.end_ := jAsInt(PJVal(listGet(r^.items, 2)), 0);
    rf^.sym := jAsInt(PJVal(listGet(r^.items, 3)), 0);
    rf^.with_ := -1;
    if r^.items.count > 4 then
      rf^.with_ := jAsInt(PJVal(listGet(r^.items, 4)), -1);
    listAdd(idx^.refs, rf);
  end;
end;

end.
