{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ pcgen, continued: statements, declarations and the program. Included at
  the end of pcgen's implementation. }

{ --- Read and write --- }

{ Splits off a leading file argument of read/write: returns the PasFile
  and the index of the first value argument; ft: the file type, or nil. }
function fileTarget(const args: TPtrList; input: boolean; var ft: PType;
                    var first: longint): TV;
var
  a: PNode;
begin
  ft := nil;
  first := 0;
  if args.count > 0 then
  begin
    a := PNode(listGet(args, 0));
    if (a^.typ <> nil) and (a^.typ^.kind = tyFile) then
    begin
      ft := a^.typ;
      first := 1;
      exit(loadFile(emitAddress(a)));
    end;
  end;
  if input then
    fileTarget := inputFile
  else
    fileTarget := outputFile;
end;

{ The address of a value convertible to type t: the designator itself if
  it has type t, else a temporary holding the converted value. }
function addressForValue(e: PNode; t: PType): TV;
var
  tmp, v: TV;
begin
  if (e^.typ = t) and (isStructured(t) or isStringType(t)) then
    exit(emitAddress(e));
  if isStructured(t) then
  begin
    tmp := irCreateTemp(memType(t), 'tmp');
    copyAggregate(tmp, emitAddress(e), t);
    exit(tmp);
  end;
  tmp := irCreateTemp(memType(t), 'tmp');
  v := convertForAssign(visitExpr(e), e^.typ, t, e^.b);
  storeScalar(tmp, v, t);
  addressForValue := tmp;
end;

{ The names of enumeration e's values as length-prefixed strings: a private
  constant [N x ptr], one per enumeration type. }
function enumNameTable(e: PType): TV;
var
  g: PTVBox;
  names: TPtrList;
  i: longint;
  n: PName;
begin
  g := PTVBox(mapGet(enumNameTables, e^.id));
  if g = nil then
  begin
    listInit(names);
    for i := 0 to e^.enumValues.count - 1 do
    begin
      n := PDecl(listGet(e^.enumValues, i))^.ident.spelling;
      listAdd(names, irBox(getPStrConstant(n^.chars, 0, n^.len)));
    end;
    g := irBox(irGlobal('.enumnames', 'private', irArray(names.count, irPtrT),
                        irConstArray(irArray(names.count, irPtrT), names),
                        true, true, false, 0));
    listFree(names);
    mapPut(enumNameTables, e^.id, g);
  end;
  enumNameTable := g^;
end;

{ The numbers of enumeration e's values: a private constant [N x i32]. }
function enumNumberTable(e: PType): TV;
var
  g: PTVBox;
  numbers: TPtrList;
  i: longint;
begin
  g := PTVBox(mapGet(enumNumberTables, e^.id));
  if g = nil then
  begin
    listInit(numbers);
    for i := 0 to e^.enumValues.count - 1 do
      listAdd(numbers, irBox(i32c(enumNumber(e, i))));
    g := irBox(irGlobal('.enumnumbers', 'private', irArray(numbers.count, irI32),
                        irConstArray(irArray(numbers.count, irI32), numbers),
                        true, true, false, 0));
    listFree(numbers);
    mapPut(enumNumberTables, e^.id, g);
  end;
  enumNumberTable := g^;
end;

{ write(e) of an enumeration's value (Turbo/FPC): its name, as declared,
  padded on the right to the field width. A value outside the type is a
  runtime error (always, as in Free Pascal). }
procedure emitWriteEnum(const f, v: TV; t, e: PType; const width: TV; loc: TLoc);
var
  x, bad, table, ignored: TV;
begin
  x := toI64(v, t);
  if not e^.enumPlain then { the place of its number among those of the values }
    x := call3(classRuntime('__pas_enum_index', 'i64', 'ptr,i64,i64'),
               enumNumberTable(e), i64c(e^.enumValues.count), x, '');
  bad := irICmp('uge', x, i64c(e^.enumValues.count), '');
  emitRuntimeCheck(bad, 'invalid enumeration value', loc);
  table := enumNameTable(e);
  ignored := call4(classRuntime('__pas_write_enum', 'void', 'ptr,ptr,i64,i32'),
                   f, table, x, width, '');
end;

{ An expression that cannot call Pascal code: its evaluation cannot raise
  an exception, so it is safe to format it into the write buffer. Runtime
  calls (bounds checks, string concatenation) are fine: the end of the
  statement flushes the buffer, or the next statement discards it. }
function simpleWriteExpr(e: PNode): boolean;
begin
  simpleWriteExpr := false;
  if e = nil then
    exit;
  case e^.kind of
    nkParen:
      exit(simpleWriteExpr(e^.inner));
    nkIntegerLit, nkRealLit, nkStringLit:
      exit(true);
    nkNameRef:
      exit((e^.refWith = nil) and (e^.refDecl <> nil) and
           (e^.refDecl^.kind in [dkVar, dkConst]));
    nkUnary:
      if e^.uopDecl = nil then
        exit(simpleWriteExpr(e^.operand));
    nkBinary:
      if (e^.opDecl = nil) and simpleWriteExpr(e^.lhs) and
         simpleWriteExpr(e^.rhs) then
        exit(true);
    nkIndex:
      if (e^.idxProp = nil) and simpleWriteExpr(e^.base) and
         simpleWriteExpr(e^.index) then
        exit(true);
    nkField:
      if (e^.fieldDecl <> nil) and (e^.fieldDecl^.kind = dkField) then
        exit(simpleWriteExpr(e^.base));
  end;
end;

function simpleWriteArg(arg: PNode): boolean;
begin
  simpleWriteArg := false;
  if arg^.kind = nkFormatted then
  begin
    if not simpleWriteExpr(arg^.fmtValue) then
      exit;
    if (arg^.fmtWidth <> nil) and not simpleWriteExpr(arg^.fmtWidth) then
      exit;
    if (arg^.fmtPrecision <> nil) and
       not simpleWriteExpr(arg^.fmtPrecision) then
      exit;
    exit(true);
  end;
  simpleWriteArg := simpleWriteExpr(arg);
end;

procedure emitWriteArg(const f: TV; arg: PNode);
var
  value: PNode;
  width, prec, v, s, b, ignored: TV;
  t: PType;
begin
  value := arg;
  width := i32c(0); { no field width }
  prec := i32c(-1);
  if arg^.kind = nkFormatted then
  begin
    value := arg^.fmtValue;
    width := emitI32(arg^.fmtWidth);
    if arg^.fmtPrecision <> nil then
      prec := emitI32(arg^.fmtPrecision);
  end;
  t := value^.typ;
  if t^.kind = tyAnsiString then
  begin
    s := visitExpr(value);
    astrV3('__pas_write_astr', 'ptr,ptr,i32', f, s, width);
    exit;
  end;
  if t^.kind = tyPointer then { a pchar: the C string it points to }
  begin
    s := visitExpr(value);
    astrV3('__pas_write_cstr', 'ptr,ptr,i32', f, s, width);
    exit;
  end;
  if t^.kind = tyShortString then
  begin
    s := emitPStr(value);
    rtv3('__pas_write_pstr', f, s, width);
    exit;
  end;
  if isStringType(t) then
  begin
    s := emitAddress(value);
    rtv4('__pas_write_str', f, s, i64c(getStringLength(t)), width);
    exit;
  end;
  v := visitExpr(value);
  if t^.kind = tyReal then
    rtv4('__pas_write_real', f, toDouble(v, t), width, prec)
  else if isCharBase(t) then
    rtv3('__pas_write_char', f, v, width)
  else if getBase(t)^.kind = tyWideChar then
    rtv3('__pas_write_char', f, wideToChar(v), width)
  else if isBoolBase(t) then
  begin
    b := irCast('zext', v, irI32, '');
    rtv3('__pas_write_bool', f, b, width);
  end
  else if getBase(t)^.kind = tyEnum then
    emitWriteEnum(f, v, t, getBase(t), width, value^.b)
  else if isQWord(getBase(t)) then
    ignored := call3(classRuntime('__pas_write_uint', 'void', 'ptr,i64,i32'),
                     f, v, width, '')
  else
    rtv3('__pas_write_int', f, toI64(v, t), width);
end;

{ Appends a compile-time constant write argument to a merged literal. Only
  ordinals: a real would need the runtime's exact formatting. }
function appendWriteConst(arg: PNode; var text: TBuf): boolean;
begin
  appendWriteConst := false;
  if arg^.kind = nkStringLit then
  begin
    if arg^.strWide <> 0 then
      exit;
    bufAddChars(text, arg^.strValue^.chars, 0, arg^.strValue^.len);
    exit(true);
  end;
  if arg^.kind = nkIntegerLit then
  begin
    if (arg^.typ = nil) or not isIntegerLike(arg^.typ) then
      exit;
    if isQWord(arg^.typ) then
      bufAdd(text, uintToStr(arg^.intValue))
    else
      bufAdd(text, intToStr(arg^.intValue));
    exit(true);
  end;
end;

procedure emitWrite(s: PNode; isWriteln: boolean);
var
  ft: PType;
  f, a: TV;
  first, i, j: longint;
  arg: PNode;
  text: TBuf;
  last, batch, newlineWritten: boolean;
begin
  f := fileTarget(s^.args, false, ft, first);
  if (ft <> nil) and not ft^.isText then
  begin
    for i := first to s^.args.count - 1 do
    begin
      a := addressForValue(PNode(listGet(s^.args, i)), ft^.fileElement);
      rtv2('__pas_write_elem', f, a);
    end;
    exit;
  end;
  batch := true;
  for i := first to s^.args.count - 1 do
    if not simpleWriteArg(PNode(listGet(s^.args, i))) then
    begin
      batch := false;
      break;
    end;
  if batch then
    rtv1('__pas_write_begin', f)
  else
    rtv1('__pas_write_discard', f);
  { adjacent string, character and ordinal literals become one write; a
    trailing literal of writeln gets the newline (items 19 and 2) }
  newlineWritten := false;
  i := first;
  while i < s^.args.count do
  begin
    bufInit(text);
    j := i;
    while j < s^.args.count do
    begin
      arg := PNode(listGet(s^.args, j));
      if not appendWriteConst(arg, text) then
        break;
      j := j + 1;
    end;
    if j > i then
    begin
      last := j = s^.args.count;
      if last and isWriteln then
        bufAddChar(text, #10);
      a := globalString(text.data, 0, text.len, '.str');
      rtv4('__pas_write_str', f, a, i64c(text.len), i32c(0));
      bufFree(text);
      if last and isWriteln then
      begin
        newlineWritten := true;
        break;
      end;
      i := j;
      continue;
    end;
    bufFree(text);
    emitWriteArg(f, PNode(listGet(s^.args, i)));
    i := i + 1;
  end;
  if isWriteln and not newlineWritten then
    rtv1('__pas_writeln', f);
  if batch then
    rtv1('__pas_write_end', f);
end;

procedure emitReadArg(const f: TV; arg: PNode);
var
  t: PType;
  addr, v, x, bad: TV;
  wide: boolean;
  tb: TOrdinalBounds;
  minV, maxV: int64;
begin
  t := arg^.typ;
  addr := emitAddress(arg);
  if t^.kind = tyAnsiString then
  begin
    astrV2('__pas_read_astr', 'ptr,ptr', f, addr);
    exit;
  end;
  if t^.kind = tyShortString then
  begin
    rtv3('__pas_read_str', f, addr, i32c(t^.maxLength));
    exit;
  end;
  if t^.kind = tyReal then
  begin
    irStore(fromDouble(call1(rtFn('__pas_read_real'), f, ''), t), addr);
    exit;
  end;
  if isCharBase(t) then
  begin
    v := call1(rtFn('__pas_read_char'), f, '');
    emitRangeCheck(v, getBase(t), t, arg^.b);
    irStore(v, addr);
    exit;
  end;
  if isQWord(t) then { all of 0 .. 2^64-1 }
  begin
    v := call1(classRuntime('__pas_read_uint64', 'i64', 'ptr'), f, '');
    irStore(v, addr);
    exit;
  end;
  { integers: read as i32 (or i64 if needed), then checked against the
    target type }
  wide := (intBits(t) = 64) or not isSignedOrdinal(t);
  if wide then
  begin
    v := call1(rtFn('__pas_read_int64'), f, '');
    minV := -9223372036854775807 - 1;
    maxV := 9223372036854775807;
  end
  else
  begin
    v := call1(rtFn('__pas_read_int'), f, '');
    minV := -2147483648;
    maxV := 2147483647;
  end;
  x := irCast('sext', v, irI64, '');
  tb := getOrdinalBounds(t);
  if rangeChecks(arg^.b) and ((tb.lo > minV) or (tb.hi < maxV)) then
  begin
    bad := outsideRange(x, tb.lo, tb.hi);
    emitRuntimeCheck(bad, 'value out of range', arg^.b);
  end;
  irStore(irCast('trunc', x, regType(t), ''), addr);
end;

procedure emitRead(s: PNode; isReadln: boolean);
var
  ft, elem: PType;
  f, tmp, v, addr: TV;
  first, i: longint;
  arg: PNode;
begin
  f := fileTarget(s^.args, true, ft, first);
  if (ft <> nil) and not ft^.isText then
  begin
    elem := ft^.fileElement;
    for i := first to s^.args.count - 1 do
    begin
      arg := PNode(listGet(s^.args, i));
      if arg^.typ = elem then
      begin
        rtv2('__pas_read_elem', f, emitAddress(arg));
        continue;
      end;
      tmp := irCreateTemp(memType(elem), 'tmp');
      rtv2('__pas_read_elem', f, tmp);
      v := convertForAssign(loadScalar(tmp, elem, ''), elem, arg^.typ, arg^.b);
      addr := emitAddress(arg);
      storeScalarEx(addr, v, arg^.typ, not isAliasedExpr(arg, true));
    end;
    exit;
  end;
  for i := first to s^.args.count - 1 do
    emitReadArg(f, PNode(listGet(s^.args, i)));
  if isReadln then
    rtv1('__pas_readln', f);
end;

{ pack(a, i, z) / unpack(z, a, i): packed and unpacked arrays share a
  representation, so both are a bounds-checked memcpy. }
procedure emitPackUnpack(s: PNode; isPack: boolean);
var
  unpacked, index, packed_: PNode;
  ua, pa: PType;
  ub, pb: TOrdinalBounds;
  count, bytes: int64;
  i, bad, offset, base, elem, packedAddr: TV;
begin
  if isPack then
  begin
    unpacked := PNode(listGet(s^.args, 0));
    index := PNode(listGet(s^.args, 1));
    packed_ := PNode(listGet(s^.args, 2));
  end
  else
  begin
    packed_ := PNode(listGet(s^.args, 0));
    unpacked := PNode(listGet(s^.args, 1));
    index := PNode(listGet(s^.args, 2));
  end;
  ua := unpacked^.typ;
  pa := packed_^.typ;
  ub := getOrdinalBounds(ua^.indexType);
  pb := getOrdinalBounds(pa^.indexType);
  count := pb.hi - pb.lo + 1;
  i := toI64(visitExpr(index), index^.typ);
  if rangeChecks(index^.b) then
  begin
    bad := outsideRange(i, ub.lo, ub.hi - count + 1);
    if isPack then
      emitRuntimeCheck(bad, '''pack'' index out of range', index^.b)
    else
      emitRuntimeCheck(bad, '''unpack'' index out of range', index^.b);
  end;
  base := emitAddress(unpacked);
  offset := irBin('sub', i, i64c(ub.lo), '');
  elem := irGEP2(memType(ua), base, i64c(0), offset, '');
  packedAddr := emitAddress(packed_);
  bytes := count * sizeOf_(ua^.elementType);
  if isPack then
    emitMemCpy(packedAddr, elem, i64c(bytes))
  else
    emitMemCpy(elem, packedAddr, i64c(bytes));
end;

{ --- goto --- }

function labelBlock(l: PDecl): PIRBlock;
begin
  if l^.cgBlock = nil then
    l^.cgBlock := irNewBlock('label.' + nm(l^.ident.name));
  labelBlock := PIRBlock(l^.cgBlock);
end;

function hasNonLocalLabels(blk: PBlock): boolean;
var
  i: longint;
  d: PDecl;
begin
  hasNonLocalLabels := false;
  for i := 0 to blk^.decls.count - 1 do
  begin
    d := PDecl(listGet(blk^.decls, i));
    if (d^.kind = dkLabel) and d^.labelNonLocal then
      exit(true);
  end;
end;

function stmtHasTry(s: PNode): boolean;
var
  i: longint;
  arm: PCaseArm;
begin
  stmtHasTry := false;
  if s = nil then
    exit;
  case s^.kind of
    nkTry, nkScope:
      exit(true);
    nkVarDecl: { (owned variables, and those finalized with their block) }
      for i := 0 to s^.vdVars.count - 1 do
        if PDecl(listGet(s^.vdVars, i))^.isOwned or
           hasBlockLifetime(PDecl(listGet(s^.vdVars, i))) then
          exit(true);
    nkDestructure:
      for i := 0 to s^.dsVars.count - 1 do
        if hasBlockLifetime(PDecl(listGet(s^.dsVars, i))) then
          exit(true);
    nkCompound, nkRepeat:
      for i := 0 to s^.stmts.count - 1 do
        if stmtHasTry(PNode(listGet(s^.stmts, i))) then
          exit(true);
    nkIf:
      exit(stmtHasTry(s^.thenStmt) or stmtHasTry(s^.elseStmt));
    nkWhile:
      exit(stmtHasTry(s^.thenStmt));
    nkFor:
      exit(stmtHasTry(s^.forBody));
    nkForIn:
      exit(((s^.inInline <> nil) and hasBlockLifetime(s^.inInline)) or
           stmtHasTry(s^.inBody));
    nkCase:
      begin
        for i := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, i));
          if stmtHasTry(arm^.body) then
            exit(true);
        end;
        for i := 0 to s^.elseBody.count - 1 do
          if stmtHasTry(PNode(listGet(s^.elseBody, i))) then
            exit(true);
      end;
    nkWith:
      exit(stmtHasTry(s^.withBody));
    nkLabeled:
      exit(stmtHasTry(s^.lblBody));
  end;
end;

{ At the entry of a block targeted by non-local gotos:
  switch (_setjmp(buf)) case k: goto label_k }
procedure emitSetJmpDispatch(blk: PBlock; const buf: TV);
var
  r: TV;
  start: PIRBlock;
  sw: PIRInst;
  i: longint;
  d: PDecl;
begin
  r := call1(rtFn(setJmpName), buf, 'jmp');
  start := irNewBlock('body');
  sw := irSwitch(r, start);
  for i := 0 to blk^.decls.count - 1 do
  begin
    d := PDecl(listGet(blk^.decls, i));
    if (d^.kind = dkLabel) and d^.labelNonLocal then
      irAddCase(sw, i32c(d^.labelIndex), labelBlock(d));
  end;
  irSetInsertPoint(start);
end;

{ --- Statements --- }

{ The innermost cleanup (a PCleanup), or nil. }
function topCleanup: pointer;
begin
  if cleanups.count = 0 then
    topCleanup := nil
  else
    topCleanup := listGet(cleanups, cleanups.count - 1);
end;

procedure pushLoop(continueB, breakB: PIRBlock);
begin
  listAdd(loopBlocks, continueB);
  listAdd(loopBlocks, breakB);
  listAdd(loopBlocks, topCleanup);
end;

procedure popLoop;
var
  ignored: pointer;
begin
  ignored := listPop(loopBlocks);
  ignored := listPop(loopBlocks);
  ignored := listPop(loopBlocks);
end;

{ Branches to target (exit, break, continue), leaving the cleanups inside
  stopAt (nil: all of them) on the way. }
procedure emitJump(target: PIRBlock; stopAt: pointer);
var
  i: longint;
  c: PCleanup;
  cont: PIRBlock;
begin
  i := cleanups.count;
  while (i > 0) and (listGet(cleanups, i - 1) <> stopAt) do
  begin
    c := PCleanup(listGet(cleanups, i - 1));
    excCall1('__pas_exc_pop', c^.frame);
    if c^.kind = clHandler then
      excCall1('__pas_free_object', c^.obj)
    else if c^.kind = clFinally then
    begin
      irStore(i32c(2 + c^.exits.count), c^.state);
      cont := irNewBlock('finally.cont');
      listAdd(c^.exits, cont);
      irBr(c^.finallyB);
      irSetInsertPoint(cont);
    end;
    i := i - 1;
  end;
  irBr(target);
end;

function newCleanup(kind: TCleanupKind; const frame: TV): PCleanup;
var
  c: PCleanup;
begin
  c := PCleanup(arenaAlloc(sizeof(TCleanup)));
  c^.kind := kind;
  c^.frame := frame;
  c^.obj := irNull;
  c^.state := irNull;
  c^.finallyB := nil;
  listInit(c^.exits);
  newCleanup := c;
end;

{ The property an assignment targets, or nil. }
function assignedProperty(target: PNode): PDecl;
begin
  assignedProperty := nil;
  if (target^.kind = nkNameRef) and (target^.refDecl^.kind = dkProperty) then
    assignedProperty := target^.refDecl
  else if (target^.kind = nkField) and (target^.fieldDecl <> nil) and
          (target^.fieldDecl^.kind = dkProperty) then
    assignedProperty := target^.fieldDecl
  else if target^.kind = nkIndex then
    assignedProperty := target^.idxProp;
end;

{ target := value for a property target: stores into its field or calls
  its write procedure. }
procedure emitPropertyWrite(p: PDecl; target, value: PNode);
var
  obj, addr, ignored: TV;
  c: PType;
  args, noIndexes: TPtrList;
begin
  if p^.propIsClass then { a class variable or a static method }
  begin
    if p^.writeDecl^.kind = dkRoutine then
    begin
      listInit(noIndexes);
      if target^.kind = nkIndex then
        accessorArgs(p, target^.idxArgs, value, args)
      else
        accessorArgs(p, noIndexes, value, args);
      ignored := emitCall(p^.writeDecl, args);
      exit;
    end;
    addr := PTVBox(p^.writeDecl^.cgValue)^;
  end
  else
  begin
    if target^.kind = nkIndex then
      obj := propertyObject(target, c)
    else if target^.kind = nkNameRef then
    begin
      obj := withBase(target^.refWith);
      c := target^.refWith^.rec^.typ;
    end
    else
    begin
      if target^.base^.typ^.kind = tyInterface then { its setter }
      begin
        listInit(noIndexes);
        accessorArgs(p, noIndexes, value, args);
        ignored := emitInterfaceCall(p^.writeDecl, target^.base, target^.fieldName.loc,
                                     args);
        exit;
      end;
      obj := memberObject(target^.base);
      c := target^.base^.typ;
    end;
    if p^.writeDecl^.kind = dkRoutine then
    begin
      listInit(noIndexes);
      if target^.kind = nkIndex then
        accessorArgs(p, target^.idxArgs, value, args)
      else
        accessorArgs(p, noIndexes, value, args);
      ignored := emitMethodCall(p^.writeDecl, obj, args, false, target^.b);
      listFree(args);
      exit;
    end;
    addr := fieldAddress(obj, c, p^.writeDecl);
  end;
  storeExpr(addr, p^.propType, value);
end;

{ If value is target + x, for a short string variable target named in both
  places: x. }
function appendedTo(target, value: PNode): PNode;
var
  l: PNode;
begin
  appendedTo := nil;
  if (target^.kind <> nkNameRef) or (value^.kind <> nkBinary) or (value^.bop <> boAdd) or
     (value^.opDecl <> nil) or (value^.typ^.kind <> tyShortString) then
    exit;
  l := value^.lhs;
  if (l^.kind <> nkNameRef) or (target^.refDecl = nil) or (target^.refDecl^.kind <> dkVar) or
     (l^.refDecl <> target^.refDecl) or (target^.refWith <> nil) or (l^.refWith <> nil) then
    exit;
  appendedTo := value^.rhs;
end;

function skipParensNode(e: PNode): PNode;
begin
  while e^.kind = nkParen do
    e := e^.inner;
  skipParensNode := e;
end;

function isTargetNameNode(e: PNode; d: PDecl): boolean;
begin
  e := skipParensNode(e);
  isTargetNameNode := (e^.kind = nkNameRef) and (e^.refDecl = d) and
                      (e^.refWith = nil);
end;

{ Is e, after parentheses and ansistring casts, the variable d itself? }
function isDirectTargetRefNode(e: PNode; d: PDecl): boolean;
begin
  e := skipParensNode(e);
  if (e^.kind = nkCall) and (e^.typ <> nil) and (e^.typ^.kind = tyAnsiString) and
     (e^.args.count = 1) and
     (e^.isVarCast or ((e^.callDecl <> nil) and (e^.callDecl^.kind = dkType))) then
    exit(isDirectTargetRefNode(PNode(listGet(e^.args, 0)), d));
  isDirectTargetRefNode := isTargetNameNode(e, d);
end;

{ The right operands of a left-nested ansistring addition whose leftmost
  operand is d: s + a + b gives a and b. }
function ansiAppends(value: PNode; d: PDecl; var parts: TPtrList): boolean;
begin
  ansiAppends := false;
  if (value^.kind <> nkBinary) or (value^.bop <> boAdd) or
     (value^.opDecl <> nil) or (value^.typ^.kind <> tyAnsiString) then
    exit;
  if not isTargetNameNode(value^.lhs, d) then
    if not ansiAppends(value^.lhs, d, parts) then
      exit;
  listAdd(parts, value^.rhs);
  ansiAppends := true;
end;

{ A fresh ansistring result (call, +, Copy/Concat, or char/pchar/shortstring
  conversion): its reference can move directly into an assignment target via
  __pas_astr_take instead of holding a temporary and recounting 1 -> 2 -> 1. }
function isFreshAnsiCall(value: PNode): boolean;
begin
  isFreshAnsiCall := false;
  value := skipParensNode(value);
  if value^.typ = nil then
    exit;
  if value^.typ^.kind <> tyAnsiString then
  begin
    if (value^.kind = nkStringLit) then
      exit(false);
    if unwrapConst(value)^.kind = nkNameRef then
      if (unwrapConst(value)^.refDecl <> nil) and
         (unwrapConst(value)^.refDecl^.kind = dkConst) and
         (unwrapConst(value)^.refDecl^.constValue.kind = ckString) then
        exit(false);
    exit(true);
  end;
  if value^.kind = nkBinary then
    exit((value^.bop = boAdd) and (value^.opDecl = nil));
  if value^.kind = nkInherited then
    exit(true);
  if not (value^.kind in [nkCall, nkIndirectCall]) or value^.isVarCast or
     (value^.methodCast <> 0) then
    exit;
  if (value^.calleeExpr <> nil) or (value^.callValue <> nil) then
    exit(true);
  if value^.callDecl <> nil then
  begin
    if value^.callDecl^.kind = dkBuiltin then
      exit((value^.callDecl^.builtin = bkCopy) or
           ((value^.callDecl^.builtin = bkConcat) and (value^.args.count >= 2)));
    if value^.callDecl^.kind in [dkRoutine, dkVar] then
      exit(true);
  end;
end;

function canMoveAnsiLocalToResult(tv, value: PNode; dV: PDecl;
                                  tailMove: boolean): boolean;
var
  n: PNode;
  lv, p: PDecl;
  i: longint;
begin
  canMoveAnsiLocalToResult := false;
  if not tailMove or (dV = nil) or (curRoutine = nil) or not curRoutine^.isFunction or
     (curRoutine^.asyncType <> nil) or (curRoutine^.iterType <> nil) or
     (cleanups.count > 0) or (dV <> curRoutine^.resultVar) then
    exit;
  n := skipParensNode(value);
  if (n^.kind <> nkNameRef) or (n^.refWith <> nil) or (n^.refDecl = nil) or
     (n^.refDecl^.kind <> dkVar) then
    exit;
  lv := n^.refDecl;
  if (lv = dV) or (lv^.varType^.kind <> tyAnsiString) or
     lv^.captured or lv^.cgBorrowedAnsi or (lv^.absTarget <> nil) or
     ((lv^.init <> nil) and not lv^.isInitVar) or
     (lv^.varKind in [vkConstParam, vkVarParam]) or lv^.isOut or
     isByRef(lv) then
    exit;
  for i := 0 to curRoutine^.params.count - 1 do
    if PDecl(listGet(curRoutine^.params, i)) = lv then
      exit(true);
  for i := 0 to curRoutine^.body^.decls.count - 1 do
  begin
    p := PDecl(listGet(curRoutine^.body^.decls, i));
    if p = lv then
      exit(true);
  end;
end;

procedure emitAnsiAssign(hasDst: boolean; const inDst: TV; target: PNode;
                         dV: PDecl; value: PNode; tailMove: boolean);
var
  dst, srcAddr, v: TV;
  take: boolean;
  lv: PDecl;
  tt: PType;
begin
  if canMoveAnsiLocalToResult(target, value, dV, tailMove) then
  begin
    lv := skipParensNode(value)^.refDecl;
    srcAddr := varAddress(lv);
    v := irLoad(irPtrT, srcAddr, 'ansi.move');
    irStore(irZero(irPtrT), srcAddr);
    dst := inDst;
    if not hasDst then
      dst := emitAddress(target);
    astrV2('__pas_astr_take', 'ptr,ptr', dst, v);
    exit;
  end;
  take := isFreshAnsiCall(value) and ((target = nil) or (target^.kind = nkNameRef));
  if take then
  begin
    noHoldAnsiResult := true;
    tookAnsiResult := false;
  end;
  v := emitAnsi(value);
  if take then
  begin
    noHoldAnsiResult := false;
    take := tookAnsiResult;
  end;
  dst := inDst;
  if not hasDst then
    dst := emitAddress(target);
  if take then
  begin
    astrV2('__pas_astr_take', 'ptr,ptr', dst, v);
    exit;
  end;
  if dV <> nil then
    tt := dV^.varType
  else
    tt := target^.typ;
  storeValue(dst, v, tt);
end;

function isFreshDynCall(value: PNode): boolean;
begin
  isFreshDynCall := false;
  value := skipParensNode(value);
  if (value^.typ = nil) or (value^.typ^.kind <> tyDynArray) then
    exit;
  if value^.kind in [nkInherited, nkIndirectCall, nkMove] then
    exit(true);
  if (value^.kind <> nkCall) or value^.isVarCast or (value^.methodCast <> 0) then
    exit;
  if value^.callValue <> nil then
    exit(true);
  if value^.callDecl <> nil then
  begin
    if value^.callDecl^.kind = dkBuiltin then
      exit(value^.callDecl^.builtin = bkCopy);
    if value^.callDecl^.kind in [dkRoutine, dkVar] then
      exit(true);
  end;
end;

function canMoveDynLocalToResult(tv, value: PNode; dV: PDecl;
                                  tailMove: boolean): boolean;
var
  n: PNode;
  lv, p: PDecl;
  i: longint;
begin
  canMoveDynLocalToResult := false;
  if not tailMove or (dV = nil) or (curRoutine = nil) or not curRoutine^.isFunction or
     (curRoutine^.asyncType <> nil) or (curRoutine^.iterType <> nil) or
     (cleanups.count > 0) or (dV <> curRoutine^.resultVar) then
    exit;
  n := skipParensNode(value);
  if (n^.kind <> nkNameRef) or (n^.refWith <> nil) or (n^.refDecl = nil) or
     (n^.refDecl^.kind <> dkVar) then
    exit;
  lv := n^.refDecl;
  if (lv = dV) or (lv^.varType^.kind <> tyDynArray) or
     lv^.captured or lv^.cgBorrowedAnsi or (lv^.absTarget <> nil) or
     ((lv^.init <> nil) and not lv^.isInitVar) or
     (lv^.varKind in [vkConstParam, vkVarParam]) or lv^.isOut or
     isByRef(lv) then
    exit;
  for i := 0 to curRoutine^.params.count - 1 do
    if PDecl(listGet(curRoutine^.params, i)) = lv then
      exit(true);
  for i := 0 to curRoutine^.body^.decls.count - 1 do
  begin
    p := PDecl(listGet(curRoutine^.body^.decls, i));
    if p = lv then
      exit(true);
  end;
end;

{ v (nil: nothing) was written: its copy, if any, is made again. To be called
  after everything that writes a variable that initDynCopies chose. }
procedure refreshDynCopy(v: PDecl);
var
  data: TV;
begin
  if (v = nil) or (v^.cgArrData = nil) then
    exit;
  data := irLoad(irPtrT, varAddress(v), 'data');
  irStore(data, PTVBox(v^.cgArrData)^);
  irStore(dynLength(data), PTVBox(v^.cgArrLen)^);
end;

procedure emitDynAssign(hasDst: boolean; const inDst: TV; target: PNode;
                        dV: PDecl; value: PNode; tailMove: boolean);
var
  dst, srcAddr, v: TV;
  take: boolean;
  lv: PDecl;
  tt, elem: PType;
begin
  if dV <> nil then
    tt := dV^.varType
  else
    tt := target^.typ;
  elem := tt^.dynElement;
  if canMoveDynLocalToResult(target, value, dV, tailMove) then
  begin
    lv := skipParensNode(value)^.refDecl;
    srcAddr := varAddress(lv);
    v := irLoad(irPtrT, srcAddr, 'dyn.move');
    irStore(irZero(irPtrT), srcAddr);
    dst := inDst;
    if not hasDst then
      dst := emitAddress(target);
    if not dynMayRaise(elem) then
      irSetNextCallNoRaise;
    if not isManaged(elem) and (v.kind <> vkNull) then
      astrV2('__pas_dyn_take_pod', 'ptr,ptr', dst, v)
    else
      astrV2('__pas_dyn_take', 'ptr,ptr', dst, v);
    refreshDynCopy(lv);
    refreshDynCopy(dV);
    exit;
  end;
  take := isFreshDynCall(value) and ((target = nil) or (target^.kind = nkNameRef));
  if take then
  begin
    noHoldDynResult := true;
    tookDynResult := false;
  end;
  v := convertForAssign(visitExpr(value), value^.typ, tt, value^.b);
  if take then
  begin
    noHoldDynResult := false;
    take := tookDynResult;
  end;
  dst := inDst;
  if not hasDst then
    dst := emitAddress(target);
  if take then
  begin
    if not dynMayRaise(elem) then
      irSetNextCallNoRaise;
    if not isManaged(elem) and (v.kind <> vkNull) then
      astrV2('__pas_dyn_take_pod', 'ptr,ptr', dst, v)
    else
      astrV2('__pas_dyn_take', 'ptr,ptr', dst, v);
  end
  else
    storeValue(dst, v, tt);
  refreshDynCopy(dV);
end;

function emitResultInPlace(target, value: PNode; tt: PType): boolean; forward;

{ Ranges of local variables (optimization3 item 4); after the pin
  analysis. }
function constIntOf(e: PNode; var value: int64): boolean; forward;
procedure emitAssert(s: PNode); forward;
procedure emitContracts(r: PDecl; isEnsures, always: boolean); forward;
procedure emitOldValues(r: PDecl); forward;
procedure emitClauseCheck(const cond: TV; const text: string; loc: TLoc); forward;
procedure initLoopMeasures(const body: TPtrList); forward;
procedure emitLoopClause(s: PNode; isDecreases: boolean); forward;
procedure paStmt(s: PNode; var used, written: TPtrList;
                 collectUsed, collectWritten: boolean); forward;
procedure setVarRange(v: PDecl; known: boolean; lo, hi: int64); forward;
procedure rangeLocalsWrittenBy(s: PNode; var outl: TPtrList); forward;
procedure forgetRanges(const l: TPtrList); forward;
procedure realLocalsWrittenBy(s: PNode; var outl: TPtrList); forward;
procedure forgetRealBounds(const l: TPtrList); forward;
procedure setRealFloatBound(v: PDecl; nonNeg, nonZero: boolean; minPos: double); forward;
function accumulatorSteps(s: PNode; v: PDecl; const written: TPtrList;
                          var dLo, dHi: int64): boolean; forward;
function forBoundRange(const val: TV; e: PNode; varTy: PType;
                       var lo, hi: int64): boolean; forward;
procedure initRangeLocals(r: PDecl); forward;
procedure endRangeLocals; forward;
function matchLengthExpr(e: PNode): PDecl; forward;
function matchVarPlusConst(e: PNode; var v: PDecl; var off: int64): boolean; forward;
procedure invalidateRangeLocalLength(v: PDecl); forward;
procedure invalidateDynBase(base: PDecl); forward;
function dynKeyMutatedIn(s: PNode; base, baseIdx: PDecl;
                         skipStmt: PNode): boolean; forward;
function matchHighOrLenExpr(e: PNode; var base, baseIdx: PDecl;
                            var extraSlack: int64): boolean; forward;
function monotonicNonNegSteps(s: PNode; v: PDecl): boolean; forward;
function monotonicNonPosSteps(s: PNode; v: PDecl): boolean; forward;
function maxVarDrop(s: PNode; v: PDecl; var drop: int64): boolean; forward;
function findLoopAppendSetLength(body: PNode; var outArr: PDecl;
                                 var resizeStmt: PNode): boolean; forward;
function nonNegModLoop(s: PNode; v: PDecl; initHi: int64;
                       const written: TPtrList; var outM: int64): boolean; forward;

procedure visitAssignInner(s: PNode);
var
  fresh: boolean;
  more: PNode;
  target, value: PNode;
  tt: PType;
  dst, src, pair, v: TV;
  p: PDecl;
  tailMove, safe, c0, c1: boolean;
  dV: PDecl;
  parts, vals: TPtrList;
  k: longint;
  v0, v1, ptrs, lens, slot: TV;
  ptrArrT, lenArrT: PIRType;
begin
  tailMove := atRoutineTail;
  atRoutineTail := false;
  target := s^.target;
  value := s^.value;
  tt := target^.typ;
  p := assignedProperty(target);
  if p <> nil then
  begin
    emitPropertyWrite(p, target, value);
    exit;
  end;
  if tt^.kind = tyShortString then
  begin
    dst := emitAddress(target);
    more := appendedTo(target, value);
    if more <> nil then
    begin
      { s := s + x: x goes to the end of s, without a temporary }
      src := emitPStr(more);
      astrV3('__pas_str_append', 'ptr,i32,ptr', dst, i32c(tt^.maxLength), src);
      exit;
    end;
    emitStringAssign(dst, tt, value);
    exit;
  end;
  if tt^.kind = tyAnsiString then
  begin
    dV := nil;
    if (target^.kind = nkNameRef) and (target^.refWith = nil) and
       (target^.refDecl <> nil) and (target^.refDecl^.kind = dkVar) then
      dV := target^.refDecl;
    if (dV <> nil) and dV^.cgSliceLocal then
    begin
      emitSliceExpr(value, v0, v1);
      irStore(v0, PTVBox(dV^.cgSlicePtr)^);
      irStore(v1, PTVBox(dV^.cgSliceLen)^);
      exit;
    end;
    listInit(parts);
    if (dV <> nil) and ansiAppends(value, dV, parts) then
    begin
      if parts.count = 1 then
      begin
        { s := s + x: x goes to the end of s, in place when s is unique }
        dst := emitAddress(target);
        more := PNode(listGet(parts, 0));
        if isCharLike(more^.typ) then
          astrV2('__pas_astr_append_char', 'ptr,i8', dst, emitCharValue(more))
        else
          astrV2('__pas_astr_append', 'ptr,ptr', dst, emitAnsi(more));
        listFree(parts);
        exit;
      end;
      { s + a + b ...: evaluate every part before changing s, then append
        them in order. (A bare s among the parts would read it after the
        first append; keep the general concatenation for that.) }
      safe := true;
      for k := 0 to parts.count - 1 do
        if isDirectTargetRefNode(PNode(listGet(parts, k)), dV) then
          safe := false;
      if safe then
      begin
        dst := emitAddress(target);
        if (parts.count = 2) and
           ((not isCharLike(PNode(listGet(parts, 0))^.typ)) or
            (not isCharLike(PNode(listGet(parts, 1))^.typ))) then
        begin
          c0 := isCharLike(PNode(listGet(parts, 0))^.typ);
          c1 := isCharLike(PNode(listGet(parts, 1))^.typ);
          if c0 then
            v0 := emitCharValue(PNode(listGet(parts, 0)))
          else
            v0 := emitAnsi(PNode(listGet(parts, 0)));
          if c1 then
            v1 := emitCharValue(PNode(listGet(parts, 1)))
          else
            v1 := emitAnsi(PNode(listGet(parts, 1)));
          if (not c0) and c1 then
            astrV3('__pas_astr_append_sc', 'ptr,ptr,i8', dst, v0, v1)
          else if c0 and (not c1) then
            astrV3('__pas_astr_append_cs', 'ptr,i8,ptr', dst, v0, v1)
          else
            astrV3('__pas_astr_append2', 'ptr,ptr,ptr', dst, v0, v1);
          listFree(parts);
          exit;
        end;
        listInit(vals);
        for k := 0 to parts.count - 1 do
        begin
          more := PNode(listGet(parts, k));
          if isCharLike(more^.typ) then
            listAdd(vals, irBox(emitCharPiece(more)))
          else
            listAdd(vals, irBox(emitAnsi(more)));
        end;
        ptrArrT := irArray(parts.count, irPtrT);
        lenArrT := irArray(parts.count, irI64);
        ptrs := irCreateTemp(ptrArrT, 'append.ptrs');
        lens := irCreateTemp(lenArrT, 'append.lens');
        for k := 0 to vals.count - 1 do
        begin
          more := PNode(listGet(parts, k));
          slot := irGEP2(ptrArrT, ptrs, i64c(0), i64c(k), '');
          irStore(PTVBox(listGet(vals, k))^, slot);
          slot := irGEP2(lenArrT, lens, i64c(0), i64c(k), '');
          if isCharLike(more^.typ) then
            irStore(i64c(1), slot)
          else
            irStore(i64c(-1), slot);
        end;
        astrV4('__pas_astr_append_n', 'ptr,ptr,ptr,i64', dst, ptrs, lens,
               i64c(parts.count));
        listFree(vals);
        listFree(parts);
        exit;
      end;
    end;
    listFree(parts);
    if (dV <> nil) and (value^.kind = nkBinary) and (value^.bop = boAdd) and
       (value^.opDecl = nil) and isTargetNameNode(value^.rhs, dV) then
    begin
      { s := x + s: x goes to the front of s, in place when s is unique and
        has spare capacity }
      dst := emitAddress(target);
      more := value^.lhs;
      if isCharLike(more^.typ) then
        astrV2('__pas_astr_prepend_char', 'ptr,i8', dst, emitCharValue(more))
      else
        astrV2('__pas_astr_prepend', 'ptr,ptr', dst, emitAnsi(more));
      exit;
    end;
    emitAnsiAssign(false, irZero(irPtrT), target, dV, value, tailMove);
    exit;
  end;
  if tt^.kind = tyDynArray then
  begin
    dV := nil;
    if (target^.kind = nkNameRef) and (target^.refWith = nil) and
       (target^.refDecl <> nil) and (target^.refDecl^.kind = dkVar) then
      dV := target^.refDecl;
    emitDynAssign(false, irZero(irPtrT), target, dV, value, tailMove);
    exit;
  end;
  if tt^.kind = tySpan then
  begin
    dst := emitAddress(target);
    spanKeptInVar := true;
    v := emitSpanValue(value, not tt^.spanReadOnly);
    spanKeptInVar := false;
    storeValue(dst, v, tt);
    exit;
  end;
  if isStructured(tt) then
  begin
    if emitResultInPlace(target, value, tt) then
      exit;
    fresh := s = initializingAssign;
    dst := emitAddress(target);
    src := emitAddress(value);
    copyValueEx(dst, src, tt, fresh);
    exit;
  end;
  if tt^.kind = tyRoutine then
  begin
    { a procedural variable (Turbo/FPC) }
    pair := emitRoutinePair(value, tt);
    storeValue(emitAddress(target), pair, tt); { (a closure: counted) }
    exit;
  end;
  v := convertForAssign(visitExpr(value), value^.typ, tt, value^.b);
  if isOwnedTarget(target) then
  begin
    { an owned variable or field: frees the object it had }
    dst := emitAddress(target);
    pair := call2(classRuntime('__pas_owned_set', 'void', 'ptr,ptr'), dst, v, '');
    exit;
  end;
  if isBitPackedComponent(target) then
  begin
    bitStore(target, v);
    exit;
  end;
  storeValueEx(emitAddress(target), v, tt, not isAliasedExpr(target, true));
  assignStored := v;
  assignStoredSet := true;
end;

{ target := value. A variable of rangeLocals gets the stored value's
  range from now on (optimization3 item 4), else none. }
procedure visitAssign(s: PNode);
var
  rangeVar, realVar, dynTarget, newLenBase, srcV, srcD: PDecl;
  stored: boolean;
  ve: PNode;
  off, newSlack: int64;
  inheritedBounds: TBoundArray;
  inhCount, k: longint;
  tyLo, tyHi: int64;
begin
  rangeVar := plainAssignTarget(s^.target);
  realVar := rangeVar;
  if (rangeVar <> nil) and not rangeVar^.cgRangeLocal then
    rangeVar := nil;
  if (realVar <> nil) and not realVar^.cgFpLocal then
    realVar := nil;
  dynTarget := plainAssignTarget(s^.target);
  if (dynTarget <> nil) and not dynTarget^.cgDynTrack then
    dynTarget := nil;
  if rangeVar <> nil then
    newLenBase := matchLengthExpr(s^.value)
  else
    newLenBase := nil;
  inhCount := 0;
  if (rangeVar <> nil) and (newLenBase = nil) and (rangeVar^.varType <> nil) and
     isSignedOrdinal(rangeVar^.varType) and
     signedTypeRange(regType(rangeVar^.varType)^.bits, tyLo, tyHi) then
  begin
    if matchVarPlusConst(s^.value, srcV, off) and (srcV <> rangeVar) then
      for k := 0 to activeBoundCount - 1 do
        if (activeBounds[k].idx = srcV) and
           not subOverflows(activeBounds[k].slack, off, newSlack) and
           (newSlack >= 0) and (inhCount < 64) then
        begin
          inheritedBounds[inhCount].idx := rangeVar;
          inheritedBounds[inhCount].base := activeBounds[k].base;
          inheritedBounds[inhCount].baseIdx := activeBounds[k].baseIdx;
          inheritedBounds[inhCount].slack := newSlack;
          inhCount := inhCount + 1;
        end;
  end;
  assignStoredSet := false;
  visitAssignInner(s);
  stored := assignStoredSet;
  assignStoredSet := false;
  if dynTarget <> nil then
  begin
    invalidateDynBase(dynTarget);
    ve := skipParensNode(s^.value);
    if ve^.kind = nkNil then
    begin
      dynTarget^.cgDynLenKnown := true;
      dynTarget^.cgDynLen := 0;
    end
    else if (ve^.kind = nkSetCtor) and (ve^.typ <> nil) and
            (ve^.typ^.kind = tyDynArray) then
    begin
      dynTarget^.cgDynLenKnown := true;
      dynTarget^.cgDynLen := ve^.setElems.count;
    end
    else
    begin
      srcD := plainAssignTarget(ve);
      if (srcD <> nil) and srcD^.cgDynLenKnown then
      begin
        dynTarget^.cgDynLenKnown := true;
        dynTarget^.cgDynLen := srcD^.cgDynLen;
      end;
    end;
  end;
  if rangeVar <> nil then
  begin
    if stored then
    begin
      setVarRange(rangeVar, assignStored.rKnown, assignStored.rLo, assignStored.rHi);
      if newLenBase <> nil then
        rangeVar^.cgLenVar := newLenBase;
      if assignStored.rKnown and (inhCount > 0) and
         (assignStored.rLo >= tyLo) and (assignStored.rHi <= tyHi) then
        for k := 0 to inhCount - 1 do
          if activeBoundCount < 64 then
          begin
            activeBounds[activeBoundCount] := inheritedBounds[k];
            activeBoundCount := activeBoundCount + 1;
          end;
    end
    else
      setVarRange(rangeVar, false, 0, 0);
  end;
  if realVar <> nil then
  begin
    if stored then
      setRealFloatBound(realVar, assignStored.fpNonNeg, assignStored.fpNonZero,
                        assignStored.fpMinPos)
    else
      setRealFloatBound(realVar, false, false, 0.0);
  end;
end;

{ exit(value): sets the result first }
procedure emitSetResult(value: PNode);
var
  res: PDecl;
  rt: PType;
  addr, src, v: TV;
  tailMove: boolean;
begin
  res := curRoutine^.resultVar;
  rt := res^.varType;
  addr := varAddress(res);
  if rt^.kind = tyShortString then
    emitStringAssign(addr, rt, value)
  else if rt^.kind = tyAnsiString then
  begin
    tailMove := (curRoutine <> nil) and curRoutine^.isFunction and
                (curRoutine^.asyncType = nil) and (curRoutine^.iterType = nil) and
                (cleanups.count = 0) and not hasNonLocalLabels(curRoutine^.body);
    emitAnsiAssign(true, addr, nil, res, value, tailMove);
  end
  else if rt^.kind = tyDynArray then
  begin
    tailMove := (curRoutine <> nil) and curRoutine^.isFunction and
                (curRoutine^.asyncType = nil) and (curRoutine^.iterType = nil) and
                (cleanups.count = 0) and not hasNonLocalLabels(curRoutine^.body);
    emitDynAssign(true, addr, nil, res, value, tailMove);
  end
  else if isMethodPointer(rt) or isClosureType(rt) then
    storeValue(addr, emitRoutinePair(value, rt), rt)
  else if isStructured(rt) then
  begin
    src := emitAddress(value);
    copyValue(addr, src, rt);
  end
  else
  begin
    v := convertForAssign(visitExpr(value), value^.typ, rt, value^.b);
    storeValue(addr, v, rt);
  end;
end;

procedure emitIncDec(s: PNode; isInc: boolean);
var
  varE, stepE: PNode;
  t: PType;
  addr, old, step, nv, wide, old64, neg, bad: TV;
  loc: TLoc;
  bd: TOrdinalBounds;
  check, allowTBAA: boolean;
begin
  varE := PNode(listGet(s^.args, 0));
  t := varE^.typ;
  allowTBAA := not isAliasedExpr(varE, true);
  addr := emitAddress(varE);
  old := loadScalarEx(addr, t, '', allowTBAA);
  if s^.args.count = 2 then
  begin
    stepE := PNode(listGet(s^.args, 1));
    step := toI64(visitExpr(stepE), stepE^.typ);
  end
  else
    step := i64c(1);
  loc := s^.b;
  if t^.kind = tyPointer then { by n of its pointee }
  begin
    if not isInc then
      step := irBin('sub', i64c(0), step, '');
    if pointerMathChecked(loc) then
      emitPointerAddCheck(t, old, step, loc);
    nv := irGEP1(pointeeMemType(t), old, step, false, '');
    irStore(nv, addr);
    if allowTBAA then
      irSetTBAA(tbaaTagFor(t));
    exit;
  end;
  if isIntegerLike(t) and (intBits(t) = 64) then
  begin
    { no wider type to check in (qword: unsigned) }
    if isInc then
      nv := emitCheckedArith('add', isSignedOrdinal(t), old, step, loc,
                             nm(s^.callee.name))
    else
      nv := emitCheckedArith('sub', isSignedOrdinal(t), old, step, loc,
                             nm(s^.callee.name));
    emitRangeCheck(nv, getBase(t), t, loc);
    storeScalarEx(addr, nv, t, allowTBAA);
    exit;
  end;
  { computed in i64 so the range check sees the true result }
  old64 := toI64(old, t);
  if isInc then
    wide := irBin('add', old64, step, '')
  else
  begin
    neg := irBin('sub', i64c(0), step, '');
    wide := irBin('add', old64, neg, '');
  end;
  if isIntegerLike(t) then
    check := overflowChecks(loc) or
             (rangeChecks(loc) and not (wraps(loc) and (t^.kind = tyInteger)))
  else
    check := rangeChecks(loc);
  if check then
  begin
    bd := getOrdinalBounds(t);
    bad := outsideRange(wide, bd.lo, bd.hi);
    if isIntegerLike(t) then
      emitOverflowCheck(bad, 'integer overflow in ''' + nm(s^.callee.name) + '''', loc)
    else
      emitRuntimeCheck(bad, 'value out of range', loc);
  end;
  storeScalarEx(addr, irCast('trunc', wide, regType(t), ''), t, allowTBAA);
end;

{ The new length e of a string of at most max characters (SetLength), as
  i32: what does not fit one is not cut to its low bits. }
function emitStringCount(e: PNode; max: int64): TV;
var
  of_: TOrdinalBounds;
  c: int64;
  n, unsigned: TV;
  plain: boolean;
begin
  of_ := storageBounds(e^.typ);
  plain := (of_.lo >= -2147483648) and (of_.hi <= 2147483647);
  if not plain then
    if constIntOf(e, c) then
      plain := (c >= 0) and (c <= 2147483647);
  if plain then
  begin
    emitStringCount := emitI32(e);
    exit;
  end;
  n := toI64(visitExpr(e), e^.typ);
  if isSignedOrdinal(e^.typ) then
    unsigned := i32c(0)
  else
    unsigned := i32c(1);
  emitStringCount := call3(classRuntime('__pas_string_count', 'i32', 'i64,i32,i32'),
                           n, unsigned, i32c(max), '');
end;

{ setlength of the array variable at addr, of type t: ns[idx] elements,
  each of them (arrays) set to the next lengths. }
procedure emitDynSetLength(const addr: TV; t: PType; const ns: TPtrList; idx: longint);
var
  info, n, data, i, next: TV;
  pre, loopB, doneB: PIRBlock;
  phi: PIRInst;
begin
  info := dynInfoOf(t);
  n := PTVBox(listGet(ns, idx))^;
  if not dynMayRaise(t^.dynElement) then
    irSetNextCallNoRaise;
  astrV3('__pas_dyn_setlength', 'ptr,ptr,i64', addr, info, n);
  if idx = ns.count - 1 then
    exit;
  data := irLoad(irPtrT, addr, 'data');
  pre := irInsertBlock;
  loopB := irNewBlock('dim.loop');
  doneB := irNewBlock('dim.done');
  irCondBr(irICmp('eq', n, i64c(0), ''), doneB, loopB, false);
  irSetInsertPoint(loopB);
  i := irPhi(irI64, 'i', phi);
  irAddIncoming(phi, i64c(0), pre);
  emitDynSetLength(irGEP1(irPtrT, data, i, true, ''), t^.dynElement, ns, idx + 1);
  next := irBin('add', i, i64c(1), '');
  irAddIncoming(phi, next, irInsertBlock);
  irCondBr(irICmp('eq', next, n, ''), doneB, loopB, false);
  irSetInsertPoint(doneB);
end;

{ TileZero; TileMopa/TileMops(t, pa, pb, a, b); TileLoadRow/TileStoreRow(t,
  k, mask, address): the matrix extension (CodeGenStmtExpr.cpp) }
procedure emitTileStmt(s: PNode; k: TBuiltinKind);
var
  a0, a1, a2, a3, a4: PNode;
  tile, row, pa, pb, x, y, m, p: TV;
  tv: int64;
  vt: PIRType;
  f: PIRFunc;
  list: TPtrList;
  margs: TBuf;
  nm, bytesName, predText: string;
  load: boolean;
  lbytes: longint;
begin
  if k = bkTileZero then
  begin
    listInit(list);
    listAdd(list, irI32);
    f := irFindFunction('llvm.aarch64.sme.zero');
    if f = nil then
      f := irDeclareFunction('llvm.aarch64.sme.zero', irVoidT, list,
                             'nocallback nofree nosync nounwind willreturn memory(target_mem1: write)',
                             'i32 immarg');
    listFree(list);
    bufInit(margs);
    irArgsAdd(margs, irConstInt(irI32, 255));
    irCall(f, margs, '');
    bufFree(margs);
    exit;
  end;
  a0 := PNode(listGet(s^.args, 0));
  a1 := PNode(listGet(s^.args, 1));
  a2 := PNode(listGet(s^.args, 2));
  a3 := PNode(listGet(s^.args, 3));
  tile := visitExpr(a0);
  if not irIsConstInt(tile, tv) then
    tv := 0;
  tile := irConstInt(irI32, tv);
  if (k = bkTileMopa) or (k = bkTileMops) then
  begin
    a4 := PNode(listGet(s^.args, 4));
    vt := memType(a3^.typ);
    predText := irVectorLike(vt, irI1)^.text;
    pa := irCast('trunc', visitExpr(a1), irVectorLike(vt, irI1), 'lanes');
    pb := irCast('trunc', visitExpr(a2), irVectorLike(vt, irI1), 'lanes');
    x := visitExpr(a3);
    y := visitExpr(a4);
    if k = bkTileMopa then
      nm := 'llvm.aarch64.sme.mopa.' + vecMangle(vt)
    else
      nm := 'llvm.aarch64.sme.mops.' + vecMangle(vt);
    f := irFindFunction(nm);
    if f = nil then
    begin
      listInit(list);
      listAdd(list, irI32);
      listAdd(list, pa.t);
      listAdd(list, pb.t);
      listAdd(list, x.t);
      listAdd(list, y.t);
      f := irDeclareFunction(nm, irVoidT, list,
                             'nocallback nofree nosync nounwind willreturn memory(target_mem1: readwrite)',
                             'i32 immarg, ' + predText + ', ' + predText + ', ' + x.t^.text +
                             ', ' + y.t^.text);
      listFree(list);
    end;
    bufInit(margs);
    irArgsAdd(margs, tile);
    irArgsAdd(margs, pa);
    irArgsAdd(margs, pb);
    irArgsAdd(margs, x);
    irArgsAdd(margs, y);
    irCall(f, margs, '');
    bufFree(margs);
    exit;
  end;
  { TileLoadRow / TileStoreRow }
  load := k = bkTileLoadRow;
  vt := memType(a2^.typ);
  lbytes := 16 div longint(a2^.typ^.vecCount);
  case lbytes of
    1: bytesName := 'b';
    2: bytesName := 'h';
    4: bytesName := 'w';
  else
    bytesName := 'd';
  end;
  row := irCast('trunc', toI64(visitExpr(a1), a1^.typ), irI32, 'row');
  m := irCast('trunc', visitExpr(a2), irVectorLike(vt, irI1), 'lanes');
  p := visitExpr(a3);
  if load then
    nm := 'llvm.aarch64.sme.ld1' + bytesName + '.horiz.p0'
  else
    nm := 'llvm.aarch64.sme.st1' + bytesName + '.horiz.p0';
  f := irFindFunction(nm);
  if f = nil then
  begin
    listInit(list);
    listAdd(list, m.t);
    listAdd(list, irPtrT);
    listAdd(list, irI32);
    listAdd(list, irI32);
    f := irDeclareFunction(nm, irVoidT, list,
                           'nocallback nofree nosync nounwind willreturn memory(argmem: readwrite, target_mem1: readwrite)',
                           m.t^.text + ', ptr, i32 immarg, i32');
    listFree(list);
  end;
  bufInit(margs);
  irArgsAdd(margs, m);
  irArgsAdd(margs, p);
  irArgsAdd(margs, tile);
  irArgsAdd(margs, row);
  irCall(f, margs, '');
  bufFree(margs);
end;

procedure emitVectorStoreStmt(s: PNode);
var
  arg0, arg1, arg2: PNode;
  sPtr, sLen, offV, relV, needV, bad, p, v, m: TV;
  margs: TBuf;
  f: PIRFunc;
  elemT: PType;
  elMemT: PIRType;
  elemSz, vecSz, baseIdx, needElems: int64;
begin
  if (s^.args.count = 3) and
     (PNode(listGet(s^.args, 1))^.typ^.kind = tyVector) then
  begin
    { VectorStore(address, vector, mask): the lanes that are on }
    arg1 := PNode(listGet(s^.args, 1));
    p := visitExpr(PNode(listGet(s^.args, 0)));
    v := visitExpr(arg1);
    m := irCast('trunc', visitExpr(PNode(listGet(s^.args, 2))),
                irVectorLike(v.t, irI1), 'lanes');
    f := intrinsic3('llvm.masked.store.' + vecMangle(v.t) + '.p0', irVoidT, v.t, irPtrT,
                    m.t, 'nocallback nofree nosync nounwind willreturn memory(argmem: write)',
                    v.t^.text + ', ptr captures(none), ' + m.t^.text);
    bufInit(margs);
    irArgsAdd(margs, v);
    irArgsAddAttr(margs, p, 'align 1');
    irArgsAdd(margs, m);
    irCall(f, margs, '');
    bufFree(margs);
    exit;
  end;
  if s^.args.count = 3 then
  begin
    arg0 := PNode(listGet(s^.args, 0));
    arg1 := PNode(listGet(s^.args, 1));
    arg2 := PNode(listGet(s^.args, 2));
    emitSpanContainerParts(arg0, true, sPtr, sLen, false);
    offV := toI64(visitExpr(arg1), arg1^.typ);
    baseIdx := spanBaseIndex(arg0^.typ);
    if baseIdx = 0 then
      relV := offV
    else
      relV := irBin('sub', offV, i64c(baseIdx), '');
    v := visitExpr(arg2);
    elemT := spanContainerElem(arg0^.typ);
    vecSz := sizeOf_(arg2^.typ);
    if elemT <> nil then
      elemSz := sizeOf_(elemT)
    else
      elemSz := 1;
    if elemSz > 0 then
      needElems := vecSz div elemSz
    else
      needElems := 0;
    if rangeChecks(arg1^.b) then
    begin
      p := irICmp('slt', relV, i64c(0), '');
      needV := irBin('add', relV, i64c(needElems), '');
      bad := irBin('or', p, irICmp('sgt', needV, sLen, ''), '');
      emitRuntimeCheck(bad, 'vector store out of bounds', arg1^.b);
    end;
    if elemT <> nil then
      elMemT := memType(elemT)
    else
      elMemT := irI8;
    irStoreAlign(v, irGEP1(elMemT, sPtr, relV, false, 'vsptr'), 1);
    exit;
  end;
  p := visitExpr(PNode(listGet(s^.args, 0)));
  irStoreAlign(visitExpr(PNode(listGet(s^.args, 1))), p, 1);
end;

procedure emitSpanFillStmt(s: PNode);
var
  a0, a1: PNode;
  dp, dl, v: TV;
  fillB, doneB: PIRBlock;
  elemT, from: PType;
  otherByte: boolean;
begin
  a0 := PNode(listGet(s^.args, 0));
  a1 := PNode(listGet(s^.args, 1));
  emitSpanContainerParts(a0, false, dp, dl, false);
  elemT := spanContainerElem(a0^.typ);
  from := a1^.typ;
  v := visitExpr(a1);
  { As assigned to an element: range-checked, and converted. (A constant
    char for bytes, or integer for chars, the checker has seen to fit.) }
  otherByte := ((elemT^.kind = tyChar) and isIntegerLike(from)) or
               ((getBase(elemT)^.kind = tyInteger) and (from^.kind = tyChar));
  if not otherByte then
  begin
    v := convertForAssign(v, from, elemT, a1^.b);
    from := elemT;
  end;
  v := irCast('trunc', toI64(v, from), irI8, '');
  fillB := irNewBlock('spanfill.go');
  doneB := irNewBlock('spanfill.done');
  irCondBr(irICmp('sgt', dl, i64c(0), ''), fillB, doneB, false);
  irSetInsertPoint(fillB);
  emitMemSet(dp, v, dl, 1);
  irBr(doneB);
  irSetInsertPoint(doneB);
end;

procedure emitSpanCopyStmt(s: PNode);
var
  a0, a1: PNode;
  sp, sl, dp, dl, copyN, bytesV, idx, next, srcSlot, dstSlot: TV;
  elemT: PType;
  elemSz: int64;
  pre, loopB, doneB: PIRBlock;
  phi: PIRInst;
begin
  a0 := PNode(listGet(s^.args, 0));
  a1 := PNode(listGet(s^.args, 1));
  emitSpanContainerParts(a0, false, sp, sl, false);
  emitSpanContainerParts(a1, false, dp, dl, false);
  if rangeChecks(s^.b) then
    emitRuntimeCheck(irICmp('sgt', sl, dl, ''), 'span copy destination too small', s^.b);
  if rangeChecks(s^.b) then
    copyN := sl
  else
    copyN := irSelect(irICmp('slt', sl, dl, ''), sl, dl, '');
  elemT := spanContainerElem(a1^.typ);
  if (elemT = nil) or not isManaged(elemT) then
  begin
    if elemT <> nil then
      elemSz := sizeOf_(elemT)
    else
      elemSz := 1;
    bytesV := irBin('mul', copyN, i64c(elemSz), '');
    loopB := irNewBlock('spancopy.go');
    doneB := irNewBlock('spancopy.done');
    irCondBr(irICmp('sgt', copyN, i64c(0), ''), loopB, doneB, false);
    irSetInsertPoint(loopB);
    emitMemMove(dp, sp, bytesV);
    irBr(doneB);
    irSetInsertPoint(doneB);
    exit;
  end;
  pre := irInsertBlock;
  loopB := irNewBlock('copy.loop');
  doneB := irNewBlock('copy.done');
  irCondBr(irICmp('sgt', copyN, i64c(0), ''), loopB, doneB, false);
  irSetInsertPoint(loopB);
  idx := irPhi(irI64, 'i', phi);
  irAddIncoming(phi, i64c(0), pre);
  srcSlot := irGEP1(memType(elemT), sp, idx, true, '');
  dstSlot := irGEP1(memType(elemT), dp, idx, true, '');
  copyValue(dstSlot, srcSlot, elemT);
  next := irBin('add', idx, i64c(1), '');
  irAddIncoming(phi, next, irInsertBlock);
  irCondBr(irICmp('eq', next, copyN, ''), doneB, loopB, false);
  irSetInsertPoint(doneB);
end;

{ Is the target x86-64? }
function isX8664: boolean;
begin
  isX8664 := (pos('x86_64', layoutTriple) = 1) or (pos('amd64', layoutTriple) = 1);
end;

{ LLVM's calling convention of routine r, whose asm is for abi, if it is not
  C's: marked ms_abi_default or sysv_abi_default, or 32-bit x86 }
function asmConvention(r: PDecl; abi: TAsmABI): string;
begin
  if isX86Triple(layoutTriple) and not isCDecl(r) then
    exit('x86_stdcallcc');
  if not isX8664 then
    exit('');
  case abi of
    aaMicrosoft: asmConvention := 'win64cc';
    aaSystemV: asmConvention := 'x86_64_sysvcc';
  else
    asmConvention := '';
  end;
end;

{ A routine or a global variable that an asm block names by its symbol. For
  a routine whose calling convention is not the one p3 calls it by: a
  function that has it, and calls the routine as p3 does. }
function asmSymbol(arg: PNode): PTVBox;
var
  r: PDecl;
  f: PIRFunc;
  g: TV;
  windows: boolean;
begin
  if arg^.kind = nkAddrOf then
  begin
    r := arg^.inner^.refDecl;
    f := fnOf(canon(r));
    windows := (pos('windows', layoutTriple) > 0) or (pos('mingw', layoutTriple) > 0);
    if (isX8664 and (r^.asmABI <> aaPlatform) and
        ((r^.asmABI = aaMicrosoft) <> windows)) or
       (isX86Triple(layoutTriple) and not isCDecl(r)) then
      exit(irBox(irFuncRef(irConventionEntry(f, asmConvention(r, r^.asmABI),
             isX86Triple(layoutTriple) and usesRegisters(r)))));
    g := irFuncRef(f);
  end
  else
  begin
    g := emitAddress(arg);
    irAlignGlobal(g);
  end;
  irSetDSOLocal(g); { (one of another unit: it is linked into the same file) }
  asmSymbol := irBox(g);
end;

{ function F(...): T; assembler; asm ... end: F calls a function of LLVM that
  has the text and nothing else (naked), by the platform's calling
  convention, which is what the text is written for: Self, the parameters
  and the result go as C has them, with nothing of p3's own. }
procedure emitAsmRoutine(s: PNode);
var
  a: PAsmBlock;
  args, params, symbols, attrs: TPtrList; { of PTVBox, PIRType, PTVBox and PName }
  ordered: TPtrList; { of PIRType }
  i, k, inRegs: longint;
  registers: boolean;
  attr: string;
  arg: PNode;
  t, retTy: PIRType;
  res: TV;
  resultAt: PTVBox;
  buf: TBuf;
  block: PIRAsm;

  { A part of a register: the text may use 32 bits of it. (LLVM does not
    extend one that is marked signext or zeroext for Win64. It does for
    ARM64, where it must not be made larger: macOS packs those on the
    stack.) }
  function widen(typ: PType; const v: TV; t: PIRType): TV;
  var
    attr: string;
  begin
    attr := '';
    if (t <> irI1) and (t <> irI8) and (t <> irI16) then
      widen := v
    else if not isX8664 and not isX86Triple(layoutTriple) then
    begin
      widen := v;
      if isSignedIntegerLike(typ) then
        attr := 'signext'
      else
        attr := 'zeroext';
    end
    else if isSignedIntegerLike(typ) then
      widen := irCast('sext', v, irI32, '')
    else
      widen := irCast('zext', v, irI32, '');
    listAdd(attrs, intern(attr));
  end;

begin
  a := s^.asmBlock;
  listInit(args);
  listInit(params);
  listInit(symbols);
  listInit(attrs);
  retTy := irVoidT;
  resultAt := nil;
  for i := 0 to s^.args.count - 1 do
  begin
    arg := PNode(listGet(s^.args, i));
    case PAsmOperand(listGet(a^.operands, i))^ of
      aoAddress:
        begin
          listAdd(args, irBox(emitAddress(arg)));
          listAdd(params, irPtrT);
          listAdd(attrs, intern(''));
        end;
      aoResult:
        begin
          retTy := memType(arg^.typ);
          resultAt := irBox(emitAddress(arg));
        end;
      aoSymbol, aoRoutine:
        listAdd(symbols, asmSymbol(arg));
    else
      t := memType(arg^.typ);
      res := widen(arg^.typ, irLoad(t, emitAddress(arg), ''), t);
      listAdd(args, irBox(res));
      listAdd(params, res.t);
    end;
  end;
  registers := isX86Triple(layoutTriple) and usesRegisters(curRoutine);
  inRegs := 0;
  ordered := params;
  if registers then
  begin
    listInit(ordered);
    for i := 0 to params.count - 1 do
      listAdd(ordered, listGet(params, irRegisterParam(params, i, inRegs)));
  end;
  block := irAsmFunction(retTy, ordered, a^.template, a^.clobbers, symbols, a^.intel,
                         asmConvention(curRoutine, a^.abi));
  block^.source := s;
  bufInit(buf);
  for i := 0 to args.count - 1 do
  begin
    k := i;
    if registers then
      k := irRegisterParam(params, i, inRegs);
    if i < inRegs then
      attr := 'inreg'
    else
      attr := nameStr(PName(listGet(attrs, k)));
    irSetArgAttrs(block^.fn, i, attr);
    if attr = '' then
      irArgsAdd(buf, PTVBox(listGet(args, k))^)
    else
      irArgsAddAttr(buf, PTVBox(listGet(args, k))^, attr);
  end;
  res := irCall(block^.fn, buf, '');
  bufFree(buf);
  if resultAt <> nil then
    irStore(res, resultAt^);
end;

{ asm ... end: LLVM inline assembly, whose operands are places in memory. }
procedure emitAsm(s: PNode);
var
  ptrs, types: TPtrList; { of PTVBox and of PIRType }
  i: longint;
  arg: PNode;
  p, temp: TV;
  t: PIRType;
  kind: TAsmOperand;
  calls: boolean;
begin
  if s^.asmBlock^.whole then
  begin
    emitAsmRoutine(s);
    exit;
  end;
  listInit(ptrs);
  listInit(types);
  calls := false;
  for i := 0 to s^.args.count - 1 do
  begin
    arg := PNode(listGet(s^.args, i));
    kind := PAsmOperand(listGet(s^.asmBlock^.operands, i))^;
    if kind in [aoRoutine, aoSymbol] then
    begin
      listAdd(ptrs, asmSymbol(arg));
      listAdd(types, nil);
      calls := calls or (kind = aoRoutine);
      continue;
    end;
    p := emitAddress(arg);
    irAlignGlobal(p);
    if kind = aoAddress then
      t := irPtrT
    else
      t := memType(arg^.typ);
    if (kind = aoAddress) or (kind = aoCopy) then { its address, or a copy of its value }
    begin
      temp := irCreateTemp(t, 'asm');
      if kind = aoCopy then
        p := irLoad(t, p, '');
      irStore(p, temp);
      p := temp;
    end;
    listAdd(ptrs, irBox(p));
    listAdd(types, t);
  end;
  irAsm(s^.asmBlock^.template, s^.asmBlock^.clobbers, ptrs, types,
        s^.asmBlock^.intel, calls)^.source := s;
end;

procedure visitProcCall(s: PNode);
var
  d: PDecl;
  k: TBuiltinKind;
  ignored, f, a0, a1, a2, mem, sz, old, dst, cnt, neg, v, code, p, src: TV;
  done: TV;
  arg, countE: PNode;
  isFill: boolean;
  pointee: PType;
  dims: TPtrList; { of PTVBox: setlength's lengths }
  dynV: PDecl;
  cLen: int64;
  gr: PDynGrowRule;
  i: longint;
begin
  if s^.asmBlock <> nil then
  begin
    emitAsm(s);
    exit;
  end;
  if s^.callValue <> nil then { a procedural field or property }
  begin
    ignored := emitCallThrough(visitExpr(s^.callValue), s^.callValue^.typ, s^.args, s^.b);
    exit;
  end;
  d := s^.callDecl;
  if d^.kind = dkRoutine then
  begin
    if d^.isStatic then { a record's static method }
      ignored := emitCall(d, s^.args)
    else if d^.methodKind <> mtNone then { through Self or a with statement's object }
      ignored := emitMethodCallC(d, withBase(s^.callWith), s^.args, false, s^.b,
                                 withIsClass(s^.callWith))
    else
      ignored := emitCall(d, s^.args);
    exit;
  end;
  if d^.kind = dkVar then
  begin
    ignored := emitIndirectCall(d, s^.args);
    exit;
  end;
  k := d^.builtin;
  if k = bkWait then { Wait(t); }
  begin
    ignored := emitAwait(visitExpr(PNode(listGet(s^.args, 0))),
                         PNode(listGet(s^.args, 0))^.typ);
    exit;
  end;
  case k of
    bkWrite, bkWriteln: emitWrite(s, k = bkWriteln);
    bkRead, bkReadln: emitRead(s, k = bkReadln);
    bkReset, bkRewrite, bkGet, bkPut, bkPage:
      if ((k = bkReset) or (k = bkRewrite)) and
         isUntypedFileType(PNode(listGet(s^.args, 0))^.typ) then
      begin
        { an untyped file's: with its record size (128 if not given) }
        f := loadFile(emitAddress(PNode(listGet(s^.args, 0))));
        if s^.args.count = 2 then
        begin
          arg := PNode(listGet(s^.args, 1));
          sz := toI64(visitExpr(arg), arg^.typ);
        end
        else
          sz := i64c(128);
        if k = bkReset then
          ignored := call2(classRuntime('__pas_reset_size', 'void', 'ptr,i64'), f, sz, '')
        else
          ignored := call2(classRuntime('__pas_rewrite_size', 'void', 'ptr,i64'), f, sz, '');
      end
      else
      begin
        if s^.args.count = 0 then
          f := outputFile
        else
          f := loadFile(emitAddress(PNode(listGet(s^.args, 0))));
        case k of
          bkReset: rtv1('__pas_reset', f);
          bkRewrite: rtv1('__pas_rewrite', f);
          bkGet: rtv1('__pas_get', f);
          bkPut: rtv1('__pas_put', f);
        else
          rtv1('__pas_page', f);
        end;
      end;
    bkClose, bkCloseFile:
      begin
        f := loadFile(emitAddress(PNode(listGet(s^.args, 0))));
        ignored := call1(classRuntime('__pas_close', 'void', 'ptr'), f, '');
      end;
    bkFlush:
      begin
        f := loadFile(emitAddress(PNode(listGet(s^.args, 0))));
        ignored := call1(classRuntime('__pas_flush', 'void', 'ptr'), f, '');
      end;
    bkAssign, bkAssignFile:
      begin
        f := loadFile(emitAddress(PNode(listGet(s^.args, 0))));
        a1 := emitAnsi(PNode(listGet(s^.args, 1)));
        ignored := call2(classRuntime('__pas_assign', 'void', 'ptr,ptr'), f, a1, '');
      end;
    bkBlockRead, bkBlockWrite:
      begin
        f := loadFile(emitAddress(PNode(listGet(s^.args, 0))));
        a1 := emitAddress(PNode(listGet(s^.args, 1)));
        arg := PNode(listGet(s^.args, 2));
        cnt := toI64(visitExpr(arg), arg^.typ);
        if k = bkBlockRead then
          done := call4(classRuntime('__pas_blockread', 'i64', 'ptr,ptr,i64,i32'),
                        f, a1, cnt, i32c(ord(s^.args.count = 3)), '')
        else
          done := call4(classRuntime('__pas_blockwrite', 'i64', 'ptr,ptr,i64,i32'),
                        f, a1, cnt, i32c(ord(s^.args.count = 3)), '');
        if s^.args.count = 4 then { the records done }
        begin
          arg := PNode(listGet(s^.args, 3));
          if not irSameType(done.t, regType(arg^.typ)) then
            done := irCast('trunc', done, regType(arg^.typ), '');
          storeScalarEx(emitAddress(arg), done, arg^.typ,
                        not isAliasedExpr(arg, true));
        end;
      end;
    bkSeek:
      begin
        f := loadFile(emitAddress(PNode(listGet(s^.args, 0))));
        arg := PNode(listGet(s^.args, 1));
        a1 := toI64(visitExpr(arg), arg^.typ);
        ignored := call2(classRuntime('__pas_seek', 'void', 'ptr,i64'), f, a1, '');
      end;
    bkPack, bkUnpack: emitPackUnpack(s, k = bkPack);
    bkBreak, bkContinue, bkExit:
      begin
        if s^.args.count > 0 then
          emitSetResult(PNode(listGet(s^.args, 0)));
        if k = bkExit then
          emitJump(exitBlock, nil)
        else if k = bkContinue then
          emitJump(PIRBlock(listGet(loopBlocks, loopBlocks.count - 3)),
                   listGet(loopBlocks, loopBlocks.count - 1))
        else
          emitJump(PIRBlock(listGet(loopBlocks, loopBlocks.count - 2)),
                   listGet(loopBlocks, loopBlocks.count - 1));
        irSetInsertPoint(irNewBlock('after.jump')); { unreachable code follows }
      end;
    bkSetLength:
      begin
        arg := PNode(listGet(s^.args, 0));
        a0 := emitAddress(arg);
        if arg^.typ^.kind = tyDynArray then
        begin
          listInit(dims);
          for i := 1 to s^.args.count - 1 do
            listAdd(dims, irBox(toI64(visitExpr(PNode(listGet(s^.args, i))),
                                      PNode(listGet(s^.args, i))^.typ)));
          if isOwnedDynField(arg) and (dims.count = 1) then { frees the elements that go }
            ignored := call2(classRuntime('__pas_owned_trim', 'void', 'ptr,i64'),
                             a0, PTVBox(listGet(dims, 0))^, '');
          emitDynSetLength(a0, arg^.typ, dims, 0);
          listFree(dims);
          dynV := plainAssignTarget(arg);
          refreshDynCopy(dynV);
          if (dynV <> nil) and dynV^.cgDynTrack then
          begin
            invalidateDynBase(dynV);
            if (s^.args.count = 2) and
               constIntOf(PNode(listGet(s^.args, 1)), cLen) and (cLen >= 0) then
            begin
              dynV^.cgDynLenKnown := true;
              dynV^.cgDynLen := cLen;
            end;
            for i := 0 to dynGrows.count - 1 do
            begin
              gr := PDynGrowRule(listGet(dynGrows, i));
              if (gr^.resizeStmt = s) and (gr^.dynVar = dynV) and
                 (activeBoundCount < 64) then
              begin
                activeBounds[activeBoundCount].idx := gr^.forVar;
                activeBounds[activeBoundCount].base := dynV;
                activeBounds[activeBoundCount].baseIdx := nil;
                activeBounds[activeBoundCount].slack := 1;
                activeBoundCount := activeBoundCount + 1;
                break;
              end;
            end;
          end;
          exit;
        end;
        if arg^.typ^.kind = tyAnsiString then
          a1 := emitStringCount(PNode(listGet(s^.args, 1)), 2147483647)
        else
          a1 := emitStringCount(PNode(listGet(s^.args, 1)), arg^.typ^.maxLength);
        if arg^.typ^.kind = tyAnsiString then
          astrV2('__pas_astr_setlength', 'ptr,i32', a0, a1)
        else
          astrV3('__pas_str_setlength', 'ptr,i32,i32', a0, i32c(arg^.typ^.maxLength), a1);
      end;
    bkDelete:
      begin
        a0 := emitAddress(PNode(listGet(s^.args, 0)));
        a1 := emitI32(PNode(listGet(s^.args, 1)));
        a2 := emitI32(PNode(listGet(s^.args, 2)));
        if PNode(listGet(s^.args, 0))^.typ^.kind = tyAnsiString then
          astrV3('__pas_astr_delete', 'ptr,i32,i32', a0, a1, a2)
        else
          rtv3('__pas_str_delete', a0, a1, a2);
      end;
    bkInsert:
      begin
        arg := PNode(listGet(s^.args, 1));
        if arg^.typ^.kind = tyAnsiString then
        begin
          a0 := emitAnsi(PNode(listGet(s^.args, 0)));
          a1 := emitAddress(arg);
          a2 := emitI32(PNode(listGet(s^.args, 2)));
          astrV3('__pas_astr_insert', 'ptr,ptr,i32', a0, a1, a2);
          exit;
        end;
        a0 := emitPStr(PNode(listGet(s^.args, 0)));
        a1 := emitAddress(arg);
        a2 := emitI32(PNode(listGet(s^.args, 2)));
        rtv4('__pas_str_insert', a0, a1, i32c(arg^.typ^.maxLength), a2);
      end;
    bkInc, bkDec: emitIncDec(s, k = bkInc);
    bkGetMem:
      begin
        arg := PNode(listGet(s^.args, 1));
        sz := toI64(visitExpr(arg), arg^.typ);
        mem := call1(allocFn(s^.b, false), sz, '');
        irStore(mem, emitAddress(PNode(listGet(s^.args, 0))));
      end;
    bkFreeMem:
      rtv1('__pas_freemem', visitExpr(PNode(listGet(s^.args, 0))));
    bkReallocMem:
      begin
        a0 := emitAddress(PNode(listGet(s^.args, 0)));
        arg := PNode(listGet(s^.args, 1));
        sz := toI64(visitExpr(arg), arg^.typ);
        old := irLoad(irPtrT, a0, '');
        mem := call2(allocFn(s^.b, true), old, sz, '');
        irStore(mem, a0);
      end;
    bkFillChar, bkMove:
      begin
        { a negative count does nothing }
        isFill := k = bkFillChar;
        if isFill then
        begin
          dst := emitAddress(PNode(listGet(s^.args, 0)));
          countE := PNode(listGet(s^.args, 1));
        end
        else
        begin
          dst := emitAddress(PNode(listGet(s^.args, 1)));
          countE := PNode(listGet(s^.args, 2));
        end;
        cnt := toI64(visitExpr(countE), countE^.typ);
        neg := irICmp('slt', cnt, i64c(0), '');
        cnt := irSelect(neg, i64c(0), cnt, '');
        if isFill then
        begin
          arg := PNode(listGet(s^.args, 2));
          v := irCast('trunc', toI64(visitExpr(arg), arg^.typ), irI8, '');
          emitMemSet(dst, v, cnt, 1);
        end
        else
        begin
          src := emitAddress(PNode(listGet(s^.args, 0)));
          emitMemMove(dst, src, cnt);
        end;
      end;
    bkVectorStore: emitVectorStoreStmt(s);
    bkTileZero, bkTileMopa, bkTileMops, bkTileLoadRow, bkTileStoreRow:
      emitTileStmt(s, d^.builtin);
    bkSpanCopy: emitSpanCopyStmt(s);
    bkSpanFill: emitSpanFillStmt(s);
    bkAssert: emitAssert(s);
    bkLoopInvariant, bkLoopDecreases: emitLoopClause(s, k = bkLoopDecreases);
    bkHalt:
      begin
        if s^.args.count = 0 then
          code := i32c(0)
        else
          code := emitI32(PNode(listGet(s^.args, 0)));
        rtv1('__pas_halt', code);
        irUnreachable;
        irSetInsertPoint(irNewBlock('after.halt')); { unreachable code follows }
      end;
    bkNew:
      begin
        arg := PNode(listGet(s^.args, 0));
        pointee := arg^.typ^.pointee;
        mem := call1(allocFn(s^.b, false), i64c(sizeOf_(pointee)), '');
        emitFileLifetime(mem, pointee, true, irNull);
        irStore(mem, emitAddress(arg));
      end;
    bkDispose:
      begin
        arg := PNode(listGet(s^.args, 0));
        p := visitExpr(arg);
        pointee := arg^.typ^.pointee;
        if containsFile(pointee) then
        begin
          if rangeChecks(arg^.b) then
            emitRuntimeCheck(irICmp('eq', p, irNull, ''), '''dispose'' of a nil pointer',
                             arg^.b);
          emitFileLifetime(p, pointee, false, irNull);
        end;
        if isManaged(pointee) then
        begin
          if rangeChecks(arg^.b) then
            emitRuntimeCheck(irICmp('eq', p, irNull, ''), '''dispose'' of a nil pointer',
                             arg^.b);
          finalizeValue(p, pointee);
        end;
        rtv1('__pas_dispose', p);
      end;
  else
    ; { Sema allows only procedures here }
  end;
end;

{ assert(cond[, msg]): nothing unless assertions are on; else, if cond is
  false, EAssertionFailed (objfpc) or a runtime error. The message is
  evaluated only then. }
procedure emitAssert(s: PNode);
var
  cond, msg: TV;
  failB, okB: PIRBlock;
begin
  if not checkEnabled(swAssertions, s^.b, genAssertions) then
    exit;
  cond := visitExpr(PNode(listGet(s^.args, 0)));
  failB := irNewBlock('assert.fail');
  okB := irNewBlock('assert.ok');
  irCondBr(cond, okB, failB, false);
  irSetInsertPoint(failB);
  msg := irNull;
  if s^.args.count > 1 then
    msg := emitAnsi(PNode(listGet(s^.args, 1)));
  if mode = lmObjFPC then
    excCall2('__pas_raise_assert', msg, whereText(s^.b))
  else
    excCall2('__pas_assert_failed', msg, whereText(s^.b));
  irUnreachable;
  irSetInsertPoint(okB);
end;

{ Whether e has a forall or a permutation: its clause is for a verifier, not
  checked at run time (to take it for true would be wrong under not). }
function quantified(e: PNode): boolean;
var
  i: longint;
begin
  quantified := false;
  case e^.kind of
    nkParen: quantified := quantified(e^.inner);
    nkUnary: quantified := quantified(e^.operand);
    nkBinary: quantified := quantified(e^.lhs) or quantified(e^.rhs);
    nkCall:
      begin
        if (e^.callDecl <> nil) and (e^.callDecl^.kind = dkBuiltin) then
          if e^.callDecl^.builtin in [bkForAll, bkPermutation] then
            exit(true);
        for i := 0 to e^.args.count - 1 do
          if quantified(PNode(listGet(e^.args, i))) then
            exit(true);
      end;
  else
  end;
end;

{ Whether c, a requires or (isEnsures) an ensures, is checked at run time. }
function checkedAtRunTime(c: PContract; isEnsures: boolean): boolean;
begin
  checkedAtRunTime := (c^.isEnsures = isEnsures) and not c^.isModifies and
                      not c^.isDecreases and
                      checkEnabled(swContracts, c^.loc, genContracts) and
                      not quantified(c^.cond);
end;

{ The requires (or ensures) of r: where switched on, EAssertionFailed
  (objfpc) or a runtime error when false, naming the routine and the line.
  always: all of them, switched on or not (the entry of a proved routine). }
procedure emitContracts(r: PDecl; isEnsures, always: boolean);
var
  i: longint;
  c: PContract;
  text: string;
begin
  for i := 0 to r^.contracts.count - 1 do
  begin
    c := PContract(listGet(r^.contracts, i));
    if (c^.isEnsures <> isEnsures) or c^.isModifies or c^.isDecreases then
      continue;
    if not always and not checkedAtRunTime(c, isEnsures) then
      continue;
    setDebugLoc(c^.loc);
    text := nameStr(r^.ident.spelling);
    if identValid(r^.methodClassName) then
      text := nameStr(r^.methodClassName.spelling) + '.' + text;
    if isEnsures then
      text := 'Postcondition of ' + text + ' failed'
    else
      text := 'Precondition of ' + text + ' failed';
    emitClauseCheck(visitExpr(c^.cond), text, c^.loc);
  end;
end;

procedure emitClauseCheck(const cond: TV; const text: string; loc: TLoc);
var
  msg: TV;
  failB, okB: PIRBlock;
  name: PName;
begin
  failB := irNewBlock('contract.fail');
  okB := irNewBlock('contract.ok');
  irCondBr(cond, okB, failB, false);
  irSetInsertPoint(failB);
  name := intern(text);
  msg := getAnsiConstant(name^.chars, 0, name^.len);
  if mode = lmObjFPC then
    excCall2('__pas_raise_assert', msg, whereText(loc))
  else
    excCall2('__pas_assert_failed', msg, whereText(loc));
  irUnreachable;
  irSetInsertPoint(okB);
end;

{ Before a loop: the previous value of each decreases of its body. }
procedure initLoopMeasures(const body: TPtrList);
var
  i: longint;
  s: PNode;
  slot: TV;
begin
  for i := 0 to body.count - 1 do
  begin
    s := PNode(listGet(body, i)); { (the clauses come first) }
    if (s^.kind <> nkProcCall) or (s^.callDecl = nil) then
      exit;
    if (s^.callDecl^.kind <> dkBuiltin) or
       not (s^.callDecl^.builtin in [bkLoopInvariant, bkLoopDecreases]) then
      exit;
    if (s^.callDecl^.builtin <> bkLoopDecreases) or
       not checkEnabled(swContracts, s^.b, genContracts) then
      continue;
    slot := irCreateTemp(irI64, 'measure');
    irStore(i64c($7FFFFFFFFFFFFFFF), slot);
    listAdd(measureLoops, s);
    listAdd(measureSlots, irBox(slot));
  end;
end;

{ invariant E: E holds as each iteration starts. decreases E: E is not
  negative then, and smaller than the time before. }
procedure emitLoopClause(s: PNode; isDecreases: boolean);
var
  e: PNode;
  v, slot, before, ok: TV;
  i: longint;
begin
  if quantified(PNode(listGet(s^.args, 0))) then
    exit;
  if not checkEnabled(swContracts, s^.b, genContracts) then
    exit;
  e := PNode(listGet(s^.args, 0));
  if not isDecreases then
  begin
    emitClauseCheck(visitExpr(e), 'Loop invariant failed', s^.b);
    exit;
  end;
  v := toI64(visitExpr(e), e^.typ);
  for i := measureLoops.count - 1 downto 0 do { (the latest of this loop) }
    if PNode(listGet(measureLoops, i)) = s then
    begin
      slot := PTVBox(listGet(measureSlots, i))^;
      break;
    end;
  before := irLoad(irI64, slot, 'before');
  ok := irBin('and', irICmp('sge', v, i64c(0), ''),
              irICmp('slt', v, before, ''), '');
  emitClauseCheck(ok, 'Loop measure did not decrease', s^.b);
  irStore(v, slot);
end;

{ Keeps the values of the old() in r's ensures, at its start. }
procedure emitOldValues(r: PDecl);
var
  i: longint;
  e: PNode;
  v, slot: TV;
begin
  listInit(oldSlots);
  listInit(oldTypes);
  for i := 0 to r^.oldValues.count - 1 do
  begin
    e := PNode(listGet(r^.oldValues, i));
    if not checkEnabled(swContracts, e^.uopClause, genContracts) then
    begin
      listAdd(oldSlots, nil);
      listAdd(oldTypes, nil);
      continue;
    end;
    v := visitExpr(e^.operand);
    slot := irCreateTemp(v.t, 'old');
    irStore(v, slot);
    listAdd(oldSlots, irBox(slot));
    listAdd(oldTypes, v.t);
  end;
end;

procedure visitIf(s: PNode);
var
  c: TV;
  thenB, endB, elseB: PIRBlock;
  tail, trackRanges: boolean;
  saved: TRangeSnap;
  bounds: TBoundArray;
  cbounds: TConstBoundArray;
  boundCount, cboundCount, k, w: longint;
  a: PDecl;
begin
  tail := atRoutineTail;
  atRoutineTail := false;
  c := visitExpr(s^.cond);
  thenB := irNewBlock('if.then');
  endB := irNewBlock('if.end');
  elseB := endB;
  if s^.elseStmt <> nil then
    elseB := irNewBlock('if.else');
  irCondBr(c, thenB, elseB, false);
  trackRanges := (rangeLocals.count > 0) or (realRangeLocals.count > 0);
  if trackRanges then
  begin
    saveRangeState(saved);
    boundCount := 0;
    cboundCount := 0;
    collectLengthBounds(s^.cond, bounds, boundCount);
    collectConstBounds(s^.cond, cbounds, cboundCount);
    applyLengthBounds(bounds, boundCount);
    applyConstBounds(cbounds, cboundCount);
  end;
  irSetInsertPoint(thenB);
  atRoutineTail := tail;
  visitStmt(s^.thenStmt);
  atRoutineTail := false;
  irBr(endB);
  if trackRanges then
    restoreRangeState(saved);
  if s^.elseStmt <> nil then
  begin
    if trackRanges then
      saveRangeState(saved);
    irSetInsertPoint(elseB);
    atRoutineTail := tail;
    visitStmt(s^.elseStmt);
    atRoutineTail := false;
    irBr(endB);
    if trackRanges then
      restoreRangeState(saved);
  end;
  for k := 0 to dynTrackVars.count - 1 do
  begin
    a := PDecl(listGet(dynTrackVars, k));
    if dynKeyMutatedIn(s, a, nil, nil) then
      invalidateDynBase(a);
  end;
  w := 0;
  for k := 0 to activeBoundCount - 1 do
  begin
    if (activeBounds[k].baseIdx = nil) or
       not dynKeyMutatedIn(s, activeBounds[k].base, activeBounds[k].baseIdx, nil) then
    begin
      activeBounds[w] := activeBounds[k];
      w := w + 1;
    end;
  end;
  activeBoundCount := w;
  irSetInsertPoint(endB);
end;

type
  PWhileMono = ^TWhileMono;
  TWhileMono = record
    v: PDecl;
    lo, hi: int64;
    hadOld, preserveBounds: boolean;
    oldLo, oldHi: int64;
  end;

procedure visitWhile(s: PNode);
var
  condB, bodyB, endB: PIRBlock;
  trackRanges, preserve, hasCondLo, hasPreCondSnap, trackReal: boolean;
  written, writtenReal, monos: TPtrList;
  preCondSnap: TRangeSnap;
  k, j, w: longint;
  a: PDecl;
  m: PWhileMono;
  tyLo, tyHi, modM, drop, condLo, lower, safeLo: int64;
  bounds, presBounds: TBoundArray;
  cbounds, condCBs: TConstBoundArray;
  boundCount, cboundCount, condCBCount, presCount: longint;
begin
  if (s^.thenStmt <> nil) and (s^.thenStmt^.kind = nkCompound) then
    initLoopMeasures(s^.thenStmt^.stmts);
  for k := 0 to dynTrackVars.count - 1 do
  begin
    a := PDecl(listGet(dynTrackVars, k));
    if dynKeyMutatedIn(s, a, nil, nil) then
      invalidateDynBase(a);
  end;
  w := 0;
  for k := 0 to activeBoundCount - 1 do
  begin
    if (activeBounds[k].baseIdx = nil) or
       not dynKeyMutatedIn(s, activeBounds[k].base, activeBounds[k].baseIdx, nil) then
    begin
      activeBounds[w] := activeBounds[k];
      w := w + 1;
    end;
  end;
  activeBoundCount := w;
  trackRanges := (rangeLocals.count > 0) or (realRangeLocals.count > 0);
  trackReal := realRangeLocals.count > 0;
  hasPreCondSnap := false;
  presCount := 0;
  if trackRanges then
  begin
    rangeLocalsWrittenBy(s, written);
    listInit(monos);
    condCBCount := 0;
    collectConstBounds(s^.cond, condCBs, condCBCount);
    for k := 0 to written.count - 1 do
    begin
      a := PDecl(listGet(written, k));
      if not a^.cgRangeKnown or (a^.varType = nil) or
         not signedTypeRange(regType(a^.varType)^.bits, tyLo, tyHi) then
        continue;
      preserve := false;
      if monotonicNonNegSteps(s^.thenStmt, a) then
      begin
        new(m);
        m^.v := a;
        m^.lo := a^.cgRangeLo;
        m^.hi := tyHi;
      end
      else if monotonicNonPosSteps(s^.thenStmt, a) then
      begin
        drop := 0;
        safeLo := tyLo;
        hasCondLo := false;
        condLo := low(int64);
        for j := 0 to condCBCount - 1 do
          if (condCBs[j].v = a) and condCBs[j].hasLo and
             ((not hasCondLo) or (condCBs[j].lo > condLo)) then
          begin
            hasCondLo := true;
            condLo := condCBs[j].lo;
          end;
        if hasCondLo and maxVarDrop(s^.thenStmt, a, drop) and
           not subOverflows(condLo, drop, lower) and
           (a^.cgRangeLo >= lower) and (lower >= tyLo) then
          safeLo := lower;
        new(m);
        m^.v := a;
        m^.lo := safeLo;
        m^.hi := a^.cgRangeHi;
        preserve := true;
      end
      else if (a^.cgRangeLo >= 0) and
              nonNegModLoop(s^.thenStmt, a, a^.cgRangeHi, written, modM) then
      begin
        new(m);
        m^.v := a;
        m^.lo := 0;
        m^.hi := modM;
      end
      else
        continue;
      m^.preserveBounds := preserve;
      if preserve then
        for j := 0 to activeBoundCount - 1 do
          if (activeBounds[j].idx = a) and
             not dynKeyMutatedIn(s, activeBounds[j].base, activeBounds[j].baseIdx, nil) and
             (presCount < 64) then
          begin
            presBounds[presCount] := activeBounds[j];
            presCount := presCount + 1;
          end;
      m^.hadOld := a^.cgLoopKnown;
      m^.oldLo := a^.cgLoopLo;
      m^.oldHi := a^.cgLoopHi;
      listAdd(monos, m);
    end;
    forgetRanges(written);
    for k := 0 to monos.count - 1 do
    begin
      m := PWhileMono(listGet(monos, k));
      a := m^.v;
      a^.cgLoopKnown := true;
      a^.cgLoopLo := m^.lo;
      a^.cgLoopHi := m^.hi;
      setVarRange(a, true, m^.lo, m^.hi);
    end;
    for k := 0 to presCount - 1 do
      if activeBoundCount < 64 then
      begin
        activeBounds[activeBoundCount] := presBounds[k];
        activeBoundCount := activeBoundCount + 1;
      end;
    saveRangeState(preCondSnap);
    hasPreCondSnap := true;
  end;
  if trackReal then
  begin
    realLocalsWrittenBy(s, writtenReal);
    forgetRealBounds(writtenReal);
    if not hasPreCondSnap then
    begin
      saveRangeState(preCondSnap);
      hasPreCondSnap := true;
    end;
  end;
  condB := irNewBlock('while.cond');
  bodyB := irNewBlock('while.body');
  endB := irNewBlock('while.end');
  irBr(condB);
  irSetInsertPoint(condB);
  irCondBr(visitExpr(s^.cond), bodyB, endB, false);
  if trackRanges then
  begin
    boundCount := 0;
    cboundCount := 0;
    collectLengthBounds(s^.cond, bounds, boundCount);
    collectConstBounds(s^.cond, cbounds, cboundCount);
    applyLengthBounds(bounds, boundCount);
    applyConstBounds(cbounds, cboundCount);
  end;
  irSetInsertPoint(bodyB);
  pushLoop(condB, endB);
  visitStmt(s^.thenStmt);
  popLoop;
  irBr(condB);
  if trackRanges or trackReal then
  begin
    if hasPreCondSnap then
      restoreRangeState(preCondSnap);
    if trackRanges then
    begin
      for k := 0 to monos.count - 1 do
      begin
        m := PWhileMono(listGet(monos, k));
        a := m^.v;
        a^.cgLoopKnown := m^.hadOld;
        a^.cgLoopLo := m^.oldLo;
        a^.cgLoopHi := m^.oldHi;
      end;
      forgetRanges(written);
      for k := 0 to monos.count - 1 do
      begin
        m := PWhileMono(listGet(monos, k));
        setVarRange(m^.v, true, m^.lo, m^.hi);
        dispose(m);
      end;
      for k := 0 to presCount - 1 do
        if activeBoundCount < 64 then
        begin
          activeBounds[activeBoundCount] := presBounds[k];
          activeBoundCount := activeBoundCount + 1;
        end;
      listFree(written);
      listFree(monos);
    end;
    if trackReal then
    begin
      forgetRealBounds(writtenReal);
      listFree(writtenReal);
    end;
  end;
  irSetInsertPoint(endB);
end;

procedure visitStmtList(const l: TPtrList); forward;

procedure visitRepeat(s: PNode);
var
  bodyB, condB, endB: PIRBlock;
  k, w: longint;
  a: PDecl;
begin
  initLoopMeasures(s^.stmts);
  for k := 0 to dynTrackVars.count - 1 do
  begin
    a := PDecl(listGet(dynTrackVars, k));
    if dynKeyMutatedIn(s, a, nil, nil) then
      invalidateDynBase(a);
  end;
  w := 0;
  for k := 0 to activeBoundCount - 1 do
  begin
    if (activeBounds[k].baseIdx = nil) or
       not dynKeyMutatedIn(s, activeBounds[k].base, activeBounds[k].baseIdx, nil) then
    begin
      activeBounds[w] := activeBounds[k];
      w := w + 1;
    end;
  end;
  activeBoundCount := w;
  bodyB := irNewBlock('repeat.body');
  condB := irNewBlock('repeat.cond');
  endB := irNewBlock('repeat.end');
  irBr(bodyB);
  irSetInsertPoint(bodyB);
  pushLoop(condB, endB);
  visitStmtList(s^.stmts);
  popLoop;
  irBr(condB);
  irSetInsertPoint(condB);
  irCondBr(visitExpr(s^.untilCond), endB, bodyB, false);
  irSetInsertPoint(endB);
end;

{   start = Init; final = Final            (each evaluated once)
    if not (start <= final) goto end       (>= for downto)
    [range-check start and final against the control variable's type]
  loop:
    i = phi [start, pre], [next, inc]; Var := i
    Body
    if i = final goto end                  (test before stepping: no
  inc:                                      overflow at maxint)
    next = i + 1 (- 1); goto loop }
type
  { a for loop's accumulator (optimization3 item 4): x := x + c in its
    body, from a start range; its bound, and the loop bound it had }
  PAccumulator = ^TAccumulator;
  TAccumulator = record
    v: PDecl;
    startLo, startHi, dLo, dHi, lo, hi: int64;
    bounded, oldKnown: boolean;
    oldLo, oldHi: int64;
  end;

procedure hoistableBases(s: PNode; var outHoists: TPtrList); forward;

function hasOuterLoopJump(s: PNode; loopDepth: longint): boolean;
var
  k, m: longint;
  arm: PCaseArm;
begin
  if s = nil then
    exit(false);
  case s^.kind of
    nkCompound:
      begin
        for k := 0 to s^.stmts.count - 1 do
          if hasOuterLoopJump(PNode(listGet(s^.stmts, k)), loopDepth) then
            exit(true);
        exit(false);
      end;
    nkIf:
      exit(hasOuterLoopJump(s^.thenStmt, loopDepth) or
           hasOuterLoopJump(s^.elseStmt, loopDepth));
    nkCase:
      begin
        for k := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, k));
          if hasOuterLoopJump(arm^.body, loopDepth) then
            exit(true);
        end;
        for m := 0 to s^.elseBody.count - 1 do
          if hasOuterLoopJump(PNode(listGet(s^.elseBody, m)), loopDepth) then
            exit(true);
        exit(false);
      end;
    nkWith:
      exit(hasOuterLoopJump(s^.withBody, loopDepth));
    nkWhile:
      exit(hasOuterLoopJump(s^.thenStmt, loopDepth + 1));
    nkRepeat:
      begin
        for k := 0 to s^.stmts.count - 1 do
          if hasOuterLoopJump(PNode(listGet(s^.stmts, k)), loopDepth + 1) then
            exit(true);
        exit(false);
      end;
    nkFor:
      exit(hasOuterLoopJump(s^.forBody, loopDepth + 1));
    nkForIn:
      exit(hasOuterLoopJump(s^.inStep, loopDepth + 1) or
           hasOuterLoopJump(s^.inBody, loopDepth + 1));
    nkProcCall:
      begin
        if (s^.callDecl <> nil) and (s^.callDecl^.kind = dkBuiltin) then
        begin
          if (s^.callDecl^.builtin = bkBreak) or
             (s^.callDecl^.builtin = bkContinue) then
            exit(loopDepth = 0);
          if (s^.callDecl^.builtin = bkExit) or
             (s^.callDecl^.builtin = bkHalt) then
            exit(true);
        end;
        exit(false);
      end;
    nkLabeled, nkGoto, nkTry, nkScope, nkRaise, nkYield, nkDetached:
      exit(true);
  else
    exit(false);
  end;
end;

function isPureInvariantForK(e: PNode; forV: PDecl; const writtenInBody: TPtrList): boolean;
var
  d: PDecl;
begin
  e := skipParensNode(e);
  if e = nil then
    exit(false);
  case e^.kind of
    nkIntegerLit:
      exit(true);
    nkNameRef:
      begin
        if e^.refWith <> nil then
          exit(false);
        d := e^.refDecl;
        if (d <> nil) and (d^.kind = dkConst) then
          exit(true);
        if (d = nil) or (d^.kind <> dkVar) or (d = forV) or
           listHasPtr(writtenInBody, d) or
           (d^.absTarget <> nil) or (d^.absRoot <> nil) or
           (d^.owner <> curRoutine) or d^.captured or d^.isAliased or
           (d^.varKind = vkVarParam) or d^.isOut then
          exit(false);
        exit(true);
      end;
    nkUnary:
      exit((e^.uopDecl = nil) and
           (e^.uop in [uoPlus, uoMinus, uoNot]) and
           isPureInvariantForK(e^.operand, forV, writtenInBody));
    nkBinary:
      begin
        if e^.opDecl <> nil then
          exit(false);
        if e^.bop in [boAdd, boSub, boMul, boShl, boShr, boAnd, boOr, boXor] then
          exit(isPureInvariantForK(e^.lhs, forV, writtenInBody) and
               isPureInvariantForK(e^.rhs, forV, writtenInBody));
        exit(false);
      end;
  else
    exit(false);
  end;
end;

function matchExclusionForBody(s: PNode; v: PDecl; var kExpr, thenStmt: PNode): boolean;
var
  varTy, kt: PType;
  single, cond, lhs, rhs: PNode;
  writtenInThen, dummy: TPtrList;
  ok: boolean;
begin
  varTy := v^.varType;
  if (varTy = nil) or not isIntegerLike(varTy) or
     not isSignedOrdinal(varTy) or isQWord(varTy) or
     v^.captured or v^.isAliased or
     (v^.absTarget <> nil) or (v^.absRoot <> nil) then
    exit(false);
  single := s^.forBody;
  while (single <> nil) and (single^.kind = nkCompound) do
  begin
    if single^.stmts.count <> 1 then
      exit(false);
    single := PNode(listGet(single^.stmts, 0));
  end;
  if (single = nil) or (single^.kind <> nkIf) or
     (single^.elseStmt <> nil) or (single^.thenStmt = nil) then
    exit(false);
  cond := skipParensNode(single^.cond);
  if (cond = nil) or (cond^.kind <> nkBinary) or
     (cond^.bop <> boNe) or (cond^.opDecl <> nil) then
    exit(false);
  lhs := skipParensNode(cond^.lhs);
  rhs := skipParensNode(cond^.rhs);
  if plainAssignTarget(lhs) = v then
    kExpr := cond^.rhs
  else if plainAssignTarget(rhs) = v then
    kExpr := cond^.lhs
  else
    exit(false);
  if kExpr = nil then
    exit(false);
  kt := kExpr^.typ;
  if (kt = nil) or not isIntegerLike(kt) or
     not isSignedOrdinal(kt) or isQWord(kt) then
    exit(false);
  thenStmt := single^.thenStmt;
  if hasOuterLoopJump(thenStmt, 0) then
    exit(false);
  listInit(writtenInThen);
  listInit(dummy);
  paSkipPlain := false;
  paSkipIndex := false;
  paStmt(thenStmt, dummy, writtenInThen, false, true);
  listFree(dummy);
  ok := (not listHasPtr(writtenInThen, v)) and
        isPureInvariantForK(kExpr, v, writtenInThen);
  listFree(writtenInThen);
  matchExclusionForBody := ok;
end;

procedure visitFor(s: PNode);
var
  v, a, growArr, hBase, hBaseIdx, boundVar, bv: PDecl;
  varTy: PType;
  down, hoisted, wantChecks, qwordTy, startGe0, finalGe0: boolean;
  haveGrow, pushedForBound, trackReal, boundOldKnown, noWrap, splitExcl, forVRKnown: boolean;
  start, final, start64, final64, enter, i, done, next, last64, start64v, hd, cnt: TV;
  exclKVal, exclK64, enter1, enter2, cmpV, kAdj, subF64, subS64: TV;
  checkB, loopB, latchB, incB, endB, preB: PIRBlock;
  sub1B, join1B, sub1LoopB, sub1LatchB, sub1IncB, sub2B, sub2LoopB, sub2LatchB, sub2IncB: PIRBlock;
  exclKExpr, exclThenStmt: PNode;
  phi: PIRInst;
  oldKnown: boolean;
  oldLo, oldHi, hExtra, boundOldLo, boundOldHi, bc, safeCheckLo, minVal, newLo, newHi: int64;
  written, writtenReal, allW, usedW, accs, hoists, hoistDatas, hoistCounts, directW, dummy: TPtrList;
  finE: PNode;
  acc: PAccumulator;
  he: PHoistEntry;
  cb: PCheckedBase;
  lo64, hi64, limit, hiBad, hiOver: TV;
  bits: longint;
  k, j, w: longint;
  dLo, dHi, fLo, fHi, trips, tyLo, tyHi, x, modM: int64;
  firstLo, firstHi, lastLo, lastHi: int64;
  overflow, fits, covered: boolean;
  growStmt: PNode;
  gr: PDynGrowRule;
  forBound: TLengthBound;

  procedure emitForRange(const subStart, subFinal: TV;
                         subLoopB, subLatchB, subIncB, subEndB: PIRBlock;
                         subBody: PNode);
  var
    k: longint;
  begin
    preB := irInsertBlock;
    irBr(subLoopB);

    irSetInsertPoint(subLoopB);
    i := irPhi(subStart.t, nm(v^.ident.name), phi);
    irAddIncoming(phi, subStart, preB);
    storeScalarEx(varAddress(v), i, varTy,
                  not (v^.isAliased or (v^.absTarget <> nil) or
                       ((v^.absRoot <> nil) and v^.absRoot^.isAliased)));
    if forVRKnown then
    begin
      v^.cgRangeKnown := true;
      v^.cgRangeLo := fLo;
      v^.cgRangeHi := fHi;
    end
    else
      v^.cgRangeKnown := false;
    forgetRanges(written);
    for k := 0 to accs.count - 1 do
    begin
      acc := PAccumulator(listGet(accs, k));
      if acc^.bounded then
        setVarRange(acc^.v, true, acc^.lo, acc^.hi);
    end;
    if trackReal then
      forgetRealBounds(writtenReal);
    pushLoop(subLatchB, subEndB);
    visitStmt(subBody);
    popLoop;
    irBr(subLatchB);

    irSetInsertPoint(subLatchB);
    done := irICmp('eq', i, subFinal, 'for.done');
    irCondBr(done, subEndB, subIncB, false);

    irSetInsertPoint(subIncB);
    if down then
      next := irBin('sub', i, irConstInt(i.t, 1), 'for.next')
    else
      next := irBin('add', i, irConstInt(i.t, 1), 'for.next');
    irAddIncoming(phi, next, subIncB);
    irBr(subLoopB);
  end;
begin
  v := s^.forVar^.refDecl;
  varTy := v^.varType;
  down := s^.isDownto;
  { Variables of rangeLocals the loop writes: their ranges are forgotten in
    it and after it, except for accumulators (x := x + e), which stay
    within their start value plus the most the loop can add. }
  listInit(written);
  listInit(accs);
  if rangeLocals.count > 0 then
  begin
    listInit(usedW);
    listInit(allW);
    paStmt(s, usedW, allW, false, true);
    listFree(written);
    rangeLocalsWrittenBy(s, written);
    for k := 0 to written.count - 1 do
    begin
      a := PDecl(listGet(written, k));
      dLo := 0;
      dHi := 0;
      if a^.cgRangeKnown and
         accumulatorSteps(s^.forBody, a, allW, dLo, dHi) then
      begin
        acc := PAccumulator(arenaAlloc(sizeof(TAccumulator)));
        acc^.v := a;
        acc^.startLo := a^.cgRangeLo;
        acc^.startHi := a^.cgRangeHi;
        acc^.dLo := dLo;
        acc^.dHi := dHi;
        acc^.bounded := false;
        listAdd(accs, acc);
      end;
    end;
    listFree(usedW);
    listFree(allW);
  end;
  start := visitExpr(s^.forInit);
  final := visitExpr(s^.forFinal);
  { the bounds may have other integer types than the variable: compare
    them as i64, check them, then convert them to the variable's type }
  start64 := toI64(start, s^.forInit^.typ);
  final64 := toI64(final, s^.forFinal^.typ);
  { (a qword variable: its bounds compare unsigned) }
  if isQWord(varTy) then
  begin
    if down then
      enter := irICmp('uge', start64, final64, '')
    else
      enter := irICmp('ule', start64, final64, '');
  end
  else if down then
    enter := irICmp('sge', start64, final64, '')
  else
    enter := irICmp('sle', start64, final64, '');
  exclKExpr := nil;
  exclThenStmt := nil;
  splitExcl := matchExclusionForBody(s, v, exclKExpr, exclThenStmt);
  checkB := irNewBlock('for.check');
  loopB := nil;
  latchB := nil;
  incB := nil;
  if not splitExcl then
  begin
    loopB := irNewBlock('for.body');
    latchB := irNewBlock('for.latch');
    incB := irNewBlock('for.inc');
  end;
  endB := irNewBlock('for.end');
  irCondBr(enter, checkB, endB, false);

  { ISO 6.8.3.9: if the loop runs, both bounds must be assignment
    compatible with the control variable }
  irSetInsertPoint(checkB);
  emitRangeCheckMsg(start, s^.forInit^.typ, varTy, s^.forInit^.b,
                    '''for'' loop bound out of range');
  emitRangeCheckMsg(final, s^.forFinal^.typ, varTy, s^.forFinal^.b,
                    '''for'' loop bound out of range');
  start := convertOrdinal(start, s^.forInit^.typ, varTy);
  final := convertOrdinal(final, s^.forFinal^.typ, varTy);
  listInit(hoists);
  hoistableBases(s, hoists);
  hoisted := hoists.count > 0;
  if hoisted then
  begin
    wantChecks := rangeChecks(s^.forInit^.b);
    listInit(hoistDatas);
    listInit(hoistCounts);
    for k := 0 to hoists.count - 1 do
    begin
      he := PHoistEntry(listGet(hoists, k));
      if he^.v^.varType^.kind = tyOpenArray then
      begin
        listAdd(hoistDatas, irBox(emitAddress(he^.base)));
        listAdd(hoistCounts, nil);
      end
      else if he^.v^.varType^.kind = tySpan then
      begin
        hd := visitExpr(he^.base);
        listAdd(hoistDatas, irBox(irExtract(hd, 0, irPtrT, 'hoist.ptr')));
        listAdd(hoistCounts, irBox(irExtract(hd, 1, irI64, 'hoist.len')));
      end
      else
      begin
        listAdd(hoistDatas, irBox(visitExpr(he^.base)));
        listAdd(hoistCounts, nil);
      end;
    end;
    if wantChecks then
    begin
      last64 := toI64(final, varTy);
      start64v := toI64(start, varTy);
      qwordTy := isQWord(varTy);
      startGe0 := qwordTy or (start.rKnown and (start.rLo >= 0));
      finalGe0 := qwordTy or (final.rKnown and (final.rLo >= 0));
      for k := 0 to hoists.count - 1 do
      begin
        he := PHoistEntry(listGet(hoists, k));
        hd := PTVBox(listGet(hoistDatas, k))^;
        if (he^.v^.varType^.kind <> tyOpenArray) and
           he^.v^.cgDynLenKnown and (he^.v^.cgDynLen >= 0) and
           (he^.minOff = 0) and (he^.maxOff = 0) then
        begin
          if down then
          begin
            if finalGe0 and start.rKnown and (start.rHi < he^.v^.cgDynLen) then
              continue;
          end
          else if startGe0 and final.rKnown and (final.rHi < he^.v^.cgDynLen) then
            continue;
        end;
        if he^.v^.varType^.kind = tyOpenArray then
          cnt := openCount(openDescriptor(he^.base))
        else if he^.v^.varType^.kind = tySpan then
          cnt := PTVBox(listGet(hoistCounts, k))^
        else
          cnt := dynLengthOf(hd, he^.base);
        if (he^.minOff <> 0) or (he^.maxOff <> 0) then
        begin
          { every access is i + c: the lowest index is (the smallest i) +
            minOff, the highest (the largest i) + maxOff, compared without a
            sum that could wrap }
          if down then
          begin
            lo64 := last64;
            hi64 := start64v;
          end
          else
          begin
            lo64 := start64v;
            hi64 := last64;
          end;
          emitRuntimeCheck(irICmp('slt', lo64, i64c(-he^.minOff), ''),
                           'array index out of bounds', s^.forInit^.b);
          limit := irBin('sub', cnt, i64c(he^.maxOff), '');
          hiBad := irICmp('sge', hi64, limit, '');
          bits := intBits(varTy);
          if bits < 64 then
          begin
            hiOver := irICmp('sgt', hi64,
                             i64c((int64(1) shl (bits - 1)) - 1 - he^.maxOff), '');
            hiBad := irBin('or', hiBad, hiOver, '');
          end;
          emitRuntimeCheck(hiBad, 'array index out of bounds', s^.forFinal^.b);
          continue;
        end;
        if down then
        begin
          if not finalGe0 then
            emitRuntimeCheck(irICmp('slt', last64, i64c(0), ''),
                             'array index out of bounds', s^.forInit^.b);
          emitRuntimeCheck(irICmp('uge', start64v, cnt, ''),
                           'array index out of bounds', s^.forFinal^.b);
        end
        else
        begin
          if not startGe0 then
            emitRuntimeCheck(irICmp('slt', start64v, i64c(0), ''),
                             'array index out of bounds', s^.forInit^.b);
          emitRuntimeCheck(irICmp('uge', last64, cnt, ''),
                           'array index out of bounds', s^.forFinal^.b);
        end;
      end;
    end;
    for k := 0 to hoists.count - 1 do
    begin
      he := PHoistEntry(listGet(hoists, k));
      cb := PCheckedBase(arenaAlloc(sizeof(TCheckedBase)));
      cb^.decl := he^.v;
      cb^.data := PTVBox(listGet(hoistDatas, k))^;
      listAdd(checkedBases, cb);
    end;
    listFree(hoistDatas);
    listFree(hoistCounts);
  end;
  if splitExcl then
  begin
    exclKVal := visitExpr(exclKExpr);
    exclK64 := toI64(exclKVal, exclKExpr^.typ);
  end;
  oldKnown := v^.cgRangeKnown;
  oldLo := v^.cgRangeLo;
  oldHi := v^.cgRangeHi;
  forVRKnown := false;
  if isSignedOrdinal(varTy) and signedTypeRange(regType(varTy)^.bits, tyLo, tyHi) and
     (start.rKnown or final.rKnown) then
  begin
    { Only entered when start <= final (to) or start >= final (downto), so
      inside the body the loop variable stays between the lower bound of the
      smaller endpoint and the upper bound of the larger endpoint. }
    if down then
    begin
      fLo := tyLo;
      if final.rKnown and (final.rLo > fLo) then
        fLo := final.rLo;
      fHi := tyHi;
      if start.rKnown and (start.rHi < fHi) then
        fHi := start.rHi;
    end
    else
    begin
      fLo := tyLo;
      if start.rKnown and (start.rLo > fLo) then
        fLo := start.rLo;
      fHi := tyHi;
      if final.rKnown and (final.rHi < fHi) then
        fHi := final.rHi;
    end;
    if fLo <= fHi then
      forVRKnown := true;
  end;
  { At most trips iterations: an accumulator stays within its start range
    plus trips times the most one iteration adds (or subtracts), at every
    point of the loop and after it. Only a bound that fits its type counts
    (so that no step can have wrapped), computed in int64 (an overflow: no
    bound). }
  if (accs.count > 0) and isSignedOrdinal(varTy) and
     forBoundRange(start, s^.forInit, varTy, firstLo, firstHi) and
     forBoundRange(final, s^.forFinal, varTy, lastLo, lastHi) then
  begin
    if down then
      overflow := subOverflows(firstHi, lastLo, trips)
    else
      overflow := subOverflows(lastHi, firstLo, trips);
    if not overflow then
      overflow := addOverflows(trips, 1, trips);
    if not overflow and (trips < 0) then
      trips := 0;
    for k := 0 to accs.count - 1 do
    begin
      acc := PAccumulator(listGet(accs, k));
      fits := not overflow and
              signedTypeRange(regType(acc^.v^.varType)^.bits, tyLo, tyHi);
      if fits then
        fits := not mulOverflows(trips, acc^.dLo, x) and
                not addOverflows(acc^.startLo, x, acc^.lo);
      if fits then
        fits := not mulOverflows(trips, acc^.dHi, x) and
                not addOverflows(acc^.startHi, x, acc^.hi);
      acc^.bounded := fits and (acc^.lo >= tyLo) and (acc^.hi <= tyHi);
    end;
  end;
  if rangeLocals.count > 0 then
  begin
    for k := 0 to written.count - 1 do
    begin
      a := PDecl(listGet(written, k));
      if a^.cgRangeKnown and (a^.cgRangeLo >= 0) and
         nonNegModLoop(s^.forBody, a, a^.cgRangeHi, written, modM) then
      begin
        covered := false;
        for j := 0 to accs.count - 1 do
          if PAccumulator(listGet(accs, j))^.v = a then
          begin
            covered := true;
            break;
          end;
        if not covered then
        begin
          acc := PAccumulator(arenaAlloc(sizeof(TAccumulator)));
          acc^.v := a;
          acc^.bounded := true;
          acc^.lo := 0;
          acc^.hi := modM;
          listAdd(accs, acc);
        end;
      end;
    end;
  end;
  for k := 0 to accs.count - 1 do
  begin
    acc := PAccumulator(listGet(accs, k));
    if acc^.bounded then
    begin
      a := acc^.v;
      acc^.oldKnown := a^.cgLoopKnown;
      acc^.oldLo := a^.cgLoopLo;
      acc^.oldHi := a^.cgLoopHi;
      a^.cgLoopKnown := true;
      a^.cgLoopLo := acc^.lo;
      a^.cgLoopHi := acc^.hi;
    end;
  end;
  haveGrow := false;
  growArr := nil;
  growStmt := nil;
  pushedForBound := false;
  if isSignedOrdinal(varTy) and not down and start.rKnown then
  begin
    listInit(directW);
    listInit(dummy);
    paSkipIndex := true;
    paStmt(s^.forBody, dummy, directW, false, true);
    paSkipIndex := false;
    listFree(dummy);
    if not listHasPtr(directW, v) then
    begin
      if (start.rLo = 0) and (start.rHi = 0) then
        haveGrow := findLoopAppendSetLength(s^.forBody, growArr, growStmt);
      if (start.rLo >= 0) and
         matchHighOrLenExpr(s^.forFinal, hBase, hBaseIdx, hExtra) and
         (hExtra >= 1) and not dynKeyMutatedIn(s^.forBody, hBase, hBaseIdx, nil) and
         (activeBoundCount < 64) then
      begin
        forBound.idx := v;
        forBound.base := hBase;
        forBound.baseIdx := hBaseIdx;
        forBound.slack := hExtra;
        activeBounds[activeBoundCount] := forBound;
        activeBoundCount := activeBoundCount + 1;
        pushedForBound := true;
      end;
    end;
    listFree(directW);
  end;
  for k := 0 to dynTrackVars.count - 1 do
  begin
    a := PDecl(listGet(dynTrackVars, k));
    if (a <> growArr) and dynKeyMutatedIn(s, a, nil, nil) then
      invalidateDynBase(a);
  end;
  if haveGrow and (growArr <> nil) then
    invalidateDynBase(growArr);
  w := 0;
  for k := 0 to activeBoundCount - 1 do
  begin
    if (activeBounds[k].baseIdx = nil) or
       not dynKeyMutatedIn(s, activeBounds[k].base, activeBounds[k].baseIdx, nil) then
    begin
      activeBounds[w] := activeBounds[k];
      w := w + 1;
    end;
  end;
  activeBoundCount := w;
  trackReal := realRangeLocals.count > 0;
  if trackReal then
    realLocalsWrittenBy(s, writtenReal);
  boundVar := nil;
  boundOldKnown := false;
  boundOldLo := 0;
  boundOldHi := 0;
  if isSignedOrdinal(varTy) and (not down) and start.rKnown then
  begin
    finE := skipParensNode(s^.forFinal);
    if (finE <> nil) and (finE^.kind = nkBinary) and (finE^.bop = boSub) and
       (finE^.opDecl = nil) then
    begin
      bv := plainAssignTarget(finE^.lhs);
      if (bv <> nil) and (bv <> v) and (bv^.owner = curRoutine) and
         (bv^.absTarget = nil) and (bv^.absRoot = nil) and
         not bv^.captured and not bv^.isAliased and
         (bv^.varKind <> vkVarParam) and not bv^.isOut and
         (bv^.varType <> nil) and isSignedOrdinal(bv^.varType) and
         signedTypeRange(regType(bv^.varType)^.bits, tyLo, tyHi) and
         constIntOf(finE^.rhs, bc) and (bc >= 1) then
      begin
        listInit(usedW);
        listInit(allW);
        paStmt(s^.forBody, usedW, allW, false, true);
        listFree(usedW);
        noWrap := overflowChecks(finE^.b) or
                  (not addOverflows(tyLo, bc, safeCheckLo) and
                   bv^.cgRangeKnown and (bv^.cgRangeLo >= safeCheckLo));
        if noWrap and not listHasPtr(allW, bv) and
           not addOverflows(start.rLo, bc, minVal) then
        begin
          boundOldKnown := bv^.cgRangeKnown;
          boundOldLo := bv^.cgRangeLo;
          boundOldHi := bv^.cgRangeHi;
          newLo := tyLo;
          if minVal > newLo then
            newLo := minVal;
          newHi := tyHi;
          if boundOldKnown then
          begin
            if boundOldLo > newLo then
              newLo := boundOldLo;
            if boundOldHi < newHi then
              newHi := boundOldHi;
          end;
          if newLo <= newHi then
          begin
            bv^.cgRangeKnown := true;
            bv^.cgRangeLo := newLo;
            bv^.cgRangeHi := newHi;
            boundVar := bv;
          end;
        end;
        listFree(allW);
      end;
    end;
  end;
  if haveGrow then
  begin
    new(gr);
    gr^.resizeStmt := growStmt;
    gr^.forVar := v;
    gr^.dynVar := growArr;
    listAdd(dynGrows, gr);
  end;
  if not splitExcl then
    emitForRange(start, final, loopB, latchB, incB, endB, s^.forBody)
  else
  begin
    if down then
      enter1 := irICmp('sgt', start64, exclK64, '')
    else
      enter1 := irICmp('slt', start64, exclK64, '');
    sub1B := irNewBlock('for.sub1');
    join1B := irNewBlock('for.split');
    sub1LoopB := irNewBlock('for.body');
    sub1LatchB := irNewBlock('for.latch');
    sub1IncB := irNewBlock('for.inc');
    irCondBr(enter1, sub1B, join1B, false);

    irSetInsertPoint(sub1B);
    if down then
    begin
      kAdj := irBin('add', exclK64, i64c(1), '');
      cmpV := irICmp('sgt', kAdj, final64, '');
      subF64 := irSelect(cmpV, kAdj, final64, '');
    end
    else
    begin
      kAdj := irBin('sub', exclK64, i64c(1), '');
      cmpV := irICmp('slt', kAdj, final64, '');
      subF64 := irSelect(cmpV, kAdj, final64, '');
    end;
    emitForRange(start, irCast('trunc', subF64, start.t, ''),
                 sub1LoopB, sub1LatchB, sub1IncB, join1B, exclThenStmt);

    irSetInsertPoint(join1B);
    if down then
      enter2 := irICmp('sgt', exclK64, final64, '')
    else
      enter2 := irICmp('slt', exclK64, final64, '');
    sub2B := irNewBlock('for.sub2');
    sub2LoopB := irNewBlock('for.body');
    sub2LatchB := irNewBlock('for.latch');
    sub2IncB := irNewBlock('for.inc');
    irCondBr(enter2, sub2B, endB, false);

    irSetInsertPoint(sub2B);
    if down then
    begin
      kAdj := irBin('sub', exclK64, i64c(1), '');
      cmpV := irICmp('slt', kAdj, start64, '');
      subS64 := irSelect(cmpV, kAdj, start64, '');
    end
    else
    begin
      kAdj := irBin('add', exclK64, i64c(1), '');
      cmpV := irICmp('sgt', kAdj, start64, '');
      subS64 := irSelect(cmpV, kAdj, start64, '');
    end;
    emitForRange(irCast('trunc', subS64, start.t, ''), final,
                 sub2LoopB, sub2LatchB, sub2IncB, endB, exclThenStmt);
  end;
  if boundVar <> nil then
  begin
    boundVar^.cgRangeKnown := boundOldKnown;
    boundVar^.cgRangeLo := boundOldLo;
    boundVar^.cgRangeHi := boundOldHi;
  end;
  if trackReal then
  begin
    forgetRealBounds(writtenReal);
    listFree(writtenReal);
  end;
  if haveGrow then
  begin
    gr := PDynGrowRule(listGet(dynGrows, dynGrows.count - 1));
    dynGrows.count := dynGrows.count - 1;
    dispose(gr);
    invalidateDynBase(growArr);
  end;
  if pushedForBound then
  begin
    w := 0;
    for k := 0 to activeBoundCount - 1 do
    begin
      if not ((activeBounds[k].idx = forBound.idx) and
              (activeBounds[k].base = forBound.base) and
              (activeBounds[k].baseIdx = forBound.baseIdx) and
              (activeBounds[k].slack = forBound.slack)) then
      begin
        activeBounds[w] := activeBounds[k];
        w := w + 1;
      end;
    end;
    activeBoundCount := w;
  end;
  if hoisted then
    checkedBases.count := checkedBases.count - hoists.count;
  listFree(hoists);
  invalidateRangeLocalLength(v);
  v^.cgRangeKnown := oldKnown;
  v^.cgRangeLo := oldLo;
  v^.cgRangeHi := oldHi;
  for k := 0 to accs.count - 1 do
  begin
    acc := PAccumulator(listGet(accs, k));
    if acc^.bounded then
    begin
      a := acc^.v;
      a^.cgLoopKnown := acc^.oldKnown;
      a^.cgLoopLo := acc^.oldLo;
      a^.cgLoopHi := acc^.oldHi;
    end;
  end;
  forgetRanges(written);
  for k := 0 to accs.count - 1 do
  begin
    acc := PAccumulator(listGet(accs, k));
    if acc^.bounded then
      setVarRange(acc^.v, true, acc^.lo, acc^.hi);
  end;
  listFree(written);
  listFree(accs);
  irSetInsertPoint(endB);
end;

type
  { a try-finally being emitted: tryFinallyBegin, the body, tryFinallyMiddle,
    the finally part, tryFinallyEnd }
  TTryFinally = record
    raisedB, finallyB, endB: PIRBlock;
    state, f: TV;
    c: PCleanup;
  end;

procedure tryFinallyBegin(var t: TTryFinally);
begin
  t.raisedB := irNewBlock('finally.raise');
  t.finallyB := irNewBlock('finally');
  t.endB := irNewBlock('try.end');
  t.state := irCreateTemp(irI32, 'finally.state');
  t.f := emitProtect(t.raisedB, 'try.body');
  t.c := newCleanup(clFinally, t.f);
  t.c^.state := t.state;
  t.c^.finallyB := t.finallyB;
  listAdd(cleanups, t.c);
end;

procedure tryFinallyMiddle(var t: TTryFinally);
var
  ignored: pointer;
begin
  ignored := listPop(cleanups);
  excCall1('__pas_exc_pop', t.f);
  irStore(i32c(0), t.state);
  irBr(t.finallyB);

  irSetInsertPoint(t.raisedB);
  irStore(i32c(1), t.state);
  irBr(t.finallyB);

  irSetInsertPoint(t.finallyB);
end;

procedure tryFinallyEnd(var t: TTryFinally);
var
  reraiseB: PIRBlock;
  sw: PIRInst;
  k: longint;
begin
  reraiseB := irNewBlock('finally.reraise');
  sw := irSwitch(irLoad(irI32, t.state, 'state'), t.endB);
  irAddCase(sw, i32c(1), reraiseB);
  for k := 0 to t.c^.exits.count - 1 do
    irAddCase(sw, i32c(2 + k), PIRBlock(listGet(t.c^.exits, k)));
  irSetInsertPoint(reraiseB);
  excCall1('__pas_reraise', t.f);
  irUnreachable;
  irSetInsertPoint(t.endB);
end;

type
  { a for-in loop over i64 indexes being emitted (forInLoopBegin, an
    iteration, forInLoopEnd) }
  TForInLoop = record
    loopB, latchB, incB, endB: PIRBlock;
    phi: PIRInst;
    i, hi: TV;
  end;

{ for i := lo to hi (signed; nothing if lo > hi), with break and continue:
  the iteration may branch to latchB to skip the rest of it. }
procedure forInLoopBegin(var l: TForInLoop; const lo, hi: TV);
var
  preB: PIRBlock;
begin
  l.loopB := irNewBlock('forin.body');
  l.latchB := irNewBlock('forin.latch');
  l.incB := irNewBlock('forin.inc');
  l.endB := irNewBlock('forin.end');
  l.hi := hi;
  preB := irInsertBlock;
  irCondBr(irICmp('sle', lo, hi, ''), l.loopB, l.endB, false);
  irSetInsertPoint(l.loopB);
  l.i := irPhi(irI64, 'in.index', l.phi);
  irAddIncoming(l.phi, lo, preB);
  pushLoop(l.latchB, l.endB);
end;

procedure forInLoopEnd(var l: TForInLoop);
begin
  popLoop;
  irBr(l.latchB);
  irSetInsertPoint(l.latchB);
  irCondBr(irICmp('eq', l.i, l.hi, 'in.done'), l.endB, l.incB, false);
  irSetInsertPoint(l.incB);
  irAddIncoming(l.phi, irBin('add', l.i, i64c(1), 'in.next'), l.incB);
  irBr(l.loopB);
  irSetInsertPoint(l.endB);
end;

{ One iteration of for-in loop s: the element variable bound to elemAddr,
  variable := element, the body. }
procedure forInIteration(s: PNode; const elemAddr: TV);
begin
  if s^.inElemVar <> nil then
    s^.inElemVar^.cgValue := irBox(elemAddr);
  if s^.inStep <> nil then
    visitStmt(s^.inStep);
  visitStmt(s^.inBody);
end;

{ for-in over elements lo..hi of type elemTy at base. }
procedure forInIndexed(s: PNode; const lo, hi: TV; elemTy: PIRType; const base: TV;
                       clampHeapAlign: boolean);
var
  l: TForInLoop;
  elemAddr: TV;
begin
  forInLoopBegin(l, lo, hi);
  elemAddr := irGEP1(elemTy, base, l.i, true, 'in.elem');
  if clampHeapAlign and (alignOf(s^.inElemType) > 16) then
    setAddrAlign(elemAddr, 16);
  forInIteration(s, elemAddr);
  forInLoopEnd(l);
end;

{   while e.MoveNext do begin variable := e.Current; Body end }
procedure emitEnumeratorLoop(s: PNode);
var
  condB, bodyB, endB: PIRBlock;
begin
  condB := irNewBlock('forin.cond');
  bodyB := irNewBlock('forin.body');
  endB := irNewBlock('forin.end');
  irBr(condB);
  irSetInsertPoint(condB);
  irCondBr(visitExpr(s^.inMoveNext), bodyB, endB, false);
  irSetInsertPoint(bodyB);
  pushLoop(condB, endB);
  if s^.inStep <> nil then
    visitStmt(s^.inStep);
  visitStmt(s^.inBody);
  popLoop;
  irBr(condB);
  irSetInsertPoint(endB);
end;

procedure emitForInEnumerator(s: PNode);
var
  c: PNode;
  ct, et: PType;
  slot: TV;
  t: TTryFinally;
begin
  c := s^.inColl;
  ct := c^.typ;
  if (ct^.kind = tyClass) or (ct^.kind = tyInterface) then
  begin
    slot := irCreateTemp(memType(ct), 'in.coll');
    irStore(visitExpr(c), slot);
    s^.inCollVar^.cgValue := irBox(slot);
  end
  else { a record: its methods get its address }
    s^.inCollVar^.cgValue := irBox(emitAddress(c));
  et := s^.inEnumVar^.varType;
  if (et^.kind <> tyClass) and (et^.kind <> tyInterface) then
  begin
    s^.inEnumVar^.cgValue := irBox(emitAddress(s^.inGetEnum));
    emitEnumeratorLoop(s);
    exit;
  end;
  slot := irCreateTemp(memType(et), 'in.enum');
  irStore(visitExpr(s^.inGetEnum), slot);
  s^.inEnumVar^.cgValue := irBox(slot);
  if et^.kind <> tyClass then
  begin
    emitEnumeratorLoop(s);
    exit;
  end;
  tryFinallyBegin(t);
  emitEnumeratorLoop(s);
  tryFinallyMiddle(t);
  emitFree(irLoad(irPtrT, slot, 'enum'));
  tryFinallyEnd(t);
end;

{   [hold the collection] lo, hi = its first and last index (i64)
    if lo > hi goto end
  loop:
    i = phi [lo, pre], [next, inc]
    [bind the element variable to element i]; variable := element; Body
  latch:                                    (continue)
    if i = hi goto end                      (test before stepping)
  inc:
    next = i + 1; goto loop
  An enumerator: e := Coll.GetEnumerator; while e.MoveNext do begin
  variable := e.Current; Body end, a class's e freed in a finally part. }
procedure emitForIn(s: PNode);
var
  c: PNode;
  elem: PType;
  base, desc, data, hi, v, n, slot, bit: TV;
  bd: TOrdinalBounds;
  lo64, hi64: int64;
  l: TForInLoop;
  member: PIRBlock;
  dyn: boolean;
  tmp: TV;
  br: TBitRef;
  condB, bodyB, endB: PIRBlock;
begin
  c := s^.inColl;
  elem := s^.inElemType;
  case s^.inKind of
    fikEnumerator:
      emitForInEnumerator(s);
    fikIterator:
      begin
        { held during the loop (and released after it, which stops it if
          it has more values: its finally parts run) }
        v := visitExpr(c);
        ignoredW := call1(classRuntime('__pas_gen_addref', 'void', 'ptr'), v, '');
        v := holdDynResult(v, c^.typ);
        condB := irNewBlock('forin.cond');
        bodyB := irNewBlock('forin.body');
        endB := irNewBlock('forin.end');
        irBr(condB);
        irSetInsertPoint(condB);
        irCondBr(emitIteratorNext(v), bodyB, endB, false);
        irSetInsertPoint(bodyB);
        pushLoop(condB, endB);
        forInIteration(s, iteratorValueAddr(v));
        popLoop;
        irBr(condB);
        irSetInsertPoint(endB);
      end;
    fikArray:
      begin
        base := emitAddress(c);
        bd := getOrdinalBounds(c^.typ^.indexType);
        if hasBitElements(c^.typ) then { each element's bits, copied }
        begin
          tmp := irCreateTemp(memType(c^.typ^.elementType), 'in.bits');
          forInLoopBegin(l, i64c(0), i64c(bd.hi - bd.lo));
          br.base := base;
          br.bit := irBin('mul', l.i, i64c(bitPackedWidth(c^.typ^.elementType)), 'bit');
          br.hasBit := true;
          br.constBit := 0;
          br.size := sizeOf_(c^.typ);
          br.t := c^.typ^.elementType;
          storeScalar(tmp, bitLoadRef(br), br.t);
          forInIteration(s, tmp);
          forInLoopEnd(l);
          exit;
        end;
        forInLoopBegin(l, i64c(0), i64c(bd.hi - bd.lo));
        forInIteration(s, irGEP2(memType(c^.typ), base, i64c(0), l.i, 'in.elem'));
        forInLoopEnd(l);
      end;
    fikOpenArray:
      begin
        desc := openDescriptor(c);
        data := irLoad(irPtrT, desc, 'data');
        hi := irBin('sub', openCount(desc), i64c(1), 'in.hi');
        forInIndexed(s, i64c(0), hi, memType(elem), data, true);
      end;
    fikSpan:
      begin
        tmp := visitExpr(c);
        data := irExtract(tmp, 0, irPtrT, 'span.ptr');
        hi := irBin('sub', irExtract(tmp, 1, irI64, 'span.len'), i64c(1), 'in.hi');
        forInIndexed(s, i64c(0), hi, memType(elem), data, true);
      end;
    fikDynArray, fikAnsiString:
      begin
        { a reference is held during the loop: changing the variable does
          not change the elements enumerated, as in Free Pascal }
        dyn := s^.inKind = fikDynArray;
        v := visitExpr(c);
        if dyn then
        begin
          astrV1('__pas_dyn_addref', v);
          v := holdDynResult(v, c^.typ);
          n := dynLengthOf(v, c);
        end
        else
        begin
          astrV1('__pas_astr_addref', v);
          v := holdResult(v);
          n := irCast('zext', call1(classRuntime('__pas_astr_length', 'i32', 'ptr'), v, ''),
                      irI64, '');
        end;
        forInIndexed(s, i64c(0), irBin('sub', n, i64c(1), 'in.hi'), memType(elem), v, dyn);
      end;
    fikShortString:
      begin
        base := emitPStr(c); { its characters are 1..length }
        n := irCast('zext', irLoad(irI8, base, 'length'), irI64, '');
        forInIndexed(s, i64c(1), n, irI8, base, false);
      end;
    fikStringConst:
      begin
        base := emitAddress(c);
        forInIndexed(s, i64c(0), i64c(getStringLength(c^.typ) - 1), irI8, base, false);
      end;
    fikSet:
      begin
        { the members in order: the set is evaluated once }
        v := visitExpr(c);
        lo64 := 0;
        hi64 := -1; { [] has none }
        slot := irNull;
        if elem <> nil then
        begin
          bd := getOrdinalBounds(elem);
          lo64 := bd.lo;
          if lo64 < 0 then
            lo64 := 0;
          hi64 := bd.hi;
          if hi64 > setStorageBits(c^.typ) - 1 then
            hi64 := setStorageBits(c^.typ) - 1;
          slot := irCreateTemp(memType(elem), 'in.elem');
        end;
        forInLoopBegin(l, i64c(lo64), i64c(hi64));
        bit := irCast('trunc',
                      irBin('lshr', v, setCast(l.i, 64, setStorageBits(c^.typ)), ''),
                      irI1, 'in.member');
        member := irNewBlock('forin.member');
        irCondBr(bit, member, l.latchB, false);
        irSetInsertPoint(member);
        if elem <> nil then
          storeScalar(slot, irCast('trunc', l.i, regType(elem), ''), elem);
        forInIteration(s, slot);
        forInLoopEnd(l);
      end;
    fikOrdinals:
      begin
        bd := getOrdinalBounds(elem);
        slot := irCreateTemp(memType(elem), 'in.elem');
        forInLoopBegin(l, i64c(bd.lo), i64c(bd.hi));
        storeScalar(slot, irCast('trunc', l.i, regType(elem), ''), elem);
        forInIteration(s, slot);
        forInLoopEnd(l);
      end;
  else
    ; { (errors were reported) }
  end;
end;

{ Ends the lifetime of v, a variable with block lifetime, leaving it
  empty. }
procedure endLifetime(v: PDecl);
var
  addr: TV;
begin
  addr := varAddress(v);
  finalizeValue(addr, v^.varType);
  emitZeroInit(addr, v^.varType);
end;

{ for var x in: x's lifetime ends with the loop. }
procedure visitForIn(s: PNode);
var
  t: TTryFinally;
begin
  if (s^.inInline = nil) or not hasBlockLifetime(s^.inInline) then
  begin
    emitForIn(s);
    exit;
  end;
  tryFinallyBegin(t);
  emitForIn(s);
  tryFinallyMiddle(t);
  endLifetime(s^.inInline);
  tryFinallyEnd(t);
end;

procedure visitCase(s: PNode);
const
  maxExpandedRange = 256;
var
  sel, lo, hi, inRange: TV;
  signed: boolean;
  defaultB, endB, armB, nextB: PIRBlock;
  largeRanges: TPtrList;
  sw: PIRInst;
  i, j: longint;
  arm: PCaseArm;
  cl: PCaseLabel;
  v, span, k: int64;
  lr: PLargeRange;
begin
  if s^.caseLowered <> nil then { on a string }
  begin
    visitStmt(s^.caseLowered);
    exit;
  end;
  sel := visitExpr(s^.selector);
  signed := isSignedOrdinal(s^.selector^.typ);
  defaultB := irNewBlock('case.default');
  endB := irNewBlock('case.end');
  sw := irSwitch(sel, defaultB);
  { ranges (Turbo/FPC) become switch cases when small; large ones are
    tested with comparisons in the default block }
  listInit(largeRanges);
  for i := 0 to s^.arms.count - 1 do
  begin
    arm := PCaseArm(listGet(s^.arms, i));
    armB := irNewBlock('case.arm');
    for j := 0 to arm^.labels.count - 1 do
    begin
      cl := PCaseLabel(listGet(arm^.labels, j));
      { the number of values less one, unsigned (for qword's labels) }
      {$Q-}{$R-}
      span := cl^.hiValue - cl^.loValue;
      {$Q+}{$R+}
      if (span < 0) or (span >= maxExpandedRange) then
      begin
        lr := PLargeRange(arenaAlloc(sizeof(TLargeRange)));
        lr^.lo := cl^.loValue;
        lr^.hi := cl^.hiValue;
        lr^.target := armB;
        listAdd(largeRanges, lr);
        continue;
      end;
      for k := 0 to span do
      begin
        {$Q-}{$R-}
        v := cl^.loValue + k;
        {$Q+}{$R+}
        irAddCase(sw, irConstInt(sel.t, v), armB);
      end;
    end;
    irSetInsertPoint(armB);
    visitStmt(arm^.body);
    irBr(endB);
  end;

  irSetInsertPoint(defaultB);
  for i := 0 to largeRanges.count - 1 do
  begin
    lr := PLargeRange(listGet(largeRanges, i));
    if signed then
    begin
      lo := irICmp('sge', sel, irConstInt(sel.t, lr^.lo), '');
      hi := irICmp('sle', sel, irConstInt(sel.t, lr^.hi), '');
    end
    else
    begin
      lo := irICmp('uge', sel, irConstInt(sel.t, lr^.lo), '');
      hi := irICmp('ule', sel, irConstInt(sel.t, lr^.hi), '');
    end;
    inRange := irBin('and', lo, hi, '');
    nextB := irNewBlock('case.range');
    irCondBr(inRange, lr^.target, nextB, false);
    irSetInsertPoint(nextB);
  end;
  if s^.elseLoc <> noLoc then
  begin
    visitStmtList(s^.elseBody);
    irBr(endB);
  end
  else if mode = lmISO then
    { ISO 7185 6.8.3.5: an error if no label equals the selector }
    emitRuntimeError('no ''case'' label matches the selector value', s^.b)
  else
    irBr(endB); { Turbo/FPC: nothing }
  irSetInsertPoint(endB);
  listFree(largeRanges);
end;

procedure visitGoto(s: PNode);
var
  l, owner: PDecl;
  buf, frame: TV;
begin
  l := s^.lblDecl;
  if l^.labelOwner = curRoutine then
    irBr(labelBlock(l))
  else
  begin
    { non-local: unwind to the owner's activation with _longjmp }
    owner := l^.labelOwner;
    if owner <> nil then
    begin
      frame := framePtrFor(owner);
      buf := irStructGEP(frameType(owner), frame, owner^.cgJmpSlot, '');
    end
    else
      buf := mainJmpBuf;
    rtv2(longJmpName, buf, i32c(l^.labelIndex));
    irUnreachable;
  end;
  irSetInsertPoint(irNewBlock('after.goto')); { unreachable code follows }
end;

procedure visitWith(s: PNode);
var
  i: longint;
  w: PWithContext;
begin
  { the record designators are evaluated once, on entry (ISO 6.8.3.10) }
  for i := 0 to s^.withRecords.count - 1 do
  begin
    w := PWithContext(listGet(s^.withRecords, i));
    { an object (objfpc) is evaluated, a record's address taken }
    if w^.rec^.typ^.kind = tyClass then
      w^.cgAddr := irBox(emitObject(w^.rec))
    else
      w^.cgAddr := irBox(emitAddress(w^.rec));
  end;
  visitStmt(s^.withBody);
end;

{ --- Exceptions (objfpc) --- }


{   push F; if (_setjmp(F)) goto except;  body; pop F; goto end
  except:
    exc = F.object; push H; if (_setjmp(H)) goto escape
    if (exc is C1) [ E1 := exc; handler1; pop H; free exc; goto end ] ...
    [else part; pop H; free exc; goto end]  or  pop H; reraise F
  escape: (an exception left a handler) free exc unless it is the one
    raised; reraise it }
procedure emitTryExcept(s: PNode);
var
  exceptB, endB, escapeB, doB, nextB: PIRBlock;
  f, obj, h, isv, slot: TV;
  c: PCleanup;
  ignored: pointer;
  i: longint;
  hd: PExceptHandler;

  procedure handlerDone; { a handler ran to its end }
  begin
    excCall1('__pas_exc_pop', h);
    excCall1('__pas_free_object', obj);
    irBr(endB);
  end;

begin
  exceptB := irNewBlock('try.except');
  endB := irNewBlock('try.end');
  f := emitProtect(exceptB, 'try.body');
  listAdd(cleanups, newCleanup(clTryBody, f));
  visitStmtList(s^.tryBody);
  ignored := listPop(cleanups);
  excCall1('__pas_exc_pop', f);
  irBr(endB);

  irSetInsertPoint(exceptB);
  obj := irLoad(irPtrT, irStructGEP(excFrameT, f, 1, ''), 'exc');
  escapeB := irNewBlock('handler.raise');
  h := emitProtect(escapeB, 'handler.match');
  c := newCleanup(clHandler, h);
  c^.obj := obj;
  listAdd(cleanups, c);
  listAdd(handledFrames, irBox(f));
  for i := 0 to s^.handlers.count - 1 do
  begin
    hd := PExceptHandler(listGet(s^.handlers, i));
    isv := irLoad(irPtrT, obj, 'vmt');
    isv := classIsVMT(isv, hd^.hClass);
    doB := irNewBlock('handler.do');
    nextB := irNewBlock('handler.next');
    irCondBr(isv, doB, nextB, false);
    irSetInsertPoint(doB);
    if hd^.hVar <> nil then
    begin
      slot := irCreateTemp(irPtrT, nm(hd^.hVar^.ident.name));
      irStore(obj, slot);
      hd^.hVar^.cgValue := irBox(slot);
    end;
    visitStmt(hd^.hBody);
    handlerDone;
    irSetInsertPoint(nextB);
  end;
  if (s^.handlers.count = 0) or (s^.tryElseLoc <> noLoc) then
  begin
    visitStmtList(s^.partBody);
    handlerDone;
  end
  else
  begin { no handler matches: on to the next try statement }
    excCall1('__pas_exc_pop', h);
    excCall1('__pas_reraise', f);
    irUnreachable;
  end;
  ignored := listPop(handledFrames);
  ignored := listPop(cleanups);

  irSetInsertPoint(escapeB);
  excCall2('__pas_reraise_free', h, obj);
  irUnreachable;
  irSetInsertPoint(endB);
end;

{   push F; if (_setjmp(F)) goto raised;  body; pop F; state = 0
  finally:
    finally part
    switch (state) [0: end; 1: reraise F; 2 + k: exit k (exit, break or
      continue out of the body)]
  raised: state = 1; goto finally }
{ The finally part of a routine with owned variables (owned, of PDecl):
  frees their objects, the last declared first. A destructor's exception
  does not stop the others; the first one is raised afterwards, unless an
  exception is already leaving the routine (state 1), which goes on. }
procedure emitFreeOwned(const owned: TPtrList; const state: TV);
var
  i: longint;
  pending, raised, ignored: TV;
begin
  pending := irCreateTemp(ownedExcT, 'owned.exc');
  irStore(irZero(ownedExcT), pending);
  for i := owned.count - 1 downto 0 do
    ignored := call2(classRuntime('__pas_owned_free', 'void', 'ptr,ptr'),
                     varAddress(PDecl(listGet(owned, i))), pending, '');
  raised := irICmp('eq', irLoad(irI32, state, 'state'), i32c(1), 'raised');
  raised := irCast('zext', raised, irI32, '');
  ignored := call2(classRuntime('__pas_owned_done', 'void', 'ptr,i32'), pending,
                   raised, '');
end;

{ The statements of sequence l from the one at index from. After one that
  declares owned variables, the rest is the protected part of a
  try-finally that frees them: their scope ends with the sequence, however
  it is left. }
procedure emitSequenceFrom(const l: TPtrList; from: longint);
var
  i, j: longint;
  d: PNode;
  v: PDecl;
  owned, scoped: TPtrList;
  t: TTryFinally;
  tail: boolean;
begin
  tail := atRoutineTail;
  atRoutineTail := false;
  for i := from to l.count - 1 do
  begin
    d := PNode(listGet(l, i));
    atRoutineTail := tail and (i + 1 = l.count);
    visitStmt(d);
    atRoutineTail := false;
    if (d^.kind <> nkVarDecl) and (d^.kind <> nkDestructure) then
      continue;
    listInit(scoped);
    if d^.kind = nkVarDecl then
    begin
      for j := 0 to d^.vdVars.count - 1 do
        if hasBlockLifetime(PDecl(listGet(d^.vdVars, j))) then
          listAdd(scoped, listGet(d^.vdVars, j));
    end
    else
    begin
      for j := 0 to d^.dsVars.count - 1 do
        if hasBlockLifetime(PDecl(listGet(d^.dsVars, j))) then
          listAdd(scoped, listGet(d^.dsVars, j));
    end;
    if scoped.count > 0 then
    begin
      tryFinallyBegin(t);
      emitSequenceFrom(l, i + 1);
      tryFinallyMiddle(t);
      for j := scoped.count - 1 downto 0 do
        endLifetime(PDecl(listGet(scoped, j)));
      tryFinallyEnd(t);
      listFree(scoped);
      exit;
    end;
    listFree(scoped);
    if d^.kind <> nkVarDecl then
      continue;
    listInit(owned);
    for j := 0 to d^.vdVars.count - 1 do
    begin
      v := PDecl(listGet(d^.vdVars, j));
      if v^.isOwned then
        listAdd(owned, v);
    end;
    if owned.count = 0 then
    begin
      listFree(owned);
      continue;
    end;
    tryFinallyBegin(t);
    emitSequenceFrom(l, i + 1);
    tryFinallyMiddle(t);
    emitFreeOwned(owned, t.state);
    tryFinallyEnd(t);
    listFree(owned);
    exit;
  end;
end;

procedure visitStmtList(const l: TPtrList);
begin
  emitSequenceFrom(l, 0);
end;

{ (a, b) := e;  var (a, b) := e;  -- the value kept in its hidden variable
  (a tuple written out: built in its own), then the assignments Sema made. }
procedure visitDestructureStmt(s: PNode);
var
  i: longint;
  saved: PNode;
  ignored: TV;
begin
  if s^.dsInit <> nil then
    visitStmt(s^.dsInit)
  else if s^.dsAssigns.count > 0 then
    ignored := emitAddress(s^.dsValue);
  for i := 0 to s^.dsAssigns.count - 1 do
  begin
    saved := initializingAssign;
    if (i < s^.dsVars.count) and hasBlockLifetime(PDecl(listGet(s^.dsVars, i))) then
      initializingAssign := PNode(listGet(s^.dsAssigns, i));
    visitStmt(PNode(listGet(s^.dsAssigns, i)));
    initializingAssign := saved;
  end;
end;

{ var x: T [:= e]: x is set each time the statement runs, to e or to zero
  (what it held, in an earlier iteration, is released). }
procedure visitVarDeclStmt(s: PNode);
var
  i: longint;
  v: PDecl;
  t: PType;
  addr, ignored: TV;
  saved: PNode;
begin
  if s^.vdAssign <> nil then
  begin
    { a variable with block lifetime is empty here }
    if hasBlockLifetime(PDecl(listGet(s^.vdVars, 0))) then
    begin
      saved := initializingAssign;
      initializingAssign := s^.vdAssign;
      visitStmt(s^.vdAssign);
      initializingAssign := saved;
      exit;
    end;
    { in a loop, each iteration has a new variable: the previous one's
      lifetime ends (an assignment alone would not finalize it) }
    { (a record with AddRef or Copy: its assignment sees to the value
      overwritten) }
    if loopBlocks.count > 0 then
      for i := 0 to s^.vdVars.count - 1 do
      begin
        v := PDecl(listGet(s^.vdVars, i));
        if containsManagementOp(v^.varType) and
           not ((v^.varType^.kind = tyRecord) and
                ((v^.varType^.recAddRef <> nil) or (v^.varType^.recCopyOp <> nil))) then
        begin
          finalizeValue(varAddress(v), v^.varType);
          emitZeroInit(varAddress(v), v^.varType);
        end;
      end;
    visitStmt(s^.vdAssign);
    exit;
  end;
  for i := 0 to s^.vdVars.count - 1 do
  begin
    v := PDecl(listGet(s^.vdVars, i));
    t := v^.varType;
    addr := varAddress(v);
    if v^.isOwned then
    begin
      ignored := call2(classRuntime('__pas_owned_set', 'void', 'ptr,ptr'), addr,
                       irNull, '');
      continue;
    end;
    if containsFile(t) then
      continue; { (opened when its routine starts) }
    if isManaged(t) and not hasBlockLifetime(v) then
      finalizeValue(addr, t);
    emitZeroInit(addr, t);
  end;
end;

procedure visitScopeStmt(s: PNode);
var
  t: TTryFinally;
  token, scope, slot, raised: TV;
begin
  if (s^.scopeToken <> nil) and (s^.scopeToken^.typ^.kind <> tyNil) then
    token := visitExpr(s^.scopeToken)
  else
    token := irNull;
  scope := call1(classRuntime('__pas_scope_enter', 'ptr', 'ptr'), token, 'scope');
  slot := irCreateTemp(irPtrT, 'scope.slot');
  irStore(scope, slot);
  pinInMemory(slot);
  tryFinallyBegin(t);
  visitStmtList(s^.scopeBody);
  tryFinallyMiddle(t);
  raised := irICmp('eq', irLoad(irI32, t.state, 'state'), i32c(1), 'raised');
  ignoredW := call2(classRuntime('__pas_scope_leave', 'void', 'ptr,i32'),
                    irLoad(irPtrT, slot, 'scope'), irCast('zext', raised, irI32, ''), '');
  tryFinallyEnd(t);
end;

{ yield e / yield break / yield from it. Each value is assigned into the
  iterator's slot: what it held is released. }
procedure visitYieldStmt(s: PNode);
var
  et, srcEt, ct: PType;
  slot, held, src: TV;
  e: PNode;
  t: TTryFinally;
  condB, bodyB, endB: PIRBlock;
begin
  et := curRoutine^.iterType^.iterElement;
  if s^.yieldValue = nil then { yield break }
  begin
    emitJump(exitBlock, nil);
    irSetInsertPoint(irNewBlock('after.jump')); { unreachable code follows }
    exit;
  end;
  if not s^.yieldFrom then
  begin
    slot := call0(classRuntime('__pas_gen_slot', 'ptr', ''), 'slot');
    storeExpr(slot, et, s^.yieldValue);
    ignoredW := call0(classRuntime('__pas_gen_yield', 'void', ''), '');
    exit;
  end;
  e := s^.yieldValue;
  ct := e^.typ;
  srcEt := ct^.iterElement;
  held := irCreateTemp(irPtrT, 'from');
  irStore(irZero(irPtrT), held);
  storeValue(held, visitExpr(e), ct); { (counted) }
  tryFinallyBegin(t);
  condB := irNewBlock('from.cond');
  bodyB := irNewBlock('from.body');
  endB := irNewBlock('from.end');
  irBr(condB);
  irSetInsertPoint(condB);
  irCondBr(emitIteratorNext(irLoad(irPtrT, held, 'from')), bodyB, endB, false);
  irSetInsertPoint(bodyB);
  src := iteratorValueAddr(irLoad(irPtrT, held, 'from'));
  slot := call0(classRuntime('__pas_gen_slot', 'ptr', ''), 'slot');
  if isStructured(et) then { (the same type: Sema) }
    copyValue(slot, src, et)
  else
    storeValue(slot, convertForAssign(loadScalar(src, srcEt, ''), srcEt, et, s^.b), et);
  ignoredW := call0(classRuntime('__pas_gen_yield', 'void', ''), '');
  irBr(condB);
  irSetInsertPoint(endB);
  tryFinallyMiddle(t);
  finalizeValue(held, ct);
  tryFinallyEnd(t);
end;

procedure visitDetachedStmt(s: PNode);
var
  t, fn, link, pair: TV;
begin
  t := visitExpr(s^.detCall);
  fn := irNull;
  link := irNull;
  if s^.detHandler <> nil then
  begin
    pair := emitRoutineValue(s^.detHandler);
    fn := irExtract(pair, 0, irPtrT, 'handler');
    link := irExtract(pair, 1, irPtrT, 'link');
  end;
  ignoredW := call3(classRuntime('__pas_task_detach', 'void', 'ptr,ptr,ptr'), t, fn, link, '');
end;

procedure emitTryFinally(s: PNode);
var
  t: TTryFinally;
begin
  tryFinallyBegin(t);
  visitStmtList(s^.tryBody);
  tryFinallyMiddle(t);
  visitStmtList(s^.partBody);
  tryFinallyEnd(t);
end;

procedure visitRaise(s: PNode);
var
  obj, addr, ignored: TV;
begin
  if s^.raiseObj = nil then
    excCall1('__pas_reraise', PTVBox(listGet(handledFrames, handledFrames.count - 1))^)
  else if s^.raiseAddr <> nil then
  begin
    { Free Pascal's order: the frame (only evaluated), the address, the
      object }
    if s^.raiseFrame <> nil then
      ignored := visitExpr(s^.raiseFrame);
    addr := visitExpr(s^.raiseAddr);
    obj := visitExpr(s^.raiseObj);
    ignored := call3(excRuntime('__pas_raise_at'), obj, whereText(s^.b), addr, '');
  end
  else
  begin
    obj := visitExpr(s^.raiseObj);
    excCall2('__pas_raise', obj, whereText(s^.b));
  end;
  irUnreachable;
  irSetInsertPoint(irNewBlock('after.raise')); { unreachable code follows }
end;

procedure visitStmt(s: PNode);
var
  mark, stringMark: longint;
  ignored: TV;
  b: PIRBlock;
  written, writtenReal: TPtrList;
  track, trackReal: boolean;
begin
  { statements carry their source position into the debug information }
  setDebugLoc(s^.b);
  mark := liveTemps.count;
  stringMark := stringTemps.count;
  { The ranges of rangeLocals (optimization3 item 4) hold from store to
    store in straight-line code. A statement with other control flow
    forgets those of the variables it writes when it ends, since they
    depend on the path taken; and when it starts, if code in it may run
    again or be reached from the middle of it (a loop, a try statement). A
    for loop does its own (visitFor). }
  track := (rangeLocals.count > 0) and
           not (s^.kind in [nkAssign, nkCompound, nkProcCall, nkEmpty, nkFor, nkWhile]);
  trackReal := (realRangeLocals.count > 0) and
               not (s^.kind in [nkAssign, nkCompound, nkProcCall, nkEmpty, nkFor, nkWhile]);
  if track then
  begin
    rangeLocalsWrittenBy(s, written);
    if not (s^.kind in [nkIf, nkCase, nkWith]) then
      forgetRanges(written);
  end;
  if trackReal then
  begin
    realLocalsWrittenBy(s, writtenReal);
    if not (s^.kind in [nkIf, nkCase, nkWith]) then
      forgetRealBounds(writtenReal);
  end;
  if not (s^.kind in [nkCompound, nkIf, nkAssign]) then
    atRoutineTail := false;
  case s^.kind of
    nkEmpty: ;
    nkCompound: visitStmtList(s^.stmts);
    nkAssign: visitAssign(s);
    nkProcCall: visitProcCall(s);
    nkIndirectCallStmt: ignored := visitExpr(s^.calleeExpr);
    nkIf: visitIf(s);
    nkForIn: visitForIn(s);
    nkWhile: visitWhile(s);
    nkRepeat: visitRepeat(s);
    nkFor: visitFor(s);
    nkCase: visitCase(s);
    nkLabeled:
      begin
        b := labelBlock(s^.lblDecl);
        irBr(b);
        irSetInsertPoint(b);
        visitStmt(s^.lblBody);
      end;
    nkGoto: visitGoto(s);
    nkWith: visitWith(s);
    nkTry:
      if s^.isFinally then
        emitTryFinally(s)
      else
        emitTryExcept(s);
    nkRaise: visitRaise(s);
    nkVarDecl: visitVarDeclStmt(s);
    nkDestructure: visitDestructureStmt(s);
    nkExprStmt: ignoredW := visitExpr(s^.exprStmtExpr);
    nkScope: visitScopeStmt(s);
    nkDetached: visitDetachedStmt(s);
    nkYield: visitYieldStmt(s);
  else
    ;
  end;
  if track then
  begin
    forgetRanges(written);
    listFree(written);
  end;
  if trackReal then
  begin
    forgetRealBounds(writtenReal);
    listFree(writtenReal);
  end;
  atRoutineTail := false;
  releaseTemps(mark); { the results held by its expressions }
  releaseStringTemps(stringMark);
end;

{ --- Declarations --- }

{ The bytes of a string or char constant for an object of type t (memory
  type ty): length-prefixed for short strings, padded with NULs or cut to
  the size (initializerForString). }
function stringInit(p: PCharArray; start, count: int64; ty: PIRType; t: PType): TV;
var
  bytes: TBuf;
  n: int64;
begin
  bufInit(bytes);
  if t^.kind = tyShortString then
  begin
    n := imin(count, t^.maxLength);
    bufAddChar(bytes, chr(n));
    bufAddChars(bytes, p, start, n);
  end
  else
    bufAddChars(bytes, p, start, count);
  while bytes.len < ty^.count do
    bufAddChar(bytes, #0);
  stringInit := irConstBytes(bytes.data, 0, ty^.count);
  bufFree(bytes);
end;

{ The constant of memory type ty whose bytes are those of s from offset
  (integers little-endian; bytes past the end are 0). }
function bytesConstant(s: PName; offset: int64; ty: PIRType): TV;
var
  v, i: int64;
  b: longint;
  elems: TPtrList;
begin
  case ty^.kind of
    ikInt:
      begin
        v := 0;
        for i := ty^.bits div 8 - 1 downto 0 do
        begin
          if offset + i < s^.len then
            b := ord(s^.chars^[offset + i])
          else
            b := 0;
          v := (v shl 8) or b;
        end;
        bytesConstant := irConstInt(ty, v);
      end;
    ikArray:
      begin
        listInit(elems);
        for i := 0 to ty^.count - 1 do
          listAdd(elems, irBox(bytesConstant(s, offset + i * ty^.elem^.size, ty^.elem)));
        bytesConstant := irConstArray(ty, elems);
        listFree(elems);
      end;
    ikStruct:
      begin
        listInit(elems);
        for i := 0 to ty^.fields.count - 1 do
          listAdd(elems, irBox(bytesConstant(s, offset + ty^.offsets^[i],
                                             PIRType(listGet(ty^.fields, i)))));
        bytesConstant := irConstStruct(ty, elems);
        listFree(elems);
      end;
  else
    bytesConstant := irZero(ty);
  end;
end;

function scalarConstant(const c: TConstValue; t: PType; ty: PIRType): TV;
var
  x: double;
  ch: char;
begin
  case c.kind of
    ckOrdinal:
      if t^.kind = tyReal then
      begin
        x := c.intVal;
        scalarConstant := irConstFP(ty, x);
      end
      else if t^.kind = tyAnsiString then
      begin
        ch := chr(c.intVal and 255);
        scalarConstant := getAnsiConstant(PCharArray(@ch), 0, 1);
      end
      else if t^.kind = tyShortString then
      begin
        { a char }
        ch := chr(c.intVal and 255);
        scalarConstant := stringInit(PCharArray(@ch), 0, 1, ty, t);
      end
      else
        scalarConstant := irConstInt(ty, c.intVal);
    ckReal: scalarConstant := irConstFP(ty, c.realVal);
    ckString:
      if t^.kind = tyAnsiString then
        scalarConstant := getAnsiConstant(c.strVal^.chars, 0, c.strVal^.len)
      else if t^.kind = tyRecord then { a TGUID from its string: its bytes }
        scalarConstant := bytesConstant(c.strVal, 0, ty)
      else
        scalarConstant := stringInit(c.strVal^.chars, 0, c.strVal^.len, ty, t);
  else
    scalarConstant := irZero(ty);
  end;
end;

{ The constant for a typed-constant initializer init of type t (memory
  type ty); folded is Sema's value for non-aggregates. }
{ Does t have a record laid out with a field alignment? }
function containsAlignedRecord(t: PType): boolean;
var
  i: longint;
  f: PDecl;
begin
  if t^.kind = tyArray then
    exit(containsAlignedRecord(t^.elementType));
  if t^.kind = tyRecord then
  begin
    if fieldAlignment(t) <> 0 then
      exit(true);
    for i := 0 to t^.allFields.count - 1 do
    begin
      f := PDecl(listGet(t^.allFields, i));
      if (f^.fieldType <> nil) and containsAlignedRecord(f^.fieldType) then
        exit(true);
    end;
  end;
  containsAlignedRecord := false;
end;

{ Writes the bytes of a typed constant's value (init, or folded for a
  scalar) of type t into bytes from offset (little-endian): ordinals,
  reals, short strings and char arrays, and arrays and records of them. }
procedure writeConstantBytes(init: PNode; const folded: TConstValue; t: PType;
                             bytes: PCharArray; offset: int64);
type
  TRealBits = record
    case boolean of
      true: (d: double);
      false: (bits: int64);
  end;
var
  i: longint;
  el: PAggElement;
  elem: PType;
  stride, size: int64;
  f: PDecl;
  ignored: PIRType;
  rb: TRealBits;
  ch: char;
  sg: single;
  sgBits: cardinal absolute sg;

  procedure putInt(v: int64);
  var
    b: int64;
  begin
    for b := 0 to size - 1 do
      bytes^[offset + b] := chr(longint((v shr (8 * b)) and 255));
  end;

  procedure putChars(p: PCharArray; n: int64);
  var
    b: int64;
  begin
    if t^.kind = tyShortString then
    begin
      if n > t^.maxLength then
        n := t^.maxLength;
      bytes^[offset] := chr(longint(n));
      for b := 0 to n - 1 do
        bytes^[offset + 1 + b] := p^[b];
      exit;
    end;
    b := 0;
    while (b < n) and (b < size) do
    begin
      bytes^[offset + b] := p^[b];
      b := b + 1;
    end;
  end;

begin
  if (init^.kind = nkAggregate) and (t^.kind = tyArray) then
  begin
    elem := t^.elementType;
    stride := sizeOf_(elem);
    for i := 0 to init^.aggElems.count - 1 do
    begin
      el := PAggElement(listGet(init^.aggElems, i));
      writeConstantBytes(el^.value, el^.folded, elem, bytes, offset + stride * i);
    end;
    exit;
  end;
  if (init^.kind = nkAggregate) and (t^.kind = tyRecord) then
  begin
    ignored := memType(t); { (its field offsets) }
    for i := 0 to init^.aggElems.count - 1 do
    begin
      el := PAggElement(listGet(init^.aggElems, i));
      f := findField(t, el^.field.name);
      if f <> nil then
        writeConstantBytes(el^.value, el^.folded, f^.fieldType, bytes,
                           offset + f^.cgOffset);
    end;
    exit;
  end;
  if init^.kind = nkAggregate then { (a scalar in parentheses) }
  begin
    el := PAggElement(listGet(init^.aggElems, 0));
    writeConstantBytes(el^.value, folded, t, bytes, offset);
    exit;
  end;
  size := sizeOf_(t);
  case folded.kind of
    ckOrdinal:
      if t^.kind = tyReal then
      begin
        rb.d := folded.intVal;
        putInt(rb.bits);
        if isSingle(t) then
        begin
          sg := folded.intVal;
          putInt(sgBits);
        end;
      end
      else if (t^.kind = tyShortString) or isStringType(t) then
      begin
        ch := chr(longint(folded.intVal and 255));
        putChars(PCharArray(@ch), 1);
      end
      else
        putInt(folded.intVal);
    ckReal:
      begin
        rb.d := folded.realVal;
        putInt(rb.bits);
        if isSingle(t) then { (4 bytes: the float's bits) }
        begin
          sg := folded.realVal;
          putInt(sgBits);
        end;
      end;
    ckString:
      putChars(folded.strVal^.chars, folded.strVal^.len);
  else
    begin
    end; { none }
  end;
end;

{ A procedural constant: nil, a routine, or a lambda (with no frame and no
  object), as (function, nil). }
function routineConstant(init: PNode; ty: PIRType): TV;
var
  r: PDecl;
  elems: TPtrList;
begin
  r := nil;
  while init^.kind = nkAggregate do { (@F) }
    init := PAggElement(listGet(init^.aggElems, 0))^.value;
  if init^.kind = nkAddrOf then
  begin
    if init^.addrLambda <> nil then
      r := init^.addrLambda
    else if init^.addrCode <> nil then
      r := init^.addrCode
    else if (init^.inner^.refDecl <> nil) and (init^.inner^.refDecl^.kind = dkRoutine) then
      r := init^.inner^.refDecl;
  end;
  if r = nil then { nil }
    exit(irZero(ty));
  r := canon(r);
  listInit(elems);
  listAdd(elems, irBox(irFuncRef(routineEntry(r))));
  listAdd(elems, irBox(irNull));
  routineConstant := irConstStruct(ty, elems);
  listFree(elems);
end;

function constantFor(init: PNode; const folded: TConstValue; t: PType; ty: PIRType): TV;
var
  i, j: longint;
  el, match: PAggElement;
  f: PDecl;
  fty: PIRType;
  elems: TPtrList;
  img: TBuf;
  n: int64;
begin
  if t^.kind = tyRoutine then
    exit(routineConstant(init, ty));
  if containsAlignedRecord(t) then { its bytes (Sema checked their types) }
  begin
    bufInit(img);
    n := sizeOf_(t);
    for i := 1 to n do
      bufAddChar(img, #0);
    writeConstantBytes(init, folded, t, img.data, 0);
    constantFor := bytesConstant(internChars(img.data, 0, n), 0, ty);
    bufFree(img);
    exit;
  end;
  if init^.kind <> nkAggregate then
    exit(scalarConstant(folded, t, ty));
  listInit(elems);
  if t^.kind = tyArray then
  begin
    for i := 0 to init^.aggElems.count - 1 do
    begin
      el := PAggElement(listGet(init^.aggElems, i));
      listAdd(elems, irBox(constantFor(el^.value, el^.folded, t^.elementType, ty^.elem)));
    end;
    constantFor := irConstArray(ty, elems);
    listFree(elems);
    exit;
  end;
  if t^.kind = tyRecord then
  begin
    { fixed fields only (Sema rejects variant parts); missing ones are 0 }
    for i := 0 to t^.fieldList^.fixed.count - 1 do
    begin
      f := PDecl(listGet(t^.fieldList^.fixed, i));
      fty := PIRType(listGet(ty^.fields, i));
      match := nil;
      for j := 0 to init^.aggElems.count - 1 do
      begin
        el := PAggElement(listGet(init^.aggElems, j));
        if el^.field.name = f^.ident.name then
          match := el;
      end;
      if match <> nil then
        listAdd(elems, irBox(constantFor(match^.value, match^.folded, f^.fieldType, fty)))
      else
        listAdd(elems, irBox(irZero(fty)));
    end;
    constantFor := irConstStruct(ty, elems);
    listFree(elems);
    exit;
  end;
  { a scalar in parentheses }
  listFree(elems);
  el := PAggElement(listGet(init^.aggElems, 0));
  constantFor := constantFor(el^.value, folded, t, ty);
end;

{ A static variable: a typed constant, or a variable of the program or of
  a unit (zero-initialized: ISO leaves them undefined; this makes programs
  deterministic at no cost). }
function definedClass(d: PDecl): PType; forward;

{ A program, unit or class variable (pas.<class>.<name>), or a typed
  constant. }
procedure emitStaticVar(v: PDecl);
var
  ty: PIRType;
  init: TV;
  name: string;
  deferred, readOnly: boolean;
begin
  ty := memType(v^.varType);
  { const X = Embed(...): never written, so in read-only memory }
  readOnly := v^.isEmbedded and v^.isReadOnly;
  irThreadLocal := v^.isThreadVar;
  if v^.cgImported then
    { a variable of a separately compiled unit: declared only }
    v^.cgValue := irBox(irGlobal(nm(v^.cgExport), 'external', ty, irNull, readOnly,
                                 false, true, 0))
  else
  begin
    { one holding procedural values gets its value once the routines are
      declared (finishStaticInits) }
    deferred := (v^.init <> nil) and containsRoutineType(v^.varType);
    if deferred then
    begin
      init := irZero(ty); { (none yet: irSetGlobalInit) }
      listAdd(deferredInits, v);
    end
    else if v^.isEmbedded then
      init := irConstBytes(v^.embedData, 0, v^.embedLen) { (as one block) }
    else if v^.init <> nil then
      init := constantFor(v^.init, v^.initValue, v^.varType, ty)
    else
      init := irZero(ty);
    if v^.cgExport <> nil then
      v^.cgValue := irBox(irGlobal(nm(v^.cgExport), '', ty, init, readOnly, false,
                                   deferred, 0))
    else
    begin
      if v^.isClassVar then
        name := 'pas.' + lowerStr(nm(v^.varClass^.declName)) + '.' + nm(v^.ident.name)
      else
        name := 'pas.' + nm(v^.ident.name);
      v^.cgValue := irBox(irGlobal(name, 'internal', ty, init, readOnly, false, deferred,
                                   0));
    end;
  end;
  { class variables have no debug information }
  if dbgOn and not v^.cgImported and not v^.isClassVar then
    declareGlobalDebugInfo(v, PTVBox(v^.cgValue)^);
end;

function advancedRecord(d: PDecl): PType; forward;

{ decls, each followed by the types declared in it when it is a class or an
  advanced record (recursively). }
procedure addWithNested(d: PDecl; var outList: TPtrList);
var
  c: PType;
  j: longint;
  m: PDecl;
begin
  listAdd(outList, d);
  c := definedClass(d);
  if c = nil then
    c := advancedRecord(d);
  if c <> nil then
    for j := 0 to c^.classMembers.count - 1 do
    begin
      m := PDecl(listGet(c^.classMembers, j));
      if m^.kind = dkType then
        addWithNested(m, outList);
    end;
end;

function withNested(const decls: TPtrList): TPtrList;
var
  outList: TPtrList;
  i: longint;
begin
  listInit(outList);
  for i := 0 to decls.count - 1 do
    addWithNested(PDecl(listGet(decls, i)), outList);
  withNested := outList;
end;

procedure emitGlobals(blk: PBlock);
var
  g: TV;
  i, j: longint;
  d, m: PDecl;
  c: PType;
  decls: TPtrList;
begin
  decls := withNested(blk^.decls);
  for i := 0 to decls.count - 1 do
  begin
    d := PDecl(listGet(decls, i));
    c := definedClass(d);
    if c = nil then
      c := advancedRecord(d); { (an advanced record's, a helper's) }
    if c <> nil then { its class variables }
    begin
      for j := 0 to c^.classMembers.count - 1 do
      begin
        m := PDecl(listGet(c^.classMembers, j));
        if m^.kind = dkVar then
          emitStaticVar(m);
      end;
      continue;
    end;
    if (d^.kind = dkVar) and (d^.absTarget = nil) and d^.varExternal then
    begin
      { a C variable: its symbol, defined elsewhere }
      if not isErrno(d) then
      begin
        irThreadLocal := d^.isThreadVar;
        if not irFindGlobal(externalVarName(d), g) then
          g := irGlobal(externalVarName(d), 'external', memType(d^.varType), irNull,
                        false, false, true, 0);
        irThreadLocal := false;
        d^.cgValue := irBox(g);
      end;
      continue;
    end;
    if (d^.kind = dkVar) and (d^.absTarget = nil) then
      emitStaticVar(d);
  end;
end;

{ An external (C) routine: no static link, C types (getOrInsertFunction);
  records by value as the C ABI of the target says (planExternal). A C name
  may be declared more than once, with other parameters (objc_msgSend, ioctl):
  the module has one function of that name, so each call has its own type and
  attributes (emitCall), and the function keeps only the attributes that all
  its declarations of its type agree on (a call has the function's too):
  smallint and word are both i16, and a record returned in memory is a pointer
  like any other. }
procedure declareExternal(r: PDecl);
var
  sym: string;
  i: longint;
  plan: PCRoutinePlan;
  a: PCArgPlan;
  f: PIRFunc;
  own: TPtrList; { of PName: the attributes of r's parameters (nil: none) }

  procedure setOwn(at: longint; const attrs: string);
  begin
    if attrs <> '' then
      listSet(own, at, intern(attrs));
  end;

  function sameType: boolean;
  var
    j: longint;
  begin
    sameType := false;
    if r^.isVarArgs or (f^.paramText <> '') or (f^.ret <> plan^.retTy) or
       (f^.params.count <> plan^.params.count) then
      exit;
    for j := 0 to f^.params.count - 1 do
      if listGet(f^.params, j) <> listGet(plan^.params, j) then
        exit;
    sameType := true;
  end;

begin
  if (r^.externalName <> nil) and (r^.externalName^.len > 0) then
    sym := nm(r^.externalName)
  else
    sym := nm(r^.ident.spelling); { (an empty name is the routine's own, as in CodeGen.cpp) }
  plan := planExternal(r);
  listInit(own);
  for i := 0 to plan^.params.count - 1 do
    listAdd(own, nil);
  if plan^.retKind = crSret then
    setOwn(0, cSretAttrs(plan));
  for i := 0 to r^.params.count - 1 do
  begin
    a := PCArgPlan(listGet(plan^.args, i));
    if a^.kind <> caScalar then
      setOwn(a^.first, cArgAttrs(a))
    else if not r^.isVarArgs then
      setOwn(a^.first, cNarrowAttrs(PDecl(listGet(r^.params, i)),
                                    PIRType(listGet(plan^.params, a^.first))));
  end;
  f := irFindFunction(sym);
  if f = nil then
  begin
    if r^.isVarArgs then
      f := irDeclareFunction(sym, plan^.retTy, plan^.params, '',
                             irVarArgParams(plan^.params))
    else
      f := irDeclareFunction(sym, plan^.retTy, plan^.params, '', '');
    f^.isExternalC := true;
    { the Windows API of 32-bit x86: the callee pops its parameters, and the
      linker's name has their size (_Beep@8); elsewhere stdcall is C's }
    if (r^.callConv = ccStdCall) and not r^.isVarArgs and isX86Triple(cgTriple) then
      f^.callConv := 'x86_stdcallcc';
    { a C bool is returned zero-extended }
    if (plan^.retKind = crScalar) and (plan^.retTy = irI1) then
      irSetRetAttrs(f, 'zeroext');
    for i := 0 to own.count - 1 do
      if listGet(own, i) <> nil then
        irSetArgAttrs(f, i, nameStr(PName(listGet(own, i))));
  end
  else if f^.isExternalC and sameType then
    for i := 0 to own.count - 1 do
      if listGet(own, i) = nil then
        irClearArgAttrs(f, i)
      else if irArgAttrs(f, i) <> nameStr(PName(listGet(own, i))) then
        irClearArgAttrs(f, i);
  r^.cgFunc := f;
end;

{ The class d (a type declaration) defines, not a forward one, or nil. }
{ the interface d defines (not a forward declaration), or nil }
function definedInterface(d: PDecl): PType;
begin
  definedInterface := nil;
  if (d^.kind = dkType) and (d^.typeSpec <> nil) and
     (d^.typeSpec^.kind = tsInterface) and not d^.typeSpec^.isForwardIntf and
     (d^.declType <> nil) and (d^.declType^.kind = tyInterface) then
    definedInterface := d^.declType;
end;

{ The member table of the advanced record d declares, or nil. }
function advancedRecord(d: PDecl): PType;
begin
  advancedRecord := nil;
  if (d^.kind = dkType) and (d^.typeSpec <> nil) and (d^.typeSpec^.kind = tsHelper) then
  begin
    if (d^.declType <> nil) and (d^.declType^.kind = tyClass) then
      advancedRecord := d^.declType;
    exit;
  end;
  if (d^.kind = dkType) and (d^.declType <> nil) and (d^.declType^.kind = tyRecord) then
    advancedRecord := d^.declType^.memberTable;
end;

function definedClass(d: PDecl): PType;
begin
  definedClass := nil;
  if (d^.kind = dkType) and (d^.typeSpec <> nil) and (d^.typeSpec^.kind = tsClass) and
     not d^.typeSpec^.isForwardClass and (d^.declType <> nil) and
     (d^.declType^.kind = tyClass) then
    definedClass := d^.declType;
end;

{ The parameter types of routine r's function: static link, [Self], the
  parameters. }
procedure routineParamTypesMask(r: PDecl; var params: TPtrList; sliceMask: longint);
var
  j: longint;
begin
  if needsLink(r) then
    listAdd(params, irPtrT);
  if hasSelf(r) then
    listAdd(params, irPtrT);
  if r^.isFunction and returnsByPointer(r^.resultType) then
    listAdd(params, irPtrT); { where the result goes }
  for j := 0 to r^.params.count - 1 do
  begin
    if (j < 32) and ((sliceMask and (1 shl j)) <> 0) then
    begin
      listAdd(params, irPtrT);
      listAdd(params, irI32);
    end
    else
      listAdd(params, paramIRType(PDecl(listGet(r^.params, j))));
  end;
end;

procedure routineParamTypes(r: PDecl; var params: TPtrList);
begin
  routineParamTypesMask(r, params, 0);
end;

function routineRetType(r: PDecl): PIRType;
begin
  if r^.isFunction and not returnsByPointer(r^.resultType) then
    routineRetType := regType(r^.resultType)
  else
    routineRetType := irVoidT;
end;

{ A class: its VMT (defined once all methods are declared), and for a
  class of a separately compiled unit its methods' declarations. }
procedure declareClassCG(d: PDecl; c: PType);
var
  ty: PIRType;
  name, linkage: string;
  i: longint;
  m: PDecl;
  params: TPtrList;
begin
  listAdd(allClasses, c);
  ty := irArray(6 + c^.classVTable.count, irPtrT);
  if d^.cgExport = nil then
  begin
    name := 'vmt.' + lowerStr(nm(c^.declName));
    linkage := 'internal';
  end
  else
  begin
    name := nm(d^.cgExport);
    linkage := '';
  end;
  if d^.cgImported then
    linkage := 'external';
  mapPut(vmts, c^.id, irBox(irGlobal(name, linkage, ty, irNull, true, false, true, 0)));
  if not d^.cgImported then
  begin
    listAdd(vmtsToDefine, c);
    exit;
  end;
  for i := 0 to c^.classMembers.count - 1 do
  begin
    m := PDecl(listGet(c^.classMembers, i));
    if (m^.kind = dkRoutine) and not m^.isAbstract and (m^.memberKey = nil) then
    begin
      listInit(params);
      routineParamTypes(m, params);
      m^.cgFunc := irDeclareFunction(nm(m^.cgExport), routineRetType(m), params, '', '');
      listFree(params);
      if (m^.asyncType <> nil) or (m^.iterType <> nil) then
        declareAsync(m, nm(m^.cgExport), true, true);
    end;
  end;
end;

{ An interface's iid: a constant holding its name (length-prefixed),
  pas.<unit>$<name>$iid for an interface of a unit's interface. }
procedure declareInterfaceCG(d: PDecl; t: PType);
var
  b: TBuf;
  name, linkage: string;
  init: TV;
  ty: PIRType;
begin
  bufInit(b);
  bufAddChar(b, chr(t^.declName^.len));
  bufAddChars(b, t^.declName^.chars, 0, t^.declName^.len);
  ty := irArray(b.len, irI8);
  init := irConstBytes(b.data, 0, b.len);
  if d^.cgExport = nil then
  begin
    name := 'iid.' + lowerStr(nm(t^.declName));
    linkage := 'internal';
  end
  else
  begin
    name := nm(d^.cgExport);
    linkage := '';
  end;
  if d^.cgImported then
  begin
    linkage := 'external';
    init := irNull;
  end;
  mapPut(iids, t^.id, irBox(irGlobal(name, linkage, ty, init, true, false,
                                     d^.cgImported, 0)));
  bufFree(b);
end;

{ The interface table of class c (null without interfaces): its
  interfaces' iids and method tables. }
function interfaceTable(c: PType): TV;
var
  name: string;
  entries, methods, params: TPtrList;
  k, j: longint;
  impl: PInterfaceImpl;
  r: PDecl;
  t, cleanupFn: TV;
  cleanup: boolean;
  f: PIRFunc;
begin
  cleanup := hasManagedFields(c);
  if (c^.classInterfaces.count = 0) and not cleanup then
    exit(irNull);
  name := lowerStr(nm(c^.declName));
  cleanupFn := irNull;
  if cleanup then
  begin
    listInit(params);
    listAdd(params, irPtrT);
    f := irCreateFunction('cleanup.' + name, 'internal', irVoidT, params);
    irSetArgName(f, 0, 'self');
    listAdd(cleanupClasses, c);
    listAdd(cleanupFns, f);
    cleanupFn := irFuncRef(f);
  end;
  listInit(entries);
  listAdd(entries, irBox(irConstIntToPtr(c^.classInterfaces.count)));
  listAdd(entries, irBox(cleanupFn));
  for k := 0 to c^.classInterfaces.count - 1 do
  begin
    impl := PInterfaceImpl(listGet(c^.classInterfaces, k));
    listInit(methods);
    for j := 0 to impl^.methods.count - 1 do
    begin
      r := PDecl(listGet(impl^.methods, j));
      if r^.isAbstract then
        listAdd(methods, irBox(irFuncRef(classRuntime('__pas_abstract_error', 'void', ''))))
      else if r^.asyncType <> nil then
        listAdd(methods, irBox(irFuncRef(PIRFunc(r^.cgTaskEntry))))
      else
        listAdd(methods, irBox(irFuncRef(fnOf(r))));
    end;
    t := irGlobal('itable.' + name + '.' + lowerStr(nm(impl^.intf^.declName)), 'internal',
                  irArray(methods.count, irPtrT),
                  irConstArray(irArray(methods.count, irPtrT), methods), true, false,
                  false, 0);
    listFree(methods);
    listAdd(entries, irBox(iidOf(impl^.intf)));
    listAdd(entries, irBox(t));
  end;
  interfaceTable := irGlobal('intfs.' + name, 'internal', irArray(entries.count, irPtrT),
                             irConstArray(irArray(entries.count, irPtrT), entries),
                             true, false, false, 0);
  listFree(entries);
end;

{ Fills in the VMTs: parent VMT, class name, virtual methods. }
{ The static variables holding procedural values: their initial values,
  now that the routines are declared. }
procedure finishStaticInits;
var
  i: longint;
  v: PDecl;
begin
  for i := 0 to deferredInits.count - 1 do
  begin
    v := PDecl(listGet(deferredInits, i));
    irSetGlobalInit(PTVBox(v^.cgValue)^,
                    constantFor(v^.init, v^.initValue, v^.varType, memType(v^.varType)));
  end;
  listClear(deferredInits);
end;

procedure defineVMTs;
var
  i, j: longint;
  c, a: PType;
  r: PDecl;
  elems, anc, ancElems: TPtrList;
  g: PTVBox;
  ancTy, vmtTy: PIRType;
  ancG: TV;
begin
  for i := 0 to vmtsToDefine.count - 1 do
  begin
    c := PType(listGet(vmtsToDefine, i));
    listInit(elems);
    listAdd(elems, irBox(vmtOf(c^.classParent)));
    listAdd(elems, irBox(getPStrConstant(c^.declName^.chars, 0, c^.declName^.len)));
    listAdd(elems, irBox(irConstIntToPtr(instanceSize(c))));
    listAdd(elems, irBox(interfaceTable(c)));
    { the ancestor display: the VMTs from the root down to c (item 12) }
    listInit(anc);
    a := c;
    while a <> nil do
    begin
      listAdd(anc, irBox(vmtOf(a)));
      a := a^.classParent;
    end;
    listInit(ancElems);
    for j := anc.count - 1 downto 0 do
      listAdd(ancElems, listGet(anc, j));
    ancTy := irArray(anc.count, irPtrT);
    ancG := irGlobal('ancestors.' + lowerStr(nm(c^.declName)), 'internal', ancTy,
                     irConstArray(ancTy, ancElems), true, false, false, 8);
    listFree(ancElems);
    listAdd(elems, irBox(irConstIntToPtr(anc.count - 1)));
    listAdd(elems, irBox(ancG));
    for j := 0 to c^.classVTable.count - 1 do
    begin
      r := PDecl(listGet(c^.classVTable, j));
      if r^.objMethod = obDestroy then
        listAdd(elems, irBox(irFuncRef(classRuntime('__pas_tobject_destroy', 'void',
                                                    'ptr,ptr'))))
      else if r^.isAbstract then
        listAdd(elems, irBox(irFuncRef(classRuntime('__pas_abstract_error', 'void', ''))))
      else if r^.asyncType <> nil then { (the entry of its task) }
        listAdd(elems, irBox(irFuncRef(PIRFunc(r^.cgTaskEntry))))
      else
        listAdd(elems, irBox(irFuncRef(fnOf(r))));
    end;
    vmtTy := irArray(elems.count, irPtrT);
    g := PTVBox(mapGet(vmts, c^.id));
    irSetGlobalInit(g^, irConstArray(vmtTy, elems));
    listFree(elems);
    listFree(anc);
  end;
  listClear(vmtsToDefine);
end;

{ --- Pin analysis (optimization2 item 3) -------------------------------- }

{ The variable whose storage a write through e changes: x, r.f and a[i]
  write x, r and a (not the index). An absolute variable writes its root. }
procedure paAddTarget(e: PNode; var outSet: TPtrList); forward;

procedure paAddTarget(e: PNode; var outSet: TPtrList);
begin
  if e = nil then
    exit;
  case e^.kind of
    nkParen:
      paAddTarget(e^.inner, outSet);
    nkNameRef:
      if (e^.refDecl <> nil) and (e^.refDecl^.kind = dkVar) then
      begin
        if e^.refDecl^.absRoot <> nil then
          listAddUnique(outSet, e^.refDecl^.absRoot)
        else
          listAddUnique(outSet, e^.refDecl);
      end
      else if e^.refWith <> nil then
        paAddTarget(e^.refWith^.rec, outSet);
    nkField:
      paAddTarget(e^.base, outSet);
    nkIndex:
      if not paSkipIndex then
        paAddTarget(e^.base, outSet);
    nkDeref:
      { the pointee changes; keep the pointer in memory too }
      paAddTarget(e^.inner, outSet);
  end;
end;

procedure paExpr(e: PNode; var used, written: TPtrList;
                 collectUsed, collectWritten: boolean); forward;

{ The variables an assignment target reads to compute its address: a[i]
  reads a and i, p^ reads p, r.f reads r, but x := e does not read x. }
procedure paAddTargetReads(e: PNode; var used: TPtrList);
begin
  if e = nil then
    exit;
  case e^.kind of
    nkParen:
      paAddTargetReads(e^.inner, used);
    nkNameRef:
      ;
    nkField:
      paExpr(e^.base, used, paDummy, true, false);
    nkIndex:
      begin
        paExpr(e^.base, used, paDummy, true, false);
        paExpr(e^.index, used, paDummy, true, false);
      end;
    nkDeref:
      paExpr(e^.inner, used, paDummy, true, false);
  end;
end;

procedure paList(const l: TPtrList; var used, written: TPtrList;
                 collectUsed, collectWritten: boolean);
var
  i: longint;
begin
  for i := 0 to l.count - 1 do
    paStmt(PNode(listGet(l, i)), used, written, collectUsed, collectWritten);
end;

procedure paCallWrites(d: PDecl; const args: TPtrList; var written: TPtrList);
var
  i: longint;
  p: PDecl;
  procedure mark(idx: longint);
  begin
    if idx < args.count then
      paAddTarget(PNode(listGet(args, idx)), written);
  end;
begin
  if (d <> nil) and (d^.kind = dkBuiltin) then
  begin
    case d^.builtin of
      bkWrite, bkWriteln, bkHalt, bkBreak, bkContinue,
      bkSizeOf, bkOffsetOf, bkEmbed, bkLow, bkHigh, bkAssigned, bkParamCount, bkParamStr,
      bkExceptAddr, bkLength, bkCopy, bkSlice, bkPos, bkConcat, bkUpCase,
      bkEof, bkEoln, bkFilePos, bkFileSize, bkGetFileHandle,
      bkAbs, bkSqr, bkOdd, bkOrd, bkChr, bkSucc, bkPred,
      bkSin, bkCos, bkExp, bkLn, bkSqrt, bkArctan, bkTrunc, bkRound,
      bkBEtoN, bkNtoBE, bkLEtoN, bkNtoLE, bkSwapEndian,
      bkPopCnt, bkCountTrailingZeros, bkCountLeadingZeros,
      bkVectorSelect, bkVectorMin, bkVectorMax, bkVectorAbs,
      bkVectorSum, bkVectorAny, bkVectorAll,
      bkVectorSqrt, bkVectorFma, bkVectorShuffle, bkVectorLookup16, bkVectorDot,
      bkVectorLen, bkVectorWhile,
      bkTileZero, bkTileMopa, bkTileMops, bkTileLoadRow, bkTileStoreRow:
        exit;
      bkExit:
        if (args.count > 0) and (paCurResult <> nil) and not paSkipArrays then
          listAddUnique(written, paCurResult);
      bkSetLength:
        if not paSkipArrays or (args.count = 0) or
           (plainAssignTarget(PNode(listGet(args, 0))) = nil) then
          mark(0);
      bkInc, bkDec, bkDelete, bkInsert, bkGetMem, bkFreeMem,
      bkReallocMem, bkFillChar, bkNew, bkDispose, bkAssign, bkAssignFile,
      bkReset, bkRewrite, bkGet, bkPut, bkPage, bkClose, bkCloseFile,
      bkFlush, bkSeek:
        mark(0);
      bkMove:
        mark(1);
      bkBlockRead, bkBlockWrite:
        for i := 1 to args.count - 1 do
          mark(i);
      bkPack, bkUnpack:
        for i := 0 to args.count - 1 do
          mark(i);
    else
      for i := 0 to args.count - 1 do
        mark(i);
    end;
    exit;
  end;
  if (d <> nil) and (d^.kind = dkRoutine) then
  begin
    for i := 0 to args.count - 1 do
    begin
      if i >= d^.params.count then
        break;
      p := PDecl(listGet(d^.params, i));
      if (p^.varKind = vkVarParam) or p^.isOut then
        mark(i);
    end;
    exit;
  end;
  { a procedural value or an unknown declaration }
  for i := 0 to args.count - 1 do
    mark(i);
end;

procedure paExpr(e: PNode; var used, written: TPtrList;
                 collectUsed, collectWritten: boolean);
var
  i: longint;
  el: PAggElement;
  se: PSetElement;
begin
  if e = nil then
    exit;
  case e^.kind of
    nkNameRef:
      if (e^.refDecl <> nil) and (e^.refDecl^.kind = dkVar) then
      begin
        if collectUsed then
          if e^.refDecl^.absRoot <> nil then
            listAddUnique(used, e^.refDecl^.absRoot)
          else
            listAddUnique(used, e^.refDecl);
      end
      else if e^.refWith <> nil then
        paExpr(e^.refWith^.rec, used, written, collectUsed, collectWritten);
    nkAddrOf:
      begin
        { the address escapes: a call inside the protected code may write it }
        if collectWritten then
          paAddTarget(e^.inner, written);
        paExpr(e^.inner, used, written, collectUsed, collectWritten);
      end;
    nkParen, nkDeref, nkMove:
      begin
        if (e^.kind = nkMove) and paSkipArrays and collectWritten then
          paAddTarget(e^.inner, written);
        paExpr(e^.inner, used, written, collectUsed, collectWritten);
      end;
    nkUnary:
      begin
        { (old(x) reads the value kept at entry, not x) }
        paExpr(e^.operand, used, written, collectUsed and (e^.uop <> uoOld),
               collectWritten);
      end;
    nkBinary:
      begin
        paExpr(e^.lhs, used, written, collectUsed, collectWritten);
        paExpr(e^.rhs, used, written, collectUsed, collectWritten);
      end;
    nkCall:
      begin
        if collectWritten then
        begin
          paCallWrites(e^.callDecl, e^.args, written);
          if e^.callWith <> nil then
            paAddTarget(e^.callWith^.rec, written);
          paAddTarget(e^.calleeExpr, written);
        end;
        if e^.callWith <> nil then
          paExpr(e^.callWith^.rec, used, written, collectUsed, collectWritten);
        paExpr(e^.calleeExpr, used, written, collectUsed, collectWritten);
        for i := 0 to e^.args.count - 1 do
          paExpr(PNode(listGet(e^.args, i)), used, written,
                 collectUsed, collectWritten);
      end;
    nkIndirectCall:
      begin
        if collectWritten then
        begin
          for i := 0 to e^.args.count - 1 do
            paAddTarget(PNode(listGet(e^.args, i)), written);
          paAddTarget(e^.calleeExpr, written);
        end;
        paExpr(e^.calleeExpr, used, written, collectUsed, collectWritten);
        for i := 0 to e^.args.count - 1 do
          paExpr(PNode(listGet(e^.args, i)), used, written,
                 collectUsed, collectWritten);
      end;
    nkFormatted:
      begin
        paExpr(e^.fmtValue, used, written, collectUsed, collectWritten);
        paExpr(e^.fmtWidth, used, written, collectUsed, collectWritten);
        paExpr(e^.fmtPrecision, used, written, collectUsed, collectWritten);
      end;
    nkIndex:
      begin
        paExpr(e^.base, used, written, collectUsed, collectWritten);
        paExpr(e^.index, used, written, collectUsed, collectWritten);
      end;
    nkField:
      paExpr(e^.base, used, written, collectUsed, collectWritten);
    nkSetCtor:
      for i := 0 to e^.setElems.count - 1 do
      begin
        se := PSetElement(listGet(e^.setElems, i));
        paExpr(se^.lo, used, written, collectUsed, collectWritten);
        paExpr(se^.hi, used, written, collectUsed, collectWritten);
      end;
    nkAggregate:
      for i := 0 to e^.aggElems.count - 1 do
      begin
        el := PAggElement(listGet(e^.aggElems, i));
        paExpr(el^.value, used, written, collectUsed, collectWritten);
      end;
    nkTemplate:
      for i := 0 to e^.tmplParts.count - 1 do
        paExpr(PNode(listGet(e^.tmplParts, i)), used, written,
               collectUsed, collectWritten);
    nkTuple:
      for i := 0 to e^.tupElems.count - 1 do
        paExpr(PNode(listGet(e^.tupElems, i)), used, written,
               collectUsed, collectWritten);
    nkNamedArg:
      paExpr(e^.naValue, used, written, collectUsed, collectWritten);
    nkWithCopy:
      begin
        paExpr(e^.withBase, used, written, collectUsed, collectWritten);
        for i := 0 to e^.withElems.count - 1 do
          paExpr(PAggElement(listGet(e^.withElems, i))^.value, used, written,
                 collectUsed, collectWritten);
      end;
    nkCaseExpr:
      begin
        paExpr(e^.cxSelector, used, written, collectUsed, collectWritten);
        for i := 0 to caseExprValueCount(e) - 1 do
          paExpr(caseExprValue(e, i), used, written, collectUsed, collectWritten);
      end;
    nkCondExpr:
      begin
        paExpr(e^.ceCond, used, written, collectUsed, collectWritten);
        paExpr(e^.ceThen, used, written, collectUsed, collectWritten);
        paExpr(e^.ceElse, used, written, collectUsed, collectWritten);
      end;
    nkAwait:
      paExpr(e^.awaitOperand, used, written, collectUsed, collectWritten);
    nkPropagate:
      paExpr(e^.propOperand, used, written, collectUsed, collectWritten);
    nkSpawn:
      paExpr(e^.spawnCall, used, written, collectUsed, collectWritten);
    nkSafeNav:
      begin
        paExpr(e^.navBase, used, written, collectUsed, collectWritten);
        paExpr(e^.navAccess, used, written, collectUsed, collectWritten);
      end;
    nkCoalesce:
      begin
        paExpr(e^.coLeft, used, written, collectUsed, collectWritten);
        paExpr(e^.coRight, used, written, collectUsed, collectWritten);
      end;
    nkInherited:
      for i := 0 to e^.inhArgs.count - 1 do
        paExpr(PNode(listGet(e^.inhArgs, i)), used, written,
               collectUsed, collectWritten);
  end;
end;

procedure paStmt(s: PNode; var used, written: TPtrList;
                 collectUsed, collectWritten: boolean);
var
  i, j: longint;
  arm: PCaseArm;
  lbl: PCaseLabel;
  w: PWithContext;
  h: PExceptHandler;
begin
  if s = nil then
    exit;
  case s^.kind of
    nkEmpty, nkGoto:
      ;
    nkCompound:
      paList(s^.stmts, used, written, collectUsed, collectWritten);
    nkProcCall:
      begin
        if collectWritten then
        begin
          paCallWrites(s^.callDecl, s^.args, written);
          if s^.callWith <> nil then
            paAddTarget(s^.callWith^.rec, written);
          paAddTarget(s^.calleeExpr, written);
        end;
        if s^.callWith <> nil then
          paExpr(s^.callWith^.rec, used, written, collectUsed, collectWritten);
        paExpr(s^.calleeExpr, used, written, collectUsed, collectWritten);
        for i := 0 to s^.args.count - 1 do
          paExpr(PNode(listGet(s^.args, i)), used, written,
                 collectUsed, collectWritten);
      end;
    nkIndirectCallStmt:
      paExpr(s^.calleeExpr, used, written, collectUsed, collectWritten);
    nkAssign:
      begin
        if collectWritten and
           not (paSkipPlain and (plainAssignTarget(s^.target) <> nil)) then
          paAddTarget(s^.target, written);
        if collectUsed then
        begin
          if s^.assignCompound then
            paExpr(s^.target, used, written, collectUsed, collectWritten)
          else
            paAddTargetReads(s^.target, used);
        end;
        paExpr(s^.value, used, written, collectUsed, collectWritten);
      end;
    nkIf:
      begin
        paExpr(s^.cond, used, written, collectUsed, collectWritten);
        paStmt(s^.thenStmt, used, written, collectUsed, collectWritten);
        paStmt(s^.elseStmt, used, written, collectUsed, collectWritten);
      end;
    nkWhile:
      begin
        paExpr(s^.cond, used, written, collectUsed, collectWritten);
        paStmt(s^.thenStmt, used, written, collectUsed, collectWritten);
      end;
    nkRepeat:
      begin
        paList(s^.stmts, used, written, collectUsed, collectWritten);
        paExpr(s^.untilCond, used, written, collectUsed, collectWritten);
      end;
    nkFor:
      begin
        if collectWritten then
        begin
          paAddTarget(s^.forVar, written);
          if s^.forInline <> nil then
            listAddUnique(written, s^.forInline);
        end;
        paExpr(s^.forVar, used, written, collectUsed, collectWritten);
        paExpr(s^.forInit, used, written, collectUsed, collectWritten);
        paExpr(s^.forFinal, used, written, collectUsed, collectWritten);
        paStmt(s^.forBody, used, written, collectUsed, collectWritten);
      end;
    nkForIn:
      begin
        if collectWritten then
        begin
          paAddTarget(s^.inVar, written);
          if s^.inInline <> nil then
            listAddUnique(written, s^.inInline);
          if s^.inElemVar <> nil then
            listAddUnique(written, s^.inElemVar);
          if s^.inCollVar <> nil then
            listAddUnique(written, s^.inCollVar);
          if s^.inEnumVar <> nil then
            listAddUnique(written, s^.inEnumVar);
        end;
        paExpr(s^.inVar, used, written, collectUsed, collectWritten);
        paExpr(s^.inColl, used, written, collectUsed, collectWritten);
        paStmt(s^.inStep, used, written, collectUsed, collectWritten);
        paExpr(s^.inGetEnum, used, written, collectUsed, collectWritten);
        paExpr(s^.inMoveNext, used, written, collectUsed, collectWritten);
        paStmt(s^.inBody, used, written, collectUsed, collectWritten);
      end;
    nkCase:
      if s^.caseLowered <> nil then { (a union or string: its guards and names) }
        paStmt(s^.caseLowered, used, written, collectUsed, collectWritten)
      else
      begin
        paExpr(s^.selector, used, written, collectUsed, collectWritten);
        for i := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, i));
          for j := 0 to arm^.labels.count - 1 do
          begin
            lbl := PCaseLabel(listGet(arm^.labels, j));
            paExpr(lbl^.lo, used, written, collectUsed, collectWritten);
            paExpr(lbl^.hi, used, written, collectUsed, collectWritten);
          end;
          paStmt(arm^.body, used, written, collectUsed, collectWritten);
        end;
        paList(s^.elseBody, used, written, collectUsed, collectWritten);
      end;
    nkWith:
      begin
        for i := 0 to s^.withRecords.count - 1 do
        begin
          w := PWithContext(listGet(s^.withRecords, i));
          paExpr(w^.rec, used, written, collectUsed, collectWritten);
        end;
        paStmt(s^.withBody, used, written, collectUsed, collectWritten);
      end;
    nkLabeled:
      paStmt(s^.lblBody, used, written, collectUsed, collectWritten);
    nkTry:
      begin
        paList(s^.tryBody, used, written, collectUsed, collectWritten);
        for i := 0 to s^.handlers.count - 1 do
        begin
          h := PExceptHandler(listGet(s^.handlers, i));
          paStmt(h^.hBody, used, written, collectUsed, collectWritten);
        end;
        paList(s^.partBody, used, written, collectUsed, collectWritten);
      end;
    nkRaise:
      begin
        paExpr(s^.raiseObj, used, written, collectUsed, collectWritten);
        paExpr(s^.raiseAddr, used, written, collectUsed, collectWritten);
        paExpr(s^.raiseFrame, used, written, collectUsed, collectWritten);
      end;
    nkVarDecl:
      begin
        if collectWritten then
          for i := 0 to s^.vdVars.count - 1 do
            listAddUnique(written, PDecl(listGet(s^.vdVars, i)));
        paExpr(s^.vdInit, used, written, collectUsed, collectWritten);
      end;
    nkDestructure:
      begin
        if collectWritten then
        begin
          for i := 0 to s^.dsVars.count - 1 do
            listAddUnique(written, PDecl(listGet(s^.dsVars, i)));
          for i := 0 to s^.dsTargets.count - 1 do
            paAddTarget(PNode(listGet(s^.dsTargets, i)), written);
        end;
        paExpr(s^.dsValue, used, written, collectUsed, collectWritten);
      end;
    nkExprStmt:
      paExpr(s^.exprStmtExpr, used, written, collectUsed, collectWritten);
    nkScope:
      begin
        paExpr(s^.scopeToken, used, written, collectUsed, collectWritten);
        paList(s^.scopeBody, used, written, collectUsed, collectWritten);
      end;
    nkDetached:
      begin
        paExpr(s^.detHandler, used, written, collectUsed, collectWritten);
        paExpr(s^.detCall, used, written, collectUsed, collectWritten);
      end;
    nkYield:
      paExpr(s^.yieldValue, used, written, collectUsed, collectWritten);
  end;
end;

{ --- Ranges of local variables (optimization3 item 4) ------------------ }

{ The variable of a plain x := e: a bare variable name, not reached
  through with and not an absolute overlay. }
function plainAssignTarget(e: PNode): PDecl;
var
  d: PDecl;
begin
  plainAssignTarget := nil;
  if (e = nil) or (e^.kind <> nkNameRef) or (e^.refWith <> nil) then
    exit;
  d := e^.refDecl;
  if (d <> nil) and (d^.kind = dkVar) and (d^.absRoot = nil) then
    plainAssignTarget := d;
end;

{ Sets (or, not known, forgets) the range of a variable of rangeLocals.
  Inside a loop that bounds it, a forgotten range is that bound. }
procedure setVarRange(v: PDecl; known: boolean; lo, hi: int64);
begin
  invalidateRangeLocalLength(v);
  if v^.cgLoopKnown then
  begin
    if not known then
    begin
      known := true;
      lo := v^.cgLoopLo;
      hi := v^.cgLoopHi;
    end
    else
    begin
      if v^.cgLoopLo > lo then lo := v^.cgLoopLo;
      if v^.cgLoopHi < hi then hi := v^.cgLoopHi;
      if lo > hi then
      begin
        lo := v^.cgLoopLo;
        hi := v^.cgLoopHi;
      end;
    end;
  end;
  v^.cgRangeKnown := known;
  if known then
  begin
    v^.cgRangeLo := lo;
    v^.cgRangeHi := hi;
  end;
end;

{ The variables of rangeLocals that s may write. }
procedure rangeLocalsWrittenBy(s: PNode; var outl: TPtrList);
var
  used, all: TPtrList;
  i: longint;
  v: PDecl;
begin
  listInit(used);
  listInit(all);
  paStmt(s, used, all, false, true);
  listInit(outl);
  for i := 0 to all.count - 1 do
  begin
    v := PDecl(listGet(all, i));
    if v^.cgRangeLocal then
      listAdd(outl, v);
  end;
  listFree(used);
  listFree(all);
end;

procedure forgetRanges(const l: TPtrList);
var
  i: longint;
begin
  for i := 0 to l.count - 1 do
    setVarRange(PDecl(listGet(l, i)), false, 0, 0);
end;

procedure setRealFloatBound(v: PDecl; nonNeg, nonZero: boolean; minPos: double);
begin
  v^.cgFpNonNeg := nonNeg;
  v^.cgFpNonZero := nonZero;
  v^.cgFpMinPos := minPos;
end;

procedure realLocalsWrittenBy(s: PNode; var outl: TPtrList);
var
  used, all: TPtrList;
  i: longint;
  v: PDecl;
begin
  listInit(used);
  listInit(all);
  paStmt(s, used, all, false, true);
  listInit(outl);
  for i := 0 to all.count - 1 do
  begin
    v := PDecl(listGet(all, i));
    if v^.cgFpLocal then
      listAdd(outl, v);
  end;
  listFree(used);
  listFree(all);
end;

procedure forgetRealBounds(const l: TPtrList);
var
  i: longint;
begin
  for i := 0 to l.count - 1 do
    setRealFloatBound(PDecl(listGet(l, i)), false, false, 0.0);
end;

{ An integer constant written as a literal, a named constant or one of
  those negated: its value. }
function constIntOf(e: PNode; var value: int64): boolean;
var
  x: int64;
  d: PDecl;
begin
  constIntOf := false;
  if e = nil then
    exit;
  case e^.kind of
    nkParen:
      constIntOf := constIntOf(e^.inner, value);
    nkIntegerLit:
      { (as an unsigned 64-bit value: above high(int64), none) }
      if e^.intValue >= 0 then
      begin
        value := e^.intValue;
        constIntOf := true;
      end;
    nkUnary:
      if (e^.uop <> uoNot) and constIntOf(e^.operand, x) and
         (x <> low(int64)) then
      begin
        if e^.uop = uoMinus then
          value := -x
        else
          value := x;
        constIntOf := true;
      end;
    nkNameRef:
      begin
        d := e^.refDecl;
        if (d <> nil) and (d^.kind = dkConst) and
           (d^.constValue.kind = ckOrdinal) and (d^.constType <> nil) and
           isIntegerLike(d^.constType) then
        begin
          value := d^.constValue.intVal;
          constIntOf := true;
        end;
      end;
  end;
end;

{ v := v + c, v := c + v or v := v - c, for a constant c: its step. }
function accumulatorStep(s: PNode; v: PDecl; var step: int64): boolean;
var
  e: PNode;
begin
  accumulatorStep := false;
  e := s^.value;
  if (e = nil) or (e^.kind <> nkBinary) then
    exit;
  if e^.bop = boAdd then
  begin
    if (plainAssignTarget(e^.lhs) = v) and constIntOf(e^.rhs, step) then
      exit(true);
    accumulatorStep := (plainAssignTarget(e^.rhs) = v) and constIntOf(e^.lhs, step);
  end
  else if (e^.bop = boSub) and (plainAssignTarget(e^.lhs) = v) and
          constIntOf(e^.rhs, step) and (step <> low(int64)) then
  begin
    step := -step;
    accumulatorStep := true;
  end;
end;

function evalExprRange(e: PNode; v: PDecl; vrLo, vrHi: int64;
                       const written: TPtrList;
                       var outLo, outHi: int64): boolean; forward;

{ The values the step e of an accumulator can have in any iteration of a loop
  that writes the variables written: those evalExprRange finds, or what a
  register of e's type can hold whatever the program did. }
function stepRange(e: PNode; const written: TPtrList;
                   var outLo, outHi: int64): boolean;
var
  sb: TOrdinalBounds;
begin
  if evalExprRange(e, nil, 0, 0, written, outLo, outHi) then
    exit(true);
  stepRange := false;
  if (e^.typ = nil) or not isOrdinal(e^.typ) or isQWord(getBase(e^.typ)) then
    exit;
  sb := storageBounds(e^.typ);
  if sb.lo > sb.hi then
    exit;
  outLo := sb.lo;
  outHi := sb.hi;
  stepRange := true;
end;

{ Is e v plus or minus any number of steps (v, v + e, e + v, v - e,
  v + e - f)? Then outLo..outHi is the range of their sum. }
function accumulatorChange(e: PNode; v: PDecl; const written: TPtrList;
                           var outLo, outHi: int64): boolean;
var
  rLo, rHi, sLo, sHi: int64;
begin
  accumulatorChange := false;
  while (e <> nil) and (e^.kind = nkParen) do
    e := e^.inner;
  if e = nil then
    exit;
  if plainAssignTarget(e) = v then
  begin
    outLo := 0;
    outHi := 0;
    exit(true);
  end;
  if (e^.kind <> nkBinary) or (e^.opDecl <> nil) or (e^.typ = nil) or
     not isIntegerLike(e^.typ) or not isSignedOrdinal(e^.typ) or
     (e^.operandType = nil) or not isSignedOrdinal(e^.operandType) or
     not (e^.bop in [boAdd, boSub]) then
    exit;
  if accumulatorChange(e^.lhs, v, written, rLo, rHi) then
  begin
    if not stepRange(e^.rhs, written, sLo, sHi) then
      exit;
    if e^.bop = boAdd then
      accumulatorChange := combineRange('add', true, rLo, rHi, true, sLo, sHi, outLo, outHi)
    else
      accumulatorChange := combineRange('sub', true, rLo, rHi, true, sLo, sHi, outLo, outHi);
    exit;
  end;
  if (e^.bop <> boAdd) or not accumulatorChange(e^.rhs, v, written, rLo, rHi) or
     not stepRange(e^.lhs, written, sLo, sHi) then
    exit;
  accumulatorChange := combineRange('add', true, rLo, rHi, true, sLo, sHi, outLo, outHi);
end;

{ The values the bound e of a for loop, converted to the variable's type
  varTy (a signed one) as val, can have: val's range if known, or else what
  both types can hold. False if the conversion may have wrapped. }
function forBoundRange(const val: TV; e: PNode; varTy: PType;
                       var lo, hi: int64): boolean;
var
  sb: TOrdinalBounds;
  q: boolean;
begin
  forBoundRange := false;
  if irNoCheckElision then
    exit;
  if val.rKnown then
  begin
    lo := val.rLo;
    hi := val.rHi;
    exit(true);
  end;
  if not signedTypeRange(intBits(varTy), lo, hi) then
    exit;
  q := isQWord(getBase(e^.typ));
  sb := storageBounds(e^.typ);
  { (checked: the bound was in the variable's type before the conversion) }
  if not rangeChecks(e^.b) and (q or (sb.lo < lo) or (sb.hi > hi)) then
    exit;
  if not q then
  begin
    if sb.lo > lo then
      lo := sb.lo;
    if sb.hi < hi then
      hi := sb.hi;
  end;
  forBoundRange := true;
end;

{ Does every write of v in s (a for loop's body) add something of known range
  to it, each at most once per iteration (not inside an inner loop)? Adds the
  possible change per iteration to dLo..dHi; false if that overflows int64.
  written: what the loop writes. }
function accumulatorSteps(s: PNode; v: PDecl; const written: TPtrList;
                          var dLo, dHi: int64): boolean;
var
  i: longint;
  cLo, cHi, r: int64;
  arm: PCaseArm;
  used, w: TPtrList;
begin
  accumulatorSteps := true;
  if s = nil then
    exit;
  case s^.kind of
    nkCompound:
      begin
        for i := 0 to s^.stmts.count - 1 do
          if not accumulatorSteps(PNode(listGet(s^.stmts, i)), v, written, dLo, dHi) then
            exit(false);
      end;
    nkAssign:
      begin
        if plainAssignTarget(s^.target) <> v then
          exit; { (v is only written by assignments to it) }
        { Steps that may go either way count for both ends. }
        if not accumulatorChange(s^.value, v, written, cLo, cHi) then
          exit(false);
        if cLo < 0 then
        begin
          if addOverflows(dLo, cLo, r) then
            exit(false);
          dLo := r;
        end;
        if cHi > 0 then
        begin
          if addOverflows(dHi, cHi, r) then
            exit(false);
          dHi := r;
        end;
      end;
    nkIf:
      accumulatorSteps := accumulatorSteps(s^.thenStmt, v, written, dLo, dHi) and
                          accumulatorSteps(s^.elseStmt, v, written, dLo, dHi);
    nkCase:
      begin
        for i := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, i));
          if not accumulatorSteps(arm^.body, v, written, dLo, dHi) then
            exit(false);
        end;
        for i := 0 to s^.elseBody.count - 1 do
          if not accumulatorSteps(PNode(listGet(s^.elseBody, i)), v, written, dLo, dHi) then
            exit(false);
      end;
  else
    begin
      { anything else (an inner loop, a try statement...): v not written }
      listInit(used);
      listInit(w);
      paStmt(s, used, w, false, true);
      accumulatorSteps := not listHasPtr(w, v);
      listFree(used);
      listFree(w);
    end;
  end;
end;

function aliasWriteUnsafeBuiltin(bk: TBuiltinKind): boolean;
begin
  aliasWriteUnsafeBuiltin := not (bk in [bkLength, bkCopy, bkPos, bkConcat,
    bkOrd, bkChr, bkHigh, bkLow, bkSizeOf, bkOffsetOf, bkEmbed, bkAssigned, bkSucc, bkPred, bkAbs,
    bkSqr, bkOdd, bkUpCase, bkInc, bkDec, bkSetLength, bkWrite, bkWriteln,
    bkBreak, bkContinue, bkExit, bkHalt,
    bkDoubleToBits, bkBitsToDouble, bkPointerAddress, bkSpanToString]);
end;

function hasExternalAliasWritesExpr(e: PNode; var ansiWritten, dynAlias: TPtrList): boolean; forward;
function hasExternalAliasWritesStmt(s: PNode; var ansiWritten, dynAlias: TPtrList): boolean; forward;

function hasExternalAliasWritesTarget(e: PNode; var ansiWritten, dynAlias: TPtrList;
                                      isAddr: boolean): boolean;
begin
  while (e <> nil) and (e^.kind = nkParen) do
    e := e^.inner;
  if e = nil then
    exit(false);
  if e^.kind = nkNameRef then
  begin
    if (e^.refWith = nil) and (e^.refDecl <> nil) and
       (e^.refDecl^.kind = dkVar) then
    begin
      listAddUnique(ansiWritten, e^.refDecl);
      if isAddr then
        listAddUnique(dynAlias, e^.refDecl);
    end;
    exit(false);
  end;
  if e^.kind in [nkDeref, nkSafeNav] then
    exit(true);
  if e^.kind = nkIndex then
    exit(hasExternalAliasWritesTarget(e^.base, ansiWritten, dynAlias, isAddr) or
         hasExternalAliasWritesExpr(e^.index, ansiWritten, dynAlias));
  if e^.kind = nkField then
    exit(hasExternalAliasWritesTarget(e^.base, ansiWritten, dynAlias, isAddr));
  hasExternalAliasWritesTarget := hasExternalAliasWritesExpr(e, ansiWritten, dynAlias);
end;

function hasExternalAliasWritesExpr(e: PNode; var ansiWritten, dynAlias: TPtrList): boolean;
var
  k: longint;
  el: PSetElement;
  d, pm: PDecl;
  arg: PNode;
begin
  if e = nil then
    exit(false);
  case e^.kind of
    nkParen:
      hasExternalAliasWritesExpr := hasExternalAliasWritesExpr(e^.inner, ansiWritten, dynAlias);
    nkUnary:
      hasExternalAliasWritesExpr := (e^.uopDecl <> nil) or
                                    hasExternalAliasWritesExpr(e^.operand, ansiWritten, dynAlias);
    nkBinary:
      hasExternalAliasWritesExpr := (e^.opDecl <> nil) or
                                    hasExternalAliasWritesExpr(e^.lhs, ansiWritten, dynAlias) or
                                    hasExternalAliasWritesExpr(e^.rhs, ansiWritten, dynAlias);
    nkIndex:
      hasExternalAliasWritesExpr := (e^.idxProp <> nil) or
                                    hasExternalAliasWritesExpr(e^.base, ansiWritten, dynAlias) or
                                    hasExternalAliasWritesExpr(e^.index, ansiWritten, dynAlias);
    nkField:
      hasExternalAliasWritesExpr :=
        ((e^.constRef = nil) and
         ((e^.fieldDecl = nil) or (e^.fieldDecl^.kind <> dkField))) or
        hasExternalAliasWritesExpr(e^.base, ansiWritten, dynAlias);
    nkCaseExpr:
      begin
        hasExternalAliasWritesExpr :=
          hasExternalAliasWritesExpr(e^.cxSelector, ansiWritten, dynAlias);
        for k := 0 to caseExprValueCount(e) - 1 do
          if hasExternalAliasWritesExpr(caseExprValue(e, k), ansiWritten, dynAlias) then
            hasExternalAliasWritesExpr := true;
      end;
    nkCondExpr:
      hasExternalAliasWritesExpr := hasExternalAliasWritesExpr(e^.ceCond, ansiWritten, dynAlias) or
                                    hasExternalAliasWritesExpr(e^.ceThen, ansiWritten, dynAlias) or
                                    hasExternalAliasWritesExpr(e^.ceElse, ansiWritten, dynAlias);
    nkSetCtor:
      begin
        for k := 0 to e^.setElems.count - 1 do
        begin
          el := PSetElement(listGet(e^.setElems, k));
          if hasExternalAliasWritesExpr(el^.lo, ansiWritten, dynAlias) or
             hasExternalAliasWritesExpr(el^.hi, ansiWritten, dynAlias) then
            exit(true);
        end;
        hasExternalAliasWritesExpr := false;
      end;
    nkAddrOf:
      begin
        hasExternalAliasWritesTarget(e^.inner, ansiWritten, dynAlias, true);
        hasExternalAliasWritesExpr := false;
      end;
    nkIndirectCall, nkInherited, nkSpawn, nkAwait, nkMove,
    nkSafeNav, nkCoalesce, nkPropagate:
      hasExternalAliasWritesExpr := true;
    nkWithCopy:
      begin
        if hasExternalAliasWritesExpr(e^.withBase, ansiWritten, dynAlias) then
          exit(true);
        for k := 0 to e^.withElems.count - 1 do
          if hasExternalAliasWritesExpr(PAggElement(listGet(e^.withElems, k))^.value,
                                        ansiWritten, dynAlias) then
            exit(true);
        hasExternalAliasWritesExpr := false;
      end;
    nkCall:
      begin
        if (e^.methodCast <> 0) or (e^.callValue <> nil) or
           (e^.callWith <> nil) or (e^.calleeExpr <> nil) then
          exit(true);
        for k := 0 to e^.args.count - 1 do
          if hasExternalAliasWritesExpr(PNode(listGet(e^.args, k)), ansiWritten, dynAlias) then
            exit(true);
        if e^.isVarCast then
          exit(false);
        d := e^.callDecl;
        if (d <> nil) and (d^.kind = dkBuiltin) then
        begin
          if (d^.builtin in [bkSetLength, bkInc, bkDec]) and (e^.args.count > 0) then
            hasExternalAliasWritesTarget(PNode(listGet(e^.args, 0)), ansiWritten, dynAlias, false);
          exit(aliasWriteUnsafeBuiltin(d^.builtin));
        end;
        if (d <> nil) and (d^.kind = dkRoutine) then
        begin
          for k := 0 to e^.args.count - 1 do
            if k < d^.params.count then
            begin
              pm := PDecl(listGet(d^.params, k));
              if (pm^.varKind = vkVarParam) or pm^.isOut then
              begin
                arg := PNode(listGet(e^.args, k));
                hasExternalAliasWritesTarget(arg, ansiWritten, dynAlias, false);
              end;
            end;
          exit(not routineWritesOnlyLocals(d));
        end;
        hasExternalAliasWritesExpr := true;
      end;
  else
    hasExternalAliasWritesExpr := false;
  end;
end;

function hasExternalAliasWritesStmt(s: PNode; var ansiWritten, dynAlias: TPtrList): boolean;
var
  k: longint;
  arm: PCaseArm;
  d, pm: PDecl;
begin
  if s = nil then
    exit(false);
  case s^.kind of
    nkEmpty, nkGoto:
      hasExternalAliasWritesStmt := false;
    nkCompound:
      begin
        for k := 0 to s^.stmts.count - 1 do
          if hasExternalAliasWritesStmt(PNode(listGet(s^.stmts, k)), ansiWritten, dynAlias) then
            exit(true);
        hasExternalAliasWritesStmt := false;
      end;
    nkAssign:
      hasExternalAliasWritesStmt := hasExternalAliasWritesTarget(s^.target, ansiWritten, dynAlias, false) or
                                    hasExternalAliasWritesExpr(s^.value, ansiWritten, dynAlias);
    nkIf:
      hasExternalAliasWritesStmt := hasExternalAliasWritesExpr(s^.cond, ansiWritten, dynAlias) or
                                    hasExternalAliasWritesStmt(s^.thenStmt, ansiWritten, dynAlias) or
                                    hasExternalAliasWritesStmt(s^.elseStmt, ansiWritten, dynAlias);
    nkWhile:
      hasExternalAliasWritesStmt := hasExternalAliasWritesExpr(s^.cond, ansiWritten, dynAlias) or
                                    hasExternalAliasWritesStmt(s^.thenStmt, ansiWritten, dynAlias);
    nkRepeat:
      begin
        for k := 0 to s^.stmts.count - 1 do
          if hasExternalAliasWritesStmt(PNode(listGet(s^.stmts, k)), ansiWritten, dynAlias) then
            exit(true);
        hasExternalAliasWritesStmt := hasExternalAliasWritesExpr(s^.untilCond, ansiWritten, dynAlias);
      end;
    nkFor:
      begin
        hasExternalAliasWritesTarget(s^.forVar, ansiWritten, dynAlias, false);
        hasExternalAliasWritesStmt := hasExternalAliasWritesExpr(s^.forInit, ansiWritten, dynAlias) or
                                      hasExternalAliasWritesExpr(s^.forFinal, ansiWritten, dynAlias) or
                                      hasExternalAliasWritesStmt(s^.forBody, ansiWritten, dynAlias);
      end;
    nkCase:
      begin
        if s^.caseLowered <> nil then
          exit(hasExternalAliasWritesStmt(s^.caseLowered, ansiWritten, dynAlias));
        if hasExternalAliasWritesExpr(s^.selector, ansiWritten, dynAlias) then
          exit(true);
        for k := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, k));
          if hasExternalAliasWritesStmt(arm^.body, ansiWritten, dynAlias) then
            exit(true);
        end;
        for k := 0 to s^.elseBody.count - 1 do
          if hasExternalAliasWritesStmt(PNode(listGet(s^.elseBody, k)), ansiWritten, dynAlias) then
            exit(true);
        hasExternalAliasWritesStmt := false;
      end;
    nkProcCall:
      begin
        if (s^.callValue <> nil) or (s^.callWith <> nil) or
           (s^.calleeExpr <> nil) then
          exit(true);
        for k := 0 to s^.args.count - 1 do
          if hasExternalAliasWritesExpr(PNode(listGet(s^.args, k)), ansiWritten, dynAlias) then
            exit(true);
        d := s^.callDecl;
        if (d <> nil) and (d^.kind = dkBuiltin) then
        begin
          if (d^.builtin in [bkSetLength, bkInc, bkDec]) and (s^.args.count > 0) then
            hasExternalAliasWritesTarget(PNode(listGet(s^.args, 0)), ansiWritten, dynAlias, false);
          exit(aliasWriteUnsafeBuiltin(d^.builtin));
        end;
        if (d <> nil) and (d^.kind = dkRoutine) then
        begin
          for k := 0 to s^.args.count - 1 do
            if k < d^.params.count then
            begin
              pm := PDecl(listGet(d^.params, k));
              if (pm^.varKind = vkVarParam) or pm^.isOut then
                hasExternalAliasWritesTarget(PNode(listGet(s^.args, k)), ansiWritten, dynAlias, false);
            end;
          exit(not routineWritesOnlyLocals(d));
        end;
        hasExternalAliasWritesStmt := true;
      end;
    nkVarDecl:
      hasExternalAliasWritesStmt := hasExternalAliasWritesStmt(s^.vdAssign, ansiWritten, dynAlias) or
                                    hasExternalAliasWritesExpr(s^.vdInit, ansiWritten, dynAlias);
    nkExprStmt:
      hasExternalAliasWritesStmt := hasExternalAliasWritesExpr(s^.exprStmtExpr, ansiWritten, dynAlias);
  else
    hasExternalAliasWritesStmt := true;
  end;
end;

function hasExternalAliasWrites(r: PDecl; var ansiWritten, dynAlias: TPtrList): boolean;
var
  k: longint;
  p: PDecl;
begin
  if (r = nil) or (r^.body = nil) or (r^.body^.body = nil) then
    exit(true);
  for k := 0 to r^.params.count - 1 do
  begin
    p := PDecl(listGet(r^.params, k));
    if (p^.varKind = vkVarParam) or p^.isOut then
      exit(true);
  end;
  hasExternalAliasWrites := hasExternalAliasWritesStmt(r^.body^.body, ansiWritten, dynAlias);
end;

{ Chooses rangeLocals for r, each starting at 0 (the value every scalar
  local starts with, see emitZeroInit). None in a routine with a label (a
  goto may arrive with any value). }
procedure initRangeLocals(r: PDecl);
var
  i: longint;
  v, p: PDecl;
  used, other, ansiWritten, dynAlias: TPtrList;
  aliasWrites: boolean;
begin
  listClear(rangeLocals);
  listClear(realRangeLocals);
  listClear(immAnsiVars);
  listClear(dynTrackVars);
  listClear(dynGrows);
  activeBoundCount := 0;
  for i := 0 to r^.body^.decls.count - 1 do
    if PDecl(listGet(r^.body^.decls, i))^.kind = dkLabel then
      exit;
  listInit(used);
  listInit(other);
  paSkipPlain := true;
  paStmt(r^.body^.body, used, other, false, true);
  paSkipPlain := false;
  paSkipIndex := false;
  listInit(ansiWritten);
  listInit(dynAlias);
  aliasWrites := hasExternalAliasWrites(r, ansiWritten, dynAlias);
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    v := PDecl(listGet(r^.body^.decls, i));
    if (v^.kind <> dkVar) or not (v^.varKind in [vkVariable, vkResult]) or
       ((v^.init <> nil) and not v^.isInitVar) or v^.isInitVar or
       v^.isInlineVar or (v^.absTarget <> nil) or (v^.absRoot <> nil) or
       v^.captured or v^.isOwned or (v^.varType = nil) then
      continue;
    if not listHasPtr(ansiWritten, v) and not listHasPtr(other, v) and
       (v^.varKind = vkVariable) and (v^.varType^.kind = tyAnsiString) then
    begin
      v^.cgImmAnsi := true;
      listAdd(immAnsiVars, v);
    end;
    if not aliasWrites and not listHasPtr(dynAlias, v) and
       (v^.varType^.kind = tyDynArray) then
    begin
      v^.cgDynTrack := true;
      v^.cgDynLenKnown := true;
      v^.cgDynLen := 0;
      listAdd(dynTrackVars, v);
    end;
    if (v^.varKind <> vkVariable) or listHasPtr(other, v) then
      continue;
    if v^.varType^.kind = tyReal then
    begin
      v^.cgFpLocal := true;
      v^.cgFpNonNeg := true;
      v^.cgFpNonZero := false;
      v^.cgFpMinPos := 0.0;
      listAdd(realRangeLocals, v);
      continue;
    end;
    if not isOrdinal(v^.varType) or not isSignedOrdinal(v^.varType) then
      continue;
    v^.cgRangeLocal := true;
    v^.cgRangeKnown := true;
    v^.cgRangeLo := 0;
    v^.cgRangeHi := 0;
    v^.cgLenVar := nil;
    listAdd(rangeLocals, v);
  end;
  if not aliasWrites then
  begin
    if r^.isFunction and (r^.resultVar <> nil) then
    begin
      v := r^.resultVar;
      if (v^.absTarget = nil) and (v^.absRoot = nil) and not v^.captured and
         not v^.isOwned and not listHasPtr(dynAlias, v) and
         (v^.varType <> nil) and (v^.varType^.kind = tyDynArray) then
      begin
        v^.cgDynTrack := true;
        v^.cgDynLenKnown := true;
        v^.cgDynLen := 0;
        listAdd(dynTrackVars, v);
      end;
    end;
    for i := 0 to r^.params.count - 1 do
    begin
      p := PDecl(listGet(r^.params, i));
      if (p^.varKind = vkVarParam) or p^.isOut or isByRef(p) or
         (p^.absTarget <> nil) or (p^.absRoot <> nil) or p^.captured or
         (p^.varType = nil) then
        continue;
      if not listHasPtr(ansiWritten, p) and (p^.varType^.kind = tyAnsiString) then
      begin
        p^.cgImmAnsi := true;
        listAdd(immAnsiVars, p);
      end;
      if not listHasPtr(dynAlias, p) and (p^.varType^.kind = tyDynArray) then
      begin
        p^.cgDynTrack := true;
        p^.cgDynLenKnown := false;
        listAdd(dynTrackVars, p);
      end;
    end;
  end;
  listFree(dynAlias);
  listFree(ansiWritten);
  listFree(used);
  listFree(other);
end;

{ The variables that s writes other than by `x := e`, `SetLength(x, n)` or
  `Exit(e)`: what may change a dynamic array where its copy is not refreshed
  (see initDynCopies). }
procedure arrayOtherWrites(s: PNode; var other: TPtrList);
var
  used: TPtrList;
begin
  listInit(used);
  paSkipPlain := true;
  paSkipArrays := true;
  paSkipIndex := true; { (`a[i] := e` leaves a's pointer and length alone) }
  paStmt(s, used, other, false, true);
  paSkipIndex := false;
  paSkipArrays := false;
  paSkipPlain := false;
  listFree(used);
end;

{ No variable or parameter of r has a copy (see initDynCopies). }
procedure dropDynCopies(r: PDecl; const locals: TPtrList);
var
  i: longint;
  v: PDecl;
begin
  for i := 0 to locals.count + r^.params.count - 1 do
  begin
    if i < locals.count then
      v := PDecl(listGet(locals, i))
    else
      v := PDecl(listGet(r^.params, i - locals.count));
    v^.cgArrData := nil;
    v^.cgArrLen := nil;
  end;
end;

{ The pointer and the length of a dynamic array of r, each in an alloca of
  its own whose address goes nowhere, so that LLVM keeps them in registers.
  The variable itself must stay in memory (its routine's landing releases it),
  where any call may change it as far as LLVM knows: each a[i] would load both
  again. Chosen are the arrays (locals, the result, value and const
  parameters) that only r's own code changes, in the ways after which
  refreshDynCopy is called. Not in a routine that catches exceptions: what a
  register holds is lost there. A const parameter's array keeps its length: a
  caller whose variable may change during the call holds the array
  (ownerMayMove), and SetLength of a held array makes another. The same for a
  value parameter, which has its own reference or is of a routine that changes
  no array (canBorrowAnsiParams). The parameters' copies are made by the caller
  of this, once they are stored. }
procedure initDynCopies(r: PDecl; const locals: TPtrList);
var
  i: longint;
  v: PDecl;
  other, vars: TPtrList;
  known: boolean;
  data, len: TV;
begin
  dropDynCopies(r, locals);
  if not optOptimize or pinTemps or (r^.asyncType <> nil) or
     (r^.iterType <> nil) then
    exit;
  for i := 0 to locals.count - 1 do
    if PDecl(listGet(locals, i))^.isOwned then
      exit; { (freed in a protected part) }
  known := false;
  listInit(other);
  listInit(vars);
  for i := 0 to locals.count - 1 do
    listAdd(vars, listGet(locals, i));
  for i := 0 to r^.params.count - 1 do
    listAdd(vars, listGet(r^.params, i));
  for i := 0 to vars.count - 1 do
  begin
    v := PDecl(listGet(vars, i));
    if (v^.varType = nil) or (v^.varType^.kind <> tyDynArray) or
       (v^.varKind = vkVarParam) or v^.isInitVar or
       v^.isInlineVar or hasBlockLifetime(v) or (v^.absRoot <> nil) or
       v^.isAliased or v^.captured or isByRef(v) then
      continue;
    if not known then
      arrayOtherWrites(r^.body^.body, other);
    known := true;
    if listHasPtr(other, v) then
      continue;
    data := irAlloca(irPtrT, nm(v^.ident.name) + '.data');
    len := irAlloca(irI64, nm(v^.ident.name) + '.len');
    if v^.varKind in [vkVariable, vkResult] then
    begin
      irStore(irNull, data);
      irStore(i64c(0), len);
    end;
    v^.cgArrData := irBox(data);
    v^.cgArrLen := irBox(len);
  end;
  listFree(vars);
  listFree(other);
end;

{ The variable that e names, if it is a dynamic array with a copy, or nil. }
function dynCopyOf(e: PNode): PDecl;
var
  v: PDecl;
begin
  if e = nil then
    exit(nil);
  v := plainAssignTarget(skipParensNode(e));
  if (v <> nil) and (v^.cgArrData = nil) then
    v := nil;
  dynCopyOf := v;
end;

{ After the routine's body: nothing followed any more. }
procedure endRangeLocals;
var
  i: longint;
  v: PDecl;
begin
  for i := 0 to rangeLocals.count - 1 do
  begin
    v := PDecl(listGet(rangeLocals, i));
    v^.cgRangeLocal := false;
    v^.cgRangeKnown := false;
    v^.cgLoopKnown := false;
    v^.cgLenVar := nil;
  end;
  for i := 0 to realRangeLocals.count - 1 do
  begin
    v := PDecl(listGet(realRangeLocals, i));
    v^.cgFpLocal := false;
    v^.cgFpNonNeg := false;
    v^.cgFpNonZero := false;
    v^.cgFpMinPos := 0.0;
  end;
  for i := 0 to immAnsiVars.count - 1 do
    PDecl(listGet(immAnsiVars, i))^.cgImmAnsi := false;
  for i := 0 to dynTrackVars.count - 1 do
  begin
    v := PDecl(listGet(dynTrackVars, i));
    v^.cgDynTrack := false;
    v^.cgDynLenKnown := false;
  end;
  listClear(rangeLocals);
  listClear(realRangeLocals);
  listClear(immAnsiVars);
  listClear(dynTrackVars);
  listClear(dynGrows);
  activeBoundCount := 0;
end;

procedure invalidateRangeLocalLength(v: PDecl);
var
  i, w: longint;
begin
  if v = nil then
    exit;
  v^.cgLenVar := nil;
  w := 0;
  for i := 0 to activeBoundCount - 1 do
  begin
    if (activeBounds[i].idx <> v) and (activeBounds[i].baseIdx <> v) then
    begin
      activeBounds[w] := activeBounds[i];
      w := w + 1;
    end;
  end;
  activeBoundCount := w;
end;

procedure invalidateDynBase(base: PDecl);
var
  i, w: longint;
  rv: PDecl;
begin
  if base = nil then
    exit;
  base^.cgDynLenKnown := false;
  w := 0;
  for i := 0 to activeBoundCount - 1 do
  begin
    if (activeBounds[i].base <> base) and (activeBounds[i].baseIdx <> base) then
    begin
      activeBounds[w] := activeBounds[i];
      w := w + 1;
    end;
  end;
  activeBoundCount := w;
  for i := 0 to rangeLocals.count - 1 do
  begin
    rv := PDecl(listGet(rangeLocals, i));
    if rv^.cgLenVar = base then
      rv^.cgLenVar := nil;
  end;
end;

function plainAnsiVar(e: PNode): PDecl;
var
  d: PDecl;
begin
  plainAnsiVar := nil;
  while e <> nil do
  begin
    e := unwrapConst(e);
    if (e <> nil) and (e^.kind = nkParen) then
    begin
      e := e^.inner;
      continue;
    end;
    break;
  end;
  if (e = nil) or (e^.kind <> nkNameRef) or (e^.refWith <> nil) then
    exit;
  d := e^.refDecl;
  if (d <> nil) and (d^.kind = dkVar) and (d^.absTarget = nil) and
     (d^.varType <> nil) and (d^.varType^.kind = tyAnsiString) then
    plainAnsiVar := d;
end;

function matchDynKey(e: PNode; var base, baseIdx: PDecl): boolean;
var
  b, x, v: PDecl;
begin
  matchDynKey := false;
  while e <> nil do
  begin
    e := unwrapConst(e);
    if (e <> nil) and (e^.kind = nkParen) then
    begin
      e := e^.inner;
      continue;
    end;
    break;
  end;
  if e = nil then
    exit;
  if (e^.kind = nkNameRef) and (e^.refWith = nil) and (e^.refDecl <> nil) and
     (e^.refDecl^.kind = dkVar) then
  begin
    v := e^.refDecl;
    if (v^.absTarget = nil) and (v^.absRoot = nil) and
       (v^.cgImmAnsi or v^.cgDynTrack) then
    begin
      base := v;
      baseIdx := nil;
      exit(true);
    end;
    exit;
  end;
  if e^.kind = nkIndex then
  begin
    b := plainAssignTarget(e^.base);
    x := plainAssignTarget(e^.index);
    if (b <> nil) and (x <> nil) and b^.cgDynTrack and
       (x^.cgRangeLocal or x^.cgRangeKnown) and
       (b^.varType <> nil) and (b^.varType^.kind = tyDynArray) then
    begin
      base := b;
      baseIdx := x;
      exit(true);
    end;
  end;
end;

function dynKeyMutatedIn(s: PNode; base, baseIdx: PDecl;
                         skipStmt: PNode): boolean;
var
  el: PSetElement;
  arm: PCaseArm;
  d, pm: PDecl;

  function targetMutates(t: PNode): boolean;
  var
    v: PDecl;
  begin
    while (t <> nil) and (t^.kind = nkParen) do
      t := t^.inner;
    if t = nil then
      exit(false);
    v := plainAssignTarget(t);
    if v <> nil then
      exit((v = base) or ((baseIdx <> nil) and (v = baseIdx)));
    if (baseIdx <> nil) and (t^.kind = nkIndex) then
      if plainAssignTarget(t^.base) = base then
        exit(true);
    targetMutates := t^.kind in [nkDeref, nkSafeNav];
  end;

  function exprMutates(e: PNode): boolean;
  var
    i: longint;
  begin
    if e = nil then
      exit(false);
    case e^.kind of
      nkParen: exprMutates := exprMutates(e^.inner);
      nkUnary: exprMutates := (e^.uopDecl <> nil) or exprMutates(e^.operand);
      nkBinary: exprMutates := (e^.opDecl <> nil) or exprMutates(e^.lhs) or exprMutates(e^.rhs);
      nkIndex: exprMutates := (e^.idxProp <> nil) or exprMutates(e^.base) or exprMutates(e^.index);
      nkField: exprMutates := exprMutates(e^.base);
      nkCaseExpr:
        begin
          exprMutates := exprMutates(e^.cxSelector);
          for i := 0 to caseExprValueCount(e) - 1 do
            if exprMutates(caseExprValue(e, i)) then
              exprMutates := true;
        end;
      nkCondExpr: exprMutates := exprMutates(e^.ceCond) or exprMutates(e^.ceThen) or exprMutates(e^.ceElse);
      nkWithCopy:
        begin
          if exprMutates(e^.withBase) then
            exit(true);
          for i := 0 to e^.withElems.count - 1 do
            if exprMutates(PAggElement(listGet(e^.withElems, i))^.value) then
              exit(true);
          exprMutates := false;
        end;
      nkSetCtor:
        begin
          for i := 0 to e^.setElems.count - 1 do
          begin
            el := PSetElement(listGet(e^.setElems, i));
            if exprMutates(el^.lo) or exprMutates(el^.hi) then
              exit(true);
          end;
          exprMutates := false;
        end;
      nkAddrOf: exprMutates := targetMutates(e^.inner);
      nkIndirectCall, nkInherited, nkSpawn, nkAwait, nkMove, nkSafeNav, nkCoalesce,
      nkPropagate:
        exprMutates := true;
      nkCall:
        begin
          if (e^.methodCast <> 0) or (e^.callValue <> nil) or
             (e^.callWith <> nil) or (e^.calleeExpr <> nil) then
            exit(true);
          for i := 0 to e^.args.count - 1 do
            if exprMutates(PNode(listGet(e^.args, i))) then
              exit(true);
          if e^.isVarCast then
            exit(false);
          d := e^.callDecl;
          if (d <> nil) and (d^.kind = dkBuiltin) then
          begin
            if (d^.builtin in [bkSetLength, bkInc, bkDec, bkDelete, bkInsert,
                                bkFillChar, bkNew, bkDispose]) and
               (e^.args.count > 0) and targetMutates(PNode(listGet(e^.args, 0))) then
              exit(true);
            if (d^.builtin = bkMove) and (e^.args.count > 1) and
               targetMutates(PNode(listGet(e^.args, 1))) then
              exit(true);
            exit(aliasWriteUnsafeBuiltin(d^.builtin));
          end;
          if (d <> nil) and (d^.kind = dkRoutine) then
          begin
            for i := 0 to e^.args.count - 1 do
              if i < d^.params.count then
              begin
                pm := PDecl(listGet(d^.params, i));
                if ((pm^.varKind = vkVarParam) or pm^.isOut) and
                   targetMutates(PNode(listGet(e^.args, i))) then
                  exit(true);
              end;
            exit(not routineWritesOnlyLocals(d));
          end;
          exprMutates := true;
        end;
    else
      exprMutates := false;
    end;
  end;

  function stmtMutates(st: PNode): boolean;
  var
    i: longint;
  begin
    if (st = nil) or (st = skipStmt) then
      exit(false);
    case st^.kind of
      nkEmpty, nkGoto: stmtMutates := false;
      nkCompound:
        begin
          for i := 0 to st^.stmts.count - 1 do
            if stmtMutates(PNode(listGet(st^.stmts, i))) then
              exit(true);
          stmtMutates := false;
        end;
      nkAssign: stmtMutates := targetMutates(st^.target) or exprMutates(st^.value);
      nkIf: stmtMutates := exprMutates(st^.cond) or stmtMutates(st^.thenStmt) or stmtMutates(st^.elseStmt);
      nkWhile: stmtMutates := exprMutates(st^.cond) or stmtMutates(st^.thenStmt);
      nkRepeat:
        begin
          for i := 0 to st^.stmts.count - 1 do
            if stmtMutates(PNode(listGet(st^.stmts, i))) then
              exit(true);
          stmtMutates := exprMutates(st^.untilCond);
        end;
      nkFor: stmtMutates := targetMutates(st^.forVar) or exprMutates(st^.forInit) or
                            exprMutates(st^.forFinal) or stmtMutates(st^.forBody);
      nkCase:
        begin
          if st^.caseLowered <> nil then
            exit(stmtMutates(st^.caseLowered));
          if exprMutates(st^.selector) then
            exit(true);
          for i := 0 to st^.arms.count - 1 do
          begin
            arm := PCaseArm(listGet(st^.arms, i));
            if stmtMutates(arm^.body) then
              exit(true);
          end;
          for i := 0 to st^.elseBody.count - 1 do
            if stmtMutates(PNode(listGet(st^.elseBody, i))) then
              exit(true);
          stmtMutates := false;
        end;
      nkProcCall:
        begin
          if (st^.callValue <> nil) or (st^.callWith <> nil) or (st^.calleeExpr <> nil) then
            exit(true);
          for i := 0 to st^.args.count - 1 do
            if exprMutates(PNode(listGet(st^.args, i))) then
              exit(true);
          d := st^.callDecl;
          if (d <> nil) and (d^.kind = dkBuiltin) then
          begin
            if (d^.builtin in [bkSetLength, bkInc, bkDec, bkDelete, bkInsert,
                                bkFillChar, bkNew, bkDispose]) and
               (st^.args.count > 0) and targetMutates(PNode(listGet(st^.args, 0))) then
              exit(true);
            if (d^.builtin = bkMove) and (st^.args.count > 1) and
               targetMutates(PNode(listGet(st^.args, 1))) then
              exit(true);
            exit(aliasWriteUnsafeBuiltin(d^.builtin));
          end;
          if (d <> nil) and (d^.kind = dkRoutine) then
          begin
            for i := 0 to st^.args.count - 1 do
              if i < d^.params.count then
              begin
                pm := PDecl(listGet(d^.params, i));
                if ((pm^.varKind = vkVarParam) or pm^.isOut) and
                   targetMutates(PNode(listGet(st^.args, i))) then
                  exit(true);
              end;
            exit(not routineWritesOnlyLocals(d));
          end;
          stmtMutates := true;
        end;
      nkVarDecl: stmtMutates := stmtMutates(st^.vdAssign) or exprMutates(st^.vdInit);
      nkExprStmt: stmtMutates := exprMutates(st^.exprStmtExpr);
    else
      stmtMutates := true;
    end;
  end;
begin
  if (s = nil) or (base = nil) then
    exit(false);
  if base^.cgImmAnsi and (baseIdx = nil) then
    exit(false);
  dynKeyMutatedIn := stmtMutates(s);
end;

function matchHighOrLenExpr(e: PNode; var base, baseIdx: PDecl;
                            var extraSlack: int64): boolean;
var
  v, bd: PDecl;
  c, subSlack: int64;
  arg: PNode;
begin
  matchHighOrLenExpr := false;
  while (e <> nil) and (e^.kind = nkParen) do
    e := e^.inner;
  if e = nil then
    exit;
  v := plainAssignTarget(e);
  if v <> nil then
  begin
    if (v^.cgLenVar <> nil) and (v^.cgLenVar^.cgImmAnsi or v^.cgLenVar^.cgDynTrack) then
    begin
      base := v^.cgLenVar;
      baseIdx := nil;
      extraSlack := 0;
      exit(true);
    end;
    exit;
  end;
  if (e^.kind = nkBinary) and (e^.bop = boSub) and (e^.opDecl = nil) then
  begin
    if constIntOf(e^.rhs, c) and (c >= 0) and
       matchHighOrLenExpr(e^.lhs, base, baseIdx, subSlack) and
       not addOverflows(subSlack, c, extraSlack) then
      exit(true);
    exit;
  end;
  if (e^.kind <> nkCall) or e^.isVarCast or (e^.methodCast <> 0) or
     (e^.calleeExpr <> nil) or (e^.callValue <> nil) or
     (e^.callWith <> nil) or (e^.args.count <> 1) then
    exit;
  bd := e^.callDecl;
  if (bd = nil) or (bd^.kind <> dkBuiltin) then
    exit;
  arg := PNode(listGet(e^.args, 0));
  if bd^.builtin = bkLength then
  begin
    if matchDynKey(arg, base, baseIdx) then
    begin
      extraSlack := 0;
      exit(true);
    end;
    exit;
  end;
  if bd^.builtin = bkHigh then
  begin
    if (arg^.typ <> nil) and (arg^.typ^.kind in [tyDynArray, tyAnsiString, tySpan]) and
       matchDynKey(arg, base, baseIdx) then
    begin
      extraSlack := 1;
      exit(true);
    end;
  end;
end;

function matchLengthExpr(e: PNode): PDecl;
var
  base, baseIdx: PDecl;
  extra: int64;
begin
  matchLengthExpr := nil;
  if matchHighOrLenExpr(e, base, baseIdx, extra) and (baseIdx = nil) and
     (extra = 0) and base^.cgImmAnsi then
    matchLengthExpr := base;
end;

function matchVarPlusConst(e: PNode; var v: PDecl; var off: int64): boolean;
var
  pv, lv, rv: PDecl;
  c: int64;
begin
  matchVarPlusConst := false;
  while (e <> nil) and (e^.kind = nkParen) do
    e := e^.inner;
  if e = nil then
    exit;
  pv := plainAssignTarget(e);
  if pv <> nil then
  begin
    if not pv^.cgRangeLocal and not pv^.cgRangeKnown then
      exit;
    v := pv;
    off := 0;
    exit(true);
  end;
  if (e^.kind <> nkBinary) or (e^.opDecl <> nil) or (e^.typ = nil) or
     not isIntegerLike(e^.typ) or not isSignedOrdinal(e^.typ) or
     (e^.operandType = nil) or not isSignedOrdinal(e^.operandType) then
    exit;
  c := 0;
  if e^.bop = boAdd then
  begin
    lv := plainAssignTarget(e^.lhs);
    if (lv <> nil) and (lv^.cgRangeLocal or lv^.cgRangeKnown) and
       constIntOf(e^.rhs, c) then
    begin
      v := lv;
      off := c;
      exit(true);
    end;
    rv := plainAssignTarget(e^.rhs);
    if (rv <> nil) and (rv^.cgRangeLocal or rv^.cgRangeKnown) and
       constIntOf(e^.lhs, c) then
    begin
      v := rv;
      off := c;
      exit(true);
    end;
  end
  else if e^.bop = boSub then
  begin
    lv := plainAssignTarget(e^.lhs);
    if (lv <> nil) and (lv^.cgRangeLocal or lv^.cgRangeKnown) and
       constIntOf(e^.rhs, c) and (c <> low(int64)) then
    begin
      v := lv;
      off := -c;
      exit(true);
    end;
  end;
end;

procedure collectLengthBounds(e: PNode; var outB: TBoundArray;
                              var count: longint);
var
  x, lenE: PNode;
  strict: boolean;
  idx, base, baseIdx: PDecl;
  slack, extraSlack: int64;
  i: longint;
begin
  while (e <> nil) and (e^.kind = nkParen) do
    e := e^.inner;
  if (e = nil) or (e^.kind <> nkBinary) then
    exit;
  if (e^.bop = boAnd) and (e^.opDecl = nil) then
  begin
    collectLengthBounds(e^.lhs, outB, count);
    collectLengthBounds(e^.rhs, outB, count);
    exit;
  end;
  if (e^.opDecl <> nil) or (e^.operandType = nil) or
     not isSignedOrdinal(e^.operandType) then
    exit;
  strict := false;
  case e^.bop of
    boLe: begin x := e^.lhs; lenE := e^.rhs; strict := false; end;
    boLt: begin x := e^.lhs; lenE := e^.rhs; strict := true;  end;
    boGe: begin x := e^.rhs; lenE := e^.lhs; strict := false; end;
    boGt: begin x := e^.rhs; lenE := e^.lhs; strict := true;  end;
  else
    exit;
  end;
  while (x <> nil) and (x^.kind = nkParen) do
    x := x^.inner;
  idx := plainAssignTarget(x);
  if (idx = nil) or (not idx^.cgRangeLocal and not idx^.cgRangeKnown) or
     not matchHighOrLenExpr(lenE, base, baseIdx, extraSlack) then
    exit;
  if strict then slack := 1 else slack := 0;
  if addOverflows(extraSlack, slack, slack) then
    exit;
  for i := 0 to count - 1 do
    if (outB[i].idx = idx) and (outB[i].base = base) and
       (outB[i].baseIdx = baseIdx) then
    begin
      if slack > outB[i].slack then
        outB[i].slack := slack;
      exit;
    end;
  if count < 64 then
  begin
    outB[count].idx := idx;
    outB[count].base := base;
    outB[count].baseIdx := baseIdx;
    outB[count].slack := slack;
    count := count + 1;
  end;
end;

procedure applyLengthBounds(const bounds: TBoundArray; count: longint);
var
  i, j: longint;
  merged: boolean;
  maxV, adj: int64;
begin
  for i := 0 to count - 1 do
  begin
    merged := false;
    for j := 0 to activeBoundCount - 1 do
      if (activeBounds[j].idx = bounds[i].idx) and
         (activeBounds[j].base = bounds[i].base) and
         (activeBounds[j].baseIdx = bounds[i].baseIdx) then
      begin
        if bounds[i].slack > activeBounds[j].slack then
          activeBounds[j].slack := bounds[i].slack;
        merged := true;
        break;
      end;
    if not merged and (activeBoundCount < 64) then
    begin
      activeBounds[activeBoundCount] := bounds[i];
      activeBoundCount := activeBoundCount + 1;
    end;
    if (bounds[i].baseIdx = nil) and bounds[i].idx^.cgRangeKnown then
    begin
      if (bounds[i].base <> nil) and (bounds[i].base^.varType <> nil) and
         (bounds[i].base^.varType^.kind = tyDynArray) then
        adj := bounds[i].slack - 1
      else
        adj := bounds[i].slack;
      if adj >= 0 then
      begin
        maxV := $7FFFFFFF - adj;
        if (bounds[i].idx^.cgRangeLo <= maxV) and
           (maxV < bounds[i].idx^.cgRangeHi) then
          bounds[i].idx^.cgRangeHi := maxV;
      end;
    end;
  end;
end;

procedure collectConstBounds(e: PNode; var outB: TConstBoundArray;
                             var count: longint);
  function extract(ve, ce: PNode; isLo, strict: boolean): boolean;
  var
    v: PDecl;
    c: int64;
  begin
    extract := false;
    while (ve <> nil) and (ve^.kind = nkParen) do
      ve := ve^.inner;
    v := plainAssignTarget(ve);
    if (v = nil) or not v^.cgRangeLocal or not constIntOf(ce, c) then
      exit;
    if isLo then
    begin
      if strict then
      begin
        if c = high(int64) then
          exit(true);
        c := c + 1;
      end;
      if count < 64 then
      begin
        outB[count].v := v;
        outB[count].hasLo := true;
        outB[count].lo := c;
        outB[count].hasHi := false;
        outB[count].hi := 0;
        count := count + 1;
      end;
    end
    else
    begin
      if strict then
      begin
        if c = low(int64) then
          exit(true);
        c := c - 1;
      end;
      if count < 64 then
      begin
        outB[count].v := v;
        outB[count].hasLo := false;
        outB[count].lo := 0;
        outB[count].hasHi := true;
        outB[count].hi := c;
        count := count + 1;
      end;
    end;
    extract := true;
  end;
begin
  while (e <> nil) and (e^.kind = nkParen) do
    e := e^.inner;
  if (e = nil) or (e^.kind <> nkBinary) then
    exit;
  if (e^.bop = boAnd) and (e^.opDecl = nil) then
  begin
    collectConstBounds(e^.lhs, outB, count);
    collectConstBounds(e^.rhs, outB, count);
    exit;
  end;
  if (e^.opDecl <> nil) or (e^.operandType = nil) or
     not isSignedOrdinal(e^.operandType) then
    exit;
  case e^.bop of
    boGe: if not extract(e^.lhs, e^.rhs, true, false) then
            extract(e^.rhs, e^.lhs, false, false);
    boGt: if not extract(e^.lhs, e^.rhs, true, true) then
            extract(e^.rhs, e^.lhs, false, true);
    boLe: if not extract(e^.lhs, e^.rhs, false, false) then
            extract(e^.rhs, e^.lhs, true, false);
    boLt: if not extract(e^.lhs, e^.rhs, false, true) then
            extract(e^.rhs, e^.lhs, true, true);
  end;
end;

procedure applyConstBounds(const bounds: TConstBoundArray; count: longint);
var
  i: longint;
  v: PDecl;
  lo, hi: int64;
begin
  for i := 0 to count - 1 do
  begin
    if not bounds[i].hasLo and not bounds[i].hasHi then
      continue;
    v := bounds[i].v;
    if v^.cgRangeKnown then
    begin
      lo := v^.cgRangeLo;
      hi := v^.cgRangeHi;
    end
    else
    begin
      if (v^.varType = nil) or
         not signedTypeRange(regType(v^.varType)^.bits, lo, hi) then
        continue;
    end;
    if bounds[i].hasLo and (bounds[i].lo > lo) then
      lo := bounds[i].lo;
    if bounds[i].hasHi and (bounds[i].hi < hi) then
      hi := bounds[i].hi;
    if lo <= hi then
    begin
      v^.cgRangeKnown := true;
      v^.cgRangeLo := lo;
      v^.cgRangeHi := hi;
    end;
  end;
end;

procedure saveRangeState(var st: TRangeSnap);
var
  i: longint;
  v: PDecl;
  en: PRangeSnapEntry;
begin
  listInit(st.entries);
  for i := 0 to rangeLocals.count - 1 do
  begin
    v := PDecl(listGet(rangeLocals, i));
    new(en);
    en^.v := v;
    en^.known := v^.cgRangeKnown;
    en^.lo := v^.cgRangeLo;
    en^.hi := v^.cgRangeHi;
    en^.lenVar := v^.cgLenVar;
    en^.dynLenKnown := false;
    en^.dynLen := 0;
    listAdd(st.entries, en);
  end;
  listInit(st.realEntries);
  for i := 0 to realRangeLocals.count - 1 do
  begin
    v := PDecl(listGet(realRangeLocals, i));
    new(en);
    en^.v := v;
    en^.fpNonNeg := v^.cgFpNonNeg;
    en^.fpNonZero := v^.cgFpNonZero;
    en^.fpMinPos := v^.cgFpMinPos;
    listAdd(st.realEntries, en);
  end;
  listInit(st.dynEntries);
  for i := 0 to dynTrackVars.count - 1 do
  begin
    v := PDecl(listGet(dynTrackVars, i));
    new(en);
    en^.v := v;
    en^.dynLenKnown := v^.cgDynLenKnown;
    en^.dynLen := v^.cgDynLen;
    listAdd(st.dynEntries, en);
  end;
  st.boundCount := activeBoundCount;
  for i := 0 to activeBoundCount - 1 do
    st.bounds[i] := activeBounds[i];
end;

procedure restoreRangeState(var st: TRangeSnap);
var
  i: longint;
  en: PRangeSnapEntry;
begin
  for i := 0 to st.entries.count - 1 do
  begin
    en := PRangeSnapEntry(listGet(st.entries, i));
    en^.v^.cgRangeKnown := en^.known;
    en^.v^.cgRangeLo := en^.lo;
    en^.v^.cgRangeHi := en^.hi;
    en^.v^.cgLenVar := en^.lenVar;
    dispose(en);
  end;
  listFree(st.entries);
  for i := 0 to st.realEntries.count - 1 do
  begin
    en := PRangeSnapEntry(listGet(st.realEntries, i));
    en^.v^.cgFpNonNeg := en^.fpNonNeg;
    en^.v^.cgFpNonZero := en^.fpNonZero;
    en^.v^.cgFpMinPos := en^.fpMinPos;
    dispose(en);
  end;
  listFree(st.realEntries);
  for i := 0 to st.dynEntries.count - 1 do
  begin
    en := PRangeSnapEntry(listGet(st.dynEntries, i));
    en^.v^.cgDynLenKnown := en^.dynLenKnown;
    en^.v^.cgDynLen := en^.dynLen;
    dispose(en);
  end;
  listFree(st.dynEntries);
  activeBoundCount := st.boundCount;
  for i := 0 to st.boundCount - 1 do
    activeBounds[i] := st.bounds[i];
end;

function canElideAnsiBoundsCheck(base, idx: PNode): boolean;
var
  baseVar, v: PDecl;
  off, loVal, hiVal, tyLo, tyHi: int64;
  i: longint;
begin
  canElideAnsiBoundsCheck := false;
  if irNoCheckElision then
    exit;
  if rangeLocals.count = 0 then
    exit;
  baseVar := plainAnsiVar(base);
  if (baseVar = nil) or not baseVar^.cgImmAnsi then
    exit;
  if not matchVarPlusConst(idx, v, off) then
    exit;
  if not v^.cgRangeKnown then
    exit;
  if addOverflows(v^.cgRangeLo, off, loVal) or (loVal < 1) then
    exit;
  if (idx^.typ = nil) or not isIntegerLike(idx^.typ) or
     not isSignedOrdinal(idx^.typ) or
     not signedTypeRange(regType(idx^.typ)^.bits, tyLo, tyHi) then
    exit;
  if addOverflows(v^.cgRangeHi, off, hiVal) or (hiVal > tyHi) or
     (loVal < tyLo) then
    exit;
  for i := 0 to activeBoundCount - 1 do
    if (activeBounds[i].idx = v) and (activeBounds[i].base = baseVar) and
       (activeBounds[i].baseIdx = nil) and (activeBounds[i].slack >= off) then
      exit(true);
end;

function canElideDynBoundsCheck(base, idx: PNode): boolean;
var
  baseVar, baseIdx, v: PDecl;
  c, off, loVal, hiVal, tyLo, tyHi, needSlack: int64;
  i: longint;
begin
  canElideDynBoundsCheck := false;
  if irNoCheckElision then
    exit;
  if (base = nil) or (base^.typ = nil) or (base^.typ^.kind <> tyDynArray) then
    exit;
  if not matchDynKey(base, baseVar, baseIdx) then
    exit;
  if (baseIdx = nil) and constIntOf(idx, c) and (c >= 0) then
    if baseVar^.cgDynLenKnown and (c < baseVar^.cgDynLen) then
      exit(true);
  if not matchVarPlusConst(idx, v, off) then
    exit;
  if not v^.cgRangeKnown then
    exit;
  if addOverflows(v^.cgRangeLo, off, loVal) or (loVal < 0) then
    exit;
  if (idx^.typ = nil) or not isIntegerLike(idx^.typ) or
     not isSignedOrdinal(idx^.typ) or
     not signedTypeRange(regType(idx^.typ)^.bits, tyLo, tyHi) then
    exit;
  if addOverflows(v^.cgRangeHi, off, hiVal) or (hiVal > tyHi) or
     (loVal < tyLo) then
    exit;
  if (baseIdx = nil) and baseVar^.cgDynLenKnown and (hiVal < baseVar^.cgDynLen) then
    exit(true);
  if addOverflows(off, 1, needSlack) then
    exit;
  for i := 0 to activeBoundCount - 1 do
    if (activeBounds[i].idx = v) and (activeBounds[i].base = baseVar) and
       (activeBounds[i].baseIdx = baseIdx) and
       (activeBounds[i].slack >= needSlack) then
      exit(true);
end;

function monotonicNonPosSteps(s: PNode; v: PDecl): boolean;
var
  i: longint;
  step: int64;
  be: PNode;
  arm: PCaseArm;
  used, w: TPtrList;
begin
  monotonicNonPosSteps := true;
  if s = nil then
    exit;
  case s^.kind of
    nkCompound:
      for i := 0 to s^.stmts.count - 1 do
        if not monotonicNonPosSteps(PNode(listGet(s^.stmts, i)), v) then
          exit(false);
    nkAssign:
      begin
        if plainAssignTarget(s^.target) <> v then
          exit;
        if not accumulatorStep(s, v, step) or (step > 0) then
          exit(false);
        if step < 0 then
        begin
          be := s^.value;
          if (be = nil) or (be^.kind <> nkBinary) or
             not overflowChecks(be^.opLoc) then
            exit(false);
        end;
      end;
    nkIf:
      monotonicNonPosSteps := monotonicNonPosSteps(s^.thenStmt, v) and
                              monotonicNonPosSteps(s^.elseStmt, v);
    nkWhile:
      monotonicNonPosSteps := monotonicNonPosSteps(s^.thenStmt, v);
    nkRepeat:
      for i := 0 to s^.stmts.count - 1 do
        if not monotonicNonPosSteps(PNode(listGet(s^.stmts, i)), v) then
          exit(false);
    nkFor:
      monotonicNonPosSteps := (plainAssignTarget(s^.forVar) <> v) and
                              monotonicNonPosSteps(s^.forBody, v);
    nkCase:
      begin
        for i := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, i));
          if not monotonicNonPosSteps(arm^.body, v) then
            exit(false);
        end;
        for i := 0 to s^.elseBody.count - 1 do
          if not monotonicNonPosSteps(PNode(listGet(s^.elseBody, i)), v) then
            exit(false);
      end;
  else
    begin
      listInit(used);
      listInit(w);
      paStmt(s, used, w, false, true);
      monotonicNonPosSteps := not listHasPtr(w, v);
      listFree(used);
      listFree(w);
    end;
  end;
end;

function maxVarDrop(s: PNode; v: PDecl; var drop: int64): boolean;
var
  i: longint;
  step, td, ed, maxD, d: int64;
  arm: PCaseArm;
  used, w: TPtrList;
begin
  maxVarDrop := true;
  if s = nil then
    exit;
  case s^.kind of
    nkCompound:
      for i := 0 to s^.stmts.count - 1 do
        if not maxVarDrop(PNode(listGet(s^.stmts, i)), v, drop) then
          exit(false);
    nkAssign:
      begin
        if plainAssignTarget(s^.target) <> v then
          exit;
        if not accumulatorStep(s, v, step) or (step > 0) or (step = low(int64)) then
          exit(false);
        if addOverflows(drop, -step, d) then
          exit(false);
        drop := d;
      end;
    nkIf:
      begin
        td := 0;
        ed := 0;
        if not maxVarDrop(s^.thenStmt, v, td) or not maxVarDrop(s^.elseStmt, v, ed) then
          exit(false);
        if ed > td then td := ed;
        if addOverflows(drop, td, d) then
          exit(false);
        drop := d;
      end;
    nkCase:
      begin
        maxD := 0;
        for i := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, i));
          d := 0;
          if not maxVarDrop(arm^.body, v, d) then
            exit(false);
          if d > maxD then maxD := d;
        end;
        ed := 0;
        for i := 0 to s^.elseBody.count - 1 do
          if not maxVarDrop(PNode(listGet(s^.elseBody, i)), v, ed) then
            exit(false);
        if ed > maxD then maxD := ed;
        if addOverflows(drop, maxD, d) then
          exit(false);
        drop := d;
      end;
  else
    begin
      listInit(used);
      listInit(w);
      paStmt(s, used, w, false, true);
      maxVarDrop := not listHasPtr(w, v);
      listFree(used);
      listFree(w);
    end;
  end;
end;

function findLoopAppendSetLength(body: PNode; var outArr: PDecl;
                                 var resizeStmt: PNode): boolean;
var
  stmts: TPtrList;
  i: longint;
  s, addNode, lenC: PNode;
  arr, bd: PDecl;
  step: int64;
begin
  findLoopAppendSetLength := false;
  listInit(stmts);
  if (body <> nil) and (body^.kind = nkCompound) then
  begin
    for i := 0 to body^.stmts.count - 1 do
      listAdd(stmts, listGet(body^.stmts, i));
  end
  else if body <> nil then
    listAdd(stmts, body);
  for i := 0 to stmts.count - 1 do
  begin
    s := PNode(listGet(stmts, i));
    if s^.kind in [nkIf, nkWhile, nkFor, nkRepeat, nkCase] then
      break;
    if (s^.kind <> nkProcCall) or (s^.callValue <> nil) or (s^.callWith <> nil) or
       (s^.calleeExpr <> nil) or (s^.callDecl = nil) or (s^.callDecl^.kind <> dkBuiltin) or
       (s^.callDecl^.builtin <> bkSetLength) or (s^.args.count <> 2) then
      continue;
    arr := plainAssignTarget(PNode(listGet(s^.args, 0)));
    if (arr = nil) or not arr^.cgDynTrack then
      continue;
    addNode := skipParensNode(PNode(listGet(s^.args, 1)));
    if (addNode = nil) or (addNode^.kind <> nkBinary) or (addNode^.bop <> boAdd) or
       (addNode^.opDecl <> nil) or not constIntOf(addNode^.rhs, step) or (step <> 1) then
      continue;
    lenC := skipParensNode(addNode^.lhs);
    if (lenC = nil) or (lenC^.kind <> nkCall) or lenC^.isVarCast or
       (lenC^.methodCast <> 0) or (lenC^.callValue <> nil) or (lenC^.callWith <> nil) or
       (lenC^.calleeExpr <> nil) or (lenC^.args.count <> 1) then
      continue;
    bd := lenC^.callDecl;
    if (bd = nil) or (bd^.kind <> dkBuiltin) or (bd^.builtin <> bkLength) or
       (plainAssignTarget(PNode(listGet(lenC^.args, 0))) <> arr) then
      continue;
    if not dynKeyMutatedIn(body, arr, nil, s) then
    begin
      outArr := arr;
      resizeStmt := s;
      findLoopAppendSetLength := true;
      break;
    end;
  end;
  listFree(stmts);
end;

function monotonicNonNegSteps(s: PNode; v: PDecl): boolean;
var
  i: longint;
  step: int64;
  be: PNode;
  arm: PCaseArm;
  used, w: TPtrList;
begin
  monotonicNonNegSteps := true;
  if s = nil then
    exit;
  case s^.kind of
    nkCompound:
      for i := 0 to s^.stmts.count - 1 do
        if not monotonicNonNegSteps(PNode(listGet(s^.stmts, i)), v) then
          exit(false);
    nkAssign:
      begin
        if plainAssignTarget(s^.target) <> v then
          exit;
        if not accumulatorStep(s, v, step) or (step < 0) then
          exit(false);
        if step > 0 then
        begin
          be := s^.value;
          if (be = nil) or (be^.kind <> nkBinary) or
             not overflowChecks(be^.opLoc) then
            exit(false);
        end;
      end;
    nkIf:
      monotonicNonNegSteps := monotonicNonNegSteps(s^.thenStmt, v) and
                              monotonicNonNegSteps(s^.elseStmt, v);
    nkWhile:
      monotonicNonNegSteps := monotonicNonNegSteps(s^.thenStmt, v);
    nkRepeat:
      for i := 0 to s^.stmts.count - 1 do
        if not monotonicNonNegSteps(PNode(listGet(s^.stmts, i)), v) then
          exit(false);
    nkFor:
      monotonicNonNegSteps := (plainAssignTarget(s^.forVar) <> v) and
                              monotonicNonNegSteps(s^.forBody, v);
    nkCase:
      begin
        for i := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, i));
          if not monotonicNonNegSteps(arm^.body, v) then
            exit(false);
        end;
        for i := 0 to s^.elseBody.count - 1 do
          if not monotonicNonNegSteps(PNode(listGet(s^.elseBody, i)), v) then
            exit(false);
      end;
  else
    begin
      listInit(used);
      listInit(w);
      paStmt(s, used, w, false, true);
      monotonicNonNegSteps := not listHasPtr(w, v);
      listFree(used);
      listFree(w);
    end;
  end;
end;

function evalExprRange(e: PNode; v: PDecl; vrLo, vrHi: int64;
                       const written: TPtrList;
                       var outLo, outHi: int64): boolean;
var
  c, lrLo, lrHi, rrLo, rrHi, opLo, opHi, tyLo, tyHi: int64;
  pv, bd: PDecl;
  fb: TOrdinalBounds;
  arg0: PNode;
  at: PType;
  opStr: string;
  ok: boolean;
begin
  evalExprRange := false;
  if e = nil then
    exit;
  while (e <> nil) and (e^.kind = nkParen) do
    e := e^.inner;
  if e = nil then
    exit;
  if constIntOf(e, c) then
  begin
    outLo := c;
    outHi := c;
    exit(true);
  end;
  pv := plainAssignTarget(e);
  if pv <> nil then
  begin
    if pv = v then
    begin
      outLo := vrLo;
      outHi := vrHi;
      exit(true);
    end;
    if not listHasPtr(written, pv) then
    begin
      if pv^.cgRangeKnown then
      begin
        outLo := pv^.cgRangeLo;
        outHi := pv^.cgRangeHi;
        exit(true);
      end;
      if (pv^.varType <> nil) and isOrdinal(pv^.varType) and
         not isQWord(getBase(pv^.varType)) then
      begin
        fb := storageBounds(pv^.varType);
        if fb.lo <= fb.hi then
        begin
          outLo := fb.lo;
          outHi := fb.hi;
          exit(true);
        end;
      end;
    end;
    exit;
  end;
  if e^.kind = nkCall then
  begin
    if e^.isVarCast or (e^.methodCast <> 0) or (e^.calleeExpr <> nil) or
       (e^.callValue <> nil) or (e^.callWith <> nil) or
       (e^.args.count <> 1) then
      exit;
    bd := e^.callDecl;
    if (bd = nil) or (bd^.kind <> dkBuiltin) then
      exit;
    arg0 := PNode(listGet(e^.args, 0));
    if bd^.builtin = bkOrd then
    begin
      at := arg0^.typ;
      if (at <> nil) and isOrdinal(at) and not isQWord(getBase(at)) then
      begin
        fb := storageBounds(at);
        if fb.lo <= fb.hi then
        begin
          outLo := fb.lo;
          outHi := fb.hi;
          exit(true);
        end;
      end;
      exit;
    end;
    if (bd^.builtin = bkLength) and (arg0^.typ <> nil) and
       (arg0^.typ^.kind in [tyAnsiString, tySpan]) then
    begin
      outLo := 0;
      outHi := $7FFFFFFF;
      exit(true);
    end;
    exit;
  end;
  if (e^.kind <> nkBinary) or (e^.opDecl <> nil) or (e^.typ = nil) or
     not isIntegerLike(e^.typ) or not isSignedOrdinal(e^.typ) or
     (e^.operandType = nil) or not isSignedOrdinal(e^.operandType) then
    exit;
  if not signedTypeRange(regType(e^.operandType)^.bits, opLo, opHi) or
     not signedTypeRange(regType(e^.typ)^.bits, tyLo, tyHi) then
    exit;
  if not evalExprRange(e^.lhs, v, vrLo, vrHi, written, lrLo, lrHi) or
     not evalExprRange(e^.rhs, v, vrLo, vrHi, written, rrLo, rrHi) then
    exit;
  case e^.bop of
    boAdd, boSub, boMul:
      begin
        if e^.bop = boAdd then opStr := 'add'
        else if e^.bop = boSub then opStr := 'sub'
        else opStr := 'mul';
        ok := combineRange(opStr, true, lrLo, lrHi, true, rrLo, rrHi, outLo, outHi);
        if not ok then
          exit;
        evalExprRange := (outLo >= opLo) and (outHi <= opHi) and
                         (outLo >= tyLo) and (outHi <= tyHi);
      end;
    boMod:
      begin
        if constIntOf(e^.rhs, c) and (c > 0) then
        begin
          if mode = lmISO then
          begin
            outLo := 0;
            outHi := c - 1;
            exit(true);
          end;
          if lrLo >= 0 then
          begin
            outLo := 0;
            if c - 1 < lrHi then outHi := c - 1 else outHi := lrHi;
            exit(true);
          end;
        end;
      end;
    boAnd:
      begin
        if (lrLo >= 0) and (rrLo >= 0) then
        begin
          outLo := 0;
          if lrHi < rrHi then outHi := lrHi else outHi := rrHi;
          exit(true);
        end
        else if lrLo >= 0 then
        begin
          outLo := 0;
          outHi := lrHi;
          exit(true);
        end
        else if rrLo >= 0 then
        begin
          outLo := 0;
          outHi := rrHi;
          exit(true);
        end;
      end;
  end;
end;

function collectModUpperBound(s: PNode; v: PDecl; var outM: int64;
                              var hasWrite: boolean): boolean;
var
  k: longint;
  val: PNode;
  c: int64;
  arm: PCaseArm;
  used, w: TPtrList;
begin
  collectModUpperBound := true;
  if s = nil then
    exit;
  case s^.kind of
    nkCompound:
      for k := 0 to s^.stmts.count - 1 do
        if not collectModUpperBound(PNode(listGet(s^.stmts, k)), v, outM, hasWrite) then
          exit(false);
    nkAssign:
      begin
        if plainAssignTarget(s^.target) <> v then
          exit;
        val := s^.value;
        while (val <> nil) and (val^.kind = nkParen) do
          val := val^.inner;
        if (val = nil) or (val^.kind <> nkBinary) or (val^.bop <> boMod) or
           (val^.opDecl <> nil) or (val^.operandType = nil) or
           not isSignedOrdinal(val^.operandType) or
           not constIntOf(val^.rhs, c) or (c <= 0) then
          exit(false);
        if c - 1 > outM then
          outM := c - 1;
        hasWrite := true;
      end;
    nkIf:
      collectModUpperBound := collectModUpperBound(s^.thenStmt, v, outM, hasWrite) and
                              collectModUpperBound(s^.elseStmt, v, outM, hasWrite);
    nkWhile:
      collectModUpperBound := collectModUpperBound(s^.thenStmt, v, outM, hasWrite);
    nkRepeat:
      for k := 0 to s^.stmts.count - 1 do
        if not collectModUpperBound(PNode(listGet(s^.stmts, k)), v, outM, hasWrite) then
          exit(false);
    nkFor:
      collectModUpperBound := (plainAssignTarget(s^.forVar) <> v) and
                              collectModUpperBound(s^.forBody, v, outM, hasWrite);
    nkCase:
      begin
        for k := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, k));
          if not collectModUpperBound(arm^.body, v, outM, hasWrite) then
            exit(false);
        end;
        for k := 0 to s^.elseBody.count - 1 do
          if not collectModUpperBound(PNode(listGet(s^.elseBody, k)), v, outM, hasWrite) then
            exit(false);
      end;
  else
    begin
      listInit(used);
      listInit(w);
      paStmt(s, used, w, false, true);
      collectModUpperBound := not listHasPtr(w, v);
      listFree(used);
      listFree(w);
    end;
  end;
end;

function nonNegModStep(s: PNode; v: PDecl; m: int64; const written: TPtrList;
                       var hasWrite: boolean): boolean;
var
  k: longint;
  val: PNode;
  lLo, lHi: int64;
  arm: PCaseArm;
begin
  nonNegModStep := true;
  if s = nil then
    exit;
  case s^.kind of
    nkCompound:
      for k := 0 to s^.stmts.count - 1 do
        if not nonNegModStep(PNode(listGet(s^.stmts, k)), v, m, written, hasWrite) then
          exit(false);
    nkAssign:
      begin
        if plainAssignTarget(s^.target) <> v then
          exit;
        val := s^.value;
        while (val <> nil) and (val^.kind = nkParen) do
          val := val^.inner;
        if (val = nil) or (val^.kind <> nkBinary) or (val^.bop <> boMod) then
          exit(false);
        if not evalExprRange(val^.lhs, v, 0, m, written, lLo, lHi) or (lLo < 0) then
          exit(false);
        hasWrite := true;
      end;
    nkIf:
      nonNegModStep := nonNegModStep(s^.thenStmt, v, m, written, hasWrite) and
                       nonNegModStep(s^.elseStmt, v, m, written, hasWrite);
    nkWhile:
      nonNegModStep := nonNegModStep(s^.thenStmt, v, m, written, hasWrite);
    nkRepeat:
      for k := 0 to s^.stmts.count - 1 do
        if not nonNegModStep(PNode(listGet(s^.stmts, k)), v, m, written, hasWrite) then
          exit(false);
    nkFor:
      nonNegModStep := nonNegModStep(s^.forBody, v, m, written, hasWrite);
    nkCase:
      begin
        for k := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, k));
          if not nonNegModStep(arm^.body, v, m, written, hasWrite) then
            exit(false);
        end;
        for k := 0 to s^.elseBody.count - 1 do
          if not nonNegModStep(PNode(listGet(s^.elseBody, k)), v, m, written, hasWrite) then
            exit(false);
      end;
  end;
end;

function nonNegModLoop(s: PNode; v: PDecl; initHi: int64;
                       const written: TPtrList; var outM: int64): boolean;
var
  tyLo, tyHi, m: int64;
  hasW, verified: boolean;
begin
  nonNegModLoop := false;
  if (v = nil) or (v^.varType = nil) or
     not signedTypeRange(regType(v^.varType)^.bits, tyLo, tyHi) then
    exit;
  m := initHi;
  hasW := false;
  if not collectModUpperBound(s, v, m, hasW) or not hasW or (m < 0) or (m > tyHi) then
    exit;
  verified := false;
  if not nonNegModStep(s, v, m, written, verified) or not verified then
    exit;
  outM := m;
  nonNegModLoop := true;
end;

function plainVarRefNode(e: PNode): PNode;
begin
  e := unwrapConst(e);
  if (e <> nil) and (e^.kind = nkNameRef) then
    exit(e);
  plainVarRefNode := nil;
end;

function countedBase(e: PNode): PDecl;
var
  base, n: PNode;
  v, nd: PDecl;
  t: PType;
  i: longint;
begin
  countedBase := nil;
  e := unwrapConst(e);
  if e = nil then
    exit;
  if e^.kind = nkParen then
    exit(countedBase(e^.inner));
  if e^.kind = nkField then
    exit;
  base := e;
  if e^.kind = nkIndex then
    base := e^.base;
  n := plainVarRefNode(base);
  if (n = nil) or (n^.refWith <> nil) then
    exit;
  v := n^.refDecl;
  if (v = nil) or (v^.kind <> dkVar) or v^.captured or (v^.varType = nil) or
     (v^.absRoot <> nil) then
    exit;
  t := v^.varType;
  if not (t^.kind in [tyDynArray, tyOpenArray, tySpan]) then
    exit;
  if v^.owner <> curRoutine then
  begin
    if (curRoutine <> nil) and (curRoutine^.body <> nil) then
      for i := 0 to curRoutine^.body^.decls.count - 1 do
      begin
        nd := PDecl(listGet(curRoutine^.body^.decls, i));
        if nd^.kind = dkRoutine then
          exit;
      end;
  end;
  countedBase := v;
end;

function checkedScopeOf(e: PNode; var outData: TV): boolean;
var
  u: PNode;
  v: PDecl;
  i: longint;
  cb: PCheckedBase;
begin
  checkedScopeOf := false;
  { e is the array itself: only a plain variable has a hoisted data pointer.
    For keep[i] (the base of keep[i][j]) countedBase would look through the
    index and give keep, whose data is the wrong level. }
  u := unwrapConst(e);
  while (u <> nil) and (u^.kind = nkParen) do
    u := unwrapConst(u^.inner);
  if (u = nil) or (u^.kind <> nkNameRef) then
    exit;
  v := countedBase(e);
  if v = nil then
    exit;
  for i := checkedBases.count - 1 downto 0 do
  begin
    cb := PCheckedBase(listGet(checkedBases, i));
    if cb^.decl = v then
    begin
      outData := cb^.data;
      exit(true);
    end;
  end;
end;

{ is idx the control variable of the loop being walked (off 0), or it plus
  or minus a constant (a signed control variable only)? }
function loopIndexOffset(idx: PNode; var off: int64): boolean;
var
  e, n: PNode;
  c: int64;
begin
  loopIndexOffset := false;
  off := 0;
  n := plainVarRefNode(idx);
  if (n <> nil) and (n^.refWith = nil) and (n^.refDecl = curForVar) then
    exit(true);
  e := unwrapConst(idx);
  if (e = nil) or (e^.kind <> nkBinary) or (e^.opDecl <> nil) or
     (curForVar = nil) or (curForVar^.varType = nil) or
     not isSignedOrdinal(curForVar^.varType) or (e^.typ = nil) or
     not isIntegerLike(e^.typ) or not isSignedOrdinal(e^.typ) or
     (e^.operandType = nil) or not isSignedOrdinal(e^.operandType) then
    exit;
  c := 0;
  if e^.bop = boAdd then
  begin
    n := plainVarRefNode(e^.lhs);
    if (n <> nil) and (n^.refWith = nil) and (n^.refDecl = curForVar) and
       constIntOf(e^.rhs, c) then
      off := c
    else
    begin
      n := plainVarRefNode(e^.rhs);
      if (n <> nil) and (n^.refWith = nil) and (n^.refDecl = curForVar) and
         constIntOf(e^.lhs, c) then
        off := c
      else
        exit;
    end;
  end
  else if e^.bop = boSub then
  begin
    n := plainVarRefNode(e^.lhs);
    if (n <> nil) and (n^.refWith = nil) and (n^.refDecl = curForVar) and
       constIntOf(e^.rhs, c) then
      off := -c
    else
      exit;
  end
  else
    exit;
  loopIndexOffset := (off >= -(int64(1) shl 30)) and (off <= int64(1) shl 30);
end;

procedure hoistTouch(var w: THoistWalk; v: PDecl; base: PNode;
                     bare, uncond, checksMatch: boolean; off: int64);
var
  i: longint;
  e: PHoistEntry;
begin
  for i := 0 to w.entries.count - 1 do
  begin
    e := PHoistEntry(listGet(w.entries, i));
    if e^.v = v then
    begin
      e^.bare := e^.bare and bare;
      e^.conditional := e^.conditional or (not uncond);
      e^.badChecks := e^.badChecks or (not checksMatch);
      if off < e^.minOff then
        e^.minOff := off;
      if off > e^.maxOff then
        e^.maxOff := off;
      exit;
    end;
  end;
  e := PHoistEntry(arenaAlloc(sizeof(THoistEntry)));
  e^.v := v;
  e^.base := base;
  e^.bare := bare;
  e^.conditional := not uncond;
  e^.badChecks := not checksMatch;
  e^.minOff := off;
  e^.maxOff := off;
  listAdd(w.entries, e);
end;

procedure hoistExpr(e: PNode; var w: THoistWalk; uncond: boolean);
var
  i: longint;
  v: PDecl;
  n: PNode;
  off: int64;
  bare, checksMatch, shortCircuit: boolean;
  se: PSetElement;
  el: PAggElement;
begin
  if e = nil then
    exit;
  e := unwrapConst(e);
  case e^.kind of
    nkParen:
      hoistExpr(e^.inner, w, uncond);
    nkSpawn, nkAwait, nkPropagate, nkMove, nkAddrOf, nkIndirectCall, nkDeref,
    nkSafeNav:
      w.bail := true;
    nkInherited:
      begin
        w.hasCall := true;
        for i := 0 to e^.inhArgs.count - 1 do
          hoistExpr(PNode(listGet(e^.inhArgs, i)), w, uncond);
      end;
    nkCall:
      begin
        if e^.callDecl = nil then
        begin
          w.bail := true;
          exit;
        end;
        if e^.callDecl^.kind = dkBuiltin then
        begin
          if e^.callDecl^.builtin in [bkGetMem, bkFreeMem, bkReallocMem] then
          begin
            w.bail := true;
            exit;
          end;
        end
        else if e^.callDecl^.kind = dkRoutine then
          w.hasCall := true;
        if e^.callWith <> nil then
          hoistExpr(e^.callWith^.rec, w, uncond);
        hoistExpr(e^.calleeExpr, w, uncond);
        for i := 0 to e^.args.count - 1 do
          hoistExpr(PNode(listGet(e^.args, i)), w, uncond);
      end;
    nkIndex:
      begin
        hoistExpr(e^.base, w, uncond);
        hoistExpr(e^.index, w, uncond);
        v := countedBase(e);
        if v <> nil then
        begin
          bare := loopIndexOffset(e^.index, off);
          checksMatch := rangeChecks(e^.index^.b) = w.wantChecks;
          hoistTouch(w, v, e^.base, bare, uncond, checksMatch, off);
        end;
      end;
    nkField:
      hoistExpr(e^.base, w, uncond);
    nkUnary:
      hoistExpr(e^.operand, w, uncond);
    nkBinary:
      begin
        shortCircuit := (e^.bop in [boAnd, boOr]) and (e^.lhs^.typ <> nil) and
                        (e^.lhs^.typ^.kind = tyBoolean);
        hoistExpr(e^.lhs, w, uncond);
        hoistExpr(e^.rhs, w, uncond and (not shortCircuit));
      end;
    nkFormatted:
      begin
        hoistExpr(e^.fmtValue, w, uncond);
        hoistExpr(e^.fmtWidth, w, uncond);
        hoistExpr(e^.fmtPrecision, w, uncond);
      end;
    nkCaseExpr:
      begin
        hoistExpr(e^.cxSelector, w, uncond);
        for i := 0 to caseExprValueCount(e) - 1 do
          hoistExpr(caseExprValue(e, i), w, false);
      end;
    nkCondExpr:
      begin
        hoistExpr(e^.ceCond, w, uncond);
        hoistExpr(e^.ceThen, w, false);
        hoistExpr(e^.ceElse, w, false);
      end;
    nkCoalesce:
      begin
        hoistExpr(e^.coLeft, w, uncond);
        hoistExpr(e^.coRight, w, false);
      end;
    nkSetCtor:
      for i := 0 to e^.setElems.count - 1 do
      begin
        se := PSetElement(listGet(e^.setElems, i));
        hoistExpr(se^.lo, w, uncond);
        hoistExpr(se^.hi, w, uncond);
      end;
    nkAggregate:
      for i := 0 to e^.aggElems.count - 1 do
      begin
        el := PAggElement(listGet(e^.aggElems, i));
        hoistExpr(el^.value, w, uncond);
      end;
    nkTemplate:
      for i := 0 to e^.tmplParts.count - 1 do
        hoistExpr(PNode(listGet(e^.tmplParts, i)), w, uncond);
    nkTuple:
      for i := 0 to e^.tupElems.count - 1 do
        hoistExpr(PNode(listGet(e^.tupElems, i)), w, uncond);
    nkNamedArg:
      hoistExpr(e^.naValue, w, uncond);
    nkWithCopy:
      begin
        hoistExpr(e^.withBase, w, uncond);
        for i := 0 to e^.withElems.count - 1 do
          hoistExpr(PAggElement(listGet(e^.withElems, i))^.value, w, uncond);
      end;
  end;
end;

procedure hoistWalk(s: PNode; var w: THoistWalk; uncond: boolean);
var
  i, j: longint;
  arm: PCaseArm;
  lbl: PCaseLabel;
  wc: PWithContext;
  lo, hi: int64;
  alwaysEnters: boolean;
begin
  if s = nil then
    exit;
  case s^.kind of
    nkCompound:
      for i := 0 to s^.stmts.count - 1 do
        hoistWalk(PNode(listGet(s^.stmts, i)), w, uncond);
    nkAssign:
      begin
        hoistExpr(s^.target, w, uncond);
        hoistExpr(s^.value, w, uncond);
      end;
    nkProcCall:
      begin
        if (s^.callDecl = nil) or (s^.calleeExpr <> nil) then
        begin
          w.bail := true;
          exit;
        end;
        if s^.callDecl^.kind = dkBuiltin then
        begin
          if s^.callDecl^.builtin in [bkBreak, bkContinue, bkExit, bkHalt,
                                      bkGetMem, bkFreeMem, bkReallocMem] then
          begin
            w.bail := true;
            exit;
          end;
        end
        else if s^.callDecl^.kind = dkRoutine then
          w.hasCall := true;
        if s^.callWith <> nil then
          hoistExpr(s^.callWith^.rec, w, uncond);
        for i := 0 to s^.args.count - 1 do
          hoistExpr(PNode(listGet(s^.args, i)), w, uncond);
      end;
    nkIndirectCallStmt, nkTry, nkLabeled, nkScope, nkExprStmt, nkVarDecl,
    nkDestructure, nkRaise, nkGoto, nkYield, nkDetached:
      w.bail := true;
    nkIf:
      begin
        hoistExpr(s^.cond, w, uncond);
        hoistWalk(s^.thenStmt, w, false);
        hoistWalk(s^.elseStmt, w, false);
      end;
    nkWhile:
      begin
        hoistExpr(s^.cond, w, uncond);
        hoistWalk(s^.thenStmt, w, false);
      end;
    nkRepeat:
      begin
        for i := 0 to s^.stmts.count - 1 do
          hoistWalk(PNode(listGet(s^.stmts, i)), w, uncond);
        hoistExpr(s^.untilCond, w, uncond);
      end;
    nkFor:
      begin
        hoistExpr(s^.forInit, w, uncond);
        hoistExpr(s^.forFinal, w, uncond);
        alwaysEnters := false;
        if constIntOf(s^.forInit, lo) and constIntOf(s^.forFinal, hi) then
        begin
          if s^.isDownto then
            alwaysEnters := lo >= hi
          else
            alwaysEnters := lo <= hi;
        end;
        hoistWalk(s^.forBody, w, uncond and alwaysEnters);
      end;
    nkForIn:
      begin
        hoistExpr(s^.inColl, w, uncond);
        hoistWalk(s^.inBody, w, false);
      end;
    nkCase:
      if s^.caseLowered <> nil then
        hoistWalk(s^.caseLowered, w, uncond)
      else
      begin
        hoistExpr(s^.selector, w, uncond);
        for i := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, i));
          for j := 0 to arm^.labels.count - 1 do
          begin
            lbl := PCaseLabel(listGet(arm^.labels, j));
            hoistExpr(lbl^.lo, w, uncond);
            hoistExpr(lbl^.hi, w, uncond);
          end;
          hoistWalk(arm^.body, w, false);
        end;
        for i := 0 to s^.elseBody.count - 1 do
          hoistWalk(PNode(listGet(s^.elseBody, i)), w, false);
      end;
    nkWith:
      begin
        for i := 0 to s^.withRecords.count - 1 do
        begin
          wc := PWithContext(listGet(s^.withRecords, i));
          hoistExpr(wc^.rec, w, uncond);
        end;
        hoistWalk(s^.withBody, w, uncond);
      end;
  end;
end;

procedure hoistableBases(s: PNode; var outHoists: TPtrList);
var
  fv, savedForVar, baseD: PDecl;
  w: THoistWalk;
  written, dummy: TPtrList;
  i: longint;
  e: PHoistEntry;
  bn: PNode;
begin
  listClear(outHoists);
  if irNoCheckElision or (irEliding <> nil) then { (a proved check needs no other place) }
    exit;
  if (s^.forVar = nil) or (s^.forVar^.kind <> nkNameRef) then
    exit;
  fv := s^.forVar^.refDecl;
  if (fv = nil) or (fv^.kind <> dkVar) then
    exit;
  savedForVar := curForVar;
  curForVar := fv;
  w.bail := false;
  w.hasCall := false;
  w.wantChecks := rangeChecks(s^.forInit^.b);
  listInit(w.entries);
  hoistWalk(s^.forBody, w, true);
  hoistExpr(s^.forInit, w, true);
  hoistExpr(s^.forFinal, w, true);
  curForVar := savedForVar;
  if w.bail then
  begin
    listFree(w.entries);
    exit;
  end;
  listInit(written);
  listInit(dummy);
  paSkipIndex := true;
  paStmt(s^.forBody, dummy, written, false, true);
  paSkipIndex := false;
  listFree(dummy);
  if listHasPtr(written, fv) or
     (w.hasCall and ((curRoutine = nil) or (fv^.owner <> curRoutine))) then
  begin
    listFree(written);
    listFree(w.entries);
    exit;
  end;
  for i := 0 to w.entries.count - 1 do
  begin
    e := PHoistEntry(listGet(w.entries, i));
    bn := plainVarRefNode(e^.base);
    if bn <> nil then
      baseD := bn^.refDecl
    else
      baseD := nil;
    if (not e^.bare) or e^.conditional or e^.badChecks or (baseD = nil) or
       (baseD^.kind <> dkVar) or listHasPtr(written, baseD) then
      continue;
    if w.hasCall and ((curRoutine = nil) or (e^.v^.owner <> curRoutine)) then
      continue;
    listAdd(outHoists, e);
  end;
  listFree(written);
  listFree(w.entries);
end;

procedure paPinStmt(s: PNode; const after: TPtrList; var pins: TPtrList); forward;

procedure paPinList(const l: TPtrList; const after: TPtrList;
                    var pins: TPtrList);
var
  i: longint;
  a: TPtrList;
begin
  listInit(a);
  listAppendUnique(a, after);
  for i := l.count - 1 downto 0 do
  begin
    paPinStmt(PNode(listGet(l, i)), a, pins);
    paStmt(PNode(listGet(l, i)), a, paDummy, true, false);
  end;
  listFree(a);
end;

{ Notes that v, of r, is pinned (--report-kept-locals): by t, whose handlers
  or finally part read it (inPart) or something after t does; without t, by
  the owned variables of the routine. }
procedure paNotePin(r, v: PDecl; t: PNode; inPart: boolean);
var
  fid, line, col, vfid, vline, vcol: longint;
  name, why: string;
  isResult: boolean;
begin
  if not irReportKept then
    exit;
  isResult := r^.isFunction and (v = r^.resultVar);
  if isResult or (v^.loc = noLoc) then { (Self has no place of its own) }
    smPresumed(r^.loc, vfid, vline, vcol)
  else
    smPresumed(v^.loc, vfid, vline, vcol);
  if t <> nil then
    smPresumed(t^.b, fid, line, col)
  else
  begin
    fid := vfid;
    line := vline;
    col := vcol;
  end;
  if isLibraryPath(smFileName(fid)) then
    exit;
  name := '''' + nameStr(v^.ident.spelling) + '''';
  if isResult then
    name := 'the result of ' + name;
  if t = nil then
    why := 'the routine frees its owned variables when an exception leaves it'
  else if not inPart then
    why := 'written in this try, read after it'
  else if t^.isFinally then
    why := 'written in this try, read in its finally part'
  else
    why := 'written in this try, read in its except part';
  addNoted(irKeptLocals, smFileName(fid), line, col,
           name + ' is kept in memory: ' + why);
  listAddUnique(irKeptVars,
                pointer(intern(smFileName(vfid) + ':' + intToStr(vline) + ':' +
                               intToStr(vcol) + ':' + name)));
end;

procedure paPinStmt(s: PNode; const after: TPtrList; var pins: TPtrList);
var
  i: longint;
  landing, written, loopAfter, dummy, inPart: TPtrList;
  arm: PCaseArm;
  h: PExceptHandler;
  v: PDecl;
begin
  if s = nil then
    exit;
  case s^.kind of
    nkCompound:
      paPinList(s^.stmts, after, pins);
    nkTry:
      begin
        listInit(landing);
        listAppendUnique(landing, after);
        listInit(dummy);
        listInit(written);
        listInit(inPart);
        for i := 0 to s^.handlers.count - 1 do
        begin
          h := PExceptHandler(listGet(s^.handlers, i));
          paStmt(h^.hBody, inPart, dummy, true, false);
        end;
        paList(s^.partBody, inPart, dummy, true, false);
        listAppendUnique(landing, inPart);
        paList(s^.tryBody, dummy, written, false, true);
        for i := 0 to written.count - 1 do
        begin
          v := PDecl(listGet(written, i));
          if listHasPtr(landing, v) then
          begin
            listAddUnique(pins, v);
            paNotePin(paPinRoutine, v, s, listHasPtr(inPart, v));
          end;
        end;
        paPinList(s^.tryBody, landing, pins);
        for i := 0 to s^.handlers.count - 1 do
        begin
          h := PExceptHandler(listGet(s^.handlers, i));
          paPinStmt(h^.hBody, after, pins);
        end;
        paPinList(s^.partBody, after, pins);
        listFree(landing);
        listFree(written);
        listFree(inPart);
      end;
    nkIf:
      begin
        paPinStmt(s^.thenStmt, after, pins);
        paPinStmt(s^.elseStmt, after, pins);
      end;
    nkWhile:
      begin
        listInit(loopAfter);
        listAppendUnique(loopAfter, after);
        paExpr(s^.cond, loopAfter, paDummy, true, false);
        paStmt(s^.thenStmt, loopAfter, paDummy, true, false);
        paPinStmt(s^.thenStmt, loopAfter, pins);
        listFree(loopAfter);
      end;
    nkRepeat:
      begin
        listInit(loopAfter);
        listAppendUnique(loopAfter, after);
        paList(s^.stmts, loopAfter, paDummy, true, false);
        paExpr(s^.untilCond, loopAfter, paDummy, true, false);
        paPinList(s^.stmts, loopAfter, pins);
        listFree(loopAfter);
      end;
    nkFor:
      begin
        listInit(loopAfter);
        listAppendUnique(loopAfter, after);
        paExpr(s^.forVar, loopAfter, paDummy, true, false);
        paExpr(s^.forInit, loopAfter, paDummy, true, false);
        paExpr(s^.forFinal, loopAfter, paDummy, true, false);
        paStmt(s^.forBody, loopAfter, paDummy, true, false);
        paPinStmt(s^.forBody, loopAfter, pins);
        listFree(loopAfter);
      end;
    nkForIn:
      begin
        listInit(loopAfter);
        listAppendUnique(loopAfter, after);
        paExpr(s^.inVar, loopAfter, paDummy, true, false);
        paExpr(s^.inColl, loopAfter, paDummy, true, false);
        paStmt(s^.inBody, loopAfter, paDummy, true, false);
        paPinStmt(s^.inBody, loopAfter, pins);
        listFree(loopAfter);
      end;
    nkCase:
      begin
        for i := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, i));
          paPinStmt(arm^.body, after, pins);
        end;
        paPinList(s^.elseBody, after, pins);
      end;
    nkWith:
      paPinStmt(s^.withBody, after, pins);
    nkLabeled:
      paPinStmt(s^.lblBody, after, pins);
    nkScope:
      paPinList(s^.scopeBody, after, pins);
  end;
end;

{ optimization3 item 1: `Result := F(...)` where F returns a record by
  pointer: this function's own result pointer is passed on to F, instead of
  a temporary that is then copied. The pointer is `noalias` (the caller's
  fresh temporary), so nothing else can see the record while F writes it.
  Not done when the routine has a try or a non-local label (an exception
  caught here could see a half-written result), when the result variable
  is captured (a nested routine could read it), or when an argument
  mentions the result (F zeroes and fills it before it copies its value
  parameters). Returns whether the assignment was emitted. }
function emitResultInPlace(target, value: PNode; tt: PType): boolean;
var
  rv, r: PDecl;
  c: PNode;
  used: TPtrList;
  i: longint;
  dst, res: TV;
begin
  emitResultInPlace := false;
  if (not returnsByPointer(tt)) or (curRoutine = nil) or pinTemps then
    exit;
  if not curRoutine^.isFunction then
    exit;
  rv := curRoutine^.resultVar;
  if (target^.kind <> nkNameRef) or (target^.refWith <> nil) or
     (target^.refDecl <> rv) or (not isByRef(rv)) or rv^.cgInFrame or
     rv^.captured then
    exit;
  c := value;
  while c^.kind = nkParen do
    c := c^.inner;
  if (c^.kind <> nkCall) or (c^.methodCast <> 0) or c^.isVarCast or
     (c^.callValue <> nil) or (c^.callWith <> nil) then
    exit;
  r := c^.callDecl;
  if (r = nil) or (r^.kind <> dkRoutine) then
    exit;
  if (not r^.isFunction) or (r^.methodKind <> mtNone) or r^.isStatic or
     r^.isExternal or (r^.asyncType <> nil) or (r^.iterType <> nil) or
     (r^.resultType <> tt) then
    exit;
  listInit(used);
  for i := 0 to c^.args.count - 1 do
    paExpr(PNode(listGet(c^.args, i)), used, paDummy, true, false);
  for i := 0 to r^.params.count - 1 do
    paExpr(PDecl(listGet(r^.params, i))^.paramDefault, used, paDummy, true, false);
  if listHasPtr(used, rv) then
  begin
    listFree(used);
    exit;
  end;
  listFree(used);
  dst := emitAddress(target);
  resultDst := dst;
  hasResultDst := true;
  res := emitCall(r, c^.args);
  emitResultInPlace := true;
end;

procedure computePinVars(r: PDecl; var pins: TPtrList);
var
  after, writtenAll: TPtrList;
  i: longint;
  v: PDecl;
  c: PContract;
  owned: boolean;
begin
  listInit(pins);
  listInit(after);
  paCurResult := nil;
  if r^.isFunction and (r^.resultVar <> nil) then
  begin
    paCurResult := r^.resultVar;
    listAddUnique(after, r^.resultVar);
  end;
  { the checked ensures clauses are read as the routine returns }
  for i := 0 to r^.contracts.count - 1 do
  begin
    c := PContract(listGet(r^.contracts, i));
    if checkedAtRunTime(c, true) then
      paExpr(c^.cond, after, paDummy, true, false);
  end;
  { owned variables are freed by an implicit try-finally around the body;
    its landing reads them, and any write to one happens inside it }
  owned := false;
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    v := PDecl(listGet(r^.body^.decls, i));
    if v^.kind = dkVar then
    begin
      { a file local is closed on the way out, after the landing }
      if (v^.varType <> nil) and containsFile(v^.varType) then
        listAddUnique(after, v);
      if v^.isOwned then
      begin
        listAddUnique(after, v);
        owned := true;
      end;
    end;
  end;
  if owned then
  begin
    listInit(writtenAll);
    paStmt(r^.body^.body, paDummy, writtenAll, false, true);
    for i := 0 to writtenAll.count - 1 do
    begin
      v := PDecl(listGet(writtenAll, i));
      if listHasPtr(after, v) then
      begin
        listAddUnique(pins, v);
        paNotePin(r, v, nil, false);
      end;
    end;
    listFree(writtenAll);
  end;
  paPinRoutine := r;
  paPinStmt(r^.body^.body, after, pins);
  listFree(after);
end;

procedure declareRoutine(r: PDecl); forward;

{ f, the code of r, gets the features of r's [Target] attributes that belong
  to the target's processor family (CodeGen.cpp's addRoutineTargetFeatures). }
procedure addRoutineTargetFeatures(r: PDecl; f: PIRFunc);
var
  i, j, k: longint;
  a: PAttribute;
  e: PNode;
  rest, piece: string;
begin
  for i := 0 to r^.attrs.count - 1 do
  begin
    a := PAttribute(listGet(r^.attrs, i));
    if nameStr(a^.name.name) <> 'target' then
      continue;
    for j := 0 to a^.args.count - 1 do
    begin
      e := PNode(listGet(a^.args, j));
      if e^.kind <> nkStringLit then
        continue;
      rest := nameStr(e^.strValue);
      while rest <> '' do
      begin
        k := pos(',', rest);
        if k = 0 then
          k := length(rest) + 1;
        piece := copy(rest, 1, k - 1);
        rest := copy(rest, k + 1, length(rest));
        while (piece <> '') and (piece[1] <= ' ') do
          piece := copy(piece, 2, length(piece));
        while (piece <> '') and (piece[length(piece)] <= ' ') do
          piece := copy(piece, 1, length(piece) - 1);
        if piece <> '' then
          irAddFuncFeature(f, lowerStr(piece));
      end;
    end;
  end;
end;
{ [Streaming], [StreamingCompatible], [LocallyStreaming], [NewZA],
  [SharesZA]: the matrix extension's modes (AArch64 only; CodeGen.cpp). }
procedure addRoutineSmeAttrs(r: PDecl; f: PIRFunc);
  function has(const lower: string): boolean;
  var
    i: longint;
  begin
    has := false;
    for i := 0 to r^.attrs.count - 1 do
      if nameStr(PAttribute(listGet(r^.attrs, i))^.name.name) = lower then
        has := true;
  end;
  procedure add(const attr: string);
  begin
    if f^.targetAttrs <> '' then
      f^.targetAttrs := f^.targetAttrs + ' ';
    f^.targetAttrs := f^.targetAttrs + attr;
  end;
begin
  if not ((pos('aarch64', cgTriple) = 1) or (pos('arm64', cgTriple) = 1)) then
    exit;
  if has('sharesza') then
    add('"aarch64_inout_za"');
  if has('newza') then
    add('"aarch64_new_za"');
  if has('locallystreaming') then
    add('"aarch64_pstate_sm_body"');
  if has('streamingcompatible') then
    add('"aarch64_pstate_sm_compatible"');
  if has('streaming') then
    add('"aarch64_pstate_sm_enabled"');
  { [NewZA]: a frame record too (after the aarch64_ attributes, as LLVM
    sorts them). LLVM (23) calls __arm_tpidr2_save in the prologue but, if
    the routine calls nothing else, treats it as a leaf and does not save
    the link register (CodeGen.cpp). }
  if has('newza') then
    add('"frame-pointer"="all"');
end;
{ [NoInline]: LLVM does not expand calls to the routine; [AlwaysInline]: it does
  wherever it can. }
procedure addRoutineInlining(r: PDecl; f: PIRFunc);
var
  i: longint;
  n, hint: string;
begin
  hint := '';
  if r^.isInline then
    hint := 'inlinehint ';
  for i := 0 to r^.attrs.count - 1 do
  begin
    n := nameStr(PAttribute(listGet(r^.attrs, i))^.name.name);
    if n = 'noinline' then
      f^.attrs := hint + 'noinline nounwind';
    if n = 'alwaysinline' then
      f^.attrs := 'alwaysinline ' + hint + 'nounwind';
  end;
end;
procedure findSliceLocals(r: PDecl; var outVars: TPtrList); forward;

{ --- G1b: what a routine may change of the owners a hold is for ---
  Bit 1 a string, bit 2 a dynamic array, bit 4 anything else counted or
  unknown (7: everything). A hold is skipped when the callee cannot change
  the kind of owner. Memoized in the routine (cgOwnerEffSet); a routine
  being summarized meets itself as 7. }

function oeExpr(r: PDecl; e: PNode): longint; forward;
function oeStmt(r: PDecl; s: PNode): longint; forward;

function oeSafeLocal(r, d: PDecl): boolean;
var
  i: longint;
  v: PDecl;
begin
  oeSafeLocal := false;
  if (d = nil) or (d^.kind <> dkVar) then
    exit;
  if r^.isFunction and (d = r^.resultVar) then
    exit(true);
  for i := 0 to r^.params.count - 1 do
  begin
    v := PDecl(listGet(r^.params, i));
    if (v = d) and (v^.varKind = vkValueParam) and not v^.isOut and
       not v^.captured then
      exit(true);
  end;
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    v := PDecl(listGet(r^.body^.decls, i));
    if (v = d) and (v^.kind = dkVar) and ((v^.init = nil) or v^.isInitVar) and
       (v^.absTarget = nil) and not v^.isOwned and not v^.captured and
       not v^.isClassVar then
      exit(true);
  end;
  { (variables of inline var statements: oeStmt adds them) }
  for i := 0 to oeInlineVars.count - 1 do
    if PDecl(listGet(oeInlineVars, i)) = d then
      exit(true);
end;

function oeWriteOf(t: PType): longint;
begin
  oeWriteOf := 0;
  if (t = nil) or not isManaged(t) then
    exit;
  if t^.kind = tyAnsiString then
    oeWriteOf := 1
  else if t^.kind = tyDynArray then
    oeWriteOf := 2
  else
    oeWriteOf := 7;
end;

function oeSafeRoot(r: PDecl; e: PNode): boolean;
begin
  oeSafeRoot := false;
  while e^.kind = nkParen do
    e := e^.inner;
  while true do
  begin
    if e^.kind = nkField then
    begin
      if (e^.base^.typ^.kind <> tyRecord) or (e^.fieldDecl = nil) or
         (e^.fieldDecl^.kind <> dkField) then
        exit;
      e := e^.base;
    end
    else if e^.kind = nkIndex then
    begin
      if (e^.idxProp <> nil) or (e^.base^.typ^.kind <> tyArray) then
        exit;
      e := e^.base;
    end
    else
      break;
    while e^.kind = nkParen do
      e := e^.inner;
  end;
  if e^.kind <> nkNameRef then
    exit;
  if e^.refWith <> nil then { (a constructor's fields: the new object's own) }
    exit(r^.methodKind = mtConstructor);
  oeSafeRoot := oeSafeLocal(r, e^.refDecl);
end;

function oeTarget(r: PDecl; t: PNode): longint;
var
  m: longint;
begin
  if t = nil then
    exit(7);
  m := oeExpr(r, t);
  if oeSafeRoot(r, t) then
    exit(m);
  oeTarget := m or oeWriteOf(t^.typ);
end;

function oeArgs(r: PDecl; const a: TPtrList; from: longint): longint;
var
  i, m: longint;
begin
  m := 0;
  for i := from to a.count - 1 do
    m := m or oeExpr(r, PNode(listGet(a, i)));
  oeArgs := m;
end;

{ [NoOwnerEffects] on an external routine: it never frees or sets a counted
  value (the declaration's word). }
function oeNoEffects(d: PDecl): boolean;
var
  i: longint;
begin
  oeNoEffects := false;
  if (d = nil) or not d^.isExternal then
    exit;
  for i := 0 to d^.attrs.count - 1 do
    if nameStr(PAttribute(listGet(d^.attrs, i))^.name.name) = 'noownereffects' then
      oeNoEffects := true;
end;

function oeCallee(r, d: PDecl): longint;
begin
  if d = r then
    exit(7);
  if d = nil then
    exit(7);
  case d^.objMethod of
    obCreate, obExceptionCreate, obExceptionCreateFmt, obClassName, obClassType,
    obClassParent, obInheritsFrom, obInstanceSize:
      exit(0); { (the message of a new exception, or a read) }
    obDestroy, obFree:
      exit(7);
  else
    ;
  end;
  if oeNoEffects(d) then
    exit(0);
  if ((d^.body = nil) or (d^.body^.body = nil)) and (d^.effectsHint1 > 0) then
    exit(d^.effectsHint1 - 1); { (the unit's .p3i says) }
  if (d^.body = nil) or (d^.body^.body = nil) or d^.isExternal or
     (d^.asyncType <> nil) or (d^.iterType <> nil) or (d^.vmtIndex >= 0) or
     (d^.methodKind = mtDestructor) or d^.hasTry then
    exit(7);
  oeCallee := ownerEffects(d);
end;

function oeBuiltin(r: PDecl; k: TBuiltinKind; const a: TPtrList): longint;
var
  i: longint;
  x: PNode;
begin
  case k of
    bkLength, bkCopy, bkPos, bkConcat, bkOrd, bkChr, bkHigh, bkLow, bkSizeOf,
    bkOffsetOf, bkAssigned, bkSucc, bkPred, bkAbs, bkSqr, bkOdd, bkUpCase,
    bkBreak, bkContinue, bkExit, bkWrite, bkWriteln, bkMove, bkFillChar,
    bkSpanToString, bkSin, bkCos, bkExp, bkLn, bkSqrt, bkArctan, bkTrunc,
    bkRound, bkAddChecked, bkSubChecked, bkMulChecked,
    bkBEtoN, bkNtoBE, bkLEtoN, bkNtoLE, bkSwapEndian, bkPopCnt,
    bkCountTrailingZeros, bkCountLeadingZeros, bkVectorMask, bkVectorLoad,
    bkVectorStore, bkVectorSelect, bkVectorMin, bkVectorMax, bkVectorAbs,
    bkVectorSum, bkVectorAny, bkVectorAll, bkVectorSqrt, bkVectorFma,
    bkVectorShuffle, bkVectorLookup16, bkVectorDot, bkVectorLen,
    bkDoubleToBits, bkBitsToDouble:
      oeBuiltin := oeArgs(r, a, 0);
    bkSpanCopy, bkSpanFill:
      begin
        { (elements that are not counted) }
        for i := 0 to a.count - 1 do
        begin
          x := PNode(listGet(a, i));
          if (x^.typ <> nil) and (x^.typ^.kind = tySpan) and
             isManaged(x^.typ^.spanElement) then
            exit(7);
        end;
        oeBuiltin := oeArgs(r, a, 0);
      end;
    bkInc, bkDec:
      begin
        if (a.count = 0) or isManaged(PNode(listGet(a, 0))^.typ) then
          exit(7);
        oeBuiltin := oeArgs(r, a, 0);
      end;
    bkSetLength:
      begin
        if a.count = 0 then
          exit(7);
        oeBuiltin := oeTarget(r, PNode(listGet(a, 0))) or oeArgs(r, a, 1);
      end;
  else
    oeBuiltin := 7;
  end;
end;

function oeCall(r, d: PDecl; const a: TPtrList; w: PWithContext; value: PNode;
                cast: boolean): longint;
var
  m: longint;
begin
  if value <> nil then
    exit(7);
  if cast then
    exit(oeArgs(r, a, 0));
  if (d <> nil) and (d^.kind = dkBuiltin) then
  begin
    if w <> nil then
      exit(7);
    exit(oeBuiltin(r, d^.builtin, a));
  end;
  if (d = nil) or (d^.kind <> dkRoutine) then
    exit(7);
  m := oeCallee(r, canon(d)) or oeArgs(r, a, 0);
  if w <> nil then
  begin
    if w^.rec <> nil then
      m := m or oeExpr(r, w^.rec)
    else
      m := 7;
  end;
  oeCall := m;
end;

function oeExpr(r: PDecl; e: PNode): longint;
var
  i, m: longint;
  f: PNode;
  d: PDecl;
begin
  oeExpr := 7;
  if e = nil then
    exit(0);
  if e^.convOp <> nil then
    exit;
  case e^.kind of
    nkIntegerLit, nkRealLit, nkStringLit, nkNil:
      oeExpr := 0;
    nkParen:
      oeExpr := oeExpr(r, e^.inner);
    nkNameRef:
      begin
        d := e^.refDecl;
        if (d <> nil) and (d^.kind = dkRoutine) then
          oeExpr := oeCallee(r, d) { (a call without parentheses, or a read) }
        else if (d <> nil) and (d^.kind <> dkProperty) then
          oeExpr := 0;
      end;
    nkUnary:
      if e^.uopDecl = nil then
        oeExpr := oeExpr(r, e^.operand);
    nkBinary:
      if e^.opDecl = nil then
        oeExpr := oeExpr(r, e^.lhs) or oeExpr(r, e^.rhs);
    nkIndex:
      if e^.idxProp = nil then
        oeExpr := oeExpr(r, e^.base) or oeExpr(r, e^.index);
    nkSlice:
      oeExpr := oeExpr(r, e^.sliceBase) or oeExpr(r, e^.sliceLo) or
                oeExpr(r, e^.sliceHi);
    nkField:
      if (e^.constRef <> nil) or ((e^.fieldDecl <> nil) and (e^.fieldDecl^.kind = dkField)) then
        oeExpr := oeExpr(r, e^.base);
    nkDeref:
      oeExpr := oeExpr(r, e^.inner);
    nkCaseExpr:
      begin
        m := oeExpr(r, e^.cxSelector);
        for i := 0 to caseExprValueCount(e) - 1 do
          m := m or oeExpr(r, caseExprValue(e, i));
        oeExpr := m;
      end;
    nkCondExpr:
      oeExpr := oeExpr(r, e^.ceCond) or oeExpr(r, e^.ceThen) or oeExpr(r, e^.ceElse);
    nkCall:
      begin
        f := e^.calleeExpr;
        if f = nil then
          f := e^.callValue;
        if (f = nil) and (e^.callDecl <> nil) and (e^.callDecl^.kind = dkType) and
           not isManaged(e^.typ) then
          oeExpr := oeArgs(r, e^.args, 0) { (a typecast to a plain type) }
        else
          oeExpr := oeCall(r, e^.callDecl, e^.args, e^.callWith, f, e^.isVarCast);
      end;
    nkIndirectCall:
      begin
        { obj.Method(args): a direct method; any other callee is unknown }
        f := e^.calleeExpr;
        if (f <> nil) and (f^.kind = nkField) and (f^.fieldDecl <> nil) and
           (f^.fieldDecl^.kind = dkRoutine) then
          oeExpr := oeCallee(r, canon(f^.fieldDecl)) or oeExpr(r, f^.base) or
                    oeArgs(r, e^.args, 0);
      end;
  else
    ;
  end;
end;

function oeStmt(r: PDecl; s: PNode): longint;
var
  i, j, m: longint;
  arm: PCaseArm;
  lbl: PCaseLabel;
begin
  oeStmt := 7;
  if (s = nil) or (s^.kind = nkEmpty) then
    exit(0);
  case s^.kind of
    nkCompound:
      begin
        m := 0;
        for i := 0 to s^.stmts.count - 1 do
          m := m or oeStmt(r, PNode(listGet(s^.stmts, i)));
        oeStmt := m;
      end;
    nkAssign:
      oeStmt := oeTarget(r, s^.target) or oeExpr(r, s^.value);
    nkIf:
      oeStmt := oeExpr(r, s^.cond) or oeStmt(r, s^.thenStmt) or
                oeStmt(r, s^.elseStmt);
    nkWhile:
      oeStmt := oeExpr(r, s^.cond) or oeStmt(r, s^.thenStmt);
    nkRepeat:
      begin
        m := oeExpr(r, s^.untilCond);
        for i := 0 to s^.stmts.count - 1 do
          m := m or oeStmt(r, PNode(listGet(s^.stmts, i)));
        oeStmt := m;
      end;
    nkFor:
      oeStmt := oeTarget(r, s^.forVar) or oeExpr(r, s^.forInit) or
                oeExpr(r, s^.forFinal) or oeStmt(r, s^.forBody);
    nkCase:
      begin
        if s^.caseLowered <> nil then
          exit(oeStmt(r, s^.caseLowered));
        m := oeExpr(r, s^.selector);
        for i := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, i));
          for j := 0 to arm^.labels.count - 1 do
          begin
            lbl := PCaseLabel(listGet(arm^.labels, j));
            m := m or oeExpr(r, lbl^.lo) or oeExpr(r, lbl^.hi);
          end;
          m := m or oeStmt(r, arm^.body);
        end;
        for i := 0 to s^.elseBody.count - 1 do
          m := m or oeStmt(r, PNode(listGet(s^.elseBody, i)));
        oeStmt := m;
      end;
    nkVarDecl:
      begin
        for i := 0 to s^.vdVars.count - 1 do
          if PDecl(listGet(s^.vdVars, i))^.isOwned or
             PDecl(listGet(s^.vdVars, i))^.captured or
             (PDecl(listGet(s^.vdVars, i))^.absTarget <> nil) then
            exit(7);
        if s^.vdAssign <> nil then
          m := oeStmt(r, s^.vdAssign)
        else
          m := oeExpr(r, s^.vdInit);
        for i := 0 to s^.vdVars.count - 1 do
          listAdd(oeInlineVars, listGet(s^.vdVars, i));
        oeStmt := m;
      end;
    nkProcCall:
      begin
        if s^.calleeExpr <> nil then
          exit(7);
        oeStmt := oeCall(r, s^.callDecl, s^.args, s^.callWith, s^.callValue,
                         false);
      end;
    nkIndirectCallStmt:
      oeStmt := oeExpr(r, s^.calleeExpr);
    nkRaise:
      oeStmt := oeExpr(r, s^.raiseObj) or oeExpr(r, s^.raiseAddr) or
                oeExpr(r, s^.raiseFrame);
  else
    ;
  end;
end;

function ownerEffects(r: PDecl): longint;
var
  i: longint;
  d: PDecl;
  savedInline: TPtrList;
begin
  if r = nil then
    exit(7);
  r := canon(r);
  if r^.cgOwnerEffSet then
    exit(r^.cgOwnerEff);
  r^.cgOwnerEffSet := true;
  r^.cgOwnerEff := 7;
  if oeNoEffects(r) then
  begin
    r^.cgOwnerEff := 0;
    exit(0);
  end;
  if ((r^.body = nil) or (r^.body^.body = nil)) and (r^.effectsHint1 > 0) then
  begin
    r^.cgOwnerEff := r^.effectsHint1 - 1;
    exit(r^.cgOwnerEff);
  end;
  if (r^.body = nil) or (r^.body^.body = nil) then
    exit(7);
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    d := PDecl(listGet(r^.body^.decls, i));
    if d^.kind = dkRoutine then
      exit(7);
  end;
  savedInline := oeInlineVars;
  listInit(oeInlineVars);
  r^.cgOwnerEff := oeStmt(r, r^.body^.body);
  listFree(oeInlineVars);
  oeInlineVars := savedInline;
  ownerEffects := r^.cgOwnerEff;
end;

function unitOwnerEffects(r: PDecl): longint;
begin
  unitOwnerEffects := ownerEffects(r);
end;

function canBorrowAnsiParams(r: PDecl): boolean; forward;

{ Lays out the frames of the routines declared in blk (recursively),
  creates their functions and queues their bodies, and declares the
  classes' VMTs. A method is declared where its implementation is. }
{ The C-callable entry of a cdecl routine r at program or unit level (its
  procedural values point to it): cthunk.<sym>, which calls r with a null
  static link; created right after r, its body emitted with the
  routines'. }
{ The function a procedural value of r points to: the routine itself when
  it takes the link (an external routine, a nested one, or a cdecl one's
  C entry), else a thunk with the procedural value's (link, params)
  signature that ignores the link (item 20). }
function routineEntry(r: PDecl): PIRFunc;
var
  params: TPtrList;
  f, target: PIRFunc;
  i, argNo: longint;
  p: PDecl;
begin
  r := canon(r);
  if r^.cgThunk <> nil then
    exit(PIRFunc(r^.cgThunk));
  if r^.isExternal then
    exit(PIRFunc(r^.cgFunc));
  if needsLink(r) then
    exit(fnOf(r));
  target := fnOf(r);
  listInit(params);
  listAdd(params, irPtrT);
  if r^.isFunction and returnsByPointer(r^.resultType) then
    listAdd(params, irPtrT);
  for i := 0 to r^.params.count - 1 do
    listAdd(params, paramIRType(PDecl(listGet(r^.params, i))));
  { (after the function, whose name has a number when another has its name) }
  f := irCreateFunction('linkthunk.' + target^.symbol, 'internal',
                        routineRetType(r), params);
  listFree(params);
  irSetArgName(f, 0, 'link');
  argNo := 1;
  if r^.isFunction and returnsByPointer(r^.resultType) then
  begin
    irSetArgAttrs(f, argNo, resultParamAttr(r^.resultType));
    argNo := argNo + 1;
  end;
  for i := 0 to r^.params.count - 1 do
  begin
    p := PDecl(listGet(r^.params, i));
    irSetArgName(f, argNo + i, nm(p^.ident.name));
  end;
  r^.cgThunk := f;
  listAdd(thunksToEmit, r);
  routineEntry := f;
end;

procedure declareCThunk(r: PDecl);
var
  target, t, ignored: PIRFunc;
  i, j: longint;
  plan: PCRoutinePlan;
  a: PCArgPlan;
  name: string;
begin
  if not isCDecl(r) or (r^.methodKind <> mtNone) or (r^.parent <> nil) then
    exit;
  target := fnOf(r);
  plan := planCDecl(r^.params, resultOf(r));
  t := irCreateFunction('cthunk.' + target^.symbol, 'internal', plan^.retTy, plan^.params);
  { (a caller in C may rely on a narrow result having been extended) }
  if r^.isFunction then
    irSetRetAttrs(t, cNarrowAttr(r^.resultType, plan^.retTy));
  if r^.isFunction and returnsByPointer(r^.resultType) then
  begin
    irSetArgAttrs(t, 0, resultParamAttr(r^.resultType));
    irSetArgName(t, 0, 'result.ptr');
  end;
  for i := 0 to r^.params.count - 1 do
  begin
    a := PCArgPlan(listGet(plan^.args, i));
    name := nm(PDecl(listGet(r^.params, i))^.ident.name);
    irSetArgName(t, a^.first, name);
    for j := 1 to a^.parts.count - 1 do
      irSetArgName(t, a^.first + j, name);
    irSetArgAttrs(t, a^.first, cArgAttrs(a));
    { (declared here, as where the C++ p3 emits the entry's body) }
    if byValUnderAligned(a) then
      ignored := memTransferFn('llvm.memcpy.p0.p0.i64',
        'ptr noalias writeonly captures(none), ptr noalias readonly captures(none), i64, i1 immarg');
  end;
  r^.cgThunk := t;
  listAdd(thunksToEmit, r);
end;

procedure emitCThunk(r: PDecl);
var
  t: PIRFunc;
  buf: TBuf;
  i: longint;
  res: TV;
  plan: PCRoutinePlan;
begin
  t := PIRFunc(r^.cgThunk);
  curFn := t;
  curRoutine := nil;
  curSP := nil;
  irBeginBody(t);
  irSetDebugLoc(nil);
  irSetInsertPoint(irNewBlock('entry'));
  bufInit(buf);
  if isCDecl(r) then
  begin
    plan := planCDecl(r^.params, resultOf(r));
    if r^.isFunction and returnsByPointer(r^.resultType) then
      irArgsAddAttr(buf, irArg(t, 0), resultCallAttr(r^.resultType));
    for i := 0 to plan^.args.count - 1 do
      irArgsAdd(buf, receiveCRecord(t, PCArgPlan(listGet(plan^.args, i))));
  end
  else { a link thunk: skip its link argument }
  begin
    for i := 1 to t^.params.count - 1 do
      if (i = 1) and r^.isFunction and returnsByPointer(r^.resultType) then
        irArgsAddAttr(buf, irArg(t, i), resultCallAttr(r^.resultType))
      else
        irArgsAdd(buf, irArg(t, i));
  end;
  res := irCall(fnOf(r), buf, '');
  bufFree(buf);
  if t^.ret^.kind = ikVoid then
    irRetVoid
  else
    irRet(res);
end;

procedure emitCThunks;
var
  i: longint;
begin
  for i := 0 to thunksToEmit.count - 1 do
    emitCThunk(PDecl(listGet(thunksToEmit, i)));
  listClear(thunksToEmit);
end;

procedure declareRoutines(blk: PBlock);
var
  i, j: longint;
  r, m: PDecl;
  c: PType;
  params, decls: TPtrList;
begin
  decls := withNested(blk^.decls);
  for i := 0 to decls.count - 1 do
  begin
    r := PDecl(listGet(decls, i));
    c := definedClass(r);
    if c <> nil then
    begin
      declareClassCG(r, c);
      continue;
    end;
    c := definedInterface(r);
    if c <> nil then
    begin
      declareInterfaceCG(r, c);
      continue;
    end;
    c := advancedRecord(r);
    if c <> nil then
    begin
      { a record of a separately compiled unit: its methods, declared }
      for j := 0 to c^.classMembers.count - 1 do
      begin
        m := PDecl(listGet(c^.classMembers, j));
        if (m^.kind = dkRoutine) and m^.cgImported then
        begin
          listInit(params);
          routineParamTypes(m, params);
          m^.cgFunc := irDeclareFunction(nm(m^.cgExport), routineRetType(m), params,
                                         '', '');
          if m^.isFunction and returnsByPointer(m^.resultType) then
            irSetArgAttrs(PIRFunc(m^.cgFunc), resultArgIndex(m),
                          resultParamAttr(m^.resultType));
          listFree(params);
        end;
      end;
      continue;
    end;
    if (r^.kind = dkRoutine) and (r^.canonical <> nil) and
       (r^.canonical^.methodKind <> mtNone) then
    begin
      declareRoutine(r^.canonical); { a method's implementation }
      continue;
    end;
    if (r^.kind <> dkRoutine) or (r^.canonical <> nil) or r^.isGeneric then
      continue; { the forward declaration is the canonical node; a generic is
                  compiled as its specializations }
    if r^.isExternal then
    begin
      declareExternal(r);
      continue;
    end;
    if r^.cgImported then
    begin
      { a routine of a separately compiled unit: declared only }
      listInit(params);
      routineParamTypes(r, params);
      r^.cgFunc := irDeclareFunction(nm(r^.cgExport), routineRetType(r), params, '', '');
      if r^.isFunction and returnsByPointer(r^.resultType) then
        irSetArgAttrs(PIRFunc(r^.cgFunc), resultArgIndex(r),
                      resultParamAttr(r^.resultType));
      listFree(params);
      declareCThunk(r);
      if (r^.asyncType <> nil) or (r^.iterType <> nil) then
        declareAsync(r, nm(r^.cgExport), true, true);
      continue;
    end;
    declareRoutine(r);
  end;
end;

{ The function and frame of routine r (of a method: its canonical
  declaration): frame [static link], [Self], parameters, locals, [result],
  [jmp_buf]. Every routine takes its static link first (null at the outer
  level), so procedural parameters can call any routine the same way. }
procedure declareRoutine(r: PDecl);
var
  j, argNo: longint;
  v, p: PDecl;
  slots, params, pinVars: TPtrList;
  sliceVarsP: PPtrList;
  name, dbgName: string;
  f: PIRFunc;
  ret: PIRType;
  loc: TLoc;
  g: PIRFunc;
  hasNested, pinAll, borrowAnsi: boolean;

  procedure addSlot(x: PDecl; isParam: boolean);
  var
    isBorrowedVal: boolean;
  begin
    x^.cgLocal := nil;
    isBorrowedVal := borrowAnsi and isParam and
                     not isByRef(x) and
                     not (x^.varKind in [vkConstParam, vkVarParam]) and
                     not x^.isOut and
                     (x^.varType^.kind in [tyAnsiString, tyDynArray]) and
                     not x^.captured;
    if ((sliceVarsP <> nil) and listHasPtr(sliceVarsP^, x)) or isBorrowedVal then
      x^.cgInFrame := false
    else
      x^.cgInFrame := inFrame(x, pinAll, pinVars);
    if not x^.cgInFrame then
      exit;
    x^.cgSlot := slots.count;
    if isByRef(x) then
      listAdd(slots, irPtrT)
    else
      listAdd(slots, memType(x^.varType));
  end;

begin
  begin
    new(sliceVarsP);
    listInit(sliceVarsP^);
    if optOptimize then
      findSliceLocals(r, sliceVarsP^);
    if sliceVarsP^.count > 0 then
      r^.cgSliceVars := sliceVarsP
    else
    begin
      listFree(sliceVarsP^);
      dispose(sliceVarsP);
      sliceVarsP := nil;
      r^.cgSliceVars := nil;
    end;
    { frame record: [static link], then those of [Self], params, locals
      and [result] that have to be in it (see inFrame); the link is there
      for the routines nested in r, which follow it to r's parents }
    listInit(slots);
    hasNested := false;
    for j := 0 to r^.body^.decls.count - 1 do
    begin
      v := PDecl(listGet(r^.body^.decls, j));
      if (v^.kind = dkRoutine) and not v^.isExternal then
        hasNested := true;
    end;
    r^.cgLinkInFrame := (r^.parent <> nil) and hasNested;
    if r^.cgLinkInFrame then
      listAdd(slots, irPtrT);
    pinAll := hasNonLocalLabels(r^.body);
    borrowAnsi := canBorrowAnsiParams(r);
    listInit(pinVars);
    if not pinAll and r^.hasTry then
      computePinVars(r, pinVars);
    if hasSelf(r) then
      addSlot(r^.selfVar, false);
    for j := 0 to r^.params.count - 1 do
      addSlot(PDecl(listGet(r^.params, j)), true);
    for j := 0 to r^.body^.decls.count - 1 do
    begin
      v := PDecl(listGet(r^.body^.decls, j));
      if (v^.kind <> dkVar) or (v^.absTarget <> nil) then
        continue;
      if (v^.init <> nil) and not v^.isInitVar then
        emitStaticVar(v) { static storage, local scope }
      else
        addSlot(v, false);
    end;
    if r^.isFunction then
      addSlot(r^.resultVar, false);
    listFree(pinVars);
    name := mangle(r);
    r^.cgFrame := nil;
    if slots.count > 0 then
      r^.cgFrame := irStructNamed('frame.' + copy(name, 5, length(name)), slots);
    r^.cgJmpSlot := -1;
    if hasNonLocalLabels(r^.body) then
    begin
      r^.cgJmpSlot := slots.count;
      listAdd(slots, jmpBufT);
      r^.cgFrame := irStructNamed('frame.' + copy(name, 5, length(name)) + '.jb', slots);
    end;
    listFree(slots);

    listInit(params);
    routineParamTypes(r, params);
    ret := routineRetType(r);
    if r^.cgExport <> nil then
      f := irCreateFunction(nm(r^.cgExport), '', ret, params)
    else
      f := irCreateFunction(name, 'internal', ret, params);
    listFree(params);
    argNo := 0;
    if needsLink(r) then
    begin
      irSetArgName(f, 0, 'link');
      argNo := 1;
    end;
    if r^.isFunction and returnsByPointer(r^.resultType) then
    begin
      irSetArgName(f, argNo, 'result.ptr');
      irSetArgAttrs(f, argNo, resultParamAttr(r^.resultType));
      argNo := argNo + 1;
    end;
    if hasSelf(r) then
    begin
      irSetArgName(f, argNo, 'self');
      if (r^.ownerClass <> nil) and
         ((r^.ownerClass^.classRecord <> nil) or
          (r^.ownerClass^.classHelperFor <> nil)) then
        irSetArgAttrs(f, argNo, byRefParamAttr(r^.selfVar^.varType));
      argNo := argNo + 1;
    end;
    for j := 0 to r^.params.count - 1 do
    begin
      p := PDecl(listGet(r^.params, j));
      irSetArgName(f, j + argNo, nm(p^.ident.name));
      if p^.varType^.kind = tyOpenArray then
        irSetArgAttrs(f, j + argNo, openArrayParamAttr)
      else if isByRef(p) then
        irSetArgAttrs(f, j + argNo, byRefParamAttr(p^.varType));
    end;
    if r^.isInline then { the inline directive }
      f^.attrs := 'inlinehint nounwind';
    r^.cgFunc := f;
    addRoutineTargetFeatures(r, f);
    addRoutineInlining(r, f);
    addRoutineSmeAttrs(r, f);
    if r^.cgElide <> nil then
    begin
      listInit(params);
      routineParamTypes(r, params);
      g := irCreateFunction(name + '$proved', 'internal', ret, params);
      listFree(params);
      for j := 0 to f^.argNames.count - 1 do
        if listGet(f^.argNames, j) <> nil then
          irSetArgName(g, j, nameStr(PName(listGet(f^.argNames, j))));
      g^.paramAttrs := f^.paramAttrs;
      g^.attrs := f^.attrs;
      addRoutineTargetFeatures(r, g);
      addRoutineSmeAttrs(r, g);
      r^.cgProved := g;
      f := g; { (the one with the code, for the debugger) }
    end;
    declareCThunk(r);
    if (r^.asyncType <> nil) or (r^.iterType <> nil) then
    begin
      if r^.cgExport <> nil then
        declareAsync(r, nm(r^.cgExport), true, false)
      else
        declareAsync(r, name, false, false);
    end;
    if dbgOn then
    begin
      { file scope even for nested routines: lexical nesting would make
        debuggers look up enclosing variables through DW_AT_static_link,
        which LLVM cannot emit }
      loc := bodyLoc(r);
      dbgName := nm(r^.ident.spelling);
      if r^.methodKind <> mtNone then
        dbgName := nm(r^.ownerClass^.declName) + '.' + dbgName;
      if r^.isFunction then
        r^.cgDbg := createSubprogram(f, dbgName, diFileFor(loc), lineOf(loc),
                                     r^.resultType, r^.params, diFileFor(loc),
                                     r^.selfVar)
      else
        r^.cgDbg := createSubprogram(f, dbgName, diFileFor(loc), lineOf(loc), nil,
                                     r^.params, diFileFor(loc), r^.selfVar);
    end;
    listAdd(routinesToEmit, r);
    declareRoutines(r^.body);
  end;
end;

{ The cleanup function of class c: releases its own fields' COM
  interfaces, then frees the objects of its owned fields, the last declared
  first (the runtime calls it for each class of a freed object, after the
  destructor has run). A destructor of those objects that raises does not
  stop the others: the runtime keeps the first exception and raises it once
  the object is freed (__pas_free_instance). }
procedure emitCleanup(c: PType; f: PIRFunc);
var
  k: longint;
  d: PDecl;
  pending: TV;
  anyOwned: boolean;
begin
  curFn := f;
  resetAddrAligns;
  curRoutine := nil;
  curSP := nil;
  irBeginBody(f);
  irSetDebugLoc(nil);
  irSetInsertPoint(irNewBlock('entry'));
  for k := 0 to c^.classMembers.count - 1 do
  begin
    d := PDecl(listGet(c^.classMembers, k));
    if (d^.kind = dkField) and isManaged(d^.fieldType) and not d^.isOwned then
      finalizeValue(fieldAddress(irArg(f, 0), c, d), d^.fieldType);
  end;
  anyOwned := false;
  for k := 0 to c^.classMembers.count - 1 do
  begin
    d := PDecl(listGet(c^.classMembers, k));
    if (d^.kind = dkField) and d^.isOwned then
      anyOwned := true;
  end;
  if anyOwned then
  begin
    pending := call0(classRuntime('__pas_free_exc', 'ptr', ''), 'owned.exc');
    for k := c^.classMembers.count - 1 downto 0 do
    begin
      d := PDecl(listGet(c^.classMembers, k));
      if (d^.kind = dkField) and d^.isOwned then
        freeOwnedField(fieldAddress(irArg(f, 0), c, d), d, pending);
    end;
  end;
  irRetVoid;
end;

{ The function that ends the lifetime of the variables of decls and more
  (a program's or unit's, class variables too) holding records with a
  Finalize operator, in declaration order; nil if there are none. Run at
  exit (see registerGlobalsFini). }
function emitGlobalsFini(const decls, more: TPtrList; const name: string): PIRFunc;
var
  vars, all, params: TPtrList;
  i, j, k: longint;
  d, v: PDecl;
  c: PType;
  f: PIRFunc;

  procedure add(x: PDecl);
  begin
    if (x^.kind = dkVar) and ((x^.init = nil) or x^.isInitVar) and
       (x^.absTarget = nil) and not x^.varExternal and not x^.isCarrier and
       not hasBlockLifetime(x) and
       (x^.cgValue <> nil) and not x^.cgImported and
       (containsManagementOp(x^.varType) or containsOwned(x^.varType)) then
      listAdd(vars, x);
  end;

begin
  listInit(vars);
  for k := 0 to 1 do
  begin
    if k = 0 then
      all := withNested(decls)
    else
      all := withNested(more);
    for i := 0 to all.count - 1 do
    begin
      d := PDecl(listGet(all, i));
      c := definedClass(d);
      if c = nil then
        c := advancedRecord(d);
      if c = nil then
        add(d)
      else if not d^.cgImported then
        for j := 0 to c^.classMembers.count - 1 do
          add(PDecl(listGet(c^.classMembers, j))); { class variables }
    end;
  end;
  if vars.count = 0 then
  begin
    listFree(vars);
    exit(nil);
  end;
  { run by __pas_at_exit, which passes a static link }
  listInit(params);
  listAdd(params, irPtrT);
  f := irCreateFunction(name, 'internal', irVoidT, params);
  listFree(params);
  irSetArgName(f, 0, 'link');
  curFn := f;
  resetAddrAligns;
  curRoutine := nil;
  curFrame := irNull;
  pinTemps := true;
  curSP := nil;
  irBeginBody(f);
  irSetDebugLoc(nil);
  irSetInsertPoint(irNewBlock('entry'));
  for i := 0 to vars.count - 1 do
  begin
    v := PDecl(listGet(vars, i));
    finalizeValue(varAddress(v), v^.varType);
  end;
  irRetVoid;
  listFree(vars);
  emitGlobalsFini := f;
end;

{ pas.fini.<unit>: the unit's finalization part, as __pas_at_exit runs it (nil
  if there is none). Registered after the initialization part, so it runs
  before the unit's class destructors, and only if the unit was initialized. }
function emitFinalization(u: PDecl): PIRFunc;
var
  i: longint;
  r: PDecl;
  f: PIRFunc;
  params: TPtrList;
  ignored: TV;
begin
  emitFinalization := nil;
  for i := 0 to u^.impl^.decls.count - 1 do
  begin
    r := PDecl(listGet(u^.impl^.decls, i));
    if r^.kind <> dkRoutine then
      continue;
    if not r^.isFinalization or (r^.cgFunc = nil) then
      continue;
    listInit(params);
    listAdd(params, irPtrT);
    f := irCreateFunction('pas.fini.' + nm(u^.ident.name), 'internal', irVoidT, params);
    listFree(params);
    irSetArgName(f, 0, 'link');
    irBeginBody(f);
    irSetDebugLoc(nil);
    irSetInsertPoint(irNewBlock('entry'));
    ignored := call0(fnOf(r), '');
    irRetVoid;
    exit(f);
  end;
end;

procedure registerGlobalsFini(f: PIRFunc);
var
  ignored: TV;
begin
  if f <> nil then
    ignored := call1(classRuntime('__pas_at_exit', 'void', 'ptr'), irFuncRef(f), '');
end;

{ The element functions of the array types used: last of all, as any
  code, the main program's too, can be the first to use a type. }
procedure emitDynOps;
var
  k: longint;
  f: PIRFunc;
  elem: PType;
begin
  for k := 0 to dynOpFns.count - 1 do
  begin
    f := PIRFunc(listGet(dynOpFns, k));
    elem := PType(listGet(dynOpElems, k));
    curFn := f;
    resetAddrAligns;
    curRoutine := nil;
    curSP := nil;
    irBeginBody(f);
    irSetDebugLoc(nil);
    irSetInsertPoint(irNewBlock('entry'));
    if k mod 2 = 0 then
      finalizeValue(irArg(f, 0), elem)
    else
      addRefValue(irArg(f, 0), elem);
    irRetVoid;
  end;
  listClear(dynOpFns);
  listClear(dynOpElems);
end;

procedure emitCleanups;
var
  k: longint;
begin
  for k := 0 to cleanupClasses.count - 1 do
    emitCleanup(PType(listGet(cleanupClasses, k)), PIRFunc(listGet(cleanupFns, k)));
  listClear(cleanupClasses);
  listClear(cleanupFns);
end;

{ The variables of r's frame that hold managed values r releases when it
  returns: its value parameters (one more reference each) and local
  variables. }
procedure managedFrameVars(r: PDecl; var vars: TPtrList);
var
  i: longint;
  v: PDecl;
begin
  for i := 0 to r^.params.count - 1 do
  begin
    v := PDecl(listGet(r^.params, i));
    if not isByRef(v) and not (v^.varKind in [vkConstParam, vkVarParam]) and
       isManaged(v^.varType) then
      listAdd(vars, v);
  end;
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    v := PDecl(listGet(r^.body^.decls, i));
    if (v^.kind = dkVar) and ((v^.init = nil) or v^.isInitVar) and
       (v^.absTarget = nil) and isManaged(v^.varType) and
       not hasBlockLifetime(v) and
       not (v^.isCarrier and containsManagementOp(v^.varType)) then
      listAdd(vars, v);
  end;
end;

{ Does r's frame hold its static link, to a frame on the heap? }
function parentFrameOnHeap(r: PDecl): boolean;
begin
  parentFrameOnHeap := r^.cgLinkInFrame and (r^.parent <> nil) and
                       r^.parent^.heapFrame and (frameType(r^.parent) <> nil);
end;

{ __pas_frame_new, __pas_frame_addref / release (runtime/io.c). }
function frameRuntime(const name: string): PIRFunc;
begin
  if name = '__pas_frame_new' then
    frameRuntime := classRuntime(name, 'ptr', 'i64,ptr')
  else
    frameRuntime := classRuntime(name, 'void', 'ptr');
end;

{ r's frame is on the heap (a closure made in it uses it): the function
  that finalizes it when its last reference goes, frame.fini.<r>. It
  releases the managed variables (as r does on its way out when its frame
  is not on the heap) and the frame of r's parent, if that is on the heap
  too (r's frame holds a reference to it, its static link). }
function emitFrameFini(r: PDecl): PIRFunc;
var
  frameT: PIRType;
  f: PIRFunc;
  params, vars: TPtrList;
  frame, ignored: TV;
  i: longint;
  v: PDecl;
  mangled: string;
begin
  frameT := frameType(r);
  listInit(params);
  listAdd(params, irPtrT);
  mangled := mangle(r);
  f := irCreateFunction('frame.fini.' + copy(mangled, 5, length(mangled)), 'internal',
                        irVoidT, params);
  listFree(params);
  irSetArgName(f, 0, 'frame');
  curFn := f;
  resetAddrAligns;
  curSP := nil;
  irBeginBody(f);
  irSetDebugLoc(nil);
  irSetInsertPoint(irNewBlock('entry'));
  frame := irArg(f, 0);
  listInit(vars);
  managedFrameVars(r, vars);
  for i := 0 to vars.count - 1 do
  begin
    v := PDecl(listGet(vars, i));
    finalizeValue(irStructGEP(frameT, frame, v^.cgSlot, ''), v^.varType);
  end;
  listFree(vars);
  if parentFrameOnHeap(r) then
    ignored := call1(frameRuntime('__pas_frame_release'),
                     irLoad(irPtrT, irStructGEP(frameT, frame, 0, ''), 'link'), '');
  irRetVoid;
  emitFrameFini := f;
end;

procedure emitAsyncs;
var
  i: longint;
begin
  for i := 0 to asyncsToEmit.count - 1 do
    emitAsyncParts(PDecl(listGet(asyncsToEmit, i)));
  listClear(asyncsToEmit);
end;

function isBorrowSafeLocal(r, d: PDecl): boolean;
var
  i: longint;
  v: PDecl;
begin
  isBorrowSafeLocal := false;
  if (d = nil) or (d^.kind <> dkVar) then
    exit;
  if r^.isFunction and (d = r^.resultVar) then
    exit(true);
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    v := PDecl(listGet(r^.body^.decls, i));
    if (v = d) and ((v^.init = nil) or v^.isInitVar) and
       (v^.absTarget = nil) and not v^.isOwned and not v^.captured then
      exit(true);
  end;
end;

function borrowSafeTarget(r: PDecl; e: PNode): boolean;
begin
  if e = nil then
    exit(false);
  e := skipParensNode(e);
  borrowSafeTarget := (e^.kind = nkNameRef) and (e^.refWith = nil) and
                      isBorrowSafeLocal(r, e^.refDecl);
end;

function borrowSafeExpr(e: PNode): boolean;
var
  i: longint;
  d: PDecl;
begin
  if e = nil then
    exit(true);
  if e^.convOp <> nil then
    exit(false);
  case e^.kind of
    nkIntegerLit, nkRealLit, nkStringLit, nkNil:
      borrowSafeExpr := true;
    nkParen:
      borrowSafeExpr := borrowSafeExpr(e^.inner);
    nkNameRef:
      begin
        if e^.refWith <> nil then
          exit(false);
        d := e^.refDecl;
        borrowSafeExpr := (d <> nil) and not (d^.kind in [dkRoutine, dkProperty]);
      end;
    nkUnary:
      borrowSafeExpr := (e^.uopDecl = nil) and borrowSafeExpr(e^.operand);
    nkBinary:
      borrowSafeExpr := (e^.opDecl = nil) and borrowSafeExpr(e^.lhs) and
                        borrowSafeExpr(e^.rhs);
    nkIndex:
      borrowSafeExpr := (e^.idxProp = nil) and borrowSafeExpr(e^.base) and
                        borrowSafeExpr(e^.index);
    nkField:
      begin
        if (e^.constRef = nil) and
           ((e^.fieldDecl = nil) or (e^.fieldDecl^.kind <> dkField)) then
          exit(false);
        borrowSafeExpr := borrowSafeExpr(e^.base);
      end;
    nkCaseExpr:
      begin
        borrowSafeExpr := borrowSafeExpr(e^.cxSelector);
        for i := 0 to caseExprValueCount(e) - 1 do
          if not borrowSafeExpr(caseExprValue(e, i)) then
            borrowSafeExpr := false;
      end;
    nkCondExpr:
      borrowSafeExpr := borrowSafeExpr(e^.ceCond) and borrowSafeExpr(e^.ceThen) and
                        borrowSafeExpr(e^.ceElse);
    nkCall:
      begin
        if e^.isVarCast or (e^.methodCast <> 0) or (e^.calleeExpr <> nil) or
           (e^.callValue <> nil) or (e^.callWith <> nil) then
          exit(false);
        d := e^.callDecl;
        if (d = nil) or (d^.kind <> dkBuiltin) then
          exit(false);
        if not (d^.builtin in [bkLength, bkCopy, bkPos, bkConcat, bkOrd, bkChr,
                               bkHigh, bkLow, bkSizeOf, bkOffsetOf, bkEmbed, bkAssigned, bkSucc,
                               bkPred, bkAbs, bkSqr, bkOdd,
                               bkDoubleToBits, bkBitsToDouble,
                               bkPointerAddress, bkSpanToString]) then
          exit(false);
        for i := 0 to e^.args.count - 1 do
          if not borrowSafeExpr(PNode(listGet(e^.args, i))) then
            exit(false);
        borrowSafeExpr := true;
      end;
  else
    borrowSafeExpr := false;
  end;
end;

function borrowSafeStmt(r: PDecl; s: PNode): boolean;
var
  i, j: longint;
  d: PDecl;
  arm: PCaseArm;
  lbl: PCaseLabel;
begin
  if (s = nil) or (s^.kind = nkEmpty) then
    exit(true);
  case s^.kind of
    nkCompound:
      begin
        for i := 0 to s^.stmts.count - 1 do
          if not borrowSafeStmt(r, PNode(listGet(s^.stmts, i))) then
            exit(false);
        borrowSafeStmt := true;
      end;
    nkAssign:
      borrowSafeStmt := not s^.assignCompound and
                        borrowSafeTarget(r, s^.target) and
                        borrowSafeExpr(s^.value);
    nkIf:
      borrowSafeStmt := borrowSafeExpr(s^.cond) and
                        borrowSafeStmt(r, s^.thenStmt) and
                        borrowSafeStmt(r, s^.elseStmt);
    nkWhile:
      borrowSafeStmt := borrowSafeExpr(s^.cond) and
                        borrowSafeStmt(r, s^.thenStmt);
    nkRepeat:
      begin
        if not borrowSafeExpr(s^.untilCond) then
          exit(false);
        for i := 0 to s^.stmts.count - 1 do
          if not borrowSafeStmt(r, PNode(listGet(s^.stmts, i))) then
            exit(false);
        borrowSafeStmt := true;
      end;
    nkFor:
      borrowSafeStmt := borrowSafeTarget(r, s^.forVar) and
                        borrowSafeExpr(s^.forInit) and
                        borrowSafeExpr(s^.forFinal) and
                        borrowSafeStmt(r, s^.forBody);
    nkCase:
      begin
        if s^.caseLowered <> nil then
          exit(borrowSafeStmt(r, s^.caseLowered));
        if not borrowSafeExpr(s^.selector) then
          exit(false);
        for i := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, i));
          for j := 0 to arm^.labels.count - 1 do
          begin
            lbl := PCaseLabel(listGet(arm^.labels, j));
            if not borrowSafeExpr(lbl^.lo) or not borrowSafeExpr(lbl^.hi) then
              exit(false);
          end;
          if not borrowSafeStmt(r, arm^.body) then
            exit(false);
        end;
        for i := 0 to s^.elseBody.count - 1 do
          if not borrowSafeStmt(r, PNode(listGet(s^.elseBody, i))) then
            exit(false);
        borrowSafeStmt := true;
      end;
    nkVarDecl:
      begin
        for i := 0 to s^.vdVars.count - 1 do
          if PDecl(listGet(s^.vdVars, i))^.isOwned then
            exit(false);
        if s^.vdAssign <> nil then
          exit(borrowSafeStmt(r, s^.vdAssign));
        borrowSafeStmt := borrowSafeExpr(s^.vdInit);
      end;
    nkProcCall:
      begin
        if (s^.callWith <> nil) or (s^.calleeExpr <> nil) or
           (s^.callValue <> nil) then
          exit(false);
        d := s^.callDecl;
        if (d = nil) or (d^.kind <> dkBuiltin) then
          exit(false);
        if d^.builtin in [bkBreak, bkContinue] then
          exit(true);
        if d^.builtin = bkExit then
          exit((s^.args.count = 0) or borrowSafeExpr(PNode(listGet(s^.args, 0))));
        if d^.builtin in [bkInc, bkDec] then
        begin
          if s^.args.count = 0 then
            exit(false);
          if not borrowSafeTarget(r, PNode(listGet(s^.args, 0))) or
             not isOrdinal(PNode(listGet(s^.args, 0))^.typ) then
            exit(false);
          borrowSafeStmt := (s^.args.count < 2) or
                            borrowSafeExpr(PNode(listGet(s^.args, 1)));
          exit;
        end;
        borrowSafeStmt := false;
      end;
  else
    borrowSafeStmt := false;
  end;
end;

function routineWritesOnlyLocals(r: PDecl): boolean;
var
  i: longint;
  d: PDecl;
begin
  routineWritesOnlyLocals := false;
  if (r = nil) or (r^.body = nil) or (r^.body^.body = nil) or r^.isExternal or
     (r^.asyncType <> nil) or (r^.iterType <> nil) or r^.hasTry or
     hasNonLocalLabels(r^.body) then
    exit;
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    d := PDecl(listGet(r^.body^.decls, i));
    if (d^.kind = dkRoutine) and not d^.isExternal then
      exit;
    if (d^.kind = dkVar) and d^.isOwned then
      exit;
  end;
  routineWritesOnlyLocals := borrowSafeStmt(r, r^.body^.body);
end;

function canBorrowAnsiParams(r: PDecl): boolean;
var
  i: longint;
  hasBorrowedVal: boolean;
  d: PDecl;
begin
  canBorrowAnsiParams := false;
  if r = nil then
    exit;
  hasBorrowedVal := false;
  for i := 0 to r^.params.count - 1 do
  begin
    d := PDecl(listGet(r^.params, i));
    if not (d^.varKind in [vkConstParam, vkVarParam]) and not d^.isOut and
       not d^.captured and (d^.varType^.kind in [tyAnsiString, tyDynArray]) then
      hasBorrowedVal := true;
  end;
  if not hasBorrowedVal then
    exit;
  canBorrowAnsiParams := routineWritesOnlyLocals(r);
end;

function isCompareBinOp(op: TBinaryOp): boolean;
begin
  isCompareBinOp := op in [boEq, boNe, boLt, boLe, boGt, boGe];
end;

function isAnsiSliceCompareNode(b: PNode): boolean;
var
  lt, rt: PType;
begin
  if (b = nil) or (b^.opDecl <> nil) or not isCompareBinOp(b^.bop) then
    exit(false);
  lt := b^.lhs^.typ;
  rt := b^.rhs^.typ;
  isAnsiSliceCompareNode :=
    ((lt^.kind = tyAnsiString) or (rt^.kind = tyAnsiString)) and
    ((lt^.kind in [tyShortString, tyAnsiString, tyStringLit]) or isCharLike(lt)) and
    ((rt^.kind in [tyShortString, tyAnsiString, tyStringLit]) or isCharLike(rt));
end;

function sliceParamExprNoRef(param: PDecl; e: PNode): boolean;
var
  i: longint;
  d: PDecl;
  arg, lhsU, rhsU, baseU: PNode;
  lIsP, rIsP, bIsP: boolean;
begin
  if e = nil then
    exit(true);
  if e^.convOp <> nil then
    exit(false);
  case e^.kind of
    nkIntegerLit, nkRealLit, nkStringLit, nkNil:
      sliceParamExprNoRef := true;
    nkParen:
      sliceParamExprNoRef := sliceParamExprNoRef(param, e^.inner);
    nkNameRef:
      sliceParamExprNoRef := (e^.refWith = nil) and (e^.refDecl <> param);
    nkUnary:
      sliceParamExprNoRef := (e^.uopDecl = nil) and
                             sliceParamExprNoRef(param, e^.operand);
    nkBinary:
      begin
        if isAnsiSliceCompareNode(e) then
        begin
          lhsU := skipParensNode(e^.lhs);
          rhsU := skipParensNode(e^.rhs);
          lIsP := (lhsU <> nil) and (lhsU^.kind = nkNameRef) and
                  (lhsU^.refWith = nil) and (lhsU^.refDecl = param);
          rIsP := (rhsU <> nil) and (rhsU^.kind = nkNameRef) and
                  (rhsU^.refWith = nil) and (rhsU^.refDecl = param);
          exit((lIsP or sliceParamExprNoRef(param, e^.lhs)) and
               (rIsP or sliceParamExprNoRef(param, e^.rhs)));
        end;
        sliceParamExprNoRef := (e^.opDecl = nil) and
                               sliceParamExprNoRef(param, e^.lhs) and
                               sliceParamExprNoRef(param, e^.rhs);
      end;
    nkIndex:
      begin
        if e^.idxProp <> nil then
          exit(false);
        baseU := skipParensNode(e^.base);
        bIsP := (baseU <> nil) and (baseU^.kind = nkNameRef) and
                (baseU^.refWith = nil) and (baseU^.refDecl = param);
        sliceParamExprNoRef := (bIsP or sliceParamExprNoRef(param, e^.base)) and
                               sliceParamExprNoRef(param, e^.index);
      end;
    nkField:
      begin
        if (e^.constRef = nil) and
           ((e^.fieldDecl = nil) or (e^.fieldDecl^.kind <> dkField)) then
          exit(false);
        sliceParamExprNoRef := sliceParamExprNoRef(param, e^.base);
      end;
    nkSetCtor:
      begin
        for i := 0 to e^.setElems.count - 1 do
          if not sliceParamExprNoRef(param, PSetElement(listGet(e^.setElems, i))^.lo) or
             not sliceParamExprNoRef(param, PSetElement(listGet(e^.setElems, i))^.hi) then
            exit(false);
        sliceParamExprNoRef := true;
      end;
    nkCaseExpr:
      begin
        sliceParamExprNoRef := sliceParamExprNoRef(param, e^.cxSelector);
        for i := 0 to caseExprValueCount(e) - 1 do
          if not sliceParamExprNoRef(param, caseExprValue(e, i)) then
            sliceParamExprNoRef := false;
      end;
    nkCondExpr:
      sliceParamExprNoRef := sliceParamExprNoRef(param, e^.ceCond) and
                             sliceParamExprNoRef(param, e^.ceThen) and
                             sliceParamExprNoRef(param, e^.ceElse);
    nkCall:
      begin
        if e^.isVarCast or (e^.methodCast <> 0) or (e^.calleeExpr <> nil) or
           (e^.callValue <> nil) or (e^.callWith <> nil) then
          exit(false);
        d := e^.callDecl;
        if (d <> nil) and (d^.kind = dkBuiltin) and (d^.builtin = bkLength) and
           (e^.args.count = 1) then
        begin
          arg := skipParensNode(PNode(listGet(e^.args, 0)));
          if (arg <> nil) and (arg^.kind = nkNameRef) and
             (arg^.refWith = nil) and (arg^.refDecl = param) then
            exit(true);
        end;
        for i := 0 to e^.args.count - 1 do
          if not sliceParamExprNoRef(param, PNode(listGet(e^.args, i))) then
            exit(false);
        sliceParamExprNoRef := true;
      end;
  else
    sliceParamExprNoRef := false;
  end;
end;

function sliceParamStmtNoRef(param: PDecl; s: PNode): boolean;
var
  i, j: longint;
  arm: PCaseArm;
  lbl: PCaseLabel;
begin
  if (s = nil) or (s^.kind = nkEmpty) then
    exit(true);
  case s^.kind of
    nkCompound:
      begin
        for i := 0 to s^.stmts.count - 1 do
          if not sliceParamStmtNoRef(param, PNode(listGet(s^.stmts, i))) then
            exit(false);
        sliceParamStmtNoRef := true;
      end;
    nkAssign:
      sliceParamStmtNoRef := sliceParamExprNoRef(param, s^.target) and
                             sliceParamExprNoRef(param, s^.value);
    nkIf:
      sliceParamStmtNoRef := sliceParamExprNoRef(param, s^.cond) and
                             sliceParamStmtNoRef(param, s^.thenStmt) and
                             sliceParamStmtNoRef(param, s^.elseStmt);
    nkWhile:
      sliceParamStmtNoRef := sliceParamExprNoRef(param, s^.cond) and
                             sliceParamStmtNoRef(param, s^.thenStmt);
    nkRepeat:
      begin
        if not sliceParamExprNoRef(param, s^.untilCond) then
          exit(false);
        for i := 0 to s^.stmts.count - 1 do
          if not sliceParamStmtNoRef(param, PNode(listGet(s^.stmts, i))) then
            exit(false);
        sliceParamStmtNoRef := true;
      end;
    nkFor:
      sliceParamStmtNoRef := sliceParamExprNoRef(param, s^.forVar) and
                             sliceParamExprNoRef(param, s^.forInit) and
                             sliceParamExprNoRef(param, s^.forFinal) and
                             sliceParamStmtNoRef(param, s^.forBody);
    nkCase:
      begin
        if s^.caseLowered <> nil then
          exit(sliceParamStmtNoRef(param, s^.caseLowered));
        if not sliceParamExprNoRef(param, s^.selector) then
          exit(false);
        for i := 0 to s^.arms.count - 1 do
        begin
          arm := PCaseArm(listGet(s^.arms, i));
          for j := 0 to arm^.labels.count - 1 do
          begin
            lbl := PCaseLabel(listGet(arm^.labels, j));
            if not sliceParamExprNoRef(param, lbl^.lo) or
               not sliceParamExprNoRef(param, lbl^.hi) then
              exit(false);
          end;
          if not sliceParamStmtNoRef(param, arm^.body) then
            exit(false);
        end;
        for i := 0 to s^.elseBody.count - 1 do
          if not sliceParamStmtNoRef(param, PNode(listGet(s^.elseBody, i))) then
            exit(false);
        sliceParamStmtNoRef := true;
      end;
    nkVarDecl:
      if s^.vdAssign <> nil then
        sliceParamStmtNoRef := sliceParamStmtNoRef(param, s^.vdAssign)
      else
        sliceParamStmtNoRef := sliceParamExprNoRef(param, s^.vdInit);
    nkProcCall:
      begin
        if (s^.callValue <> nil) or (s^.calleeExpr <> nil) then
          exit(false);
        if (s^.callWith <> nil) and not sliceParamExprNoRef(param, s^.callWith^.rec) then
          exit(false);
        for i := 0 to s^.args.count - 1 do
          if not sliceParamExprNoRef(param, PNode(listGet(s^.args, i))) then
            exit(false);
        sliceParamStmtNoRef := true;
      end;
    nkExprStmt:
      sliceParamStmtNoRef := sliceParamExprNoRef(param, s^.exprStmtExpr);
  else
    sliceParamStmtNoRef := false;
  end;
end;

function isSliceSafeParam(r, p: PDecl): boolean;
var
  i: longint;
  pm: PDecl;
begin
  isSliceSafeParam := false;
  if (r = nil) or (p = nil) or r^.isExternal or (r^.body = nil) or
     (r^.body^.body = nil) or (r^.asyncType <> nil) or (r^.iterType <> nil) or
     r^.hasTry or hasNonLocalLabels(r^.body) or (r^.methodKind <> mtNone) or
     (r^.parent <> nil) or r^.heapFrame or (r^.params.count > 32) then
    exit;
  if (p^.varKind <> vkConstParam) or isByRef(p) or
     (p^.varType^.kind <> tyAnsiString) or p^.captured or p^.isAliased or
     (p^.paramDefault <> nil) then
    exit;
  for i := 0 to r^.params.count - 1 do
  begin
    pm := PDecl(listGet(r^.params, i));
    if not sliceParamExprNoRef(p, pm^.paramDefault) then
      exit;
  end;
  isSliceSafeParam := sliceParamStmtNoRef(p, r^.body^.body);
end;

procedure findSliceLocals(r: PDecl; var outVars: TPtrList);
var
  cands, ownDecls, written, bad, needsPure: TPtrList;
  hasImpure: boolean;
  i: longint;
  d, resVar: PDecl;

  function isReadOnlyQueryBuiltin(bk: TBuiltinKind): boolean;
  begin
    isReadOnlyQueryBuiltin := bk in [bkLength, bkCopy, bkPos, bkConcat, bkOrd,
      bkChr, bkHigh, bkLow, bkSizeOf, bkOffsetOf, bkEmbed, bkAssigned, bkSucc, bkPred, bkAbs, bkSqr,
      bkOdd, bkUpCase, bkDoubleToBits, bkBitsToDouble, bkPointerAddress,
      bkSpanToString];
  end;

  procedure collectWrittenExpr(e: PNode);
  var
    k: longint;
    el: PSetElement;
    bd, rd: PDecl;
    arg: PNode;
    safeB: boolean;
  begin
    if e = nil then
      exit;
    case e^.kind of
      nkParen: collectWrittenExpr(e^.inner);
      nkUnary: collectWrittenExpr(e^.operand);
      nkBinary:
        begin
          collectWrittenExpr(e^.lhs);
          collectWrittenExpr(e^.rhs);
        end;
      nkIndex:
        begin
          collectWrittenExpr(e^.base);
          collectWrittenExpr(e^.index);
        end;
      nkField: collectWrittenExpr(e^.base);
      nkWithCopy:
        begin
          collectWrittenExpr(e^.withBase);
          for k := 0 to e^.withElems.count - 1 do
            collectWrittenExpr(PAggElement(listGet(e^.withElems, k))^.value);
        end;
      nkCaseExpr:
        begin
          collectWrittenExpr(e^.cxSelector);
          for k := 0 to caseExprValueCount(e) - 1 do
            collectWrittenExpr(caseExprValue(e, k));
        end;
      nkCondExpr:
        begin
          collectWrittenExpr(e^.ceCond);
          collectWrittenExpr(e^.ceThen);
          collectWrittenExpr(e^.ceElse);
        end;
      nkSetCtor:
        for k := 0 to e^.setElems.count - 1 do
        begin
          el := PSetElement(listGet(e^.setElems, k));
          collectWrittenExpr(el^.lo);
          collectWrittenExpr(el^.hi);
        end;
      nkAddrOf:
        paExpr(e^.inner, written, paDummy, true, false);
      nkCall:
        begin
          if e^.callWith <> nil then
            collectWrittenExpr(e^.callWith^.rec);
          if e^.calleeExpr <> nil then
            collectWrittenExpr(e^.calleeExpr);
          bd := nil;
          rd := nil;
          if e^.callDecl <> nil then
          begin
            if e^.callDecl^.kind = dkBuiltin then
              bd := e^.callDecl
            else if e^.callDecl^.kind = dkRoutine then
              rd := e^.callDecl;
          end;
          safeB := not e^.isVarCast and (e^.methodCast = 0) and
                   (e^.calleeExpr = nil) and (e^.callValue = nil) and
                   (e^.callWith = nil) and (bd <> nil) and
                   isReadOnlyQueryBuiltin(bd^.builtin);
          for k := 0 to e^.args.count - 1 do
          begin
            arg := PNode(listGet(e^.args, k));
            collectWrittenExpr(arg);
            if safeB then
              continue;
            if (rd <> nil) and not e^.isVarCast and (e^.methodCast = 0) and
               (e^.calleeExpr = nil) and (e^.callWith = nil) then
            begin
              if (k < rd^.params.count) and
                 ((PDecl(listGet(rd^.params, k))^.varKind = vkVarParam) or
                  PDecl(listGet(rd^.params, k))^.isOut) then
                paExpr(arg, written, paDummy, true, false);
              continue;
            end;
            paExpr(arg, written, paDummy, true, false);
          end;
        end;
    end;
  end;

  procedure collectWrittenStmt(s: PNode);
  var
    k, j: longint;
    arm: PCaseArm;
    lbl: PCaseLabel;
    bd, rd: PDecl;
    arg: PNode;
  begin
    if (s = nil) or (s^.kind = nkEmpty) then
      exit;
    case s^.kind of
      nkCompound:
        for k := 0 to s^.stmts.count - 1 do
          collectWrittenStmt(PNode(listGet(s^.stmts, k)));
      nkAssign:
        begin
          paExpr(s^.target, written, paDummy, true, false);
          collectWrittenExpr(s^.value);
        end;
      nkIf:
        begin
          collectWrittenExpr(s^.cond);
          collectWrittenStmt(s^.thenStmt);
          collectWrittenStmt(s^.elseStmt);
        end;
      nkWhile:
        begin
          collectWrittenExpr(s^.cond);
          collectWrittenStmt(s^.thenStmt);
        end;
      nkRepeat:
        begin
          for k := 0 to s^.stmts.count - 1 do
            collectWrittenStmt(PNode(listGet(s^.stmts, k)));
          collectWrittenExpr(s^.untilCond);
        end;
      nkFor:
        begin
          paExpr(s^.forVar, written, paDummy, true, false);
          collectWrittenExpr(s^.forInit);
          collectWrittenExpr(s^.forFinal);
          collectWrittenStmt(s^.forBody);
        end;
      nkCase:
        if s^.caseLowered <> nil then
          collectWrittenStmt(s^.caseLowered)
        else
        begin
          collectWrittenExpr(s^.selector);
          for k := 0 to s^.arms.count - 1 do
          begin
            arm := PCaseArm(listGet(s^.arms, k));
            for j := 0 to arm^.labels.count - 1 do
            begin
              lbl := PCaseLabel(listGet(arm^.labels, j));
              collectWrittenExpr(lbl^.lo);
              collectWrittenExpr(lbl^.hi);
            end;
            collectWrittenStmt(arm^.body);
          end;
          for k := 0 to s^.elseBody.count - 1 do
            collectWrittenStmt(PNode(listGet(s^.elseBody, k)));
        end;
      nkVarDecl:
        if s^.vdAssign <> nil then
          collectWrittenStmt(s^.vdAssign)
        else
          collectWrittenExpr(s^.vdInit);
      nkProcCall:
        begin
          if s^.callWith <> nil then
            collectWrittenExpr(s^.callWith^.rec);
          if s^.callValue <> nil then
            collectWrittenExpr(s^.callValue);
          if s^.calleeExpr <> nil then
            collectWrittenExpr(s^.calleeExpr);
          bd := nil;
          rd := nil;
          if s^.callDecl <> nil then
          begin
            if s^.callDecl^.kind = dkBuiltin then
              bd := s^.callDecl
            else if s^.callDecl^.kind = dkRoutine then
              rd := s^.callDecl;
          end;
          for k := 0 to s^.args.count - 1 do
          begin
            arg := PNode(listGet(s^.args, k));
            collectWrittenExpr(arg);
            if (bd <> nil) and isReadOnlyQueryBuiltin(bd^.builtin) then
              continue;
            if (rd <> nil) and (s^.callValue = nil) and (s^.calleeExpr = nil) and
               (s^.callWith = nil) then
            begin
              if (k < rd^.params.count) and
                 ((PDecl(listGet(rd^.params, k))^.varKind = vkVarParam) or
                  PDecl(listGet(rd^.params, k))^.isOut) then
                paExpr(arg, written, paDummy, true, false);
              continue;
            end;
            paExpr(arg, written, paDummy, true, false);
          end;
        end;
      nkExprStmt:
        collectWrittenExpr(s^.exprStmtExpr);
    else
      listAppendUnique(written, ownDecls);
    end;
  end;

  procedure markExprBad(e: PNode);
  var
    u: TPtrList;
    k: longint;
    vd: PDecl;
  begin
    listInit(u);
    paExpr(e, u, paDummy, true, false);
    for k := 0 to u.count - 1 do
    begin
      vd := PDecl(listGet(u, k));
      if listHasPtr(cands, vd) then
        listAddUnique(bad, vd);
    end;
    listFree(u);
  end;

  function isImmutSrc(e: PNode; tgt: PDecl; var usedConst: boolean): boolean;
  var
    n: PNode;
    src: PDecl;
  begin
    isImmutSrc := false;
    n := skipParensNode(e);
    if (n = nil) or (n^.kind <> nkNameRef) or (n^.refWith <> nil) then
      exit;
    src := n^.refDecl;
    if (src = nil) or (src^.kind <> dkVar) or (src = tgt) or
       not listHasPtr(ownDecls, src) or listHasPtr(written, src) or
       src^.captured or src^.isAliased or (src^.absTarget <> nil) or
       ((src^.init <> nil) and not src^.isInitVar) or
       (src^.varKind = vkVarParam) or src^.isOut or
       (src^.varType^.kind <> tyAnsiString) then
      exit;
    usedConst := src^.varKind = vkConstParam;
    isImmutSrc := true;
  end;

  function walkExpr(e: PNode): boolean; forward;

  function walkCall(decl: PDecl; const args: TPtrList; wctx: PWithContext;
                    calleeV: PNode; isCast: boolean): boolean;
  var
    k: longint;
    callee, vd: PDecl;
    arg, aRef: PNode;
    pureCallee: boolean;
  begin
    if (wctx <> nil) or (calleeV <> nil) then
      hasImpure := true;
    if (wctx <> nil) and not walkExpr(wctx^.rec) then
      exit(false);
    if (calleeV <> nil) and not walkExpr(calleeV) then
      exit(false);
    if isCast then
    begin
      for k := 0 to args.count - 1 do
        if not walkExpr(PNode(listGet(args, k))) then
          exit(false);
      exit(true);
    end;
    if (decl <> nil) and (decl^.kind = dkBuiltin) then
    begin
      if (decl^.builtin = bkLength) and (args.count = 1) then
      begin
        aRef := skipParensNode(PNode(listGet(args, 0)));
        if (aRef <> nil) and (aRef^.kind = nkNameRef) and
           (aRef^.refWith = nil) and (aRef^.refDecl <> nil) and
           (aRef^.refDecl^.kind = dkVar) and
           listHasPtr(cands, aRef^.refDecl) then
          exit(true);
      end;
      for k := 0 to args.count - 1 do
        if not walkExpr(PNode(listGet(args, k))) then
          exit(false);
      exit(true);
    end;
    callee := nil;
    if (decl <> nil) and (decl^.kind = dkRoutine) then
      callee := decl;
    pureCallee := (callee <> nil) and (wctx = nil) and (calleeV = nil) and
                  routineWritesOnlyLocals(callee);
    if not pureCallee then
      hasImpure := true;
    for k := 0 to args.count - 1 do
    begin
      arg := PNode(listGet(args, k));
      aRef := skipParensNode(arg);
      if (aRef <> nil) and (aRef^.kind = nkNameRef) and
         (aRef^.refWith = nil) and (aRef^.refDecl <> nil) and
         (aRef^.refDecl^.kind = dkVar) then
      begin
        vd := aRef^.refDecl;
        if listHasPtr(cands, vd) then
        begin
          if pureCallee and (callee^.methodKind = mtNone) and
             (callee^.parent = nil) and not callee^.isExternal and
             (k < callee^.params.count) and
             isSliceSafeParam(callee, PDecl(listGet(callee^.params, k))) then
            continue;
          listAddUnique(bad, vd);
          continue;
        end;
      end;
      if not walkExpr(arg) then
        exit(false);
    end;
    walkCall := true;
  end;

  function walkExpr(e: PNode): boolean;
  var
    k: longint;
    lhsU, rhsU, baseU: PNode;
    lIsC, rIsC, bIsC: boolean;
  begin
    if e = nil then
      exit(true);
    if e^.convOp <> nil then
    begin
      markExprBad(e);
      exit(true);
    end;
    case e^.kind of
      nkIntegerLit, nkRealLit, nkStringLit, nkNil:
        walkExpr := true;
      nkParen:
        walkExpr := walkExpr(e^.inner);
      nkNameRef:
        begin
          if (e^.refDecl <> nil) and (e^.refDecl^.kind = dkVar) and
             listHasPtr(cands, e^.refDecl) then
            listAddUnique(bad, e^.refDecl);
          walkExpr := true;
        end;
      nkUnary:
        begin
          if e^.uopDecl <> nil then
            hasImpure := true;
          walkExpr := walkExpr(e^.operand);
        end;
      nkBinary:
        begin
          if e^.opDecl <> nil then
          begin
            hasImpure := true;
            markExprBad(e);
            exit(true);
          end;
          if isAnsiSliceCompareNode(e) then
          begin
            lhsU := skipParensNode(e^.lhs);
            rhsU := skipParensNode(e^.rhs);
            lIsC := (lhsU <> nil) and (lhsU^.kind = nkNameRef) and
                    (lhsU^.refWith = nil) and (lhsU^.refDecl <> nil) and
                    (lhsU^.refDecl^.kind = dkVar) and
                    listHasPtr(cands, lhsU^.refDecl);
            rIsC := (rhsU <> nil) and (rhsU^.kind = nkNameRef) and
                    (rhsU^.refWith = nil) and (rhsU^.refDecl <> nil) and
                    (rhsU^.refDecl^.kind = dkVar) and
                    listHasPtr(cands, rhsU^.refDecl);
            exit((lIsC or walkExpr(e^.lhs)) and (rIsC or walkExpr(e^.rhs)));
          end;
          walkExpr := walkExpr(e^.lhs) and walkExpr(e^.rhs);
        end;
      nkIndex:
        begin
          if e^.idxProp <> nil then
          begin
            hasImpure := true;
            markExprBad(e);
            exit(true);
          end;
          baseU := skipParensNode(e^.base);
          bIsC := (baseU <> nil) and (baseU^.kind = nkNameRef) and
                  (baseU^.refWith = nil) and (baseU^.refDecl <> nil) and
                  (baseU^.refDecl^.kind = dkVar) and
                  listHasPtr(cands, baseU^.refDecl);
          walkExpr := (bIsC or walkExpr(e^.base)) and walkExpr(e^.index);
        end;
      nkField:
        walkExpr := walkExpr(e^.base);
      nkSetCtor:
        begin
          for k := 0 to e^.setElems.count - 1 do
            if not walkExpr(PSetElement(listGet(e^.setElems, k))^.lo) or
               not walkExpr(PSetElement(listGet(e^.setElems, k))^.hi) then
              exit(false);
          walkExpr := true;
        end;
      nkCaseExpr:
        begin
          walkExpr := walkExpr(e^.cxSelector);
          for k := 0 to caseExprValueCount(e) - 1 do
            if not walkExpr(caseExprValue(e, k)) then
              walkExpr := false;
        end;
      nkCondExpr:
        walkExpr := walkExpr(e^.ceCond) and walkExpr(e^.ceThen) and
                    walkExpr(e^.ceElse);
      nkAddrOf:
        begin
          markExprBad(e);
          walkExpr := true;
        end;
      nkCall:
        walkExpr := walkCall(e^.callDecl, e^.args, e^.callWith, e^.callValue,
                             e^.isVarCast or (e^.methodCast <> 0));
    else
      walkExpr := false;
    end;
  end;

  function walkStmt(s: PNode): boolean;
  var
    k, j: longint;
    tn, copyC: PNode;
    tv, bd: PDecl;
    constSrc: boolean;
    arm: PCaseArm;
    lbl: PCaseLabel;
  begin
    if (s = nil) or (s^.kind = nkEmpty) then
      exit(true);
    case s^.kind of
      nkCompound:
        begin
          for k := 0 to s^.stmts.count - 1 do
            if not walkStmt(PNode(listGet(s^.stmts, k))) then
              exit(false);
          walkStmt := true;
        end;
      nkAssign:
        begin
          tn := skipParensNode(s^.target);
          tv := nil;
          if (tn <> nil) and (tn^.kind = nkNameRef) and (tn^.refWith = nil) and
             (tn^.refDecl <> nil) and (tn^.refDecl^.kind = dkVar) then
            tv := tn^.refDecl;
          if (tv <> nil) and listHasPtr(cands, tv) then
          begin
            copyC := skipParensNode(s^.value);
            bd := nil;
            if (copyC <> nil) and (copyC^.kind = nkCall) and
               (copyC^.callDecl <> nil) and (copyC^.callDecl^.kind = dkBuiltin) then
              bd := copyC^.callDecl;
            constSrc := false;
            if not s^.assignCompound and (copyC <> nil) and not copyC^.isVarCast and
               (copyC^.methodCast = 0) and (copyC^.calleeExpr = nil) and
               (copyC^.callValue = nil) and (copyC^.callWith = nil) and
               (bd <> nil) and (bd^.builtin = bkCopy) and (copyC^.args.count = 3) and
               (PNode(listGet(copyC^.args, 0))^.typ^.kind = tyAnsiString) and
               isImmutSrc(PNode(listGet(copyC^.args, 0)), tv, constSrc) then
            begin
              if constSrc then
                listAddUnique(needsPure, tv);
              exit(walkExpr(PNode(listGet(copyC^.args, 1))) and
                   walkExpr(PNode(listGet(copyC^.args, 2))));
            end;
            listAddUnique(bad, tv);
            exit(walkExpr(s^.value));
          end;
          markExprBad(s^.target);
          walkStmt := walkExpr(s^.value);
        end;
      nkIf:
        walkStmt := walkExpr(s^.cond) and walkStmt(s^.thenStmt) and
                    walkStmt(s^.elseStmt);
      nkWhile:
        walkStmt := walkExpr(s^.cond) and walkStmt(s^.thenStmt);
      nkRepeat:
        begin
          if not walkExpr(s^.untilCond) then
            exit(false);
          for k := 0 to s^.stmts.count - 1 do
            if not walkStmt(PNode(listGet(s^.stmts, k))) then
              exit(false);
          walkStmt := true;
        end;
      nkFor:
        begin
          markExprBad(s^.forVar);
          walkStmt := walkExpr(s^.forInit) and walkExpr(s^.forFinal) and
                      walkStmt(s^.forBody);
        end;
      nkCase:
        begin
          if s^.caseLowered <> nil then
            exit(walkStmt(s^.caseLowered));
          if not walkExpr(s^.selector) then
            exit(false);
          for k := 0 to s^.arms.count - 1 do
          begin
            arm := PCaseArm(listGet(s^.arms, k));
            for j := 0 to arm^.labels.count - 1 do
            begin
              lbl := PCaseLabel(listGet(arm^.labels, j));
              if not walkExpr(lbl^.lo) or not walkExpr(lbl^.hi) then
                exit(false);
            end;
            if not walkStmt(arm^.body) then
              exit(false);
          end;
          for k := 0 to s^.elseBody.count - 1 do
            if not walkStmt(PNode(listGet(s^.elseBody, k))) then
              exit(false);
          walkStmt := true;
        end;
      nkVarDecl:
        if s^.vdAssign <> nil then
          walkStmt := walkStmt(s^.vdAssign)
        else
          walkStmt := walkExpr(s^.vdInit);
      nkProcCall:
        walkStmt := walkCall(s^.callDecl, s^.args, s^.callWith,
                             s^.callValue, s^.calleeExpr <> nil);
      nkExprStmt:
        walkStmt := walkExpr(s^.exprStmtExpr);
    else
      walkStmt := false;
    end;
  end;

begin
  if (r = nil) or r^.isExternal or (r^.body = nil) or (r^.body^.body = nil) or
     (r^.asyncType <> nil) or (r^.iterType <> nil) or r^.hasTry or
     hasNonLocalLabels(r^.body) or r^.heapFrame then
    exit;
  listInit(cands);
  resVar := nil;
  if r^.isFunction then
    resVar := r^.resultVar;
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    d := PDecl(listGet(r^.body^.decls, i));
    if (d^.kind = dkVar) and (d <> resVar) and ((d^.init = nil) or false) and
       (d^.absTarget = nil) and not d^.isInitVar and not d^.isInlineVar and
       not d^.captured and not d^.isAliased and not d^.isOwned and
       (d^.varType^.kind = tyAnsiString) then
      listAdd(cands, d);
  end;
  if cands.count = 0 then
  begin
    listFree(cands);
    exit;
  end;
  listInit(ownDecls);
  for i := 0 to r^.params.count - 1 do
    listAdd(ownDecls, listGet(r^.params, i));
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    d := PDecl(listGet(r^.body^.decls, i));
    if d^.kind = dkVar then
      listAdd(ownDecls, d);
  end;
  listInit(written);
  listInit(bad);
  listInit(needsPure);
  hasImpure := false;
  collectWrittenStmt(r^.body^.body);
  if walkStmt(r^.body^.body) then
    for i := 0 to cands.count - 1 do
    begin
      d := PDecl(listGet(cands, i));
      if not listHasPtr(bad, d) and
         ((not hasImpure) or not listHasPtr(needsPure, d)) then
        listAdd(outVars, d);
    end;
  listFree(needsPure);
  listFree(bad);
  listFree(written);
  listFree(ownDecls);
  listFree(cands);
end;

function getOrCreateSliceSpec(r: PDecl; mask: longint): PIRFunc;
var
  i, argNo: longint;
  sp: PSliceSpec;
  params: TPtrList;
  f, origF: PIRFunc;
  p: PDecl;
begin
  for i := 0 to sliceSpecs.count - 1 do
  begin
    sp := PSliceSpec(listGet(sliceSpecs, i));
    if (sp^.r = r) and (sp^.mask = mask) then
      exit(sp^.f);
  end;
  listInit(params);
  routineParamTypesMask(r, params, mask);
  f := irCreateFunction(mangle(r) + '$slice$' + intToStr(mask), 'internal',
                        routineRetType(r), params);
  listFree(params);
  argNo := 0;
  if needsLink(r) then
  begin
    irSetArgName(f, 0, 'link');
    argNo := 1;
  end;
  if r^.isFunction and returnsByPointer(r^.resultType) then
  begin
    irSetArgName(f, argNo, 'result.ptr');
    irSetArgAttrs(f, argNo, resultParamAttr(r^.resultType));
    argNo := argNo + 1;
  end;
  if hasSelf(r) then
  begin
    irSetArgName(f, argNo, 'self');
    if (r^.ownerClass <> nil) and
       ((r^.ownerClass^.classRecord <> nil) or
        (r^.ownerClass^.classHelperFor <> nil)) then
      irSetArgAttrs(f, argNo, byRefParamAttr(r^.selfVar^.varType));
    argNo := argNo + 1;
  end;
  for i := 0 to r^.params.count - 1 do
  begin
    p := PDecl(listGet(r^.params, i));
    if (i < 32) and ((mask and (1 shl i)) <> 0) then
    begin
      irSetArgName(f, argNo, nm(p^.ident.name) + '.ptr');
      irSetArgName(f, argNo + 1, nm(p^.ident.name) + '.len');
      argNo := argNo + 2;
      continue;
    end;
    irSetArgName(f, argNo, nm(p^.ident.name));
    if p^.varType^.kind = tyOpenArray then
      irSetArgAttrs(f, argNo, openArrayParamAttr)
    else if isByRef(p) then
      irSetArgAttrs(f, argNo, byRefParamAttr(p^.varType));
    argNo := argNo + 1;
  end;
  if r^.isInline then
    f^.attrs := 'inlinehint nounwind';
  addRoutineInlining(r, f); { (what the calls name instead of r) }
  if r^.cgFunc <> nil then
  begin
    origF := PIRFunc(r^.cgFunc);
    if irNoRaise(origF) then
      irSetNoRaise(f);
  end;
  new(sp);
  sp^.r := r;
  sp^.mask := mask;
  sp^.f := f;
  listAdd(sliceSpecs, sp);
  getOrCreateSliceSpec := f;
end;

procedure emitRoutineBodyMask(r: PDecl; sliceMask: longint; specFn: PIRFunc); forward;

procedure emitSliceSpecs;
var
  i: longint;
  sp: PSliceSpec;
begin
  i := 0;
  while i < sliceSpecs.count do
  begin
    sp := PSliceSpec(listGet(sliceSpecs, i));
    emitRoutineBodyMask(sp^.r, sp^.mask, sp^.f);
    i := i + 1;
  end;
  listClear(sliceSpecs);
end;

procedure emitRoutineBodyMask(r: PDecl; sliceMask: longint; specFn: PIRFunc);
var
  frameT: PIRType;
  frameFini: PIRFunc;
  i, argNo: longint;
  p, v, res: PDecl;
  arg, slot, ret, excFrame, ignoredV, ptrSlot, lenSlot: TV;
  f: PIRFunc;
  entry, raised, retB, beforeBody, bodyB, leave: PIRBlock;
  savedLoc: PMeta;
  managedAddrs, managedTypes: TPtrList; { of PTVBox / PType }
  managedResult, resultByPointer: boolean;
  locals: TPtrList; { of PDecl: the local variables and the result }
  sliceVarsP: PPtrList;
  owned: TPtrList;  { of PDecl: the owned variables }
  ownedTry: TTryFinally;

  { an alloca for x unless it is in the frame record }
  procedure addLocal(x: PDecl; isParam: boolean);
  var
    t: PIRType;
    name: string;
  begin
    if x^.cgInFrame then
      exit;
    if isByRef(x) then
      t := irPtrT
    else
      t := memType(x^.varType);
    name := nm(x^.ident.name);
    if isParam then
      name := name + '.addr';
    x^.cgLocal := irBox(irAlloca(t, name));
  end;

  { releases the value parameters', local variables' and temporaries'
    references (a frame on the heap: its variables when its last reference
    goes) }
  procedure finalizeAll;
  var
    k: longint;
  begin
    if frameFini = nil then
      for k := 0 to managedAddrs.count - 1 do
        finalizeValue(PTVBox(listGet(managedAddrs, k))^, PType(listGet(managedTypes, k)));
    for k := 0 to routineTemps.count - 1 do
      clearTemp(PTVBox(listGet(routineTemps, k))^);
  end;

  procedure releaseFrame;
  var
    ignored: TV;
  begin
    if frameFini <> nil then
      ignored := call1(frameRuntime('__pas_frame_release'), curFrame, '');
  end;

begin
  if (specFn = nil) and ((r^.asyncType <> nil) or (r^.iterType <> nil)) then { (its task's parts, after it) }
    listAdd(asyncsToEmit, r);
  { a frame on the heap: the function that finalizes it, first }
  frameFini := nil;
  if (specFn = nil) and (frameType(r) <> nil) and r^.heapFrame then
    frameFini := emitFrameFini(r);
  listInit(managedAddrs);
  listInit(managedTypes);
  irEliding := nil;
  if specFn <> nil then
    f := specFn
  else if r^.cgProved <> nil then
  begin
    f := PIRFunc(r^.cgProved);
    irEliding := r;
  end
  else
    f := fnOf(r);
  curFn := f;
  resetAddrAligns;
  curRoutine := r;
  if specFn <> nil then
    curSP := nil
  else
    curSP := PSPInfo(r^.cgDbg);
  irBeginBody(f);
  irSetDebugLoc(nil);
  entry := irNewBlock('entry');
  irSetInsertPoint(entry);
  setDebugLoc(bodyLoc(r));
  { the frame record, if any, then an alloca for each other variable }
  { on the heap if a closure made here uses it (counted: see
    emitFrameFini), zeroed }
  frameT := frameType(r);
  if frameFini <> nil then
    curFrame := call2(frameRuntime('__pas_frame_new'), i64c(frameT^.size),
                      irFuncRef(frameFini), 'frame')
  else if frameT <> nil then
    curFrame := irAlloca(frameT, 'frame')
  else
    curFrame := irNull;
  { execution continues here after an exception (see inFrame) }
  pinTemps := r^.hasTry or hasNonLocalLabels(r^.body);
  if (frameT <> nil) and pinTemps then
    pinInMemory(curFrame);
  sliceVarsP := nil;
  if specFn = nil then
    sliceVarsP := PPtrList(r^.cgSliceVars);
  listInit(locals); { start from zero }
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    v := PDecl(listGet(r^.body^.decls, i));
    v^.cgSliceLocal := false;
    v^.cgSlicePtr := nil;
    v^.cgSliceLen := nil;
    if (v^.kind = dkVar) and ((v^.init = nil) or v^.isInitVar) and (v^.absTarget = nil) then
    begin
      if (sliceVarsP <> nil) and listHasPtr(sliceVarsP^, v) then
        v^.cgSliceLocal := true
      else
        listAdd(locals, v);
    end;
  end;
  if r^.isFunction then
    listAdd(locals, r^.resultVar);
  if hasSelf(r) then
    addLocal(r^.selfVar, true);
  for i := 0 to r^.params.count - 1 do
    if (i >= 32) or ((sliceMask and (1 shl i)) = 0) then
      addLocal(PDecl(listGet(r^.params, i)), true);
  for i := 0 to locals.count - 1 do
    addLocal(PDecl(listGet(locals, i)), false);
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    v := PDecl(listGet(r^.body^.decls, i));
    if v^.cgSliceLocal then
    begin
      ptrSlot := irAlloca(irPtrT, nm(v^.ident.name) + '.ptr');
      lenSlot := irAlloca(irI32, nm(v^.ident.name) + '.len');
      irStore(irNull, ptrSlot);
      irStore(i32c(0), lenSlot);
      v^.cgSlicePtr := irBox(ptrSlot);
      v^.cgSliceLen := irBox(lenSlot);
    end;
  end;
  if dbgOn and (curSP <> nil) then
    declareFrameVariables(r);
  resultByPointer := r^.isFunction and isByRef(r^.resultVar);
  for i := 0 to locals.count - 1 do
  begin
    v := PDecl(listGet(locals, i));
    if (v <> r^.resultVar) or not resultByPointer then
      emitZeroInit(varSlot(v), v^.varType);
  end;
  initDynCopies(r, locals);
  if r^.cgLinkInFrame then
    irStore(irArg(f, 0), irStructGEP(frameT, curFrame, 0, ''));
  if (frameFini <> nil) and parentFrameOnHeap(r) then { the frame holds its parent's }
    ignoredV := call1(frameRuntime('__pas_frame_addref'), irArg(f, 0), '');
  if needsLink(r) then
    argNo := 1
  else
    argNo := 0;
  if resultByPointer then { the caller's temporary }
  begin
    irStore(irArg(f, argNo), varSlot(r^.resultVar));
    argNo := argNo + 1;
    emitZeroInit(varAddress(r^.resultVar), r^.resultVar^.varType);
  end;
  if hasSelf(r) then
  begin
    irStore(irArg(f, argNo), varSlot(r^.selfVar));
    argNo := argNo + 1;
  end;
  for i := 0 to r^.params.count - 1 do
  begin
    p := PDecl(listGet(r^.params, i));
    p^.cgBorrowedAnsi := false;
    p^.cgSliceParam := false;
    p^.cgSlicePtr := nil;
    p^.cgSliceLen := nil;
  end;
  if canBorrowAnsiParams(r) then
    for i := 0 to r^.params.count - 1 do
    begin
      p := PDecl(listGet(r^.params, i));
      if ((i >= 32) or ((sliceMask and (1 shl i)) = 0)) and
         not isByRef(p) and not (p^.varKind in [vkConstParam, vkVarParam]) and
         not p^.isOut and not p^.captured and
         (p^.varType^.kind in [tyAnsiString, tyDynArray]) then
        p^.cgBorrowedAnsi := true;
    end;
  for i := 0 to r^.params.count - 1 do
  begin
    p := PDecl(listGet(r^.params, i));
    if (i < 32) and ((sliceMask and (1 shl i)) <> 0) then
    begin
      p^.cgSliceParam := true;
      p^.cgSlicePtr := irBox(irArg(f, argNo));
      p^.cgSliceLen := irBox(irArg(f, argNo + 1));
      argNo := argNo + 2;
      continue;
    end;
    arg := irArg(f, argNo);
    argNo := argNo + 1;
    slot := varSlot(p);
    if isByRef(p) then
      irStore(arg, slot)
    else if p^.varType^.kind = tyShortString then
      { value semantics: the characters in use, cut to fit }
      rtv3('__pas_str_assign', slot, i32c(p^.varType^.maxLength), arg)
    else if isStructured(p^.varType) then
      copyAggregate(slot, arg, p^.varType) { value semantics }
    else
      storeScalar(slot, arg, p^.varType);
    if (p^.varType^.kind = tyOpenArray) and not (p^.varKind in [vkVarParam, vkConstParam]) then
      copyOpenArray(slot, p^.varType);
    { the variables holding COM interfaces: value parameters (one more
      reference each), then local variables (nil at first) }
    if not p^.cgBorrowedAnsi and not isByRef(p) and
       not (p^.varKind in [vkConstParam, vkVarParam]) and
       isManaged(p^.varType) then
    begin
      addRefValue(slot, p^.varType);
      listAdd(managedAddrs, irBox(slot));
      listAdd(managedTypes, p^.varType);
    end;
    refreshDynCopy(p);
  end;
  { initialized variables (objfpc) get their initial values on each call }
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    v := PDecl(listGet(r^.body^.decls, i));
    if (v^.kind = dkVar) and v^.isInitVar then
      irStore(constantFor(v^.init, v^.initValue, v^.varType, memType(v^.varType)),
              varAddress(v));
  end;
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    v := PDecl(listGet(r^.body^.decls, i));
    if (v^.kind = dkVar) and ((v^.init = nil) or v^.isInitVar) and
       (v^.absTarget = nil) and not v^.cgSliceLocal and isManaged(v^.varType) and
       not hasBlockLifetime(v) and { with its block: see emitSequenceFrom }
       not (v^.isCarrier and containsManagementOp(v^.varType)) then
    begin
      listAdd(managedAddrs, irBox(varAddress(v)));
      listAdd(managedTypes, v^.varType);
    end;
  end;
  managedResult := r^.isFunction and (r^.resultVar <> nil) and
                   isManaged(r^.resultVar^.varType);

  initFileVars(r^.body^.decls, false);
  if r^.cgJmpSlot >= 0 then
    emitSetJmpDispatch(r^.body, irStructGEP(frameT, curFrame, r^.cgJmpSlot, ''));
  { an exception leaving the routine releases them too (and the result):
    the body runs protected, in a block of its own. Whether it needs to is
    only known once it is emitted (can anything it calls raise?), so the
    block before it is finished afterwards. }
  raised := nil;
  beforeBody := nil;
  if (managedAddrs.count > 0) or managedResult or r^.usesManaged or
     (frameFini <> nil) then
  begin
    beforeBody := irInsertBlock;
    bodyB := irNewBlock('managed.body');
    irSetInsertPoint(bodyB);
  end;
  listClear(routineTemps);
  exitBlock := irNewBlock('exit');
  { the owned variables' objects are freed however the body ends, the last
    declared first: the body is the protected part of a try-finally }
  listInit(owned);
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    v := PDecl(listGet(r^.body^.decls, i));
    { (those declared among the statements: with their sequence) }
    if (v^.kind = dkVar) and v^.isOwned and not v^.isInlineVar then
      listAdd(owned, v);
  end;
  { (the preconditions first: an old() may depend on them) }
  emitContracts(r, false, false);
  emitOldValues(r);
  listInit(measureLoops); { (and the main program's are its own) }
  listInit(measureSlots);
  if (r^.asyncType = nil) and (r^.iterType = nil) then
    initRangeLocals(r);
  if owned.count = 0 then
  begin
    atRoutineTail := (r^.contracts.count = 0) and { (a check follows) }
                     r^.isFunction and (r^.asyncType = nil) and
                     (r^.iterType = nil) and (cleanups.count = 0) and
                     not hasNonLocalLabels(r^.body);
    visitStmt(r^.body^.body);
    atRoutineTail := false;
  end
  else
  begin
    tryFinallyBegin(ownedTry);
    visitStmt(r^.body^.body);
    tryFinallyMiddle(ownedTry);
    emitFreeOwned(owned, ownedTry.state);
    tryFinallyEnd(ownedTry);
  end;
  endRangeLocals;
  listFree(owned);
  irBr(exitBlock);
  { the postconditions, where every normal exit goes (an exception does
    not), before anything is released; before the block ahead of the body
    is finished, as they can raise }
  irSetInsertPoint(exitBlock);
  emitContracts(r, true, false);
  leave := irInsertBlock;
  if beforeBody <> nil then
  begin
    savedLoc := irDebugLoc;
    irSetInsertPoint(beforeBody);
    setDebugLoc(bodyLoc(r));
    { only when the landing has something to release: with nothing, it
      would only raise again, as the exception does without it (and the
      frame costs a setjmp on every call) }
    if ((managedAddrs.count > 0) or managedResult or (routineTemps.count > 0) or
        (frameFini <> nil)) and irMayRaise then
    begin
      { what the landing releases. The temporaries here too, even if
        pinned where they are made: it must be before every setjmp of the
        body, or LLVM may take what a try stores in one for lost when it
        catches an exception, and not release it }
      if not pinTemps and (frameT <> nil) then
        pinInMemory(curFrame);
      for i := 0 to routineTemps.count - 1 do
      begin
        pinInMemory(PTVBox(listGet(routineTemps, i))^);
        if PTVBox(listGet(routineTemps, i))^.live <> nil then
          pinInMemory(PTVBox(PTVBox(listGet(routineTemps, i))^.live)^);
      end;
      raised := irNewBlock('managed.raise');
      excFrame := emitProtectIn(raised, bodyB, '');
    end
    else
      irBr(bodyB);
    irSetDebugLoc(savedLoc);
  end;
  irSetInsertPoint(leave);
  if raised <> nil then
    excCall1('__pas_exc_pop', excFrame);
  finalizeAll;
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    v := PDecl(listGet(r^.body^.decls, i));
    if (v^.kind = dkVar) and (v^.absTarget = nil) and not v^.cgSliceLocal then
      emitFileLifetime(varAddress(v), v^.varType, false, irNull);
  end;
  if raised <> nil then
  begin
    retB := irInsertBlock;
    irSetInsertPoint(raised);
    finalizeAll;
    if managedResult then
      finalizeValue(varAddress(r^.resultVar), r^.resultVar^.varType);
    releaseFrame;
    excCall1('__pas_reraise', excFrame);
    irUnreachable;
    irSetInsertPoint(retB);
  end;
  listClear(routineTemps);
  if r^.isFunction and not resultByPointer then
  begin
    res := r^.resultVar;
    slot := varSlot(res);
    ret := loadScalar(slot, res^.varType, 'result');
    releaseFrame;
    irRet(ret);
  end
  else
  begin
    releaseFrame;
    irRetVoid;
  end;
  if not irMayRaise then
    irSetNoRaise(f);
  for i := 0 to r^.params.count - 1 do
  begin
    p := PDecl(listGet(r^.params, i));
    p^.cgBorrowedAnsi := false;
    p^.cgSliceParam := false;
    p^.cgSlicePtr := nil;
    p^.cgSliceLen := nil;
  end;
  for i := 0 to r^.body^.decls.count - 1 do
  begin
    v := PDecl(listGet(r^.body^.decls, i));
    v^.cgSliceLocal := false;
    v^.cgSlicePtr := nil;
    v^.cgSliceLen := nil;
  end;
  dropDynCopies(r, locals);
  pinTemps := true;
  irEliding := nil;
end;

{ Has t values that are not of its type, or parts that have? (A subrange or an
  enumeration has: see partial in pcverify.pas. So has a string[n], whose length
  can be above n.) }
function canBeOutside(t: PType): boolean;
var
  i: longint;
begin
  canBeOutside := false;
  case t^.kind of
    tyRecord:
      for i := 0 to t^.allFields.count - 1 do
        if canBeOutside(PDecl(listGet(t^.allFields, i))^.fieldType) then
          exit(true);
    tyArray: canBeOutside := canBeOutside(t^.elementType);
    tyOpenArray: canBeOutside := canBeOutside(t^.openElement);
    tySubrange, tyEnum: canBeOutside := true;
    tyShortString: canBeOutside := t^.maxLength < 255;
  else
  end;
end;

{ Checks that the variable of type t at addr (an open array: the slot of its
  descriptor) holds values of its type. }
procedure emitWithinType(const addr: TV; t: PType; const msg: string; loc: TLoc);
var
  i, elem, next, done, desc, data, n: TV;
  bd: TOrdinalBounds;
  pre, loopB, doneB: PIRBlock;
  phi: PIRInst;
  j: longint;
  fd: PDecl;
begin
  if not canBeOutside(t) then
    exit;
  case t^.kind of
    tyRecord:
      for j := 0 to t^.allFields.count - 1 do
      begin
        fd := PDecl(listGet(t^.allFields, j));
        if canBeOutside(fd^.fieldType) then
          emitWithinType(fieldAddress(addr, t, fd), fd^.fieldType, msg, loc);
      end;
    tyArray:
      begin
        bd := getOrdinalBounds(t^.indexType);
        pre := irInsertBlock;
        loopB := irNewBlock('within.loop');
        doneB := irNewBlock('within.done');
        irBr(loopB);
        irSetInsertPoint(loopB);
        i := irPhi(irI64, 'i', phi);
        irAddIncoming(phi, i64c(0), pre);
        elem := irGEP2(memType(t), addr, i64c(0), i, '');
        emitWithinType(elem, t^.elementType, msg, loc);
        next := irBin('add', i, i64c(1), '');
        irAddIncoming(phi, next, irInsertBlock);
        done := irICmp('eq', next, i64c(bd.hi - bd.lo + 1), '');
        irCondBr(done, doneB, loopB, false);
        irSetInsertPoint(doneB);
      end;
    tyOpenArray:
      begin
        desc := irLoad(irPtrT, addr, 'open');
        data := irLoad(irPtrT, desc, 'data');
        n := openCount(desc);
        pre := irInsertBlock;
        loopB := irNewBlock('within.loop');
        doneB := irNewBlock('within.done');
        irCondBr(irICmp('eq', n, i64c(0), ''), doneB, loopB, false);
        irSetInsertPoint(loopB);
        i := irPhi(irI64, 'i', phi);
        irAddIncoming(phi, i64c(0), pre);
        elem := irGEP1(memType(t^.openElement), data, i, true, '');
        emitWithinType(elem, t^.openElement, msg, loc);
        next := irBin('add', i, i64c(1), '');
        irAddIncoming(phi, next, irInsertBlock);
        done := irICmp('eq', next, n, '');
        irCondBr(done, doneB, loopB, false);
        irSetInsertPoint(doneB);
      end;
    tyShortString:
      emitRuntimeCheck(irICmp('ugt', irLoad(irI8, addr, 'len'),
                              i8c(t^.maxLength), ''), msg, loc);
  else
    bd := getOrdinalBounds(t);
    emitRuntimeCheck(outsideRange(toI64(loadScalar(addr, t, 'within'), t), bd.lo,
                                  bd.hi), msg, loc);
  end;
end;

{ r in the messages of its proof entry: M, or T.M. }
function entryName(r: PDecl): string;
begin
  entryName := nm(r^.ident.spelling);
  if (r^.methodKind <> mtNone) and (r^.ownerClass <> nil) then
    entryName := nm(r^.ownerClass^.declName) + '.' + nm(r^.ident.spelling);
end;

{ Checks the requires of r at its proof entry. The strings and the like that
  they make are released before the proved body is called, and when one fails
  (an exception that can be caught): see emitRoutineBody, which does the same. }
procedure emitEntryRequires(r: PDecl);
var
  mark, i: longint;
  before, bodyB, leave, raised, ok: PIRBlock;
  excFrame: TV;
  slot: PTVBox;
begin
  if r^.contracts.count = 0 then
    exit;
  mark := liveTemps.count;
  listClear(routineTemps);
  before := irInsertBlock;
  bodyB := irNewBlock('managed.body');
  irSetInsertPoint(bodyB);
  emitContracts(r, false, true);
  leave := irInsertBlock;
  irSetInsertPoint(before);
  raised := nil;
  if (routineTemps.count > 0) and irMayRaise then
  begin
    for i := 0 to routineTemps.count - 1 do
    begin
      slot := PTVBox(listGet(routineTemps, i));
      pinInMemory(slot^);
      if slot^.live <> nil then
        pinInMemory(PTVBox(slot^.live)^);
    end;
    raised := irNewBlock('managed.raise');
    excFrame := emitProtectIn(raised, bodyB, '');
  end
  else
    irBr(bodyB);
  irSetInsertPoint(leave);
  if raised <> nil then
    excCall1('__pas_exc_pop', excFrame);
  for i := 0 to routineTemps.count - 1 do
    clearTemp(PTVBox(listGet(routineTemps, i))^);
  if raised <> nil then
  begin
    ok := irInsertBlock;
    irSetInsertPoint(raised);
    for i := 0 to routineTemps.count - 1 do
      clearTemp(PTVBox(listGet(routineTemps, i))^);
    excCall1('__pas_reraise', excFrame);
    irUnreachable;
    irSetInsertPoint(ok);
  end;
  listClear(routineTemps);
  while liveTemps.count > mark do
    listPop(liveTemps);
end;

type
  { What a proved routine is given by reference: a parameter, or a typed
    constant that it reads. }
  PEntryMemory = ^TEntryMemory;
  TEntryMemory = record
    decl: PDecl;
    what: string;
    start, end_: TV;
    isVar, mayBeEmpty: boolean;
  end;

{ What a method loads from its object is loaded only if there is one: one that is
  called on nil goes on up to where it uses a field. objectBegin starts that
  part; objectEnd ends it, and gives v, or nil. }
procedure objectBegin(const obj: TV; var before, next: PIRBlock);
var
  some: PIRBlock;
begin
  before := irInsertBlock;
  some := irNewBlock('object');
  next := irNewBlock('object.end');
  irCondBr(irICmp('eq', obj, irNull, ''), next, some, false);
  irSetInsertPoint(some);
end;

function objectEnd(const v: TV; before, next: PIRBlock): TV;
var
  from: PIRBlock;
  phi: PIRInst;
begin
  from := irInsertBlock;
  irBr(next);
  irSetInsertPoint(next);
  objectEnd := irPhi(irPtrT, '', phi);
  irAddIncoming(phi, irNull, before);
  irAddIncoming(phi, v, from);
end;

{ The characters of the ansistrings that a proved routine is given, of those in
  the fields that a method names, and of the typed constants that it reads, are
  memory of their own. A const string is not
  a copy: it must not change while the routine runs, so
  - no var parameter may be in them (F(s, s[1]));
  - no var string may be the only one to hold them (F(s, s)). A store to a
    string that has other references makes a copy first, so two strings can
    share characters as long as one that no var parameter is does too.
  (The routine itself holds a string by value: the first is all that matters.)
  A field that the method changes is as a var parameter here; one that it only
  reads holds its characters, as a typed constant does.
  refs: of PEntryMemory. }
procedure emitEntryTexts(r: PDecl; const refs: TPtrList);
const
  why = ': its checks were removed for separate ones';
var
  i, j, vars, varTexts: longint;
  p: PDecl;
  name, msg: string;
  before, after, both, same, one, near: TV;
  texts: TPtrList; { of PEntryMemory }
  e: PEncoded;
  t, x: PEntryMemory;
  first, given: boolean;
  self_, start: TV;
  from, next: PIRBlock;

  procedure addChars(v: PDecl; const what: string; const start: TV;
                     isVar: boolean);
  var
    m: PEntryMemory;
    n: TV;
  begin
    new(m);
    m^.decl := v;
    m^.what := what;
    m^.start := start;
    n := call1(classRuntime('__pas_astr_length', 'i32', 'ptr'), m^.start, '');
    n := irCast('sext', n, irI64, '');
    m^.end_ := irGEP1(irI8, m^.start, n, true, 'end');
    m^.isVar := isVar;
    m^.mayBeEmpty := true;
    listAdd(texts, m);
  end;

  procedure add(v: PDecl; const what: string);
  begin
    addChars(v, what, irLoad(irPtrT, varAddress(v), 'chars'),
             v^.varKind = vkVarParam);
  end;

  { Stops if near, and the characters at start have at most limit
    references. }
  procedure few(const near, start, limit: TV; const msg: string);
  var
    shared, next: PIRBlock;
    count: TV;
  begin
    shared := irNewBlock('shared');
    next := irNewBlock('shared.end');
    irCondBr(near, shared, next, false);
    irSetInsertPoint(shared);
    { (a constant's are -1: always copied) }
    count := irLoad(irI64, irGEP1(irI8, start, i64c(-16), true, ''), 'refs');
    emitRuntimeCheck(irICmp('ule', count, limit, ''), msg, r^.loc);
    irBr(next);
    irSetInsertPoint(next);
  end;

begin
  vars := 0;
  varTexts := 0;
  given := false; { (something that a field can be) }
  for i := 0 to r^.params.count - 1 do
  begin
    p := PDecl(listGet(r^.params, i));
    if isByRef(p) or (p^.varType^.kind = tyOpenArray) or
       ((p^.varKind = vkConstParam) and (p^.varType^.kind = tyAnsiString)) then
      given := true;
    if p^.varKind = vkVarParam then
    begin
      vars := vars + 1;
      if p^.varType^.kind = tyAnsiString then
        varTexts := varTexts + 1;
    end;
  end;
  e := PEncoded(r^.cgElide);
  if given then
    for i := 0 to e^.changes.count - 1 do
      if PDecl(listGet(e^.changes, i))^.fieldType^.kind = tyAnsiString then
        varTexts := varTexts + 1;
  if (vars = 0) and (varTexts = 0) then
    exit;
  name := entryName(r);
  listInit(texts);
  for i := 0 to r^.params.count - 1 do
  begin
    p := PDecl(listGet(r^.params, i));
    if p^.varType^.kind = tyAnsiString then
      add(p, 'parameter ''' + nm(p^.ident.spelling) + '''');
  end;
  for i := 0 to e^.constants.count - 1 do
  begin
    p := PDecl(listGet(e^.constants, i));
    if p^.varType^.kind = tyAnsiString then
      add(p, 'typed constant ''' + nm(p^.ident.spelling) + '''');
  end;
  for i := 0 to e^.fields.count - 1 do
  begin
    p := PDecl(listGet(e^.fields, i));
    if not given or (p^.fieldType^.kind <> tyAnsiString) then
      continue;
    self_ := irLoad(irPtrT, varAddress(r^.selfVar), 'self');
    objectBegin(self_, from, next);
    start := irLoad(irPtrT, fieldAddress(self_, r^.ownerClass, p), 'chars');
    start := objectEnd(start, from, next);
    addChars(nil, 'field ''' + nm(p^.ident.spelling) + '''', start,
             listHasPtr(e^.changes, p));
  end;
  for i := 0 to texts.count - 1 do
    for j := 0 to refs.count - 1 do
    begin
      t := PEntryMemory(listGet(texts, i));
      x := PEntryMemory(listGet(refs, j));
      if (x^.decl = nil) or (not x^.isVar and not t^.isVar) then
        continue; { (a field is in the object, which is in no string) }
      if x^.decl^.varType^.kind = tyAnsiString then
        continue;
      before := irICmp('ult', x^.start, t^.end_, '');
      after := irICmp('ult', t^.start, x^.end_, '');
      both := irBin('and', before, after, '');
      both := irBin('and', both, irICmp('ult', t^.start, t^.end_, ''), '');
      if x^.mayBeEmpty then
        both := irBin('and', both, irICmp('ult', x^.start, x^.end_, ''), '');
      msg := x^.what + ' of ' + name + ' overlaps ' + t^.what + why;
      if x^.isVar then
        emitRuntimeCheck(both, msg, r^.loc)
      else { (part of a string that t can share) }
        few(both, t^.start, i64c(varTexts), msg);
    end;
  if varTexts = 0 then
    exit;
  for i := 0 to texts.count - 1 do
  begin
    t := PEntryMemory(listGet(texts, i));
    if t^.decl = nil then
      continue; { (a typed constant or a field holds its characters itself) }
    if t^.decl^.varKind <> vkConstParam then
      continue;
    first := true; { same: how many var strings have them }
    for j := 0 to texts.count - 1 do
    begin
      x := PEntryMemory(listGet(texts, j));
      if not x^.isVar then
        continue;
      one := irCast('zext', irICmp('eq', t^.start, x^.start, ''), irI64, '');
      if first then
        same := one
      else
        same := irBin('add', same, one, '');
      first := false;
    end;
    near := irICmp('ne', same, i64c(0), '');
    near := irBin('and', near, irICmp('ult', t^.start, t^.end_, ''), '');
    if vars > 0 then
      msg := 'var parameter'
    else
      msg := 'field that it changes';
    few(near, t^.start, same,
        t^.what + ' of ' + name + ' overlaps a ' + msg + why);
  end;
end;

{ The entry of a proved routine, for code that is not proved: checks what the
  proof takes for granted (elidability in pcverify.pas says of which routines
  all of it can be), then calls the proved body:
  - parameters, and the typed constants read, hold values of their types;
  - the requires hold;
  - a var parameter overlaps no other by reference, nor a typed constant;
  - nor the characters of a string (emitEntryTexts);
  - the fields that a method names hold values of their types too, and are none of
    its parameters, nor are the elements of a dynamic array. }
procedure emitProofEntry(r: PDecl);
var
  f, g: PIRFunc;
  i, j, argNo, numParams, resultArg: longint;
  p: PDecl;
  t: PType;
  name, what: string;
  self_: TV;
  from, next: PIRBlock;
  outside: boolean;
  arg, slot, start, desc, data, n, before, after, both, res: TV;
  refs: TPtrList; { of PEntryMemory }
  inBody: TPtrList; { of PDecl: the parameters in the frame of the body }
  e: PEncoded;
  x, y: PEntryMemory;
  args: TBuf;

  procedure add(d: PDecl; const what: string; const start, end_: TV;
                isVar, mayBeEmpty: boolean);
  var
    m: PEntryMemory;
  begin
    new(m);
    m^.decl := d;
    m^.what := what;
    m^.start := start;
    m^.end_ := end_;
    m^.isVar := isVar;
    m^.mayBeEmpty := mayBeEmpty;
    listAdd(refs, m);
  end;

begin
  f := fnOf(r);
  g := PIRFunc(r^.cgProved);
  curFn := f;
  resetAddrAligns;
  curRoutine := r;
  curSP := nil;
  curFrame := irNull;
  pinTemps := false;
  irBeginBody(f);
  irSetDebugLoc(nil);
  irSetInsertPoint(irNewBlock('entry'));
  name := entryName(r);
  listInit(refs);
  { the slots that the parameters have in the frame of the body (a string by
    value has one) are not here }
  listInit(inBody);
  for i := 0 to r^.params.count - 1 do
  begin
    p := PDecl(listGet(r^.params, i));
    if p^.cgInFrame then
    begin
      listAdd(inBody, p);
      p^.cgInFrame := false;
    end;
  end;
  argNo := 0;
  if needsLink(r) then
    argNo := 1;
  resultArg := -1;
  if r^.isFunction and returnsByPointer(r^.resultType) then
  begin
    resultArg := argNo;
    argNo := argNo + 1;
  end;
  self_ := irNull;
  if hasSelf(r) then
  begin
    self_ := irArg(f, argNo);
    argNo := argNo + 1;
    slot := irAlloca(irPtrT, 'self.addr');
    r^.selfVar^.cgLocal := irBox(slot);
    irStore(self_, slot);
  end;
  for i := 0 to r^.params.count - 1 do
  begin
    p := PDecl(listGet(r^.params, i));
    arg := irArg(f, argNo + i);
    if not isByRef(p) and isStructured(p^.varType) and
       (p^.varType^.kind <> tyOpenArray) then
    begin
      p^.cgLocal := irBox(arg); { (only read here: the body makes its copy) }
      if (p^.varType^.kind = tyShortString) and canBeOutside(p^.varType) then
      begin { (cut to fit, as that is) }
        slot := irAlloca(memType(p^.varType), nm(p^.ident.name) + '.addr');
        rtv3('__pas_str_assign', slot, i32c(p^.varType^.maxLength), arg);
        p^.cgLocal := irBox(slot);
      end;
      continue;
    end;
    if isByRef(p) then
      slot := irAlloca(irPtrT, nm(p^.ident.name) + '.addr')
    else
      slot := irAlloca(memType(p^.varType), nm(p^.ident.name) + '.addr');
    p^.cgLocal := irBox(slot);
    if isByRef(p) or (p^.varType^.kind = tyOpenArray) then
      irStore(arg, slot)
    else
      storeScalar(slot, arg, p^.varType);
  end;
  for i := 0 to r^.params.count - 1 do
  begin
    p := PDecl(listGet(r^.params, i));
    t := p^.varType;
    what := 'parameter ''' + nm(p^.ident.spelling) + '''';
    emitWithinType(varAddress(p), t,
                   what + ' of ' + name + ' is outside its type', r^.loc);
    if t^.kind = tyOpenArray then
    begin
      if (p^.varKind <> vkVarParam) and (p^.varKind <> vkConstParam) then
        continue; { (copied) }
      desc := irLoad(irPtrT, varSlot(p), 'open');
      data := irLoad(irPtrT, desc, 'data');
      n := openCount(desc);
      add(p, what, data, irGEP1(memType(t^.openElement), data, n, true, 'end'),
          p^.varKind = vkVarParam, true);
    end
    else if isByRef(p) then
    begin
      start := varAddress(p);
      if (p^.varKind = vkConstParam) and (t^.kind = tyShortString) then
      begin
        { (the variable that was passed can be a shorter one: up to its length) }
        n := irCast('zext', irLoad(irI8, start, 'len'), irI64, '');
        n := irBin('add', n, i64c(1), '');
        n := irGEP1(irI8, start, n, true, 'end');
      end
      else
        n := irGEP1(memType(t), start, i64c(1), true, 'end');
      add(p, what, start, n, p^.varKind = vkVarParam, false);
    end;
  end;
  numParams := refs.count;
  e := PEncoded(r^.cgElide);
  for i := 0 to e^.constants.count - 1 do
  begin
    p := PDecl(listGet(e^.constants, i));
    t := p^.varType;
    what := 'typed constant ''' + nm(p^.ident.spelling) + '''';
    start := varAddress(p);
    emitWithinType(start, t, what + ', which ' + name +
                   ' reads, is outside its type', r^.loc);
    add(p, what, start, irGEP1(memType(t), start, i64c(1), true, 'end'), false,
        false);
  end;
  outside := false;
  for i := 0 to e^.fields.count - 1 do
    if canBeOutside(PDecl(listGet(e^.fields, i))^.fieldType) then
      outside := true;
  if outside then
  begin
    objectBegin(self_, from, next);
    for i := 0 to e^.fields.count - 1 do
    begin
      p := PDecl(listGet(e^.fields, i));
      emitWithinType(fieldAddress(self_, r^.ownerClass, p), p^.fieldType,
                     'field ''' + nm(p^.ident.spelling) + ''' of ' + name +
                     ' is outside its type', r^.loc);
    end;
    irBr(next);
    irSetInsertPoint(next);
  end;
  if numParams > 0 then
    for i := 0 to e^.fields.count - 1 do
    begin
      p := PDecl(listGet(e^.fields, i));
      t := p^.fieldType;
      what := 'field ''' + nm(p^.ident.spelling) + '''';
      start := fieldAddress(self_, r^.ownerClass, p);
      add(nil, what, start, irGEP1(memType(t), start, i64c(1), true, 'end'),
          listHasPtr(e^.changes, p), false);
      if t^.kind <> tyDynArray then
        continue;
      objectBegin(self_, from, next);
      data := objectEnd(irLoad(irPtrT, start, 'data'), from, next);
      n := call1(classRuntime('__pas_dyn_length', 'i64', 'ptr'), data, '');
      add(nil, what, data, irGEP1(memType(t^.dynElement), data, n, true, 'end'),
          false, true);
    end;
  for i := 0 to numParams - 1 do
    for j := i + 1 to refs.count - 1 do
    begin
      x := PEntryMemory(listGet(refs, i));
      y := PEntryMemory(listGet(refs, j));
      if not x^.isVar and not y^.isVar then
        continue;
      before := irICmp('ult', x^.start, y^.end_, '');
      after := irICmp('ult', y^.start, x^.end_, '');
      both := irBin('and', before, after, '');
      if x^.mayBeEmpty then
        both := irBin('and', both, irICmp('ult', x^.start, x^.end_, ''), '');
      if y^.mayBeEmpty then
        both := irBin('and', both, irICmp('ult', y^.start, y^.end_, ''), '');
      emitRuntimeCheck(both, x^.what + ' of ' + name + ' overlaps ' + y^.what +
                       ': its checks were removed for separate ones', r^.loc);
    end;
  emitEntryTexts(r, refs);
  emitEntryRequires(r);
  for i := 0 to inBody.count - 1 do
    PDecl(listGet(inBody, i))^.cgInFrame := true;
  bufInit(args);
  for i := 0 to f^.params.count - 1 do
    if i = resultArg then
      irArgsAddAttr(args, irArg(f, i), resultCallAttr(r^.resultType))
    else
      irArgsAdd(args, irArg(f, i));
  res := irCall(g, args, '');
  bufFree(args);
  if f^.ret^.kind = ikVoid then
    irRetVoid
  else
    irRet(res);
  pinTemps := true;
end;

procedure emitRoutineBody(r: PDecl);
begin
  emitRoutineBodyMask(r, 0, nil);
  if r^.cgProved <> nil then
    emitProofEntry(r);
end;

{ --- Separate units (S11) --- }

{ The external symbols of unit u's interface variables and routines:
  pas.<unit>$<name>; imported: u was compiled separately (declared only). }
procedure collectExports(u: PDecl; imported: boolean);
var
  i, j: longint;
  d, m: PDecl;
  c: PType;
  prefix: string;
  decls: TPtrList;
begin
  decls := withNested(u^.iface^.decls);
  for i := 0 to decls.count - 1 do
  begin
    d := PDecl(listGet(decls, i));
    c := definedClass(d);
    if c <> nil then
    begin
      { a class: its VMT and its methods }
      mapPut(exportedClasses, c^.id, c);
      prefix := 'pas.' + nm(u^.ident.name) + '$' + lowerStr(nm(c^.declName));
      d^.cgExport := intern(prefix + '$vmt');
      d^.cgImported := imported;
      for j := 0 to c^.classMembers.count - 1 do
      begin
        m := PDecl(listGet(c^.classMembers, j));
        { (a generic method: each module compiles the specializations it
          uses) }
        if (m^.kind = dkVar) or ((m^.kind = dkRoutine) and not m^.isAbstract and
                                 (m^.memberKey = nil)) then
        begin { a class variable or a method }
          m^.cgExport := intern(prefix + '.' + nm(m^.ident.name) + overloadSuffix(m));
          m^.cgImported := imported;
        end;
      end;
      continue;
    end;
    c := advancedRecord(d);
    if c <> nil then { an advanced record: its class variables and methods }
    begin
      prefix := 'pas.' + nm(u^.ident.name) + '$' + lowerStr(nm(c^.declName));
      for j := 0 to c^.classMembers.count - 1 do
      begin
        m := PDecl(listGet(c^.classMembers, j));
        if (m^.kind = dkRoutine) or (m^.kind = dkVar) then
        begin
          m^.cgExport := intern(prefix + '.' + nm(m^.ident.name) + overloadSuffix(m));
          m^.cgImported := imported;
        end;
      end;
      continue;
    end;
    if definedInterface(d) <> nil then { an interface: its iid }
    begin
      d^.cgExport := intern('pas.' + nm(u^.ident.name) + '$' + nm(d^.ident.name) + '$iid');
      d^.cgImported := imported;
      continue;
    end;
    if ((d^.kind = dkVar) and not d^.varExternal) or
       ((d^.kind = dkRoutine) and not d^.isExternal and not d^.isGeneric) then
    begin
      d^.cgExport := intern('pas.' + nm(u^.ident.name) + '$' + nm(d^.ident.name) +
                            overloadSuffix(d));
      d^.cgImported := imported;
    end;
  end;
end;

function initName(u: PDecl): string;
begin
  initName := 'pas.' + nm(u^.ident.name) + '$$init';
end;

{ The start of a program or unit (decls, then more: its declarations): the
  class constructors of the classes and advanced records it declares
  (nested ones too), in declaration order; then its class destructors are
  registered with the runtime, which runs them at exit (last registered
  first: the program's, then the units' in reverse order, each one's in
  declaration order, as in Free Pascal). }
procedure emitClassInits(const decls, more: TPtrList);
var
  dtors, all: TPtrList;
  i, k: longint;
  d, r: PDecl;
  c: PType;
  ignored: TV;
begin
  listInit(dtors);
  for k := 0 to 1 do
  begin
    if k = 0 then
      all := withNested(decls)
    else
      all := withNested(more);
    for i := 0 to all.count - 1 do
    begin
      d := PDecl(listGet(all, i));
      c := definedClass(d);
      if c = nil then
        c := advancedRecord(d);
      if (c = nil) or d^.cgImported then
        continue;
      r := c^.classCtor;
      if (r <> nil) and (r^.cgFunc <> nil) then
        ignored := call1(fnOf(r), irNull, '');
      r := c^.classDtor;
      if (r <> nil) and (r^.cgFunc <> nil) then
        listAdd(dtors, r);
    end;
  end;
  for i := dtors.count - 1 downto 0 do
    ignored := call1(classRuntime('__pas_at_exit', 'void', 'ptr'),
                     irFuncRef(fnOf(PDecl(listGet(dtors, i)))), '');
end;

{ Calls the initialization functions of the separately compiled units that
  usesList names (those in units). }
procedure callUnitInits(const usesList, units: TPtrList);
var
  i, k: longint;
  u: PDecl;
  initFn: PIRFunc;
  noParams: TPtrList;
  ignored: TV;
begin
  for i := 0 to usesList.count - 1 do
    for k := 0 to units.count - 1 do
    begin
      u := PDecl(listGet(units, k));
      if u^.ident.name <> PIdent(listGet(usesList, i))^.name then
        continue;
      initFn := irFindFunction(initName(u));
      if initFn = nil then
      begin
        listInit(noParams);
        initFn := irDeclareFunction(initName(u), irVoidT, noParams, '', '');
      end;
      ignored := call0(initFn, '');
    end;
end;

{ --- The program --- }

procedure emitMainBody(prog: PDecl; const units: TPtrList; mainFn: PIRFunc);
var
  blk: PBlock;
  i: longint;
  u: PDecl;
  ignored, tp: TV;
  entry: PIRBlock;
  noParams, noDecls: TPtrList;
  needsPin: boolean;
  unitFinis, finalizations: TPtrList;
  programFini: PIRFunc;
begin
  blk := prog^.progBlock;
  { the global variables with Finalize operators, a function for each
    unit's and one for the program's }
  listInit(unitFinis);
  listInit(finalizations);
  if not separate then
    for i := 0 to units.count - 1 do
    begin
      u := PDecl(listGet(units, i));
      listAdd(unitFinis, emitGlobalsFini(u^.iface^.decls, u^.impl^.decls,
                                         'pas.globals.fini.' + nm(u^.ident.name)));
      listAdd(finalizations, emitFinalization(u));
    end;
  listInit(noDecls);
  programFini := emitGlobalsFini(blk^.decls, noDecls, 'pas.globals.fini');
  curFn := mainFn;
  resetAddrAligns;
  curRoutine := nil;
  curFrame := irNull;
  needsPin := hasNonLocalLabels(blk) or stmtHasTry(blk^.body);
  if not separate then
    for i := 0 to units.count - 1 do
    begin
      u := PDecl(listGet(units, i));
      if hasNonLocalLabels(u^.impl) or stmtHasTry(u^.impl^.body) then
        needsPin := true;
    end;
  pinTemps := needsPin;
  curSP := nil;
  if dbgOn then
  begin
    listInit(noParams);
    curSP := createSubprogram(mainFn, 'main', unitFile, lineOf(prog^.loc), nil, noParams, nil,
                              nil);
  end;
  irBeginBody(mainFn);
  irSetDebugLoc(nil);
  entry := irNewBlock('entry');
  irSetInsertPoint(entry);
  setDebugLoc(prog^.loc);
  ignored := call2(rtFn('__pas_init'), irArg(mainFn, 0), irArg(mainFn, 1), '');
  if mode <> lmISO then
  begin
    tp := irGlobal('__pas_tp_mode', 'external', irI32, irNull, false, false, true, 0);
    irStore(i32c(1), tp);
  end;
  if separate then { separately compiled units initialize themselves, and first
                     those that they use }
    callUnitInits(prog^.progUses, units)
  else
  begin
    { units: their files, then their initialization parts, in uses order }
    for i := 0 to units.count - 1 do
    begin
      u := PDecl(listGet(units, i));
      initFileVars(u^.iface^.decls, false);
      initFileVars(u^.impl^.decls, false);
    end;
    for i := 0 to units.count - 1 do
    begin
      u := PDecl(listGet(units, i));
      registerGlobalsFini(PIRFunc(listGet(unitFinis, i)));
      emitClassInits(u^.iface^.decls, u^.impl^.decls);
      if u^.impl^.body^.stmts.count > 0 then
      begin
        exitBlock := irNewBlock('unit.exit'); { (Exit leaves the unit's part) }
        visitStmt(u^.impl^.body);
        irBr(exitBlock);
        irSetInsertPoint(exitBlock);
      end;
      registerGlobalsFini(PIRFunc(listGet(finalizations, i)));
    end;
  end;
  initFileVars(blk^.decls, true);
  if hasMainJmpBuf then
    emitSetJmpDispatch(blk, mainJmpBuf);
  { registered last, so run first: after the program's class destructors }
  registerGlobalsFini(programFini);
  emitClassInits(blk^.decls, noDecls);
  exitBlock := irNewBlock('exit');
  visitStmt(blk^.body);
  irBr(exitBlock);
  irSetInsertPoint(exitBlock);
  ignored := call0(rtFn('__pas_fini'), '');
  irRet(i32c(0));
end;

procedure startModule(m: TLangMode; rangeChecksOn, overflowChecksOn: boolean;
                      const sourceName, triple, dataLayout: string);
var
  fields: TPtrList;
begin
  irSetFastMath(optFastMath);
  irSetTarget(optCPU, optFeatures);
  irSetSizeLevel(optSizeLevel);
  resetTBAA;
  mode := m;
  optRange := rangeChecksOn;
  optOverflow := overflowChecksOn;
  usesCheckedPointers := false;
  curRoutine := nil;
  pinFn := nil;
  pinTemps := true;
  mapInit(dynInfos);
  mapInit(typeInfos);
  listInit(asyncsToEmit);
  listInit(rangeLocals);
  listInit(realRangeLocals);
  listInit(immAnsiVars);
  listInit(dynTrackVars);
  listInit(dynGrows);
  listInit(checkedBases);
  activeBoundCount := 0;
  curForVar := nil;
  paSkipPlain := false;
  paSkipIndex := false;
  paSkipArrays := false;
  nextStart := 0;
  listInit(dynOpElems);
  listInit(dynOpFns);
  mapInit(stringConsts);
  mapInit(enumNameTables);
  mapInit(enumNumberTables);
  mapInit(addrAligns);
  addrAlignGen := 0;
  mapInit(ansiConsts);
  mapInit(errMsgs);
  mapInit(fileStrs);
  mapInit(locRecs);
  mapInit(classLayouts);
  mapInit(vmts);
  mapInit(iids);
  listInit(vmtsToDefine);
  listInit(allClasses);
  mapInit(exportedClasses);
  listInit(liveTemps);
  listInit(routineTemps);
  listInit(stringTemps);
  listInit(deferredInits);
  listInit(cleanupClasses);
  listInit(cleanupFns);
  listInit(routinesToEmit);
  listInit(sliceSpecs);
  listInit(thunksToEmit);
  listInit(loopBlocks);
  hasMainJmpBuf := false;
  cgTriple := triple;
  layoutBegin(sourceName, triple, dataLayout);
  { generous for every supported libc (glibc: 200-312 bytes, macOS: 192) }
  jmpBufT := irArray(64, irI64);
  { PasExcFrame (runtime/include/pascalrt.h): prev, object, where, address,
    jmp_buf }
  listInit(fields);
  listAdd(fields, irPtrT);
  listAdd(fields, irPtrT);
  listAdd(fields, irPtrT);
  listAdd(fields, irPtrT);
  listAdd(fields, jmpBufT);
  excFrameT := irStructLit(fields);
  listFree(fields);
  listInit(fields);
  listAdd(fields, irPtrT);
  listAdd(fields, irPtrT);
  listAdd(fields, irPtrT);
  ownedExcT := irStructLit(fields);
  listFree(fields);
  listInit(cleanups);
  listInit(handledFrames);
  declareRuntime;
end;

procedure startDebugInfo(debugInfo, optimized: boolean; const sourceName: string);
begin
  dbgOn := debugInfo;
  dbgOptimized := optimized;
  curSP := nil;
  if dbgOn then
    initDebugInfo(sourceName);
end;

{ A module with a checked pointer operation turns tracking on at startup;
  one with $heapstats on turns the heap counters on, before everything else
  (the order of CodeGen.cpp: appendToGlobalCtors, sorted by priority). }
procedure emitMemTrackingInit;
var
  noParams, fields, elems, one: TPtrList;
  enable, initFn: PIRFunc;
  entry: PIRBlock;
  entryType: PIRType;
  list: TV;
  heapOn, memOn: boolean;
  heapLevel: longint;
  heapFn, memFn: PIRFunc;
  n: longint;

  function makeCtor(const runtimeName, ctorName: string): PIRFunc;
  begin
    enable := classRuntime(runtimeName, 'void', '');
    initFn := irCreateFunction(ctorName, 'internal', irVoidT, noParams);
    curFn := initFn;
    resetAddrAligns;
    irBeginBody(initFn);
    irSetDebugLoc(nil);
    entry := irNewBlock('entry');
    irSetInsertPoint(entry);
    list := call0(enable, '');
    irRetVoid;
    makeCtor := initFn;
  end;

  procedure addEntry(prio: longint; f: PIRFunc);
  begin
    listFree(elems);
    listInit(elems);
    listAdd(elems, irBox(i32c(prio)));
    listAdd(elems, irBox(irFuncRef(f)));
    listAdd(elems, irBox(irNull));
    listAdd(one, irBox(irConstStruct(entryType, elems)));
  end;

begin
  heapLevel := heapStatsRequested;
  heapOn := heapLevel > 0;
  irUnwindTables := heapLevel = 3; { (to unwind through the program: the backtraces) }
  memOn := usesCheckedPointers;
  if not heapOn and not memOn then
    exit;
  listInit(noParams);
  heapFn := nil;
  memFn := nil;
  { declared first, as CodeGen.cpp does }
  if heapOn then
    if heapLevel = 3 then
      heapFn := makeCtor('__pas_heap_stats_debug', 'heapstats.init')
    else if heapLevel = 2 then
      heapFn := makeCtor('__pas_heap_stats_report', 'heapstats.init')
    else
      heapFn := makeCtor('__pas_heap_stats_on', 'heapstats.init');
  if memOn then
    memFn := makeCtor('__pas_memtracking_auto', 'memtracking.init');
  listInit(fields);
  listAdd(fields, irI32);
  listAdd(fields, irPtrT);
  listAdd(fields, irPtrT);
  entryType := irStructLit(fields);
  listInit(elems);
  listInit(one);
  n := 0;
  if heapOn then
  begin
    addEntry(0, heapFn);
    n := n + 1;
  end;
  if memOn then
  begin
    addEntry(65535, memFn);
    n := n + 1;
  end;
  list := irGlobal('llvm.global_ctors', 'appending', irArray(n, entryType),
                   irConstArray(irArray(n, entryType), one), false, false, false, 0);
  listFree(fields);
  listFree(elems);
  listFree(one);
end;

procedure generateUnitModule(u: PDecl; const deps: TPtrList; m: TLangMode;
                             rangeChecksOn, overflowChecksOn: boolean;
                             const sourceName, triple, dataLayout: string;
                             debugInfo, optimized, zeroInit, keepUnused: boolean;
                             var outText: TBuf);
var
  i: longint;
  d: PDecl;
  noParams: TPtrList;
  initFn, globalsFini, finalization_: PIRFunc;
  entry, first, again: PIRBlock;
  started: TV;
begin
  separate := true;
  optZeroInit := zeroInit;
  optOptimize := optimized;
  progDecl := nil;
  startModule(m, rangeChecksOn, overflowChecksOn, sourceName, triple, dataLayout);
  listInit(noParams);
  initFn := irCreateFunction(initName(u), '', irVoidT, noParams);
  startDebugInfo(debugInfo, optimized, sourceName);
  for i := 0 to deps.count - 1 do
    collectExports(PDecl(listGet(deps, i)), true);
  collectExports(u, false);
  for i := 0 to deps.count - 1 do
    emitGlobals(PDecl(listGet(deps, i))^.iface);
  emitGlobals(u^.iface);
  emitGlobals(u^.impl);
  for i := 0 to deps.count - 1 do
  begin
    d := PDecl(listGet(deps, i));
    dbgUnit := nm(d^.ident.spelling);
    declareRoutines(d^.iface);
  end;
  dbgUnit := nm(u^.ident.spelling);
  declareRoutines(u^.iface);
  declareRoutines(u^.impl);
  dbgUnit := '';
  finishStaticInits;
  defineVMTs;
  for i := 0 to routinesToEmit.count - 1 do
    emitRoutineBody(PDecl(listGet(routinesToEmit, i)));
  emitSliceSpecs;
  emitAsyncs;
  emitCleanups;
  globalsFini := emitGlobalsFini(u^.iface^.decls, u^.impl^.decls,
                                 'pas.globals.fini.' + nm(u^.ident.name));
  finalization_ := emitFinalization(u);

  { the initialization part: files, then the statements }
  curFn := initFn;
  resetAddrAligns;
  curRoutine := nil;
  curFrame := irNull;
  pinTemps := hasNonLocalLabels(u^.impl) or stmtHasTry(u^.impl^.body);
  curSP := nil;
  if dbgOn then
    curSP := createSubprogram(initFn, nm(u^.ident.spelling), unitFile, lineOf(u^.loc), nil,
                              noParams, nil, nil);
  irBeginBody(initFn);
  irSetDebugLoc(nil);
  entry := irNewBlock('entry');
  irSetInsertPoint(entry);
  setDebugLoc(u^.loc);
  { once; and first the units that it uses (external: mutable private state
    would keep the unit from being inlined) }
  started := irGlobal('pas.' + nm(u^.ident.name) + '$$started', '', irI8,
                      irConstInt(irI8, 0), false, false, false, 0);
  first := irNewBlock('first');
  again := irNewBlock('again');
  irCondBr(irICmp('eq', irLoad(irI8, started, ''), irConstInt(irI8, 0), ''), first, again,
           false);
  irSetInsertPoint(again);
  irRetVoid;
  irSetInsertPoint(first);
  irStore(irConstInt(irI8, 1), started);
  callUnitInits(u^.ifaceUses, deps);
  callUnitInits(u^.implUses, deps);
  initFileVars(u^.iface^.decls, false);
  initFileVars(u^.impl^.decls, false);
  registerGlobalsFini(globalsFini);
  emitClassInits(u^.iface^.decls, u^.impl^.decls);
  exitBlock := irNewBlock('exit');
  if u^.impl^.body <> nil then
    visitStmt(u^.impl^.body);
  irBr(exitBlock);
  irSetInsertPoint(exitBlock);
  registerGlobalsFini(finalization_);
  irRetVoid;
  emitAsyncs; { (made by calls in the init) }
  emitDynOps;
  emitCThunks;
  emitMemTrackingInit;
  if dbgOn then
    finalizeDebugInfo;
  if not keepUnused then
    irRemoveUnreachable;
  irWriteModule(outText);
end;

procedure generateModule(prog: PDecl; const units: TPtrList; m: TLangMode;
                         rangeChecksOn, overflowChecksOn: boolean;
                         const sourceName, triple, dataLayout: string;
                         debugInfo, optimized, separateUnits, zeroInit,
                         keepUnused: boolean;
                         var outText: TBuf);
var
  i: longint;
  u: PDecl;
  fields: TPtrList;
  mainFn: PIRFunc;
begin
  separate := separateUnits;
  optZeroInit := zeroInit;
  optOptimize := optimized;
  progDecl := prog;
  startModule(m, rangeChecksOn, overflowChecksOn, sourceName, triple, dataLayout);
  listInit(fields);
  listAdd(fields, irI32);
  listAdd(fields, irPtrT);
  mainFn := irCreateFunction('main', '', irI32, fields);
  listFree(fields);
  irSetArgName(mainFn, 0, 'argc');
  irSetArgName(mainFn, 1, 'argv');
  startDebugInfo(debugInfo, optimized, sourceName);
  if separate then
    for i := 0 to units.count - 1 do
      collectExports(PDecl(listGet(units, i)), true);

  for i := 0 to units.count - 1 do
  begin
    u := PDecl(listGet(units, i));
    emitGlobals(u^.iface);
    if not separate then
      emitGlobals(u^.impl);
  end;
  emitGlobals(prog^.progBlock);
  if hasNonLocalLabels(prog^.progBlock) then
  begin
    { needed by gotos in routine bodies }
    mainJmpBuf := irGlobal('pas.jmpbuf', 'internal', jmpBufT, irZero(jmpBufT), false,
                           false, false, 16);
    hasMainJmpBuf := true;
  end;
  for i := 0 to units.count - 1 do
  begin
    u := PDecl(listGet(units, i));
    dbgUnit := nm(u^.ident.spelling);
    declareRoutines(u^.iface);
    if not separate then
      declareRoutines(u^.impl);
  end;
  dbgUnit := '';
  declareRoutines(prog^.progBlock);
  finishStaticInits;
  defineVMTs;
  for i := 0 to routinesToEmit.count - 1 do
    emitRoutineBody(PDecl(listGet(routinesToEmit, i)));
  emitSliceSpecs;
  emitAsyncs;
  emitCleanups;
  emitMainBody(prog, units, mainFn);
  emitAsyncs; { (made by calls in main) }
  emitDynOps;
  emitCThunks;
  emitMemTrackingInit;
  if dbgOn then
    finalizeDebugInfo;
  if not keepUnused then
    irRemoveUnreachable;
  irWriteModule(outText);
end;
