{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pclex;
{$H+} { strings of any length (DIALECT.md section 2) }
{ The lexer of the self-hosted compiler; a port of src/lexer/Lexer.cpp.
  Token kinds come from include/p3/Lexer/TokenKinds.def through the
  generated tokens.inc.

  ISO 7185 tokens plus, with --mode=tp, Turbo/FPC ones: // comments,
  $hex %bin &oct numbers, #13 character codes glued to strings, '@'.
  Comments starting with '$' are directives: R+/R- and Q+/Q- switch
  runtime checks (recorded for code generation), I file includes a file.
  Conditional compilation (DEFINE, UNDEF, IFDEF, IFNDEF, IF, ELSEIF, ELSE,
  ENDIF, IFEND) is done here: the text of a branch that is not compiled is
  skipped, and only its comments, strings and conditional directives are
  recognized. }

interface

uses pcsys, pcutil, pcdiag;

{$I tokens.inc}

type
  TLangMode = (lmISO, lmTP, lmObjFPC);
  TSafeLevel = (slStandard, slChecked, slVerified);

  TToken = record
    kind: TTokenKind;
    loc: TLoc;
    len: longint;      { bytes of source text }
    name: PName;       { identifiers: the lower-case name }
    strValue: PName;   { string literals: the value, quotes removed }
    intValue: int64;   { integer literals: 64 bits, read as unsigned }
    based: boolean;    { integer literals written $FF, %1010 or &17 }
    wideChar: longint; { string literals: a lone code above 255, or 0 }
    template: boolean; { string literals written between backticks }
    realValue: double; { real literals }
  end;

  { swWrap: no directive; unchecked blocks: integer values converted to a
    narrower integer type wrap instead of being range-checked }
  TCheckSwitch = (swRange, swOverflow, swWrap, swTypedAddress, swPointerMath,
                  swUnsafe, swMemTracking, swHeapStats, swAssertions, swContracts);

  PIncludeFrame = ^TIncludeFrame;
  TIncludeFrame = record
    fid: longint;
    cur: int64;
  end;

  { a macro's value: [b, e) of buffer fid (in the define directive) }
  PMacro = ^TMacro;
  TMacro = record
    fid: longint;       { 0: the value of a -d symbol, for $IF only }
    data: PCharArray;
    b, e: int64;
  end;

  { where to continue after a macro's value: buffer, offset, end }
  PMacroFrame = ^TMacroFrame;
  TMacroFrame = record
    fid: longint;
    cur, len: int64;
  end;

  TLexer = record
    mode: TLangMode;
    fid: longint;       { the buffer being read }
    data: PCharArray;
    len: int64;
    cur: int64;         { offset of the next character }
    includes: TPtrList; { of PIncludeFrame: the including buffers }
    hasPendingInclude: boolean;
    pendingInclude: TBuf; { the file named by the last include directive }
    pendingIncludeLoc: TLoc;
    { conditional compilation: the defined symbols (upper-case name id ->
      non-nil) and the open conditionals (of PConditional), innermost last }
    defines: TIntMap;
    { the values that -d NAME=value gives symbols (of PMacro), for $IF only:
      unlike a macro's, they do not expand in code }
    defineValues: TIntMap;
    conds: TPtrList;
    corbaInterfaces: boolean; { $interfaces corba (default: com) }
    advancedRecords: boolean; { $modeswitch advancedrecords }
    typeHelpers: boolean; { $modeswitch typehelpers }
    delphiMode: boolean; { $mode delphi (objfpc; in part) }
    mainFid: longint;    { the file being lexed, not an included one }
    raceChecks: boolean; { $modeswitch racechecks (p3's own) }
    nullSafe: boolean; { $nullsafe on (p3's own, objfpc) }
    nilPointers: boolean; { $nilpointers on (p3's own, tp/objfpc) }
    longStrings: boolean; { H+: string is an ansistring }
    { macros ($macro on, $define NAME := value, as in Free Pascal): upper-
      case name id -> PMacro; a use of NAME lexes its value (macroStack:
      the places to continue at, of PMacroFrame, innermost last); expanded
      tokens have the value's locations }
    macrosOn: boolean;
    inlineOn: boolean; { $inline on (the default in objfpc mode) }
    { $coperators on: += -= *= /= are tokens (the default except in ISO
      mode, as in Free Pascal, where it is on in every mode) }
    cOperators: boolean;
    { mode switches that p3 lets a program turn on or off in any mode
      ($modeswitch result|out|defaultparameters); on in objfpc mode }
    resultSwitch, outSwitch, defaultParamsSwitch: boolean;
    { $scopedenums on: the values of the enumerations declared after it are
      reached only through their type (TColor.Red) }
    scopedEnums: boolean;
    { $packrecords N / $align N / $aN: the largest alignment of the fields
      of the records declared after it (1, 2, 4, 8, 16 or 32); 0: the
      natural (C) layout }
    packRecords: longint;
    { $push: the local switches saved, of PSavedSwitches, innermost last
      ($pop restores them), as in Free Pascal (mode switches and $macro
      are not local) }
    switchStack: TPtrList;
    macros: TIntMap;
    macroStack: TPtrList;
    macroExpansions: longint;
    macroLimitWarned: boolean;
    { declared(NAME) in $IF (Free Pascal): the names declared so far (name
      id -> non-nil), which the parser adds, innermost scope last (a
      routine's own); of PIntMap }
    nameScopes: TPtrList;
    { what the used units declare (declared()), and the unit names that can
      qualify a name (unit.name): name id -> non-nil }
    unitDeclared: TIntMap;
    unitQualifiers: TIntMap;
    unitPrefixes: TIntMap; { acme and acme.net, of unit acme.net.http }
    { template strings whose interpolation is being lexed: a closing brace
      continues the innermost one }
    templateDepth: longint;
    { after `asm`, up to its `end`: lexAsm forms the tokens }
    inAsm: boolean;
    asmIntel: boolean; { $asmmode intel }
  end;

  PIntMap = ^TIntMap;
  { called before declared(NAME) is evaluated: the parser declares the used
    units' names (loading them when first needed) }
  TBeforeDeclared = procedure(var lx: TLexer);

var
  beforeDeclared: TBeforeDeclared;
  { -I directories, searched for included files after the including
    file's directory. }
  includeDirs: TPtrList; { of PName }
  { -d symbols (NAME, NAME=value), defined in every file }
  commandLineDefines: TPtrList; { of PName }
  { the sources in Delphi mode ($mode delphi, --mode=delphi): file id -> non-nil }
  delphiFiles: TIntMap;
  { --mode=delphi: the program's own files start as after $mode delphi (not
    the units of p3's library) }
  delphiDefault: boolean;
  { the letters of the switches ($IFOPT) that the command line or the project
    turns on, where no directive says otherwise }
  defaultSwitches: set of char;
  { are pointers of 4 bytes on the program's target? }
  smallPointers: boolean;

{ A symbol as -d and the project's "defines" give it: NAME, NAME=value or (as
  Free Pascal writes it) NAME:=value. False if its name is not an identifier
  or its value is not one line of text. }
function splitDefine(const s: string; var name, value: string; var hasValue: boolean): boolean;
procedure lexInit(var lx: TLexer; fid: longint; mode: TLangMode);
{ The file starts as after $mode delphi (--mode=delphi): no warning. }
procedure lexStartInDelphiMode(var lx: TLexer);
procedure lexNext(var lx: TLexer; var t: TToken);
{ Removes what a template string's layout adds to its text. chunks (of
  PName, replaced): the text between its interpolations, in order (line
  ends are #10). A line break right after the opening backtick goes, and
  so does a last line of only blanks, with its line break. Then the lines
  lose the indentation they all share (blanks and tabs count alike; that
  last line's counts too, lines of only blanks do not and are emptied).
  Text on the opening backtick's line is left as it is. }
procedure dedentTemplate(var chunks: TPtrList);

{ declared(NAME): name is declared from here on, in the current scope or
  (global) the outermost one; a routine's in a scope of its own. }
procedure lexDeclareName(var lx: TLexer; name: PName; global: boolean);
procedure lexPushNames(var lx: TLexer);
procedure lexPopNames(var lx: TLexer);
{ the predeclared names (of PName, lower case), which declared(NAME) sees }
procedure lexSetPredeclared(const names: TPtrList);
function lexIsDeclared(var lx: TLexer; name: PName): boolean;
{ the names the used units declare (a name of the program's own that is the
  same hides them) }
procedure lexDeclareUnitName(var lx: TLexer; name: PName);
{ unit.name: name is a used unit's (or the unit being parsed) }
procedure lexAddUnitQualifier(var lx: TLexer; name: PName);
function lexIsUnitQualifier(var lx: TLexer; name: PName): boolean;
{ can a '.' and more follow name in the name of such a unit? }
function lexIsUnitPrefix(var lx: TLexer; name: PName): boolean;
{ whether the program has declared name itself (a variable that hides a unit) }
function lexIsDeclaredByProgram(var lx: TLexer; name: PName): boolean;

{ The text of t as written. }
function tokenText(const t: TToken): string;
procedure bufAddTokenText(var b: TBuf; const t: TToken);
function tokenEnd(const t: TToken): TLoc;
function tokenRange(const t: TToken): TRange;

{ Is switch sw on at loc? Directives seen so far in loc's file before loc
  decide; otherwise the default from the command line. }
function checkEnabled(sw: TCheckSwitch; loc: TLoc; default: boolean): boolean;
{ Where the program turns safety checks off or on for a region (p3 --verbose
  lists them): the parser records unsafe, unchecked and checked blocks and
  expressions. A unit parsed more than once is recorded more than once. }
const
  smkUnsafeBlock = 0;
  smkUnsafeExpr = 1;
  smkUncheckedBlock = 2;
  smkUncheckedExpr = 3;
  smkCheckedBlock = 4;
  smkCheckedExpr = 5;
  { only for --report-unsafe (what a build relied on): an escape-hatch
    construct used outside unsafe (its text says which), an external
    declaration, a range or overflow switch turned off, unchecked pointer
    arithmetic and allocation tracking turned off }
  smkEscape = 6;
  smkExternal = 7;
  smkRangeOff = 8;
  smkOverflowOff = 9;
  smkPointerMathUnchecked = 10;
  smkMemTrackingOff = 11;
  smkChecksProved = 12; { -felide-proved-checks: its text is the routine }
  { an asm block (for --verbose too): its text is
    "routine|processor|syntax|registers", the last ones between commas
    ("VOLATILE": those a call may change) }
  smkAsmBlock = 13;

procedure addSafetyMark(kind: longint; loc: TLoc);
procedure addSafetyMarkText(kind: longint; loc: TLoc; const text: string);
function safetyMarkCount: longint;
procedure safetyMark(i: longint; var kind: longint; var loc: TLoc);
function safetyMarkText(i: longint): string;
procedure clearSafetyMarks;

{ A switch state the parser sets at loc (checked / unchecked blocks), and
  the state at loc (-1: the default). }
procedure addCheckState(loc: TLoc; sw: TCheckSwitch; state: longint);
function checkStateAt(sw: TCheckSwitch; loc: TLoc): longint;

{ What the files say with $heapstats: 0 nothing (or off), 1 on, 2 report,
  3 debug
  (one setting for the whole module) }
function heapStatsRequested: longint;

{ Is name (lower case) a reserved word in mode m? }
function lexIsKeyword(const name: string; m: TLangMode): boolean;

implementation

type
  PKeyword = ^TKeywordInfo;

  PDirective = ^TDirective;
  { state: 0 off, 1 on, -1 the default (the command line's; $pop of a
    $push before any switch) }
  TDirective = record
    loc: TLoc;
    fid: longint;
    sw: TCheckSwitch;
    state: longint;
  end;

  PSavedSwitches = ^TSavedSwitches;
  TSavedSwitches = record
    longStrings, corbaInterfaces, inlineOn, scopedEnums, nullSafe,
      nilPointers: boolean;
    packRecords: longint;
    range, assertions, contracts, overflow, typedAddress, pointerMath, unsafeState,
      memTracking: longint; { as TDirective.state }
    asmIntel: boolean;
  end;

var
  keywordMap: TIntMap; { name id -> PKeyword }
  keywordsReady: boolean;
  directives: TPtrList; { of PDirective, in source order }

type
  PConditional = ^TConditional;
  TConditional = record
    loc: TLoc;            { the opening directive }
    name: string[8];      { its directive, e.g. '$IFDEF' }
    parentActive: boolean; { the text around the conditional is compiled }
    active: boolean;      { the current branch is compiled }
    taken: boolean;       { some branch has been compiled }
    seenElse: boolean;
    depth: longint;       { include depth of the opening directive }
  end;

procedure initKeywords;
var
  i: longint;
  k: PKeyword;
begin
  mapInit(keywordMap);
  for i := 1 to numKeywords do
  begin
    k := PKeyword(arenaAlloc(sizeof(TKeywordInfo)));
    k^ := keywords[i];
    mapPut(keywordMap, intern(k^.spelling)^.id, k);
  end;
  keywordsReady := true;
end;

{ --- Character classes (ASCII, like llvm::isAlpha etc.) --- }

function isAlpha(c: char): boolean;
begin
  isAlpha := ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z'));
end;

function isDigit(c: char): boolean;
  ensures result = ((c >= '0') and (c <= '9'));
  modifies nothing;
begin
  isDigit := (c >= '0') and (c <= '9');
end;

function isAlnum(c: char): boolean;
begin
  isAlnum := isAlpha(c) or isDigit(c);
end;

function isHexDigit(c: char): boolean;
begin
  isHexDigit := isDigit(c) or ((c >= 'a') and (c <= 'f')) or
                ((c >= 'A') and (c <= 'F'));
end;

function isIdentStart(c: char): boolean;
begin
  isIdentStart := isAlpha(c) or (c = '_');
end;

function isIdentBody(c: char): boolean;
begin
  isIdentBody := isAlnum(c) or (c = '_');
end;

{ --- Buffer access --- }

{ The character at offset i of the current buffer; #0 at and after its
  end (buffers are NUL-terminated, so peeking one past is safe). }
function at(const lx: TLexer; i: int64): char;
begin
  if i >= lx.len then
    at := #0
  else
  begin
    {$R-}
    at := lx.data^[i];
    {$R+}
  end;
end;

{ The characters [b, e) of the current buffer. }
function copyChars(const lx: TLexer; b, e: int64): string;
var
  s: string;
begin
  s := '';
  while b < e do
  begin
    s := s + at(lx, b);
    b := b + 1;
  end;
  copyChars := s;
end;

function locOf(const lx: TLexer; offset: int64): TLoc;
begin
  locOf := smFileStart(lx.fid) + TLoc(offset);
end;

procedure setBuffer(var lx: TLexer; fid: longint; cur: int64);
begin
  lx.fid := fid;
  lx.data := smFileData(fid);
  lx.len := smFileLen(fid);
  lx.cur := cur;
end;

function upperName(const s: string): PName;
var
  i: longint;
  u: string;
begin
  u := s;
  for i := 1 to length(u) do
    if (u[i] >= 'a') and (u[i] <= 'z') then
      u[i] := chr(ord(u[i]) - 32);
  upperName := intern(u);
end;

procedure defineSymbol(var lx: TLexer; const s: string; isOn: boolean);
begin
  if isOn then
    mapPut(lx.defines, upperName(s)^.id, upperName(s))
  else
    mapPut(lx.defines, upperName(s)^.id, nil);
end;

function splitDefine(const s: string; var name, value: string; var hasValue: boolean): boolean;
var
  i, n: longint;
begin
  splitDefine := false;
  value := '';
  hasValue := false;
  n := 0;
  while (n < length(s)) and isIdentBody(s[n + 1]) do
  begin
    invariant n >= 0;
    invariant n <= length(s);
    n := n + 1;
  end;
  name := copy(s, 1, n);
  if n = 0 then
    exit;
  if not isIdentStart(s[1]) then
    exit;
  if n = length(s) then
    exit(true);
  value := copy(s, n + 1, length(s) - n);
  if copy(value, 1, 2) = ':=' then
    value := copy(value, 3, length(value))
  else if copy(value, 1, 1) = '=' then
    value := copy(value, 2, length(value))
  else
    exit;
  for i := 1 to length(value) do
    if value[i] < ' ' then
      exit;
  while (length(value) > 0) and (value[1] = ' ') do
    value := copy(value, 2, length(value));
  while (length(value) > 0) and (value[length(value)] = ' ') do
    value := copy(value, 1, length(value) - 1);
  hasValue := true;
  splitDefine := true;
end;

{ Defines the symbols of -d and the project: of two values, the last. }
procedure defineCommandLine(var lx: TLexer);
var
  i, j: longint;
  name, value: string;
  hasValue: boolean;
  m: PMacro;
begin
  for i := 0 to commandLineDefines.count - 1 do
    if splitDefine(nameStr(PName(listGet(commandLineDefines, i))), name, value, hasValue) then
    begin
      defineSymbol(lx, name, true);
      if hasValue then
      begin
        m := PMacro(arenaAlloc(sizeof(TMacro)));
        m^.fid := 0;
        m^.data := PCharArray(arenaAlloc(length(value) + 1));
        for j := 1 to length(value) do
          m^.data^[j - 1] := value[j];
        m^.data^[length(value)] := #0;
        m^.b := 0;
        m^.e := length(value);
        mapPut(lx.defineValues, upperName(name)^.id, m);
      end;
    end;
end;

function isDefined(const lx: TLexer; const s: string): boolean;
begin
  isDefined := mapGet(lx.defines, upperName(s)^.id) <> nil;
end;

var
  predeclared: TIntMap;
  hasPredeclared: boolean;

procedure lexPushNames(var lx: TLexer);
var
  m: PIntMap;
begin
  m := PIntMap(arenaAlloc(sizeof(TIntMap)));
  mapInit(m^);
  listAdd(lx.nameScopes, m);
end;

procedure lexPopNames(var lx: TLexer);
var
  ignored: pointer;
begin
  if lx.nameScopes.count > 1 then
    ignored := listPop(lx.nameScopes);
end;

procedure lexDeclareName(var lx: TLexer; name: PName; global: boolean);
begin
  if global then
    mapPut(PIntMap(listGet(lx.nameScopes, 0))^, name^.id, name)
  else
    mapPut(PIntMap(listGet(lx.nameScopes, lx.nameScopes.count - 1))^, name^.id, name);
end;

procedure lexSetPredeclared(const names: TPtrList);
var
  i: longint;
begin
  mapInit(predeclared);
  for i := 0 to names.count - 1 do
    mapPut(predeclared, PName(listGet(names, i))^.id, listGet(names, i));
  hasPredeclared := true;
end;

function lexIsDeclaredByProgram(var lx: TLexer; name: PName): boolean;
var
  i: longint;
begin
  if assigned(beforeDeclared) then
    beforeDeclared(lx);
  for i := 0 to lx.nameScopes.count - 1 do
    if mapGet(PIntMap(listGet(lx.nameScopes, i))^, name^.id) <> nil then
      exit(true);
  lexIsDeclaredByProgram := false;
end;

function lexIsDeclared(var lx: TLexer; name: PName): boolean;
begin
  lexIsDeclared := lexIsDeclaredByProgram(lx, name) or
    (mapGet(lx.unitDeclared, name^.id) <> nil) or
    (hasPredeclared and (mapGet(predeclared, name^.id) <> nil));
end;

procedure lexDeclareUnitName(var lx: TLexer; name: PName);
begin
  mapPut(lx.unitDeclared, name^.id, name);
end;

procedure lexAddUnitQualifier(var lx: TLexer; name: PName);
var
  s: string;
  i: longint;
  prefix: PName;
begin
  mapPut(lx.unitQualifiers, name^.id, name);
  s := nameStr(name);
  for i := 2 to length(s) do
    if s[i] = '.' then
    begin
      prefix := intern(copy(s, 1, i - 1));
      mapPut(lx.unitPrefixes, prefix^.id, prefix);
    end;
end;

function lexIsUnitQualifier(var lx: TLexer; name: PName): boolean;
begin
  lexIsUnitQualifier := mapGet(lx.unitQualifiers, name^.id) <> nil;
end;

function lexIsUnitPrefix(var lx: TLexer; name: PName): boolean;
begin
  lexIsUnitPrefix := mapGet(lx.unitPrefixes, name^.id) <> nil;
end;

procedure lexInit(var lx: TLexer; fid: longint; mode: TLangMode);
var
  i: longint;
begin
  listInit(lx.nameScopes);
  mapInit(lx.unitDeclared);
  mapInit(lx.unitQualifiers);
  mapInit(lx.unitPrefixes);
  lexPushNames(lx); { the file's own declarations (declared()) }
  if not keywordsReady then
    initKeywords;
  lx.mode := mode;
  setBuffer(lx, fid, smTextStart(fid));
  listInit(lx.includes);
  lx.hasPendingInclude := false;
  bufInit(lx.pendingInclude);
  lx.pendingIncludeLoc := noLoc;
  mapInit(lx.defines);
  mapInit(lx.defineValues);
  listInit(lx.conds);
  lx.corbaInterfaces := false;
  lx.advancedRecords := false;
  lx.typeHelpers := false;
  lx.delphiMode := false;
  lx.mainFid := fid;
  mapPut(delphiFiles, fid, nil);
  lx.raceChecks := false;
  lx.nullSafe := false;
  lx.nilPointers := false;
  lx.longStrings := false;
  lx.macrosOn := false;
  lx.inlineOn := mode = lmObjFPC;
  lx.cOperators := mode <> lmISO;
  lx.templateDepth := 0;
  lx.inAsm := false;
  lx.asmIntel := false;
  lx.resultSwitch := mode = lmObjFPC;
  lx.outSwitch := mode = lmObjFPC;
  lx.defaultParamsSwitch := mode = lmObjFPC;
  lx.scopedEnums := false;
  lx.packRecords := 0;
  listInit(lx.switchStack);
  mapInit(lx.macros);
  listInit(lx.macroStack);
  lx.macroExpansions := 0;
  lx.macroLimitWarned := false;
  defineSymbol(lx, 'P3', true);
  if mode = lmISO then
    defineSymbol(lx, 'P3_ISO', true)
  else if mode = lmTP then
    defineSymbol(lx, 'P3_TP', true)
  else
    defineSymbol(lx, 'P3_OBJFPC', true);
  defineCommandLine(lx);
end;

procedure lexStartInDelphiMode(var lx: TLexer);
begin
  lx.advancedRecords := true;
  lx.typeHelpers := false;
  lx.longStrings := true;
  lx.delphiMode := true;
  mapPut(delphiFiles, lx.mainFid, @delphiFiles);
end;

procedure formToken(var lx: TLexer; var t: TToken; k: TTokenKind; start: int64);
begin
  t.kind := k;
  t.loc := locOf(lx, start);
  t.len := longint(lx.cur - start);
  t.name := nil;
  t.strValue := nil;
  t.intValue := 0;
  t.based := false;
  t.wideChar := 0;
  t.template := false;
  t.realValue := 0;
end;

function tokenText(const t: TToken): string;
var
  s: string;
  fid, i, n: longint;
  data: PCharArray;
  off: int64;
begin
  s := '';
  fid := smFileOf(t.loc);
  if fid = 0 then
    exit('');
  data := smFileData(fid);
  off := t.loc - smFileStart(fid);
  n := t.len;
  {$R-}
  for i := 0 to n - 1 do
    s := s + data^[off + i];
  {$R+}
  tokenText := s;
end;

procedure bufAddTokenText(var b: TBuf; const t: TToken);
  requires t.loc >= 0;
var
  fid: longint;
begin
  fid := smFileOf(t.loc);
  if fid <> 0 then
    bufAddChars(b, smFileData(fid), t.loc - smFileStart(fid), t.len);
end;

function tokenEnd(const t: TToken): TLoc;
  requires (t.len >= 0) and (t.loc <= 2147483647 - t.len);
begin
  tokenEnd := t.loc + t.len;
end;

function tokenRange(const t: TToken): TRange;
  requires (t.len >= 0) and (t.loc <= 2147483647 - t.len);
begin
  tokenRange := makeRange(t.loc, t.loc + t.len);
end;

{ --- Directives --- }

procedure addDirectiveState(const lx: TLexer; loc: TLoc; sw: TCheckSwitch;
                            state: longint);
var
  d: PDirective;
begin
  d := PDirective(arenaAlloc(sizeof(TDirective)));
  d^.loc := loc;
  d^.fid := lx.fid;
  d^.sw := sw;
  d^.state := state;
  listAdd(directives, d);
end;

procedure addDirective(const lx: TLexer; loc: TLoc; sw: TCheckSwitch; isOn: boolean);
begin
  addDirectiveState(lx, loc, sw, ord(isOn));
end;

{ The state of switch sw at loc as the switches so far set it (in loc's
  file): that of the last event at or before loc (of those at the same
  place, the last recorded); -1 (the default) if none. }
function directiveStateAt(sw: TCheckSwitch; loc: TLoc): longint;
var
  i, fid: longint;
  d: PDirective;
  found: boolean;
  at: TLoc;
begin
  directiveStateAt := -1;
  fid := smFileOf(loc);
  found := false;
  at := 0;
  for i := 0 to directives.count - 1 do
  begin
    d := PDirective(listGet(directives, i));
    if (d^.sw = sw) and (fid <> 0) and (d^.fid = fid) and (d^.loc <= loc) then
      if not found or (d^.loc >= at) then
      begin
        directiveStateAt := d^.state;
        at := d^.loc;
        found := true;
      end;
  end;
end;

type
  PSafetyMark = ^TSafetyMark;
  TSafetyMark = record
    kind: longint;
    loc: TLoc;
    text: string;
  end;

var
  safetyMarks: TPtrList; { of PSafetyMark }
  safetyMarksReady: boolean;

procedure addSafetyMark(kind: longint; loc: TLoc);
begin
  addSafetyMarkText(kind, loc, '');
end;

procedure addSafetyMarkText(kind: longint; loc: TLoc; const text: string);
var
  m: PSafetyMark;
begin
  if loc = 0 then
    exit;
  if not safetyMarksReady then
  begin
    listInit(safetyMarks);
    safetyMarksReady := true;
  end;
  m := PSafetyMark(arenaAlloc(sizeof(TSafetyMark)));
  m^.kind := kind;
  m^.loc := loc;
  m^.text := text;
  listAdd(safetyMarks, m);
end;

function safetyMarkCount: longint;
begin
  if safetyMarksReady then
    safetyMarkCount := safetyMarks.count
  else
    safetyMarkCount := 0;
end;

procedure safetyMark(i: longint; var kind: longint; var loc: TLoc);
begin
  kind := PSafetyMark(listGet(safetyMarks, i))^.kind;
  loc := PSafetyMark(listGet(safetyMarks, i))^.loc;
end;

function safetyMarkText(i: longint): string;
begin
  safetyMarkText := PSafetyMark(listGet(safetyMarks, i))^.text;
end;

procedure clearSafetyMarks;
begin
  if safetyMarksReady then
    listClear(safetyMarks);
end;

procedure addCheckState(loc: TLoc; sw: TCheckSwitch; state: longint);
var
  d: PDirective;
begin
  if smFileOf(loc) = 0 then
    exit;
  d := PDirective(arenaAlloc(sizeof(TDirective)));
  d^.loc := loc;
  d^.fid := smFileOf(loc);
  d^.sw := sw;
  d^.state := state;
  listAdd(directives, d);
end;

function checkStateAt(sw: TCheckSwitch; loc: TLoc): longint;
begin
  checkStateAt := directiveStateAt(sw, loc);
end;

function heapStatsRequested: longint;
var
  i, level: longint;
  d: PDirective;
begin
  level := 0;
  for i := 0 to directives.count - 1 do
  begin
    d := PDirective(listGet(directives, i));
    if (d^.sw = swHeapStats) and (d^.state > level) then
      level := d^.state;
  end;
  heapStatsRequested := level;
end;

function checkEnabled(sw: TCheckSwitch; loc: TLoc; default: boolean): boolean;
var
  state: longint;
begin
  state := directiveStateAt(sw, loc);
  if state = -1 then
    checkEnabled := default
  else
    checkEnabled := state = 1;
end;

function upperChar(c: char): char;
begin
  if (c >= 'a') and (c <= 'z') then
    upperChar := chr(ord(c) - 32)
  else
    upperChar := c;
end;

function isTrimSpace(c: char): boolean;
begin
  { llvm::StringRef::trim: " \t\n\v\f\r" }
  isTrimSpace := c in [' ', #9, #10, #11, #12, #13];
end;

{ --- Conditional compilation --- }

function isActive(const lx: TLexer): boolean;
begin
  if lx.conds.count = 0 then
    isActive := true
  else
    isActive := PConditional(listGet(lx.conds, lx.conds.count - 1))^.active;
end;

{ --- $IF expressions --- }

const
  maxInt64: int64 = 9223372036854775807;
  minInt64: int64 = -9223372036854775807 - 1;

{ A value in a $IF expression. }
type
  TCondKind = (ckBool, ckInt, ckReal, ckStr);
  TCondValue = record
    kind: TCondKind;
    b: boolean;
    i: int64;
    d: double;
    s: string;
  end;

  { A text [p, e) of a buffer being evaluated; the first error is kept. }
  TCondParser = record
    data: PCharArray;
    p, e: int64;
    depth: longint;
    hasError: boolean;
    error: string;
  end;

function condBool(v: boolean): TCondValue;
var
  c: TCondValue;
begin
  c.kind := ckBool;
  c.b := v;
  c.i := 0;
  c.d := 0;
  c.s := '';
  condBool := c;
end;

function condReal(v: double): TCondValue;
var
  c: TCondValue;
begin
  c := condBool(false);
  c.kind := ckReal;
  c.d := v;
  condReal := c;
end;

{ Is name one of the versions of a Delphi that $IF sees? They are 2007's, the
  last whose strings are of one-byte characters, as p3's are. }
function isDelphiVersionName(const name: string): boolean;
begin
  isDelphiVersionName := (lowerStr(name) = 'compilerversion') or
                         (lowerStr(name) = 'rtlversion');
end;

function condInt(v: int64): TCondValue;
var
  c: TCondValue;
begin
  c := condBool(false);
  c.kind := ckInt;
  c.i := v;
  condInt := c;
end;

function cpAt(const cp: TCondParser; i: int64): char;
begin
  if i < cp.e then
  begin
    {$R-}
    cpAt := cp.data^[i];
    {$R+}
  end
  else
    cpAt := #0;
end;

{ The next token [ts, te): an identifier, digits, $hex digits, a string
  literal, <= >= <> .., or one character; ts = te at the end. }
procedure cpPeek(var cp: TCondParser; var ts, te: int64);
var
  c: char;
  done: boolean;
begin
  while (cp.p < cp.e) and isTrimSpace(cpAt(cp, cp.p)) do
    cp.p := cp.p + 1;
  ts := cp.p;
  te := cp.p;
  if cp.p >= cp.e then
    exit;
  c := cpAt(cp, te);
  if isIdentStart(c) then
  begin
    while (te < cp.e) and isIdentBody(cpAt(cp, te)) do
      te := te + 1;
  end
  else if isDigit(c) then
  begin
    while (te < cp.e) and isDigit(cpAt(cp, te)) do
      te := te + 1;
    if (cpAt(cp, te) = '.') and isDigit(cpAt(cp, te + 1)) then { 18.5 }
    begin
      te := te + 1;
      while (te < cp.e) and isDigit(cpAt(cp, te)) do
        te := te + 1;
    end;
  end
  else if c = '$' then
  begin
    te := te + 1;
    while (te < cp.e) and isHexDigit(cpAt(cp, te)) do
      te := te + 1;
  end
  else if c = '''' then
  begin
    te := te + 1;
    done := false;
    while (te < cp.e) and not done do
    begin
      te := te + 1;
      if cpAt(cp, te - 1) = '''' then
      begin
        if (te < cp.e) and (cpAt(cp, te) = '''') then
          te := te + 1 { '' stands for ' }
        else
          done := true;
      end;
    end;
  end
  else if ((c = '<') and (te + 1 < cp.e) and
           ((cpAt(cp, te + 1) = '=') or (cpAt(cp, te + 1) = '>'))) or
          ((c = '>') and (te + 1 < cp.e) and (cpAt(cp, te + 1) = '=')) or
          ((c = '.') and (te + 1 < cp.e) and (cpAt(cp, te + 1) = '.')) then
    te := te + 2
  else
    te := te + 1;
end;

function cpText(const cp: TCondParser; ts, te: int64): string;
var
  s: string;
  i: int64;
begin
  s := '';
  i := ts;
  while i < te do
  begin
    s := s + cpAt(cp, i);
    i := i + 1;
  end;
  cpText := s;
end;

{ The next token, lower case (for keywords and operators). }
function cpPeekLower(var cp: TCondParser): string;
var
  ts, te: int64;
begin
  cpPeek(cp, ts, te);
  cpPeekLower := lowerStr(cpText(cp, ts, te));
end;

function cpAccept(var cp: TCondParser; const w: string): boolean;
var
  ts, te: int64;
begin
  cpPeek(cp, ts, te);
  if lowerStr(cpText(cp, ts, te)) <> w then
    exit(false);
  cp.p := te;
  cpAccept := true;
end;

function cpFail(var cp: TCondParser; const msg: string): TCondValue;
begin
  if not cp.hasError then
  begin
    cp.hasError := true;
    cp.error := msg;
  end;
  cpFail := condBool(false);
end;

function cpInvalid(var cp: TCondParser): TCondValue;
begin
  cpInvalid := cpFail(cp, 'invalid $IF expression (expected values, macros, ' +
                      'defined(NAME), comparisons, + - * div mod, not, and, or)');
end;

function cpIncompatible(var cp: TCondParser): TCondValue;
begin
  cpIncompatible := cpFail(cp, 'incompatible types in $IF expression');
end;

function cpOverflow(var cp: TCondParser): TCondValue;
begin
  cpOverflow := cpFail(cp, 'integer overflow in $IF expression');
end;

{ An integer beside a real becomes one; are l and r now of one kind? }
function condUnify(var l, r: TCondValue): boolean;
begin
  if (l.kind = ckInt) and (r.kind = ckReal) then
    l := condReal(l.i);
  if (r.kind = ckInt) and (l.kind = ckReal) then
    r := condReal(r.i);
  condUnify := l.kind = r.kind;
end;

function cpBothAre(var cp: TCondParser; const l, r: TCondValue; k: TCondKind): boolean;
var
  ignored: TCondValue;
begin
  if (l.kind = k) and (r.kind = k) then
    exit(true);
  ignored := cpIncompatible(cp);
  cpBothAre := false;
end;

{ The macro named n, or the symbol that -d gives a value, or nil. }
function findMacro(const lx: TLexer; const n: string): PMacro;
var
  m: PMacro;
begin
  m := PMacro(mapGet(lx.macros, upperName(n)^.id));
  if m = nil then
    m := PMacro(mapGet(lx.defineValues, upperName(n)^.id));
  findMacro := m;
end;

function cpParseExpr(var lx: TLexer; var cp: TCondParser): TCondValue; forward;
function cpParseSimple(var lx: TLexer; var cp: TCondParser): TCondValue; forward;
function cpParseFactor(var lx: TLexer; var cp: TCondParser): TCondValue; forward;

{ Integer literal text (digits, or $ and hex digits) as int64: ok false for
  an invalid literal (more than 64 bits, or no digits), overflow true for
  one beyond int64 (getAsInteger into 64 unsigned bits). }
procedure parseCondInt(const t: string; var v: int64; var ok, overflow: boolean);
  requires length(t) >= 1;
var
  digits: string;
  i, d, radix, maxLen: longint;
  n: int64;
  maxU: string;
begin
  ok := false;
  overflow := false;
  v := 0;
  if t[1] = '$' then
  begin
    digits := copy(t, 2, length(t));
    radix := 16;
  end
  else
  begin
    digits := t;
    radix := 10;
  end;
  if digits = '' then
    exit;
  while (length(digits) > 1) and (digits[1] = '0') do
    digits := copy(digits, 2, length(digits));
  digits := lowerStr(digits);
  if radix = 10 then
    maxU := '18446744073709551615'
  else
    maxU := 'ffffffffffffffff';
  maxLen := length(maxU);
  if (length(digits) > maxLen) or ((length(digits) = maxLen) and (digits > maxU)) then
    exit; { beyond 64 bits }
  n := 0;
  for i := 1 to length(digits) do
  begin
    invariant n >= 0;
    if isDigit(digits[i]) then
      d := ord(digits[i]) - ord('0')
    else
      d := ord(digits[i]) - ord('a') + 10;
    if (d < 0) or (d >= radix) then
      exit;
    if n > (9223372036854775807 - d) div radix then
    begin
      ok := true;
      overflow := true;
      exit;
    end;
    n := n * radix + d;
  end;
  v := n;
  ok := true;
end;

{ $IFOPT R+: is the switch as written? What p3 compiles the text here with,
  so an included file's R, Q, C and T are the command line's until it sets
  them. The other letters have no effect: they are off, but for those that say
  what p3 always does (I: input/output errors stop the program, J: typed
  constants are variables, V: a var string's type is exact, X: a function may
  be called as a statement, Z: an enumeration has 4 bytes). }
function evalSwitch(const lx: TLexer; start: int64; const arg: string): boolean;
var
  c: char;
  isOn: boolean;
begin
  c := ' ';
  if length(arg) = 2 then
    c := upCase(arg[1]);
  if (c < 'A') or (c > 'Z') then
    c := ' '
  else if (arg[2] <> '+') and (arg[2] <> '-') then
    c := ' ';
  if c = ' ' then
  begin
    diagError(locOf(lx, start), 'expected a switch after $IFOPT ({$IFOPT R+})');
    exit(false);
  end;
  isOn := c in defaultSwitches;
  case c of
    'R': isOn := checkEnabled(swRange, locOf(lx, start), isOn);
    'Q': isOn := checkEnabled(swOverflow, locOf(lx, start), isOn);
    'C': isOn := checkEnabled(swAssertions, locOf(lx, start), isOn);
    'T': isOn := isOn or checkEnabled(swTypedAddress, locOf(lx, start), false);
    'H': isOn := lx.longStrings;
    'A': isOn := lx.packRecords <> 1;
    'I', 'J', 'V', 'X', 'Z': isOn := true;
  else
    ;
  end;
  evalSwitch := isOn = (arg[2] = '+');
end;

{ The value of macro m (see evalCondition). }
function cpMacroValue(var lx: TLexer; var cp: TCondParser; m: PMacro): TCondValue;
var
  sub: TCondParser;
  ts, te: int64;
  single: boolean;
  c: char;
  v: TCondValue;
  other: PMacro;
begin
  if cp.depth >= 16 then
    exit(cpFail(cp, 'macros in $IF expressions are nested too deeply'));
  sub.data := m^.data;
  sub.p := m^.b;
  sub.e := m^.e;
  sub.depth := cp.depth + 1;
  sub.hasError := false;
  sub.error := '';
  cpPeek(sub, ts, te);
  single := (ts < te) and (te = sub.e);
  other := nil;
  if single then
  begin
    c := cpAt(sub, ts);
    if isDigit(c) or (c = '$') or (c = '''') then
    begin
      v := cpParseFactor(lx, sub); { a number or string literal }
      if not sub.hasError then
        exit(v);
    end
    else if isIdentStart(c) then
    begin
      other := findMacro(lx, cpText(sub, ts, te));
      if other <> nil then
      begin
        v := cpMacroValue(lx, sub, other); { another macro's value }
        if sub.hasError then
          exit(cpFail(cp, sub.error));
        exit(v);
      end;
    end;
  end;
  v := condBool(false); { its text }
  v.kind := ckStr;
  v.s := cpText(sub, m^.b, m^.e);
  cpMacroValue := v;
end;

{ The size in bytes of the predefined type called name in tp and objfpc
  modes, or -1. Must agree with sizeof in the generated code: $IF is
  evaluated while lexing, before any type is known. PtrInt and its like have
  8 bytes on every target. }
function predefinedSize(const name: string): int64;
var
  u: string;
  i: longint;
begin
  u := name;
  for i := 1 to length(u) do
    u[i] := upperChar(u[i]);
  predefinedSize := -1;
  if (u = 'CHAR') or (u = 'ANSICHAR') or (u = 'BOOLEAN') or (u = 'BYTE') or
     (u = 'SHORTINT') or (u = 'INT8') or (u = 'UINT8') then
    predefinedSize := 1
  else if (u = 'WORD') or (u = 'SMALLINT') or (u = 'INT16') or
          (u = 'UINT16') then
    predefinedSize := 2
  else if (u = 'INTEGER') or (u = 'LONGINT') or (u = 'CARDINAL') or
          (u = 'LONGWORD') or (u = 'DWORD') or (u = 'THANDLE') or
          (u = 'INT32') or (u = 'UINT32') then
    predefinedSize := 4
  else if (u = 'POINTER') or (u = 'PCHAR') or (u = 'ANSISTRING') or
          (u = 'PANSICHAR') or (u = 'PGUID') or (u = 'UTF8STRING') or
          (u = 'RAWBYTESTRING') then
  begin
    predefinedSize := 8;
    if smallPointers then
      predefinedSize := 4;
  end
  else if (u = 'INT64') or (u = 'REAL') or (u = 'DOUBLE') or
          (u = 'SIZEINT') or (u = 'PTRINT') or (u = 'NATIVEINT') or
          (u = 'QWORD') or
          (u = 'UINT64') or (u = 'NATIVEUINT') or (u = 'PTRUINT') or
          (u = 'SIZEUINT') then
    predefinedSize := 8
  else if u = 'TGUID' then
    predefinedSize := 16
  else if u = 'SHORTSTRING' then
    predefinedSize := 256;
end;

function cpParseFactor(var lx: TLexer; var cp: TCondParser): TCondValue;
var
  v: TCondValue;
  ts, te, i: int64;
  t, name: string;
  ok, overflow: boolean;
  n: int64;
  m: PMacro;
begin
  if cpAccept(cp, 'not') then
  begin
    v := cpParseFactor(lx, cp);
    if cp.hasError then
      exit(condBool(false));
    if v.kind <> ckBool then
      exit(cpIncompatible(cp));
    v.b := not v.b;
    exit(v);
  end;
  if cpAccept(cp, '(') then
  begin
    v := cpParseExpr(lx, cp);
    if not cp.hasError and not cpAccept(cp, ')') then
      exit(cpInvalid(cp));
    exit(v);
  end;
  cpPeek(cp, ts, te);
  if ts = te then
    exit(cpInvalid(cp));
  t := cpText(cp, ts, te);
  if isDigit(t[1]) or (t[1] = '$') then
  begin
    cp.p := te;
    if pos('.', t) > 0 then
    begin
      v := condReal(sysStrToReal(t, ok));
      if not ok then
        exit(cpInvalid(cp));
      exit(v);
    end;
    parseCondInt(t, n, ok, overflow);
    if not ok then
      exit(cpInvalid(cp));
    if overflow then
      exit(cpOverflow(cp));
    exit(condInt(n));
  end;
  if t[1] = '''' then
  begin
    cp.p := te;
    if (te - ts < 2) or (cpAt(cp, te - 1) <> '''') then
      exit(cpInvalid(cp));
    v := condBool(false);
    v.kind := ckStr;
    i := ts + 1;
    while i + 1 < te do
    begin
      v.s := v.s + cpAt(cp, i);
      if cpAt(cp, i) = '''' then
        i := i + 1; { '' }
      i := i + 1;
    end;
    exit(v);
  end;
  if cpAccept(cp, 'true') then
    exit(condBool(true));
  if cpAccept(cp, 'false') then
    exit(condBool(false));
  if cpAccept(cp, 'defined') then
  begin
    if not cpAccept(cp, '(') then
      exit(cpInvalid(cp));
    cpPeek(cp, ts, te);
    if (ts = te) or not isIdentStart(cpAt(cp, ts)) then
      exit(cpInvalid(cp));
    name := cpText(cp, ts, te);
    cp.p := te;
    if not cpAccept(cp, ')') then
      exit(cpInvalid(cp));
    exit(condBool(isDefined(lx, name)));
  end;
  if cpAccept(cp, 'declared') then { declared(NAME): an identifier declared so far }
  begin
    if not cpAccept(cp, '(') then
      exit(cpInvalid(cp));
    cpPeek(cp, ts, te);
    if (ts = te) or not isIdentStart(cpAt(cp, ts)) then
      exit(cpInvalid(cp));
    name := cpText(cp, ts, te);
    cp.p := te;
    if not cpAccept(cp, ')') then
      exit(cpInvalid(cp));
    if (lx.mode <> lmISO) and isDelphiVersionName(name) then
      exit(condBool(true));
    exit(condBool(lexIsDeclared(lx, intern(lowerStr(name)))));
  end;
  if (lx.mode <> lmISO) and (findMacro(lx, 'sizeof') = nil) and
     cpAccept(cp, 'sizeof') then
  begin
    if not cpAccept(cp, '(') then
      exit(cpInvalid(cp));
    cpPeek(cp, ts, te);
    if (ts = te) or not isIdentStart(cpAt(cp, ts)) then
      exit(cpInvalid(cp));
    name := cpText(cp, ts, te);
    cp.p := te;
    if not cpAccept(cp, ')') then
      exit(cpInvalid(cp));
    n := predefinedSize(name);
    if n < 0 then
      exit(cpFail(cp, '''sizeof'' in $IF needs a predefined type, not ''' +
                  name + ''''));
    exit(condInt(n));
  end;
  if not isIdentStart(t[1]) then
    exit(cpInvalid(cp));
  cp.p := te;
  m := findMacro(lx, t);
  if (m = nil) and (lx.mode <> lmISO) and isDelphiVersionName(t) then
    exit(condReal(18.5));
  if m = nil then
    exit(cpFail(cp, '''' + t + ''' has no value in $IF (a macro needs ' +
                '{$macro on} and {$define ' + t + ' := value})'));
  cpParseFactor := cpMacroValue(lx, cp, m);
end;

{$Q-}
function cpParseTerm(var lx: TLexer; var cp: TCondParser): TCondValue;
var
  v, r: TCondValue;
  op: string;
  x: int64;
begin
  v := cpParseFactor(lx, cp);
  while not cp.hasError do
  begin
    op := cpPeekLower(cp);
    if (op <> '*') and (op <> 'div') and (op <> 'mod') and (op <> 'and') then
      break;
    cpAccept(cp, op);
    r := cpParseFactor(lx, cp);
    if cp.hasError then
      exit(condBool(false));
    if op = 'and' then
    begin
      if cpBothAre(cp, v, r, ckBool) then
        v.b := v.b and r.b;
      continue;
    end;
    if op = '*' then
      if condUnify(v, r) then
        if v.kind = ckReal then
        begin
          v.d := v.d * r.d;
          continue;
        end;
    if not cpBothAre(cp, v, r, ckInt) then
      break;
    if op = '*' then
    begin
      if (v.i <> 0) and (r.i <> 0) then
      begin
        if ((v.i = -1) and (r.i = minInt64)) or
           ((r.i = -1) and (v.i = minInt64)) then
          exit(cpOverflow(cp));
        x := v.i * r.i;
        if x div r.i <> v.i then
          exit(cpOverflow(cp));
        v.i := x;
      end
      else
        v.i := 0;
      continue;
    end;
    if r.i = 0 then
      exit(cpFail(cp, 'division by zero in $IF expression'));
    if (v.i = minInt64) and (r.i = -1) then
      exit(cpOverflow(cp));
    if op = 'div' then
      v.i := v.i div r.i
    else
      v.i := v.i mod r.i;
  end;
  if cp.hasError then
    exit(condBool(false));
  cpParseTerm := v;
end;
{$Q+}

function cpParseSimple(var lx: TLexer; var cp: TCondParser): TCondValue;
var
  v, r: TCondValue;
  neg, same: boolean;
  op: string;
begin
  neg := false;
  if cpAccept(cp, '-') then
    neg := true
  else
    cpAccept(cp, '+');
  v := cpParseTerm(lx, cp);
  if cp.hasError then
    exit(condBool(false));
  if neg then
  begin
    if (v.kind <> ckInt) and (v.kind <> ckReal) then
      exit(cpIncompatible(cp));
    if v.i = minInt64 then
      exit(cpOverflow(cp));
    v.i := -v.i;
    v.d := -v.d;
  end;
  while not cp.hasError do
  begin
    op := cpPeekLower(cp);
    if (op <> '+') and (op <> '-') and (op <> 'or') then
      break;
    cpAccept(cp, op);
    r := cpParseTerm(lx, cp);
    if cp.hasError then
      exit(condBool(false));
    if op = 'or' then
    begin
      if cpBothAre(cp, v, r, ckBool) then
        v.b := v.b or r.b;
    end
    else if (op = '+') and (v.kind = ckStr) and (r.kind = ckStr) then
      v.s := v.s + r.s
    else
    begin
      same := condUnify(v, r);
      if same and (v.kind = ckReal) then
      begin
        if op = '+' then
          v.d := v.d + r.d
        else
          v.d := v.d - r.d;
        continue;
      end;
      if not cpBothAre(cp, v, r, ckInt) then
        break;
      if op = '+' then
      begin
        if ((r.i > 0) and (v.i > maxInt64 - r.i)) or
           ((r.i < 0) and (v.i < minInt64 - r.i)) then
          exit(cpOverflow(cp));
        v.i := v.i + r.i;
      end
      else
      begin
        if ((r.i < 0) and (v.i > maxInt64 + r.i)) or
           ((r.i > 0) and (v.i < minInt64 + r.i)) then
          exit(cpOverflow(cp));
        v.i := v.i - r.i;
      end;
    end;
  end;
  if cp.hasError then
    exit(condBool(false));
  cpParseSimple := v;
end;

{ -1, 0, 1: l compared with r (of the same kind) }
function condCompare(const l, r: TCondValue): longint;
begin
  if l.kind = ckStr then
  begin
    if l.s < r.s then
      exit(-1);
    if l.s > r.s then
      exit(1);
    exit(0);
  end;
  if l.kind = ckInt then
  begin
    if l.i < r.i then
      exit(-1);
    if l.i > r.i then
      exit(1);
    exit(0);
  end;
  if l.kind = ckReal then
  begin
    if l.d < r.d then
      exit(-1);
    if l.d > r.d then
      exit(1);
    exit(0);
  end;
  condCompare := ord(l.b) - ord(r.b);
end;

function cpParseExpr(var lx: TLexer; var cp: TCondParser): TCondValue;
var
  l, r, lo, hi, v, w: TCondValue;
  op: string;
  c: longint;
  inSet, range_, hit: boolean;
begin
  l := cpParseSimple(lx, cp);
  if cp.hasError then
    exit(condBool(false));
  op := cpPeekLower(cp);
  if op = 'in' then { x in [a, b, lo..hi] }
  begin
    cpAccept(cp, 'in');
    if not cpAccept(cp, '[') then
      exit(cpInvalid(cp));
    inSet := false;
    if not cpAccept(cp, ']') then
    begin
      repeat
        lo := cpParseSimple(lx, cp);
        hi := lo;
        range_ := not cp.hasError and cpAccept(cp, '..');
        if range_ then
          hi := cpParseSimple(lx, cp);
        if cp.hasError then
          exit(condBool(false));
        v := l;
        w := l;
        if not condUnify(lo, v) then
          exit(cpIncompatible(cp));
        if range_ then
          if not condUnify(hi, w) then
            exit(cpIncompatible(cp));
        if range_ then
          hit := (condCompare(lo, v) <= 0) and (condCompare(w, hi) <= 0)
        else
          hit := condCompare(lo, v) = 0;
        if hit then
          inSet := true;
      until not cpAccept(cp, ',');
      if not cpAccept(cp, ']') then
        exit(cpInvalid(cp));
    end;
    exit(condBool(inSet));
  end;
  if (op <> '=') and (op <> '<>') and (op <> '<') and (op <> '>') and
     (op <> '<=') and (op <> '>=') then
    exit(l);
  cpAccept(cp, op);
  r := cpParseSimple(lx, cp);
  if cp.hasError then
    exit(condBool(false));
  if not condUnify(l, r) then
    exit(cpIncompatible(cp));
  c := condCompare(l, r);
  if op = '=' then
    cpParseExpr := condBool(c = 0)
  else if op = '<>' then
    cpParseExpr := condBool(c <> 0)
  else if op = '<' then
    cpParseExpr := condBool(c < 0)
  else if op = '>' then
    cpParseExpr := condBool(c > 0)
  else if op = '<=' then
    cpParseExpr := condBool(c <= 0)
  else
    cpParseExpr := condBool(c >= 0);
end;

{ The expression of $IF / $ELSEIF in [b, e), with Pascal's operator
  precedence: values (integers, 'strings', true, false, defined(NAME),
  macros, CompilerVersion), not, * div mod and, + - or, and one comparison = <> < > <= >=
  or in [values]. A macro's value is an integer if its text is an integer
  literal, a string if it is a string literal, the value of the macro it
  names if it is a macro's name, else its text (a string), as in Free
  Pascal. }
function evalCondition(var lx: TLexer; start, b, e: int64): boolean;
var
  cp: TCondParser;
  v: TCondValue;
  ts, te: int64;
  ignored: TCondValue;
begin
  cp.data := lx.data;
  cp.p := b;
  cp.e := e;
  cp.depth := 0;
  cp.hasError := false;
  cp.error := '';
  v := cpParseExpr(lx, cp);
  if not cp.hasError then
  begin
    cpPeek(cp, ts, te);
    if ts < te then
      ignored := cpInvalid(cp);
  end;
  if not cp.hasError and (v.kind <> ckBool) then
    ignored := cpFail(cp, 'the $IF expression is not boolean');
  if not cp.hasError then
    exit(v.b);
  diagError(locOf(lx, start), cp.error);
  evalCondition := false;
end;

{ Handles word if it is a conditional-compilation directive; its argument
  is [b, e), trimmed. }
function handleConditional(var lx: TLexer; start: int64; const word: string;
                           b, e: int64): boolean;
var
  name, sym: string;
  q: int64;
  isActiveNow, c: boolean;
  depth: longint;
  cond: PConditional;
  macro: PMacro;

  function needSymbol: boolean;
  begin
    if sym <> '' then
      exit(true);
    diagError(locOf(lx, start), 'expected a symbol name after ' + name);
    needSymbol := false;
  end;

begin
  handleConditional := true;
  if word = 'if' then name := '$IF'
  else if word = 'ifdef' then name := '$IFDEF'
  else if word = 'ifndef' then name := '$IFNDEF'
  else if word = 'ifopt' then name := '$IFOPT'
  else if word = 'elseif' then name := '$ELSEIF'
  else if word = 'else' then name := '$ELSE'
  else if word = 'endif' then name := '$ENDIF'
  else if word = 'ifend' then name := '$IFEND'
  else if word = 'define' then name := '$DEFINE'
  else if word = 'undef' then name := '$UNDEF'
  else
    exit(false);

  isActiveNow := isActive(lx);
  depth := lx.includes.count;
  { the symbol named by $DEFINE, $UNDEF, $IFDEF and $IFNDEF }
  sym := '';
  q := b;
  if (q < e) and isIdentStart(at(lx, q)) then
    while (q < e) and isIdentBody(at(lx, q)) do
    begin
      sym := sym + at(lx, q);
      q := q + 1;
    end;

  if (name = '$DEFINE') or (name = '$UNDEF') then
  begin
    if not isActiveNow or not needSymbol then
      exit;
    mapPut(lx.macros, upperName(sym)^.id, nil);
    mapPut(lx.defineValues, upperName(sym)^.id, nil);
    if name = '$UNDEF' then
    begin
      defineSymbol(lx, sym, false);
      exit;
    end;
    defineSymbol(lx, sym, true);
    while (q < e) and isTrimSpace(at(lx, q)) do
      q := q + 1;
    if (q + 1 < e) and (at(lx, q) = ':') and (at(lx, q + 1) = '=') then
    begin { a macro: $define NAME := value }
      if not lx.macrosOn then
      begin
        diagReport(sevWarning, locOf(lx, start), 'macro support is off: ''' + sym +
                   ''' is defined without a value (use {$macro on})', noRange, noRange);
        exit;
      end;
      q := q + 2;
      while (q < e) and isTrimSpace(at(lx, q)) do
        q := q + 1;
      macro := PMacro(arenaAlloc(sizeof(TMacro)));
      macro^.fid := lx.fid;
      macro^.data := smFileData(lx.fid);
      macro^.b := q;
      macro^.e := e;
      mapPut(lx.macros, upperName(sym)^.id, macro);
    end;
    exit;
  end;

  if (name = '$IF') or (name = '$IFDEF') or (name = '$IFNDEF') or
     (name = '$IFOPT') then
  begin
    c := false;
    if isActiveNow then
    begin
      if name = '$IF' then
        c := evalCondition(lx, start, b, e)
      else if name = '$IFOPT' then
        c := evalSwitch(lx, start, copyChars(lx, b, e))
      else if needSymbol then
        c := isDefined(lx, sym) = (name = '$IFDEF');
    end;
    cond := PConditional(arenaAlloc(sizeof(TConditional)));
    cond^.loc := locOf(lx, start);
    cond^.name := name;
    cond^.parentActive := isActiveNow;
    cond^.active := isActiveNow and c;
    cond^.taken := isActiveNow and c;
    cond^.seenElse := false;
    cond^.depth := depth;
    listAdd(lx.conds, cond);
    exit;
  end;

  { $ELSEIF, $ELSE, $ENDIF: they continue a conditional of the same file }
  cond := nil;
  if lx.conds.count > 0 then
    cond := PConditional(listGet(lx.conds, lx.conds.count - 1));
  if (cond = nil) or (cond^.depth <> depth) then
  begin
    diagError(locOf(lx, start), name + ' without a matching $IF or $IFDEF');
    exit;
  end;
  if (name = '$ENDIF') or (name = '$IFEND') then
  begin
    listPop(lx.conds);
    exit;
  end;
  if cond^.seenElse then
  begin
    diagError(locOf(lx, start), name + ' after $ELSE');
    cond^.active := false;
    exit;
  end;
  if (name = '$ELSEIF') and (cond^.name <> '$IF') then
  begin
    diagError(locOf(lx, start), '$ELSEIF cannot continue ' + cond^.name +
              '; use $ELSE');
    cond^.active := false;
    exit;
  end;
  if name = '$ELSE' then
  begin
    cond^.seenElse := true;
    cond^.active := cond^.parentActive and not cond^.taken;
  end
  else if cond^.parentActive and not cond^.taken then
    cond^.active := evalCondition(lx, start, b, e)
  else
    cond^.active := false;
  cond^.taken := cond^.taken or cond^.active;
end;

{ At the end of a buffer: reports the conditionals it left open. }
procedure closeConditionals(var lx: TLexer);
var
  cond: PConditional;
begin
  while lx.conds.count > 0 do
  begin
    cond := PConditional(listGet(lx.conds, lx.conds.count - 1));
    if cond^.depth <> lx.includes.count then
      exit;
    diagError(cond^.loc, cond^.name + ' is not terminated; expected $ENDIF ' +
              'before the end of the file');
    listPop(lx.conds);
  end;
end;

{ Directive text [textStart, textEnd) (after the '$', up to the comment
  closer); start is the offset of the comment opener. The text can be long
  and span lines, so it is handled as offsets, not as a string. }
{ A record alignment in $packrecords, $align and $aN: 1, 2, 4, 8, 16 or 32
  (decimal digits), else -1. }
function packValue(const s: string): longint;
var
  i: longint;
  v: int64;
begin
  packValue := -1;
  if (length(s) = 0) or (length(s) > 18) then
    exit;
  v := 0;
  for i := 1 to length(s) do
  begin
    invariant (v >= 0) and (v <= 32);
    if (s[i] < '0') or (s[i] > '9') then
      exit;
    v := v * 10 + (ord(s[i]) - ord('0'));
    if v > 32 then { (more digits make it larger still) }
      exit;
  end;
  if (v = 1) or (v = 2) or (v = 4) or (v = 8) or (v = 16) or (v = 32) then
    packValue := longint(v);
end;

{ $modeswitch NAME[+|-| ON| OFF] with Free Pascal 3.2.2's names (text
  [b, e) after the word): advancedrecords and typehelpers (objfpc),
  result, out and defaultparameters (any mode) turn their features on or
  off; the others p3's mode decides (class, objpas, properties,
  exceptions: objfpc; cvar, initfinal, hintdirective, allowinline: always)
  or p3 lacks: a request for what p3 does is accepted, any other is
  reported and ignored. }
procedure handleModeSwitch(var lx: TLexer; start, b, e: int64);
var
  q: int64;
  n, rest, kind: string;
  isOn, objfpc: boolean;
begin
  q := b;
  while (q < e) and isIdentBody(at(lx, q)) do
    q := q + 1;
  n := lowerStr(copyChars(lx, b, q));
  rest := lowerStr(copyChars(lx, q, e));
  while (length(rest) > 0) and isTrimSpace(rest[1]) do
    rest := copy(rest, 2, length(rest) - 1);
  if (rest = '') or (rest = '+') or (rest = 'on') then
    isOn := true
  else if (rest = '-') or (rest = 'off') then
    isOn := false
  else
  begin
    diagReport(sevWarning, locOf(lx, start),
               'expected {$modeswitch NAME} (with +, -, ON or OFF); ignored',
               noRange, noRange);
    exit;
  end;
  objfpc := lx.mode = lmObjFPC;
  if n = 'advancedrecords' then
  begin
    lx.advancedRecords := isOn;
    exit;
  end;
  if n = 'typehelpers' then
  begin
    lx.typeHelpers := isOn;
    exit;
  end;
  if n = 'racechecks' then { p3's own: spawn blocks share only shared data }
  begin
    lx.raceChecks := isOn;
    exit;
  end;
  if n = 'result' then
  begin
    lx.resultSwitch := isOn;
    exit;
  end;
  if n = 'out' then
  begin
    lx.outSwitch := isOn;
    exit;
  end;
  if n = 'defaultparameters' then
  begin
    lx.defaultParamsSwitch := isOn;
    exit;
  end;
  { the others: what p3's mode decides, what it always does, or a feature
    it lacks }
  if (n = 'class') or (n = 'objpas') or (n = 'properties') or (n = 'exceptions') then
    kind := 'mode'
  else if (n = 'cvar') or (n = 'initfinal') or (n = 'hintdirective') or
          (n = 'allowinline') then
    kind := 'always'
  else if (n = 'pchartostring') or (n = 'nestedcomments') or
          (n = 'classicprocvars') or (n = 'macprocvars') or
          (n = 'repeatforward') or (n = 'pointertoprocvar') or
          (n = 'autoderef') or (n = 'ansistrings') or (n = 'duplicatelocals') or
          (n = 'objectivec1') or (n = 'objectivec2') or (n = 'nestedprocvars') or
          (n = 'nonlocalgoto') or (n = 'isounaryminus') or
          (n = 'systemcodepage') or (n = 'finalfields') or
          (n = 'unicodestrings') or (n = 'cblocks') or (n = 'isoio') or
          (n = 'isoprogramparas') or (n = 'isomod') or (n = 'arrayoperators') then
    kind := 'lacking'
  else
  begin
    diagReport(sevWarning, locOf(lx, start),
               'unknown mode switch ''' + copyChars(lx, b, q) + '''; ignored',
               noRange, noRange);
    exit;
  end;
  if (kind = 'mode') and (isOn <> objfpc) then
  begin
    if isOn then
      diagReport(sevWarning, locOf(lx, start), 'mode switch ''' + n +
                 ''' cannot be turned on in --mode=tp; use --mode=objfpc (ignored)',
                 noRange, noRange)
    else
      diagReport(sevWarning, locOf(lx, start), 'mode switch ''' + n +
                 ''' cannot be turned off in --mode=objfpc; use --mode=tp (ignored)',
                 noRange, noRange);
  end
  else if (kind = 'always') and not isOn then
    diagReport(sevWarning, locOf(lx, start), 'mode switch ''' + n +
               ''' cannot be turned off; ignored', noRange, noRange)
  else if (kind = 'lacking') and isOn then
    diagReport(sevWarning, locOf(lx, start), 'mode switch ''' + n +
               ''' is not supported; ignored', noRange, noRange);
end;

{ $mode delphi: as in Free Pascal, records have methods, a record helper
  extends any type (and there are no type helpers) and `string` is an
  ansistring; switches after it change that. What else differs between its
  Delphi and objfpc modes is not done: the rest is as in objfpc mode. }
procedure handleDelphiMode(var lx: TLexer; start: int64);
begin
  if lx.mode <> lmObjFPC then
  begin
    diagReport(sevWarning, locOf(lx, start),
               'compiler directive ''$mode delphi'' needs --mode=objfpc; ignored',
               noRange, noRange);
    exit;
  end;
  if not lx.delphiMode and not delphiDefault then
    diagReport(sevWarning, locOf(lx, start),
               'compiler directive ''$mode delphi'' is supported in part: ' +
               'records with methods, record helpers and long strings',
               noRange, noRange);
  lexStartInDelphiMode(lx);
end;

{ $mode objfpc in Delphi mode: as if that had not been there. }
procedure endDelphiMode(var lx: TLexer);
begin
  lx.advancedRecords := false;
  lx.typeHelpers := false;
  lx.longStrings := false;
  lx.delphiMode := false;
  mapPut(delphiFiles, lx.mainFid, nil);
end;

procedure handleDirective(var lx: TLexer; start: int64; textStart, textEnd: int64);
var
  p, b, e, partEnd: int64;
  word, arg: string;
  msg: TBuf;
  c: char;
  saved: PSavedSwitches;
begin
  p := textStart;
  word := '';
  while (p < textEnd) and isAlpha(at(lx, p)) do
  begin
    if length(word) < 20 then
      word := word + lowerChar(at(lx, p));
    p := p + 1;
  end;
  b := p;
  e := textEnd;
  while (b < e) and isTrimSpace(at(lx, b)) do
    b := b + 1;
  while (e > b) and isTrimSpace(at(lx, e - 1)) do
    e := e - 1;
  if handleConditional(lx, start, word, b, e) then
    exit;
  if not isActive(lx) then
    exit; { in a branch that is not compiled }
  { $I file / $INCLUDE file }
  if ((word = 'i') or (word = 'include')) and (e > b) and
     not ((e - b = 1) and ((at(lx, b) = '+') or (at(lx, b) = '-'))) then
  begin
    if (e - b >= 2) and (at(lx, b) = '''') and (at(lx, e - 1) = '''') then
    begin
      b := b + 1;
      e := e - 1;
    end;
    bufClear(lx.pendingInclude);
    bufAddChars(lx.pendingInclude, lx.data, b, e - b);
    lx.hasPendingInclude := true;
    lx.pendingIncludeLoc := locOf(lx, start);
    exit;
  end;
  { $interfaces com / corba: the kind of the interfaces declared after it }
  if word = 'interfaces' then
  begin
    arg := '';
    while (b < e) and (length(arg) < 20) do
    begin
      arg := arg + lowerChar(at(lx, b));
      b := b + 1;
    end;
    if (arg = 'corba') and (b >= e) then
      lx.corbaInterfaces := true
    else if (arg = 'com') and (b >= e) then
      lx.corbaInterfaces := false
    else
      diagError(locOf(lx, start), 'expected {$interfaces com} or ' +
                '{$interfaces corba}');
    exit;
  end;
  { $inline on / off: whether the inline directive inlines (default: on in
    objfpc mode, as in Free Pascal) }
  { $nullsafe on / off / + / - (p3's own, objfpc): in the routines that
    start after it, a plain class or interface type is never nil (T? may
    be) }
  if word = 'nullsafe' then
  begin
    arg := '';
    while (b < e) and (length(arg) < 20) do
    begin
      arg := arg + lowerChar(at(lx, b));
      b := b + 1;
    end;
    if (arg <> 'on') and (arg <> '+') and (arg <> 'off') and (arg <> '-') then
    begin
      diagWarning(locOf(lx, start), 'expected {$nullsafe on} or {$nullsafe off}; ignored');
      exit;
    end;
    if lx.mode <> lmObjFPC then
    begin
      diagWarning(locOf(lx, start), '{$nullsafe} needs --mode=objfpc; ignored');
      exit;
    end;
    lx.nullSafe := (arg = 'on') or (arg = '+');
    exit;
  end;
  { $nilpointers on / off / + / - (p3's own, tp/objfpc): in the routines that
    start after it, a plain pointer type is never nil (^T? / P? may be) }
  if word = 'nilpointers' then
  begin
    arg := '';
    while (b < e) and (length(arg) < 20) do
    begin
      arg := arg + lowerChar(at(lx, b));
      b := b + 1;
    end;
    if (arg <> 'on') and (arg <> '+') and (arg <> 'off') and (arg <> '-') then
    begin
      diagWarning(locOf(lx, start), 'expected {$nilpointers on} or {$nilpointers off}; ignored');
      exit;
    end;
    if lx.mode = lmISO then
    begin
      diagWarning(locOf(lx, start), '{$nilpointers} needs --mode=tp or --mode=objfpc; ignored');
      exit;
    end;
    lx.nilPointers := (arg = 'on') or (arg = '+');
    exit;
  end;
  { $push / $pop: save and restore the local switches (at most 21 levels,
    as in FPC) }
  if (word = 'push') and (e = b) then
  begin
    if lx.switchStack.count >= 21 then
    begin
      diagError(locOf(lx, start), 'too many levels of {$push} (at most 21)');
      exit;
    end;
    saved := PSavedSwitches(arenaAlloc(sizeof(TSavedSwitches)));
    saved^.longStrings := lx.longStrings;
    saved^.corbaInterfaces := lx.corbaInterfaces;
    saved^.inlineOn := lx.inlineOn;
    saved^.scopedEnums := lx.scopedEnums;
    saved^.nullSafe := lx.nullSafe;
    saved^.nilPointers := lx.nilPointers;
    saved^.packRecords := lx.packRecords;
    saved^.asmIntel := lx.asmIntel;
    saved^.range := directiveStateAt(swRange, locOf(lx, start));
    saved^.assertions := directiveStateAt(swAssertions, locOf(lx, start));
    saved^.contracts := directiveStateAt(swContracts, locOf(lx, start));
    saved^.overflow := directiveStateAt(swOverflow, locOf(lx, start));
    saved^.typedAddress := directiveStateAt(swTypedAddress, locOf(lx, start));
    saved^.pointerMath := directiveStateAt(swPointerMath, locOf(lx, start));
    saved^.unsafeState := directiveStateAt(swUnsafe, locOf(lx, start));
    saved^.memTracking := directiveStateAt(swMemTracking, locOf(lx, start));
    listAdd(lx.switchStack, saved);
    exit;
  end;
  if (word = 'pop') and (e = b) then
  begin
    if lx.switchStack.count = 0 then
    begin
      diagError(locOf(lx, start), '{$pop} without a preceding {$push}');
      exit;
    end;
    saved := PSavedSwitches(listPop(lx.switchStack));
    lx.longStrings := saved^.longStrings;
    lx.corbaInterfaces := saved^.corbaInterfaces;
    lx.inlineOn := saved^.inlineOn;
    lx.scopedEnums := saved^.scopedEnums;
    lx.nullSafe := saved^.nullSafe;
    lx.nilPointers := saved^.nilPointers;
    lx.packRecords := saved^.packRecords;
    lx.asmIntel := saved^.asmIntel;
    addDirectiveState(lx, locOf(lx, start), swRange, saved^.range);
    addDirectiveState(lx, locOf(lx, start), swAssertions, saved^.assertions);
    addDirectiveState(lx, locOf(lx, start), swContracts, saved^.contracts);
    addDirectiveState(lx, locOf(lx, start), swOverflow, saved^.overflow);
    addDirectiveState(lx, locOf(lx, start), swTypedAddress, saved^.typedAddress);
    addDirectiveState(lx, locOf(lx, start), swPointerMath, saved^.pointerMath);
    addDirectiveState(lx, locOf(lx, start), swUnsafe, saved^.unsafeState);
    addDirectiveState(lx, locOf(lx, start), swMemTracking, saved^.memTracking);
    exit;
  end;
  { $packrecords N|C|DEFAULT|NORMAL, $align N|ON|OFF, $aN, $a+|-: how the
    fields of the records declared after it are aligned (as in FPC, where
    ON and + mean 4, OFF and - mean 1) }
  if word = 'packrecords' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if (arg = 'c') or (arg = 'default') or (arg = 'normal') then
      lx.packRecords := 0
    else if packValue(arg) > 0 then
      lx.packRecords := packValue(arg)
    else
      diagError(locOf(lx, start), 'illegal record alignment ''' +
                copyChars(lx, b, e) + ''': use 1, 2, 4, 8, 16, 32, C, ' +
                'DEFAULT or NORMAL');
    exit;
  end;
  if word = 'align' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if (arg = 'on') or (arg = '+') then
      lx.packRecords := 4
    else if (arg = 'off') or (arg = '-') then
      lx.packRecords := 1
    else if packValue(arg) > 0 then
      lx.packRecords := packValue(arg)
    else
      diagError(locOf(lx, start), 'illegal record alignment ''' +
                copyChars(lx, b, e) + ''': use 1, 2, 4, 8, 16, 32, ON or OFF');
    exit;
  end;
  if (word = 'a') and (packValue(copyChars(lx, b, e)) > 0) then { $A4 }
  begin
    lx.packRecords := packValue(copyChars(lx, b, e));
    exit;
  end;
  if word = 'scopedenums' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if (arg = 'on') or (arg = '+') then
      lx.scopedEnums := true
    else if (arg = 'off') or (arg = '-') then
      lx.scopedEnums := false
    else
      diagError(locOf(lx, start),
                'expected {$scopedenums on} or {$scopedenums off}');
    exit;
  end;
  if word = 'inline' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if (arg = 'on') or (arg = '+') then
      lx.inlineOn := true
    else if (arg = 'off') or (arg = '-') then
      lx.inlineOn := false
    else
      diagError(locOf(lx, start), 'expected {$inline on} or {$inline off}');
    exit;
  end;
  { $coperators on / off: whether += -= *= /= are assignments (default: on
    except in ISO mode; as in Free Pascal 3.2, $pop does not restore it) }
  if word = 'coperators' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if (arg = 'on') or (arg = '+') then
      lx.cOperators := true
    else if (arg = 'off') or (arg = '-') then
      lx.cOperators := false
    else
      diagError(locOf(lx, start),
                'expected {$coperators on} or {$coperators off}');
    exit;
  end;
  { $macro on / off: whether macros ($define NAME := value) are defined and
    expanded }
  if word = 'macro' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if (arg = 'on') or (arg = '+') then
      lx.macrosOn := true
    else if (arg = 'off') or (arg = '-') then
      lx.macrosOn := false
    else
      diagError(locOf(lx, start), 'expected {$macro on} or {$macro off}');
    exit;
  end;
  { $typedaddress on / off: the long form of $T+ / $T- }
  if word = 'typedaddress' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if (arg = 'on') or (arg = '+') then
      addDirective(lx, locOf(lx, start), swTypedAddress, true)
    else if (arg = 'off') or (arg = '-') then
      addDirective(lx, locOf(lx, start), swTypedAddress, false)
    else
      diagError(locOf(lx, start),
                'expected {$typedaddress on} or {$typedaddress off}');
    exit;
  end;
  { $pointermath unchecked | checked | off: controls pointer arithmetic and
    indexing }
  if word = 'pointermath' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if arg = 'unchecked' then
    begin
      addDirectiveState(lx, locOf(lx, start), swPointerMath, 1);
      addSafetyMark(smkPointerMathUnchecked, locOf(lx, start));
    end
    else if arg = 'checked' then
      addDirectiveState(lx, locOf(lx, start), swPointerMath, 2)
    else if arg = 'off' then
      addDirectiveState(lx, locOf(lx, start), swPointerMath, 0)
    else
      diagError(locOf(lx, start),
                'expected {$pointermath unchecked}, {$pointermath checked} ' +
                'or {$pointermath off}');
    exit;
  end;
  { $memtracking on | off | default: whether the allocations written here
    (new, GetMem, ReallocMem of nil, constructors) are recorded for checked
    pointer arithmetic. default: --memtracking, or auto. }
  if word = 'memtracking' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if arg = 'on' then
      addDirectiveState(lx, locOf(lx, start), swMemTracking, 1)
    else if arg = 'off' then
    begin
      addDirectiveState(lx, locOf(lx, start), swMemTracking, 0);
      addSafetyMark(smkMemTrackingOff, locOf(lx, start));
    end
    else if arg = 'default' then
      addDirectiveState(lx, locOf(lx, start), swMemTracking, -1)
    else
      diagError(locOf(lx, start), 'expected {$memtracking on}, {$memtracking off} ' +
                'or {$memtracking default}');
    exit;
  end;
  { $heapstats on | off | report | debug: whether the program counts its heap blocks
    and bytes (GetHeapStatus, MemSize), and with report says at its end how
    many blocks are still there, and with debug checks every block. The
    counters cost about 1.6 ns for each
    allocation or free, so they start off. One setting for the whole module,
    wherever the directive stands. }
  if word = 'heapstats' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if arg = 'on' then
      addDirectiveState(lx, locOf(lx, start), swHeapStats, 1)
    else if arg = 'report' then
      addDirectiveState(lx, locOf(lx, start), swHeapStats, 2)
    else if arg = 'debug' then
      addDirectiveState(lx, locOf(lx, start), swHeapStats, 3)
    else if arg <> 'off' then
      diagError(locOf(lx, start), 'expected {$heapstats on}, {$heapstats off}, ' +
                '{$heapstats report} or {$heapstats debug}');
    exit;
  end;
  { $assertions on / off: the long form of C+ and C- }
  if word = 'assertions' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if (arg = 'on') or (arg = 'off') then
    begin
      addDirective(lx, locOf(lx, start), swAssertions, arg = 'on');
      exit;
    end;
  end;
  { $contracts on / off: whether requires and ensures are checked }
  if word = 'contracts' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if (arg = 'on') or (arg = 'off') then
    begin
      addDirective(lx, locOf(lx, start), swContracts, arg = 'on');
      exit;
    end;
  end;
  { $longstrings on / off: the long form of H+ and H- }
  if word = 'longstrings' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if (arg = 'on') or (arg = 'off') then
    begin
      lx.longStrings := arg = 'on';
      exit;
    end;
  end;
  if (word = 'mode') and (lowerStr(copyChars(lx, b, e)) = 'delphi') then
  begin
    handleDelphiMode(lx, start);
    exit;
  end;
  if lx.delphiMode and (word = 'mode') and (lowerStr(copyChars(lx, b, e)) = 'objfpc') then
  begin
    endDelphiMode(lx);
    exit;
  end;
  if word = 'modeswitch' then
  begin
    handleModeSwitch(lx, start, b, e);
    exit;
  end;
  { $asmmode att|intel (FPC): the syntax asm blocks have from here on.
    (Another one gets the warning below.) }
  if word = 'asmmode' then
  begin
    arg := lowerStr(copyChars(lx, b, e));
    if (arg = 'att') or (arg = 'gas') or (arg = 'default') or (arg = 'intel') then
    begin
      lx.asmIntel := arg = 'intel';
      exit;
    end;
  end;
  { a switch list: R-,Q+ }
  p := textStart;
  while true do
  begin
    partEnd := p;
    while (partEnd < textEnd) and (at(lx, partEnd) <> ',') do
      partEnd := partEnd + 1;
    b := p;
    e := partEnd;
    while (b < e) and isTrimSpace(at(lx, b)) do
      b := b + 1;
    while (e > b) and isTrimSpace(at(lx, e - 1)) do
      e := e - 1;
    c := at(lx, b + 1);
    if (e - b = 2) and isAlpha(at(lx, b)) and ((c = '+') or (c = '-')) then
    begin
      { other switches (listing, boolean evaluation, ...) are ignored }
      if upperChar(at(lx, b)) = 'H' then
        lx.longStrings := c = '+';
      if upperChar(at(lx, b)) = 'A' then { $A+: as $A4 (FPC); $A-: none }
      begin
        if c = '+' then
          lx.packRecords := 4
        else
          lx.packRecords := 1;
      end;
      if upperChar(at(lx, b)) = 'C' then
        addDirective(lx, locOf(lx, start), swAssertions, c = '+');
      if upperChar(at(lx, b)) = 'R' then
      begin
        addDirective(lx, locOf(lx, start), swRange, c = '+');
        if c = '-' then
          addSafetyMark(smkRangeOff, locOf(lx, start));
      end
      else if upperChar(at(lx, b)) = 'Q' then
      begin
        addDirective(lx, locOf(lx, start), swOverflow, c = '+');
        if c = '-' then
          addSafetyMark(smkOverflowOff, locOf(lx, start));
      end
      else if upperChar(at(lx, b)) = 'T' then
        addDirective(lx, locOf(lx, start), swTypedAddress, c = '+');
    end
    else if e > b then
    begin
      bufInit(msg);
      bufAdd(msg, 'compiler directive ''$');
      bufAddChars(msg, lx.data, b, e - b);
      bufAdd(msg, ''' is not supported; ignored');
      diagReportBuf(sevWarning, locOf(lx, start), msg, noRange, noRange);
      bufFree(msg);
      exit;
    end;
    if partEnd >= textEnd then
      exit;
    p := partEnd + 1;
  end;
end;

{ The file name as a C string sees it: up to a NUL byte (the C++ compiler
  passes it to the file system the same way). }
function includeName(const b: TBuf): string;
var
  s: string;
  i: int64;
begin
  s := '';
  i := 0;
  while (i < b.len) and (bufCharAt(b, i) <> #0) do
  begin
    s := s + bufCharAt(b, i);
    i := i + 1;
  end;
  includeName := s;
end;

procedure enterPendingInclude(var lx: TLexer);
var
  name, found, candidate: string;
  i: longint;
  frame: PIncludeFrame;
  fid: longint;
  msg: TBuf;
begin
  name := includeName(lx.pendingInclude);
  lx.hasPendingInclude := false;
  if lx.includes.count >= 16 then
  begin
    diagError(lx.pendingIncludeLoc, 'include files are nested too deeply');
    exit;
  end;
  { next to the including file, then the -I directories }
  found := '';
  if sysIsAbsolutePath(name) then { (generated code is included so) }
  begin
    if sysIsRegularFile(name) then
      found := name;
  end
  else
  begin
    candidate := pathJoin(pathDirName(smFileName(lx.fid)), name);
    if sysIsRegularFile(candidate) then
      found := candidate;
    i := 0;
    while (found = '') and (i < includeDirs.count) do
    begin
      candidate := pathJoin(nameStr(PName(listGet(includeDirs, i))), name);
      if sysIsRegularFile(candidate) then
        found := candidate;
      i := i + 1;
    end;
  end;
  if found = '' then
  begin
    bufInit(msg);
    bufAdd(msg, 'cannot find include file ''');
    bufAddChars(msg, lx.pendingInclude.data, 0, lx.pendingInclude.len);
    bufAdd(msg, ''' (looked next to this file and in -I directories)');
    diagReportBuf(sevError, lx.pendingIncludeLoc, msg, noRange, noRange);
    bufFree(msg);
    exit;
  end;
  if not smLoadFile(found, fid) then
  begin
    diagError(lx.pendingIncludeLoc, 'cannot open include file ''' + found + '''');
    exit;
  end;
  frame := PIncludeFrame(arenaAlloc(sizeof(TIncludeFrame)));
  frame^.fid := lx.fid;
  frame^.cur := lx.cur;
  listAdd(lx.includes, frame);
  setBuffer(lx, fid, smTextStart(fid));
end;

{ --- Whitespace and comments --- }

{ Offset of the first occurrence of close at or after from, or -1. }
function findText(const lx: TLexer; from: int64; const close: string): int64;
var
  i: int64;
begin
  i := from;
  while i + length(close) <= lx.len do
  begin
    if (at(lx, i) = close[1]) and
       ((length(close) = 1) or (at(lx, i + 1) = close[2])) then
      exit(i);
    i := i + 1;
  end;
  findText := -1;
end;

procedure skipBlockComment(var lx: TLexer; openLen: longint; close: string);
var
  start, rest, p, other: int64;
  otherClose: string;
begin
  start := lx.cur;
  rest := lx.cur + openLen;
  p := findText(lx, rest, close);
  if lx.mode = lmISO then
  begin
    { ISO 7185 6.1.8: the two comment brackets are equivalent, so either
      closer ends either kind of comment }
    if close = '}' then
      otherClose := '*)'
    else
      otherClose := '}';
    other := findText(lx, rest, otherClose);
    if (other >= 0) and ((p < 0) or (other < p)) then
    begin
      p := other;
      close := otherClose;
    end;
  end;
  if p < 0 then
  begin
    diagErrorR(locOf(lx, start), 'unterminated comment',
               makeRange(locOf(lx, start), locOf(lx, start + openLen)));
    lx.cur := lx.len;
    exit;
  end;
  if at(lx, rest) = '$' then
    handleDirective(lx, start, rest + 1, p);
  lx.cur := p + length(close);
  if lx.hasPendingInclude then
    enterPendingInclude(lx); { the included text follows the comment }
end;

{ Skips the text of a branch that is not compiled: only comments (which
  may be conditional directives), strings and // comments matter. }
procedure skipInactive(var lx: TLexer);
var
  c: char;
begin
  while (lx.cur < lx.len) and not isActive(lx) do
  begin
    c := at(lx, lx.cur);
    if c = '{' then
      skipBlockComment(lx, 1, '}')
    else if (c = '(') and (at(lx, lx.cur + 1) = '*') then
      skipBlockComment(lx, 2, '*)')
    else if (c = '/') and (at(lx, lx.cur + 1) = '/') and (lx.mode <> lmISO) then
    begin
      while (lx.cur < lx.len) and (at(lx, lx.cur) <> #10) do
        lx.cur := lx.cur + 1;
    end
    else if c = '''' then
    begin
      lx.cur := lx.cur + 1;
      while (lx.cur < lx.len) and (at(lx, lx.cur) <> '''') and
            (at(lx, lx.cur) <> #10) do
        lx.cur := lx.cur + 1;
      if (lx.cur < lx.len) and (at(lx, lx.cur) = '''') then
        lx.cur := lx.cur + 1;
    end
    else if (c = '`') and (lx.mode <> lmISO) then
    begin
      { a template string's text, to its next backtick (which need not be
        its last: what matters is that braces in it open no comment) }
      lx.cur := lx.cur + 1;
      while (lx.cur < lx.len) and (at(lx, lx.cur) <> '`') do
        lx.cur := lx.cur + 1;
      if lx.cur < lx.len then
        lx.cur := lx.cur + 1;
    end
    else
      lx.cur := lx.cur + 1;
  end;
end;

{ At an opening brace in an asm block, which opens a comment unless what
  follows is what the assembler writes between braces: an AVX-512 mask,
  broadcast or rounding (%k1 or k1, z, 1to16, rn-sae), or ARM64's registers
  with their lanes (v0.16b, v1.16b or v0.4s-v3.4s). }
function atAsmBraces(const lx: TLexer): boolean;
var
  b, e: int64;
  w: string;

  { Is w a list of registers? }
  function registers: boolean;
    requires length(w) <= 80;
  var
    i, dot: longint;
    one: string;
  begin
    registers := false;
    one := '';
    for i := 1 to length(w) + 1 do
    begin
      invariant length(one) < i;
      if i <= length(w) then
        if not (w[i] in [',', '-']) then
        begin
          one := one + w[i];
          continue;
        end;
      while (one <> '') and (one[1] in [' ', #9]) do
        one := copy(one, 2, length(one));
      while (one <> '') and (one[length(one)] in [' ', #9]) do
        one := copy(one, 1, length(one) - 1);
      dot := pos('.', one);
      if (dot < 3) or (dot = length(one)) then
        exit;
      if not (one[1] in ['v', 'z', 'p']) or
         not (one[length(one)] in ['b', 'h', 's', 'd', 'q']) then
        exit;
      for dot := 2 to length(one) - 1 do
        if not (one[dot] in ['0'..'9']) and (dot <> pos('.', one)) then
          exit;
      one := '';
    end;
    registers := true;
  end;

begin
  atAsmBraces := false;
  e := lx.cur + 1;
  while (e < lx.len) and (e - lx.cur < 80) and (at(lx, e) <> '}') and (at(lx, e) <> #10) do
    e := e + 1;
  if (e >= lx.len) or (at(lx, e) <> '}') then
    exit;
  b := lx.cur + 1;
  while (b < e) and (at(lx, b) in [' ', #9, #13, #12, #11]) do
    b := b + 1;
  while (e > b) and (at(lx, e - 1) in [' ', #9, #13, #12, #11]) do
    e := e - 1;
  w := lowerStr(copyChars(lx, b, e));
  if (w = 'z') or (w = 'sae') or (w = 'rn-sae') or (w = 'rd-sae') or (w = 'ru-sae') or
     (w = 'rz-sae') then
    exit(true);
  if copy(w, 1, 3) = '1to' then
  begin
    w := copy(w, 4, length(w));
    exit((w = '2') or (w = '4') or (w = '8') or (w = '16') or (w = '32'));
  end;
  if registers then
    exit(true);
  if (w <> '') and (w[1] = '%') then
    w := copy(w, 2, length(w));
  if length(w) = 2 then
    atAsmBraces := (w[1] = 'k') and (w[2] in ['0'..'7']);
end;

{ In an asm block a line's end is a token: it is not skipped. }
procedure skipWhitespaceAndComments(var lx: TLexer);
var
  c: char;
begin
  while lx.cur < lx.len do
  begin
    c := at(lx, lx.cur);
    if lx.inAsm and (c = #10) then
      exit;
    case c of
      ' ', #9, #13, #10, #12, #11:
        lx.cur := lx.cur + 1;
      '{':
        begin
          if lx.inAsm and atAsmBraces(lx) then
            exit;
          skipBlockComment(lx, 1, '}');
          if not isActive(lx) then
            skipInactive(lx);
        end;
      '(':
        if at(lx, lx.cur + 1) = '*' then
        begin
          skipBlockComment(lx, 2, '*)');
          if not isActive(lx) then
            skipInactive(lx);
        end
        else
          exit;
      '/':
        if (lx.mode <> lmISO) and (at(lx, lx.cur + 1) = '/') then
          while (lx.cur < lx.len) and (at(lx, lx.cur) <> #10) do
            lx.cur := lx.cur + 1
        else
          exit;
    else
      exit;
    end;
  end;
end;

{ --- Identifiers and keywords --- }

function lexIsKeyword(const name: string; m: TLangMode): boolean;
var
  k: PKeyword;
begin
  if not keywordsReady then
    initKeywords;
  k := PKeyword(mapGet(keywordMap, intern(name)^.id));
  lexIsKeyword := (k <> nil) and (ord(m) >= k^.level);
end;

procedure lexIdentifier(var lx: TLexer; var t: TToken);
var
  start, i: int64;
  lower: TBuf;
  name: PName;
  k: PKeyword;
  kind: TTokenKind;
begin
  start := lx.cur;
  while isIdentBody(at(lx, lx.cur)) do
    lx.cur := lx.cur + 1;
  bufInit(lower);
  for i := start to lx.cur - 1 do
    bufAddChar(lower, lowerChar(at(lx, i)));
  name := internChars(lower.data, 0, lower.len);
  bufFree(lower);
  kind := tkIdentifier;
  k := PKeyword(mapGet(keywordMap, name^.id));
  if (k <> nil) and (ord(lx.mode) >= k^.level) then
    kind := k^.kind;
  formToken(lx, t, kind, start);
  if kind = tkIdentifier then
    t.name := name;
  lx.inAsm := kind = tkKwAsm;
  if lx.inAsm then { the syntax of its text, for the parser }
    if lx.asmIntel then
      t.name := intern('intel')
    else
      t.name := intern('att');
end;

{ The next token of an asm block's text (after `asm`): a word, with the '%'
  of a register or the '@' of a label; a string; a line's end; any other character; and `end`,
  after which the text is Pascal again. }
procedure lexAsm(var lx: TLexer; var t: TToken);
var
  start: int64;
  c: char;

  function inWord(ch: char): boolean;
  begin
    inWord := isIdentBody(ch) or (ch = '.');
  end;

begin
  start := lx.cur;
  c := at(lx, lx.cur);
  lx.cur := lx.cur + 1;
  if c = #10 then
  begin
    formToken(lx, t, tkAsmNewline, start);
    exit;
  end;
  if inWord(c) or ((c = '%') and inWord(at(lx, lx.cur))) or
     ((c = '@') and ((at(lx, lx.cur) = '@') or inWord(at(lx, lx.cur)))) then
  begin
    if (c = '@') and (at(lx, lx.cur) = '@') then { @@name }
      lx.cur := lx.cur + 1;
    while (lx.cur < lx.len) and inWord(at(lx, lx.cur)) do
      lx.cur := lx.cur + 1;
    if (lx.cur - start = 3) and (lowerChar(c) = 'e') and
       (lowerChar(at(lx, start + 1)) = 'n') and (lowerChar(at(lx, start + 2)) = 'd') then
    begin
      lx.inAsm := false;
      formToken(lx, t, tkKwEnd, start);
      exit;
    end;
  end
  else if (c = '''') or (c = '"') then
  begin
    while (lx.cur < lx.len) and (at(lx, lx.cur) <> c) and (at(lx, lx.cur) <> #10) do
      lx.cur := lx.cur + 1;
    if (lx.cur < lx.len) and (at(lx, lx.cur) = c) then
      lx.cur := lx.cur + 1
    else
      diagError(locOf(lx, start), 'unterminated string in an asm block');
  end;
  formToken(lx, t, tkAsmText, start);
  t.strValue := internChars(lx.data, start, lx.cur - start);
end;

{ --- Numbers --- }

{ The value of the digits [start, stop) in radix (2, 8, 10 or 16), as 64
  unsigned bits. ok is false for an invalid digit or more than 64 bits
  (llvm::StringRef::getAsInteger). }
function parseUnsigned(const lx: TLexer; start, stop: int64; radix: longint;
                       var ok: boolean): int64;
var
  i: int64;
  d, bits, digitBits: longint;
  v: int64;
  c: char;
  significant: boolean;
  dec: string;
begin
  ok := stop > start;
  v := 0;
  { decimal: at most 2^64 - 1 = 18446744073709551615 }
  if radix = 10 then
  begin
    dec := '';
    for i := start to stop - 1 do
    begin
      c := at(lx, i);
      if c = '_' then { a digit separator }
        continue;
      if not isDigit(c) then
        ok := false
      else if (dec <> '') or (c <> '0') then
        if length(dec) < 30 then
          dec := dec + c;
    end;
    if (length(dec) > 20) or
       ((length(dec) = 20) and (dec > '18446744073709551615')) then
      ok := false;
    {$Q-}{$R-}
    for i := 1 to length(dec) do
      v := v * 10 + (ord(dec[i]) - ord('0'));
    {$Q+}{$R+}
    if not ok then
      v := 0;
    exit(v);
  end;
  if radix = 16 then
    digitBits := 4
  else if radix = 8 then
    digitBits := 3
  else
    digitBits := 1;
  bits := 0;
  significant := false;
  for i := start to stop - 1 do
  begin
    c := at(lx, i);
    if c = '_' then { a digit separator }
      continue;
    if isDigit(c) then
      d := ord(c) - ord('0')
    else if (c >= 'a') and (c <= 'z') then
      d := ord(c) - ord('a') + 10
    else if (c >= 'A') and (c <= 'Z') then
      d := ord(c) - ord('A') + 10
    else
      d := 99;
    if d >= radix then
    begin
      ok := false;
      continue;
    end;
    if significant then
      bits := bits + digitBits
    else if d <> 0 then
    begin
      significant := true;
      { bits of the leading digit }
      bits := 1;
      while (d shr bits) <> 0 do
        bits := bits + 1;
    end;
    v := (v shl digitBits) or d;
  end;
  if bits > 64 then
    ok := false;
  if not ok then
    v := 0;
  parseUnsigned := v;
end;

{ Does the real literal text (digits [. digits] [e [sign] digits]) round
  to infinity? Decided here because strtod's overflow traps when the
  compiler is built by Free Pascal (FPU overflow exceptions are on). The
  boundary is 2^1024 - 2^970, halfway between the largest double and 2^1024
  (the first 60 of its 309 digits are compared). }
function realOverflows(const text: string): boolean;
  requires length(text) <= 2000000000;
const
  limit = '179769313486231580793728971405303415079934132710037826936173';
var
  i, e, expo, intDigits: longint;
  digits: string;
  seenPoint, neg: boolean;
begin
  digits := '';
  intDigits := 0;
  seenPoint := false;
  i := 1;
  while (i <= length(text)) and (text[i] <> 'e') and (text[i] <> 'E') do
  begin
    invariant (i >= 1) and (i <= length(text) + 1) and (length(digits) <= 80);
    invariant (intDigits < i) and (intDigits > -i);
    decreases length(text) - i;
    if text[i] = '.' then
      seenPoint := true
    else if (digits <> '') or (text[i] <> '0') then
    begin
      if length(digits) < 80 then
        digits := digits + text[i];
      if not seenPoint then
        intDigits := intDigits + 1;
    end
    else if seenPoint then
      intDigits := intDigits - 1; { 0.00ddd: leading fraction zeros }
    i := i + 1;
  end;
  if digits = '' then
    exit(false);
  expo := 0;
  neg := false;
  if i <= length(text) then
  begin
    i := i + 1;
    if (i <= length(text)) and ((text[i] = '+') or (text[i] = '-')) then
    begin
      neg := text[i] = '-';
      i := i + 1;
    end;
    while i <= length(text) do
    begin
      invariant (i >= 1) and (i <= length(text) + 1);
      invariant (expo >= 0) and (expo <= 1000000);
      decreases length(text) - i;
      if (expo < 100000) and isDigit(text[i]) then
        expo := expo * 10 + ord(text[i]) - ord('0');
      i := i + 1;
    end;
  end;
  if neg then
    expo := -expo;
  { the value is 0.digits * 10^e }
  e := intDigits + expo;
  if e <> 309 then
    exit(e > 309);
  while length(digits) < length(limit) do
  begin
    decreases length(limit) - length(digits);
    digits := digits + '0';
  end;
  realOverflows := copy(digits, 1, length(limit)) >= limit;
end;

{ Past a run of digits (anyChar: of letters too, a based number's) and, with
  sep (the modes after ISO), a '_' between two of them (1_000, $FF_FF); seen
  is set if there was one. }
procedure skipDigits(var lx: TLexer; sep, anyChar: boolean; var seen: boolean);
var
  c, nx: char;
begin
  while true do
  begin
    c := at(lx, lx.cur);
    nx := at(lx, lx.cur + 1);
    if isDigit(c) or (anyChar and isAlnum(c)) then
      lx.cur := lx.cur + 1
    else if sep and (c = '_') and (at(lx, lx.cur - 1) <> '_') and
            (isDigit(nx) or (anyChar and isAlnum(nx))) then
    begin
      seen := true;
      lx.cur := lx.cur + 1;
    end
    else
      exit;
  end;
end;

{ A '_' right after a number is a separator with no digit on one side (1_,
  1__0): reported, and the rest of the word is skipped. }
procedure checkSeparatorEnd(var lx: TLexer);
begin
  if at(lx, lx.cur) <> '_' then
    exit;
  diagError(locOf(lx, lx.cur), 'a ''_'' in a number must have a digit on each side');
  while isAlnum(at(lx, lx.cur)) or (at(lx, lx.cur) = '_') do
    lx.cur := lx.cur + 1;
end;

procedure lexNumber(var lx: TLexer; var t: TToken);
var
  start, p, stop: int64;
  isReal, hasSign, ok, sep, seen: boolean;
  v: int64;
  text: string;
  i: int64;
  r: double;
begin
  start := lx.cur;
  isReal := false;
  sep := lx.mode <> lmISO;
  seen := false;
  skipDigits(lx, sep, false, seen);
  if (at(lx, lx.cur) = '.') and isDigit(at(lx, lx.cur + 1)) then
  begin
    isReal := true;
    lx.cur := lx.cur + 1;
    skipDigits(lx, sep, false, seen);
  end;
  if (at(lx, lx.cur) = 'e') or (at(lx, lx.cur) = 'E') then
  begin
    p := lx.cur + 1;
    hasSign := (at(lx, p) = '+') or (at(lx, p) = '-');
    if hasSign then
      p := p + 1;
    if isDigit(at(lx, p)) then
    begin
      isReal := true;
      lx.cur := p;
      skipDigits(lx, sep, false, seen);
    end
    else if hasSign then
    begin
      { "1e+": a broken exponent rather than "1 e + ..." }
      diagError(locOf(lx, p), 'expected digits in exponent');
      isReal := true;
      lx.cur := p;
    end;
    { otherwise "e" begins the next token }
  end;

  stop := lx.cur;
  if sep then
    checkSeparatorEnd(lx);
  if not isReal then
  begin
    formToken(lx, t, tkIntegerLiteral, start);
    v := parseUnsigned(lx, start, stop, 10, ok);
    if not ok then
      diagErrorR(locOf(lx, start), 'integer literal is too large', tokenRange(t));
    t.intValue := v;
    exit;
  end;

  formToken(lx, t, tkRealLiteral, start);
  text := '';
  for i := start to stop - 1 do
    if at(lx, i) <> '_' then
      text := text + at(lx, i);
  { a malformed exponent ("1e+", reported above) is ignored, as by
    llvm::APFloat: the value of "1e+" is 1 }
  if not isDigit(text[length(text)]) then
    text := copy(text, 1, length(text) - 2);
  if realOverflows(text) then
  begin
    diagErrorR(locOf(lx, start), 'real literal is too large', tokenRange(t));
    r := sysInfinity;
  end
  else
    r := sysStrToReal(text, ok);
  t.realValue := r;
end;

{ $FF, %1010, &17 (Turbo/FPC). cur is after the prefix character. }
procedure lexBasedNumber(var lx: TLexer; var t: TToken; start: int64;
                         radix: longint);
var
  ok, sep, seen: boolean;
  v: int64;
  stop: int64;
begin
  sep := lx.mode <> lmISO;
  seen := false;
  skipDigits(lx, sep, true, seen);
  stop := lx.cur;
  if sep then
    checkSeparatorEnd(lx);
  formToken(lx, t, tkIntegerLiteral, start);
  v := parseUnsigned(lx, start + 1, stop, radix, ok);
  if not ok then
    diagErrorR(locOf(lx, start),
               'invalid base-' + intToStr(radix) + ' number', tokenRange(t));
  t.intValue := v;
  t.based := true;
end;

{ --- Strings: 'text' with '' for a quote; no line breaks. --mode=tp also
  takes character codes #13 / #$0D glued to quoted parts. --- }

procedure lexString(var lx: TLexer; var t: TToken);
var
  start, codeStart, digits: int64;
  value: TBuf;
  terminated, tp, ok: boolean;
  radix, parts, wideCode: longint;
  code: int64;
  c: char;
begin
  start := lx.cur;
  parts := 0;
  wideCode := 0;
  bufInit(value);
  terminated := true;
  tp := lx.mode <> lmISO;
  while terminated do
  begin
    if at(lx, lx.cur) = '''' then
    begin
      parts := parts + 1;
      lx.cur := lx.cur + 1;
      terminated := false;
      while lx.cur < lx.len do
      begin
        c := at(lx, lx.cur);
        if (c = #10) or (c = #13) then
          break;
        if c = '''' then
        begin
          if at(lx, lx.cur + 1) = '''' then
          begin
            bufAddChar(value, '''');
            lx.cur := lx.cur + 2;
            continue;
          end;
          lx.cur := lx.cur + 1;
          terminated := true;
          break;
        end;
        bufAddChar(value, c);
        lx.cur := lx.cur + 1;
      end;
    end
    else if tp and (at(lx, lx.cur) = '#') then
    begin
      codeStart := lx.cur;
      lx.cur := lx.cur + 1;
      parts := parts + 1;
      radix := 10;
      if at(lx, lx.cur) = '$' then
      begin
        radix := 16;
        lx.cur := lx.cur + 1;
      end;
      digits := lx.cur;
      while isAlnum(at(lx, lx.cur)) do
        lx.cur := lx.cur + 1;
      code := parseUnsigned(lx, digits, lx.cur, radix, ok);
      if not ok or (code > 65535) or (code < 0) then
      begin
        diagErrorR(locOf(lx, codeStart), 'invalid character code',
                   makeRange(locOf(lx, codeStart), locOf(lx, lx.cur)));
        code := 0;
      end;
      { A code above 255 (a widechar, Free Pascal): '?' in a string, as
        FPC's conversion to its one-byte strings gives. }
      if code > 255 then
      begin
        if parts = 1 then
          wideCode := longint(code)
        else
          wideCode := 0;
        bufAddChar(value, '?');
      end
      else
        bufAddChar(value, chr(longint(code)));
    end
    else
      break;
    if not tp then
      break; { ISO: one quoted part per token }
  end;

  formToken(lx, t, tkStringLiteral, start);
  t.strValue := internChars(value.data, 0, value.len);
  if parts = 1 then { a lone #code above 255 }
    t.wideChar := wideCode;
  if not terminated then
    diagError(locOf(lx, start), 'unterminated string literal')
  else if (value.len = 0) and (lx.mode = lmISO) then
    diagErrorR(locOf(lx, start), 'empty string literal is not allowed in ISO Pascal',
               tokenRange(t));
  bufFree(value);
end;

{ --- Template strings (tp, objfpc) ---

  The text between backticks may span lines; a line end is one #10
  whatever the source has. Two backticks are one, and two dollars before
  an opening brace give a dollar and the brace. A dollar and an opening
  brace start an interpolation: the tokens up to the closing brace are
  lexed as usual, between tkTemplateHead, tkTemplateMiddle and
  tkTemplateTail tokens holding the text around them. A template without
  interpolations is a tkStringLiteral, and so is a raw one (an r before the
  backtick), where nothing starts an interpolation. }

function isBlankChar(c: char): boolean;
begin
  isBlankChar := (c = ' ') or (c = #9);
end;

procedure dedentTemplate(var chunks: TPtrList);
var
  minIndent, nl, i, k, p, e, n, lastLen, len0: int64;
  ci, pass, last: longint;
  first, atStart, blank: boolean;
  c: PName;
  data: PCharArray;
  res: TBuf;
begin
  {$R-}
  minIndent := -1;
  { the line of the closing backtick, when only blanks precede it }
  last := chunks.count - 1;
  c := PName(listGet(chunks, last));
  lastLen := c^.len;
  nl := c^.len - 1;
  while (nl >= 0) and (c^.chars^[nl] <> #10) do
    nl := nl - 1;
  if nl >= 0 then
  begin
    i := nl + 1;
    while (i < c^.len) and isBlankChar(c^.chars^[i]) do
      i := i + 1;
    if i = c^.len then
    begin
      minIndent := c^.len - nl - 1;
      lastLen := nl;
    end;
  end;
  { the line break after the opening backtick: the text starts a line }
  c := PName(listGet(chunks, 0));
  if last = 0 then
    len0 := lastLen
  else
    len0 := c^.len;
  first := (len0 > 0) and (c^.chars^[0] = #10);

  { pass 0 finds the shared indentation, pass 1 removes it }
  for pass := 0 to 1 do
  begin
    for ci := 0 to last do
    begin
      c := PName(listGet(chunks, ci));
      data := c^.chars;
      if ci = last then
        n := lastLen
      else
        n := c^.len;
      atStart := (ci = 0) and first;
      p := 0;
      if atStart then
        p := 1;
      if pass = 1 then
        bufInit(res);
      while true do
      begin
        if atStart then
        begin
          k := p;
          while (k < n) and isBlankChar(data^[k]) do
            k := k + 1;
          { (at a chunk's end an interpolation follows: not a blank line) }
          if k = n then
            blank := ci = last
          else
            blank := data^[k] = #10;
          if pass = 0 then
          begin
            if not blank and ((minIndent < 0) or (k - p < minIndent)) then
              minIndent := k - p;
          end
          else if blank then
            p := k
          else
            p := p + minIndent;
        end;
        e := p;
        while (e < n) and (data^[e] <> #10) do
          e := e + 1;
        if e >= n then
        begin
          if pass = 1 then
            bufAddChars(res, data, p, n - p);
          break;
        end;
        if pass = 1 then
          bufAddChars(res, data, p, e - p + 1);
        p := e + 1;
        atStart := true;
      end;
      if pass = 1 then
      begin
        listSet(chunks, ci, internChars(res.data, 0, res.len));
        bufFree(res);
      end;
    end;
    if minIndent < 0 then
      minIndent := 0;
  end;
  {$R+}
end;

{ The text of a template string from lx.cur, which is after its opening
  backtick (opening) or after the closing brace of an interpolation, up
  to the next interpolation or the closing backtick. }
procedure lexTemplate(var lx: TLexer; var t: TToken; start: int64;
                      raw, opening: boolean);
var
  value: TBuf;
  more: boolean; { stopped at an interpolation }
  c: char;
  chunks: TPtrList;
begin
  bufInit(value);
  more := false;
  while true do
  begin
    if lx.cur >= lx.len then
    begin
      diagError(locOf(lx, start), 'unterminated template string');
      break;
    end;
    c := at(lx, lx.cur);
    if c = '`' then
    begin
      if at(lx, lx.cur + 1) = '`' then
      begin
        bufAddChar(value, '`');
        lx.cur := lx.cur + 2;
        continue;
      end;
      lx.cur := lx.cur + 1;
      break;
    end;
    if c = #13 then { CR LF and CR: one line end }
    begin
      bufAddChar(value, #10);
      lx.cur := lx.cur + 1;
      if (lx.cur < lx.len) and (at(lx, lx.cur) = #10) then
        lx.cur := lx.cur + 1;
      continue;
    end;
    if (c = '$') and not raw then
    begin
      if at(lx, lx.cur + 1) = '{' then
      begin
        lx.cur := lx.cur + 2;
        more := true;
        break;
      end;
      if (at(lx, lx.cur + 1) = '$') and (at(lx, lx.cur + 2) = '{') then
      begin
        bufAdd(value, '${');
        lx.cur := lx.cur + 3;
        continue;
      end;
    end;
    bufAddChar(value, c);
    lx.cur := lx.cur + 1;
  end;

  if opening and not more then { the whole of it: a string }
  begin
    listInit(chunks);
    listAdd(chunks, internChars(value.data, 0, value.len));
    dedentTemplate(chunks);
    formToken(lx, t, tkStringLiteral, start);
    t.template := true;
    t.strValue := PName(listGet(chunks, 0));
    listFree(chunks);
  end
  else
  begin
    if opening then
    begin
      formToken(lx, t, tkTemplateHead, start);
      lx.templateDepth := lx.templateDepth + 1;
    end
    else if more then
      formToken(lx, t, tkTemplateMiddle, start)
    else
    begin
      formToken(lx, t, tkTemplateTail, start);
      lx.templateDepth := lx.templateDepth - 1;
    end;
    t.strValue := internChars(value.data, 0, value.len);
  end;
  bufFree(value);
end;

{ --- Main entry point --- }

function hexDigit(v: longint): char;
  requires (v >= 0) and (v <= 15);
begin
  if v < 10 then
    hexDigit := chr(ord('0') + v)
  else
    hexDigit := chr(ord('A') + v - 10);
end;

procedure popMacroFrame(var lx: TLexer);
var
  f: PMacroFrame;
begin
  f := PMacroFrame(listPop(lx.macroStack));
  setBuffer(lx, f^.fid, f^.cur);
  lx.len := f^.len;
end;

{ A use of the macro named by the identifier at [start, lx.cur): lexing
  continues in its value; false if it is not a macro. }
function expandMacro(var lx: TLexer; start: int64): boolean;
var
  m: PMacro;
  f: PMacroFrame;
begin
  expandMacro := false;
  m := PMacro(mapGet(lx.macros, upperName(copyChars(lx, start, lx.cur))^.id));
  if m = nil then
    exit;
  { a macro used at the end of another: that one is done }
  while (lx.macroStack.count > 0) and (lx.cur >= lx.len) do
    popMacroFrame(lx);
  if lx.macroStack.count >= 16 then
  begin
    diagReport(sevWarning, locOf(lx, start), 'expanding macros exceeds a depth of 16',
               noRange, noRange);
    exit;
  end;
  if lx.macroExpansions >= 4096 then
  begin
    if not lx.macroLimitWarned then
    begin
      lx.macroLimitWarned := true;
      diagReport(sevWarning, locOf(lx, start), 'expanding macros exceeds 4096 expansions',
                 noRange, noRange);
    end;
    exit;
  end;
  lx.macroExpansions := lx.macroExpansions + 1;
  f := PMacroFrame(arenaAlloc(sizeof(TMacroFrame)));
  f^.fid := lx.fid;
  f^.cur := lx.cur;
  f^.len := lx.len;
  listAdd(lx.macroStack, f);
  setBuffer(lx, m^.fid, m^.b);
  lx.len := m^.e;
  expandMacro := true;
end;

procedure lexNext(var lx: TLexer; var t: TToken);
var
  start: int64;
  c: char;
  k: TTokenKind;
  tp: boolean;
  frame: PIncludeFrame;
  shown: string;
begin
  tp := lx.mode <> lmISO;
  while true do
  begin
    skipWhitespaceAndComments(lx);
    start := lx.cur;
    if lx.cur >= lx.len then
    begin
      if lx.macroStack.count > 0 then { the end of a macro's value }
      begin
        popMacroFrame(lx);
        continue;
      end;
      closeConditionals(lx);
      if lx.includes.count > 0 then
      begin
        { back to the including file }
        frame := PIncludeFrame(listPop(lx.includes));
        setBuffer(lx, frame^.fid, frame^.cur);
        continue;
      end;
      formToken(lx, t, tkEof, start);
      exit;
    end;
    if lx.inAsm then
    begin
      lexAsm(lx, t);
      exit;
    end;

    c := at(lx, lx.cur);
    { template strings: the text between backticks, raw after an r, and the
      text after an interpolation's closing brace }
    if tp and (c = '`') then
    begin
      lx.cur := lx.cur + 1;
      lexTemplate(lx, t, start, false, true);
      exit;
    end;
    if tp and ((c = 'r') or (c = 'R')) and (at(lx, lx.cur + 1) = '`') then
    begin
      lx.cur := lx.cur + 2;
      lexTemplate(lx, t, start, true, true);
      exit;
    end;
    if (c = '}') and (lx.templateDepth > 0) then
    begin
      lx.cur := lx.cur + 1;
      lexTemplate(lx, t, start, false, false);
      exit;
    end;
    if isIdentStart(c) then
    begin
      lexIdentifier(lx, t);
      if lx.macrosOn and (t.kind = tkIdentifier) and expandMacro(lx, start) then
        continue; { the macro's value instead }
      exit;
    end;
    if isDigit(c) then
    begin
      lexNumber(lx, t);
      exit;
    end;
    if (c = '''') or (tp and (c = '#')) then
    begin
      lexString(lx, t);
      exit;
    end;
    if tp and (((c = '$') and isHexDigit(at(lx, lx.cur + 1))) or
               ((c = '%') and ((at(lx, lx.cur + 1) = '0') or (at(lx, lx.cur + 1) = '1'))) or
               ((c = '&') and (at(lx, lx.cur + 1) >= '0') and (at(lx, lx.cur + 1) <= '7'))) then
    begin
      lx.cur := lx.cur + 1;
      if c = '$' then
        lexBasedNumber(lx, t, start, 16)
      else if c = '%' then
        lexBasedNumber(lx, t, start, 2)
      else
        lexBasedNumber(lx, t, start, 8);
      exit;
    end;

    lx.cur := lx.cur + 1;
    k := tkUnknown;
    case c of
      '+': k := tkPlus;
      '-': k := tkMinus;
      '*': k := tkStar;
      '/': k := tkSlash;
      '=':
        begin
          k := tkEqual;
          if at(lx, lx.cur) = '>' then { (a lambda's) }
          begin
            lx.cur := lx.cur + 1;
            k := tkEqualGreater;
          end;
        end;
      ';': k := tkSemi;
      ',': k := tkComma;
      ')': k := tkRParen;
      '[': k := tkLSquare;
      ']': k := tkRSquare;
      '^': k := tkCaret;
      '?': { T?, a ?? b (objfpc, or tp with $nilpointers), x?.m (objfpc) }
        if (lx.mode = lmObjFPC) or lx.nilPointers then
        begin
          k := tkQuestion;
          if (lx.mode = lmObjFPC) and (at(lx, lx.cur) = '.') and
             (at(lx, lx.cur + 1) <> '.') then
          begin
            lx.cur := lx.cur + 1;
            k := tkQuestionPeriod;
          end
          else if at(lx, lx.cur) = '?' then
          begin
            lx.cur := lx.cur + 1;
            k := tkQuestionQuestion;
          end;
        end;
      '@':
        { ISO 7185 allows '@' as another spelling of '^' }
        if tp then
          k := tkAt
        else
          k := tkCaret;
      ':':
        begin
          k := tkColon;
          if at(lx, lx.cur) = '=' then
          begin
            lx.cur := lx.cur + 1;
            k := tkColonEqual;
          end;
        end;
      '<':
        begin
          k := tkLess;
          if at(lx, lx.cur) = '=' then
          begin
            lx.cur := lx.cur + 1;
            k := tkLessEqual;
          end
          else if at(lx, lx.cur) = '>' then
          begin
            lx.cur := lx.cur + 1;
            k := tkNotEqual;
          end;
        end;
      '>':
        begin
          k := tkGreater;
          if at(lx, lx.cur) = '=' then
          begin
            lx.cur := lx.cur + 1;
            k := tkGreaterEqual;
          end;
        end;
      '.':
        begin
          k := tkPeriod;
          if at(lx, lx.cur) = '.' then
          begin
            lx.cur := lx.cur + 1;
            k := tkDotdot;
          end
          else if at(lx, lx.cur) = ')' then
          begin
            lx.cur := lx.cur + 1;
            k := tkRSquare; { ".)" = "]" }
          end;
        end;
      '(':
        begin
          k := tkLParen;
          if at(lx, lx.cur) = '.' then
          begin
            lx.cur := lx.cur + 1;
            k := tkLSquare; { "(." = "[" }
          end;
        end;
    else
      ;
    end;

    { $coperators on: += -= *= /= (Free Pascal's C-style assignments) }
    if lx.cOperators and (at(lx, lx.cur) = '=') and
       (k in [tkPlus, tkMinus, tkStar, tkSlash]) then
    begin
      lx.cur := lx.cur + 1;
      case k of
        tkPlus: k := tkPlusEqual;
        tkMinus: k := tkMinusEqual;
        tkStar: k := tkStarEqual;
      else
        k := tkSlashEqual;
      end;
    end;

    if k <> tkUnknown then
    begin
      formToken(lx, t, k, start);
      exit;
    end;

    { an invalid character: report it, skip it, keep going }
    if (c >= ' ') and (c <= '~') then
      shown := c
    else
      shown := '\x' + hexDigit(ord(c) shr 4) + hexDigit(ord(c) and 15);
    diagErrorR(locOf(lx, start), 'invalid character ''' + shown + ''' in source',
               makeRange(locOf(lx, start), locOf(lx, lx.cur)));
  end;
end;

end.
