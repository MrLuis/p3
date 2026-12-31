{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcverify;
{$H+} { strings of any length (DIALECT.md section 2) }
{ --emit-smt: what a verifier must prove of each routine, as SMT-LIB. A port
  of src/verify/Encode.cpp and SmtLib.cpp that writes the same text.

  The state is the constant each variable is at (assigning declares a new
  one); the path is the condition under which control is here ('false' after
  an Exit). A check must hold where the path does, and is assumed from there
  on. Nothing unsupported is skipped: a routine with a construct that is not
  encoded is unknown, with the construct. }

interface

uses pcutil, pcast, pctypes, pclex, pcdiag, pclayout;

type
  { a routine encoded, for removing the checks that are proved (strict only) }
  PEncoded = ^TEncoded;
  TEncoded = record
    decl: PDecl;
    name, hash: string;
    keeps: string;       { why its checks are not removed ('': they can be) }
    callees: TPtrList;   { of PDecl: whose contracts are relied on }
    constants: TPtrList; { of PDecl: the typed constants it reads }
    { of a method, the fields of Self that it names, and those of them that it, or
      a routine that it calls, changes; of PDecl }
    fields, changes: TPtrList;
    checks: TPtrList;    { of PName: 'file:line:col:kind' }
  end;

{ Appends the scripts of the routines of the program or unit root, in source
  order. overflowDefault, rangeDefault: what holds where no directive says
  otherwise. strict: prove also that what is given to another routine, returned
  or stored outside the routine is in the range of its type (a local that was
  never assigned may not be), instead of assuming that it always is: such
  proofs can remove checks. encoded: the routines are added to it. }
procedure emitSmtLib(var outText: TBuf; root: PDecl; isoMode,
                     overflowDefault, rangeDefault, checksOnly, strict: boolean;
                     var encoded: TPtrList);

{ Leaves the reason in keeps of each routine whose proof cannot be used to
  remove checks, because its hash is not in proved (their interned ids) or a
  routine it calls has one; gives the others the typed constants that those they
  call read. }
procedure findElidable(const encoded: TPtrList; var proved: TIntMap);

{ The first line of the file of `p3 verify --write-elision`: it is of use to the
  same version of the compiler only. }
function elisionHeader: string;

{ The kind of run-time check that message is about: 'overflow', 'div', 'index'
  or 'range' ('': none of them, such as an ensures). }
function checkKind(const message: string): string;

{ FNV-1a of s and a new line, from h; a hash as 16 digits. }
function feed(h: int64; const s: string): int64;
function hex16(h: int64): string;
const
  firstSeed = -3750763034362895579;
  secondSeed = 7809847782465536322;
{ Is the line l of a script part of what the solver is told and asked (not a
  comment, nor a message)? }
function isTold(const l: string): boolean;

implementation

{$I version.inc}

const
  maxInner = 3;

type
  { the values of an ordinal type; sort 0 for a type not encoded }
  TValues = record
    sort: longint;          { 0, sortInt or sortBool }
    minValue, maxValue: int64;
    maxUnsigned: boolean;   { the maximum is that of QWord }
    bits: longint;          { a whole machine integer type: it wraps }
    isSigned: boolean;
    isCharacter: boolean;   { Char or WideChar: as many as its bits hold }
  end;
  { an array of numbers, Booleans, characters or enumerations: static
    (lo..hi), open or dynamic (0..length-1), or a string (characters
    1..length) }
  TArrayInfo = record
    elem: TValues;
    isStatic, isDyn, isString: boolean;
    lo, hi: int64;
    capacity: int64;        { a string's }
    { of an array of (static) arrays: the bounds of the inner dimensions; elem
      is the element of the innermost }
    innerCount: longint;
    innerLo, innerHi: array[0..maxInner - 1] of int64;
  end;
  PVerVar = ^TVerVar;
  TVerVar = record
    decl: PDecl;
    values: TValues;        { of an array, only its sort }
    initial: string;        { its constant at the start }
    isArray, isLength: boolean;
    { of a dynamic array: 'true' while no other variable is the same array
      (O18), else 'false'. It is not in the script. }
    isSole: boolean;
    { the field of every object (O21), an array indexed by the object; its
      lengthVar is another one, of the lengths }
    isHeap: boolean;
    { the field of one object, for a statement that stores there: what it gets
      goes to the variables heap and (if the object can be Self) own, else -1.
      text: as it is written }
    isCell: boolean;
    heap, own: longint;
    object_, text: string;
    isLive, isFreed, isOwner: boolean; { of an object variable: not nil; its object freed; the number of its owner }
    info: TArrayInfo;
    lengthVar: longint;     { the variable holding an array's length, or -1 }
    soleVar: longint;       { the variable that isSole, of a dynamic array, or -1 }
    field: PDecl;           { of a record variable }
    part: longint;          { 0: all of it, 1: its length, 2 + k: its field k }
  end;
  { the variables of a record's fields (-1: of a type not encoded) }
  PPtrList = ^TPtrList;
  PRecordVars = ^TRecordVars;
  TRecordVars = record
    decl: PDecl;
    indices: TPtrList;      { of PStr }
    liveVar, goneVar, ownerVar: longint; { of an object variable: its flags, or -1 }
  end;
  { an array as terms }
  TArrayTerm = record
    info: TArrayInfo;
    term, len: string;      { len: of an open or dynamic one }
    decl: PDecl;
    index: longint;         { its variable, or -1: a callee's parameter }
    { of a field of another object: the variable for that field, and that of
      Self's, if the object can be Self; else -1 }
    heap, own: longint;
    place: PNode;           { it, as it is written }
    object_, whole: string; { the object, and all of the field }
    { of a row of an array of arrays: where it is in the variable }
    pathCount: longint;
    path: array[0..maxInner] of string;
    isShared: boolean;      { it is, or is in, a dynamic array that may be
                              another's }
    { of a string whose characters are written in the program (isKnown): them }
    isKnown: boolean;
    chars: TPtrList;        { of PStr }
  end;
  TCounting = array[1..4] of boolean;
  { A write of the element k of before, which gives after. }
  PElementWrite = ^TElementWrite;
  TElementWrite = record
    info: TArrayInfo;
    before, after, len, k, value: string;
  end;
  PArrayTerm = ^TArrayTerm;
  { a forall around what is being encoded }
  PQuant = ^TQuant;
  TQuant = record
    name, range: string;
  end;
  PCounter = ^TCounter;
  TCounter = record
    name: string;
    count: longint;
  end;
  PStr = ^TStr;
  TStr = record
    text: string;
  end;
  { what a parameter or the result of a callee stands for }
  { control at a point: its condition and the variables there }
  PFlow = ^TFlow;
  TFlow = record
    at: string;
    now: TPtrList; { of PStr }
    loc: TLoc;     { of an Exit }
  end;
  PHere = ^THere;
  THere = record
    decl: PDecl;
    name: string;            { as in the comment that starts its script }
  end;
  PReason = ^TReason;
  TReason = record
    line: longint;
    text: string;
  end;
  { where Break, Continue and Exit go: a loop, or a try with a finally part,
    which runs before they go on }
  PLoop = ^TLoop;
  TLoop = record
    breaks, continues: TPtrList; { of PFlow }
    isFinally: boolean;
    exits: TPtrList;             { of PFlow, with a finally part }
  end;
  { a variable a loop writes }
  PWrite = ^TWrite;
  TWrite = record
    loop: PNode;
    decl: PDecl;
    part: longint;
  end;
  { what may be an invariant: op of left (or the variable leftVar) and right (or
    the variable rightVar, or term) + offset. exact: text can stand in the
    source (else it says it in words). }
  PCandidate = ^TCandidate;
  TCandidate = record
    text, op, term: string;
    exact: boolean;
    left, right: PNode;
    leftVar, rightVar: longint;
    offset: int64;
  end;
  PGuess = ^TGuess;
  TGuess = record
    text: string;
    line: longint;           { of the loop }
    exact: boolean;
  end;
  { a number that a loop changes: its variable, and its value before it }
  PChanged = ^TChanged;
  TChanged = record
    index: longint;
    start: string;
  end;
  { those of one loop, and the number of the first in guesses }
  TGuesses = record
    list: TPtrList;          { of PCandidate }
    first: longint;
  end;
  { what stands for the field of every object (O21): a variable with the name of
    its class }
  PObjectField = ^TObjectField;
  TObjectField = record
    field, decl: PDecl;
  end;
  { a field read of an object: its term, and the constant that is it; or as
    written, and that constant }
  PFieldRead = ^TFieldRead;
  TFieldRead = record
    term, name: string;
  end;
  PBinding = ^TBinding;
  TBinding = record
    decl, field: PDecl;
    term: string;
  end;

const
  sortInt = 1;
  sortBool = 2;
  sortIntArray = 3;
  sortBoolArray = 4;
  sortFP64 = 5; { IEEE 754 binary64: a Double }
  sortFPArray = 6;
  { a pointer or an object (O16): a number that is 0 for nil and of which
    nothing else is known. A sort of its own here, an Int for the solver. }
  sortPtr = 7;
  sortPtrArray = 8;
  sortFP32 = 9; { IEEE 754 binary32: a Single }
  sortSingleArray = 10; { (the last: arraySort adds 10 for each dimension) }
  anyLength = 9223372036854775807; { of a string: it is not cut }
  fewChars = 16;            { told one by one }
  { what a method is called on: Self, or Self as its parent class }
  onNone = 0;
  onSelf = 1;
  onInherited = 2;

var
  isoModulo, overflowOn, rangeOn, noEnsures, strictOn: boolean;
  notElidable: string;      { why its proofs cannot remove checks }
  callees, constants, selfFields, selfChanges: TPtrList; { of PDecl }
  checkKeys: TPtrList;      { of PName }
  cur: PDecl;               { the routine being encoded }
  { cur stands for the statements of a program or of a unit's initialization:
    the variables declared there are owned. fromZero: nothing ran before that
    could store in them, so they are 0 or their initial value. }
  isBlock, fromZero: boolean;
  owned: TPtrList;          { of PDecl }
  path: string;
  vars: TPtrList;           { of PVerVar, in the order first met }
  state: TPtrList;          { of PStr: where not the initial constant }
  counters: TPtrList;       { of PCounter: the names declared }
  script: TBuf;             { the commands }
  guesses: TPtrList;        { of PGuess }
  unknownWhy: string;       { why the routine is unknown ('': encoded) }
  unknownLine: longint;     { the line of that }
  { collect all that is unsupported, instead of stopping at the first: what is
    encoded then is of no use }
  collecting: boolean;
  reasons: TPtrList;        { of PReason, by line and text }
  seenStatements: TPtrList; { by stmt, while collecting }
  obligations: longint;
  { the variables (arrays, strings, fields) that the expression has read and is
    to use after its next operands: a call there must not change them (O11) }
  reading: TPtrList;         { of PStr }
  usesSelf: boolean;         { the fields of the method's object }
  usesNonLocals, hasVarParams, hasRefArrays: boolean;
  boundLength, oldBoundLength: TPtrList; { of PBinding }
  quantified: TPtrList;      { of PQuant }
  names: TPtrList;           { of PBinding: their variables, seen under old }
  records: TPtrList;         { of PRecordVars }
  recordResult: PPtrList;    { where the next call puts the fields it gives }
  objList: TPtrList;         { of PDecl: the object variables met (number = place + 1) }
  selfRef: string;           { Self as a value (see selfValue) }
  usesPtr: boolean;          { a constant is a pointer, or an array of them }
  usesObjects: boolean;      { the fields of other objects }
  fieldReads: TPtrList;      { of PFieldRead }
  { those that are known to be of their type, and on which path }
  rangedReads: TPtrList;     { of PFieldRead: name, and the path as its term }
  cells: TPtrList;           { of PStr: those (isCell) that the statement uses }
  shownReads: TPtrList;      { of PFieldRead: what a counterexample can show }
  readLen: int64;            { how much of the script only says what those are }
  creates, ownable, reassigned: TPtrList; { of PDecl: Create seen (one entry each); given to an owned field; assigned twice or in a loop }
  { what a callee's record parameter's fields stand for }
  boundField, oldBoundField: TPtrList; { of PBinding }
  { while a clause of a callee's contract is encoded: what its parameters and
    result stand for (and, under old(), at the call) }
  bound, oldBound: TPtrList; { of PBinding }
  oldState: TPtrList;        { of PStr }
  quiet: boolean;            { no checks: the clause is only assumed }
  inClause: boolean;         { a contract's: calls are not encoded in it }
  inEnsuresClause, inOld: boolean;
  paramsRead: TPtrList;      { of PStr: indices of value parameters read }
  trusted: TPtrList;         { of PStr: routines whose contracts are used }
  here: TPtrList;            { of PHere: the routines verified in this run }
  relied: TPtrList;          { of PDecl: whose ensures or modifies are used }
  { a call may have changed any variable: those of the routine must all be
    known before it (encoded again, with preload) }
  changesAll: boolean;
  preload: TPtrList;         { of PDecl }
  { the variables each loop writes: what an earlier encoding found (known),
    and what this one finds (writes) }
  known_, writes: TPtrList;  { of PWrite }
  haveKnown, hasLoops: boolean;
  recording: TPtrList;       { of the loops (PNode) being encoded }
  kept: TPtrList;            { of PDecl: see keep }
  keptBefore: TPtrList;      { the writes of the run before, for enter }
  loops: TPtrList;           { of PLoop }
  raises: longint;           { how often mayRaise split the path }
  tries: TPtrList;           { of PPtrList, of PFlow: of each try part around,
                               where an exception leaves it }
  noEnd: string;             { why the routine may not end }
  measure: string;           { what its decreases clause was at the start }
  { the routines that call this one again, each time with a smaller measure }
  measured: TPtrList;        { of PDecl }
  elementWrites: TPtrList;   { of PElementWrite: told where a count is asked }
  counting: TCounting; { the functions declared (see countOf) }
  expanding: TPtrList;       { of PDecl: the functions being expanded }
  { those whose body cannot be encoded as the result of a call }
  notInto: TPtrList;         { of PDecl }
  into: boolean;             { in lookInto }

{ What a routine names and changes, found by encoding it once more, past what
  is not understood in it. }
type
  PReach = ^TReach;
  TReach = record
    decl: PDecl;
    done: boolean;    { (it is still being found) }
    { variables and fields of Self that it names. Also what a routine names that
      gets one of its var parameters by reference, or that is nested in it: that
      sees the caller's variable under both names too }
    named: TPtrList;  { of PDecl }
    partly: boolean;  { not all of that is understood }
    round_: boolean;  { such a routine comes back to it: not known }
    others: boolean;  { such a routine is in another unit }
    { those that it changes, or a routine that it calls }
    modified: TPtrList; { of PDecl }
    partlyModified: boolean;
    all_: boolean;    { it calls something that may change anything }
    calls: TPtrList;  { of PDecl }
  end;

var
  mine: TReach;
  scouting: boolean;         { (encoding to find mine) }
  reaches: TPtrList;         { of PReach }
  hidden: TPtrList;          { of PDecl: the variables that only this file can
                               name }
  objectFields: TPtrList;    { of PObjectField }

{ All of that belongs to the encoding of one routine, but for the switches and
  what is the same for them all: put away while another one is encoded. }
type
  PSavedState = ^TSavedState;
  TSavedState = record
    noEnsures, strictOn, isBlock, collecting, usesSelf, usesNonLocals,
    hasVarParams, hasRefArrays, usesPtr, quiet, inClause, inEnsuresClause,
    inOld, changesAll, haveKnown, hasLoops, into, usesObjects: boolean;
    notElidable, path, unknownWhy, selfRef, noEnd, measure: string;
    callees, constants, selfFields, selfChanges, checkKeys, vars, state, counters, guesses, reasons,
    seenStatements, reading, boundLength, oldBoundLength, quantified, names,
    records, objList, creates, ownable, reassigned, boundField, oldBoundField,
    bound, oldBound, oldState, paramsRead, trusted, relied, preload, known_,
    writes, recording, kept, keptBefore, loops, tries, expanding, notInto,
    measured, elementWrites, fieldReads, shownReads, rangedReads,
    cells: TPtrList;
    readLen: int64;
    counting: TCounting;
    cur: PDecl;
    script: TBuf;
    unknownLine, obligations, raises: longint;
    recordResult: PPtrList;
    mine: TReach;
    scouting: boolean;
  end;

procedure saveState(var s: TSavedState);
begin
  s.noEnsures := noEnsures;
  s.strictOn := strictOn;
  s.notElidable := notElidable;
  s.callees := callees;
  s.constants := constants;
  s.selfFields := selfFields;
  s.selfChanges := selfChanges;
  s.checkKeys := checkKeys;
  s.cur := cur;
  s.isBlock := isBlock;
  s.path := path;
  s.vars := vars;
  s.state := state;
  s.counters := counters;
  s.script := script;
  s.guesses := guesses;
  s.unknownWhy := unknownWhy;
  s.unknownLine := unknownLine;
  s.collecting := collecting;
  s.reasons := reasons;
  s.seenStatements := seenStatements;
  s.obligations := obligations;
  s.reading := reading;
  s.usesSelf := usesSelf;
  s.usesNonLocals := usesNonLocals;
  s.hasVarParams := hasVarParams;
  s.hasRefArrays := hasRefArrays;
  s.boundLength := boundLength;
  s.oldBoundLength := oldBoundLength;
  s.quantified := quantified;
  s.names := names;
  s.records := records;
  s.recordResult := recordResult;
  s.objList := objList;
  s.selfRef := selfRef;
  s.usesPtr := usesPtr;
  s.usesObjects := usesObjects;
  s.fieldReads := fieldReads;
  s.rangedReads := rangedReads;
  s.cells := cells;
  s.shownReads := shownReads;
  s.readLen := readLen;
  s.creates := creates;
  s.ownable := ownable;
  s.reassigned := reassigned;
  s.boundField := boundField;
  s.oldBoundField := oldBoundField;
  s.bound := bound;
  s.oldBound := oldBound;
  s.oldState := oldState;
  s.quiet := quiet;
  s.inClause := inClause;
  s.inEnsuresClause := inEnsuresClause;
  s.inOld := inOld;
  s.paramsRead := paramsRead;
  s.trusted := trusted;
  s.relied := relied;
  s.changesAll := changesAll;
  s.preload := preload;
  s.known_ := known_;
  s.writes := writes;
  s.haveKnown := haveKnown;
  s.hasLoops := hasLoops;
  s.recording := recording;
  s.kept := kept;
  s.keptBefore := keptBefore;
  s.loops := loops;
  s.raises := raises;
  s.tries := tries;
  s.noEnd := noEnd;
  s.measure := measure;
  s.measured := measured;
  s.elementWrites := elementWrites;
  s.counting := counting;
  s.expanding := expanding;
  s.notInto := notInto;
  s.into := into;
  s.mine := mine;
  s.scouting := scouting;
end;

procedure restoreState(const s: TSavedState);
begin
  noEnsures := s.noEnsures;
  strictOn := s.strictOn;
  notElidable := s.notElidable;
  callees := s.callees;
  constants := s.constants;
  selfFields := s.selfFields;
  selfChanges := s.selfChanges;
  checkKeys := s.checkKeys;
  cur := s.cur;
  isBlock := s.isBlock;
  path := s.path;
  vars := s.vars;
  state := s.state;
  counters := s.counters;
  script := s.script;
  guesses := s.guesses;
  unknownWhy := s.unknownWhy;
  unknownLine := s.unknownLine;
  collecting := s.collecting;
  reasons := s.reasons;
  seenStatements := s.seenStatements;
  obligations := s.obligations;
  reading := s.reading;
  usesSelf := s.usesSelf;
  usesNonLocals := s.usesNonLocals;
  hasVarParams := s.hasVarParams;
  hasRefArrays := s.hasRefArrays;
  boundLength := s.boundLength;
  oldBoundLength := s.oldBoundLength;
  quantified := s.quantified;
  names := s.names;
  records := s.records;
  recordResult := s.recordResult;
  objList := s.objList;
  selfRef := s.selfRef;
  usesPtr := s.usesPtr;
  usesObjects := s.usesObjects;
  fieldReads := s.fieldReads;
  rangedReads := s.rangedReads;
  cells := s.cells;
  shownReads := s.shownReads;
  readLen := s.readLen;
  creates := s.creates;
  ownable := s.ownable;
  reassigned := s.reassigned;
  boundField := s.boundField;
  oldBoundField := s.oldBoundField;
  bound := s.bound;
  oldBound := s.oldBound;
  oldState := s.oldState;
  quiet := s.quiet;
  inClause := s.inClause;
  inEnsuresClause := s.inEnsuresClause;
  inOld := s.inOld;
  paramsRead := s.paramsRead;
  trusted := s.trusted;
  relied := s.relied;
  changesAll := s.changesAll;
  preload := s.preload;
  known_ := s.known_;
  writes := s.writes;
  haveKnown := s.haveKnown;
  hasLoops := s.hasLoops;
  recording := s.recording;
  kept := s.kept;
  keptBefore := s.keptBefore;
  loops := s.loops;
  raises := s.raises;
  tries := s.tries;
  noEnd := s.noEnd;
  measure := s.measure;
  measured := s.measured;
  elementWrites := s.elementWrites;
  counting := s.counting;
  expanding := s.expanding;
  notInto := s.notInto;
  into := s.into;
  mine := s.mine;
  scouting := s.scouting;
end;

function expr(e: PNode): string; forward;
procedure encodeRoutine; forward;
function isFloat(sort: longint): boolean; forward;
function floatLiteral(d: double; sort: longint): string; forward;
procedure stmt(s: PNode); forward;
function target(e: PNode): longint; forward;
function flow: PFlow; forward;
function namedPath(const term: string): string; forward;
procedure leave(loc: TLoc); forward;
procedure writeStatement(s: PNode); forward;
function boundTerm(const list: TPtrList; d: PDecl;
                   var term: string): boolean; forward;
function boundFieldTerm(d, f: PDecl; var term: string): boolean; forward;
function field(e: PNode; write_: boolean): longint; forward;
function typeNameText(t: PType): string; forward;
function recordName(base: PNode): PDecl; forward;
procedure bind(var list: TPtrList; d: PDecl; const term: string); forward;

function locLine(loc: TLoc): longint;
var
  fid, line, col: longint;
begin
  smPresumed(loc, fid, line, col);
  locLine := line;
end;

function failed: boolean;
begin
  failed := unknownWhy <> '';
end;

procedure unsupported(const what: string; loc: TLoc);
begin
  if failed then
    exit;
  unknownLine := locLine(loc);
  unknownWhy := what + ' (line ' + intToStr(unknownLine) + ')';
end;

{ Notes the reason, and goes on as if there were none. }
procedure note;
var
  r: PReason;
  i, k: longint;
begin
  i := 0;
  while i < reasons.count do
  begin
    r := PReason(listGet(reasons, i));
    if (r^.line > unknownLine) or
       ((r^.line = unknownLine) and (r^.text >= unknownWhy)) then
      break;
    i := i + 1;
  end;
  r := nil;
  if i < reasons.count then
    r := PReason(listGet(reasons, i));
  if (r = nil) or (r^.text <> unknownWhy) then
  begin
    new(r);
    r^.line := unknownLine;
    r^.text := unknownWhy;
    listAdd(reasons, r);
    for k := reasons.count - 1 downto i + 1 do
      reasons.items^[k] := reasons.items^[k - 1];
    reasons.items^[i] := r;
  end;
  unknownWhy := '';
  { (what a clause or a call was in the middle of) }
  quiet := false;
  inClause := false;
  inEnsuresClause := false;
  inOld := false;
  recordResult := nil;
  listInit(quantified);
  listInit(bound);
  listInit(oldBound);
  listInit(boundLength);
  listInit(oldBoundLength);
  listInit(boundField);
  listInit(oldBoundField);
  listInit(names);
  listInit(expanding);
  listInit(reading);
end;

{ Ends the encoding where a statement or a clause failed; false when all the
  reasons are collected: this one is noted, and what follows is looked at. }
function stops: boolean;
begin
  if failed and collecting then
    note;
  stops := failed;
end;

{ What a reason calls a value of type t. }
function typeText(t: PType): string;
begin
  if t = nil then
    exit('a value of no known type');
  case t^.kind of
    tyClass: typeText := 'an object';
    tyClassRef: typeText := 'a class';
    tyInterface: typeText := 'an interface';
    tyPointer, tyNil: typeText := 'a pointer';
    tyRecord: typeText := 'a record';
    tySet: typeText := 'a set';
    tyFile: typeText := 'a file';
    tyRoutine: typeText := 'a routine';
    tyStringLit, tyShortString, tyAnsiString: typeText := 'a string';
    tyDynArray: typeText := 'a dynamic array';
    tyArray, tyOpenArray, tyArrayOfConst: typeText := 'an array';
    tySpan: typeText := 'a span';
    tyVector: typeText := 'a vector';
    tyReal: typeText := 'a real number';
    tyBoolean: typeText := 'a Boolean';
    tyUntyped: typeText := 'an untyped parameter';
    tyTask, tyToken, tyIterator: typeText := 'a task or iterator';
  else
    typeText := 'a number';
  end;
end;

{ What a reason calls the expression e. }
function exprText(e: PNode): string;
begin
  while e^.kind = nkParen do
    e := e^.inner;
  case e^.kind of
    nkNameRef:
      begin
        if e^.refDecl <> nil then
          if e^.refDecl^.kind = dkProperty then
            exit('a property');
        if e^.refWith = nil then
          exprText := typeText(e^.typ)
        else if e^.refWith^.isSelf then
          exprText := 'a field of Self (' + typeText(e^.typ) + ')'
        else
          exprText := 'a name from a with statement';
      end;
    nkIndex:
      if e^.idxProp <> nil then
        exprText := 'a property'
      else
        exprText := 'an element';
    nkField:
      begin
        if e^.fieldDecl <> nil then
          if e^.fieldDecl^.kind = dkProperty then
            exit('a property');
        exprText := 'a field (' + typeText(e^.typ) + ')';
      end;
    nkDeref: exprText := 'what a pointer points to';
    nkCall, nkIndirectCall, nkInherited: exprText := 'a call';
    nkSlice: exprText := 'a slice';
    nkNil: exprText := 'nil';
    nkAddrOf: exprText := 'an address';
    nkSetCtor: exprText := 'a set';
    nkTemplate: exprText := 'a template string';
    nkCondExpr: exprText := 'an ''if'' expression';
    nkCaseExpr: exprText := 'a ''case'' expression';
    nkTuple: exprText := 'a tuple';
    nkAwait: exprText := 'an ''await''';
    nkSpawn: exprText := 'a ''spawn''';
    nkPropagate: exprText := 'a ''?''';
    nkSafeNav: exprText := 'a ''?.''';
    nkCoalesce: exprText := 'a ''??''';
    nkMove: exprText := 'a ''move''';
    nkWithCopy: exprText := 'a changed copy of a record';
    nkAggregate: exprText := 'a list of values';
  else
    exprText := typeText(e^.typ);
  end;
end;

{ What a reason calls the statement s. }
function stmtText(s: PNode): string;
begin
  case s^.kind of
    nkRaise: stmtText := 'a ''raise''';
    nkForIn: stmtText := 'a ''for in'' loop';
    nkVarDecl: stmtText := 'a variable declared here';
    nkDestructure: stmtText := 'a tuple taken apart';
    nkLabeled: stmtText := 'a label';
    nkGoto: stmtText := 'a ''goto''';
    nkIndirectCallStmt: stmtText := 'a call of a member or a variable';
    nkExprStmt: stmtText := 'an ''await'' or a ''spawn''';
    nkScope: stmtText := 'a ''scope''';
    nkDetached: stmtText := 'a ''detached'' call';
    nkYield: stmtText := 'a ''yield''';
  else
    stmtText := 'a statement of another kind';
  end;
end;

{ Why a call of d, which the encoder does not follow, is not. }
function callText(d: PDecl): string;
begin
  callText := '';
  if d = nil then
    exit;
  if d^.kind = dkType then
    callText := ': a conversion'
  else if d^.kind = dkRoutine then
    if (d^.asyncType <> nil) or (d^.iterType <> nil) then
      callText := ': an async routine or iterator'
    else if d^.isVarArgs then
      callText := ': a varargs routine'
    else if (d^.ownerClass <> nil) or identValid(d^.methodClassName) then
      callText := ': a method'
    else
      callText := ': with these arguments'
  else if d^.kind <> dkBuiltin then
    callText := ': a routine in a variable';
end;

{ An integer as a term. }
function num(v: int64): string;
begin
  if v >= 0 then
    num := intToStr(v)
  else if v = -9223372036854775807 - 1 then
    num := '(- 9223372036854775808)'
  else
    num := '(- ' + intToStr(-v) + ')';
end;

function app1(const op, a: string): string;
begin
  app1 := '(' + op + ' ' + a + ')';
end;

function app(const op, a, b: string): string;
begin
  app := '(' + op + ' ' + a + ' ' + b + ')';
end;

function both(const a, b: string): string;
begin
  if (a = 'false') or (b = 'false') then
    both := 'false'
  else if a = 'true' then
    both := b
  else if b = 'true' then
    both := a
  else
    both := app('and', a, b);
end;

function implies(const a, b: string): string;
begin
  if a = 'true' then
    implies := b
  else
    implies := app('=>', a, b);
end;

function noValues: TValues;
var
  v: TValues;
begin
  v.sort := 0;
  v.minValue := 0;
  v.maxValue := 0;
  v.maxUnsigned := false;
  v.bits := 0;
  v.isSigned := true;
  v.isCharacter := false;
  noValues := v;
end;

function range(lo, hi: int64): TValues;
var
  v: TValues;
begin
  v := noValues;
  v.sort := sortInt;
  v.minValue := lo;
  v.maxValue := hi;
  range := v;
end;

function characters(last: int64): TValues;
var
  v: TValues;
begin
  v := range(0, last);
  v.isCharacter := true;
  characters := v;
end;

function integerValues(bits: longint; isSigned: boolean): TValues;
var
  v: TValues;
begin
  v := range(0, 0);
  case bits of
    8: if isSigned then v := range(-128, 127) else v := range(0, 255);
    16: if isSigned then v := range(-32768, 32767) else v := range(0, 65535);
    32: if isSigned then v := range(-2147483647 - 1, 2147483647)
        else v := range(0, 4294967295);
  else
    if isSigned then
      v := range(-9223372036854775807 - 1, 9223372036854775807)
    else
      v.maxUnsigned := true;
  end;
  v.bits := bits;
  v.isSigned := isSigned;
  integerValues := v;
end;

function loText(const v: TValues): string;
begin
  loText := num(v.minValue);
end;

function hiText(const v: TValues): string;
begin
  if v.maxUnsigned then
    hiText := '18446744073709551615'
  else
    hiText := num(v.maxValue);
end;

function valuesOf(t: PType): TValues;
var
  v: TValues;
begin
  valuesOf := noValues;
  if t = nil then
    exit;
  case t^.kind of
    tySubrange:
      if (getBase(t^.host)^.kind <> tyBoolean) and
         (valuesOf(t^.host).sort <> 0) then
        valuesOf := range(t^.lo, t^.hi);
    tyInteger: valuesOf := integerValues(t^.bits, t^.isSigned);
    tyBoolean:
      begin
        v := noValues;
        v.sort := sortBool;
        valuesOf := v;
      end;
    tyChar: valuesOf := characters(255);
    tyWideChar: valuesOf := characters(65535);
    tyEnum: valuesOf := range(t^.enumLo, t^.enumHi);
    tyReal:
      begin
        v := noValues;
        if t^.realBits = 64 then
          v.sort := sortFP64
        else if t^.realBits = 32 then
          v.sort := sortFP32;
        valuesOf := v;
      end;
    tyPointer, tyNil, tyClass:
      begin
        v := noValues;
        v.sort := sortPtr;
        valuesOf := v;
      end;
  else
  end;
end;

{ The number that the term is, if it is a plain numeral (at most 18 digits). }
function numeral(const t: string; var n: int64): boolean;
var
  i: longint;
begin
  numeral := false;
  if (t = '') or (length(t) > 18) then
    exit;
  for i := 1 to length(t) do
    if (t[i] < '0') or (t[i] > '9') then
      exit;
  n := 0;
  for i := 1 to length(t) do
    n := n * 10 + (ord(t[i]) - 48);
  numeral := true;
end;

{ Where the term of t that starts at i ends (the character after it). }
function termEnd(const t: string; i: longint): longint;
var
  depth: longint;
begin
  depth := 0;
  while i <= length(t) do
  begin
    if t[i] = '(' then
      depth := depth + 1
    else if t[i] = ')' then
    begin
      depth := depth - 1;
      if depth < 0 then
        exit(i);
      if depth = 0 then
        exit(i + 1);
    end
    else if (t[i] = ' ') and (depth = 0) then
      exit(i);
    i := i + 1;
  end;
  termEnd := i;
end;

{ The operands of t, "(op a)" or "(op a b)" with a one-character op. }
function operands(const t: string; var op: char; var a, b: string): boolean;
var
  e, f: longint;
begin
  operands := false;
  if length(t) < 5 then
    exit;
  if (t[1] <> '(') or (t[3] <> ' ') then
    exit;
  op := t[2];
  e := termEnd(t, 4);
  a := copy(t, 4, e - 4);
  b := '';
  if e <= length(t) then
    if t[e] = ' ' then
    begin
      f := termEnd(t, e + 1);
      b := copy(t, e + 1, f - e - 1);
      e := f;
    end;
  if e = length(t) then
    operands := t[e] = ')';
end;

{ The number that t is, if it is made of numerals with + - * (and every step
  is small: none can overflow here). }
function constantTerm(const t: string; var n: int64): boolean;
const
  big = int64(1) shl 61;
  half = int64(1) shl 30;
var
  op: char;
  a, b: string;
  x, y: int64;
begin
  constantTerm := false;
  if numeral(t, n) then
    exit(n < big);
  if not operands(t, op, a, b) then
    exit;
  if (op <> '+') and (op <> '-') and (op <> '*') then
    exit;
  if not constantTerm(a, x) then
    exit;
  if b = '' then
  begin
    n := -x;
    exit(op = '-');
  end;
  if not constantTerm(b, y) then
    exit;
  if op = '*' then
  begin
    if (x <= -half) or (x >= half) or (y <= -half) or (y >= half) then
      exit;
    n := x * y;
  end
  else if op = '+' then
    n := x + y
  else
    n := x - y;
  constantTerm := (n > -big) and (n < big);
end;

{ t, as a numeral if it is a constant: `Size - 1` is as good as its value. }
function folded(const t: string): string;
var
  n: int64;
begin
  if constantTerm(t, n) then
    folded := num(n)
  else
    folded := t;
end;

{ Is t a multiple of s, as it is written? }
function multipleOf(const t: string; s: int64): boolean;
var
  n: int64;
  op: char;
  a, b: string;
begin
  multipleOf := false;
  if s = 1 then
    exit(true);
  if constantTerm(t, n) then
    exit(n mod s = 0);
  if not operands(t, op, a, b) then
    exit;
  if b = '' then
    exit;
  if op = '*' then
    exit(multipleOf(a, s) or multipleOf(b, s));
  multipleOf := ((op = '+') or (op = '-')) and multipleOf(a, s) and
                multipleOf(b, s);
end;

{ t / s, for a t that is a multiple of s. }
function quotient(const t: string; s: int64): string;
var
  n: int64;
  op: char;
  a, b: string;
begin
  if s = 1 then
    exit(folded(t));
  if constantTerm(t, n) then
    exit(num(n div s));
  if operands(t, op, a, b) then
    if op = '*' then
    begin
      if constantTerm(a, n) then
        if n = s then
          exit(b);
      if constantTerm(b, n) then
        if n = s then
          exit(a);
    end;
  quotient := app('div', t, num(s));
end;

{ x's two's complement wrap into v's type. }
function wrap(const x: string; const v: TValues): string;
var
  size, half: string;
  n: int64;
begin
  if constantTerm(x, n) then
    if (n >= v.minValue) and (v.maxUnsigned or (n <= v.maxValue)) then
      exit(num(n));
  case v.bits of
    8: begin size := '256'; half := '128'; end;
    16: begin size := '65536'; half := '32768'; end;
    32: begin size := '4294967296'; half := '2147483648'; end;
  else
    begin
      size := '18446744073709551616';
      half := '9223372036854775808';
    end;
  end;
  if not v.isSigned then
    wrap := app('mod', x, size)
  else
    wrap := app('-', app('mod', app('+', x, half), size), half);
end;

{ (an array of arrays: 10 more for each inner dimension) }
function sortName(sort: longint): string;
begin
  if sort > 10 then
    exit('(Array Int ' + sortName(sort - 10) + ')');
  case sort of
    sortInt: sortName := 'Int';
    sortBool: sortName := 'Bool';
    sortIntArray: sortName := '(Array Int Int)';
    sortFP64: sortName := '(_ FloatingPoint 11 53)';
    sortFPArray: sortName := '(Array Int (_ FloatingPoint 11 53))';
    sortFP32: sortName := '(_ FloatingPoint 8 24)';
    sortSingleArray: sortName := '(Array Int (_ FloatingPoint 8 24))';
    sortPtr: sortName := 'Ptr';
    sortPtrArray: sortName := '(Array Int Ptr)';
  else
    sortName := '(Array Int Bool)';
  end;
end;

{ base.n, not used before. }
function nextName(const base: string): string;
var
  i: longint;
  c: PCounter;
begin
  c := nil;
  for i := 0 to counters.count - 1 do
    if PCounter(listGet(counters, i))^.name = base then
      c := PCounter(listGet(counters, i));
  if c = nil then
  begin
    new(c);
    c^.name := base;
    c^.count := 0;
    listAdd(counters, c);
  end;
  nextName := base + '.' + intToStr(c^.count);
  c^.count := c^.count + 1;
end;

function declare(const base: string; sort: longint): string;
var
  name: string;
begin
  if (sort >= sortPtr) and (sort mod 10 in [sortPtr, sortPtrArray]) then
    usesPtr := true;
  if sort = sortPtr then { (a report says nil or not nil: see the runner) }
    name := nextName(base + '^')
  else
    name := nextName(base);
  bufAdd(script, '(declare-const ' + name + ' ' + sortName(sort) + ')' + #10);
  declare := name;
end;

procedure assume(const term: string);
begin
  bufAdd(script, '(assert ' + term + ')' + #10);
end;

{ term is true, but hard to reason about (it ranges over characters): the
  solver is first asked without it. }
{ A comment: can the path be taken with all that is assumed up to there? If not,
  what is proved after it says nothing. what: 'requires', or 'before F' and
  'after F', around the assumption of what F ensures. (The runner asks it in a
  script of its own.) }
procedure reach(const what: string; loc: TLoc);
var
  fid, line, col: longint;
begin
  if path = 'false' then
    exit;
  smPresumed(loc, fid, line, col);
  bufAdd(script, '; reach ' + intToStr(line) + ':' + intToStr(col) + ' ' +
                 what + ': ' + path + #10);
end;

{ The routine d among those verified in this run, or nil. }
function hereAs(d: PDecl): PHere;
var
  i: longint;
begin
  hereAs := nil;
  for i := 0 to here.count - 1 do
    if PHere(listGet(here, i))^.decl = d then
      exit(PHere(listGet(here, i)));
end;

procedure assumeExact(const term: string);
begin
  bufAdd(script, '; weaker: (assert true)' + #10 + '(assert ' + term + ')' +
         #10);
end;

{ A name for the integer term, which is used more than once. }
function named(const base, term: string): string;
var
  c: string;
begin
  if (quantified.count > 0) or (pos(' ', term) = 0) then
    exit(term);
  c := declare(base, sortInt);
  assume(app('=', c, term));
  named := c;
end;

{ term must be in v's range. }
function within(const term: string; const v: TValues): string;
begin
  within := app('and', app('<=', loText(v), term), app('<=', term, hiText(v)));
end;

function varAt(i: longint): PVerVar;
begin
  varAt := PVerVar(listGet(vars, i));
end;

{ The name the constants of a variable are made from. }
function baseName(i: longint): string;
var
  v: PVerVar;
  s: string;
begin
  v := varAt(i);
  s := nameStr(v^.decl^.ident.name);
  if v^.field <> nil then
    s := s + '.' + nameStr(v^.field^.ident.name);
  if v^.isLive then
    s := s + '.live';
  if v^.isFreed then
    s := s + '.freed';
  if v^.isOwner then
    s := s + '.owner';
  if v^.isLength then
    s := s + '.len';
  baseName := s;
end;

function isParamDecl(d: PDecl): boolean;
begin
  isParamDecl := d^.varKind in [vkValueParam, vkVarParam, vkConstParam];
end;

{ (text: where a string is wanted, what the result is; else nil) }
{ on: what a method is called on (onNone, onSelf, onInherited) }
function invoke(written: PDecl; const args: TPtrList; loc: TLoc;
                text: PArrayTerm; on_: longint): string; forward;

function newStr(const s: string): PStr;
var
  p: PStr;
begin
  new(p);
  p^.text := s;
  newStr := p;
end;

function checkKind(const message: string): string;
begin
  if pos('overflow', message) > 0 then
    checkKind := 'overflow'
  else if pos('division by zero', message) > 0 then
    checkKind := 'div'
  else if pos('index out of', message) > 0 then
    checkKind := 'index'
  else if pos('out of range', message) > 0 then
    checkKind := 'range'
  else
    checkKind := '';
end;

{ A variable in a report. }
function shown(v: PVerVar): string;
var
  who: string;
begin
  who := nameStr(v^.decl^.ident.spelling);
  if v^.text <> '' then
    who := v^.text
  else if v^.field <> nil then
    who := who + '.' + nameStr(v^.field^.ident.spelling);
  if v^.isLength then
    who := 'Length(' + who + ')';
  shown := who;
end;

function inDecls(const list: TPtrList; d: PDecl): boolean;
var
  i: longint;
begin
  inDecls := false;
  for i := 0 to list.count - 1 do
    if listGet(list, i) = pointer(d) then
      exit(true);
end;

procedure addDecl(var list: TPtrList; d: PDecl);
begin
  if not inDecls(list, d) then
    listAdd(list, d);
end;

{ While a program's statements are encoded: does it declare d? }
function ownsVar(d: PDecl): boolean;
begin
  ownsVar := isBlock and inDecls(owned, d);
end;

{ What a value of type v in d, or in a part of it, is when the program starts;
  '' when that is not known. }
function startOf(d: PDecl; const v: TValues): string;
begin
  startOf := '';
  if not fromZero or not ownsVar(d) then
    exit;
  if d^.init <> nil then
  begin
    if (d^.initValue.kind = ckOrdinal) and not isFloat(v.sort) then
      if v.sort <> sortBool then
        startOf := num(d^.initValue.intVal)
      else if d^.initValue.intVal <> 0 then
        startOf := 'true'
      else
        startOf := 'false'
    else if (d^.initValue.kind = ckReal) and isFloat(v.sort) then
      startOf := floatLiteral(d^.initValue.realVal, v.sort);
  end
  else if v.sort = sortBool then
    startOf := 'false'
  else if isFloat(v.sort) then
    startOf := floatLiteral(0, v.sort)
  else
    startOf := '0';
end;

procedure checkThen(const goal, message: string; loc: TLoc; assumeIt: boolean);
var
  fid, line, col, i: longint;
  term, inputs: string;
  v: PVerVar;
begin
  if failed or (path = 'false') or quiet then
    exit;
  smPresumed(loc, fid, line, col);
  term := implies(path, goal);
  for i := quantified.count - 1 downto 0 do
    term := '(forall ((' + PQuant(listGet(quantified, i))^.name + ' Int)) (=> ' +
            PQuant(listGet(quantified, i))^.range + ' ' + term + '))';
  inputs := '';
  for i := 0 to vars.count - 1 do
  begin
    v := varAt(i);
    if (isParamDecl(v^.decl) or (v^.decl^.owner <> cur)) and
       not v^.isArray and not v^.isCell and not v^.isSole and
       (startOf(v^.decl, v^.values) = '') then
      inputs := inputs + ' ' + shown(v) + '=' + v^.initial;
  end;
  for i := 0 to shownReads.count - 1 do
    inputs := inputs + ' ' + PFieldRead(listGet(shownReads, i))^.term + '=' +
              PFieldRead(listGet(shownReads, i))^.name;
  if inputs <> '' then { (what a counterexample gives values to) }
    bufAdd(script, '; values:' + inputs + #10);
  bufAdd(script, '(push 1)' + #10 + '(echo "' + intToStr(line) + ':' +
         intToStr(col) + ' ' + message + '")' + #10 + '(assert (not ' + term +
         '))' + #10 + '(check-sat)' + #10 + '(pop 1)' + #10);
  obligations := obligations + 1;
  if strictOn and (checkKind(message) <> '') then
    listAdd(checkKeys, intern(smFileName(fid) + ':' + intToStr(line) + ':' +
                              intToStr(col) + ':' + checkKind(message)));
  if assumeIt then
    assume(term);
end;

procedure check(const goal, message: string; loc: TLoc);
begin
  checkThen(goal, message, loc, true);
end;

function overflowChecks(loc: TLoc): boolean;
begin
  overflowChecks := checkEnabled(swOverflow, loc, overflowOn);
end;

function wraps(loc: TLoc): boolean;
begin
  wraps := checkEnabled(swWrap, loc, false);
end;

{ The variable's index, declaring its initial value when first met. }
function isDigits(const s: string): boolean;
var
  i: longint;
begin
  isDigits := s <> '';
  for i := 1 to length(s) do
    if (s[i] < '0') or (s[i] > '9') then
      isDigits := false;
end;

{ 2^k, for k up to 64, as a term. }
function pow2(k: longint): string;
begin
  if k = 64 then
    pow2 := '18446744073709551616'
  else
    pow2 := uintToStr(int64(1) shl k);
end;

{ a and b within 0..the largest of v: numbers that are not negative and that
  v holds. }
function plainNumber(const x: string; const v: TValues): string;
begin
  plainNumber := app('and', app('<=', '0', x), app('<=', x, hiText(v)));
end;

{ x (an integer) as the w bits of its two's complement, a bit vector. }
function bitsOf(const x: string; w: longint): string;
begin
  bitsOf := '((_ int2bv ' + intToStr(w) + ') ' + x + ')';
end;

{ l and r, and, or or xor of two integers (two's complement) in t's width.
  x and (2^k - 1) is the low k bits, a mod. }
function bitwise(op: TBinaryOp; const l, r: string; const t: TValues): string;
var
  w, k: longint;
  a, b, mask: int64;
  ca, cb: boolean;
  f: string;
begin
  w := t.bits;
  a := 0;
  b := 0;
  ca := numeral(l, a);
  cb := numeral(r, b);
  { identities that need no solver: x and x, x or x, x xor x; and 0, or 0,
    xor 0 }
  if l = r then
  begin
    if op = boXor then
      exit('0');
    exit(wrap(l, t));
  end;
  if (ca and (a = 0)) or (cb and (b = 0)) then
  begin
    if op = boAnd then
      exit('0');
    if ca and (a = 0) then
      exit(wrap(r, t));
    exit(wrap(l, t));
  end;
  if (op = boAnd) and (ca or cb) then
  begin
    if ca then
      mask := a
    else
      mask := b;
    if w < 64 then
      mask := mask and ((int64(1) shl w) - 1);
    if mask = 0 then
      exit('0');
    if ((mask + 1) and mask) = 0 then
    begin
      k := 0;
      while (k < 64) and ((mask shr k) <> 0) do
        k := k + 1;
      if k < w then
      begin
        if ca then
          exit(app('mod', r, pow2(k)));
        exit(app('mod', l, pow2(k)));
      end;
      if ca then
        exit(wrap(r, t));
      exit(wrap(l, t));
    end;
  end;
  if op = boAnd then
    f := 'bvand'
  else if op = boOr then
    f := 'bvor'
  else
    f := 'bvxor';
  bitwise := wrap('(bv2nat (' + f + ' ' + bitsOf(l, w) + ' ' + bitsOf(r, w) +
                  '))', t);
end;

{ l shl or shr c in t's width (A8, A9): the count is taken modulo the width;
  shr is logical. l is a value of t, so a shr by 1 or more fits t and needs no
  wrap; the bits of a negative l are l + 2^w. (Written without mod and bit
  vectors: older solvers do not answer those.) }
function shift(left: boolean; const l, c: string; const t: TValues): string;
var
  w, k: longint;
  n: int64;
  known: boolean;
  u, f: string;
begin
  w := t.bits;
  n := 0;
  known := numeral(c, n);
  if left then
  begin
    if known then
      shift := wrap(app('*', l, pow2(n mod w)), t)
    else
      shift := wrap('(bv2nat (bvshl ' + bitsOf(l, w) + ' ' +
                    bitsOf(app('mod', c, intToStr(w)), w) + '))', t);
    exit;
  end;
  if t.isSigned then
    u := '(ite (>= pas_x 0) pas_x (+ pas_x ' + pow2(w) + '))'
  else
    u := 'pas_x';
  if known then
  begin
    k := n mod w;
    if k = 0 then
      exit(l);
    exit('(let ((pas_x ' + l + ')) (div ' + u + ' ' + pow2(k) + '))');
  end;
  f := '(div pas_u ' + pow2(w - 1) + ')';
  for k := w - 2 downto 1 do
    f := '(ite (= pas_k ' + intToStr(k) + ') (div pas_u ' + pow2(k) + ') ' +
         f + ')';
  f := '(ite (= pas_k 0) pas_x ' + f + ')';
  shift := '(let ((pas_x ' + l + ') (pas_k ' + app('mod', c, intToStr(w)) +
           ')) (let ((pas_u ' + u + ')) ' + f + '))';
end;

{ The compiled program does QWord with a signed number as unsigned (-1 < q is
  false), which the integers of the encoding do not: not encoded. (A constant
  that is not negative is the same either way.) }
function unsignedWithSigned(const a: TValues; const aTerm: string;
                            const b: TValues; const bTerm: string): boolean;
begin
  unsignedWithSigned :=
    (a.maxUnsigned and (b.minValue < 0) and not isDigits(bTerm)) or
    (b.maxUnsigned and (a.minValue < 0) and not isDigits(aTerm));
end;

function arrayOf(t: PType; var a: TArrayInfo): boolean;
var
  index: TValues;
  elem: PType;
  row: TArrayInfo;
  i: longint;
begin
  arrayOf := false;
  a.innerCount := 0;
  a.isStatic := false;
  a.isDyn := false;
  a.isString := false;
  a.capacity := 2147483647;
  a.lo := 0;
  a.hi := -1;
  a.elem := noValues;
  if t = nil then
    exit;
  case t^.kind of
    tyArray:
      begin
        index := valuesOf(t^.indexType);
        if index.sort <> sortInt then
          exit;
        a.isStatic := true;
        a.lo := index.minValue;
        a.hi := index.maxValue;
        elem := t^.elementType;
      end;
    tyOpenArray: elem := t^.openElement;
    tyDynArray:
      begin
        a.isDyn := true;
        elem := t^.dynElement;
      end;
    tyShortString:
      begin
        a.isString := true;
        a.capacity := t^.maxLength;
      end;
    tyAnsiString: a.isString := true;
  else
    exit;
  end;
  if a.isString then
    a.elem := characters(255)
  else
    a.elem := valuesOf(elem);
  if not a.isString and (a.elem.sort = 0) then
    if arrayOf(elem, row) then
      if row.isStatic and (row.innerCount < maxInner) then
      begin
        a.elem := row.elem;
        a.innerCount := row.innerCount + 1;
        a.innerLo[0] := row.lo;
        a.innerHi[0] := row.hi;
        for i := 0 to row.innerCount - 1 do
        begin
          a.innerLo[i + 1] := row.innerLo[i];
          a.innerHi[i + 1] := row.innerHi[i];
        end;
      end;
  arrayOf := a.elem.sort <> 0;
end;

function arraySort(const a: TArrayInfo): longint;
begin
  if a.elem.sort = sortInt then
    arraySort := sortIntArray + 10 * a.innerCount
  else if a.elem.sort = sortFP64 then
    arraySort := sortFPArray + 10 * a.innerCount
  else if a.elem.sort = sortFP32 then
    arraySort := sortSingleArray + 10 * a.innerCount
  else if a.elem.sort = sortPtr then
    arraySort := sortPtrArray + 10 * a.innerCount
  else
    arraySort := sortBoolArray + 10 * a.innerCount;
end;

{ The array that an element of a is. }
procedure toRow(var a: TArrayInfo);
var
  i: longint;
begin
  a.isStatic := true;
  a.isDyn := false;
  a.lo := a.innerLo[0];
  a.hi := a.innerHi[0];
  a.innerCount := a.innerCount - 1;
  for i := 0 to a.innerCount - 1 do
  begin
    a.innerLo[i] := a.innerLo[i + 1];
    a.innerHi[i] := a.innerHi[i + 1];
  end;
end;

function sameInner(const a, b: TArrayInfo): boolean;
var
  i: longint;
begin
  sameInner := a.innerCount = b.innerCount;
  if a.innerCount = b.innerCount then
    for i := 0 to a.innerCount - 1 do
      if (a.innerLo[i] <> b.innerLo[i]) or (a.innerHi[i] <> b.innerHi[i]) then
        sameInner := false;
end;

{ A static array, as a record's field can be one. }
function fieldArray(t: PType; var a: TArrayInfo): boolean;
begin
  fieldArray := false;
  if valuesOf(t).sort = 0 then
    if arrayOf(t, a) then
      fieldArray := a.isStatic;
end;

{ The same for a field of Self, which can also be a string. }
function selfArray(t: PType; var a: TArrayInfo): boolean;
begin
  selfArray := false;
  if valuesOf(t).sort = 0 then
    if arrayOf(t, a) then
      selfArray := a.isStatic or a.isString or a.isDyn;
end;

function sameValues(const x, y: TValues): boolean;
begin
  sameValues := (x.sort = sortInt) and (y.sort = sortInt) and
    ((x.bits <> 0) or x.isCharacter) and (x.bits = y.bits) and
    (x.isCharacter = y.isCharacter) and (x.minValue = y.minValue) and
    (x.maxValue = y.maxValue) and (x.maxUnsigned = y.maxUnsigned);
end;

{ Do a and b hold the same integers (or characters), or static arrays of them,
  and each a value whatever its bits are? }
function sameBits(a, b: PType): boolean;
var
  x, y: TValues;
  p, q: TArrayInfo;
begin
  sameBits := false;
  x := valuesOf(a);
  y := valuesOf(b);
  if (x.sort <> 0) or (y.sort <> 0) then
    exit(sameValues(x, y));
  if not fieldArray(a, p) then
    exit;
  if not fieldArray(b, q) then
    exit;
  sameBits := sameValues(p.elem, q.elem) and (p.lo = q.lo) and
              (p.hi = q.hi) and sameInner(p, q);
end;

function variantFixed(p: PVariantPart; i: longint): TPtrList;
begin
  variantFixed := PVariant(listGet(p^.variants, i))^.fields^.fixed;
end;

{ How many fields of a record with variants are followed: its fixed ones and
  those of the first variant, which the others are laid over (O14). 0: it is not
  followed (a tag field, variants in the first one, or a field there that does
  not hold a value whatever its bits are). }
function variantFields(t: PType): longint;
var
  p: PVariantPart;
  first: TPtrList;
  i, n: longint;
  f: PDecl;
begin
  variantFields := 0;
  p := t^.fieldList^.variant;
  if (p^.tag <> nil) or (p^.variants.count = 0) then
    exit;
  if PVariant(listGet(p^.variants, 0))^.fields^.variant <> nil then
    exit;
  first := variantFixed(p, 0);
  n := t^.fieldList^.fixed.count;
  if (first.count = 0) or (t^.allFields.count < n + first.count) then
    exit;
  for i := 0 to first.count - 1 do
  begin
    f := PDecl(listGet(first, i));
    if not sameBits(f^.fieldType, f^.fieldType) then
      exit;
    if PDecl(listGet(t^.allFields, n + i)) <> f then
      exit;
  end;
  variantFields := n + first.count;
end;

{ A record whose fields can be taken one by one: not a union, not one with
  methods or operators. }
function isRecordOf(t: PType): boolean;
begin
  isRecordOf := false;
  if (t = nil) or (t^.kind <> tyRecord) then
    exit;
  if (t^.memberTable <> nil) or t^.isUnionRecord then
    exit;
  if t^.fieldList <> nil then
    if t^.fieldList^.variant <> nil then
      if variantFields(t) = 0 then
        exit;
  isRecordOf := true;
end;

{ The field of a t that f is a name of: a field of a later variant is the one of
  the first at its place if the fields up to it are the same (O14). Another one
  is not followed: f. }
function followed(t: PType; f: PDecl): PDecl;
var
  p: PVariantPart;
  first, other: TPtrList;
  i, k: longint;
begin
  followed := f;
  if (f = nil) or not isRecordOf(t) then
    exit;
  if t^.fieldList = nil then
    exit;
  p := t^.fieldList^.variant;
  if p = nil then
    exit;
  first := variantFixed(p, 0);
  for i := 1 to p^.variants.count - 1 do
  begin
    other := variantFixed(p, i);
    k := 0;
    while (k < first.count) and (k < other.count) do
    begin
      if not sameBits(PDecl(listGet(first, k))^.fieldType,
                      PDecl(listGet(other, k))^.fieldType) then
        break;
      if PDecl(listGet(other, k)) = f then
        exit(PDecl(listGet(first, k)));
      k := k + 1;
    end;
  end;
end;

{ The fields of a record or class type, in order. }
function typeFieldCount(t: PType): longint;
begin
  if t^.kind = tyClass then
    typeFieldCount := t^.classAllFields.count
  else
  begin
    typeFieldCount := t^.allFields.count;
    if t^.fieldList <> nil then
      if t^.fieldList^.variant <> nil then
        typeFieldCount := variantFields(t);
  end;
end;

function typeFieldAt(t: PType; i: longint): PDecl;
begin
  if t^.kind = tyClass then
    typeFieldAt := PDecl(listGet(t^.classAllFields, i))
  else
    typeFieldAt := PDecl(listGet(t^.allFields, i));
end;

{ How many times d is in the list. }
function countIn(const l: TPtrList; d: PDecl): longint;
var
  i, n: longint;
begin
  n := 0;
  for i := 0 to l.count - 1 do
    if PDecl(listGet(l, i)) = d then
      n := n + 1;
  countIn := n;
end;

{ The number of object variable d (its place, 1-based; 0: none). }
function idOf(d: PDecl): longint;
var
  i: longint;
begin
  idOf := 0;
  for i := 0 to objList.count - 1 do
    if PDecl(listGet(objList, i)) = d then
      exit(i + 1);
end;

{ The term of of[k] where code is k + 1 (elseTerm for 0). }
function pickTerm(const code: string; const items: TPtrList;
                  const elseTerm: string): string;
var
  k: longint;
  t: string;
begin
  t := elseTerm;
  for k := items.count - 1 downto 0 do
    t := '(ite (= ' + code + ' ' + intToStr(k + 1) + ') ' +
         PStr(listGet(items, k))^.text + ' ' + t + ')';
  pickTerm := t;
end;

{ An owned field of a class type (G2): its slot holds the number of the
  object variable it holds, or 0. }
function ownedSlot(f: PDecl): boolean;
begin
  ownedSlot := f^.isOwned and (f^.fieldType <> nil) and
               (f^.fieldType^.kind = tyClass);
end;

function isObjectRec(t: PType; var seen: TPtrList): boolean;
var
  k: PType;
  i: longint;
  m, f: PDecl;
  v: TValues;
begin
  isObjectRec := false;
  if (t = nil) or (t^.kind <> tyClass) then
    exit;
  if t^.classInterfaces.count > 0 then
    exit;
  if countIn(seen, PDecl(t)) > 0 then { (a class that owns its own type) }
    exit(true);
  listAdd(seen, t);
  k := t;
  while (k <> nil) and (k^.classParent <> nil) do
  begin
    for i := 0 to k^.classMembers.count - 1 do
    begin
      m := PDecl(listGet(k^.classMembers, i));
      if m^.kind = dkRoutine then
        if (m^.methodKind = mtConstructor) or (m^.methodKind = mtDestructor) or
           (nameStr(m^.ident.name) = 'free') then
          exit;
    end;
    k := k^.classParent;
  end;
  for i := 0 to t^.classAllFields.count - 1 do
  begin
    f := PDecl(listGet(t^.classAllFields, i));
    if ownedSlot(f) then
    begin
      if not isObjectRec(f^.fieldType, seen) then
        exit;
      continue;
    end;
    v := valuesOf(f^.fieldType);
    if (v.sort = 0) or isFloat(v.sort) or (v.sort = sortPtr) then
      exit;
  end;
  isObjectRec := true;
end;

{ A class whose objects are followed (H8-G1, G2): every field a number, a
  Boolean...  or an owned object of such a class; no constructor, destructor
  or Free of its own, so Create zeroes the fields and Free does nothing else. }
function isObjectOf(t: PType): boolean;
var
  seen: TPtrList;
begin
  listInit(seen);
  isObjectOf := isObjectRec(t, seen);
  listFree(seen);
end;

{ Are all its fields numbers, Booleans... or static arrays of them: may it be
  copied as they are? }
function plain(t: PType): boolean;
var
  i: longint;
  f: PType;
  a: TArrayInfo;
begin
  plain := true;
  for i := 0 to typeFieldCount(t) - 1 do
  begin
    f := typeFieldAt(t, i)^.fieldType;
    if typeFieldAt(t, i)^.isOwned then
      plain := false;
    if valuesOf(f).sort = 0 then
      if not fieldArray(f, a) then
        plain := false;
  end;
end;

function newVar(d: PDecl; const v: TValues; const c: string): PVerVar;
var
  w: PVerVar;
begin
  new(w);
  w^.decl := d;
  w^.values := v;
  w^.initial := c;
  w^.isArray := false;
  w^.isLength := false;
  w^.isLive := false;
  w^.isFreed := false;
  w^.isOwner := false;
  w^.isSole := false;
  w^.isHeap := false;
  w^.isCell := false;
  w^.heap := -1;
  w^.own := -1;
  w^.object_ := '';
  w^.text := '';
  w^.lengthVar := -1;
  w^.soleVar := -1;
  w^.field := nil;
  w^.part := 0;
  newVar := w;
end;

function isSelf(d: PDecl): boolean; forward;

{ The variable that says if the dynamic array i is another variable's too. }
procedure addSole(i: longint; yes: boolean; part: longint);
var
  v: TValues;
  w: PVerVar;
begin
  v := noValues;
  v.sort := sortBool;
  if yes then
    w := newVar(varAt(i)^.decl, v, 'true')
  else
    w := newVar(varAt(i)^.decl, v, 'false');
  w^.isSole := true;
  w^.field := varAt(i)^.field;
  w^.part := part;
  varAt(i)^.soleVar := vars.count;
  listAdd(vars, w);
end;

{ May d hold what its type cannot, as nothing was stored in it yet? (A variable
  of the routine; of a program, one of type 1..9 starts as 0.) }
function unsetAtStart(d: PDecl): boolean;
begin
  if isBlock then
    unsetAtStart := ownsVar(d)
  else
    unsetAtStart := (d^.owner = cur) and not isParamDecl(d);
end;

{ The array of a's sort with z in every place. }
function constArray(const a: TArrayInfo; z: string): string;
var
  i, sort: longint;
begin
  sort := arraySort(a) - 10 * a.innerCount;
  for i := 0 to a.innerCount do
  begin
    z := '((as const ' + sortName(sort) + ') ' + z + ')';
    sort := sort + 10;
  end;
  constArray := z;
end;

{ The array a of d's that term is: all zeros when the program starts. }
procedure startArray(d: PDecl; const a: TArrayInfo; const term: string);
var
  z: string;
begin
  if (d^.init <> nil) or not a.isStatic then
    exit;
  z := startOf(d, a.elem);
  if z <> '' then
    assume(app('=', term, constArray(a, z)));
end;

{ Is d a variable whose object is followed (see isObjectRec)? What it holds is
  its flags and owner, not a pointer. }
function tracked(d: PDecl): boolean;
begin
  tracked := false;
  if isSelf(d) or not isObjectOf(d^.varType) then
    exit;
  if (d^.owner <> cur) or isParamDecl(d) or (d^.init <> nil) and not d^.isInitVar then
    exit;
  tracked := not (d^.captured or (d^.absTarget <> nil) or d^.varExternal or
                  d^.isOwned);
end;

function variable(d: PDecl; loc: TLoc): longint;
var
  i: longint;
  v, start, lengths: TValues;
  c, len: string;
  w, l: PVerVar;
  info: TArrayInfo;
  isArray, isLocal, known, empty: boolean;
begin
  if scouting then
    addDecl(mine.named, d);
  { (not what is known of an object variable: it has no value here) }
  for i := 0 to vars.count - 1 do
    if (varAt(i)^.decl = d) and (varAt(i)^.field = nil) and
       not (varAt(i)^.isLive or varAt(i)^.isFreed or varAt(i)^.isOwner) then
      exit(i);
  variable := -1;
  if expanding.count > 0 then
    if PDecl(listGet(expanding, expanding.count - 1))^.resultVar = d then
    begin
      unsupported('the result of ''' +
                  nameStr(PDecl(listGet(expanding,
                                        expanding.count - 1))^.ident.spelling) +
                  ''' before it is set', loc);
      exit;
    end;
  if d^.isOwned then { (storing in it, or leaving it, frees what it holds) }
  begin
    unsupported('an owned variable: ''' + nameStr(d^.ident.spelling) + '''',
                loc);
    exit;
  end;
  v := valuesOf(d^.varType);
  if v.sort = sortPtr then
    if tracked(d) or isSelf(d) then
    begin
      unsupported('the object ''' + nameStr(d^.ident.spelling) +
                  ''' as a value', loc);
      exit;
    end;
  isArray := false;
  if v.sort = 0 then
    isArray := arrayOf(d^.varType, info);
  if (v.sort = 0) and not isArray then
  begin
    unsupported('a variable of this type: ''' + nameStr(d^.ident.spelling) +
                ''' (' + typeText(d^.varType) + ')', loc);
    exit;
  end;
  if (d^.absTarget <> nil) or d^.varExternal then
  begin
    unsupported('an absolute or external variable: ''' +
                nameStr(d^.ident.spelling) + '''', loc);
    exit;
  end;
  { (a typed constant keeps its value between calls: like a global) }
  isLocal := (d^.owner = cur) and not isParamDecl(d) and
             ((d^.init = nil) or d^.isInitVar);
  if isArray then
    v.sort := arraySort(info);
  c := '';
  if not isArray then
    c := startOf(d, v);
  known := c <> '';
  if not known then
    c := declare(nameStr(d^.ident.name), v.sort);
  if (v.sort = sortInt) and not known then
  begin
    { a parameter or a global holds a value of its type; a local starts with
      whatever bits it has }
    start := v;
    if (isLocal or unsetAtStart(d) or d^.isOut) and (v.bits = 0) then
      start := integerValues(64, true);
    assume(within(c, start));
  end;
  if isArray then
    startArray(d, info, c);
  if d^.owner <> cur then
    usesNonLocals := true;
  w := newVar(d, v, c);
  w^.isArray := isArray;
  if isArray then
    w^.info := info;
  listAdd(vars, w);
  variable := vars.count - 1;
  if isArray and not info.isStatic then
  begin
    len := declare(nameStr(d^.ident.name) + '.len', sortInt);
    lengths := integerValues(32, true);
    lengths.minValue := 0;
    if info.isString then
      lengths.maxValue := info.capacity;
    assume(within(len, lengths));
    { (a dynamic array and an ansistring start empty) }
    empty := (d^.init = nil) and (startOf(d, lengths) <> '');
    if empty or isLocal and
       (info.isDyn or (info.isString and (d^.varType^.kind = tyAnsiString))) then
      assume(app('=', len, '0'));
    w^.lengthVar := vars.count;
    l := newVar(d, lengths, len);
    l^.isLength := true;
    l^.part := 1;
    listAdd(vars, l);
    if info.isDyn then
      addSole(vars.count - 2, empty or isLocal and not d^.captured, 2);
  end;
end;

{ Is d the Self of the method that is encoded, an object of a class? Its fields
  are followed one by one (O12): what another object variable or a call could do
  to them is unknown, or makes them any value. }
function isSelf(d: PDecl): boolean;
begin
  isSelf := false;
  if (d <> nil) and (cur^.ownerClass <> nil) and (d = cur^.selfVar) then
    if d^.varType <> nil then
      isSelf := d^.varType^.kind = tyClass;
end;

{ That Self, for one written d: also in the contract of a method that is called
  on Self, whose object is the same. nil: another object. }
function selfOfVar(d: PDecl): PDecl;
begin
  selfOfVar := nil;
  if isSelf(d) then
    exit(d);
  if inClause and (d <> nil) then
    if (d^.kind = dkVar) and (d^.owner <> nil) then
      if (d^.owner^.ownerClass <> nil) and (d = d^.owner^.selfVar) and
         isSelf(cur^.selfVar) then
        selfOfVar := cur^.selfVar;
end;

{ Self as a value: an object, so not nil. }
function selfValue: string;
begin
  if selfRef = '' then
  begin
    selfRef := declare('self', sortPtr);
    assume(app1('not', app('=', selfRef, '0')));
    usesSelf := true;
  end;
  selfValue := selfRef;
end;

function selfOfWith(w: PWithContext): PDecl;
begin
  selfOfWith := nil;
  if w <> nil then
    if w^.isSelf and (w^.helper = nil) then
      if w^.rec^.kind = nkNameRef then
        selfOfWith := selfOfVar(w^.rec^.refDecl);
end;

{ Is e the name of that Self? }
function isSelfName(e: PNode): boolean;
begin
  isSelfName := false;
  if e^.kind = nkNameRef then
    if (e^.refWith = nil) and ((e^.convOp = nil) or e^.convSuspended) then
      isSelfName := selfOfVar(e^.refDecl) <> nil;
end;

{ The field that a member of an object is: itself, or what a property reads
  (write_: stores in) with no method between. }
function fieldMember(m: PDecl; write_: boolean): PDecl;
begin
  fieldMember := nil;
  if m = nil then
    exit;
  if m^.kind = dkProperty then
  begin
    if (m^.propParams.count > 0) or (m^.propIndex <> nil) then
      exit;
    if write_ then
      m := m^.writeDecl
    else
      m := m^.readDecl;
    if m = nil then
      exit;
  end;
  if m^.kind = dkField then
    fieldMember := m;
end;

{ The field of Self that e names (F, Self.F, or a property that is one), or
  nil. }
function namedField(e: PNode; write_: boolean): PDecl;
begin
  namedField := nil;
  while e^.kind = nkParen do
    e := e^.inner;
  if e^.kind = nkNameRef then
  begin
    if selfOfWith(e^.refWith) <> nil then
      namedField := fieldMember(e^.refDecl, write_);
  end
  else if e^.kind = nkField then
    if isSelfName(e^.base) then
      namedField := fieldMember(e^.fieldDecl, write_);
end;

{ The method that e calls when it is one of Self's (M, Self.M, inherited M,
  each with or without arguments), or nil. }
function methodOf(e: PNode; var args: TPtrList; var on_: longint): PDecl;
var
  m: PDecl;
begin
  methodOf := nil;
  on_ := onSelf;
  listInit(args);
  m := nil;
  if (e^.kind = nkCall) or (e^.kind = nkProcCall) then
  begin
    args := e^.args;
    if selfOfWith(e^.callWith) <> nil then
      m := e^.callDecl;
  end
  else
  begin
    if e^.kind = nkIndirectCall then
    begin
      args := e^.args;
      e := e^.calleeExpr;
    end;
    if e^.kind = nkInherited then
    begin
      on_ := onInherited;
      if not identValid(e^.inhName) then
        args := e^.inhArgs;
      if isSelf(cur^.selfVar) then
        m := e^.inhMethod;
    end
    else if e^.kind = nkNameRef then
    begin
      if selfOfWith(e^.refWith) <> nil then
        m := e^.refDecl;
    end
    else if e^.kind = nkField then
      if isSelfName(e^.base) then
        m := e^.fieldDecl;
  end;
  if m <> nil then
    if m^.kind = dkRoutine then
      methodOf := m;
end;

{ Can a call of f on Self be followed? (Reported if not.) Which routine a
  virtual call runs is not known here, nor what that one promises. }
function callable(f: PDecl; isInherited: boolean; loc: TLoc): boolean;
var
  what: string;
begin
  what := '';
  if f^.isAbstract then
    what := 'an abstract method'
  else if not isInherited then
    if f^.isVirtual or f^.isOverride then
      what := 'a virtual method'
    else if (f^.methodKind in [mtConstructor, mtDestructor]) or
            (nameStr(f^.ident.name) = 'free') then
      what := 'a constructor or destructor';
  if what <> '' then
    unsupported('a call of ' + what + ': ''' + nameStr(f^.ident.spelling) +
                '''', loc);
  callable := what = '';
end;

{ The variables of a record's fields, declared when first met. }
function fields(d: PDecl; loc: TLoc): PRecordVars;
var
  i: longint;
  r: PRecordVars;
  f: PDecl;
  t: PType;
  v, start, bv: TValues;
  c, len: string;
  w: PVerVar;
  isLocal, self_, isString, known: boolean;
  info: TArrayInfo;
begin
  if scouting then
    addDecl(mine.named, d);
  for i := 0 to records.count - 1 do
    if PRecordVars(listGet(records, i))^.decl = d then
      exit(PRecordVars(listGet(records, i)));
  new(r);
  r^.decl := d;
  r^.liveVar := -1;
  r^.goneVar := -1;
  r^.ownerVar := -1;
  listInit(r^.indices);
  fields := r;
  t := d^.varType;
  if (d^.absTarget <> nil) or d^.varExternal then
  begin
    unsupported('an absolute or external variable: ''' +
                nameStr(d^.ident.spelling) + '''', loc);
    exit;
  end;
  isLocal := (d^.owner = cur) and not isParamDecl(d) and
             ((d^.init = nil) or d^.isInitVar);
  self_ := isSelf(d);
  if self_ then
  begin
    usesSelf := true;
    { (all 0, which may be outside a range) }
    isLocal := cur^.methodKind = mtConstructor;
  end;
  if not self_ and isObjectOf(t) then { (a local starts without an object) }
  begin
    c := declare(nameStr(d^.ident.name) + '.live', sortBool);
    assume(app1('not', c));
    r^.liveVar := vars.count;
    bv := noValues;
    bv.sort := sortBool;
    w := newVar(d, bv, c);
    w^.isLive := true;
    listAdd(vars, w);
    c := declare(nameStr(d^.ident.name) + '.freed', sortBool);
    assume(app1('not', c));
    r^.goneVar := vars.count;
    w := newVar(d, bv, c);
    w^.isFreed := true;
    listAdd(vars, w);
    c := declare(nameStr(d^.ident.name) + '.owner', sortInt);
    assume(app('=', c, '0'));
    r^.ownerVar := vars.count;
    w := newVar(d, range(0, 1048576), c);
    w^.isOwner := true;
    listAdd(vars, w);
    listAdd(objList, d);
  end;
  for i := 0 to typeFieldCount(t) - 1 do
  begin
    f := typeFieldAt(t, i);
    if f^.isOwned and (self_ or not ownedSlot(f)) then
    begin
      listAdd(r^.indices, newStr('-1'));
      continue;
    end;
    if not ownedSlot(f) then
      v := valuesOf(f^.fieldType)
    else
      v := range(0, 1048576);
    if fieldArray(f^.fieldType, info) then
    begin
      v.sort := arraySort(info);
      c := declare(nameStr(d^.ident.name) + '.' + nameStr(f^.ident.name), v.sort);
      startArray(d, info, c);
      listAdd(r^.indices, newStr(intToStr(vars.count)));
      w := newVar(d, v, c);
      w^.isArray := true;
      w^.info := info;
      w^.field := f;
      w^.part := 2 + i;
      listAdd(vars, w);
      continue;
    end;
    isString := false;
    if self_ then
      isString := selfArray(f^.fieldType, info);
    if isString then
    begin
      v.sort := arraySort(info);
      c := declare(nameStr(d^.ident.name) + '.' + nameStr(f^.ident.name), v.sort);
      len := declare(nameStr(d^.ident.name) + '.' + nameStr(f^.ident.name) +
                     '.len', sortInt);
      start := range(0, info.capacity);
      assume(within(len, start));
      listAdd(r^.indices, newStr(intToStr(vars.count)));
      w := newVar(d, v, c);
      w^.isArray := true;
      w^.info := info;
      w^.field := f;
      w^.part := 2 + i;
      w^.lengthVar := vars.count + 1;
      listAdd(vars, w);
      w := newVar(d, start, len);
      w^.isLength := true;
      w^.field := f;
      w^.part := 2 + i + typeFieldCount(t);
      listAdd(vars, w);
      if info.isDyn then
        addSole(vars.count - 2, false, 2 + i + 2 * typeFieldCount(t));
      continue;
    end;
    if v.sort = 0 then
    begin
      listAdd(r^.indices, newStr('-1'));
      continue;
    end;
    c := '';
    if d^.init = nil then
      c := startOf(d, v);
    known := c <> '';
    if not known then
      c := declare(nameStr(d^.ident.name) + '.' + nameStr(f^.ident.name), v.sort);
    if (v.sort = sortInt) and not known then
    begin
      start := v;
      if (isLocal or unsetAtStart(d) or d^.isOut) and (v.bits = 0) then
        start := integerValues(64, true);
      assume(within(c, start));
    end;
    listAdd(r^.indices, newStr(intToStr(vars.count)));
    w := newVar(d, v, c);
    w^.field := f;
    w^.part := 2 + i;
    listAdd(vars, w);
  end;
  if d^.owner <> cur then
    usesNonLocals := true;
  listAdd(records, r);
end;

function toIndex(const s: string): longint;
var
  i, n: longint;
begin
  if s = '-1' then
    exit(-1);
  n := 0;
  for i := 1 to length(s) do
    n := n * 10 + ord(s[i]) - ord('0');
  toIndex := n;
end;

function fieldIndex(r: PRecordVars; k: longint): longint;
begin
  fieldIndex := toIndex(PStr(listGet(r^.indices, k))^.text);
end;

{ The variable for the field f of every object; c: a class that has f. }
function objectVar(f: PDecl; c: PType): PDecl;
var
  i: longint;
  o: PObjectField;
  id: TIdent;
  name: string;

  function has(t: PType): boolean;
  var
    k: longint;
  begin
    has := false;
    if t <> nil then
      for k := 0 to typeFieldCount(t) - 1 do
        if typeFieldAt(t, k) = f then
          has := true;
  end;

begin
  for i := 0 to objectFields.count - 1 do
    if PObjectField(listGet(objectFields, i))^.field = f then
      exit(PObjectField(listGet(objectFields, i))^.decl);
  while has(c^.classParent) do
    c := c^.classParent;
  name := typeNameText(c);
  i := 0;
  while i < length(name) do
    if name[i + 1] in ['a'..'z', 'A'..'Z', '0'..'9', '_'] then
      i := i + 1
    else
      break;
  name := copy(name, 1, i);
  if name = '' then
    name := 'object';
  id.spelling := intern(name);
  for i := 1 to length(name) do
    if name[i] in ['A'..'Z'] then
      name[i] := chr(ord(name[i]) + 32);
  id.name := intern(name);
  id.loc := f^.loc;
  new(o);
  o^.field := f;
  o^.decl := newDecl(dkVar, id, f^.loc);
  o^.decl^.varKind := vkVariable;
  listAdd(objectFields, o);
  objectVar := o^.decl;
end;

{ The field that d, such a variable, is for; else nil. }
function objectVarField(d: PDecl): PDecl;
var
  i: longint;
begin
  objectVarField := nil;
  for i := 0 to objectFields.count - 1 do
    if PObjectField(listGet(objectFields, i))^.decl = d then
      objectVarField := PObjectField(listGet(objectFields, i))^.field;
end;

{ The variable d for the field f of every object: declared when first met. }
function heapVar(f, d: PDecl): longint;
var
  i: longint;
  v: TValues;
  a: TArrayInfo;
  isArray: boolean;
  w: PVerVar;

  function add(sort: longint; const suffix: string; part: longint): PVerVar;
  var
    n: TValues;
    x: PVerVar;
  begin
    n := noValues;
    n.sort := sort;
    x := newVar(d, n, declare(nameStr(d^.ident.name) + '.' +
                              nameStr(f^.ident.name) + suffix, sort));
    x^.isArray := true;
    x^.isHeap := true;
    x^.field := f;
    x^.part := part;
    listAdd(vars, x);
    add := x;
  end;

  { arrays of values of sort }
  function arrayOfSort(sort: longint): longint;
  begin
    case sort of
      sortInt: arrayOfSort := sortIntArray;
      sortBool: arrayOfSort := sortBoolArray;
      sortFP64: arrayOfSort := sortFPArray;
      sortFP32: arrayOfSort := sortSingleArray;
      sortPtr: arrayOfSort := sortPtrArray;
    else
      arrayOfSort := sort + 10;
    end;
  end;

begin
  for i := 0 to vars.count - 1 do
    if varAt(i)^.decl = d then
      exit(i);
  usesObjects := true;
  v := valuesOf(f^.fieldType);
  isArray := false;
  if v.sort = 0 then
    isArray := selfArray(f^.fieldType, a);
  i := vars.count;
  if isArray then
    w := add(arrayOfSort(arraySort(a)), '', 0)
  else
    w := add(arrayOfSort(v.sort), '', 0);
  if isArray then
    if not a.isStatic then
    begin
      w^.lengthVar := vars.count;
      w := add(sortIntArray, '.len', 1);
      w^.isLength := true;
    end;
  heapVar := i;
end;

{ Declares a variable's constants, if it has any. }
procedure meet(d: PDecl; loc: TLoc);
var
  k: longint;
  r: PRecordVars;
begin
  if objectVarField(d) <> nil then
    k := heapVar(objectVarField(d), d)
  else if isRecordOf(d^.varType) or isSelf(d) then
    r := fields(d, loc)
  else
    k := variable(d, loc);
end;

{ The variable that field f of Self is; -1: not a type that is followed. }
function selfField(f: PDecl; loc: TLoc): longint;
var
  i: longint;
  r: PRecordVars;
begin
  if scouting then
    addDecl(mine.named, f);
  r := fields(cur^.selfVar, loc);
  for i := 0 to r^.indices.count - 1 do
    if (typeFieldAt(cur^.selfVar^.varType, i) = f) and (fieldIndex(r, i) >= 0) then
      exit(fieldIndex(r, i));
  unsupported('the field ''' + nameStr(f^.ident.spelling) + '''', loc);
  selfField := -1;
end;

function stateAt(const s: TPtrList; i: longint): string;
var
  p: PStr;
begin
  p := nil;
  if i < s.count then
    p := PStr(listGet(s, i));
  if p = nil then
    stateAt := varAt(i)^.initial
  else
    stateAt := p^.text;
end;

function current(i: longint): string;
begin
  current := stateAt(state, i);
end;

procedure setCurrent(i: longint; const c: string);
var
  p: PStr;
begin
  while state.count <= i do
    listAdd(state, nil);
  new(p);
  p^.text := c;
  state.items^[i] := p;
end;

{ Is the constant c in what the script says from mark on? }
function saidOf(const c: string; mark: int64): boolean;
var
  i, last: int64;
  k: longint;
begin
  saidOf := false;
  last := script.len - length(c);
  i := mark;
  while i <= last do
  begin
    k := 0;
    while (k < length(c)) and (script.data^[i + k] = c[k + 1]) do
      k := k + 1;
    if k = length(c) then
      if (i > 0) and (i + k < script.len) then
        if (script.data^[i - 1] in [' ', '(']) and
           (script.data^[i + k] in [' ', ')']) then
          exit(true);
    i := i + 1;
  end;
end;

{ A comment, for a report: a loop or a call (what) gave some variables any
  value: those that are not as they were in before, and made (of PStr, a name
  and its constant in turn). What is known of them the script says from mark
  on. counter: the variable of a for, or -1. The line has "loop" or "call F",
  each variable and its constant, those of which nothing is known, and where
  that was run:
  "loop: S=s.2 I:=i.2 A[]=a.1; free: S A; when: cond.0"
  (I: the counter of a for, A: an array). }
procedure chosen(const what: string; loc: TLoc; const before, made: TPtrList;
                 mark: int64; counter: longint);
var
  i, fid, line, col: longint;
  text, free_: string;

  function same(i: longint): boolean;
  begin
    same := current(i) = stateAt(before, i);
  end;

  { Is all of the field i one of which only that of an object is said? (What is
    known of that is said of the former.) }
  function inParts(i: longint): boolean;
  var
    k: longint;
  begin
    inParts := false;
    if varAt(i)^.isHeap then
      for k := 0 to vars.count - 1 do
        if varAt(k)^.isCell and (varAt(k)^.heap = i) then
          if not same(k) then
            exit(true);
  end;

  { Is it said of the field that constant is a part of? }
  function saidOfWhole(const constant: string): boolean;
  var
    k: longint;
  begin
    saidOfWhole := false;
    for k := vars.count - 1 downto 0 do
      if varAt(k)^.isCell then
        if (current(k) = constant) and not same(k) then
          exit(saidOf(current(varAt(k)^.heap), mark));
  end;

  procedure one(const name, suffix, constant: string);
  begin
    text := text + ' ' + name + suffix + '=' + constant;
    if suffix <> ':' then
      if not (saidOf(constant, mark) or saidOfWhole(constant)) then
        free_ := free_ + ' ' + name;
  end;

begin
  if path = 'false' then
    exit;
  text := '';
  free_ := '';
  for i := 0 to vars.count - 1 do
  begin
    if varAt(i)^.isLive or varAt(i)^.isFreed or varAt(i)^.isOwner or
       varAt(i)^.isSole then
      continue;
    if same(i) or inParts(i) then
      continue;
    if varAt(i)^.isArray then
      one(shown(varAt(i)), '[]', current(i))
    else if i = counter then
      one(shown(varAt(i)), ':', current(i))
    else
      one(shown(varAt(i)), '', current(i));
  end;
  i := 0;
  while i < made.count do
  begin
    one(PStr(listGet(made, i))^.text, PStr(listGet(made, i + 1))^.text,
        PStr(listGet(made, i + 2))^.text);
    i := i + 3;
  end;
  if text = '' then
    exit;
  smPresumed(loc, fid, line, col);
  bufAdd(script, '; chosen ' + intToStr(line) + ' ' + what + ':' + text +
                 '; free:' + free_ + '; when: ' + path + #10);
end;

procedure copyState(const src: TPtrList; var dst: TPtrList);
var
  i: longint;
begin
  listInit(dst);
  for i := 0 to src.count - 1 do
    listAdd(dst, listGet(src, i));
end;

function writes_(const list: TPtrList; loop: PNode; d: PDecl;
                 part: longint): boolean;
var
  i: longint;
begin
  writes_ := false;
  for i := 0 to list.count - 1 do
    if (PWrite(listGet(list, i))^.loop = loop) and
       (PWrite(listGet(list, i))^.decl = d) and
       (PWrite(listGet(list, i))^.part = part) then
      exit(true);
end;

procedure written(i: longint);
var
  k: longint;
  w: PWrite;
  loop: PNode;
begin
  if varAt(i)^.isCell then
    exit;
  for k := 0 to recording.count - 1 do
  begin
    loop := PNode(listGet(recording, k));
    if not writes_(writes, loop, varAt(i)^.decl, varAt(i)^.part) then
    begin
      new(w);
      w^.loop := loop;
      w^.decl := varAt(i)^.decl;
      w^.part := varAt(i)^.part;
      listAdd(writes, w);
    end;
  end;
end;

{ Is no other variable the same dynamic array as i? }
function sole(i: longint): boolean;
begin
  sole := false;
  if i >= 0 then
    if varAt(i)^.soleVar >= 0 then
      sole := current(varAt(i)^.soleVar) = 'true';
end;

{ (In a loop, only what makes it shared counts as written: where it goes round
  again it is the array it was, or a new one.) }
procedure setSole(i: longint; yes: boolean);
begin
  if (varAt(i)^.soleVar < 0) or (path = 'false') then
    exit;
  if yes then
    setCurrent(varAt(i)^.soleVar, 'true')
  else
  begin
    written(varAt(i)^.soleVar);
    setCurrent(varAt(i)^.soleVar, 'false');
  end;
end;

{ The whole array is given to another variable. }
procedure share(const t: TArrayTerm);
begin
  if (t.index >= 0) and not inClause then
    setSole(t.index, false);
end;

procedure mayNotEnd(const why: string);
begin
  if noEnd = '' then
    noEnd := why;
end;

{ Is v a type that has fewer values than its storage can hold: a subrange or an
  enumeration? (0..255 is one: it is stored as an Integer.) }
function partial(const v: TValues): boolean;
begin
  partial := (v.sort = sortInt) and (v.bits = 0) and not v.isCharacter;
end;

function isTypedConst(d: PDecl): boolean;
begin
  isTypedConst := (d^.init <> nil) and not d^.isInitVar;
end;

{ All elements of array_, a term of a's sort, are in the range of their type. }
function elementsWithin(const a: TArrayInfo; const array_, len: string): string;
var
  goal, close_, elem, n, inside: string;
  i: longint;
begin
  goal := '';
  close_ := '';
  elem := array_;
  for i := 0 to a.innerCount do
  begin
    n := 'each.' + intToStr(i);
    if i > 0 then
      inside := within(n, range(a.innerLo[i - 1], a.innerHi[i - 1]))
    else if a.isStatic then
      inside := within(n, range(a.lo, a.hi))
    else
      inside := app('and', app('<=', '0', n), app('<', n, len));
    goal := goal + '(forall ((' + n + ' Int)) (=> ' + inside + ' ';
    close_ := close_ + '))';
    elem := app('select', elem, n);
  end;
  elementsWithin := goal + within(elem, a.elem) + close_;
end;

{ The array t goes where its elements are taken to be in range: to a routine, or
  into another variable (strict). }
procedure handOverArray(const t: TArrayTerm; loc: TLoc);
begin
  { (nil and the result of a function are no variable) }
  if strictOn and partial(t.info.elem) and (t.decl <> nil) then
    if unsetAtStart(t.decl) then
      check(elementsWithin(t.info, t.term, t.len),
            'an element may be outside its type', loc);
end;

{ The same for variable i, a scalar, or an array that is a field. }
procedure handOver(i: longint; loc: TLoc);
var
  t: TArrayTerm;
  v: PVerVar;
begin
  if not strictOn then
    exit;
  v := varAt(i);
  if v^.isArray then
  begin
    t.info := v^.info;
    t.decl := v^.decl;
    t.term := current(i);
    t.len := '';
    if v^.lengthVar >= 0 then
      t.len := current(v^.lengthVar);
    handOverArray(t, loc);
  end
  else if partial(v^.values) and unsetAtStart(v^.decl) then
    check(within(current(i), v^.values), 'value out of range', loc);
end;

procedure keepChecks(const why: string);
begin
  if notElidable = '' then
    notElidable := why;
end;

procedure calls(f: PDecl);
begin
  if countIn(callees, f) = 0 then
    listAdd(callees, f);
  if scouting then
    addDecl(mine.calls, f);
end;

{ A new constant for the variable, equal to term. }
procedure writeBack(i: longint); forward;

procedure assign(i: longint; const term: string);
var
  c: string;
begin
  if path = 'false' then
    exit;
  written(i);
  c := declare(baseName(i), varAt(i)^.values.sort);
  assume(app('=', c, term));
  setCurrent(i, c);
  writeBack(i);
end;

{ Might a value of from not be one of target? }
function exceeds(const from, target: TValues): boolean;
begin
  if from.minValue < target.minValue then
    exceeds := true
  else if from.maxUnsigned then
    exceeds := not target.maxUnsigned
  else
    exceeds := not target.maxUnsigned and (from.maxValue > target.maxValue);
end;

{ term, a value of type from, as one of type target: checked, or wrapped. }
{ A Double as a term: its bits, as the compiled program has them. }
function fpLiteral(d: double): string;
const
  digits = '0123456789abcdef';
var
  bits: qword;
  i: longint;
  s: string;
begin
  bits := DoubleToBits(d);
  s := '';
  for i := 15 downto 0 do
    s := s + digits[((bits shr (i * 4)) and 15) + 1];
  fpLiteral := '((_ to_fp 11 53) #x' + s + ')';
end;

function isFloat(sort: longint): boolean;
begin
  isFloat := (sort = sortFP64) or (sort = sortFP32);
end;

{ The constant d as a value of sort: a Single gets the nearest one. }
function floatLiteral(d: double; sort: longint): string;
begin
  if sort = sortFP32 then
    floatLiteral := '((_ to_fp 8 24) RNE ' + fpLiteral(d) + ')'
  else
    floatLiteral := fpLiteral(d);
end;

{ term, a number of type from, as one of sort, a Double or a Single: rounded to
  nearest, once (an integer does not become a Double on the way to a Single). }
function toFloat(const term: string; const from: TValues; sort: longint): string;
var
  number: string;
begin
  if from.sort = sort then
    exit(term);
  number := term;
  if not isFloat(from.sort) then
    number := '(to_real ' + term + ')';
  if sort = sortFP32 then
    toFloat := '((_ to_fp 8 24) RNE ' + number + ')'
  else
    toFloat := '((_ to_fp 11 53) RNE ' + number + ')';
end;

{ Can a t hold the address of a variable? (What is not followed can.) }
function holdsAddress(t: PType): boolean;
var
  a: TArrayInfo;
  v: TValues;
  i: longint;
begin
  v := valuesOf(t);
  if v.sort <> 0 then
    exit(v.sort = sortPtr);
  if arrayOf(t, a) then
    exit(a.elem.sort = sortPtr);
  holdsAddress := true;
  if not isRecordOf(t) then
    exit;
  for i := 0 to typeFieldCount(t) - 1 do
    if holdsAddress(typeFieldAt(t, i)^.fieldType) then
      exit;
  holdsAddress := false;
end;

{ The variable or the field that a modifies clause names (nil: nothing). }
function modified(c: PContract): PDecl;
begin
  if c^.cond^.kind = nkField then
    modified := c^.cond^.fieldDecl
  else
    modified := c^.cond^.refDecl;
end;

{ Can f keep the address of what it gets by reference? It has to leave it
  somewhere: in what it changes, in what a parameter leads to, or in its
  result. }
function mayKeep(f: PDecl): boolean;
var
  i: longint;
  c: PContract;
  d: PDecl;
  lists: boolean;
begin
  mayKeep := true;
  lists := false;
  for i := 0 to f^.contracts.count - 1 do
  begin
    c := PContract(listGet(f^.contracts, i));
    if not c^.isModifies then
      continue;
    lists := true;
    d := modified(c);
    if d = nil then
      continue;
    if d^.kind = dkVar then
    begin
      if holdsAddress(d^.varType) then
        exit;
    end
    else if d^.kind = dkField then
      if holdsAddress(d^.fieldType) then
        exit;
  end;
  if not lists then
    exit;
  for i := 0 to f^.params.count - 1 do
  begin
    d := PDecl(listGet(f^.params, i));
    if holdsAddress(d^.varType) then
      exit;
  end;
  if f^.isFunction then
    if holdsAddress(f^.resultType) then
      exit;
  mayKeep := false;
end;

{ d was passed by reference: whoever got it may have kept its address (O15), so
  from here on, and anywhere in a loop around this, a call that may change
  anything may change d. In writes: part -1, which is not one of d. }
procedure keep(d: PDecl);
var
  k: longint;
  w: PWrite;
  loop: PNode;
begin
  if countIn(kept, d) = 0 then
    listAdd(kept, d);
  for k := 0 to recording.count - 1 do
  begin
    loop := PNode(listGet(recording, k));
    if not writes_(writes, loop, d, -1) then
    begin
      new(w);
      w^.loop := loop;
      w^.decl := d;
      w^.part := -1;
      listAdd(writes, w);
    end;
  end;
end;

{ The loop s starts: see written and keep. }
procedure enter(s: PNode);
var
  i: longint;
  w: PWrite;
begin
  listAdd(recording, s);
  for i := 0 to keptBefore.count - 1 do
  begin
    w := PWrite(listGet(keptBefore, i));
    if (w^.loop = s) and (w^.part = -1) then
      keep(w^.decl);
  end;
end;

function convert(const term: string; const from, target: TValues;
                 loc: TLoc): string;
begin
  convert := term;
  if (from.sort = sortPtr) <> (target.sort = sortPtr) then
  begin
    unsupported('a value converted to or from a pointer', loc);
    exit('0');
  end;
  if isFloat(target.sort) then
    exit(toFloat(term, from, target.sort));
  if (target.sort = sortInt) and
     (exceeds(from, target) or (strictOn and partial(target))) then
  begin
    if wraps(loc) and (target.bits <> 0) then
      convert := wrap(term, target)
    else
      check(within(term, target), 'value out of range', loc);
  end;
end;

{ The routine stores in the field f of object_ (empty: of Self): one that its
  modifies clause names, if it has one, by what it was at the start. }
procedure mayStore(f: PDecl; const object_: string; loc: TLoc);
var
  i: longint;
  c: PContract;
  any, named_, wasQuiet, wasClause: boolean;
  one, of_, named, same, what: string;
  saved: TPtrList;
begin
  if scouting then
  begin
    addDecl(mine.named, f);
    addDecl(mine.modified, f);
  end;
  any := false;
  one := '';
  for i := 0 to cur^.contracts.count - 1 do
  begin
    c := PContract(listGet(cur^.contracts, i));
    if not c^.isModifies then
      continue;
    any := true;
    if modified(c) <> f then
      continue;
    named_ := c^.cond^.kind = nkField;
    if not named_ and (object_ = '') then
      exit;
    of_ := '';
    if (object_ = '') or not named_ then
      of_ := selfValue;
    named := of_;
    if named_ then
    begin
      copyState(state, saved);
      listInit(state);
      wasQuiet := quiet;
      wasClause := inClause;
      quiet := true;
      inClause := true;
      named := expr(c^.cond^.base);
      quiet := wasQuiet;
      inClause := wasClause;
      copyState(saved, state);
      if failed then
        exit;
    end;
    if object_ <> '' then
      of_ := object_;
    if of_ = named then
      exit;
    same := app('=', of_, named);
    if one = '' then
      one := same
    else
      one := app('or', one, same);
  end;
  if not any then
    exit;
  if one = '' then
    one := 'false';
  what := 'changes ''' + nameStr(f^.ident.spelling) + '''';
  if object_ <> '' then
    what := what + ' of an object';
  checkThen(one, what + ', which the modifies clause does not name', loc,
            false);
end;

{ A routine with a modifies clause changes nothing outside it that the
  clause does not name. }
{ (field_: of Self, which is outside the routine too) }
procedure mayModify(d, field_: PDecl; loc: TLoc);
var
  i: longint;
  c: PContract;
  any: boolean;
begin
  if isSelf(d) then
  begin
    mayStore(field_, '', loc);
    exit;
  end;
  if isTypedConst(d) then { (what is passed as const may be the same one) }
    keepChecks('it changes the typed constant ''' +
               nameStr(d^.ident.spelling) + '''');
  if scouting then
    addDecl(mine.modified, d);
  if d^.owner = cur then
    exit;
  any := false;
  for i := 0 to cur^.contracts.count - 1 do
  begin
    c := PContract(listGet(cur^.contracts, i));
    if c^.isModifies then
    begin
      any := true;
      if modified(c) = d then
        exit;
    end;
  end;
  if any then
    checkThen('false', 'changes ''' + nameStr(d^.ident.spelling) +
              ''', which the modifies clause does not name', loc, false);
end;

{ The same for the variable i. }
procedure mayModifyVar(i: longint; loc: TLoc);
begin
  if varAt(i)^.isCell then
    mayStore(varAt(i)^.field, varAt(i)^.object_, loc)
  else
    mayModify(varAt(i)^.decl, varAt(i)^.field, loc);
end;

{ Stores term, a value of type from, in the variable. }
procedure store(i: longint; const term: string; const from: TValues;
                loc: TLoc);
begin
  mayModifyVar(i, loc);
  assign(i, convert(term, from, varAt(i)^.values, loc));
end;

{ The variable has some value of its type from here on. }
procedure forget(i: longint);
var
  c, was: string;
  v: TValues;
  d: PDecl;
  maybe: boolean;
begin
  if path = 'false' then
    exit;
  { a local may hold any bits yet: it is of its type after if it was before
    (stores are checked) }
  v := varAt(i)^.values;
  d := varAt(i)^.decl;
  maybe := (v.sort = sortInt) and (v.bits = 0) and not varAt(i)^.isLength and
           (unsetAtStart(d) or isSelf(d));
  written(i);
  if varAt(i)^.isSole then
  begin
    setCurrent(i, 'false');
    exit;
  end;
  was := current(i);
  c := declare(baseName(i), varAt(i)^.values.sort);
  if v.sort = sortInt then
    if maybe then
      assume(within(c, integerValues(64, true)))
    else
      assume(within(c, v));
  if maybe then
    assume(app('=>', within(was, v), within(c, v)));
  if strictOn and varAt(i)^.isArray then
    if varAt(i)^.info.isStatic and partial(varAt(i)^.info.elem) and
       unsetAtStart(d) then
      assume(app('=>', elementsWithin(varAt(i)^.info, was, ''),
                 elementsWithin(varAt(i)^.info, c, '')));
  if path <> 'true' then { (as it was where the call is not made) }
    assume(app('=>', app1('not', path), app('=', c, was)));
  setCurrent(i, c);
  writeBack(i);
end;

{ What the variable i has now, if it is a field of an object (see isCell), is
  that field's. }
procedure writeBack(i: longint);
var
  v: PVerVar;
  now: string;
begin
  v := varAt(i);
  if not v^.isCell then
    exit;
  now := current(i);
  if v^.object_ <> selfRef then
    assign(v^.heap, '(store ' + current(v^.heap) + ' ' + v^.object_ + ' ' +
                    now + ')');
  if v^.own < 0 then
    exit;
  if v^.object_ = selfRef then
    assign(v^.own, now)
  else
    assign(v^.own, '(ite (= ' + v^.object_ + ' ' + selfRef + ') ' + now + ' ' +
                   current(v^.own) + ')');
  setSole(v^.own, false);
end;

{ Is what is being encoded computed when the program runs? Not in the forall
  of a clause, except in a function that the clause calls. }
function runs: boolean;
begin
  runs := (quantified.count = 0) or not inClause or (expanding.count > 0);
end;

{ An arithmetic result in v's type: checked, or wrapped. }
function result_(const term: string; const v: TValues; const message: string;
                 loc: TLoc): string;
begin
  if not runs then { (the numbers of mathematics) }
    exit(term);
  if not overflowChecks(loc) then
    result_ := wrap(term, v)
  else
  begin
    check(within(term, v), message, loc);
    result_ := term;
  end;
end;

{ term, which works on bits, as a new name for it with facts that are easier
  to reason about (t: its type); the solver is first asked without the rest.
  In a forall it depends on what that ranges over: as it is. }
function opaque(const term: string; const t: TValues; op: TBinaryOp;
                const l, r: string): string;
var
  c, low, facts: string;
begin
  if quantified.count > 0 then
    exit(term);
  c := nextName('bits');
  bufAdd(script, '; weaker: (declare-const ' + c + ' Int)' + #10);
  bufAdd(script, '; weaker: (assert ' + within(c, t) + ')' + #10);
  facts := '';
  case op of
    boAnd: { no more than either of them }
      facts := app('and',
                   implies(plainNumber(l, t), app('and', app('<=', '0', c),
                                                  app('<=', c, l))),
                   implies(plainNumber(r, t), app('and', app('<=', '0', c),
                                                  app('<=', c, r))));
    boOr, boXor:
      begin
        if op = boOr then
          low := app('and', app('<=', l, c), app('<=', r, c))
        else
          low := app('<=', '0', c);
        facts := implies(app('and', plainNumber(l, t), plainNumber(r, t)),
                         app('and', low, app('<=', c, app('+', l, r))));
      end;
    boShr:
      facts := implies(plainNumber(l, t),
                       app('and', app('<=', '0', c), app('<=', c, l)));
  else
  end;
  if facts <> '' then
    bufAdd(script, '; weaker: (assert ' + facts + ')' + #10);
  bufAdd(script, '(define-fun ' + c + ' () Int ' + term + ')' + #10);
  opaque := c;
end;

function typeNameText(t: PType): string;
var
  buf: TBuf;
  i: longint;
  text: string;
begin
  bufInit(buf);
  bufAddTypeName(buf, t);
  text := '';
  for i := 0 to longint(buf.len) - 1 do
    text := text + buf.data^[i];
  bufFree(buf);
  typeNameText := text;
end;

{ Trunc or Round of the Double x, as a t (F6). name: of the type. }
function truncated(const x: string; const t: TValues; isRound: boolean;
                   const name: string; at: TLoc): string;
const
  zero = '(_ +zero 11 53)';
var
  mode, whole, fits, message, term, c: string;
begin
  whole := x;
  if not isRound then
    mode := 'RTZ'
  else
  begin
    if isoModulo then
      mode := 'RNA'
    else
      mode := 'RNE';
    whole := '(fp.roundToIntegral ' + mode + ' ' + x + ')';
  end;
  { (the bounds are exact; a NaN is not between them) }
  if t.bits = 64 then
    fits := app('and', app('fp.leq', fpLiteral(-9223372036854775808.0), whole),
                app('fp.lt', whole, fpLiteral(9223372036854775808.0)))
  else
    fits := app('and', app('fp.lt', fpLiteral(-2147483649.0), whole),
                app('fp.lt', whole, fpLiteral(2147483648.0)));
  if isRound then
    message := '''round'''
  else
    message := '''trunc''';
  check(fits, message + ' result does not fit in ' + name, at);
  term := wrap('(bv2nat ((_ fp.to_sbv ' + intToStr(t.bits) + ') ' + mode + ' ' +
               x + '))', t);
  if quantified.count > 0 then
    exit(term);
  { The facts hold on every path, so also where x does not fit (and the bits
    are any): the number is one of t there, but has no sign. }
  c := nextName('bits');
  bufAdd(script, '; weaker: (declare-const ' + c + ' Int)' + #10);
  bufAdd(script, '; weaker: (assert ' + within(c, t) + ')' + #10);
  bufAdd(script, '; weaker: (assert ' + app('=>', fits, app('and',
         app('=>', app('fp.leq', zero, x), app('<=', '0', c)),
         app('=>', app('fp.leq', x, zero), app('<=', c, '0')))) + ')' + #10);
  bufAdd(script, '(define-fun ' + c + ' () Int ' + term + ')' + #10);
  truncated := c;
end;

{ Notes that an ensures names the value parameter. }
procedure readParam(i: longint);
var
  n: longint;
  known: boolean;
begin
  known := false;
  for n := 0 to paramsRead.count - 1 do
    if PStr(listGet(paramsRead, n))^.text = intToStr(i) then
      known := true;
  if not known then
    listAdd(paramsRead, newStr(intToStr(i)));
end;

{ The index of an element of t, checked. }
procedure holdRead(i: longint);
begin
  if i >= 0 then
    listAdd(reading, newStr(intToStr(i)));
end;

{ (the variable that t is, or the two that it may be) }
procedure holdArray(const t: TArrayTerm);
begin
  holdRead(t.index);
  holdRead(t.heap);
  holdRead(t.own);
end;

{ (the field of an object: what it is a part of) }
procedure holdVar(i: longint);
begin
  holdRead(i);
  holdRead(varAt(i)^.heap);
  holdRead(varAt(i)^.own);
end;

procedure releaseReads(mark: longint);
begin
  while reading.count > mark do
    reading.count := reading.count - 1;
end;

function element(var t: TArrayTerm; index: PNode; loc: TLoc): string;
var
  iv, r: TValues;
  k, within_: string;
  mark, i: longint;
begin
  element := '0';
  iv := valuesOf(index^.typ);
  if iv.sort <> sortInt then
  begin
    unsupported('this index', index^.b);
    exit;
  end;
  { (a string may be read before the index, and so may where a dynamic array is;
    the elements of an array are read after it) }
  mark := reading.count;
  if t.info.isString then
    holdArray(t)
  else if t.heap >= 0 then { (what was read of an object is not read again) }
    holdArray(t)
  else if t.info.isDyn and (t.index >= 0) then
    holdRead(varAt(t.index)^.lengthVar);
  k := expr(index);
  if failed then
    exit;
  releaseReads(mark);
  if (t.index >= 0) and not t.info.isString then
  begin
    t.term := current(t.index);
    for i := 0 to t.pathCount - 1 do
      t.term := app('select', t.term, t.path[i]);
  end;
  if t.info.isString then
    within_ := app('and', app('<=', '1', k), app('<=', k, t.len))
  else if t.info.isStatic then
  begin
    r := range(t.info.lo, t.info.hi);
    within_ := app('and', app('<=', loText(r), k), app('<=', k, hiText(r)));
  end
  else
    within_ := app('and', app('<=', '0', k), app('<', k, t.len));
  check(within_, 'index out of range', loc);
  element := k;
end;

{ array_ with value at t.path[from..] of it. }
function put(const array_: string; const t: TArrayTerm; from: longint;
             const value: string): string;
begin
  if from = t.pathCount then
    put := value
  else
    put := '(store ' + array_ + ' ' + t.path[from] + ' ' +
           put(app('select', array_, t.path[from]), t, from + 1, value) + ')';
end;

{ The field of another object that e reads (o.f, or a property that is one), if
  fields of its type are followed; else nil. }
function objectField(e: PNode; write_: boolean): PDecl;
var
  f: PDecl;
  a: TArrayInfo;
begin
  objectField := nil;
  if e^.base^.typ = nil then
    exit;
  if e^.base^.typ^.kind <> tyClass then
    exit;
  f := fieldMember(e^.fieldDecl, write_);
  if f = nil then
    exit;
  if f^.isOwned or (f^.race = rqShared) then
    exit;
  if valuesOf(f^.fieldType).sort = 0 then
    if not selfArray(f^.fieldType, a) then
      exit;
  objectField := f;
end;

{ e as it is written, if it is a variable or a field of one, and so on. }
function pathText(e: PNode): string;
var
  of_: string;
begin
  pathText := '';
  while e^.kind = nkParen do
    e := e^.inner;
  if e^.kind = nkNameRef then
    exit(nameStr(e^.ref.spelling));
  if e^.kind <> nkField then
    exit;
  of_ := pathText(e^.base);
  if of_ <> '' then
    pathText := of_ + '.' + nameStr(e^.fieldName.spelling);
end;

{ Is e, a variable or a field, what it was when the routine started? }
function atStart(e: PNode): boolean;
var
  f, d: PDecl;
  i: longint;
begin
  atStart := false;
  while e^.kind = nkParen do
    e := e^.inner;
  f := namedField(e, false);
  if f <> nil then
  begin
    for i := 0 to vars.count - 1 do
      if isSelf(varAt(i)^.decl) and (varAt(i)^.field = f) then
        exit(current(i) = varAt(i)^.initial);
    exit;
  end;
  if e^.kind = nkNameRef then
  begin
    d := e^.refDecl;
    if (d = nil) or (e^.refWith <> nil) then
      exit;
    if d^.kind <> dkVar then
      exit;
    if not isParamDecl(d) and (d^.owner = cur) then
      exit;
  end
  else if e^.kind = nkField then
  begin
    f := objectField(e, false);
    if f = nil then
      exit;
    if not atStart(e^.base) then
      exit;
    d := objectVar(f, e^.base^.typ);
  end
  else
    exit;
  for i := 0 to vars.count - 1 do
    if (varAt(i)^.decl = d) and ((varAt(i)^.field = nil) or varAt(i)^.isHeap) and
       not (varAt(i)^.isLive or varAt(i)^.isFreed or varAt(i)^.isOwner) then
      exit(current(i) = varAt(i)^.initial);
end;

{ The object whose field e is, which must not be nil: a name, so that it can be
  said more than once. }
function object_(e: PNode): string;
var
  o, text: string;
begin
  object_ := '0';
  o := expr(e^.base);
  if failed then
    exit;
  if o <> selfRef then
  begin
    text := pathText(e^.base);
    if text = '' then
      text := 'the object that has ''' + nameStr(e^.fieldName.spelling) +
              ''' is nil'
    else
      text := '''' + text + ''' is nil';
    check(app1('not', app('=', o, '0')), text, e^.b);
  end;
  object_ := o;
end;

{ What a reason calls the field that e reads, or (write_) stores in. }
function fieldText(e: PNode; write_: boolean): string;
var
  name: string;
  x: PNode;
  f: PDecl;
  ofObject: boolean;
begin
  name := '''' + nameStr(e^.fieldName.spelling) + '''';
  x := e^.base;
  while x^.kind = nkParen do
    x := x^.inner;
  f := fieldMember(e^.fieldDecl, write_);
  ofObject := false;
  if x^.typ <> nil then
    ofObject := x^.typ^.kind = tyClass;
  if ofObject and (x^.kind = nkNameRef) then
    if x^.refDecl <> nil then
      ofObject := x^.refDecl^.kind <> dkType;
  if e^.fieldDecl <> nil then
  begin
    if e^.fieldDecl^.kind = dkRoutine then
    begin
      fieldText := 'a call of ' + name + ': a method';
      if ofObject then
        fieldText := 'a call of ' + name + ': a method of another object';
      exit;
    end;
    if (e^.fieldDecl^.kind = dkProperty) and (f = nil) then
      exit('the property ' + name + ', which has a method');
  end;
  if x^.kind = nkDeref then
    fieldText := 'the field ' + name + ' of what a pointer points to'
  else if not ofObject or (f = nil) then
    fieldText := 'the field ' + name
  else
  begin
    if f^.isOwned then
      name := name + ' of another object: owned'
    else
      name := name + ' of another object: ' + typeText(f^.fieldType);
    if write_ then
      fieldText := 'storing in the field ' + name
    else
      fieldText := 'the field ' + name;
  end;
end;

{ The name of term, which a field of sort is (heap: the variable that it is read
  of); ranged: it is in v. }
function readName(const term: string; heap, sort: longint; ranged: boolean;
                  const v: TValues): string;
var
  i: longint;
  before: int64;
  x: PFieldRead;
  name: string;
begin
  { (?: what a loop changes, in a guess) }
  if (quantified.count > 0) or (pos('?', term) > 0) then
    exit(term);
  name := '';
  for i := 0 to fieldReads.count - 1 do
    if PFieldRead(listGet(fieldReads, i))^.term = term then
      name := PFieldRead(listGet(fieldReads, i))^.name;
  before := script.len;
  if name = '' then
  begin
    new(x);
    x^.term := term;
    x^.name := declare('read.' + baseName(heap), sort);
    listAdd(fieldReads, x);
    name := x^.name;
    assume(app('=', name, term));
  end;
  { (only here: elsewhere what was stored need not fit) }
  if ranged and (v.sort = sortInt) and (path <> 'false') then
  begin
    for i := 0 to rangedReads.count - 1 do
      if (PFieldRead(listGet(rangedReads, i))^.name = name) and
         (PFieldRead(listGet(rangedReads, i))^.term = path) then
        ranged := false;
    if ranged then
    begin
      new(x);
      x^.name := name;
      x^.term := path;
      listAdd(rangedReads, x);
      assume(implies(path, within(name, v)));
    end;
  end;
  readLen := readLen + script.len - before;
  readName := name;
end;

{ The field f, which e reads, of the object o (isLength: its length). Where that
  can be Self it is the variable of that field, in which this routine stores:
  own (else -1; of the length: the array's). }
function readField(e: PNode; f: PDecl; const o: string; isLength: boolean;
                   var own: longint): string;
var
  i, k, sort, mineVar: longint;
  v: TValues;
  a: TArrayInfo;
  r: PRecordVars;
  read_, self_, text: string;
  before: int64;
  x: PFieldRead;
begin
  readField := '0';
  own := -1;
  if scouting then
    addDecl(mine.named, f);
  i := heapVar(f, objectVar(f, e^.base^.typ));
  v := valuesOf(f^.fieldType);
  sort := v.sort;
  if sort = 0 then
    if selfArray(f^.fieldType, a) then
      sort := arraySort(a);
  if isLength then
  begin
    i := varAt(i)^.lengthVar;
    v := range(0, a.capacity);
    sort := sortInt;
  end;
  mineVar := -1;
  if isSelf(cur^.selfVar) then
    for k := 0 to typeFieldCount(cur^.selfVar^.varType) - 1 do
      if typeFieldAt(cur^.selfVar^.varType, k) = f then
      begin
        r := fields(cur^.selfVar, e^.b);
        own := fieldIndex(r, k);
        if own < 0 then
        begin
          unsupported(fieldText(e, false), e^.b);
          exit;
        end;
        mineVar := own;
        if isLength then
          mineVar := varAt(own)^.lengthVar;
        break;
      end;
  read_ := app('select', current(i), o);
  if (quantified.count > 0) and (v.sort = sortInt) and runs and
     (path <> 'false') then
    path := both(path, within(read_, v)); { (for the checks that follow) }
  read_ := readName(read_, i, sort, true, v);
  if mineVar >= 0 then
  begin
    before := script.len;
    self_ := selfValue;
    readLen := readLen + script.len - before;
    if o = self_ then
      read_ := current(mineVar)
    else
      read_ := readName('(ite (= ' + o + ' ' + self_ + ') ' + current(mineVar) +
                        ' ' + read_ + ')', i, sort, false, v);
  end;
  if (quantified.count = 0) and (bound.count = 0) and (expanding.count = 0) and
     not inOld and not isLength and (v.sort <> 0) and not scouting then
    if atStart(e) then
    begin
      text := pathText(e);
      for k := 0 to shownReads.count - 1 do
        if PFieldRead(listGet(shownReads, k))^.term = text then
          text := '';
      if text <> '' then
      begin
        new(x);
        x^.term := text;
        x^.name := read_;
        listAdd(shownReads, x);
      end;
    end;
  readField := read_;
end;

{ The string or the array that is the field f of another object, which e reads. }
function objectArray(e: PNode; f: PDecl; var t: TArrayTerm): boolean;
var
  o: string;
  k: longint;
begin
  objectArray := false;
  o := object_(e);
  if failed then
    exit;
  t.place := e;
  t.object_ := o;
  t.term := readField(e, f, o, false, k);
  t.whole := t.term;
  t.own := k;
  t.heap := heapVar(f, objectVar(f, e^.base^.typ));
  if not t.info.isStatic then
    t.len := readField(e, f, o, true, k);
  t.isShared := t.info.isDyn;
  objectArray := not failed;
end;

function arrayTerm(e: PNode; var t: TArrayTerm): boolean; forward;

function isCellOf(i, heap: longint): boolean;
var
  k: longint;
begin
  isCellOf := false;
  if not varAt(i)^.isCell or (varAt(i)^.heap <> heap) then
    exit;
  for k := 0 to cells.count - 1 do
    if PStr(listGet(cells, k))^.text = intToStr(i) then
      exit;
  isCellOf := true;
end;

{ The variable for a store in the field f of object_, which e is: it has the
  value now (an array: of the length len). own: see readField. }
function cell(e: PNode; f: PDecl; const object_, now, len: string;
              own: longint): longint;
var
  d: PDecl;
  i, k, heap, of_: longint;

  function find(of_: longint; isLength: boolean): longint;
  var
    i: longint;
    v: TValues;
    a: TArrayInfo;
    w: PVerVar;
    isArray: boolean;
  begin
    for i := 0 to vars.count - 1 do
      if isCellOf(i, of_) then
        exit(i);
    v := valuesOf(f^.fieldType);
    isArray := false;
    if v.sort = 0 then
      if selfArray(f^.fieldType, a) then
        if isLength then
          v := range(0, a.capacity)
        else
        begin
          isArray := true;
          v := noValues;
          v.sort := arraySort(a);
        end;
    w := newVar(d, v, '');
    w^.isArray := isArray;
    w^.isLength := isLength;
    if isArray then
      w^.info := a;
    w^.isCell := true;
    w^.part := 2; { (not one that a loop writes) }
    w^.field := f;
    w^.heap := of_;
    find := vars.count;
    listAdd(vars, w);
  end;

  procedure hold(i, ownVar: longint; const term: string);
  begin
    listAdd(cells, newStr(intToStr(i)));
    varAt(i)^.object_ := object_;
    varAt(i)^.text := pathText(e);
    varAt(i)^.own := ownVar;
    setCurrent(i, term);
  end;

begin
  d := objectVar(f, e^.base^.typ);
  heap := heapVar(f, d);
  i := find(heap, false);
  hold(i, own, now);
  of_ := varAt(heap)^.lengthVar;
  if of_ >= 0 then
  begin
    k := find(of_, true);
    if own < 0 then
      hold(k, -1, len)
    else
      hold(k, varAt(own)^.lengthVar, len);
    varAt(i)^.lengthVar := k;
  end;
  cell := i;
end;

{ The same for a field f that is a number, a Boolean, a pointer and so on; -1
  (reported) if it cannot be followed. }
function scalarPlace(e: PNode; f: PDecl): longint;
var
  o, now: string;
  own: longint;
begin
  scalarPlace := -1;
  o := object_(e);
  if failed then
    exit;
  now := readField(e, f, o, false, own);
  if failed then
    exit;
  scalarPlace := cell(e, f, o, now, '', own);
end;

{ The array e, to store in it. }
function place(e: PNode; var t: TArrayTerm): boolean;
var
  f: PDecl;
begin
  place := false;
  if not arrayTerm(e, t) then
    exit;
  place := true;
  if (t.heap < 0) or (t.index >= 0) then
    exit;
  f := fieldMember(t.place^.fieldDecl, true);
  if f <> varAt(t.heap)^.field then
  begin
    unsupported('assigning to this: ' + exprText(e), e^.b);
    exit(false);
  end;
  t.index := cell(t.place, f, t.object_, t.whole, t.len, t.own);
end;

{ Is e, a string or a dynamic array, a field of another object? }
function ofObject(e: PNode): boolean;
begin
  ofObject := false;
  while e^.kind = nkParen do
    e := e^.inner;
  if e^.kind <> nkField then
    exit;
  if (namedField(e, true) <> nil) or (recordName(e^.base) <> nil) then
    exit;
  ofObject := objectField(e, false) <> nil;
end;

{ e, a whole array (a variable, a record's field, a row of an array of
  arrays), as terms; false (reported) otherwise. }
function arrayTerm(e: PNode; var t: TArrayTerm): boolean;
var
  d, f: PDecl;
  i, k: longint;
  term: string;
  ok: boolean;
begin
  arrayTerm := false;
  while e^.kind = nkParen do
    e := e^.inner;
  { a[i] of an array of arrays: a row }
  if (e^.kind = nkIndex) and (e^.idxProp = nil) and
     ((e^.convOp = nil) or e^.convSuspended) then
  begin
    if not arrayTerm(e^.base, t) then
      exit;
    if t.info.innerCount = 0 then
    begin
      unsupported('this array: ' + exprText(e), e^.b);
      exit;
    end;
    term := element(t, e^.index, e^.index^.b);
    if failed then
      exit;
    t.term := app('select', t.term, term);
    t.len := '';
    t.path[t.pathCount] := term;
    t.pathCount := t.pathCount + 1;
    toRow(t.info);
    exit(true);
  end;
  t.index := -1;
  t.heap := -1;
  t.own := -1;
  t.len := '';
  t.pathCount := 0;
  t.isShared := false;
  f := namedField(e, true);
  if f <> nil then
    if f <> namedField(e, false) then
      f := nil;
  if f <> nil then { (of Self) }
  begin
    if ((e^.convOp <> nil) and not e^.convSuspended) or
       not selfArray(f^.fieldType, t.info) then
    begin
      unsupported('this array: ' + exprText(e), e^.b);
      exit;
    end;
    d := cur^.selfVar;
    t.decl := d;
    i := selfField(f, e^.b);
  end
  else if e^.kind = nkField then { r.f }
  begin
    d := recordName(e^.base);
    if (d = nil) and ((e^.convOp = nil) or e^.convSuspended) then
    begin
      f := objectField(e, false);
      if f <> nil then
        if selfArray(f^.fieldType, t.info) then
        begin
          t.decl := nil;
          exit(objectArray(e, f, t));
        end;
    end;
    ok := (d <> nil) and (e^.fieldDecl <> nil) and
          ((e^.convOp = nil) or e^.convSuspended);
    if ok then
      ok := fieldArray(e^.fieldDecl^.fieldType, t.info);
    if not ok then
    begin
      unsupported('this array: ' + exprText(e), e^.b);
      exit;
    end;
    t.decl := d;
    if boundFieldTerm(d, followed(d^.varType, e^.fieldDecl), term) then
    begin
      t.term := term;
      exit(true);
    end;
    i := field(e, false);
  end
  else
  begin
    d := nil;
    if e^.kind = nkNameRef then
      d := e^.refDecl;
    if (d = nil) or (d^.kind <> dkVar) or (e^.refWith <> nil) or
       not arrayOf(d^.varType, t.info) or
       ((e^.convOp <> nil) and not e^.convSuspended) then
    begin
      unsupported('this array: ' + exprText(e), e^.b);
      exit;
    end;
    t.decl := d;
    if boundTerm(bound, d, term) then
    begin
      t.isShared := t.info.isDyn;
      t.term := term;
      if boundTerm(boundLength, d, term) then
        t.len := term;
      exit(true);
    end;
    i := variable(d, e^.b);
  end;
  if i < 0 then
    exit;
  t.index := i;
  t.isShared := t.info.isDyn and not sole(i);
  t.term := current(i);
  k := varAt(i)^.lengthVar;
  if k >= 0 then
    t.len := current(k);
  if inEnsuresClause and not inOld and (d^.owner = cur) and not isSelf(d) and
     (d^.varKind = vkValueParam) then
  begin
    readParam(i);
    if k >= 0 then
      readParam(k);
  end;
  arrayTerm := true;
end;

function isText(e: PNode): boolean; forward;
function stringValue(e: PNode; capacity: int64; var t: TArrayTerm): boolean;
  forward;

function select_(e: PNode): string;
var
  t: TArrayTerm;
  k, sel: string;
  isLocal, text: boolean;
begin
  select_ := '0';
  if e^.idxProp <> nil then
  begin
    unsupported('a property', e^.b);
    exit;
  end;
  text := isText(e^.base);
  if not text and (e^.base^.typ <> nil) then { (nil in a generic routine) }
    text := e^.base^.typ^.kind = tyStringLit;
  if text then
  begin
    if not stringValue(e^.base, anyLength, t) then
      exit;
  end
  else if not arrayTerm(e^.base, t) then
    exit;
  k := element(t, e^.index, e^.index^.b);
  if failed then
    exit;
  if t.info.innerCount > 0 then { (a row, where a number is wanted) }
  begin
    unsupported('this array: ' + exprText(e), e^.b);
    exit;
  end;
  sel := app('select', t.term, k);
  { an element holds a value of its type (a local array's may not yet; what is
    in a string is a byte) }
  isLocal := ((t.decl <> nil) or (t.own >= 0)) and not t.info.isString;
  if isLocal then
    if t.decl = nil then
      isLocal := cur^.methodKind = mtConstructor
    else if isSelf(t.decl) then
      isLocal := cur^.methodKind = mtConstructor
    else
      isLocal := unsetAtStart(t.decl);
  if (t.info.elem.sort = sortInt) and ((t.info.elem.bits <> 0) or not isLocal) and
     (path <> 'false') then
    if quantified.count = 0 then
      assume(implies(path, within(sel, t.info.elem)))
    else if runs then { (for the checks that follow, for this index) }
      path := both(path, within(sel, t.info.elem));
  select_ := sel;
end;

{ contract.forall(i, Lo, Hi, P) }
function forAll_(e: PNode): string;
var
  d: PDecl;
  lo, hi, base, name, range_, outer, body: string;
  q: PQuant;
begin
  forAll_ := 'true';
  d := PNode(listGet(e^.args, 0))^.refDecl;
  lo := expr(PNode(listGet(e^.args, 1)));
  hi := expr(PNode(listGet(e^.args, 2)));
  if failed then
    exit;
  if runs then { (its bounds are Integers) }
  begin
    lo := convert(lo, valuesOf(PNode(listGet(e^.args, 1))^.typ),
                  valuesOf(d^.varType), PNode(listGet(e^.args, 1))^.b);
    hi := convert(hi, valuesOf(PNode(listGet(e^.args, 2))^.typ),
                  valuesOf(d^.varType), PNode(listGet(e^.args, 2))^.b);
  end;
  base := nameStr(d^.ident.name);
  name := nextName(base);
  range_ := app('and', app('<=', lo, name), app('<=', name, hi));
  bind(names, d, name);
  new(q);
  q^.name := name;
  q^.range := range_;
  listAdd(quantified, q);
  { (inside, checks are about every value of the name) }
  outer := path;
  body := expr(PNode(listGet(e^.args, 3)));
  path := outer;
  quantified.count := quantified.count - 1;
  names.count := names.count - 1;
  forAll_ := '(forall ((' + name + ' Int)) (=> ' + range_ + ' ' + body + '))';
end;

{ permutation(A, B): each value is in both arrays as often. The solver gets a
  function count of an array and its bounds, which gives how often each value is
  in it, and is told what each write of an element does to that: one less of the
  old value, one more of the new. }

{ Which function counts the elements of a: 0 if none does. }
function countOf(const a: TArrayInfo): longint;
begin
  case a.elem.sort of
    sortInt: countOf := 1;
    sortBool: countOf := 2;
    sortFP64: countOf := 3;
    sortFP32: countOf := 4;
  else
    countOf := 0;
  end;
end;

function countName(k: longint): string;
begin
  case k of
    1: countName := 'count.Int';
    2: countName := 'count.Bool';
    4: countName := 'count.Single';
  else
    countName := 'count.Double';
  end;
end;

function countTerm(const a: TArrayInfo; const array_, len: string): string;
var
  r: TValues;
begin
  if a.isStatic then
  begin
    r := range(a.lo, a.hi);
    countTerm := '(' + countName(countOf(a)) + ' ' + array_ + ' ' + loText(r) +
                 ' ' + hiText(r) + ')';
  end
  else
    countTerm := '(' + countName(countOf(a)) + ' ' + array_ + ' 0 (- ' + len +
                 ' 1))';
end;

procedure counted(w: PElementWrite);
var
  old, was, less, in_: string;
  r: TValues;
begin
  old := app('select', w^.before, w^.k);
  was := countTerm(w^.info, w^.before, w^.len);
  less := nextName('counts');
  bufAdd(script, '(declare-const ' + less + ' (Array ' +
         sortName(w^.info.elem.sort) + ' Int))' + #10);
  assume(app('=', less, '(store ' + was + ' ' + old + ' (- ' +
             app('select', was, old) + ' 1))'));
  if w^.info.isStatic then
  begin
    r := range(w^.info.lo, w^.info.hi);
    in_ := app('and', app('<=', loText(r), w^.k), app('<=', w^.k, hiText(r)));
  end
  else
    in_ := app('and', app('<=', '0', w^.k), app('<', w^.k, w^.len));
  assume(implies(in_, app('=', countTerm(w^.info, w^.after, w^.len),
                          '(store ' + less + ' ' + w^.value + ' (+ ' +
                          app('select', less, w^.value) + ' 1))')));
end;

function permutation(e: PNode): string;
var
  t: array[0..1] of TArrayTerm;
  size: array[0..1] of string;
  a: PNode;
  i, k: longint;
  ok, was: boolean;
  elem: string;
  saved, savedBound, savedLength, savedField: TPtrList;
begin
  permutation := 'true';
  for i := 0 to 1 do
  begin
    a := PNode(listGet(e^.args, i));
    while a^.kind = nkParen do
      a := a^.inner;
    ok := false;
    if a^.kind = nkUnary then
      ok := a^.uop = uoOld;
    if ok then
    begin
      copyState(state, saved);
      copyState(oldState, state);
      copyState(bound, savedBound);
      copyState(oldBound, bound);
      copyState(boundLength, savedLength);
      copyState(oldBoundLength, boundLength);
      copyState(boundField, savedField);
      copyState(oldBoundField, boundField);
      was := inOld;
      inOld := true;
      ok := arrayTerm(a^.operand, t[i]);
      inOld := was;
      copyState(savedBound, bound);
      copyState(savedLength, boundLength);
      copyState(savedField, boundField);
      copyState(saved, state);
    end
    else
      ok := arrayTerm(a, t[i]);
    if not ok then
      exit;
  end;
  if quantified.count > 0 then
  begin
    unsupported('a ''permutation'' in a ''forall''', e^.b);
    exit;
  end;
  k := countOf(t[0].info);
  if (k = 0) or (t[0].info.innerCount > 0) or (t[1].info.innerCount > 0) then
  begin
    unsupported('a ''permutation'' of these elements', e^.b);
    exit;
  end;
  if not counting[k] then
  begin
    elem := sortName(t[0].info.elem.sort);
    bufAdd(script, '(declare-fun ' + countName(k) + ' ((Array Int ' + elem +
           ') Int Int) (Array ' + elem + ' Int))' + #10);
    counting[k] := true;
    for i := 0 to elementWrites.count - 1 do
      if countOf(PElementWrite(listGet(elementWrites, i))^.info) = k then
        counted(PElementWrite(listGet(elementWrites, i)));
  end;
  for i := 0 to 1 do
    if t[i].info.isStatic then
      size[i] := num(t[i].info.hi - t[i].info.lo + 1)
    else
      size[i] := t[i].len;
  permutation := app('and', app('=', size[0], size[1]),
                     app('=', countTerm(t[0].info, t[0].term, t[0].len),
                         countTerm(t[1].info, t[1].term, t[1].len)));
end;

procedure assignElement(s: PNode);
var
  v, k, value: string;
  x: PNode;
  t: TArrayTerm;
  w: PElementWrite;
  i, row: longint;
begin
  x := s^.target;
  { (the value first, as the compiled program does) }
  v := expr(s^.value);
  if failed then
    exit;
  if x^.idxProp <> nil then
  begin
    unsupported('assigning to this: ' + exprText(x), x^.b);
    exit;
  end;
  if not place(x^.base, t) then
    exit;
  if t.isShared then { (another variable may be the same array) }
  begin
    unsupported('writing an element of a dynamic array', x^.b);
    exit;
  end;
  k := element(t, x^.index, x^.index^.b);
  if failed then
    exit;
  if t.index < 0 then
  begin
    unsupported('assigning to this: ' + exprText(x), x^.b);
    exit;
  end;
  if varAt(t.index)^.info.isDyn and not sole(t.index) then
  begin { (a call in the index) }
    unsupported('writing an element of a dynamic array', x^.b);
    exit;
  end;
  mayModifyVar(t.index, x^.b);
  value := convert(v, valuesOf(s^.value^.typ), t.info.elem, s^.value^.b);
  row := t.pathCount;
  t.path[t.pathCount] := k;
  t.pathCount := t.pathCount + 1;
  if path = 'false' then
    exit;
  assign(t.index, put(current(t.index), t, 0, value));
  if t.info.isString or (t.info.innerCount > 0) or (countOf(t.info) = 0) then
    exit;
  new(w);
  w^.info := t.info;
  w^.before := t.term;
  w^.len := t.len;
  w^.k := k;
  w^.value := value;
  w^.after := current(t.index);
  for i := 0 to row - 1 do
    w^.after := app('select', w^.after, t.path[i]);
  if counting[countOf(t.info)] then
    counted(w)
  else
    listAdd(elementWrites, w);
end;

function opSpelling(op: TBinaryOp): string;
begin
  case op of
    boAdd: opSpelling := '+';
    boSub: opSpelling := '-';
    boOr: opSpelling := 'or';
    boXor: opSpelling := 'xor';
    boMul: opSpelling := '*';
    boRealDiv: opSpelling := '/';
    boIntDiv: opSpelling := 'div';
    boMod: opSpelling := 'mod';
    boAnd: opSpelling := 'and';
    boShl: opSpelling := 'shl';
    boShr: opSpelling := 'shr';
    boEq: opSpelling := '=';
    boNe: opSpelling := '<>';
    boLt: opSpelling := '<';
    boLe: opSpelling := '<=';
    boGt: opSpelling := '>';
    boGe: opSpelling := '>=';
    boIn: opSpelling := 'in';
    boAs: opSpelling := 'as';
    boIs: opSpelling := 'is';
  end;
end;

procedure emptyTerm(var t: TArrayTerm);
begin
  t.info.isString := true;
  t.info.isDyn := false;
  t.info.isStatic := false;
  t.info.elem := characters(255);
  t.info.capacity := 2147483647;
  t.info.lo := 0;
  t.info.hi := -1;
  t.info.innerCount := 0;
  t.term := '';
  t.len := '';
  t.decl := nil;
  t.index := -1;
  t.heap := -1;
  t.own := -1;
  t.place := nil;
  t.object_ := '';
  t.whole := '';
  t.pathCount := 0;
  t.isShared := false;
  t.isKnown := false;
  listInit(t.chars);
end;

procedure literalText(text: PName; var t: TArrayTerm);
var
  i, n: longint;
  c: string;
begin
  n := text^.len;
  t.info.capacity := n;
  t.term := declare('literal', sortIntArray);
  for i := 0 to n - 1 do
  begin
    c := intToStr(ord(text^.chars^[i]));
    listAdd(t.chars, newStr(c));
    t.term := '(store ' + t.term + ' ' + intToStr(i + 1) + ' ' + c + ')';
  end;
  t.isKnown := true;
  t.len := intToStr(n);
end;

function charAt(const t: TArrayTerm; i: longint): string;
begin
  charAt := PStr(listGet(t.chars, i))^.text;
end;

{ A new string of len characters; false (reported) in a forall, where it
  depends on what that ranges over. }
function newText(const len: string; capacity: int64; var t: TArrayTerm;
                 loc: TLoc): boolean;
begin
  newText := false;
  if quantified.count > 0 then
  begin
    unsupported('a string made in a ''forall''', loc);
    exit;
  end;
  emptyTerm(t);
  t.info.capacity := capacity;
  t.term := declare('text', sortIntArray);
  t.len := named('text.len', len);
  newText := true;
end;

{ dest[at..] is count characters of source, from start on (all from 1). }
procedure copyChars(const dest: TArrayTerm; const at: string;
                    const source: TArrayTerm; const start, count: string);
var
  few, i: int64;
  place, sel: string;
begin
  if constantTerm(count, few) then
    if few <= fewChars then
    begin
      for i := 0 to few - 1 do
        assume(app('=', app('select', dest.term, folded(app('+', at, num(i)))),
                   app('select', source.term,
                       folded(app('+', start, num(i))))));
      exit;
    end;
  if at = start then
    place := 'pas_i'
  else
    place := app('+', app('-', 'pas_i', at), start);
  sel := app('select', dest.term, 'pas_i');
  assumeExact('(forall ((pas_i Int)) (! (=> ' +
              app('and', app('<=', at, 'pas_i'),
                  app('<', 'pas_i', app('+', at, count))) + ' ' +
              app('=', sel, app('select', source.term, place)) +
              ') :pattern (' + sel + ')))');
end;

{ A string of more characters than a LongInt counts stops the program, as when
  there is no memory for it (S5). }
procedure mustFit(const len: string);
var
  n: int64;
begin
  if not inClause and not constantTerm(len, n) then
    assume(implies(path, app('<=', len, '2147483647')));
end;

{ a + b; short: cut to 255 characters. }
function joined(const a, b: TArrayTerm; short: boolean; var t: TArrayTerm;
                loc: TLoc): boolean;
var
  len, whole: string;
  most, capacity: int64;
  i: longint;
begin
  joined := false;
  if a.isKnown and (a.chars.count = 0) then
  begin
    t := b;
    exit(true);
  end;
  len := folded(app('+', a.len, b.len));
  most := 2147483647;
  if short then
    most := 255;
  capacity := a.info.capacity + b.info.capacity;
  whole := len;
  if capacity > most then
  begin
    capacity := most;
    if short then
      whole := '(ite (<= ' + len + ' 255) ' + len + ' 255)';
  end;
  if b.isKnown and (b.chars.count <= fewChars) then { (after what a has) }
  begin
    t := a;
    t.decl := nil;
    t.index := -1;
    t.heap := -1;
    t.own := -1;
    listInit(t.chars);
    if a.isKnown then
      for i := 0 to a.chars.count - 1 do
        listAdd(t.chars, listGet(a.chars, i));
    for i := 0 to b.chars.count - 1 do
    begin
      t.term := '(store ' + t.term + ' ' +
                folded(app('+', a.len, intToStr(i + 1))) + ' ' +
                charAt(b, i) + ')';
      if a.isKnown then
        listAdd(t.chars, listGet(b.chars, i));
    end;
    t.info.capacity := capacity;
    t.len := named('text.len', whole);
  end
  else
  begin
    if not newText(whole, capacity, t, loc) then
      exit;
    copyChars(t, '1', a, '1', a.len);
    copyChars(t, folded(app('+', a.len, '1')), b, '1', b.len);
  end;
  if not short then
    mustFit(t.len);
  joined := true;
end;

{ e, an integer. }
function wholeInt_(e: PNode): string;
var
  from: TValues;
  v: string;
begin
  wholeInt_ := '0';
  from := valuesOf(e^.typ);
  if from.sort <> sortInt then
  begin
    unsupported('this argument', e^.b);
    exit;
  end;
  v := expr(e);
  if not failed then
    wholeInt_ := folded(v);
end;

function isLongInt_(e: PNode): boolean;
begin
  isLongInt_ := not exceeds(valuesOf(e^.typ), integerValues(32, true));
end;

{ i, the value of e, as the LongInt that a string routine takes (S2). }
function asLongInt_(e: PNode; const i: string): string;
begin
  if failed or isLongInt_(e) then
    asLongInt_ := i
  else
    asLongInt_ := wrap(i, integerValues(32, true));
end;

function longInt_(e: PNode): string;
begin
  longInt_ := asLongInt_(e, wholeInt_(e));
end;

{ How many characters there are from index on (from 1) in a string of len, of
  the count asked for; 0 if index is after the end. }
function available(const len, index, count: string): string;
var
  rest: string;
begin
  rest := folded(app('+', app('-', len, index), '1'));
  available := '(ite (or (<= ' + count + ' 0) (> ' + index + ' ' + len +
               ')) 0 (ite (<= ' + count + ' ' + rest + ') ' + count + ' ' +
               rest + '))';
end;

{ Copy(s, i, n) (S2) }
function copied(const args: TPtrList; var t: TArrayTerm; loc: TLoc): boolean;
var
  s: TArrayTerm;
  i, n: string;
  from: int64;
  mark: longint;
begin
  copied := false;
  if not stringValue(PNode(listGet(args, 0)), anyLength, s) then
    exit;
  mark := reading.count;
  holdArray(s);
  i := longInt_(PNode(listGet(args, 1)));
  n := longInt_(PNode(listGet(args, 2)));
  if failed then
    exit;
  releaseReads(mark);
  if constantTerm(i, from) then
  begin
    if from < 1 then
      i := '1';
  end
  else
    i := named('text.at', '(ite (< ' + i + ' 1) 1 ' + i + ')');
  n := named('text.count', n);
  if not newText(available(s.len, i, n), s.info.capacity, t, loc) then
    exit;
  if i = '1' then { (the same characters, fewer of them) }
    t.term := s.term
  else
    copyChars(t, '1', s, i, t.len);
  copied := true;
end;

{ Is t the type of a string, or e a string? }
function isTextType(t: PType): boolean;
var
  info: TArrayInfo;
begin
  isTextType := false;
  if arrayOf(t, info) then
    isTextType := info.isString;
end;

function isText(e: PNode): boolean;
begin
  while e^.kind = nkParen do
    e := e^.inner;
  isText := isTextType(e^.typ);
end;

function stringTerm(e: PNode; var t: TArrayTerm): boolean;
var
  inner, name, node: PNode;
  text: boolean;
  c, unused: string;
  a, b: TArrayTerm;
  d: PDecl;
  none: TPtrList;
  k, mark, on_: longint;
begin
  stringTerm := false;
  inner := e;
  while inner^.kind = nkParen do
    inner := inner^.inner;
  emptyTerm(t);
  if ((inner^.convOp <> nil) and not inner^.convSuspended) or
     (inner^.lowCode <> nil) then
  begin
    unsupported('a user-defined conversion', e^.b);
    exit;
  end;
  if inner^.kind = nkStringLit then
    if inner^.strWide = 0 then
    begin
      literalText(inner^.strValue, t);
      exit(true);
    end;
  text := isTextType(inner^.typ);
  name := nil;
  if inner^.kind = nkBinary then
    name := inner^.binConstRef
  else if inner^.kind = nkNameRef then
    name := inner;
  d := nil;
  if name <> nil then
    d := name^.refDecl;
  if d <> nil then
    if d^.kind = dkConst then
      if (d^.constValue.kind = ckString) and
         (text or (valuesOf(inner^.typ).sort = 0)) then
      begin
        literalText(d^.constValue.strVal, t);
        exit(true);
      end;
  if e^.typ <> nil then
    if e^.typ^.kind = tyChar then
    begin
      c := expr(e);
      if failed then
        exit;
      t.info.capacity := 1;
      t.term := '(store ' + declare('literal', sortIntArray) + ' 1 ' + c + ')';
      t.len := '1';
      t.isKnown := true;
      listAdd(t.chars, newStr(c));
      exit(true);
    end;
  if text and (inner^.kind = nkBinary) then
    if (inner^.bop = boAdd) and (inner^.opDecl = nil) and
       (inner^.binConstRef = nil) then
    begin
      if not stringValue(inner^.lhs, anyLength, a) then
        exit;
      mark := reading.count;
      holdArray(a);
      if not stringValue(inner^.rhs, anyLength, b) then
        exit;
      releaseReads(mark);
      exit(joined(a, b, inner^.typ^.kind <> tyAnsiString, t, inner^.opLoc));
    end;
  if text then
    if methodOf(inner, none, on_) <> nil then
    begin
      unused := invoke(methodOf(inner, none, on_), none, inner^.b, @t, on_);
      exit(not failed);
    end;
  if inner^.kind = nkCall then
    d := inner^.callDecl;
  if text and (d <> nil) and (inner^.kind <> nkBinary) then
  begin
    if d^.kind = dkRoutine then
    begin
      if inner^.kind = nkCall then
      begin
        if inner^.callWith = nil then
        begin
          unused := invoke(d, inner^.args, inner^.b, @t, onNone);
          exit(not failed);
        end;
      end
      else if name^.refWith = nil then
      begin
        listInit(none);
        unused := invoke(d, none, inner^.b, @t, onNone);
        exit(not failed);
      end;
    end;
    if (d^.kind = dkBuiltin) and (inner^.kind = nkCall) then
    begin
      if d^.builtin = bkCopy then
        exit(copied(inner^.args, t, inner^.b));
      if d^.builtin = bkConcat then
      begin
        mark := reading.count;
        for k := 0 to inner^.args.count - 1 do
        begin
          a := t;
          node := PNode(listGet(inner^.args, k));
          if not stringValue(node, anyLength, b) then
            exit;
          holdArray(b);
          if k = 0 then
            t := b
          else if not joined(a, b, inner^.typ^.kind <> tyAnsiString, t,
                             inner^.b) then
            exit;
        end;
        releaseReads(mark);
        exit(true);
      end;
    end;
  end;
  stringTerm := arrayTerm(e, t);
end;

{ e as a string of at most capacity characters: a variable, a literal, a
  character, or what an operation or a function makes. }
function stringValue(e: PNode; capacity: int64; var t: TArrayTerm): boolean;
begin
  stringValue := false;
  if failed then
    exit;
  if not stringTerm(e, t) then
    exit;
  if not t.info.isString then
  begin
    unsupported('this string', e^.b);
    exit;
  end;
  if t.info.capacity > capacity then
  begin
    unsupported('a string that may be cut to fit', e^.b);
    exit;
  end;
  stringValue := true;
end;

{ A comparison of strings (S1). }
function compareText(e: PNode): string;
var
  a, b: TArrayTerm;
  op: TBinaryOp;
  same, k, exact, c, n, next, na, nb, endA, endB, x: string;
  i, mark: longint;

  { b is known: that a is it }
  procedure sameAs(const other, text: TArrayTerm);
  begin
    same := app('=', other.len, intToStr(text.chars.count));
    if text.chars.count > 0 then
    begin
      same := '(and ' + same;
      for i := 0 to text.chars.count - 1 do
      begin
        c := app('select', other.term, intToStr(i + 1));
        if other.isKnown and (i < other.chars.count) then
          c := charAt(other, i);
        same := same + ' ' + app('=', c, charAt(text, i));
      end;
      same := same + ')';
    end;
  end;

begin
  compareText := '0';
  if not stringValue(e^.lhs, anyLength, a) then
    exit;
  mark := reading.count;
  holdArray(a);
  if not stringValue(e^.rhs, anyLength, b) then
    exit;
  releaseReads(mark);
  op := e^.bop;
  if op in [boEq, boNe] then
  begin
    if a.isKnown then
      sameAs(b, a)
    else if b.isKnown then
      sameAs(a, b)
    else
    begin
      k := nextName('pas_i');
      exact := app('and', app('=', a.len, b.len),
                   '(forall ((' + k + ' Int)) (=> ' +
                   app('and', app('<=', '1', k), app('<=', k, a.len)) + ' ' +
                   app('=', app('select', a.term, k),
                       app('select', b.term, k)) + '))');
      if quantified.count > 0 then
        same := exact
      else
      begin
        same := declare('same', sortBool);
        assume(app('=>', same, app('=', a.len, b.len)));
        assume(app('=>', app('and', app('=', a.len, '0'),
                             app('=', b.len, '0')), same));
        assumeExact(app('=', same, exact));
      end;
    end;
    if op = boEq then
      exit(same);
    exit(app1('not', same));
  end;
  if quantified.count > 0 then
  begin
    unsupported('''' + opSpelling(op) + ''' of strings in a ''forall''',
                e^.opLoc);
    exit;
  end;
  { how many characters they start with alike; the next one decides }
  n := declare('alike', sortInt);
  next := app('+', n, '1');
  na := app('select', a.term, next);
  nb := app('select', b.term, next);
  endA := app('=', n, a.len);
  endB := app('=', n, b.len);
  assume(app('and', app('<=', '0', n),
             app('and', app('<=', n, a.len), app('<=', n, b.len))));
  assume('(or ' + endA + ' ' + endB + ' ' + app1('not', app('=', na, nb)) +
         ')');
  assume(app('or', endA, within(na, characters(255))));
  assume(app('or', endB, within(nb, characters(255))));
  assumeExact('(forall ((pas_i Int)) (=> ' +
              app('and', app('<=', '1', 'pas_i'), app('<=', 'pas_i', n)) + ' ' +
              app('=', app('select', a.term, 'pas_i'),
                  app('select', b.term, 'pas_i')) + '))');
  if op in [boGt, boLe] then
  begin
    x := endA;
    endA := endB;
    endB := x;
    x := na;
    na := nb;
    nb := x;
  end;
  { (the first ends and the second does not, or its next character is less) }
  x := app('and', app1('not', endB), app('or', endA, app('<', na, nb)));
  if op in [boLt, boGt] then
    compareText := x
  else
    compareText := app1('not', x);
end;

{ Pos(a, b) (S2) }
function position(e: PNode): string;
var
  sub, s: TArrayTerm;
  p, last, found: string;
  few: boolean;
  mark: longint;

  { that sub is at place in s }
  function there(const place: string): string;
  var
    i: longint;
    all, at: string;
  begin
    if not few then
      exit('(forall ((pas_j Int)) (=> (and (<= 1 pas_j) (<= pas_j ' + sub.len +
           ')) ' + app('=', app('select', s.term,
                                app('-', app('+', place, 'pas_j'), '1')),
                       app('select', sub.term, 'pas_j')) + '))');
    all := '';
    if sub.chars.count > 1 then
      all := '(and';
    for i := 0 to sub.chars.count - 1 do
    begin
      if sub.chars.count > 1 then
        all := all + ' ';
      at := place;
      if i > 0 then
        at := app('+', place, intToStr(i));
      all := all + app('=', app('select', s.term, at), charAt(sub, i));
    end;
    if sub.chars.count > 1 then
      all := all + ')';
    there := all;
  end;

begin
  position := '0';
  if not stringValue(PNode(listGet(e^.args, 0)), anyLength, sub) then
    exit;
  mark := reading.count;
  holdArray(sub);
  if not stringValue(PNode(listGet(e^.args, 1)), anyLength, s) then
    exit;
  releaseReads(mark);
  if sub.isKnown and (sub.chars.count = 0) then
    exit;
  if quantified.count > 0 then
  begin
    unsupported('''Pos'' in a ''forall''', e^.b);
    exit;
  end;
  p := declare('pos', sortInt);
  { the last place where it can be }
  last := named('pos.last', folded(app('-', app('+', s.len, '1'), sub.len)));
  assume(app('or', app('=', p, '0'),
             app('and', app('<=', '1', sub.len),
                 app('and', app('<=', '1', p), app('<=', p, last)))));
  few := sub.isKnown and (sub.chars.count <= fewChars);
  found := app('=>', app1('not', app('=', p, '0')), there(p));
  if few then
    assume(found)
  else
    assumeExact(found);
  assumeExact('(forall ((pas_i Int)) (=> (and (<= 1 ' + sub.len +
              ') (<= 1 pas_i) (<= pas_i ' + last + ') (or (= ' + p +
              ' 0) (< pas_i ' + p + '))) ' + app1('not', there('pas_i')) +
              '))');
  position := p;
end;

{ x in [a, b..c], of constants: those that are not 0..255 are not in it. }
function inSet(e: PNode): string;
var
  v: TValues;
  x, any, first, last: string;
  i, count: longint;
  lo, hi: int64;
  el: PSetElement;
  ok: boolean;
begin
  inSet := '0';
  v := valuesOf(e^.lhs^.typ);
  if e^.rhs^.kind <> nkSetCtor then
  begin
    unsupported('''in'' of a set that is not written there', e^.opLoc);
    exit;
  end;
  if v.sort <> sortInt then
  begin
    unsupported('''in'' of this type', e^.opLoc);
    exit;
  end;
  x := expr(e^.lhs);
  any := '';
  count := 0;
  for i := 0 to e^.rhs^.setElems.count - 1 do
  begin
    el := PSetElement(listGet(e^.rhs^.setElems, i));
    first := folded(expr(el^.lo));
    last := first;
    if el^.hi <> nil then
      last := folded(expr(el^.hi));
    if failed then
      exit;
    ok := constantTerm(first, lo);
    if ok then
      ok := constantTerm(last, hi);
    if not ok then
    begin
      unsupported('''in'' of a set with an element that is not a constant',
                  el^.lo^.b);
      exit;
    end;
    if lo < 0 then
      lo := 0;
    if hi > 255 then
      hi := 255;
    if lo > hi then
      continue;
    if lo = hi then
      any := any + ' ' + app('=', 'pas_x', num(lo))
    else
      any := any + ' ' + app('and', app('<=', num(lo), 'pas_x'),
                             app('<=', 'pas_x', num(hi)));
    count := count + 1;
  end;
  if failed then
    exit;
  if count = 0 then
    exit('false');
  if count > 1 then
    any := ' (or' + any + ')';
  inSet := '(let ((pas_x ' + x + '))' + any + ')';
end;

{ The string variable dest gets source. }
procedure setText(const dest, source: TArrayTerm; loc: TLoc);
begin
  if (dest.index < 0) or (dest.pathCount > 0) then
  begin
    unsupported('assigning to this: a string', loc);
    exit;
  end;
  mayModifyVar(dest.index, loc);
  assign(dest.index, source.term);
  assign(varAt(dest.index)^.lengthVar, source.len);
end;

{ SetLength(s, n), Delete(s, i, n) and Insert(a, s, i) (S2, S5) }
{ SetLength(a, n) of a dynamic array: a is a new array, with the elements that
  it had as far as they fit, and others that are 0 (O18). }
procedure dynLength(s: PNode);
var
  target_: PNode;
  old: TArrayTerm;
  n, zero_, new_, len, sel: string;
  bad, isObject: boolean;
  a: TArrayInfo;
  mark: longint;
begin
  target_ := PNode(listGet(s^.args, 0));
  mark := reading.count;
  isObject := ofObject(target_);
  if isObject then
  begin
    if not place(target_, old) then
      exit;
    holdArray(old);
  end;
  n := wholeInt_(PNode(listGet(s^.args, 1)));
  if not failed then
  begin
    bad := not arrayOf(target_^.typ, a);
    if not bad then
      bad := a.innerCount > 0;
    if bad then
      unsupported('''' + nameStr(s^.callee.spelling) + ''' of this type: ' +
                  typeText(target_^.typ), s^.b);
  end;
  if failed then
    exit;
  releaseReads(mark);
  if not isObject then
  begin
    emptyTerm(old);
    if not arrayTerm(target_, old) then
      exit;
  end;
  if (old.index < 0) or (old.pathCount > 0) then
  begin
    unsupported('assigning to this: ' + exprText(target_), target_^.b);
    exit;
  end;
  check(app('<=', '0', n), 'invalid length of a dynamic array', s^.b);
  { length stops the program for a longer one, not SetLength. Reported here, so
    that every array of proved code has a length. }
  if not isLongInt_(PNode(listGet(s^.args, 1))) then
    check(app('<=', n, '2147483647'),
          'the length of an array does not fit a longint', s^.b);
  if old.info.elem.sort = sortBool then
    zero_ := 'false'
  else if old.info.elem.sort = sortFP64 then
    zero_ := '(_ +zero 11 53)'
  else if old.info.elem.sort = sortFP32 then
    zero_ := '(_ +zero 8 24)'
  else
    zero_ := '0';
  new_ := declare('array', arraySort(old.info));
  len := named('array.len', n);
  sel := app('select', new_, 'pas_i');
  assumeExact('(forall ((pas_i Int)) (! (=> (and (<= 0 pas_i) (< pas_i ' +
              len + ')) (= ' + sel + ' (ite (< pas_i ' + old.len + ') ' +
              app('select', old.term, 'pas_i') + ' ' + zero_ +
              '))) :pattern (' + sel + ')))');
  mayModifyVar(old.index, target_^.b);
  assign(old.index, new_);
  assign(varAt(old.index)^.lengthVar, len);
  setSole(old.index, true);
end;

{ An array: a variable's, or a dynamic or static one that a function returns. }
function arrayValue(e: PNode; var t: TArrayTerm): boolean; forward;

{ The value of e for the dynamic array dest (its term can be empty): nil, a
  variable, or what a function gives. }
function dynValue(e: PNode; const dest: TArrayTerm; var t: TArrayTerm): boolean;
var
  a: TArrayInfo;
  conv: boolean;
begin
  while e^.kind = nkParen do
    e := e^.inner;
  conv := (e^.convOp <> nil) and not e^.convSuspended;
  if (e^.kind = nkNil) and not conv then
  begin
    t := dest;
    t.decl := nil;
    t.index := -1;
    t.heap := -1;
    t.own := -1;
    t.len := '0';
    if t.term = '' then
      t.term := declare('nil', arraySort(t.info));
    exit(true);
  end;
  emptyTerm(t);
  if conv or not arrayOf(e^.typ, a) then
    exit(arrayTerm(e, t));
  if not a.isDyn then
    exit(arrayTerm(e, t));
  dynValue := arrayValue(e, t);
end;

function arrayValue(e: PNode; var t: TArrayTerm): boolean;
var
  none: TPtrList;
  a: TArrayInfo;
  on_: longint;
  f, d: PDecl;
  with_: boolean;
  unused: string;
begin
  while e^.kind = nkParen do
    e := e^.inner;
  emptyTerm(t);
  if (e^.convOp <> nil) and not e^.convSuspended or not arrayOf(e^.typ, a) then
    exit(arrayTerm(e, t));
  if not (a.isDyn or a.isStatic) then
    exit(arrayTerm(e, t));
  f := methodOf(e, none, on_);
  if f <> nil then
  begin
    unused := invoke(f, none, e^.b, @t, on_);
    exit(not failed);
  end;
  d := nil;
  with_ := false;
  if e^.kind = nkCall then
  begin
    d := e^.callDecl;
    with_ := e^.callWith <> nil;
  end
  else if e^.kind = nkNameRef then
  begin
    d := e^.refDecl;
    with_ := e^.refWith <> nil;
  end;
  if (d <> nil) and not with_ then
    if d^.kind = dkRoutine then
    begin
      if e^.kind = nkCall then
        unused := invoke(d, e^.args, e^.b, @t, onNone)
      else
      begin
        listInit(none);
        unused := invoke(d, none, e^.b, @t, onNone);
      end;
      exit(not failed);
    end;
  arrayValue := arrayTerm(e, t);
end;

procedure editText(s: PNode; kind: TBuiltinKind);
var
  target_: PNode;
  at: TLoc;
  source, old, new_: TArrayTerm;
  i, n, c, len, kept, same, last: string;
  mark: longint;
  capacity, known: int64;
  fits_, isObject: boolean;

  procedure characters_(const count, value: string);
  var
    sel: string;
  begin
    sel := app('select', new_.term, 'pas_i');
    assumeExact('(forall ((pas_i Int)) (! (=> (and (<= 1 pas_i) (<= pas_i ' +
                count + ')) (= ' + sel + ' ' + value + ')) :pattern (' + sel +
                ')))');
  end;

begin
  at := s^.b;
  if kind = bkInsert then
    target_ := PNode(listGet(s^.args, 1))
  else
    target_ := PNode(listGet(s^.args, 0));
  if (kind = bkSetLength) and (s^.args.count = 2) and (target_^.typ <> nil) then
    if target_^.typ^.kind = tyDynArray then
    begin
      dynLength(s);
      exit;
    end;
  if not isText(target_) or ((kind = bkSetLength) and (s^.args.count <> 2)) then
  begin
    unsupported('''' + nameStr(s^.callee.spelling) + ''' of this type: ' +
                typeText(target_^.typ), at);
    exit;
  end;
  mark := reading.count;
  if kind = bkInsert then
  begin
    if not stringValue(PNode(listGet(s^.args, 0)), anyLength, source) then
      exit;
    holdArray(source);
  end;
  { (the object first, as the compiled program does) }
  isObject := ofObject(target_);
  if isObject then
  begin
    if not place(target_, old) then
      exit;
    holdArray(old);
  end;
  if kind = bkInsert then
    i := longInt_(PNode(listGet(s^.args, 2)))
  else if kind = bkSetLength then
    i := wholeInt_(PNode(listGet(s^.args, 1)))
  else
    i := longInt_(PNode(listGet(s^.args, 1)));
  n := '';
  if kind = bkDelete then
    n := longInt_(PNode(listGet(s^.args, 2)));
  if failed then
    exit;
  releaseReads(mark);
  if not isObject then
  begin
    emptyTerm(old);
    if not arrayTerm(target_, old) then
      exit;
  end;
  capacity := old.info.capacity;
  same := app('select', old.term, 'pas_i');
  if kind = bkSetLength then
  begin
    fits_ := constantTerm(i, known);
    if fits_ then
      fits_ := (known <= 2147483647) or (capacity < 2147483647);
    if fits_ then
    begin
      if known < 0 then
        known := 0;
      if known > capacity then
        known := capacity;
      len := num(known);
    end
    else
    begin
      len := '(ite (< ' + i + ' 0) 0 ' + i + ')';
      if capacity < 2147483647 then
        len := '(ite (> ' + i + ' ' + num(capacity) + ') ' + num(capacity) +
               ' ' + len + ')';
    end;
    if not newText(len, capacity, new_, at) then
      exit;
    if (capacity = 2147483647) and not isLongInt_(PNode(listGet(s^.args, 1))) then
      mustFit(new_.len);
    { (the characters it adds are any) }
    kept := named('text.kept', '(ite (<= ' + old.len + ' ' + new_.len + ') ' +
                               old.len + ' ' + new_.len + ')');
    characters_(kept, same);
  end
  else if kind = bkDelete then
  begin
    c := named('text.count', '(ite (< ' + i + ' 1) 0 ' +
                             available(old.len, i, n) + ')');
    if not newText(app('-', old.len, c), capacity, new_, at) then
      exit;
    characters_(new_.len, '(ite (< pas_i ' + i + ') ' + same + ' ' +
                          app('select', old.term, app('+', 'pas_i', c)) + ')');
  end
  else
  begin
    if capacity < 2147483647 then
    begin
      unsupported('a string that may be cut to fit', at);
      exit;
    end;
    last := folded(app('+', old.len, '1'));
    i := named('text.at', '(ite (< ' + i + ' 1) 1 (ite (> ' + i + ' ' + last +
                          ') ' + last + ' ' + i + '))');
    if not newText(folded(app('+', old.len, source.len)), capacity, new_, at) then
      exit;
    mustFit(new_.len);
    characters_(new_.len,
                '(ite (< pas_i ' + i + ') ' + same + ' (ite (< pas_i ' +
                app('+', i, source.len) + ') ' +
                app('select', source.term,
                    app('+', app('-', 'pas_i', i), '1')) + ' ' +
                app('select', old.term, app('-', 'pas_i', source.len)) + '))');
  end;
  setText(old, new_, at);
end;

{ The record variable base names, or nil. }
{ A local variable of a class that is followed (G1): its object cannot be
  reached by any other name, because it is never passed, returned, stored or
  assigned to another variable. }
function objectName(base: PNode): PDecl;
var
  d: PDecl;
begin
  objectName := nil;
  while base^.kind = nkParen do
    base := base^.inner;
  if base^.kind <> nkNameRef then
    exit;
  d := base^.refDecl;
  if (d = nil) or (d^.kind <> dkVar) or (base^.refWith <> nil) then
    exit;
  if (base^.convOp <> nil) and not base^.convSuspended then
    exit;
  if tracked(d) then
    objectName := d;
end;

function recordName(base: PNode): PDecl;
var
  d: PDecl;
begin
  recordName := nil;
  while base^.kind = nkParen do
    base := base^.inner;
  if base^.kind <> nkNameRef then
    exit;
  d := base^.refDecl;
  if (d = nil) or (d^.kind <> dkVar) or (base^.refWith <> nil) then
    exit;
  if ((base^.convOp <> nil) and not base^.convSuspended) then
    exit;
  if not isRecordOf(d^.varType) and (objectName(base) = nil) then
    exit;
  recordName := d;
end;

{ The variable e (base.f) is, or -1. }
function field(e: PNode; write_: boolean): longint;
var
  d: PDecl;
  r: PRecordVars;
  k: longint;
begin
  d := recordName(e^.base);
  if (d <> nil) and (e^.fieldDecl <> nil) then
  begin
    r := fields(d, e^.b);
    if r^.liveVar >= 0 then
    begin
      check(current(r^.liveVar), '''' + nameStr(d^.ident.spelling) + ''' is nil', e^.b);
      check(app1('not', current(r^.goneVar)),
            '''' + nameStr(d^.ident.spelling) + ''' was freed', e^.b);
    end;
    for k := 0 to r^.indices.count - 1 do
      if (typeFieldAt(d^.varType, k) = followed(d^.varType, e^.fieldDecl)) and
         (fieldIndex(r, k) >= 0) then
        exit(fieldIndex(r, k));
  end;
  unsupported(fieldText(e, write_), e^.b);
  field := -1;
end;

function boundFieldTerm(d, f: PDecl; var term: string): boolean;
var
  i: longint;
  b: PBinding;
begin
  boundFieldTerm := false;
  for i := boundField.count - 1 downto 0 do
  begin
    b := PBinding(listGet(boundField, i));
    if (b^.decl = d) and (b^.field = f) then
    begin
      term := b^.term;
      exit(true);
    end;
  end;
end;

function fieldValue(e: PNode): string;
var
  d, f: PDecl;
  i: longint;
  term: string;
begin
  fieldValue := '0';
  if e^.fieldDecl <> nil then
    if (e^.fieldDecl^.kind = dkField) and e^.fieldDecl^.isOwned then
    begin
      unsupported('an owned field as a value', e^.b);
      exit;
    end;
  d := recordName(e^.base);
  if (d <> nil) and (e^.fieldDecl <> nil) then
    if boundFieldTerm(d, followed(d^.varType, e^.fieldDecl), term) then
      exit(term);
  f := nil;
  if d = nil then
    f := objectField(e, false);
  if f <> nil then
    if valuesOf(f^.fieldType).sort <> 0 then
    begin
      term := object_(e);
      if failed then
        exit;
      exit(readField(e, f, term, false, i));
    end;
  i := field(e, false);
  if i < 0 then
    exit;
  if inEnsuresClause and not inOld and (d^.owner = cur) and
     (d^.varKind = vkValueParam) then
    readParam(i);
  fieldValue := current(i);
end;

{ The object whose number is code (0: none) is freed, and every object it
  owns, and theirs: a freed object's owned fields are freed with it. }
procedure freeSubtree(const code: string);
var
  k, round: longint;
  g: longint;
  freed, owner: TPtrList;
  d: PDecl;
begin
  for k := 0 to objList.count - 1 do
  begin
    d := PDecl(listGet(objList, k));
    g := fields(d, d^.ident.loc)^.goneVar;
    assign(g, app('or', current(g), app('=', code, intToStr(k + 1))));
  end;
  for round := 0 to objList.count - 1 do
  begin
    listInit(freed);
    listInit(owner);
    for k := 0 to objList.count - 1 do
    begin
      d := PDecl(listGet(objList, k));
      listAdd(freed, newStr(current(fields(d, d^.ident.loc)^.goneVar)));
      listAdd(owner, newStr(current(fields(d, d^.ident.loc)^.ownerVar)));
    end;
    for k := 0 to objList.count - 1 do
    begin
      d := PDecl(listGet(objList, k));
      g := fields(d, d^.ident.loc)^.goneVar;
      assign(g, app('or', current(g),
                    pickTerm(PStr(listGet(owner, k))^.text, freed, 'false')));
    end;
  end;
end;

procedure derefCheck(d: PDecl; loc: TLoc);
var
  r: PRecordVars;
begin
  r := fields(d, loc);
  check(current(r^.liveVar), '''' + nameStr(d^.ident.spelling) + ''' is nil', loc);
  check(app1('not', current(r^.goneVar)),
        '''' + nameStr(d^.ident.spelling) + ''' was freed', loc);
end;

{ x := nil, and x := T.Create for an object variable (G1). false: not this. }
function assignObject(s: PNode): boolean;
var
  d: PDecl;
  r: PRecordVars;
  val, base: PNode;
  k: longint;
  fv: TValues;
begin
  assignObject := false;
  d := objectName(s^.target);
  if d = nil then
    exit;
  assignObject := true;
  r := fields(d, s^.b);
  if failed then
    exit;
  val := s^.value;
  while val^.kind = nkParen do
    val := val^.inner;
  listAdd(creates, d);
  if (countIn(creates, d) > 1) or (loops.count > 0) or (recording.count > 0) then
    listAdd(reassigned, d);
  if countIn(ownable, d) > 0 then { (its number would name another object) }
  begin
    unsupported('assigning an object variable that has been given to an owner',
                s^.b);
    exit;
  end;
  if val^.kind = nkNil then
  begin
    assign(r^.liveVar, 'false');
    assign(r^.goneVar, 'false');
    exit;
  end;
  if val^.kind = nkField then
  begin
    base := val^.base;
    if (nameStr(val^.fieldName.name) = 'create') and (base^.kind = nkNameRef) and
       (val^.typ = d^.varType) and (base^.typ = d^.varType) and
       (base^.refDecl <> nil) and (base^.refDecl^.kind = dkType) then
    begin
      for k := 0 to r^.indices.count - 1 do
      begin
        fv := valuesOf(typeFieldAt(d^.varType, k)^.fieldType);
        if (not ownedSlot(typeFieldAt(d^.varType, k))) and (fv.sort = sortInt) and
           ((fv.minValue > 0) or (fv.maxValue < 0)) then
        begin
          unsupported('a field whose type does not hold 0', s^.b);
          exit;
        end;
      end;
      for k := 0 to r^.indices.count - 1 do
      begin
        fv := valuesOf(typeFieldAt(d^.varType, k)^.fieldType);
        if ownedSlot(typeFieldAt(d^.varType, k)) then
          assign(fieldIndex(r, k), '0')
        else if fv.sort = sortBool then
          assign(fieldIndex(r, k), 'false')
        else
          assign(fieldIndex(r, k), '0');
      end;
      assign(r^.liveVar, 'true');
      assign(r^.goneVar, 'false');
      exit;
    end;
  end;
  unsupported('assigning this to an object variable', s^.b);
end;

{ x.Free for an object variable: the object is gone. }
function freeObject(s: PNode): boolean;
var
  call, f: PNode;
  d: PDecl;
  r: PRecordVars;
begin
  freeObject := false;
  call := s^.calleeExpr;
  if (call = nil) or (call^.kind <> nkIndirectCall) or (call^.calleeExpr = nil) then
    exit;
  f := call^.calleeExpr;
  if (f^.kind <> nkField) or (nameStr(f^.fieldName.name) <> 'free') or
     (call^.args.count > 0) then
    exit;
  d := objectName(f^.base);
  if d = nil then
    exit;
  freeObject := true;
  r := fields(d, s^.b);
  if failed then
    exit;
  { (Free of nil does nothing; of a freed object it frees twice) }
  check(app1('not', app('and', current(r^.liveVar), current(r^.goneVar))),
        '''' + nameStr(d^.ident.spelling) + ''' is freed twice', s^.b);
  { (an object that an owned field holds is freed again by its owner) }
  check(app('=', current(r^.ownerVar), '0'),
        '''' + nameStr(d^.ident.spelling) +
        ''' is freed, but an owner would free it again', s^.b);
  freeSubtree('(ite ' + current(r^.liveVar) + ' ' + intToStr(idOf(d)) + ' 0)');
end;

{ a.F := b, a.F := nil, a.F := move b.G for an owned field F of an object
  variable (G2). }
function assignOwned(s: PNode): boolean;
var
  tgt, val, moved: PNode;
  f, fromF, owner, held, from, o: PDecl;
  k, slot, fromSlot, step: longint;
  old, newCode, same, cur_, hit, name: string;
  up: TPtrList;

  function slotOf(d, fd: PDecl): longint;
  var
    r: PRecordVars;
    j: longint;
  begin
    slotOf := -1;
    r := fields(d, s^.b);
    for j := 0 to typeFieldCount(d^.varType) - 1 do
      if typeFieldAt(d^.varType, j) = fd then
        slotOf := fieldIndex(r, j);
  end;

begin
  assignOwned := false;
  tgt := s^.target;
  if tgt^.kind <> nkField then
    exit;
  f := tgt^.fieldDecl;
  if (f = nil) or not ownedSlot(f) then
    exit;
  owner := objectName(tgt^.base);
  if owner = nil then
    exit;
  assignOwned := true;
  val := s^.value;
  while val^.kind = nkParen do
    val := val^.inner;
  { move b.G: the place is left nil, the object has no owner }
  moved := nil;
  if val^.kind = nkMove then
  begin
    moved := val^.inner;
    while moved^.kind = nkParen do
      moved := moved^.inner;
    val := moved;
  end;
  held := nil;
  from := nil;
  fromF := nil;
  if moved <> nil then
  begin { (move of a variable needs an owned one: not followed) }
    if moved^.kind = nkField then
      fromF := moved^.fieldDecl;
    if (fromF <> nil) and ownedSlot(fromF) and (fromF^.fieldType = f^.fieldType) then
      from := objectName(moved^.base);
    if from = nil then
    begin
      unsupported('moving this into an owned field', s^.b);
      exit;
    end;
  end
  else if val^.kind <> nkNil then
  begin
    held := objectName(val);
    if (held = nil) or (held^.varType <> f^.fieldType) then
    begin
      unsupported('giving an owned field this object', s^.b);
      exit;
    end;
  end;
  fields(owner, s^.b);
  if failed then
    exit;
  if held <> nil then
  begin
    fields(held, s^.b);
    if failed then
      exit;
    if countIn(reassigned, held) > 0 then
    begin
      unsupported('an object variable that is assigned more than once or in a ' +
                  'loop, given to an owned field', s^.b);
      exit;
    end;
    listAdd(ownable, held);
    derefCheck(held, s^.b);
  end;
  if from <> nil then
  begin
    fields(from, s^.b);
    if failed then
      exit;
    derefCheck(from, s^.b);
  end;
  derefCheck(owner, tgt^.b);
  if failed then
    exit;
  slot := slotOf(owner, f);
  old := current(slot);
  if held <> nil then
    newCode := intToStr(idOf(held))
  else
    newCode := '0';
  if from <> nil then
  begin { the object the place holds: it has no owner, the place is nil }
    fromSlot := slotOf(from, fromF);
    newCode := current(fromSlot);
    for k := 0 to objList.count - 1 do
    begin
      o := PDecl(listGet(objList, k));
      assign(fields(o, s^.b)^.ownerVar,
             '(ite (= ' + newCode + ' ' + intToStr(idOf(o)) + ') 0 ' +
             current(fields(o, s^.b)^.ownerVar) + ')');
    end;
    assign(fromSlot, '0');
  end;
  same := app('=', old, newCode); { (the owner already holds it) }
  if held <> nil then
    name := chr(39) + nameStr(held^.ident.spelling) + chr(39)
  else
    name := 'the object';
  listInit(up);
  for k := 0 to objList.count - 1 do
  begin
    o := PDecl(listGet(objList, k));
    listAdd(up, newStr(current(fields(o, s^.b)^.ownerVar)));
  end;
  check(app('or', app('or', same, app('=', newCode, '0')),
            app('=', pickTerm(newCode, up, '0'), '0')),
        name + ' already has an owner', s^.b);
  { a cycle: the new owned object is the owner, or above it }
  cur_ := intToStr(idOf(owner));
  hit := 'false';
  for step := 0 to objList.count do
  begin
    hit := app('or', hit, app('=', cur_, newCode));
    cur_ := pickTerm(cur_, up, '0');
  end;
  check(app('or', app('or', same, app('=', newCode, '0')), app1('not', hit)),
        name + ' would own itself (an ownership cycle)', s^.b);
  { the object it held is freed, with what that one owned }
  freeSubtree('(ite ' + same + ' 0 ' + old + ')');
  assign(slot, newCode);
  for k := 0 to objList.count - 1 do
  begin
    o := PDecl(listGet(objList, k));
    assign(fields(o, s^.b)^.ownerVar,
           '(ite (= ' + newCode + ' ' + intToStr(idOf(o)) + ') ' +
           intToStr(idOf(owner)) + ' ' + current(fields(o, s^.b)^.ownerVar) + ')');
  end;
end;

{ x = nil and x <> nil for an object variable. }
function nilTest(e: PNode; var term: string): boolean;
var
  obj, nilNode: PNode;
  d: PDecl;
  r: PRecordVars;
  live: string;
begin
  nilTest := false;
  if (e^.bop <> boEq) and (e^.bop <> boNe) then
    exit;
  obj := e^.lhs;
  nilNode := e^.rhs;
  if obj^.kind = nkNil then
  begin
    obj := e^.rhs;
    nilNode := e^.lhs;
  end;
  if nilNode^.kind <> nkNil then
    exit;
  d := objectName(obj);
  if d = nil then
    exit;
  r := fields(d, e^.b);
  if failed then
    exit;
  live := current(r^.liveVar);
  if e^.bop = boEq then
    term := app1('not', live)
  else
    term := live;
  nilTest := true;
end;

{ The fields of the record of type t that e, a call of a function, gives; false:
  e is not one (or it is not followed, reported). }
function madeRecord(e: PNode; t: PType; var terms: TPtrList): boolean;
var
  f: PDecl;
  args: TPtrList;
  on_: longint;
  unused: string;
begin
  madeRecord := false;
  listInit(terms);
  while e^.kind = nkParen do
    e := e^.inner;
  if inClause or ((e^.convOp <> nil) and not e^.convSuspended) or
     (e^.lowCode <> nil) or (e^.typ <> t) or not isRecordOf(t) then
    exit;
  if not plain(t) then
    exit;
  listInit(args);
  on_ := onNone;
  f := methodOf(e, args, on_);
  if f = nil then
  begin
    on_ := onNone;
    listInit(args);
    if (e^.kind = nkCall) and (e^.callWith = nil) then
    begin
      f := e^.callDecl;
      args := e^.args;
    end
    else if (e^.kind = nkNameRef) and (e^.refWith = nil) then
      f := e^.refDecl;
    if f <> nil then
      if f^.kind <> dkRoutine then
        f := nil;
  end;
  if f = nil then
    exit;
  recordResult := @terms;
  unused := invoke(f, args, e^.b, nil, on_);
  madeRecord := not failed;
end;

{ The record variable dest (nil: not one) gets value. }
procedure setRecord(dest: PDecl; at: TLoc; value: PNode);
var
  source: PDecl;
  a, b: PRecordVars;
  k: longint;
  made: TPtrList;
  ok: boolean;
begin
  source := recordName(value);
  if (dest <> nil) and (source = nil) then
    if madeRecord(value, dest^.varType, made) then
    begin
      b := fields(dest, at);
      if failed then
        exit;
      mayModify(dest, nil, at);
      for k := 0 to b^.indices.count - 1 do
        assign(fieldIndex(b, k), PStr(listGet(made, k))^.text);
      exit;
    end;
  if failed then
    exit;
  ok := (source <> nil) and (dest <> nil);
  if ok then
    ok := (source^.varType = dest^.varType) and isRecordOf(dest^.varType);
  if ok then
    ok := plain(dest^.varType);
  if not ok then
  begin
    if dest <> nil then
      unsupported('assigning to this record: from ' + exprText(value), at)
    else
      unsupported('assigning to this record: not a variable', at);
    exit;
  end;
  a := fields(source, value^.b);
  b := fields(dest, at);
  if failed then
    exit;
  mayModify(dest, nil, at);
  for k := 0 to a^.indices.count - 1 do
    handOver(fieldIndex(a, k), value^.b);
  for k := 0 to b^.indices.count - 1 do
    assign(fieldIndex(b, k), current(fieldIndex(a, k)));
end;

{ b := a, both whole records. }
procedure assignRecord(s: PNode);
begin
  setRecord(recordName(s^.target), s^.target^.b, s^.value);
end;

{ b := a, both whole arrays or strings. }
procedure assignArray(s: PNode);
var
  source, dest: TArrayTerm;
  k, mark: longint;
  before: TArrayTerm; { (what nil has besides its length) }
  isDyn, ok: boolean;
begin
  isDyn := false;
  if s^.target^.typ <> nil then
    isDyn := s^.target^.typ^.kind = tyDynArray;
  if ofObject(s^.target) then { (the value first, then the object) }
  begin
    emptyTerm(before);
    ok := arrayOf(s^.target^.typ, before.info);
    if before.info.isString then
      ok := stringValue(s^.value, before.info.capacity, source)
    else if before.info.isDyn then
      ok := dynValue(s^.value, before, source)
    else
      ok := arrayValue(s^.value, source);
    if not ok then
      exit;
    mark := reading.count;
    holdArray(source);
    if not place(s^.target, dest) then
      exit;
    releaseReads(mark);
  end
  else if isText(s^.target) then { (a variable: nothing to evaluate) }
  begin
    if not arrayTerm(s^.target, dest) then
      exit;
    if not stringValue(s^.value, dest.info.capacity, source) then
      exit;
  end
  else if isDyn then
  begin
    if not arrayTerm(s^.target, before) then
      exit;
    if not dynValue(s^.value, before, source) then
      exit;
    if not arrayTerm(s^.target, dest) then
      exit;
  end
  else { (the value first) }
  begin
    if not arrayValue(s^.value, source) then
      exit;
    mark := reading.count;
    holdArray(source);
    if not place(s^.target, dest) then { (a row of one, too) }
      exit;
    releaseReads(mark);
  end;
  if (dest.index < 0) or (source.info.isDyn <> dest.info.isDyn) or
     not sameInner(source.info, dest.info) or
     (source.info.isString <> dest.info.isString) or
     (source.info.isStatic <> dest.info.isStatic) or
     (arraySort(source.info) <> arraySort(dest.info)) or
     (dest.info.isStatic and ((source.info.lo <> dest.info.lo) or
                              (source.info.hi <> dest.info.hi))) then
  begin
    unsupported('assigning to this array: ' + typeText(s^.target^.typ),
                s^.target^.b);
    exit;
  end;
  mayModifyVar(dest.index, s^.target^.b);
  handOverArray(source, s^.value^.b);
  assign(dest.index, put(current(dest.index), dest, 0, source.term));
  k := varAt(dest.index)^.lengthVar;
  if k >= 0 then
    assign(k, source.len);
  if dest.info.isDyn then { (both are the same array now) }
  begin
    share(source);
    setSole(dest.index, (source.index < 0) and (source.len = '0'));
  end; { (nil is no array) }
end;

function unary(e: PNode): string;
var
  v: string;
  t: TValues;
  saved, savedBound, savedLength, savedField: TPtrList;
  was: boolean;
begin
  unary := '0';
  if e^.uopDecl <> nil then
  begin
    unsupported('a user-defined operator', e^.b);
    exit;
  end;
  if e^.uop = uoOld then { at the start }
  begin
    copyState(state, saved);
    copyState(oldState, state);
    copyState(bound, savedBound);
    copyState(oldBound, bound);
    copyState(boundLength, savedLength);
    copyState(oldBoundLength, boundLength);
    copyState(boundField, savedField);
    copyState(oldBoundField, boundField);
    was := inOld;
    inOld := true;
    v := expr(e^.operand);
    inOld := was;
    copyState(savedBound, bound);
    copyState(savedLength, boundLength);
    copyState(savedField, boundField);
    copyState(saved, state);
    exit(v);
  end;
  v := expr(e^.operand);
  if failed then
    exit;
  t := valuesOf(e^.typ);
  case e^.uop of
    uoPlus: unary := v;
    uoMinus:
      if isFloat(t.sort) then
        unary := app1('fp.neg', toFloat(v, valuesOf(e^.operand^.typ), t.sort))
      else if (t.sort <> sortInt) or (t.bits = 0) then
        unsupported('this negation', e^.b)
      else
        unary := result_(app1('-', v), t, 'overflow in ''-''', e^.b);
  else
    if t.sort = sortBool then
      unary := app1('not', v)
    else if (t.sort = sortInt) and (t.bits <> 0) then
    begin
      { -x - 1, in t's width }
      if t.isSigned then
        unary := app('-', app1('-', v), '1')
      else
        unary := wrap(app('-', app1('-', v), '1'), t);
    end
    else
      unsupported('a bitwise ''not''', e^.b);
  end;
end;

function isEmptyText(e: PNode): boolean;
begin
  isEmptyText := false;
  if (e^.kind = nkStringLit) and (e^.strWide = 0) then
    isEmptyText := e^.strValue^.len = 0;
end;

{ An operator on Doubles (an integer operand is converted: rounded to nearest).
  Equality is IEEE's (a NaN is not equal to itself, and -0 is equal to 0), and a
  result may be an infinity or a NaN; only / by zero stops. }
function realBinary(e: PNode; const l: string; const lv: TValues;
                    const r: string; const rv: TValues): string;
var
  a, b: string;
  op: TBinaryOp;
  at: TLoc;
  sort: longint;
begin
  realBinary := '0';
  op := e^.bop;
  at := e^.opLoc;
  { (the format it works in: that of the wider operand, except that a constant
    takes the other one's) }
  sort := 0;
  if e^.operandType <> nil then
    sort := valuesOf(e^.operandType).sort;
  if not isFloat(sort) or
     not ((isFloat(lv.sort) or (lv.sort = sortInt)) and
          (isFloat(rv.sort) or (rv.sort = sortInt))) then
  begin
    unsupported('''' + opSpelling(op) + ''' on these types: a real number',
                at);
    exit;
  end;
  a := toFloat(l, lv, sort);
  b := toFloat(r, rv, sort);
  case op of
    boEq: exit(app('fp.eq', a, b));
    boNe: exit(app1('not', app('fp.eq', a, b)));
    boLt: exit(app('fp.lt', a, b));
    boLe: exit(app('fp.leq', a, b));
    boGt: exit(app('fp.gt', a, b));
    boGe: exit(app('fp.geq', a, b));
  else
  end;
  if valuesOf(e^.typ).sort <> sort then
  begin
    unsupported('''' + opSpelling(op) + ''' on these types: a real number',
                at);
    exit;
  end;
  case op of
    boAdd: exit('(fp.add RNE ' + a + ' ' + b + ')');
    boSub: exit('(fp.sub RNE ' + a + ' ' + b + ')');
    boMul: exit('(fp.mul RNE ' + a + ' ' + b + ')');
    boRealDiv:
      begin
        check(app1('not', app1('fp.isZero', b)), 'division by zero', at);
        exit('(fp.div RNE ' + a + ' ' + b + ')');
      end;
  else
  end;
  unsupported('''' + opSpelling(op) + '''', at);
end;

function binary(e: PNode): string;
var
  op: TBinaryOp;
  lv, rv, t: TValues;
  l, r, saved, right_: string;
  isBool: boolean;
  at: TLoc;
  other: PNode;
  info: TArrayInfo;
  whole: TArrayTerm;
  had: longint;
  count: int64;
  wrong: PType;
begin
  binary := '0';
  if e^.binConstRef <> nil then
    exit(expr(e^.binConstRef));
  if e^.opDecl <> nil then
  begin
    unsupported('a user-defined operator', e^.b);
    exit;
  end;
  op := e^.bop;
  if nilTest(e, l) then
    exit(l);
  if op = boIn then
    exit(inSet(e));
  { s = '' and s <> '': of the length }
  if op in [boEq, boNe] then
  begin
    other := nil;
    if isEmptyText(e^.rhs) then
      other := e^.lhs
    else if isEmptyText(e^.lhs) then
      other := e^.rhs;
    if other <> nil then
      if arrayOf(other^.typ, info) then
        if info.isString then
        begin
          if not stringValue(other, anyLength, whole) then
            exit;
          l := app('=', whole.len, '0');
          if op = boEq then
            exit(l);
          exit(app1('not', l));
        end;
  end;
  if op in [boEq, boNe, boLt, boLe, boGt, boGe] then
    if isText(e^.lhs) or isText(e^.rhs) then
      exit(compareText(e));
  lv := valuesOf(e^.lhs^.typ);
  rv := valuesOf(e^.rhs^.typ);
  if (lv.sort = 0) or (rv.sort = 0) then
  begin
    if lv.sort = 0 then
      wrong := e^.lhs^.typ
    else
      wrong := e^.rhs^.typ;
    unsupported('''' + opSpelling(op) + ''' on these types: ' + typeText(wrong),
                e^.opLoc);
    exit;
  end;
  if (lv.sort = sortPtr) or (rv.sort = sortPtr) then
    if (lv.sort <> rv.sort) or not (op in [boEq, boNe]) then
    begin
      unsupported('''' + opSpelling(op) + ''' of a pointer', e^.opLoc);
      exit;
    end;
  l := expr(e^.lhs);
  if (op in [boAnd, boOr]) and (lv.sort = sortBool) then
  begin
    { the right operand: evaluated only where the left one does not decide }
    saved := path;
    if op = boAnd then
      path := both(path, l)
    else
      path := both(path, app1('not', l));
    had := raises;
    right_ := expr(e^.rhs);
    if raises = had then
      path := saved
    else if op = boAnd then { (an exception may have left it: see mayRaise) }
      path := namedPath(app('or', both(saved, app1('not', l)), path))
    else
      path := namedPath(app('or', both(saved, l), path));
    if op = boAnd then
      exit(app('and', l, right_));
    exit(app('or', l, right_));
  end;
  r := expr(e^.rhs);
  if failed then
    exit;
  if isFloat(lv.sort) or isFloat(rv.sort) or (op = boRealDiv) then
    exit(realBinary(e, l, lv, r, rv));
  if (op in [boAnd, boOr, boXor, boShl, boShr]) or
     unsignedWithSigned(lv, l, rv, r) then { (a mask such as Size - 1) }
  begin
    l := folded(l);
    r := folded(r);
  end;
  if not (op in [boShl, boShr]) and unsignedWithSigned(lv, l, rv, r) then
  begin
    unsupported('''' + opSpelling(op) + ''' of a QWord and a signed number',
                e^.opLoc);
    exit;
  end;
  isBool := lv.sort = sortBool;
  case op of
    boEq: exit(app('=', l, r));
    boNe: exit(app1('not', app('=', l, r)));
    boLt:
      if isBool then
        exit(app('and', app1('not', l), r))
      else
        exit(app('<', l, r));
    boLe: { (of Booleans: implies) }
      if isBool then
        exit(app('=>', l, r))
      else
        exit(app('<=', l, r));
    boGt:
      if isBool then
        exit(app('and', l, app1('not', r)))
      else
        exit(app('>', l, r));
    boGe:
      if isBool then
        exit(app('=>', r, l))
      else
        exit(app('>=', l, r));
    boXor:
      if isBool then
        exit(app('xor', l, r));
  else
  end;
  t := valuesOf(e^.typ);
  at := e^.opLoc;
  if (t.sort = sortInt) and (t.bits <> 0) then
    case op of
      boAdd: exit(result_(app('+', l, r), t, 'overflow in ''+''', at));
      boSub: exit(result_(app('-', l, r), t, 'overflow in ''-''', at));
      boMul: exit(result_(app('*', l, r), t, 'overflow in ''*''', at));
      boIntDiv:
        begin
          check(app1('not', app('=', r, '0')), 'division by zero', at);
          if t.isSigned then
            check(app1('not', app('and', app('=', l, loText(t)),
                                  app('=', r, num(-1)))),
                  'overflow in ''div''', at);
          exit(app('pas_div', l, r));
        end;
      boMod:
        begin
          if isoModulo then
          begin
            check(app('>', r, '0'), '''mod'' by zero or a negative number', at);
            exit(app('mod', l, r));
          end;
          check(app1('not', app('=', r, '0')), 'division by zero', at);
          exit(app('pas_mod', l, r));
        end;
      boAnd, boOr, boXor:
        begin
          right_ := bitwise(op, l, r, t);
          if pos('(bv2nat ', right_) = 0 then
            exit(right_);
          exit(opaque(right_, t, op, l, r));
        end;
      boShl, boShr:
        begin
          right_ := shift(op = boShl, l, r, t);
          if constantTerm(r, count) then
            exit(right_);
          exit(opaque(right_, t, op, l, r));
        end;
    else
    end;
  unsupported('''' + opSpelling(op) + '''', at);
end;

function boundTerm(const list: TPtrList; d: PDecl;
                   var term: string): boolean;
var
  i: longint;
begin
  boundTerm := false;
  for i := list.count - 1 downto 0 do
    if PBinding(listGet(list, i))^.decl = d then
    begin
      term := PBinding(listGet(list, i))^.term;
      exit(true);
    end;
end;

procedure bind(var list: TPtrList; d: PDecl; const term: string);
var
  b: PBinding;
begin
  new(b);
  b^.decl := d;
  b^.field := nil;
  b^.term := term;
  listAdd(list, b);
end;

procedure bindField(var list: TPtrList; d, f: PDecl; const term: string);
var
  b: PBinding;
begin
  new(b);
  b^.decl := d;
  b^.field := f;
  b^.term := term;
  listAdd(list, b);
end;

{ A clause of a callee's contract, with its parameters as values says. }
function calleeClause(c: PContract; const values, lengths,
                      fieldTerms: TPtrList): string;
begin
  quiet := true;
  inClause := true;
  copyState(values, bound);
  copyState(lengths, boundLength);
  copyState(fieldTerms, boundField);
  calleeClause := expr(c^.cond);
  listInit(bound);
  listInit(boundLength);
  listInit(boundField);
  quiet := false;
  inClause := false;
end;

{ A call being encoded: what is passed by reference. }
type
  PVarArg = ^TVarArg;
  TVarArg = record
    param, field: PDecl;
    index: longint;
  end;

procedure freshState;
begin
  path := 'true';
  listInit(vars);
  listInit(state);
  listInit(counters);
  bufInit(script);
  listInit(guesses);
  unknownWhy := '';
  obligations := 0;
  usesSelf := false;
  usesNonLocals := false;
  hasVarParams := false;
  hasRefArrays := false;
  listInit(boundLength);
  listInit(oldBoundLength);
  listInit(quantified);
  listInit(reading);
  listInit(names);
  listInit(records);
  recordResult := nil;
  listInit(objList);
  selfRef := '';
  usesPtr := false;
  usesObjects := false;
  listInit(fieldReads);
  listInit(rangedReads);
  listInit(cells);
  listInit(shownReads);
  readLen := 0;
  listInit(creates);
  listInit(ownable);
  listInit(reassigned);
  listInit(boundField);
  listInit(oldBoundField);
  listInit(bound);
  listInit(oldBound);
  listInit(oldState);
  listInit(trusted);
  listInit(relied);
  listInit(expanding);
  listInit(notInto);
  into := false;
  listInit(paramsRead);
  notElidable := '';
  listInit(callees);
  listInit(constants);
  listInit(selfFields);
  listInit(selfChanges);
  listInit(checkKeys);
  quiet := false;
  inClause := false;
  inEnsuresClause := false;
  inOld := false;
  changesAll := false;
  listInit(writes);
  hasLoops := false;
  listInit(recording);
  listInit(kept);
  listInit(loops);
  listInit(tries);
  raises := 0;
  noEnd := '';
  measure := '';
  listInit(measured);
  listInit(elementWrites);
  counting[1] := false;
  counting[2] := false;
  counting[3] := false;
  counting[4] := false;
  listInit(seenStatements);
end;

{ What f names and changes (f has its body here). For a routine that calls
  itself, while that is being found, nothing is known. }
function reachOf(f: PDecl): PReach;
var
  i: longint;
  r: PReach;
  saved: PSavedState;
begin
  for i := 0 to reaches.count - 1 do
    if PReach(listGet(reaches, i))^.decl = f then
      exit(PReach(listGet(reaches, i)));
  new(r);
  r^.decl := f;
  r^.done := false;
  r^.partly := false;
  r^.round_ := false;
  r^.others := false;
  r^.partlyModified := false;
  r^.all_ := false;
  listInit(r^.calls);
  listInit(r^.named);
  listInit(r^.modified);
  listAdd(reaches, r);
  new(saved);
  saveState(saved^);
  noEnsures := false; { (its ensures name variables too) }
  strictOn := false;
  isBlock := false;
  collecting := true;
  listInit(reasons);
  cur := f;
  listInit(preload);
  listInit(keptBefore);
  haveKnown := false;
  mine := r^;
  scouting := true;
  freshState;
  encodeRoutine;
  bufFree(script);
  mine.done := true;
  if failed or (reasons.count > 0) then
  begin
    mine.partly := true;
    mine.partlyModified := true;
  end;
  r^ := mine;
  restoreState(saved^);
  dispose(saved);
  reachOf := r;
end;

{ Notes, once, what is taken for granted. }
procedure trust(const what: string);
var
  i: longint;
begin
  for i := 0 to trusted.count - 1 do
    if PStr(listGet(trusted, i))^.text = what then
      exit;
  listAdd(trusted, newStr(what));
end;

{ Notes what is taken for granted of the routine name, which is not understood,
  and d or its field. }
procedure taken(const name, does: string; d, field: PDecl);
begin
  if field <> nil then
    d := field;
  trust(name + ', not all of which is understood, does not ' + does + ' ''' +
        nameStr(d^.ident.spelling) + ''' by its own name');
end;

{ Can f get the variable d, or its field (of Self), by reference: does nothing
  in it speak of that by its own name? What was proved of f took the parameter
  for a variable of its own (O6), so it does not hold of one that is not. }
function apart(f: PDecl; const name: string; d, field: PDecl;
               on_: longint): boolean;
var
  r: PReach;
  own: boolean;
begin
  if scouting then { (what f names is asked for by the parameters, in passOn) }
    exit(true);
  apart := false;
  own := (field <> nil) or (d^.owner <> nil) or inDecls(hidden, d);
  if hereAs(f) = nil then { (a routine of another unit) }
  begin
    if (field = nil) or (on_ <> onNone) then
      exit((field = nil) and own);
    trust(name + ' does not use the field ''' + nameStr(field^.ident.spelling) +
          ''' of an object that it can reach');
    exit(true);
  end;
  r := reachOf(f);
  if not r^.done or r^.round_ or (r^.others and not own) then
    exit;
  if field <> nil then
  begin
    if inDecls(r^.named, field) then
      exit;
  end
  else if inDecls(r^.named, d) then
    exit;
  if r^.partly then
    taken(name, 'use', d, field);
  apart := true;
end;

{ f gets a var parameter of this routine by reference (changing: as a var
  argument), or is nested in a routine that has some: see TReach. }
procedure passOn(f: PDecl; on_: longint; changing: boolean);
var
  i: longint;
  c: PContract;
  lists: boolean;
  r: PReach;
begin
  if not scouting or (f = cur) then
    exit;
  lists := false;
  if not changing then
    for i := 0 to f^.contracts.count - 1 do
    begin
      c := PContract(listGet(f^.contracts, i));
      if c^.isModifies then
      begin
        lists := true;
        if modified(c) <> nil then
          addDecl(mine.named, modified(c));
      end;
    end;
  if lists then
    exit;
  if hereAs(f) = nil then
  begin
    if on_ = onNone then
      mine.others := true
    else
      mine.partly := true;
    exit;
  end;
  r := reachOf(f);
  if not r^.done or (changing and r^.round_) or (not changing and r^.all_) then
    mine.round_ := true;
  if (changing and r^.partly) or (not changing and r^.partlyModified) then
    mine.partly := true;
  if r^.others then
    mine.others := true;
  if changing then
    for i := 0 to r^.named.count - 1 do
      addDecl(mine.named, PDecl(listGet(r^.named, i)))
  else
    for i := 0 to r^.modified.count - 1 do
      addDecl(mine.named, PDecl(listGet(r^.modified, i)));
end;

{ This routine calls f, which has no modifies clause. }
procedure mayReach(f: PDecl);
var
  i: longint;
  r: PReach;
begin
  if not scouting or (f = cur) then
    exit;
  if hereAs(f) = nil then
  begin
    mine.all_ := true;
    exit;
  end;
  r := reachOf(f);
  if not r^.done or r^.all_ then
    mine.all_ := true;
  if r^.partlyModified then
    mine.partlyModified := true;
  for i := 0 to r^.modified.count - 1 do
    addDecl(mine.modified, PDecl(listGet(r^.modified, i)));
end;

{ Does f call this routine, or one that does? }
function comesBack(f: PDecl): boolean;
var
  i, k: longint;
  met: TPtrList;
  r: PReach;
begin
  comesBack := false;
  if scouting then { (only what is named and changed is asked for) }
    exit;
  listInit(met);
  listAdd(met, f);
  i := 0;
  while i < met.count do
  begin
    if PDecl(listGet(met, i)) = cur then
      exit(true);
    if hereAs(PDecl(listGet(met, i))) <> nil then
    begin
      r := reachOf(PDecl(listGet(met, i)));
      for k := 0 to r^.calls.count - 1 do
        addDecl(met, PDecl(listGet(r^.calls, k)));
    end;
    i := i + 1;
  end;
end;

{ Does f leave the variable d, or its field, as it is while it runs? }
function leaves(f: PDecl; const name: string; d, field: PDecl): boolean;
var
  r: PReach;
begin
  if scouting then
    exit(true);
  leaves := false;
  if hereAs(f) = nil then
    exit;
  r := reachOf(f);
  if not r^.done or r^.all_ then
    exit;
  if field <> nil then
  begin
    if inDecls(r^.modified, field) then
      exit;
  end
  else if inDecls(r^.modified, d) then
    exit;
  if r^.partlyModified then
    taken(name, 'change', d, field);
  leaves := true;
end;

{ A const argument is not copied: what the routine f changes under another
  name must not be it. (field: of Self, which is what a modifies clause names)
  looks: f changes nothing if it can be looked into; else late is what is wrong. }
function byReference(f, d, field: PDecl; on_: longint; const name: string; at: TLoc;
                     looks: boolean; var late: string;
                     var lateAt: TLoc): boolean;
var
  named: PDecl;
  n: longint;
  c: PContract;
  outside, lists, listed, ofObject: boolean;
  what: string;
begin
  byReference := true;
  ofObject := objectVarField(d) <> nil;
  if d^.varKind = vkVarParam then
    passOn(f, on_, false);
  named := d;
  if isSelf(d) or ofObject then
    named := field;
  outside := (d^.owner <> cur) or ((d^.init <> nil) and not d^.isInitVar) or
             isSelf(d);
  lists := false;
  listed := false;
  for n := 0 to f^.contracts.count - 1 do
  begin
    c := PContract(listGet(f^.contracts, n));
    if c^.isModifies then
    begin
      lists := true;
      if modified(c) = named then
        listed := true;
    end;
  end;
  if (outside and (listed or not lists)) or
     ((d^.owner = cur) and d^.captured and (f^.parent <> nil)) then
  begin
    if isSelf(d) or ofObject then
    begin
      if leaves(f, name, d, field) then
        exit;
    end
    else if leaves(f, name, d, nil) then
      exit;
    what := 'passing ''' + nameStr(d^.ident.spelling);
    if ofObject then
      what := what + '.' + nameStr(field^.ident.spelling);
    what := what + ''' by reference to ''' + name +
            ''', which may also change it';
    if looks then
    begin
      if late = '' then
      begin
        late := what;
        lateAt := at;
      end;
      exit;
    end;
    unsupported(what, at);
    byReference := false;
  end;
end;

{ Can the variables a and b be the same place? }
function samePlace(a, b: longint): boolean;

  function inB(v: longint): boolean;
  begin
    inB := (v >= 0) and
           ((v = b) or (v = varAt(b)^.heap) or (v = varAt(b)^.own));
  end;

begin
  samePlace := inB(a) or inB(varAt(a)^.heap) or inB(varAt(a)^.own);
end;

{ Records that variable i is passed to the var parameter p (its field). }
function byName(f, p, field_: PDecl; const name: string; i, on_: longint;
                var byVar: TPtrList;
                at: TLoc): boolean;
var
  d: PDecl;
  n: longint;
  a: PVarArg;
  who: string;
begin
  byName := false;
  d := varAt(i)^.decl;
  if d^.varKind = vkVarParam then
    passOn(f, on_, true);
  if isSelf(d) or varAt(i)^.isCell then
  begin
    if not apart(f, name, d, varAt(i)^.field, on_) then
    begin
      who := ''' of Self';
      if varAt(i)^.isCell then
        who := ''' of an object';
      unsupported('passing the field ''' +
                  nameStr(varAt(i)^.field^.ident.spelling) + who +
                  ' as a var parameter', at);
      exit;
    end;
  end
  else if (d^.owner <> cur) or ((d^.init <> nil) and not d^.isInitVar) then
  if not apart(f, name, d, nil, on_) then
  begin
    unsupported('passing the global ''' + nameStr(d^.ident.spelling) +
                ''' as a var parameter', at);
    exit;
  end;
  { (a nested routine reaches it by its own name too) }
  if d^.captured and (f^.parent <> nil) then
  if not apart(f, name, d, nil, on_) then
  begin
    unsupported('passing ''' + nameStr(d^.ident.spelling) +
                ''', which the routine also sees, as a var parameter', at);
    exit;
  end;
  for n := 0 to byVar.count - 1 do
    if samePlace(PVarArg(listGet(byVar, n))^.index, i) then
    begin
      unsupported('the same variable for two var parameters', at);
      exit;
    end;
  new(a);
  a^.param := p;
  a^.field := field_;
  a^.index := i;
  listAdd(byVar, a);
  byName := true;
end;

{ What the var arguments hold now, for the callee's contract to speak of. }
procedure pass(const byVar, byDyn: TPtrList; var values, lengths,
               fieldTerms: TPtrList);
var
  n, k: longint;
  a: PVarArg;
begin
  for n := 0 to byVar.count - 1 do
  begin
    a := PVarArg(listGet(byVar, n));
    if a^.field <> nil then
    begin
      bindField(fieldTerms, a^.param, a^.field, current(a^.index));
      continue;
    end;
    bind(values, a^.param, current(a^.index));
    k := varAt(a^.index)^.lengthVar;
    if k >= 0 then
      bind(lengths, a^.param, current(k));
  end;
  for n := 0 to byDyn.count - 1 do { (the elements that the call left there) }
  begin
    a := PVarArg(listGet(byDyn, n));
    bind(values, a^.param, current(a^.index));
  end;
end;

{ Can the array arg be given to parameter p (of type pa)? An open array takes
  another array as 0..length-1; a static one the same type; a var string one of
  its capacity. (A dynamic array that another variable may be can only be
  read through an open one.) }
function fits(const pa: TArrayInfo; const arg: TArrayTerm; p: PDecl): boolean;
begin
  fits := false;
  if (arg.pathCount > 0) and (p^.varKind = vkVarParam) then
    exit; { (a row, by reference) }
  if (arraySort(pa) <> arraySort(arg.info)) or
     (pa.isString <> arg.info.isString) or not sameInner(pa, arg.info) then
    exit;
  if pa.isString then
    fits := (p^.varKind <> vkVarParam) or (pa.capacity = arg.info.capacity)
  else if pa.isDyn then
    fits := arg.info.isDyn and ((arg.index >= 0) or (p^.varKind <> vkVarParam))
  else if pa.isStatic then
    fits := arg.info.isStatic and (arg.info.lo = pa.lo) and
            (arg.info.hi = pa.hi)
  else
    fits := (not arg.info.isStatic or (arg.info.lo = 0)) and
            (not arg.info.isDyn or (p^.varKind = vkConstParam) or
             ((p^.varKind = vkVarParam) and not arg.isShared));
end;

{ The expression that f is: its body is one assignment to the result, with no
  locals, and f changes nothing. Nil if it is not such a function. }
function expressionOf(f: PDecl): PNode;
var
  value, st: PNode;
  i: longint;
begin
  expressionOf := nil;
  if not f^.isFunction or (f^.asyncType <> nil) or (f^.iterType <> nil) or
     f^.isVarArgs or f^.isExternal or (f^.body = nil) then
    exit;
  if f^.body^.decls.count > 0 then
    exit;
  value := nil;
  for i := 0 to f^.body^.body^.stmts.count - 1 do
  begin
    st := PNode(listGet(f^.body^.body^.stmts, i));
    if st^.kind = nkEmpty then
      continue;
    if (value <> nil) or (st^.kind <> nkAssign) then
      exit;
    if (st^.target^.kind <> nkNameRef) or
       (st^.target^.refDecl <> f^.resultVar) then
      exit;
    value := st^.value;
  end;
  expressionOf := value;
end;

{ Is a call of f in a statement encoded as the expression that f is? Only of a
  routine that is encoded here too (another unit can change without this one),
  and that has no contract: that says what a caller may know. }
function looksInto(f: PDecl): boolean;
var
  i: longint;
  p: PDecl;
  a: TArrayInfo;
begin
  looksInto := false;
  if (f = cur) or (hereAs(f) = nil) or (f^.contracts.count > 0) or
     (countIn(notInto, f) > 0) or (expressionOf(f) = nil) then
    exit;
  for i := 0 to f^.params.count - 1 do
  begin
    p := PDecl(listGet(f^.params, i));
    if (p^.varKind = vkVarParam) or p^.isConstRef or p^.isOwned then
      exit;
  end;
  if valuesOf(f^.resultType).sort <> 0 then
    looksInto := true
  else if arrayOf(f^.resultType, a) then
    looksInto := a.isString;
end;

{ The result of f, which looksInto, with the parameters bound: a constant that
  is the expression where that is of the result's type (else f does not
  return), or in text a string. False if it is not encoded: then the call is
  one of a routine of which nothing is known. }
function lookInto(f: PDecl; const name: string; loc: TLoc; text: PArrayTerm;
                  var result_name: string): boolean;
var
  wasReading, wasNames, wasQuantified, made: TPtrList;
  value: PNode;
  target_: TValues;
  whole: TArrayInfo;
  str: TArrayTerm;
  v, is_, trust: string;
  start: int64;
  i: longint;
  known: boolean;
begin
  lookInto := false;
  copyState(reading, wasReading);
  copyState(names, wasNames);
  copyState(quantified, wasQuantified);
  value := expressionOf(f);
  target_ := valuesOf(f^.resultType);
  emptyTerm(str);
  v := '';
  quiet := true;
  inClause := true;
  into := true;
  listAdd(expanding, f);
  if target_.sort <> 0 then
  begin
    v := expr(value);
    if not failed then
      v := convert(v, valuesOf(value^.typ), target_, value^.b);
  end
  else if arrayOf(f^.resultType, whole) then
    if stringValue(value, whole.capacity, str) then
      v := '';
  listInit(expanding);
  quiet := false;
  inClause := false;
  into := false;
  listInit(bound);
  listInit(boundLength);
  listInit(boundField);
  reading := wasReading;
  names := wasNames;
  quantified := wasQuantified;
  if failed then
  begin
    unknownWhy := '';
    listAdd(notInto, f);
    exit;
  end;
  lookInto := true;
  trust := name + ' returns (looked into)';
  known := false;
  for i := 0 to trusted.count - 1 do
    if PStr(listGet(trusted, i))^.text = trust then
      known := true;
  if not known then
    listAdd(trusted, newStr(trust));
  if target_.sort = 0 then
  begin
    result_name := '0';
    if text <> nil then
    begin
      text^ := str;
      text^.decl := nil; { (a value, also when it is that of a variable) }
      text^.index := -1;
      text^.heap := -1;
      text^.own := -1;
    end;
    exit;
  end;
  result_name := declare(nameStr(f^.ident.name), target_.sort);
  if target_.sort = sortInt then
    assume(within(result_name, target_));
  start := script.len;
  is_ := app('=', result_name, v);
  if target_.sort = sortInt then
    is_ := app('=>', within(v, target_), is_);
  assume(is_);
  { (':': exact, so not what is to be said more of) }
  listInit(made);
  listAdd(made, newStr(name));
  listAdd(made, newStr(':'));
  listAdd(made, newStr(result_name));
  chosen('call ' + name, loc, state, made, start, -1);
end;

{ A call in a contract: of a function whose body is one expression, which
  stands there as if it were written out. }
function expand(f: PDecl; const name: string; const args: TPtrList;
                loc: TLoc; text: PArrayTerm; on_: longint): string;
var
  value, a: PNode;
  target_, pv: TValues;
  i, j, n: longint;
  p, d, fd: PDecl;
  terms, lengths, fieldTerms: TPtrList;
  rec: PRecordVars;
  pa, whole: TArrayInfo;
  arg: TArrayTerm;
  v, term: string;
  ok, isWhole: boolean;

  procedure no;
  begin
    unsupported('a call of ''' + name +
                ''' in a contract (not a function that is one expression)', loc);
  end;

  procedure swap(var x, y: TPtrList);
  var
    z: TPtrList;
  begin
    z := x;
    x := y;
    y := z;
  end;

begin
  expand := '0';
  value := expressionOf(f);
  ok := (value <> nil) and
        ((on_ <> onNone) or
         ((f^.ownerClass = nil) and not identValid(f^.methodClassName))) and
        (not into or ((f^.contracts.count = 0) and (hereAs(f) <> nil))) and
        (args.count = f^.params.count) and (countIn(expanding, f) = 0);
  for i := 0 to f^.contracts.count - 1 do { (a requires: it could fail) }
    if not PContract(listGet(f^.contracts, i))^.isEnsures and
       not PContract(listGet(f^.contracts, i))^.isModifies then
      ok := false;
  target_ := valuesOf(f^.resultType);
  isWhole := false;
  if (target_.sort = 0) and (text <> nil) then
    if arrayOf(f^.resultType, whole) then
      isWhole := whole.isString;
  if not ok or ((target_.sort = 0) and not isWhole) then
  begin
    no;
    exit;
  end;

  listInit(terms);
  listInit(lengths);
  listInit(fieldTerms);
  for n := 0 to args.count - 1 do
  begin
    p := PDecl(listGet(f^.params, n));
    a := PNode(listGet(args, n));
    if (p^.varKind = vkVarParam) or p^.isConstRef then
    begin
      no;
      exit;
    end;
    ok := false;
    if isRecordOf(p^.varType) then
      ok := plain(p^.varType);
    if ok then
    begin
      d := recordName(a);
      ok := d <> nil;
      if ok then
        ok := d^.varType = p^.varType;
      if not ok then
      begin
        unsupported('this record argument', a^.b);
        exit;
      end;
      for j := 0 to typeFieldCount(p^.varType) - 1 do
      begin
        fd := typeFieldAt(p^.varType, j);
        if boundFieldTerm(d, fd, term) then
        begin
          bindField(fieldTerms, p, fd, term);
          continue;
        end;
        rec := fields(d, a^.b);
        if failed then
          exit;
        i := fieldIndex(rec, j);
        handOver(i, a^.b);
        if inEnsuresClause and not inOld and (d^.owner = cur) and
           (d^.varKind = vkValueParam) then
          readParam(i);
        bindField(fieldTerms, p, fd, current(i));
      end;
      continue;
    end;
    pv := valuesOf(p^.varType);
    ok := false;
    if pv.sort = 0 then
      ok := arrayOf(p^.varType, pa);
    if ok then
    begin
      if pa.isString then
      begin
        if not stringValue(a, pa.capacity, arg) then
          exit;
      end
      else if not arrayTerm(a, arg) then
        exit;
      if pa.isDyn then
        ok := arg.info.isDyn and (arraySort(pa) = arraySort(arg.info)) and
              sameInner(pa, arg.info)
      else
        ok := fits(pa, arg, p);
      if not ok then
      begin
        unsupported('passing this array', a^.b);
        exit;
      end;
      handOverArray(arg, a^.b);
      bind(terms, p, arg.term);
      if not pa.isStatic then
        if arg.info.isStatic then
          bind(lengths, p, num(arg.info.hi + 1))
        else
          bind(lengths, p, arg.len);
      continue;
    end;
    if (pv.sort = 0) or p^.isOwned then
    begin
      v := 'an argument of this type: ' + typeText(p^.varType);
      if p^.isOwned then
        v := v + ' (owned)';
      unsupported(v, a^.b);
      exit;
    end;
    v := expr(a);
    if failed then
      exit;
    bind(terms, p, convert(v, valuesOf(a^.typ), pv, a^.b));
  end;
  calls(f);
  swap(bound, terms);
  swap(boundLength, lengths);
  swap(boundField, fieldTerms);
  listAdd(expanding, f);
  v := '';
  if isWhole then
    ok := stringValue(value, whole.capacity, text^)
  else
    v := expr(value);
  if not failed and not isWhole then
    v := convert(v, valuesOf(value^.typ), target_, value^.b);
  expanding.count := expanding.count - 1;
  swap(bound, terms);
  swap(boundLength, lengths);
  swap(boundField, fieldTerms);
  expand := v;
end;

{ A call, replaced by the callee's contract: its requires must hold, what it
  may change gets some value, and its ensures hold. Its result, if it is a
  function. }
{ The variable i is one that a call of name may change. }
procedure changeBy(i: longint; const name: string; loc: TLoc);
var
  j: longint;
  who: string;
begin
  for j := 0 to reading.count - 1 do
    if (PStr(listGet(reading, j))^.text = intToStr(i)) or
       ((varAt(i)^.heap >= 0) and
        (PStr(listGet(reading, j))^.text = intToStr(varAt(i)^.heap))) or
       ((varAt(i)^.own >= 0) and
        (PStr(listGet(reading, j))^.text = intToStr(varAt(i)^.own))) then
    begin
      who := nameStr(varAt(i)^.decl^.ident.spelling);
      if varAt(i)^.isHeap or varAt(i)^.isCell then
        who := shown(varAt(i));
      unsupported('a call of ''' + name + ''', which may change ''' + who +
                  ''' while the expression uses it', loc);
      exit;
    end;
  forget(i);
end;

{ The call of name changes the field e of some object: which one is not known. }
function changesAny(e: PNode; const name: string; loc: TLoc): boolean;
var
  f, self_: PDecl;
  i, k, own: longint;
  has: boolean;
  all: array[0..3] of longint;
begin
  changesAny := false;
  f := objectField(e, true);
  if f = nil then
  begin
    unsupported(fieldText(e, true), loc);
    exit;
  end;
  i := heapVar(f, objectVar(f, e^.base^.typ));
  all[0] := i;
  all[1] := varAt(i)^.lengthVar;
  all[2] := -1;
  all[3] := -1;
  self_ := cur^.selfVar;
  if isSelf(self_) then
    for k := 0 to typeFieldCount(self_^.varType) - 1 do
      if typeFieldAt(self_^.varType, k) = f then
      begin
        own := fieldIndex(fields(self_, loc), k);
        if own >= 0 then
        begin
          all[2] := own;
          all[3] := varAt(own)^.lengthVar;
        end;
        break;
      end;
  if scouting then
  begin
    addDecl(mine.named, f);
    addDecl(mine.modified, f);
  end;
  has := false;
  for k := 0 to cur^.contracts.count - 1 do
    if PContract(listGet(cur^.contracts, k))^.isModifies then
      has := true;
  if has then
    checkThen('false', 'calls ''' + name + ''', which changes ''' +
              nameStr(f^.ident.spelling) + ''' of an object', loc, false);
  for k := 0 to 3 do
    if all[k] >= 0 then
      changeBy(all[k], name, loc);
  changesAny := not failed;
end;

{ Forgets what f may change by name; false if that is not understood. isNew: f
  makes an object, and the fields it names are that one's. ofObjects (of PStr):
  the fields of other objects that it names. }
function mayChange(f: PDecl; const name: string; on_: longint; isNew: boolean;
                   loc: TLoc; const ofObjects: TPtrList): boolean;
var
  i, k, n: longint;
  c: PContract;
  d: PDecl;
  indices: TPtrList;
  rec: PRecordVars;
  lists, hasModifies: boolean;
begin
  mayChange := false;
  lists := false;
  for n := 0 to ofObjects.count - 1 do
  begin
    k := toIndex(PStr(listGet(ofObjects, n))^.text);
    mayModifyVar(k, loc);
    changeBy(k, name, loc);
    if varAt(k)^.lengthVar >= 0 then
      changeBy(varAt(k)^.lengthVar, name, loc);
  end;
  for i := 0 to f^.contracts.count - 1 do
  begin
    c := PContract(listGet(f^.contracts, i));
    if not c^.isModifies then
      continue;
    lists := true;
    if c^.cond^.kind = nkField then
    begin
      if isNew then
        if not changesAny(c^.cond, name, loc) then
          exit;
      continue;
    end;
    d := c^.cond^.refDecl;
    if d = nil then { modifies nothing }
      continue;
    if d^.kind = dkField then
    begin
      if isNew then
        continue;
      if on_ = onNone then
        unsupported('a call of ''' + name + ''', which changes a field', loc)
      else
        k := selfField(d, loc);
      if failed then
        exit;
      mayModify(varAt(k)^.decl, d, loc);
      changeBy(k, name, loc);
      if varAt(k)^.lengthVar >= 0 then
        changeBy(varAt(k)^.lengthVar, name, loc);
      continue;
    end;
    listInit(indices);
    if isRecordOf(d^.varType) then
    begin
      rec := fields(d, loc);
      copyState(rec^.indices, indices);
    end
    else
      listAdd(indices, newStr(intToStr(variable(d, loc))));
    if failed then
      exit;
    mayModify(d, nil, loc);
    for n := 0 to indices.count - 1 do
    begin
      k := toIndex(PStr(listGet(indices, n))^.text);
      if k < 0 then
        continue;
      changeBy(k, name, loc);
      if varAt(k)^.lengthVar >= 0 then
        changeBy(varAt(k)^.lengthVar, name, loc);
    end;
  end;
  if not lists then { anything outside it }
  begin
    changesAll := true;
    mayReach(f);
    for k := 0 to vars.count - 1 do
    begin
      if varAt(k)^.isCell then
        continue;
      d := varAt(k)^.decl;
      if (d^.owner <> cur) or d^.captured or (d^.varKind = vkVarParam) or
         ((d^.init <> nil) and not d^.isInitVar) or isSelf(d) or
         (countIn(kept, d) > 0) then
        changeBy(k, name, loc);
    end;
    hasModifies := false;
    for i := 0 to cur^.contracts.count - 1 do
      if PContract(listGet(cur^.contracts, i))^.isModifies then
        hasModifies := true;
    if hasModifies then
      checkThen('false', 'calls ''' + name + ''', which has no modifies clause',
                loc, false);
  end;
  { A dynamic array may be shared: what was called may have written one, unless
    it is only that of a variable that nothing else can reach. (A routine with
    a modifies clause writes none that is shared, but may share one.) }
  for k := 0 to vars.count - 1 do
  begin
    if not varAt(k)^.isArray or not varAt(k)^.info.isDyn or
       varAt(k)^.isCell then
      continue;
    d := varAt(k)^.decl;
    if sole(k) and (d^.owner = cur) and not d^.captured and
       (d^.varKind <> vkVarParam) and
       ((d^.init = nil) or d^.isInitVar) and not isSelf(d) then
      continue;
    if not lists then
      changeBy(k, name, loc);
    setSole(k, false);
  end;
  mayChange := not failed;
end;

{ An exception leaves the try part here, if there is one around. }
procedure leavesTry(f: PFlow);
begin
  if tries.count > 0 then
    listAdd(PPtrList(listGet(tries, tries.count - 1))^, f);
end;

{ An exception may leave a call of name, which has done anything it may do and
  nothing that it ensures. (Outside a try the routine then ends: nothing more is
  asked of it. Another run-time error ends the program, or is a check.) }
procedure mayRaise(const name: string; loc: TLoc);
var
  raised, before: string;
  fid, line, col: longint;
begin
  if (tries.count = 0) or (path = 'false') then
    exit;
  raises := raises + 1;
  raised := declare('raised', sortBool);
  before := path;
  path := both(path, raised);
  leavesTry(flow);
  smPresumed(loc, fid, line, col);
  bufAdd(script, '; chosen ' + intToStr(line) + ' raise ' + name + ': raised=' +
                 raised + '; free:; when: ' + path + #10);
  path := namedPath(both(before, app1('not', raised)));
end;

function invoke(written: PDecl; const args: TPtrList; loc: TLoc;
                text: PArrayTerm; on_: longint): string;
var
  f, p, d, fd: PDecl;
  name, v, goal, result_name: string;
  i, k, n, fid, line, col: longint;
  pv: TValues;
  a: PNode;
  values, passed, before, lengths, passedLengths, fieldTerms, passedFields,
    byConst, byVar, byDyn, indices: TPtrList;
  pa, ai: TArrayInfo;
  arg, like: TArrayTerm;
  isArray, ok, isWhole, looks, back, copied: boolean;
  late: string;
  lateAt: TLoc;
  sharedArgs: TPtrList; { of PStr: the indices of the dynamic arrays given }
  ofObjects: TPtrList; { of PStr: the fields of objects that f changes }
  rec: PRecordVars;
  va: PVarArg;
  c, smaller: PContract;
  changes, promises, hasModifies, known, given: boolean;
  made: TPtrList;
  madeInto: PPtrList;
  fv: TValues;
  mark: longint;
  chosenHere: TPtrList; { what the call makes, for a report }
  start: int64;

  procedure change(i: longint);
  begin
    changeBy(i, name, loc);
  end;

begin
  invoke := '0';
  madeInto := recordResult; { (for this call, not for those of its arguments) }
  recordResult := nil;
  mark := reading.count;
  f := written;
  if written^.canonical <> nil then
    f := written^.canonical;
  name := nameStr(written^.ident.spelling);
  if on_ <> onNone then
    if not callable(f, on_ = onInherited, loc) then
      exit;
  if inClause then
    exit(expand(f, name, args, loc, text, on_));
  if ((on_ = onNone) and
      ((f^.ownerClass <> nil) or identValid(f^.methodClassName))) or
     (f^.asyncType <> nil) or (f^.iterType <> nil) or f^.isVarArgs or
     (args.count <> f^.params.count) or (args.count > 255) then
  begin
    unsupported('a call of ''' + name + '''' + callText(f), loc);
    exit;
  end;
  listInit(values);
  listInit(lengths);
  listInit(fieldTerms);
  listInit(byConst);
  listInit(byVar);
  listInit(byDyn);
  listInit(sharedArgs);
  { (one that changes nothing: what is wrong only if it cannot be looked into) }
  looks := looksInto(f);
  if f^.parent <> nil then
    passOn(f, on_, true);
  late := '';
  lateAt := loc;
  for k := 0 to args.count - 1 do
  begin
    p := PDecl(listGet(f^.params, k));
    pv := valuesOf(p^.varType);
    a := PNode(listGet(args, k));
    if p^.isConstRef then { (another name for a variable) }
    begin
      unsupported('a constref parameter', a^.b);
      exit;
    end;
    if p^.isOwned then { (the callee frees it) }
    begin
      unsupported('an argument of this type: ' + typeText(p^.varType) +
                  ' (owned)', a^.b);
      exit;
    end;
    ok := false;
    if isRecordOf(p^.varType) then
      ok := plain(p^.varType);
    if ok then
    begin
      d := recordName(a);
      if (d = nil) and (p^.varKind <> vkVarParam) then
        if madeRecord(a, p^.varType, made) then { (no variable: no alias) }
        begin
          for n := 0 to made.count - 1 do
            bindField(fieldTerms, p, typeFieldAt(p^.varType, n),
                      PStr(listGet(made, n))^.text);
          continue;
        end;
      if failed then
        exit;
      ok := d <> nil;
      if ok then
        ok := d^.varType = p^.varType;
      if not ok then
      begin
        unsupported('this record argument', a^.b);
        exit;
      end;
      rec := fields(d, a^.b);
      if failed then
        exit;
      if p^.varKind = vkConstParam then
        if not byReference(f, d, nil, on_, name, a^.b, looks, late, lateAt) then
          exit;
      for n := 0 to rec^.indices.count - 1 do
      begin
        i := fieldIndex(rec, n);
        fd := typeFieldAt(p^.varType, n);
        handOver(i, a^.b);
        if p^.varKind = vkVarParam then
        begin
          if not byName(f, p, fd, name, i, on_, byVar, a^.b) then
            exit;
          continue;
        end;
        if p^.varKind = vkConstParam then
          listAdd(byConst, newStr(intToStr(i)));
        holdRead(i);
        bindField(fieldTerms, p, fd, current(i));
      end;
      continue;
    end;
    isArray := false;
    if pv.sort = 0 then
      isArray := arrayOf(p^.varType, pa);
    if ((pv.sort = 0) and not isArray) or
       (isArray and pa.isDyn and p^.isOut) then
    begin
      unsupported('an argument of this type: ' + typeText(p^.varType), a^.b);
      exit;
    end;
    if isArray then
    begin
      if pa.isString and (p^.varKind <> vkVarParam) then
      begin
        if not stringValue(a, pa.capacity, arg) then
          exit;
      end
      else if pa.isDyn and (p^.varKind <> vkVarParam) then
      begin
        emptyTerm(like);
        like.info := pa;
        if not dynValue(a, like, arg) then
          exit;
      end
      else
      begin
        { (a static array that a function returns is a copy, that nothing else
          is; a dynamic one may be another variable's too) }
        copied := false;
        if (p^.varKind <> vkVarParam) and arrayOf(a^.typ, ai) then
          copied := ai.isStatic;
        if copied then
        begin
          if not arrayValue(a, arg) then
            exit;
        end
        else if p^.varKind = vkVarParam then
        begin
          if not place(a, arg) then
            exit;
        end
        else if not arrayTerm(a, arg) then
          exit;
      end;
      if not fits(pa, arg, p) or (pa.isDyn and (arg.heap >= 0)) then
      begin
        unsupported('passing this array', a^.b);
        exit;
      end;
      handOverArray(arg, a^.b);
      if not pa.isStatic then
        if arg.info.isStatic then
          bind(lengths, p, num(arg.info.hi + 1))
        else
          bind(lengths, p, arg.len);
      if pa.isDyn then { (the parameter is the same array) }
      begin
        if not looks then
          share(arg)
        else if arg.index >= 0 then
          listAdd(sharedArgs, newStr(intToStr(arg.index)));
        if (p^.varKind <> vkVarParam) and (arg.index >= 0) then
        begin
          new(va);
          va^.param := p;
          va^.field := nil;
          va^.index := arg.index;
          listAdd(byDyn, va);
        end;
      end;
    end;
    if isArray and (p^.varKind = vkConstParam) and (arg.index >= 0) then
    begin
      if not byReference(f, arg.decl, varAt(arg.index)^.field, on_, name, a^.b,
                         looks, late, lateAt) then
        exit;
      listAdd(byConst, newStr(intToStr(arg.index)));
    end;
    if isArray and (p^.varKind = vkConstParam) and (arg.heap >= 0) then
    begin
      if not byReference(f, varAt(arg.heap)^.decl, varAt(arg.heap)^.field, on_,
                         name, a^.b, looks, late, lateAt) then
        exit;
      listAdd(byConst, newStr(intToStr(arg.heap)));
      if arg.own >= 0 then
        listAdd(byConst, newStr(intToStr(arg.own)));
    end;
    if p^.varKind = vkVarParam then
    begin
      if isArray then
        i := arg.index
      else
        i := target(a);
      if i < 0 then
      begin
        if not failed then
          unsupported('assigning to this: ' + exprText(a), a^.b);
        exit;
      end;
      if not isArray then
        handOver(i, a^.b);
      if not byName(f, p, nil, name, i, on_, byVar, a^.b) then
        exit;
      if varAt(i)^.isCell then { (it is not read again) }
        holdVar(i);
    end
    else if isArray then
    begin
      holdArray(arg);
      bind(values, p, arg.term);
    end
    else
    begin
      v := expr(a);
      if failed then
        exit;
      bind(values, p, convert(v, valuesOf(a^.typ), pv, a^.b));
    end;
  end;
  releaseReads(mark);
  pass(byVar, byDyn, values, lengths, fieldTerms);
  for n := 0 to byVar.count - 1 do
  begin
    va := PVarArg(listGet(byVar, n));
    for k := 0 to byConst.count - 1 do
      if samePlace(va^.index,
                   toIndex(PStr(listGet(byConst, k))^.text)) then
      begin
        unsupported('the same variable for a var and a const parameter', loc);
        exit;
      end;
  end;

  calls(f);
  if looks then
  begin
    copyState(values, bound);
    copyState(lengths, boundLength);
    copyState(fieldTerms, boundField);
    if lookInto(f, name, loc, text, result_name) then
    begin
      mayRaise(name, loc);
      exit(result_name);
    end;
    if late <> '' then
    begin
      unsupported(late, lateAt);
      exit;
    end;
    for n := 0 to sharedArgs.count - 1 do
      setSole(toIndex(PStr(listGet(sharedArgs, n))^.text), false);
  end;
  changes := false;
  promises := false;
  smaller := nil;
  for i := 0 to f^.contracts.count - 1 do
  begin
    c := PContract(listGet(f^.contracts, i));
    if c^.isModifies then
      changes := true
    else if c^.isDecreases then
      smaller := c
    else if c^.isEnsures then
      promises := true
    else
    begin
      goal := calleeClause(c, values, lengths, fieldTerms);
      if failed then
        exit;
      smPresumed(c^.loc, fid, line, col);
      check(goal, 'requires of ' + name + ' (line ' + intToStr(line) + ')',
            loc);
    end;
  end;
  { a call that comes back to this routine: the measure is smaller there, and
    is never negative, so there is a last one }
  back := false;
  if (smaller <> nil) and (measure <> '') then
    if f = cur then
      back := true
    else
      back := comesBack(f);
  if back then
  begin
    goal := calleeClause(smaller, values, lengths, fieldTerms);
    if failed then
      exit;
    check(app('>=', goal, '0'),
          'decreases may be negative: the recursion may not end', loc);
    check(app('<', goal, measure),
          'decreases may not get smaller: the recursion may not end', loc);
    addDecl(measured, f);
  end
  else if f = cur then
    mayNotEnd('a recursive call');

  { what the routine changes }
  listInit(chosenHere);
  copyState(state, before);
  copyState(values, passed);
  copyState(lengths, passedLengths);
  copyState(fieldTerms, passedFields);
  listInit(ofObjects); { (as they are at the call) }
  for k := 0 to f^.contracts.count - 1 do
  begin
    c := PContract(listGet(f^.contracts, k));
    if not c^.isModifies then
      continue;
    if c^.cond^.kind <> nkField then
      continue;
    fd := objectField(c^.cond, true);
    if fd = nil then
    begin
      unsupported(fieldText(c^.cond, true), loc);
      exit;
    end;
    quiet := true;
    inClause := true;
    copyState(values, bound);
    copyState(lengths, boundLength);
    copyState(fieldTerms, boundField);
    i := -1;
    if valuesOf(fd^.fieldType).sort <> 0 then
      i := scalarPlace(c^.cond, fd)
    else if place(c^.cond, arg) then
      i := arg.index;
    listInit(bound);
    listInit(boundLength);
    listInit(boundField);
    quiet := false;
    inClause := false;
    if i < 0 then
      exit;
    listAdd(ofObjects, newStr(intToStr(i)));
  end;
  if not mayChange(f, name, on_, false, loc, ofObjects) then
    exit;
  if mayKeep(f) then
  begin
    for k := 0 to byVar.count - 1 do
      keep(varAt(PVarArg(listGet(byVar, k))^.index)^.decl);
    { (a const record or array too is the variable itself; a string is not) }
    for k := 0 to byConst.count - 1 do
    begin
      i := toIndex(PStr(listGet(byConst, k))^.text);
      if not (varAt(i)^.isArray and varAt(i)^.info.isString) then
        keep(varAt(i)^.decl);
    end;
  end;
  for n := 0 to byVar.count - 1 do
  begin
    va := PVarArg(listGet(byVar, n));
    mayModifyVar(va^.index, loc);
    change(va^.index);
    k := varAt(va^.index)^.lengthVar;
    if (k >= 0) and not varAt(va^.index)^.info.isStatic then
      if va^.param^.varType^.kind <> tyOpenArray then
        forget(k); { (an open one keeps it) }
  end;
  pass(byVar, byDyn, values, lengths, fieldTerms);
  mayRaise(name, loc);

  result_name := '0';
  if f^.isFunction then
  begin
    pv := valuesOf(f^.resultType);
    isWhole := false;
    if pv.sort = 0 then
      if arrayOf(f^.resultType, pa) then
        isWhole := pa.isString or ((pa.isDyn or pa.isStatic) and (text <> nil));
    ok := false;
    if (pv.sort = 0) and not isWhole and isRecordOf(f^.resultType) then
      ok := plain(f^.resultType);
    if ok then { (its fields one by one) }
      for n := 0 to typeFieldCount(f^.resultType) - 1 do
      begin
        fd := typeFieldAt(f^.resultType, n);
        fv := valuesOf(fd^.fieldType);
        if fieldArray(fd^.fieldType, pa) then
          fv.sort := arraySort(pa);
        v := declare(nameStr(f^.ident.name) + '.' + nameStr(fd^.ident.name),
                     fv.sort);
        if fv.sort = sortInt then
          assume(within(v, fv));
        listAdd(chosenHere, newStr(name + '.' + nameStr(fd^.ident.spelling)));
        if fieldArray(fd^.fieldType, pa) then
          listAdd(chosenHere, newStr('[]'))
        else
          listAdd(chosenHere, newStr(''));
        listAdd(chosenHere, newStr(v));
        if f^.resultVar <> nil then
          bindField(fieldTerms, f^.resultVar, fd, v);
        if madeInto <> nil then
          listAdd(madeInto^, newStr(v));
      end
    else if (pv.sort = 0) and not isWhole then
    begin
      unsupported('the result of ''' + name + ''': ' +
                  typeText(f^.resultType), loc);
      exit;
    end
    else if isWhole then
      result_name := declare(nameStr(f^.ident.name), arraySort(pa))
    else
      result_name := declare(nameStr(f^.ident.name), pv.sort);
    if not ok then
    begin
      listAdd(chosenHere, newStr(name));
      if isWhole then
        listAdd(chosenHere, newStr('[]'))
      else
        listAdd(chosenHere, newStr(''));
      listAdd(chosenHere, newStr(result_name));
    end;
    if pv.sort = sortInt then
      assume(within(result_name, pv));
    if isWhole and pa.isStatic then
    begin
      emptyTerm(text^);
      text^.info := pa;
      text^.term := result_name;
    end
    else if isWhole then
    begin
      v := declare(nameStr(f^.ident.name) + '.len', sortInt);
      listAdd(chosenHere, newStr('Length(' + name + ')'));
      listAdd(chosenHere, newStr(''));
      listAdd(chosenHere, newStr(v));
      assume(app('and', app('<=', '0', v), app('<=', v, num(pa.capacity))));
      if f^.resultVar <> nil then
        bind(lengths, f^.resultVar, v);
      if text <> nil then
      begin
        emptyTerm(text^);
        text^.info := pa;
        text^.term := result_name;
        text^.len := v;
      end;
    end;
    if (f^.resultVar <> nil) and not ok then
      bind(values, f^.resultVar, result_name);
  end;
  { (what is verified here is not proved if nothing can satisfy it) }
  given := promises and (hereAs(f) = nil);
  if given then
    reach('before ' + name, loc);
  start := script.len;
  for i := 0 to f^.contracts.count - 1 do
  begin
    c := PContract(listGet(f^.contracts, i));
    if not c^.isEnsures or (path = 'false') then
      continue;
    copyState(before, oldState);
    copyState(passed, oldBound);
    copyState(passedLengths, oldBoundLength);
    copyState(passedFields, oldBoundField);
    goal := calleeClause(c, values, lengths, fieldTerms);
    listInit(oldState);
    listInit(oldBound);
    listInit(oldBoundLength);
    listInit(oldBoundField);
    if failed then
      exit;
    assume(implies(path, goal));
  end;
  if given then
    reach('after ' + name, loc);
  chosen('call ' + name, loc, before, chosenHere, start, -1);
  { (that this one ends rests on the others that it calls ending) }
  if (f <> cur) and (promises or changes or back) and
     (countIn(relied, f) = 0) then
    listAdd(relied, f);
  if promises or changes then
    v := 'the contract of ' + name + ' holds, and it returns'
  else
    v := name + ' returns';
  known := false;
  for i := 0 to trusted.count - 1 do
    if PStr(listGet(trusted, i))^.text = v then
      known := true;
  if not known then
    listAdd(trusted, newStr(v));
  invoke := result_name;
end;

function callFunction(e: PNode): string;
var
  d: PDecl;
  a, t, host: TValues;
  v, n, name: string;
  arg: PNode;
  up: boolean;
  at: TLoc;
  info: TArrayInfo;
  whole: TArrayTerm;
  r: TValues;
  bounded: boolean;
  size: int64;
begin
  callFunction := '0';
  d := e^.callDecl;
  name := nameStr(e^.callee.spelling);
  if (d <> nil) and (d^.kind = dkRoutine) and (e^.callWith = nil) then
    exit(invoke(d, e^.args, e^.b, nil, onNone));
  if (d <> nil) and (d^.kind = dkBuiltin) then
  begin
    if d^.builtin = bkForAll then
      exit(forAll_(e));
    if d^.builtin = bkPermutation then
      exit(permutation(e));
    if (d^.builtin = bkSizeOf) and (e^.args.count = 1) then { (not evaluated) }
    begin
      arg := PNode(listGet(e^.args, 0));
      if constantSize(arg^.typ, size) then
        exit(num(size));
      if arg^.typ^.kind = tyOpenArray then
        if constantSize(arg^.typ^.openElement, size) then
          if arrayTerm(arg, whole) then
            if not whole.info.isStatic then
            begin
              if size = 1 then
                exit(whole.len);
              exit(app('*', whole.len, num(size)));
            end;
      unsupported('''SizeOf'' of this', e^.b);
      exit;
    end;
    if d^.builtin = bkPos then
      exit(position(e));
    if (e^.args.count = 1) and (d^.builtin in [bkLength, bkLow, bkHigh]) then
    begin
      arg := PNode(listGet(e^.args, 0));
      if (d^.builtin = bkLength) and (arg^.typ <> nil) then
        if arg^.typ^.kind in [tyChar, tyStringLit] then
        begin
          if stringValue(arg, anyLength, whole) then
            exit(whole.len);
          exit;
        end;
      bounded := arrayOf(arg^.typ, info);
      if bounded and info.isString then
        bounded := d^.builtin = bkLength;
      if bounded then
      begin
        if info.isStatic then
        begin
          r := range(info.lo, info.hi);
          if d^.builtin = bkLow then
            exit(loText(r));
          if d^.builtin = bkHigh then
            exit(hiText(r));
          exit(uintToStr(info.hi - info.lo + 1));
        end;
        if d^.builtin = bkLow then
          exit('0');
        if info.isString then
        begin
          if not stringValue(arg, anyLength, whole) then
            exit;
        end
        else if not arrayTerm(arg, whole) then
          exit;
        if d^.builtin = bkLength then
          exit(whole.len);
        exit(app('-', whole.len, '1'));
      end;
    end;
  end;
  if (d <> nil) and (d^.kind = dkType) and (e^.args.count = 1) then
  begin
    { an integer as another: it wraps }
    arg := PNode(listGet(e^.args, 0));
    a := valuesOf(arg^.typ);
    t := valuesOf(e^.typ);
    if (a.sort = sortInt) and (t.sort = sortInt) and (t.bits <> 0) then
    begin
      v := expr(arg);
      if failed then
        exit;
      if exceeds(a, t) then
        exit(wrap(v, t));
      exit(v);
    end;
    if isFloat(t.sort) and (isFloat(a.sort) or (a.sort = sortInt)) then
    begin
      v := expr(arg); { (Single(d): rounded) }
      if failed then
        exit;
      exit(toFloat(v, a, t.sort));
    end;
    { (a pointer as another: the same address, not checked) }
    if (a.sort = sortPtr) and (e^.typ^.kind = tyPointer) then
      exit(expr(arg));
    { an integer as a subrange or an enumeration: not checked, and cut to the
      host type (T7): a LongInt or an Int64, a LongInt for an enumeration }
    host := noValues;
    if e^.typ <> nil then
      if e^.typ^.kind = tySubrange then
        host := valuesOf(e^.typ^.host)
      else if e^.typ^.kind = tyEnum then
        host := integerValues(32, true);
    if (a.sort = sortInt) and (t.sort = sortInt) and (host.sort = sortInt) and
       (host.bits <> 0) then
    begin
      v := expr(arg);
      if failed then
        exit;
      if exceeds(a, host) then
        exit(wrap(v, host));
      exit(v);
    end;
  end;
  if (d = nil) or (d^.kind <> dkBuiltin) or (e^.args.count <> 1) then
  begin
    unsupported('a call of ''' + name + '''' + callText(d), e^.b);
    exit;
  end;
  arg := PNode(listGet(e^.args, 0));
  a := valuesOf(arg^.typ);
  if a.sort = 0 then
  begin
    unsupported('''' + name + ''' of this type: ' + typeText(arg^.typ), e^.b);
    exit;
  end;
  v := expr(arg);
  if failed then
    exit;
  t := valuesOf(e^.typ);
  at := e^.b;
  case d^.builtin of
    bkAssigned:
      if a.sort = sortPtr then
        exit(app1('not', app('=', v, '0')));
    bkOrd:
      if a.sort = sortBool then
        exit('(ite ' + v + ' 1 0)')
      else
        exit(v);
    bkChr:
      begin
        check(within(v, range(0, 255)), '''chr'' argument out of range', at);
        exit(v);
      end;
    bkUpCase:
      if (a.sort = sortInt) and (getBase(e^.typ)^.kind = tyChar) then
        exit('(let ((pas_x ' + v + ')) (ite (and (<= 97 pas_x) (<= pas_x 122)) ' +
             '(- pas_x 32) pas_x))');
    bkOdd: exit(app('=', app('mod', v, '2'), '1'));
    bkSqrt:
      if isFloat(t.sort) and (isFloat(a.sort) or (a.sort = sortInt)) then
      begin
        v := toFloat(v, a, sortFP64); { (that of a Single is taken as a Double) }
        check(app1('not', app('fp.lt', v, '(_ +zero 11 53)')),
              '''sqrt'' of a negative number', at);
        a := noValues;
        a.sort := sortFP64;
        exit(toFloat('(fp.sqrt RNE ' + v + ')', a, t.sort));
      end;
    bkTrunc, bkRound:
      if (t.sort = sortInt) and (t.bits <> 0) and isFloat(a.sort) then
        exit(truncated(toFloat(v, a, sortFP64), t, d^.builtin = bkRound,
                       typeNameText(e^.typ), at));
    bkLn, bkExp, bkSin, bkCos, bkArctan:
      { any Double or Single (F6): the last bits are the library's, or the compiler's
        where it computes a constant. In a forall it would be one for all. }
      if isFloat(t.sort) and (isFloat(a.sort) or (a.sort = sortInt)) and
         (quantified.count = 0) then
      begin
        if d^.builtin = bkLn then
          check(app('fp.gt', toFloat(v, a, sortFP64), '(_ +zero 11 53)'),
                '''ln'' of zero or a negative number', at);
        exit(declare('real', t.sort));
      end;
    bkAbs:
      if isFloat(t.sort) and (a.sort = t.sort) then
        exit(app1('fp.abs', v))
      else if (t.sort = sortInt) and (t.bits <> 0) then
        exit(result_('(ite (>= ' + v + ' 0) ' + v + ' (- ' + v + '))', t,
                     'overflow in Abs', at));
    bkSqr:
      if isFloat(t.sort) and (a.sort = t.sort) then
        exit('(fp.mul RNE ' + v + ' ' + v + ')')
      else if (t.sort = sortInt) and (t.bits <> 0) then
        exit(result_(app('*', v, v), t, 'overflow in Sqr', at));
    bkSucc, bkPred:
      if a.sort = sortInt then
      begin
        up := d^.builtin = bkSucc;
        if up then
          n := app('+', v, '1')
        else
          n := app('-', v, '1');
        if wraps(at) and (a.bits <> 0) then
          exit(wrap(n, a));
        if up then
          check(within(n, a), 'Succ past the last value', at)
        else
          check(within(n, a), 'Pred before the first value', at);
        exit(n);
      end;
  else
  end;
  unsupported('''' + name + '''', at);
end;

function expr(e: PNode): string;
var
  d: PDecl;
  i, on_: longint;
  t: PType;
  term: string;
  none: TPtrList;
begin
  expr := '0';
  if failed then
    exit;
  if ((e^.convOp <> nil) and not e^.convSuspended) or (e^.lowCode <> nil) then
  begin
    unsupported('a user-defined conversion', e^.b);
    exit;
  end;
  if e^.kind <> nkParen then
  begin
    d := methodOf(e, none, on_);
    if d <> nil then
      exit(invoke(d, none, e^.b, nil, on_));
    d := namedField(e, false);
    if d <> nil then
    begin
      i := selfField(d, e^.b);
      if i >= 0 then
        expr := current(i);
      exit;
    end;
  end;
  case e^.kind of
    nkParen: expr := expr(e^.inner);
    nkIntegerLit: expr := uintToStr(e^.intValue);
    nkNil: expr := '0';
    nkRealLit:
      if isFloat(valuesOf(e^.typ).sort) then
        expr := floatLiteral(e^.realValue, valuesOf(e^.typ).sort)
      else
        unsupported('a real number of this type', e^.b);
    nkStringLit:
      if (e^.strValue^.len = 1) and (e^.strWide = 0) and
         (e^.typ^.kind = tyChar) then
        expr := intToStr(ord(e^.strValue^.chars^[0]))
      else
        unsupported('a string', e^.b);
    nkNameRef:
      begin
        d := e^.refDecl;
        if (d <> nil) and (d^.kind = dkConst) then
          if (d^.constValue.kind = ckOrdinal) and
             (valuesOf(e^.typ).sort <> 0) then
          begin
            t := getBase(e^.typ);
            if t^.kind <> tyBoolean then
              exit(num(d^.constValue.intVal));
            if d^.constValue.intVal <> 0 then
              exit('true');
            exit('false');
          end;
        if (d <> nil) and (d^.kind = dkConst) and
           (d^.constValue.kind = ckReal) and isFloat(valuesOf(e^.typ).sort) then
          exit(floatLiteral(d^.constValue.realVal, valuesOf(e^.typ).sort));
        if (d <> nil) and (d^.kind = dkRoutine) and (e^.refWith = nil) and
           (valuesOf(e^.typ).sort <> 0) then
        begin
          listInit(none);
          exit(invoke(d, none, e^.b, nil, onNone));
        end;
        if (d <> nil) and (d^.kind = dkVar) and (e^.refWith = nil) then
        begin
          if boundTerm(names, d, term) then
            exit(term);
          if boundTerm(bound, d, term) then
            exit(term);
          if selfOfVar(d) <> nil then
            exit(selfValue);
          i := variable(d, e^.b);
          if i < 0 then
            exit;
          if inEnsuresClause and not inOld and (d^.owner = cur) and
             (d^.varKind = vkValueParam) then
            readParam(i);
          exit(current(i));
        end;
        unsupported('''' + nameStr(e^.ref.spelling) + ''': ' + exprText(e), e^.b);
      end;
    nkIndex: expr := select_(e);
    nkField: expr := fieldValue(e);
    nkBinary: expr := binary(e);
    nkUnary: expr := unary(e);
    nkCall: expr := callFunction(e);
  else
    unsupported('this expression: ' + exprText(e), e^.b);
  end;
end;

{ The variable an assignment or Inc writes, or -1. }
function target(e: PNode): longint;
var
  i: longint;
  f: PDecl;
  info: TArrayInfo;
begin
  f := namedField(e, true);
  if f <> nil then
    if not selfArray(f^.fieldType, info) then
      exit(selfField(f, e^.b));
  if e^.kind = nkField then
  begin
    if recordName(e^.base) = nil then
    begin
      f := objectField(e, true);
      if f <> nil then
        if valuesOf(f^.fieldType).sort <> 0 then
          exit(scalarPlace(e, f));
    end;
    exit(field(e, true));
  end;
  if (e^.kind = nkNameRef) and (e^.refDecl <> nil) and
     (e^.refDecl^.kind = dkVar) and (e^.refWith = nil) then
  begin
    i := variable(e^.refDecl, e^.b);
    if i < 0 then
      exit(i);
    if not varAt(i)^.isArray then
      exit(i);
  end;
  unsupported('assigning to this: ' + exprText(e), e^.b);
  target := -1;
end;

procedure ensures(loc: TLoc);
var
  rec: PRecordVars;
  i, k, n: longint;
  c: PContract;
  goal: string;
begin
  if strictOn and cur^.isFunction and (cur^.resultVar <> nil) then
    if partial(valuesOf(cur^.resultType)) then
    begin
      i := variable(cur^.resultVar, loc);
      if i >= 0 then
        handOver(i, loc);
    end
    else if isRecordOf(cur^.resultType) then
      if plain(cur^.resultType) then
      begin
        rec := fields(cur^.resultVar, loc);
        for i := 0 to rec^.indices.count - 1 do
          handOver(fieldIndex(rec, i), loc);
      end;
  if noEnsures then
    exit;
  listInit(paramsRead);
  for i := 0 to cur^.contracts.count - 1 do
  begin
    c := PContract(listGet(cur^.contracts, i));
    if not c^.isEnsures then
      continue;
    inEnsuresClause := true;
    inClause := true;
    goal := expr(c^.cond);
    inEnsuresClause := false;
    inClause := false;
    if collecting and failed then
      note;
    check(goal, 'ensures (line ' + intToStr(locLine(c^.loc)) + ')', loc);
  end;
  { a caller puts its argument where an ensures names a value parameter (in
    the order of the variables, as the C++ p3) }
  for i := 0 to vars.count - 1 do
  begin
    k := -1;
    for n := 0 to paramsRead.count - 1 do
      if PStr(listGet(paramsRead, n))^.text = intToStr(i) then
        k := i;
    if (k >= 0) and (current(k) <> varAt(k)^.initial) then
      check(app('=', current(k), varAt(k)^.initial),
            'value parameter ''' + nameStr(varAt(k)^.decl^.ident.spelling) +
            ''' is changed, and an ensures names it', loc);
  end;
end;

{ Where FillChar or Move starts: e, an array of numbers (its first element) or
  an element of one. t, the array; start, the element; room, how many there are
  from it on; size, of each in bytes. }
function bytes(e: PNode; var t: TArrayTerm; var start, room: string;
               var size: int64;
               write_: boolean): boolean;
var
  array_, elem: PType;
  info: TArrayInfo;
  ok: boolean;
begin
  bytes := false;
  while e^.kind = nkParen do
    e := e^.inner;
  array_ := e^.typ;
  if arrayOf(e^.typ, info) then
  begin
    if info.isDyn then { (its bytes are the pointer to the elements) }
    begin
      unsupported('the bytes of a dynamic array variable', e^.b);
      exit;
    end;
    if write_ then
      ok := place(e, t)
    else
      ok := arrayTerm(e, t);
    if not ok then
      exit;
    if t.info.isStatic then
      start := loText(range(t.info.lo, t.info.hi))
    else
      start := '0';
  end
  else if (e^.kind = nkIndex) and (e^.idxProp = nil) then
  begin
    if write_ then
      ok := place(e^.base, t)
    else
      ok := arrayTerm(e^.base, t);
    if not ok then
      exit;
    start := element(t, e^.index, e^.index^.b);
    array_ := e^.base^.typ;
  end
  else
    unsupported('the bytes of this', e^.b);
  if failed then
    exit;
  elem := nil;
  case array_^.kind of
    tyArray:
      if not array_^.isBitPackedArray then
        elem := array_^.elementType;
    tyOpenArray: elem := array_^.openElement;
    tyDynArray: elem := array_^.dynElement;
  else
  end;
  ok := (elem <> nil) and (t.info.innerCount = 0);
  if ok then
    ok := constantSize(elem, size);
  if not ok then
  begin
    unsupported('the bytes of this', e^.b);
    exit;
  end;
  if t.info.isStatic then
    room := folded(app('-', app('+', hiText(range(t.info.lo, t.info.hi)), '1'),
                       start))
  else if start = '0' then
    room := t.len
  else
    room := app('-', t.len, start);
  bytes := true;
end;

{ The array of t with n elements from start on being with_ or, if that is
  empty, those of from from fromStart on. A few are stores; else, it is a new
  constant with a quantifier. }
function overwrite(const t: TArrayTerm; const start, n, with_, from,
                   fromStart: string): string;
var
  few, i: int64;
  term, at, v, place, c, sel, in_, last: string;
begin
  if constantTerm(n, few) then
    if few <= 16 then
    begin
      term := t.term;
      i := 0;
      while i < few do
      begin
        at := num(i);
        if with_ = '' then
          v := app('select', from, folded(app('+', fromStart, at)))
        else
          v := with_;
        term := '(store ' + term + ' ' + folded(app('+', start, at)) + ' ' + v +
                ')';
        i := i + 1;
      end;
      exit(term);
    end;
  if fromStart = start then
    place := 'pas_i'
  else
    place := app('+', app('-', 'pas_i', start), fromStart);
  if with_ = '' then
    v := app('select', from, place)
  else
    v := with_;
  c := declare(baseName(t.index), arraySort(t.info));
  sel := app('select', c, 'pas_i');
  if start = '0' then
    last := n
  else
    last := app('+', start, n);
  in_ := app('and', app('<=', start, 'pas_i'), app('<', 'pas_i', last));
  assume('(forall ((pas_i Int)) (! (= ' + sel + ' (ite ' + in_ + ' ' + v + ' ' +
         app('select', t.term, 'pas_i') + ')) :pattern (' + sel + ')))');
  overwrite := c;
end;

{ 0 as a value of v. }
function zero(const v: TValues; at: TLoc): string;
begin
  zero := '0';
  if isFloat(v.sort) then
    zero := floatLiteral(0, v.sort)
  else if v.sort = sortBool then
    zero := 'false'
  else if (v.minValue > 0) or (not v.maxUnsigned and (v.maxValue < 0)) then
    unsupported('a FillChar with 0 of a type that does not hold it', at);
end;

function zeros(const a: TArrayInfo; at: TLoc): string;
begin
  zeros := constArray(a, zero(a.elem, at));
end;

{ FillChar(x, n, v). A whole variable of zeros, or n bytes of an array. }
procedure fillChar_(s: PNode);
var
  x, sizeArg, withArg: PNode;
  at: TLoc;
  isRec, nested, ok: boolean;
  a: TArrayInfo;
  t: TArrayTerm;
  d: PDecl;
  rec: PRecordVars;
  i, k, mark: longint;
  n, w, z, start, room, count, c: string;
  size, num_: int64;
begin
  x := PNode(listGet(s^.args, 0));
  while x^.kind = nkParen do
    x := x^.inner;
  sizeArg := PNode(listGet(s^.args, 1));
  withArg := PNode(listGet(s^.args, 2));
  at := x^.b;
  if valuesOf(withArg^.typ).sort <> sortInt then
  begin
    unsupported('a FillChar with this value', at);
    exit;
  end;
  isRec := isRecordOf(x^.typ);
  nested := false;
  if arrayOf(x^.typ, a) then
    nested := a.innerCount > 0;
  if isRec or nested or
     ((x^.kind in [nkNameRef, nkField]) and (valuesOf(x^.typ).sort <> 0)) then
  begin { all of it, with 0 }
    i := -1;
    d := nil;
    rec := nil;
    t.isShared := false;
    t.heap := -1;
    t.own := -1;
    if isRec then
    begin
      d := recordName(x);
      if (d = nil) or not plain(x^.typ) then
      begin
        unsupported('a FillChar of this record', at);
        exit;
      end;
      rec := fields(d, at);
    end
    else if nested then
    begin
      if not place(x, t) then
        exit;
      i := t.index;
    end
    else
      i := target(x);
    if failed then
      exit;
    mark := reading.count;
    if i >= 0 then
      if varAt(i)^.isCell then
        holdVar(i);
    n := folded(expr(sizeArg));
    w := folded(expr(withArg));
    if failed then
      exit;
    releaseReads(mark);
    ok := constantSize(x^.typ, size);
    if ok then
      ok := constantTerm(n, num_);
    if ok then
      ok := (num_ = size) and (w = '0') and not t.isShared and
            (isRec or (i >= 0));
    if not ok then
    begin
      unsupported('a FillChar of a part of this, or not with 0', at);
      exit;
    end;
    if not isRec then
    begin
      if nested then
        z := zeros(a, at)
      else
        z := zero(varAt(i)^.values, at);
      if failed then
        exit;
      mayModifyVar(i, at);
      if nested then
        z := put(current(i), t, 0, z);
      assign(i, z);
      exit;
    end;
    mayModify(d, nil, at);
    for k := 0 to rec^.indices.count - 1 do
    begin
      i := fieldIndex(rec, k);
      if varAt(i)^.isArray then
        z := zeros(varAt(i)^.info, at)
      else
        z := zero(varAt(i)^.values, at);
      if failed then
        exit;
      assign(i, z);
    end;
    exit;
  end;

  if not bytes(x, t, start, room, size, true) then
    exit;
  mark := reading.count;
  holdArray(t);
  n := folded(expr(sizeArg));
  w := folded(expr(withArg));
  if failed then
    exit;
  releaseReads(mark);
  if t.isShared or (t.index < 0) or t.info.isString then
  begin
    unsupported('a FillChar of this', at);
    exit;
  end;
  if not multipleOf(n, size) then
  begin
    unsupported('a FillChar whose size is not a number of elements', sizeArg^.b);
    exit;
  end;
  if w = '0' then
    w := zero(t.info.elem, at)
  else if (size = 1) and (t.info.elem.sort = sortInt) and
          (t.info.elem.minValue = 0) and (t.info.elem.maxValue = 255) then
  begin { (a byte of any value) }
    ok := constantTerm(w, num_);
    if ok then
      ok := (num_ >= 0) and (num_ <= 255);
    if not ok then
      w := app('mod', w, '256');
  end
  else
    unsupported('a FillChar of these elements, not with 0', at);
  if failed then
    exit;
  count := quotient(n, size);
  check(app('<=', count, room), 'FillChar writes past the end', s^.b);
  mayModifyVar(t.index, at);
  { (all of a static array: a constant one, which needs no quantifier) }
  if t.info.isStatic and (count = room) and
     (start = loText(range(t.info.lo, t.info.hi))) then
    c := '((as const ' + sortName(arraySort(t.info)) + ') ' + w + ')'
  else
    c := overwrite(t, start, count, w, '', '');
  assign(t.index, put(current(t.index), t, 0, c));
end;

{ Move(a, b, n): n bytes, between arrays of the same elements. (The source is
  what it was before: the two may overlap.) }
procedure moveBytes(s: PNode);
var
  source, dest: TArrayTerm;
  sourceStart, sourceRoom, destStart, destRoom, n, count, c: string;
  sourceSize, destSize: int64;
  at: TLoc;
  mark: longint;
begin
  if not bytes(PNode(listGet(s^.args, 1)), dest, destStart, destRoom,
               destSize, true) then
    exit;
  mark := reading.count;
  holdArray(dest);
  n := folded(expr(PNode(listGet(s^.args, 2))));
  if failed then
    exit;
  if not bytes(PNode(listGet(s^.args, 0)), source, sourceStart, sourceRoom,
               sourceSize, false) then
    exit;
  releaseReads(mark);
  at := s^.b;
  if dest.isShared or (dest.index < 0) or dest.info.isString or
     source.info.isString then
  begin
    unsupported('a Move of this', at);
    exit;
  end;
  if (sourceSize <> destSize) or
     (source.info.elem.sort <> dest.info.elem.sort) or
     (source.info.elem.minValue <> dest.info.elem.minValue) or
     (source.info.elem.maxValue <> dest.info.elem.maxValue) or
     (source.info.elem.maxUnsigned <> dest.info.elem.maxUnsigned) then
  begin
    unsupported('a Move between arrays of different elements', at);
    exit;
  end;
  if not multipleOf(n, destSize) then
  begin
    unsupported('a Move whose size is not a number of elements',
                PNode(listGet(s^.args, 2))^.b);
    exit;
  end;
  count := quotient(n, destSize);
  check(app('<=', count, sourceRoom), 'Move reads past the end', at);
  check(app('<=', count, destRoom), 'Move writes past the end', at);
  mayModifyVar(dest.index, at);
  handOverArray(source, at);
  c := overwrite(dest, destStart, count, '', source.term, sourceStart);
  assign(dest.index, put(current(dest.index), dest, 0, c));
end;

{ Self.M(...), inherited M(...) and inherited, as a statement. }
function callMethod(s: PNode): boolean;
var
  call: PNode;
  m: PDecl;
  args: TPtrList;
  on_: longint;
begin
  callMethod := true;
  call := s^.calleeExpr;
  m := methodOf(call, args, on_);
  if m <> nil then
    invoke(m, args, s^.b, nil, on_)
  else { (inherited where there is nothing to call does nothing) }
    callMethod := (call^.calleeExpr^.kind = nkInherited) and
                  (on_ = onInherited) and isSelf(cur^.selfVar);
end;

procedure callProcedure(s: PNode);
var
  loop: PLoop;
  d: PDecl;
  name, v, by, was, n: string;
  at: TLoc;
  i, k: longint;
  arg: PNode;
  up: boolean;
  dest: TValues;
  bad: boolean;
  whole, source: TArrayTerm;
  none: TPtrList;
  on_: longint;
begin
  if s^.asmBlock <> nil then
  begin
    unsupported('an asm block', s^.b);
    exit;
  end;
  d := s^.callDecl;
  name := nameStr(s^.callee.spelling);
  if methodOf(s, none, on_) <> nil then
  begin
    invoke(d, none, s^.b, nil, on_);
    exit;
  end;
  if (d <> nil) and (d^.kind = dkRoutine) and (s^.callWith = nil) then
  begin
    invoke(d, s^.args, s^.b, nil, onNone);
    exit;
  end;
  if (d = nil) or (d^.kind <> dkBuiltin) then
  begin
    unsupported('a call of ''' + name + '''' + callText(d), s^.b);
    exit;
  end;
  at := s^.b;
  arg := nil;
  if s^.args.count > 0 then
    arg := PNode(listGet(s^.args, 0));
  case d^.builtin of
    bkFillChar: fillChar_(s);
    bkMove: moveBytes(s);
    bkBreak, bkContinue:
      begin
        if loops.count = 0 then
        begin
          unsupported('''' + name + ''' here', at);
          exit;
        end;
        loop := PLoop(listGet(loops, loops.count - 1));
        if d^.builtin = bkBreak then
          listAdd(loop^.breaks, flow)
        else
          listAdd(loop^.continues, flow);
        path := 'false';
      end;
    bkLoopInvariant, bkLoopDecreases: ; { (with their loop) }
    bkExit:
      begin
        if arg <> nil then
        begin
          i := -1;
          if cur^.resultVar <> nil then
            if isRecordOf(cur^.resultVar^.varType) then
            begin
              setRecord(cur^.resultVar, at, arg);
              if failed then
                exit;
              leave(at);
              exit;
            end;
          if cur^.resultVar <> nil then
            i := variable(cur^.resultVar, at);
          if i >= 0 then
            if varAt(i)^.isArray and varAt(i)^.info.isString then
            begin
              if not stringValue(arg, varAt(i)^.info.capacity, source) then
                exit;
              emptyTerm(whole);
              whole.index := i;
              setText(whole, source, at);
              leave(at);
              exit;
            end;
          if i >= 0 then
            if varAt(i)^.isArray and varAt(i)^.info.isDyn then
            begin
              emptyTerm(whole);
              whole.info := varAt(i)^.info;
              whole.term := current(i);
              if not dynValue(arg, whole, source) then
                exit;
              if (arraySort(source.info) <> arraySort(whole.info)) or
                 not sameInner(source.info, whole.info) or
                 not source.info.isDyn then
              begin
                unsupported('this Exit', at);
                exit;
              end;
              handOverArray(source, arg^.b);
              assign(i, source.term);
              assign(varAt(i)^.lengthVar, source.len);
              share(source);
              setSole(i, false);
              leave(at);
              exit;
            end;
          bad := i < 0;
          if not bad then
            bad := varAt(i)^.isArray;
          if bad then
          begin
            unsupported('this Exit', at);
            exit;
          end;
          v := expr(arg);
          if failed then
            exit;
          store(i, v, valuesOf(arg^.typ), arg^.b);
        end;
        leave(at);
      end;
    bkSetLength, bkDelete, bkInsert: editText(s, d^.builtin);
    bkWrite, bkWriteln: writeStatement(s);
    bkHalt: { (the program ends: nothing to ensure) }
      begin
        for k := 0 to s^.args.count - 1 do
          v := expr(PNode(listGet(s^.args, k)));
        path := 'false';
      end;
    bkAssert:
      begin
        v := expr(arg);
        check(v, 'assertion', at);
      end;
    bkInc, bkDec:
      begin
        up := d^.builtin = bkInc;
        i := target(arg);
        if i < 0 then
          exit;
        { (the variable first, as the compiled program reads it) }
        was := current(i);
        k := reading.count;
        if varAt(i)^.isCell then
          holdVar(i);
        by := '1';
        if s^.args.count > 1 then
          by := folded(expr(PNode(listGet(s^.args, 1))));
        if failed then
          exit;
        releaseReads(k);
        dest := varAt(i)^.values;
        if dest.sort <> sortInt then
        begin
          unsupported('''' + name + ''' of this type: ' +
                      typeText(PNode(listGet(s^.args, 0))^.typ), at);
          exit;
        end;
        if s^.args.count > 1 then
          if unsignedWithSigned(dest, was,
                                valuesOf(PNode(listGet(s^.args, 1))^.typ), by) then
          begin
            unsupported('''' + name + ''' of a QWord and a signed number', at);
            exit;
          end;
        if up then
          n := app('+', was, by)
        else
          n := app('-', was, by);
        { (Q- alone leaves the range check of a narrower type: A13. A subrange
          that goes out of its range holds a value that is not followed) }
        if not overflowChecks(at) and
           ((dest.bits = 64) or
            ((dest.bits <> 0) and not checkEnabled(swRange, at, rangeOn))) then
          n := wrap(n, dest)
        else if up then
          check(within(n, dest), 'overflow in Inc', at)
        else
          check(within(n, dest), 'overflow in Dec', at);
        mayModifyVar(i, at);
        assign(i, n);
      end;
  else
    unsupported('a call of ''' + name + '''', at);
  end;
end;

procedure caseArms(s: PNode; const sel: string; next: longint); forward;

{ if cond then thenS else elseS; where the else part is, for a case statement
  (cs not nil), its arms from next on. }
procedure branch(const cond: string; thenS, elseS, cs: PNode; const sel: string;
                 next: longint);
var
  before, c, thenEnd, elseEnd, t, f, n, p: string;
  start, thenState, elseState: TPtrList;
  i: longint;
begin
  before := path;
  c := declare('cond', sortBool);
  assume(app('=', c, cond));
  copyState(state, start);
  path := both(before, c);
  stmt(thenS);
  copyState(state, thenState);
  thenEnd := path;
  copyState(start, state);
  path := both(before, app1('not', c));
  if cs <> nil then
    caseArms(cs, sel, next)
  else
    stmt(elseS);
  copyState(state, elseState);
  elseEnd := path;
  if failed then
    exit;
  { where the branches meet: a variable either changed is one or the other }
  if thenEnd = 'false' then
  begin
    copyState(elseState, state);
    path := elseEnd;
    exit;
  end;
  copyState(thenState, state);
  if elseEnd = 'false' then
  begin
    path := thenEnd;
    exit;
  end;
  for i := 0 to vars.count - 1 do
  begin
    if varAt(i)^.isCell then
      continue;
    t := stateAt(thenState, i);
    f := stateAt(elseState, i);
    if t = f then
      continue;
    n := declare(baseName(i), varAt(i)^.values.sort);
    assume(app('=', n, '(ite ' + c + ' ' + t + ' ' + f + ')'));
    setCurrent(i, n);
  end;
  { (neither left: here if and only if we were before) }
  if (thenEnd = both(before, c)) and
     (elseEnd = both(before, app1('not', c))) then
    path := before
  else
  begin
    p := declare('path', sortBool);
    assume(app('=', p, app('or', thenEnd, elseEnd)));
    path := p;
  end;
end;

procedure ifStatement(s: PNode);
var
  cond: string;
begin
  cond := expr(s^.cond);
  if failed then
    exit;
  branch(cond, s^.thenStmt, s^.elseStmt, nil, '', 0);
end;

{ The arms of a case statement from next on: each is the else part of the one
  before it; no label matching the selector runs the else part, and is an error
  (ISO 7185 6.8.3.5) if there is none. }
procedure caseArms(s: PNode; const sel: string; next: longint);
var
  arm: PCaseArm;
  lab: PCaseLabel;
  v: TValues;
  test, t, c: string;
  i: longint;

  { (a QWord's labels are kept as int64) }
  function labelText(x: int64): string;
  begin
    if v.maxUnsigned and (x < 0) then
      labelText := uintToStr(x)
    else
      labelText := num(x);
  end;

begin
  if failed then
    exit;
  if next >= s^.arms.count then
  begin
    if s^.elseLoc <> noLoc then
    begin
      for i := 0 to s^.elseBody.count - 1 do
        stmt(PNode(listGet(s^.elseBody, i)));
    end
    else if isoModulo then
      check('false', 'no ''case'' label matches the selector value', s^.b);
    exit;
  end;
  arm := PCaseArm(listGet(s^.arms, next));
  v := valuesOf(s^.selector^.typ);
  test := 'false';
  for i := 0 to arm^.labels.count - 1 do
  begin
    lab := PCaseLabel(listGet(arm^.labels, i));
    if lab^.loValue = lab^.hiValue then
      t := app('=', sel, labelText(lab^.loValue))
    else
      t := app('and', app('<=', labelText(lab^.loValue), sel),
               app('<=', sel, labelText(lab^.hiValue)));
    if test = 'false' then
      test := t
    else
      test := app('or', test, t);
  end;
  c := declare('label', sortBool);
  assume(app('=', c, test));
  branch(c, arm^.body, nil, s, sel, next + 1);
end;

procedure caseStatement(s: PNode);
var
  v: TValues;
  i: longint;
  value, sel: string;
begin
  v := valuesOf(s^.selector^.typ);
  if (s^.caseLowered <> nil) or (v.sort <> sortInt) then
  begin
    unsupported('a ''case'' on this type', s^.b);
    exit;
  end;
  for i := 0 to s^.arms.count - 1 do
    if (PCaseArm(listGet(s^.arms, i))^.guard <> nil) or
       (PCaseArm(listGet(s^.arms, i))^.bindings.count > 0) then
    begin
      unsupported('a ''case'' on a union', s^.b);
      exit;
    end;
  value := expr(s^.selector);
  if failed then
    exit;
  sel := declare('selector', sortInt);
  assume(app('=', sel, value));
  caseArms(s, sel, 0);
end;

function flow: PFlow;
var
  f: PFlow;
begin
  new(f);
  f^.at := path;
  copyState(state, f^.now);
  flow := f;
end;

function namedPath(const term: string): string;
var
  p: string;
begin
  p := declare('path', sortBool);
  assume(app('=', p, term));
  namedPath := p;
end;

{ Control is where it came from any of flows (no two at once). }
procedure join(const flows: TPtrList);
var
  live: TPtrList; { of PFlow }
  i, k: longint;
  f, lastFlow: PFlow;
  term, any, n: string;
  same: boolean;
begin
  listInit(live);
  for i := 0 to flows.count - 1 do
  begin
    f := PFlow(listGet(flows, i));
    if f^.at <> 'false' then
      listAdd(live, f);
  end;
  if live.count = 0 then
  begin
    path := 'false';
    exit;
  end;
  lastFlow := PFlow(listGet(live, live.count - 1));
  path := lastFlow^.at;
  copyState(lastFlow^.now, state);
  if live.count = 1 then
    exit;
  for i := 0 to vars.count - 1 do
  begin
    if varAt(i)^.isCell then
      continue;
    term := stateAt(lastFlow^.now, i);
    same := true;
    for k := 0 to live.count - 1 do
      if stateAt(PFlow(listGet(live, k))^.now, i) <> term then
        same := false;
    if same then
    begin
      setCurrent(i, term);
      continue;
    end;
    if varAt(i)^.isSole then
    begin
      setCurrent(i, 'false');
      continue;
    end;
    for k := live.count - 2 downto 0 do
    begin
      f := PFlow(listGet(live, k));
      term := '(ite ' + f^.at + ' ' + stateAt(f^.now, i) + ' ' + term + ')';
    end;
    n := declare(baseName(i), varAt(i)^.values.sort);
    assume(app('=', n, term));
    setCurrent(i, n);
  end;
  any := PFlow(listGet(live, 0))^.at;
  for k := 1 to live.count - 1 do
    any := app('or', any, PFlow(listGet(live, k))^.at);
  n := declare('path', sortBool);
  assume(app('=', n, any));
  path := n;
end;

function isClause(s: PNode): boolean;
begin
  isClause := false;
  if (s^.kind = nkProcCall) and (s^.callDecl <> nil) then
    if s^.callDecl^.kind = dkBuiltin then
      isClause := s^.callDecl^.builtin in [bkLoopInvariant, bkLoopDecreases];
end;

function isMeasure(s: PNode): boolean;
begin
  isMeasure := s^.callDecl^.builtin = bkLoopDecreases;
end;

{ The invariant and decreases clauses at the start of a loop's body. }
procedure clauses(const body: TPtrList; var cs: TPtrList);
var
  i: longint;
begin
  listInit(cs);
  for i := 0 to body.count - 1 do
  begin
    if not isClause(PNode(listGet(body, i))) then
      break;
    listAdd(cs, listGet(body, i));
  end;
end;

procedure bodyStatements(s: PNode; var body: TPtrList);
var
  i: longint;
begin
  listInit(body);
  if s = nil then
    exit;
  if s^.kind = nkCompound then
    for i := 0 to s^.stmts.count - 1 do
      listAdd(body, listGet(s^.stmts, i))
  else
    listAdd(body, s);
end;

function clauseArg(c: PNode): PNode;
begin
  clauseArg := PNode(listGet(c^.args, 0));
end;

{ A clause as a term; the checks inside it are made where it is run. }
function clauseValue(c: PNode): string;
begin
  quiet := true;
  inClause := true;
  clauseValue := expr(clauseArg(c));
  quiet := false;
  inClause := false;
end;

procedure checkInvariants(const cs: TPtrList; const message: string);
var
  i: longint;
  c: PNode;
  v: string;
begin
  for i := 0 to cs.count - 1 do
  begin
    c := PNode(listGet(cs, i));
    if not isMeasure(c) then
    begin
      v := clauseValue(c);
      check(v, message, c^.b);
    end;
  end;
end;

procedure startLoop(s: PNode);
var
  l: PLoop;
begin
  new(l);
  listInit(l^.breaks);
  listInit(l^.continues);
  l^.isFinally := false;
  listInit(l^.exits);
  listAdd(loops, l);
end;

{ Some iteration: what the loop writes is anything. }
procedure forgetWritten(s: PNode; keep: longint);
var
  i: longint;
begin
  if not haveKnown then
    exit;
  for i := 0 to vars.count - 1 do
    if (i <> keep) and
       writes_(known_, s, varAt(i)^.decl, varAt(i)^.part) then
      forget(i);
end;

{ e as it could be written, where it is made only of numbers, variables, fields
  of Self and of records, Length, High, + and -; else empty. }
function plainText(e: PNode): string;
var
  d: PDecl;
  l, r: string;
begin
  plainText := '';
  if ((e^.convOp <> nil) and not e^.convSuspended) or (e^.lowCode <> nil) then
    exit;
  case e^.kind of
    nkParen: plainText := plainText(e^.inner);
    nkIntegerLit: plainText := uintToStr(e^.intValue);
    nkNameRef:
      begin
        d := e^.refDecl;
        if d <> nil then
          if ((d^.kind in [dkVar, dkConst]) and (e^.refWith = nil)) or
             (namedField(e, false) <> nil) then
            plainText := nameStr(e^.ref.spelling);
      end;
    nkField:
      if (e^.base^.kind = nkNameRef) and (e^.fieldDecl <> nil) then
        if (e^.base^.refDecl <> nil) and (e^.base^.refWith = nil) and
           (e^.fieldDecl^.kind = dkField) then
          if e^.base^.refDecl^.kind = dkVar then
            plainText := nameStr(e^.base^.ref.spelling) + '.' +
                         nameStr(e^.fieldName.spelling);
    nkCall:
      begin
        d := e^.callDecl;
        if (d = nil) or (e^.args.count <> 1) then
          exit;
        if d^.kind <> dkBuiltin then
          exit;
        if not (d^.builtin in [bkLength, bkHigh]) or
           (PNode(listGet(e^.args, 0))^.kind = nkIntegerLit) then
          exit;
        l := plainText(PNode(listGet(e^.args, 0)));
        if l = '' then
          exit;
        if d^.builtin = bkLength then
          plainText := 'Length(' + l + ')'
        else
          plainText := 'High(' + l + ')';
      end;
    nkBinary:
      begin
        if (e^.opDecl <> nil) or not (e^.bop in [boAdd, boSub]) then
          exit;
        if valuesOf(e^.typ).sort <> sortInt then
          exit;
        l := plainText(e^.lhs);
        r := plainText(e^.rhs);
        if (l = '') or (r = '') then
          exit;
        if pos(' ', r) > 0 then
          r := '(' + r + ')';
        if e^.bop = boAdd then
          plainText := l + ' + ' + r
        else
          plainText := l + ' - ' + r;
      end;
  end;
end;

function isIntegerType(t: PType): boolean;
begin
  isIntegerType := false;
  if t <> nil then
    isIntegerType := getBase(t)^.kind = tyInteger;
end;

{ Is variable i a number that the search looks at? }
function counts(i: longint): boolean;
var
  v: PVerVar;
begin
  counts := false;
  v := varAt(i);
  if v^.isArray or v^.isLive or v^.isFreed or v^.isOwner or v^.isSole or
     v^.isCell or (v^.values.sort <> sortInt) or v^.values.isCharacter then
    exit;
  if v^.isLength then
    counts := true
  else if v^.field <> nil then
    counts := isIntegerType(v^.field^.fieldType)
  else
    counts := isIntegerType(v^.decl^.varType);
end;

{ Does loop write variable i? }
function changes(loop: PNode; i: longint): boolean;
begin
  changes := writes_(known_, loop, varAt(i)^.decl, varAt(i)^.part);
end;

{ What is written after a term to add offset. }
function offsetText(offset: int64): string;
begin
  if offset = 0 then
    offsetText := ''
  else if offset < 0 then
    offsetText := ' - ' + intToStr(-offset)
  else
    offsetText := ' + ' + intToStr(offset);
end;

{ The Pascal that has the value of term all through loop, or empty. }
function termText(const term: string; loop: PNode): string;
var
  n: int64;
  i: longint;
  op: char;
  a, b, text: string;
begin
  termText := '';
  if constantTerm(term, n) then
    exit(intToStr(n));
  for i := 0 to vars.count - 1 do
    if counts(i) then
      if (current(i) = term) and not changes(loop, i) then
        exit(shown(varAt(i)));
  if not operands(term, op, a, b) then
    exit;
  if ((op <> '+') and (op <> '-')) or (b = '') then
    exit;
  if not constantTerm(b, n) then
    exit;
  if n < 0 then
    exit;
  text := termText(a, loop);
  if text <> '' then
    termText := text + ' ' + op + ' ' + intToStr(n);
end;

{ c as it is now; empty if it cannot be said (or would add to the script). }
function claimOf(c: PCandidate): string;
var
  before, reads: int64;
  met: longint;
  l, r, selfWas: string;
  no: boolean;
begin
  claimOf := '';
  before := script.len;
  reads := readLen;
  selfWas := selfRef;
  met := vars.count;
  quiet := true;
  inClause := true;
  if c^.left <> nil then
    l := expr(c^.left)
  else
    l := current(c^.leftVar);
  if failed then
    r := ''
  else if c^.right <> nil then
    r := expr(c^.right)
  else if c^.rightVar >= 0 then
    r := current(c^.rightVar)
  else
    r := c^.term;
  quiet := false;
  inClause := false;
  no := failed;
  unknownWhy := '';
  if vars.count <> met then
    exit;
  { (what a field of an object is may be said, though) }
  if script.len <> before + (readLen - reads) then
  begin
    script.len := before;
    selfRef := selfWas;
    listInit(fieldReads);
    listInit(rangedReads);
    listInit(shownReads);
    exit;
  end;
  if no then
    exit;
  if c^.offset < 0 then
    r := app('-', r, intToStr(-c^.offset))
  else if c^.offset > 0 then
    r := app('+', r, intToStr(c^.offset));
  claimOf := app(c^.op, l, r);
end;

function newCandidate(const op: string; offset: int64): PCandidate;
var
  c: PCandidate;
begin
  new(c);
  c^.text := '';
  c^.op := op;
  c^.exact := true;
  c^.left := nil;
  c^.right := nil;
  c^.leftVar := -1;
  c^.rightVar := -1;
  c^.term := '';
  c^.offset := offset;
  newCandidate := c;
end;

{ The comparisons of numbers in e, a condition: those that are true when it is
  (negate: when it is not). weaken: as they are one step later. }
procedure compare(e: PNode; negate, weaken: boolean; var found: TPtrList);
var
  l, r: string;
  number: int64;
  fits, less, strict: boolean;
  joins: TBinaryOp;

  procedure add(const op: string; offset: int64);
  var
    c: PCandidate;
  begin
    c := newCandidate(op, offset);
    c^.left := e^.lhs;
    c^.right := e^.rhs;
    if fits then
      c^.text := l + ' ' + op + ' ' + intToStr(number + offset)
    else
      c^.text := l + ' ' + op + ' ' + r + offsetText(offset);
    listAdd(found, c);
  end;

begin
  while e^.kind = nkParen do
    e := e^.inner;
  if e^.kind <> nkBinary then
    exit;
  if e^.opDecl <> nil then
    exit;
  joins := boAnd;
  if negate then
    joins := boOr;
  if e^.bop = joins then
  begin
    compare(e^.lhs, negate, weaken, found);
    compare(e^.rhs, negate, weaken, found);
    exit;
  end;
  if not isIntegerType(e^.lhs^.typ) or not isIntegerType(e^.rhs^.typ) then
    exit;
  if (valuesOf(e^.lhs^.typ).sort <> sortInt) or
     (valuesOf(e^.rhs^.typ).sort <> sortInt) then
    exit;
  l := plainText(e^.lhs);
  r := plainText(e^.rhs);
  if (l = '') or (r = '') then
    exit;
  fits := constantTerm(r, number);
  if e^.bop in [boEq, boNe] then
  begin
    if (e^.bop = boEq) <> negate then
    begin
      if not weaken then
        add('=', 0);
      exit;
    end;
    add('<=', 0);
    add('>=', 0);
    exit;
  end;
  if not (e^.bop in [boLt, boLe, boGt, boGe]) then
    exit;
  less := e^.bop in [boLt, boLe];
  strict := e^.bop in [boLt, boGt];
  if negate then
  begin
    less := not less;
    strict := not strict;
  end;
  if strict and not weaken then
  begin
    if less then
      add('<', 0)
    else
      add('>', 0);
  end
  else if less then
    add('<=', ord(not strict and weaken))
  else
    add('>=', -ord(not strict and weaken));
end;

{ What constant was made equal to, or itself. }
function firstOf(const constant: string): string;
var
  is_: string;
  i, last: int64;
  k: longint;
begin
  firstOf := constant;
  is_ := #10 + '(assert (= ' + constant + ' ';
  i := script.len - length(is_);
  while i >= 0 do
  begin
    k := 0;
    while k < length(is_) do
    begin
      if script.data^[i + k] <> is_[k + 1] then
        break;
      k := k + 1;
    end;
    if k = length(is_) then
    begin
      i := i + k;
      last := i;
      while script.data^[last] <> #10 do
        last := last + 1;
      SetLength(is_, last - i - 2); { (not the two parentheses) }
      for k := 1 to length(is_) do
        is_[k] := script.data^[i + k - 1];
      exit(is_);
    end;
    i := i - 1;
  end;
end;

{ What may be an invariant of loop, which starts now: a number that it changes
  only grows, or only gets smaller; its condition, as it is a step later
  (until_: not cond); what the routine requires and ensures; two numbers change
  alike. counter: the variable of a for, which starts at from. }
procedure guess(loop, cond: PNode; until_: boolean; counter: longint;
                const from: string; down: boolean; var g: TGuesses);
var
  all, changed, saved, seen: TPtrList;
  i, k, n, line, col, fid: longint;
  text, here_, there: string;
  exact, known: boolean;
  c: PCandidate;
  ch, other: PChanged;
  said: PGuess;

  procedure pair(i: longint; const op: string; j: longint; const term: string;
                 offset: int64; const text: string; exact: boolean);
  var
    c: PCandidate;
  begin
    c := newCandidate(op, offset);
    c^.leftVar := i;
    c^.rightVar := j;
    c^.term := term;
    c^.text := shown(varAt(i)) + ' ' + op + ' ' + text;
    c^.exact := exact;
    listAdd(all, c);
  end;

  { (each pair twice: which of them is ahead is not known) }
  procedure alike(i: longint; const a: string; j: longint; const b: string);
  var
    x, y: int64;
    text: string;
  begin
    if not constantTerm(a, x) then
      exit;
    if not constantTerm(b, y) then
      exit;
    text := shown(varAt(j)) + offsetText(x - y);
    pair(i, '<=', j, '', x - y, text, true);
    pair(i, '>=', j, '', x - y, text, true);
  end;

begin
  listInit(g.list);
  g.first := guesses.count;
  if not haveKnown or quiet or failed or (path = 'false') or
     (quantified.count > 0) then
    exit;
  listInit(all);
  listInit(changed);
  for i := 0 to vars.count - 1 do
    if i <> counter then
      if counts(i) then
        if changes(loop, i) then
        begin
          new(ch);
          ch^.index := i;
          ch^.start := firstOf(current(i));
          listAdd(changed, ch);
        end;
  for k := 0 to changed.count - 1 do
  begin
    ch := PChanged(listGet(changed, k));
    i := ch^.index;
    text := termText(ch^.start, loop);
    exact := text <> '';
    if not exact and not isBlock and (current(i) = varAt(i)^.initial) and
       not varAt(i)^.isLength and
       (isParamDecl(varAt(i)^.decl) or (varAt(i)^.decl^.owner <> cur)) then
    begin
      text := 'old(' + shown(varAt(i)) + ')';
      exact := true;
    end;
    if (text <> '0') and (varAt(i)^.values.minValue <> 0) and
       not varAt(i)^.isLength then
      pair(i, '>=', -1, '0', 0, '0', true);
    if not exact then
      text := 'its value before the loop';
    if (text <> '0') or (varAt(i)^.values.minValue <> 0) then
      pair(i, '>=', -1, current(i), 0, text, exact);
    pair(i, '<=', -1, current(i), 0, text, exact);
  end;
  if cond <> nil then
    compare(cond, until_, not until_, all);
  for i := 0 to cur^.contracts.count - 1 do
    if not PContract(listGet(cur^.contracts, i))^.isModifies then
      compare(PContract(listGet(cur^.contracts, i))^.cond, false, false, all);
  if changed.count <= 5 then
    for k := 0 to changed.count - 1 do
    begin
      ch := PChanged(listGet(changed, k));
      if (counter >= 0) and not down then
        alike(ch^.index, ch^.start, counter, firstOf(from));
      for n := k + 1 to changed.count - 1 do
      begin
        other := PChanged(listGet(changed, n));
        alike(ch^.index, ch^.start, other^.index, other^.start);
      end;
    end;
  { those that can be said, and are about something that the loop changes }
  copyState(state, saved);
  listInit(seen);
  smPresumed(loop^.b, fid, line, col);
  for k := 0 to all.count - 1 do
  begin
    c := PCandidate(listGet(all, k));
    here_ := claimOf(c);
    for i := 0 to vars.count - 1 do
      if i = counter then
        setCurrent(i, '?')
      else if changes(loop, i) then
        setCurrent(i, '?');
    there := '';
    if here_ <> '' then
      there := claimOf(c);
    copyState(saved, state);
    if (here_ = '') or (there = '') or (here_ = there) then
      continue;
    known := false;
    for i := 0 to seen.count - 1 do
      if PStr(listGet(seen, i))^.text = there then
        known := true;
    if known then
      continue;
    listAdd(seen, newStr(there));
    new(said);
    said^.text := c^.text;
    said^.line := line;
    said^.exact := c^.exact;
    listAdd(guesses, said);
    listAdd(g.list, c);
  end;
end;

{ Says the guesses as they are now, as comments. where: 'asked' where each has
  to be proved, 'given' where an iteration can rely on it (see findInvariants
  in the runner). given: when they have to hold. }
procedure guessed(const g: TGuesses; const where, given: string);
var
  k: longint;
  claim: string;
begin
  if failed or (path = 'false') then
    exit;
  for k := 0 to g.list.count - 1 do
  begin
    claim := claimOf(PCandidate(listGet(g.list, k)));
    { (never so: what could be said at the start can be here. It is not kept
      then, and nothing is known from it.) }
    if claim = '' then
      if where = 'asked' then
        claim := 'false'
      else
        claim := 'true';
    bufAdd(script, '; guess ' + intToStr(g.first + k) + ' ' + where + ': ' +
                   implies(path, implies(given, claim)) + #10);
  end;
end;

{ The same in a for loop, with its counter i at counter. }
procedure guessedAt(const g: TGuesses; i: longint;
                    const counter, where, given: string);
var
  saved: string;
begin
  saved := current(i);
  setCurrent(i, counter);
  guessed(g, where, given);
  setCurrent(i, saved);
end;

{ while and repeat. The invariant is checked on entry and where the loop goes
  round again; between, everything the loop writes is anything the invariant
  allows. }
procedure conditionalLoop(s: PNode);
var
  isWhile, anyMeasure: boolean;
  cond, c: PNode;
  body, cs, measures, measureClauses, before, none: TPtrList;
  i, fid, line, col: longint;
  v, m, cv: string;
  out_: PFlow;
  loop: PLoop;
  start: int64;
  maybe_: TGuesses;
begin
  isWhile := s^.kind = nkWhile;
  if isWhile then
  begin
    cond := s^.cond;
    bodyStatements(s^.thenStmt, body);
  end
  else
  begin
    cond := s^.untilCond;
    listInit(body);
    for i := 0 to s^.stmts.count - 1 do
      listAdd(body, listGet(s^.stmts, i));
  end;
  clauses(body, cs);
  hasLoops := true;
  anyMeasure := false;
  for i := 0 to cs.count - 1 do
    if isMeasure(PNode(listGet(cs, i))) then
      anyMeasure := true;
  if not anyMeasure then
  begin
    smPresumed(s^.b, fid, line, col);
    mayNotEnd('a loop without decreases (line ' + intToStr(line) + ')');
  end;

  checkInvariants(cs, 'the invariant may not hold on entry');
  guess(s, cond, not isWhile, -1, '', false, maybe_);
  guessed(maybe_, 'asked', 'true');
  enter(s);
  copyState(state, before);
  forgetWritten(s, -1);
  start := script.len;
  for i := 0 to cs.count - 1 do
  begin
    c := PNode(listGet(cs, i));
    if not isMeasure(c) then
    begin
      v := clauseValue(c);
      assume(implies(path, v));
    end;
  end;
  listInit(none);
  chosen('loop', s^.b, before, none, start, -1);
  guessed(maybe_, 'given', 'true');

  out_ := flow;
  out_^.at := 'false';
  if isWhile then
  begin
    v := expr(cond);
    if failed then
      exit;
    cv := declare('cond', sortBool);
    assume(app('=', cv, v));
    out_ := flow;
    out_^.at := both(path, app1('not', cv));
    path := both(path, cv);
  end;

  { an iteration starts: the clauses are run }
  listInit(measures);
  listInit(measureClauses);
  for i := 0 to cs.count - 1 do
  begin
    c := PNode(listGet(cs, i));
    inClause := true;
    v := expr(clauseArg(c));
    inClause := false;
    if failed then
      exit;
    if not isMeasure(c) then
      continue;
    m := declare('measure', sortInt);
    assume(app('=', m, v));
    check(app('>=', m, '0'), 'decreases may be negative: the loop may not end',
          c^.b);
    listAdd(measures, newStr(m));
    listAdd(measureClauses, c);
  end;

  startLoop(s);
  for i := 0 to body.count - 1 do
    stmt(PNode(listGet(body, i)));
  loop := PLoop(listGet(loops, loops.count - 1));
  loops.count := loops.count - 1;
  if failed then
    exit;
  listAdd(loop^.continues, flow);
  join(loop^.continues);

  if not isWhile then
  begin
    v := expr(cond);
    if failed then
      exit;
    cv := declare('cond', sortBool);
    assume(app('=', cv, v));
    out_ := flow;
    out_^.at := both(path, cv);
    path := both(path, app1('not', cv));
  end;
  recording.count := recording.count - 1;

  { round again }
  checkInvariants(cs, 'the invariant may not be kept by the loop');
  guessed(maybe_, 'asked', 'true');
  for i := 0 to measures.count - 1 do
  begin
    c := PNode(listGet(measureClauses, i));
    v := clauseValue(c);
    check(app('<', v, PStr(listGet(measures, i))^.text),
          'decreases may not get smaller: the loop may not end', c^.b);
  end;
  listAdd(loop^.breaks, out_);
  join(loop^.breaks);
end;

{ The invariants of a for loop with its counter at counter: checked where
  given holds (message <> ''), or assumed. }
procedure forInvariants(const cs: TPtrList; d: PDecl;
                        const counter, given, message: string);
var
  i: longint;
  c: PNode;
  t: string;
begin
  for i := 0 to cs.count - 1 do
  begin
    c := PNode(listGet(cs, i));
    if isMeasure(c) then
      continue;
    quiet := true;
    inClause := true;
    listInit(bound);
    bind(bound, d, counter);
    t := expr(clauseArg(c));
    listInit(bound);
    quiet := false;
    inClause := false;
    if message <> '' then
      check(implies(given, t), message, c^.b)
    else
      assume(implies(path, t));
  end;
end;

{ for: the same, the counter one of the values between the bounds. After the
  last iteration, the state is the one it leaves. }
procedure forLoop(s: PNode);
var
  from, to_, a, b, runs, le, k, next: string;
  i, n: longint;
  d: PDecl;
  v, fromV, toV: TValues;
  body, cs, before, none: TPtrList;
  start: int64;
  skipped, done: PFlow;
  loop: PLoop;
  c: PNode;
  always: boolean;
  maybe_: TGuesses;
begin
  hasLoops := true;
  from := expr(s^.forInit);
  if failed then
    exit;
  to_ := expr(s^.forFinal);
  if failed then
    exit;
  i := target(s^.forVar);
  if i < 0 then
    exit;
  d := varAt(i)^.decl;
  v := varAt(i)^.values;
  fromV := valuesOf(s^.forInit^.typ);
  toV := valuesOf(s^.forFinal^.typ);
  if (v.sort <> sortInt) or (fromV.sort <> sortInt) or
     (toV.sort <> sortInt) then
  begin
    unsupported('a ''for'' loop over these values', s^.b);
    exit;
  end;
  mayModify(d, nil, s^.b);
  a := declare('from', sortInt);
  b := declare('to', sortInt);
  assume(app('=', a, from));
  assume(app('=', b, to_));
  if s^.isDownto then
    le := '>='
  else
    le := '<=';
  runs := declare('runs', sortBool);
  assume(app('=', runs, app(le, a, b)));

  skipped := flow;
  skipped^.at := both(path, app1('not', runs));
  path := both(path, runs);
  always := strictOn and partial(v);
  if exceeds(fromV, v) or always then
    check(within(a, v), 'value out of range', s^.forInit^.b);
  if exceeds(toV, v) or always then
    check(within(b, v), 'value out of range', s^.forFinal^.b);

  bodyStatements(s^.forBody, body);
  clauses(body, cs);

  forInvariants(cs, d, a, 'true', 'the invariant may not hold on entry');
  guess(s, nil, false, i, a, s^.isDownto, maybe_);
  guessedAt(maybe_, i, a, 'asked', 'true');
  enter(s);
  copyState(state, before);
  forgetWritten(s, i);
  k := declare(nameStr(d^.ident.name), sortInt);
  { (only where it runs: between bounds the wrong way round is nothing) }
  assume(implies(path, app('and', app(le, a, k), app(le, k, b))));
  setCurrent(i, k);
  start := script.len;
  forInvariants(cs, d, k, 'true', '');
  listInit(none);
  chosen('loop', s^.b, before, none, start, i);
  guessedAt(maybe_, i, k, 'given', 'true');
  for n := 0 to cs.count - 1 do { (run as an iteration starts) }
  begin
    c := PNode(listGet(cs, n));
    inClause := true;
    next := expr(clauseArg(c));
    inClause := false;
  end;

  startLoop(s);
  for n := 0 to body.count - 1 do
    stmt(PNode(listGet(body, n)));
  loop := PLoop(listGet(loops, loops.count - 1));
  loops.count := loops.count - 1;
  recording.count := recording.count - 1;
  if failed then
    exit;
  if (current(i) <> k) or (haveKnown and writes_(known_, s, d, 0)) then
  begin
    unsupported('a ''for'' loop whose body changes its counter', s^.b);
    exit;
  end;
  listAdd(loop^.continues, flow);
  join(loop^.continues);

  if s^.isDownto then
    next := app('-', k, '1')
  else
    next := app('+', k, '1');
  forInvariants(cs, d, next, app1('not', app('=', k, b)),
                'the invariant may not be kept by the loop');
  guessedAt(maybe_, i, next, 'asked', app1('not', app('=', k, b)));
  done := flow;
  done^.at := both(path, app('=', k, b));
  listAdd(loop^.breaks, done);
  listAdd(loop^.breaks, skipped);
  join(loop^.breaks);
  { (the counter is not to be relied on after the loop) }
  forget(i);
end;

{ Something in e, or around it, is unsupported: notes what else is in it. A
  part without a value of its own here (an array, an object) is looked at
  through its parts. }
procedure partsOf(e: PNode); forward;

procedure probe(e: PNode);
var
  v: string;
  t: TArrayTerm;
begin
  if e = nil then
    exit;
  if e^.kind = nkNameRef then
    if e^.refDecl <> nil then
      if e^.refDecl^.kind = dkType then
        exit; { (the class in TFoo.Create) }
  if e^.typ <> nil then
    if valuesOf(e^.typ).sort <> 0 then
    begin
      v := expr(e);
      if not failed then
        exit;
      note;
    end
    else if isText(e) then
    begin
      if stringTerm(e, t) then
        { (nothing in it is) };
      if not failed then
        exit;
      note;
    end;
  partsOf(e);
end;

procedure probeAll(const list: TPtrList);
var
  i: longint;
begin
  for i := 0 to list.count - 1 do
    probe(PNode(listGet(list, i)));
end;

procedure partsOf(e: PNode);
begin
  case e^.kind of
    nkParen, nkDeref: probe(e^.inner);
    nkUnary: probe(e^.operand);
    nkBinary:
      if e^.binConstRef = nil then
      begin
        probe(e^.lhs);
        probe(e^.rhs);
      end;
    nkCall: probeAll(e^.args);
    nkIndirectCall:
      begin
        partsOf(e^.calleeExpr); { (what is called has no value here) }
        probeAll(e^.args);
      end;
    nkFormatted:
      begin
        probe(e^.fmtValue);
        probe(e^.fmtWidth);
        probe(e^.fmtPrecision);
      end;
    nkTemplate: probeAll(e^.tmplParts);
    nkIndex:
      begin
        probe(e^.base);
        probe(e^.index);
      end;
    nkSlice:
      begin
        probe(e^.sliceBase);
        probe(e^.sliceLo);
        probe(e^.sliceHi);
      end;
    nkField: probe(e^.base);
    nkCondExpr:
      begin
        probe(e^.ceCond);
        probe(e^.ceThen);
        probe(e^.ceElse);
      end;
  else
  end;
end;

procedure stmtAll(const list: TPtrList);
var
  i: longint;
begin
  for i := 0 to list.count - 1 do
    stmt(PNode(listGet(list, i)));
end;

{ The statements of a loop, and its clauses. }
procedure loopParts(const list: TPtrList);
var
  i: longint;
  subs, cs: TPtrList;
  v: string;
begin
  subs := list;
  if list.count = 1 then
    bodyStatements(PNode(listGet(list, 0)), subs);
  clauses(subs, cs);
  for i := 0 to cs.count - 1 do
  begin
    v := clauseValue(PNode(listGet(cs, i)));
    if failed then
      note;
  end;
  startLoop(nil);
  stmtAll(subs);
  loops.count := loops.count - 1;
end;

{ The same for the statement s, where something is unsupported. }
procedure statementParts(s: PNode);
var
  i: longint;
  body: TPtrList;
begin
  listInit(body);
  case s^.kind of
    nkAssign:
      begin
        probe(s^.value);
        partsOf(s^.target); { (which is written, not read) }
      end;
    nkIf:
      begin
        probe(s^.cond);
        stmt(s^.thenStmt);
        stmt(s^.elseStmt);
      end;
    nkCase:
      begin
        probe(s^.selector);
        for i := 0 to s^.arms.count - 1 do
          stmt(PCaseArm(listGet(s^.arms, i))^.body);
        stmtAll(s^.elseBody);
      end;
    nkProcCall:
      if s^.asmBlock = nil then
        probeAll(s^.args);
    nkIndirectCallStmt: partsOf(s^.calleeExpr);
    nkWhile:
      begin
        probe(s^.cond);
        listAdd(body, s^.thenStmt);
        loopParts(body);
      end;
    nkRepeat:
      begin
        probe(s^.untilCond);
        loopParts(s^.stmts);
      end;
    nkFor:
      begin
        probe(s^.forInit);
        probe(s^.forFinal);
        listAdd(body, s^.forBody);
        loopParts(body);
      end;
    nkForIn:
      begin
        probe(s^.inColl);
        listAdd(body, s^.inBody);
        loopParts(body);
      end;
    nkLabeled: stmt(s^.lblBody);
    nkTry:
      begin
        stmtAll(s^.tryBody);
        for i := 0 to s^.handlers.count - 1 do
          stmt(PExceptHandler(listGet(s^.handlers, i))^.hBody);
        stmtAll(s^.partBody);
      end;
    nkRaise:
      if s^.raiseObj <> nil then
        partsOf(s^.raiseObj); { (the exception's arguments) }
    nkVarDecl: probe(s^.vdInit);
    nkDestructure: probe(s^.dsValue);
    nkScope: stmtAll(s^.scopeBody);
  else
    { (not with: what its names are is not known without it) }
  end;
end;

procedure encodeStatement(s: PNode); forward;

procedure stmt(s: PNode);
var
  i, outer, around, inTries: longint;
  before: PFlow;
begin
  listInit(cells); { (the one before is done with them) }
  if not collecting then
  begin
    encodeStatement(s);
    exit;
  end;
  if s = nil then
    exit;
  for i := seenStatements.count - 1 downto 0 do
    if listGet(seenStatements, i) = pointer(s) then
      exit;
  listAdd(seenStatements, s);
  outer := recording.count;
  around := loops.count;
  inTries := tries.count;
  before := flow;
  encodeStatement(s);
  if not failed then
    exit;
  note;
  recording.count := outer;
  loops.count := around;
  tries.count := inTries;
  path := before^.at;
  copyState(before^.now, state);
  statementParts(s);
  path := before^.at;
  copyState(before^.now, state);
end;

{ Evaluates e, whose value does not matter: what can fail in it is checked, and
  what it changes is forgotten. dest: the type of the parameter it is for, or nil
  for a value that is written as text. }
function evaluate(e: PNode; dest: PType): boolean;
var
  inner: PNode;
  from, v: TValues;
  term: string;
  i: longint;
  item: PSetElement;
  a: TArrayInfo;
  t: TArrayTerm;
  bad: boolean;
begin
  evaluate := false;
  inner := e;
  while inner^.kind = nkParen do
    inner := inner^.inner;
  if inner^.kind = nkFormatted then
  begin
    if evaluate(inner^.fmtValue, nil) then
      if evaluate(inner^.fmtWidth, nil) then
        if inner^.fmtPrecision = nil then
          evaluate := true
        else
          evaluate := evaluate(inner^.fmtPrecision, nil);
    exit;
  end;
  from := valuesOf(inner^.typ);
  v := from;
  if dest <> nil then
    v := valuesOf(dest);
  if (v.sort <> 0) and ((dest <> nil) or (v.sort <> sortPtr)) then
  begin
    term := expr(e);
    if not failed then
      term := convert(term, from, v, e^.b);
    exit(not failed);
  end;
  if (inner^.kind = nkSetCtor) and (dest <> nil) then
    if not isRecordOf(dest) then { (an array of const) }
    begin
      for i := 0 to inner^.setElems.count - 1 do
      begin
        item := PSetElement(listGet(inner^.setElems, i));
        if item^.hi <> nil then
        begin
          unsupported('this argument', e^.b);
          exit;
        end;
        if not evaluate(item^.lo, nil) then
          exit;
      end;
      exit(true);
    end;
  bad := v.sort = sortPtr;
  if dest <> nil then
    if not arrayOf(dest, a) then
      bad := true
    else if not a.isString then
      bad := true;
  if bad then
  begin
    if dest <> nil then
      unsupported('an argument of this type: ' + typeText(dest), e^.b)
    else
      unsupported('the text that a pointer points to', e^.b);
    exit;
  end;
  evaluate := stringValue(e, anyLength, t); { (cut to fit or not) }
end;

{ Write and WriteLn: the values are evaluated, and nothing that is followed
  changes. (An input or output error is another way to end.) }
procedure writeStatement(s: PNode);
var
  first, i: longint;
  inner: PNode;
  d: PDecl;
  t: PType;
begin
  first := 0;
  t := nil;
  if s^.args.count > 0 then
  begin
    inner := PNode(listGet(s^.args, 0));
    t := inner^.typ;
  end;
  if t <> nil then
    if t^.kind = tyFile then
    begin
      while inner^.kind = nkParen do
        inner := inner^.inner;
      d := nil;
      if inner^.kind = nkNameRef then
        if (inner^.refWith = nil) and (inner^.refDecl <> nil) then
          if inner^.refDecl^.kind = dkVar then
            d := inner^.refDecl;
      if not t^.isText then
      begin
        unsupported('writing to a file that is not a text file', s^.b);
        exit;
      end;
      if d = nil then { (a field cannot be a file) }
      begin
        unsupported('writing to this file: ' + exprText(inner), s^.b);
        exit;
      end;
      { (Output and the like have no place in a modifies clause) }
      if d^.ident.loc <> noLoc then
        mayModify(d, nil, s^.b);
      first := 1;
    end;
  for i := first to s^.args.count - 1 do
    if not evaluate(PNode(listGet(s^.args, i)), nil) then
      exit;
  trust('Write and WriteLn have no output error');
end;

{ TFoo.Create(...), of which only that it is an object is needed. False if e is
  something else. }
function newObject(e: PNode): boolean;
var
  none: TPtrList;
  loc: TLoc;
  args: TPtrList;
  written, f, p: PDecl;
  c: PContract;
  name: string;
  i: longint;
  lists: boolean;
begin
  newObject := false;
  while e^.kind = nkParen do
    e := e^.inner;
  loc := e^.b;
  listInit(args);
  if e^.kind = nkIndirectCall then
  begin
    args := e^.args;
    e := e^.calleeExpr;
  end;
  if e^.kind <> nkField then
    exit;
  if e^.base^.kind <> nkNameRef then
    exit;
  if e^.base^.refDecl = nil then
    exit;
  written := e^.fieldDecl;
  if (e^.base^.refDecl^.kind <> dkType) or (written = nil) then
    exit;
  if written^.kind <> dkRoutine then
    exit;
  if written^.methodKind <> mtConstructor then
    exit;
  newObject := true;
  f := written;
  if written^.canonical <> nil then
    f := written^.canonical;
  name := nameStr(written^.ident.spelling);
  lists := false;
  for i := 0 to f^.contracts.count - 1 do
  begin
    c := PContract(listGet(f^.contracts, i));
    if not c^.isModifies and not c^.isEnsures and not c^.isDecreases then
    begin
      unsupported('a constructor with a requires: ''' + name + '''', loc);
      exit;
    end;
    lists := lists or c^.isModifies;
  end;
  if args.count <> f^.params.count then
  begin
    unsupported('a call of ''' + name + '''', loc);
    exit;
  end;
  for i := 0 to args.count - 1 do
  begin
    p := PDecl(listGet(f^.params, i));
    if (p^.varKind = vkVarParam) or p^.isConstRef or p^.isOwned then
    begin
      unsupported('a var parameter of a constructor',
                  PNode(listGet(args, i))^.b);
      exit;
    end;
    if not evaluate(PNode(listGet(args, i)), p^.varType) then
      exit;
  end;
  if f^.objMethod <> obNone then
    exit; { (TObject's and Exception's own: they change nothing else) }
  calls(f);
  listInit(none);
  if not mayChange(f, name, onNone, true, loc, none) or not lists then
    exit;
  if countIn(relied, f) = 0 then
    listAdd(relied, f);
  trust('the contract of ' + name + ' holds, and it returns');
end;

{ The way ends here, or goes on in the other part of the try around it. }
procedure raiseStatement(s: PNode);
var
  v: string;
begin
  if s^.raiseAddr <> nil then
  begin
    unsupported('a ''raise'' at an address', s^.b);
    exit;
  end;
  if s^.raiseObj <> nil then
    if not newObject(s^.raiseObj) then
    begin
      if valuesOf(s^.raiseObj^.typ).sort <> sortPtr then
      begin
        unsupported('raising this: ' + exprText(s^.raiseObj), s^.raiseObj^.b);
        exit;
      end;
      v := expr(s^.raiseObj);
      if failed then
        exit;
      check(app1('not', app('=', v, '0')), '''raise'' of a nil object', s^.b);
    end;
  if failed then
    exit;
  leavesTry(flow);
  path := 'false';
end;

{ The routine ends here, after the finally parts around it. }
procedure leave(loc: TLoc);
var
  k: longint;
  f: PFlow;
begin
  for k := loops.count - 1 downto 0 do
    if PLoop(listGet(loops, k))^.isFinally then
    begin
      f := flow;
      f^.loc := loc;
      listAdd(PLoop(listGet(loops, k))^.exits, f);
      path := 'false';
      exit;
    end;
  ensures(loc);
  path := 'false';
end;

procedure resume(f: PFlow);
begin
  path := f^.at;
  copyState(f^.now, state);
end;

{ f goes on where a finally part ended (last). }
function after_(f, last: PFlow): PFlow;
var
  g: PFlow;
begin
  new(g);
  g^.loc := f^.loc;
  if f^.at = last^.at then
    g^.at := f^.at
  else
    g^.at := both(last^.at, f^.at);
  copyState(last^.now, g^.now);
  after_ := g;
end;

{ try: the other part starts where an exception left the try part (see
  mayRaise), and a finally part also where the try part ends or is left. }
procedure tryStatement(s: PNode);
var
  raised: PPtrList;
  left: PLoop;
  done, thrown, last, caught, f: PFlow;
  all: TPtrList;
  i, k: longint;
  h: PExceptHandler;
  on_: string;
begin
  for i := 0 to s^.handlers.count - 1 do
  begin
    h := PExceptHandler(listGet(s^.handlers, i));
    if h^.hVar <> nil then
      if isObjectOf(h^.hVar^.varType) then
      begin
        unsupported('an exception of a class without a constructor', h^.onLoc);
        exit;
      end;
  end;
  new(raised);
  listInit(raised^);
  listAdd(tries, raised);
  left := nil;
  if s^.isFinally then
  begin
    startLoop(s);
    left := PLoop(listGet(loops, loops.count - 1));
    left^.isFinally := true;
  end;
  stmtAll(s^.tryBody);
  if s^.isFinally then
    loops.count := loops.count - 1;
  tries.count := tries.count - 1;
  if failed then
    exit;
  done := flow;
  join(raised^);

  listInit(all);
  if s^.isFinally then
  begin
    thrown := flow;
    listAdd(all, thrown);
    listAdd(all, done);
    for i := 0 to left^.exits.count - 1 do
      listAdd(all, listGet(left^.exits, i));
    for i := 0 to left^.breaks.count - 1 do
      listAdd(all, listGet(left^.breaks, i));
    for i := 0 to left^.continues.count - 1 do
      listAdd(all, listGet(left^.continues, i));
    join(all);
    stmtAll(s^.partBody);
    if failed then
      exit;
    { each goes on where it was going }
    last := flow;
    leavesTry(after_(thrown, last));
    for i := 0 to left^.exits.count - 1 do
    begin
      f := after_(PFlow(listGet(left^.exits, i)), last);
      resume(f);
      if path <> 'false' then
        leave(f^.loc);
    end;
    for i := 0 to left^.breaks.count - 1 do
      listAdd(PLoop(listGet(loops, loops.count - 1))^.breaks,
              after_(PFlow(listGet(left^.breaks, i)), last));
    for i := 0 to left^.continues.count - 1 do
      listAdd(PLoop(listGet(loops, loops.count - 1))^.continues,
              after_(PFlow(listGet(left^.continues, i)), last));
    resume(after_(done, last));
    exit;
  end;

  { which handler it is, is not followed: any, or none of them }
  caught := flow;
  listAdd(all, done);
  for i := 0 to s^.handlers.count - 1 do
  begin
    h := PExceptHandler(listGet(s^.handlers, i));
    on_ := declare('on', sortBool);
    resume(caught);
    path := both(caught^.at, on_);
    caught^.at := both(caught^.at, app1('not', on_));
    if h^.hVar <> nil then
    begin
      k := variable(h^.hVar, h^.onLoc);
      if k < 0 then
        exit;
      forget(k);
      assume(implies(path, app1('not', app('=', current(k), '0'))));
    end;
    stmt(h^.hBody);
    if failed then
      exit;
    listAdd(all, flow);
  end;
  if (s^.handlers.count = 0) or (s^.tryElseLoc <> noLoc) then
  begin
    resume(caught);
    stmtAll(s^.partBody);
    if failed then
      exit;
    listAdd(all, flow);
  end
  else
    leavesTry(caught);
  join(all);
end;

procedure encodeStatement(s: PNode);
var
  i: longint;
  v, what: string;
  info: TArrayInfo;
begin
  if failed or (s = nil) then
    exit;
  case s^.kind of
    nkEmpty: ;
    nkCompound:
      for i := 0 to s^.stmts.count - 1 do
        stmt(PNode(listGet(s^.stmts, i)));
    nkAssign:
      if assignObject(s) then
        { (an object variable) }
      else if assignOwned(s) then
        { (an owned field) }
      else if arrayOf(s^.target^.typ, info) then
        assignArray(s)
      else if s^.target^.kind = nkIndex then
        assignElement(s)
      else if (s^.target^.typ <> nil) and (s^.target^.typ^.kind = tyRecord) then
        assignRecord(s)
      else
      begin
        { (the value first, as the compiled program does) }
        v := expr(s^.value);
        if failed then
          exit;
        i := target(s^.target);
        if i >= 0 then
          store(i, v, valuesOf(s^.value^.typ), s^.value^.b);
      end;
    nkIf: ifStatement(s);
    nkCase: caseStatement(s);
    nkProcCall: callProcedure(s);
    nkWhile, nkRepeat: conditionalLoop(s);
    nkFor: forLoop(s);
    nkRaise: raiseStatement(s);
    nkTry: tryStatement(s);
    nkIndirectCallStmt:
      if not freeObject(s) then
        if not callMethod(s) then
          unsupported('this statement: ' + stmtText(s), s^.b);
  else
    begin
      case s^.kind of
        nkWith: what := 'a ''with'' statement';
      else
        what := 'this statement: ' + stmtText(s);
      end;
      unsupported(what, s^.b);
    end;
  end;
end;

{ The same for the method cur: the object is one more thing that it is given.
  Its fields are what the entry looks at, so all that the proof takes for granted
  must be of them, and not of another object that they lead to. }
procedure methodElidability;
var
  i: longint;
  self_, p, f: PDecl;
  all_: PReach;
  refs, arrays, changes, isArray: boolean;
  name: string;
  v: TValues;
  a: TArrayInfo;
  bd: TOrdinalBounds;
  zero: boolean;
  fields: TPtrList;
begin
  self_ := cur^.selfVar;
  isArray := not isSelf(self_);
  if not isArray then
    isArray := (cur^.ownerClass^.classRecord <> nil) or
               (cur^.ownerClass^.classHelperFor <> nil);
  if isArray then
  begin
    keepChecks('it is not a method of an object');
    exit;
  end;
  if selfRef <> '' then
    keepChecks('it uses Self as a value');
  all_ := reachOf(cur);
  if not all_^.done or all_^.all_ or all_^.partly or all_^.partlyModified then
    keepChecks('it calls a routine that may change any field');
  { something else may be a dynamic array that it changes: elements that it gets
    by reference, but also a local variable that is the same array }
  refs := false;
  arrays := false;
  for i := 0 to cur^.params.count - 1 do
  begin
    p := PDecl(listGet(cur^.params, i));
    v := valuesOf(p^.varType);
    if (p^.varKind = vkVarParam) or p^.isOut or
       ((p^.varKind = vkConstParam) and (v.sort = 0) and
        (p^.varType^.kind <> tyAnsiString)) then
      refs := true;
  end;
  for i := 0 to vars.count - 1 do
    if varAt(i)^.isArray and varAt(i)^.info.isDyn and
       not isSelf(varAt(i)^.decl) then
      arrays := true;
  fields := self_^.varType^.classAllFields;
  for i := 0 to fields.count - 1 do
  begin
    f := PDecl(listGet(fields, i));
    changes := inDecls(all_^.modified, f);
    if not changes and not inDecls(all_^.named, f) then
      continue;
    name := 'the field ''' + nameStr(f^.ident.spelling) + '''';
    v := valuesOf(f^.fieldType);
    isArray := false;
    if v.sort = 0 then
      isArray := arrayOf(f^.fieldType, a);
    zero := true;
    if partial(v) then
    begin
      bd := getOrdinalBounds(f^.fieldType);
      zero := (bd.lo <= 0) and (bd.hi >= 0);
    end;
    if (v.sort = sortPtr) or ((v.sort = 0) and not isArray) then
      keepChecks(name + ' is of a type that cannot be checked')
    else if not zero then { (a new object has 0 there, until it is set) }
      keepChecks(name + ' is of a type without 0')
    else if isArray then
      if not a.isString and partial(a.elem) then
        keepChecks(name + ' is an array of a type with a range');
    if isArray then
      if a.isDyn then
      begin
        if changes then
          arrays := true;
        if f^.fieldType^.kind = tyOpenArray then
          keepChecks(name + ' is of a type that cannot be checked');
      end;
    listAdd(selfFields, f);
    if changes then
      listAdd(selfChanges, f);
  end;
  if refs and arrays then
    keepChecks('it changes a dynamic array, and gets a parameter by reference');
end;

{ Can the proofs of cur remove its checks? Only if all that they rest on can be
  checked where code that is not proved calls it: see the entry check in the
  code generator (emitProofEntry), which knows these kinds of parameters. }
procedure elidability;
var
  i: longint;
  p, d: PDecl;
  name: string;
  v: TValues;
  a: TArrayInfo;
  isRec, isArray: boolean;
  c: PContract;
begin
  if isBlock then
    keepChecks('it is not a routine');
  if (cur^.asyncType <> nil) or (cur^.iterType <> nil) or cur^.isVarArgs then
    keepChecks('it is not a plain routine');
  if (cur^.ownerClass <> nil) or identValid(cur^.methodClassName) then
    methodElidability;
  if cur^.parent <> nil then
    keepChecks('it is a nested routine');
  if objList.count > 0 then
    keepChecks('it uses objects');
  for i := 0 to cur^.params.count - 1 do
  begin
    p := PDecl(listGet(cur^.params, i));
    name := 'parameter ''' + nameStr(p^.ident.spelling) + '''';
    v := valuesOf(p^.varType);
    isRec := false;
    if isRecordOf(p^.varType) then
      isRec := plain(p^.varType);
    if v.sort = sortPtr then
      keepChecks(name + ' is of a type that cannot be checked')
    else if v.sort <> 0 then
    begin
      if p^.isOut and partial(v) then
        keepChecks(name + ' is ''out'' and of a type with a range');
    end
    else if isRec then
    begin
      if p^.isOut then
        keepChecks(name + ' is an ''out'' record');
    end
    else if p^.varType^.kind in [tyAnsiString, tyShortString] then
    begin
      { (the entry looks at the characters of the one, see emitEntryTexts, and
        at the length of the other) }
      if p^.isOut then
        keepChecks(name + ' is an ''out'' string');
    end
    else
    begin
      isArray := arrayOf(p^.varType, a);
      if isArray then
        isArray := not a.isDyn and not a.isString;
      if not isArray then
        keepChecks(name + ' is of a type that cannot be checked')
      else if p^.isOut then
        keepChecks(name + ' is an ''out'' array');
    end;
    if p^.isConstRef or p^.captured then
      keepChecks(name + ' can be reached by another name');
  end;
  for i := 0 to vars.count - 1 do
  begin
    d := varAt(i)^.decl;
    if varAt(i)^.isHeap or varAt(i)^.isCell then
    begin
      keepChecks('it uses the field ''' +
                 nameStr(varAt(i)^.field^.ident.spelling) + ''' of an object');
      continue;
    end;
    if (d^.owner = cur) and not isTypedConst(d) then
    begin
      if d^.captured then
        keepChecks('a nested routine uses its variables');
      continue;
    end;
    if isTypedConst(d) and (d^.owner <> nil) then
      keepChecks('it has the typed constant ''' + nameStr(d^.ident.spelling) +
                 ''' of its own')
    else if not isTypedConst(d) then
      keepChecks('it uses the variable ''' + nameStr(d^.ident.spelling) +
                 ''' of others')
    else if countIn(constants, d) = 0 then
      listAdd(constants, d);
  end;
  for i := 0 to cur^.contracts.count - 1 do
  begin
    c := PContract(listGet(cur^.contracts, i));
    if not c^.isEnsures and not c^.isModifies and not c^.isDecreases then
      if not overflowChecks(c^.loc) or wraps(c^.loc) or
         not checkEnabled(swRange, c^.loc, rangeOn) then
        keepChecks('a ''requires'' is where checks are off');
  end;
end;

procedure encodeRoutine;
var
  body: PBlock;
  i, k: longint;
  d: PDecl;
  c: PContract;
  cond: string;
  info: TArrayInfo;
  isArray: boolean;
  required: PContract; { (the last one) }
begin
  required := nil;
  body := cur^.body;
  d := cur;
  while d <> nil do
  begin
    if d^.isGeneric or d^.isTemplateMember or
       (d^.isLambda and not d^.lambdaDone) then
    begin
      { (Sema has not looked at it: nothing in it has a type) }
      unsupported('a generic routine, which has types only where it is used',
                  cur^.loc);
      exit;
    end;
    d := d^.parent;
  end;
  if (cur^.asyncType <> nil) or (cur^.iterType <> nil) then
  begin
    unsupported('an async routine or iterator', cur^.loc);
    if stops then
      exit;
  end;
  for i := 0 to cur^.params.count - 1 do
  begin
    d := PDecl(listGet(cur^.params, i));
    if d^.varKind = vkVarParam then
      hasVarParams := true;
    isArray := arrayOf(d^.varType, info);
    if (isArray or isRecordOf(d^.varType)) and (d^.varKind = vkConstParam) then
      hasRefArrays := true;
    { (those of other types are reported where they are used) }
    if d^.isOwned then
      continue;
    if (valuesOf(d^.varType).sort <> 0) or isArray or isRecordOf(d^.varType) then
      meet(d, cur^.loc);
  end;
  for i := 0 to preload.count - 1 do
    meet(PDecl(listGet(preload, i)), cur^.loc);
  if collecting and failed then
    note;
  { locals with an initial value (of a program: see startOf) }
  if not isBlock then
  for i := 0 to body^.decls.count - 1 do
  begin
    d := PDecl(listGet(body^.decls, i));
    if (d^.kind <> dkVar) or (d^.init = nil) or not d^.isInitVar then
      continue;
    k := variable(d, d^.loc);
    if k < 0 then
    begin
      if stops then
        exit;
      continue;
    end;
    if d^.initValue.kind <> ckOrdinal then
    begin
      unsupported('this initial value', d^.loc);
      if stops then
        exit;
      continue;
    end;
    if varAt(k)^.values.sort <> sortBool then
      assign(k, num(d^.initValue.intVal))
    else if d^.initValue.intVal <> 0 then
      assign(k, 'true')
    else
      assign(k, 'false');
  end;
  for i := 0 to cur^.contracts.count - 1 do
  begin
    c := PContract(listGet(cur^.contracts, i));
    if c^.isModifies and scouting then
      if c^.cond^.kind = nkField then
        addDecl(mine.named, modified(c));
    if c^.isEnsures or c^.isModifies or c^.isDecreases then
      continue;
    inClause := true;
    cond := expr(c^.cond);
    inClause := false;
    if stops then
      exit;
    assume(implies(path, cond));
    required := c;
  end;
  if counting[1] or counting[2] or counting[3] or counting[4] then { (the entry cannot check it) }
    keepChecks('a ''requires'' has a ''permutation''');
  if required <> nil then
    reach('requires', required^.loc);
  for i := 0 to cur^.contracts.count - 1 do
  begin
    c := PContract(listGet(cur^.contracts, i));
    if not c^.isDecreases then
      continue;
    inClause := true;
    cond := expr(c^.cond);
    inClause := false;
    if stops then
      exit;
    measure := declare('measure', sortInt);
    assume(app('=', measure, cond));
  end;
  stmt(body^.body);
  if (path <> 'false') or collecting then
    ensures(body^.body^.e - 3);
  if strictOn then
    elidability;
  if failed or collecting then
    exit;
  if noEnd = '' then
    for i := 0 to callees.count - 1 do
    begin
      d := PDecl(listGet(callees, i));
      if (d <> cur) and not inDecls(measured, d) and comesBack(d) then
      begin
        mayNotEnd('a recursive call through ''' + nameStr(d^.ident.spelling) +
                  '''');
        break;
      end;
    end;
end;

function feed(h: int64; const s: string): int64;
var
  i: longint;
begin
  {$Q-}{$R-}
  for i := 1 to length(s) do
    h := (h xor int64(ord(s[i]))) * 1099511628211;
  h := (h xor 10) * 1099511628211;
  {$Q+}{$R+}
  feed := h;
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

function isTold(const l: string): boolean;
begin
  isTold := (l <> '') and (copy(l, 1, 1) <> ';') and
            (copy(l, 1, 7) <> '(echo "');
end;

{ A name for all that the solver is told and asked by the script at start of
  text: two hashes of it without the comments and the messages. }
function scriptHash(const text: TBuf; start: int64): string;
var
  h1, h2, i, k: int64;
  l: string;
begin
  h1 := firstSeed;
  h2 := secondSeed;
  i := start;
  while i < text.len do
  begin
    k := i;
    while bufCharAt(text, k) <> #10 do { (every line has its end) }
      k := k + 1;
    setLength(l, k - i);
    for k := i to i + length(l) - 1 do
      l[k - i + 1] := bufCharAt(text, k);
    if isTold(l) then
    begin
      h1 := feed(h1, l);
      h2 := feed(h2, l);
    end;
    i := i + length(l) + 1;
  end;
  scriptHash := hex16(h1) + hex16(h2);
end;

function elisionHeader: string;
begin
  elisionHeader := 'p3 elision 1 ' + p3Version;
end;

procedure findElidable(const encoded: TPtrList; var proved: TIntMap);
var
  i, k, n, m: longint;
  r, called: PEncoded;
  c, d: PDecl;
  changed, found: boolean;
  loses: TPtrList;
begin
  for i := 0 to encoded.count - 1 do
  begin
    r := PEncoded(listGet(encoded, i));
    if r^.keeps = '' then
      if not mapHas(proved, intern(r^.hash)^.id) then
        r^.keeps := 'it is not proved as it is now';
  end;
  changed := true;
  while changed do
  begin
    changed := false;
    for i := 0 to encoded.count - 1 do
    begin
      r := PEncoded(listGet(encoded, i));
      for k := 0 to r^.callees.count - 1 do
      begin
        if r^.keeps <> '' then
          break;
        c := PDecl(listGet(r^.callees, k));
        called := nil;
        for n := 0 to encoded.count - 1 do
          if PEncoded(listGet(encoded, n))^.decl = c then
            called := PEncoded(listGet(encoded, n));
        if called <> nil then
          if called^.keeps <> '' then
            called := nil;
        if called = nil then
        begin
          r^.keeps := 'it calls ''' + nameStr(c^.ident.spelling) +
                      ''', which keeps its checks';
          changed := true;
          break;
        end;
        for m := 0 to called^.constants.count - 1 do
        begin
          d := PDecl(listGet(called^.constants, m));
          if countIn(r^.constants, d) = 0 then
          begin
            listAdd(r^.constants, d);
            changed := true;
          end;
        end;
      end;
    end;
  end;
  { an entry is worth it for a routine that loses a check, or calls one that
    does: another stays as it is (and its requires as they are switched) }
  listInit(loses);
  changed := true;
  while changed do
  begin
    changed := false;
    for i := 0 to encoded.count - 1 do
    begin
      r := PEncoded(listGet(encoded, i));
      if (r^.keeps <> '') or (countIn(loses, r^.decl) > 0) then
        continue;
      found := r^.checks.count > 0;
      for k := 0 to r^.callees.count - 1 do
        if countIn(loses, listGet(r^.callees, k)) > 0 then
          found := true;
      if found then
      begin
        listAdd(loses, r^.decl);
        changed := true;
      end;
    end;
  end;
  for i := 0 to encoded.count - 1 do
  begin
    r := PEncoded(listGet(encoded, i));
    if (r^.keeps = '') and (countIn(loses, r^.decl) = 0) then
      r^.keeps := 'it has none to remove';
  end;
  listFree(loses);
end;

{ The name of a routine, Class.Method for methods. }
function routineName(written: PDecl): string;
begin
  routineName := nameStr(written^.ident.spelling);
  if identValid(written^.methodClassName) then
    routineName := nameStr(written^.methodClassName.spelling) + '.' +
                   nameStr(written^.ident.spelling);
end;

{ The routine that d is, if it has a body, or nil. }
function withBody(d: PDecl): PDecl;
begin
  withBody := nil;
  if d^.kind <> dkRoutine then
    exit;
  if d^.canonical <> nil then
    d := d^.canonical;
  if not d^.isExternal and (d^.body <> nil) then
    withBody := d;
end;

{ Notes in here the routines that `routines` will encode. }
procedure findRoutines(const decls: TPtrList);
var
  i: longint;
  written, f: PDecl;
  h: PHere;
begin
  for i := 0 to decls.count - 1 do
  begin
    written := PDecl(listGet(decls, i));
    f := withBody(written);
    if f = nil then
      continue;
    if hereAs(f) <> nil then
      continue;
    new(h);
    h^.decl := f;
    h^.name := routineName(written) + ' (line ' +
               intToStr(locLine(written^.loc)) + ')';
    listAdd(here, h);
    findRoutines(f^.body^.decls);
  end;
end;

procedure addRoutine(var outText: TBuf; written, f: PDecl;
                     var encoded: TPtrList);
var
  name, kind: string;
  i: longint;
  start: int64;
  r: PEncoded;
  g: PGuess;

  procedure encode;
  begin
    freshState;
    encodeRoutine;
  end;

  procedure again;
  var
    k: longint;
  begin
    listInit(preload);
    for k := 0 to vars.count - 1 do
      listAdd(preload, varAt(k)^.decl);
    copyState(writes, keptBefore); { (a copy of the list) }
    bufFree(script);
    encode;
  end;

  { The routine is unknown: finds all the reasons, by encoding it again as far
    as what is unsupported lets it. Only the reasons are kept. }
  procedure collect;
  var
    first: string;
    time, k: longint;
    keeps: string;
  begin
    first := unknownWhy;
    keeps := notElidable;
    listInit(reasons);
    collecting := true;
    listInit(preload);
    listInit(keptBefore);
    haveKnown := false;
    bufFree(script);
    encode;
    time := 1;
    while hasLoops or ((time = 1) and changesAll) do
    begin
      if time = 3 then
        break;
      if time = 2 then
      begin
        copyState(writes, known_);
        haveKnown := true;
      end;
      again;
      time := time + 1;
    end;
    collecting := false;
    unknownWhy := first;
    notElidable := keeps;
    bufAdd(outText, '; unknown: ' + first + #10);
    for k := 0 to reasons.count - 1 do
      if PReason(listGet(reasons, k))^.text <> first then
        bufAdd(outText, '; also: ' + PReason(listGet(reasons, k))^.text + #10);
  end;

begin
  name := hereAs(f)^.name;
  cur := f;
  listInit(preload);
  listInit(keptBefore);
  haveKnown := false;
  encode;
  { a call that changes anything, and a loop, need what is met later: encode
    again, knowing it }
  if (changesAll or hasLoops) and not failed then
  begin
    again;
    if hasLoops and not failed then
    begin
      copyState(writes, known_); { (a copy of the list) }
      haveKnown := true;
      again;
    end;
  end;
  start := outText.len;
  bufAdd(outText, '; routine ' + name + #10);
  for i := 0 to f^.attrs.count - 1 do
    if nameStr(PAttribute(listGet(f^.attrs, i))^.name.name) = 'verified' then
    begin
      bufAdd(outText, '; must be proved' + #10);
      break;
    end;
  new(r);
  if strictOn and not isBlock then
  begin
    r^.decl := f;
    r^.name := routineName(written);
    r^.hash := '';
    r^.keeps := notElidable;
    r^.callees := callees;
    r^.constants := constants;
    r^.fields := selfFields;
    r^.changes := selfChanges;
    r^.checks := checkKeys;
    listAdd(encoded, r);
  end;
  if failed then
  begin
    r^.keeps := unknownWhy;
    collect;
    bufFree(script);
    exit;
  end;
  if noEnd <> '' then
    bufAdd(outText, '; ends: ' + noEnd + #10)
  else if hasLoops or (measured.count > 0) then
    bufAdd(outText, '; ends: yes' + #10);
  bufAdd(outText, '; assumes: parameters and globals start with values of ' +
                  'their types' + #10);
  if hasVarParams then
    bufAdd(outText, '; assumes: var parameters are different variables' + #10);
  if hasRefArrays then
    bufAdd(outText, '; assumes: what is passed by reference does not change ' +
                    'while the routine runs' + #10);
  if usesNonLocals then
    bufAdd(outText, '; assumes: no other thread changes globals' + #10);
  if usesSelf then
    bufAdd(outText, '; assumes: Self is an object that no call frees and no ' +
                    'other thread changes' + #10);
  if usesObjects then
  begin
    bufAdd(outText, '; assumes: an object that is not nil is not a freed one, ' +
                    'its fields hold values of their types, and no other ' +
                    'thread changes them' + #10);
    if hasVarParams then
      bufAdd(outText, '; assumes: var parameters are not fields of the objects ' +
                      'that are used' + #10);
  end;
  for i := 0 to trusted.count - 1 do
    bufAdd(outText, '; assumes: ' + PStr(listGet(trusted, i))^.text + #10);
  for i := 0 to relied.count - 1 do
    if hereAs(PDecl(listGet(relied, i))) <> nil then
      bufAdd(outText, '; rests on: ' +
                      hereAs(PDecl(listGet(relied, i)))^.name + #10);
  if strictOn and (notElidable <> '') then
    bufAdd(outText, '; keeps its checks: ' + notElidable + #10);
  for i := 0 to guesses.count - 1 do
  begin
    g := PGuess(listGet(guesses, i));
    if g^.exact then
      kind := ' is '
    else
      kind := ' says ';
    bufAdd(outText, '; guess ' + intToStr(i) + kind + intToStr(g^.line) + ': ' +
                    g^.text + #10);
  end;
  bufAdd(outText, '(reset)' + #10 +
    '(set-option :produce-models true)' + #10 +
    '(set-logic ALL)' + #10 +
    '(define-fun pas_div ((a Int) (b Int)) Int' + #10 +
    '  (ite (>= a 0) (div a b) (- (div (- a) b))))' + #10 +
    '(define-fun pas_mod ((a Int) (b Int)) Int (- a (* b (pas_div a b))))' +
    #10);
  if usesPtr then { (a pointer or an object: see sortPtr) }
    bufAdd(outText, '(define-sort Ptr () Int)' + #10);
  bufAddChars(outText, script.data, 0, script.len);
  bufFree(script);
  if strictOn then
    r^.hash := scriptHash(outText, start);
end;

procedure routines(var outText: TBuf; const decls: TPtrList;
                   var seen, encoded: TPtrList);
var
  i, k: longint;
  written, f: PDecl;
  done: boolean;
begin
  for i := 0 to decls.count - 1 do
  begin
    written := PDecl(listGet(decls, i));
    f := withBody(written);
    if f = nil then
      continue;
    done := false;
    for k := 0 to seen.count - 1 do
      if listGet(seen, k) = pointer(f) then
        done := true;
    if done then
      continue;
    listAdd(seen, f);
    addRoutine(outText, written, f, encoded);
    routines(outText, f^.body^.decls, seen, encoded);
  end;
end;

{ Notes the variables that decls declares as those of the program's statements,
  or the unit's. }
procedure ownDecls(const decls: TPtrList);
var
  i: longint;
  d: PDecl;
begin
  for i := 0 to decls.count - 1 do
  begin
    d := PDecl(listGet(decls, i));
    if d^.kind = dkVar then
      listAdd(owned, d)
    else if d^.kind = dkRoutine then
    begin
      if d^.classInit <> ciNone then
        fromZero := false;
      if d^.canonical <> nil then
        if d^.canonical^.classInit <> ciNone then
          fromZero := false;
    end;
  end;
end;

{ The statements of the program or of a unit's initialization, with the
  variables in owned: encoded as a routine without parameters. A unit that uses
  this one can have called it before its initialization runs, and a class
  constructor runs before the program: then fromZero is false, as nothing is
  known of what the variables hold. }
procedure statements(var outText: TBuf; const name: string; body: PNode;
                     var encoded: TPtrList);
var
  i: longint;
  any: boolean;
  id: TIdent;
  f: PDecl;
  h: PHere;
begin
  if body = nil then
    exit;
  any := false;
  for i := 0 to body^.stmts.count - 1 do
    if PNode(listGet(body^.stmts, i))^.kind <> nkEmpty then
      any := true;
  if not any then
    exit;
  id.name := intern(name);
  id.spelling := id.name;
  id.loc := body^.b;
  f := newDecl(dkRoutine, id, body^.b);
  f^.body := PBlock(arenaAlloc(sizeof(TBlock)));
  f^.body^.body := body;
  new(h);
  h^.decl := f;
  h^.name := name + ' (line ' + intToStr(locLine(body^.b)) + ')';
  listAdd(here, h);
  isBlock := true;
  addRoutine(outText, f, f, encoded);
  isBlock := false;
end;

procedure emitSmtLib(var outText: TBuf; root: PDecl; isoMode,
                     overflowDefault, rangeDefault, checksOnly, strict: boolean;
                     var encoded: TPtrList);
var
  seen: TPtrList;
  i: longint;
begin
  isoModulo := isoMode;
  overflowOn := overflowDefault;
  rangeOn := rangeDefault;
  strictOn := strict;
  noEnsures := checksOnly;
  listInit(seen);
  listInit(here);
  listInit(owned);
  listInit(reaches);
  listInit(hidden);
  listInit(objectFields);
  scouting := false;
  isBlock := false;
  fromZero := root^.kind = dkProgram;
  if root^.kind = dkProgram then
  begin
    ownDecls(root^.progBlock^.decls);
    copyState(owned, hidden);
    findRoutines(root^.progBlock^.decls);
    routines(outText, root^.progBlock^.decls, seen, encoded);
    statements(outText, '(main program)', root^.progBlock^.body, encoded);
  end
  else
  begin
    if root^.iface <> nil then
    begin
      ownDecls(root^.iface^.decls);
      findRoutines(root^.iface^.decls);
    end;
    if root^.impl <> nil then
    begin
      ownDecls(root^.impl^.decls);
      for i := 0 to root^.impl^.decls.count - 1 do
        if PDecl(listGet(root^.impl^.decls, i))^.kind = dkVar then
          listAdd(hidden, listGet(root^.impl^.decls, i));
      findRoutines(root^.impl^.decls);
    end;
    if root^.iface <> nil then
      routines(outText, root^.iface^.decls, seen, encoded);
    if root^.impl <> nil then
    begin
      routines(outText, root^.impl^.decls, seen, encoded);
      statements(outText, '(unit initialization)', root^.impl^.body, encoded);
    end;
  end;
end;

end.
