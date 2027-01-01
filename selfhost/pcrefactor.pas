{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcrefactor;
{$H+} { strings of any length (DIALECT.md section 2) }
{ Refactorings over a file's text, as src/lsp/Refactor.cpp does them (keep
  the two in step): class completion. It reads the text with a scanner of its
  own (tokens, with comments and strings skipped) rather than the parser: it
  is wanted while the file has the errors it fixes, and its edits are text.

  Class completion: the methods a class, object or record declares without a
  body get one (begin end), after the class's last method body, else after
  the last routine body below the type, else at the end of the implementation
  section (a unit) or before the main block (a program); the method bodies of
  the type without a declaration get one, at the end of the type. }

interface

uses pcutil;

type
  PTextEdit = ^TTextEdit;
  TTextEdit = record
    b, e: longint; { replace [b, e) of the text, byte offsets from 0 }
    newText: string;
  end;

  PClassCompletion = ^TClassCompletion;
  TClassCompletion = record
    className: string; { as written }
    edits: TPtrList;   { PTextEdit, in order }
  end;

{ The completion of the type declared at offset, or of the type of the method
  body at offset; nil if there is none or nothing is missing. }
function completeClassAt(const t: string; offset: longint): PClassCompletion;
{ The same, for the type of that name (any case). }
function completeClassNamed(const t, name: string): PClassCompletion;

type
  { what a unit's interface declares: the unit's name as written, and the
    names (as written) of its types, enumeration values, constants,
    variables and routines; name is '' if the text is not a unit }
  PUnitInterface = ^TUnitInterface;
  TUnitInterface = record
    name: string;
    names: TPtrList; { PName }
    kinds: string;   { for each name: r routine, t type, e enumeration value, c constant, v variable }
  end;

function scanUnitInterface(const t: string): PUnitInterface;
{ the units the uses clauses of t name, in lower case, each between bars:
  |sysutils|geometry| }
function usedUnits(const t: string): string;
{ the edit that adds unitName to the uses clause of the section offset is in
  (a program's; a unit's interface or implementation), or makes one; nil if
  there is no such place }
function addToUses(const t: string; offset: longint; const unitName: string): PTextEdit;

type
  { what a file does with a unit its uses clauses name }
  PUnitUse = ^TUnitUse;
  TUnitUse = record
    name: string;     { lower case }
    where: longint;   { as wordFlags: 1 used before implementation, 2 after }
    keep: boolean;    { it has an initialization section (or must stay) }
    names: TPtrList;  { PName: what its interface declares, lower case }
  end;

{ whether a unit (its text) has an initialization or finalization section }
function hasInitialization(const unitText: string): boolean;
{ where the uses clauses of t are (PTextEdit, b and e: from uses to after
  its ';') }
procedure usesRanges(const t: string; var ranges: TPtrList);
{ where implementation starts, or -1 (a program, or not there) }
function implementationAt(const t: string): longint;
{ the identifiers t uses outside its uses clauses, every branch of a
  conditional section read, by the id of their lower-case name: a pointer
  to their flags, 1 used before implementation (all of a program), 2 after }
procedure wordsUsed(const t: string; var words: TIntMap);
function wordFlags(const words: TIntMap; const w: string): longint;
{ Organise uses: the units (PUnitUse) the file does not use go (unless kept),
  a unit of an interface's clause used only in the implementation moves to
  the implementation's clause, and each clause is sorted (unless two of its
  units declare a name the file uses). Units not in the list stay as they
  are, and so do clauses with a comment or directive. The edits
  (PTextEdit, in order); none: nothing to do. }
procedure organiseUses(const t: string; const units: TPtrList; var edits: TPtrList);

type
  { the text of a unit }
  PUnitText = ^TUnitText;
  TUnitText = record
    text: string;
  end;

  { an action of implementAt }
  PImplementation = ^TImplementation;
  TImplementation = record
    title: string;
    edits: TPtrList; { PTextEdit }
  end;

{ whether offset is in the declaration of a class or object }
function inClassDecl(const t: string; offset: longint): boolean;
{ Implement interface, override virtual methods: from the class declaration
  at offset, what it must or may implement, one action (PImplementation)
  each, with declarations and bodies. Others (PUnitText) are the texts of
  the units it uses, where its ancestors may be. }
procedure implementAt(const t: string; offset: longint; const others: TPtrList;
                      var actions: TPtrList);

