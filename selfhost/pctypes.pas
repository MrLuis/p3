{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pctypes;
{$H+} { strings of any length (DIALECT.md section 2) }
{ Semantic types of the self-hosted compiler: the predeclared types and the
  type constructors (the C++ ASTContext), and the predicates, bounds and
  names of src/ast/Type.cpp. TType itself is declared in pcast. }

interface

uses pcsys, pcutil, pcdiag, pcast;

type
  TOrdinalBounds = record
    lo, hi: int64;
  end;

var
  { predeclared types (singletons) }
  tyErrorT, tyIntegerT, tyInt64T, tyCardinalT, tyByteT, tyWordT,
  tyShortIntT, tySmallIntT, tyRealT, tySingleT, tyBooleanT, tyCharT, tyNilT,
  tyEmptySetT, tyTextT, tyUntypedPointerT: PType;
  { unsigned 64-bit (FPC's qword): values are kept as their 64 bits (in
    an int64), so code that compares or prints them reads them unsigned
    (see isQWord) }
  tyQWordT: PType;
  { the type of untyped parameters (var x; const x): usable only through
    typecasts, @, and as arguments for untyped parameters }
  tyUntypedT: PType;
  { widechar (and unicodechar): a 16-bit character code }
  tyWideCharT: PType;

procedure initTypes;
function newType(kind: TTypeKind): PType;
function newIntegerType(bits: longint; signed: boolean; const name: string): PType;
function newRealType(bits: longint; const name: string): PType;
function isSingle(t: PType): boolean;
function newEnumType: PType;
{ Adds the constant c to the enumeration t's values. }
procedure addEnumValue(t: PType; c: PDecl);
{ The number of the enumeration t's i-th value. }
function enumNumber(t: PType; i: longint): int64;
{ The (first) value of the enumeration t whose number is v, or nil. }
function enumValueOf(t: PType; v: int64): PDecl;
{ The least number of a value of the enumeration t from v up; enumHi + 1 if
  there is none. }
function enumNumberFrom(t: PType; v: int64): int64;
{ Is some number of t, an enumeration or a subrange of one, no value's? }
function enumHasGaps(t: PType): boolean;
function newSubrangeType(host: PType; lo, hi: int64): PType;
function newArrayType(index, element: PType; packed_: boolean): PType;
function newRecordType(fl: PFieldList; const all: TPtrList; packed_: boolean): PType;
function newPointerType(pointee: PType): PType;
function newTypedAddrPointerType(pointee: PType): PType;
function newSetType(element: PType): PType;

{ vector[N] of T (p3's own, like async: not reserved) }
function newVectorType(element: PType; count: int64): PType;
{ vector[*] of T (SVE): count is the least lanes }
function newScalableVectorType(element: PType; count: int64): PType;
function newFileType(element: PType): PType;
function newRoutineType(const params: TPtrList; result_: PType;
                        cdecl_: boolean): PType;
{ A class (objfpc), not defined yet: defineClass fills it in. }
function newClassType: PType;
function newClassRefType(c: PType): PType;
function newInterfaceType: PType;
procedure defineInterface(t, parentIntf: PType; const methods, allMethods: TPtrList;
                          module: pointer);
{ is interface i a or a descendant of a? }
function interfaceInheritsFrom(i, a: PType): boolean;
{ the interface implementation of class c for interface i, or nil }
function findInterface(c, i: PType): PInterfaceImpl;
procedure defineClass(t, parentClass: PType; const members, allFields,
                      vtable: TPtrList; module: pointer);
{ shared by element / length (all short string types are compatible) }
function setConstructorType(element: PType): PType;
function stringLiteralType(len: int64): PType;
function shortStringType(maxLen: longint): PType;
function ansiStringType: PType;
{ AnsiString, or the string type with the code page n: one type for each,
  however often it is declared. }
function codePageStringType(n: longint): PType;
{ Does the type t, an ansistring, say which code page its characters have? }
function hasCodePage(t: PType): boolean;
function openArrayType(element: PType): PType;
function spanType(element: PType; readOnly: boolean): PType;
function dynArrayType(element: PType): PType;
{ async T (result nil: async), one for each; TCancelToken }
function taskType(result_: PType): PType;
function iteratorType(element: PType; isAsync: boolean): PType;
function tokenType: PType;
{ The type of a method pointer: procedure ... of object. }
function newMethodPointerType(const params: TPtrList; result_: PType; cdecl_: boolean): PType;

{ The first name given to t in a type declaration. }
procedure setDeclName(t: PType; name: PName);
{ integer, real, boolean, char, nil and the error type: never renamed }
function isBuiltinType(t: PType): boolean;

function isOrdinal(t: PType): boolean;
{ The bits an ordinal type t takes in a bitpacked record or array, as in
  Free Pascal: an integer type's size, 1 for boolean, 8 for char, enough for
  the largest value of an enumeration or a subrange (two's complement for a
  subrange with negative values). }
function bitPackedWidth(t: PType): longint;
{ Are values of ordinal type t sign-extended from bitPackedWidth bits? }
function bitPackedSigned(t: PType): boolean;
{ a bitpacked array of ordinals: its elements take bitPackedWidth bits
  each, without addresses }
function hasBitElements(t: PType): boolean;
{ Is e (checked) an ordinal field or element of a bitpacked record or array
  (Free Pascal): a part of a byte, assignable but without an address? }
function isBitPackedComponent(e: PNode): boolean;
function isSimple(t: PType): boolean;
function isValidResultType(t: PType): boolean;
{ A reference to procedural type (objfpc)? }
function isClosureType(t: PType): boolean;
function isStructured(t: PType): boolean;
function getBase(t: PType): PType;
function isIntegerLike(t: PType): boolean;
function isSignedIntegerLike(t: PType): boolean;
function isNumeric(t: PType): boolean;
{ char or widechar, after stripping subranges }
function isCharLike(t: PType): boolean;
function isStringType(t: PType): boolean;
function getStringLength(t: PType): int64;
function isStringish(t: PType): boolean;
{ An ansistring, or a string constant of more than 255 characters: a short
  string cannot hold it, so what is made from it is an ansistring. }
function isLongString(t: PType): boolean;
function isTextFile(t: PType): boolean;
function isEmptySet(t: PType): boolean;
{ The bits a value of set type t takes (bit i is member i): 32 when the
  element type's values are at most 31 (as in Free Pascal, and for the
  empty set), 64 when at most 63, else 256. }
function setStorageBits(t: PType): longint;
function isUntypedPointer(t: PType): boolean;
function containsFile(t: PType): boolean;
function containsSpan(t: PType): boolean;
{ a scalable vector, or an array or record holding one }
function containsScalable(t: PType): boolean;
{ Is t, or does it contain, a procedural type? }
function containsRoutineType(t: PType): boolean;
{ Is t, or does it contain, a COM interface (reference counted)? }
function isManaged(t: PType): boolean;
{ A procedure or function ... of object? }
function isMethodPointer(t: PType): boolean;
{ Is t, or does it contain, a COM interface? }
{ Has record t a management operator (Finalize, AddRef or Copy)? }
function hasManagementOp(t: PType): boolean;
{ A type with a C equivalent, for external routines. }
function isCType(t: PType): boolean;
{ A record a C routine can take or return by value (a plain struct). }
function isCRecord(t: PType): boolean;
{ True if t is, or holds (as a field, or an element of an array or
  dynamic array), a record with a management operator. }
function containsManagementOp(t: PType): boolean;
{ True if assigning a value of type t calls a Copy operator: t is a
  record with one, or has fields or array elements that do (not through a
  record with AddRef and no Copy, which is copied as a whole, or through a
  dynamic array, whose assignment copies no elements). }
function containsCopyOp(t: PType): boolean;
{ True if t is a record with an owned field, or holds one (as a field, or an
  element of a static array): a value that owns objects, not copied. }
function containsOwned(t: PType): boolean;
function containsMoveOnly(t: PType): boolean;
function containsInterface(t: PType): boolean;
function findField(rec: PType; name: PName): PDecl;
{ Class members (objfpc): declared in class c itself; in c or its nearest
  ancestor declaring it (owner receives that class); is c a or a
  descendant of a? }
function findOwnMember(c: PType; name: PName): PDecl;
function findMember(c: PType; name: PName; var owner: PType): PDecl;
function inheritsFrom(c, a: PType): boolean;
function getOrdinalBounds(t: PType): TOrdinalBounds;
{ The largest alignment of record t's fields: 1 for a packed record, N
  under $packrecords N (as in Free Pascal); 0: the natural (C) layout. }
function fieldAlignment(t: PType): longint;
{ Is t qword (unsigned 64-bit), not a subrange of it? getOrdinalBounds
  gives it 0..high(int64): callers that need its whole range test this. }
function isQWord(t: PType): boolean;
{ All integer types count as one host (Turbo/FPC). }
function haveSameOrdinalHost(a, b: PType): boolean;
{ Do L and R compare as short strings (Turbo/FPC)? }
function needsStringCompare(l, r: PType): boolean;

{ Type::getName, appended to b. }
procedure bufAddTypeName(var b: TBuf; t: PType);
{ A value of ordinal type t as in diagnostics: 'c', chr(n), true, red, 42. }
procedure bufAddOrdinal(var b: TBuf; t: PType; v: int64);

implementation

var
  nextTypeId: longint;
  setTypes, stringLitTypes, shortStringTypes: TIntMap;
  ansiStringTypes: TIntMap;
  openArrayTypes, dynArrayTypes: TPtrList; { one for each element type }
  spanTypes: TPtrList; { one for each (element, readOnly) }
  taskTypes: TPtrList; { one for each result type }
  iterTypes: TPtrList; { one for each element type }
  theToken: PType;

function newType(kind: TTypeKind): PType;
var
  t: PType;
begin
  t := PType(arenaAlloc(sizeof(TType)));
  t^.kind := kind;
  nextTypeId := nextTypeId + 1;
  t^.id := nextTypeId;
  t^.declName := nil;
  newType := t;
end;

function newIntegerType(bits: longint; signed: boolean; const name: string): PType;
var
  t: PType;
begin
  t := newType(tyInteger);
  t^.bits := bits;
  t^.isSigned := signed;
  t^.intName := intern(name);
  newIntegerType := t;
end;

function newRealType(bits: longint; const name: string): PType;
var
  t: PType;
begin
  t := newType(tyReal);
  t^.realBits := bits;
  t^.realName := intern(name);
  newRealType := t;
end;

function isSingle(t: PType): boolean;
begin
  isSingle := (t <> nil) and (t^.kind = tyReal) and (t^.realBits = 32);
end;

function newEnumType: PType;
var
  t: PType;
begin
  t := newType(tyEnum);
  listInit(t^.enumValues);
  t^.enumLo := 0;
  t^.enumHi := -1;
  t^.enumPlain := true;
  newEnumType := t;
end;

procedure addEnumValue(t: PType; c: PDecl);
var
  v: int64;
begin
  v := c^.constValue.intVal;
  if v <> t^.enumValues.count then
    t^.enumPlain := false;
  if (t^.enumValues.count = 0) or (v < t^.enumLo) then
    t^.enumLo := v;
  if (t^.enumValues.count = 0) or (v > t^.enumHi) then
    t^.enumHi := v;
  listAdd(t^.enumValues, c);
end;

function enumNumber(t: PType; i: longint): int64;
begin
  enumNumber := PDecl(listGet(t^.enumValues, i))^.constValue.intVal;
end;

function enumValueOf(t: PType; v: int64): PDecl;
var
  i: longint;
begin
  enumValueOf := nil;
  if t^.enumPlain then
  begin
    if (v >= 0) and (v <= t^.enumHi) then
      enumValueOf := PDecl(listGet(t^.enumValues, longint(v)));
    exit;
  end;
  for i := 0 to t^.enumValues.count - 1 do
    if enumNumber(t, i) = v then
      exit(PDecl(listGet(t^.enumValues, i)));
end;

function enumNumberFrom(t: PType; v: int64): int64;
var
  i: longint;
  least, n: int64;
begin
  if t^.enumPlain and (v >= 0) and (v <= t^.enumHi) then
    exit(v);
  least := t^.enumHi + 1;
  for i := 0 to t^.enumValues.count - 1 do
  begin
    n := enumNumber(t, i);
    if (n >= v) and (n < least) then
      least := n;
  end;
  enumNumberFrom := least;
end;

function enumHasGaps(t: PType): boolean;
var
  b: PType;
  bd: TOrdinalBounds;
  v: int64;
begin
  enumHasGaps := false;
  b := getBase(t);
  if b^.enumPlain then
    exit;
  bd := getOrdinalBounds(t);
  v := bd.lo;
  while v <= bd.hi do
  begin
    if enumNumberFrom(b, v) > v then
      exit(true);
    v := v + 1;
  end;
end;

function newSubrangeType(host: PType; lo, hi: int64): PType;
var
  t: PType;
begin
  t := newType(tySubrange);
  t^.host := host;
  t^.lo := lo;
  t^.hi := hi;
  newSubrangeType := t;
end;

function newArrayType(index, element: PType; packed_: boolean): PType;
var
  t: PType;
begin
  t := newType(tyArray);
  t^.indexType := index;
  t^.elementType := element;
  t^.isPackedArray := packed_;
  newArrayType := t;
end;

function newRecordType(fl: PFieldList; const all: TPtrList; packed_: boolean): PType;
var
  t: PType;
begin
  t := newType(tyRecord);
  t^.fieldList := fl;
  t^.allFields := all;
  t^.isPackedRecord := packed_;
  t^.isTupleRecord := false;
  t^.isUnionRecord := false;
  t^.unionOverlay := nil;
  t^.recFinalizer := nil;
  t^.recAddRef := nil;
  t^.recCopyOp := nil;
  newRecordType := t;
end;

function newPointerType(pointee: PType): PType;
var
  t: PType;
begin
  t := newType(tyPointer);
  t^.pointee := pointee;
  t^.untyped := false;
  t^.typedAddr := false;
  newPointerType := t;
end;

function newTypedAddrPointerType(pointee: PType): PType;
var
  t: PType;
begin
  t := newPointerType(pointee);
  t^.typedAddr := true;
  newTypedAddrPointerType := t;
end;

function newSetType(element: PType): PType;
var
  t: PType;
begin
  t := newType(tySet);
  t^.setElement := element;
  newSetType := t;
end;

function newVectorType(element: PType; count: int64): PType;
var
  t: PType;
begin
  t := newType(tyVector);
  t^.vecElement := element;
  t^.vecCount := count;
  t^.vecScalable := false;
  newVectorType := t;
end;

function newScalableVectorType(element: PType; count: int64): PType;
var
  t: PType;
begin
  t := newVectorType(element, count);
  t^.vecScalable := true;
  newScalableVectorType := t;
end;

function newFileType(element: PType): PType;
var
  t: PType;
begin
  t := newType(tyFile);
  t^.fileElement := element;
  t^.isText := false;
  newFileType := t;
end;

function newRoutineType(const params: TPtrList; result_: PType;
                        cdecl_: boolean): PType;
var
  t: PType;
begin
  t := newType(tyRoutine);
  t^.routineParams := params;
  t^.routineResult := result_;
  t^.routineCDecl := cdecl_;
  t^.routineOfObject := false;
  t^.routineReference := false;
  newRoutineType := t;
end;

function newClassType: PType;
var
  t: PType;
begin
  t := newType(tyClass);
  t^.classParent := nil;
  listInit(t^.classMembers);
  listInit(t^.classAllFields);
  listInit(t^.classVTable);
  listInit(t^.classInterfaces);
  t^.classModule := nil;
  t^.classDefined := false;
  newClassType := t;
end;

function newClassRefType(c: PType): PType;
var
  t: PType;
begin
  t := newType(tyClassRef);
  t^.refClass := c;
  newClassRefType := t;
end;

function newInterfaceType: PType;
var
  t: PType;
begin
  t := newType(tyInterface);
  t^.intfParent := nil;
  listInit(t^.intfMethods);
  listInit(t^.intfAllMethods);
  t^.intfModule := nil;
  t^.intfDefined := false;
  t^.intfCOM := false;
  newInterfaceType := t;
end;

procedure defineInterface(t, parentIntf: PType; const methods, allMethods: TPtrList;
                          module: pointer);
begin
  t^.intfParent := parentIntf;
  t^.intfMethods := methods;
  t^.intfAllMethods := allMethods;
  t^.intfModule := module;
  t^.intfDefined := true;
end;

function interfaceInheritsFrom(i, a: PType): boolean;
begin
  interfaceInheritsFrom := false;
  while i <> nil do
  begin
    if i = a then
      exit(true);
    i := i^.intfParent;
  end;
end;

function findInterface(c, i: PType): PInterfaceImpl;
var
  k: longint;
  x: PInterfaceImpl;
begin
  findInterface := nil;
  for k := 0 to c^.classInterfaces.count - 1 do
  begin
    x := PInterfaceImpl(listGet(c^.classInterfaces, k));
    if x^.intf = i then
      exit(x);
  end;
end;

procedure defineClass(t, parentClass: PType; const members, allFields,
                      vtable: TPtrList; module: pointer);
begin
  t^.classParent := parentClass;
  t^.classMembers := members;
  t^.classAllFields := allFields;
  t^.classVTable := vtable;
  t^.classModule := module;
  t^.classDefined := true;
end;

procedure initTypes;
begin
  mapInit(setTypes);
  mapInit(stringLitTypes);
  mapInit(shortStringTypes);
  mapInit(ansiStringTypes);
  listInit(openArrayTypes);
  listInit(spanTypes);
  listInit(dynArrayTypes);
  listInit(taskTypes);
  listInit(iterTypes);
  theToken := nil;
  tyErrorT := newType(tyError);
  tyIntegerT := newIntegerType(32, true, 'integer');
  tyInt64T := newIntegerType(64, true, 'int64');
  tyCardinalT := newIntegerType(32, false, 'cardinal');
  tyByteT := newIntegerType(8, false, 'byte');
  tyWordT := newIntegerType(16, false, 'word');
  tyShortIntT := newIntegerType(8, true, 'shortint');
  tySmallIntT := newIntegerType(16, true, 'smallint');
  tyQWordT := newIntegerType(64, false, 'qword');
  tyRealT := newRealType(64, 'real');
  tySingleT := newRealType(32, 'single');
  tyBooleanT := newType(tyBoolean);
  tyCharT := newType(tyChar);
  tyWideCharT := newType(tyWideChar);
  tyNilT := newType(tyNil);
  tyUntypedT := newType(tyUntyped);
  tyEmptySetT := newSetType(nil);
  tyTextT := newFileType(tyCharT);
  tyTextT^.isText := true;
  tyUntypedPointerT := newPointerType(nil);
  tyUntypedPointerT^.untyped := true;
end;

function setConstructorType(element: PType): PType;
var
  t: PType;
begin
  if element = nil then
    exit(tyEmptySetT);
  t := PType(mapGet(setTypes, element^.id));
  if t = nil then
  begin
    t := newSetType(element);
    mapPut(setTypes, element^.id, t);
  end;
  setConstructorType := t;
end;

function stringLiteralType(len: int64): PType;
var
  t: PType;
begin
  t := PType(mapGet(stringLitTypes, len));
  if t = nil then
  begin
    t := newType(tyStringLit);
    t^.strLength := len;
    mapPut(stringLitTypes, len, t);
  end;
  stringLiteralType := t;
end;

function shortStringType(maxLen: longint): PType;
var
  t: PType;
begin
  t := PType(mapGet(shortStringTypes, maxLen));
  if t = nil then
  begin
    t := newType(tyShortString);
    t^.maxLength := maxLen;
    mapPut(shortStringTypes, maxLen, t);
  end;
  shortStringType := t;
end;

function newMethodPointerType(const params: TPtrList; result_: PType; cdecl_: boolean): PType;
var
  t: PType;
begin
  t := newRoutineType(params, result_, cdecl_);
  t^.routineOfObject := true;
  newMethodPointerType := t;
end;

function ansiStringType: PType;
begin
  ansiStringType := codePageStringType(cpDefault);
end;

function codePageStringType(n: longint): PType;
var
  t: PType;
begin
  t := PType(mapGet(ansiStringTypes, n));
  if t = nil then
  begin
    t := newType(tyAnsiString);
    t^.codePage := n;
    mapPut(ansiStringTypes, n, t);
  end;
  codePageStringType := t;
end;

function hasCodePage(t: PType): boolean;
begin
  hasCodePage := (t^.codePage <> cpDefault) and (t^.codePage <> cpNone);
end;

function dynArrayType(element: PType): PType;
var
  i: longint;
  t: PType;
begin
  for i := 0 to dynArrayTypes.count - 1 do
  begin
    t := PType(listGet(dynArrayTypes, i));
    if t^.dynElement = element then
      exit(t);
  end;
  t := newType(tyDynArray);
  t^.dynElement := element;
  listAdd(dynArrayTypes, t);
  dynArrayType := t;
end;

function taskType(result_: PType): PType;
var
  i: longint;
  t: PType;
begin
  for i := 0 to taskTypes.count - 1 do
  begin
    t := PType(listGet(taskTypes, i));
    if t^.taskResult = result_ then
      exit(t);
  end;
  t := newType(tyTask);
  t^.taskResult := result_;
  listAdd(taskTypes, t);
  taskType := t;
end;

function iteratorType(element: PType; isAsync: boolean): PType;
var
  i: longint;
  t: PType;
begin
  for i := 0 to iterTypes.count - 1 do
  begin
    t := PType(listGet(iterTypes, i));
    if (t^.iterElement = element) and (t^.iterAsync = isAsync) then
      exit(t);
  end;
  t := newType(tyIterator);
  t^.iterElement := element;
  t^.iterAsync := isAsync;
  listAdd(iterTypes, t);
  iteratorType := t;
end;

function tokenType: PType;
begin
  if theToken = nil then
    theToken := newType(tyToken);
  tokenType := theToken;
end;

function openArrayType(element: PType): PType;
var
  i: longint;
  t: PType;
begin
  for i := 0 to openArrayTypes.count - 1 do
  begin
    t := PType(listGet(openArrayTypes, i));
    if t^.openElement = element then
      exit(t);
  end;
  t := newType(tyOpenArray);
  t^.openElement := element;
  listAdd(openArrayTypes, t);
  openArrayType := t;
end;

function spanType(element: PType; readOnly: boolean): PType;
var
  i: longint;
  t: PType;
begin
  for i := 0 to spanTypes.count - 1 do
  begin
    t := PType(listGet(spanTypes, i));
    if (t^.spanElement = element) and (t^.spanReadOnly = readOnly) then
      exit(t);
  end;
  t := newType(tySpan);
  t^.spanElement := element;
  t^.spanReadOnly := readOnly;
  listAdd(spanTypes, t);
  spanType := t;
end;

procedure setDeclName(t: PType; name: PName);
begin
  if t^.declName = nil then
    t^.declName := name;
end;

function isBuiltinType(t: PType): boolean;
begin
  isBuiltinType := t^.kind in [tyError, tyInteger, tyReal, tyBoolean, tyChar, tyNil,
                               tyUntyped, tyWideChar];
end;

function isOrdinal(t: PType): boolean;
begin
  isOrdinal := t^.kind in [tyInteger, tyBoolean, tyChar, tyEnum, tySubrange,
                           tyWideChar];
end;

function bitLength(v: int64): longint;
  ensures (result >= 0) and (result <= 64);
var
  n: longint;
begin
  n := 0;
  while (v <> 0) and (n < 64) do
  begin
    invariant (n >= 0) and (n <= 64);
    decreases 64 - n;
    n := n + 1;
    v := v shr 1;
  end;
  bitLength := n;
end;

function maxOf(a, b: longint): longint;
  ensures (result >= a) and (result >= b) and ((result = a) or (result = b));
begin
  if a > b then
    maxOf := a
  else
    maxOf := b;
end;

{ The bits that hold the numbers lo..hi. }
function rangeWidth(lo, hi: int64): longint;
  ensures (result >= 1) and (result <= 64);
var
  neg, pos: longint;
begin
  if lo >= 0 then
  begin
    if hi < 0 then { (an enumeration without values) }
      hi := 0;
    exit(maxOf(1, bitLength(hi)));
  end;
  neg := bitLength(-(lo + 1));
  pos := 0;
  if hi > 0 then
    pos := bitLength(hi);
  pos := maxOf(neg, pos) + 1;
  if pos > 64 then
    pos := 64;
  rangeWidth := pos;
end;

function bitPackedWidth(t: PType): longint;
begin
  case t^.kind of
    tyInteger: bitPackedWidth := t^.bits;
    tyBoolean: bitPackedWidth := 1;
    tyChar: bitPackedWidth := 8;
    tyWideChar: bitPackedWidth := 16;
    tyEnum: bitPackedWidth := rangeWidth(t^.enumLo, t^.enumHi);
    tySubrange: bitPackedWidth := rangeWidth(t^.lo, t^.hi);
  else
    bitPackedWidth := 0;
  end;
end;

function bitPackedSigned(t: PType): boolean;
begin
  if t^.kind = tyInteger then
    bitPackedSigned := t^.isSigned
  else if t^.kind = tySubrange then
    bitPackedSigned := t^.lo < 0
  else if t^.kind = tyEnum then
    bitPackedSigned := t^.enumLo < 0
  else
    bitPackedSigned := false;
end;

function hasBitElements(t: PType): boolean;
begin
  hasBitElements := (t <> nil) and (t^.kind = tyArray) and t^.isBitPackedArray and
                    isOrdinal(t^.elementType);
end;

function isBitPackedComponent(e: PNode): boolean;
var
  f: PDecl;
  rt: PType;
begin
  if e^.kind = nkIndex then
    exit((e^.idxProp = nil) and (e^.base^.typ <> nil) and hasBitElements(e^.base^.typ));
  f := nil;
  rt := nil;
  if e^.kind = nkField then
  begin
    f := e^.fieldDecl;
    rt := e^.base^.typ;
  end
  else if (e^.kind = nkNameRef) and (e^.refWith <> nil) then
  begin
    f := e^.refDecl;
    rt := e^.refWith^.rec^.typ;
  end;
  isBitPackedComponent := (f <> nil) and (f^.kind = dkField) and (rt <> nil) and
                          (rt^.kind = tyRecord) and rt^.isBitPackedRecord and
                          (f^.fieldType <> nil) and isOrdinal(f^.fieldType);
end;

function isSimple(t: PType): boolean;
begin
  isSimple := isOrdinal(t) or (t^.kind = tyReal);
end;

function isValidResultType(t: PType): boolean;
begin
  isValidResultType := isSimple(t) or
                       (t^.kind in [tyPointer, tyClass, tyClassRef, tyInterface, tyAnsiString,
                                    tyDynArray]) or isClosureType(t) or
                       (t^.kind in [tyTask, tyToken, tyIterator]);
end;

function isClosureType(t: PType): boolean;
begin
  isClosureType := (t^.kind = tyRoutine) and t^.routineReference;
end;

function isStructured(t: PType): boolean;
begin
  isStructured := t^.kind in [tyArray, tyRecord, tyShortString];
end;

function getBase(t: PType): PType;
begin
  while t^.kind = tySubrange do
    t := t^.host;
  getBase := t;
end;

function isIntegerLike(t: PType): boolean;
begin
  isIntegerLike := getBase(t)^.kind = tyInteger;
end;

function isSignedIntegerLike(t: PType): boolean;
var
  b: PType;
begin
  b := getBase(t);
  isSignedIntegerLike := (b^.kind = tyInteger) and b^.isSigned;
end;

function isNumeric(t: PType): boolean;
begin
  isNumeric := isIntegerLike(t) or (t^.kind = tyReal);
end;

function isCharLike(t: PType): boolean;
begin
  isCharLike := getBase(t)^.kind in [tyChar, tyWideChar];
end;

{ a string literal, or packed array [1..n] of char }
function isStringType(t: PType): boolean;
var
  idx: PType;
begin
  if t^.kind = tyStringLit then
    exit(true);
  if (t^.kind <> tyArray) or not t^.isPackedArray or
     (t^.elementType^.kind <> tyChar) then
    exit(false);
  idx := t^.indexType;
  isStringType := (idx^.kind = tySubrange) and (idx^.host^.kind = tyInteger) and
                  (idx^.lo = 1) and (idx^.hi >= 1);
end;

function getStringLength(t: PType): int64;
begin
  if t^.kind = tyStringLit then
    getStringLength := t^.strLength
  else
    getStringLength := t^.indexType^.hi;
end;

function isStringish(t: PType): boolean;
begin
  isStringish := (t^.kind in [tyShortString, tyAnsiString]) or isStringType(t) or
                 isCharLike(t);
end;

function isLongString(t: PType): boolean;
begin
  isLongString := (t^.kind = tyAnsiString) or
                  ((t^.kind = tyStringLit) and (t^.strLength > 255));
end;

function isTextFile(t: PType): boolean;
begin
  isTextFile := (t^.kind = tyFile) and t^.isText;
end;

function isEmptySet(t: PType): boolean;
begin
  isEmptySet := (t^.kind = tySet) and (t^.setElement = nil);
end;

function setStorageBits(t: PType): longint;
var
  hi: int64;
begin
  if t^.setElement = nil then
    exit(32);
  hi := getOrdinalBounds(t^.setElement).hi;
  if hi <= 31 then
    setStorageBits := 32
  else if hi <= 63 then
    setStorageBits := 64
  else
    setStorageBits := 256;
end;

function isUntypedPointer(t: PType): boolean;
begin
  isUntypedPointer := (t^.kind = tyPointer) and t^.untyped;
end;

function containsRoutineType(t: PType): boolean;
var
  i: longint;
  f: PDecl;
begin
  case t^.kind of
    tyRoutine: containsRoutineType := true;
    tyArray: containsRoutineType := containsRoutineType(t^.elementType);
    tyRecord:
      begin
        for i := 0 to t^.allFields.count - 1 do
        begin
          f := PDecl(listGet(t^.allFields, i));
          if (f^.fieldType <> nil) and containsRoutineType(f^.fieldType) then
            exit(true);
        end;
        containsRoutineType := false;
      end;
  else
    containsRoutineType := false;
  end;
end;

function containsFile(t: PType): boolean;
var
  i: longint;
  f: PDecl;
begin
  case t^.kind of
    tyFile: containsFile := true;
    tyArray: containsFile := containsFile(t^.elementType);
    tyRecord:
      begin
        for i := 0 to t^.allFields.count - 1 do
        begin
          f := PDecl(listGet(t^.allFields, i));
          if (f^.fieldType <> nil) and containsFile(f^.fieldType) then
            exit(true);
        end;
        containsFile := false;
      end;
  else
    containsFile := false;
  end;
end;

function containsSpan(t: PType): boolean;
var
  visited: TPtrList;

  function walk(cur: PType): boolean;
  var
    i: longint;
    f: PDecl;
  begin
    walk := false;
    if cur = nil then
      exit;
    for i := 0 to visited.count - 1 do
      if listGet(visited, i) = pointer(cur) then
        exit;
    listAdd(visited, cur);
    case cur^.kind of
      tySpan: walk := true;
      tyPointer: walk := walk(cur^.pointee);
      tyOpenArray: walk := walk(cur^.openElement);
      tyDynArray: walk := walk(cur^.dynElement);
      tyArray: walk := walk(cur^.elementType);
      tyIterator: walk := walk(cur^.iterElement);
      tyTask: walk := walk(cur^.taskResult);
      tyRecord:
        begin
          for i := 0 to cur^.allFields.count - 1 do
          begin
            f := PDecl(listGet(cur^.allFields, i));
            if (f^.fieldType <> nil) and walk(f^.fieldType) then
              exit(true);
          end;
        end;
    end;
  end;

begin
  listInit(visited);
  containsSpan := walk(t);
  listFree(visited);
end;

function containsScalable(t: PType): boolean;
var
  i: longint;
  f: PDecl;
begin
  containsScalable := false;
  if t = nil then
    exit;
  case t^.kind of
    tyVector: containsScalable := t^.vecScalable;
    tyArray: containsScalable := containsScalable(t^.elementType);
    tyRecord:
      for i := 0 to t^.allFields.count - 1 do
      begin
        f := PDecl(listGet(t^.allFields, i));
        if containsScalable(f^.fieldType) then
          exit(true);
      end;
  end;
end;

function isMethodPointer(t: PType): boolean;
begin
  isMethodPointer := (t^.kind = tyRoutine) and t^.routineOfObject;
end;

function hasManagementOp(t: PType): boolean;
begin
  hasManagementOp := (t^.recFinalizer <> nil) or (t^.recAddRef <> nil) or
                     (t^.recCopyOp <> nil);
end;

function containsOwned(t: PType): boolean;
var
  i: longint;
  f: PDecl;
begin
  containsOwned := false;
  if t = nil then
    exit;
  case t^.kind of
    tyArray: containsOwned := containsOwned(t^.elementType);
    tyRecord:
      for i := 0 to t^.allFields.count - 1 do
      begin
        f := PDecl(listGet(t^.allFields, i));
        if f^.isOwned or containsOwned(f^.fieldType) then
          exit(true);
      end;
  end;
end;

function containsMoveOnly(t: PType): boolean;
var
  i: longint;
  f: PDecl;
begin
  containsMoveOnly := false;
  if t = nil then
    exit;
  case t^.kind of
    tyArray: containsMoveOnly := containsMoveOnly(t^.elementType);
    tyRecord:
      begin
        if t^.isMoveOnlyRecord then
          exit(true);
        for i := 0 to t^.allFields.count - 1 do
        begin
          f := PDecl(listGet(t^.allFields, i));
          if (f^.fieldType <> nil) and containsMoveOnly(f^.fieldType) then
            exit(true);
        end;
      end;
  end;
end;

function containsCopyOp(t: PType): boolean;
var
  i: longint;
  f: PDecl;
begin
  containsCopyOp := false;
  case t^.kind of
    tyArray: containsCopyOp := containsCopyOp(t^.elementType);
    tyRecord:
      begin
        if t^.recCopyOp <> nil then
          exit(true);
        if t^.recAddRef <> nil then
          exit(false);
        for i := 0 to t^.allFields.count - 1 do
        begin
          f := PDecl(listGet(t^.allFields, i));
          if (f^.fieldType <> nil) and containsCopyOp(f^.fieldType) then
            exit(true);
        end;
      end;
  else
    ;
  end;
end;

function findManagementOp(t: PType; var seen: TPtrList): boolean;
var
  i: longint;
  f: PDecl;
begin
  findManagementOp := false;
  case t^.kind of
    tyArray: findManagementOp := findManagementOp(t^.elementType, seen);
    tyOpenArray: findManagementOp := findManagementOp(t^.openElement, seen);
    tyDynArray: findManagementOp := findManagementOp(t^.dynElement, seen);
    tyRecord:
      begin
        if hasManagementOp(t) then
          exit(true);
        for i := 0 to seen.count - 1 do
          if listGet(seen, i) = pointer(t) then { a record with an array of itself }
            exit(false);
        listAdd(seen, t);
        for i := 0 to t^.allFields.count - 1 do
        begin
          f := PDecl(listGet(t^.allFields, i));
          if (f^.fieldType <> nil) and findManagementOp(f^.fieldType, seen) then
            exit(true);
        end;
      end;
  else
    ;
  end;
end;

function containsManagementOp(t: PType): boolean;
var
  seen: TPtrList;
begin
  if t = nil then
    exit(false);
  listInit(seen);
  containsManagementOp := findManagementOp(t, seen);
  listFree(seen);
end;

function containsInterface(t: PType): boolean;
var
  i: longint;
  f: PDecl;
begin
  case t^.kind of
    tyInterface: containsInterface := t^.intfCOM;
    tyArray: containsInterface := containsInterface(t^.elementType);
    tyRecord:
      begin
        for i := 0 to t^.allFields.count - 1 do
        begin
          f := PDecl(listGet(t^.allFields, i));
          if (f^.fieldType <> nil) and containsInterface(f^.fieldType) then
            exit(true);
        end;
        containsInterface := false;
      end;
  else
    containsInterface := false;
  end;
end;

function isManaged(t: PType): boolean;
var
  i: longint;
  f: PDecl;
begin
  case t^.kind of
    tyInterface: isManaged := t^.intfCOM;
    tyAnsiString: isManaged := true;
    tyOpenArray: isManaged := isManaged(t^.openElement);
    tyDynArray: isManaged := true;
    tyTask, tyToken, tyIterator: isManaged := true;
    tyRoutine: isManaged := t^.routineReference;
    tyArray: isManaged := isManaged(t^.elementType);
    tyRecord:
      begin
        if hasManagementOp(t) then
          exit(true);
        for i := 0 to t^.allFields.count - 1 do
        begin
          f := PDecl(listGet(t^.allFields, i));
          if f^.isOwned or ((f^.fieldType <> nil) and isManaged(f^.fieldType)) then
            exit(true);
        end;
        isManaged := false;
      end;
  else
    isManaged := false;
  end;
end;

{ A type with a C equivalent, for external routines. }
function isCType(t: PType): boolean;
begin
  isCType := (t^.kind = tyError) or (t^.kind = tyReal) or (t^.kind = tyPointer) or
             (t^.kind = tyToken) or { (the runtime's token, not counted by the call) }
             (isOrdinal(t) and (getBase(t)^.kind <> tyBoolean));
end;

{ A record that has a C equivalent (a plain struct), for external routines
  to take and return by value: fields of C types, booleans, enumerations,
  static arrays of those and such records, in declaration order. Not a
  packed, bitpacked, variant, tuple or union record, nor one with a
  management operator or a managed field. }
function isCRecord(t: PType): boolean;
var
  i: longint;
  f: PDecl;
  ft: PType;
begin
  isCRecord := false;
  if (t^.kind <> tyRecord) or t^.isPackedRecord or t^.isBitPackedRecord or
     t^.isUnionRecord or t^.isTupleRecord or t^.isMoveOnlyRecord or
     hasManagementOp(t) or (t^.fieldList^.variant <> nil) or
     (t^.allFields.count = 0) then
    exit;
  for i := 0 to t^.allFields.count - 1 do
  begin
    f := PDecl(listGet(t^.allFields, i));
    ft := f^.fieldType;
    while (ft <> nil) and (ft^.kind = tyArray) do
      ft := ft^.elementType;
    if (ft = nil) or f^.isOwned or isManaged(ft) then
      exit;
    if not (isCType(ft) or (getBase(ft)^.kind = tyBoolean) or isCRecord(ft)) then
      exit;
  end;
  isCRecord := true;
end;

function findField(rec: PType; name: PName): PDecl;
var
  i: longint;
  f: PDecl;
begin
  for i := 0 to rec^.allFields.count - 1 do
  begin
    f := PDecl(listGet(rec^.allFields, i));
    if f^.ident.name = name then
      exit(f);
  end;
  findField := nil;
end;

function findOwnMember(c: PType; name: PName): PDecl;
var
  i: longint;
  d: PDecl;
begin
  for i := 0 to c^.classMembers.count - 1 do
  begin
    d := PDecl(listGet(c^.classMembers, i));
    if (d^.kind = dkRoutine) and (d^.memberKey <> nil) then
    begin
      if d^.memberKey = name then { (found by its key only) }
        exit(d);
      continue;
    end;
    if d^.ident.name = name then
      exit(d);
  end;
  findOwnMember := nil;
end;

function findMember(c: PType; name: PName; var owner: PType): PDecl;
var
  d: PDecl;
begin
  while c <> nil do
  begin
    d := findOwnMember(c, name);
    if d <> nil then
    begin
      owner := c;
      exit(d);
    end;
    c := c^.classParent;
  end;
  findMember := nil;
end;

function inheritsFrom(c, a: PType): boolean;
begin
  while c <> nil do
  begin
    if c = a then
      exit(true);
    c := c^.classParent;
  end;
  inheritsFrom := false;
end;

function fieldAlignment(t: PType): longint;
begin
  if t^.isPackedRecord then
    fieldAlignment := 1
  else
    fieldAlignment := t^.recordPackRecords;
end;

function isQWord(t: PType): boolean;
begin
  isQWord := (t <> nil) and (t^.kind = tyInteger) and (t^.bits = 64) and
             not t^.isSigned;
end;

function getOrdinalBounds(t: PType): TOrdinalBounds;
var
  b: TOrdinalBounds;
begin
  case t^.kind of
    tyInteger:
      if t^.isSigned then
      begin
        if t^.bits = 64 then
        begin
          b.lo := low(int64);
          b.hi := high(int64);
        end
        else
        begin
          b.lo := -(int64(1) shl (t^.bits - 1));
          b.hi := (int64(1) shl (t^.bits - 1)) - 1;
        end;
      end
      else if t^.bits = 64 then { qword: its whole range does not fit }
      begin
        b.lo := 0;
        b.hi := high(int64);
      end
      else
      begin
        b.lo := 0;
        b.hi := (int64(1) shl t^.bits) - 1;
      end;
    tyChar:
      begin
        b.lo := 0;
        b.hi := 255;
      end;
    tyWideChar:
      begin
        b.lo := 0;
        b.hi := 65535;
      end;
    tyBoolean:
      begin
        b.lo := 0;
        b.hi := 1;
      end;
    tyEnum:
      begin
        b.lo := t^.enumLo;
        b.hi := t^.enumHi;
      end;
    tySubrange:
      begin
        b.lo := t^.lo;
        b.hi := t^.hi;
      end;
  else
    begin
      b.lo := 0;
      b.hi := -1;
    end;
  end;
  getOrdinalBounds := b;
end;

function haveSameOrdinalHost(a, b: PType): boolean;
var
  x, y: PType;
begin
  x := getBase(a);
  y := getBase(b);
  haveSameOrdinalHost := (x = y) or ((x^.kind = tyInteger) and (y^.kind = tyInteger)) or
                         (isCharLike(a) and isCharLike(b)); { char and widechar }
end;

function needsStringCompare(l, r: PType): boolean;
begin
  if not isStringish(l) or not isStringish(r) then
    exit(false);
  if isCharLike(l) and isCharLike(r) then
    exit(false); { compared as ordinals }
  if isStringType(l) and isStringType(r) and
     (getStringLength(l) = getStringLength(r)) then
    exit(false);
  needsStringCompare := true;
end;

procedure bufAddOrdinal(var b: TBuf; t: PType; v: int64);
var
  base: PType;
  c: char;
begin
  base := getBase(t);
  if (base^.kind = tyWideChar) and ((v > 126) or (v < 32)) then
  begin
    bufAdd(b, '#' + intToStr(v));
    exit;
  end;
  if base^.kind in [tyChar, tyWideChar] then
  begin
    c := chr(longint(v and 255));
    if (c >= ' ') and (c <= '~') then
    begin
      bufAddChar(b, '''');
      bufAddChar(b, c);
      bufAddChar(b, '''');
    end
    else
      bufAdd(b, 'chr(' + intToStr(v) + ')');
    exit;
  end;
  if base^.kind = tyBoolean then
  begin
    if v <> 0 then
      bufAdd(b, 'true')
    else
      bufAdd(b, 'false');
    exit;
  end;
  if base^.kind = tyEnum then
    if enumValueOf(base, v) <> nil then
    begin
      bufAddName(b, enumValueOf(base, v)^.ident.spelling);
      exit;
    end;
  if isQWord(base) then
    bufAdd(b, uintToStr(v))
  else
    bufAddInt(b, v);
end;

procedure bufAddTypeName(var b: TBuf; t: PType);
var
  i: longint;
  p: PDecl;
begin
  if t^.declName <> nil then
  begin
    bufAddName(b, t^.declName);
    exit;
  end;
  case t^.kind of
    tyError: bufAdd(b, '<error>');
    tyInteger: bufAddName(b, t^.intName);
    tyReal: bufAddName(b, t^.realName);
    tyBoolean: bufAdd(b, 'boolean');
    tyChar: bufAdd(b, 'char');
    tyWideChar: bufAdd(b, 'widechar');
    tyTask:
      if t^.taskResult <> nil then
      begin
        bufAdd(b, 'async ');
        bufAddTypeName(b, t^.taskResult);
      end
      else
        bufAdd(b, 'async');
    tyToken: bufAdd(b, 'TCancelToken');
    tyIterator:
      begin
        if t^.iterAsync then
          bufAdd(b, 'async ');
        bufAdd(b, 'iterator ');
        bufAddTypeName(b, t^.iterElement);
      end;
    tyStringLit: bufAdd(b, 'string of length ' + intToStr(t^.strLength));
    tyEnum:
      begin
        bufAddChar(b, '(');
        for i := 0 to t^.enumValues.count - 1 do
        begin
          if i > 0 then
            bufAdd(b, ', ');
          bufAddName(b, PDecl(listGet(t^.enumValues, i))^.ident.spelling);
        end;
        bufAddChar(b, ')');
      end;
    tySubrange:
      begin
        bufAddOrdinal(b, t^.host, t^.lo);
        bufAdd(b, '..');
        bufAddOrdinal(b, t^.host, t^.hi);
      end;
    tyVector:
      begin
        bufAdd(b, 'vector[');
        if t^.vecScalable then
          bufAdd(b, '*');
        bufAddInt(b, t^.vecCount);
        bufAdd(b, '] of ');
        bufAddTypeName(b, t^.vecElement);
      end;
    tyArray:
      begin
        if t^.isBitPackedArray then
          bufAdd(b, 'bitpacked ')
        else if t^.isPackedArray then
          bufAdd(b, 'packed ');
        bufAdd(b, 'array [');
        bufAddTypeName(b, t^.indexType);
        bufAdd(b, '] of ');
        bufAddTypeName(b, t^.elementType);
      end;
    tyRecord:
      if t^.isTupleRecord then { (integer, Max: real) }
      begin
        bufAddChar(b, '(');
        for i := 0 to t^.allFields.count - 1 do
        begin
          if i > 0 then
            bufAdd(b, ', ');
          if nameStr(PDecl(listGet(t^.allFields, i))^.ident.name) <>
             'item' + intToStr(i + 1) then
          begin
            bufAddName(b, PDecl(listGet(t^.allFields, i))^.ident.spelling);
            bufAdd(b, ': ');
          end;
          if PDecl(listGet(t^.allFields, i))^.fieldType <> nil then
            bufAddTypeName(b, PDecl(listGet(t^.allFields, i))^.fieldType)
          else
            bufAddChar(b, '?');
        end;
        bufAddChar(b, ')');
      end
      else if t^.isBitPackedRecord then
        bufAdd(b, 'bitpacked record')
      else if t^.isPackedRecord then
        bufAdd(b, 'packed record')
      else
        bufAdd(b, 'record');
    tyPointer:
      if t^.untyped then
        bufAdd(b, 'pointer')
      else
      begin
        bufAddChar(b, '^');
        if t^.pointee <> nil then
          bufAddTypeName(b, t^.pointee)
        else
          bufAddChar(b, '?');
      end;
    tyNil: bufAdd(b, 'nil');
    tyUntyped: bufAdd(b, 'untyped');
    tyClass: bufAdd(b, 'class');
    tyClassRef:
      begin
        bufAdd(b, 'class of ');
        bufAddTypeName(b, t^.refClass);
      end;
    tyInterface: bufAdd(b, 'interface');
    tyAnsiString:
      if t^.codePage = cpDefault then
        bufAdd(b, 'ansistring')
      else if t^.codePage = cpUTF8 then
        bufAdd(b, 'utf8string')
      else if t^.codePage = cpNone then
        bufAdd(b, 'rawbytestring')
      else
      begin
        bufAdd(b, 'ansistring(');
        bufAddInt(b, t^.codePage);
        bufAdd(b, ')');
      end;
    tyArrayOfConst: bufAdd(b, 'array of const');
    tyOpenArray:
      begin
        bufAdd(b, 'array of ');
        bufAddTypeName(b, t^.openElement);
      end;
    tySpan:
      begin
        if t^.spanReadOnly then
          bufAdd(b, 'TReadOnlySpan<')
        else
          bufAdd(b, 'TSpan<');
        bufAddTypeName(b, t^.spanElement);
        bufAddChar(b, '>');
      end;
    tyDynArray:
      begin
        bufAdd(b, 'array of ');
        bufAddTypeName(b, t^.dynElement);
      end;
    tyShortString:
      if t^.maxLength = 255 then
        bufAdd(b, 'string')
      else
        bufAdd(b, 'string[' + intToStr(t^.maxLength) + ']');
    tyRoutine:
      begin
        if t^.routineReference then
          bufAdd(b, 'reference to ');
        if t^.routineResult <> nil then
          bufAdd(b, 'function(')
        else
          bufAdd(b, 'procedure(');
        for i := 0 to t^.routineParams.count - 1 do
        begin
          p := PDecl(listGet(t^.routineParams, i));
          if i > 0 then
            bufAdd(b, '; ');
          if p^.isOut then
            bufAdd(b, 'out ')
          else if p^.varKind = vkVarParam then
            bufAdd(b, 'var ')
          else if p^.isConstRef then
            bufAdd(b, 'constref ')
          else if p^.varKind = vkConstParam then
            bufAdd(b, 'const ');
          if p^.varType <> nil then
            bufAddTypeName(b, p^.varType)
          else
            bufAddChar(b, '?');
        end;
        bufAddChar(b, ')');
        if t^.routineResult <> nil then
        begin
          bufAdd(b, ': ');
          bufAddTypeName(b, t^.routineResult);
        end;
        if t^.routineOfObject then
          bufAdd(b, ' of object');
        if t^.routineCDecl then
          bufAdd(b, '; cdecl');
      end;
    tyFile:
      if t^.isText then
        bufAdd(b, 'text')
      else if t^.fileElement = nil then
        bufAdd(b, 'file') { untyped }
      else
      begin
        bufAdd(b, 'file of ');
        bufAddTypeName(b, t^.fileElement);
      end;
    tySet:
      if t^.setElement <> nil then
      begin
        bufAdd(b, 'set of ');
        bufAddTypeName(b, t^.setElement);
      end
      else
        bufAdd(b, 'empty set');
  end;
end;

end.
