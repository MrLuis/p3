{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcsrcgen;
{$H+} { strings of any length (DIALECT.md section 2) }
{ Source generators (modernizing-pascal.md item 19): the Pascal counterpart
  of src/driver/Generators.cpp and include/p3/Driver/Generators.h; see there
  for the format of the model (and unit p3gen, rtl/p3gen.pas, for what a
  generator is).

  A generator is a program that starts  generator Name for Attr;  The
  compiler builds it, runs it on the model of each file's types marked
  [Attr], and includes what it writes in the file that declares the types
  (an include directive before the implementation keyword and one before
  the end of its declarations; both before the main block of a program).
  The files that were read for it come back through spliceFor. }

interface

uses pcsys, pcutil, pcdiag, pcast, pclex, pcparse, pcdriver, pcsplice;

{ Appends s with \, tab and newline escaped. }
{ whether d has the attribute named attr (lower case) }
function hasAttribute(d: PDecl; attr: PName): boolean;
procedure addEscaped(var b: TBuf; const s: string);
type
  { a member an earlier generator declared for a type }
  PGenMember = ^TGenMember;
  TGenMember = record
    key: PName; { the type's name, lower case }
    generator, kind, name, text: string;
  end;

{ The kind (function, procedure, constructor, destructor, property, field)
  and the name of a member declaration a generator wrote ('function
  ToJson: string;'), for the models of later generators. }
procedure describeGeneratedMember(const decl: string; var kind, name: string);
{ The model of the record and class types declared in root (a program's
  block, or a unit's interface) that are marked [attr] (lower case): the
  number of types; model gets nothing if it is 0. It also says what the
  types of the project are (`known` lines, those of root, then those of
  the other files' roots, of PDecl) and what the earlier generators
  declared (declared, of PGenMember: `generated` lines). }
function buildModel(root: PDecl; const attr: string; var model: TBuf;
                    const others, declared: TPtrList): longint;
{ Builds and runs the generators (PName paths) over the input and the units
  it uses (found next to it and in includeDirs, of PName). generatedDir:
  '' for gen next to the input. False after errors, which are reported. }
function runGenerators(const inputFile: string; const generators: TPtrList;
                       const generatedDir: string; const includeDirs: TPtrList;
                       mode: TLangMode; timeoutSecs: longint; readOnly: boolean): boolean;
{ The text of the file path with the generated code included, if there
  is: its bytes (followed by #0) and their number. }
function spliceFor(const path: string; var data: PCharArray;
                   var len: int64): boolean;
{ --emit-model: parses the file quietly and builds its model. False if it
  has syntax errors. }
function modelOfFile(const path: string; mode: TLangMode; const attr: string;
                     var model: TBuf): boolean;
{ A generator of p3's library: a name without a directory or an extension
  (--generator=json), found at <unit library>/generators/<name>.pas. }
function isLibraryGenerator(const path: string): boolean;
{ The file of generator path (a library generator's, or path itself). }
function generatorFile(const path: string): string;
{ Makes data (len bytes followed by #0) the text of the file path, read by
  spliceFor (in place of what it had). }
procedure addSplice(const path: string; data: PCharArray; len: int64);
{ Has any file generated code included? }
function hasSplices: boolean;

{ Helpers shared with pcctime (compiletime constants). }
const
  fnvSeed = -3750763034362895579; { 0xcbf29ce484222325 }
function absPath(const path: string): string;
function readWhole(const path: string; var data: PCharArray; var len: int64): boolean;
{ Writes b to path, whole or not at all: another p3 that shares the generated
  directory may be reading or writing it. }
function writeWhole(const path: string; const b: TBuf): boolean;
{ An empty directory of this process in dir, for what must not be seen half
  made (a program being built, an output being written); removePrivateDir
  ends it. }
function privateDir(const dir: string): string;
procedure removePrivateDir(const path: string);
function fnvBytes(p: PCharArray; len: int64; seed: int64): int64;
function fnvString(const s: string; seed: int64): int64;
function hex16(h: int64): string;
procedure writeStamp(const path, value: string);
function stem(const path: string): string;
{ The hash of every file that the list in depsPath names (path and bytes),
  from seed. False if the list is missing or a file in it cannot be read. }
function depsHash(const depsPath: string; seed: int64; var h: int64): boolean;
{ --write-deps: writes to path the files the compilation read, absolute, once
  each, one on each line. }
procedure writeDepsFile(const path: string);
function generatedFileBase(const path: string): string;

implementation

const
  tab = #9;

{ --- Fields --- }

procedure addEscaped(var b: TBuf; const s: string);
var
  i: longint;
begin
  for i := 1 to length(s) do
    case s[i] of
      '\': bufAdd(b, '\\');
      #9: bufAdd(b, '\t');
      #10: bufAdd(b, '\n');
      #13: bufAdd(b, '\r');
    else
      bufAddChar(b, s[i]);
    end;
end;

{ Appends the p[start..start+count-1] with the escapes of addEscaped undone. }
procedure addUnescaped(var b: TBuf; p: PCharArray; start, count: int64);
var
  i: int64;
  c: char;
begin
  i := start;
  while i < start + count do
  begin
    c := p^[i];
    if (c = '\') and (i + 1 < start + count) then
    begin
      i := i + 1;
      case p^[i] of
        't': bufAddChar(b, #9);
        'n': bufAddChar(b, #10);
        'r': bufAddChar(b, #13);
      else
        bufAddChar(b, p^[i]);
      end;
    end
    else
      bufAddChar(b, c);
    i := i + 1;
  end;
end;

procedure addField(var b: TBuf; const s: string);
begin
  bufAddChar(b, tab);
  addEscaped(b, s);
end;

procedure addNumField(var b: TBuf; n: longint);
begin
  bufAddChar(b, tab);
  bufAddInt(b, n);
end;

{ The text of the source between two locations of a file, with each run of
  white space as one blank. }
function textOf(b, e: TLoc): string;
var
  fid: longint;
  data: PCharArray;
  i, first, last: int64;
  r: string;
  blank: boolean;
  c: char;
begin
  textOf := '';
  if (b = noLoc) or (e = noLoc) or (e < b) then
    exit;
  fid := smFileOf(b);
  if fid = 0 then
    exit;
  data := smFileData(fid);
  first := b - smFileStart(fid);
  last := e - smFileStart(fid);
  if last > smFileLen(fid) then
    last := smFileLen(fid);
  r := '';
  blank := false;
  i := first;
  while i < last do
  begin
    c := data^[i];
    if (c = ' ') or (c = #9) or (c = #10) or (c = #13) then
      blank := length(r) > 0
    else
    begin
      if blank then
        r := r + ' ';
      blank := false;
      r := r + c;
    end;
    i := i + 1;
  end;
  textOf := r;
end;

procedure addPos(var b: TBuf; loc: TLoc);
var
  fid, line, col: longint;
begin
  smPresumed(loc, fid, line, col);
  addNumField(b, line);
  addNumField(b, col);
end;

{ --- The model --- }

procedure addArg(var b: TBuf; e: PNode);
var
  t, l: string;
begin
  bufAdd(b, 'arg');
  if e^.kind = nkIntegerLit then
  begin
    addField(b, 'int');
    addField(b, intToStr(e^.intValue));
  end
  else if (e^.kind = nkUnary) and (e^.uop = uoMinus) and
          (e^.operand^.kind = nkIntegerLit) then
  begin
    addField(b, 'int');
    addField(b, '-' + intToStr(e^.operand^.intValue));
  end
  else if e^.kind = nkRealLit then
  begin
    addField(b, 'real');
    addField(b, textOf(e^.b, e^.e));
  end
  else if e^.kind = nkStringLit then
  begin
    addField(b, 'string');
    addField(b, nameStr(e^.strValue));
  end
  else
  begin
    t := textOf(e^.b, e^.e);
    l := lowerStr(t);
    if (l = 'true') or (l = 'false') then
    begin
      addField(b, 'bool');
      addField(b, l);
    end
    else
    begin
      addField(b, 'ident');
      addField(b, t);
    end;
  end;
  bufAddChar(b, #10);
end;

procedure addAttrs(var b: TBuf; d: PDecl);
var
  i, j: longint;
  a: PAttribute;
begin
  for i := 0 to d^.attrs.count - 1 do
  begin
    a := PAttribute(listGet(d^.attrs, i));
    bufAdd(b, 'attr');
    addField(b, nameStr(a^.name.spelling));
    addPos(b, a^.name.loc);
    bufAddChar(b, #10);
    for j := 0 to a^.args.count - 1 do
      addArg(b, PNode(listGet(a^.args, j)));
  end;
end;

function visibilityName(v: TVisibility): string;
begin
  case v of
    vsPublished: visibilityName := 'published';
    vsProtected: visibilityName := 'protected';
    vsPrivate: visibilityName := 'private';
    vsStrictProtected: visibilityName := 'strictprotected';
    vsStrictPrivate: visibilityName := 'strictprivate';
  else
    visibilityName := 'public';
  end;
end;

function specText(ts: PTypeSpec): string;
begin
  if ts = nil then
    specText := ''
  else
    specText := textOf(ts^.b, ts^.e);
end;

procedure addMember(var b: TBuf; m: PDecl);
var
  i: longint;
  p: PDecl;
  kind, mode, stat: string;
begin
  if m^.kind = dkField then
  begin
    bufAdd(b, 'field');
    addField(b, nameStr(m^.ident.spelling));
    addField(b, specText(m^.fieldSpec));
    addField(b, visibilityName(m^.vis));
    addPos(b, m^.loc);
    bufAddChar(b, #10);
    addAttrs(b, m);
  end
  else if m^.kind = dkRoutine then
  begin
    if m^.methodKind = mtConstructor then
      kind := 'constructor'
    else if m^.methodKind = mtDestructor then
      kind := 'destructor'
    else if m^.isFunction then
      kind := 'function'
    else
      kind := 'procedure';
    if m^.isClassMethod or m^.isStatic then
      stat := '1'
    else
      stat := '0';
    bufAdd(b, 'method');
    addField(b, nameStr(m^.ident.spelling));
    addField(b, kind);
    if m^.isFunction then
      addField(b, specText(m^.resultSpec))
    else
      addField(b, '');
    addField(b, visibilityName(m^.vis));
    addField(b, stat);
    addPos(b, m^.loc);
    bufAddChar(b, #10);
    addAttrs(b, m);
    for i := 0 to m^.params.count - 1 do
    begin
      p := PDecl(listGet(m^.params, i));
      if p^.isOut then
        mode := 'out'
      else if p^.varKind = vkVarParam then
        mode := 'var'
      else if p^.varKind = vkConstParam then
        mode := 'const'
      else
        mode := 'value';
      bufAdd(b, 'param');
      addField(b, nameStr(p^.ident.spelling));
      addField(b, specText(p^.varSpec));
      addField(b, mode);
      bufAddChar(b, #10);
    end;
  end;
end;

function hasAttribute(d: PDecl; attr: PName): boolean;
var
  i: longint;
begin
  hasAttribute := false;
  for i := 0 to d^.attrs.count - 1 do
    if PAttribute(listGet(d^.attrs, i))^.name.name = attr then
      hasAttribute := true;
end;

procedure describeGeneratedMember(const decl: string; var kind, name: string);
var
  p: longint;

  function word: string;
  var
    s0: longint;
  begin
    while (p <= length(decl)) and (decl[p] in [' ', #9, #10, #13]) do
      p := p + 1;
    s0 := p;
    while (p <= length(decl)) and (decl[p] in ['A'..'Z', 'a'..'z', '0'..'9', '_']) do
      p := p + 1;
    word := copy(decl, s0, p - s0);
  end;

var
  w, k: string;
begin
  p := 1;
  w := word;
  if lowerStr(w) = 'class' then { class function, class procedure }
    w := word;
  k := lowerStr(w);
  if (k = 'function') or (k = 'procedure') or (k = 'constructor') or
     (k = 'destructor') or (k = 'property') then
  begin
    kind := k;
    name := word;
  end
  else
  begin
    kind := 'field';
    name := w;
  end;
end;

{ The declarations of a unit's interface and implementation, or of a
  program's block, added to out. }
procedure declsOf(root: PDecl; var dest: TPtrList);
var
  i: longint;
begin
  if root^.kind = dkUnit then
  begin
    for i := 0 to root^.iface^.decls.count - 1 do
      listAdd(dest, listGet(root^.iface^.decls, i));
    for i := 0 to root^.impl^.decls.count - 1 do
      listAdd(dest, listGet(root^.impl^.decls, i));
  end
  else if root^.kind = dkProgram then
    for i := 0 to root^.progBlock^.decls.count - 1 do
      listAdd(dest, listGet(root^.progBlock^.decls, i));
end;

{ A type of the project: `known name kind target attributes` (see
  buildModel in the C++ compiler: the kind is record, class, enum,
  interface, alias, array, dynarray, set, pointer, procedural, subrange or
  other). }
procedure addKnown(var b: TBuf; td: PDecl);
var
  ts: PTypeSpec;
  kind, target, attrs: string;
  i: longint;
begin
  ts := td^.typeSpec;
  if (ts = nil) or td^.tgGeneric then
    exit;
  kind := 'other';
  target := '';
  case ts^.kind of
    tsRecord: kind := 'record';
    tsClass:
      begin
        if ts^.isForwardClass then
          exit;
        kind := 'class';
      end;
    tsEnum: kind := 'enum';
    tsInterface: kind := 'interface';
    tsNamed:
      begin
        kind := 'alias';
        target := specText(ts);
      end;
    tsArray:
      begin
        kind := 'array';
        target := specText(ts);
      end;
    tsDynArray:
      begin
        kind := 'dynarray';
        target := specText(ts);
      end;
    tsSet:
      begin
        kind := 'set';
        target := specText(ts);
      end;
    tsPointer: kind := 'pointer';
    tsRoutine: kind := 'procedural';
    tsSubrange: kind := 'subrange';
  end;
  attrs := '';
  for i := 0 to td^.attrs.count - 1 do
  begin
    if attrs <> '' then
      attrs := attrs + ',';
    attrs := attrs + nameStr(PAttribute(listGet(td^.attrs, i))^.name.spelling);
  end;
  bufAdd(b, 'known');
  addField(b, nameStr(td^.ident.spelling));
  addField(b, kind);
  addField(b, target);
  addField(b, attrs);
  bufAddChar(b, #10);
end;

function buildModel(root: PDecl; const attr: string; var model: TBuf;
                    const others, declared: TPtrList): longint;
var
  decls, allDecls: TPtrList;
  attrName: PName;
  i, j, n: longint;
  td, m: PDecl;
  ts: PTypeSpec;
  kind, parent: string;
  all: TPtrList;
  b: TBuf;
  gm: PGenMember;
  tkey: PName;
begin
  n := 0;
  attrName := intern(attr);
  listInit(decls);
  if root^.kind = dkUnit then
    decls := root^.iface^.decls
  else if root^.kind = dkProgram then
    decls := root^.progBlock^.decls;
  bufInit(b);
  bufAdd(b, 'p3model'#9'2'#10);
  { the types of the project, this file's first }
  listInit(allDecls);
  declsOf(root, allDecls);
  for i := 0 to others.count - 1 do
    declsOf(PDecl(listGet(others, i)), allDecls);
  for i := 0 to allDecls.count - 1 do
    if PDecl(listGet(allDecls, i))^.kind = dkType then
      addKnown(b, PDecl(listGet(allDecls, i)));
  listFree(allDecls);
  for i := 0 to decls.count - 1 do
  begin
    td := PDecl(listGet(decls, i));
    if td^.kind <> dkType then
      continue;
    ts := td^.typeSpec;
    if (ts = nil) or td^.tgGeneric or not hasAttribute(td, attrName) then
      continue;
    listInit(all);
    parent := '';
    if ts^.kind = tsRecord then
    begin
      kind := 'record';
      if ts^.fields <> nil then
        for j := 0 to ts^.fields^.fixed.count - 1 do
          listAdd(all, listGet(ts^.fields^.fixed, j));
      for j := 0 to ts^.recMembers.count - 1 do
        listAdd(all, listGet(ts^.recMembers, j));
    end
    else if ts^.kind = tsClass then
    begin
      if ts^.isForwardClass then
        continue;
      kind := 'class';
      if (ts^.classParentSpec <> nil) and (ts^.classParentSpec^.kind = tsNamed) then
        parent := specText(ts^.classParentSpec) { TOuter.TInner }
      else if identValid(ts^.parentName) then
        parent := nameStr(ts^.parentName.spelling);
      for j := 0 to ts^.memberList.count - 1 do
        listAdd(all, listGet(ts^.memberList, j));
    end
    else if ts^.kind = tsEnum then
      kind := 'enum'
    else
      continue;
    bufAdd(b, 'type');
    addField(b, nameStr(td^.ident.spelling));
    addField(b, kind);
    addField(b, parent);
    addPos(b, td^.loc);
    bufAddChar(b, #10);
    addAttrs(b, td);
    for j := 0 to all.count - 1 do
    begin
      m := PDecl(listGet(all, j));
      addMember(b, m);
    end;
    if ts^.kind = tsEnum then
      for j := 0 to ts^.enumNames.count - 1 do
      begin
        bufAdd(b, 'value');
        addField(b, nameStr(PIdent(listGet(ts^.enumNames, j))^.spelling));
        addPos(b, PIdent(listGet(ts^.enumNames, j))^.loc);
        bufAddChar(b, #10);
      end;
    tkey := intern(lowerStr(nameStr(td^.ident.spelling)));
    for j := 0 to declared.count - 1 do
    begin
      gm := PGenMember(listGet(declared, j));
      if gm^.key = tkey then
      begin
        bufAdd(b, 'generated');
        addField(b, gm^.generator);
        addField(b, gm^.kind);
        addField(b, gm^.name);
        addField(b, gm^.text);
        bufAddChar(b, #10);
      end;
    end;
    bufAdd(b, 'endtype'#10);
    n := n + 1;
  end;
  if n > 0 then
    bufAddChars(model, b.data, 0, b.len);
  bufFree(b);
  buildModel := n;
end;

{ --- Files and commands --- }

{ The absolute path of path (a file need not exist), without . and .. }
function absPath(const path: string): string;
var
  full, part, r: string;
  i: longint;
  parts: TPtrList;
  dummy: pointer;
begin
  if sysIsAbsolutePath(path) then
    full := path
  else
    full := pathJoin(sysGetCwd, path);
  listInit(parts);
  part := '';
  for i := 1 to length(full) + 1 do
    if (i > length(full)) or sysIsPathSep(full[i]) then
    begin
      if part = '..' then
      begin
        if parts.count > 0 then
          dummy := listPop(parts);
      end
      else if (part <> '') and (part <> '.') then
        listAdd(parts, intern(part));
      part := '';
    end
    else
      part := part + full[i];
  r := '';
  for i := 0 to parts.count - 1 do
    r := r + '/' + nameStr(PName(listGet(parts, i)));
  if r = '' then
    r := '/';
  absPath := sysRootedPath(r);
end;

function readWhole(const path: string; var data: PCharArray; var len: int64): boolean;
begin
  readWhole := sysReadFile(path, data, len);
end;

function p3ProcessId: longint; cdecl; external name 'p3_process_id';
function p3ReplaceFile(from_, to_: pchar): longint; cdecl; external name 'p3_replace_file';
procedure p3RemoveTree(path: pchar); cdecl; external name 'p3_remove_tree';

{ Renames from_ to to_, replacing it; if it could not, from_ is still there. }
function replaceFile(const from_, to_: string): boolean;
var
  cFrom, cTo: string;
begin
  cFrom := from_ + #0;
  cTo := to_ + #0;
  replaceFile := p3ReplaceFile(@cFrom[1], @cTo[1]) <> 0;
end;

function writeWhole(const path: string; const b: TBuf): boolean;
var
  temp: string;
begin
  temp := path + '.tmp' + intToStr(p3ProcessId);
  if sysWriteFile(temp, b.data, b.len) and replaceFile(temp, path) then
    exit(true);
  sysRemoveFile(temp);
  writeWhole := false;
end;

procedure removePrivateDir(const path: string);
var
  cPath: string;
begin
  cPath := path + #0;
  p3RemoveTree(@cPath[1]);
end;

function privateDir(const dir: string): string;
var
  path: string;
begin
  path := pathJoin(dir, 'tmp' + intToStr(p3ProcessId));
  removePrivateDir(path); { (of a process that was stopped) }
  sysMakeDirs(path);
  privateDir := path;
end;

{ A cached output and the key of what it was made from, in one file (its
  first line is the key), so that they always belong together. }
function readCached(const path, key: string; var data: PCharArray;
                    var len: int64): boolean;
var
  i: longint;
begin
  readCached := false;
  if not sysReadFile(path, data, len) or (len <= length(key)) then
    exit;
  for i := 1 to length(key) do
    if data^[i - 1] <> key[i] then
      exit;
  if data^[length(key)] <> #10 then
    exit;
  data := PCharArray(@data^[length(key) + 1]);
  len := len - length(key) - 1;
  readCached := true;
end;

procedure writeCached(const path, key: string; data: PCharArray; len: int64);
var
  b: TBuf;
begin
  bufInit(b);
  bufAdd(b, key + #10);
  bufAddChars(b, data, 0, len);
  writeWhole(path, b);
  bufFree(b);
end;

{ Writes b unless the file already has it (a build system sees an unchanged
  file). }
function writeIfChanged(const path: string; const b: TBuf): boolean;
var
  data: PCharArray;
  len, i: int64;
  same: boolean;
begin
  if sysReadFile(path, data, len) and (len = b.len) then
  begin
    same := true;
    i := 0;
    while same and (i < len) do
    begin
      same := data^[i] = b.data^[i];
      i := i + 1;
    end;
    if same then
      exit(true);
  end;
  writeIfChanged := writeWhole(path, b);
end;

{ --- Caches: the hash is FNV-1a over the bytes, as the interface files' --- }

function fnvBytes(p: PCharArray; len: int64; seed: int64): int64;
var
  i: int64;
  h: int64;
begin
  h := seed;
  {$Q-}{$R-}
  for i := 0 to len - 1 do
  begin
    h := h xor int64(ord(p^[i]));
    h := h * 1099511628211;
  end;
  {$Q+}{$R+}
  fnvBytes := h;
end;

function fnvString(const s: string; seed: int64): int64;
var
  i: longint;
  h: int64;
begin
  h := seed;
  {$Q-}{$R-}
  for i := 1 to length(s) do
  begin
    h := h xor int64(ord(s[i]));
    h := h * 1099511628211;
  end;
  {$Q+}{$R+}
  fnvString := h;
end;

function hex16(h: int64): string;
const
  digits = '0123456789abcdef';
var
  i: longint;
  s: string;
begin
  s := '';
  for i := 15 downto 0 do
    s := s + digits[((h shr (i * 4)) and 15) + 1];
  hex16 := s;
end;

{ Is the stamp file path just value? (the program it is for is current) }
function stampIs(const path, value: string): boolean;
var
  data: PCharArray;
  len, i: int64;
  same: boolean;
begin
  stampIs := false;
  if not sysReadFile(path, data, len) or (len <> length(value)) then
    exit;
  same := true;
  for i := 0 to len - 1 do
    if data^[i] <> value[i + 1] then
      same := false;
  stampIs := same;
end;

procedure writeStamp(const path, value: string);
var
  b: TBuf;
begin
  bufInit(b);
  bufAdd(b, value);
  writeWhole(path, b);
  bufFree(b);
end;

function depsHash(const depsPath: string; seed: int64; var h: int64): boolean;
var
  data, fdata: PCharArray;
  len, flen: int64;
  i, start: int64;
  line: string;
  c: char;
begin
  depsHash := false;
  if not readWhole(depsPath, data, len) or (len = 0) then
    exit;
  h := seed;
  start := 0;
  for i := 0 to len do
    if (i = len) or (data^[i] = #10) then
    begin
      line := '';
      while start < i do
      begin
        c := data^[start];
        if c <> #13 then
          line := line + c;
        start := start + 1;
      end;
      start := i + 1;
      if line = '' then
        continue;
      if not readWhole(line, fdata, flen) then
        exit;
      h := fnvBytes(fdata, flen, fnvString(line, h));
    end;
  depsHash := true;
end;

procedure writeDepsFile(const path: string);
var
  b: TBuf;
  names: TPtrList;
  i, j: longint;
  n: string;
  dup: boolean;
begin
  listInit(names);
  bufInit(b);
  for i := 1 to smNumFiles do
  begin
    n := smFileName(i);
    if (n = '') or not sysFileExists(n) then
      continue;
    n := absPath(n);
    dup := false;
    for j := 0 to names.count - 1 do
      if nameStr(PName(listGet(names, j))) = n then
        dup := true;
    if dup then
      continue;
    listAdd(names, intern(n));
    bufAdd(b, n + #10);
  end;
  writeWhole(path, b);
  bufFree(b);
end;

{ --- The files read --- }

type
  PSource = ^TSource;
  TSource = record
    path: string;
    fid: longint;
    root: PDecl;
  end;

  PSplice = ^TSplice;
  TSplice = record
    path: PName; { absolute }
    data: PCharArray;
    len: int64;
  end;

var
  splices: TPtrList; { of PSplice }

function isLibraryGenerator(const path: string): boolean;
var
  i: longint;
  r: boolean;
begin
  r := path <> '';
  for i := 1 to length(path) do
    if (path[i] = '/') or (path[i] = '\') then
      r := false;
  if (length(path) >= 4) and (copy(path, length(path) - 3, 4) = '.pas') then
    r := false;
  if (length(path) >= 3) and (copy(path, length(path) - 2, 3) = '.pp') then
    r := false;
  isLibraryGenerator := r;
end;

function generatorFile(const path: string): string;
begin
  if isLibraryGenerator(path) then
    generatorFile := pathJoin(pathJoin(findUnitLibrary, 'generators'), path + '.pas')
  else
    generatorFile := path;
end;

procedure addSplice(const path: string; data: PCharArray; len: int64);
var
  i: longint;
  a: PName;
  sp: PSplice;
begin
  a := intern(absPath(path));
  for i := 0 to splices.count - 1 do
    if PSplice(listGet(splices, i))^.path = a then
    begin
      PSplice(listGet(splices, i))^.data := data;
      PSplice(listGet(splices, i))^.len := len;
      exit;
    end;
  sp := PSplice(arenaAlloc(sizeof(TSplice)));
  sp^.path := a;
  sp^.data := data;
  sp^.len := len;
  listAdd(splices, sp);
end;

function hasSplices: boolean;
begin
  hasSplices := splices.count > 0;
end;

function spliceFor(const path: string; var data: PCharArray;
                   var len: int64): boolean;
var
  i: longint;
  a: PName;
begin
  spliceFor := false;
  if splices.count = 0 then
    exit;
  a := intern(absPath(path));
  for i := 0 to splices.count - 1 do
    if PSplice(listGet(splices, i))^.path = a then
    begin
      data := PSplice(listGet(splices, i))^.data;
      len := PSplice(listGet(splices, i))^.len;
      spliceFor := true;
      exit;
    end;
end;

{ A file parsed without reporting: nil after syntax errors. }
function parseQuietly(const path: string; mode: TLangMode; var fid: longint;
                      var isUnit: boolean): PDecl;
var
  root: PDecl;
begin
  parseQuietly := nil;
  if not smLoadFile(path, fid) then
    exit;
  diagQuietBegin;
  root := parseInput(fid, mode, true, isUnit);
  if diagQuietEnd > 0 then
    root := nil;
  parseQuietly := root;
end;

function modelOfFile(const path: string; mode: TLangMode; const attr: string;
                     var model: TBuf): boolean;
var
  fid: longint;
  isUnit: boolean;
  root: PDecl;
  none: TPtrList;
begin
  root := parseQuietly(path, mode, fid, isUnit);
  if root = nil then
    exit(false);
  listInit(none);
  buildModel(root, attr, model, none, none);
  modelOfFile := true;
end;

{ The location of line:col (1-based) in file fid. }
function locAt(fid: longint; line, col: longint): TLoc;
var
  data: PCharArray;
  len, off: int64;
  l: longint;
begin
  data := smFileData(fid);
  len := smFileLen(fid);
  off := 0;
  l := 1;
  while (l < line) and (off < len) do
  begin
    while (off < len) and (data^[off] <> #10) do
      off := off + 1;
    if off >= len then
      break;
    off := off + 1;
    l := l + 1;
  end;
  if col > 0 then
    off := off + col - 1;
  if off > len then
    off := len;
  locAt := smFileStart(fid) + off;
end;

{ --- What the generators wrote --- }

type
  TOffsets = array[0..9] of int64;
  PTypeOut = ^TTypeOut;
  TTypeOut = record
    name, kind: string;
    key: PName; { lower case name }
    members, impl, decls: TBuf;
  end;

{ A declaration without the white space and case that do not matter. }
function normalizedDecl(const s: string): string;
var
  i: longint;
  r: string;
begin
  r := '';
  for i := 1 to length(s) do
    if not (s[i] in [' ', #9, #10, #13, #11, #12]) then
      r := r + lowerChar(s[i]);
  normalizedDecl := r;
end;

{ Where the type of that name (lower case) is declared in root's
  interface or program block. }
function typeLoc(root: PDecl; key: PName): TLoc;
var
  decls: TPtrList;
  i: longint;
  td: PDecl;
begin
  typeLoc := noLoc;
  listInit(decls);
  if root^.kind = dkUnit then
    decls := root^.iface^.decls
  else if root^.kind = dkProgram then
    decls := root^.progBlock^.decls;
  for i := 0 to decls.count - 1 do
  begin
    td := PDecl(listGet(decls, i));
    if (td^.kind = dkType) and (intern(lowerStr(nameStr(td^.ident.spelling))) = key) then
      typeLoc := td^.loc;
  end;
end;

function toInt(const s: string): longint;
var
  i: longint;
  r: longint;
begin
  r := 0;
  for i := 1 to length(s) do
    if (s[i] >= '0') and (s[i] <= '9') then
      r := r * 10 + (ord(s[i]) - 48);
  toInt := r;
end;

{ One line of the generator's output, p[start..start+count-1], is
  tag TAB field TAB ...: the number of fields, and field k's bytes. }
procedure splitLine(p: PCharArray; start, count: int64; var starts, counts: TOffsets;
                    var n: longint);
var
  i, from: int64;
begin
  n := 0;
  from := start;
  i := start;
  while i <= start + count do
  begin
    if (i = start + count) or (p^[i] = #9) then
    begin
      if n <= 9 then
      begin
        starts[n] := from;
        counts[n] := i - from;
      end;
      n := n + 1;
      from := i + 1;
    end;
    i := i + 1;
  end;
end;

function fieldStr(p: PCharArray; start, count: int64): string;
var
  b: TBuf;
  s: string;
  i: int64;
begin
  bufInit(b);
  addUnescaped(b, p, start, count);
  s := '';
  i := 0;
  while i < b.len do
  begin
    s := s + b.data^[i];
    i := i + 1;
  end;
  bufFree(b);
  fieldStr := s;
end;

{ --- The generators --- }

type
  PGenInfo = ^TGenInfo;
  TGenInfo = record
    path, name, exe: string;
    attr: string;
    exeHash: int64; { of the program's bytes }
  end;

function stem(const path: string): string;
var
  i, dot, slash: longint;
  s: string;
begin
  slash := sysLastPathSep(path);
  s := copy(path, slash + 1, length(path));
  dot := 0;
  for i := 1 to length(s) do
    if s[i] = '.' then
      dot := i;
  if dot > 1 then
    s := copy(s, 1, dot - 1);
  stem := s;
end;

function generatedFileBase(const path: string): string;
begin
  generatedFileBase := stem(path) + '-' +
                       copy(hex16(fnvString(absPath(path), fnvSeed)), 1, 8);
end;

{ runGenerators; built: the private directory of the generators built here, or
  empty (the caller removes it). }
function buildAndRun(const inputFile: string; const generators: TPtrList;
                     const generatedDir: string; const includeDirs: TPtrList;
                     mode: TLangMode; timeoutSecs: longint; readOnly: boolean;
                     var built: string): boolean;
var
  genDir, binDir, inputDir, self, p: string;
  gens: TPtrList; { of PGenInfo }
  dirs: TPtrList; { of PName }
  work, seen: TPtrList; { of PName }
  files: TPtrList; { of PSource }
  i, j, k, g, u: longint;
  gi: PGenInfo;
  args: TPtrList;
  timedOut: boolean;
  fid: longint;
  isUnit, ok, found, halves: boolean;
  root: PDecl;
  src: PSource;
  uses1: TPtrList;
  id: PIdent;
  base, ext, cand, foundPath: string;
  bb, ee: longint;
  numTypes: longint;
  others, declared: TPtrList; { of PDecl, of PGenMember }
  gm, old: PGenMember;
  gkind, gname: string;
  model, intf, impl, spliced: TBuf;
  modelPath, outPath, intfPath, implPath: string;
  rc: longint;
  outData: PCharArray;
  outLen, pos, eol: int64;
  starts, counts: TOffsets;
  nf: longint;
  tag: string;
  types: TPtrList; { of PTypeOut }
  cur, t: PTypeOut;
  key: PName;
  sp: PSplice;
  srcData: PCharArray;
  srcLen, a, b2: int64;
  buildHash, runHash, curHash: int64;
  depsPath: string;
  haveHash: boolean;
  exeData: PCharArray;
  exeLen: int64;
  buildStamp, tmp, newExe, newDeps, key3: string;
  cached: boolean;
  incI, incM: string;
  same: boolean;

  function newType(const nm, kd: string): PTypeOut;
  var
    r: PTypeOut;
  begin
    r := PTypeOut(arenaAlloc(sizeof(TTypeOut)));
    r^.name := nm;
    r^.kind := kd;
    r^.key := intern(lowerStr(nm));
    bufInit(r^.members);
    bufInit(r^.impl);
    bufInit(r^.decls);
    newType := r;
  end;

  function findType(k: PName): PTypeOut;
  var
    q: longint;
  begin
    findType := nil;
    for q := 0 to types.count - 1 do
      if PTypeOut(listGet(types, q))^.key = k then
        findType := PTypeOut(listGet(types, q));
  end;

  procedure fail(const msg: string);
  begin
    diagError(noLoc, msg);
    ok := false;
  end;

begin
  ok := true;
  buildAndRun := false;
  inputDir := pathDirName(inputFile);
  if generatedDir = '' then
    genDir := pathJoin(inputDir, 'gen')
  else
    genDir := generatedDir;
  genDir := absPath(genDir);
  binDir := pathJoin(genDir, '.bin');
  if not readOnly then
    sysMakeDirs(binDir);
  self := sysExecutablePath;

  { the directories units are looked for in (not the library) }
  listInit(dirs);
  listAdd(dirs, intern(inputDir));
  for i := 0 to includeDirs.count - 1 do
    listAdd(dirs, listGet(includeDirs, i));

  { --- the generators: header, then build --- }
  listInit(gens);
  for i := 0 to generators.count - 1 do
  begin
    if readOnly then
      break; { (the language server runs no generator) }
    p := generatorFile(nameStr(PName(listGet(generators, i))));
    gi := PGenInfo(arenaAlloc(sizeof(TGenInfo)));
    gi^.path := p;
    gi^.name := '';
    gi^.attr := '';
    root := nil;
    if not sysFileExists(p) then
    begin
      diagError(noLoc, 'cannot open generator ''' + p + ''': ' + sysOpenError(p));
      exit;
    end;
    root := parseQuietly(p, mode, fid, isUnit);
    if (root <> nil) and not isUnit then
    begin
      if not identValid(root^.generatorFor) then
      begin
        diagError(noLoc, '''' + p + ''' is not a source generator: it must ' +
                  'start with ''generator Name for Attribute;''');
        exit;
      end;
      gi^.name := nameStr(root^.ident.spelling);
      gi^.attr := nameStr(root^.generatorFor.name);
      gi^.exe := sysHostExecutable(pathJoin(binDir, gi^.name));
    end
    else
      gi^.exe := sysHostExecutable(pathJoin(binDir, stem(p)));
    listAdd(gens, gi);
    { the generator is built again when its source, a file it read (the units
      it uses, the files it includes: the compiler wrote their names to
      NAME.deps when it built it), the -I directories or the compiler changed;
      delete gen/.bin to force it }
    haveHash := readWhole(p, srcData, srcLen);
    buildHash := 0;
    if haveHash then
    begin
      buildHash := fnvBytes(srcData, srcLen, fnvSeed);
      for j := 0 to includeDirs.count - 1 do
        buildHash := fnvString(nameStr(PName(listGet(includeDirs, j))), buildHash);
      if readWhole(self, exeData, exeLen) then
        buildHash := fnvBytes(exeData, exeLen, buildHash);
    end;
    buildStamp := gi^.exe + '.stamp';
    depsPath := gi^.exe + '.deps';
    { (the stamp has the hash of the program too: two builds of it at once
      may each put theirs in place) }
    if haveHash and depsHash(depsPath, buildHash, curHash) and
       readWhole(gi^.exe, exeData, exeLen) then
    begin
      gi^.exeHash := fnvBytes(exeData, exeLen, fnvSeed);
      if stampIs(buildStamp, hex16(curHash) + ':' + hex16(gi^.exeHash)) then
        continue;
    end;
    if built = '' then
      built := privateDir(binDir);
    newExe := pathJoin(built, copy(gi^.exe, sysLastPathSep(gi^.exe) + 1, length(gi^.exe)));
    newDeps := newExe + '.deps';
    listInit(args);
    argAdd(args, self);
    argAdd(args, '--no-project');
    argAdd(args, '--mode=objfpc');
    argAdd(args, '--write-deps=' + newDeps);
    for j := 0 to includeDirs.count - 1 do
      argAdd(args, '-I' + nameStr(PName(listGet(includeDirs, j))));
    if pathDirName(p) = '' then
      argAdd(args, '-I.')
    else
      argAdd(args, '-I' + pathDirName(p));
    argAdd(args, '-o');
    argAdd(args, newExe);
    argAdd(args, p);
    timedOut := false;
    rc := execArgs(args, '', '', '', 0, timedOut);
    listFree(args);
    if rc <> 0 then
    begin
      diagError(noLoc, 'generator ''' + p + ''' failed to build');
      exit;
    end;
    haveHash := haveHash and depsHash(newDeps, buildHash, curHash);
    exeLen := 0;
    gi^.exeHash := fnvSeed;
    if readWhole(newExe, exeData, exeLen) then
      gi^.exeHash := fnvBytes(exeData, exeLen, fnvSeed);
    replaceFile(newDeps, depsPath);
    { where another p3 runs the one that is there, Windows does not replace it:
      this compile runs its own then, and the next one builds it again }
    if not replaceFile(newExe, gi^.exe) then
      gi^.exe := newExe
    else if haveHash then
      writeStamp(buildStamp, hex16(curHash) + ':' + hex16(gi^.exeHash));
  end;

  { --- the project's sources: the input and the units it uses --- }
  listInit(files);
  listInit(work);
  listInit(seen);
  listAdd(work, intern(inputFile));
  listAdd(seen, intern(absPath(inputFile)));
  while work.count > 0 do
  begin
    p := nameStr(PName(listPop(work)));
    if not sysFileExists(p) then
      continue;
    root := parseQuietly(p, mode, fid, isUnit);
    if root = nil then
      continue;
    listInit(uses1);
    if root^.kind = dkProgram then
    begin
      for j := 0 to root^.progUses.count - 1 do
        listAdd(uses1, listGet(root^.progUses, j));
    end
    else if root^.kind = dkUnit then
    begin
      for j := 0 to root^.ifaceUses.count - 1 do
        listAdd(uses1, listGet(root^.ifaceUses, j));
      for j := 0 to root^.implUses.count - 1 do
        listAdd(uses1, listGet(root^.implUses, j));
    end;
    for j := 0 to uses1.count - 1 do
    begin
      id := PIdent(listGet(uses1, j));
      for k := 0 to dirs.count - 1 do
      begin
        foundPath := '';
        for bb := 1 to 2 do
          for ee := 1 to 2 do
          begin
            if bb = 1 then
              base := nameStr(id^.name)
            else
              base := nameStr(id^.spelling);
            if ee = 1 then
              ext := '.pas'
            else
              ext := '.pp';
            cand := pathJoin(nameStr(PName(listGet(dirs, k))), base + ext);
            if (foundPath = '') and sysFileExists(cand) then
              foundPath := cand;
          end;
        if foundPath <> '' then
        begin
          found := false;
          for u := 0 to seen.count - 1 do
            if PName(listGet(seen, u)) = intern(absPath(foundPath)) then
              found := true;
          if not found then
          begin
            listAdd(seen, intern(absPath(foundPath)));
            listAdd(work, intern(foundPath));
          end;
          break;
        end;
      end;
    end;
    src := PSource(arenaAlloc(sizeof(TSource)));
    src^.path := p;
    src^.fid := fid;
    src^.root := root;
    listAdd(files, src);
  end;

  { --- run each generator over each file --- }
  for i := 0 to files.count - 1 do
  begin
    src := PSource(listGet(files, i));
    base := generatedFileBase(src^.path);
    listInit(types);
    cur := nil;
    { what the generators declared, in their order: each sees what the
      earlier ones did (generator chaining), and none may declare what
      another did }
    listInit(declared);
    listInit(others);
    for j := 0 to files.count - 1 do
      if j <> i then
        listAdd(others, PSource(listGet(files, j))^.root);
    for g := 0 to gens.count - 1 do
    begin
      gi := PGenInfo(listGet(gens, g));
      if gi^.attr = '' then
        continue;
      bufInit(model);
      numTypes := buildModel(src^.root, gi^.attr, model, others, declared);
      if numTypes = 0 then
      begin
        bufFree(model);
        continue;
      end;
      modelPath := pathJoin(genDir, base + '.' + gi^.name + '.model');
      outPath := pathJoin(genDir, base + '.' + gi^.name + '.out');
      if not writeIfChanged(modelPath, model) then
      begin
        diagError(noLoc, 'cannot write ''' + modelPath + '''');
        exit;
      end;
      { the output is kept while the model and the generator are the same:
        the same input gives the same output }
      runHash := fnvBytes(model.data, model.len, gi^.exeHash);
      key3 := '3:' + hex16(runHash);
      cached := readCached(outPath, key3, outData, outLen);
      if not cached then
      begin
        { (its input and output are this process's: another p3 may be
          writing a model of the same file, compiled with other options) }
        tmp := privateDir(genDir);
        writeWhole(pathJoin(tmp, 'model'), model);
        listInit(args);
        argAdd(args, gi^.exe);
        timedOut := false;
        rc := execArgs(args, pathJoin(tmp, 'model'), pathJoin(tmp, 'out'), '',
                       timeoutSecs, timedOut);
        listFree(args);
        found := readWhole(pathJoin(tmp, 'out'), outData, outLen);
        removePrivateDir(tmp);
      end;
      bufFree(model);
      if not cached then
      begin
        if timedOut then
        begin
          fail('generator ''' + gi^.name + ''' ran longer than ' +
               intToStr(timeoutSecs) + ' seconds');
          continue;
        end;
        if rc <> 0 then
        begin
          fail('generator ''' + gi^.name + ''' failed (exit status ' +
               intToStr(rc) + ')');
          continue;
        end;
        if not found then
        begin
          fail('cannot read ''' + pathJoin(tmp, 'out') + '''');
          continue;
        end;
        writeCached(outPath, key3, outData, outLen);
      end;
      pos := 0;
      while pos < outLen do
      begin
        eol := pos;
        while (eol < outLen) and (outData^[eol] <> #10) do
          eol := eol + 1;
        if eol > pos then
        begin
          splitLine(outData, pos, eol - pos, starts, counts, nf);
          tag := fieldStr(outData, starts[0], counts[0]);
          if (tag = 'type') and (nf >= 3) then
          begin
            key := intern(lowerStr(fieldStr(outData, starts[1], counts[1])));
            t := findType(key);
            if t = nil then
            begin
              t := newType(fieldStr(outData, starts[1], counts[1]),
                           fieldStr(outData, starts[2], counts[2]));
              listAdd(types, t);
            end;
            cur := t;
          end
          else if (tag = 'member') and (cur <> nil) and (nf >= 2) then
          begin
            bufAdd(cur^.members, '    ');
            addUnescaped(cur^.members, outData, starts[1], counts[1]);
            bufAddChar(cur^.members, #10);
            gm := PGenMember(arenaAlloc(sizeof(TGenMember)));
            gm^.key := cur^.key;
            gm^.generator := gi^.name;
            gm^.text := fieldStr(outData, starts[1], counts[1]);
            describeGeneratedMember(gm^.text, gkind, gname);
            gm^.kind := gkind;
            gm^.name := gname;
            for j := 0 to declared.count - 1 do
            begin
              old := PGenMember(listGet(declared, j));
              if old^.key <> gm^.key then
                continue;
              if (old^.kind = 'field') or (gm^.kind = 'field') or
                 (gm^.kind = 'property') or (old^.kind = 'property') then
                same := lowerStr(old^.name) = lowerStr(gm^.name)
              else
                same := normalizedDecl(old^.text) = normalizedDecl(gm^.text);
              if same and (old^.generator <> gm^.generator) then
              begin
                diagError(typeLoc(src^.root, gm^.key),
                          'generator ''' + gi^.name + ''' declares ''' + gm^.name +
                          ''' for ' + cur^.name + ', which generator ''' +
                          old^.generator + ''' declared already');
                ok := false;
                break;
              end;
            end;
            listAdd(declared, gm);
          end
          else if (tag = 'line') and (cur <> nil) and (nf >= 2) then
          begin
            addUnescaped(cur^.impl, outData, starts[1], counts[1]);
            bufAddChar(cur^.impl, #10);
          end
          else if (tag = 'decl') and (cur <> nil) and (nf >= 2) then
          begin
            addUnescaped(cur^.decls, outData, starts[1], counts[1]);
            bufAddChar(cur^.decls, #10);
          end
          else if ((tag = 'error') or (tag = 'warning')) and (nf >= 4) then
          begin
            if tag = 'error' then
            begin
              diagError(locAt(src^.fid, toInt(fieldStr(outData, starts[1], counts[1])),
                              toInt(fieldStr(outData, starts[2], counts[2]))),
                        fieldStr(outData, starts[3], counts[3]));
              ok := false;
            end
            else
              diagWarning(locAt(src^.fid, toInt(fieldStr(outData, starts[1], counts[1])),
                                toInt(fieldStr(outData, starts[2], counts[2]))),
                          fieldStr(outData, starts[3], counts[3]));
          end;
        end;
        pos := eol + 1;
      end;
    end;
    intfPath := pathJoin(genDir, base + '.intf.inc');
    implPath := pathJoin(genDir, base + '.impl.inc');
    if readOnly then
    begin
      { what the last build wrote, if it did }
      if not sysFileExists(intfPath) or not sysFileExists(implPath) then
        continue;
    end
    else if types.count = 0 then
      continue;

    { the generated code: type halves (of the types given members), the
      declarations, then the method bodies }
    bufInit(intf);
    bufInit(impl);
    bufAdd(intf, '{ Generated by p3 for ' + base +
           ': do not edit (it is rewritten at each build). }'#10);
    bufAdd(impl, '{ Generated by p3 for ' + base +
           ': do not edit (it is rewritten at each build). }'#10);
    halves := false;
    for j := 0 to types.count - 1 do
    begin
      t := PTypeOut(listGet(types, j));
      if t^.members.len = 0 then
        continue;
      if not halves then
        bufAdd(intf, 'type'#10);
      halves := true;
      bufAdd(intf, '  ' + t^.name + ' = partial ' + t^.kind + #10);
      bufAddChars(intf, t^.members.data, 0, t^.members.len);
      bufAdd(intf, '  end;'#10);
    end;
    for j := 0 to types.count - 1 do
    begin
      t := PTypeOut(listGet(types, j));
      bufAddChars(intf, t^.decls.data, 0, t^.decls.len);
      bufAddChars(impl, t^.impl.data, 0, t^.impl.len);
    end;
    if not readOnly and (not writeIfChanged(intfPath, intf) or not writeIfChanged(implPath, impl)) then
    begin
      diagError(noLoc, 'cannot write ''' + intfPath + '''');
      exit;
    end;
    if readOnly then
    begin
      bufFree(intf);
      bufFree(impl);
    end
    else
    begin
      { (kept: the compilation reads these, not the files) }
      bufAddChar(intf, #0);
      bufAddChar(impl, #0);
      smSetWritten(intfPath, intf.data, intf.len - 1);
      smSetWritten(implPath, impl.data, impl.len - 1);
    end;

    { the source with the two includes, on the lines of the points they go
      before (so no line of it moves) }
    incI := '{$I ' + intfPath + '}';
    incM := '{$I ' + implPath + '}';
    srcData := smFileData(src^.fid);
    srcLen := smFileLen(src^.fid);
    bufInit(spliced);
    if src^.root^.kind = dkUnit then
    begin
      a := src^.root^.implLoc - smFileStart(src^.fid);
      b2 := src^.root^.declsEndLoc - smFileStart(src^.fid);
      bufAddChars(spliced, srcData, 0, a);
      bufAdd(spliced, incI);
      bufAddChars(spliced, srcData, a, b2 - a);
      bufAdd(spliced, incM);
      bufAddChars(spliced, srcData, b2, srcLen - b2);
      spliceAddRange(absPath(src^.path), a, length(incI));
      spliceAddRange(absPath(src^.path), b2 + length(incI), length(incM));
    end
    else
    begin
      a := src^.root^.progBlock^.body^.b - smFileStart(src^.fid);
      bufAddChars(spliced, srcData, 0, a);
      bufAdd(spliced, incI);
      bufAdd(spliced, incM);
      bufAddChars(spliced, srcData, a, srcLen - a);
      spliceAddRange(absPath(src^.path), a, length(incI) + length(incM));
    end;
    bufAddChar(spliced, #0);
    sp := PSplice(arenaAlloc(sizeof(TSplice)));
    sp^.path := intern(absPath(src^.path));
    sp^.data := spliced.data;
    sp^.len := spliced.len - 1;
    listAdd(splices, sp);
  end;
  buildAndRun := ok;
end;

function runGenerators(const inputFile: string; const generators: TPtrList;
                       const generatedDir: string; const includeDirs: TPtrList;
                       mode: TLangMode; timeoutSecs: longint; readOnly: boolean): boolean;
var
  built: string;
begin
  built := '';
  runGenerators := buildAndRun(inputFile, generators, generatedDir, includeDirs,
                               mode, timeoutSecs, readOnly, built);
  if built <> '' then
    removePrivateDir(built);
end;

end.
