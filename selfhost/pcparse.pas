{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcparse;
{$H+} { strings of any length (DIALECT.md section 2) }
{ The recursive-descent parser of the self-hosted compiler; a port of
  src/parse/Parser.cpp. It must produce the same tree and report the same
  diagnostics, with the same error recovery, as the C++ parser.

  One parser runs at a time (units are parsed one after another), so its
  state is kept in this unit's variables. }

interface

uses pcsys, pcutil, pcdiag, pclex, pcast;

{ Parses a whole program; always returns a (possibly partial) tree. }
function parseProgram(fid: longint; mode: TLangMode; delphi: boolean): PDecl;
{ Parses a unit file (Turbo/FPC); nil on a fatal syntax error. }
function parseUnit(fid: longint; mode: TLangMode; delphi: boolean): PDecl;
{ The main input: a unit if it starts with 'unit' (Turbo/FPC; isUnit is
  set, and the unit is parsed only if parseUnits), else a program. }
function parseInput(fid: longint; mode: TLangMode; parseUnits: boolean;
                    var isUnit: boolean): PDecl;
{ A specialization of generic routine g: its declaration parsed again from
  its tokens (an ordinary routine, named as g). }
function reparseGeneric(g: PDecl): PDecl;
{ A specialization of generic type g: its declaration parsed again (an
  ordinary type declaration, named as g), and in methods the
  implementations of its methods. }
function reparseGenericType(g: PDecl; var methods: TPtrList): PDecl;

type
  { declared(NAME) in $IF: the used units' names (their own, and those of
    their interfaces) are added to names, given the units of the uses
    clauses read since the last call and the unit being parsed (if any) }
  TUsedUnitNames = procedure(const usesList: TPtrList; selfName: PName;
                             var names: TPtrList);

const
  loopNone = 0;
  loopWhile = 1;
  loopFor = 2;

var
  usedUnitNames: TUsedUnitNames; { set by the driver }

implementation

type
  TTokenSet = set of TTokenKind;

const
  maxNesting = 256;

type
  PPtrList = ^TPtrList;
  PToken = ^TToken;
  { The tokens of a generic routine (objfpc), parsed again for each
    specialization, and the lexer switches in effect where it was declared. }
  PGenericTokens = ^TGenericTokens;
  TGenericTokens = record
    toks: TPtrList; { of PToken }
    longStrings, advancedRecords, corbaInterfaces, inlineOn: boolean;
    typeHelpers, delphiMode, scopedEnums, raceChecks, nullSafe, nilPointers: boolean;
    packRecords: longint;
    resultSwitch, outSwitch, defaultParamsSwitch: boolean;
    { a generic type's: the next of its method implementations (a list
      that starts at the type's tokens), or nil }
    nextMethod: PGenericTokens;
    { a method implementation's: the attributes written before it, which are
      not among its tokens ([NoInline]); its specializations have them too }
    attrs: TPtrList;
  end;

  { the directives met of a routine whose body is an asm block: where (or
    noLoc) assembler and nostackframe are, and its calling convention }
  TAsmDirectives = record
    assembler_, noFrame: TLoc;
    abi: TAsmABI;
  end;

var
  asmBody: boolean; { the block parsed last is asm ... end }
  lx: TLexer;
  mode: TLangMode;
  { expressions, statements and types being parsed; deeper than maxNesting
    is a fatal error instead of a stack overflow }
  nesting: longint;
  { the levels at which the parser calls itself without enterNesting ('not'
    and sign chains, 'else if', nested routines): at most maxTreeDepth, as
    in Sema }
  treeDepth: longint;
  tok, peekTok: TToken;
  hasPeek: boolean;
  { the tokens after peekTok that peekAt has read (of PToken), from aheadPos }
  ahead: TPtrList;
  aheadPos: longint;
  prevTokEnd: TLoc;
  { parseFieldList skipped to the record's end after an error }
  recordBodySkipped: boolean;
  { attributes a type part read for the routine after it }
  carriedAttrs: TPtrList;
  { generic routines: the tokens consumed are recorded (recording, of
    PToken); or tokens are replayed from a generic's instead of being
    lexed }
  recording: PPtrList;
  replay: pointer; { PGenericTokens }
  { the statement starting with a designator being parsed: its tokens so
    far (of PToken; for += -= *= /=, which read the designator again), or
    nil }
  stmtTokens: PPtrList;
  { the body of a lambda that copies everything it uses ([=]): the names
    consumed (of PIdent; not after a '.'), or nil. lastKind: the last token
    consumed }
  lambdaNames: PPtrList;
  lastKind: TTokenKind;
  { in parseRoutineDecl: a class constructor or destructor's
    implementation }
  parsingClassInit: boolean;
  replayPos: longint;
  { parsing a generic routine: type parameters may follow its name
    (genericTypeParams receives them) }
  parsingGeneric: boolean;
  { in an ensures or an invariant: old(x) is the value at the routine's start }
  inEnsures: boolean;
  atLoopBody: longint; { loopWhile, loopFor: the next begin is a loop's }
  genericTypeParams: TPtrList;
  { the where clauses of the generic being parsed (of PConstraint) }
  genericConstraints: TPtrList;
  { the generic types declared so far (of PDecl): a method implementation
    for one of them (TList.Add) is a template }
  genericTypes: TPtrList;
  { specialize TList<integer>.Create in an expression: the type is given a
    hidden name ($spec1 = specialize TList<integer>), declared in the block
    being parsed, which gets these declarations (of PDecl) when it ends }
  hiddenTypeDecls: TPtrList;
  hiddenTypes: longint;
  { the static asserts parsed in the declaration parts being parsed; a block
    takes those from its mark }
  pendingAsserts: TPtrList; { of PStaticAssert }
  { (also the hidden routines of lambdas, $lambda1: see parseLambda) }
  hiddenLambdas: longint;
  { declared(NAME): the units of the uses clauses read (of PIdent), not yet
    given to usedUnitNames; the unit being parsed }
  pendingUses: TPtrList;
  unitName: PName;

{ --- Token helpers --- }

procedure nextToken(var t: TToken);
var
  g: PGenericTokens;
begin
  if replay = nil then
  begin
    lexNext(lx, t);
    exit;
  end;
  g := PGenericTokens(replay);
  if replayPos < g^.toks.count then
  begin
    t := PToken(listGet(g^.toks, replayPos))^;
    replayPos := replayPos + 1;
  end
  else
  begin
    fillchar(t, sizeof(TToken), 0);
    t.kind := tkEOF;
  end;
end;

procedure declareName(const name: TIdent);
begin
  if identValid(name) then
    lexDeclareName(lx, name.name, false);
end;

{ before declared(NAME): the names of the units used so far }
procedure loadPendingUses(var l: TLexer);
var
  usesList, names: TPtrList;
  i: longint;
begin
  if (pendingUses.count = 0) or not assigned(usedUnitNames) then
    exit;
  usesList := pendingUses;
  listInit(pendingUses);
  listInit(names);
  usedUnitNames(usesList, unitName, names);
  for i := 0 to names.count - 1 do
    lexDeclareUnitName(l, PName(listGet(names, i)));
end;

{ delphi: the file starts in Delphi mode (pclex.pas's delphiDefault) }
procedure startParser(fid: longint; m: TLangMode; delphi: boolean);
begin
  recordBodySkipped := false;
  recording := nil;
  lambdaNames := nil;
  lastKind := tkEOF;
  replay := nil;
  stmtTokens := nil;
  parsingClassInit := false;
  parsingGeneric := false;
  listInit(genericTypes);
  listInit(hiddenTypeDecls);
  listInit(pendingAsserts);
  hiddenTypes := 0;
  hiddenLambdas := 0;
  listInit(pendingUses);
  unitName := nil;
  beforeDeclared := @loadPendingUses;
  mode := m;
  lexInit(lx, fid, m);
  if delphi then
    lexStartInDelphiMode(lx);
  hasPeek := false;
  listInit(ahead);
  aheadPos := 0;
  prevTokEnd := noLoc;
  nesting := 0;
  treeDepth := 0;
  lexNext(lx, tok);
end;

function makeIdentifier(const t: TToken): TIdent; forward;

{ Records the current token as consumed. }
procedure noteConsumed;
var
  p: PToken;
  id: PIdent;
begin
  if (lambdaNames <> nil) and (tok.kind = tkIdentifier) and (lastKind <> tkPeriod) then
  begin
    id := PIdent(arenaAlloc(sizeof(TIdent)));
    id^ := makeIdentifier(tok);
    listAdd(lambdaNames^, id);
  end;
  lastKind := tok.kind;
  if recording <> nil then
  begin
    p := PToken(arenaAlloc(sizeof(TToken)));
    p^ := tok;
    listAdd(recording^, p);
  end;
  if stmtTokens <> nil then
  begin
    p := PToken(arenaAlloc(sizeof(TToken)));
    p^ := tok;
    listAdd(stmtTokens^, p);
  end;
  prevTokEnd := tokenEnd(tok);
end;

function consumeToken: TLoc;
begin
  noteConsumed;
  consumeToken := tok.loc;
  if hasPeek then
  begin
    tok := peekTok;
    hasPeek := aheadPos < ahead.count;
    if hasPeek then
    begin
      peekTok := PToken(listGet(ahead, aheadPos))^;
      aheadPos := aheadPos + 1;
    end;
  end
  else
    nextToken(tok);
end;

procedure peekToken;
begin
  if not hasPeek then
  begin
    nextToken(peekTok);
    hasPeek := true;
  end;
end;

function peekKind: TTokenKind;
begin
  peekToken;
  peekKind := peekTok.kind;
end;

{ The token i places after tok (0: tok itself). }
procedure peekAt(i: longint; var t: TToken);
var
  p: PToken;
begin
  if i = 0 then
  begin
    t := tok;
    exit;
  end;
  peekToken;
  if i = 1 then
  begin
    t := peekTok;
    exit;
  end;
  while ahead.count - aheadPos < i - 1 do
  begin
    p := PToken(arenaAlloc(sizeof(TToken)));
    nextToken(p^);
    listAdd(ahead, p);
  end;
  t := PToken(listGet(ahead, aheadPos + i - 2))^;
end;

function tryConsume(k: TTokenKind): boolean;
begin
  if tok.kind <> k then
    exit(false);
  consumeToken;
  tryConsume := true;
end;

function describe(k: TTokenKind): string;
begin
  case k of
    tkIdentifier: describe := 'identifier';
    tkIntegerLiteral: describe := 'integer';
    tkRealLiteral: describe := 'real number';
    tkStringLiteral: describe := 'string';
    tkEof: describe := 'end of file';
  else
    if tokenSpellings[k] <> '' then
      describe := '''' + tokenSpellings[k] + ''''
    else
      describe := tokenNames[k];
  end;
end;

{ If the current token is k, consumes it. Otherwise reports "expected 'k'
  <context>" right after the previous token and returns false. }
function expect(k: TTokenKind; const context: string): boolean;
var
  where: TLoc;
  msg: string;
begin
  if tryConsume(k) then
    exit(true);
  if prevTokEnd <> noLoc then
    where := prevTokEnd
  else
    where := tok.loc;
  msg := 'expected ' + describe(k);
  if context <> '' then
    msg := msg + ' ' + context;
  diagError(where, msg);
  expect := false;
end;

{ The '>' that ends type parameters or arguments: also the first half of a
  `>=` (TList<T>=class), whose '=' becomes the current token. }
function expectTypeListEnd(const context: string): boolean;
begin
  if tok.kind <> tkGreaterEqual then
    exit(expect(tkGreater, context));
  tok.kind := tkGreater;
  tok.len := 1;
  noteConsumed;
  tok.kind := tkEqual;
  tok.loc := tok.loc + 1;
  expectTypeListEnd := true;
end;

procedure skipUntil(stop: TTokenSet);
begin
  while tok.kind <> tkEof do
  begin
    if tok.kind in stop then
      exit;
    consumeToken;
  end;
end;

function tokenSpelling(const t: TToken): PName;
var
  fid: longint;
begin
  fid := smFileOf(t.loc);
  tokenSpelling := internChars(smFileData(fid), t.loc - smFileStart(fid), t.len);
end;

function makeIdentifier(const t: TToken): TIdent;
var
  id: TIdent;
begin
  id.name := t.name;
  id.spelling := tokenSpelling(t);
  id.loc := t.loc;
  makeIdentifier := id;
end;

{ Labels compare by value: 0010 and 10 are the same label. }
function makeLabel(const t: TToken): TIdent;
var
  id: TIdent;
begin
  id.name := intern(uintToStr(t.intValue));
  id.spelling := tokenSpelling(t);
  id.loc := t.loc;
  makeLabel := id;
end;

function expectIdentifier(var id: TIdent; const what: string): boolean;
begin
  if tok.kind <> tkIdentifier then
  begin
    diagError(tok.loc, 'expected ' + what);
    exit(false);
  end;
  id := makeIdentifier(tok);
  consumeToken;
  expectIdentifier := true;
end;

{ Appends PIdent items to names. }
function parseIdentList(var names: TPtrList; const what: string): boolean;
var
  id: TIdent;
begin
  repeat
    if not expectIdentifier(id, what) then
      exit(false);
    listAdd(names, newIdent(id));
  until not tryConsume(tkComma);
  parseIdentList := true;
end;

procedure unsupported(const what: string);
begin
  diagErrorR(tok.loc, what + ' not supported yet', tokenRange(tok));
end;

function startsStatement: boolean;
begin
  startsStatement := tok.kind in [tkIdentifier, tkKwBegin, tkKwIf, tkKwWhile,
                                  tkKwRepeat, tkKwFor, tkKwCase, tkKwWith,
                                  tkKwGoto, tkKwAsm, tkIntegerLiteral, tkKwInherited,
                                  tkKwTry, tkKwRaise];
end;

{ The word of a section that is not reserved (threadvar or resourcestring): it
  is one where a declaration starts and a name follows it. }
function startsSectionNamed(const word: string): boolean;
begin
  startsSectionNamed := (mode <> lmISO) and (tok.kind = tkIdentifier) and
                        nameEquals(tok.name, word) and (peekKind = tkIdentifier);
end;

function startsWordSection: boolean;
begin
  startsWordSection := startsSectionNamed('threadvar') or
                       startsSectionNamed('resourcestring');
end;

function startsDeclarationPart: boolean;
begin
  if (mode = lmObjFPC) and (tok.kind in [tkKwConstructor, tkKwDestructor, tkKwClass]) then
    exit(true); { method implementations (class procedure TFoo.P) }
  startsDeclarationPart := tok.kind in [tkKwLabel, tkKwConst, tkKwType,
                                        tkKwVar, tkKwProcedure, tkKwFunction];
end;

{ Enters one nesting level; false (after a fatal error) if too deep. }
function enterNesting: boolean;
begin
  if nesting >= maxNesting then
  begin
    if not diagShouldStop then
      diagFatal(tok.loc, 'nesting too deep (more than ' + intToStr(maxNesting) +
                ' levels of expressions, statements or types)');
    exit(false);
  end;
  nesting := nesting + 1;
  enterNesting := true;
end;

{ objfpc: as in Free Pascal (without -Sg), at label and at goto. The labels
  and gotos are parsed as usual, so no other errors follow. }
procedure diagNoGoto;
begin
  diagErrorR(tok.loc, 'labels and ''goto'' are not supported with --mode=objfpc',
             tokenRange(tok));
end;

function isIdentifierNamed(const s: string): boolean;
begin
  isIdentifierNamed := (tok.kind = tkIdentifier) and nameEquals(tok.name, s);
end;

{ await, spawn, scope, detached and async are not reserved: each is that
  word where it starts its construct and no declaration of it is visible. }
function isAsyncWord(const w: string): boolean;
begin
  isAsyncWord := (mode = lmObjFPC) and isIdentifierNamed(w) and
                 not lexIsDeclared(lx, intern(w));
end;

{ raceQualifier = "shared" | "isolated"  (objfpc, before a type; the words
  are not reserved: a qualifier where a type follows and no declaration of
  the word is visible) }
function parseRaceQualifier: longint;
var
  q: longint;
begin
  q := rqNone;
  if isAsyncWord('shared') then
    q := rqShared
  else if isAsyncWord('isolated') then
    q := rqIsolated;
  if (q <> rqNone) and
     (peekKind in [tkIdentifier, tkKwArray, tkKwString, tkCaret, tkKwPacked, tkLParen]) then
    consumeToken
  else
    q := rqNone;
  parseRaceQualifier := q;
end;


{ objfpc: generic function F<T, U>(...): ...; (a template) }
function startsGeneric: boolean;
begin
  startsGeneric := (mode = lmObjFPC) and isIdentifierNamed('generic') and
                   (peekKind in [tkKwFunction, tkKwProcedure, tkKwClass]);
end;

function startsSpecialize: boolean;
begin
  startsSpecialize := (mode = lmObjFPC) and isIdentifierNamed('specialize') and
                      (peekKind = tkIdentifier);
end;

{ Free Pascal's hint directives: the flag of the word tok is, or 0. }
{ The calling convention word (cdecl, stdcall) at tok, or ccDefault. }
function callConvOfTok(const t: TToken): longint;
var
  w: string;
begin
  callConvOfTok := ccDefault;
  if (mode = lmISO) or (t.kind <> tkIdentifier) then
    exit;
  w := nameStr(t.name);
  if w = 'cdecl' then
    callConvOfTok := ccCDecl
  else if w = 'stdcall' then
    callConvOfTok := ccStdCall;
end;

{ A directive of a routine whose body is an asm block (assembler,
  nostackframe, ms_abi_default, ...) at tok, or register, which changes
  nothing. }
function parseAsmDirective(var d: TAsmDirectives; var cc: longint): boolean;
var
  w: string;
begin
  parseAsmDirective := false;
  if (tok.kind <> tkIdentifier) or (peekKind <> tkSemi) then
    exit;
  w := nameStr(tok.name);
  if w = 'assembler' then
    d.assembler_ := tok.loc
  else if w = 'nostackframe' then
    d.noFrame := tok.loc
  else if (w = 'ms_abi_default') or (w = 'ms_abi_cdecl') then
    d.abi := aaMicrosoft
  else if (w = 'sysv_abi_default') or (w = 'sysv_abi_cdecl') then
    d.abi := aaSystemV
  else if w <> 'register' then
    exit;
  if (w = 'ms_abi_cdecl') or (w = 'sysv_abi_cdecl') then
    cc := ccCDecl;
  consumeToken;
  consumeToken; { ';' }
  parseAsmDirective := true;
end;

{ Reports the directives of d that only an asm block's routine has. }
procedure noAsmDirectives(const d: TAsmDirectives; const why: string);
begin
  if d.assembler_ <> noLoc then
    diagError(d.assembler_, '''assembler'' ' + why);
  if d.noFrame <> noLoc then
    diagError(d.noFrame, '''nostackframe'' ' + why);
end;

{ Consumes the calling convention word at tok into cc (warning if one was
  already given). }
procedure takeCallConv(var cc: longint);
var
  nw: longint;
  loc: TLoc;
  r: TRange;
begin
  nw := callConvOfTok(tok);
  loc := tok.loc;
  r := makeRange(loc, loc + length(callConvName(nw)));
  consumeToken;
  if cc = nw then
    diagWarningR(loc, 'calling convention ''' + callConvName(nw) +
                 ''' is given twice', r)
  else if cc <> ccDefault then
    diagWarningR(loc, 'calling convention ''' + callConvName(nw) +
                 ''' replaces ''' + callConvName(cc) + '''', r);
  cc := nw;
end;

function hintFlagOf: longint;
var
  w: string;
begin
  hintFlagOf := 0;
  if (mode = lmISO) or (tok.kind <> tkIdentifier) then
    exit;
  w := nameStr(tok.name);
  if w = 'deprecated' then
    hintFlagOf := hintDeprecated
  else if w = 'experimental' then
    hintFlagOf := hintExperimental
  else if w = 'platform' then
    hintFlagOf := hintPlatform
  else if w = 'library' then
    hintFlagOf := hintLibrary
  else if w = 'unimplemented' then
    hintFlagOf := hintUnimplemented;
end;

{ hints = ( "deprecated" [ string ] | "experimental" | "platform"
            | "library" | "unimplemented" ) ... (Turbo/FPC), after a
  declaration's type or value }
procedure parseHints(var flags: longint; var msg: PName);
var
  f: longint;
begin
  flags := 0;
  msg := nil;
  f := hintFlagOf;
  while f <> 0 do
  begin
    consumeToken;
    flags := flags or f;
    if (f = hintDeprecated) and (tok.kind = tkStringLiteral) then
    begin
      msg := tok.strValue;
      consumeToken;
    end;
    f := hintFlagOf;
  end;
end;

{ A hint directive after a routine's or property's ";":  deprecated 'm'; }
function parseSeparatedHint(var flags: longint; var msg: PName): boolean;
var
  f: longint;
  w: string;
begin
  f := hintFlagOf;
  if f = 0 then
    exit(false);
  w := nameStr(tok.name);
  consumeToken;
  flags := flags or f;
  if (f = hintDeprecated) and (tok.kind = tkStringLiteral) then
  begin
    msg := tok.strValue;
    consumeToken;
  end;
  expect(tkSemi, 'after ''' + w + '''');
  parseSeparatedHint := true;
end;

function rawText(const t: TToken): string;
begin
  rawText := tokenText(t);
end;

{ --- Forward declarations of the mutually recursive parts --- }

{ A function without parameters cannot call itself by name in the dialect
  (FPC's objfpc mode reads the name as its result): these helpers re-enter
  parseTypedConstValue, parseType, parseStatement and parseFactor. }
function nestedTypedConstValue: PNode; forward;
function nestedType: PTypeSpec; forward;
function nestedStatement: PNode; forward;
function parseLambda: PNode; forward;
function nestedFactor: PNode; forward;
{ A factor that is the operand of a sign or 'not'. }
function nestedOperand: PNode; forward;

function parseBlock(inRoutine: boolean): PBlock; forward;
function parseAsmStmt(whole: boolean): PNode; forward;
procedure parseDeclarations(var decls: TPtrList; inInterface: boolean); forward;
function parseType: PTypeSpec; forward;
function parseSimpleType: PTypeSpec; forward;
function parseTupleType(always: boolean): PTypeSpec; forward;
function parseNamedType: PTypeSpec; forward;
function parseStatement: PNode; forward;
procedure rejectAutoFreeField; forward;
function parseCompoundStmt: PNode; forward;
procedure parseStatementSequence(var body: TPtrList; terminator: TTokenKind;
                                 openLoc: TLoc; const openWord: string); forward;
procedure parseStatementSequenceAlt(var body: TPtrList;
                                    terminator, alt: TTokenKind; openLoc: TLoc;
                                    const openWord: string); forward;
function newRoutine(loc: TLoc; const name: TIdent; isFunction: boolean;
                    const params: TPtrList; hasParamList: boolean;
                    resultSpec: PTypeSpec; body: PBlock;
                    isForward: boolean): PDecl; forward;
function parseExpression: PNode; forward;
{ first: the first operand, already parsed (or nil) }
function parseExpressionFrom(first: PNode): PNode; forward;

{ attributes = ( "[" attribute ( "," attribute )* "]" )* .
  attribute  = ident [ "(" [ expr ( "," expr )* ] ")" ] .   (Turbo/FPC)
  Appends PAttribute items to attrList; false after an error. }
function parseAttributes(var attrList: TPtrList): boolean;
var
  open, lparen: TLoc;
  a: PAttribute;
  e: PNode;
begin
  parseAttributes := false;
  while tok.kind = tkLSquare do
  begin
    open := consumeToken;
    if mode = lmISO then
    begin
      diagError(open, 'attributes are a Turbo/Free Pascal extension; use ' +
                '--mode=tp');
      exit;
    end;
    repeat
      a := PAttribute(arenaAlloc(sizeof(TAttribute)));
      if not expectIdentifier(a^.name, 'attribute name') then
        exit;
      if tok.kind = tkLParen then
      begin
        lparen := consumeToken;
        a^.hasArgs := true;
        if tok.kind <> tkRParen then
          repeat
            e := parseExpression;
            if e = nil then
              exit;
            listAdd(a^.args, e);
          until not tryConsume(tkComma);
        if not expect(tkRParen, 'after the attribute''s arguments') then
        begin
          diagNote(lparen, 'to match this ''(''');
          exit;
        end;
      end;
      listAdd(attrList, a);
    until not tryConsume(tkComma);
    if not expect(tkRSquare, 'after the attributes') then
    begin
      diagNote(open, 'to match this ''[''');
      exit;
    end;
  end;
  parseAttributes := true;
end;

{ Gives the pending attributes to items[start..] (declarations); pending
  is emptied. }
procedure attachAttributes(var pending: TPtrList; const items: TPtrList;
                           start: longint);
var
  i, j: longint;
  d: PDecl;
begin
  if pending.count = 0 then
    exit;
  for i := start to items.count - 1 do
  begin
    d := PDecl(listGet(items, i));
    for j := 0 to pending.count - 1 do
      listAdd(d^.attrs, listGet(pending, j));
  end;
  listClear(pending);
end;
function parseSimpleExpression: PNode; forward;
{ first: the expression's first factor, already parsed (no sign) }
function parseSimpleExpressionFrom(first: PNode): PNode; forward;
function nameRef(const id: TIdent): PNode; forward;
function parseSelectors(base: PNode): PNode; forward;
function startsWhere: boolean; forward;
function parseTypeParamList: boolean; forward;
procedure parseWhereClause; forward;
function parseFormalParams(var params: TPtrList): boolean; forward;
function parseFormalParamsClose(var params: TPtrList; close: TTokenKind): boolean; forward;
function parseCaseLabel(allowRange: boolean): PCaseLabel; forward;
function parseActualParams(var args: TPtrList; allowFormat: boolean): boolean; forward;

{ --- Program and units --- }

{ The parts after the first of a name with dots (Acme.Net.Http) are added to
  name and spelling, each after a '.' if there is something before it. }
function parseDottedName(var name, spelling: string): boolean;
var
  part: TIdent;
begin
  while tryConsume(tkPeriod) do
  begin
    if not expectIdentifier(part, 'unit name after ''.''') then
      exit(false);
    if name <> '' then
      name := name + '.';
    name := name + nameStr(part.name);
    spelling := spelling + '.' + nameStr(part.spelling);
  end;
  parseDottedName := true;
end;

{ A unit's name, in a uses clause or its heading; System.SysUtils is unit
  sysutils. }
function parseUnitName(var u: TIdent): boolean;
var
  name, spelling: string;
begin
  if not expectIdentifier(u, 'unit name') then
    exit(false);
  if tok.kind <> tkPeriod then
    exit(true);
  { A scope is only in the spelling (System.Generics.Collections is unit
    Generics.Collections). }
  name := '';
  if not isUnitScope(nameStr(u.name)) then
    name := nameStr(u.name);
  spelling := nameStr(u.spelling);
  if not parseDottedName(name, spelling) then
    exit(false);
  u.name := intern(name);
  u.spelling := intern(spelling);
  parseUnitName := true;
end;

function parseUsesClause(var usesList: TPtrList): boolean;
var
  listed: boolean;
  i: longint;
  u: TIdent;
begin
  consumeToken; { 'uses' }
  repeat
    listed := parseUnitName(u);
    if listed then
      listAdd(usesList, newIdent(u));
  until not listed or not tryConsume(tkComma);
  { declared(NAME) right after the clause sees the units' names }
  for i := 0 to usesList.count - 1 do
  begin
    listAdd(pendingUses, listGet(usesList, i));
    lexAddUnitQualifier(lx, PIdent(listGet(usesList, i))^.name);
  end;
  if not listed or not expect(tkSemi, 'after uses clause') then
  begin
    skipUntil([tkSemi, tkKwBegin, tkKwVar, tkKwConst, tkKwType,
               tkKwProcedure, tkKwFunction]);
    tryConsume(tkSemi);
    exit(false);
  end;
  parseUsesClause := true;
end;

function parseProgramHere: PDecl;
var
  programLoc, lparen: TLoc;
  name: TIdent;
  params, usesList: TPtrList;
  b: PBlock;
  p: PDecl;
  genFor: TIdent;
  low, spelling: string;
begin
  programLoc := tok.loc;
  name := noIdent;
  genFor := noIdent;
  listInit(params);
  listInit(usesList);
  if isIdentifierNamed('generator') and (peekKind = tkIdentifier) then
  begin
    { generator Name for Attr;  (a source generator, see unit p3gen) }
    consumeToken;
    name := makeIdentifier(tok);
    consumeToken;
    if expect(tkKwFor, 'after the generator''s name') then
      expectIdentifier(genFor, 'attribute name after ''for''');
    if not expect(tkSemi, 'after generator heading') then
      skipUntil([tkSemi, tkKwBegin, tkKwVar, tkKwConst, tkKwType, tkKwLabel,
                 tkKwProcedure, tkKwFunction]);
    tryConsume(tkSemi);
  end
  else if not tryConsume(tkKwProgram) then
  begin
    diagError(tok.loc, 'expected ''program''');
    { recover by looking for the program's block }
    while (tok.kind <> tkEof) and (tok.kind <> tkKwBegin) and
          not startsDeclarationPart and not startsWordSection do
      consumeToken;
  end
  else
  begin
    if tok.kind = tkIdentifier then
    begin
      name := makeIdentifier(tok);
      consumeToken;
      if (tok.kind = tkPeriod) and (mode <> lmISO) then { Acme.Demo }
      begin
        low := nameStr(name.name);
        spelling := nameStr(name.spelling);
        parseDottedName(low, spelling);
        name.name := intern(low);
        name.spelling := intern(spelling);
      end;
    end
    else
      diagError(tok.loc, 'expected program name after ''program''');

    if tok.kind = tkLParen then
    begin
      lparen := consumeToken;
      repeat
        if tok.kind = tkIdentifier then
        begin
          listAdd(params, newIdent(makeIdentifier(tok)));
          consumeToken;
        end
        else
        begin
          diagError(tok.loc, 'expected program parameter name');
          skipUntil([tkComma, tkRParen, tkSemi, tkKwBegin]);
        end;
      until not tryConsume(tkComma);
      if not expect(tkRParen, 'after program parameters') then
        diagNote(lparen, 'to match this ''(''');
    end;

    if not expect(tkSemi, 'after program heading') then
      skipUntil([tkSemi, tkKwBegin, tkKwVar, tkKwConst, tkKwType, tkKwLabel,
                 tkKwProcedure, tkKwFunction]);
    tryConsume(tkSemi);
  end;

  if tok.kind = tkKwUses then
    parseUsesClause(usesList)
  else if isIdentifierNamed('uses') and (peekKind = tkIdentifier) then
  begin
    { 'uses' is not reserved in ISO Pascal }
    diagErrorR(tok.loc, 'units are a Turbo/Free Pascal extension; use --mode=tp',
               tokenRange(tok));
    skipUntil([tkSemi]);
    tryConsume(tkSemi);
  end;

  b := parseBlock(false);

  if not diagShouldStop then
  begin
    if tok.kind = tkPeriod then
    begin
      consumeToken;
      if tok.kind <> tkEof then
        diagWarning(tok.loc, 'text after end of program is ignored');
    end
    else
      expect(tkPeriod, 'at end of program');
  end;

  p := newDecl(dkProgram, name, programLoc);
  p^.progParams := params;
  p^.progUses := usesList;
  p^.progBlock := b;
  p^.generatorFor := genFor;
  parseProgramHere := p;
end;

function parseProgram(fid: longint; mode: TLangMode; delphi: boolean): PDecl;
begin
  startParser(fid, mode, delphi);
  parseProgram := parseProgramHere;
end;

function newBlock(const decls: TPtrList; body: PNode): PBlock;
var
  b: PBlock;
begin
  b := PBlock(arenaAlloc(sizeof(TBlock)));
  b^.decls := decls;
  b^.body := body;
  listInit(b^.asserts);
  newBlock := b;
end;

{ `static assert(`: objfpc, where `static` is not otherwise a declaration. }
function startsStaticAssert: boolean;
begin
  startsStaticAssert := (mode = lmObjFPC) and isIdentifierNamed('static') and
                        (peekKind = tkIdentifier) and nameEquals(peekTok.name, 'assert');
end;

{ staticassert = "static" "assert" "(" expr [ "," expr ] ")" . }
function parseStaticAssertHead(a: PStaticAssert): boolean;
begin
  a^.loc := consumeToken; { static }
  consumeToken;           { assert }
  a^.after := nil;
  a^.cond := nil;
  a^.msg := nil;
  a^.e := a^.loc;
  if not expect(tkLParen, 'after ''static assert''') then
    exit(false);
  a^.cond := parseExpression;
  if tryConsume(tkComma) then
    a^.msg := parseExpression;
  a^.e := tokenEnd(tok);
  parseStaticAssertHead := expect(tkRParen, 'after the static assert');
end;

function newStaticAssert: PStaticAssert;
begin
  newStaticAssert := PStaticAssert(arenaAlloc(sizeof(TStaticAssert)));
end;

{ Among declarations and members, a ';' ends it. }
procedure parseStaticAssert(const decls: TPtrList);
var
  a: PStaticAssert;
  ok: boolean;
begin
  a := newStaticAssert;
  ok := parseStaticAssertHead(a);
  if ok then
    ok := expect(tkSemi, 'after ''static assert(...)''');
  if not ok then
  begin
    skipUntil([tkSemi, tkKwBegin]);
    tryConsume(tkSemi);
  end;
  if decls.count > 0 then
    a^.after := PDecl(listGet(decls, decls.count - 1));
  if a^.cond <> nil then
    listAdd(pendingAsserts, a);
end;

{ The static asserts at this point of a record or class body, added to
  asserts. }
procedure parseMemberAsserts(var asserts: TPtrList);
var
  a: PStaticAssert;
  ok: boolean;
begin
  while startsStaticAssert and not diagShouldStop do
  begin
    a := newStaticAssert;
    ok := parseStaticAssertHead(a);
    { (the ';' may be left out before 'end') }
    if ok and not tryConsume(tkSemi) and (tok.kind <> tkKwEnd) then
      ok := expect(tkSemi, 'after ''static assert(...)''');
    if not ok then
    begin
      skipUntil([tkSemi, tkKwEnd]);
      tryConsume(tkSemi);
    end;
    if a^.cond <> nil then
      listAdd(asserts, a);
  end;
end;

{ The finalization part of a unit, up to its 'end'. }
function parseFinalization: PDecl;
var
  loc: TLoc;
  name: TIdent;
  stmts, decls, none: TPtrList;
  hiddenMark, i: longint;
  nullSafe, nilPointers: boolean;
  body: PNode;
  r: PDecl;
begin
  loc := consumeToken;
  name.name := intern('finalization');
  name.spelling := name.name;
  name.loc := loc;
  hiddenMark := hiddenTypeDecls.count;
  nullSafe := lx.nullSafe;
  nilPointers := lx.nilPointers;
  listInit(stmts);
  parseStatementSequence(stmts, tkKwEnd, loc, 'finalization');
  body := newNode(nkCompound, loc, tokenEnd(tok));
  body^.stmts := stmts;
  listInit(decls);
  for i := hiddenMark to hiddenTypeDecls.count - 1 do
    listAdd(decls, listGet(hiddenTypeDecls, i));
  hiddenTypeDecls.count := hiddenMark;
  listInit(none);
  r := newRoutine(loc, name, false, none, false, nil, newBlock(decls, body), false);
  r^.body^.nullSafe := nullSafe;
  r^.body^.nilPointers := nilPointers;
  r^.isFinalization := true;
  parseFinalization := r;
end;

{ unit = "unit" ident ";" "interface" [usesList] decls
         "implementation" [usesList] decls [("begin"|"initialization") stmts]
         ["finalization" stmts] "end" "." . }
function parseUnitHere: PDecl;
var
  initNullSafe, initNilPointers, isBegin: boolean;
  unitLoc, initLoc, endLoc, implLoc, declsEndLoc: TLoc;
  name: TIdent;
  ifaceUses, implUses, ifaceDecls, implDecls, init, none: TPtrList;
  empty, body: PNode;
  u: PDecl;
  k, ifaceAssertMark, implAssertMark: longint;
  ifaceAsserts, implAsserts: TPtrList;
begin
  parseUnitHere := nil;
  unitLoc := tok.loc;
  if not tryConsume(tkKwUnit) then
  begin
    diagError(tok.loc, 'expected ''unit''');
    exit;
  end;
  if not parseUnitName(name) or not expect(tkSemi, 'after unit name') then
    exit;
  unitName := name.name;
  lexAddUnitQualifier(lx, name.name);
  if not expect(tkKwInterface, 'after unit heading') then
    exit;
  listInit(ifaceUses);
  listInit(implUses);
  if tok.kind = tkKwUses then
    parseUsesClause(ifaceUses);
  listInit(ifaceDecls);
  ifaceAssertMark := pendingAsserts.count;
  parseDeclarations(ifaceDecls, true);
  listInit(ifaceAsserts);
  for k := ifaceAssertMark to pendingAsserts.count - 1 do
    listAdd(ifaceAsserts, listGet(pendingAsserts, k));
  pendingAsserts.count := ifaceAssertMark;

  implLoc := tok.loc;
  if not expect(tkKwImplementation, 'after the interface part') then
    exit;
  if tok.kind = tkKwUses then
    parseUsesClause(implUses);
  listInit(implDecls);
  implAssertMark := pendingAsserts.count;
  parseDeclarations(implDecls, false);
  listInit(implAsserts);
  for k := implAssertMark to pendingAsserts.count - 1 do
    listAdd(implAsserts, listGet(pendingAsserts, k));
  pendingAsserts.count := implAssertMark;
  declsEndLoc := tok.loc;

  { optional initialization part }
  listInit(init);
  initLoc := tok.loc;
  initNullSafe := lx.nullSafe;
  initNilPointers := lx.nilPointers;
  if tok.kind in [tkKwBegin, tkKwInitialization] then
  begin
    isBegin := tok.kind = tkKwBegin;
    initLoc := consumeToken;
    if isBegin then
      parseStatementSequenceAlt(init, tkKwEnd, tkKwFinalization, initLoc, 'begin')
    else
      parseStatementSequenceAlt(init, tkKwEnd, tkKwFinalization, initLoc,
                                'initialization');
    if isBegin and (tok.kind = tkKwFinalization) then
    begin
      diagErrorR(tok.loc, 'a unit with a ''finalization'' part starts its statements ' +
                 'with ''initialization'', not ''begin''', tokenRange(tok));
      diagNote(initLoc, '''begin'' is here');
    end;
  end;
  endLoc := tokenEnd(tok);
  { the types the initialization statements specialized by the way }
  for k := 0 to hiddenTypeDecls.count - 1 do
    listAdd(implDecls, listGet(hiddenTypeDecls, k));
  hiddenTypeDecls.count := 0;
  { optional finalization part: a hidden procedure }
  if tok.kind = tkKwFinalization then
    listAdd(implDecls, parseFinalization);
  if not expect(tkKwEnd, 'at end of unit') or
     not expect(tkPeriod, 'after ''end''') then
    exit;
  listInit(none);
  empty := newNode(nkCompound, initLoc, initLoc);
  empty^.stmts := none;
  body := newNode(nkCompound, initLoc, endLoc);
  body^.stmts := init;
  u := newDecl(dkUnit, name, unitLoc);
  u^.ifaceUses := ifaceUses;
  u^.implUses := implUses;
  u^.iface := newBlock(ifaceDecls, empty);
  u^.impl := newBlock(implDecls, body);
  u^.iface^.asserts := ifaceAsserts;
  u^.impl^.asserts := implAsserts;
  u^.impl^.nullSafe := initNullSafe;
  u^.impl^.nilPointers := initNilPointers;
  u^.implLoc := implLoc;
  u^.declsEndLoc := declsEndLoc;
  parseUnitHere := u;
end;

function parseUnit(fid: longint; mode: TLangMode; delphi: boolean): PDecl;
var
  savedLx: TLexer;
  savedMode: TLangMode;
  savedTok, savedPeek: TToken;
  savedHasPeek, savedSkipped, savedGeneric: boolean;
  savedAhead: TPtrList;
  savedAheadPos: longint;
  savedPrev: TLoc;
  savedNesting, savedTreeDepth, savedPos: longint;
  savedRec, savedStmtToks: PPtrList;
  savedReplay: pointer;
  savedTypeParams, savedUses: TPtrList;
  savedUnit: PName;
  savedGenericTypes, savedHiddenDecls: TPtrList;
  savedHiddenTypes, savedLambdas: longint;
  savedLambdaNames: PPtrList;
  savedLastKind: TTokenKind;
  savedClassInit: boolean;
begin
  { a used unit may be loaded while another file is parsed (declared(NAME)
    in $IF, or the first time a word that is not reserved, such as async,
    is checked against the declarations): the parser's state is kept }
  savedGenericTypes := genericTypes;
  savedHiddenDecls := hiddenTypeDecls;
  savedHiddenTypes := hiddenTypes;
  savedLambdas := hiddenLambdas;
  savedLambdaNames := lambdaNames;
  savedLastKind := lastKind;
  savedClassInit := parsingClassInit;
  savedLx := lx;
  savedMode := mode;
  savedTok := tok;
  savedPeek := peekTok;
  savedHasPeek := hasPeek;
  savedAhead := ahead;
  savedAheadPos := aheadPos;
  listInit(ahead);
  aheadPos := 0;
  savedSkipped := recordBodySkipped;
  savedGeneric := parsingGeneric;
  savedPrev := prevTokEnd;
  savedNesting := nesting;
  savedTreeDepth := treeDepth;
  savedPos := replayPos;
  savedRec := recording;
  savedReplay := replay;
  savedStmtToks := stmtTokens;
  savedTypeParams := genericTypeParams;
  savedUses := pendingUses;
  savedUnit := unitName;
  startParser(fid, mode, delphi);
  parseUnit := parseUnitHere;
  lx := savedLx;
  mode := savedMode;
  tok := savedTok;
  peekTok := savedPeek;
  hasPeek := savedHasPeek;
  ahead := savedAhead;
  aheadPos := savedAheadPos;
  recordBodySkipped := savedSkipped;
  parsingGeneric := savedGeneric;
  prevTokEnd := savedPrev;
  nesting := savedNesting;
  treeDepth := savedTreeDepth;
  replayPos := savedPos;
  recording := savedRec;
  replay := savedReplay;
  stmtTokens := savedStmtToks;
  genericTypeParams := savedTypeParams;
  pendingUses := savedUses;
  unitName := savedUnit;
  genericTypes := savedGenericTypes;
  hiddenTypeDecls := savedHiddenDecls;
  hiddenTypes := savedHiddenTypes;
  hiddenLambdas := savedLambdas;
  lambdaNames := savedLambdaNames;
  lastKind := savedLastKind;
  parsingClassInit := savedClassInit;
end;

function parseInput(fid: longint; mode: TLangMode; parseUnits: boolean;
                    var isUnit: boolean): PDecl;
begin
  startParser(fid, mode, delphiDefault);
  isUnit := tok.kind = tkKwUnit;
  if isUnit and not parseUnits then
    parseInput := nil
  else if isUnit then
    parseInput := parseUnitHere
  else
    parseInput := parseProgramHere;
end;

{ --- Blocks and declarations --- }

{ ISO 7185 6.2.1 order of declaration parts. }
function sectionRank(k: TTokenKind): longint;
begin
  case k of
    tkKwLabel: sectionRank := 0;
    tkKwConst: sectionRank := 1;
    tkKwType: sectionRank := 2;
    tkKwVar: sectionRank := 3;
  else
    sectionRank := 4; { procedure / function }
  end;
end;

function emptyCompound(loc: TLoc): PNode;
var
  n: PNode;
  none: TPtrList;
begin
  listInit(none);
  n := newNode(nkCompound, loc, loc);
  n^.stmts := none;
  emptyCompound := n;
end;

function parseBlock(inRoutine: boolean): PBlock;
var
  decls: TPtrList;
  body: PNode;
  hiddenMark, i, assertMark: longint;
  nullSafe, nilPointers: boolean;
  blk: PBlock;
  asserts: TPtrList;
  asmLoc: TLoc;
  s: PNode;
  isAsm: boolean;
begin
  listInit(decls);
  hiddenMark := hiddenTypeDecls.count;
  assertMark := pendingAsserts.count;
  parseDeclarations(decls, false);
  listInit(asserts);
  for i := assertMark to pendingAsserts.count - 1 do
    listAdd(asserts, listGet(pendingAsserts, i));
  pendingAsserts.count := assertMark;
  body := nil;
  nullSafe := lx.nullSafe; { (where its statements start) }
  nilPointers := lx.nilPointers;
  isAsm := inRoutine and (tok.kind = tkKwAsm);
  if tok.kind = tkKwBegin then
    body := parseCompoundStmt
  else if isAsm then { the whole body }
  begin
    asmLoc := tok.loc;
    s := parseAsmStmt(true);
    body := newNode(nkCompound, asmLoc, prevTokEnd);
    listInit(body^.stmts);
    listAdd(body^.stmts, s);
  end
  else
  begin
    diagError(tok.loc, 'expected ''begin''');
    skipUntil([tkKwBegin]);
    if tok.kind = tkKwBegin then
      body := parseCompoundStmt;
  end;
  if body = nil then
    body := emptyCompound(tok.loc);
  { the types its statements specialized by the way }
  for i := hiddenMark to hiddenTypeDecls.count - 1 do
    listAdd(decls, listGet(hiddenTypeDecls, i));
  hiddenTypeDecls.count := hiddenMark;
  blk := newBlock(decls, body);
  blk^.asserts := asserts;
  blk^.nullSafe := nullSafe;
  blk^.nilPointers := nilPointers;
  asmBody := isAsm;
  parseBlock := blk;
end;

function parseTypedConstValue: PNode; forward;

function isVisibilityWord: boolean;
begin
  isVisibilityWord := isIdentifierNamed('private') or isIdentifierNamed('protected') or
                      isIdentifierNamed('public') or isIdentifierNamed('published') or
                      isIdentifierNamed('strict');
end;

{ inMembers: a section of a class or advanced record, which ends at a
  visibility word (private, public, ...). }
procedure parseConstPart(var decls: TPtrList; inMembers: boolean);
var
  hf: longint;
  hm: PName;
  name: TIdent;
  ts: PTypeSpec;
  init: PNode;
  v, c: PDecl;
begin
  consumeToken; { 'const' }
  if (tok.kind <> tkIdentifier) or (inMembers and isVisibilityWord) then
  begin
    diagError(tok.loc, 'expected constant name after ''const''');
    exit;
  end;
  while (tok.kind = tkIdentifier) and not (inMembers and isVisibilityWord) and
        not startsGeneric and not startsStaticAssert and not startsWordSection and
        not diagShouldStop do
  begin
    name := makeIdentifier(tok);
    if not inMembers then
      declareName(name);
    consumeToken;
    if (tok.kind = tkColon) and (mode <> lmISO) then
    begin
      { typed constant: const x: T = value; }
      consumeToken;
      ts := parseType;
      init := nil;
      if (ts <> nil) and expect(tkEqual, 'in typed constant') then
        init := parseTypedConstValue;
      if init <> nil then
      begin
        v := newDecl(dkVar, name, name.loc);
        v^.varSpec := ts;
        v^.varKind := vkVariable;
        v^.init := init;
        parseHints(hf, hm);
        addHints(v, hf, hm);
        listAdd(decls, v);
      end
      else
        skipUntil([tkSemi, tkKwBegin]);
      if not expect(tkSemi, 'after typed constant') then
      begin
        skipUntil([tkSemi, tkKwBegin]);
        tryConsume(tkSemi);
      end;
      continue;
    end;
    if (tok.kind = tkColonEqual) or (tok.kind = tkColon) then
    begin
      diagErrorR(tok.loc, 'expected ''='' in constant declaration (typed ' +
                 'constants need --mode=tp)', tokenRange(tok));
      skipUntil([tkSemi, tkKwBegin]);
      tryConsume(tkSemi);
      continue;
    end;
    init := nil;
    if expect(tkEqual, 'after constant name') then
      init := parseExpression;
    parseHints(hf, hm);
    if init <> nil then
    begin
      c := newDecl(dkConst, name, name.loc);
      c^.constInit := init;
      addHints(c, hf, hm);
      listAdd(decls, c);
    end
    else
      skipUntil([tkSemi, tkKwBegin]);
    if not expect(tkSemi, 'after constant declaration') then
    begin
      skipUntil([tkSemi, tkKwBegin]);
      tryConsume(tkSemi);
    end;
  end;
end;

{ resourceStringPart = "resourcestring" ident "=" expr ";"
                       ( ident "=" expr ";" )* . }
procedure parseResourceStrings(var decls: TPtrList);
var
  hf: longint;
  hm: PName;
  name: TIdent;
  init: PNode;
  v: PDecl;
begin
  consumeToken; { 'resourcestring' }
  while (tok.kind = tkIdentifier) and not startsGeneric and not startsStaticAssert and
        not startsWordSection and not diagShouldStop do
  begin
    name := makeIdentifier(tok);
    declareName(name);
    consumeToken;
    init := nil;
    if expect(tkEqual, 'after the name of a resource string') then
      init := parseExpression;
    parseHints(hf, hm);
    if init <> nil then
    begin
      v := newDecl(dkVar, name, name.loc);
      v^.varKind := vkVariable;
      v^.init := init;
      v^.isResourceString := true;
      v^.isReadOnly := true;
      addHints(v, hf, hm);
      listAdd(decls, v);
    end
    else
      skipUntil([tkSemi, tkKwBegin]);
    if not expect(tkSemi, 'after resource string') then
    begin
      skipUntil([tkSemi, tkKwBegin]);
      tryConsume(tkSemi);
    end;
  end;
end;

function parseTypeHelper(start: TLoc; isRecord: boolean): PTypeSpec; forward;

{ The lexer switches in effect here, for tokens recorded from here on. }
function captureSwitches: PGenericTokens;
var
  toks: PGenericTokens;
begin
  toks := PGenericTokens(arenaAlloc(sizeof(TGenericTokens)));
  listInit(toks^.toks);
  toks^.longStrings := lx.longStrings;
  toks^.advancedRecords := lx.advancedRecords;
  toks^.corbaInterfaces := lx.corbaInterfaces;
  toks^.inlineOn := lx.inlineOn;
  toks^.typeHelpers := lx.typeHelpers;
  toks^.delphiMode := lx.delphiMode;
  toks^.raceChecks := lx.raceChecks;
  toks^.nullSafe := lx.nullSafe;
  toks^.nilPointers := lx.nilPointers;
  toks^.scopedEnums := lx.scopedEnums;
  toks^.packRecords := lx.packRecords;
  toks^.resultSwitch := lx.resultSwitch;
  toks^.outSwitch := lx.outSwitch;
  toks^.defaultParamsSwitch := lx.defaultParamsSwitch;
  toks^.nextMethod := nil;
  listInit(toks^.attrs);
  captureSwitches := toks;
end;

{ Tokens toks are replayed from their start, under their switches. }
procedure startReplay(toks: PGenericTokens);
begin
  lx.longStrings := toks^.longStrings;
  lx.advancedRecords := toks^.advancedRecords;
  lx.corbaInterfaces := toks^.corbaInterfaces;
  lx.inlineOn := toks^.inlineOn;
  lx.typeHelpers := toks^.typeHelpers;
  lx.delphiMode := toks^.delphiMode;
  lx.raceChecks := toks^.raceChecks;
  lx.nullSafe := toks^.nullSafe;
  lx.nilPointers := toks^.nilPointers;
  lx.scopedEnums := toks^.scopedEnums;
  lx.packRecords := toks^.packRecords;
  lx.resultSwitch := toks^.resultSwitch;
  lx.outSwitch := toks^.outSwitch;
  lx.defaultParamsSwitch := toks^.defaultParamsSwitch;
  replay := toks;
  replayPos := 0;
  hasPeek := false;
  nextToken(tok);
end;

{ The generic type named name declared so far (the last one), or nil. }
function findGenericType(name: PName): PDecl;
var
  i: longint;
begin
  findGenericType := nil;
  for i := genericTypes.count - 1 downto 0 do
    if PDecl(listGet(genericTypes, i))^.ident.name = name then
      exit(PDecl(listGet(genericTypes, i)));
end;

{ typeDecl = ident [ "<" ident ( "," ident )* ">" ] "=" type hints ";" .
  (the type parameters: of a generic type, generic; genericTypeParams
  receives them). Nil after an error; the ";" is consumed either way. }
function parseTypeDecl(inMembers, generic: boolean): PDecl;
var
  hf: longint;
  hm: PName;
  typeLoc: TLoc;
  name: TIdent;
  ts: PTypeSpec;
  d: PDecl;
  isPartial: boolean;
  paramsOK: boolean;
begin
  d := nil;
  begin
    name := makeIdentifier(tok);
    if not inMembers then
      declareName(name);
    consumeToken;
    paramsOK := true;
    if generic then
    begin
      listInit(genericTypeParams);
      paramsOK := false;
      if expect(tkLess, 'and type parameters after the name of a generic type') then
        paramsOK := parseTypeParamList and (genericTypeParams.count > 0);
      while paramsOK and startsWhere do { generic TBox<T> where T: class = ... }
        parseWhereClause;
    end;
    ts := nil;
    isPartial := false;
    if paramsOK then
      paramsOK := expect(tkEqual, 'after type name');
    if paramsOK then
    begin
      { T = type X (Free Pascal): a distinct type, here an alias of X; or
        T = type helper for X (objfpc) }
      if tok.kind = tkKwType then
      begin
        typeLoc := consumeToken;
        if isIdentifierNamed('helper') and (peekKind in [tkKwFor, tkLParen]) then
          ts := parseTypeHelper(typeLoc, false)
        else
        begin
          if mode = lmISO then
            diagError(typeLoc, '''type'' before a type (a distinct type) is a ' +
                               'Free Pascal extension; use --mode=tp');
          ts := parseType;
        end;
      end
      else if isIdentifierNamed('partial') and
              (peekKind in [tkKwRecord, tkKwClass, tkKwPacked]) then
      begin
        { T = partial record|class ... end: merged with the other partial
          declarations of T (see mergePartial) }
        typeLoc := consumeToken;
        if mode = lmISO then
          diagError(typeLoc, '''partial'' is a p3 extension; use --mode=tp');
        if generic then
          diagError(typeLoc, 'a generic type cannot be partial');
        isPartial := true;
        ts := parseType;
        if (ts <> nil) and (ts^.kind <> tsRecord) and
           ((ts^.kind <> tsClass) or ts^.isForwardClass) then
        begin
          diagError(typeLoc, 'only a record or a class declaration can be ' +
                    'partial');
          isPartial := false;
        end;
      end
      else
        ts := parseType;
    end;
    parseHints(hf, hm);
    if ts <> nil then
    begin
      d := newDecl(dkType, name, name.loc);
      d^.typeSpec := ts;
      d^.tgGeneric := false;
      d^.isPartial := isPartial;
      addHints(d, hf, hm);
    end
    else
      skipUntil([tkSemi, tkKwBegin]);
    if not expect(tkSemi, 'after type declaration') then
    begin
      skipUntil([tkSemi, tkKwBegin]);
      tryConsume(tkSemi);
    end;
  end;
  parseTypeDecl := d;
end;

{ A partial declaration after another of the same name in decls is merged
  into it: its fields, members, variant part and attributes are appended,
  and it is dropped. True if it was merged (or was an error); false if it
  is the first, which stays. Only the first one may name the parent class
  and the interfaces. (Source generators write the later halves.) }
function mergePartial(later: PDecl; var decls: TPtrList): boolean;
var
  first, t: PDecl;
  i: longint;
  fs, ls: PTypeSpec;
  ff, lf: PFieldList;

  function mismatch(const what: string): boolean;
  begin
    diagErrorR(later^.loc, 'the partial declarations of ''' +
               nameStr(later^.ident.spelling) + ''' ' + what,
               identRange(later^.ident));
    diagNote(first^.loc, 'first declared here');
    mismatch := true;
  end;

begin
  first := nil;
  for i := 0 to decls.count - 1 do
  begin
    t := PDecl(listGet(decls, i));
    if (t^.kind = dkType) and (t^.ident.name = later^.ident.name) then
      first := t;
  end;
  if first = nil then
    exit(false);
  mergePartial := true;
  if not first^.isPartial then
  begin
    diagErrorR(later^.loc, 'type ''' + nameStr(later^.ident.spelling) +
               ''' is already declared and is not partial',
               identRange(later^.ident));
    diagNote(first^.loc, 'declared here');
    exit;
  end;
  fs := first^.typeSpec;
  ls := later^.typeSpec;
  if fs^.kind = tsRecord then
  begin
    if ls^.kind <> tsRecord then
    begin
      mismatch('must be all records or all classes');
      exit;
    end;
    if fs^.recPacked <> ls^.recPacked then
    begin
      mismatch('must all be packed or none');
      exit;
    end;
    ff := fs^.fields;
    lf := ls^.fields;
    if (lf^.variant <> nil) and (ff^.variant <> nil) then
    begin
      mismatch('have two variant parts');
      exit;
    end;
    if (ff^.variant <> nil) and (lf^.fixed.count > 0) then
    begin
      mismatch('add fields after the variant part');
      exit;
    end;
    for i := 0 to lf^.fixed.count - 1 do
      listAdd(ff^.fixed, listGet(lf^.fixed, i));
    if lf^.variant <> nil then
      ff^.variant := lf^.variant;
    for i := 0 to ls^.recMembers.count - 1 do
      listAdd(fs^.recMembers, listGet(ls^.recMembers, i));
  end
  else if fs^.kind = tsClass then
  begin
    if ls^.kind <> tsClass then
    begin
      mismatch('must be all records or all classes');
      exit;
    end;
    if identValid(ls^.parentName) or (ls^.interfaceNames.count > 0) or
       (ls^.classParentSpec <> nil) then
    begin
      mismatch('can name the parent class and the interfaces only in the ' +
               'first one');
      exit;
    end;
    for i := 0 to ls^.memberList.count - 1 do
      listAdd(fs^.memberList, listGet(ls^.memberList, i));
  end;
  for i := 0 to later^.attrs.count - 1 do
    listAdd(first^.attrs, listGet(later^.attrs, i));
end;

procedure parseTypePart(var decls: TPtrList; inMembers: boolean);
var
  d: PDecl;
  toks: PGenericTokens;
  rec, pending, one: TPtrList;
  savedRec: PPtrList;
begin
  consumeToken; { 'type' }
  if (tok.kind <> tkLSquare) and
     ((tok.kind <> tkIdentifier) or (inMembers and isVisibilityWord)) then
  begin
    diagError(tok.loc, 'expected type name after ''type''');
    exit;
  end;
  listInit(pending);
  while ((tok.kind = tkIdentifier) or (tok.kind = tkLSquare)) and
        not (inMembers and isVisibilityWord) and
        not startsGeneric and not startsStaticAssert and not startsWordSection and
        not diagShouldStop do
  begin
    if tok.kind = tkLSquare then { [Attr] before a type declaration }
    begin
      if not parseAttributes(pending) then
      begin
        skipUntil([tkSemi, tkKwBegin]);
        exit;
      end;
      if tok.kind <> tkIdentifier then
      begin
        if not inMembers then
        begin
          { [Attr] function F after a type section: the routine's
            (parseDeclarations reports it if nothing follows) }
          carriedAttrs := pending;
          exit;
        end;
        diagError(tok.loc, 'expected type name after the attributes');
        exit;
      end;
      continue;
    end;
    { generic TList<T> = ...: a template, kept as its tokens }
    if (mode = lmObjFPC) and not inMembers and isIdentifierNamed('generic') and
       (peekKind = tkIdentifier) then
    begin
      consumeToken;
      toks := captureSwitches;
      listInit(rec);
      savedRec := recording;
      recording := @rec;
      listInit(genericConstraints);
      d := parseTypeDecl(inMembers, true);
      recording := savedRec;
      if d <> nil then
      begin
        toks^.toks := rec;
        d^.tgGeneric := true;
        d^.tgParams := genericTypeParams;
        d^.tgConstraints := genericConstraints;
        d^.tgTokens := toks;
        d^.tgScope := nil;
        listAdd(genericTypes, d);
        listInit(one);
        listAdd(one, d);
        attachAttributes(pending, one, 0);
        listAdd(decls, d);
      end;
      listClear(pending);
      continue;
    end;
    d := parseTypeDecl(inMembers, false);
    if d <> nil then
    begin
      listInit(one);
      listAdd(one, d);
      attachAttributes(pending, one, 0);
      if not d^.isPartial or not mergePartial(d, decls) then
        listAdd(decls, d);
    end;
    listClear(pending);
  end;
  if (pending.count > 0) and not inMembers and startsGeneric then
  begin
    { [Attr] generic function F<T> after a type section: the routine's }
    carriedAttrs := pending;
    exit;
  end;
  if pending.count > 0 then
    diagError(tok.loc, 'attributes without a declaration after them');
end;

function newVar(const id: TIdent; ts: PTypeSpec; vk: TVarKind): PDecl;
var
  v: PDecl;
begin
  v := newDecl(dkVar, id, id.loc);
  v^.varSpec := ts;
  v^.varKind := vk;
  newVar := v;
end;

procedure parseVarPart(var decls: TPtrList);
var
  count: longint;
  isCVar: boolean;
  dirLoc: TLoc;
  libExpr, nameExpr: PNode;
  listed, owned, autoFree, threadVar_: boolean;
  race: longint;
  hf: longint;
  hm: PName;
  names: TPtrList;
  ts: PTypeSpec;
  i: longint;
  init, absTarget: PNode;
  eqLoc, absLoc: TLoc;
  v: PDecl;
begin
  threadVar_ := tok.kind = tkIdentifier; { 'threadvar', }
  consumeToken; { or 'var' }
  if tok.kind <> tkIdentifier then
  begin
    diagError(tok.loc, 'expected variable name after ''var''');
    exit;
  end;
  while (tok.kind = tkIdentifier) and not startsGeneric and not startsStaticAssert and
        not startsWordSection and not diagShouldStop do
  begin
    listInit(names);
    ts := nil;
    race := rqNone;
    listed := parseIdentList(names, 'variable name');
    for i := 0 to names.count - 1 do
      declareName(PIdent(listGet(names, i))^);
    if listed and expect(tkColon, 'after variable name') then
    begin
      race := parseRaceQualifier;
      ts := parseType;
    end;
    { objfpc: a variable that owns its object,  x: TFoo owned;  (owned is
      not a reserved word) }
    owned := false;
    autoFree := false;
    if (ts <> nil) and (mode = lmObjFPC) and isIdentifierNamed('owned') then
    begin
      consumeToken;
      owned := true;
    end
    else if (ts <> nil) and (mode = lmObjFPC) and isIdentifierNamed('autofree') then
    begin
      consumeToken;
      autoFree := true;
    end;
    { Turbo/FPC: an overlay  x: T absolute y;  (one name only); absolute
      is not a reserved word }
    absTarget := nil;
    if (ts <> nil) and (tok.kind = tkIdentifier) and (nameStr(tok.name) = 'absolute') then
    begin
      absLoc := consumeToken;
      if mode = lmISO then
        diagError(absLoc, '''absolute'' is a Turbo/Free Pascal extension; ' +
                  'use --mode=tp')
      else if names.count > 1 then
        diagErrorR(absLoc, '''absolute'' can only be used with one variable',
                   makeRange(PIdent(listGet(names, 0))^.loc,
                             identRange(PIdent(listGet(names, names.count - 1))^).e));
      absTarget := parseExpression;
      if absTarget = nil then
        ts := nil;
    end;
    { objfpc: an initialized variable  x: T = value;  (one name only) }
    init := nil;
    if (ts <> nil) and (tok.kind = tkEqual) then
    begin
      eqLoc := consumeToken;
      if mode <> lmObjFPC then
        diagError(eqLoc, 'initialized variables are a Free Pascal extension; ' +
                  'use --mode=objfpc')
      else if names.count > 1 then
        diagErrorR(eqLoc, 'only one variable can be initialized',
                   makeRange(PIdent(listGet(names, 0))^.loc,
                             identRange(PIdent(listGet(names, names.count - 1))^).e));
      init := parseTypedConstValue;
      if init = nil then
        ts := nil
      else if (mode <> lmObjFPC) or (names.count > 1) then
        init := nil; { (reported) }
    end;
    parseHints(hf, hm);
    if ts = nil then
      skipUntil([tkSemi, tkKwBegin])
    else
      for i := 0 to names.count - 1 do
      begin
        v := newVar(PIdent(listGet(names, i))^, ts, vkVariable);
        v^.isThreadVar := threadVar_;
        if init <> nil then
        begin
          v^.init := init;
          v^.isInitVar := true;
        end;
        v^.absTarget := absTarget;
        v^.isOwned := owned or autoFree;
        v^.isAutoFree := autoFree;
        v^.race := race;
        addHints(v, hf, hm);
        listAdd(decls, v);
      end;
    if not expect(tkSemi, 'after variable declaration') then
    begin
      skipUntil([tkSemi, tkKwBegin]);
      tryConsume(tkSemi);
      continue;
    end;

    { Turbo/FPC: a C variable  x: T; [cvar;] external ['lib'] [name 'sym'];
      (neither word is reserved: external: T declares a variable) }
    count := 0;
    if ts <> nil then
      count := names.count;
    while (mode <> lmISO) and
          (isIdentifierNamed('cvar') or isIdentifierNamed('external')) and
          not (peekKind in [tkColon, tkComma]) do
    begin
      isCVar := isIdentifierNamed('cvar');
      dirLoc := consumeToken;
      libExpr := nil;
      nameExpr := nil;
      if not isCVar then
      begin
        addSafetyMark(smkExternal, dirLoc);
        if (tok.kind <> tkSemi) and not isIdentifierNamed('name') then
          libExpr := parseExpression;
        if isIdentifierNamed('name') then
        begin
          consumeToken;
          if tok.kind = tkSemi then
            diagError(tok.loc, 'expected the external symbol name')
          else
            nameExpr := parseExpression;
        end;
        if (nameExpr <> nil) and (count > 1) then
          diagErrorR(dirLoc, '''name'' can only be given for one variable',
                     makeRange(PIdent(listGet(names, 0))^.loc,
                               identRange(PIdent(listGet(names, names.count - 1))^).e));
      end;
      if isCVar then
        expect(tkSemi, 'after ''cvar''')
      else
        expect(tkSemi, 'after ''external''');
      for i := decls.count - count to decls.count - 1 do
      begin
        v := PDecl(listGet(decls, i));
        if isCVar then
          v^.varCVar := true
        else
        begin
          v^.varExternal := true;
          v^.varLibExpr := libExpr;
          v^.varNameExpr := nameExpr;
        end;
      end;
    end;
  end;
end;

function newRoutine(loc: TLoc; const name: TIdent; isFunction: boolean;
                    const params: TPtrList; hasParamList: boolean;
                    resultSpec: PTypeSpec; body: PBlock;
                    isForward: boolean): PDecl;
var
  r: PDecl;
begin
  r := newDecl(dkRoutine, name, loc);
  r^.isFunction := isFunction;
  r^.params := params;
  r^.hasParamList := hasParamList;
  r^.resultSpec := resultSpec;
  r^.body := body;
  r^.isForward := isForward;
  r^.isExternal := false;
  r^.externalName := nil;
  r^.level := 1;
  r^.methodKind := mtNone;
  r^.methodClassName := noIdent;
  r^.vmtIndex := -1;
  newRoutine := r;
end;

function methodKindOf(k: TTokenKind): TMethodKind;
begin
  case k of
    tkKwConstructor: methodKindOf := mtConstructor;
    tkKwDestructor: methodKindOf := mtDestructor;
  else
    methodKindOf := mtNone;
  end;
end;

function routineKindWord(k: TTokenKind): string;
begin
  case k of
    tkKwFunction: routineKindWord := 'function';
    tkKwConstructor: routineKindWord := 'constructor';
    tkKwDestructor: routineKindWord := 'destructor';
  else
    routineKindWord := 'procedure';
  end;
end;

function parseTypeIdentifier(const context: string): PTypeSpec; forward;
function parseAsyncType: PTypeSpec; forward;

{ iterator type (objfpc; `iterator` is not reserved): where a type follows
  it. }
function startsIteratorType: boolean;
begin
  startsIteratorType := isAsyncWord('iterator') and
                        (peekKind in [tkIdentifier, tkKwString, tkLParen]);
end;

{ routineDecl = ("procedure" name [params] | "function" name [params]
                [":" typeIdent]) ";" ( "forward" | block ) ";" .
  name = ident [ "." ident ]   (objfpc: a method implementation, TClass.M;
  constructors and destructors are always methods) }
{ The inline directive (after the keyword at loc): whether the routine is to
  be inlined. It needs $inline on, the default in objfpc mode (as in Free
  Pascal); with $inline off there it is accepted and ignored. }
function parseInlineDirective(loc: TLoc): boolean;
begin
  expect(tkSemi, 'after ''inline''');
  if lx.inlineOn then
    exit(true);
  if mode <> lmObjFPC then
    diagError(loc, 'the ''inline'' directive needs {$inline on}');
  parseInlineDirective := false;
end;

{ class, record, constructor or a type, with commas between: into c; false
  after an error. }
function parseConstraints(c: PConstraint): boolean;
var
  t: PTypeSpec;
begin
  parseConstraints := false;
  c^.isClass := false;
  c^.isRecord := false;
  c^.isConstructor := false;
  listInit(c^.bases);
  repeat
    if tok.kind = tkKwClass then
    begin
      c^.isClass := true;
      consumeToken;
    end
    else if tok.kind = tkKwRecord then
    begin
      c^.isRecord := true;
      consumeToken;
    end
    else if tok.kind = tkKwConstructor then
    begin
      c^.isConstructor := true;
      consumeToken;
    end
    else
    begin
      t := parseTypeIdentifier('constraint');
      if t = nil then
        exit;
      listAdd(c^.bases, t);
    end;
  until not tryConsume(tkComma);
  parseConstraints := true;
end;

{ A copy of genericConstraints, in all: the generic declaration keeps the list
  it was given, which a later parse of its tokens must not change. }
procedure copyConstraints(var all: TPtrList);
var
  i: longint;
begin
  listInit(all);
  for i := 0 to genericConstraints.count - 1 do
    listAdd(all, listGet(genericConstraints, i));
end;

{ The type parameters of a generic and the '>' after them, the '<' being
  consumed: `T, U` or, with constraints, `T, U: class; V: record`, where a
  constraint is for its parameter and those before it that a ',' joins (into
  genericTypeParams and genericConstraints). False if there is no '>'. }
function parseTypeParamList: boolean;
var
  typeParams, all: TPtrList;
  typeParam: TIdent;
  c, one: PConstraint;
  group, k: longint; { group: the first parameter of the group being read }
begin
  listInit(typeParams);
  copyConstraints(all);
  group := 0;
  while true do
  begin
    if not expectIdentifier(typeParam, 'type parameter name') then
      break;
    listAdd(typeParams, newIdent(typeParam));
    if tryConsume(tkColon) then
    begin
      c := PConstraint(arenaAlloc(sizeof(TConstraint)));
      if parseConstraints(c) then
        for k := group to typeParams.count - 1 do
        begin
          one := PConstraint(arenaAlloc(sizeof(TConstraint)));
          one^ := c^;
          one^.param := PIdent(listGet(typeParams, k))^;
          one^.loc := one^.param.loc;
          listAdd(all, one);
        end
      else
        skipUntil([tkGreater, tkGreaterEqual, tkSemi]);
    end
    else if tryConsume(tkComma) then
      continue;
    if not tryConsume(tkSemi) then
      break;
    group := typeParams.count;
  end;
  genericTypeParams := typeParams;
  genericConstraints := all;
  parseTypeParamList := expectTypeListEnd('after the type parameters');
end;

{ `where` starts a constraint clause here (objfpc). }
function startsWhere: boolean;
begin
  startsWhere := (mode = lmObjFPC) and isIdentifierNamed('where') and
                 (peekKind = tkIdentifier);
end;

{ where = "where" ident ":" constraint, constraint... ; a constraint is
  "class", "record", "constructor" or a type. (Adds to genericConstraints.) }
procedure parseWhereClause;
var
  c: PConstraint;
  all: TPtrList;
begin
  consumeToken; { 'where' }
  c := PConstraint(arenaAlloc(sizeof(TConstraint)));
  if not expectIdentifier(c^.param, 'type parameter name after ''where''') then
    exit;
  c^.loc := c^.param.loc;
  if not expect(tkColon, 'after the type parameter in ''where''') then
    exit;
  if not parseConstraints(c) then
    exit;
  copyConstraints(all);
  listAdd(all, c);
  genericConstraints := all;
end;

{ views A, B; after a heading: the parameters a returned span may view }
function atViewsClause: boolean;
begin
  atViewsClause := isIdentifierNamed('views') and (peekKind = tkIdentifier);
end;

function parseViewsClause(var names: TPtrList): boolean;
var
  id: TIdent;
begin
  parseViewsClause := false;
  consumeToken; { views }
  repeat
    if not expectIdentifier(id, 'a parameter name after ''views''') then
      exit;
    listAdd(names, newIdent(id));
  until not tryConsume(tkComma);
  parseViewsClause := expect(tkSemi, 'after the ''views'' clause');
end;

{ invalidates A, B; (or Self): the objects the routine may reset or free,
  and with them the pointers into them }
function atInvalidatesClause: boolean;
begin
  atInvalidatesClause := isIdentifierNamed('invalidates') and (peekKind = tkIdentifier);
end;

function parseInvalidatesClause(var names: TPtrList): boolean;
var
  id: TIdent;
begin
  parseInvalidatesClause := false;
  consumeToken; { invalidates }
  repeat
    if not expectIdentifier(id, 'a parameter name after ''invalidates''') then
      exit;
    listAdd(names, newIdent(id));
  until not tryConsume(tkComma);
  parseInvalidatesClause := expect(tkSemi, 'after the ''invalidates'' clause');
end;

{ At requires E, ensures E, modifies A or decreases E (Turbo/FPC modes; not
  reserved words). }
function atContract: boolean;
begin
  atContract := (mode <> lmISO) and
                (isIdentifierNamed('requires') or isIdentifierNamed('ensures') or
                 isIdentifierNamed('modifies') or isIdentifierNamed('decreases')) and
                not (peekKind in [tkColon, tkComma, tkEqual]);
end;

function parseContract(var contracts: TPtrList): boolean;
var
  c: PContract;
  word: string;
  wordLoc: TLoc;
begin
  parseContract := false;
  if isIdentifierNamed('modifies') then
  begin
    wordLoc := consumeToken;
    repeat
      new(c);
      c^.isEnsures := false;
      c^.isModifies := true;
      c^.isDecreases := false;
      c^.loc := wordLoc;
      c^.cond := parseExpression;
      if c^.cond = nil then
        exit;
      listAdd(contracts, c);
    until not tryConsume(tkComma);
    parseContract := expect(tkSemi, 'after the ''modifies'' clause');
    exit;
  end;
  new(c);
  c^.isModifies := false;
  c^.isDecreases := isIdentifierNamed('decreases');
  c^.isEnsures := isIdentifierNamed('ensures');
  c^.loc := consumeToken;
  inEnsures := c^.isEnsures;
  c^.cond := parseExpression;
  inEnsures := false;
  if c^.cond = nil then
    exit;
  listAdd(contracts, c);
  word := 'requires';
  if c^.isEnsures then
    word := 'ensures'
  else if c^.isDecreases then
    word := 'decreases';
  parseContract := expect(tkSemi, 'after the ''' + word + ''' clause');
end;

procedure contractError(c: PContract);
begin
  if c^.isModifies then
    diagError(c^.loc, '''modifies'' is only allowed where the routine has its body')
  else if c^.isDecreases then
    diagError(c^.loc, '''decreases'' is only allowed where the routine has its body')
  else if c^.isEnsures then
    diagError(c^.loc, '''ensures'' is only allowed where the routine has its body')
  else
    diagError(c^.loc, '''requires'' is only allowed where the routine has its body');
end;

function parseRoutineDeclBody(headingOnly: boolean): PDecl;
var
  contracts: TPtrList;
  asmDirs: TAsmDirectives;
  a: PAsmBlock;
  views, invalidates: TPtrList;
  hasViews, hasInvalidates: boolean;
  hf: longint;
  hm: PName;
  cc: longint;
  ccw: string;
  isFunction, hasParamList, isExternal, overloadDir, inlineDir, asyncProc: boolean;
  compiletimeDir: boolean;
  compiletimeLoc: TLoc;
  isVarArgs, resultName: boolean;
  inlineLoc, forwardLoc, varArgsLoc, staticLoc: TLoc;
  libraryName: PName;
  libraryExpr, nameExpr: PNode;
  kind, declared: string;
  loc: TLoc;
  name, clsName: TIdent;
  i: longint;
  params, outerNames: TPtrList;
  resultSpec: PTypeSpec;
  externalName: PName;
  r: PDecl;
  body: PBlock;
  mk: TMethodKind;
begin
  parseRoutineDeclBody := nil;
  listInit(contracts);
  asmDirs.assembler_ := noLoc;
  asmDirs.noFrame := noLoc;
  asmDirs.abi := aaPlatform;
  isFunction := tok.kind = tkKwFunction;
  resultName := lx.resultSwitch; { $modeswitch result here }
  mk := methodKindOf(tok.kind);
  kind := routineKindWord(tok.kind);
  loc := consumeToken;

  name := noIdent;
  clsName := noIdent;
  listInit(outerNames);
  if not expectIdentifier(name, kind + ' name') then
  begin
    skipUntil([tkSemi, tkKwBegin]);
    tryConsume(tkSemi);
  end
  else if (mode = lmObjFPC) and (tok.kind = tkPeriod) then
  begin
    { TFoo.Bar, or TOuter.TInner.Bar (a nested class or record) }
    while tok.kind = tkPeriod do
    begin
      consumeToken;
      if identValid(clsName) then
        listAdd(outerNames, newIdent(clsName));
      clsName := name;
      if not expectIdentifier(name, 'method name after ''.''') then
      begin
        name := noIdent;
        skipUntil([tkSemi, tkKwBegin]);
        tryConsume(tkSemi);
        break;
      end;
    end;
  end;
  if identValid(name) and not identValid(clsName) then
    declareName(name); { (declared(NAME); a method's is its class's) }
  if parsingGeneric and identValid(name) and tryConsume(tkLess) then { <T, U> }
    parseTypeParamList;
  if identValid(name) and (mk <> mtNone) and not identValid(clsName) then
  begin
    { (a copy: later messages name the plain kind) }
    if parsingClassInit then
      declared := 'class ' + kind
    else
      declared := kind;
    diagErrorR(name.loc, 'a ' + declared + ' must be declared in a class; ' +
               'implement it as ''' + declared + ' TClass.' + nameStr(name.spelling) +
               '''', identRange(name));
  end;
  if identValid(clsName) and (mk = mtNone) then
    mk := mtMethod;

  listInit(params);
  hasParamList := tok.kind = tkLParen;
  if hasParamList and not parseFormalParams(params) then
    skipUntil([tkColon, tkSemi, tkKwBegin]);

  resultSpec := nil;
  if tryConsume(tkColon) then
  begin
    { procedure P: async (objfpc): an async procedure (a task, no value) }
    asyncProc := false;
    if not isFunction and isAsyncWord('async') then
      asyncProc := not (peekKind in [tkIdentifier, tkKwString]);
    if not isFunction and not asyncProc then
      diagError(prevTokEnd, 'a ' + kind + ' cannot have a result type');
    resultSpec := parseTypeIdentifier('function result type');
    if asyncProc then
      isFunction := true; { (Sema: its body is a procedure's) }
  end;

  if not expect(tkSemi, 'after ' + kind + ' heading') then
    skipUntil([tkSemi, tkKwBegin, tkKwVar, tkKwConst, tkKwType]);
  tryConsume(tkSemi);

  { Turbo/FPC directives:  cdecl;  stdcall;  varargs;
    external [library] [name symbol];  (library, symbol: string constants)
    objfpc: overload; }
  cc := ccDefault;
  isVarArgs := false;
  varArgsLoc := noLoc;
  compiletimeDir := false;
  compiletimeLoc := noLoc;
  libraryName := nil;
  libraryExpr := nil;
  nameExpr := nil;
  isExternal := false;
  overloadDir := false;
  inlineDir := false;
  inlineLoc := noLoc;
  staticLoc := noLoc;
  externalName := nil;
  hf := 0;
  hm := nil;
  listInit(views);
  hasViews := false;
  listInit(invalidates);
  hasInvalidates := false;
  while mode <> lmISO do
  begin
    if parseSeparatedHint(hf, hm) then
      continue;
    if atViewsClause then
    begin
      hasViews := true;
      parseViewsClause(views);
      continue;
    end;
    if atInvalidatesClause then
    begin
      hasInvalidates := true;
      parseInvalidatesClause(invalidates);
      continue;
    end;
    if tok.kind = tkKwInline then
    begin
      inlineLoc := consumeToken;
      inlineDir := parseInlineDirective(inlineLoc);
      continue;
    end;
    if callConvOfTok(tok) <> ccDefault then
    begin
      ccw := callConvName(callConvOfTok(tok));
      takeCallConv(cc);
      expect(tkSemi, 'after ''' + ccw + '''');
      continue;
    end;
    if parseAsmDirective(asmDirs, cc) then
      continue;
    if atContract then
    begin
      if not parseContract(contracts) then
      begin
        skipUntil([tkSemi, tkKwBegin, tkKwVar, tkKwConst, tkKwType]);
        tryConsume(tkSemi);
      end;
      continue;
    end;
    if isIdentifierNamed('rtlproc') then { Free Pascal's RTL marker: no effect }
    begin
      consumeToken;
      expect(tkSemi, 'after ''rtlproc''');
      continue;
    end;
    if parsingGeneric and startsWhere then { generic F<T>(...); where T: IFoo; }
    begin
      parseWhereClause;
      expect(tkSemi, 'after the ''where'' clause');
      continue;
    end;
    { static: a class method's implementation repeating its declaration's
      (Free Pascal; Sema checks it), or no effect on a plain routine }
    if isIdentifierNamed('static') and (peekKind = tkSemi) then
    begin
      staticLoc := consumeToken;
      expect(tkSemi, 'after ''static''');
      continue;
    end;
    { compiletime: a function the compiler runs for const X = F(args) }
    if isIdentifierNamed('compiletime') and (peekKind = tkSemi) then
    begin
      compiletimeLoc := consumeToken;
      compiletimeDir := true;
      expect(tkSemi, 'after ''compiletime''');
      continue;
    end;
    if isIdentifierNamed('varargs') then
    begin
      varArgsLoc := consumeToken;
      isVarArgs := true;
      expect(tkSemi, 'after ''varargs''');
      continue;
    end;
    if (mode = lmObjFPC) and isIdentifierNamed('overload') then
    begin
      consumeToken;
      overloadDir := true;
      expect(tkSemi, 'after ''overload''');
      continue;
    end;
    if not isIdentifierNamed('external') then
      break;
    addSafetyMark(smkExternal, tok.loc);
    consumeToken;
    isExternal := true;
    { the library (linked with the program) and the symbol: string
      constants (literals here; Sema evaluates the others) }
    if (tok.kind <> tkSemi) and not isIdentifierNamed('name') then
    begin
      libraryExpr := parseExpression;
      if (libraryExpr <> nil) and (libraryExpr^.kind = nkStringLit) then
        libraryName := libraryExpr^.strValue;
    end;
    if isIdentifierNamed('name') then
    begin
      consumeToken;
      if tok.kind = tkSemi then
        diagError(tok.loc, 'expected the external symbol name')
      else
      begin
        nameExpr := parseExpression;
        if (nameExpr <> nil) and (nameExpr^.kind = nkStringLit) then
          externalName := nameExpr^.strValue;
      end;
    end;
    expect(tkSemi, 'after ''external''');
  end;
  if isVarArgs and not isExternal then
    diagError(varArgsLoc, '''varargs'' is only allowed on external routines');
  { a contract is checked in the body: on a heading alone, it would be lost }
  if isExternal or headingOnly or isIdentifierNamed('forward') then
  begin
    for i := 0 to contracts.count - 1 do
      contractError(PContract(listGet(contracts, i)));
    listInit(contracts);
    noAsmDirectives(asmDirs, 'is only allowed where the routine has its body');
  end;
  if isExternal and (asmDirs.abi <> aaPlatform) then
    diagErrorR(name.loc, 'an external routine cannot have another platform''s ' +
                         'calling convention', identRange(name));
  if compiletimeDir and not isFunction then
    diagError(compiletimeLoc, 'only a function can be ''compiletime''');
  if compiletimeDir and identValid(clsName) then
    diagError(compiletimeLoc, 'a method cannot be ''compiletime''');
  if isExternal then
  begin
    if compiletimeLoc <> noLoc then
      diagError(compiletimeLoc,
                '''compiletime'' cannot be used with ''external''');
    if inlineLoc <> noLoc then
      diagError(inlineLoc, '''inline'' cannot be used with ''external''');
    if not identValid(name) then
      exit;
    r := newRoutine(loc, name, isFunction, params, hasParamList, resultSpec,
                    nil, false);
    r^.isExternal := true;
    r^.externalName := externalName;
    r^.libraryName := libraryName;
    r^.libraryExpr := libraryExpr;
    r^.nameExpr := nameExpr;
    r^.isVarArgs := isVarArgs;
    r^.hasOverloadDirective := overloadDir;
    r^.callConv := cc;
    r^.hasViews := hasViews;
    r^.viewsNames := views;
    r^.hasInvalidates := hasInvalidates;
    r^.invalidatesNames := invalidates;
    addHints(r, hf, hm);
    exit(r);
  end;

  if headingOnly and identValid(clsName) then
  begin
    diagErrorR(clsName.loc,
               'methods are implemented in the implementation part of a unit',
               makeRange(clsName.loc, identRange(name).e));
    exit;
  end;
  if headingOnly then { interface part of a unit: the body comes later }
  begin
    if identValid(name) then
    begin
      r := newRoutine(loc, name, isFunction, params, hasParamList, resultSpec,
                      nil, true);
      r^.hasOverloadDirective := overloadDir;
      r^.isInline := inlineDir;
      r^.isCompiletime := compiletimeDir;
      r^.callConv := cc;
      r^.asmABI := asmDirs.abi;
      r^.staticDirLoc := staticLoc;
      r^.resultName := resultName;
      r^.hasViews := hasViews;
      r^.viewsNames := views;
      r^.hasInvalidates := hasInvalidates;
      r^.invalidatesNames := invalidates;
      addHints(r, hf, hm);
      parseRoutineDeclBody := r;
    end;
    exit;
  end;

  if isIdentifierNamed('forward') then
  begin
    forwardLoc := consumeToken;
    if inlineLoc <> noLoc then
      diagError(forwardLoc, '''forward'' cannot be used with ''inline''');
    expect(tkSemi, 'after ''forward''');
    if identValid(name) then
    begin
      r := newRoutine(loc, name, isFunction, params, hasParamList, resultSpec,
                      nil, true);
      r^.hasOverloadDirective := overloadDir;
      r^.isInline := inlineDir;
      r^.isCompiletime := compiletimeDir;
      r^.callConv := cc;
      r^.asmABI := asmDirs.abi;
      r^.staticDirLoc := staticLoc;
      r^.resultName := resultName;
      r^.hasViews := hasViews;
      r^.viewsNames := views;
      r^.hasInvalidates := hasInvalidates;
      r^.invalidatesNames := invalidates;
      addHints(r, hf, hm);
      parseRoutineDeclBody := r;
    end;
    exit;
  end;

  { declared(NAME): its parameters and declarations in a scope of its own }
  lexPushNames(lx);
  for i := 0 to params.count - 1 do
    declareName(PDecl(listGet(params, i))^.ident);
  body := parseBlock(true);
  lexPopNames(lx);
  a := blockAsm(body);
  if a <> nil then
  begin
    a^.noFrame := asmDirs.noFrame <> noLoc;
    if asmDirs.abi <> aaPlatform then
      a^.abi := asmDirs.abi;
  end
  else if not asmBody then { (or it has an error, which is reported) }
    noAsmDirectives(asmDirs, 'needs an asm block as the routine''s body');
  if not expect(tkSemi, 'after ' + kind + ' body') then
  begin
    skipUntil([tkSemi, tkKwBegin, tkKwProcedure, tkKwFunction]);
    tryConsume(tkSemi);
  end;
  if identValid(name) then
  begin
    r := newRoutine(loc, name, isFunction, params, hasParamList, resultSpec,
                    body, false);
    r^.methodKind := mk;
    r^.methodClassName := clsName;
    r^.outerClassNames := outerNames;
    r^.contracts := contracts;
    r^.hasOverloadDirective := overloadDir;
    r^.isInline := inlineDir;
    r^.isCompiletime := compiletimeDir;
    r^.callConv := cc;
    r^.asmABI := asmDirs.abi;
    r^.staticDirLoc := staticLoc;
    r^.resultName := resultName;
    r^.hasViews := hasViews;
    r^.viewsNames := views;
    r^.hasInvalidates := hasInvalidates;
    r^.invalidatesNames := invalidates;
    addHints(r, hf, hm);
    parseRoutineDeclBody := r;
  end;
end;

function parseRoutineDecl(headingOnly: boolean): PDecl;
var
  skipped: TLoc;
begin
  if not diagEnterTreeLevel(treeDepth, tok.loc) then
  begin
    skipped := consumeToken;
    exit(nil);
  end;
  parseRoutineDecl := parseRoutineDeclBody(headingOnly);
  treeDepth := treeDepth - 1;
end;

// methodHeading = ("procedure" | "function" | "constructor" | "destructor")
//                 ident [params] [":" typeIdent] ";" { directive ";" } .
// directive     = "virtual" | "override" | "abstract" | "overload"
//               | "reintroduce" .
{ inRecord: in an advanced record (static allowed); recordClassMethod: a
  record's class method, which must be static }
function parseMethodHeadingR(inRecord, recordClassMethod: boolean): PDecl;
var
  lost: TPtrList;
  views, invalidates: TPtrList;
  hasViews, hasInvalidates: boolean;
  hf: longint;
  hm: PName;
  isFunction, hasParamList, isVirtual, isOverride, isAbstract, overloadDir: boolean;
  isStatic, inlineDir, asyncProc: boolean;
  inlineLoc: TLoc;
  asmDirs: TAsmDirectives;
  mk: TMethodKind;
  kind, wd: string;
  cc: longint;
  loc: TLoc;
  name: TIdent;
  params: TPtrList;
  resultSpec: PTypeSpec;
  r: PDecl;
begin
  parseMethodHeadingR := nil;
  isFunction := tok.kind = tkKwFunction;
  mk := methodKindOf(tok.kind);
  if mk = mtNone then
    mk := mtMethod;
  kind := routineKindWord(tok.kind);
  loc := consumeToken;

  if not expectIdentifier(name, kind + ' name') then
    exit;
  if parsingGeneric and tryConsume(tkLess) then { generic function M<T> }
    parseTypeParamList;
  listInit(params);
  hasParamList := tok.kind = tkLParen;
  if hasParamList and not parseFormalParams(params) then
    exit;
  resultSpec := nil;
  if tryConsume(tkColon) then
  begin
    { procedure P: async (objfpc): an async procedure (a task, no value) }
    asyncProc := false;
    if not isFunction and isAsyncWord('async') then
      asyncProc := not (peekKind in [tkIdentifier, tkKwString]);
    if not isFunction and not asyncProc then
      diagError(prevTokEnd, 'a ' + kind + ' cannot have a result type');
    resultSpec := parseTypeIdentifier('function result type');
    if resultSpec = nil then
      exit;
    if asyncProc then
      isFunction := true; { (Sema: its body is a procedure's) }
  end;
  if not expect(tkSemi, 'after ' + kind + ' heading') then
    exit;

  isVirtual := false;
  isOverride := false;
  isAbstract := false;
  overloadDir := false;
  isStatic := false;
  inlineDir := false;
  inlineLoc := noLoc;
  asmDirs.assembler_ := noLoc;
  asmDirs.noFrame := noLoc;
  asmDirs.abi := aaPlatform;
  cc := ccDefault;
  hf := 0;
  hm := nil;
  listInit(views);
  hasViews := false;
  listInit(invalidates);
  hasInvalidates := false;
  while ((tok.kind = tkIdentifier) and not startsStaticAssert) or
        (tok.kind = tkKwInline) do
  begin
    if parseSeparatedHint(hf, hm) then
      continue;
    if atViewsClause then
    begin
      hasViews := true;
      if not parseViewsClause(views) then
        exit;
      continue;
    end;
    if atInvalidatesClause then
    begin
      hasInvalidates := true;
      if not parseInvalidatesClause(invalidates) then
        exit;
      continue;
    end;
    if tok.kind = tkKwInline then
    begin
      inlineLoc := consumeToken;
      inlineDir := parseInlineDirective(inlineLoc);
      continue;
    end;
    if callConvOfTok(tok) <> ccDefault then
    begin
      wd := callConvName(callConvOfTok(tok));
      takeCallConv(cc);
      if not expect(tkSemi, 'after ''' + wd + '''') then
        exit;
      continue;
    end;
    if parseAsmDirective(asmDirs, cc) then
    begin
      if asmDirs.assembler_ <> noLoc then
        diagError(asmDirs.assembler_,
                  'this directive is only allowed where the routine has its body');
      if asmDirs.noFrame <> noLoc then
        diagError(asmDirs.noFrame,
                  'this directive is only allowed where the routine has its body');
      asmDirs.assembler_ := noLoc;
      asmDirs.noFrame := noLoc;
      continue;
    end;
    if parsingGeneric and startsWhere then { generic M<T>(...); where T: IFoo; }
    begin
      parseWhereClause;
      if not expect(tkSemi, 'after the ''where'' clause') then
        exit;
      continue;
    end;
    wd := nameStr(tok.name);
    if wd = 'static' then { a record's class method, or (objfpc) a class's }
      isStatic := true
    else if wd = 'virtual' then
      isVirtual := true
    else if wd = 'override' then
      isOverride := true
    else if wd = 'abstract' then
      isAbstract := true
    else if wd = 'overload' then
      overloadDir := true
    else if (wd = 'reintroduce') or
            ((wd = 'rtlproc') and not (peekKind in [tkColon, tkComma])) then
      { reintroduce: hides an inherited virtual method without a warning;
        rtlproc: Free Pascal's RTL marker (a field if followed by : or ,) }
    else if (wd = 'compiletime') and (peekKind = tkSemi) then
      diagError(tok.loc, 'a method cannot be ''compiletime''')
    else if atContract then
    begin
      listInit(lost);
      if not parseContract(lost) then
        exit;
      contractError(PContract(listGet(lost, 0)));
      continue;
    end
    else if (wd = 'dynamic') or (wd = 'message') or
            (wd = 'final') or (wd = 'external') or (wd = 'forward') then
    begin
      unsupported('''' + wd + ''' on methods is');
      exit;
    end
    else
      break; { the next member (a field) }
    consumeToken;
    if not expect(tkSemi, 'after ''' + wd + '''') then
      exit;
  end;
  if (inlineLoc <> noLoc) and (isVirtual or isOverride or isAbstract) then
  begin
    if isVirtual then
      diagError(inlineLoc, '''inline'' cannot be used with ''virtual''')
    else if isOverride then
      diagError(inlineLoc, '''inline'' cannot be used with ''override''')
    else
      diagError(inlineLoc, '''inline'' cannot be used with ''abstract''');
  end;
  if recordClassMethod and not isStatic then
    diagErrorR(name.loc, 'the class methods of a record must be ''static''',
               identRange(name))
  else if inRecord and isStatic and not recordClassMethod then
    diagErrorR(name.loc, 'only the class methods of a record can be ''static''',
               identRange(name));
  r := newRoutine(loc, name, isFunction, params, hasParamList, resultSpec,
                  nil, false);
  r^.methodKind := mk;
  r^.isVirtual := isVirtual;
  r^.isOverride := isOverride;
  r^.isAbstract := isAbstract;
  r^.hasOverloadDirective := overloadDir;
  r^.isInline := inlineDir and not isVirtual and not isOverride and not isAbstract;
  r^.callConv := cc;
  r^.asmABI := asmDirs.abi;
  r^.hasViews := hasViews;
  r^.viewsNames := views;
  r^.hasInvalidates := hasInvalidates;
  r^.invalidatesNames := invalidates;
  addHints(r, hf, hm);
  if isStatic and not inRecord then { a class's (Sema checks it is a class method) }
    r^.isStatic := true;
  parseMethodHeadingR := r;
end;

{ Makes r a class constructor or destructor (a static class procedure). }
procedure markClassInit(r: PDecl; ci: longint);
begin
  r^.methodKind := mtMethod;
  r^.isClassMethod := true;
  r^.isStatic := true;
  r^.classInit := ci;
end;

{ classInit = ("class constructor" | "class destructor") name ";"
              ( directive ";" )      (in a class or an advanced record) }
function parseClassInitHeading: PDecl;
var
  ci: longint;
  r: PDecl;
begin
  if tok.kind = tkKwConstructor then
    ci := ciConstructor
  else
    ci := ciDestructor;
  r := parseMethodHeadingR(false, false);
  if r <> nil then
    markClassInit(r, ci);
  parseClassInitHeading := r;
end;

function parseMethodHeading: PDecl;
begin
  parseMethodHeading := parseMethodHeadingR(false, false);
end;

{ The operator of one of Delphi's names (in lower case), or ''. }
function delphiOperator(const word: string): string;
begin
  delphiOperator := '';
  if word = 'implicit' then
    exit(':=');
  if word = 'add' then
    exit('+');
  if word = 'subtract' then
    exit('-');
  if word = 'multiply' then
    exit('*');
  if word = 'divide' then
    exit('/');
  if word = 'intdivide' then
    exit('div');
  if word = 'modulus' then
    exit('mod');
  if word = 'negative' then
    exit('-');
  if word = 'positive' then
    exit('+');
  if word = 'equal' then
    exit('=');
  if word = 'notequal' then
    exit('<>');
  if word = 'lessthan' then
    exit('<');
  if word = 'greaterthan' then
    exit('>');
  if word = 'lessthanorequal' then
    exit('<=');
  if word = 'greaterthanorequal' then
    exit('>=');
  if word = 'logicalnot' then
    exit('not');
  if word = 'logicaland' then
    exit('and');
  if word = 'logicalor' then
    exit('or');
  if word = 'logicalxor' then
    exit('xor');
  if word = 'bitwiseand' then
    exit('and');
  if word = 'bitwiseor' then
    exit('or');
  if word = 'bitwisexor' then
    exit('xor');
  if word = 'leftshift' then
    exit('shl');
  if word = 'rightshift' then
    exit('shr');
end;

{ operatorName = "+" | "-" | "*" | "/" | "=" | "<>" | "<" | ">" | "<=" | ">="
                 | ":=" | "div" | "mod" | "and" | "or" | "xor" | "shl" | "shr"
                 | "in" | "not" | "explicit" | "finalize" | "addref" | "copy"
                 | a Delphi name ("Add" is "+", "Implicit" ":=") .
  The name of the operator's routine: "operator" followed by the symbol
  (lower case), spelled "operator <symbol>". }
function parseOperatorName(var name: TIdent): boolean;
var
  sym: string;
begin
  case tok.kind of
    tkPlus: sym := '+';
    tkMinus: sym := '-';
    tkStar: sym := '*';
    tkSlash: sym := '/';
    tkEqual: sym := '=';
    tkNotEqual: sym := '<>';
    tkLess: sym := '<';
    tkGreater: sym := '>';
    tkLessEqual: sym := '<=';
    tkGreaterEqual: sym := '>=';
    tkColonEqual: sym := ':=';
    tkKwDiv: sym := 'div';
    tkKwMod: sym := 'mod';
    tkKwAnd: sym := 'and';
    tkKwOr: sym := 'or';
    tkKwXor: sym := 'xor';
    tkKwShl: sym := 'shl';
    tkKwShr: sym := 'shr';
    tkKwIn: sym := 'in';
    tkKwNot: sym := 'not';
  else
    sym := '';
  end;
  if (sym = '') and (tok.kind = tkIdentifier) then
    sym := delphiOperator(nameStr(tok.name));
  if (sym = '') and isIdentifierNamed('explicit') then
    sym := 'explicit';
  if (sym = '') and isIdentifierNamed('finalize') then
    sym := 'finalize';
  if (sym = '') and isIdentifierNamed('addref') then
    sym := 'addref';
  if (sym = '') and isIdentifierNamed('copy') then
    sym := 'copy';
  if sym = '' then
  begin
    diagError(tok.loc, 'expected an operator (+, -, *, /, =, <>, <, >, <=, >=, :=, ' +
              'div, mod, and, or, xor, shl, shr, in, not, Explicit, Finalize, ' +
              'AddRef or Copy) or its Delphi name (Add, Subtract, Implicit, ...)');
    exit(false);
  end;
  name.name := intern('operator' + sym);
  name.spelling := intern('operator ' + rawText(tok));
  name.loc := tok.loc;
  consumeToken;
  parseOperatorName := true;
end;

{ Is name a management operator's (Finalize, AddRef, Copy): one without
  a result? }
function isManagementOperator(const name: TIdent): boolean;
var
  s: string;
begin
  s := nameStr(name.name);
  isManagementOperator := (s = 'operatorfinalize') or (s = 'operatoraddref') or
                          (s = 'operatorcopy');
end;

{ operatorHeading = "operator" operatorName "(" params ")" ":" typeIdent ";"
                    [ "overload" ";" ] .      (after "class", in a record)
  A management operator (Finalize, AddRef, Copy) has no result: a
  procedure. }
function parseOperatorHeading: PDecl;
var
  loc: TLoc;
  name: TIdent;
  params: TPtrList;
  resultSpec: PTypeSpec;
  overloadDir, inlineDir: boolean;
  r: PDecl;
begin
  parseOperatorHeading := nil;
  loc := consumeToken; { 'operator' }
  if not parseOperatorName(name) then
    exit;
  listInit(params);
  if tok.kind <> tkLParen then
  begin
    diagError(tok.loc, 'expected ''('' after the operator');
    exit;
  end;
  if not parseFormalParams(params) then
    exit;
  resultSpec := nil;
  if not isManagementOperator(name) or (tok.kind = tkColon) then
  begin
    if not expect(tkColon, 'after the operator''s parameters') then
      exit;
    resultSpec := parseTypeIdentifier('operator result type');
    if resultSpec = nil then
      exit;
  end;
  if not expect(tkSemi, 'after operator heading') then
    exit;
  overloadDir := false;
  inlineDir := false;
  while true do
  begin
    if isIdentifierNamed('overload') then
    begin
      consumeToken;
      overloadDir := true;
      if not expect(tkSemi, 'after ''overload''') then
        exit;
      continue;
    end;
    if tok.kind = tkKwInline then
    begin
      inlineDir := parseInlineDirective(consumeToken);
      continue;
    end;
    break;
  end;
  r := newRoutine(loc, name, resultSpec <> nil, params, true, resultSpec, nil, false);
  r^.methodKind := mtOperator;
  r^.isClassMethod := true;
  r^.hasOverloadDirective := overloadDir;
  r^.isInline := inlineDir;
  parseOperatorHeading := r;
end;

{ operatorDecl = "operator" ident "." operatorName "(" params ")" ":"
                 typeIdent ";" block ";" .        (after "class") }
function parseOperatorDecl(headingOnly: boolean): PDecl;
var
  i: longint;
  loc: TLoc;
  clsName, name: TIdent;
  params: TPtrList;
  resultSpec: PTypeSpec;
  body: PBlock;
  ok, resultName: boolean;
  r: PDecl;
begin
  parseOperatorDecl := nil;
  resultName := lx.resultSwitch; { $modeswitch result here }
  loc := consumeToken; { 'operator' }
  listInit(params);
  resultSpec := nil;
  ok := expectIdentifier(clsName, 'record name after ''operator''') and
        expect(tkPeriod, 'after the record name') and parseOperatorName(name);
  if ok then
  begin
    if tok.kind = tkLParen then
      ok := parseFormalParams(params)
    else
    begin
      diagError(tok.loc, 'expected ''('' after the operator');
      ok := false;
    end;
  end;
  if ok and (not isManagementOperator(name) or (tok.kind = tkColon)) then
  begin
    ok := expect(tkColon, 'after the operator''s parameters');
    if ok then
    begin
      resultSpec := parseTypeIdentifier('operator result type');
      ok := resultSpec <> nil;
    end;
  end;
  ok := ok and expect(tkSemi, 'after operator heading');
  if not ok then
  begin
    skipUntil([tkSemi, tkKwBegin]);
    tryConsume(tkSemi);
    exit;
  end;
  if headingOnly then
  begin
    diagErrorR(clsName.loc,
               'methods are implemented in the implementation part of a unit',
               makeRange(clsName.loc, identRange(name).e));
    exit;
  end;
  lexPushNames(lx);
  for i := 0 to params.count - 1 do
    declareName(PDecl(listGet(params, i))^.ident);
  body := parseBlock(true);
  lexPopNames(lx);
  if not expect(tkSemi, 'after operator body') then
  begin
    skipUntil([tkSemi, tkKwBegin, tkKwProcedure, tkKwFunction]);
    tryConsume(tkSemi);
  end;
  r := newRoutine(loc, name, resultSpec <> nil, params, true, resultSpec, body, false);
  r^.methodKind := mtOperator;
  r^.methodClassName := clsName;
  r^.isClassMethod := true;
  r^.resultName := resultName;
  parseOperatorDecl := r;
end;

// property = "property" ident ":" typeIdent [ "read" ident ] [ "write" ident ] ";" .
{ property = "property" ident [ "[" params "]" ] ":" typeIdent
             [ "index" constant ] [ "read" ident ] [ "write" ident ]
             [ "default" constant | "nodefault" ] ";" [ "default" ";" ] . }
function parsePropertyDecl: PDecl;
var
  name, readName, writeName: TIdent;
  ts: PTypeSpec;
  wd: string;
  p: PDecl;
  params: TPtrList;
  indexE, defaultE, e: PNode;
  noDefault: boolean;
begin
  parsePropertyDecl := nil;
  consumeToken; { 'property' }
  if not expectIdentifier(name, 'property name') then
    exit;
  listInit(params);
  if tok.kind = tkLSquare then
  begin
    if not parseFormalParamsClose(params, tkRSquare) or (params.count = 0) then
      exit; { (an empty list was reported) }
  end;
  if not expect(tkColon, 'after property name') then
    exit;
  ts := parseTypeIdentifier('property type');
  if ts = nil then
    exit;
  readName := noIdent;
  writeName := noIdent;
  indexE := nil;
  defaultE := nil;
  noDefault := false;
  while tok.kind = tkIdentifier do
  begin
    wd := nameStr(tok.name);
    if wd = 'read' then
    begin
      consumeToken;
      if not expectIdentifier(readName, 'field or method name after ''read''') then
        exit;
      continue;
    end;
    if wd = 'write' then
    begin
      consumeToken;
      if not expectIdentifier(writeName, 'field or method name after ''write''') then
        exit;
      continue;
    end;
    if (wd = 'index') or (wd = 'default') then
    begin
      consumeToken;
      e := parseExpression;
      if e = nil then
        exit;
      if wd = 'index' then
        indexE := e
      else
        defaultE := e;
      continue;
    end;
    if wd = 'nodefault' then
    begin
      consumeToken;
      noDefault := true;
      continue;
    end;
    if (wd = 'stored') or (wd = 'implements') then
    begin
      unsupported('''' + wd + ''' in a property is');
      exit;
    end;
    break;
  end;
  if not expect(tkSemi, 'after property declaration') then
    exit;
  p := newDecl(dkProperty, name, name.loc);
  p^.propSpec := ts;
  p^.readName := readName;
  p^.writeName := writeName;
  p^.propParams := params;
  p^.propIndex := indexE;
  p^.propDefaultValue := defaultE;
  p^.propNoDefault := noDefault;
  p^.propIsDefault := false;
  { property Items[i: integer]: T read GetItem; default; }
  if isIdentifierNamed('default') then
  begin
    consumeToken;
    p^.propIsDefault := true;
    if not expect(tkSemi, 'after ''default''') then
      exit;
  end;
  parsePropertyDecl := p;
end;

function parseGenericRoutine(headingOnly: boolean): PDecl;
var
  genericTok, classTok: TToken;
  toks: PGenericTokens;
  rec, all: TPtrList;
  savedRec: PPtrList;
  r, g: PDecl;
  kind: string;
  classMethod: boolean;
  last: PGenericTokens;
  p: PToken;
  i: longint;
begin
  parseGenericRoutine := nil;
  genericTok := tok;
  consumeToken; { 'generic' }
  { generic class function TFoo.M<T> (the implementation of a generic class
    method) }
  classMethod := false;
  classTok := tok;
  if tok.kind = tkKwClass then
  begin
    consumeToken;
    classMethod := true;
    if (tok.kind <> tkKwFunction) and (tok.kind <> tkKwProcedure) then
    begin
      diagError(tok.loc, 'expected ''function'' or ''procedure'' after ''generic class''');
      skipUntil([tkSemi, tkKwBegin]);
      tryConsume(tkSemi);
      exit;
    end;
  end;
  toks := PGenericTokens(arenaAlloc(sizeof(TGenericTokens)));
  toks^.longStrings := lx.longStrings;
  toks^.advancedRecords := lx.advancedRecords;
  toks^.corbaInterfaces := lx.corbaInterfaces;
  toks^.inlineOn := lx.inlineOn;
  toks^.typeHelpers := lx.typeHelpers;
  toks^.delphiMode := lx.delphiMode;
  toks^.raceChecks := lx.raceChecks;
  toks^.nullSafe := lx.nullSafe;
  toks^.nilPointers := lx.nilPointers;
  toks^.scopedEnums := lx.scopedEnums;
  toks^.packRecords := lx.packRecords;
  toks^.resultSwitch := lx.resultSwitch;
  toks^.outSwitch := lx.outSwitch;
  toks^.defaultParamsSwitch := lx.defaultParamsSwitch;
  listInit(rec);
  savedRec := recording;
  recording := @rec;
  parsingGeneric := true;
  listInit(genericTypeParams);
  listInit(genericConstraints);
  r := parseRoutineDecl(headingOnly);
  parsingGeneric := false;
  recording := savedRec;
  if r = nil then
    exit;
  if classMethod then
  begin
    if not identValid(r^.methodClassName) then
    begin
      if r^.isFunction then
        kind := 'function'
      else
        kind := 'procedure';
      diagErrorR(r^.ident.loc, 'only a method can be a generic class ' + kind,
                 identRange(r^.ident));
      exit;
    end;
    r^.isClassMethod := true;
  end;
  { A generic method of a generic type (TList.Map<R>): a template of the
    type, parsed again for each of its specializations (and then a generic
    method of that specialization). }
  if identValid(r^.methodClassName) and (r^.outerClassNames.count = 0) and
     (replay = nil) and (savedRec = nil) then
  begin
    g := findGenericType(r^.methodClassName.name);
    if g <> nil then
    begin
      listInit(all);
      p := PToken(arenaAlloc(sizeof(TToken)));
      p^ := genericTok;
      listAdd(all, p);
      if classMethod then
      begin
        p := PToken(arenaAlloc(sizeof(TToken)));
        p^ := classTok;
        listAdd(all, p);
      end;
      for i := 0 to rec.count - 1 do
        listAdd(all, listGet(rec, i));
      toks^.toks := all;
      last := PGenericTokens(g^.tgTokens);
      while last^.nextMethod <> nil do
        last := last^.nextMethod;
      last^.nextMethod := toks;
      r^.isGeneric := true;
      r^.typeParams := g^.tgParams;
      r^.constraints := genericConstraints;
      r^.genericTokens := toks;
      r^.isTemplateMember := true;
      parseGenericRoutine := r;
      exit;
    end;
  end;
  if genericTypeParams.count = 0 then
  begin
    if r^.isFunction then
      kind := 'function'
    else
      kind := 'procedure';
    diagErrorR(r^.ident.loc, 'expected ''<'' and type parameters after the name ' +
               'of generic ' + kind + ' ''' + nameStr(r^.ident.spelling) +
               '''', identRange(r^.ident));
    exit;
  end;
  toks^.toks := rec;
  r^.isGeneric := true;
  r^.typeParams := genericTypeParams;
  r^.constraints := genericConstraints;
  r^.genericTokens := toks;
  parseGenericRoutine := r;
end;

{ genericMethod = "generic" [ "class" ] ( "function" | "procedure" ) name
                  "<" typeParams ">" ... (a method heading, in a class) }
function parseGenericMethodHeading(inRecord: boolean): PDecl;
var
  classMethod, savedParsing: boolean;
  savedParams, params, savedConstraints, constraints: TPtrList;
  r: PDecl;
begin
  parseGenericMethodHeading := nil;
  consumeToken; { 'generic' }
  classMethod := tryConsume(tkKwClass);
  if (tok.kind <> tkKwFunction) and (tok.kind <> tkKwProcedure) then
  begin
    diagError(tok.loc, 'expected ''function'' or ''procedure'' after ''generic''');
    exit;
  end;
  { (in a generic type, whose own type parameters are being collected) }
  savedParsing := parsingGeneric;
  savedParams := genericTypeParams;
  savedConstraints := genericConstraints;
  parsingGeneric := true;
  listInit(genericTypeParams);
  listInit(genericConstraints);
  { (in an advanced record: as its methods, a class method static) }
  if inRecord then
    r := parseMethodHeadingR(true, classMethod)
  else
    r := parseMethodHeading;
  params := genericTypeParams;
  constraints := genericConstraints;
  parsingGeneric := savedParsing;
  genericTypeParams := savedParams;
  genericConstraints := savedConstraints;
  if r = nil then
    exit;
  if params.count = 0 then
  begin
    diagErrorR(r^.ident.loc, 'expected ''<'' and type parameters after the name ' +
               'of generic method ''' + nameStr(r^.ident.spelling) + '''',
               identRange(r^.ident));
    exit;
  end;
  r^.isGeneric := true;
  r^.typeParams := params;
  r^.constraints := constraints;
  r^.genericTokens := nil;
  r^.memberKey := intern(nameStr(r^.ident.name) + '<' + intToStr(params.count) + '>');
  if classMethod then
    r^.isClassMethod := true;
  parseGenericMethodHeading := r;
end;

{ typeArgs = "<" typeIdentifier [ "," typeIdentifier ]... ">" . }
function parseTypeArgs(var typeArgs: TPtrList): boolean;
var
  t: PTypeSpec;
begin
  parseTypeArgs := false;
  if not expect(tkLess, 'after the name of a generic') then
    exit;
  repeat
    t := parseTypeIdentifier('type argument');
    if t = nil then
      exit;
    listAdd(typeArgs, t);
  until not tryConsume(tkComma);
  parseTypeArgs := expectTypeListEnd('after the type arguments');
end;

{ specialize Name<T1, ...>, after which a call's arguments may follow. }
function parseSpecialization(var name: TIdent; var typeArgs: TPtrList): boolean;
begin
  parseSpecialization := false;
  consumeToken; { 'specialize' }
  if expectIdentifier(name, 'generic name after ''specialize''') then
    parseSpecialization := parseTypeArgs(typeArgs);
end;

{ specialize TList<integer>, a type (objfpc) }
function parseSpecializeType: PTypeSpec;
var
  start: TLoc;
  name: TIdent;
  typeArgs: TPtrList;
  ts: PTypeSpec;
begin
  parseSpecializeType := nil;
  start := tok.loc;
  listInit(typeArgs);
  if not parseSpecialization(name, typeArgs) then
    exit;
  ts := newTypeSpec(tsSpecialize, start, prevTokEnd);
  ts^.spName := name;
  ts^.spArgs := typeArgs;
  parseSpecializeType := ts;
end;

{ The C++ compiler makes a new Parser to reparse a generic, and its
  constructor lexes the next token of the lexer it is given (the one that
  read the source), before the replay starts. Nothing uses that token, but
  an error in the text after the end of the program shows there (invalid
  character), so it is read here too: the state of the lexer is not restored
  afterwards. }
procedure lexOneAhead;
var
  scratch: TToken;
begin
  lexNext(lx, scratch);
end;

function reparseGeneric(g: PDecl): PDecl;
var
  savedLx: TLexer;
  savedTok, savedPeek: TToken;
  savedHasPeek, savedGeneric: boolean;
  savedAhead: TPtrList;
  savedAheadPos: longint;
  savedPrev: TLoc;
  savedReplay: pointer;
  savedPos, savedNesting, savedTreeDepth: longint;
  savedRec, savedStmtToks: PPtrList;
  toks: PGenericTokens;
  savedHidden, savedLambdas, ci: longint;
  res: PDecl;
begin
  lexOneAhead;
  savedLx := lx;
  savedTok := tok;
  savedPeek := peekTok;
  savedHasPeek := hasPeek;
  savedAhead := ahead;
  savedAheadPos := aheadPos;
  listInit(ahead);
  aheadPos := 0;
  savedPrev := prevTokEnd;
  savedReplay := replay;
  savedPos := replayPos;
  savedNesting := nesting;
  savedTreeDepth := treeDepth;
  savedRec := recording;
  savedStmtToks := stmtTokens;
  savedGeneric := parsingGeneric;
  savedHidden := hiddenTypes;
  savedLambdas := hiddenLambdas;
  hiddenTypes := 0;
  hiddenLambdas := 0;
  toks := PGenericTokens(g^.genericTokens);
  lx.longStrings := toks^.longStrings;
  lx.advancedRecords := toks^.advancedRecords;
  lx.corbaInterfaces := toks^.corbaInterfaces;
  lx.inlineOn := toks^.inlineOn;
  lx.typeHelpers := toks^.typeHelpers;
  lx.delphiMode := toks^.delphiMode;
  lx.raceChecks := toks^.raceChecks;
  lx.nullSafe := toks^.nullSafe;
  lx.nilPointers := toks^.nilPointers;
  lx.scopedEnums := toks^.scopedEnums;
  lx.packRecords := toks^.packRecords;
  lx.resultSwitch := toks^.resultSwitch;
  lx.outSwitch := toks^.outSwitch;
  lx.defaultParamsSwitch := toks^.defaultParamsSwitch;
  recording := nil;
  stmtTokens := nil;
  replay := toks;
  replayPos := 0;
  hasPeek := false;
  nesting := 0;
  treeDepth := 0;
  nextToken(tok);
  parsingGeneric := true;
  res := parseRoutineDecl(false);
  { the tokens replayed are the routine's own, not the attributes written
    before it ([NoInline]): a specialization has those of its generic }
  if (res <> nil) and (res^.attrs.count = 0) then
    for ci := 0 to g^.attrs.count - 1 do
      listAdd(res^.attrs, listGet(g^.attrs, ci));
  reparseGeneric := res;
  lx := savedLx;
  tok := savedTok;
  peekTok := savedPeek;
  hasPeek := savedHasPeek;
  ahead := savedAhead;
  aheadPos := savedAheadPos;
  prevTokEnd := savedPrev;
  replay := savedReplay;
  replayPos := savedPos;
  nesting := savedNesting;
  treeDepth := savedTreeDepth;
  recording := savedRec;
  stmtTokens := savedStmtToks;
  parsingGeneric := savedGeneric;
  hiddenTypes := savedHidden;
  hiddenLambdas := savedLambdas;
end;

{ A specialization of generic type g: its declaration parsed again (an
  ordinary type declaration, named as g), and in methods the
  implementations of its methods. }
function reparseGenericType(g: PDecl; var methods: TPtrList): PDecl;
var
  savedLx: TLexer;
  savedTok, savedPeek: TToken;
  savedHasPeek, savedGeneric: boolean;
  savedAhead: TPtrList;
  savedAheadPos: longint;
  savedPrev: TLoc;
  savedReplay: pointer;
  savedPos, savedNesting, savedTreeDepth, savedHidden, savedLambdas: longint;
  savedRec, savedStmtToks: PPtrList;
  toks, m: PGenericTokens;
  td: PDecl;
  before, ci, cj: longint;
begin
  lexOneAhead;
  savedLx := lx;
  savedTok := tok;
  savedPeek := peekTok;
  savedHasPeek := hasPeek;
  savedAhead := ahead;
  savedAheadPos := aheadPos;
  listInit(ahead);
  aheadPos := 0;
  savedPrev := prevTokEnd;
  savedReplay := replay;
  savedPos := replayPos;
  savedNesting := nesting;
  savedTreeDepth := treeDepth;
  savedRec := recording;
  savedStmtToks := stmtTokens;
  savedGeneric := parsingGeneric;
  savedHidden := hiddenTypes;
  savedLambdas := hiddenLambdas;
  hiddenTypes := 0;
  hiddenLambdas := 0;
  toks := PGenericTokens(g^.tgTokens);
  recording := nil;
  stmtTokens := nil;
  nesting := 0;
  treeDepth := 0;
  parsingGeneric := false;
  startReplay(toks);
  td := parseTypeDecl(false, true);
  m := toks^.nextMethod;
  while (m <> nil) and (td <> nil) do
  begin
    startReplay(m);
    before := methods.count;
    parseDeclarations(methods, false);
    { (the attributes before the implementation are not in its tokens) }
    for ci := before to methods.count - 1 do
      if PDecl(listGet(methods, ci))^.attrs.count = 0 then
        for cj := 0 to m^.attrs.count - 1 do
          listAdd(PDecl(listGet(methods, ci))^.attrs, listGet(m^.attrs, cj));
    m := m^.nextMethod;
  end;
  reparseGenericType := td;
  lx := savedLx;
  tok := savedTok;
  peekTok := savedPeek;
  hasPeek := savedHasPeek;
  ahead := savedAhead;
  aheadPos := savedAheadPos;
  prevTokEnd := savedPrev;
  replay := savedReplay;
  replayPos := savedPos;
  nesting := savedNesting;
  treeDepth := savedTreeDepth;
  recording := savedRec;
  stmtTokens := savedStmtToks;
  parsingGeneric := savedGeneric;
  hiddenTypes := savedHidden;
  hiddenLambdas := savedLambdas;
end;

procedure parseDeclarations(var decls: TPtrList; inInterface: boolean);
var
  lastRank, rank: longint;
  lastWord, word: string;
  r, g: PDecl;
  ci, firstDecl: longint;
  ok: boolean;
  methodToks, pendingAttrs, one: TPtrList;
  methodSwitches, last: PGenericTokens;
begin
  lastRank := -1;
  lastWord := '';
  listInit(pendingAttrs); { [Attr] before a routine, held until it is parsed }
  while (startsDeclarationPart or startsWordSection or startsGeneric or
         startsStaticAssert or (tok.kind = tkLSquare)) and not diagShouldStop do
  begin
    if startsStaticAssert then
    begin
      parseStaticAssert(decls);
      continue;
    end;
    for ci := 0 to carriedAttrs.count - 1 do
      listAdd(pendingAttrs, listGet(carriedAttrs, ci));
    listClear(carriedAttrs);
    if tok.kind = tkLSquare then
    begin
      if not parseAttributes(pendingAttrs) then
      begin
        listClear(pendingAttrs);
        skipUntil([tkSemi, tkKwBegin]);
      end;
      continue;
    end;
    if startsSectionNamed('threadvar') then
    begin
      parseVarPart(decls);
      continue;
    end;
    if startsSectionNamed('resourcestring') then
    begin
      parseResourceStrings(decls);
      continue;
    end;
    if tok.kind = tkIdentifier then { generic function F<T>... }
    begin
      r := parseGenericRoutine(inInterface);
      if r <> nil then
      begin
        listAdd(decls, r);
        listInit(one);
        listAdd(one, r);
        attachAttributes(pendingAttrs, one, 0); { [NoInline] generic function ... }
      end;
      listClear(pendingAttrs);
      continue;
    end;
    rank := sectionRank(tok.kind);
    word := lowerStr(rawText(tok));
    if mode = lmISO then
    begin
      if rank < lastRank then
        diagErrorR(tok.loc, 'in ISO Pascal, ''' + word +
                   ''' declarations must come before ''' + lastWord +
                   ''' declarations; use --mode=tp to mix them', tokenRange(tok))
      else if (rank = lastRank) and (rank <> 4) then
        diagErrorR(tok.loc, 'ISO Pascal allows only one ''' + word +
                   ''' section per block', tokenRange(tok));
    end;
    if rank >= lastRank then
    begin
      lastRank := rank;
      lastWord := tokenSpellings[tok.kind];
    end;

    { a routine, while generic types are known: its tokens are kept, for
      it may be the implementation of a generic type's method }
    methodSwitches := nil;
    firstDecl := decls.count;
    if (genericTypes.count > 0) and (replay = nil) and (recording = nil) and
       (tok.kind in [tkKwProcedure, tkKwFunction, tkKwConstructor,
                     tkKwDestructor, tkKwClass]) then
    begin
      methodSwitches := captureSwitches;
      listInit(methodToks);
      recording := @methodToks;
    end;

    case tok.kind of
      tkKwConst: parseConstPart(decls, false);
      tkKwType: parseTypePart(decls, false);
      tkKwVar: parseVarPart(decls);
      tkKwProcedure, tkKwFunction, tkKwConstructor, tkKwDestructor:
        begin
          r := parseRoutineDecl(inInterface);
          if r <> nil then
            listAdd(decls, r);
        end;
      tkKwClass: { class procedure TFoo.P ... }
        begin
          consumeToken;
          if (mode = lmObjFPC) and isIdentifierNamed('operator') then
          begin
            r := parseOperatorDecl(inInterface);
            if r <> nil then
              listAdd(decls, r);
          end
          else if tok.kind in [tkKwConstructor, tkKwDestructor] then
          begin
            { class constructor TFoo.Create; ... (a static class procedure) }
            if tok.kind = tkKwConstructor then
              ci := ciConstructor
            else
              ci := ciDestructor;
            parsingClassInit := true;
            r := parseRoutineDecl(inInterface);
            parsingClassInit := false;
            if r <> nil then
            begin
              markClassInit(r, ci);
              listAdd(decls, r);
            end;
          end
          else if (tok.kind <> tkKwProcedure) and (tok.kind <> tkKwFunction) then
          begin
            diagError(tok.loc, 'expected ''procedure'', ''function'', ' +
                      '''constructor'' or ''destructor'' after ''class''');
            skipUntil([tkSemi, tkKwBegin]);
            tryConsume(tkSemi);
          end
          else
          begin
            r := parseRoutineDecl(inInterface);
            if r <> nil then
            begin
              r^.isClassMethod := true;
              listAdd(decls, r);
            end;
          end;
        end;
    else
      begin { label 1, 2, 3; }
        if mode = lmObjFPC then
          diagNoGoto;
        consumeToken;
        repeat
          if tok.kind <> tkIntegerLiteral then
          begin
            diagError(tok.loc, 'expected label number');
            skipUntil([tkSemi, tkKwBegin]);
            break;
          end;
          r := newDecl(dkLabel, makeLabel(tok), tok.loc);
          listAdd(decls, r);
          consumeToken;
          ok := tryConsume(tkComma);
        until not ok;
        if not expect(tkSemi, 'after label declaration') then
        begin
          skipUntil([tkSemi, tkKwBegin]);
          tryConsume(tkSemi);
        end;
      end;
    end;
    if (pendingAttrs.count > 0) and (decls.count > firstDecl) then
      attachAttributes(pendingAttrs, decls, firstDecl);
    if methodSwitches <> nil then
    begin
      recording := nil;
      r := nil;
      if decls.count = firstDecl + 1 then
      begin
        r := PDecl(listGet(decls, decls.count - 1));
        if r^.kind <> dkRoutine then
          r := nil;
      end;
      g := nil;
      if r <> nil then
        if identValid(r^.methodClassName) and (r^.outerClassNames.count = 0) then
          g := findGenericType(r^.methodClassName.name);
      if g <> nil then { TList.Add: a template }
      begin
        methodSwitches^.toks := methodToks;
        last := PGenericTokens(g^.tgTokens);
        while last^.nextMethod <> nil do
          last := last^.nextMethod;
        last^.nextMethod := methodSwitches;
        r^.isGeneric := true;
        r^.typeParams := g^.tgParams;
        r^.genericTokens := methodSwitches;
        r^.isTemplateMember := true;
        for ci := 0 to r^.attrs.count - 1 do
          listAdd(methodSwitches^.attrs, listGet(r^.attrs, ci));
      end;
    end;
    listClear(pendingAttrs);
  end;
  for ci := 0 to carriedAttrs.count - 1 do
    listAdd(pendingAttrs, listGet(carriedAttrs, ci));
  listClear(carriedAttrs);
  if pendingAttrs.count > 0 then
    diagError(tok.loc, 'attributes without a declaration after them');
end;

// typedConstValue = expression | aggregate .
// aggregate = "(" typedConstValue { "," typedConstValue } ")"
// | "(" ident ":" typedConstValue { ";" ident ":" typedConstValue } ")" .
// A parenthesized scalar (1 + 2) parses as a one-element aggregate, but one
// that an operator or a selector follows starts an expression: (1 + 2) * 3.
function aggregateAsParen(v: PNode): PNode;
var
  el: PAggElement;
  inner, n: PNode;
begin
  if v^.kind <> nkAggregate then
    exit(v);
  aggregateAsParen := nil;
  if v^.aggElems.count <> 1 then
    exit;
  el := PAggElement(listGet(v^.aggElems, 0));
  if el^.field.name <> nil then
    exit;
  inner := aggregateAsParen(el^.value);
  if inner = nil then
    exit;
  n := newNode(nkParen, v^.b, v^.e);
  n^.inner := inner;
  aggregateAsParen := n;
end;

function parseTypedConstValue: PNode;
var
  lparen: TLoc;
  elems: TPtrList;
  recordForm: boolean;
  field: TIdent;
  v, a, paren: PNode;
  el: PAggElement;
  sep: TTokenKind;
begin
  parseTypedConstValue := nil;
  if tok.kind <> tkLParen then
    exit(parseExpression);
  lparen := consumeToken;
  listInit(elems);
  recordForm := (tok.kind = tkIdentifier) and (peekKind = tkColon);
  if recordForm then
    sep := tkSemi
  else
    sep := tkComma;
  repeat
    if recordForm and (tok.kind = tkRParen) then
      break; { (x: 1; y: 2;) -- trailing ';' }
    field := noIdent;
    if recordForm and (not expectIdentifier(field, 'field name') or
                       not expect(tkColon, 'after field name')) then
      exit;
    v := nestedTypedConstValue;
    if v = nil then
      exit;
    el := PAggElement(arenaAlloc(sizeof(TAggElement)));
    el^.field := field;
    el^.value := v;
    listAdd(elems, el);
  until not tryConsume(sep);
  if not expect(tkRParen, 'after typed constant value') then
  begin
    diagNote(lparen, 'to match this ''(''');
    exit;
  end;
  a := newNode(nkAggregate, lparen, prevTokEnd);
  a^.aggElems := elems;
  if tok.kind in [tkComma, tkSemi, tkRParen] then
    exit(a);
  paren := aggregateAsParen(a);
  if paren <> nil then
  begin
    v := paren;
    if tok.kind in [tkPeriod, tkCaret, tkLSquare] then
      v := parseSelectors(paren);
    if v = nil then
      exit;
    v := parseExpressionFrom(v);
    if v <> paren then
      exit(v);
  end;
  parseTypedConstValue := a;
end;

// params = "(" section { ";" section } ")" ;
// section = ["var" | "const"] identList ":" typeIdent .   ("const": TP)
function parseFormalParams(var params: TPtrList): boolean;
begin
  parseFormalParams := parseFormalParamsClose(params, tkRParen);
end;

{ close: tkRParen, or tkRSquare for an array property's indexes }
function parseFormalParamsClose(var params: TPtrList; close: TTokenKind): boolean;
var
  lparen, start: TLoc;
  isFunction, isVar, isConst: boolean;
  name: TIdent;
  inner, names: TPtrList;
  resultSpec, ts: PTypeSpec;
  vk: TVarKind;
  i: longint;
  lastName: PIdent;
  untyped, defaultOK, isOut, isConstRef: boolean;
  isBorrowed, isScope: boolean;
  defValue: PNode;
  eqLoc: TLoc;
  v: PDecl;

  { objfpc: borrowed / scope (not reserved words) before the parameter's
    kind or name }
  procedure borrowWord;
  var
    pk: TTokenKind;
  begin
    if not lx.outSwitch or (close <> tkRParen) or (tok.kind <> tkIdentifier) or
       isBorrowed or isScope then
      exit;
    pk := peekKind;
    if ((nameStr(tok.name) = 'borrowed') or (nameStr(tok.name) = 'scope')) and
       ((pk = tkIdentifier) or (pk = tkKwVar) or (pk = tkKwConst)) then
    begin
      isBorrowed := nameStr(tok.name) = 'borrowed';
      isScope := nameStr(tok.name) = 'scope';
      consumeToken;
    end;
  end;

begin
  lparen := consumeToken; { '(' or '[' }
  { procedure P() is procedure P (objfpc, where a call may be P()) }
  if (close = tkRParen) and (mode = lmObjFPC) and tryConsume(tkRParen) then
    exit(true);
  repeat
    if tok.kind in [tkKwProcedure, tkKwFunction] then
    begin
      { procedure p(params) / function f(params): T }
      isFunction := tok.kind = tkKwFunction;
      start := consumeToken;
      if not expectIdentifier(name, 'parameter name') then
      begin
        skipUntil([tkSemi, close]);
        continue;
      end;
      listInit(inner);
      if (tok.kind = tkLParen) and not parseFormalParams(inner) then
      begin
        skipUntil([tkSemi, close]);
        continue;
      end;
      resultSpec := nil;
      if isFunction then
      begin
        if not expect(tkColon, 'before the result type of a functional parameter') then
        begin
          skipUntil([tkSemi, close]);
          continue;
        end;
        resultSpec := parseTypeIdentifier('function result type');
        if resultSpec = nil then
        begin
          skipUntil([tkSemi, close]);
          continue;
        end;
      end;
      ts := newTypeSpec(tsRoutine, start, prevTokEnd);
      ts^.rtIsFunction := isFunction;
      ts^.rtParams := inner;
      ts^.rtResult := resultSpec;
      listAdd(params, newVar(name, ts, vkValueParam));
      continue;
    end;
    isBorrowed := false;
    isScope := false;
    borrowWord;
    isVar := tryConsume(tkKwVar);
    isConst := false;
    isConstRef := false;
    if not isVar and (tok.kind = tkKwConst) and (mode <> lmISO) then
    begin
      consumeToken;
      isConst := true;
    end;
    { Turbo/FPC: constref (not a reserved word), a const parameter always
      passed by reference }
    if not isVar and not isConst and (mode <> lmISO) and
       (tok.kind = tkIdentifier) and (nameStr(tok.name) = 'constref') and
       (peekKind = tkIdentifier) then
    begin
      consumeToken;
      isConst := true;
      isConstRef := true;
    end;
    borrowWord; { (const scope F) }
    { objfpc: out, not a reserved word, is a var parameter here }
    isOut := not isVar and not isConst and lx.outSwitch and (close = tkRParen) and
             (tok.kind = tkIdentifier) and (nameStr(tok.name) = 'out');
    if isOut then
    begin
      consumeToken;
      isVar := true;
    end;
    listInit(names);
    if not parseIdentList(names, 'parameter name') then
    begin
      skipUntil([tkSemi, close]);
      continue;
    end;
    { Turbo/FPC untyped parameters:  var x;  const a, b }
    untyped := false;
    if (isVar or isConst) and (mode <> lmISO) and (tok.kind <> tkColon) then
    begin
      untyped := true;
      lastName := PIdent(listGet(names, names.count - 1));
      ts := newTypeSpec(tsUntyped, lastName^.loc, identRange(lastName^).e);
    end
    else if not expect(tkColon, 'after parameter name') then
    begin
      skipUntil([tkSemi, close]);
      continue;
    end
    else
      ts := parseTypeIdentifier('parameter type');
    if ts = nil then
    begin
      skipUntil([tkSemi, close]);
      continue;
    end;
    if isVar then
      vk := vkVarParam
    else if isConst then
      vk := vkConstParam
    else
      vk := vkValueParam;
    { objfpc: a default value  b: T = value  (one name only) }
    defValue := nil;
    defaultOK := false;
    if (tok.kind = tkEqual) and (close = tkRParen) then
    begin
      eqLoc := consumeToken;
      if not lx.defaultParamsSwitch then
        diagError(eqLoc, 'default parameter values need --mode=objfpc or ' +
                  '{$modeswitch defaultparameters}')
      else if isVar or untyped then
        diagError(eqLoc, 'only value and const parameters can have a default value')
      else if names.count > 1 then
        diagErrorR(eqLoc, 'only one parameter can have a default value',
                   makeRange(PIdent(listGet(names, 0))^.loc,
                             identRange(PIdent(listGet(names, names.count - 1))^).e))
      else
        defaultOK := true;
      defValue := parseExpression;
      if defValue = nil then
      begin
        skipUntil([tkSemi, close]);
        continue;
      end;
    end;
    for i := 0 to names.count - 1 do
    begin
      v := newVar(PIdent(listGet(names, i))^, ts, vk);
      if defaultOK then
        v^.paramDefault := defValue;
      v^.isOut := isOut;
      v^.isConstRef := isConstRef;
      v^.isBorrowedParam := isBorrowed;
      v^.isScopedParam := isScope;
      listAdd(params, v);
    end;
  until not tryConsume(tkSemi);

  if not expect(close, 'after parameters') then
  begin
    if close = tkRParen then
      diagNote(lparen, 'to match this ''(''')
    else
      diagNote(lparen, 'to match this ''[''');
    exit(false);
  end;
  parseFormalParamsClose := true;
end;

{ --- Types --- }

function namedSpec(const id: TIdent): PTypeSpec;
var
  ts: PTypeSpec;
  r: TRange;
begin
  r := identRange(id);
  ts := newTypeSpec(tsNamed, r.b, r.e);
  ts^.tname := id;
  namedSpec := ts;
end;

function parseArrayType(start: TLoc; packed_: boolean): PTypeSpec; forward;
function parseRecordType(start: TLoc; packed_: boolean): PTypeSpec; forward;

function qualifyName(var name: TIdent): boolean; forward;
function qualifyTypeName(var name: TIdent; var quals: TPtrList): boolean; forward;

{ In a class's or interface's heading: a type's name (spec: nil, or the named
  type if classes enclose it: TOuter.TInner, name the last name), or (objfpc)
  specialize TGen<...> (spec, name its generic's name). }
function parseHeadingType(var name: TIdent; var spec: PTypeSpec; const what: string): boolean;
var
  quals: TPtrList;
begin
  spec := nil;
  if startsSpecialize then { class(specialize TBase<T>) }
  begin
    spec := parseSpecializeType;
    if spec = nil then
      exit(false);
    name := spec^.spName;
    exit(true);
  end;
  listInit(quals);
  if not expectIdentifier(name, what) or not qualifyTypeName(name, quals) then
    exit(false);
  if quals.count > 0 then { class(TOuter.TInner) }
  begin
    spec := newTypeSpec(tsNamed, PIdent(listGet(quals, 0))^.loc, prevTokEnd);
    spec^.tname := name;
    spec^.tquals := quals;
  end;
  parseHeadingType := true;
end;

function classSpec(b, e: TLoc; const parentName: TIdent;
                   const members: TPtrList; isForward: boolean): PTypeSpec;
var
  ts: PTypeSpec;
begin
  ts := newTypeSpec(tsClass, b, e);
  ts^.parentName := parentName;
  ts^.memberList := members;
  ts^.isForwardClass := isForward;
  classSpec := ts;
end;

// classType = "class" ";"                                  (forward)
//           | "class" "of" [ unit "." ] ident              (class reference)
//           | "class" [ "(" typeName { "," typeName } ")" ]
//             ( ";"? | { member } "end" ) .
// typeName  = [ unit "." ] ident { "." ident } | specialization .
// member    = visibility | identList ":" type ";" | methodHeading | property .
// On an error in the members, skips to the class's 'end'.
function parseClassType(start: TLoc): PTypeSpec;
var
  parentSpec, intfSpec: PTypeSpec;
  intfSpecs: TPtrList;
  anySpec: boolean;
  race: longint;
  hf: longint;
  hm: PName;
  classLoc, lparen, ownedLoc: TLoc;
  ownedField: boolean;
  parentName: TIdent;
  members, names: TPtrList;
  vis: TVisibility;
  wd: string;
  ts: PTypeSpec;
  m: PDecl;
  i: longint;
  nested: TPtrList;
  failed, classVars: boolean;
  className, intfName: TIdent;
  intfNames, pending: TPtrList;
  attrStart: longint;
  asserts: TPtrList;
begin
  listInit(asserts);
  parseClassType := nil;
  classLoc := consumeToken; { 'class' }
  listInit(members);
  parentName := noIdent;
  if tok.kind = tkSemi then { TFoo = class; }
    exit(classSpec(start, prevTokEnd, parentName, members, true));
  if tryConsume(tkKwOf) then { class of TFoo }
  begin
    if not expectIdentifier(className, 'class name after ''class of''') or
       not qualifyName(className) then
      exit;
    ts := newTypeSpec(tsClassRef, start, prevTokEnd);
    ts^.tname := className;
    exit(ts);
  end;
  listInit(intfNames); { class(TParent, I1, I2) }
  parentSpec := nil; { (specialize TBase<T>) }
  listInit(intfSpecs);
  anySpec := false;
  if tok.kind = tkLParen then
  begin
    lparen := consumeToken;
    if not parseHeadingType(parentName, parentSpec, 'parent class name') then
      exit;
    while tryConsume(tkComma) do
    begin
      if not parseHeadingType(intfName, intfSpec, 'interface name') then
        exit;
      listAdd(intfNames, newIdent(intfName));
      listAdd(intfSpecs, intfSpec);
      if intfSpec <> nil then
        anySpec := true;
    end;
    if not expect(tkRParen, 'after parent class name') then
    begin
      diagNote(lparen, 'to match this ''(''');
      exit;
    end;
    if tok.kind = tkSemi then { TFoo = class(TBar); }
    begin
      ts := classSpec(start, prevTokEnd, parentName, members, false);
      ts^.interfaceNames := intfNames;
      ts^.classParentSpec := parentSpec;
      if anySpec then
        ts^.classIntfSpecs := intfSpecs;
      exit(ts);
    end;
  end;

  vis := vsPublic;
  failed := false;
  classVars := false; { in a class var section }
  { attributes wait until the member they precede has been made }
  listInit(pending);
  attrStart := 0;
  while (tok.kind <> tkKwEnd) and (tok.kind <> tkEof) and not diagShouldStop do
  begin
    if (pending.count > 0) and (members.count > attrStart) then
      attachAttributes(pending, members, attrStart);
    if tok.kind = tkLSquare then
    begin
      if pending.count = 0 then
        attrStart := members.count;
      if not parseAttributes(pending) then
      begin
        failed := true;
        break;
      end;
      continue;
    end;
    if startsStaticAssert then
    begin
      parseMemberAsserts(asserts);
      continue;
    end;
    if startsGeneric then { generic function M<T>(...) }
    begin
      m := parseGenericMethodHeading(false);
      if m = nil then
      begin
        failed := true;
        break;
      end;
      m^.vis := vis;
      listAdd(members, m);
      classVars := false;
      continue;
    end;
    if tok.kind = tkIdentifier then
    begin
      wd := nameStr(tok.name);
      if (wd = 'private') or (wd = 'protected') or (wd = 'public') or
         (wd = 'published') then
      begin
        if wd = 'private' then
          vis := vsPrivate
        else if wd = 'protected' then
          vis := vsProtected
        else if wd = 'public' then
          vis := vsPublic
        else
          vis := vsPublished;
        classVars := false;
        consumeToken;
        continue;
      end;
      if wd = 'strict' then { strict private / strict protected }
      begin
        consumeToken;
        if isIdentifierNamed('private') then
          vis := vsStrictPrivate
        else if isIdentifierNamed('protected') then
          vis := vsStrictProtected
        else
        begin
          diagError(tok.loc, 'expected ''private'' or ''protected'' after ''strict''');
          failed := true;
          break;
        end;
        classVars := false;
        consumeToken;
        continue;
      end;
      listInit(names);
      if not parseIdentList(names, 'field name') or
         not expect(tkColon, 'after field name') then
      begin
        failed := true;
        break;
      end;
      race := parseRaceQualifier;
      ts := nestedType;
      if ts = nil then
      begin
        failed := true;
        break;
      end;
      { F: TFoo owned: the object is freed with the class's (not a reserved
        word) }
      rejectAutoFreeField;
      ownedField := false;
      if isIdentifierNamed('owned') then
      begin
        ownedLoc := consumeToken;
        ownedField := true;
        if classVars then
          diagError(ownedLoc, '''owned'' is not allowed on a class var');
      end;
      parseHints(hf, hm);
      for i := 0 to names.count - 1 do
      begin
        if classVars then
        begin
          m := newVar(PIdent(listGet(names, i))^, ts, vkVariable);
          m^.isClassVar := true;
        end
        else
        begin
          m := newDecl(dkField, PIdent(listGet(names, i))^,
                       PIdent(listGet(names, i))^.loc);
          m^.fieldSpec := ts;
          m^.isOwned := ownedField;
        end;
        m^.race := race;
        m^.vis := vis;
        addHints(m, hf, hm);
        listAdd(members, m);
      end;
      if not expect(tkSemi, 'after field declaration') then
      begin
        failed := true;
        break;
      end;
      continue;
    end;
    if tryConsume(tkKwVar) then { instance fields again }
    begin
      classVars := false;
      continue;
    end;
    if tok.kind in [tkKwProcedure, tkKwFunction, tkKwConstructor,
                    tkKwDestructor] then
    begin
      m := parseMethodHeading;
      if m = nil then
      begin
        failed := true;
        break;
      end;
      m^.vis := vis;
      listAdd(members, m);
      classVars := false;
      continue;
    end;
    if tok.kind = tkKwProperty then
    begin
      m := parsePropertyDecl;
      if m = nil then
      begin
        failed := true;
        break;
      end;
      hf := 0;
      hm := nil;
      while parseSeparatedHint(hf, hm) do
        ;
      addHints(m, hf, hm);
      m^.vis := vis;
      listAdd(members, m);
      classVars := false;
      continue;
    end;
    if tok.kind = tkKwClass then
    begin
      consumeToken;
      if tryConsume(tkKwVar) then { class var X: T; ... }
      begin
        classVars := true;
        continue;
      end;
      if tok.kind in [tkKwProcedure, tkKwFunction] then
      begin
        m := parseMethodHeading;
        if m = nil then
        begin
          failed := true;
          break;
        end;
        m^.isClassMethod := true;
        m^.vis := vis;
        listAdd(members, m);
        classVars := false;
        continue;
      end;
      if tok.kind in [tkKwConstructor, tkKwDestructor] then
      begin
        m := parseClassInitHeading;
        if m = nil then
        begin
          failed := true;
          break;
        end;
        m^.vis := vis;
        listAdd(members, m);
        classVars := false;
        continue;
      end;
      if tok.kind = tkKwProperty then { class property P: T read ... }
      begin
        m := parsePropertyDecl;
        if m = nil then
        begin
          failed := true;
          break;
        end;
        hf := 0;
        hm := nil;
        while parseSeparatedHint(hf, hm) do
          ;
        addHints(m, hf, hm);
        m^.propIsClass := true;
        m^.vis := vis;
        listAdd(members, m);
        classVars := false;
        continue;
      end;
      if isIdentifierNamed('operator') then
        diagError(tok.loc, 'class operators can only be declared in records')
      else
        diagError(tok.loc, 'expected ''var'', ''procedure'', ''function'', ' +
                  '''constructor'', ''destructor'' or ''property'' after ''class''');
      failed := true;
      break;
    end;
    if tok.kind in [tkKwConst, tkKwType] then { nested declarations }
    begin
      listInit(nested);
      if tok.kind = tkKwConst then
        parseConstPart(nested, true)
      else
        parseTypePart(nested, true);
      for i := 0 to nested.count - 1 do
      begin
        m := PDecl(listGet(nested, i));
        m^.vis := vis;
        if m^.kind = dkVar then { a typed constant }
          m^.isClassVar := true;
        listAdd(members, m);
      end;
      classVars := false;
      continue;
    end;
    diagError(tok.loc,
              'expected a field, method or property declaration, or ''end''');
    failed := true;
    break;
  end;
  if failed then
  begin
    skipUntil([tkKwEnd]);
    tryConsume(tkKwEnd);
    exit;
  end;
  if (pending.count > 0) and (members.count > attrStart) then
    attachAttributes(pending, members, attrStart);
  if pending.count > 0 then
  begin
    diagError(tok.loc, 'attributes without a declaration after them');
    skipUntil([tkKwEnd]);
    tryConsume(tkKwEnd);
    exit;
  end;
  if not expect(tkKwEnd, 'at end of class type') then
  begin
    diagNote(classLoc, 'to match this ''class''');
    exit;
  end;
  ts := classSpec(start, prevTokEnd, parentName, members, false);
  ts^.interfaceNames := intfNames;
  ts^.classAsserts := asserts;
  ts^.classParentSpec := parentSpec;
  if anySpec then
    ts^.classIntfSpecs := intfSpecs;
  parseClassType := ts;
end;

{ interfaceType = "interface" ";"                          (forward)
                | "interface" [ "(" ident ")" ] [ "[" string "]" ]
                  method headings "end" .                 (objfpc, CORBA) }
function parseInterfaceType(start: TLoc): PTypeSpec;
var
  parentSpec: PTypeSpec;
  intfLoc, lparen: TLoc;
  parentName: TIdent;
  members: TPtrList;
  guid: PName;
  m: PDecl;
  ts: PTypeSpec;
  corba: boolean;
begin
  parseInterfaceType := nil;
  { COM or CORBA as set by the last $interfaces before it }
  corba := lx.corbaInterfaces;
  intfLoc := consumeToken; { 'interface' }
  parentName := noIdent;
  listInit(members);
  guid := nil;
  if tok.kind = tkSemi then { IFoo = interface; }
  begin
    ts := newTypeSpec(tsInterface, start, prevTokEnd);
    ts^.intfParentName := parentName;
    ts^.intfMemberList := members;
    ts^.isForwardIntf := true;
    ts^.guid := nil;
    ts^.isCorba := corba;
    exit(ts);
  end;
  parentSpec := nil;
  if tok.kind = tkLParen then
  begin
    lparen := consumeToken;
    if not parseHeadingType(parentName, parentSpec, 'parent interface name') then
      exit;
    if not expect(tkRParen, 'after parent interface name') then
    begin
      diagNote(lparen, 'to match this ''(''');
      exit;
    end;
  end;
  if tryConsume(tkLSquare) then { ['GUID'] }
  begin
    if tok.kind <> tkStringLiteral then
    begin
      diagError(tok.loc, 'expected the interface''s GUID string');
      exit;
    end;
    guid := tok.strValue;
    consumeToken;
    if not expect(tkRSquare, 'after the GUID') then
      exit;
  end;
  while (tok.kind <> tkKwEnd) and (tok.kind <> tkEof) and not diagShouldStop do
  begin
    if tok.kind in [tkKwProcedure, tkKwFunction] then
    begin
      m := parseMethodHeading;
      if m = nil then
      begin
        skipUntil([tkKwEnd]);
        tryConsume(tkKwEnd);
        exit;
      end;
      listAdd(members, m);
      continue;
    end;
    if tok.kind = tkKwProperty then { read and written through its methods }
    begin
      m := parsePropertyDecl;
      if m = nil then
      begin
        skipUntil([tkKwEnd]);
        tryConsume(tkKwEnd);
        exit;
      end;
      listAdd(members, m);
      continue;
    end;
    diagError(tok.loc, 'expected a method heading, a property or ''end'' in an interface');
    skipUntil([tkKwEnd]);
    tryConsume(tkKwEnd);
    exit;
  end;
  if not expect(tkKwEnd, 'at end of interface type') then
  begin
    diagNote(intfLoc, 'to match this ''interface''');
    exit;
  end;
  ts := newTypeSpec(tsInterface, start, prevTokEnd);
  ts^.intfParentName := parentName;
  ts^.intfMemberList := members;
  ts^.isForwardIntf := false;
  ts^.guid := guid;
  ts^.isCorba := corba;
  ts^.intfParentSpec := parentSpec;
  parseInterfaceType := ts;
end;

{ typeHelper = "helper" [ "(" ident ")" ] "for" typeIdent members "end" .
  members: visibility words, method headings, class method headings,
  properties and constant parts. After `type` (objfpc, $modeswitch
  typehelpers), or after `record` for a record helper (objfpc, $modeswitch
  advancedrecords; for any type in $mode delphi) }
{ In a class var section: identList ":" type ";" (with hints), as class
  variables of visibility vis added to members. }
function parseClassVarNames(var members: TPtrList; vis: TVisibility): boolean;
var
  names: TPtrList;
  ts: PTypeSpec;
  hf: longint;
  hm: PName;
  i: longint;
  m: PDecl;
begin
  parseClassVarNames := false;
  listInit(names);
  if not parseIdentList(names, 'class variable name') or
     not expect(tkColon, 'after class variable name') then
    exit;
  ts := parseType;
  if ts = nil then
    exit;
  parseHints(hf, hm);
  for i := 0 to names.count - 1 do
  begin
    m := newVar(PIdent(listGet(names, i))^, ts, vkVariable);
    m^.isClassVar := true;
    m^.vis := vis;
    addHints(m, hf, hm);
    listAdd(members, m);
  end;
  if not tryConsume(tkSemi) and (tok.kind <> tkKwEnd) then
  begin
    expect(tkSemi, 'after class variable declaration');
    exit;
  end;
  parseClassVarNames := true;
end;

function parseTypeHelper(start: TLoc; isRecord: boolean): PTypeSpec;
var
  hf: longint;
  hm: PName;
  helperLoc, lparen: TLoc;
  parentName: TIdent;
  extended, ts: PTypeSpec;
  members, consts: TPtrList;
  vis: TVisibility;
  wd: string;
  m: PDecl;
  i: longint;
  failed, classVars: boolean;
  kindStr: string;
begin
  parseTypeHelper := nil;
  helperLoc := consumeToken; { 'helper' }
  if isRecord then
    kindStr := 'record helper'
  else
    kindStr := 'type helper';
  if isRecord and ((mode <> lmObjFPC) or not lx.advancedRecords) then
    diagError(helperLoc, 'record helpers need --mode=objfpc and ' +
                         '{$modeswitch advancedrecords}')
  else if not isRecord and ((mode <> lmObjFPC) or not lx.typeHelpers) then
    diagError(helperLoc, 'type helpers need --mode=objfpc and ' +
                         '{$modeswitch typehelpers}');
  parentName := noIdent;
  if tok.kind = tkLParen then
  begin
    lparen := consumeToken;
    if not expectIdentifier(parentName, 'parent helper name') or
       not qualifyName(parentName) then
      exit;
    if not expect(tkRParen, 'after parent helper name') then
    begin
      diagNote(lparen, 'to match this ''(''');
      exit;
    end;
  end;
  if not expect(tkKwFor, 'in a ' + kindStr) then
    exit;
  { (objfpc: also array of T, a dynamic array type, as in a generic helper
    for every dynamic array) }
  if (tok.kind = tkKwArray) and (peekKind = tkKwOf) then
    extended := parseType
  else
    extended := parseTypeIdentifier('the type a helper extends');
  if extended = nil then
    exit;
  listInit(members);
  vis := vsPublic;
  failed := false;
  classVars := false;
  while (tok.kind <> tkKwEnd) and (tok.kind <> tkEof) and not diagShouldStop do
  begin
    if startsGeneric then { generic function M<T>(...) }
    begin
      m := parseGenericMethodHeading(false);
      if m = nil then
      begin
        failed := true;
        break;
      end;
      m^.vis := vis;
      listAdd(members, m);
      classVars := false;
      continue;
    end;
    if tok.kind = tkIdentifier then
    begin
      wd := nameStr(tok.name);
      if (wd = 'private') or (wd = 'protected') or (wd = 'public') or
         (wd = 'published') then
      begin
        if wd = 'private' then
          vis := vsPrivate
        else if wd = 'protected' then
          vis := vsProtected
        else if wd = 'public' then
          vis := vsPublic
        else
          vis := vsPublished;
        classVars := false;
        consumeToken;
        continue;
      end;
      if wd = 'strict' then
      begin
        consumeToken;
        if not isIdentifierNamed('private') and not isIdentifierNamed('protected') then
        begin
          diagError(tok.loc, 'expected ''private'' or ''protected'' after ''strict''');
          failed := true;
          break;
        end;
        if isIdentifierNamed('private') then
          vis := vsStrictPrivate
        else
          vis := vsStrictProtected;
        classVars := false;
        consumeToken;
        continue;
      end;
      if classVars then { class var: static storage, not a field }
      begin
        if not parseClassVarNames(members, vis) then
        begin
          failed := true;
          break;
        end;
        continue;
      end;
      diagError(tok.loc, 'a ' + kindStr + ' cannot contain fields');
      failed := true;
      break;
    end;
    classVars := false; { (anything else ends a class var section) }
    if tok.kind = tkKwVar then
    begin
      diagError(tok.loc, 'a ' + kindStr + ' cannot contain fields');
      failed := true;
      break;
    end;
    if tok.kind in [tkKwConstructor, tkKwDestructor] then
    begin
      diagError(tok.loc, 'constructors and destructors in ' + kindStr +
                's are not supported yet');
      failed := true;
      break;
    end;
    if tok.kind in [tkKwProcedure, tkKwFunction] then
    begin
      m := parseMethodHeadingR(true, false);
      if m = nil then
      begin
        failed := true;
        break;
      end;
      m^.vis := vis;
      listAdd(members, m);
      continue;
    end;
    if tok.kind = tkKwClass then
    begin
      consumeToken;
      if tryConsume(tkKwVar) then { class variables follow }
      begin
        classVars := true;
        continue;
      end;
      if not (tok.kind in [tkKwProcedure, tkKwFunction]) then
      begin
        diagError(tok.loc, 'expected ''procedure'', ''function'' or ''var'' after ''class''');
        failed := true;
        break;
      end;
      m := parseMethodHeadingR(true, true);
      if m = nil then
      begin
        failed := true;
        break;
      end;
      m^.isClassMethod := true;
      m^.vis := vis;
      listAdd(members, m);
      continue;
    end;
    if tok.kind = tkKwProperty then
    begin
      m := parsePropertyDecl;
      if m = nil then
      begin
        failed := true;
        break;
      end;
      hf := 0;
      hm := nil;
      while parseSeparatedHint(hf, hm) do
        ;
      addHints(m, hf, hm);
      m^.vis := vis;
      listAdd(members, m);
      continue;
    end;
    if tok.kind = tkKwConst then
    begin
      listInit(consts);
      parseConstPart(consts, true);
      for i := 0 to consts.count - 1 do
      begin
        m := PDecl(listGet(consts, i));
        if m^.kind = dkVar then
        begin
          diagErrorR(m^.loc, 'typed constants in ' + kindStr +
                     's are not supported yet',
                     identRange(m^.ident));
          continue;
        end;
        m^.vis := vis;
        listAdd(members, m);
      end;
      continue;
    end;
    diagError(tok.loc, 'expected a method, property or constant declaration, or ''end''');
    failed := true;
    break;
  end;
  if failed then
  begin
    skipUntil([tkKwEnd]);
    tryConsume(tkKwEnd);
    exit;
  end;
  if not expect(tkKwEnd, 'at end of ' + kindStr) then
  begin
    diagNote(helperLoc, 'to match this ''helper''');
    exit;
  end;
  ts := newTypeSpec(tsHelper, start, prevTokEnd);
  ts^.helperParent := parentName;
  ts^.helperFor := extended;
  ts^.helperMembers := members;
  ts^.helperIsRecord := isRecord;
  ts^.helperAnyType := lx.delphiMode;
  parseTypeHelper := ts;
end;

{ type = simpleType | ["packed"] (arrayType | recordType) . }
{ `union` is not reserved: it starts a type where a variant name or `end`
  follows it. }
function startsUnion: boolean;
begin
  startsUnion := (mode = lmObjFPC) and isIdentifierNamed('union') and
                 (peekKind in [tkIdentifier, tkKwEnd]);
end;

// union = "union" { variant ";" } "end" .
// variant = ident [ "(" identList ":" type { ";" identList ":" type } ")" ] .
// (objfpc.) The union is a record: the tag $tag (a byte, the number of the
// variant), then the fields of each variant in turn, named Variant$Field.
function parseUnionType(start: TLoc): PTypeSpec;
var
  unionLoc: TLoc;
  fixed, variants, names: TPtrList;
  vname, fid, tagId, byteId: TIdent;
  uv: PUnionVariant;
  fs, ts: PTypeSpec;
  f: PDecl;
  fl: PFieldList;
  first, i, j: longint;
  ok: boolean;
  spelling: string;
begin
  parseUnionType := nil;
  unionLoc := consumeToken; { 'union' }
  listInit(fixed);
  listInit(variants);
  tagId.name := intern('$tag');
  tagId.spelling := tagId.name;
  tagId.loc := unionLoc;
  byteId.name := intern('byte');
  byteId.spelling := byteId.name;
  byteId.loc := unionLoc;
  f := newDecl(dkField, tagId, unionLoc);
  f^.fieldSpec := namedSpec(byteId);
  listAdd(fixed, f);
  ok := true;
  while tok.kind = tkIdentifier do
  begin
    vname := makeIdentifier(tok);
    consumeToken;
    for i := 0 to variants.count - 1 do
      if PUnionVariant(listGet(variants, i))^.ident.name = vname.name then
      begin
        diagErrorR(vname.loc, 'duplicate union variant ''' +
                   nameStr(vname.spelling) + '''', identRange(vname));
        ok := false;
      end;
    first := fixed.count;
    if tryConsume(tkLParen) then
    begin
      while tok.kind = tkIdentifier do
      begin
        listInit(names);
        if not parseIdentList(names, 'field name') or
           not expect(tkColon, 'after field name') then
          exit;
        fs := parseType;
        if fs = nil then
          exit;
        for j := 0 to names.count - 1 do
        begin
          spelling := nameStr(vname.spelling) + '$' +
                      nameStr(PIdent(listGet(names, j))^.spelling);
          fid.name := intern(lowerStr(spelling));
          fid.spelling := intern(spelling);
          fid.loc := PIdent(listGet(names, j))^.loc;
          f := newDecl(dkField, fid, fid.loc);
          f^.fieldSpec := fs;
          listAdd(fixed, f);
        end;
        if not tryConsume(tkSemi) then
          break;
      end;
      if not expect(tkRParen, 'after the fields of a union variant') then
        exit;
    end;
    uv := PUnionVariant(arenaAlloc(sizeof(TUnionVariant)));
    uv^.ident := vname;
    uv^.firstField := first;
    uv^.numFields := fixed.count - first;
    listAdd(variants, uv);
    if not tryConsume(tkSemi) then
      break;
  end;
  if not expect(tkKwEnd, 'at end of union type') then
  begin
    diagNote(unionLoc, 'to match this ''union''');
    exit;
  end;
  if variants.count = 0 then
  begin
    diagError(unionLoc, 'a union needs at least one variant');
    exit;
  end;
  if variants.count > 255 then
  begin
    diagError(unionLoc, 'a union has at most 255 variants');
    exit;
  end;
  if not ok then
    exit;
  fl := PFieldList(arenaAlloc(sizeof(TFieldList)));
  fl^.fixed := fixed;
  fl^.variant := nil;
  ts := newTypeSpec(tsRecord, start, prevTokEnd);
  ts^.fields := fl;
  ts^.recPacked := false;
  ts^.recUnion := true;
  ts^.recVariants := variants;
  parseUnionType := ts;
end;

function parseTypeImpl: PTypeSpec;
var
  start: TLoc;
  isPacked, isFunction, isSet, isReference, scalable: boolean;
  elem, resultSpec, ts: PTypeSpec;
  n: PNode;
  maxLen: PNode;
  params: TPtrList;
  target: TIdent;
  cc: longint;
begin
  parseTypeImpl := nil;
  start := tok.loc;
  if startsSpecialize then { specialize TList<integer> }
    exit(parseSpecializeType);
  isPacked := tryConsume(tkKwPacked);
  { bitpacked array / record (Free Pascal; not reserved) }
  if not isPacked and (mode <> lmISO) and isIdentifierNamed('bitpacked') and
     (peekKind in [tkKwArray, tkKwRecord]) then
  begin
    consumeToken;
    if tok.kind = tkKwArray then
      ts := parseArrayType(start, false)
    else
      ts := parseRecordType(start, false);
    if (ts <> nil) and (ts^.kind = tsArray) then
      ts^.arrBitPacked := true
    else if (ts <> nil) and (ts^.kind = tsRecord) then
      ts^.recBitPacked := true
    else if (ts <> nil) and (ts^.kind = tsHelper) then
      diagError(start, 'a record helper cannot be packed');
    exit(ts);
  end;
  if not isPacked and (isAsyncWord('async') or startsIteratorType) then
    exit(parseAsyncType);
  { reference to procedure / function (objfpc; `reference` is not
    reserved): a closure, which may outlive the routine it is made in }
  isReference := false;
  { vector[N] of T (p3's own, like async: not reserved) }
  if not isPacked and (mode <> lmISO) and
     isIdentifierNamed('vector') and (peekKind = tkLSquare) then
  begin
    consumeToken; { vector }
    consumeToken; { [ }
    { vector[*] of T, vector[*N] of T: scalable (SVE); N the least lanes }
    scalable := false;
    if tok.kind = tkStar then
    begin
      consumeToken;
      scalable := true;
    end;
    n := nil;
    if not (scalable and (tok.kind = tkRSquare)) then
    begin
      n := parseExpression;
      if n = nil then
        exit;
    end;
    if not expect(tkRSquare, 'after the vector''s length') then
      exit;
    if not expect(tkKwOf, 'after the vector''s length') then
      exit;
    elem := parseType;
    if elem = nil then
      exit;
    ts := newTypeSpec(tsVector, start, prevTokEnd);
    ts^.vecSpec := elem;
    ts^.vecCount := n;
    ts^.vecScalable := scalable;
    exit(ts);
  end;
  if not isPacked and (mode = lmObjFPC) and isIdentifierNamed('reference') and
     (peekKind = tkKwTo) then
  begin
    consumeToken;
    consumeToken;
    if (tok.kind <> tkKwProcedure) and (tok.kind <> tkKwFunction) then
    begin
      diagError(tok.loc, 'expected ''procedure'' or ''function'' after ''reference to''');
      exit;
    end;
    isReference := true;
  end;
  if not isPacked and startsUnion then
    exit(parseUnionType(start));
  case tok.kind of
    tkKwArray:
      exit(parseArrayType(start, isPacked));
    tkKwRecord:
      exit(parseRecordType(start, isPacked));
    tkKwClass:
      if not isPacked then
        exit(parseClassType(start));
    tkKwInterface: { objfpc: an interface type }
      if not isPacked and (mode = lmObjFPC) then
        exit(parseInterfaceType(start));
    tkKwSet, tkKwFile:
      begin
        isSet := tok.kind = tkKwSet;
        consumeToken;
        { Turbo/FPC: file alone, an untyped file }
        if not isSet and (tok.kind <> tkKwOf) and (mode <> lmISO) then
        begin
          ts := newTypeSpec(tsFile, start, prevTokEnd);
          ts^.elemSpec := nil;
          exit(ts);
        end;
        if isSet then
        begin
          if not expect(tkKwOf, 'after ''set''') then
            exit;
          elem := parseSimpleType;
        end
        else
        begin
          if not expect(tkKwOf, 'after ''file''') then
            exit;
          elem := nestedType;
        end;
        if elem = nil then
          exit;
        if isSet then
          ts := newTypeSpec(tsSet, start, prevTokEnd)
        else
          ts := newTypeSpec(tsFile, start, prevTokEnd);
        ts^.elemSpec := elem;
        exit(ts);
      end;
    tkKwString:
      begin { string [ '[' N ']' ] }
        consumeToken;
        maxLen := nil;
        if tryConsume(tkLSquare) then
        begin
          maxLen := parseExpression;
          if (maxLen = nil) or not expect(tkRSquare, 'after string length') then
            exit;
        end;
        ts := newTypeSpec(tsString, start, prevTokEnd);
        ts^.maxLen := maxLen;
        ts^.isLong := (maxLen = nil) and lx.longStrings;
        exit(ts);
      end;
    tkKwProcedure, tkKwFunction:
      { procedural type (Turbo/FPC): procedure(params) / function(params): T }
      if not isPacked and (mode <> lmISO) then
      begin
        isFunction := tok.kind = tkKwFunction;
        consumeToken;
        listInit(params);
        if (tok.kind = tkLParen) and not parseFormalParams(params) then
          exit;
        resultSpec := nil;
        if isFunction then
        begin
          if not expect(tkColon, 'before the result type') then
            exit;
          resultSpec := parseTypeIdentifier('function result type');
          if resultSpec = nil then
            exit;
        end;
        ts := newTypeSpec(tsRoutine, start, prevTokEnd);
        ts^.rtIsFunction := isFunction;
        ts^.rtParams := params;
        ts^.rtResult := resultSpec;
        ts^.rtOfObject := false;
        ts^.rtReference := isReference;
        if (mode = lmObjFPC) and (tok.kind = tkKwOf) then { a method pointer }
        begin
          if isReference then
            diagError(tok.loc, 'a ''reference to'' type cannot be ''of object''');
          consumeToken;
          if not expect(tkKwObject, 'after ''of''') then
            exit;
          if not isReference then
            ts^.rtOfObject := true;
        end;
        { A calling convention:  procedure(x: integer) cdecl  or, after a
          semicolon,  procedure(x: integer); cdecl  (Turbo/FPC). }
        cc := ccDefault;
        while true do
        begin
          if callConvOfTok(tok) <> ccDefault then
            takeCallConv(cc)
          else if tok.kind = tkSemi then
          begin
            peekToken;
            if callConvOfTok(peekTok) = ccDefault then
              break;
            consumeToken;
            takeCallConv(cc);
          end
          else
            break;
        end;
        if isReference and (cc <> ccDefault) then
        begin
          diagError(start, 'a ''reference to'' type cannot have a calling convention');
          cc := ccDefault;
        end;
        ts^.rtCallConv := cc;
        exit(ts);
      end;
    tkCaret:
      if not isPacked then
      begin
        consumeToken;
        if not expectIdentifier(target, 'type name after ''^''') or
           not qualifyName(target) then
          exit;
        ts := newTypeSpec(tsPointer, start, prevTokEnd);
        ts^.tname := target;
        exit(ts);
      end;
  else
    ;
  end;
  if isPacked then
  begin
    diagError(tok.loc, '''packed'' must be followed by ''array'', ''record'' or ''set''');
    exit;
  end;
  { class is not reserved without classes: TFoo = class ... end }
  if isIdentifierNamed('class') and
     (peekKind in [tkLParen, tkIdentifier, tkKwEnd, tkKwProcedure,
                   tkKwFunction]) then
  begin
    diagErrorR(tok.loc, 'classes are an Object Pascal extension; use ' +
               '--mode=objfpc', tokenRange(tok));
    skipUntil([tkKwEnd]); { skip the class body }
    tryConsume(tkKwEnd);
    exit;
  end;
  parseTypeImpl := parseSimpleType;
end;

{ T? (objfpc), after a type's name: a class or interface reference that may
  be nil (Sema checks what it names). }
function nullableSuffix(ts: PTypeSpec): PTypeSpec;
begin
  if (ts <> nil) and lx.nullSafe then
    ts^.tsNullSafe := true;
  if (ts <> nil) and lx.nilPointers then
    ts^.tsNilPointers := true;
  if (ts <> nil) and (tok.kind = tkQuestion) and
     (ts^.kind in [tsNamed, tsSpecialize, tsPointer]) then
  begin
    consumeToken;
    ts^.tsNullable := true;
    ts^.e := prevTokEnd;
  end;
  nullableSuffix := ts;
end;

function parseType: PTypeSpec;
begin
  if not enterNesting then
    exit(nil);
  parseType := nullableSuffix(parseTypeImpl);
  nesting := nesting - 1;
end;

{ typeIdent (ISO requires these for parameters and function results) }
{ async [type] (objfpc; `async` is not reserved): a task type.
  iterator type: an iterator type. }
function parseAsyncType: PTypeSpec;
var
  start: TLoc;
  inner, ts: PTypeSpec;
begin
  parseAsyncType := nil;
  if isIdentifierNamed('iterator') then
  begin
    start := consumeToken; { iterator }
    inner := parseTypeIdentifier('the values'' type of an iterator');
    if inner = nil then
      exit;
    ts := newTypeSpec(tsAsync, start, prevTokEnd);
    ts^.asyncInner := inner;
    ts^.asyncIterator := true;
    exit(ts);
  end;
  start := consumeToken; { async }
  { async iterator T: an iterator whose body may await (iterator followed
    by a type; else it is a type's name, as before) }
  if isIdentifierNamed('iterator') and
     (peekKind in [tkIdentifier, tkKwString, tkLParen]) then
  begin
    consumeToken; { iterator }
    inner := parseTypeIdentifier('the values'' type of an iterator');
    if inner = nil then
      exit;
    ts := newTypeSpec(tsAsync, start, prevTokEnd);
    ts^.asyncInner := inner;
    ts^.asyncIterator := true;
    ts^.asyncIterAsync := true;
    exit(ts);
  end;
  inner := nil;
  if ((tok.kind in [tkIdentifier, tkKwString]) or
      ((tok.kind = tkLParen) and (mode = lmObjFPC))) and { (a tuple type) }
     not ((tok.kind = tkIdentifier) and isIdentifierNamed('async')) then
  begin
    inner := parseTypeIdentifier('the result type of a task');
    if inner = nil then
      exit;
  end;
  ts := newTypeSpec(tsAsync, start, prevTokEnd);
  ts^.asyncInner := inner;
  ts^.asyncIterator := false;
  parseAsyncType := ts;
end;

function parseTypeIdentifierImpl(const context: string): PTypeSpec; forward;

function parseTypeIdentifier(const context: string): PTypeSpec;
begin
  parseTypeIdentifier := nullableSuffix(parseTypeIdentifierImpl(context));
end;

function parseTypeIdentifierImpl(const context: string): PTypeSpec;
var
  ts: PTypeSpec;
  arr: TToken;
begin
  parseTypeIdentifierImpl := nil;
  if isAsyncWord('async') or startsIteratorType then
    exit(parseAsyncType);
  if tok.kind = tkKwString then
  begin
    { Turbo/FPC: string names a type here }
    ts := newTypeSpec(tsString, tok.loc, tokenEnd(tok));
    ts^.maxLen := nil;
    ts^.isLong := lx.longStrings;
    consumeToken;
    exit(ts);
  end;
  if startsSpecialize then { specialize TList<integer> }
    exit(parseSpecializeType);
  if tok.kind = tkIdentifier then
    exit(parseNamedType);
  { (integer, string): a tuple type (objfpc) }
  if (tok.kind = tkLParen) and (mode = lmObjFPC) and
     (context <> 'variant tag type') and
     (context <> 'the type a helper extends') then
    exit(parseTupleType(true));
  if (tok.kind = tkKwArray) and (context = 'parameter type') and (mode <> lmISO) and
     (peekKind = tkKwOf) then
  begin
    { Turbo/FPC: array of const, array of T }
    arr := tok;
    consumeToken;
    consumeToken;
    if tok.kind = tkKwConst then
    begin
      consumeToken;
      exit(newTypeSpec(tsArrayOfConst, arr.loc, prevTokEnd));
    end;
    ts := newTypeSpec(tsOpenArray, arr.loc, arr.loc);
    ts^.openSpec := parseTypeIdentifier('the elements of an open array');
    if ts^.openSpec = nil then
      exit;
    ts^.e := prevTokEnd;
    exit(ts);
  end;
  if (tok.kind in [tkKwArray, tkKwPacked]) and (context = 'parameter type') then
    unsupported('conformant array parameters are')
  else
    diagError(tok.loc, 'expected type name for ' + context +
                       ' (declare the type in a ''type'' section)');
end;

{ Tokens that can continue a constant expression after an identifier. }
function continuesConstExpr(k: TTokenKind): boolean; forward;

{ The longest name of a used unit that starts with first, whose next token is
  the one at `at` (peekAt), and has a '.' after it: u, and at the token after
  it. }
function findUnitName(first: PName; var at: longint; var u: PName): boolean;
var
  name: PName;
  t: TToken;
  i: longint;
  dot: boolean;
begin
  findUnitName := false;
  name := first;
  i := at;
  while true do
  begin
    peekAt(i, t);
    dot := t.kind = tkPeriod;
    if dot and lexIsUnitQualifier(lx, name) then
    begin
      findUnitName := true;
      at := i;
      u := name;
    end;
    if not dot or not lexIsUnitPrefix(lx, name) then
      exit;
    peekAt(i + 1, t);
    if t.kind <> tkIdentifier then
      exit;
    name := intern(nameStr(name) + '.' + nameStr(t.name));
    i := i + 2;
  end;
end;

{ A type name, qualified by enclosing classes (objfpc): TOuter.TInner. }
{ unit.name: name (a used unit's, if the program has no name of its own that
  hides it) followed by '.' and an identifier becomes one identifier whose name
  is "unit" #31 "name" (scopeLookup resolves it in that unit's interface) and
  whose spelling is "Unit.Name". False after a syntax error. }
function qualifyName(var name: TIdent): boolean;
var
  member: TIdent;
  first, u: PName;
  at: longint;
  spelling: string;
begin
  qualifyName := true;
  if tok.kind <> tkPeriod then
    exit;
  at := 0; { the token after the unit's name }
  if not findUnitName(name.name, at, u) then
  begin
    { System.SysUtils.name, whichever way the uses clause names the unit }
    if not isUnitScope(nameStr(name.name)) then
      exit;
    if peekKind <> tkIdentifier then
      exit;
    first := peekTok.name;
    at := 2;
    if not findUnitName(first, at, u) then
    begin
      if not lexIsUnitQualifier(lx, first) then
        exit;
      u := first; { (and no '.': an error) }
    end;
  end;
  if lexIsDeclaredByProgram(lx, name.name) then { (this may load the units) }
    exit;
  if at > 0 then
  begin
    spelling := nameStr(name.spelling);
    while at > 0 do
    begin
      consumeToken; { '.' }
      member := makeIdentifier(tok);
      spelling := spelling + '.' + nameStr(member.spelling);
      consumeToken;
      at := at - 2;
    end;
    name.name := u;
    name.spelling := intern(spelling);
    if tok.kind <> tkPeriod then
      exit(expect(tkPeriod, 'after the unit name'));
  end;
  consumeToken; { '.' }
  if not expectIdentifier(member, 'name after the unit name and ''.''') then
    exit(false);
  name.name := nameQualified(name.name, member.name);
  name.spelling := intern(nameStr(name.spelling) + '.' + nameStr(member.spelling));
end;

{ A type's name, whose first identifier is name: [unit.]name, qualified by
  the classes or records that enclose it (TOuter.TInner; they go to quals, of
  PIdent, outermost first, and name is the last one). Everything that takes
  such a name reads it here. False after a syntax error. }
function qualifyTypeName(var name: TIdent; var quals: TPtrList): boolean;
begin
  if not qualifyName(name) then
    exit(false);
  while (mode <> lmISO) and (tok.kind = tkPeriod) and (peekKind = tkIdentifier) do
  begin
    consumeToken; { '.' }
    listAdd(quals, newIdent(name));
    name := makeIdentifier(tok);
    consumeToken;
  end;
  qualifyTypeName := true;
end;

function parseNamedType: PTypeSpec;
var
  name, id: TIdent;
  unitPart, member: PName;
  start: TLoc;
  quals, typeArgs: TPtrList;
  ts: PTypeSpec;
  first, n, lo, hi: PNode;
  i: longint;
begin
  parseNamedType := nil;
  name := makeIdentifier(tok);
  start := consumeToken;
  listInit(quals);
  if not qualifyTypeName(name, quals) then
    exit;
  { TArray<T>, as in Delphi (the other generics need 'specialize') }
  if (mode = lmObjFPC) and (quals.count = 0) and (tok.kind = tkLess) then
    if nameEquals(name.name, 'tarray') then
    begin
      listInit(typeArgs);
      if not parseTypeArgs(typeArgs) then
        exit;
      ts := newTypeSpec(tsSpecialize, start, prevTokEnd);
      ts^.spName := name;
      ts^.spArgs := typeArgs;
      exit(ts);
    end;
  { a subrange whose first bound is a qualified constant (Unit.Lo..Unit.Hi,
    TColor.Green..TColor.Blue, TFoo.C + 1..9) }
  if continuesConstExpr(tok.kind) and
     ((quals.count > 0) or nameSplitQualified(name.name, unitPart, member)) then
  begin
    if quals.count = 0 then
      id := name
    else
      id := PIdent(listGet(quals, 0))^;
    first := nameRef(id);
    for i := 1 to quals.count do
    begin
      if i < quals.count then
        id := PIdent(listGet(quals, i))^
      else
        id := name;
      n := newNode(nkField, start, identRange(id).e);
      n^.base := first;
      n^.fieldName := id;
      first := n;
    end;
    lo := parseSimpleExpressionFrom(first);
    if (lo = nil) or not expect(tkDotdot, 'in subrange type') then
      exit;
    hi := parseSimpleExpression;
    if hi = nil then
      exit;
    ts := newTypeSpec(tsSubrange, start, prevTokEnd);
    ts^.lo := lo;
    ts^.hi := hi;
    exit(ts);
  end;
  if quals.count = 0 then
    exit(namedSpec(name));
  ts := newTypeSpec(tsNamed, start, prevTokEnd);
  ts^.tname := name;
  ts^.tquals := quals;
  parseNamedType := ts;
end;

function continuesConstExpr(k: TTokenKind): boolean;
begin
  continuesConstExpr := k in [tkDotdot, tkPlus, tkMinus, tkStar, tkKwDiv,
                              tkKwMod];
end;

{ enumType = "(" enumValue [ "," enumValue ]... ")" .
  enumValue = ident [ ( "=" | ":=" ) constExpr ] .  (the number: tp, objfpc)
  From the current token to the ")", after the values in names (which have no
  numbers). }
function parseEnumValues(start: TLoc; scoped: boolean; var names: TPtrList): PTypeSpec;
var
  numbers: TPtrList;
  listed, numbered: boolean;
  name: TIdent;
  number: PNode;
  es: PTypeSpec;
  i: longint;
begin
  parseEnumValues := nil;
  listInit(numbers);
  for i := 1 to names.count do
    listAdd(numbers, nil);
  numbered := false;
  repeat
    listed := expectIdentifier(name, 'enumeration value name');
    if not listed then
      break;
    listAdd(names, newIdent(name));
    number := nil;
    if tok.kind in [tkEqual, tkColonEqual] then
    begin
      if mode = lmISO then
        diagErrorR(tok.loc, 'the number of an enumeration value is a Turbo/Free Pascal ' +
                   'extension; use --mode=tp', tokenRange(tok));
      consumeToken;
      number := parseExpression;
      listed := number <> nil;
      numbered := true;
    end;
    listAdd(numbers, number);
  until not listed or not tryConsume(tkComma);
  if not scoped then
    for i := 0 to names.count - 1 do
      declareName(PIdent(listGet(names, i))^);
  if not listed then
    exit;
  if not expect(tkRParen, 'after enumeration values') then
    exit;
  es := newTypeSpec(tsEnum, start, prevTokEnd);
  es^.enumNames := names;
  es^.enumScoped := scoped;
  listInit(es^.enumNumbers);
  if numbered then
    es^.enumNumbers := numbers;
  es^.enumTuple := nil;
  parseEnumValues := es;
end;

{ tupleType = "(" element ( "," element )* ")" .  (objfpc)
  element = [ ident ":" ] type .
  A list of names only is an enumeration, unless always (where a type must
  be named: a result or parameter type); with two names or more it carries
  the tuple type it is if Sema finds that all of them name types. }
function parseTupleType(always: boolean): PTypeSpec;
var
  start: TLoc;
  scoped, bare: boolean;
  names, elNames, elSpecs: TPtrList;
  name: TIdent;
  spec, tt, es: PTypeSpec;
  i: longint;
begin
  parseTupleType := nil;
  start := tok.loc;
  scoped := lx.scopedEnums;
  consumeToken; { '(' }
  listInit(names);
  listInit(elNames);
  listInit(elSpecs);
  bare := true;
  repeat
    if bare and not always and (tok.kind = tkIdentifier) and
       (peekKind in [tkEqual, tkColonEqual]) then { (a, b = 5) }
      exit(parseEnumValues(start, scoped, names));
    name := noIdent;
    if (tok.kind = tkIdentifier) and (peekKind = tkColon) then
    begin
      name := makeIdentifier(tok);
      consumeToken;
      consumeToken;
      bare := false;
      spec := parseType;
    end
    else if (tok.kind = tkIdentifier) and (peekKind in [tkComma, tkRParen]) then
    begin
      name := makeIdentifier(tok);
      consumeToken;
      listAdd(names, newIdent(name));
      spec := namedSpec(name);
      name := noIdent;
    end
    else if bare and not always and
            not (tok.kind in [tkIdentifier, tkCaret, tkLParen, tkKwArray,
                              tkKwString, tkKwSet, tkKwRecord, tkKwPacked,
                              tkKwProcedure, tkKwFunction, tkKwFile]) then
    begin
      diagError(tok.loc, 'expected enumeration value name');
      exit;
    end
    else
    begin
      bare := false;
      spec := parseType;
    end;
    if spec = nil then
      exit;
    listAdd(elNames, newIdent(name));
    listAdd(elSpecs, spec);
  until not tryConsume(tkComma);
  bare := bare and not always;
  if bare and not scoped then
    for i := 0 to names.count - 1 do
      declareName(PIdent(listGet(names, i))^);
  if bare then
  begin
    if not expect(tkRParen, 'after enumeration values') then
      exit;
  end
  else if not expect(tkRParen, 'after the elements of a tuple type') then
    exit;
  if not bare and (elSpecs.count < 2) then
  begin
    diagErrorR(start, 'a tuple type has two elements or more',
               makeRange(start, prevTokEnd));
    exit;
  end;
  tt := nil;
  if elSpecs.count >= 2 then
  begin
    tt := newTypeSpec(tsTuple, start, prevTokEnd);
    tt^.tupNames := elNames;
    tt^.tupSpecs := elSpecs;
  end;
  if not bare then
    exit(tt);
  es := newTypeSpec(tsEnum, start, prevTokEnd);
  es^.enumNames := names;
  es^.enumScoped := scoped;
  listInit(es^.enumNumbers);
  es^.enumTuple := tt;
  parseTupleType := es;
end;

{ simpleType = typeIdent | enumType | constExpr ".." constExpr . }
function parseSimpleType: PTypeSpec;
var
  start: TLoc;
  names: TPtrList;
  ts: PTypeSpec;
  lo, hi: PNode;
  scoped: boolean;
begin
  parseSimpleType := nil;
  start := tok.loc;
  if (tok.kind = tkLParen) and (mode = lmObjFPC) then
    exit(parseTupleType(false));
  if tok.kind = tkLParen then
  begin
    scoped := lx.scopedEnums; { $scopedenums on: TColor.Red only }
    consumeToken;
    listInit(names);
    exit(parseEnumValues(start, scoped, names));
  end;
  if (tok.kind = tkIdentifier) and not continuesConstExpr(peekKind) then
    exit(parseNamedType);
  if not (tok.kind in [tkIdentifier, tkIntegerLiteral, tkStringLiteral,
                       tkPlus, tkMinus]) then
  begin
    diagError(tok.loc, 'expected type');
    exit;
  end;
  { subrange: constant bounds (constant expressions in --mode=tp; Sema
    enforces the ISO form) }
  lo := parseSimpleExpression;
  if lo = nil then
    exit;
  if not expect(tkDotdot, 'in subrange type') then
    exit;
  hi := parseSimpleExpression;
  if hi = nil then
    exit;
  ts := newTypeSpec(tsSubrange, start, prevTokEnd);
  ts^.lo := lo;
  ts^.hi := hi;
  parseSimpleType := ts;
end;

// arrayType = "array" "[" simpleType { "," simpleType } "]" "of" type .
function parseArrayType(start: TLoc; packed_: boolean): PTypeSpec;
var
  lbrack: TLoc;
  indexes: TPtrList;
  idx, elem, ts: PTypeSpec;
begin
  parseArrayType := nil;
  consumeToken; { 'array' }
  if (tok.kind = tkKwOf) and (mode <> lmISO) then { Turbo/FPC: a dynamic array }
  begin
    consumeToken;
    elem := parseType;
    if elem = nil then
      exit;
    ts := newTypeSpec(tsDynArray, start, prevTokEnd);
    ts^.dynSpec := elem;
    exit(ts);
  end;
  lbrack := tok.loc;
  if not expect(tkLSquare, 'after ''array''') then
    exit;
  listInit(indexes);
  repeat
    idx := parseSimpleType;
    if idx = nil then
      exit;
    listAdd(indexes, idx);
  until not tryConsume(tkComma);
  if not expect(tkRSquare, 'after array index types') then
  begin
    diagNote(lbrack, 'to match this ''[''');
    exit;
  end;
  if not expect(tkKwOf, 'after array index types') then
    exit;
  elem := parseType;
  if elem = nil then
    exit;
  ts := newTypeSpec(tsArray, start, prevTokEnd);
  ts^.indexes := indexes;
  ts^.element := elem;
  ts^.arrPacked := packed_;
  parseArrayType := ts;
end;

{ (asserts: where a record's body takes static asserts, else nil) }
function parseFieldList(close: TTokenKind; asserts: PPtrList): PFieldList; forward;
function parseVariantPart(close: TTokenKind): PVariantPart; forward;

// advancedRecord = "record" { visibility | "var" | identList ":" type ";"
//                   | methodHeading | "class" methodHeading
//                   | "class" operatorHeading | property }
//                  [ variantPart ] "end" .
// (objfpc, $modeswitch advancedrecords). Visibility: private, public,
// strict private. Fields cannot follow a method or property in the same
// section (as in Free Pascal).
function parseAdvancedRecord(start, recordLoc: TLoc; packed_: boolean): PTypeSpec;
var
  hf: longint;
  hm: PName;
  fixed, members, names: TPtrList;
  vp: PVariantPart;
  vis: TVisibility;
  afterMethods, failed, classVars, ownedField: boolean;
  wd: string;
  ts: PTypeSpec;
  f, m: PDecl;
  i: longint;
  fl: PFieldList;
  pending: TPtrList;
  fixedStart, memberStart: longint;
  asserts: TPtrList;

  { the pending attributes go to what was added since they were read }
  procedure flushAttrs;
  var
    copy: TPtrList;
  begin
    if pending.count = 0 then
      exit;
    if (fixed.count <= fixedStart) and (members.count <= memberStart) then
      exit;
    copy := pending; { (attachAttributes empties what it is given) }
    attachAttributes(copy, fixed, fixedStart);
    attachAttributes(pending, members, memberStart);
  end;

  procedure addMember(d: PDecl);
  begin
    d^.vis := vis;
    listAdd(members, d);
    afterMethods := true;
    classVars := false;
  end;

begin
  parseAdvancedRecord := nil;
  listInit(asserts);
  listInit(fixed);
  listInit(members);
  vp := nil;
  vis := vsPublic;
  afterMethods := false;
  classVars := false;
  failed := false;
  listInit(pending);
  fixedStart := 0;
  memberStart := 0;
  while (tok.kind <> tkKwEnd) and (tok.kind <> tkEof) and not diagShouldStop do
  begin
    flushAttrs;
    if tok.kind = tkLSquare then
    begin
      if pending.count = 0 then
      begin
        fixedStart := fixed.count;
        memberStart := members.count;
      end;
      if not parseAttributes(pending) then
      begin
        failed := true;
        break;
      end;
      continue;
    end;
    if startsStaticAssert then
    begin
      parseMemberAsserts(asserts);
      continue;
    end;
    if startsGeneric then { generic function M<T>(...) }
    begin
      m := parseGenericMethodHeading(true);
      if m = nil then
      begin
        failed := true;
        break;
      end;
      addMember(m);
      continue;
    end;
    if tok.kind = tkIdentifier then
    begin
      wd := nameStr(tok.name);
      if (wd = 'private') or (wd = 'public') then
      begin
        if wd = 'private' then
          vis := vsPrivate
        else
          vis := vsPublic;
        afterMethods := false;
        classVars := false;
        consumeToken;
        continue;
      end;
      if (wd = 'protected') or (wd = 'published') then
      begin
        diagError(tok.loc, '''' + wd + ''' sections are not allowed in records');
        failed := true;
        break;
      end;
      if wd = 'strict' then
      begin
        consumeToken;
        if not isIdentifierNamed('private') then
        begin
          diagError(tok.loc, 'expected ''private'' after ''strict'' (records have ' +
                    'no protected members)');
          failed := true;
          break;
        end;
        consumeToken;
        vis := vsStrictPrivate;
        afterMethods := false;
        classVars := false;
        continue;
      end;
      if classVars then { class var: static storage, not a field }
      begin
        if not parseClassVarNames(members, vis) then
        begin
          failed := true;
          break;
        end;
        continue;
      end;
      if afterMethods then
      begin
        diagError(tok.loc, 'fields cannot follow a method or property; start a ' +
                  'new visibility section or ''var'' first');
        failed := true;
        break;
      end;
      listInit(names);
      if not parseIdentList(names, 'field name') or
         not expect(tkColon, 'after field name') then
      begin
        failed := true;
        break;
      end;
      ts := parseType;
      if ts = nil then
      begin
        failed := true;
        break;
      end;
      rejectAutoFreeField;
      ownedField := false; { F: TFoo owned: freed with the record }
      if isIdentifierNamed('owned') then
      begin
        consumeToken;
        ownedField := true;
      end;
      parseHints(hf, hm);
      for i := 0 to names.count - 1 do
      begin
        f := newDecl(dkField, PIdent(listGet(names, i))^, PIdent(listGet(names, i))^.loc);
        f^.fieldSpec := ts;
        f^.vis := vis;
        f^.isOwned := ownedField;
        addHints(f, hf, hm);
        listAdd(fixed, f);
      end;
      if not tryConsume(tkSemi) and (tok.kind <> tkKwEnd) then
      begin
        expect(tkSemi, 'after field declaration');
        failed := true;
        break;
      end;
      continue;
    end;
    classVars := false; { (anything else ends a class var section) }
    if tryConsume(tkKwVar) then
    begin
      afterMethods := false;
      continue;
    end;
    if tok.kind = tkKwCase then
    begin
      vp := parseVariantPart(tkKwEnd);
      if vp = nil then
        failed := true
      else
        tryConsume(tkSemi);
      parseMemberAsserts(asserts);
      break; { the variant part is last }
    end;
    if tok.kind = tkKwDestructor then
    begin
      diagError(tok.loc, 'a record cannot have a destructor');
      failed := true;
      break;
    end;
    if tok.kind in [tkKwProcedure, tkKwFunction, tkKwConstructor] then
    begin
      m := parseMethodHeadingR(true, false);
      if m = nil then
      begin
        failed := true;
        break;
      end;
      addMember(m);
      continue;
    end;
    if tok.kind = tkKwProperty then
    begin
      m := parsePropertyDecl;
      if m = nil then
      begin
        failed := true;
        break;
      end;
      hf := 0;
      hm := nil;
      while parseSeparatedHint(hf, hm) do
        ;
      addHints(m, hf, hm);
      addMember(m);
      continue;
    end;
    if tok.kind = tkKwClass then
    begin
      consumeToken;
      if isIdentifierNamed('operator') then
      begin
        m := parseOperatorHeading;
        if m = nil then
        begin
          failed := true;
          break;
        end;
        addMember(m);
        continue;
      end;
      if tok.kind in [tkKwProcedure, tkKwFunction] then
      begin
        m := parseMethodHeadingR(true, true);
        if m = nil then
        begin
          failed := true;
          break;
        end;
        m^.isClassMethod := true;
        addMember(m);
        continue;
      end;
      if tok.kind in [tkKwConstructor, tkKwDestructor] then
      begin
        m := parseClassInitHeading;
        if m = nil then
        begin
          failed := true;
          break;
        end;
        addMember(m);
        continue;
      end;
      if tok.kind = tkKwProperty then { class property P: T read ... }
      begin
        m := parsePropertyDecl;
        if m = nil then
        begin
          failed := true;
          break;
        end;
        hf := 0;
        hm := nil;
        while parseSeparatedHint(hf, hm) do
          ;
        addHints(m, hf, hm);
        m^.propIsClass := true;
        addMember(m);
        continue;
      end;
      if tryConsume(tkKwVar) then { class variables follow }
      begin
        classVars := true;
        afterMethods := false;
        continue;
      end;
      diagError(tok.loc, 'expected ''procedure'', ''function'', ''constructor'', ' +
                '''destructor'', ''property'', ''operator'' or ''var'' after ''class''');
      failed := true;
      break;
    end;
    if tok.kind in [tkKwType, tkKwConst] then { nested declarations }
    begin
      listInit(names);
      if tok.kind = tkKwConst then
        parseConstPart(names, true)
      else
        parseTypePart(names, true);
      for i := 0 to names.count - 1 do
      begin
        m := PDecl(listGet(names, i));
        if m^.kind = dkVar then
        begin
          diagErrorR(m^.loc, 'typed constants in records are not supported yet',
                     identRange(m^.ident));
          continue;
        end;
        addMember(m);
      end;
      continue;
    end;
    diagError(tok.loc,
              'expected a field, method or property declaration, or ''end''');
    failed := true;
    break;
  end;
  if failed then
  begin
    skipUntil([tkKwEnd]);
    tryConsume(tkKwEnd);
    exit;
  end;
  flushAttrs;
  if pending.count > 0 then
  begin
    diagError(tok.loc, 'attributes without a declaration after them');
    skipUntil([tkKwEnd]);
    tryConsume(tkKwEnd);
    exit;
  end;
  if not expect(tkKwEnd, 'at end of record type') then
  begin
    diagNote(recordLoc, 'to match this ''record''');
    exit;
  end;
  fl := PFieldList(arenaAlloc(sizeof(TFieldList)));
  fl^.fixed := fixed;
  fl^.variant := vp;
  ts := newTypeSpec(tsRecord, start, prevTokEnd);
  ts^.fields := fl;
  ts^.recPacked := packed_;
  ts^.recMembers := members;
  ts^.recUnion := false;
  ts^.recAsserts := asserts;
  parseAdvancedRecord := ts;
end;

{ recordType = "record" fieldList "end" . }
function parseRecordTypeBody(start: TLoc; packed_: boolean): PTypeSpec;
var
  recordLoc: TLoc;
  fields: PFieldList;
  ts: PTypeSpec;
  readOnly: boolean;
  moveOnly: boolean;
  asserts: TPtrList;
begin
  parseRecordTypeBody := nil;
  recordLoc := consumeToken; { 'record' }
  { record helper for T (objfpc): `helper` followed by `for` or `(` cannot
    begin a field }
  if isIdentifierNamed('helper') and (peekKind in [tkKwFor, tkLParen]) then
  begin
    if packed_ then
      diagError(start, 'a record helper cannot be packed');
    exit(parseTypeHelper(recordLoc, true));
  end;
  { record readonly / moveonly ... (not reserved: a field may be called
    readonly or moveonly) }
  readOnly := false;
  moveOnly := false;
  while (mode <> lmISO) and not (peekKind in [tkColon, tkComma]) do
  begin
    if (not readOnly) and isIdentifierNamed('readonly') then
      readOnly := true
    else if (not moveOnly) and isIdentifierNamed('moveonly') then
      moveOnly := true
    else
      break;
    consumeToken;
  end;
  if (mode = lmObjFPC) and lx.advancedRecords then
  begin
    ts := parseAdvancedRecord(start, recordLoc, packed_);
    if (ts <> nil) and (ts^.kind = tsRecord) then
    begin
      ts^.recReadOnly := readOnly;
      ts^.recMoveOnly := moveOnly;
    end;
    exit(ts);
  end;
  listInit(asserts);
  fields := parseFieldList(tkKwEnd, @asserts);
  if fields = nil then
  begin
    if recordBodySkipped then { (methods without the mode switch) }
      tryConsume(tkKwEnd);
    recordBodySkipped := false;
    exit;
  end;
  if not expect(tkKwEnd, 'at end of record type') then
  begin
    diagNote(recordLoc, 'to match this ''record''');
    exit;
  end;
  ts := newTypeSpec(tsRecord, start, prevTokEnd);
  ts^.fields := fields;
  ts^.recPacked := packed_;
  ts^.recReadOnly := readOnly;
  ts^.recMoveOnly := moveOnly;
  ts^.recUnion := false;
  ts^.recAsserts := asserts;
  parseRecordTypeBody := ts;
end;

function parseRecordType(start: TLoc; packed_: boolean): PTypeSpec;
var
  pack: longint;
  ts: PTypeSpec;
begin
  pack := lx.packRecords; { $packrecords N here }
  ts := parseRecordTypeBody(start, packed_);
  if (ts <> nil) and (ts^.kind = tsRecord) then
    ts^.recPackRecords := pack;
  parseRecordType := ts;
end;

// fieldList = [ identList ":" type { ";" identList ":" type } ]
// [ ";" variantPart ] [ ";" ] .
function parseFieldList(close: TTokenKind; asserts: PPtrList): PFieldList;
var
  hf: longint;
  hm: PName;
  fixed, names, pending: TPtrList;
  ts: PTypeSpec;
  vp: PVariantPart;
  fl: PFieldList;
  f: PDecl;
  i, j: longint;
  ownedField: boolean;
begin
  parseFieldList := nil;
  listInit(fixed);
  listInit(pending);
  while ((tok.kind = tkIdentifier) or (tok.kind = tkLSquare)) and not diagShouldStop do
  begin
    if (asserts <> nil) and startsStaticAssert then
    begin
      parseMemberAsserts(asserts^);
      continue;
    end;
    if not parseAttributes(pending) then
      exit;
    if tok.kind <> tkIdentifier then
    begin
      diagError(tok.loc, 'expected a field name after the attributes');
      exit;
    end;
    listInit(names);
    if not parseIdentList(names, 'field name') or
       not expect(tkColon, 'after field name') then
      exit;
    ts := parseType;
    if ts = nil then
      exit;
    rejectAutoFreeField;
    ownedField := false; { F: TFoo owned: freed with the record }
    if isIdentifierNamed('owned') then
    begin
      if close <> tkKwEnd then { (the fields of a variant overlap) }
        diagError(tok.loc, '''owned'' fields are not allowed in the variant ' +
                  'part of a record')
      else
        ownedField := true;
      consumeToken;
    end;
    parseHints(hf, hm);
    for i := 0 to names.count - 1 do
    begin
      f := newDecl(dkField, PIdent(listGet(names, i))^, PIdent(listGet(names, i))^.loc);
      f^.fieldSpec := ts;
      f^.isOwned := ownedField;
      addHints(f, hf, hm);
      for j := 0 to pending.count - 1 do
        listAdd(f^.attrs, listGet(pending, j));
      listAdd(fixed, f);
    end;
    listClear(pending);
    if not tryConsume(tkSemi) then
      break;
  end;

  vp := nil;
  if tok.kind = tkKwCase then
  begin
    vp := parseVariantPart(close);
    if vp = nil then
      exit;
    tryConsume(tkSemi);
  end;
  if asserts <> nil then { (after the variant part) }
    parseMemberAsserts(asserts^);

  if tok.kind <> close then
  begin
    if (mode = lmObjFPC) and (close = tkKwEnd) and
       (tok.kind in [tkKwProcedure, tkKwFunction, tkKwConstructor,
                     tkKwDestructor, tkKwProperty, tkKwClass]) then
    begin
      diagError(tok.loc, 'methods and properties in records need ' +
                '{$modeswitch advancedrecords}');
      skipUntil([tkKwEnd]); { the record's end: continue after it }
      recordBodySkipped := true;
      exit;
    end;
    diagError(tok.loc, 'expected field name, ''case'' or ' + describe(close) +
                       ' in record');
    exit;
  end;
  fl := PFieldList(arenaAlloc(sizeof(TFieldList)));
  fl^.fixed := fixed;
  fl^.variant := vp;
  parseFieldList := fl;
end;

// variantPart = "case" [ ident ":" ] typeIdent "of" variant { ";" variant } .
// variant     = caseLabel { "," caseLabel } ":" "(" fieldList ")" .
function parseVariantPart(close: TTokenKind): PVariantPart;
var
  vp: PVariantPart;
  first: TIdent;
  tagTS: PTypeSpec;
  labels: TPtrList;
  l: PCaseLabel;
  lparen: TLoc;
  fields: PFieldList;
  v: PVariant;
begin
  parseVariantPart := nil;
  vp := PVariantPart(arenaAlloc(sizeof(TVariantPart)));
  listInit(vp^.variants);
  vp^.caseLoc := consumeToken; { 'case' }
  if not expectIdentifier(first, 'variant tag or tag type after ''case''') then
    exit;
  if tryConsume(tkColon) then
  begin
    tagTS := parseTypeIdentifier('variant tag type');
    if tagTS = nil then
      exit;
    vp^.tag := newDecl(dkField, first, first.loc);
    vp^.tag^.fieldSpec := tagTS;
    vp^.tagSpec := tagTS;
  end
  else
    vp^.tagSpec := namedSpec(first);
  if not expect(tkKwOf, 'after variant tag') then
    exit;

  while (tok.kind <> close) and (tok.kind <> tkEof) and not startsStaticAssert do
  begin
    listInit(labels);
    repeat
      l := parseCaseLabel(false);
      if l = nil then
        exit;
      listAdd(labels, l);
    until not tryConsume(tkComma);
    if not expect(tkColon, 'after variant label') then
      exit;
    lparen := tok.loc;
    if not expect(tkLParen, 'before variant fields') then
      exit;
    fields := parseFieldList(tkRParen, nil);
    if fields = nil then
      exit;
    if not expect(tkRParen, 'after variant fields') then
    begin
      diagNote(lparen, 'to match this ''(''');
      exit;
    end;
    v := PVariant(arenaAlloc(sizeof(TVariant)));
    v^.labels := labels;
    v^.fields := fields;
    listAdd(vp^.variants, v);
    if not tryConsume(tkSemi) then
      break;
  end;
  if vp^.variants.count = 0 then
  begin
    diagError(tok.loc, 'expected at least one variant');
    exit;
  end;
  parseVariantPart := vp;
end;

{ --- Statements --- }

function emptyStmt(loc: TLoc): PNode;
begin
  emptyStmt := newNode(nkEmpty, loc, loc);
end;

{ At invariant E or decreases E (Turbo/FPC modes; not reserved: a declared
  name of that spelling keeps its meaning). }
function atLoopClause: boolean;
var
  w: string;
begin
  atLoopClause := false;
  if mode = lmISO then
    exit;
  if isIdentifierNamed('invariant') then
    w := 'invariant'
  else if isIdentifierNamed('decreases') then
    w := 'decreases'
  else
    exit;
  atLoopClause := not lexIsDeclared(lx, intern(w)) and
                  not (peekKind in [tkColonEqual, tkPeriod, tkLSquare, tkCaret,
                                    tkSemi, tkKwEnd, tkColon]);
end;

{ The clauses at the start of a loop's body, as statements. }
procedure parseLoopClauses(var body: TPtrList; loop: longint);
var
  isDecreases, ended: boolean;
  loc: TLoc;
  e, n: PNode;
  id: TIdent;
  args, noTypeArgs: TPtrList;
begin
  while atLoopClause do
  begin
    isDecreases := isIdentifierNamed('decreases');
    loc := consumeToken;
    inEnsures := not isDecreases; { (old) }
    e := parseExpression;
    inEnsures := false;
    ended := false;
    if e <> nil then
      ended := tryConsume(tkSemi) or (tok.kind in [tkKwEnd, tkKwUntil]);
    if not ended then
    begin
      if e <> nil then
      begin
        if isDecreases then
          expect(tkSemi, 'after the ''decreases'' clause')
        else
          expect(tkSemi, 'after the ''invariant'' clause');
      end;
      skipUntil([tkSemi, tkKwEnd, tkKwUntil]);
      tryConsume(tkSemi);
      continue;
    end;
    if isDecreases and (loop = loopFor) then
    begin
      diagError(loc, '''decreases'' is for ''while'' and ''repeat'': a ' +
                     '''for'' loop always ends');
      continue;
    end;
    if isDecreases then
    begin
      id.name := intern('contract.decreases');
      id.spelling := intern('decreases');
    end
    else
    begin
      id.name := intern('contract.invariant');
      id.spelling := intern('invariant');
    end;
    id.loc := loc;
    listInit(args);
    listAdd(args, e);
    listInit(noTypeArgs);
    n := newNode(nkProcCall, loc, prevTokEnd);
    n^.callee := id;
    n^.args := args;
    n^.hasParens := false;
    n^.typeArgs := noTypeArgs;
    listAdd(body, n);
  end;
end;

function parseCompoundStmt: PNode;
var
  loop: longint;
  beginLoc, endLoc: TLoc;
  body: TPtrList;
  n: PNode;
begin
  beginLoc := consumeToken; { 'begin' }
  listInit(body);
  loop := atLoopBody;
  atLoopBody := loopNone;
  if loop <> loopNone then
    parseLoopClauses(body, loop);
  parseStatementSequence(body, tkKwEnd, beginLoc, 'begin');
  endLoc := tokenEnd(tok);
  tryConsume(tkKwEnd);
  n := newNode(nkCompound, beginLoc, endLoc);
  n^.stmts := body;
  parseCompoundStmt := n;
end;

{ defer statement (objfpc; the word is not reserved): runs when the
  statement sequence it is in ends, however it ends (the end, exit, break,
  continue, an exception), after the statements that follow it have run and
  before the variables declared before it are released; several, last
  first. It is the try-finally it is written as: "defer S; rest" is
  "try rest finally S end", so everything downstream treats it as one.
  (defer x := 1, defer(x), defer; are a variable's or a call's.) }
{ F: TFoo autofree on a field: autofree is for the local variables of a
  routine (a field that owns its object is owned). }
procedure rejectAutoFreeField;
begin
  if (mode = lmObjFPC) and isIdentifierNamed('autofree') then
  begin
    diagError(tok.loc, '''autofree'' is only for the local variables of a ' +
                       'routine; a field that owns its object is ''owned''');
    consumeToken;
  end;
end;

function startsDefer: boolean;
begin
  startsDefer := false;
  if (mode <> lmObjFPC) or not isIdentifierNamed('defer') then
    exit;
  startsDefer := peekKind in [tkIdentifier, tkKwBegin, tkKwIf, tkKwWhile,
                              tkKwRepeat, tkKwFor, tkKwCase, tkKwWith, tkKwTry,
                              tkKwRaise, tkKwInherited];
end;

{ What follows a statement: true to go on with the next one, false when the
  sequence is over. }
function afterStatement(terminator, alt: TTokenKind; openLoc: TLoc;
                        const openWord: string): boolean;
var
  semiLoc: TLoc;
  expected: string;
begin
  afterStatement := true;
  if tok.kind = tkSemi then
  begin
    semiLoc := consumeToken;
    { if c then s; else t -- the ';' already ended the if statement }
    if tok.kind = tkKwElse then
    begin
      diagError(semiLoc, ''';'' before ''else'' ends the ''if'' statement; ' +
                         'remove the '';''');
      consumeToken; { recover by treating the else branch as a statement }
    end;
    exit;
  end;
  if (tok.kind = terminator) or ((alt <> tkEof) and (tok.kind = alt)) then
    exit(false);
  { 'end', or 'except' or 'finally' }
  expected := describe(terminator);
  if alt <> tkEof then
    expected := expected + ' or ' + describe(alt);
  if (tok.kind = tkEof) or ((alt <> tkEof) and (tok.kind = tkKwEnd)) then
  begin
    diagError(tok.loc, 'expected ' + expected);
    diagNote(openLoc, 'to match this ''' + openWord + '''');
    exit(false);
  end;
  if startsStatement then
  begin
    { most likely a forgotten ';': report it and carry on }
    diagError(prevTokEnd, 'expected '';'' between statements');
    exit;
  end;
  if alt <> tkEof then
    diagError(tok.loc, 'expected '';'', ' + expected + ' after statement')
  else
    diagError(tok.loc, 'expected '';'' or ' + expected + ' after statement');
  skipUntil([tkSemi, terminator, alt]);
  if tryConsume(tkSemi) then
    exit;
  if (tok.kind <> terminator) and ((alt = tkEof) or (tok.kind <> alt)) then
  begin
    diagNote(openLoc, 'to match this ''' + openWord + '''');
    exit(false);
  end;
end;

{ Parses statements separated by ';' up to (not including) terminator or
  alt (tkEof: none; the body of a try statement ends at except or
  finally). }
procedure parseStatementSequenceAlt(var body: TPtrList;
                                    terminator, alt: TTokenKind; openLoc: TLoc;
                                    const openWord: string);
var
  deferLoc: TLoc;
  deferred, n: PNode;
  rest, none, cleanup: TPtrList;
begin
  while not diagShouldStop do
  begin
    if startsDefer then
    begin
      deferLoc := consumeToken;
      deferred := parseStatement;
      { the rest of the sequence is what the deferred statement follows }
      listInit(rest);
      if afterStatement(terminator, alt, openLoc, openWord) then
        parseStatementSequenceAlt(rest, terminator, alt, openLoc, openWord);
      listInit(none);
      listInit(cleanup);
      listAdd(cleanup, deferred);
      n := newNode(nkTry, deferLoc, prevTokEnd);
      n^.tryBody := rest;
      n^.isFinally := true;
      n^.partLoc := deferLoc;
      n^.handlers := none;
      n^.tryElseLoc := noLoc;
      n^.partBody := cleanup;
      listAdd(body, n);
      exit;
    end;
    listAdd(body, parseStatement);
    if not afterStatement(terminator, alt, openLoc, openWord) then
      exit;
  end;
end;

procedure parseStatementSequence(var body: TPtrList; terminator: TTokenKind;
                                 openLoc: TLoc; const openWord: string);
begin
  parseStatementSequenceAlt(body, terminator, tkEof, openLoc, openWord);
end;

function parseAssignmentOrCall: PNode; forward;
function makeBinary(op: TBinaryOp; opLoc: TLoc; l, r: PNode): PNode; forward;
function finishDesignatorStmt(start: TLoc; target: PNode): PNode; forward;
function parseInherited: PNode; forward;
function parseFactor: PNode; forward;
function atTemplate: boolean; forward;
function parseTemplate: PNode; forward;
function parseForAll: PNode; forward;
function parseTemplateArgs(var args: TPtrList): boolean; forward;
function parseIfStmt: PNode; forward;
function parseWhileStmt: PNode; forward;
function parseRepeatStmt: PNode; forward;
function parseForStmt: PNode; forward;
function parseCaseStmt: PNode; forward;
function parseWithStmt: PNode; forward;
function parseTryStmt: PNode; forward;
function parseRaiseStmt: PNode; forward;

{ varStatement = "var" identList ( ":" type [ "owned" ] [ ":=" expression ]
                                 | ":=" expression ) . }
{ destructuring = ( "(" designator ( "," designator )* ")"
                  | "var" "(" identList ")" ) ":=" expression .
  The targets are parsed; the token is the ":=". }
function parseDestructure(start: TLoc; const targets, vars: TPtrList): PNode;
var
  assignLoc: TLoc;
  value, n: PNode;
begin
  if tok.kind <> tkColonEqual then
  begin
    diagError(tok.loc, 'expected '':='' and a tuple after these variables');
    skipUntil([tkSemi, tkKwEnd]);
    exit(emptyStmt(start));
  end;
  assignLoc := consumeToken;
  value := parseExpression;
  if value = nil then
  begin
    skipUntil([tkSemi, tkKwEnd]);
    exit(emptyStmt(start));
  end;
  n := newNode(nkDestructure, start, prevTokEnd);
  n^.dsTargets := targets;
  n^.dsVars := vars;
  n^.dsValue := value;
  n^.dsAssignLoc := assignLoc;
  n^.dsLong := lx.longStrings;
  n^.dsInit := nil;
  listInit(n^.dsAssigns);
  parseDestructure := n;
end;

function parseVarDeclStmt: PNode;
var
  varLoc, assignLoc: TLoc;
  names, vars: TPtrList;
  ts: PTypeSpec;
  owned, autoFree, isConst: boolean;
  race: longint;
  init, n: PNode;
  i: longint;
  v: PDecl;

  function fail: PNode;
  begin
    skipUntil([tkSemi, tkKwEnd]);
    fail := emptyStmt(varLoc);
  end;

begin
  isConst := tok.kind = tkKwConst;
  varLoc := consumeToken; { 'var' or 'const' }
  listInit(names);
  if (tok.kind = tkLParen) and not isConst then { var (a, b) := e }
  begin
    consumeToken;
    if not parseIdentList(names, 'variable name') then
      exit(fail);
    if not expect(tkRParen, 'after the variables of a tuple') then
      exit(fail);
    listInit(vars);
    for i := 0 to names.count - 1 do
    begin
      declareName(PIdent(listGet(names, i))^);
      v := newVar(PIdent(listGet(names, i))^, nil, vkVariable);
      v^.isInlineVar := true;
      listAdd(vars, v);
    end;
    listInit(names);
    exit(parseDestructure(varLoc, names, vars));
  end;
  if isConst then
  begin
    if not parseIdentList(names, 'constant name') then
      exit(fail);
  end
  else if not parseIdentList(names, 'variable name') then
    exit(fail);
  for i := 0 to names.count - 1 do
    declareName(PIdent(listGet(names, i))^);
  ts := nil;
  owned := false;
  autoFree := false;
  race := rqNone;
  if tryConsume(tkColon) then
  begin
    if not isConst then
      race := parseRaceQualifier;
    ts := parseType;
    if ts = nil then
      exit(fail);
    if isIdentifierNamed('owned') and not isConst then
    begin
      consumeToken;
      owned := true;
    end
    else if isIdentifierNamed('autofree') and not isConst then
    begin
      consumeToken;
      autoFree := true;
    end;
  end;
  init := nil;
  assignLoc := noLoc;
  if (tok.kind = tkColonEqual) or (isConst and (tok.kind = tkEqual)) then
  begin
    assignLoc := consumeToken;
    if (names.count > 1) and isConst then
      diagErrorR(assignLoc, 'only one constant can be declared at a time',
                 makeRange(PIdent(listGet(names, 0))^.loc,
                           identRange(PIdent(listGet(names, names.count - 1))^).e))
    else if names.count > 1 then
      diagErrorR(assignLoc, 'only one variable can be initialized',
                 makeRange(PIdent(listGet(names, 0))^.loc,
                           identRange(PIdent(listGet(names, names.count - 1))^).e));
    init := parseExpression;
    if init = nil then
      exit(fail);
  end
  else if isConst then
  begin
    diagError(tok.loc, 'expected '':='' and a value after constant name');
    exit(fail);
  end
  else if ts = nil then
  begin
    diagError(tok.loc, 'expected '':'' and a type, or '':='' and a value, ' +
              'after variable name');
    exit(fail);
  end;
  listInit(vars);
  for i := 0 to names.count - 1 do
  begin
    v := newVar(PIdent(listGet(names, i))^, ts, vkVariable);
    v^.isInlineVar := true;
    v^.isOwned := owned or autoFree;
    v^.isAutoFree := autoFree;
    v^.race := race;
    listAdd(vars, v);
  end;
  if (init <> nil) and (vars.count > 1) then
    init := nil; { (reported) }
  n := newNode(nkVarDecl, varLoc, prevTokEnd);
  n^.vdVars := vars;
  n^.vdInit := init;
  n^.vdAssignLoc := assignLoc;
  n^.vdLong := lx.longStrings;
  n^.vdAssign := nil;
  n^.vdConst := isConst;
  parseVarDeclStmt := n;
end;

{ --- async (objfpc) --- }

function startsAwaitExpr: boolean;
begin
  startsAwaitExpr := isAsyncWord('await') and
                     (peekKind in [tkIdentifier, tkLParen, tkKwInherited]);
end;

function startsSpawnExpr: boolean;
begin
  startsSpawnExpr := isAsyncWord('spawn') and
                     (peekKind in [tkIdentifier, tkKwBegin, tkLParen]);
end;

{ await e: e a factor (await F(x) + 1 is (await F(x)) + 1). }
function parseAwaitExpr: PNode;
var
  start: TLoc;
  op, n: PNode;
begin
  parseAwaitExpr := nil;
  start := consumeToken; { await }
  op := parseFactor;
  if op = nil then
    exit;
  n := newNode(nkAwait, start, prevTokEnd);
  n^.awaitOperand := op;
  parseAwaitExpr := n;
end;

{ spawn F(args) | spawn begin ... end: the block becomes a hidden async
  procedure ($spawnN, nested here: it uses this routine's variables, which
  the scope it is spawned in keeps alive), and the expression its call. }
function parseSpawnExpr: PNode;
var
  start: TLoc;
  call, body, n: PNode;
  name: TIdent;
  hiddenMark, i: longint;
  decls, noParams, noArgs: TPtrList;
  r: PDecl;
  rs: PTypeSpec;
begin
  parseSpawnExpr := nil;
  start := consumeToken; { spawn }
  if tok.kind <> tkKwBegin then
  begin
    call := parseFactor;
    if call = nil then
      exit;
    n := newNode(nkSpawn, start, prevTokEnd);
    n^.spawnCall := call;
    n^.spawnPool := false;
    exit(n);
  end;
  hiddenLambdas := hiddenLambdas + 1;
  name.name := intern('$spawn' + intToStr(hiddenLambdas));
  name.spelling := name.name;
  name.loc := start;
  hiddenMark := hiddenTypeDecls.count;
  body := parseCompoundStmt;
  listInit(decls);
  for i := hiddenMark to hiddenTypeDecls.count - 1 do
    listAdd(decls, listGet(hiddenTypeDecls, i));
  hiddenTypeDecls.count := hiddenMark;
  listInit(noParams);
  rs := newTypeSpec(tsAsync, start, start);
  rs^.asyncInner := nil;
  rs^.asyncIterator := false;
  r := newRoutine(start, name, true, noParams, false, rs, newBlock(decls, body), false);
  r^.isSpawnBlock := true;
  r^.body^.nullSafe := lx.nullSafe;
  r^.body^.nilPointers := lx.nilPointers;
  r^.isRaceChecked := lx.raceChecks;
  listAdd(hiddenTypeDecls, r);
  listInit(noArgs);
  call := newNode(nkCall, start, prevTokEnd);
  call^.callee := name;
  call^.args := noArgs;
  call^.callDecl := r; { (declared by Sema when it completes it) }
  n := newNode(nkSpawn, start, prevTokEnd);
  n^.spawnCall := call;
  n^.spawnPool := false;
  parseSpawnExpr := n;
end;

{ scope [token] statements end. A token is an expression; without one the
  first statement starts with a keyword (or the block is empty). }
function parseScopeStmt: PNode;
var
  loc, endLoc: TLoc;
  token, n: PNode;
  body: TPtrList;
  statementWord: boolean;
begin
  loc := consumeToken; { scope }
  token := nil;
  statementWord := (tok.kind = tkIdentifier) and
                   (isAsyncWord('await') or isAsyncWord('spawn') or isAsyncWord('scope') or
                    isAsyncWord('detached') or isIdentifierNamed('checked') or
                    isIdentifierNamed('unchecked'));
  if ((tok.kind = tkIdentifier) and not statementWord) or (tok.kind = tkKwNil) then
  begin
    token := parseExpression;
    if token = nil then
    begin
      skipUntil([tkKwEnd]);
      tryConsume(tkKwEnd);
      exit(emptyStmt(loc));
    end;
  end;
  listInit(body);
  parseStatementSequence(body, tkKwEnd, loc, 'scope');
  endLoc := tokenEnd(tok);
  tryConsume(tkKwEnd);
  n := newNode(nkScope, loc, endLoc);
  n^.scopeToken := token;
  n^.scopeBody := body;
  parseScopeStmt := n;
end;

{ detached [(handler)] call }
function parseDetachedStmt: PNode;
var
  loc: TLoc;
  handler, call, n: PNode;
begin
  loc := consumeToken; { detached }
  handler := nil;
  if tryConsume(tkLParen) then
  begin
    handler := parseExpression;
    if handler = nil then
    begin
      skipUntil([tkSemi, tkKwEnd]);
      exit(emptyStmt(loc));
    end;
    if not expect(tkRParen, 'after the handler of ''detached''') then
    begin
      skipUntil([tkSemi, tkKwEnd]);
      exit(emptyStmt(loc));
    end;
  end;
  call := parseFactor;
  if call = nil then
  begin
    skipUntil([tkSemi, tkKwEnd]);
    exit(emptyStmt(loc));
  end;
  n := newNode(nkDetached, loc, prevTokEnd);
  n^.detHandler := handler;
  n^.detCall := call;
  parseDetachedStmt := n;
end;

{ yield e | yield break | yield from e (objfpc; `yield` is not reserved: a
  statement where an expression or `break` follows it). }
function startsYieldStmt: boolean;
begin
  startsYieldStmt :=
    isAsyncWord('yield') and
    not (peekKind in [tkColonEqual, tkSemi, tkPeriod, tkLSquare, tkCaret,
                      tkKwEnd, tkKwElse, tkKwUntil, tkEof, tkPlusEqual,
                      tkMinusEqual, tkStarEqual, tkSlashEqual, tkColon]);
end;

function parseYieldStmt: PNode;
var
  loc: TLoc;
  e, n: PNode;
  from: boolean;
begin
  loc := consumeToken; { yield }
  if isIdentifierNamed('break') and
     (peekKind in [tkSemi, tkKwEnd, tkKwElse, tkKwUntil, tkEof]) then
  begin
    consumeToken;
    n := newNode(nkYield, loc, prevTokEnd);
    n^.yieldValue := nil;
    n^.yieldFrom := false;
    exit(n);
  end;
  from := false;
  if isAsyncWord('from') and
     not (peekKind in [tkSemi, tkKwEnd, tkKwElse, tkKwUntil, tkEof, tkPeriod,
                       tkLSquare, tkCaret, tkRParen, tkPlus, tkMinus, tkStar,
                       tkSlash, tkEqual, tkLess, tkGreater, tkKwAnd, tkKwOr,
                       tkKwDiv, tkKwMod, tkNotEqual, tkLessEqual,
                       tkGreaterEqual, tkKwIn]) then
  begin
    consumeToken; { from }
    from := true;
  end;
  e := parseExpression;
  if e = nil then
  begin
    skipUntil([tkSemi, tkKwEnd]);
    exit(emptyStmt(loc));
  end;
  n := newNode(nkYield, loc, prevTokEnd);
  n^.yieldValue := e;
  n^.yieldFrom := from;
  parseYieldStmt := n;
end;

{ A statement of the async words, or nil if the identifier starts none. }
function parseAsyncStatement: PNode;
var
  start: TLoc;
  e, n: PNode;
  poolRun: boolean;
begin
  parseAsyncStatement := nil;
  if mode <> lmObjFPC then
    exit;
  start := tok.loc;
  if startsYieldStmt then
    exit(parseYieldStmt);
  poolRun := isAsyncWord('pool') and (peekKind = tkPeriod);
  if startsAwaitExpr or startsSpawnExpr or poolRun then { (Pool.Run(f): parseFactor) }
  begin
    if poolRun then
      e := parseFactor
    else if isIdentifierNamed('await') then
      e := parseAwaitExpr
    else
      e := parseSpawnExpr;
    if e = nil then
    begin
      skipUntil([tkSemi, tkKwEnd]);
      exit(emptyStmt(start));
    end;
    n := newNode(nkExprStmt, start, prevTokEnd);
    n^.exprStmtExpr := e;
    exit(n);
  end;
  if isAsyncWord('scope') and
     (peekKind in [tkIdentifier, tkKwNil, tkKwBegin, tkKwVar, tkKwConst, tkKwFor,
                   tkKwWhile, tkKwRepeat, tkKwIf, tkKwCase, tkKwWith, tkKwTry,
                   tkKwRaise, tkKwEnd]) then
    exit(parseScopeStmt);
  if isAsyncWord('detached') and (peekKind in [tkIdentifier, tkLParen]) then
    exit(parseDetachedStmt);
end;

{ for await [var] x in e do s: reads channel e until it is closed:
    begin
      var $chN := e;
      while true do begin
        var ($vN, $okN) := await $chN.TryReceive;
        if not $okN then break;
        [var] x := $vN;
        s
      end
    end }
function parseForAwait(forLoc: TLoc): PNode;
var
  declares: boolean;
  x, ch, v, ok, tryId, breakId, trueId: TIdent;
  source, body, chDecl, receive, field, take, stop, setX, loop, whileN, brk,
    notN, n: PNode;
  k: longint;
  vars, stmts, noArgs, noTargets, noTypeArgs: TPtrList;

  function fail: PNode;
  begin
    skipUntil([tkSemi, tkKwEnd]);
    fail := emptyStmt(forLoc);
  end;

  function hidden(const base: string): TIdent;
  var
    id: TIdent;
  begin
    id.name := intern(base + intToStr(k));
    id.spelling := id.name;
    id.loc := forLoc;
    hidden := id;
  end;

  function inlineVar(const id: TIdent): PDecl;
  var
    d: PDecl;
  begin
    d := newVar(id, nil, vkVariable);
    d^.isInlineVar := true;
    inlineVar := d;
  end;

  function varDeclStmt(const id: TIdent; init: PNode): PNode;
  var
    m: PNode;
    vs: TPtrList;
  begin
    listInit(vs);
    listAdd(vs, inlineVar(id));
    m := newNode(nkVarDecl, forLoc, prevTokEnd);
    m^.vdVars := vs;
    m^.vdInit := init;
    m^.vdAssignLoc := forLoc;
    m^.vdLong := lx.longStrings;
    m^.vdAssign := nil;
    m^.vdConst := false;
    varDeclStmt := m;
  end;

begin
  consumeToken; { await }
  declares := tryConsume(tkKwVar);
  if not expectIdentifier(x, 'control variable after ''for await''') then
    exit(fail);
  if declares then
    declareName(x);
  if not expect(tkKwIn, 'after the variable of ''for await''') then
    exit(fail);
  source := parseExpression;
  if source = nil then
    exit(fail);
  if not expect(tkKwDo, 'after the channel of ''for await''') then
    exit(fail);
  body := parseStatement;
  hiddenLambdas := hiddenLambdas + 1;
  k := hiddenLambdas;
  ch := hidden('$ch');
  v := hidden('$v');
  ok := hidden('$ok');
  chDecl := varDeclStmt(ch, source);
  tryId.name := intern('tryreceive');
  tryId.spelling := intern('TryReceive');
  tryId.loc := forLoc;
  field := newNode(nkField, forLoc, prevTokEnd);
  field^.base := nameRef(ch);
  field^.fieldName := tryId;
  receive := newNode(nkAwait, forLoc, prevTokEnd);
  receive^.awaitOperand := field;
  listInit(vars);
  listAdd(vars, inlineVar(v));
  listAdd(vars, inlineVar(ok));
  listInit(noTargets);
  take := newNode(nkDestructure, forLoc, prevTokEnd);
  take^.dsTargets := noTargets;
  take^.dsVars := vars;
  take^.dsValue := receive;
  take^.dsAssignLoc := forLoc;
  take^.dsLong := lx.longStrings;
  take^.dsInit := nil;
  listInit(take^.dsAssigns);
  breakId.name := intern('break');
  breakId.spelling := intern('break');
  breakId.loc := forLoc;
  listInit(noArgs);
  listInit(noTypeArgs);
  brk := newNode(nkProcCall, forLoc, prevTokEnd);
  brk^.callee := breakId;
  brk^.args := noArgs;
  brk^.hasParens := false;
  brk^.typeArgs := noTypeArgs;
  notN := newNode(nkUnary, forLoc, prevTokEnd);
  notN^.uop := uoNot;
  notN^.operand := nameRef(ok);
  stop := newNode(nkIf, forLoc, prevTokEnd);
  stop^.cond := notN;
  stop^.thenStmt := brk;
  stop^.elseStmt := nil;
  if declares then
    setX := varDeclStmt(x, nameRef(v))
  else
  begin
    setX := newNode(nkAssign, forLoc, prevTokEnd);
    setX^.target := nameRef(x);
    setX^.assignLoc := forLoc;
    setX^.value := nameRef(v);
    setX^.assignCompound := false;
  end;
  listInit(stmts);
  listAdd(stmts, take);
  listAdd(stmts, stop);
  listAdd(stmts, setX);
  listAdd(stmts, body);
  loop := newNode(nkCompound, forLoc, prevTokEnd);
  loop^.stmts := stmts;
  trueId.name := intern('true');
  trueId.spelling := intern('true');
  trueId.loc := forLoc;
  whileN := newNode(nkWhile, forLoc, prevTokEnd);
  whileN^.cond := nameRef(trueId);
  whileN^.thenStmt := loop;
  whileN^.elseStmt := nil;
  listInit(stmts);
  listAdd(stmts, chDecl);
  listAdd(stmts, whileN);
  n := newNode(nkCompound, forLoc, prevTokEnd);
  n^.stmts := stmts;
  parseForAwait := n;
end;

{ checked statements end / unchecked statements end (objfpc; the words are
  not reserved): a block whose integer arithmetic is checked for overflow
  (an EIntOverflow exception) or not (it wraps, and so do integer values
  converted to narrower integer types), whatever $Q says around it; $Q
  inside switches again. The block is a compound statement; the switches
  are recorded with the $Q directives. }
function startsCheckedBlock: boolean;
begin
  startsCheckedBlock := false;
  if (mode <> lmObjFPC) or
     not (isIdentifierNamed('checked') or isIdentifierNamed('unchecked')) then
    exit;
  { (checked := ..., checked(...), checked; are a variable's or a call's) }
  startsCheckedBlock := peekKind in [tkIdentifier, tkKwBegin, tkKwIf, tkKwWhile,
                                     tkKwRepeat, tkKwFor, tkKwCase, tkKwWith,
                                     tkKwTry, tkKwRaise, tkKwVar, tkKwConst,
                                     tkKwGoto, tkKwAsm, tkKwInherited, tkKwEnd];
end;

{ checked(expression) / unchecked(expression) (objfpc): the expression's
  integer arithmetic checked for overflow or wrapping, as in a block; a
  value (in parentheses). A routine of that name (declared by the program)
  makes it a call. }
function startsCheckedExpr: boolean;
begin
  startsCheckedExpr := false;
  if (mode <> lmObjFPC) or (peekKind <> tkLParen) then
    exit;
  if isIdentifierNamed('checked') then
    startsCheckedExpr := not lexIsDeclared(lx, intern('checked'))
  else if isIdentifierNamed('unchecked') then
    startsCheckedExpr := not lexIsDeclared(lx, intern('unchecked'));
end;

function parseCheckedExpr: PNode;
var
  isChecked: boolean;
  loc: TLoc;
  before, wrapBefore: longint;
  inner, n: PNode;
  what: string;
begin
  parseCheckedExpr := nil;
  isChecked := isIdentifierNamed('checked');
  loc := tok.loc;
  if isChecked then
    addSafetyMark(smkCheckedExpr, loc)
  else
    addSafetyMark(smkUncheckedExpr, loc);
  before := checkStateAt(swOverflow, loc);
  wrapBefore := checkStateAt(swWrap, loc);
  addCheckState(loc, swOverflow, ord(isChecked));
  addCheckState(loc, swWrap, ord(not isChecked));
  consumeToken;
  consumeToken; { '(' }
  inner := parseExpression;
  addCheckState(tok.loc, swOverflow, before);
  addCheckState(tok.loc, swWrap, wrapBefore);
  if isChecked then
    what := 'after the expression of ''checked'''
  else
    what := 'after the expression of ''unchecked''';
  if inner = nil then
    exit;
  if not expect(tkRParen, what) then
    exit;
  n := newNode(nkParen, loc, prevTokEnd);
  n^.inner := inner;
  parseCheckedExpr := n;
end;

function parseCheckedBlock: PNode;
var
  isChecked: boolean;
  loc, endLoc: TLoc;
  before, wrapBefore: longint;
  body: TPtrList;
  n: PNode;
  word: string;
begin
  isChecked := isIdentifierNamed('checked');
  loc := tok.loc;
  if isChecked then
    addSafetyMark(smkCheckedBlock, loc)
  else
    addSafetyMark(smkUncheckedBlock, loc);
  before := checkStateAt(swOverflow, loc);
  wrapBefore := checkStateAt(swWrap, loc);
  addCheckState(loc, swOverflow, ord(isChecked));
  addCheckState(loc, swWrap, ord(not isChecked));
  consumeToken;
  listInit(body);
  if isChecked then
    word := 'checked'
  else
    word := 'unchecked';
  parseStatementSequence(body, tkKwEnd, loc, word);
  addCheckState(tok.loc, swOverflow, before);
  addCheckState(tok.loc, swWrap, wrapBefore);
  endLoc := tokenEnd(tok);
  tryConsume(tkKwEnd);
  n := newNode(nkCompound, loc, endLoc);
  n^.stmts := body;
  parseCheckedBlock := n;
end;

{ unsafe ... end / unsafe(expression) (tp/objfpc; not reserved):
  all pointer-safety rules relaxed within its extent. }
function startsUnsafeBlock: boolean;
begin
  startsUnsafeBlock := false;
  if (mode = lmISO) or not isIdentifierNamed('unsafe') then
    exit;
  startsUnsafeBlock := peekKind in [tkIdentifier, tkKwBegin, tkKwIf, tkKwWhile,
                                    tkKwRepeat, tkKwFor, tkKwCase, tkKwWith,
                                    tkKwTry, tkKwRaise, tkKwVar, tkKwConst,
                                    tkKwGoto, tkKwAsm, tkKwInherited, tkKwEnd];
end;

function startsUnsafeExpr: boolean;
begin
  startsUnsafeExpr := (mode <> lmISO) and (peekKind = tkLParen) and
                      isIdentifierNamed('unsafe') and
                      not lexIsDeclared(lx, intern('unsafe'));
end;

function parseUnsafeExpr: PNode;
var
  loc: TLoc;
  unsafeBefore, ptrMathBefore, typedBefore: longint;
  inner, n: PNode;
begin
  parseUnsafeExpr := nil;
  loc := tok.loc;
  addSafetyMark(smkUnsafeExpr, loc);
  unsafeBefore := checkStateAt(swUnsafe, loc);
  ptrMathBefore := checkStateAt(swPointerMath, loc);
  typedBefore := checkStateAt(swTypedAddress, loc);
  addCheckState(loc, swUnsafe, 1);
  addCheckState(loc, swPointerMath, 1);
  addCheckState(loc, swTypedAddress, 0);
  consumeToken;
  consumeToken; { '(' }
  inner := parseExpression;
  addCheckState(tok.loc, swUnsafe, unsafeBefore);
  addCheckState(tok.loc, swPointerMath, ptrMathBefore);
  addCheckState(tok.loc, swTypedAddress, typedBefore);
  if inner = nil then
    exit;
  if not expect(tkRParen, 'after the expression of ''unsafe''') then
    exit;
  n := newNode(nkParen, loc, prevTokEnd);
  n^.inner := inner;
  parseUnsafeExpr := n;
end;

function parseUnsafeBlock: PNode;
var
  loc, endLoc: TLoc;
  unsafeBefore, ptrMathBefore, typedBefore: longint;
  body: TPtrList;
  n: PNode;
begin
  loc := tok.loc;
  addSafetyMark(smkUnsafeBlock, loc);
  unsafeBefore := checkStateAt(swUnsafe, loc);
  ptrMathBefore := checkStateAt(swPointerMath, loc);
  typedBefore := checkStateAt(swTypedAddress, loc);
  addCheckState(loc, swUnsafe, 1);
  addCheckState(loc, swPointerMath, 1);
  addCheckState(loc, swTypedAddress, 0);
  consumeToken;
  listInit(body);
  parseStatementSequence(body, tkKwEnd, loc, 'unsafe');
  addCheckState(tok.loc, swUnsafe, unsafeBefore);
  addCheckState(tok.loc, swPointerMath, ptrMathBefore);
  addCheckState(tok.loc, swTypedAddress, typedBefore);
  endLoc := tokenEnd(tok);
  tryConsume(tkKwEnd);
  n := newNode(nkCompound, loc, endLoc);
  n^.stmts := body;
  parseUnsafeBlock := n;
end;

function parseStatementImpl: PNode;
var
  sa: PStaticAssert;
  gotoLoc, start, l: TLoc;
  lbl: TIdent;
  n, body: PNode;
  savedStmtToks: PPtrList;
  toks, noVars: TPtrList;
begin
  { a statement starting with a designator: its tokens are recorded }
  savedStmtToks := stmtTokens;
  listInit(toks);
  stmtTokens := @toks;
  n := nil;
  case tok.kind of
    tkIdentifier:
      begin
        stmtTokens := savedStmtToks; { (not a designator's) }
        n := nil;
        if atLoopClause and (peekKind <> tkLParen) then
        begin
          if isIdentifierNamed('decreases') then
            diagError(tok.loc, '''decreases'' is only allowed at the start of ' +
                               'a loop''s body')
          else
            diagError(tok.loc, '''invariant'' is only allowed at the start of ' +
                               'a loop''s body');
          start := consumeToken;
          skipUntil([tkSemi, tkKwEnd, tkKwUntil]);
          exit(emptyStmt(start));
        end;
        if startsStaticAssert then { (the statement sequence has its ';') }
        begin
          n := emptyStmt(tok.loc);
          sa := newStaticAssert;
          if not parseStaticAssertHead(sa) then
            skipUntil([tkSemi, tkKwEnd]);
          if sa^.cond <> nil then
            n^.assertion := sa;
        end;
        if n = nil then
          n := parseAsyncStatement;
        if n = nil then
        begin
          if startsCheckedBlock then
            n := parseCheckedBlock
          else if startsUnsafeBlock then
            n := parseUnsafeBlock
          else if startsDefer then
          begin
            { (a statement of its own, e.g. after 'then' or 'do': nothing
              follows it) }
            diagError(tok.loc, '''defer'' must be a statement of a sequence ' +
                               '(between begin and end, for instance): it runs ' +
                               'when that sequence ends');
            consumeToken;
            n := parseStatement;
          end
          else if startsUnsafeExpr then
          begin
            stmtTokens := @toks;
            start := tok.loc;
            n := parseUnsafeExpr;
            if n <> nil then
              n := parseSelectors(n);
            if n = nil then
            begin
              skipUntil([tkSemi, tkKwEnd]);
              n := emptyStmt(start);
            end
            else
              n := finishDesignatorStmt(start, n);
          end
          else
          begin
            stmtTokens := @toks;
            n := parseAssignmentOrCall;
          end;
        end;
      end;
    tkLParen: { Turbo/FPC: (p + 1)^ := x; (obj as TFoo).Show; }
      if mode <> lmISO then
      begin
        start := tok.loc;
        n := parseFactor;
        if n = nil then
        begin
          skipUntil([tkSemi, tkKwEnd]);
          n := emptyStmt(start);
        end
        else if n^.kind = nkTuple then { (a, b) := e }
        begin
          listInit(noVars);
          n := parseDestructure(start, n^.tupElems, noVars);
        end
        else
          n := finishDesignatorStmt(start, n);
      end;
    tkKwInherited:
      begin
        start := tok.loc;
        n := parseInherited;
        if n = nil then
        begin
          skipUntil([tkSemi, tkKwEnd]);
          n := emptyStmt(start);
        end
        else
          n := finishDesignatorStmt(start, n);
      end;
  else
    ;
  end;
  stmtTokens := savedStmtToks;
  if n <> nil then
    exit(n);
  case tok.kind of
    tkKwBegin: exit(parseCompoundStmt);
    tkKwIf: exit(parseIfStmt);
    tkKwWhile: exit(parseWhileStmt);
    tkKwRepeat: exit(parseRepeatStmt);
    tkKwFor: exit(parseForStmt);
    tkKwCase: exit(parseCaseStmt);
    tkKwWith: exit(parseWithStmt);
    tkKwTry: exit(parseTryStmt);
    tkKwRaise: exit(parseRaiseStmt);
    tkKwVar:
      if mode = lmObjFPC then
        exit(parseVarDeclStmt)
      else
        diagError(tok.loc, 'variables declared among the statements need ' +
                  '--mode=objfpc');
    tkKwConst:
      if mode = lmObjFPC then
        exit(parseVarDeclStmt)
      else
        diagError(tok.loc, 'constants declared among the statements need ' +
                  '--mode=objfpc');
    tkLParen: { not objfpc }
      diagError(tok.loc, 'expected statement');
    { the empty statement: nothing before a separator or terminator }
    tkSemi, tkKwEnd, tkKwElse, tkKwUntil, tkKwExcept, tkKwFinally, tkKwFinalization,
    tkEof:
      exit(emptyStmt(tok.loc));
    tkKwAsm:
      exit(parseAsmStmt(false));
    tkKwGoto:
      begin
        if mode = lmObjFPC then
          diagNoGoto;
        gotoLoc := consumeToken;
        if tok.kind <> tkIntegerLiteral then
          diagError(tok.loc, 'expected label number after ''goto''')
        else
        begin
          lbl := makeLabel(tok);
          consumeToken;
          n := newNode(nkGoto, gotoLoc, prevTokEnd);
          n^.lbl := lbl;
          exit(n);
        end;
      end;
    tkIntegerLiteral:
      begin
        lbl := makeLabel(tok);
        start := consumeToken;
        if expect(tkColon, 'after statement label') then
        begin
          body := nestedStatement;
          n := newNode(nkLabeled, start, prevTokEnd);
          n^.lbl := lbl;
          n^.lblBody := body;
          exit(n);
        end;
      end;
  else
    diagError(tok.loc, 'expected statement');
  end;
  l := tok.loc;
  skipUntil([tkSemi, tkKwEnd]);
  parseStatementImpl := emptyStmt(l);
end;

function parseStatement: PNode;
begin
  if not enterNesting then
    exit(emptyStmt(tok.loc));
  parseStatement := parseStatementImpl;
  nesting := nesting - 1;
end;

function nameRef(const id: TIdent): PNode;
var
  n: PNode;
  r: TRange;
begin
  r := identRange(id);
  n := newNode(nkNameRef, r.b, r.e);
  n^.ref := id;
  nameRef := n;
end;

function indirectCall(b, e: TLoc; callee: PNode; const args: TPtrList): PNode;
var
  n: PNode;
begin
  n := newNode(nkIndirectCall, b, e);
  n^.calleeExpr := callee;
  n^.args := args;
  n^.callee := noIdent;
  indirectCall := n;
end;

function isAssignOp: boolean;
begin
  isAssignOp := tok.kind in [tkColonEqual, tkEqual, tkPlusEqual, tkMinusEqual,
                             tkStarEqual, tkSlashEqual];
end;

{ The designator of toks (of PToken) parsed again (as a factor). }
function reparseDesignator(const toks: TPtrList): PNode;
var
  g: TGenericTokens;
  savedTok, savedPeek: TToken;
  savedHasPeek: boolean;
  savedAhead: TPtrList;
  savedAheadPos: longint;
  savedPrev: TLoc;
  savedReplay: pointer;
  savedPos: longint;
  savedRec: PPtrList;
begin
  fillchar(g, sizeof(g), 0);
  g.toks := toks;
  savedTok := tok;
  savedPeek := peekTok;
  savedHasPeek := hasPeek;
  savedAhead := ahead;
  savedAheadPos := aheadPos;
  listInit(ahead);
  aheadPos := 0;
  savedPrev := prevTokEnd;
  savedReplay := replay;
  savedPos := replayPos;
  savedRec := recording;
  recording := nil; { recorded already }
  replay := @g;
  replayPos := 0;
  hasPeek := false;
  nextToken(tok);
  reparseDesignator := parseFactor;
  tok := savedTok;
  peekTok := savedPeek;
  hasPeek := savedHasPeek;
  ahead := savedAhead;
  aheadPos := savedAheadPos;
  prevTokEnd := savedPrev;
  replay := savedReplay;
  replayPos := savedPos;
  recording := savedRec;
end;

{ target := value, or target op= value (Free Pascal's C operators: target
  := target op (value), target parsed again from stmtTokens) }
function parseAssignment(start: TLoc; target: PNode): PNode;
var
  targetToks: TPtrList;
  k: TTokenKind;
  compound: boolean;
  assignLoc: TLoc;
  value, copy, n: PNode;
  op: TBinaryOp;
begin
  { the designator's tokens (recorded up to the operator) }
  listInit(targetToks);
  if stmtTokens <> nil then
    targetToks := stmtTokens^;
  stmtTokens := nil; { the rest is not needed }
  k := tok.kind;
  compound := (k <> tkColonEqual) and (k <> tkEqual);
  assignLoc := consumeToken;
  value := parseExpression;
  if value = nil then
  begin
    skipUntil([tkSemi, tkKwEnd]);
    exit(emptyStmt(start));
  end;
  if compound then
  begin
    { x += e is x := x + (e), x read again (as in Free Pascal, whose copy
      of x evaluates its indexes and calls again) }
    copy := reparseDesignator(targetToks);
    if copy = nil then
      exit(emptyStmt(start));
    case k of
      tkPlusEqual: op := boAdd;
      tkMinusEqual: op := boSub;
      tkStarEqual: op := boMul;
    else
      op := boRealDiv;
    end;
    value := makeBinary(op, assignLoc, copy, value);
  end;
  n := newNode(nkAssign, start, prevTokEnd);
  n^.target := target;
  n^.value := value;
  n^.assignLoc := assignLoc;
  n^.assignCompound := compound;
  parseAssignment := n;
end;

// assignment = designator ":=" expression .
// procCall   = ident [ "(" actualParam { "," actualParam } ")" ] .
function parseAssignmentOrCall: PNode;
var
  name: TIdent;
  start: TLoc;
  target, call, n: PNode;
  hasParens: boolean;
  args, typeArgs: TPtrList;
begin
  if startsSpecialize then { specialize P<T>(args); }
  begin
    start := tok.loc;
    listInit(typeArgs);
    listInit(args);
    hasParens := false;
    if parseSpecialization(name, typeArgs) then
    begin
      hasParens := tok.kind = tkLParen;
      if hasParens then
        parseActualParams(args, false);
    end
    else
    begin
      skipUntil([tkSemi, tkKwEnd]);
      exit(emptyStmt(start));
    end;
    n := newNode(nkProcCall, start, prevTokEnd);
    n^.callee := name;
    n^.args := args;
    n^.hasParens := hasParens;
    n^.typeArgs := typeArgs;
    exit(n);
  end;
  name := makeIdentifier(tok);
  start := consumeToken;
  if not qualifyName(name) then
  begin
    skipUntil([tkSemi, tkKwEnd]);
    exit(emptyStmt(start));
  end;

  target := nameRef(name);
  if tok.kind in [tkLSquare, tkPeriod, tkCaret, tkQuestionPeriod] then
  begin
    target := parseSelectors(target);
    if target = nil then
    begin
      skipUntil([tkSemi, tkKwEnd]);
      exit(emptyStmt(start));
    end;
    exit(finishDesignatorStmt(start, target));
  end;

  { common slip: '=' for ':='; report it, then parse an assignment anyway }
  if tok.kind = tkEqual then
    diagErrorR(tok.loc, 'expected '':='' in assignment, found ''=''',
               tokenRange(tok));

  if isAssignOp then
    exit(parseAssignment(start, target));

  listInit(args);
  hasParens := tok.kind = tkLParen;
  if hasParens then
    parseActualParams(args, true)
  else if atTemplate then { a tagged template string as a statement }
  begin
    hasParens := true;
    if not parseTemplateArgs(args) then
    begin
      skipUntil([tkSemi, tkKwEnd]);
      exit(emptyStmt(start));
    end;
  end;

  { Turbo/FPC: a typecast assigned to, longint(x) := 1, or with selectors,
    TFoo(x).Show; f(1)^.n := 2; }
  if hasParens and (mode <> lmISO) and
     (tok.kind in [tkLSquare, tkPeriod, tkCaret, tkColonEqual, tkLParen,
                   tkQuestionPeriod, tkPlusEqual, tkMinusEqual, tkStarEqual,
                   tkSlashEqual]) then
  begin
    call := newNode(nkCall, start, prevTokEnd);
    call^.callee := name;
    call^.args := args;
    target := parseSelectors(call);
    if target = nil then
    begin
      skipUntil([tkSemi, tkKwEnd]);
      exit(emptyStmt(start));
    end;
    exit(finishDesignatorStmt(start, target));
  end;

  n := newNode(nkProcCall, start, prevTokEnd);
  n^.callee := name;
  n^.args := args;
  n^.hasParens := hasParens;
  parseAssignmentOrCall := n;
end;

{ The rest of a statement that starts with a designator with selectors: an
  assignment, or (Turbo/FPC) a call through a procedural value or a method
  call: r.p(x); a[i]; obj.Show; inherited Create(x); }
function finishDesignatorStmt(start: TLoc; target: PNode): PNode;
var
  call, n, nav: PNode;
  none: TPtrList;
begin
  if tok.kind = tkEqual then
    diagErrorR(tok.loc, 'expected '':='' in assignment, found ''=''',
               tokenRange(tok));

  if isAssignOp then
    exit(parseAssignment(start, target));

  { what may follow a call statement: the usual ends of a statement, and
    what ends a lambda's statement body written as an argument or an
    element: F(procedure(C) => C.Reply(1, 'x'), more) }
  if (target^.kind = nkSafeNav) and
     (tok.kind in [tkSemi, tkKwEnd, tkKwElse, tkKwUntil, tkEof,
                   tkRParen, tkComma, tkRSquare]) then
  begin
    { x?.P(args); a call where x is not nil (each ?. of the chain) }
    nav := target;
    while true do
    begin
      nav^.navStatement := true;
      if nav^.navAccess^.kind = nkSafeNav then
      begin
        nav := nav^.navAccess;
        continue;
      end;
      if nav^.navAccess^.kind <> nkIndirectCall then { x?.P }
      begin
        listInit(none);
        nav^.navAccess := indirectCall(nav^.navAccess^.b, nav^.navAccess^.e,
                                       nav^.navAccess, none);
      end;
      break;
    end;
    n := newNode(nkExprStmt, start, prevTokEnd);
    n^.exprStmtExpr := target;
    exit(n);
  end;

  if (mode <> lmISO) and
     (tok.kind in [tkSemi, tkKwEnd, tkKwElse, tkKwUntil, tkEof,
                   tkRParen, tkComma, tkRSquare]) then
  begin
    call := target;
    if call^.kind <> nkIndirectCall then { r.p without arguments }
    begin
      listInit(none);
      call := indirectCall(target^.b, target^.e, target, none);
    end;
    n := newNode(nkIndirectCallStmt, start, prevTokEnd);
    n^.calleeExpr := call;
    n^.callee := noIdent;
    listInit(n^.args);
    exit(n);
  end;

  diagError(prevTokEnd, 'expected '':='' after variable');
  skipUntil([tkSemi, tkKwEnd]);
  finishDesignatorStmt := emptyStmt(start);
end;

// inherited [ ident ] { selector }   (objfpc)
function parseInherited: PNode;
var
  loc: TLoc;
  name: TIdent;
  n: PNode;
begin
  loc := consumeToken; { 'inherited' }
  name := noIdent;
  if tok.kind = tkIdentifier then
  begin
    name := makeIdentifier(tok);
    consumeToken;
  end;
  n := newNode(nkInherited, loc, prevTokEnd);
  n^.inhName := name;
  parseInherited := parseSelectors(n);
end;

function parseActualParams(var args: TPtrList; allowFormat: boolean): boolean;
var
  name: TIdent;
  lparen: TLoc;
  e, width, precision, f: PNode;
  ok: boolean;
begin
  lparen := consumeToken; { '(' }
  if (tok.kind = tkRParen) and (mode = lmObjFPC) then { objfpc: f() }
  begin
    consumeToken;
    exit(true);
  end;
  if tok.kind = tkRParen then
  begin
    diagErrorR(tok.loc, 'expected expression', makeRange(lparen, tokenEnd(tok)));
    diagNote(lparen, 'an empty argument list ''()'' is not allowed; ' +
                     'omit the parentheses');
    consumeToken;
    exit(false);
  end;
  repeat
    { Name := value: the argument for the parameter Name (objfpc) }
    if (tok.kind = tkIdentifier) and (peekKind = tkColonEqual) and
       (mode <> lmISO) then
    begin
      name := makeIdentifier(tok);
      consumeToken;
      consumeToken;
      if mode <> lmObjFPC then
        diagErrorR(name.loc, 'named arguments need --mode=objfpc',
                   identRange(name));
      e := parseExpression;
      if e = nil then
      begin
        skipUntil([tkComma, tkRParen, tkSemi, tkKwEnd]);
        continue;
      end;
      f := newNode(nkNamedArg, name.loc, prevTokEnd);
      f^.naName := name;
      f^.naValue := e;
      listAdd(args, f);
      continue;
    end;
    e := parseExpression;
    if e = nil then
    begin
      skipUntil([tkComma, tkRParen, tkSemi, tkKwEnd]);
      continue;
    end;
    if allowFormat and (tok.kind = tkColon) then
    begin
      consumeToken;
      width := parseExpression;
      precision := nil;
      ok := width <> nil;
      if ok and tryConsume(tkColon) then
      begin
        precision := parseExpression;
        ok := precision <> nil;
      end;
      if not ok then
      begin
        skipUntil([tkComma, tkRParen, tkSemi, tkKwEnd]);
        continue;
      end;
      f := newNode(nkFormatted, e^.b, prevTokEnd);
      f^.fmtValue := e;
      f^.fmtWidth := width;
      f^.fmtPrecision := precision;
      e := f;
    end;
    listAdd(args, e);
  until not tryConsume(tkComma);

  if not expect(tkRParen, 'after arguments') then
  begin
    diagNote(lparen, 'to match this ''(''');
    exit(false);
  end;
  parseActualParams := true;
end;

{ if = "if" expression "then" statement [ "else" statement ] . The dangling
  else binds to the nearest if: the inner parseIfStmt sees it first. }
function parseIfStmt: PNode;
var
  ifLoc: TLoc;
  cond, thenS, elseS, n: PNode;
begin
  ifLoc := consumeToken;
  cond := parseExpression;
  if cond = nil then
  begin
    skipUntil([tkKwThen, tkSemi, tkKwEnd]);
    if tok.kind <> tkKwThen then
      exit(emptyStmt(ifLoc));
  end;
  if not expect(tkKwThen, 'after ''if'' condition') and not startsStatement then
  begin
    skipUntil([tkSemi, tkKwEnd]);
    exit(emptyStmt(ifLoc));
  end;
  thenS := parseStatement;
  elseS := nil;
  if tryConsume(tkKwElse) then
  begin
    { a chain of 'else if' is not nesting in the source: it counts towards
      the tree's depth only }
    if tok.kind <> tkKwIf then
      elseS := parseStatement
    else if diagEnterTreeLevel(treeDepth, tok.loc) then
    begin
      elseS := parseStatementImpl;
      treeDepth := treeDepth - 1;
    end;
  end;
  if cond = nil then
    exit(emptyStmt(ifLoc));
  n := newNode(nkIf, ifLoc, prevTokEnd);
  n^.cond := cond;
  n^.thenStmt := thenS;
  n^.elseStmt := elseS;
  parseIfStmt := n;
end;

{ while = "while" expression "do" statement . }
function parseWhileStmt: PNode;
var
  whileLoc: TLoc;
  cond, body, n: PNode;
begin
  whileLoc := consumeToken;
  cond := parseExpression;
  if cond = nil then
    skipUntil([tkKwDo, tkSemi, tkKwEnd]);
  if not expect(tkKwDo, 'after ''while'' condition') and not startsStatement then
  begin
    skipUntil([tkSemi, tkKwEnd]);
    exit(emptyStmt(whileLoc));
  end;
  if tok.kind = tkKwBegin then
    atLoopBody := loopWhile;
  body := parseStatement;
  if cond = nil then
    exit(emptyStmt(whileLoc));
  n := newNode(nkWhile, whileLoc, prevTokEnd);
  n^.cond := cond;
  n^.thenStmt := body;
  n^.elseStmt := nil;
  parseWhileStmt := n;
end;

{ repeat = "repeat" stmtSeq "until" expression . }
function parseRepeatStmt: PNode;
var
  repeatLoc: TLoc;
  body: TPtrList;
  cond, n: PNode;
begin
  repeatLoc := consumeToken;
  listInit(body);
  parseLoopClauses(body, loopWhile);
  parseStatementSequence(body, tkKwUntil, repeatLoc, 'repeat');
  if not tryConsume(tkKwUntil) then
    exit(emptyStmt(repeatLoc));
  cond := parseExpression;
  if cond = nil then
    exit(emptyStmt(repeatLoc));
  n := newNode(nkRepeat, repeatLoc, prevTokEnd);
  n^.stmts := body;
  n^.untilCond := cond;
  parseRepeatStmt := n;
end;

{ asm text end [registers]: the registers are strings. }
function parseAsmStmt(whole: boolean): PNode;
var
  n: PNode;
  asmLoc: TLoc;
  a: PAsmBlock;
  id: TIdent;
  intel: boolean;

  procedure addPiece(var l: TPtrList; text: PName);
  var
    p: PAsmPiece;
  begin
    p := PAsmPiece(arenaAlloc(sizeof(TAsmPiece)));
    p^.text := text;
    p^.loc := tok.loc;
    listAdd(l, p);
    consumeToken;
  end;

begin
  id := makeIdentifier(tok);
  intel := nameEquals(tok.name, 'intel');
  id.name := intern('asm');
  asmLoc := consumeToken;
  a := PAsmBlock(arenaAlloc(sizeof(TAsmBlock)));
  a^.intel := intel;
  a^.whole := whole;
  listInit(a^.pieces);
  listInit(a^.registers);
  listInit(a^.operands);
  listInit(a^.lines);
  listInit(a^.refs);
  while tok.kind in [tkAsmText, tkAsmNewline] do
    if tok.kind = tkAsmText then
      addPiece(a^.pieces, tok.strValue)
    else
      addPiece(a^.pieces, nil);
  if tok.kind <> tkKwEnd then
  begin
    diagError(tok.loc, 'expected ''end'' to close the asm block');
    exit(emptyStmt(asmLoc));
  end;
  consumeToken;
  if tok.kind = tkLSquare then
  begin
    a^.hasRegisters := true;
    a^.registersLoc := tok.loc;
    consumeToken;
    while tok.kind = tkStringLiteral do
    begin
      addPiece(a^.registers, tok.strValue);
      if not tryConsume(tkComma) then
        break;
    end;
    if (tok.kind <> tkRSquare) or (lastKind = tkComma) then
    begin
      diagError(tok.loc, 'expected the name of a register, such as ''EAX'', or '']''');
      skipUntil([tkSemi, tkKwEnd]);
      exit(emptyStmt(asmLoc));
    end;
    consumeToken;
  end;
  n := newNode(nkProcCall, asmLoc, prevTokEnd);
  n^.callee := id;
  n^.asmBlock := a;
  listInit(n^.args);
  listInit(n^.typeArgs);
  parseAsmStmt := n;
end;

{ for = "for" ident ":=" expression ("to"|"downto") expression "do" statement . }
function parseForStmt: PNode;
var
  forLoc, inLoc: TLoc;
  v, init, final, body, n: PNode;
  down, declares: boolean;
  declared: PDecl;
  ts: PTypeSpec;

  function fail: PNode;
  begin
    skipUntil([tkSemi, tkKwEnd]);
    fail := emptyStmt(forLoc);
  end;

begin
  forLoc := consumeToken;
  if isAsyncWord('await') and (peekKind in [tkKwVar, tkIdentifier]) then
    exit(parseForAwait(forLoc));
  { objfpc: for var x [: T] ..., a variable of the loop }
  declares := (mode = lmObjFPC) and (tok.kind = tkKwVar);
  if declares then
    consumeToken;
  if tok.kind <> tkIdentifier then
  begin
    diagError(tok.loc, 'expected control variable after ''for''');
    exit(fail);
  end;
  v := nameRef(makeIdentifier(tok));
  consumeToken;
  declared := nil;
  if declares then
  begin
    declareName(v^.ref);
    ts := nil;
    if tryConsume(tkColon) then
    begin
      ts := parseType;
      if ts = nil then
        exit(fail);
    end;
    declared := newVar(v^.ref, ts, vkVariable);
    declared^.isInlineVar := true;
  end;

  if tok.kind = tkKwIn then { for x in collection do (Turbo/FPC) }
  begin
    inLoc := consumeToken;
    if mode = lmISO then
      diagError(inLoc, '''for ... in'' is a Turbo/Free Pascal extension; use ' +
                       '--mode=tp or --mode=objfpc');
    init := parseExpression;
    if init = nil then
      exit(fail);
    if not expect(tkKwDo, 'in ''for'' statement') and not startsStatement then
      exit(fail);
    if tok.kind = tkKwBegin then
      atLoopBody := loopFor;
    body := parseStatement;
    n := newNode(nkForIn, forLoc, prevTokEnd);
    n^.inVar := v;
    n^.inLoc := inLoc;
    n^.inColl := init;
    n^.inBody := body;
    n^.inKind := fikInvalid;
    n^.inInline := declared;
    exit(n);
  end;

  if tok.kind = tkEqual then
  begin
    diagErrorR(tok.loc, 'expected '':='' in ''for'' statement, found ''=''',
               tokenRange(tok));
    consumeToken;
  end
  else if not expect(tkColonEqual, 'after ''for'' control variable') then
    exit(fail);

  init := parseExpression;
  if init = nil then
    exit(fail);

  down := tok.kind = tkKwDownto;
  if not (tok.kind in [tkKwTo, tkKwDownto]) then
  begin
    diagError(prevTokEnd, 'expected ''to'' or ''downto'' in ''for'' statement');
    exit(fail);
  end;
  consumeToken;

  final := parseExpression;
  if final = nil then
    exit(fail);
  if not expect(tkKwDo, 'in ''for'' statement') and not startsStatement then
    exit(fail);

  if tok.kind = tkKwBegin then
    atLoopBody := loopFor;
  body := parseStatement;
  n := newNode(nkFor, forLoc, prevTokEnd);
  n^.forVar := v;
  n^.forInit := init;
  n^.forFinal := final;
  n^.isDownto := down;
  n^.forInline := declared;
  n^.forBody := body;
  parseForStmt := n;
end;

function isCaseElse: boolean;
begin
  isCaseElse := (tok.kind = tkKwElse) or isIdentifierNamed('otherwise');
end;

// case = "case" expression "of" caseArm { ";" caseArm } [ ";" ]
// [ ("else"|"otherwise") stmtSeq ] "end" .
function parseCaseStmt: PNode;
var
  caseLoc, elseLoc, endLoc: TLoc;
  selector, body, n, guard: PNode;
  arms, elseBody, labels: TPtrList;
  ok: boolean;
  l: PCaseLabel;
  arm: PCaseArm;
begin
  caseLoc := consumeToken;
  selector := parseExpression;
  if selector = nil then
    skipUntil([tkKwOf, tkKwEnd]);
  if not expect(tkKwOf, 'after ''case'' selector') then
  begin
    skipUntil([tkKwEnd]);
    tryConsume(tkKwEnd);
    exit(emptyStmt(caseLoc));
  end;

  listInit(arms);
  listInit(elseBody);
  elseLoc := noLoc;
  ok := selector <> nil;

  while not diagShouldStop and (tok.kind <> tkKwEnd) and (tok.kind <> tkEof) do
  begin
    if isCaseElse then
    begin
      if mode = lmISO then
        diagErrorR(tok.loc, '''' + rawText(tok) + ''' in a ''case'' statement ' +
                   'is a Turbo/Free Pascal extension; use --mode=tp',
                   tokenRange(tok));
      elseLoc := consumeToken;
      tryConsume(tkColon); { some dialects write otherwise: }
      parseStatementSequence(elseBody, tkKwEnd, caseLoc, 'case');
      break;
    end;

    listInit(labels);
    repeat
      l := parseCaseLabel(true);
      if l <> nil then
        listAdd(labels, l)
      else
        ok := false;
    until not tryConsume(tkComma);

    guard := nil; { when cond (union patterns) }
    if (mode = lmObjFPC) and isIdentifierNamed('when') then
    begin
      consumeToken;
      guard := parseExpression;
      if guard = nil then
        ok := false;
    end;
    if not expect(tkColon, 'after case label') then
    begin
      ok := false;
      skipUntil([tkSemi, tkKwEnd]);
      if tryConsume(tkSemi) then
        continue;
      break;
    end;
    body := parseStatement;
    arm := PCaseArm(arenaAlloc(sizeof(TCaseArm)));
    arm^.labels := labels;
    arm^.body := body;
    arm^.value := nil;
    arm^.guard := guard;
    listInit(arm^.bindings);
    listAdd(arms, arm);

    if tryConsume(tkSemi) then
      continue;
    if (tok.kind = tkKwEnd) or isCaseElse then
      continue;
    diagError(prevTokEnd, 'expected '';'' or ''end'' after case arm');
    ok := false;
    skipUntil([tkSemi, tkKwEnd]);
    tryConsume(tkSemi);
  end;

  if (arms.count = 0) and ok then
  begin
    diagError(tok.loc, 'a ''case'' statement needs at least one case label');
    ok := false;
  end;
  endLoc := tokenEnd(tok);
  if not tryConsume(tkKwEnd) then
  begin
    diagError(tok.loc, 'expected ''end'' at end of ''case'' statement');
    diagNote(caseLoc, 'to match this ''case''');
    exit(emptyStmt(caseLoc));
  end;
  if not ok then
    exit(emptyStmt(caseLoc));
  n := newNode(nkCase, caseLoc, endLoc);
  n^.selector := selector;
  n^.arms := arms;
  n^.elseLoc := elseLoc;
  n^.elseBody := elseBody;
  n^.caseLowered := nil;
  parseCaseStmt := n;
end;

function parseConstant: PNode; forward;

{ caseLabel = constant [ ".." constant ] . }
function parseCaseLabel(allowRange: boolean): PCaseLabel;
var
  lo, hi: PNode;
  l: PCaseLabel;

  function parseLabelConstant: PNode;
  begin
    if mode = lmISO then
      parseLabelConstant := parseConstant
    else
      parseLabelConstant := parseExpression;
  end;

begin
  parseCaseLabel := nil;
  lo := parseLabelConstant;
  if lo = nil then
    exit;
  hi := nil;
  if tok.kind = tkDotdot then
  begin
    if not allowRange then
      diagErrorR(tok.loc, 'ranges are not allowed in variant labels',
                 tokenRange(tok))
    else if mode = lmISO then
      diagErrorR(tok.loc, 'case label ranges are a Turbo/Free Pascal ' +
                 'extension; use --mode=tp', tokenRange(tok));
    consumeToken;
    hi := parseLabelConstant;
    if hi = nil then
      exit;
  end;
  l := PCaseLabel(arenaAlloc(sizeof(TCaseLabel)));
  l^.lo := lo;
  l^.hi := hi;
  parseCaseLabel := l;
end;

function literalNode(const t: TToken): PNode;
var
  n: PNode;
begin
  case t.kind of
    tkIntegerLiteral:
      begin
        n := newNode(nkIntegerLit, t.loc, tokenEnd(t));
        n^.intValue := t.intValue;
        n^.intBased := t.based;
      end;
    tkRealLiteral:
      begin
        n := newNode(nkRealLit, t.loc, tokenEnd(t));
        n^.realValue := t.realValue;
      end;
  else
    begin
      n := newNode(nkStringLit, t.loc, tokenEnd(t));
      n^.strValue := t.strValue;
      n^.strWide := t.wideChar;
    end;
  end;
  literalNode := n;
end;

{ --- Template strings --- }
// `text ${ expression [ ":" width [ ":" digits ] ] } text`

{ Is the token the start of a template string? }
function atTemplate: boolean;
begin
  atTemplate := (tok.kind = tkTemplateHead) or
                ((tok.kind = tkStringLiteral) and tok.template);
end;

{ The parts of the template string at the token: its text (2 * n + 1
  string literals, without the layout's indentation) and its n values. }
function parseTemplateParts(var texts, values: TPtrList): boolean;
var
  chunks: TPtrList;
  e, width, precision, f: PNode;
  ok, more, bad: boolean;
  depth, i: longint;
begin
  parseTemplateParts := false;
  ok := true;
  more := tok.kind = tkTemplateHead;
  listAdd(texts, literalNode(tok));
  consumeToken;
  while more do
  begin
    e := parseExpression;
    if (e <> nil) and (tok.kind = tkColon) then
    begin
      consumeToken;
      width := parseExpression;
      precision := nil;
      bad := width = nil;
      if not bad and tryConsume(tkColon) then
      begin
        precision := parseExpression;
        bad := precision = nil;
      end;
      if bad then
        e := nil
      else
      begin
        f := newNode(nkFormatted, e^.b, prevTokEnd);
        f^.fmtValue := e;
        f^.fmtWidth := width;
        f^.fmtPrecision := precision;
        e := f;
      end;
    end;
    if (e <> nil) and not (tok.kind in [tkTemplateMiddle, tkTemplateTail]) then
    begin
      diagError(tok.loc, 'expected ''}'' after the value in a template string');
      e := nil;
    end;
    if e = nil then
    begin
      { recover at this template's next text, past the templates inside }
      ok := false;
      depth := 0;
      while tok.kind <> tkEof do
      begin
        if tok.kind = tkTemplateHead then
          depth := depth + 1
        else if (depth = 0) and
                (tok.kind in [tkTemplateMiddle, tkTemplateTail]) then
          break
        else if tok.kind = tkTemplateTail then
          depth := depth - 1;
        consumeToken;
      end;
      if tok.kind = tkEof then
        exit;
    end
    else
      listAdd(values, e);
    more := tok.kind = tkTemplateMiddle;
    listAdd(texts, literalNode(tok));
    consumeToken;
  end;
  if not ok then
    exit;
  listInit(chunks);
  for i := 0 to texts.count - 1 do
    listAdd(chunks, PNode(listGet(texts, i))^.strValue);
  dedentTemplate(chunks);
  for i := 0 to texts.count - 1 do
    PNode(listGet(texts, i))^.strValue := PName(listGet(chunks, i));
  listFree(chunks);
  parseTemplateParts := true;
end;

{ A template string with interpolations: an nkTemplate. }
function parseTemplate: PNode;
var
  start: TLoc;
  texts, values, parts: TPtrList;
  i: longint;
  n: PNode;
begin
  parseTemplate := nil;
  start := tok.loc;
  listInit(texts);
  listInit(values);
  if not parseTemplateParts(texts, values) then
    exit;
  listInit(parts);
  for i := 0 to texts.count - 1 do
  begin
    listAdd(parts, listGet(texts, i));
    if i < values.count then
      listAdd(parts, listGet(values, i));
  end;
  n := newNode(nkTemplate, start, prevTokEnd);
  n^.tmplParts := parts;
  parseTemplate := n;
end;

{ A tagged template string, a name before the opening backtick: the
  arguments of the call it is, the text parts and the values, each list
  written like a set constructor. }
function parseTemplateArgs(var args: TPtrList): boolean;
var
  start: TLoc;
  texts, values, elems: TPtrList;
  i: longint;
  el: PSetElement;
  n, v: PNode;
begin
  parseTemplateArgs := false;
  start := tok.loc;
  listInit(texts);
  listInit(values);
  if not parseTemplateParts(texts, values) then
    exit;
  listInit(elems);
  for i := 0 to texts.count - 1 do
  begin
    el := PSetElement(arenaAlloc(sizeof(TSetElement)));
    el^.lo := PNode(listGet(texts, i));
    el^.hi := nil;
    listAdd(elems, el);
  end;
  n := newNode(nkSetCtor, start, prevTokEnd);
  n^.setElems := elems;
  listAdd(args, n);
  listInit(elems);
  for i := 0 to values.count - 1 do
  begin
    v := PNode(listGet(values, i));
    if v^.kind = nkFormatted then
    begin
      diagErrorR(v^.fmtWidth^.b,
                 'a value of a tagged template string cannot have a field width',
                 makeRange(v^.fmtWidth^.b, v^.fmtWidth^.e));
      v := v^.fmtValue;
    end;
    el := PSetElement(arenaAlloc(sizeof(TSetElement)));
    el^.lo := v;
    el^.hi := nil;
    listAdd(elems, el);
  end;
  n := newNode(nkSetCtor, start, prevTokEnd);
  n^.setElems := elems;
  listAdd(args, n);
  parseTemplateArgs := true;
end;

function unaryNode(op: TUnaryOp; opLoc: TLoc; operand: PNode): PNode;
var
  n: PNode;
begin
  n := newNode(nkUnary, opLoc, operand^.e);
  n^.uop := op;
  n^.operand := operand;
  unaryNode := n;
end;

{ constant = [ "+" | "-" ] ( unsignedNumber | ident ) | string . }
function parseConstant: PNode;
var
  op: TUnaryOp;
  opLoc: TLoc;
  operand, e, n: PNode;
  isName: boolean;
begin
  parseConstant := nil;
  if tok.kind in [tkPlus, tkMinus] then
  begin
    if tok.kind = tkPlus then
      op := uoPlus
    else
      op := uoMinus;
    opLoc := consumeToken;
    if tok.kind in [tkIntegerLiteral, tkRealLiteral] then
      operand := literalNode(tok)
    else if tok.kind = tkIdentifier then
      operand := nameRef(makeIdentifier(tok))
    else
    begin
      diagError(tok.loc, 'expected constant after sign');
      exit;
    end;
    consumeToken;
    exit(unaryNode(op, opLoc, operand));
  end;
  case tok.kind of
    tkIntegerLiteral, tkRealLiteral, tkStringLiteral:
      e := literalNode(tok);
    tkIdentifier:
      e := nameRef(makeIdentifier(tok));
  else
    begin
      diagError(tok.loc, 'expected constant');
      exit;
    end;
  end;
  isName := tok.kind = tkIdentifier;
  consumeToken;
  { TOuter.C (objfpc): a constant declared in a class or record; TColor.Red }
  while isName and (mode <> lmISO) and (tok.kind = tkPeriod) and
        (peekKind = tkIdentifier) do
  begin
    consumeToken; { '.' }
    n := newNode(nkField, e^.b, tokenEnd(tok));
    n^.base := e;
    n^.fieldName := makeIdentifier(tok);
    e := n;
    consumeToken;
  end;
  parseConstant := e;
end;

// with = "with" designator { "," designator } "do" statement .
function parseDesignator: PNode; forward;

{ on starts an exception handler at the start of an except part and after
  a handler (it is not reserved). }
function isOnHandler: boolean;
begin
  isOnHandler := isIdentifierNamed('on');
end;

{ tryStmt = "try" stmtSeq ( "except" exceptPart | "finally" stmtSeq ) "end" .
  exceptPart = handler [ ";" handler ]... [ ";" ] [ "else" stmtSeq ] | stmtSeq .
  handler = "on" [ ident ":" ] ident "do" statement .          (objfpc) }
function parseTryStmt: PNode;
var
  tryLoc, partLoc, elseLoc, onLoc, endLoc: TLoc;
  body, handlers, part: TPtrList;
  isFin, ok, stop: boolean;
  varName, className: TIdent;
  hbody, n: PNode;
  h: PExceptHandler;
begin
  tryLoc := consumeToken;
  listInit(body);
  parseStatementSequenceAlt(body, tkKwExcept, tkKwFinally, tryLoc, 'try');
  if (tok.kind <> tkKwExcept) and (tok.kind <> tkKwFinally) then
  begin
    skipUntil([tkKwEnd]);
    tryConsume(tkKwEnd);
    exit(emptyStmt(tryLoc));
  end;
  isFin := tok.kind = tkKwFinally;
  partLoc := consumeToken;
  listInit(handlers);
  listInit(part);
  elseLoc := noLoc;
  ok := true;
  if not isFin and isOnHandler then
  begin
    stop := false;
    while not stop and not diagShouldStop and isOnHandler do
    begin
      onLoc := consumeToken;
      varName := noIdent;
      if not expectIdentifier(className, 'exception class name after ''on''') or
         not qualifyName(className) then
      begin
        ok := false;
        skipUntil([tkSemi, tkKwEnd]);
        if not tryConsume(tkSemi) then
          stop := true;
        continue;
      end;
      if tryConsume(tkColon) then
      begin
        varName := className;
        if not expectIdentifier(className, 'exception class name after '':''') or
           not qualifyName(className) then
        begin
          ok := false;
          skipUntil([tkSemi, tkKwEnd]);
          if not tryConsume(tkSemi) then
            stop := true;
          continue;
        end;
      end;
      if not expect(tkKwDo, 'after the exception class') then
      begin
        ok := false;
        skipUntil([tkSemi, tkKwEnd]);
        if not tryConsume(tkSemi) then
          stop := true;
        continue;
      end;
      hbody := parseStatement;
      h := PExceptHandler(arenaAlloc(sizeof(TExceptHandler)));
      h^.onLoc := onLoc;
      h^.hVarName := varName;
      h^.hClassName := className;
      h^.hBody := hbody;
      h^.hVar := nil;
      h^.hClass := nil;
      listAdd(handlers, h);
      if not tryConsume(tkSemi) then
        stop := true;
    end;
    if tok.kind = tkKwElse then
    begin
      elseLoc := consumeToken;
      parseStatementSequence(part, tkKwEnd, tryLoc, 'try');
    end
    else if (tok.kind <> tkKwEnd) and ok then
    begin
      diagError(tok.loc, 'expected ''on'', ''else'' or ''end'' in the ''except'' part');
      ok := false;
      skipUntil([tkKwEnd]);
    end;
  end
  else
    parseStatementSequence(part, tkKwEnd, tryLoc, 'try');
  endLoc := tokenEnd(tok);
  if not tryConsume(tkKwEnd) then
  begin
    if tok.kind <> tkEof then { at the end of file, the sequence reported it }
      diagError(tok.loc, 'expected ''end'' at end of ''try'' statement');
    diagNote(tryLoc, 'to match this ''try''');
    exit(emptyStmt(tryLoc));
  end;
  if not ok then
    exit(emptyStmt(tryLoc));
  n := newNode(nkTry, tryLoc, endLoc);
  n^.tryBody := body;
  n^.isFinally := isFin;
  n^.partLoc := partLoc;
  n^.handlers := handlers;
  n^.tryElseLoc := elseLoc;
  n^.partBody := part;
  parseTryStmt := n;
end;

{ raiseStmt = "raise" [ expression [ "at" expression [ "," expression ] ] ] .
                                                              (objfpc)
  (at, the exception's address and frame, is not a reserved word.) }
function parseRaiseStmt: PNode;
var
  raiseLoc: TLoc;
  obj, addr, frame, n: PNode;
begin
  raiseLoc := consumeToken;
  obj := nil;
  addr := nil;
  frame := nil;
  if not (tok.kind in [tkSemi, tkKwEnd, tkKwElse, tkKwUntil, tkKwExcept,
                       tkKwFinally, tkKwFinalization, tkEof]) then
  begin
    obj := parseExpression;
    if (obj <> nil) and isIdentifierNamed('at') then
    begin
      consumeToken;
      addr := parseExpression;
      if (addr <> nil) and (tok.kind = tkComma) then
      begin
        consumeToken;
        frame := parseExpression;
        if frame = nil then
          addr := nil;
      end;
      if addr = nil then
        obj := nil;
    end;
    if obj = nil then
    begin
      skipUntil([tkSemi, tkKwEnd]);
      exit(emptyStmt(raiseLoc));
    end;
  end;
  n := newNode(nkRaise, raiseLoc, prevTokEnd);
  n^.raiseObj := obj;
  n^.raiseAddr := addr;
  n^.raiseFrame := frame;
  parseRaiseStmt := n;
end;

function parseWithStmt: PNode;
var
  withLoc: TLoc;
  records: TPtrList;
  r, body, n: PNode;
  w: PWithContext;
begin
  withLoc := consumeToken;
  listInit(records);
  repeat
    r := parseDesignator;
    if r = nil then
    begin
      skipUntil([tkSemi, tkKwEnd]);
      exit(emptyStmt(withLoc));
    end;
    w := PWithContext(arenaAlloc(sizeof(TWithContext)));
    w^.rec := r;
    listAdd(records, w);
  until not tryConsume(tkComma);
  if not expect(tkKwDo, 'after ''with'' records') and not startsStatement then
  begin
    skipUntil([tkSemi, tkKwEnd]);
    exit(emptyStmt(withLoc));
  end;
  body := parseStatement;
  n := newNode(nkWith, withLoc, prevTokEnd);
  n^.withRecords := records;
  n^.withBody := body;
  parseWithStmt := n;
end;

{ --- Expressions --- }

function peekRelOp(var op: TBinaryOp): boolean;
begin
  peekRelOp := true;
  case tok.kind of
    tkEqual: op := boEq;
    tkNotEqual: op := boNe;
    tkLess: op := boLt;
    tkLessEqual: op := boLe;
    tkGreater: op := boGt;
    tkGreaterEqual: op := boGe;
    tkKwIn: op := boIn;
    tkKwIs: op := boIs;
  else
    peekRelOp := false;
  end;
end;

function peekAddOp(var op: TBinaryOp): boolean;
begin
  peekAddOp := true;
  case tok.kind of
    tkPlus: op := boAdd;
    tkMinus: op := boSub;
    tkKwOr: op := boOr;
    tkKwXor: op := boXor;
  else
    peekAddOp := false;
  end;
end;

function peekMulOp(var op: TBinaryOp): boolean;
begin
  peekMulOp := true;
  case tok.kind of
    tkStar: op := boMul;
    tkSlash: op := boRealDiv;
    tkKwDiv: op := boIntDiv;
    tkKwMod: op := boMod;
    tkKwAnd: op := boAnd;
    tkKwShl: op := boShl;
    tkKwShr: op := boShr;
    tkKwAs: op := boAs;
  else
    peekMulOp := false;
  end;
end;

function makeBinary(op: TBinaryOp; opLoc: TLoc; l, r: PNode): PNode;
var
  n: PNode;
begin
  n := newNode(nkBinary, l^.b, r^.e);
  n^.bop := op;
  n^.opLoc := opLoc;
  n^.lhs := l;
  n^.rhs := r;
  makeBinary := n;
end;

{ expression = simpleExpr [ relOp simpleExpr ] . }
{ forall i in Lo..Hi: P, as contract.forall(i, Lo, Hi, P) }
function parseForAll: PNode;
var
  v, lo, hi, body, n: PNode;
  loc: TLoc;
  id: TIdent;
  args, noTypeArgs: TPtrList;
begin
  parseForAll := nil;
  loc := consumeToken;
  v := parseSimpleExpression;
  if v = nil then
    exit;
  if not expect(tkKwIn, 'after the variable of ''forall''') then
    exit;
  lo := parseSimpleExpression;
  if lo = nil then
    exit;
  if not expect(tkDotdot, 'after the first bound of ''forall''') then
    exit;
  hi := parseSimpleExpression;
  if hi = nil then
    exit;
  if not expect(tkColon, 'after the bounds of ''forall''') then
    exit;
  body := parseExpression;
  if body = nil then
    exit;
  id.name := intern('contract.forall');
  id.spelling := intern('forall');
  id.loc := loc;
  listInit(args);
  listAdd(args, v);
  listAdd(args, lo);
  listAdd(args, hi);
  listAdd(args, body);
  listInit(noTypeArgs);
  n := newNode(nkCall, loc, prevTokEnd);
  n^.callee := id;
  n^.args := args;
  n^.hasParens := true;
  n^.typeArgs := noTypeArgs;
  parseForAll := n;
end;

function parseExpressionImpl(first: PNode): PNode;
var
  lhs, rhs, res: PNode;
  op, op2: TBinaryOp;
  opLoc: TLoc;
begin
  parseExpressionImpl := nil;
  if first <> nil then
    lhs := parseSimpleExpressionFrom(first)
  else
    lhs := parseSimpleExpression;
  if lhs = nil then
    exit;
  if not peekRelOp(op) then
    exit(lhs);
  opLoc := consumeToken;
  rhs := parseSimpleExpression;
  if rhs = nil then
    exit;
  res := makeBinary(op, opLoc, lhs, rhs);

  { a < b and c < d parses as a < (b and c) followed by < d }
  if peekRelOp(op2) then
  begin
    diagErrorR(tok.loc, 'comparison operators cannot be chained', tokenRange(tok));
    if (rhs^.kind = nkBinary) and (rhs^.bop in [boAnd, boOr]) then
      diagNote(rhs^.opLoc, '''' + binaryOpSpelling(rhs^.bop) +
               ''' binds more tightly than comparison operators; use ' +
               'parentheses, e.g. ''(a < b) ' + binaryOpSpelling(rhs^.bop) +
               ' (c < d)''');
    { recover: consume the rest of the chain }
    while peekRelOp(op2) do
    begin
      consumeToken;
      if parseSimpleExpression = nil then
        exit;
    end;
  end;
  parseExpressionImpl := res;
end;

function parseExpression: PNode;
begin
  parseExpression := parseExpressionFrom(nil);
end;

function parseExpressionFrom(first: PNode): PNode;
var
  e, r, n: PNode;
  opLoc: TLoc;
begin
  if not enterNesting then
    exit(nil);
  e := parseExpressionImpl(first);
  { a ?? b (objfpc): below the comparisons, grouping to the right }
  if (e <> nil) and (tok.kind = tkQuestionQuestion) then
  begin
    opLoc := consumeToken;
    r := parseExpression;
    if r = nil then
      e := nil
    else
    begin
      n := newNode(nkCoalesce, e^.b, r^.e);
      n^.coLeft := e;
      n^.coOpLoc := opLoc;
      n^.coRight := r;
      e := n;
    end;
  end;
  { a implies b (not in ISO mode): not a or b, grouping to the right }
  if (e <> nil) and (mode <> lmISO) and isIdentifierNamed('implies') then
  begin
    opLoc := consumeToken;
    r := parseExpression;
    if r = nil then
      e := nil
    else
    begin
      n := newNode(nkUnary, e^.b, e^.e);
      n^.uop := uoNot;
      n^.operand := e;
      e := makeBinary(boOr, opLoc, n, r);
    end;
  end;
  parseExpressionFrom := e;
  nesting := nesting - 1;
end;

function parseTermFrom(first: PNode): PNode; forward;

function parseTerm: PNode;
begin
  parseTerm := parseTermFrom(nil);
end;

// simpleExpr = [ "+" | "-" ] term { addOp term } .
function parseSimpleExpressionFrom(first: PNode): PNode;
var
  lhs, rhs, operand: PNode;
  uop: TUnaryOp;
  op: TBinaryOp;
  opLoc: TLoc;
begin
  parseSimpleExpressionFrom := nil;
  if first <> nil then
    lhs := parseTermFrom(first)
  else if tok.kind in [tkPlus, tkMinus] then
  begin
    { ISO: the sign applies to the whole first term: -a*b = -(a*b) }
    if tok.kind = tkPlus then
      uop := uoPlus
    else
      uop := uoMinus;
    opLoc := consumeToken;
    operand := parseTerm;
    if operand = nil then
      exit;
    lhs := unaryNode(uop, opLoc, operand);
  end
  else
    lhs := parseTerm;
  if lhs = nil then
    exit;
  while peekAddOp(op) do
  begin
    opLoc := consumeToken;
    rhs := parseTerm;
    if rhs = nil then
      exit;
    lhs := makeBinary(op, opLoc, lhs, rhs);
  end;
  parseSimpleExpressionFrom := lhs;
end;

function parseSimpleExpression: PNode;
begin
  parseSimpleExpression := parseSimpleExpressionFrom(nil);
end;

// term = factor { mulOp factor } .
function parseTermFrom(first: PNode): PNode;
var
  lhs, rhs: PNode;
  op: TBinaryOp;
  opLoc: TLoc;
begin
  parseTermFrom := nil;
  if first <> nil then
    lhs := first
  else
    lhs := parseFactor;
  if lhs = nil then
    exit;
  while peekMulOp(op) do
  begin
    opLoc := consumeToken;
    rhs := parseFactor;
    if rhs = nil then
      exit;
    lhs := makeBinary(op, opLoc, lhs, rhs);
  end;
  parseTermFrom := lhs;
end;

// designator = ident { "[" expression { "," expression } "]" | "." ident } .
function parseDesignator: PNode;
var
  name: TIdent;
begin
  if not expectIdentifier(name, 'variable name') or not qualifyName(name) then
    exit(nil);
  parseDesignator := parseSelectors(nameRef(name));
end;

{ e with (f: v; ...): at 'with', after e, before '(' }
function parseWithCopy(base: PNode): PNode;
var
  lparen: TLoc;
  elems: TPtrList;
  field: TIdent;
  v, n: PNode;
  el: PAggElement;
begin
  parseWithCopy := nil;
  consumeToken; { with }
  lparen := consumeToken; { ( }
  listInit(elems);
  repeat
    if tok.kind = tkRParen then
      if elems.count > 0 then
        break; { (x: 1;) -- a trailing separator }
    if not expectIdentifier(field, 'field name') or
       not expect(tkColon, 'after field name') then
      exit;
    v := parseExpression;
    if v = nil then
      exit;
    el := PAggElement(arenaAlloc(sizeof(TAggElement)));
    el^.field := field;
    el^.value := v;
    listAdd(elems, el);
  until not (tryConsume(tkSemi) or tryConsume(tkComma));
  if not expect(tkRParen, 'after the fields of ''with''') then
  begin
    diagNote(lparen, 'to match this ''(''');
    exit;
  end;
  n := newNode(nkWithCopy, base^.b, prevTokEnd);
  n^.withBase := base;
  n^.withElems := elems;
  parseWithCopy := n;
end;

function parseSelectors(base: PNode): PNode;
var
  lbrack, q: TLoc;
  idx, n, hole, access, lo, hi: PNode;
  isSlice: boolean;
  field, hid: TIdent;
  args, typeArgs: TPtrList;
begin
  parseSelectors := nil;
  if base = nil then
    exit(nil);
  while true do
  begin
    { x?.m... (objfpc): the selectors that follow apply to x's value (the
      hole) where it is not nil }
    if tok.kind = tkQuestionPeriod then
    begin
      q := consumeToken;
      if not expectIdentifier(field, 'member name after ''?.''') then
        exit;
      hid.name := intern('$nav');
      hid.spelling := hid.name;
      hid.loc := q;
      hole := nameRef(hid);
      n := newNode(nkField, q, prevTokEnd);
      n^.base := hole;
      n^.fieldName := field;
      access := parseSelectors(n);
      if access = nil then
        exit;
      n := newNode(nkSafeNav, base^.b, prevTokEnd);
      n^.navBase := base;
      n^.navAccess := access;
      n^.navHole := hole;
      exit(n);
    end;
    { e? (objfpc): e's value, or an early return of its Err/None }
    if (tok.kind = tkQuestion) and (mode = lmObjFPC) then
    begin
      q := consumeToken;
      n := newNode(nkPropagate, base^.b, prevTokEnd);
      n^.propOperand := base;
      n^.propQ := q;
      base := n;
      continue;
    end;
    if tok.kind = tkLSquare then
    begin
      lbrack := consumeToken;
      lo := nil;
      hi := nil;
      if tok.kind = tkDotdot then
        isSlice := true
      else
      begin
        idx := parseExpression;
        if idx = nil then
          exit;
        isSlice := tok.kind = tkDotdot;
        if isSlice then
          lo := idx;
      end;
      if isSlice then
      begin
        consumeToken;
        if tok.kind <> tkRSquare then
        begin
          hi := parseExpression;
          if hi = nil then
            exit;
        end;
        if not expect(tkRSquare, 'after slice range') then
        begin
          diagNote(lbrack, 'to match this ''[''');
          exit;
        end;
        n := newNode(nkSlice, base^.b, prevTokEnd);
        n^.sliceBase := base;
        n^.sliceLo := lo;
        n^.sliceHi := hi;
        base := n;
        continue;
      end;
      n := newNode(nkIndex, base^.b, idx^.e);
      n^.base := base;
      n^.index := idx;
      base := n;
      while tryConsume(tkComma) do
      begin
        idx := parseExpression;
        if idx = nil then
          exit;
        n := newNode(nkIndex, base^.b, idx^.e);
        n^.base := base;
        n^.index := idx;
        base := n;
      end;
      if not expect(tkRSquare, 'after array index') then
      begin
        diagNote(lbrack, 'to match this ''[''');
        exit;
      end;
      continue;
    end;
    if tok.kind = tkPeriod then
    begin
      consumeToken;
      if startsSpecialize then { obj.specialize M<T>: a generic method }
      begin
        listInit(typeArgs);
        if not parseSpecialization(field, typeArgs) then
          exit;
        n := newNode(nkField, base^.b, prevTokEnd);
        n^.base := base;
        n^.fieldName := field;
        n^.fieldTypeArgs := typeArgs;
        base := n;
        continue;
      end;
      if not expectIdentifier(field, 'field name after ''.''') then
        exit;
      n := newNode(nkField, base^.b, prevTokEnd);
      n^.base := base;
      n^.fieldName := field;
      base := n;
      continue;
    end;
    if tok.kind = tkCaret then
    begin
      consumeToken;
      n := newNode(nkDeref, base^.b, prevTokEnd);
      n^.inner := base;
      base := n;
      continue;
    end;
    { a tagged template string: a member before the opening backtick is
      called with the text parts and the values }
    if atTemplate and (base^.kind <> nkNameRef) then
    begin
      listInit(args);
      if not parseTemplateArgs(args) then
        exit;
      base := indirectCall(base^.b, prevTokEnd, base, args);
      continue;
    end;
    { Turbo/FPC: a call through a procedural value, passes[i].run(v).
      (A plain name followed by '(' is a call.) }
    if (tok.kind = tkLParen) and (mode <> lmISO) and (base^.kind <> nkNameRef) then
    begin
      listInit(args);
      if not parseActualParams(args, false) and (args.count = 0) then
        exit;
      base := indirectCall(base^.b, prevTokEnd, base, args);
      continue;
    end;
    { e with (f: v): the copy ends the chain, except for another with }
    if (tok.kind = tkKwWith) and (mode <> lmISO) and (peekKind = tkLParen) then
    begin
      while (tok.kind = tkKwWith) and (peekKind = tkLParen) do
      begin
        base := parseWithCopy(base);
        if base = nil then
          exit;
      end;
      exit(base);
    end;
    exit(base);
  end;
end;

{ factor = unsignedConst | designator | ident "(" args ")"
         | "(" expression ")" | "not" factor . }
function parseFactor: PNode;
var
  poolId, member: TIdent;
  poolStart: TLoc;
  poolN: PNode;
  hid: TIdent;
  hts: PTypeSpec;
  hd: PDecl;
  name: TIdent;
  args, elems, caseArms, caseLabels: TPtrList;
  caseLabel: PCaseLabel;
  caseArm: PCaseArm;
  caseGuard: PNode;
  call, inner, operand, n, lo, hi, fieldNode: PNode;
  lparen, opLoc, atLoc, lbrack: TLoc;
  uop: TUnaryOp;
  el: PSetElement;
begin
  parseFactor := nil;
  { string(x): a typecast to the type string now means }
  if (tok.kind = tkKwString) and (mode <> lmISO) and (peekKind = tkLParen) then
  begin
    if lx.longStrings then
      name.name := intern('ansistring')
    else
      name.name := intern('shortstring');
    name.spelling := tokenSpelling(tok);
    name.loc := tok.loc;
    consumeToken;
    listInit(args);
    if not parseActualParams(args, false) and (args.count = 0) then
      exit;
    call := newNode(nkCall, name.loc, prevTokEnd);
    call^.callee := name;
    call^.args := args;
    exit(parseSelectors(call));
  end;
  case tok.kind of
    tkIntegerLiteral, tkRealLiteral, tkStringLiteral:
      begin
        n := literalNode(tok);
        consumeToken;
        if (n^.kind = nkStringLit) and (lx.typeHelpers or lx.delphiMode) and (tok.kind = tkPeriod) then
          exit(parseSelectors(n)); { 'abc'.ToUpper }
        exit(n);
      end;
    tkTemplateHead:
      exit(parseTemplate);
    tkIdentifier:
      begin
        if (mode <> lmISO) and isIdentifierNamed('forall') and
           (peekKind = tkIdentifier) then
          exit(parseForAll);
        if inEnsures and isIdentifierNamed('old') and (peekKind = tkLParen) then
        begin
          opLoc := consumeToken;
          consumeToken; { ( }
          operand := parseExpression;
          if operand = nil then
            exit;
          if not expect(tkRParen, 'after the operand of ''old''') then
            exit;
          n := newNode(nkUnary, opLoc, prevTokEnd);
          n^.uop := uoOld;
          n^.operand := operand;
          exit(parseSelectors(n));
        end;
        if startsCheckedExpr then
          exit(parseCheckedExpr);
        if startsUnsafeExpr then
        begin
          n := parseUnsafeExpr;
          if n = nil then
            exit;
          exit(parseSelectors(n));
        end;
        if startsAwaitExpr then
          exit(parseAwaitExpr);
        if startsSpawnExpr then
          exit(parseSpawnExpr);
        { Pool.Run(F(args)) (objfpc; Pool not declared): F's task on the pool }
        if isAsyncWord('pool') and (peekKind = tkPeriod) then
        begin
          poolStart := tok.loc;
          poolId := makeIdentifier(tok);
          consumeToken;
          consumeToken; { '.' }
          if not expectIdentifier(member, 'member name after ''.''') then
            exit;
          if (member.name = intern('run')) and (tok.kind = tkLParen) then
          begin
            consumeToken;
            n := parseExpression;
            if n = nil then
              exit;
            if not expect(tkRParen, 'after the call Pool.Run runs') then
              exit;
            poolN := newNode(nkSpawn, poolStart, prevTokEnd);
            poolN^.spawnCall := n;
            poolN^.spawnPool := true;
            exit(poolN);
          end;
          poolN := newNode(nkField, poolStart, prevTokEnd);
          poolN^.base := nameRef(poolId);
          poolN^.fieldName := member;
          exit(parseSelectors(poolN));
        end;
        if startsSpecialize then { specialize F<T>(args) }
        begin
          lparen := tok.loc;
          listInit(elems);
          if not parseSpecialization(name, elems) then
            exit;
          if tok.kind = tkPeriod then { specialize TList<integer>.Create }
          begin
            hiddenTypes := hiddenTypes + 1;
            hid.name := intern('$spec' + intToStr(hiddenTypes));
            hid.spelling := hid.name;
            hid.loc := lparen;
            hts := newTypeSpec(tsSpecialize, lparen, prevTokEnd);
            hts^.spName := name;
            hts^.spArgs := elems;
            hd := newDecl(dkType, hid, lparen);
            hd^.typeSpec := hts;
            hd^.tgGeneric := false;
            listAdd(hiddenTypeDecls, hd);
            exit(parseSelectors(nameRef(hid)));
          end;
          listInit(args);
          if (tok.kind = tkLParen) and not parseActualParams(args, false) and
             (args.count = 0) then
            exit;
          call := newNode(nkCall, lparen, prevTokEnd);
          call^.callee := name;
          call^.args := args;
          call^.typeArgs := elems;
          exit(parseSelectors(call));
        end;
        { objfpc: move p, the object of the owned variable p (move is not a
          reserved word: only a name can follow it here) }
        if (mode = lmObjFPC) and isIdentifierNamed('move') and
           (peekKind = tkIdentifier) then
        begin
          lparen := consumeToken;
          name := makeIdentifier(tok);
          consumeToken;
          n := nameRef(name);
          { an owned field: move obj.F, move Self.F, move a.b.F }
          { or an element of an owned array: move F[i], move obj.F[i, j] }
          while ((tok.kind = tkPeriod) and (peekKind = tkIdentifier)) or
                (tok.kind = tkLSquare) do
          begin
            if tok.kind = tkPeriod then
            begin
              consumeToken; { '.' }
              name := makeIdentifier(tok);
              consumeToken;
              fieldNode := newNode(nkField, n^.b, prevTokEnd);
              fieldNode^.base := n;
              fieldNode^.fieldName := name;
              n := fieldNode;
            end
            else
            begin
              lbrack := consumeToken;
              repeat
                lo := parseExpression;
                if lo = nil then
                  exit;
                fieldNode := newNode(nkIndex, n^.b, lo^.e);
                fieldNode^.base := n;
                fieldNode^.index := lo;
                n := fieldNode;
              until not tryConsume(tkComma);
              if not expect(tkRSquare, 'after array index') then
              begin
                diagNote(lbrack, 'to match this ''[''');
                exit;
              end;
            end;
          end;
          fieldNode := newNode(nkMove, lparen, prevTokEnd);
          fieldNode^.inner := n;
          exit(fieldNode);
        end;
        name := makeIdentifier(tok);
        consumeToken;
        if not qualifyName(name) then
          exit;
        if atTemplate then { a tagged template string }
        begin
          listInit(args);
          if not parseTemplateArgs(args) then
            exit;
          call := newNode(nkCall, name.loc, prevTokEnd);
          call^.callee := name;
          call^.args := args;
          exit(parseSelectors(call));
        end;
        if tok.kind = tkLParen then
        begin
          listInit(args);
          if not parseActualParams(args, false) and (args.count = 0) then
            exit;
          call := newNode(nkCall, name.loc, prevTokEnd);
          call^.callee := name;
          call^.args := args;
          { Turbo/FPC: a call (or typecast) can be dereferenced and selected
            from: PNode(p)^.next, f(x)[1] }
          if mode <> lmISO then
            exit(parseSelectors(call));
          exit(call);
        end;
        exit(parseSelectors(nameRef(name)));
      end;
    tkLParen:
      begin
        lparen := consumeToken;
        inner := parseExpression;
        if inner = nil then
          exit;
        if (tok.kind = tkComma) and (mode = lmObjFPC) then { (a, b): a tuple }
        begin
          listInit(elems);
          listAdd(elems, inner);
          while tryConsume(tkComma) do
          begin
            inner := parseExpression;
            if inner = nil then
              exit;
            listAdd(elems, inner);
          end;
          if not expect(tkRParen, 'after the elements of a tuple') then
          begin
            diagNote(lparen, 'to match this ''(''');
            exit;
          end;
          n := newNode(nkTuple, lparen, prevTokEnd);
          n^.tupElems := elems;
          n^.tupLong := lx.longStrings;
          n^.tupTemp := nil;
          if tok.kind = tkPeriod then
            exit(parseSelectors(n));
          exit(n);
        end;
        if (tok.kind = tkComma) and (mode = lmTP) then
        begin
          diagError(tok.loc, 'tuples need --mode=objfpc');
          diagNote(lparen, 'to match this ''(''');
          exit;
        end;
        if not expect(tkRParen, 'after expression') then
        begin
          diagNote(lparen, 'to match this ''(''');
          exit;
        end;
        n := newNode(nkParen, lparen, prevTokEnd);
        n^.inner := inner;
        { Turbo/FPC: (p + 1)^, (obj as TFoo).Show }
        if (mode <> lmISO) and (tok.kind in [tkPeriod, tkCaret, tkLSquare]) then
          exit(parseSelectors(n));
        exit(n);
      end;
    tkKwIf: { if c then a else b, a value (objfpc) }
      if mode = lmObjFPC then
      begin
        lparen := consumeToken;
        inner := parseExpression;
        if inner = nil then
          exit;
        if not expect(tkKwThen, 'after the condition of a conditional ' +
                      'expression') then
          exit;
        lo := parseExpression;
        if lo = nil then
          exit;
        if tok.kind <> tkKwElse then
        begin
          diagError(tok.loc, 'expected ''else'': a conditional expression ' +
                    'has a value either way');
          diagNote(lparen, 'the conditional expression starts here');
          exit;
        end;
        consumeToken;
        hi := parseExpression;
        if hi = nil then
          exit;
        n := newNode(nkCondExpr, lparen, prevTokEnd);
        n^.ceCond := inner;
        n^.ceThen := lo;
        n^.ceElse := hi;
        n^.ceLong := lx.longStrings;
        n^.ceLowered := nil;
        n^.ceResult := nil;
        exit(n);
      end
      else
        diagError(tok.loc, 'expected expression');
    tkKwCase: { case x of 1: a; else b end, a value (objfpc) }
      if mode = lmObjFPC then
      begin
        lparen := consumeToken;
        inner := parseExpression;
        if (inner = nil) or not expect(tkKwOf, 'after ''case'' selector') then
          exit;
        listInit(caseArms);
        hi := nil;
        while not diagShouldStop and (tok.kind <> tkKwEnd) and
              (tok.kind <> tkEof) do
        begin
          if isCaseElse then
          begin
            consumeToken;
            tryConsume(tkColon);
            hi := parseExpression;
            if hi = nil then
              exit;
            tryConsume(tkSemi);
            break;
          end;
          listInit(caseLabels);
          repeat
            caseLabel := parseCaseLabel(true);
            if caseLabel = nil then
              exit;
            listAdd(caseLabels, caseLabel);
          until not tryConsume(tkComma);
          caseGuard := nil; { when cond (union patterns) }
          if isIdentifierNamed('when') then
          begin
            consumeToken;
            caseGuard := parseExpression;
            if caseGuard = nil then
              exit;
          end;
          if not expect(tkColon, 'after case label') then
            exit;
          lo := parseExpression;
          if lo = nil then
            exit;
          caseArm := PCaseArm(arenaAlloc(sizeof(TCaseArm)));
          caseArm^.labels := caseLabels;
          caseArm^.body := nil;
          caseArm^.value := lo;
          caseArm^.guard := caseGuard;
          listInit(caseArm^.bindings);
          listAdd(caseArms, caseArm);
          if tryConsume(tkSemi) then
            continue;
          if (tok.kind = tkKwEnd) or isCaseElse then
            continue;
          diagError(prevTokEnd, 'expected '';'' or ''end'' after case arm');
          exit;
        end;
        if caseArms.count = 0 then
        begin
          diagError(tok.loc, 'a ''case'' expression needs at least one case ' +
                    'label');
          exit;
        end;
        if not expect(tkKwEnd, 'at end of ''case'' expression') then
        begin
          diagNote(lparen, 'to match this ''case''');
          exit;
        end;
        n := newNode(nkCaseExpr, lparen, prevTokEnd);
        n^.cxSelector := inner;
        n^.cxArms := caseArms;
        n^.cxElse := hi;
        n^.cxLong := lx.longStrings;
        n^.cxLowered := nil;
        n^.cxResult := nil;
        exit(n);
      end
      else
        diagError(tok.loc, 'expected expression');
    tkKwFunction, tkKwProcedure: { function(x) => e, a lambda (objfpc) }
      if mode = lmObjFPC then
        exit(parseLambda)
      else
        diagError(tok.loc, 'expected expression');
    tkKwInherited:
      exit(parseInherited);
    tkKwNot:
      begin
        opLoc := consumeToken;
        operand := nestedOperand;
        if operand = nil then
          exit;
        exit(unaryNode(uoNot, opLoc, operand));
      end;
    tkPlus, tkMinus:
      begin
        { a sign inside a term (a * -b): ISO only allows a sign at the
          start of a simple expression; Turbo/FPC anywhere }
        if mode = lmISO then
          diagErrorR(tok.loc, 'a sign is not allowed here in ISO Pascal; use ' +
                     'parentheses', tokenRange(tok));
        if tok.kind = tkPlus then
          uop := uoPlus
        else
          uop := uoMinus;
        opLoc := consumeToken;
        operand := nestedOperand;
        if operand = nil then
          exit;
        exit(unaryNode(uop, opLoc, operand));
      end;
    tkAt:
      begin { @x (Turbo/FPC) }
        atLoc := consumeToken;
        operand := parseDesignator;
        if operand = nil then
          exit;
        n := newNode(nkAddrOf, atLoc, prevTokEnd);
        n^.inner := operand;
        exit(n);
      end;
    tkKwNil:
      begin
        n := newNode(nkNil, tok.loc, tokenEnd(tok));
        consumeToken;
        exit(n);
      end;
    tkLSquare:
      begin
        // set constructor: "[" [ elem { "," elem } ] "]"; elem = expr [".." expr]
        lbrack := consumeToken;
        listInit(elems);
        if tok.kind <> tkRSquare then
          repeat
            lo := parseExpression;
            if lo = nil then
              exit;
            hi := nil;
            if tryConsume(tkDotdot) then
            begin
              hi := parseExpression;
              if hi = nil then
                exit;
            end;
            el := PSetElement(arenaAlloc(sizeof(TSetElement)));
            el^.lo := lo;
            el^.hi := hi;
            listAdd(elems, el);
          until not tryConsume(tkComma);
        if not expect(tkRSquare, 'after set elements') then
        begin
          diagNote(lbrack, 'to match this ''[''');
          exit;
        end;
        n := newNode(nkSetCtor, lbrack, prevTokEnd);
        n^.setElems := elems;
        exit(n);
      end;
  else
    diagError(tok.loc, 'expected expression');
  end;
end;

function nestedTypedConstValue: PNode;
begin
  nestedTypedConstValue := parseTypedConstValue;
end;

function nestedType: PTypeSpec;
begin
  nestedType := parseType;
end;

{ lambda = ( "function" | "procedure" ) [ "(" [ lparams ] ")" ] [ ":" type ]
           "=>" ( expression | statement ) .
  lparams = lparam ( ( ";" | "," ) lparam )* .
  lparam = [ "var" | "const" ] identList [ ":" type ] .
  A function's body is an expression, its result; a procedure's is a
  statement. The lambda becomes a hidden routine ($lambda1) of the block
  being parsed, whose body is $lambda1 := expression or the statement, and
  the expression @$lambda1. Types left out are for Sema to find. }
function parseLambda: PNode;
var
  isFunction, hasParamList, ok, statementBody: boolean;
  loc: TLoc;
  params, names, decls, stmts, copies, fParams, args, fDecls, fStmts, used: TPtrList;
  savedNames: PPtrList;
  copyAll, dup: boolean;
  vk: TVarKind;
  ts, resultSpec: PTypeSpec;
  i, j, hiddenMark: longint;
  name, fName: TIdent;
  e, bodyStmt, body, a, setStmt, fBody, call: PNode;
  r, f: PDecl;
  id: PIdent;
begin
  parseLambda := nil;
  isFunction := tok.kind = tkKwFunction;
  loc := consumeToken;
  { [k, s]: what it copies when it is made; [=]: everything it uses }
  listInit(copies);
  copyAll := false;
  if tok.kind = tkLSquare then
  begin
    consumeToken;
    if (tok.kind = tkEqual) and (peekKind = tkRSquare) then
    begin
      consumeToken;
      consumeToken;
      copyAll := true;
    end
    else
    begin
      if not parseIdentList(copies, 'name of a variable to copy') then
        exit;
      if not expect(tkRSquare, 'after the variables a lambda copies') then
        exit;
    end;
  end;
  listInit(params);
  hasParamList := tok.kind = tkLParen;
  if hasParamList then
  begin
    consumeToken;
    if tok.kind <> tkRParen then
      repeat
        vk := vkValueParam;
        if tryConsume(tkKwVar) then
          vk := vkVarParam
        else if tryConsume(tkKwConst) then
          vk := vkConstParam;
        listInit(names);
        if not parseIdentList(names, 'parameter name') then
          exit;
        ts := nil;
        if tryConsume(tkColon) then
        begin
          ts := parseTypeIdentifier('parameter type');
          if ts = nil then
            exit;
        end;
        for i := 0 to names.count - 1 do
          listAdd(params, newVar(PIdent(listGet(names, i))^, ts, vk));
        ok := tryConsume(tkSemi);
        if not ok then
          ok := tryConsume(tkComma);
      until not ok;
    if not expect(tkRParen, 'after the parameters of a lambda') then
      exit;
  end;
  resultSpec := nil;
  if tok.kind = tkColon then
  begin
    if not isFunction then
      diagError(tok.loc, 'a procedure cannot have a result type');
    consumeToken;
    resultSpec := parseTypeIdentifier('function result type');
    if resultSpec = nil then
      exit;
  end;
  if not expect(tkEqualGreater, 'before the body of a lambda') then
    exit;
  hiddenLambdas := hiddenLambdas + 1;
  name.name := intern('$lambda' + intToStr(hiddenLambdas));
  name.spelling := name.name;
  name.loc := loc;
  { what its body declares by the way (lambdas in it) is its own }
  hiddenMark := hiddenTypeDecls.count;
  { [=]: the names its body uses (a lambda's in it too) }
  listInit(used);
  savedNames := lambdaNames;
  if copyAll then
    lambdaNames := @used;
  statementBody := isFunction and (tok.kind = tkKwBegin);
  if statementBody then { function(x) => begin ... Result := ...; end }
  begin
    bodyStmt := nestedStatement;
    if bodyStmt = nil then
    begin
      lambdaNames := savedNames;
      exit;
    end;
  end
  else if isFunction then
  begin
    e := parseExpression;
    if e = nil then
    begin
      lambdaNames := savedNames;
      exit;
    end;
    bodyStmt := newNode(nkAssign, e^.b, e^.e);
    bodyStmt^.target := nameRef(name);
    bodyStmt^.assignLoc := e^.b;
    bodyStmt^.value := e;
    bodyStmt^.assignCompound := false;
  end
  else
    bodyStmt := nestedStatement;
  if copyAll then
  begin
    lambdaNames := savedNames;
    if savedNames <> nil then
      for i := 0 to used.count - 1 do
        listAdd(savedNames^, listGet(used, i));
    { each name once, in order; not its parameters, Result or Self }
    for i := 0 to used.count - 1 do
    begin
      id := PIdent(listGet(used, i));
      dup := (id^.name = intern('result')) or (id^.name = intern('self'));
      for j := 0 to params.count - 1 do
        if PDecl(listGet(params, j))^.ident.name = id^.name then
          dup := true;
      for j := 0 to copies.count - 1 do
        if PIdent(listGet(copies, j))^.name = id^.name then
          dup := true;
      if not dup then
        listAdd(copies, id);
    end;
  end;
  listInit(stmts);
  listAdd(stmts, bodyStmt);
  body := newNode(nkCompound, bodyStmt^.b, bodyStmt^.e);
  body^.stmts := stmts;
  listInit(decls);
  for i := hiddenMark to hiddenTypeDecls.count - 1 do
    listAdd(decls, listGet(hiddenTypeDecls, i));
  hiddenTypeDecls.count := hiddenMark;
  r := newRoutine(loc, name, isFunction, params, hasParamList, resultSpec,
                  newBlock(decls, body), false);
  r^.body^.nullSafe := lx.nullSafe;
  r^.body^.nilPointers := lx.nilPointers;
  r^.isLambda := true;
  if statementBody then { Result: the lambda's ($modeswitch result) }
    r^.resultName := lx.resultSwitch;
  listAdd(hiddenTypeDecls, r);
  a := newNode(nkAddrOf, loc, prevTokEnd);
  a^.inner := nameRef(name);
  a^.addrLambda := r;
  parseLambda := a;
  if (copies.count = 0) and not copyAll then
    exit;
  { the copies: function $copyN(k, s) (its types Sema's) with the body
    $copyN := @$lambdaN, the lambda its own; the expression $copyN(k, s) }
  hiddenTypeDecls.count := hiddenTypeDecls.count - 1;
  r^.isCopied := true;
  hiddenLambdas := hiddenLambdas + 1;
  fName.name := intern('$copy' + intToStr(hiddenLambdas));
  fName.spelling := fName.name;
  fName.loc := loc;
  listInit(fParams);
  listInit(args);
  for i := 0 to copies.count - 1 do
  begin
    id := PIdent(listGet(copies, i));
    listAdd(fParams, newVar(id^, nil, vkValueParam));
    listAdd(args, nameRef(id^));
  end;
  setStmt := newNode(nkAssign, a^.b, a^.e);
  setStmt^.target := nameRef(fName);
  setStmt^.assignLoc := a^.b;
  setStmt^.value := a;
  setStmt^.assignCompound := false;
  listInit(fStmts);
  listAdd(fStmts, setStmt);
  fBody := newNode(nkCompound, setStmt^.b, setStmt^.e);
  fBody^.stmts := fStmts;
  listInit(fDecls);
  listAdd(fDecls, r);
  f := newRoutine(loc, fName, true, fParams, true, nil, newBlock(fDecls, fBody), false);
  f^.body^.nullSafe := lx.nullSafe;
  f^.body^.nilPointers := lx.nilPointers;
  f^.isLambda := true;
  f^.isCopyFactory := true;
  f^.isCopyAll := copyAll;
  listAdd(hiddenTypeDecls, f);
  call := newNode(nkCall, loc, prevTokEnd);
  call^.callee := fName;
  call^.args := args;
  call^.copyLambda := r;
  call^.callDecl := f; { (declared by Sema when it completes it) }
  parseLambda := call;
end;

function nestedStatement: PNode;
begin
  nestedStatement := parseStatement;
end;

function nestedFactor: PNode;
begin
  nestedFactor := parseFactor;
end;

function nestedOperand: PNode;
begin
  nestedOperand := nil;
  if not diagEnterTreeLevel(treeDepth, tok.loc) then
    exit;
  nestedOperand := parseFactor;
  treeDepth := treeDepth - 1;
end;

end.
