{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pclayout;
{$H+}
{ How types lie in memory on the target (TypeLayout.cpp): the pcir type of
  each semantic type, hence its size and alignment, and the offsets of record
  fields. The code generator builds with it, and Sema asks it for SizeOf
  constants, so there is one size calculation. }

interface

uses pcsys, pcutil, pcast, pctypes, pcir;

var
  { the literal pairs: a procedural or interface value, and a span }
  routinePairT, spanPairT: PIRType;

{ The target Sema computes sizes for ('' layout: sizes are not constants). }
procedure layoutSetTarget(const triple, dataLayout: string);
{ The triple given to layoutSetTarget ('' if none was) }
function layoutTriple: string;
{ Is it one of 32-bit x86 (i386 to i686)? }
function isX86Triple(const triple: string): boolean;
{ Forgets the types Sema computed: a new analysis. }
procedure layoutForget;
{ Starts the code generator's module (irInit) and its types. }
procedure layoutBegin(const sourceName, triple, dataLayout: string);
{ The size of a t, if it is a constant: not for open arrays and arrays of
  const, scalable vectors, or a type with an error in it. }
function constantSize(t: PType; var size: int64): boolean;

{ The in-memory representation of a Pascal type. }
function memType(t: PType): PIRType;
function sizeOf_(t: PType): int64;
{ The alignment of a value of type t (a field's natural alignment). }
function alignOf(t: PType): int64;

implementation

var
  lowered: TIntMap; { type id -> PIRType }
  begun: boolean;   { irInit has run, for Sema or the code generator }
  targetTriple, targetLayout: string;

procedure shiftFieldOffsets(fl: PFieldList; delta: int64);
var
  i: longint;
  f: PDecl;
  vp: PVariantPart;
begin
  for i := 0 to fl^.fixed.count - 1 do
  begin
    f := PDecl(listGet(fl^.fixed, i));
    f^.cgOffset := f^.cgOffset + delta;
  end;
  vp := fl^.variant;
  if vp <> nil then
  begin
    if vp^.tag <> nil then
    begin
      f := vp^.tag;
      f^.cgOffset := f^.cgOffset + delta;
    end;
    for i := 0 to vp^.variants.count - 1 do
      shiftFieldOffsets(PVariant(listGet(vp^.variants, i))^.fields, delta);
  end;
end;

{ The struct for a record field list; records each field's byte offset
  from the start of the record. Variants are laid out as their own
  structs, all overlaying one buffer. }
function layoutFieldList(fl: PFieldList; const name: string; baseOffset: int64): PIRType;
var
  elems, fields: TPtrList;
  vp: PVariantPart;
  i: longint;
  maxSize, maxAlign, bufferOffset: int64;
  vt, st: PIRType;
  f: PDecl;
  tagType: PType;
begin
  listInit(elems);
  listInit(fields);
  for i := 0 to fl^.fixed.count - 1 do
  begin
    f := PDecl(listGet(fl^.fixed, i));
    listAdd(elems, memType(f^.fieldType));
    listAdd(fields, f);
  end;
  vp := fl^.variant;
  if (vp <> nil) and (vp^.tag <> nil) then
  begin
    tagType := vp^.tag^.fieldType;
    if tagType = nil then
      tagType := vp^.tagType;
    listAdd(elems, memType(tagType));
    listAdd(fields, vp^.tag);
  end;
  maxSize := 0;
  maxAlign := 1;
  if vp <> nil then
  begin
    for i := 0 to vp^.variants.count - 1 do
    begin
      vt := layoutFieldList(PVariant(listGet(vp^.variants, i))^.fields,
                            name + '.variant', 0);
      if vt^.size > maxSize then
        maxSize := vt^.size;
      if vt^.align > maxAlign then
        maxAlign := vt^.align;
    end;
    listAdd(elems, irArray((maxSize + maxAlign - 1) div maxAlign,
                           irInt(longint(maxAlign * 8))));
  end;
  st := irStructNamed(name, elems);
  for i := 0 to fields.count - 1 do
  begin
    f := PDecl(listGet(fields, i));
    f^.cgOffset := baseOffset + irFieldOffset(st, i);
  end;
  if vp <> nil then
  begin
    bufferOffset := baseOffset + irFieldOffset(st, fields.count);
    for i := 0 to vp^.variants.count - 1 do
      shiftFieldOffsets(PVariant(listGet(vp^.variants, i))^.fields, bufferOffset);
  end;
  listFree(elems);
  listFree(fields);
  layoutFieldList := st;
end;

function alignOf(t: PType): int64;
begin
  alignOf := memType(t)^.align;
end;

{ Lays out the fields of fl from byte en as Free Pascal does under
  $packrecords n: each field at a multiple of the smaller of its alignment
  and n; a variant part (each variant from the same offset) at a multiple
  of the smaller of n and 16. en becomes the end of the last field; align
  the largest alignment used. }
procedure layoutAligned(fl: PFieldList; n: int64; var en, align: int64);
var
  vp: PVariantPart;
  i: longint;
  va, start, mx, e: int64;
  tagType: PType;

  procedure place(f: PDecl; t: PType);
  var
    a: int64;
  begin
    a := alignOf(t);
    if n < a then
      a := n;
    en := (en + a - 1) div a * a;
    f^.cgOffset := en;
    en := en + memType(t)^.size;
    if a > align then
      align := a;
  end;

begin
  for i := 0 to fl^.fixed.count - 1 do
    place(PDecl(listGet(fl^.fixed, i)), PDecl(listGet(fl^.fixed, i))^.fieldType);
  vp := fl^.variant;
  if vp = nil then
    exit;
  if vp^.tag <> nil then
  begin
    tagType := vp^.tag^.fieldType;
    if tagType = nil then
      tagType := vp^.tagType;
    place(vp^.tag, tagType);
  end;
  va := n;
  if va > 16 then
    va := 16;
  start := (en + va - 1) div va * va;
  mx := start;
  for i := 0 to vp^.variants.count - 1 do
  begin
    e := start;
    layoutAligned(PVariant(listGet(vp^.variants, i))^.fields, n, e, align);
    if e > mx then
      mx := e;
  end;
  en := mx;
end;

{ Lays out the fields of a bitpacked record from bit start, as Free
  Pascal does: ordinals take their bitPackedWidth bits, one after another;
  other fields and the variant part start at a byte. Returns the bit after
  the last field. }
function layoutBitPacked(fl: PFieldList; start: int64): int64;
var
  bit, varStart, e, en: int64;
  i: longint;
  vp: PVariantPart;

  procedure place(f: PDecl);
  begin
    if isOrdinal(f^.fieldType) then
    begin
      f^.cgBitOffset := bit;
      bit := bit + bitPackedWidth(f^.fieldType);
      exit;
    end;
    bit := (bit + 7) div 8 * 8;
    f^.cgOffset := bit div 8;
    bit := bit + memType(f^.fieldType)^.size * 8;
  end;

begin
  bit := start;
  for i := 0 to fl^.fixed.count - 1 do
    place(PDecl(listGet(fl^.fixed, i)));
  vp := fl^.variant;
  if vp <> nil then
  begin
    if vp^.tag <> nil then
      place(vp^.tag);
    varStart := (bit + 7) div 8 * 8;
    en := varStart;
    for i := 0 to vp^.variants.count - 1 do
    begin
      e := (layoutBitPacked(PVariant(listGet(vp^.variants, i))^.fields, varStart) + 7)
           div 8 * 8;
      if e > en then
        en := e;
    end;
    bit := en;
  end;
  layoutBitPacked := bit;
end;

{ the field list the layout of the record t follows }
function layoutFieldsOf(t: PType): PFieldList;
begin
  if t^.unionOverlay <> nil then
    layoutFieldsOf := t^.unionOverlay
  else
    layoutFieldsOf := t^.fieldList;
end;

function lowerType(t: PType): PIRType;
var
  bd: TOrdinalBounds;
  name: string;
  bits, en, al, size: int64;
  elems: TPtrList;
begin
  case t^.kind of
    tyInteger: lowerType := irInt(t^.bits);
    tyReal:
      if t^.realBits = 32 then
        lowerType := irFloatT
      else
        lowerType := irDoubleT;
    tyBoolean, tyChar: lowerType := irI8;
    tyWideChar: lowerType := irI16;
    tyEnum: lowerType := irI32;
    tySubrange: lowerType := memType(t^.host);
    tyStringLit: lowerType := irArray(t^.strLength, irI8);
    tyVector: { vector[N] of T (llvm-23.md LB-6): an LLVM vector of T }
      if t^.vecScalable then
        lowerType := irScalableVector(t^.vecCount, memType(t^.vecElement))
      else
        lowerType := irVector(t^.vecCount, memType(t^.vecElement));
    tyArray:
      begin
        bd := getOrdinalBounds(t^.indexType);
        if hasBitElements(t) then { the elements' bits, in whole bytes }
          lowerType := irArray(((bd.hi - bd.lo + 1) * bitPackedWidth(t^.elementType) + 7)
                               div 8, irI8)
        else
          lowerType := irArray(bd.hi - bd.lo + 1, memType(t^.elementType));
      end;
    tyRecord:
      begin
        if t^.declName = nil then
          name := 'record'
        else
          name := 'record.' + nameStr(t^.declName);
        if t^.isBitPackedRecord then
        begin
          bits := layoutBitPacked(layoutFieldsOf(t), 0);
          listInit(elems);
          listAdd(elems, irArray((bits + 7) div 8, irI8));
          lowerType := irStructNamed(name, elems);
          listFree(elems);
        end
        else if fieldAlignment(t) <> 0 then
        begin
          { Free Pascal's layout under $packrecords N (packed: 1), as the
            record's bytes in units of its alignment (which LLVM then gives
            it as a field or an element) }
          en := 0;
          al := 1;
          layoutAligned(layoutFieldsOf(t), fieldAlignment(t), en, al);
          size := (en + al - 1) div al * al;
          listInit(elems);
          listAdd(elems, irArray(size div al, irInt(longint(al * 8))));
          lowerType := irStructNamed(name, elems);
          listFree(elems);
        end
        else
          lowerType := layoutFieldList(layoutFieldsOf(t), name, 0);
      end;
    tyPointer, tyNil, tyFile: lowerType := irPtrT;
    tySet: lowerType := irInt(setStorageBits(t));
    tyShortString: lowerType := irArray(t^.maxLength + 1, irI8);
    tyAnsiString, tyArrayOfConst, tyOpenArray, tyDynArray: lowerType := irPtrT;
    tySpan: lowerType := spanPairT;
    tyRoutine: lowerType := routinePairT;
    tyClass: lowerType := irPtrT; { a reference to the object }
    tyClassRef: lowerType := irPtrT; { a reference to the class's VMT }
    tyTask: lowerType := irPtrT;  { a counted reference to the task }
    tyToken: lowerType := irPtrT; { a counted reference to the token }
    tyIterator: lowerType := irPtrT; { a counted reference to the generator }
    tyInterface: lowerType := routinePairT; { (object, method table) }
  else
    lowerType := irI8;
  end;
end;

{ The in-memory representation of a Pascal type. }
function memType(t: PType): PIRType;
var
  l: PIRType;
begin
  l := PIRType(mapGet(lowered, t^.id));
  if l <> nil then
    exit(l);
  l := lowerType(t);
  mapPut(lowered, t^.id, l);
  memType := l;
end;

function sizeOf_(t: PType): int64;
begin
  sizeOf_ := memType(t)^.size;
end;

procedure layoutBegin(const sourceName, triple, dataLayout: string);
var
  fields: TPtrList;
begin
  irInit(sourceName, triple, dataLayout);
  mapInit(lowered);
  begun := true;
  listInit(fields);
  listAdd(fields, irPtrT);
  listAdd(fields, irPtrT);
  routinePairT := irStructLit(fields);
  listFree(fields);
  listInit(fields);
  listAdd(fields, irPtrT);
  listAdd(fields, irI64);
  spanPairT := irStructLit(fields);
  listFree(fields);
end;

procedure layoutSetTarget(const triple, dataLayout: string);
begin
  targetTriple := triple;
  targetLayout := dataLayout;
  begun := false;
end;

function isX86Triple(const triple: string): boolean;
begin
  isX86Triple := false;
  if length(triple) > 3 then
    isX86Triple := (triple[1] = 'i') and (triple[2] in ['3'..'9']) and
                   (copy(triple, 3, 2) = '86');
end;

function layoutTriple: string;
begin
  layoutTriple := targetTriple;
end;

procedure layoutForget;
begin
  begun := false;
end;

function fieldsHaveSize(fl: PFieldList): boolean; forward;

function hasConstantSize(t: PType): boolean;
begin
  if t = nil then
    exit(false);
  case t^.kind of
    tyError, tyUntyped, tyOpenArray, tyArrayOfConst: hasConstantSize := false;
    tyVector: hasConstantSize := not t^.vecScalable;
    tySubrange: hasConstantSize := hasConstantSize(t^.host);
    tyArray: hasConstantSize := hasConstantSize(t^.elementType);
    tyRecord: hasConstantSize := fieldsHaveSize(t^.fieldList);
  else
    hasConstantSize := true;
  end;
end;

function fieldsHaveSize(fl: PFieldList): boolean;
var
  i: longint;
  vp: PVariantPart;
  tagType: PType;
begin
  for i := 0 to fl^.fixed.count - 1 do
    if not hasConstantSize(PDecl(listGet(fl^.fixed, i))^.fieldType) then
      exit(false);
  vp := fl^.variant;
  if vp <> nil then
  begin
    if vp^.tag <> nil then
    begin
      tagType := vp^.tag^.fieldType;
      if tagType = nil then
        tagType := vp^.tagType;
      if not hasConstantSize(tagType) then
        exit(false);
    end;
    for i := 0 to vp^.variants.count - 1 do
      if not fieldsHaveSize(PVariant(listGet(vp^.variants, i))^.fields) then
        exit(false);
  end;
  fieldsHaveSize := true;
end;

function constantSize(t: PType; var size: int64): boolean;
begin
  constantSize := false;
  if (targetLayout = '') or not hasConstantSize(t) then
    exit;
  if not begun then
    layoutBegin('', targetTriple, targetLayout);
  size := sizeOf_(t);
  constantSize := true;
end;

end.