type
  { change signature: a parameter of a heading, as written }
  PParam = ^TParam;
  TParam = record
    name, mode, ty, default_: string; { mode: '', var, const, out, constref }
  end;

  { a routine's heading, its parameters, where they are }
  PSignature = ^TSignature;
  TSignature = record
    nameB, nameE: longint; { the last part of its name }
    listB, listE: longint; { the parentheses with what is in them; at nameE, empty, if none }
    params: TPtrList;      { PParam }
    paramNames: TPtrList;  { PTextEdit: where each name is (b, e) }
    body: boolean;         { a heading with a block (not a declaration of it) }
    kind: string;
  end;

  { a use of a routine: the arguments after its name }
  PCallArgs = ^TCallArgs;
  TCallArgs = record
    isCall: boolean; { not @Name, not Name := }
    parens: boolean;
    b, e: longint;   { the parentheses, or empty at the name's end }
    args: TPtrList;  { PTextEdit: newText, each argument's text }
  end;

  TIntArray = array of longint;

function newParam(const name, mode, ty, default_: string): PParam;
function newEdit(b, e: longint; const s: string): PTextEdit;
{ the heading offset is in (from its first word to the end of its parameters), or nil }
function signatureAt(const t: string; offset: longint): PSignature;
{ the parameters as a heading writes them, or '' if none; without default
  values if not defaults }
function renderParams(const params: TPtrList; defaults: boolean): string;
{ whether two lists of parameters are the same (names, modes, types) }
function sameParams(const a, b: TPtrList): boolean;
{ the uses (PCallArgs) of a routine whose names end at ends (PTextEdit, e) }
procedure callArguments(const t: string; const ends: TPtrList; var calls: TPtrList);
{ what replaces a call's parentheses when the parameters old_ become new_
  (from: the index in old_ of each, or -1); false if nothing. A new
  parameter without a default value is given its name. }
function newArguments(c: PCallArgs; const old_, new_: TPtrList; const from: TIntArray;
                      var text: string): boolean;

type
  { extract procedure }
  PExtraction = ^TExtraction;
  TExtraction = record
    name: string;
    edits: TPtrList; { PTextEdit }
  end;

{ the statements in [b, e) as a procedure nested in the routine they are
  in, before its block (in a program's main block: a procedure before it);
  the selection calls it. Nil, and why not. }
function extractProcedure(const t: string; b, e: longint; var why: string): PExtraction;
{ extract variable: the expression in [b, e) as var Value := ...; before
  its statement, which then uses Value. Nil, and why not. }
function extractVariable(const t: string; b, e: longint; var why: string): PExtraction;
{ inline variable: the variable whose name is declared at decl and used at
  refs (PTextEdit, b: all its uses in t, in order) replaced by its value }
function inlineVariable(const t: string; decl: longint; const refs: TPtrList; var why: string): PExtraction;
{ remove with: the with statement whose header holds offset rewritten
  without it. uses: PTextEdit, b the offset of each name the body finds
  through a with, e its record expression's; calls: the offsets of uses of
  routines (a record that calls one is refused). Nil, and why not. }
function removeWith(const t: string; offset: longint; const uses_: TPtrList; const calls: TIntMap;
                    var why: string): PExtraction;
type
  { encapsulate field: the new names, the edits of the class's text, and
    the ranges (PTextEdit b, e) of the class's declaration and method
    bodies, where uses of the field are to name field; the others, prop }
  PEncapsulation = ^TEncapsulation;
  TEncapsulation = record
    field, prop: string;
    edits: TPtrList;  { PTextEdit }
    inside: TPtrList; { PTextEdit }
  end;

{ encapsulate field: the field of a class declared (alone) at decl moved to
  a private section of its own with a getter and a setter, and a property
  of the field's visibility (public if it was private) that reads and
  writes through them; their bodies with the class's. Nil, and why not. }
function encapsulateField(const t: string; decl: longint; var why: string): PEncapsulation;
{ make a unit's routine public or private: its headings' names are at names
  (PTextEdit b; one a body), uses (PTextEdit b) the routine's other uses in
  t. Public: its heading goes to the interface (a forward declaration
  goes); private: the interface's heading goes (a forward declaration comes
  if uses has one above the body). Nil, and why not. }
function changeVisibility(const t: string; const names, uses_: TPtrList; public_: boolean;
                          var edits: TPtrList; var why: string): boolean;
{ move a routine (its headings' names at names in src) to the unit dest: the
  body and its comments leave src with its other headings; dest gets the
  heading in its interface and the body at the end of its implementation.
  False, and why not. }
function moveRoutine(const src: string; const names: TPtrList; const dest: string;
                     var srcEdits, destEdits: TPtrList; var why: string): boolean;

implementation

const
  tkIdent = 0;
  tkSym = 1;
  tkStr = 2;
  tkNum = 3;

type
  PTok = ^TTok;
  TTok = record
    kind, b, e: longint;
    s: string; { an identifier in lower case; a symbol }
  end;

  { a routine's heading, from its first word (generic, class or its keyword)
    to the ';' after its last directive }
  PHeading = ^THeading;
  THeading = record
    valid: boolean;
    b, e: longint;
    sigEnd: longint;         { the end of the result type, the parameters or the name }
    nameB, nameE: longint;   { the name, qualified, with generic arguments }
    nParts: longint;         { the parts of the name }
    owner: string;           { the parts before the last, lower case, '.' between }
    last: string;            { the last part, lower case }
    lastText: string;        { the last part as written }
    lastB: longint;          { where it starts (its generic parameters go up to nameE) }
    nextTok: longint;        { the token after it }
    isAbstract, isExternal, isForward: boolean;
    isVirtual, isOverride: boolean; { virtual or dynamic; override }
    needsBody: boolean;
    key: string;             { the parameters' modes and types: tells overloads apart }
    params: string;          { the parameters' names as written, ', ' between }
    kind: string;            { function, procedure, constructor, destructor }
    section: string;         { a method: its visibility section, '' the default }
    defaults: TPtrList;      { PTextEdit: default values, to leave out of a body }
  end;

  PTypeDecl = ^TTypeDecl;
  TTypeDecl = record
    name, low: string;
    kind: string;    { class, object, record, type (a helper), interface, dispinterface }
    text: string;    { the text it is in }
    b, e: longint;   { from its name to after its end }
    endTok: longint; { where its end is }
    methods: TPtrList; { PHeading }
    heritage: TPtrList; { PName: the names in its parentheses, lower case }
    section: string;    { its last visibility section (strict private: private), or '' }
    sectionAt: longint; { where that starts }
  end;

  PBody = ^TBody;
  TBody = record
    h: PHeading;
    e: longint; { after its end; }
  end;

var
  gT: string;
  gToks: TPtrList;
  gN: longint;
  gSkip: longint; { in a branch left out: the conditionals open in it }
  gSkipFrom: longint;
  gSkipped: TPtrList; { PTextEdit: the branches left out, from else to after endif }
  gAllBranches: boolean; { read every branch of a conditional section }
  gTypes, gBodies: TPtrList;
  gAnchor: longint;   { where bodies go when the type has none, or -1 }
  gLastBody: longint; { the end of the last routine body before it }
  gMainBegin: longint; { bodyEnd: the token of the routine's own block, or -1 }

{ --- characters and tokens --- }

function chAt(i: longint): char;
begin
  if (i < 0) or (i >= length(gT)) then
    exit(#0);
  chAt := gT[i + 1];
end;

function isLetter(c: char): boolean;
begin
  isLetter := ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or (c = '_');
end;

function isDigit(c: char): boolean;
begin
  isDigit := (c >= '0') and (c <= '9');
end;

function isWordChr(c: char): boolean;
begin
  isWordChr := isLetter(c) or isDigit(c);
end;

function isBlank(c: char): boolean;
begin
  isBlank := (c = ' ') or (c = #9) or (c = #10) or (c = #13) or (c = #11) or (c = #12);
end;

{ the offset of the first c at or after from, or -1 }
function charFrom(c: char; from: longint): longint;
var
  i: longint;
begin
  for i := from to length(gT) - 1 do
    if gT[i + 1] = c then
      exit(i);
  charFrom := -1;
end;

{ the offset of the first star-and-parenthesis at or after from, or -1 }
function closeFrom(from: longint): longint;
var
  i: longint;
begin
  for i := from to length(gT) - 2 do
    if (gT[i + 1] = '*') and (gT[i + 2] = ')') then
      exit(i);
  closeFrom := -1;
end;

procedure addTok(k, b, e: longint; const s: string);
var
  p: PTok;
begin
  if gSkip > 0 then
    exit;
  p := PTok(arenaAlloc(sizeof(TTok)));
  p^.kind := k;
  p^.b := b;
  p^.e := e;
  p^.s := s;
  listAdd(gToks, p);
end;

function newEdit(b, e: longint; const s: string): PTextEdit;
var
  p: PTextEdit;
begin
  p := PTextEdit(arenaAlloc(sizeof(TTextEdit)));
  p^.b := b;
  p^.e := e;
  p^.newText := s;
  newEdit := p;
end;

{ a directive at i, the start of a comment that ends before close: of a
  conditional section only the first branch is read, the others usually
  repeat its structure }
procedure directive(i, close: longint);
var
  j: longint;
  d: string;
begin
  j := i + 2;
  while isWordChr(chAt(j)) do
    j := j + 1;
  d := lowerStr(copy(gT, i + 3, j - i - 2));
  if (d = 'ifdef') or (d = 'ifndef') or (d = 'if') or (d = 'ifopt') then
  begin
    if gSkip > 0 then
      gSkip := gSkip + 1;
  end
  else if (d = 'else') or (d = 'elseif') then
  begin
    if gSkip = 0 then
    begin
      gSkip := 1;
      gSkipFrom := i;
    end;
  end
  else if (d = 'endif') or (d = 'ifend') then
  begin
    if gSkip > 0 then
    begin
      gSkip := gSkip - 1;
      if gSkip = 0 then
        listAdd(gSkipped, newEdit(gSkipFrom, close, ''));
    end;
  end;
end;

{ Does the > of a `>=` after the tokens read end type parameters or arguments
  (generic TList<T>=class)? It is then two symbols. }
function typeListEnds: boolean;
var
  i, depth: longint;
  x: PTok;
begin
  typeListEnds := false;
  depth := 1;
  i := gToks.count;
  while (i > 0) and (depth > 0) do
  begin
    i := i - 1;
    x := PTok(listGet(gToks, i));
    if x^.s = '>' then
      depth := depth + 1
    else if x^.s = '<' then
      depth := depth - 1
    else if (x^.kind <> tkIdent) and (x^.s <> ',') and (x^.s <> ';') and
            (x^.s <> ':') and (x^.s <> '.') then
      exit;
  end;
  { the name before the <, and what is before it }
  i := i - 1;
  if (i < 1) or (PTok(listGet(gToks, i))^.kind <> tkIdent) then
    exit;
  while (i >= 2) and (PTok(listGet(gToks, i - 1))^.s = '.') and
        (PTok(listGet(gToks, i - 2))^.kind = tkIdent) do
    i := i - 2;
  if i < 1 then
    exit;
  x := PTok(listGet(gToks, i - 1));
  typeListEnds := (x^.s = 'generic') or (x^.s = 'function') or
                  (x^.s = 'procedure') or (x^.s = 'specialize');
end;

{ A word that opens or closes something in the scanner below }
function isBlockWord(const w: string): boolean;
begin
  isBlockWord := (w = 'begin') or (w = 'end') or (w = 'case') or (w = 'try') or
    (w = 'asm') or (w = 'record') or (w = 'object') or (w = 'class') or
    (w = 'interface') or (w = 'repeat') or (w = 'until');
end;

procedure tokenize;
var
  s: string;
  i, n, b, j, w: longint;
  c: char;
  two: string;
begin
  listInit(gToks);
  listInit(gSkipped);
  gSkip := 0;
  n := length(gT);
  i := byteOrderMarkOf(gT);
  while i < n do
  begin
    c := chAt(i);
    if isBlank(c) then
    begin
      i := i + 1;
      continue;
    end;
    if c = '{' then
    begin
      j := charFrom('}', i);
      if (chAt(i + 1) = '$') and not gAllBranches then
      begin
        if j < 0 then
          directive(i, n)
        else
          directive(i, j + 1);
      end;
      if j < 0 then i := n else i := j + 1;
      continue;
    end;
    if (c = '(') and (chAt(i + 1) = '*') then
    begin
      j := closeFrom(i + 2);
      if j < 0 then i := n else i := j + 2;
      continue;
    end;
    if (c = '/') and (chAt(i + 1) = '/') then
    begin
      j := charFrom(#10, i);
      if j < 0 then i := n else i := j;
      continue;
    end;
    b := i;
    if (c = '''') or (c = '#') then { a string, with the characters (#13) next to it }
    begin
      while (i < n) and ((chAt(i) = '''') or (chAt(i) = '#')) do
      begin
        i := i + 1;
        if chAt(i - 1) = '#' then
        begin
          while (i < n) and (isWordChr(chAt(i)) or (chAt(i) = '$')) do
            i := i + 1;
        end
        else
        begin
          while (i < n) and (chAt(i) <> '''') and (chAt(i) <> #10) do
            i := i + 1;
          if (i < n) and (chAt(i) = '''') then
            i := i + 1;
        end;
      end;
      addTok(tkStr, b, i, '');
      continue;
    end;
    if (c = '`') or (((c = 'r') or (c = 'R')) and (chAt(i + 1) = '`')) then { a template string }
    begin
      if c = '`' then
        j := charFrom('`', i + 1)
      else
        j := charFrom('`', i + 2);
      if j < 0 then i := n else i := j + 1;
      addTok(tkStr, b, i, '');
      continue;
    end;
    if isLetter(c) or ((c = '&') and isLetter(chAt(i + 1))) then
    begin
      i := i + 1;
      while (i < n) and isWordChr(chAt(i)) do
        i := i + 1;
      w := b;
      if c = '&' then
        w := b + 1;
      s := lowerStr(copy(gT, w + 1, i - w));
      { @end in an asm block is a label }
      if (b > 0) and (chAt(b - 1) = '@') and isBlockWord(s) then
        s := '@' + s;
      addTok(tkIdent, b, i, s);
      continue;
    end;
    if isDigit(c) or (c = '$') or (c = '%') or (c = '&') then
    begin
      i := i + 1;
      while (i < n) and (isWordChr(chAt(i)) or ((chAt(i) = '.') and isDigit(chAt(i + 1))) or
                         (((chAt(i) = '+') or (chAt(i) = '-')) and
                          ((chAt(i - 1) = 'e') or (chAt(i - 1) = 'E')))) do
        i := i + 1;
      addTok(tkNum, b, i, '');
      continue;
    end;
    two := copy(gT, i + 1, 2);
    if (two = '>=') and typeListEnds then
      two := '>';
    if (two = ':=') or (two = '<=') or (two = '>=') or (two = '<>') or (two = '..') or (two = '**') then
    begin
      addTok(tkSym, b, i + 2, two);
      i := i + 2;
    end
    else
    begin
      addTok(tkSym, b, i + 1, c);
      i := i + 1;
    end;
  end;
  gN := gToks.count;
end;

function tok(i: longint): PTok;
begin
  tok := PTok(listGet(gToks, i));
end;

function tokIs(i: longint; const s: string): boolean;
begin
  if (i < 0) or (i >= gN) then
    exit(false);
  tokIs := tok(i)^.s = s;
end;

function isIdent(i: longint): boolean;
begin
  isIdent := (i >= 0) and (i < gN) and (tok(i)^.kind = tkIdent);
end;

function tokText(i: longint): string;
begin
  tokText := copy(gT, tok(i)^.b + 1, tok(i)^.e - tok(i)^.b);
end;

function isDirective(const s: string): boolean;
begin
  isDirective := (s = 'virtual') or (s = 'dynamic') or (s = 'override') or (s = 'abstract') or
    (s = 'reintroduce') or (s = 'overload') or (s = 'static') or (s = 'inline') or
    (s = 'final') or (s = 'message') or (s = 'cdecl') or (s = 'stdcall') or (s = 'register') or
    (s = 'pascal') or (s = 'safecall') or (s = 'cppdecl') or (s = 'winapi') or
    (s = 'deprecated') or (s = 'platform') or (s = 'experimental') or (s = 'unimplemented') or
    (s = 'external') or (s = 'forward') or (s = 'assembler') or (s = 'nostackframe') or
    (s = 'noreturn') or (s = 'varargs') or (s = 'export') or (s = 'iocheck') or
    (s = 'vectorcall') or (s = 'mwpascal') or (s = 'compiletime') or (s = 'rtlproc') or
    (s = 'ms_abi_default') or (s = 'sysv_abi_default');
end;

function isRoutineWord(const s: string): boolean;
begin
  isRoutineWord := (s = 'procedure') or (s = 'function') or (s = 'constructor') or
    (s = 'destructor') or (s = 'operator');
end;

{ A routine heading starts at token i (not a procedural type, after ':', '=',
  'of' or 'to'). }
function routineAt(i: longint): boolean;
begin
  if not isIdent(i) then
    exit(false);
  if tokIs(i - 1, ':') or tokIs(i - 1, '=') or tokIs(i - 1, 'of') or tokIs(i - 1, 'to') then
    exit(false);
  if tok(i)^.s = 'class' then
    exit(isIdent(i + 1) and isRoutineWord(tok(i + 1)^.s));
  routineAt := isRoutineWord(tok(i)^.s);
end;

{ past the brackets that open at token i: ( and [, and < when angle }
function skipBrackets(i: longint; angle: boolean): longint;
var
  depth: longint;
  s: string;
begin
  depth := 0;
  while i < gN do
  begin
    s := tok(i)^.s;
    if (s = '(') or (s = '[') or (angle and (s = '<')) then
      depth := depth + 1
    else if (s = ')') or (s = ']') or (angle and (s = '>')) then
      depth := depth - 1;
    if depth = 0 then
      exit(i + 1);
    i := i + 1;
  end;
  skipBrackets := gN;
end;

{ the parameters between tokens b and e: their key and default values }
procedure parameters(b, e: longint; h: PHeading);
var
  i, g, depth, names, k, typeEnd: longint;
  mode, ty, piece: string;
begin
  i := b;
  while i < e do
  begin
    g := i; { a group: [mode] names [: type [= default]] }
    depth := 0;
    while (g < e) and not ((depth = 0) and tokIs(g, ';')) do
    begin
      if tokIs(g, '(') or tokIs(g, '[') then
        depth := depth + 1
      else if tokIs(g, ')') or tokIs(g, ']') then
        depth := depth - 1;
      g := g + 1;
    end;
    mode := '';
    if tokIs(i, 'var') or tokIs(i, 'const') or tokIs(i, 'out') or tokIs(i, 'constref') then
    begin
      mode := tok(i)^.s;
      i := i + 1;
    end;
    names := 0;
    while (i < g) and not tokIs(i, ':') do
    begin
      if isIdent(i) then
      begin
        names := names + 1;
        if h^.params <> '' then
          h^.params := h^.params + ', ';
        h^.params := h^.params + tokText(i);
      end;
      i := i + 1;
    end;
    ty := '';
    if tokIs(i, ':') then
    begin
      typeEnd := 0;
      depth := 0;
      i := i + 1;
      while i < g do
      begin
        if tokIs(i, '(') or tokIs(i, '[') then
          depth := depth + 1
        else if tokIs(i, ')') or tokIs(i, ']') then
          depth := depth - 1
        else if (depth = 0) and tokIs(i, '=') then
        begin
          listAdd(h^.defaults, newEdit(typeEnd, tok(g - 1)^.e, ''));
          break;
        end;
        if (tok(i)^.kind = tkIdent) or (tok(i)^.kind = tkSym) then
          piece := tok(i)^.s
        else
          piece := tokText(i);
        if ty = '' then
          ty := piece
        else
          ty := ty + ' ' + piece;
        typeEnd := tok(i)^.e;
        i := i + 1;
      end;
    end;
    for k := 1 to names do
      h^.key := h^.key + mode + ' ' + ty + ',';
    i := g + 1;
  end;
end;

function heading(i: longint): PHeading;
var
  h: PHeading;
  p: PTok;
  close_, depth: longint;
  s: string;
begin
  h := PHeading(arenaAlloc(sizeof(THeading)));
  listInit(h^.defaults);
  heading := h;
  h^.b := tok(i)^.b;
  if (i > 0) and tokIs(i - 1, 'generic') then
    h^.b := tok(i - 1)^.b;
  if tokIs(i, 'class') then
    i := i + 1;
  if i < gN then
    h^.kind := tok(i)^.s;
  i := i + 1; { the keyword }
  while i < gN do
  begin
    p := tok(i);
    if (p^.kind = tkStr) or (p^.s = '(') or (p^.s = ';') or (p^.s = ':') then
      break;
    if h^.nParts = 0 then
      h^.nameB := p^.b
    else if h^.owner = '' then
      h^.owner := h^.last
    else
      h^.owner := h^.owner + '.' + h^.last;
    h^.nParts := h^.nParts + 1;
    h^.last := p^.s;
    h^.lastText := tokText(i);
    h^.lastB := p^.b;
    h^.nameE := p^.e;
    i := i + 1;
    if (p^.kind = tkIdent) and tokIs(i, '<') then { generic arguments }
    begin
      i := skipBrackets(i, true);
      h^.nameE := tok(i - 1)^.e;
    end;
    if not tokIs(i, '.') then
      break;
    i := i + 1;
  end;
  if h^.nParts = 0 then
    exit;
  h^.sigEnd := h^.nameE;
  if tokIs(i, '(') then
  begin
    close_ := skipBrackets(i, false);
    parameters(i + 1, close_ - 1, h);
    i := close_;
    h^.sigEnd := tok(i - 1)^.e;
  end;
  if tokIs(i, ':') then { the result type }
  begin
    depth := 0;
    i := i + 1;
    while i < gN do
    begin
      s := tok(i)^.s;
      if (s = '(') or (s = '[') or (s = '<') then
        depth := depth + 1
      else if (s = ')') or (s = ']') or (s = '>') then
        depth := depth - 1
      else if (depth <= 0) and ((s = ';') or (s = '=') or isRoutineWord(s) or (s = 'begin')) then
        break;
      h^.sigEnd := tok(i)^.e;
      i := i + 1;
    end;
  end;
  if not tokIs(i, ';') then { not a heading: on to the next ';' }
  begin
    while (i < gN) and not tokIs(i, ';') do
      i := i + 1;
    h^.nextTok := i + 1;
    exit;
  end;
  h^.e := tok(i)^.e;
  i := i + 1;
  while isIdent(i) and isDirective(tok(i)^.s) do
  begin
    h^.isAbstract := h^.isAbstract or (tok(i)^.s = 'abstract');
    h^.isExternal := h^.isExternal or (tok(i)^.s = 'external');
    h^.isForward := h^.isForward or (tok(i)^.s = 'forward');
    h^.isVirtual := h^.isVirtual or (tok(i)^.s = 'virtual') or (tok(i)^.s = 'dynamic');
    h^.isOverride := h^.isOverride or (tok(i)^.s = 'override');
    depth := 0;
    while i < gN do
    begin
      if tokIs(i, '(') or tokIs(i, '[') then
        depth := depth + 1
      else if tokIs(i, ')') or tokIs(i, ']') then
        depth := depth - 1
      else if (depth <= 0) and tokIs(i, ';') then
        break;
      i := i + 1;
    end;
    if i < gN then
    begin
      h^.e := tok(i)^.e;
      i := i + 1;
    end;
  end;
  h^.nextTok := i;
  h^.valid := true;
end;

function maxOf(a, b: longint): longint;
begin
  if a > b then
    exit(a);
  maxOf := b;
end;

{ A type with members, closed by end, opens at token i: a record, an
  object, a union, a class or interface type (not class; or class of). }
function opensType(i: longint): boolean;
var
  s: string;
  j: longint;
begin
  if not isIdent(i) then
    exit(false);
  s := tok(i)^.s;
  if (s = 'record') or (s = 'object') then
    exit(true);
  if s = 'union' then
    exit((tokIs(i - 1, '=') or tokIs(i - 1, ':')) and isIdent(i + 1));
  if s = 'type' then
    exit(tokIs(i - 1, '=') and tokIs(i + 1, 'helper'));
  if ((s <> 'class') and (s <> 'interface')) or not tokIs(i - 1, '=') or tokIs(i + 1, 'of') then
    exit(false);
  j := i + 1;
  if tokIs(j, '(') then
    j := skipBrackets(j, false); { class(TBase); }
  opensType := not tokIs(j, ';');
end;

{ A statement block of p3's closed by end opens at token i: unsafe, scope,
  checked or unchecked (not reserved words: where a statement starts,
  followed by a word that is not an operator). }
function opensBlock(i: longint): boolean;
var
  s, nx: string;
begin
  s := tok(i)^.s;
  if (s <> 'unsafe') and (s <> 'scope') and (s <> 'checked') and (s <> 'unchecked') then
    exit(false);
  if not ((i = 0) or tokIs(i - 1, ';') or tokIs(i - 1, 'begin') or tokIs(i - 1, 'do') or
          tokIs(i - 1, 'then') or tokIs(i - 1, 'else') or tokIs(i - 1, 'repeat') or
          tokIs(i - 1, 'try') or tokIs(i - 1, 'finally') or tokIs(i - 1, 'except') or
          tokIs(i - 1, ':')) then
    exit(false);
  if not isIdent(i + 1) then
    exit(false);
  nx := tok(i + 1)^.s;
  opensBlock := not ((nx = 'and') or (nx = 'or') or (nx = 'xor') or (nx = 'div') or
    (nx = 'mod') or (nx = 'shl') or (nx = 'shr') or (nx = 'in') or (nx = 'is') or
    (nx = 'as') or (nx = 'then') or (nx = 'do') or (nx = 'of') or (nx = 'else') or
    (nx = 'to') or (nx = 'downto') or (nx = 'until'));
end;

function nameText(i: longint): string;
var
  w: string;
begin
  w := tokText(i);
  if copy(w, 1, 1) = '&' then
    w := copy(w, 2, length(w));
  nameText := w;
end;

{ a unit's name (dotted parts joined) from token i; i moves past it }
function dottedName(var i: longint): string;
var
  r: string;
begin
  r := '';
  while isIdent(i) do
  begin
    r := r + nameText(i);
    i := i + 1;
    if not tokIs(i, '.') or not isIdent(i + 1) then
      break;
    r := r + '.';
    i := i + 1;
  end;
  dottedName := r;
end;

{ The type declaration whose name is token i: a class, object, record (or,
  not collected, an interface) with members; i moves past it. }
function typeDecl(var i: longint; d: PTypeDecl; var collect: boolean): boolean;
var
  j, depth, close_, k, p: longint;
  kind, s, nm: string;
  h: PHeading;
begin
  typeDecl := false;
  j := i + 1;
  if tokIs(j, '<') then
    j := skipBrackets(j, true);
  if tokIs(j, 'where') then { constraints: to the '=' of the type }
    while (j < gN) and not (tokIs(j, '=') and isIdent(j + 1) and
                            (tokIs(j + 1, 'class') or tokIs(j + 1, 'object') or
                             tokIs(j + 1, 'record') or tokIs(j + 1, 'interface') or
                             tokIs(j + 1, 'packed') or tokIs(j + 1, 'type'))) do
      j := j + 1;
  if not tokIs(j, '=') then
    exit;
  j := j + 1;
  if tokIs(j, 'packed') then
    j := j + 1;
  if not isIdent(j) then
    exit;
  kind := tok(j)^.s;
  if not ((kind = 'type') and tokIs(j + 1, 'helper')) and { type helper for T }
     (kind <> 'class') and (kind <> 'object') and (kind <> 'record') and (kind <> 'interface') and
     (kind <> 'dispinterface') then
    exit;
  collect := (kind <> 'interface') and (kind <> 'dispinterface');
  d^.kind := kind;
  listInit(d^.heritage);
  j := j + 1;
  if tokIs(j, ';') or tokIs(j, 'of') then
    exit; { a forward declaration, a class reference }
  if tokIs(j, 'helper') then
  begin
    j := j + 1;
    if tokIs(j, '(') then
      j := skipBrackets(j, false);
    if tokIs(j, 'for') then { the type, perhaps qualified }
    begin
      j := j + 2;
      while tokIs(j, '.') and isIdent(j + 1) do
        j := j + 2;
    end;
  end;
  if tokIs(j, 'abstract') or tokIs(j, 'sealed') then
    j := j + 1;
  if tokIs(j, '(') then
  begin
    close_ := skipBrackets(j, false);
    k := j + 1;
    while k + 1 < close_ do { a name after ( or , }
    begin
      if tokIs(k - 1, '(') or tokIs(k - 1, ',') then
      begin
        p := k;
        if tokIs(k, 'specialize') then
          p := k + 1;
        nm := dottedName(p);
        if nm <> '' then
          listAdd(d^.heritage, intern(lowerStr(nm)));
      end;
      k := k + 1;
    end;
    j := close_;
  end;
  if tokIs(j, ';') then
    exit; { class(TBase); has no members }
  d^.name := tokText(i);
  d^.low := tok(i)^.s;
  d^.b := tok(i)^.b;
  d^.text := gT;
  d^.section := '';
  d^.sectionAt := 0;
  listInit(d^.methods);
  depth := 1;
  while j < gN do
  begin
    s := tok(j)^.s;
    if s = 'end' then
    begin
      depth := depth - 1;
      if depth = 0 then
      begin
        d^.endTok := tok(j)^.b;
        d^.e := tok(j)^.e;
        i := j + 1;
        exit(true);
      end;
    end
    else if (tok(j)^.kind = tkIdent) and opensType(j) then
      depth := depth + 1
    else if (depth = 1) and ((s = 'private') or (s = 'protected') or (s = 'public') or
                             (s = 'published') or
                             ((s = 'strict') and (tokIs(j + 1, 'private') or
                                                  tokIs(j + 1, 'protected')))) then
    begin
      d^.sectionAt := tok(j)^.b;
      if s = 'strict' then
      begin
        d^.section := tok(j + 1)^.s;
        j := j + 1;
      end
      else
        d^.section := s;
    end
    else if (depth = 1) and routineAt(j) then
    begin
      h := heading(j);
      j := maxOf(h^.nextTok, j + 1);
      if h^.valid and (h^.nParts = 1) then
      begin
        h^.needsBody := not h^.isAbstract and not h^.isExternal;
        h^.section := d^.section;
        listAdd(d^.methods, h);
      end;
      continue;
    end;
    j := j + 1;
  end;
end;

{ Past a routine's body, from the token after its heading: its local
  declarations and routines, then the block. The end of its end; }
function bodyEnd(var i: longint): longint;
var
  st, s: string;
  top: char;
  pending: longint; { local routines whose block is to come }
  h: PHeading;
  e, nextB, k: longint;
  sk: PTextEdit;
begin
  st := '';
  pending := 0;
  gMainBegin := -1;
  while i < gN do
  begin
    if (st = '') and routineAt(i) then
    begin
      h := heading(i);
      i := maxOf(h^.nextTok, i + 1);
      if h^.valid and not h^.isForward and not h^.isExternal then
        pending := pending + 1;
      continue;
    end;
    if tok(i)^.kind <> tkIdent then
    begin
      i := i + 1;
      continue;
    end;
    s := tok(i)^.s;
    if (s = 'begin') or (s = 'asm') or (s = 'try') or opensBlock(i) then
    begin
      if (st = '') and (pending = 0) then
        gMainBegin := i;
      st := st + 'b';
    end
    else if s = 'case' then
    begin
      if (st = '') or (st[length(st)] <> 'r') then
        st := st + 'b';
    end
    else if opensType(i) then
      st := st + 'r'
    else if (s = 'end') and (st <> '') then
    begin
      top := st[length(st)];
      st := copy(st, 1, length(st) - 1);
      if (st = '') and (top = 'b') then
      begin
        if pending > 0 then
          pending := pending - 1
        else
        begin
          e := tok(i)^.e;
          i := i + 1;
          if tokIs(i, ';') then
          begin
            e := tok(i)^.e;
            i := i + 1;
          end;
          { a body in a conditional section: the other branches with it }
          if i < gN then
            nextB := tok(i)^.b
          else
            nextB := length(gT);
          for k := 0 to gSkipped.count - 1 do
          begin
            sk := PTextEdit(listGet(gSkipped, k));
            if (sk^.b >= e) and (sk^.b < nextB) then
              e := maxOf(e, sk^.e);
          end;
          exit(e);
        end;
      end;
    end;
    i := i + 1;
  end;
  bodyEnd := length(gT);
end;

procedure scan(const t: string);
var
  isUnit, inImpl, isLast, collect: boolean;
  i, depth: longint;
  s: string;
  d: PTypeDecl;
  h: PHeading;
  bd: PBody;
begin
  gT := t;
  tokenize;
  listInit(gTypes);
  listInit(gBodies);
  gAnchor := -1;
  gLastBody := 0;
  isUnit := tokIs(0, 'unit');
  inImpl := not isUnit;
  i := 0;
  while i < gN do
  begin
    if tok(i)^.kind <> tkIdent then
    begin
      i := i + 1;
      continue;
    end;
    s := tok(i)^.s;
    if isUnit and (s = 'implementation') then
      inImpl := true;
    isLast := (s = 'end') and tokIs(i + 1, '.');
    if inImpl and (isLast or (isUnit and ((s = 'initialization') or (s = 'finalization') or
                                          (s = 'begin'))) or
                   (not isUnit and (s = 'begin'))) then
    begin
      gAnchor := tok(i)^.b;
      break;
    end;
    d := PTypeDecl(arenaAlloc(sizeof(TTypeDecl)));
    collect := false;
    if typeDecl(i, d, collect) then
    begin
      listAdd(gTypes, d); { (interfaces too) }
      continue;
    end;
    if opensType(i) then { a record type elsewhere: to its end }
    begin
      depth := 0;
      while i < gN do
      begin
        if opensType(i) then
          depth := depth + 1
        else if tokIs(i, 'end') then
        begin
          depth := depth - 1;
          if depth <= 0 then
            break;
        end;
        i := i + 1;
      end;
      i := i + 1;
      continue;
    end;
    if routineAt(i) then
    begin
      h := heading(i);
      i := maxOf(h^.nextTok, i + 1);
      if not h^.valid or (isUnit and not inImpl) or h^.isForward or h^.isExternal then
        continue;
      bd := PBody(arenaAlloc(sizeof(TBody)));
      bd^.e := bodyEnd(i);
      gLastBody := bd^.e;
      if h^.nParts >= 2 then
      begin
        bd^.h := h;
        listAdd(gBodies, bd);
      end;
      continue;
    end;
    i := i + 1;
  end;
end;

{ s with its line ends as CR LF }
function crlf(const s: string): string;
var
  r: string;
  k: longint;
begin
  r := '';
  for k := 1 to length(s) do
    if s[k] = #10 then
      r := r + #13#10
    else if s[k] <> #13 then
      r := r + s[k];
  crlf := r;
end;

{ --- units and uses --- }

{ a name as written (without the & of an escaped keyword) }
{ past a declaration from token i: to its ';' (outside brackets and the
  members of a record or class type) }
function declEnd(i: longint): longint;
var
  depth, d: longint;
begin
  depth := 0;
  while i < gN do
  begin
    if opensType(i) then
    begin
      d := 0;
      while i < gN do
      begin
        if opensType(i) then
          d := d + 1
        else if tokIs(i, 'end') then
        begin
          d := d - 1;
          if d = 0 then
            break;
        end;
        i := i + 1;
      end;
    end
    else if tokIs(i, '(') or tokIs(i, '[') then
      depth := depth + 1
    else if tokIs(i, ')') or tokIs(i, ']') then
      depth := depth - 1
    else if (depth <= 0) and tokIs(i, ';') then
      exit(i + 1);
    i := i + 1;
  end;
  declEnd := gN;
end;

procedure tokensOf(const t: string; all: boolean);
begin
  gT := t;
  gAllBranches := all;
  tokenize;
  gAllBranches := false;
end;

function scanUnitInterface(const t: string): PUnitInterface;
var
  r: PUnitInterface;
  i, j, k, e, nNames: longint;
  mode, s: string;
  h: PHeading;
begin
  r := PUnitInterface(arenaAlloc(sizeof(TUnitInterface)));
  listInit(r^.names);
  r^.kinds := '';
  r^.name := '';
  scanUnitInterface := r;
  tokensOf(t, true); { every branch of a conditional section: a name too many does no harm }
  if not tokIs(0, 'unit') then
    exit;
  i := 1;
  r^.name := dottedName(i);
  while (i < gN) and not tokIs(i, 'interface') do
    i := i + 1;
  mode := '';
  while (i < gN) and not tokIs(i, 'implementation') do
  begin
    if tok(i)^.kind <> tkIdent then
    begin
      i := i + 1;
      continue;
    end;
    s := tok(i)^.s;
    if (s = 'type') or (s = 'const') or (s = 'var') or (s = 'threadvar') or (s = 'resourcestring') then
    begin
      mode := s;
      i := i + 1;
      continue;
    end;
    if s = 'uses' then
    begin
      i := declEnd(i);
      continue;
    end;
    if routineAt(i) then
    begin
      h := heading(i);
      if h^.valid and (h^.nParts = 1) and isLetter(h^.lastText[1]) then
      begin
        listAdd(r^.names, intern(h^.lastText));
        r^.kinds := r^.kinds + 'r';
      end;
      i := maxOf(h^.nextTok, i + 1);
      continue;
    end;
    if (s = 'generic') or (mode = '') then
    begin
      i := i + 1;
      continue;
    end;
    { names [<generic parameters>] '=' or ':' }
    j := i + 1;
    nNames := 1; { at i, i + 2, ... }
    while tokIs(j, ',') and isIdent(j + 1) do
    begin
      nNames := nNames + 1;
      j := j + 2;
    end;
    if tokIs(j, '<') then
      j := skipBrackets(j, true);
    if not tokIs(j, '=') and not tokIs(j, ':') then
    begin
      i := i + 1;
      continue;
    end;
    for k := 0 to nNames - 1 do
    begin
      listAdd(r^.names, intern(nameText(i + 2 * k)));
      if mode = 'type' then
        r^.kinds := r^.kinds + 't'
      else if (mode = 'var') or (mode = 'threadvar') then
        r^.kinds := r^.kinds + 'v'
      else
        r^.kinds := r^.kinds + 'c';
    end;
    if (mode = 'type') and tokIs(j, '=') and tokIs(j + 1, '(') then { an enumeration's values }
    begin
      e := skipBrackets(j + 1, false);
      for k := j + 2 to e - 2 do
        if isIdent(k) and (tokIs(k - 1, '(') or tokIs(k - 1, ',')) then
        begin
          listAdd(r^.names, intern(nameText(k)));
          r^.kinds := r^.kinds + 'e';
        end;
    end;
    i := declEnd(j);
  end;
end;

function usedUnits(const t: string): string;
var
  r, name: string;
  i: longint;
begin
  tokensOf(t, false);
  r := '|';
  i := 0;
  while i < gN do
  begin
    if not tokIs(i, 'uses') then
    begin
      i := i + 1;
      continue;
    end;
    i := i + 1;
    while (i < gN) and not tokIs(i, ';') do
    begin
      name := dottedName(i);
      if name = '' then
        i := i + 1
      else
        r := r + withoutUnitScope(lowerStr(name)) + '|';
      while (i < gN) and not tokIs(i, ',') and not tokIs(i, ';') do { in 'file' }
        i := i + 1;
      if tokIs(i, ',') then
        i := i + 1;
    end;
    i := i + 1;
  end;
  usedUnits := r;
end;

function addToUses(const t: string; offset: longint; const unitName: string): PTextEdit;
var
  s, i, intf, impl, e, at: longint;
  ed: PTextEdit;
begin
  addToUses := nil;
  tokensOf(t, false);
  { the token after the section's start: a program's heading, a unit's
    interface or implementation }
  s := 0;
  if tokIs(0, 'unit') then
  begin
    intf := 0;
    impl := 0;
    for i := 1 to gN - 1 do
    begin
      if (intf = 0) and tokIs(i, 'interface') and tokIs(i - 1, ';') then
        intf := i;
      if tokIs(i, 'implementation') then
      begin
        impl := i;
        break;
      end;
    end;
    if (impl > 0) and (offset >= tok(impl)^.b) then
      s := impl
    else
      s := intf;
    if s = 0 then
      exit;
    s := s + 1;
  end
  else if tokIs(0, 'program') or tokIs(0, 'library') then
  begin
    while (s < gN) and not tokIs(s, ';') do
      s := s + 1;
    if s >= gN then
      exit;
    s := s + 1;
  end;
  if tokIs(s, 'uses') then { at the end of the clause }
  begin
    e := s;
    while (e < gN) and not tokIs(e, ';') do
      e := e + 1;
    if e >= gN then
      exit;
    ed := newEdit(tok(e)^.b, tok(e)^.b, ', ' + unitName);
  end
  else if s = 0 then
    ed := newEdit(byteOrderMarkOf(gT), byteOrderMarkOf(gT), 'uses ' + unitName + ';'#10#10)
  else
  begin
    at := tok(s - 1)^.e;
    ed := newEdit(at, at, #10#10'uses ' + unitName + ';');
  end;
  if pos(#13#10, gT) > 0 then
    ed^.newText := crlf(ed^.newText);
  addToUses := ed;
end;

{ --- organising uses --- }

type
  PClause = ^TClause;
  TClause = record
    usesTok, semiTok: longint;
    firsts, lasts: array of longint; { each unit: its first and last token }
    names: TPtrList;                 { PName, lower case }
    count: longint;
    plain: boolean;                  { no comment or directive in it }
  end;

  PFlags = ^longint;

  PItem = ^TItem;
  TItem = record
    name, text: string;
  end;

procedure clausesOf(var cs: TPtrList);
var
  i, first: longint;
  name, inner: string;
  c: PClause;
begin
  listInit(cs);
  i := 0;
  while i < gN do
  begin
    if not tokIs(i, 'uses') then
    begin
      i := i + 1;
      continue;
    end;
    c := PClause(arenaAlloc(sizeof(TClause)));
    listInit(c^.names);
    c^.count := 0;
    setlength(c^.firsts, 8);
    setlength(c^.lasts, 8);
    c^.usesTok := i;
    i := i + 1;
    while (i < gN) and not tokIs(i, ';') do
    begin
      first := i;
      name := dottedName(i);
      while (i < gN) and not tokIs(i, ',') and not tokIs(i, ';') do
        i := i + 1;
      if name <> '' then
      begin
        if c^.count >= length(c^.firsts) then
        begin
          setlength(c^.firsts, 2 * c^.count);
          setlength(c^.lasts, 2 * c^.count);
        end;
        c^.firsts[c^.count] := first;
        c^.lasts[c^.count] := i - 1;
        c^.count := c^.count + 1;
        listAdd(c^.names, intern(withoutUnitScope(lowerStr(name))));
      end;
      if tokIs(i, ',') then
        i := i + 1;
    end;
    if i >= gN then
      break;
    c^.semiTok := i;
    inner := copy(gT, tok(c^.usesTok)^.e + 1, tok(i)^.b - tok(c^.usesTok)^.e);
    c^.plain := (pos('{', inner) = 0) and (pos('(*', inner) = 0) and (pos('//', inner) = 0);
    listAdd(cs, c);
    i := i + 1;
  end;
end;

function implAt: longint;
var
  i: longint;
begin
  implAt := -1;
  if not tokIs(0, 'unit') then
    exit;
  for i := 0 to gN - 1 do
    if tokIs(i, 'implementation') then
      exit(tok(i)^.b);
end;

function hasInitialization(const unitText: string): boolean;
begin
  scan(unitText);
  hasInitialization := (gAnchor >= 0) and (lowerStr(copy(gT, gAnchor + 1, 3)) <> 'end');
end;

procedure usesRanges(const t: string; var ranges: TPtrList);
var
  cs: TPtrList;
  k: longint;
  c: PClause;
begin
  tokensOf(t, false);
  clausesOf(cs);
  listInit(ranges);
  for k := 0 to cs.count - 1 do
  begin
    c := PClause(listGet(cs, k));
    listAdd(ranges, newEdit(tok(c^.usesTok)^.b, tok(c^.semiTok)^.e, ''));
  end;
  listFree(cs);
end;

function implementationAt(const t: string): longint;
begin
  tokensOf(t, false);
  implementationAt := implAt;
end;

procedure wordsUsed(const t: string; var words: TIntMap);
var
  cs: TPtrList;
  i, c, impl, id: longint;
  cl: PClause;
  f: PFlags;
begin
  tokensOf(t, true);
  mapInit(words);
  impl := implAt;
  clausesOf(cs);
  c := 0;
  for i := 0 to gN - 1 do
  begin
    while (c < cs.count) and (PClause(listGet(cs, c))^.semiTok < i) do
      c := c + 1;
    if c < cs.count then
    begin
      cl := PClause(listGet(cs, c));
      if (cl^.usesTok <= i) and (i <= cl^.semiTok) then
        continue;
    end;
    if tok(i)^.kind <> tkIdent then
      continue;
    id := intern(tok(i)^.s)^.id;
    f := PFlags(mapGet(words, id));
    if f = nil then
    begin
      f := PFlags(arenaAlloc(sizeof(longint)));
      f^ := 0;
      mapPut(words, id, f);
    end;
    if (impl < 0) or (tok(i)^.b < impl) then
      f^ := f^ or 1
    else
      f^ := f^ or 2;
  end;
  listFree(cs);
end;

function wordFlags(const words: TIntMap; const w: string): longint;
var
  f: PFlags;
begin
  f := PFlags(mapGet(words, intern(w)^.id));
  if f = nil then
    exit(0);
  wordFlags := f^;
end;

function findUse(const units: TPtrList; const name: string): PUnitUse;
var
  k: longint;
begin
  findUse := nil;
  for k := 0 to units.count - 1 do
    if PUnitUse(listGet(units, k))^.name = name then
      exit(PUnitUse(listGet(units, k)));
end;

function newItem(const name, text: string): PItem;
var
  it: PItem;
begin
  it := PItem(arenaAlloc(sizeof(TItem)));
  it^.name := name;
  it^.text := text;
  newItem := it;
end;

{ sorted where the order says nothing: every unit known, and no name the
  file uses declared by two of them }
function sortable(const l: TPtrList; const units: TPtrList; const words: TIntMap): boolean;
var
  k, j, id: longint;
  u: PUnitUse;
  counts: TIntMap;
  cnt: PFlags;
begin
  for k := 0 to l.count - 1 do
    if findUse(units, PItem(listGet(l, k))^.name) = nil then
      exit(false);
  mapInit(counts);
  for k := 0 to l.count - 1 do
  begin
    u := findUse(units, PItem(listGet(l, k))^.name);
    for j := 0 to u^.names.count - 1 do
    begin
      id := PName(listGet(u^.names, j))^.id;
      if not mapHas(words, id) then
        continue;
      cnt := PFlags(mapGet(counts, id));
      if cnt = nil then
      begin
        cnt := PFlags(arenaAlloc(sizeof(longint)));
        cnt^ := k + 1; { the unit that counted it }
        mapPut(counts, id, cnt);
      end
      else if cnt^ <> k + 1 then
        exit(false);
    end;
  end;
  sortable := true;
end;

{ stable insertion sort by name, any case }
procedure sortItems(var l: TPtrList);
var
  k, j: longint;
  x: pointer;
begin
  for k := 1 to l.count - 1 do
  begin
    j := k;
    while (j > 0) and (lowerStr(PItem(listGet(l, j - 1))^.name) > lowerStr(PItem(listGet(l, j))^.name)) do
    begin
      x := listGet(l, j - 1);
      listSet(l, j - 1, listGet(l, j));
      listSet(l, j, x);
      j := j - 1;
    end;
  end;
end;

procedure organiseUses(const t: string; const units: TPtrList; var edits: TPtrList);
var
  cs, moved: TPtrList;
  kept: array of TPtrList;
  words: TIntMap;
  impl, intf, imp, k, j, b, e, first: longint;
  isUnit, impPlain, same: boolean;
  c: PClause;
  u: PUnitUse;
  it: PItem;
  lead, sep, between, nt: string;
  ed, x: PTextEdit;
begin
  listInit(edits);
  wordsUsed(t, words);
  tokensOf(t, false);
  clausesOf(cs);
  impl := implAt;
  isUnit := impl >= 0;
  intf := -1;
  imp := -1;
  for k := 0 to cs.count - 1 do
  begin
    c := PClause(listGet(cs, k));
    if isUnit and (tok(c^.usesTok)^.b > impl) then
    begin
      if imp < 0 then
        imp := k;
    end
    else if intf < 0 then
      intf := k;
  end;
  setlength(kept, cs.count + 1);
  listInit(moved);
  impPlain := (imp < 0) or PClause(listGet(cs, imp))^.plain;
  for k := 0 to cs.count - 1 do
  begin
    c := PClause(listGet(cs, k));
    listInit(kept[k]);
    for j := 0 to c^.count - 1 do
    begin
      it := newItem(nameStr(PName(listGet(c^.names, j))),
                    copy(gT, tok(c^.firsts[j])^.b + 1, tok(c^.lasts[j])^.e - tok(c^.firsts[j])^.b));
      u := findUse(units, it^.name);
      if not c^.plain or (u = nil) then
        listAdd(kept[k], it)
      else if (u^.where = 0) and not u^.keep then
        { not used }
      else if isUnit and (k = intf) and (u^.where = 2) and impPlain then
        listAdd(moved, it)
      else
        listAdd(kept[k], it);
    end;
  end;
  if imp >= 0 then
    for j := 0 to moved.count - 1 do
      listAdd(kept[imp], listGet(moved, j));
  for k := 0 to cs.count - 1 do
  begin
    c := PClause(listGet(cs, k));
    if not c^.plain then
      continue;
    if sortable(kept[k], units, words) then
      sortItems(kept[k]);
    same := kept[k].count = c^.count;
    if same then
      for j := 0 to c^.count - 1 do
        if PItem(listGet(kept[k], j))^.name <> nameStr(PName(listGet(c^.names, j))) then
          same := false;
    if same then
      continue;
    b := tok(c^.usesTok)^.b;
    e := tok(c^.semiTok)^.e;
    if kept[k].count = 0 then { the clause goes, with the blank lines after it }
    begin
      while (e < length(gT)) and ((chAt(e) = ' ') or (chAt(e) = #9) or (chAt(e) = #13) or
                                  (chAt(e) = #10)) do
        e := e + 1;
      listAdd(edits, newEdit(b, e, ''));
      continue;
    end;
    { as it was written: what is between uses and the first unit, and
      between units }
    first := tok(c^.firsts[0])^.b;
    lead := copy(gT, tok(c^.usesTok)^.e + 1, first - tok(c^.usesTok)^.e);
    sep := ', ';
    if c^.count > 1 then
    begin
      between := copy(gT, tok(c^.lasts[0])^.e + 1, tok(c^.firsts[1])^.b - tok(c^.lasts[0])^.e);
      if pos(#10, between) > 0 then
        sep := between;
    end
    else if pos(#10, lead) > 0 then
    begin
      j := length(lead);
      while lead[j] <> #10 do
        j := j - 1;
      sep := ','#10 + copy(lead, j + 1, length(lead));
    end;
    nt := lead;
    for j := 0 to kept[k].count - 1 do
    begin
      if j > 0 then
        nt := nt + sep;
      nt := nt + PItem(listGet(kept[k], j))^.text;
    end;
    listAdd(edits, newEdit(tok(c^.usesTok)^.e, tok(c^.semiTok)^.b, nt));
  end;
  if (imp < 0) and (moved.count > 0) then { a clause for the implementation }
  begin
    sortItems(moved);
    nt := #10#10'uses ';
    for j := 0 to moved.count - 1 do
    begin
      if j > 0 then
        nt := nt + ', ';
      nt := nt + PItem(listGet(moved, j))^.text;
    end;
    listAdd(edits, newEdit(impl + 14, impl + 14, nt + ';'));
  end;
  { in order }
  for k := 1 to edits.count - 1 do
  begin
    j := k;
    while (j > 0) and (PTextEdit(listGet(edits, j - 1))^.b > PTextEdit(listGet(edits, j))^.b) do
    begin
      x := PTextEdit(listGet(edits, j - 1));
      listSet(edits, j - 1, listGet(edits, j));
      listSet(edits, j, x);
      j := j - 1;
    end;
  end;
  if pos(#13#10, gT) > 0 then
    for k := 0 to edits.count - 1 do
    begin
      ed := PTextEdit(listGet(edits, k));
      ed^.newText := crlf(ed^.newText);
    end;
end;

{ --- completion --- }

{ [b, e) of t with the edits (in order, inside it) made }
function rewriteIn(const t: string; b, e: longint; const edits: TPtrList): string;
var
  r: string;
  k: longint;
  ed: PTextEdit;
begin
  r := '';
  for k := 0 to edits.count - 1 do
  begin
    ed := PTextEdit(listGet(edits, k));
    r := r + copy(t, b + 1, ed^.b - b) + ed^.newText;
    b := ed^.e;
  end;
  rewriteIn := r + copy(t, b + 1, e - b);
end;

function rewrite(b, e: longint; const edits: TPtrList): string;
begin
  rewrite := rewriteIn(gT, b, e, edits);
end;

{ the heading of a body for h (in t), a method of d }
function bodyHeadingIn(const t: string; d: PTypeDecl; h: PHeading): string;
var
  edits: TPtrList;
  k: longint;
begin
  listInit(edits);
  listAdd(edits, newEdit(h^.nameB, h^.lastB, d^.name + '.'));
  for k := 0 to h^.defaults.count - 1 do
    listAdd(edits, listGet(h^.defaults, k));
  bodyHeadingIn := rewriteIn(t, h^.b, h^.sigEnd, edits) + ';';
  listFree(edits);
end;

function bodyHeading(d: PTypeDecl; h: PHeading): string;
begin
  bodyHeading := bodyHeadingIn(gT, d, h);
end;

{ the indentation of the line offset is on, and whether only blanks
  precede it there }
function lineIndent(offset: longint; var lineStart: longint; var indent: string): boolean;
var
  k: longint;
begin
  lineStart := 0;
  k := offset - 1;
  while k >= 0 do
  begin
    if chAt(k) = #10 then
    begin
      lineStart := k + 1;
      break;
    end;
    k := k - 1;
  end;
  indent := copy(gT, lineStart + 1, offset - lineStart);
  for k := 1 to length(indent) do
    if (indent[k] <> ' ') and (indent[k] <> #9) then
    begin
      indent := copy(indent, 1, k - 1);
      exit(false);
    end;
  lineIndent := true;
end;

function countMethods(d: PTypeDecl; const name: string): longint;
var
  k, c: longint;
begin
  c := 0;
  for k := 0 to d^.methods.count - 1 do
    if PHeading(listGet(d^.methods, k))^.last = name then
      c := c + 1;
  countMethods := c;
end;

function countBodies(const bodies: TPtrList; const name: string): longint;
var
  k, c: longint;
begin
  c := 0;
  for k := 0 to bodies.count - 1 do
    if PBody(listGet(bodies, k))^.h^.last = name then
      c := c + 1;
  countBodies := c;
end;

{ a method and a body go together by name, or (overloads) by name and
  parameters }
function matches(d: PTypeDecl; const bodies: TPtrList; m, b: PHeading): boolean;
begin
  if m^.last <> b^.last then
    exit(false);
  if (countMethods(d, m^.last) = 1) and (countBodies(bodies, m^.last) = 1) then
    exit(true);
  matches := m^.key = b^.key;
end;

function isInterfaceDecl(d: PTypeDecl): boolean;
begin
  isInterfaceDecl := (d^.kind = 'interface') or (d^.kind = 'dispinterface');
end;

{ where new bodies (PTextEdit, their text) of d's methods go: after the
  type's last body, else after the last routine (below the type), else at
  the start of the block; nil: nowhere }
function placeBodies(d: PTypeDecl; const texts: TPtrList): PTextEdit;
var
  k, after, ls: longint;
  bd, last: PBody;
  text, indent: string;
begin
  placeBodies := nil;
  last := nil;
  for k := 0 to gBodies.count - 1 do
  begin
    bd := PBody(listGet(gBodies, k));
    if (bd^.h^.owner = d^.low) and ((last = nil) or (bd^.e > last^.e)) then
      last := bd;
  end;
  after := 0;
  if last <> nil then
    after := last^.e
  else if gLastBody > d^.e then
    after := gLastBody;
  text := '';
  if after > 0 then
  begin
    for k := 0 to texts.count - 1 do
      text := text + #10#10 + PTextEdit(listGet(texts, k))^.newText;
    exit(newEdit(after, after, text));
  end;
  if gAnchor < 0 then
    exit;
  for k := 0 to texts.count - 1 do
    text := text + PTextEdit(listGet(texts, k))^.newText + #10#10;
  if lineIndent(gAnchor, ls, indent) then
    placeBodies := newEdit(ls, ls, text)
  else
    placeBodies := newEdit(gAnchor, gAnchor, #10 + text);
end;

function complete(d: PTypeDecl): PClassCompletion;
var
  bodies, noBody, noDecl, edits, texts: TPtrList;
  k, q, ls, l2: longint;
  bd: PBody;
  m: PHeading;
  found, ownLine: boolean;
  endIndent, indent, mi, text: string;
  cc: PClassCompletion;
  ed: PTextEdit;
begin
  complete := nil;
  if isInterfaceDecl(d) then
    exit;
  listInit(bodies);
  for k := 0 to gBodies.count - 1 do
    if PBody(listGet(gBodies, k))^.h^.owner = d^.low then
      listAdd(bodies, listGet(gBodies, k));
  listInit(noBody);
  for k := 0 to d^.methods.count - 1 do
  begin
    m := PHeading(listGet(d^.methods, k));
    if not m^.needsBody then
      continue;
    found := false;
    for q := 0 to bodies.count - 1 do
      if matches(d, bodies, m, PBody(listGet(bodies, q))^.h) then
        found := true;
    if not found then
      listAdd(noBody, m);
  end;
  listInit(noDecl);
  for q := 0 to bodies.count - 1 do
  begin
    bd := PBody(listGet(bodies, q));
    found := false;
    for k := 0 to d^.methods.count - 1 do
      if matches(d, bodies, PHeading(listGet(d^.methods, k)), bd^.h) then
        found := true;
    if not found then
      listAdd(noDecl, bd);
  end;
  cc := PClassCompletion(arenaAlloc(sizeof(TClassCompletion)));
  cc^.className := d^.name;
  listInit(cc^.edits);
  if noDecl.count > 0 then { at the end of the type, indented as its last method }
  begin
    ownLine := lineIndent(d^.endTok, ls, endIndent);
    indent := endIndent + '  ';
    if d^.methods.count > 0 then
      if lineIndent(PHeading(listGet(d^.methods, d^.methods.count - 1))^.b, l2, mi) then
        indent := mi;
    if ownLine then
      text := ''
    else
      text := #10;
    for q := 0 to noDecl.count - 1 do
    begin
      bd := PBody(listGet(noDecl, q));
      listInit(edits);
      listAdd(edits, newEdit(bd^.h^.nameB, bd^.h^.lastB, ''));
      text := text + indent + rewrite(bd^.h^.b, bd^.h^.sigEnd, edits) + ';'#10;
      listFree(edits);
    end;
    if ownLine then
      listAdd(cc^.edits, newEdit(ls, ls, text))
    else
      listAdd(cc^.edits, newEdit(d^.endTok, d^.endTok, text + endIndent));
  end;
  if noBody.count > 0 then
  begin
    listInit(texts);
    for k := 0 to noBody.count - 1 do
      listAdd(texts, newEdit(0, 0, bodyHeading(d, PHeading(listGet(noBody, k))) +
                                   #10'begin'#10'end;'));
    ed := placeBodies(d, texts);
    if ed <> nil then
      listAdd(cc^.edits, ed);
    listFree(texts);
  end;
  listFree(bodies);
  listFree(noBody);
  listFree(noDecl);
  if cc^.edits.count = 0 then
    exit;
  if pos(#13#10, gT) > 0 then { the file's line ends }
    for k := 0 to cc^.edits.count - 1 do
    begin
      ed := PTextEdit(listGet(cc^.edits, k));
      ed^.newText := crlf(ed^.newText);
    end;
  complete := cc;
end;

function completeClassAt(const t: string; offset: longint): PClassCompletion;
var
  k, q: longint;
  d: PTypeDecl;
  bd: PBody;
begin
  completeClassAt := nil;
  scan(t);
  for k := 0 to gTypes.count - 1 do
  begin
    d := PTypeDecl(listGet(gTypes, k));
    if (d^.b <= offset) and (offset <= d^.e) then
      exit(complete(d));
  end;
  for k := 0 to gBodies.count - 1 do
  begin
    bd := PBody(listGet(gBodies, k));
    if (bd^.h^.b <= offset) and (offset <= bd^.e) then
      for q := 0 to gTypes.count - 1 do
      begin
        d := PTypeDecl(listGet(gTypes, q));
        if d^.low = bd^.h^.owner then
          exit(complete(d));
      end;
  end;
end;

function completeClassNamed(const t, name: string): PClassCompletion;
var
  k: longint;
  d: PTypeDecl;
  low: string;
begin
  completeClassNamed := nil;
  scan(t);
  low := lowerStr(name);
  for k := 0 to gTypes.count - 1 do
  begin
    d := PTypeDecl(listGet(gTypes, k));
    if d^.low = low then
      exit(complete(d));
  end;
end;

{ --- implement an interface, override virtual methods --- }

const
  { TObject (what a class without a base inherits) and TInterfacedObject,
    as the compiler declares them: their virtual methods }
  systemText = 'unit system;'#10'interface'#10'type'#10'  TObject = class'#10'  public'#10 +
               '    destructor Destroy; virtual;'#10'  end;'#10 +
               '  TInterfacedObject = class(TObject)'#10'  end;'#10'implementation'#10'end.'#10;

type
  { a method of some class or interface }
  PInherited = ^TInherited;
  TInherited = record
    owner: PTypeDecl;
    h: PHeading;
  end;

var
  gLook: TPtrList; { PTypeDecl: of the other texts and of systemText, in order }

function newInherited(owner: PTypeDecl; h: PHeading): PInherited;
var
  r: PInherited;
begin
  r := PInherited(arenaAlloc(sizeof(TInherited)));
  r^.owner := owner;
  r^.h := h;
  newInherited := r;
end;

{ the type declaration named name (perhaps qualified): of the text, then of
  the others }
function lookFind(const name: string): PTypeDecl;
var
  low: string;
  k: longint;
begin
  lookFind := nil;
  low := lowerStr(name);
  k := length(low);
  while (k > 0) and (low[k] <> '.') do
    k := k - 1;
  low := copy(low, k + 1, length(low));
  for k := 0 to gTypes.count - 1 do
    if PTypeDecl(listGet(gTypes, k))^.low = low then
      exit(PTypeDecl(listGet(gTypes, k)));
  for k := 0 to gLook.count - 1 do
    if PTypeDecl(listGet(gLook, k))^.low = low then
      exit(PTypeDecl(listGet(gLook, k)));
end;

function methodKey(h: PHeading): string;
begin
  methodKey := h^.last + '|' + h^.key;
end;

function declares(d: PTypeDecl; h: PHeading): boolean;
var
  k: longint;
begin
  for k := 0 to d^.methods.count - 1 do
    if methodKey(PHeading(listGet(d^.methods, k))) = methodKey(h) then
      exit(true);
  declares := false;
end;

function hasKey(const keys: TPtrList; const key: string): boolean;
var
  k: longint;
begin
  for k := 0 to keys.count - 1 do
    if PTextEdit(listGet(keys, k))^.newText = key then
      exit(true);
  hasKey := false;
end;

function listHas(const l: TPtrList; x: pointer): boolean;
var
  k: longint;
begin
  for k := 0 to l.count - 1 do
    if listGet(l, k) = x then
      exit(true);
  listHas := false;
end;

{ c's ancestors, nearest first }
procedure ancestorsOf(c: PTypeDecl; var chain: TPtrList);
var
  seen: TPtrList;
  k, base: PTypeDecl;
begin
  listInit(chain);
  listInit(seen);
  listAdd(seen, c);
  k := c;
  while true do
  begin
    base := nil;
    if k^.heritage.count > 0 then
    begin
      base := lookFind(nameStr(PName(listGet(k^.heritage, 0))));
      if base = nil then
        break; { not known: neither is what it inherits }
    end;
    if ((base = nil) or isInterfaceDecl(base)) and (k^.kind = 'class') and (k^.low <> 'tobject') then
      base := lookFind('TObject');
    if (base = nil) or isInterfaceDecl(base) or listHas(seen, base) then
      break;
    listAdd(seen, base);
    listAdd(chain, base);
    k := base;
  end;
  listFree(seen);
end;

{ the methods of interface d and of the interfaces it inherits }
procedure interfaceMethods(d: PTypeDecl; var seen, keys, r: TPtrList);
var
  k: longint;
  h: PHeading;
  p: PTypeDecl;
begin
  if listHas(seen, d) then
    exit;
  listAdd(seen, d);
  for k := 0 to d^.methods.count - 1 do
  begin
    h := PHeading(listGet(d^.methods, k));
    if not hasKey(keys, methodKey(h)) then
    begin
      listAdd(keys, newEdit(0, 0, methodKey(h)));
      listAdd(r, newInherited(d, h));
    end;
  end;
  for k := 0 to d^.heritage.count - 1 do
  begin
    p := lookFind(nameStr(PName(listGet(d^.heritage, k))));
    if (p <> nil) and isInterfaceDecl(p) then
      interfaceMethods(p, seen, keys, r);
  end;
end;

{ declarations (in c) and bodies for the methods (PInherited) }
procedure implementIn(c: PTypeDecl; const ms: TPtrList; override_: boolean; var edits: TPtrList);
var
  order, none, bodies: TPtrList;
  last, endIndent, indent, secIndent, mi, decls, v, vis, b: string;
  ls, l2, k, q: longint;
  ownLine, any: boolean;
  it: PInherited;
  h: PHeading;
  ed: PTextEdit;
begin
  listInit(edits);
  listInit(none);
  { the declarations, by visibility: the one c ends with first }
  last := c^.section;
  if last = '' then
    last := 'public';
  listInit(order);
  listAdd(order, newEdit(0, 0, last));
  if last <> 'private' then
    listAdd(order, newEdit(0, 0, 'private'));
  if last <> 'protected' then
    listAdd(order, newEdit(0, 0, 'protected'));
  if last <> 'public' then
    listAdd(order, newEdit(0, 0, 'public'));
  if last <> 'published' then
    listAdd(order, newEdit(0, 0, 'published'));
  ownLine := lineIndent(c^.endTok, ls, endIndent);
  indent := endIndent + '  ';
  secIndent := endIndent;
  if c^.methods.count > 0 then
    if lineIndent(PHeading(listGet(c^.methods, c^.methods.count - 1))^.b, l2, mi) then
      indent := mi;
  if c^.section <> '' then
    if lineIndent(c^.sectionAt, l2, mi) then
      secIndent := mi;
  if ownLine then
    decls := ''
  else
    decls := #10;
  for q := 0 to order.count - 1 do
  begin
    v := PTextEdit(listGet(order, q))^.newText;
    any := false;
    for k := 0 to ms.count - 1 do
    begin
      it := PInherited(listGet(ms, k));
      vis := 'public';
      if override_ and (it^.h^.section <> '') then
        vis := it^.h^.section;
      if vis <> v then
        continue;
      if not any and (v <> last) then
        decls := decls + secIndent + v + #10;
      any := true;
      decls := decls + indent + rewriteIn(it^.owner^.text, it^.h^.b, it^.h^.sigEnd, none) + ';';
      if override_ then
        decls := decls + ' override;';
      decls := decls + #10;
    end;
    if any and (v <> last) then
      last := v; { (a section opened: what follows is in it) }
  end;
  if ownLine then
    listAdd(edits, newEdit(ls, ls, decls))
  else
    listAdd(edits, newEdit(c^.endTok, c^.endTok, decls + endIndent));
  { the bodies: empty, or calling the inherited method }
  listInit(bodies);
  for k := 0 to ms.count - 1 do
  begin
    it := PInherited(listGet(ms, k));
    h := it^.h;
    b := bodyHeadingIn(it^.owner^.text, c, h) + #10'begin'#10;
    if override_ and not h^.isAbstract then
    begin
      if h^.kind = 'function' then
      begin
        b := b + '  Result := inherited ' + h^.lastText;
        if h^.params <> '' then
          b := b + '(' + h^.params + ')';
        b := b + ';'#10;
      end
      else
        b := b + '  inherited;'#10;
    end;
    listAdd(bodies, newEdit(0, 0, b + 'end;'));
  end;
  ed := placeBodies(c, bodies);
  if ed <> nil then
    listAdd(edits, ed);
  if pos(#13#10, gT) > 0 then
    for k := 0 to edits.count - 1 do
    begin
      ed := PTextEdit(listGet(edits, k));
      ed^.newText := crlf(ed^.newText);
    end;
  listFree(order);
  listFree(bodies);
end;

function isClassOrObject(d: PTypeDecl): boolean;
begin
  isClassOrObject := (d^.kind = 'class') or (d^.kind = 'object');
end;

function inClassDecl(const t: string; offset: longint): boolean;
var
  k: longint;
  d: PTypeDecl;
begin
  scan(t);
  for k := 0 to gTypes.count - 1 do
  begin
    d := PTypeDecl(listGet(gTypes, k));
    if (d^.b <= offset) and (offset <= d^.e) and isClassOrObject(d) then
      exit(true);
  end;
  inClassDecl := false;
end;

function newImplementation(const title: string): PImplementation;
var
  r: PImplementation;
begin
  r := PImplementation(arenaAlloc(sizeof(TImplementation)));
  r^.title := title;
  listInit(r^.edits);
  newImplementation := r;
end;

{ whether c or one of its ancestors declares h }
function implemented(c: PTypeDecl; const chain: TPtrList; h: PHeading): boolean;
var
  k: longint;
begin
  if declares(c, h) then
    exit(true);
  for k := 0 to chain.count - 1 do
    if declares(PTypeDecl(listGet(chain, k)), h) then
      exit(true);
  implemented := false;
end;

procedure implementAt(const t: string; offset: longint; const others: TPtrList;
                      var actions: TPtrList);
var
  k, q: longint;
  c, d, a: PTypeDecl;
  chain, done, seen, keys, all, missing, virtuals, abstracts, one: TPtrList;
  it: PInherited;
  h: PHeading;
  act: PImplementation;
begin
  listInit(actions);
  { the others' types, then systemText's; the text's last (its scan stays) }
  listInit(gLook);
  for k := 0 to others.count - 1 do
  begin
    scan(PUnitText(listGet(others, k))^.text);
    for q := 0 to gTypes.count - 1 do
      listAdd(gLook, listGet(gTypes, q));
  end;
  scan(systemText);
  for q := 0 to gTypes.count - 1 do
    listAdd(gLook, listGet(gTypes, q));
  scan(t);
  c := nil;
  for k := 0 to gTypes.count - 1 do
  begin
    d := PTypeDecl(listGet(gTypes, k));
    if (d^.b <= offset) and (offset <= d^.e) and isClassOrObject(d) then
      c := d;
  end;
  if c = nil then
    exit;
  ancestorsOf(c, chain);
  { the interfaces it names }
  listInit(done);
  for k := 0 to c^.heritage.count - 1 do
  begin
    d := lookFind(nameStr(PName(listGet(c^.heritage, k))));
    if (d = nil) or not isInterfaceDecl(d) or listHas(done, d) then
      continue;
    listAdd(done, d);
    listInit(seen);
    listInit(keys);
    listInit(all);
    listInit(missing);
    interfaceMethods(d, seen, keys, all);
    for q := 0 to all.count - 1 do
    begin
      it := PInherited(listGet(all, q));
      if not implemented(c, chain, it^.h) then
        listAdd(missing, it);
    end;
    if missing.count > 0 then
    begin
      act := newImplementation('Implement interface ''' + d^.name + '''');
      implementIn(c, missing, false, act^.edits);
      listAdd(actions, act);
    end;
  end;
  { the virtual methods it inherits (the nearest declaration of each) }
  listInit(keys);
  listInit(virtuals);
  listInit(abstracts);
  for k := 0 to chain.count - 1 do
  begin
    a := PTypeDecl(listGet(chain, k));
    for q := 0 to a^.methods.count - 1 do
    begin
      h := PHeading(listGet(a^.methods, q));
      if hasKey(keys, methodKey(h)) then
        continue;
      listAdd(keys, newEdit(0, 0, methodKey(h)));
      if not (h^.isVirtual or h^.isOverride or h^.isAbstract) or declares(c, h) then
        continue;
      listAdd(virtuals, newInherited(a, h));
      if h^.isAbstract then
        listAdd(abstracts, newInherited(a, h));
    end;
  end;
  if abstracts.count > 1 then
  begin
    act := newImplementation('Implement abstract methods');
    implementIn(c, abstracts, true, act^.edits);
    listAdd(actions, act);
  end;
  for k := 0 to virtuals.count - 1 do
  begin
    if k >= 20 then
      break;
    it := PInherited(listGet(virtuals, k));
    act := newImplementation('Override ''' + it^.owner^.name + '.' + it^.h^.lastText + '''');
    listInit(one);
    listAdd(one, it);
    implementIn(c, one, true, act^.edits);
    listAdd(actions, act);
  end;
end;

{ --- change signature --- }

function newParam(const name, mode, ty, default_: string): PParam;
var
  p: PParam;
begin
  p := PParam(arenaAlloc(sizeof(TParam)));
  p^.name := name;
  p^.mode := mode;
  p^.ty := ty;
  p^.default_ := default_;
  newParam := p;
end;

function textOf(f, l: longint): string;
begin
  textOf := copy(gT, tok(f)^.b + 1, tok(l)^.e - tok(f)^.b);
end;

{ the parameters between tokens b and e, as written }
procedure paramList(b, e: longint; s: PSignature);
var
  i, g, depth, first, last, k: longint;
  mode, ty, def: string;
  names: TPtrList;
  nm: PTextEdit;
begin
  i := b;
  while i < e do
  begin
    g := i;
    depth := 0;
    while (g < e) and not ((depth = 0) and tokIs(g, ';')) do
    begin
      if tokIs(g, '(') or tokIs(g, '[') then
        depth := depth + 1
      else if tokIs(g, ')') or tokIs(g, ']') then
        depth := depth - 1;
      g := g + 1;
    end;
    mode := '';
    ty := '';
    def := '';
    if tokIs(i, 'var') or tokIs(i, 'const') or tokIs(i, 'out') or tokIs(i, 'constref') then
    begin
      mode := tok(i)^.s;
      i := i + 1;
    end;
    listInit(names);
    while (i < g) and not tokIs(i, ':') do
    begin
      if isIdent(i) then
        listAdd(names, newEdit(tok(i)^.b, tok(i)^.e, ''));
      i := i + 1;
    end;
    if tokIs(i, ':') then
    begin
      i := i + 1;
      first := i;
      last := i;
      depth := 0;
      while i < g do
      begin
        if tokIs(i, '(') or tokIs(i, '[') then
          depth := depth + 1
        else if tokIs(i, ')') or tokIs(i, ']') then
          depth := depth - 1
        else if (depth = 0) and tokIs(i, '=') then
          break;
        last := i;
        i := i + 1;
      end;
      if (first < g) and (first <= last) then
        ty := textOf(first, last);
      if tokIs(i, '=') and (i + 1 < g) then
        def := textOf(i + 1, g - 1);
    end;
    for k := 0 to names.count - 1 do
    begin
      nm := PTextEdit(listGet(names, k));
      listAdd(s^.params, newParam(copy(gT, nm^.b + 1, nm^.e - nm^.b), mode, ty, def));
      listAdd(s^.paramNames, nm);
    end;
    listFree(names);
    i := g + 1;
  end;
end;

function signatureAt(const t: string; offset: longint): PSignature;
var
  i, j, close_, impl, k: longint;
  h: PHeading;
  s: PSignature;
  d: PTypeDecl;
  inType: boolean;
begin
  signatureAt := nil;
  scan(t);
  impl := implAt;
  i := 0;
  while (i < gN) and (tok(i)^.b <= offset) do
  begin
    if not routineAt(i) then
    begin
      i := i + 1;
      continue;
    end;
    h := heading(i);
    if not h^.valid or (offset > h^.sigEnd) then
    begin
      i := i + 1;
      continue;
    end;
    s := PSignature(arenaAlloc(sizeof(TSignature)));
    listInit(s^.params);
    listInit(s^.paramNames);
    s^.kind := h^.kind;
    j := i;
    if tokIs(j, 'class') then
      j := j + 1;
    j := j + 1; { the keyword }
    while j < gN do
    begin
      s^.nameB := tok(j)^.b;
      s^.nameE := tok(j)^.e;
      j := j + 1;
      if tokIs(j, '<') then
        j := skipBrackets(j, true);
      if not tokIs(j, '.') or not isIdent(j + 1) then
        break;
      j := j + 1;
    end;
    s^.listB := tok(j - 1)^.e;
    s^.listE := s^.listB;
    if tokIs(j, '(') then
    begin
      close_ := skipBrackets(j, false);
      s^.listB := tok(j)^.b;
      s^.listE := tok(close_ - 1)^.e;
      paramList(j + 1, close_ - 1, s);
    end;
    inType := false;
    for k := 0 to gTypes.count - 1 do
    begin
      d := PTypeDecl(listGet(gTypes, k));
      if (d^.b <= h^.b) and (h^.b <= d^.e) then
        inType := true;
    end;
    s^.body := not h^.isForward and not h^.isExternal and not inType and ((impl < 0) or (h^.b > impl));
    exit(s);
  end;
end;

function renderParams(const params: TPtrList; defaults: boolean): string;
var
  r: string;
  k: longint;
  p, q, nx: PParam;
  def, join, last: boolean;
begin
  if params.count = 0 then
    exit('');
  r := '(';
  for k := 0 to params.count - 1 do
  begin
    p := PParam(listGet(params, k));
    def := defaults and (p^.default_ <> '');
    join := false;
    if k > 0 then
    begin
      q := PParam(listGet(params, k - 1));
      join := (q^.mode = p^.mode) and (q^.ty = p^.ty) and (p^.ty <> '') and not def and
              not (defaults and (q^.default_ <> ''));
      if join then
        r := r + ', '
      else
        r := r + '; ';
    end;
    if not join and (p^.mode <> '') then
      r := r + p^.mode + ' ';
    r := r + p^.name;
    last := (k + 1 = params.count);
    if not last then
    begin
      nx := PParam(listGet(params, k + 1));
      last := (nx^.mode <> p^.mode) or (nx^.ty <> p^.ty) or (p^.ty = '') or def or
              (defaults and (nx^.default_ <> ''));
    end;
    if last and (p^.ty <> '') then
      r := r + ': ' + p^.ty;
    if def then
      r := r + ' = ' + p^.default_;
  end;
  renderParams := r + ')';
end;

function squeezed(const s: string): string;
var
  r, l: string;
  k: longint;
begin
  r := '';
  l := lowerStr(s);
  for k := 1 to length(l) do
    if (l[k] <> ' ') and (l[k] <> #9) and (l[k] <> #13) and (l[k] <> #10) then
      r := r + l[k];
  squeezed := r;
end;

function sameParams(const a, b: TPtrList): boolean;
var
  k: longint;
  p, q: PParam;
begin
  if a.count <> b.count then
    exit(false);
  for k := 0 to a.count - 1 do
  begin
    p := PParam(listGet(a, k));
    q := PParam(listGet(b, k));
    if (squeezed(p^.name) <> squeezed(q^.name)) or (p^.mode <> q^.mode) or
       (squeezed(p^.ty) <> squeezed(q^.ty)) then
      exit(false);
  end;
  sameParams := true;
end;

procedure callArguments(const t: string; const ends: TPtrList; var calls: TPtrList);
var
  q, lo, hi, mid, ne, k, close_, a, i, depth: longint;
  c: PCallArgs;
begin
  tokensOf(t, false);
  listInit(calls);
  for q := 0 to ends.count - 1 do
  begin
    ne := PTextEdit(listGet(ends, q))^.e;
    c := PCallArgs(arenaAlloc(sizeof(TCallArgs)));
    listInit(c^.args);
    c^.isCall := false;
    c^.parens := false;
    listAdd(calls, c);
    lo := 0; { the first token ending at or after ne }
    hi := gN;
    while lo < hi do
    begin
      mid := (lo + hi) div 2;
      if tok(mid)^.e < ne then
        lo := mid + 1
      else
        hi := mid;
    end;
    if (lo >= gN) or (tok(lo)^.e <> ne) then
      continue;
    k := lo;
    c^.isCall := not ((k > 0) and tokIs(k - 1, '@')) and not tokIs(k + 1, ':=') and not tokIs(k + 1, '<');
    c^.b := ne;
    c^.e := ne;
    if c^.isCall and tokIs(k + 1, '(') then
    begin
      close_ := skipBrackets(k + 1, false);
      c^.parens := true;
      c^.b := tok(k + 1)^.b;
      c^.e := tok(close_ - 1)^.e;
      a := k + 2;
      depth := 0;
      for i := a to close_ - 1 do
      begin
        if tokIs(i, '(') or tokIs(i, '[') then
          depth := depth + 1
        else if (tokIs(i, ')') or tokIs(i, ']')) and (depth > 0) then
          depth := depth - 1
        else if (depth = 0) and (tokIs(i, ',') or (i = close_ - 1)) then
        begin
          if a < i then
            listAdd(c^.args, newEdit(0, 0, textOf(a, i - 1)));
          a := i + 1;
        end;
      end;
    end;
  end;
end;

function newArguments(c: PCallArgs; const old_, new_: TPtrList; const from: TIntArray;
                      var text: string): boolean;
var
  a: TPtrList;
  missing: array of boolean;
  n, k, f: longint;
  p: PParam;
  same: boolean;
begin
  newArguments := false;
  if not c^.isCall then
    exit;
  listInit(a);
  setlength(missing, new_.count + 1);
  n := 0;
  for k := 0 to new_.count - 1 do
  begin
    f := from[k];
    p := PParam(listGet(new_, k));
    if (f >= 0) and (f < c^.args.count) then
    begin
      listAdd(a, newEdit(0, 0, PTextEdit(listGet(c^.args, f))^.newText));
      missing[n] := false;
    end
    else if f >= 0 then
    begin
      listAdd(a, newEdit(0, 0, PParam(listGet(old_, f))^.default_));
      missing[n] := true;
    end
    else if p^.default_ <> '' then
    begin
      listAdd(a, newEdit(0, 0, p^.default_));
      missing[n] := true;
    end
    else
    begin
      listAdd(a, newEdit(0, 0, p^.name));
      missing[n] := false;
    end;
    n := n + 1;
  end;
  while (n > 0) and missing[n - 1] do
    n := n - 1;
  text := '';
  if n > 0 then
  begin
    text := '(';
    for k := 0 to n - 1 do
    begin
      if k > 0 then
        text := text + ', ';
      text := text + PTextEdit(listGet(a, k))^.newText;
    end;
    text := text + ')';
  end;
  if not c^.parens and (n = 0) then
    exit;
  if c^.parens and (n > 0) and (n = c^.args.count) then
  begin
    same := true;
    for k := 0 to n - 1 do
      if PTextEdit(listGet(a, k))^.newText <> PTextEdit(listGet(c^.args, k))^.newText then
        same := false;
    if same then
      exit;
  end;
  newArguments := true;
end;

{ --- extract procedure --- }

function startsStatement(const s: string): boolean;
begin
  startsStatement := (s = 'begin') or (s = ';') or (s = 'do') or (s = 'then') or (s = 'else') or
    (s = 'repeat') or (s = 'try') or (s = 'finally') or (s = 'except') or (s = ':') or
    (s = 'otherwise');
end;

function endsStatement(const s: string): boolean;
begin
  endsStatement := (s = ';') or (s = 'end') or (s = 'until') or (s = 'else') or (s = 'finally') or
    (s = 'except');
end;

{ the start of the line offset is on, and its leading blanks }
function blanksOf(offset: longint; var ls: longint): string;
var
  k: longint;
begin
  ls := offset - 1;
  while (ls >= 0) and (chAt(ls) <> #10) do
    ls := ls - 1;
  ls := ls + 1;
  k := ls;
  while (k < offset) and ((chAt(k) = ' ') or (chAt(k) = #9)) do
    k := k + 1;
  blanksOf := copy(gT, ls + 1, k - ls);
end;

function hasWord(const w: string): boolean;
var
  k: longint;
begin
  for k := 0 to gN - 1 do
    if (tok(k)^.kind = tkIdent) and (tok(k)^.s = w) then
      exit(true);
  hasWord := false;
end;

function extractProcedure(const t: string; b, e: longint; var why: string): PExtraction;
var
  f, l, selB, selE, impl, mainB, headB, i, j, mb, ends_, k, mainLS, ls, n: longint;
  topLevel, inType, first: boolean;
  h: PHeading;
  d: PTypeDecl;
  stack, s, name, pIndent, firstIndent, mainIndent, body, sel, ln: string;
  x: PExtraction;
  ed: PTextEdit;

  function notWhole: PExtraction;
  begin
    why := 'the selection is not whole statements';
    notWhole := nil;
  end;

begin
  extractProcedure := nil;
  scan(t);
  { the tokens of the selection }
  f := 0;
  while (f < gN) and (tok(f)^.b < b) do
    f := f + 1;
  l := f;
  while (l < gN) and (tok(l)^.e <= e) do
    l := l + 1;
  if f >= l then
  begin
    why := 'select the statements to extract';
    exit;
  end;
  l := l - 1;
  selB := tok(f)^.b;
  selE := tok(l)^.e;
  { the routine whose block it is in: the innermost }
  impl := implAt;
  mainB := -1;
  headB := 0;
  for i := 0 to gN - 1 do
  begin
    if not routineAt(i) then
      continue;
    h := heading(i);
    if not h^.valid or h^.isForward or h^.isExternal or ((impl >= 0) and (h^.b < impl)) then
      continue;
    inType := false;
    for k := 0 to gTypes.count - 1 do
    begin
      d := PTypeDecl(listGet(gTypes, k));
      if (d^.b <= h^.b) and (h^.b <= d^.e) then
        inType := true;
    end;
    if inType then
      continue;
    j := h^.nextTok;
    ends_ := bodyEnd(j);
    mb := gMainBegin;
    if (mb >= 0) and (tok(mb)^.b < selB) and (selE <= ends_) and ((mainB < 0) or (tok(mb)^.b > mainB)) then
    begin
      mainB := tok(mb)^.b;
      headB := h^.b;
    end;
  end;
  topLevel := false;
  if (mainB < 0) and (impl < 0) and (gAnchor >= 0) and (gAnchor < selB) and
     (lowerStr(copy(gT, gAnchor + 1, 5)) = 'begin') then
  begin
    mainB := gAnchor; { a program's main block }
    topLevel := true;
  end;
  if mainB < 0 then
  begin
    why := 'the selection is not in a routine''s statements';
    exit;
  end;
  { whole statements }
  if (f = 0) or not startsStatement(tok(f - 1)^.s) or
     ((l + 1 < gN) and not tokIs(l, ';') and not endsStatement(tok(l + 1)^.s)) then
    exit(notWhole);
  stack := ''; { ( [ e(nd) u(ntil) }
  for i := f to l do
  begin
    s := tok(i)^.s;
    if (tok(i)^.kind = tkIdent) and (s = 'exit') then
    begin
      why := 'the statements use exit, which would leave only the new procedure';
      exit;
    end;
    if (s = '(') or (s = '[') then
      stack := stack + s
    else if (s = ')') or (s = ']') then
    begin
      if (stack = '') or ((s = ')') and (stack[length(stack)] <> '(')) or
         ((s = ']') and (stack[length(stack)] <> '[')) then
        exit(notWhole);
      stack := copy(stack, 1, length(stack) - 1);
    end
    else if (tok(i)^.kind = tkIdent) and ((s = 'begin') or (s = 'try') or (s = 'case') or
            (s = 'asm') or opensBlock(i) or opensType(i)) then
      stack := stack + 'e'
    else if (tok(i)^.kind = tkIdent) and (s = 'repeat') then
      stack := stack + 'u'
    else if (tok(i)^.kind = tkIdent) and ((s = 'end') or (s = 'until')) then
    begin
      if (stack = '') or ((s = 'end') and (stack[length(stack)] <> 'e')) or
         ((s = 'until') and (stack[length(stack)] <> 'u')) then
        exit(notWhole);
      stack := copy(stack, 1, length(stack) - 1);
    end;
  end;
  if stack <> '' then
    exit(notWhole);
  { a name nothing in the file has }
  name := 'Extracted';
  n := 2;
  while hasWord(lowerStr(name)) do
  begin
    name := 'Extracted' + intToStr(n);
    n := n + 1;
  end;
  { the procedure, before the block, indented as the routine's heading
    (one step more for a nested one) }
  mainIndent := blanksOf(mainB, mainLS);
  if mainLS + length(mainIndent) <> mainB then
  begin
    why := 'the routine''s begin is not on a line of its own';
    exit;
  end;
  if topLevel then
    pIndent := ''
  else
    pIndent := blanksOf(headB, ls) + '  ';
  firstIndent := blanksOf(selB, ls);
  body := '';
  sel := copy(gT, selB + 1, selE - selB);
  first := true;
  while true do
  begin
    k := pos(#10, sel);
    if k > 0 then
    begin
      ln := copy(sel, 1, k - 1);
      sel := copy(sel, k + 1, length(sel));
    end
    else
    begin
      ln := sel;
      sel := '';
    end;
    while (length(ln) > 0) and (ln[length(ln)] = #13) do
      ln := copy(ln, 1, length(ln) - 1);
    if not first then
    begin
      j := 1;
      while (j <= length(ln)) and (j <= length(firstIndent)) and ((ln[j] = ' ') or (ln[j] = #9)) do
        j := j + 1;
      ln := copy(ln, j, length(ln));
    end;
    if ln <> '' then
      body := body + pIndent + '  ' + ln;
    body := body + #10;
    first := false;
    if (k = 0) or (sel = '') then
      break;
  end;
  x := PExtraction(arenaAlloc(sizeof(TExtraction)));
  x^.name := name;
  listInit(x^.edits);
  listAdd(x^.edits, newEdit(mainLS, mainLS, pIndent + 'procedure ' + name + ';'#10 + pIndent +
                                            'begin'#10 + body + pIndent + 'end;'#10#10));
  if tokIs(l, ';') then
    listAdd(x^.edits, newEdit(selB, selE, name + ';'))
  else
    listAdd(x^.edits, newEdit(selB, selE, name));
  if pos(#13#10, gT) > 0 then
    for k := 0 to x^.edits.count - 1 do
    begin
      ed := PTextEdit(listGet(x^.edits, k));
      ed^.newText := crlf(ed^.newText);
    end;
  extractProcedure := x;
end;

{ --- extract and inline variable --- }

{ the index of the first token at or after off }
function tokenAt(off: longint): longint;
var
  lo, hi, mid: longint;
begin
  lo := 0;
  hi := gN;
  while lo < hi do
  begin
    mid := (lo + hi) div 2;
    if tok(mid)^.b < off then
      lo := mid + 1
    else
      hi := mid;
  end;
  tokenAt := lo;
end;

function isStopWord(i: longint): boolean;
var
  s: string;
begin
  s := tok(i)^.s;
  isStopWord := (tok(i)^.kind <> tkStr) and ((s = ';') or (s = ':=') or (s = 'then') or (s = 'do') or
    (s = 'of') or (s = 'else') or (s = 'to') or (s = 'downto') or (s = 'until') or (s = 'begin') or
    (s = 'end') or (s = 'var') or (s = ':'));
end;

{ whether tokens f..l are an expression of their own }
function isExpression(f, l: longint): boolean;
var
  i, depth: longint;
begin
  isExpression := false;
  depth := 0;
  for i := f to l do
  begin
    if tokIs(i, '(') or tokIs(i, '[') then
      depth := depth + 1
    else if tokIs(i, ')') or tokIs(i, ']') then
    begin
      depth := depth - 1;
      if depth < 0 then
        exit;
    end
    else if (depth = 0) and isStopWord(i) then
      exit;
  end;
  if depth <> 0 then
    exit;
  if (f > 0) and (tokIs(f - 1, '.') or tokIs(f - 1, '@') or tokIs(f - 1, '^')) then
    exit;
  if (l + 1 < gN) and (tokIs(l + 1, '.') or tokIs(l + 1, '(') or tokIs(l + 1, '[') or tokIs(l + 1, '^') or
                       tokIs(l + 1, ':=')) then
    exit;
  isExpression := true;
end;

{ the first token of the statement token i is in, one that starts its own
  line in a statement list; -1, and why not }
function statementOf(i: longint; var why: string): longint;
var
  depth, k, ls: longint;
  s: string;
  isId: boolean;
begin
  statementOf := -1;
  depth := 0;
  k := i;
  while k > 0 do
  begin
    s := tok(k - 1)^.s;
    isId := tok(k - 1)^.kind = tkIdent;
    if (s = ')') or (s = ']') then
      depth := depth + 1
    else if (s = '(') or (s = '[') then
      depth := depth - 1
    else if (depth <= 0) and isId and ((s = 'then') or (s = 'else') or (s = 'do') or (s = 'until') or
                                       (s = 'of') or (s = 'otherwise')) then
    begin
      why := 'the expression is in a condition or a lone branch; make it a begin ... end block first';
      exit;
    end
    else if (depth <= 0) and ((s = ';') or (isId and ((s = 'begin') or (s = 'repeat') or (s = 'try') or
                                                      (s = 'finally') or (s = 'except')))) then
      break;
    k := k - 1;
  end;
  if (k = 0) or tokIs(k, 'while') then
  begin
    why := 'the expression is in a condition or a lone branch; make it a begin ... end block first';
    exit;
  end;
  ls := tok(k)^.b - 1;
  while (ls >= 0) and (chAt(ls) <> #10) do
  begin
    if (chAt(ls) <> ' ') and (chAt(ls) <> #9) then
    begin
      why := 'the statement does not start its line';
      exit;
    end;
    ls := ls - 1;
  end;
  statementOf := k;
end;

function extractVariable(const t: string; b, e: longint; var why: string): PExtraction;
var
  f, l, st, ls, n, k: longint;
  name, indent: string;
  x: PExtraction;
  ed: PTextEdit;
begin
  extractVariable := nil;
  tokensOf(t, false);
  f := tokenAt(b);
  l := f;
  while (l < gN) and (tok(l)^.e <= e) do
    l := l + 1;
  if f >= l then
  begin
    why := 'select the expression to extract';
    exit;
  end;
  l := l - 1;
  if not isExpression(f, l) then
  begin
    why := 'the selection is not an expression';
    exit;
  end;
  st := statementOf(f, why);
  if st < 0 then
    exit;
  name := 'Value';
  n := 2;
  while hasWord(lowerStr(name)) do
  begin
    name := 'Value' + intToStr(n);
    n := n + 1;
  end;
  indent := blanksOf(tok(st)^.b, ls);
  x := PExtraction(arenaAlloc(sizeof(TExtraction)));
  x^.name := name;
  listInit(x^.edits);
  listAdd(x^.edits, newEdit(ls, ls, indent + 'var ' + name + ' := ' + textOf(f, l) + ';'#10));
  listAdd(x^.edits, newEdit(tok(f)^.b, tok(l)^.e, name));
  if pos(#13#10, gT) > 0 then
    for k := 0 to x^.edits.count - 1 do
    begin
      ed := PTextEdit(listGet(x^.edits, k));
      ed^.newText := crlf(ed^.newText);
    end;
  extractVariable := x;
end;

{ [b, e) widened to its lines if nothing else is on them }
procedure ownLines(b, e: longint; var ob, oe: longint);
var
  ls, le, k: longint;
  alone: boolean;
begin
  ls := b - 1;
  alone := true;
  while (ls >= 0) and (chAt(ls) <> #10) do
  begin
    if (chAt(ls) <> ' ') and (chAt(ls) <> #9) then
      alone := false;
    ls := ls - 1;
  end;
  ls := ls + 1;
  le := e;
  while (le < length(gT)) and (chAt(le) <> #10) do
  begin
    if (chAt(le) <> ' ') and (chAt(le) <> #9) and (chAt(le) <> #13) then
      alone := false;
    le := le + 1;
  end;
  if alone then
  begin
    ob := ls;
    if le < length(gT) then
      oe := le + 1
    else
      oe := length(gT);
  end
  else
  begin
    ob := b;
    oe := e;
  end;
  k := 0;
end;

{ from token i to before its ; (or end, else, until): the last token after
  it in last; false if nothing }
function valueTo(i: longint; var last: longint): boolean;
var
  depth, k: longint;
begin
  depth := 0;
  k := i;
  while k < gN do
  begin
    if tokIs(k, '(') or tokIs(k, '[') then
      depth := depth + 1
    else if tokIs(k, ')') or tokIs(k, ']') then
      depth := depth - 1
    else if (depth = 0) and (tokIs(k, ';') or tokIs(k, 'end') or tokIs(k, 'else') or tokIs(k, 'until')) then
      break;
    k := k + 1;
  end;
  last := k;
  valueTo := k > i;
end;

function isWordOperator(const s: string): boolean;
begin
  isWordOperator := (s = 'and') or (s = 'or') or (s = 'not') or (s = 'div') or (s = 'mod') or
    (s = 'xor') or (s = 'shl') or (s = 'shr') or (s = 'in') or (s = 'is') or (s = 'as');
end;

function inlineVariable(const t: string; decl: longint; const refs: TPtrList; var why: string): PExtraction;
var
  d, k, i, w, stop, vb, ve, remB, remE, ob, oe, vb2, ve2, lastRead, depth, q: longint;
  writes, reads, edits: TPtrList;
  isInline, single, plain: boolean;
  v: string;
  x: PExtraction;
  tmp: pointer;

  function fail(const s: string): PExtraction;
  begin
    why := s;
    fail := nil;
  end;

  function tokOf(p: pointer): longint;
  begin
    tokOf := PTextEdit(p)^.e; { (the token's index, kept in e) }
  end;

begin
  inlineVariable := nil;
  tokensOf(t, false);
  d := tokenAt(decl);
  if (d >= gN) or (tok(d)^.b <> decl) then
    exit(fail('the variable''s declaration is not here'));
  listInit(writes);
  listInit(reads);
  for k := 0 to refs.count - 1 do
  begin
    i := tokenAt(PTextEdit(listGet(refs, k))^.b);
    if (i >= gN) or (tok(i)^.b <> PTextEdit(listGet(refs, k))^.b) then
      exit(fail('a use of the variable is not where the analysis saw it'));
    if tokIs(i + 1, ':=') then
      listAdd(writes, newEdit(0, i, ''))
    else
      listAdd(reads, newEdit(0, i, ''));
  end;
  listInit(edits);
  isInline := (d > 0) and tokIs(d - 1, 'var') and tokIs(d + 1, ':=');
  if (d > 0) and tokIs(d - 1, 'var') and tokIs(d + 1, ':') then
  begin
    i := d + 2;
    while (i < gN) and not tokIs(i, ';') and not isInline do
    begin
      isInline := tokIs(i, ':=');
      i := i + 1;
    end;
  end;
  if isInline then
  begin
    if writes.count > 0 then
      exit(fail('the variable is assigned again'));
    i := d + 1;
    if tokIs(i, ':') then
      while (i < gN) and not tokIs(i, ':=') and not tokIs(i, ';') do
        i := i + 1;
    if not tokIs(i, ':=') or not valueTo(i + 1, stop) then
      exit(fail('the variable has no value to inline'));
    vb := i + 1;
    ve := stop - 1;
    if tokIs(stop, ';') then
      ownLines(tok(d - 1)^.b, tok(stop)^.e, remB, remE)
    else
      ownLines(tok(d - 1)^.b, tok(stop - 1)^.e, remB, remE);
    listAdd(edits, newEdit(remB, remE, ''));
  end
  else
  begin
    if writes.count <> 1 then
      exit(fail('the variable must be assigned exactly once'));
    w := tokOf(listGet(writes, 0));
    if (w = 0) or not (tokIs(w - 1, 'begin') or tokIs(w - 1, ';') or tokIs(w - 1, 'repeat') or
                       tokIs(w - 1, 'try') or tokIs(w - 1, 'finally') or tokIs(w - 1, 'except')) or
       not valueTo(w + 2, stop) or not tokIs(stop, ';') then
      exit(fail('the assignment is not a statement of its own'));
    vb := w + 2;
    ve := stop - 1;
    for k := 0 to reads.count - 1 do
      if tokOf(listGet(reads, k)) < w then
        exit(fail('the variable is read before it is assigned'));
    ownLines(tok(w)^.b, tok(stop)^.e, remB, remE);
    listAdd(edits, newEdit(remB, remE, ''));
    single := tokIs(d + 1, ':') and ((d = 0) or not tokIs(d - 1, ','));
    if single then
    begin
      i := d + 1;
      while (i < gN) and not tokIs(i, ';') do
        i := i + 1;
      if i >= gN then
        exit(fail('the variable''s declaration is not one this can take out'));
      ownLines(tok(d)^.b, tok(i)^.e, ob, oe);
      if tokIs(d - 1, 'var') and not (isIdent(i + 1) and tokIs(i + 2, ':')) and
         not (isIdent(i + 1) and tokIs(i + 2, ',')) then
      begin
        ownLines(tok(d - 1)^.b, tok(d - 1)^.e, vb2, ve2);
        if ve2 = ob then
          ob := vb2
        else
          exit(fail('the variable''s declaration is not one this can take out'));
      end;
      listAdd(edits, newEdit(ob, oe, ''));
    end
    else if tokIs(d + 1, ',') then
      listAdd(edits, newEdit(tok(d)^.b, tok(d + 2)^.b, ''))
    else if (d > 0) and tokIs(d - 1, ',') then
      listAdd(edits, newEdit(tok(d - 2)^.e, tok(d)^.e, ''))
    else
      exit(fail('the variable''s declaration is not one this can take out'));
  end;
  { what the value reads is not assigned before the last read }
  lastRead := 0;
  for k := 0 to reads.count - 1 do
    if tokOf(listGet(reads, k)) > lastRead then
      lastRead := tokOf(listGet(reads, k));
  for i := vb to ve do
    if tok(i)^.kind = tkIdent then
      for k := ve + 1 to lastRead - 1 do
        if (tok(k)^.s = tok(i)^.s) and tokIs(k + 1, ':=') and (tok(k)^.kind = tkIdent) then
          exit(fail('what the value reads is assigned before the variable''s last use'));
  v := textOf(vb, ve);
  plain := true;
  depth := 0;
  for i := vb to ve do
  begin
    if tokIs(i, '(') or tokIs(i, '[') then
      depth := depth + 1
    else if (tokIs(i, ')') or tokIs(i, ']')) and (depth > 0) then
      depth := depth - 1
    else if (depth = 0) and (tok(i)^.kind <> tkStr) and (tok(i)^.kind <> tkNum) and not tokIs(i, '.') and
            not tokIs(i, '^') and not ((tok(i)^.kind = tkIdent) and not isWordOperator(tok(i)^.s)) then
      plain := false;
  end;
  if not plain then
    v := '(' + v + ')';
  for k := 0 to reads.count - 1 do
  begin
    i := tokOf(listGet(reads, k));
    listAdd(edits, newEdit(tok(i)^.b, tok(i)^.e, v));
  end;
  for k := 1 to edits.count - 1 do
  begin
    q := k;
    while (q > 0) and (PTextEdit(listGet(edits, q - 1))^.b > PTextEdit(listGet(edits, q))^.b) do
    begin
      tmp := listGet(edits, q);
      listSet(edits, q, listGet(edits, q - 1));
      listSet(edits, q - 1, tmp);
      q := q - 1;
    end;
  end;
  for k := 1 to edits.count - 1 do
    if PTextEdit(listGet(edits, k))^.b < PTextEdit(listGet(edits, k - 1))^.e then
      exit(fail('the edits overlap'));
  x := PExtraction(arenaAlloc(sizeof(TExtraction)));
  x^.name := nameText(d);
  x^.edits := edits;
  inlineVariable := x;
end;

{ --- remove with --- }

{ the end that closes the block opening at i, or gN }
function blockEndOf(i: longint): longint;
var
  depth: longint;
  s: string;
begin
  depth := 0;
  while i < gN do
  begin
    if tok(i)^.kind = tkIdent then
    begin
      s := tok(i)^.s;
      if (s = 'begin') or (s = 'try') or (s = 'case') or (s = 'asm') or opensBlock(i) or opensType(i) then
        depth := depth + 1
      else if s = 'end' then
      begin
        depth := depth - 1;
        if depth = 0 then
          exit(i);
      end;
    end;
    i := i + 1;
  end;
  blockEndOf := gN;
end;

{ whether only blanks follow off on its line }
function restBlank(off: longint): boolean;
begin
  restBlank := false;
  while (off < length(gT)) and (chAt(off) <> #10) do
  begin
    if (chAt(off) <> ' ') and (chAt(off) <> #9) and (chAt(off) <> #13) then
      exit;
    off := off + 1;
  end;
  restBlank := true;
end;

{ the offset of the next line feed at or after off, or -1 }
function nextLF(off: longint): longint;
begin
  while (off < length(gT)) and (chAt(off) <> #10) do
    off := off + 1;
  if off < length(gT) then
    nextLF := off
  else
    nextLF := -1;
end;

function removeWith(const t: string; offset: longint; const uses_: TPtrList; const calls: TIntMap;
                    var why: string): PExtraction;
var
  w, k, d, depth, i, f, b, bodyEnd, q, r, rf, rl, at, wls, els, afterEnd, afterEndLine,
    beginLineEnd, withIndent, inner, delta, l, le, first, u: longint;
  recF, recL: TIntArray;
  prefix: array of string;
  nRec: longint;
  compound, inList, withAlone, endAlone, beginLast, endLineOnly, word, blank: boolean;
  s, txt: string;
  edits, inRec: TPtrList;
  x: PExtraction;
  tmp: pointer;
  ea, eb: PTextEdit;

  function fail(const m: string): PExtraction;
  begin
    why := m;
    fail := nil;
  end;

  function recordAt(off: longint): longint;
  var
    j: longint;
  begin
    recordAt := -1;
    for j := 0 to nRec - 1 do
      if (tok(recF[j])^.b = off) and (prefix[j] <> '') then
        exit(j);
  end;

begin
  removeWith := nil;
  tokensOf(t, false);
  if gN = 0 then
    exit(fail('there is no with statement here'));
  { the nearest with whose header (to its do) holds offset }
  w := gN;
  k := tokenAt(offset);
  if k > gN - 1 then
    k := gN - 1;
  while k >= 0 do
  begin
    if tokIs(k, 'with') and (tok(k)^.kind = tkIdent) then
    begin
      d := k + 1;
      depth := 0;
      while (d < gN) and not ((depth = 0) and tokIs(d, 'do')) do
      begin
        if tokIs(d, '(') or tokIs(d, '[') then
          depth := depth + 1
        else if tokIs(d, ')') or tokIs(d, ']') then
          depth := depth - 1
        else if tokIs(d, ';') then
          break;
        d := d + 1;
      end;
      if tokIs(d, 'do') and (tok(k)^.b <= offset) and (offset <= tok(d)^.e) then
        w := k;
      break;
    end;
    k := k - 1;
  end;
  if w >= gN then
    exit(fail('there is no with statement here'));
  { the records, up to do }
  nRec := 0;
  setLength(recF, 0);
  setLength(recL, 0);
  i := w + 1;
  f := i;
  depth := 0;
  while i < gN do
  begin
    if tokIs(i, '(') or tokIs(i, '[') then
      depth := depth + 1
    else if tokIs(i, ')') or tokIs(i, ']') then
      depth := depth - 1
    else if (depth = 0) and (tokIs(i, ',') or tokIs(i, 'do')) then
    begin
      if i = f then
        exit(fail('the with statement is incomplete'));
      setLength(recF, nRec + 1);
      setLength(recL, nRec + 1);
      recF[nRec] := f;
      recL[nRec] := i - 1;
      nRec := nRec + 1;
      f := i + 1;
      if tokIs(i, 'do') then
        break;
    end;
    i := i + 1;
  end;
  if (i >= gN) or (i + 1 >= gN) then
    exit(fail('the with statement is incomplete'));
  b := i + 1;
  compound := tokIs(b, 'begin');
  if compound then
  begin
    bodyEnd := blockEndOf(b);
    if bodyEnd >= gN then
      exit(fail('the with statement''s body has no end'));
  end
  else
  begin
    bodyEnd := b;
    depth := 0;
    k := b;
    while k < gN do
    begin
      s := tok(k)^.s;
      word := tok(k)^.kind = tkIdent;
      if (s = '(') or (s = '[') or (word and ((s = 'begin') or (s = 'try') or (s = 'case') or (s = 'asm') or
                                             (s = 'repeat') or opensBlock(k))) then
        depth := depth + 1
      else if (s = ')') or (s = ']') or (word and ((s = 'end') or (s = 'until'))) then
      begin
        if depth = 0 then
          break;
        depth := depth - 1;
      end
      else if (depth = 0) and (s = ';') then
        break;
      bodyEnd := k;
      k := k + 1;
    end;
  end;
  { the records: designators whose meaning the body cannot change }
  for r := 0 to nRec - 1 do
    for k := recF[r] to recL[r] do
    begin
      if tokIs(k, '(') then
        exit(fail('a record of the with statement is not a variable (it calls or converts)'));
      if mapHas(calls, tok(k)^.b) then
        exit(fail('a record of the with statement is a function''s value'));
      if tok(k)^.kind = tkIdent then
        for q := b to bodyEnd do
          if (tok(q)^.s = tok(k)^.s) and (tok(q)^.kind = tkIdent) and tokIs(q + 1, ':=') and
             ((q = 0) or not tokIs(q - 1, '.')) then
            exit(fail('the body assigns to what a record of the with statement reads'));
    end;
  { each record's text, with the prefixes of the names in it an earlier
    record of the statement gives (with a, b do) }
  setLength(prefix, nRec);
  for r := 0 to nRec - 1 do
    prefix[r] := '';
  for r := 0 to nRec - 1 do
  begin
    rf := tok(recF[r])^.b;
    rl := tok(recL[r])^.e;
    listInit(inRec);
    for k := 0 to uses_.count - 1 do
    begin
      ea := PTextEdit(listGet(uses_, k));
      if (ea^.b >= rf) and (ea^.b < rl) and (recordAt(ea^.e) >= 0) then
      begin
        listAdd(inRec, ea);
        q := inRec.count - 1;
        while (q > 0) and (PTextEdit(listGet(inRec, q - 1))^.b > PTextEdit(listGet(inRec, q))^.b) do
        begin
          tmp := listGet(inRec, q);
          listSet(inRec, q, listGet(inRec, q - 1));
          listSet(inRec, q - 1, tmp);
          q := q - 1;
        end;
      end;
    end;
    txt := '';
    at := rf;
    for k := 0 to inRec.count - 1 do
    begin
      ea := PTextEdit(listGet(inRec, k));
      txt := txt + copy(gT, at + 1, ea^.b - at) + prefix[recordAt(ea^.e)];
      at := ea^.b;
    end;
    prefix[r] := txt + copy(gT, at + 1, rl - at) + '.';
  end;
  listInit(edits);
  for k := 0 to uses_.count - 1 do
  begin
    ea := PTextEdit(listGet(uses_, k));
    u := recordAt(ea^.e);
    if (ea^.b >= tok(b)^.b) and (ea^.b < tok(bodyEnd)^.e) and (u >= 0) then
      listAdd(edits, newEdit(ea^.b, ea^.b, prefix[u]));
  end;
  { unwrap begin ... end when the with is a statement of a list }
  withAlone := length(blanksOf(tok(w)^.b, wls)) = tok(w)^.b - wls;
  els := 0;
  endAlone := false;
  if compound then
    endAlone := length(blanksOf(tok(bodyEnd)^.b, els)) = tok(bodyEnd)^.b - els;
  afterEnd := bodyEnd;
  if compound and tokIs(bodyEnd + 1, ';') then
    afterEnd := bodyEnd + 1;
  beginLast := compound and restBlank(tok(b)^.e);
  endLineOnly := compound and restBlank(tok(afterEnd)^.e);
  afterEndLine := nextLF(tok(afterEnd)^.e);
  inList := (w > 0) and (tokIs(w - 1, ';') or tokIs(w - 1, 'begin') or tokIs(w - 1, 'repeat') or
                         tokIs(w - 1, 'try') or tokIs(w - 1, 'finally') or tokIs(w - 1, 'except'));
  if compound and inList and withAlone and endAlone and beginLast and endLineOnly and (bodyEnd > b + 1) then
  begin
    beginLineEnd := nextLF(tok(b)^.e);
    listAdd(edits, newEdit(wls, beginLineEnd + 1, ''));
    if (afterEnd <> bodyEnd) and not tokIs(bodyEnd - 1, ';') then
      listAdd(edits, newEdit(tok(bodyEnd - 1)^.e, tok(bodyEnd - 1)^.e, ';'));
    if afterEndLine < 0 then
      listAdd(edits, newEdit(els, length(gT), ''))
    else
      listAdd(edits, newEdit(els, afterEndLine + 1, ''));
    { dedent the body's lines to the with's }
    withIndent := tok(w)^.b - wls;
    inner := -1;
    l := beginLineEnd + 1;
    while l < els do
    begin
      le := nextLF(l);
      first := l;
      while (first < le) and ((chAt(first) = ' ') or (chAt(first) = #9)) do
        first := first + 1;
      if (first < le) and (chAt(first) <> #13) then
        if (inner < 0) or (first - l < inner) then
          inner := first - l;
      l := le + 1;
    end;
    if inner > withIndent then
    begin
      delta := inner - withIndent;
      l := beginLineEnd + 1;
      while l < els do
      begin
        le := nextLF(l);
        blank := l + delta <= le;
        for k := l to l + delta - 1 do
          if blank and (chAt(k) <> ' ') and (chAt(k) <> #9) then
            blank := false;
        if blank then
          listAdd(edits, newEdit(l, l + delta, ''));
        l := le + 1;
      end;
    end;
  end
  else
    listAdd(edits, newEdit(tok(w)^.b, tok(b)^.b, ''));
  { by offset (stable), then check they do not overlap }
  for k := 1 to edits.count - 1 do
  begin
    q := k;
    while q > 0 do
    begin
      ea := PTextEdit(listGet(edits, q - 1));
      eb := PTextEdit(listGet(edits, q));
      if (ea^.b > eb^.b) or ((ea^.b = eb^.b) and (ea^.e > eb^.e)) then
      begin
        listSet(edits, q, ea);
        listSet(edits, q - 1, eb);
        q := q - 1;
      end
      else
        break;
    end;
  end;
  for k := 1 to edits.count - 1 do
    if PTextEdit(listGet(edits, k))^.b < PTextEdit(listGet(edits, k - 1))^.e then
      exit(fail('the edits overlap'));
  x := PExtraction(arenaAlloc(sizeof(TExtraction)));
  x^.name := 'with';
  x^.edits := edits;
  removeWith := x;
end;

{ --- encapsulate field --- }

function capitalised(const s: string): string;
begin
  capitalised := s;
  if (length(s) > 0) and (s[1] >= 'a') and (s[1] <= 'z') then
    capitalised := chr(ord(s[1]) - 32) + copy(s, 2, length(s) - 1);
end;

{ whether a token of [b, e) is the word low }
function namedIn(b, e: longint; const low: string): boolean;
var
  i: longint;
begin
  namedIn := false;
  i := tokenAt(b);
  while (i < gN) and (tok(i)^.b < e) do
  begin
    if (tok(i)^.kind = tkIdent) and (tok(i)^.s = low) then
      exit(true);
    i := i + 1;
  end;
end;

{ a word of a type's that is not a name }
function isTypeWord(const s: string): boolean;
begin
  isTypeWord := (s = 'array') or (s = 'of') or (s = 'set') or (s = 'file') or (s = 'packed') or
    (s = 'record') or (s = 'object') or (s = 'procedure') or (s = 'function') or (s = 'reference') or
    (s = 'to') or (s = 'class') or (s = 'interface') or (s = 'specialize');
end;

function encapsulateField(const t: string; decl: longint; var why: string): PEncapsulation;
var
  k, d, i, depth, fieldEnd, ls, le, els, l2: longint;
  c, ty: PTypeDecl;
  name, typeText, vis, getter, setter, fieldIndent, endIndent, secIndent, si, decls, s: string;
  x: PEncapsulation;
  ownLine: boolean;
  names, texts: TPtrList;
  bd: PBody;
  ed: PTextEdit;

  function fail(const m: string): PEncapsulation;
  begin
    why := m;
    fail := nil;
  end;

begin
  encapsulateField := nil;
  scan(t);
  c := nil;
  for k := 0 to gTypes.count - 1 do
  begin
    ty := PTypeDecl(listGet(gTypes, k));
    if (ty^.b <= decl) and (decl < ty^.endTok) and ((c = nil) or (ty^.b > c^.b)) then
      c := ty;
  end;
  if (c = nil) or (c^.kind <> 'class') then
    exit(fail('the field is not one of a class'));
  { the field: Name: Type; alone }
  d := tokenAt(decl);
  if (d >= gN) or (tok(d)^.b <> decl) or (tok(d)^.kind <> tkIdent) then
    exit(fail('there is no field here'));
  if not tokIs(d + 1, ':') or ((d > 0) and tokIs(d - 1, ',')) then
    exit(fail('the field is declared with others (a, b: T); declare it alone first'));
  if (d > 1) and tokIs(d - 1, 'var') and tokIs(d - 2, 'class') then
    exit(fail('a class var is not a field of an object'));
  i := d + 2;
  depth := 0;
  while (i < gN) and not ((depth = 0) and tokIs(i, ';')) do
  begin
    if tokIs(i, '(') or tokIs(i, '[') then
      depth := depth + 1
    else if tokIs(i, ')') or tokIs(i, ']') then
      depth := depth - 1
    else if (depth = 0) and (tok(i)^.kind = tkIdent) and ((tok(i)^.s = 'end') or (tok(i)^.s = 'record')) then
      break;
    i := i + 1;
  end;
  if not tokIs(i, ';') or (i = d + 2) then
    exit(fail('the field''s declaration is not one this can move'));
  for k := d + 2 to i - 1 do
    if ((tok(k)^.kind <> tkIdent) and not tokIs(k, '.') and not tokIs(k, '<') and not tokIs(k, '>') and
        not tokIs(k, ',')) or
       ((tok(k)^.kind = tkIdent) and (isTypeWord(tok(k)^.s) or ((k > d + 2) and isIdent(k - 1)))) then
      exit(fail('the field''s type has no name, and a getter cannot return it; declare the type first'));
  name := nameText(d);
  typeText := textOf(d + 2, i - 1);
  fieldEnd := tok(i)^.e;
  { its visibility: the last section keyword before it }
  vis := 'public';
  for k := tokenAt(c^.b) to d - 1 do
    if tok(k)^.kind = tkIdent then
    begin
      s := tok(k)^.s;
      if (s = 'private') or (s = 'protected') or (s = 'public') or (s = 'published') then
        vis := s;
    end;
  if vis = 'private' then
    vis := 'public';
  x := PEncapsulation(arenaAlloc(sizeof(TEncapsulation)));
  if (length(name) > 1) and ((name[1] = 'F') or (name[1] = 'f')) and (name[2] >= 'A') and (name[2] <= 'Z') then
  begin
    x^.field := name;
    x^.prop := copy(name, 2, length(name) - 1);
  end
  else
  begin
    x^.field := 'F' + capitalised(name);
    x^.prop := name;
  end;
  getter := 'Get' + capitalised(x^.prop);
  setter := 'Set' + capitalised(x^.prop);
  listInit(names);
  listAdd(names, newEdit(0, 0, x^.field));
  listAdd(names, newEdit(0, 0, x^.prop));
  listAdd(names, newEdit(0, 0, getter));
  listAdd(names, newEdit(0, 0, setter));
  for k := 0 to names.count - 1 do
  begin
    s := PTextEdit(listGet(names, k))^.newText;
    if (s <> name) and namedIn(c^.b, c^.e, lowerStr(s)) then
      exit(fail('the class already has a member named ''' + s + ''''));
  end;
  { the field's line goes }
  le := nextLF(fieldEnd);
  if not lineIndent(decl, ls, fieldIndent) or not restBlank(fieldEnd) then
    exit(fail('the field does not have its line to itself'));
  listInit(x^.edits);
  if le < 0 then
    listAdd(x^.edits, newEdit(ls, length(gT), ''))
  else
    listAdd(x^.edits, newEdit(ls, le + 1, ''));
  { at the end of the class: the field (private), getter, setter, property }
  ownLine := lineIndent(c^.endTok, els, endIndent);
  secIndent := endIndent;
  if c^.section <> '' then
    if lineIndent(c^.sectionAt, l2, si) then
      secIndent := si;
  if ownLine then
    decls := ''
  else
    decls := #10;
  decls := decls + secIndent + 'private'#10 + fieldIndent + x^.field + ': ' + typeText + ';'#10 +
           fieldIndent + 'function ' + getter + ': ' + typeText + ';'#10 + fieldIndent + 'procedure ' +
           setter + '(const AValue: ' + typeText + ');'#10 + secIndent + vis + #10 + fieldIndent +
           'property ' + x^.prop + ': ' + typeText + ' read ' + getter + ' write ' + setter + ';'#10;
  if not ownLine then
    decls := decls + endIndent;
  if ownLine then
    listAdd(x^.edits, newEdit(els, els, decls))
  else
    listAdd(x^.edits, newEdit(c^.endTok, c^.endTok, decls));
  listInit(texts);
  listAdd(texts, newEdit(0, 0, 'function ' + c^.name + '.' + getter + ': ' + typeText + ';'#10'begin'#10'  ' +
                               getter + ' := ' + x^.field + ';'#10'end;'));
  listAdd(texts, newEdit(0, 0, 'procedure ' + c^.name + '.' + setter + '(const AValue: ' + typeText + ');'#10 +
                               'begin'#10'  ' + x^.field + ' := AValue;'#10'end;'));
  ed := placeBodies(c, texts);
  if ed = nil then
    exit(fail('there is nowhere to put the getter''s and setter''s bodies'));
  listAdd(x^.edits, ed);
  if pos(#13#10, gT) > 0 then
    for k := 0 to x^.edits.count - 1 do
    begin
      ed := PTextEdit(listGet(x^.edits, k));
      ed^.newText := crlf(ed^.newText);
    end;
  listInit(x^.inside);
  listAdd(x^.inside, newEdit(c^.b, c^.e, ''));
  for k := 0 to gBodies.count - 1 do
  begin
    bd := PBody(listGet(gBodies, k));
    if bd^.h^.owner = c^.low then
      listAdd(x^.inside, newEdit(bd^.h^.b, bd^.e, ''));
  end;
  encapsulateField := x;
end;

{ --- make public or private, move to another unit --- }

type
  { a routine's heading at the top level of the text (not a method's, not
    a local routine's): whether it has a body (and where that ends), whether
    it is in a unit's interface }
  PPlace = ^TPlace;
  TPlace = record
    h: PHeading;
    hasBody, inIntf: boolean;
    bodyE: longint;
  end;

{ the place whose heading's name holds nameAt, in the text scanned; nil if none }
function placeAt(nameAt: longint): PPlace;
var
  impl, i, j, k: longint;
  inClass: boolean;
  h: PHeading;
  p: PPlace;
  d: PTypeDecl;
begin
  placeAt := nil;
  impl := implAt;
  i := 0;
  while i < gN do
  begin
    inClass := false;
    for k := 0 to gTypes.count - 1 do
    begin
      d := PTypeDecl(listGet(gTypes, k));
      if (d^.b <= tok(i)^.b) and (tok(i)^.b < d^.e) then
        inClass := true;
    end;
    if inClass or not routineAt(i) then
    begin
      i := i + 1;
      continue;
    end;
    h := heading(i);
    if not h^.valid then
    begin
      i := i + 1;
      continue;
    end;
    p := PPlace(arenaAlloc(sizeof(TPlace)));
    p^.h := h;
    p^.inIntf := (impl >= 0) and (h^.b < impl);
    p^.hasBody := not p^.inIntf and not h^.isForward and not h^.isExternal;
    j := h^.nextTok;
    if j < i + 1 then
      j := i + 1;
    p^.bodyE := 0;
    if p^.hasBody then
      p^.bodyE := bodyEnd(j);
    if (h^.nameB <= nameAt) and (nameAt < h^.nameE) then
    begin
      if h^.nParts = 1 then
        placeAt := p;
      exit;
    end;
    i := j;
  end;
end;

{ where a forward declaration goes in a unit's implementation: after
  implementation and its uses clause }
function implementationStart: longint;
var
  impl, i: longint;
begin
  impl := implAt;
  if impl < 0 then
    exit(-1);
  i := tokenAt(impl) + 1;
  if tokIs(i, 'uses') then
    while (i < gN) and not tokIs(i, ';') do
      i := i + 1;
  if (i < gN) and tokIs(i, ';') then
    implementationStart := tok(i)^.e
  else
    implementationStart := tok(tokenAt(impl))^.e;
end;

function trimmed(const s: string): string;
var
  a, z: longint;
begin
  a := 1;
  z := length(s);
  while (a <= z) and (s[a] <= ' ') do
    a := a + 1;
  while (z >= a) and (s[z] <= ' ') do
    z := z - 1;
  trimmed := copy(s, a, z - a + 1);
end;

function countCh(const s: string; c: char): longint;
var
  k, n: longint;
begin
  n := 0;
  for k := 1 to length(s) do
    if s[k] = c then
      n := n + 1;
  countCh := n;
end;

{ the lines of [b, e), with a blank line after them (if there is one) and
  the comment lines right above them }
procedure withComments(b, e: longint; var ob, oe: longint);
var
  lb, le, nx, k, ps: longint;
  blank, comment: boolean;
  line: string;
begin
  ownLines(b, e, lb, le);
  if (lb <> b) or (le = e) then
  begin
    ob := b;
    oe := e;
    exit;
  end;
  nx := nextLF(le);
  if nx >= 0 then
  begin
    blank := true;
    for k := le to nx - 1 do
      if (chAt(k) <> ' ') and (chAt(k) <> #9) and (chAt(k) <> #13) then
        blank := false;
    if blank then
      le := nx + 1;
  end;
  while lb > 0 do
  begin
    k := lb - 2;
    while (k >= 0) and (chAt(k) <> #10) do
      k := k - 1;
    ps := k + 1;
    line := trimmed(copy(gT, ps + 1, lb - ps));
    comment := (copy(line, 1, 2) = '//') or
               ((copy(line, 1, 1) = '{') and (copy(line, 1, 2) <> '{$') and (copy(line, length(line), 1) = '}') and
                (countCh(line, '{') = 1) and (countCh(line, '}') = 1));
    if not comment then
      break;
    lb := ps;
  end;
  ob := lb;
  oe := le;
end;

{ the places of a routine's headings (names: PTextEdit b) in the text
  scanned; false, and why, if one is not such a heading }
function placesOf(const names: TPtrList; var ps: TPtrList; var why: string): boolean;
var
  k: longint;
  p: PPlace;
begin
  placesOf := false;
  listInit(ps);
  for k := 0 to names.count - 1 do
  begin
    p := placeAt(PTextEdit(listGet(names, k))^.b);
    if p = nil then
    begin
      why := 'the routine is a method, a local routine, or not one this can move';
      exit;
    end;
    listAdd(ps, p);
  end;
  placesOf := true;
end;

procedure sortEdits(var edits: TPtrList);
var
  k, q: longint;
  tmp: pointer;
begin
  for k := 1 to edits.count - 1 do
  begin
    q := k;
    while (q > 0) and (PTextEdit(listGet(edits, q - 1))^.b > PTextEdit(listGet(edits, q))^.b) do
    begin
      tmp := listGet(edits, q);
      listSet(edits, q, listGet(edits, q - 1));
      listSet(edits, q - 1, tmp);
      q := q - 1;
    end;
  end;
end;

function changeVisibility(const t: string; const names, uses_: TPtrList; public_: boolean;
                          var edits: TPtrList; var why: string): boolean;
var
  impl, k, ls, b, e, f, at, z: longint;
  ps, forwards: TPtrList;
  p, body, intf: PPlace;
  indent, head, low: string;
  above: boolean;
  ed: PTextEdit;
begin
  changeVisibility := false;
  listInit(edits);
  scan(t);
  impl := implAt;
  if impl < 0 then
  begin
    why := 'the routine is not in a unit';
    exit;
  end;
  if not placesOf(names, ps, why) then
    exit;
  body := nil;
  intf := nil;
  listInit(forwards);
  for k := 0 to ps.count - 1 do
  begin
    p := PPlace(listGet(ps, k));
    if p^.hasBody then
    begin
      if body = nil then
        body := p
      else
        body := nil;
    end
    else if p^.inIntf then
      intf := p
    else if p^.h^.isForward then
      listAdd(forwards, p);
  end;
  if body = nil then
  begin
    why := 'the routine does not have one body in this unit';
    exit;
  end;
  if public_ then
  begin
    if intf <> nil then
    begin
      why := 'the routine is already in the interface';
      exit;
    end;
    lineIndent(impl, ls, indent);
    if forwards.count = 0 then
      head := copy(gT, body^.h^.b + 1, body^.h^.e - body^.h^.b)
    else
    begin
      p := PPlace(listGet(forwards, 0));
      head := copy(gT, p^.h^.b + 1, p^.h^.e - p^.h^.b);
      { its directives, without forward }
      low := lowerStr(head);
      f := 0;
      for k := length(low) - 6 downto 1 do
        if (f = 0) and (copy(low, k, 7) = 'forward') then
          f := k;
      if f > 0 then
      begin
        z := f;
        while (z <= length(head)) and (head[z] <> ';') do
          z := z + 1;
        b := f;
        while (b > 1) and ((head[b - 1] = ' ') or (head[b - 1] = #9)) do
          b := b - 1;
        if z > length(head) then
          head := copy(head, 1, b - 1)
        else
          head := copy(head, 1, b - 1) + copy(head, z + 1, length(head) - z);
      end;
    end;
    listAdd(edits, newEdit(ls, ls, head + #10#10));
    for k := 0 to forwards.count - 1 do
    begin
      p := PPlace(listGet(forwards, k));
      ownLines(p^.h^.b, p^.h^.e, b, e);
      listAdd(edits, newEdit(b, e, ''));
    end;
  end
  else
  begin
    if intf = nil then
    begin
      why := 'the routine is not in the interface';
      exit;
    end;
    ownLines(intf^.h^.b, intf^.h^.e, b, e);
    listAdd(edits, newEdit(b, e, ''));
    above := false;
    for k := 0 to uses_.count - 1 do
      if (PTextEdit(listGet(uses_, k))^.b > impl) and (PTextEdit(listGet(uses_, k))^.b < body^.h^.b) then
        above := true;
    if above and (forwards.count = 0) then
    begin
      at := implementationStart;
      listAdd(edits, newEdit(at, at, #10#10 + copy(gT, intf^.h^.b + 1, intf^.h^.e - intf^.h^.b) + ' forward;'));
    end;
  end;
  sortEdits(edits);
  if pos(#13#10, gT) > 0 then
    for k := 0 to edits.count - 1 do
    begin
      ed := PTextEdit(listGet(edits, k));
      ed^.newText := crlf(ed^.newText);
    end;
  changeVisibility := true;
end;

function moveRoutine(const src: string; const names: TPtrList; const dest: string;
                     var srcEdits, destEdits: TPtrList; var why: string): boolean;
var
  ps: TPtrList;
  k, bb, be, b, e, dImpl, ls, asAt: longint;
  p, body, intf: PPlace;
  head, txt, indent: string;
  ownLine: boolean;
  ed: PTextEdit;
begin
  moveRoutine := false;
  listInit(srcEdits);
  listInit(destEdits);
  scan(src);
  if not placesOf(names, ps, why) then
    exit;
  body := nil;
  intf := nil;
  for k := 0 to ps.count - 1 do
  begin
    p := PPlace(listGet(ps, k));
    if p^.hasBody then
    begin
      if body = nil then
        body := p
      else
        body := nil;
    end
    else if p^.inIntf then
      intf := p;
  end;
  if body = nil then
  begin
    why := 'the routine does not have one body in this file';
    exit;
  end;
  { out of the source: the body (with its comments), the other headings }
  withComments(body^.h^.b, body^.bodyE, bb, be);
  listAdd(srcEdits, newEdit(bb, be, ''));
  for k := 0 to ps.count - 1 do
  begin
    p := PPlace(listGet(ps, k));
    if p <> body then
    begin
      ownLines(p^.h^.b, p^.h^.e, b, e);
      listAdd(srcEdits, newEdit(b, e, ''));
    end;
  end;
  sortEdits(srcEdits);
  for k := 1 to srcEdits.count - 1 do
    if PTextEdit(listGet(srcEdits, k))^.b < PTextEdit(listGet(srcEdits, k - 1))^.e then
    begin
      why := 'the routine''s headings overlap';
      exit;
    end;
  if intf <> nil then
    head := copy(gT, intf^.h^.b + 1, intf^.h^.e - intf^.h^.b)
  else
    head := copy(gT, body^.h^.b + 1, body^.h^.e - body^.h^.b);
  txt := copy(gT, bb + 1, body^.bodyE - bb);
  { into the other unit: its heading in the interface, the body before the
    end of the implementation }
  scan(dest);
  dImpl := implAt;
  if (dImpl < 0) or (gAnchor < 0) then
  begin
    why := 'the other unit has no implementation section to put it in';
    exit;
  end;
  lineIndent(dImpl, ls, indent);
  listAdd(destEdits, newEdit(ls, ls, head + #10#10));
  ownLine := lineIndent(gAnchor, asAt, indent);
  if ownLine then
    listAdd(destEdits, newEdit(asAt, asAt, txt + #10#10))
  else
    listAdd(destEdits, newEdit(gAnchor, gAnchor, #10 + txt + #10#10));
  if pos(#13#10, gT) > 0 then
    for k := 0 to destEdits.count - 1 do
    begin
      ed := PTextEdit(listGet(destEdits, k));
      ed^.newText := crlf(ed^.newText);
    end;
  moveRoutine := true;
end;

end.
