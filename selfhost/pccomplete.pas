{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pccomplete;
{$H+} { strings of any length (DIALECT.md section 2) }
{ What the language server's completion and signature help ask of the checked
  tree, answered in the compiler's process (p3 --lsp-analyze) while the tree
  is alive. The counterpart of src/lsp/Complete.cpp:

  - scope:     the names visible at an offset (parameters and locals, the
               class of a method, the module's, the used units', the
               predeclared ones);
  - member:    the members of the expression before a dot; the file was
               edited so that the expression parses, with a name of the
               server's own (the placeholder) after the dot;
  - signature: the overloads of the routine whose name ends at the offset;
  - uses:      the units that can be used (found where `uses` looks).

  The answer is plain data (completionToJson): "items" (label, kind as the
  index's number, detail) and "signatures" (label, and the range of each
  parameter in it). }

interface

uses pcsys, pcutil, pcjson, pcdiag, pcast, pctypes, pcsema, pcproject, pcindex;

type
  TCompletionWhat = (cwScope, cwMember, cwSignature, cwUses);

  TCompletionRequest = record
    what: TCompletionWhat;
    file_: string;        { absolute path of the file }
    offset: longint;      { in the text analysed }
    placeholder: string;  { member: the name put where the member is;
                            uses: what is before the word (acme.) }
  end;

{ Answers req over the checked root (a program or a unit) and the units it
  uses; unitDirs (of PName) are where `uses` looks for a unit. }
function completeRequest(root: PDecl; const units: TPtrList; const unitDirs: TPtrList;
                         const req: TCompletionRequest): PJVal;

implementation

type
  PItem = ^TItem;
  TItem = record
    label_: string;
    kind: TSymKind;
    detail: string;
  end;

  PSignature = ^TSignature;
  TSignature = record
    label_: string;
    params: TPtrList; { of PRangeBox }
  end;

  PRangeBox = ^TRangeBox;
  TRangeBox = record
    b, e: longint;
  end;

var
  items: TPtrList;      { of PItem }
  signatures: TPtrList; { of PSignature }
  seen: TIntMap;        { by the id of the lower-case name }
  { the module (a program or unit) whose members' visibility is checked, or nil
    for every member; the class the code is in }
  collModule: PDecl;
  collInside: PType;
  { the request being answered, and what the walk finds }
  curReq: TCompletionRequest;
  foundBase: PNode;
  foundCallee: PDecl;

{ --- Text helpers --- }

function spellingOf(d: PDecl): string;
begin
  if d^.ident.spelling <> nil then
    spellingOf := nameStr(d^.ident.spelling)
  else if d^.ident.name <> nil then
    spellingOf := nameStr(d^.ident.name)
  else
    spellingOf := '';
end;

function isAlpha(c: char): boolean;
begin
  isAlpha := ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z'));
end;

function typeName(t: PType): string;
begin
  typeName := indexTypeName(t);
end;

function isPredeclaredDecl(d: PDecl): boolean;
begin
  isPredeclaredDecl := (d^.loc = noLoc) or (d^.kind = dkBuiltin);
end;

{ StringRef::compare_insensitive: negative, zero or positive }
function compareInsensitive(const a, b: string): longint;
var
  i, n: longint;
  ca, cb: char;
begin
  n := length(a);
  if length(b) < n then
    n := length(b);
  for i := 1 to n do
  begin
    ca := a[i];
    cb := b[i];
    if (ca >= 'A') and (ca <= 'Z') then
      ca := chr(ord(ca) + 32);
    if (cb >= 'A') and (cb <= 'Z') then
      cb := chr(ord(cb) + 32);
    if ca <> cb then
    begin
      if ord(ca) < ord(cb) then
        exit(-1)
      else
        exit(1);
    end;
  end;
  if length(a) < length(b) then
    compareInsensitive := -1
  else if length(a) > length(b) then
    compareInsensitive := 1
  else
    compareInsensitive := 0;
end;

{ --- Descriptions --- }

function paramPrefix(p: PDecl): string;
begin
  case p^.varKind of
    vkVarParam: paramPrefix := 'var ';
    vkConstParam: paramPrefix := 'const ';
  else
    paramPrefix := '';
  end;
end;

{ Add(a: integer; var b: string): integer, with the range of each parameter
  (params: of PRangeBox, or nil) }
function routineLabel(r: PDecl; var params: TPtrList; wantParams: boolean): string;
var
  l: string;
  i: longint;
  p: PDecl;
  box: PRangeBox;
  first: boolean;
begin
  l := spellingOf(r);
  if (r^.params.count = 0) and not r^.hasParamList then
  begin
    { no parentheses: none to show }
  end
  else
  begin
    l := l + '(';
    first := true;
    for i := 0 to r^.params.count - 1 do
    begin
      p := PDecl(listGet(r^.params, i));
      if not first then
        l := l + '; ';
      first := false;
      box := PRangeBox(arenaAlloc(sizeof(TRangeBox)));
      box^.b := length(l);
      l := l + paramPrefix(p) + spellingOf(p) + ': ' + typeName(p^.varType);
      box^.e := length(l);
      if wantParams then
        listAdd(params, box);
    end;
    l := l + ')';
  end;
  if r^.isFunction and (r^.resultType <> nil) then
    l := l + ': ' + typeName(r^.resultType);
  routineLabel := l;
end;

function describe(d: PDecl): string;
var
  kw: string;
  none: TPtrList;
begin
  describe := '';
  case d^.kind of
    dkRoutine:
      begin
        if d^.methodKind = mtConstructor then
          kw := 'constructor '
        else if d^.methodKind = mtDestructor then
          kw := 'destructor '
        else if d^.isFunction then
          kw := 'function '
        else
          kw := 'procedure ';
        listInit(none);
        describe := kw + routineLabel(d, none, false);
      end;
    dkVar: describe := typeName(d^.varType);
    dkField: describe := typeName(d^.fieldType);
    dkProperty: describe := typeName(d^.propType);
    dkConst: describe := typeName(d^.constType);
    dkType:
      if isPredeclaredDecl(d) then
        describe := ''
      else
        describe := 'type';
    dkUnit: describe := 'unit';
  end;
end;

{ --- The collector --- }

function seenBefore(const name: string): boolean;
var
  id: longint;
begin
  id := intern(lowerStr(name))^.id;
  if mapHas(seen, id) then
    exit(true);
  mapPut(seen, id, @seen);
  seenBefore := false;
end;

procedure addItem(const name: string; kind: TSymKind; const detail: string);
var
  it: PItem;
begin
  it := PItem(arenaAlloc(sizeof(TItem)));
  it^.label_ := name;
  it^.kind := kind;
  it^.detail := detail;
  listAdd(items, it);
end;

procedure addDecl(d: PDecl);
var
  n: string;
begin
  if (d = nil) or not identValid(d^.ident) then
    exit;
  n := spellingOf(d);
  if (n = '') or (n[1] = '$') or (copy(n, 1, 5) = '__p3c') or
     (not isAlpha(n[1]) and (n[1] <> '_')) then
    exit;
  if seenBefore(n) then
    exit; { (the nearer one hides it) }
  addItem(n, indexKindOf(d), describe(d));
end;

procedure addName(const name: string; kind: TSymKind; const detail: string);
begin
  if (name = '') or seenBefore(name) then
    exit;
  addItem(name, kind, detail);
end;

function inheritsFrom(c, owner: PType): boolean;
begin
  inheritsFrom := false;
  while c <> nil do
  begin
    if c = owner then
      exit(true);
    c := c^.classParent;
  end;
end;

{ may code here use member m of class owner? }
function visible(m: PDecl; owner: PType): boolean;
var
  sameModule, descendant: boolean;
begin
  if collModule = nil then
    exit(true);
  sameModule := owner^.classModule = pointer(collModule);
  descendant := (collInside <> nil) and inheritsFrom(collInside, owner);
  case m^.vis of
    vsPublic, vsPublished: visible := true;
    vsProtected: visible := sameModule or descendant;
    vsPrivate: visible := sameModule;
    vsStrictProtected: visible := descendant;
    vsStrictPrivate: visible := collInside = owner;
  else
    visible := true;
  end;
end;

{ the values an enumeration declares }
procedure enumValues(td: PDecl);
var
  i: longint;
  t: PType;
begin
  if (td = nil) or (td^.declType = nil) then
    exit;
  t := td^.declType;
  if (t^.kind = tyEnum) and (td^.typeSpec <> nil) and (td^.typeSpec^.kind = tsEnum) and
     not td^.typeSpec^.enumScoped then
    for i := 0 to t^.enumValues.count - 1 do
      addDecl(PDecl(listGet(t^.enumValues, i)));
end;

procedure addBlock(b: PBlock);
var
  i: longint;
  d: PDecl;
begin
  if b = nil then
    exit;
  for i := 0 to b^.decls.count - 1 do
  begin
    d := PDecl(listGet(b^.decls, i));
    addDecl(d);
    if d^.kind = dkType then
      enumValues(d);
  end;
end;

{ the members of a class, its ancestors' after }
procedure classMembers(c: PType);
var
  owner: PType;
  i: longint;
  m: PDecl;
begin
  owner := c;
  while owner <> nil do
  begin
    for i := 0 to owner^.classMembers.count - 1 do
    begin
      m := PDecl(listGet(owner^.classMembers, i));
      if visible(m, owner) then
        addDecl(m);
    end;
    owner := owner^.classParent;
  end;
end;

procedure addMembers(t: PType);
var
  i: longint;
  it: PType;
begin
  if t = nil then
    exit;
  if t^.kind = tyPointer then
    t := t^.pointee;
  if t = nil then
    exit;
  case t^.kind of
    tyClass: classMembers(t);
    tyRecord:
      begin
        for i := 0 to t^.allFields.count - 1 do
          addDecl(PDecl(listGet(t^.allFields, i)));
        if t^.memberTable <> nil then
          classMembers(t^.memberTable);
      end;
    tyInterface:
      begin
        it := t;
        while it <> nil do
        begin
          for i := 0 to it^.intfMethods.count - 1 do
            addDecl(PDecl(listGet(it^.intfMethods, i)));
          for i := 0 to it^.intfProps.count - 1 do
            addDecl(PDecl(listGet(it^.intfProps, i)));
          it := it^.intfParent;
        end;
      end;
    tyEnum:
      { a scoped enumeration, Color.Red }
      for i := 0 to t^.enumValues.count - 1 do
        addDecl(PDecl(listGet(t^.enumValues, i)));
  end;
end;

{ --- Where we are --- }

{ the offset of l in the requested file; false if l is in another }
function offsetOf(l: TLoc; var off: longint): boolean;
var
  fid: longint;
begin
  offsetOf := false;
  if l = noLoc then
    exit;
  fid := smFileOf(l);
  if fid = 0 then
    exit;
  if absolutePath(smFileName(fid)) <> curReq.file_ then
    exit;
  off := l - smFileStart(fid);
  offsetOf := true;
end;

{ the class a method belongs to (the implementation of one outside the class
  has it on the declaration in the class) }
function classOf(r: PDecl): PType;
var
  c: PType;
begin
  c := r^.ownerClass;
  if (c = nil) and (r^.canonical <> nil) then
    c := r^.canonical^.ownerClass;
  classOf := c;
end;

{ the routines (outermost first) whose text contains the offset }
procedure routinesAt(b: PBlock; var chain: TPtrList);
var
  i, bg, en: longint;
  d: PDecl;
begin
  if b = nil then
    exit;
  for i := 0 to b^.decls.count - 1 do
  begin
    d := PDecl(listGet(b^.decls, i));
    if (d^.kind <> dkRoutine) or (d^.body = nil) or (d^.body^.body = nil) then
      continue;
    if offsetOf(d^.loc, bg) and offsetOf(d^.body^.body^.e, en) and (bg <= curReq.offset) and
       (curReq.offset <= en + 1) then
    begin
      listAdd(chain, d);
      routinesAt(d^.body, chain);
      exit;
    end;
  end;
end;

procedure moduleBlocks(root: PDecl; var blocks: TPtrList);
begin
  if root^.kind = dkProgram then
    listAdd(blocks, root^.progBlock)
  else if root^.kind = dkUnit then
  begin
    listAdd(blocks, root^.iface);
    listAdd(blocks, root^.impl);
  end;
end;

function chainAt(root: PDecl; var chain: TPtrList): longint;
var
  blocks: TPtrList;
  i: longint;
begin
  listInit(blocks);
  listInit(chain);
  moduleBlocks(root, blocks);
  for i := 0 to blocks.count - 1 do
    routinesAt(PBlock(listGet(blocks, i)), chain);
  chainAt := blocks.count;
  listFree(blocks);
end;

{ --- The four requests --- }

procedure completeScope(root: PDecl; const units: TPtrList);
var
  chain, blocks, std: TPtrList;
  i, j: longint;
  r: PDecl;
  cls: PType;
begin
  collModule := nil;
  collInside := nil;
  listInit(blocks);
  moduleBlocks(root, blocks);
  chainAt(root, chain);
  { innermost first: parameters and locals, the class of a method, outward }
  for i := chain.count - 1 downto 0 do
  begin
    r := PDecl(listGet(chain, i));
    for j := 0 to r^.params.count - 1 do
      addDecl(PDecl(listGet(r^.params, j)));
    if r^.isFunction then
      addName('Result', skVar, typeName(r^.resultType));
    addBlock(r^.body);
    cls := classOf(r);
    if cls <> nil then
    begin
      addName('Self', skVar, typeName(cls));
      classMembers(cls);
    end;
  end;
  for i := 0 to blocks.count - 1 do
    addBlock(PBlock(listGet(blocks, i)));
  for i := 0 to units.count - 1 do
    if PDecl(listGet(units, i)) <> root then
      addBlock(PDecl(listGet(units, i))^.iface);
  semaStandardDecls(std);
  for i := 0 to std.count - 1 do
    addDecl(PDecl(listGet(std, i)));
end;

procedure onExprMember(e: PNode);
begin
  if foundBase <> nil then
    exit;
  if (e^.kind = nkField) and (e^.fieldName.spelling <> nil) and
     (lowerStr(nameStr(e^.fieldName.spelling)) = lowerStr(curReq.placeholder)) then
    foundBase := e^.base;
end;

procedure onRefSignature(const id: TIdent; d: PDecl);
var
  b: longint;
  sp: PName;
begin
  if (d = nil) or (d^.kind <> dkRoutine) then
    exit;
  sp := id.spelling;
  if sp = nil then
    sp := id.name;
  if sp = nil then
    exit;
  if offsetOf(id.loc, b) and (b + sp^.len = curReq.offset) then
    foundCallee := d;
end;

procedure completeMember(root: PDecl; const units: TPtrList);
var
  chain: TPtrList;
  i: longint;
begin
  collModule := root;
  collInside := nil;
  { in a method, the class's own private members are visible }
  chainAt(root, chain);
  i := chain.count - 1;
  while (i >= 0) and (collInside = nil) do
  begin
    collInside := classOf(PDecl(listGet(chain, i)));
    i := i - 1;
  end;
  foundBase := nil;
  indexWalk(root, units, @onRefSignature, @onExprMember, false, true);
  if foundBase = nil then
    exit;
  { unit.name }
  if (foundBase^.kind = nkNameRef) and (foundBase^.refDecl <> nil) and
     (foundBase^.refDecl^.kind = dkUnit) then
  begin
    addBlock(foundBase^.refDecl^.iface);
    exit;
  end;
  { TypeName.member: the type's members (class methods, constructors, ...) }
  if (foundBase^.kind = nkNameRef) and (foundBase^.refDecl <> nil) and
     (foundBase^.refDecl^.kind = dkType) then
  begin
    addMembers(foundBase^.refDecl^.declType);
    exit;
  end;
  addMembers(foundBase^.typ);
end;

procedure addSignature(r: PDecl);
var
  s: PSignature;
begin
  s := PSignature(arenaAlloc(sizeof(TSignature)));
  listInit(s^.params);
  s^.label_ := routineLabel(r, s^.params, true);
  listAdd(signatures, s);
end;

procedure completeSignature(root: PDecl; const units: TPtrList);
var
  callee, r, first: PDecl;
  all: TPtrList;
  i: longint;
  tmp: pointer;
begin
  foundCallee := nil;
  indexWalk(root, units, @onRefSignature, @onExprMember, true, false);
  callee := foundCallee;
  if callee = nil then
    exit;
  { its overloads: the chain from the first }
  listInit(all);
  first := callee;
  if callee^.canonical <> nil then
    first := callee^.canonical;
  r := first;
  while r <> nil do
  begin
    listAdd(all, r);
    r := r^.nextOverload;
  end;
  if all.count = 0 then
    listAdd(all, callee);
  for i := 0 to all.count - 1 do
    addSignature(PDecl(listGet(all, i)));
  { the one written first is the one the call resolved to }
  for i := 0 to all.count - 1 do
    if (PDecl(listGet(all, i)) = callee) or (PDecl(listGet(all, i)) = callee^.canonical) then
    begin
      tmp := listGet(signatures, 0);
      listSet(signatures, 0, listGet(signatures, i));
      listSet(signatures, i, tmp);
      break;
    end;
  listFree(all);
end;

function stemOf(const name: string): string;
var
  i: longint;
begin
  stemOf := name;
  for i := length(name) downto 1 do
    if name[i] = '.' then
    begin
      stemOf := copy(name, 1, i - 1);
      exit;
    end;
end;

{ the units `uses` can name: the .pas and .pp files of the directories it
  searches (not this file itself) }
procedure completeUses(const unitDirs: TPtrList);
var
  self_, listing, line, stem: string;
  i, at, start: longint;
  c: char;
begin
  collModule := nil;
  collInside := nil;
  self_ := lowerStr(stemOf(copy(curReq.file_, sysLastPathSep(curReq.file_) + 1, length(curReq.file_))));
  for i := 0 to unitDirs.count - 1 do
  begin
    listing := sysListUnits(nameStr(PName(listGet(unitDirs, i))));
    start := 1;
    for at := 1 to length(listing) do
    begin
      c := listing[at];
      if c = #10 then
      begin
        line := copy(listing, start, at - start);
        start := at + 1;
        stem := stemOf(line);
        if (stem = '') or (lowerStr(stem) = self_) or not (isAlpha(stem[1]) or (stem[1] = '_')) then
          continue;
        if lowerStr(copy(stem, 1, length(curReq.placeholder))) <> curReq.placeholder then
          continue;
        stem := copy(stem, length(curReq.placeholder) + 1, length(stem));
        if stem = '' then
          continue;
        addName(stem, skUnit, 'unit');
      end;
    end;
  end;
end;

{ --- The answer --- }

{ a stable sort of the items by label, ignoring case }
procedure sortItems;
var
  i, j: longint;
  it: PItem;
begin
  for i := 1 to items.count - 1 do
  begin
    it := PItem(listGet(items, i));
    j := i - 1;
    while (j >= 0) and (compareInsensitive(PItem(listGet(items, j))^.label_, it^.label_) > 0) do
    begin
      listSet(items, j + 1, listGet(items, j));
      j := j - 1;
    end;
    listSet(items, j + 1, it);
  end;
end;

function completionToJson: PJVal;
var
  res, arr, o, ps, pr: PJVal;
  i, j: longint;
  it: PItem;
  s: PSignature;
  box: PRangeBox;
begin
  res := jObj;
  jSet(res, 'answered', jBool(true));
  arr := jArr;
  for i := 0 to items.count - 1 do
  begin
    it := PItem(listGet(items, i));
    o := jObj;
    jSet(o, 'label', jStr(it^.label_));
    jSet(o, 'kind', jInt(ord(it^.kind)));
    jSet(o, 'detail', jStr(it^.detail));
    jAdd(arr, o);
  end;
  jSet(res, 'items', arr);
  arr := jArr;
  for i := 0 to signatures.count - 1 do
  begin
    s := PSignature(listGet(signatures, i));
    o := jObj;
    jSet(o, 'label', jStr(s^.label_));
    ps := jArr;
    for j := 0 to s^.params.count - 1 do
    begin
      box := PRangeBox(listGet(s^.params, j));
      pr := jArr;
      jAdd(pr, jInt(box^.b));
      jAdd(pr, jInt(box^.e));
      jAdd(ps, pr);
    end;
    jSet(o, 'params', ps);
    jAdd(arr, o);
  end;
  jSet(res, 'signatures', arr);
  completionToJson := res;
end;

function completeRequest(root: PDecl; const units: TPtrList; const unitDirs: TPtrList;
                         const req: TCompletionRequest): PJVal;
begin
  listInit(items);
  listInit(signatures);
  mapInit(seen);
  curReq := req;
  curReq.file_ := absolutePath(req.file_);
  case req.what of
    cwScope: completeScope(root, units);
    cwMember: completeMember(root, units);
    cwSignature: completeSignature(root, units);
    cwUses: completeUses(unitDirs);
  end;
  sortItems;
  completeRequest := completionToJson;
end;

end.
