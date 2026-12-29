{ --- asm blocks: a port of src/sema/SemaAsm.cpp ---
  asm ... end ['EAX', ...] becomes LLVM inline assembly: the names in the
  text are resolved, the registers the block changes are found, and the
  template is written. Code generation emits it; LLVM's assembler checks it. }

type
  { a register the text uses: the whole register, and its name there }
  PAsmUsed = ^TAsmUsed;
  TAsmUsed = record
    whole: PName;
    piece: PAsmPiece;
  end;
  { a variable or routine that is an operand of the block }
  PAsmArg = ^TAsmArg;
  TAsmArg = record
    decl: PDecl;
    part: int64; { a field of it, by its offset, on ARM64, where nothing can
                   be added to an operand; -1: its symbol }
    index: longint;
  end;
  { where a parameter, a variable or the result of a routine whose whole
    body is asm is: in a register, or (reg is '') at offset from the frame
    pointer }
  PAsmPlace = ^TAsmPlace;
  TAsmPlace = record
    decl: PDecl;
    reg: string;
    offset: int64;
    caller: boolean; { ARM64: from the end of the frame }
  end;
  { an asm block being translated }
  PAsmText = ^TAsmText;
  TAsmText = record
    arm: boolean;       { ARM64; else x86 }
    x32: boolean;       { 32-bit x86 }
    popBytes: int64;    { its bytes of parameters that the routine pops }
    apple: boolean;     { its symbols and its calling convention }
    intel, whole, noFrame: boolean;
    windows: boolean;   { the calling convention is Win64's }
    template: TBuf;     { LLVM's: a dollar is doubled }
    lines: TPtrList;    { of PAsmPiece }
    args, refs: TPtrList; { of PNode }
    kinds: TPtrList;    { of PAsmOperand }
    operands: TPtrList; { of PAsmArg: each variable once }
    labels: TPtrList;   { of PName: .Lname, @name, as asmLabelKey has them }
    used: TPtrList;     { of PAsmUsed, in the order they are met }
    { the whole registers it pushes and pops, those it stores in memory, and
      those an instruction has as its destination: a blank around each }
    pushed, popped, stored, changed: string;
    hidden: TPtrList;   { of PDecl: variables and constants whose names are
                          registers', reported }
    { the whole body of a routine: where its parameters, variables and
      result are (of PAsmPlace), and the arguments of the call before those
      that are symbols }
    places: TPtrList;
    frameSize: int64;
    resultNamed: boolean;
    firstSymbol: longint;
  end;
  { What a name in the text is: reported; a value; the block's memory operand
    index, value bytes into it; value bytes from the routine's frame pointer;
    the global variable of operand index, value bytes into it; the routine
    of operand index; a parameter in register reg }
  TAsmRefKind = (arNone, arConstant, arOperand, arSlot, arSymbol, arRoutine,
                 arRegister);
  TAsmRef = record
    kind: TAsmRefKind;
    value: int64;
    index: longint;
    reg: string;
    bytes: longint;   { a scalar's size (a register: of what it holds) }
    element: longint; { the same, or that of an array's elements }
    global_: boolean; { a variable that is not on the stack }
    caller: boolean;  { an arSlot of ARM64 from the end of the frame }
  end;

{ The whole register that name (lower case) is a part of; see
  x86WholeRegister. 32-bit x86's have x86-64's names there (eax: rax); see
  asmShown. }
function asmWhole(const a: TAsmText; const name: string): string;
begin
  if a.arm then
    asmWhole := armWholeRegister(name)
  else if a.x32 and not x86IsIn32(name) then
    asmWhole := ''
  else
    asmWhole := x86WholeRegister(name);
end;

function asmProcessor(const a: TAsmText): string;
begin
  if a.arm then
    asmProcessor := 'ARM64'
  else if a.x32 then
    asmProcessor := 'x86'
  else
    asmProcessor := 'x86-64';
end;

{ The name of the whole register whole }
function asmShown(const a: TAsmText; const whole: string): string;
begin
  if a.x32 and (copy(whole, 1, 1) = 'r') then
    asmShown := 'e' + copy(whole, 2, length(whole))
  else
    asmShown := whole;
end;

{ May a routine leave whole changed, and may a call change it? }
function asmMayChange(const a: TAsmText; const whole: string): boolean;
begin
  if a.arm then { (the frame has x30) }
    asmMayChange := armRoutineMayChange(whole) or ((whole = 'x30') and not a.noFrame)
  else if a.x32 then
    asmMayChange := (whole = 'rax') or (whole = 'rcx') or (whole = 'rdx') or
                    (copy(whole, 1, 1) <> 'r')
  else
    asmMayChange := x86RoutineMayChange(whole, a.windows);
end;

function asmPointerBytes(const a: TAsmText): longint;
begin
  if a.x32 then
    asmPointerBytes := 4
  else
    asmPointerBytes := 8;
end;

procedure asmUse(var a: TAsmText; const whole: string; p: PAsmPiece);
var
  i: longint;
  u: PAsmUsed;
begin
  for i := 0 to a.used.count - 1 do
    if nameStr(PAsmUsed(listGet(a.used, i))^.whole) = whole then
      exit;
  u := PAsmUsed(arenaAlloc(sizeof(TAsmUsed)));
  u^.whole := intern(whole);
  u^.piece := p;
  listAdd(a.used, u);
end;

procedure asmNote(var list: string; const whole: string);
begin
  if not asmHasWord(list, whole) then
    list := list + ' ' + whole + ' ';
end;

procedure asmAddOperand(var a: TAsmText; n: PNode; kind: TAsmOperand);
var
  k: PAsmOperand;
begin
  listAdd(a.args, n);
  k := PAsmOperand(arenaAlloc(sizeof(TAsmOperand)));
  k^ := kind;
  listAdd(a.kinds, k);
end;

{ The number of variable or routine d (or part of it: TAsmArg.part) among the
  operands of the block; new: it is not one yet, and the next argument is it. }
function asmOperandOf(var a: TAsmText; d: PDecl; part: int64; var new_: boolean): longint;
var
  i: longint;
  p: PAsmArg;
begin
  new_ := false;
  for i := 0 to a.operands.count - 1 do
  begin
    p := PAsmArg(listGet(a.operands, i));
    if (p^.decl = d) and (p^.part = part) then
      exit(p^.index);
  end;
  new_ := true;
  p := PAsmArg(arenaAlloc(sizeof(TAsmArg)));
  p^.decl := d;
  p^.part := part;
  p^.index := a.args.count - a.firstSymbol;
  listAdd(a.operands, p);
  asmOperandOf := p^.index;
end;

{ The place of d, or nil }
function asmPlaceOf(const a: TAsmText; d: PDecl): PAsmPlace;
var
  i: longint;
begin
  for i := 0 to a.places.count - 1 do
    if PAsmPlace(listGet(a.places, i))^.decl = d then
      exit(PAsmPlace(listGet(a.places, i)));
  asmPlaceOf := nil;
end;

function asmNewPlace(var a: TAsmText; d: PDecl): PAsmPlace;
var
  p: PAsmPlace;
begin
  p := PAsmPlace(arenaAlloc(sizeof(TAsmPlace)));
  p^.decl := d;
  p^.caller := false;
  listAdd(a.places, p);
  asmNewPlace := p;
end;

{ A line of the template, from piece p }
procedure asmLine(var a: TAsmText; const text: string; p: PAsmPiece);
begin
  if a.template.len > 0 then
    bufAdd(a.template, #10#9);
  bufAdd(a.template, text);
  listAdd(a.lines, p);
end;

function asmNameStart(const w: string): boolean;
begin
  asmNameStart := (w <> '') and (w[1] in ['a'..'z', 'A'..'Z', '_']);
end;

{ The source of piece p }
function asmRange(p: PAsmPiece): TRange;
begin
  asmRange := makeRange(p^.loc, p^.loc + longint(p^.text^.len));
end;

{ Is p a label: .Lname (l in any case) or @name? }
function asmIsLabelName(const w: string): boolean;
begin
  asmIsLabelName := (lowerStr(copy(w, 1, 2)) = '.l') or (copy(w, 1, 1) = '@');
end;

{ A label as TAsmText.labels has it: @Name in any case, .LName as written }
function asmLabelKey(const w: string): string;
begin
  if w[1] = '@' then
    asmLabelKey := lowerStr(w)
  else
    asmLabelKey := w;
end;

{ The assembler's name of label w, which each copy of the block has of its
  own }
function asmLabelSymbol(const w: string): string;
var
  s, name: string;
begin
  s := '${:private}asm';
  name := asmLabelKey(w);
  while (name <> '') and (name[1] = '@') do
  begin
    s := s + 'at';
    name := copy(name, 2, length(name));
  end;
  if lowerStr(copy(name, 1, 2)) = '.l' then
    name := copy(name, 3, length(name));
  asmLabelSymbol := s + '_' + name + '_${:uid}';
end;

{ The name of the register of parameter r in an instruction that works on
  bytes bytes (0: unknown). C's callers extend a smaller one to 32 bits, and
  Free Pascal calls it by that register: mov eax, B. }
function asmParameter(const r: TAsmRef; bytes: longint): string;
begin
  if (r.bytes < 4) and (bytes = 4) then
    asmParameter := x86PartOf(r.reg, 4)
  else
    asmParameter := x86PartOf(r.reg, r.bytes);
end;

{ The digits s of a number in base radix, as the 64 bits of v }
function asmDigits(const s: string; radix: longint; var v: int64): boolean;
var
  i, d: longint;
  value: int64;
begin
  asmDigits := false;
  if s = '' then
    exit;
  value := 0;
  for i := 1 to length(s) do
  begin
    case s[i] of
      '0'..'9': d := ord(s[i]) - ord('0');
      'a'..'f': d := ord(s[i]) - ord('a') + 10;
      'A'..'F': d := ord(s[i]) - ord('A') + 10;
    else
      exit;
    end;
    if d >= radix then
      exit;
    if uCompare(value, uDiv(-1 - int64(d), radix)) > 0 then { (more than 64 bits) }
      exit;
    {$Q-}
    value := value * radix + d;
    {$Q+}
  end;
  v := value;
  asmDigits := true;
end;

{ A number as the assembler has it (AT&T): 12, 0x1F, 0b101, 017 }
function asmAttNumber(const w: string; var v: int64): boolean;
var
  p: string;
begin
  p := lowerStr(copy(w, 1, 2));
  if p = '0x' then
    asmAttNumber := asmDigits(copy(w, 3, length(w)), 16, v)
  else if p = '0b' then
    asmAttNumber := asmDigits(copy(w, 3, length(w)), 2, v)
  else if copy(w, 1, 2) = '0o' then
    asmAttNumber := asmDigits(copy(w, 3, length(w)), 8, v)
  else if (length(p) = 2) and (p[1] = '0') and (p[2] in ['0'..'9']) then
    asmAttNumber := asmDigits(copy(w, 2, length(w)), 8, v)
  else
    asmAttNumber := asmDigits(w, 10, v);
end;

{ The number w of an operand in Intel's syntax: 12, 0x1F, $1F (w without the
  dollar and hex), 1Fh, 101b }
function asmIntelNumber(const w: string; hex: boolean; var v: int64): boolean;
var
  s: string;
  radix, i: longint;
  bits: boolean;
begin
  s := lowerStr(w);
  radix := 10;
  if hex then
    radix := 16
  else if copy(s, 1, 2) = '0x' then
  begin
    s := copy(s, 3, length(s));
    radix := 16;
  end
  else if (s <> '') and (s[length(s)] = 'h') then
  begin
    s := copy(s, 1, length(s) - 1);
    radix := 16;
  end
  else if (length(s) > 1) and (s[1] = '%') then
  begin
    s := copy(s, 2, length(s));
    radix := 2;
  end
  else if (length(s) > 1) and (s[length(s)] = 'b') then
  begin
    bits := true;
    for i := 1 to length(s) - 1 do
      if not (s[i] in ['0', '1']) then
        bits := false;
    if bits then
    begin
      s := copy(s, 1, length(s) - 1);
      radix := 2;
    end;
  end;
  asmIntelNumber := asmDigits(s, radix, v);
end;

{ Name p of the text (text: without a leading dot), Name or Name.Field: a
  variable (written: the instruction writes it), a routine or a constant,
  which the offset of a type's field is too: TPoint.Y. symbol: the text wants
  the address of a global variable. }
procedure asmName(p: PAsmPiece; const text: string; written, symbol: boolean;
                  var a: TAsmText; var r: TAsmRef);
var
  id: TIdent;
  path: TPtrList; { of PName, as written }
  loc: TLoc;
  all: TRange;
  w: PWithContext;
  d: PDecl;
  n, at, f: PNode;
  t, varT, e: PType;
  c: TConstant;
  i, k: longint;
  offset, bytes, size, align, part: int64;
  own, isResult, loop, scalar, new_: boolean;
  kind: TAsmOperand;
  place: PAsmPlace;
  rest: string;

  procedure cannot(const what: string);
  begin
    ms(what);
    ma(' cannot be used in an asm block yet: ''' + text + '''');
    errR(loc, all);
  end;

  { (of type t) }
  procedure cannotType(const what: string; t: PType);
  begin
    ms(what);
    maT(t);
    ma(' cannot be used in an asm block yet: ''' + text + '''');
    errR(loc, all);
  end;

  { The offset of the fields path[1], ... from the start of a t, which
    becomes the last one's type }
  function fields(var t: PType; var offset: int64): boolean;
  var
    i: longint;
    fd: PDecl;
    size: int64;
  begin
    fields := false;
    offset := 0;
    for i := 1 to path.count - 1 do
    begin
      if (t^.kind <> tyRecord) or t^.isBitPackedRecord then
      begin
        if t^.kind = tyClass then
          cannot('a field of a class')
        else
          cannotType('a field of type ', t);
        exit;
      end;
      fd := findField(t, intern(lowerStr(nameStr(PName(listGet(path, i))))));
      if fd = nil then
      begin
        ms('no field named ''');
        maN(PName(listGet(path, i)));
        ma(''' in ');
        maT(t);
        errR(loc, all);
        exit;
      end;
      if constantSize(t, size) then { (lays the record out) }
        offset := offset + fd^.cgOffset;
      t := fd^.fieldType;
    end;
    fields := true;
  end;

  function isPlain(x: PType): boolean;
  begin
    isPlain := (x^.kind in [tyRecord, tyArray]) and not isManaged(x) and
               not containsOwned(x);
  end;

  function isScalar(x: PType): boolean;
  begin
    isScalar := isOrdinal(x) or (x^.kind in [tyReal, tyPointer]);
  end;

begin
  r.kind := arNone;
  r.value := 0;
  r.index := 0;
  r.reg := '';
  r.bytes := 0;
  r.element := 0;
  r.global_ := false;
  r.caller := false;
  listInit(path);
  rest := text;
  k := pos('.', rest);
  while k > 0 do
  begin
    listAdd(path, intern(copy(rest, 1, k - 1)));
    rest := copy(rest, k + 1, length(rest));
    k := pos('.', rest);
  end;
  listAdd(path, intern(rest));
  loc := p^.loc + longint(p^.text^.len) - length(text);
  all := makeRange(loc, loc + length(text));
  id.spelling := PName(listGet(path, 0));
  id.name := intern(lowerStr(nameStr(id.spelling)));
  id.loc := loc;
  w := nil;
  d := scopeLookup(cur, id.name, w);
  if d = nil then
  begin
    diagUndeclared(id);
    exit;
  end;
  if (w <> nil) or (d^.kind = dkField) then
  begin
    cannot('a field');
    exit;
  end;
  if d^.kind = dkType then
  begin
    t := d^.declType;
    if (path.count = 1) or (t = nil) or d^.tgGeneric then
      cannot('this name')
    else if fields(t, offset) then
    begin
      r.kind := arConstant;
      r.value := offset;
    end;
    exit;
  end;
  n := newNode(nkNameRef, loc, loc + longint(id.spelling^.len));
  n^.ref := id;
  if d^.kind = dkRoutine then
  begin
    if (path.count > 1) or (d^.methodKind <> mtNone) or (d^.parent <> nil) or
       d^.isGeneric or (d^.overloadIndex <> 0) or (d^.asyncType <> nil) or
       (d^.iterType <> nil) or d^.isLambda then
    begin
      if (path.count > 1) or (d^.overloadIndex <> 0) then
        cannot('this name')
      else
        cannot('such a routine');
      exit;
    end;
    if d^.isExternal then
    begin
      cannot('an external routine');
      exit;
    end;
    n^.refDecl := d;
    n^.typ := tyUntypedT;
    listAdd(a.refs, n);
    r.index := asmOperandOf(a, d, 0, new_);
    if new_ then
    begin
      at := newNode(nkAddrOf, all.b, all.e);
      at^.inner := n;
      check(at);
      asmAddOperand(a, at, aoRoutine);
    end;
    r.kind := arRoutine;
    exit;
  end;
  if d^.kind <> dkVar then
  begin
    if (d^.kind <> dkConst) or (path.count > 1) then
    begin
      if d^.kind = dkBuiltin then
        cannot('a built-in routine')
      else
        cannot('this name');
      exit;
    end;
    t := check(n);
    listAdd(a.refs, n);
    if isOrdinal(t) then
      if fold(n, c) then
      begin
        r.kind := arConstant;
        r.value := c.value.intVal;
        exit;
      end;
    if t^.kind <> tyError then
      cannot('a constant that is not an ordinal');
    exit;
  end;

  own := (d^.owner <> nil) and (d^.owner = curRoutine);
  r.global_ := (d^.owner = nil) or ((d^.init <> nil) and not d^.isInitVar);
  if not own and not r.global_ then
  begin
    cannot('a variable of an enclosing routine');
    exit;
  end;
  if symbol and not r.global_ then
  begin
    ms('''' + text + ''' is not a global variable: it has no address of its own ' +
       'in an asm block');
    errR(loc, all);
    exit;
  end;
  isResult := a.whole and (curRoutine <> nil) and (d = curRoutine^.resultVar);
  loop := false;
  for i := 0 to activeFors.count - 1 do
  begin
    f := PNode(listGet(activeFors, i));
    if f^.kind = nkForIn then
      f := f^.inVar
    else
      f := f^.forVar;
    if f^.refDecl = d then
      loop := true;
  end;
  if (d^.varKind = vkVarParam) or d^.isConstRef then
    kind := aoAddress
  else if (d^.varKind = vkConstParam) or d^.isReadOnly or loop then
    kind := aoCopy
  else
    kind := aoVariable;
  if isResult then { (the name can also be the function's) }
  begin
    n^.refDecl := d;
    t := d^.varType;
    n^.typ := t;
  end
  else
    t := checkAllowingUntyped(n);
  if t^.kind = tyError then
    exit;
  listAdd(a.refs, n);
  varT := t;
  if path.count > 1 then
  begin
    if kind = aoAddress then
    begin
      ms('''');
      maN(id.spelling);
      ma(''' is a variable''s address here: load it into a register and use the ' +
         'field from there');
      errR(loc, all);
      exit;
    end;
    if not fields(t, offset) then
      exit;
    r.value := offset;
  end;
  scalar := isScalar(t);
  bytes := 0;
  if kind = aoAddress then
    bytes := asmPointerBytes(a)
  else if not constantSize(t, bytes) then
    bytes := 0;
  if scalar or (kind = aoAddress) then
    r.bytes := longint(bytes);
  r.element := r.bytes;
  if (t^.kind = tyArray) and (r.bytes = 0) then
  begin
    e := t^.elementType;
    while e^.kind = tyArray do
      e := e^.elementType;
    if isScalar(e) then
      if constantSize(e, size) then
        r.element := longint(size);
  end;

  if a.whole or symbol then
  begin
    place := asmPlaceOf(a, d);
    if (place <> nil) and not isResult then
    begin
      if place^.reg <> '' then
      begin
        if path.count > 1 then
        begin
          cannot('a field of a parameter in a register');
          exit;
        end;
        r.kind := arRegister;
        r.reg := place^.reg;
        if r.bytes = 0 then
          r.bytes := asmPointerBytes(a);
        exit;
      end;
      if (r.bytes = 0) and (path.count = 1) and
         (d^.varKind in [vkValueParam, vkVarParam, vkConstParam]) then
      begin
        r.bytes := asmPointerBytes(a);
        r.element := r.bytes;
      end;
      if a.noFrame and (d^.varKind in [vkValueParam, vkVarParam, vkConstParam]) then
      begin
        ms('parameter ''' + text + ''' is on the stack: a ''nostackframe'' ' +
           'routine must find it from ');
        if a.arm then
          ma('SP')
        else if a.x32 then
          ma('ESP')
        else
          ma('RSP');
        errR(loc, all);
        exit;
      end;
      r.kind := arSlot;
      r.value := r.value + place^.offset;
      r.caller := place^.caller;
      exit;
    end;
    if not r.global_ then
    begin
      { (a parameter of a type that was reported) }
      if d^.varKind in [vkValueParam, vkVarParam, vkConstParam] then
        exit;
      if a.noFrame then
      begin
        if isResult then
          ms('a ''nostackframe'' routine leaves its result in a register: ''')
        else
          ms('a ''nostackframe'' routine has no variables of its own: ''');
        ma(text + '''');
        errR(loc, all);
        exit;
      end;
      if not scalar and not isPlain(varT) then
      begin
        cannotType('a variable of type ', t);
        exit;
      end;
      if (d^.absTarget <> nil) or d^.isInitVar then
      begin
        cannot('this variable');
        exit;
      end;
      if not constantSize(varT, size) then
        size := 8;
      if size < 1 then
        size := 1;
      if size >= 16 then
        align := 16
      else if size > 4 then
        align := 8
      else if size > 2 then
        align := 4
      else
        align := size;
      if place = nil then
      begin
        place := asmNewPlace(a, d);
        if a.arm then { (above x29 and x30, which are saved) }
        begin
          place^.offset := 16 + (a.frameSize + align - 1) div align * align;
          a.frameSize := place^.offset - 16 + size;
        end
        else
        begin
          a.frameSize := (a.frameSize + size + align - 1) div align * align;
          place^.offset := -a.frameSize;
        end;
      end;
      if isResult then
        a.resultNamed := true;
      r.kind := arSlot;
      r.value := r.value + place^.offset;
      exit;
    end;
    if d^.isThreadVar or d^.varExternal or (d^.absTarget <> nil) then
    begin
      cannot('this variable');
      exit;
    end;
  end;

  if not scalar and not ((kind = aoAddress) and (t^.kind = tyUntyped)) and
     not isPlain(varT) then
  begin
    cannotType('a variable of type ', t);
    exit;
  end;
  if (kind = aoCopy) and not isScalar(varT) then
  begin
    if d^.varKind in [vkValueParam, vkVarParam, vkConstParam] then
    begin
      cannotType('a constant parameter of type ', varT);
      exit;
    end;
    kind := aoFixed; { (a constant record: itself, not a copy) }
  end;
  if (kind <> aoVariable) and written then
  begin
    if kind = aoAddress then
    begin
      ms('''' + text + ''' is a variable''s address here: load it into a register ' +
         'and write through that');
      errR(loc, all);
    end
    else if loop then
      loop := checkNotForControlVar(n)
    else
      loop := checkModifiable(n);
    exit;
  end;
  if (kind = aoVariable) and not checkModifiable(n) then
    exit;
  if a.whole or symbol then
    kind := aoSymbol;
  at := n;
  part := 0;
  if kind = aoSymbol then
    part := -1
  else if a.arm and (path.count > 1) then { the field, as an operand }
  begin
    part := r.value;
    r.value := 0;
    for i := 1 to path.count - 1 do
    begin
      f := newNode(nkField, all.b, all.e);
      f^.base := at;
      f^.fieldName.spelling := PName(listGet(path, i));
      f^.fieldName.name := intern(lowerStr(nameStr(f^.fieldName.spelling)));
      f^.fieldName.loc := loc;
      at := f;
    end;
    check(at);
  end;
  r.index := asmOperandOf(a, d, part, new_);
  if new_ then
  begin
    markAliasedBase(n);
    asmAddOperand(a, at, kind);
  end;
  if a.whole or symbol then
    r.kind := arSymbol
  else
    r.kind := arOperand;
end;

{ The pieces of ps from first on, count of them }
function asmSlice(const ps: TPtrList; first, count: longint): TPtrList;
var
  l: TPtrList;
  i: longint;
begin
  listInit(l);
  for i := first to first + count - 1 do
    listAdd(l, listGet(ps, i));
  asmSlice := l;
end;

{ Piece i of ps; its text; is that t? }
function asmPiece(const ps: TPtrList; i: longint): PAsmPiece;
begin
  asmPiece := PAsmPiece(listGet(ps, i));
end;

function asmText_(const ps: TPtrList; i: longint): string;
begin
  asmText_ := nameStr(PAsmPiece(listGet(ps, i))^.text);
end;

function asmIs(const ps: TPtrList; i: longint; const t: string): boolean;
begin
  asmIs := (i >= 0) and (i < ps.count) and (asmText_(ps, i) = t);
end;

{ (in any case; t: lower case) }
function asmIsWord(const ps: TPtrList; i: longint; const t: string): boolean;
begin
  asmIsWord := (i >= 0) and (i < ps.count) and (lowerStr(asmText_(ps, i)) = t);
end;

{ sizeof(T) or type T at piece k of ps: the size, and k at its last piece }
function asmSizeOf(const ps: TPtrList; var k: longint; var size: int64): boolean;
var
  parens, ok: boolean;
  name: longint;
  p: PAsmPiece;
  id: TIdent;
  w: PWithContext;
  d: PDecl;
  t: PType;
begin
  asmSizeOf := false;
  parens := asmIs(ps, k + 1, '(');
  if parens then
    name := k + 2
  else
    name := k + 1;
  ok := (name < ps.count) and (not parens or asmIs(ps, name + 1, ')'));
  if ok then
    ok := asmNameStart(asmText_(ps, name));
  if not ok then
  begin
    ms('expected the name of a type or variable after ''');
    maN(asmPiece(ps, k)^.text);
    ma(''' in an asm block');
    err(asmPiece(ps, k)^.loc);
    exit;
  end;
  p := asmPiece(ps, name);
  id.name := intern(lowerStr(nameStr(p^.text)));
  id.spelling := p^.text;
  id.loc := p^.loc;
  w := nil;
  d := scopeLookup(cur, id.name, w);
  if d = nil then
  begin
    diagUndeclared(id);
    exit;
  end;
  t := nil;
  if (d^.kind = dkType) and not d^.tgGeneric then
    t := d^.declType
  else if d^.kind = dkVar then
    t := d^.varType;
  ok := (t <> nil);
  if ok then
    ok := t^.kind <> tyError;
  if ok then
    ok := constantSize(t, size);
  if not ok then
  begin
    ms('this name cannot be used in an asm block yet: ''');
    maN(p^.text);
    ma('''');
    errR(p^.loc, identRange(id));
    exit;
  end;
  k := name;
  if parens then
    k := k + 1;
  asmSizeOf := true;
end;

{ The code of the character that p is, or an error (''). }
function asmChar(p: PAsmPiece): string;
var
  w: string;
begin
  w := nameStr(p^.text);
  if length(w) = 3 then
    exit(intToStr(ord(w[2])));
  ms('expected one character between the quotes in an asm block (text goes ' +
     'between double quotes)');
  err(p^.loc);
  asmChar := '';
end;

{ The symbol of label p, or an error (''). }
function asmLabel(p: PAsmPiece; const a: TAsmText): string;
var
  w: string;
begin
  w := nameStr(p^.text);
  if containsPtr(a.labels, intern(asmLabelKey(w))) then
    exit(asmLabelSymbol(w));
  ms('label ''' + w + ''' is not defined in this asm block');
  err(p^.loc);
  asmLabel := '';
end;

{ Register p (name: lower case, without '%') is used by mnemonic. }
procedure asmRegister(const name: string; p: PAsmPiece; const mnemonic: string;
                      var a: TAsmText);
var
  whole: string;
begin
  whole := asmWhole(a, name);
  if (whole = '') or (whole = '-') then
    exit;
  if a.arm then
  begin
    asmUse(a, whole, p);
    exit;
  end;
  if copy(mnemonic, 1, 4) = 'push' then
    asmNote(a.pushed, whole)
  else if (copy(mnemonic, 1, 3) = 'pop') and (copy(mnemonic, 1, 6) <> 'popcnt') then
    asmNote(a.popped, whole);
  asmUse(a, whole, p);
end;

{ Warns, once in a block, that register p hides a variable or constant of the
  same name, unless it is the parameter that this register has. }
procedure asmHides(p: PAsmPiece; var a: TAsmText);
var
  name: string;
  w: PWithContext;
  d: PDecl;
  place: PAsmPlace;
begin
  name := lowerStr(nameStr(p^.text));
  w := nil;
  d := scopeLookup(cur, intern(name), w);
  if d = nil then
    exit;
  if not (d^.kind in [dkVar, dkConst]) then
    exit;
  place := asmPlaceOf(a, d);
  if place <> nil then
    if (place^.reg <> '') and (place^.reg = asmWhole(a, name)) then
      exit;
  if containsPtr(a.hidden, d) then
    exit;
  listAdd(a.hidden, d);
  ms('''');
  maN(p^.text);
  if d^.kind = dkVar then
    ma(''' is the register here, not the variable of that name')
  else
    ma(''' is the register here, not the constant of that name');
  diagReportBuf(sevWarning, p^.loc, msg, asmRange(p), noRange);
end;

{ Warns if mnemonic works on size bytes of memory at p, which has fewer. }
procedure asmCheckSize(p: PAsmPiece; const mnemonic: string; size: longint;
                       const r: TAsmRef);
begin
  if (r.bytes = 0) or (size <= r.bytes) then
    exit;
  ms('''' + mnemonic + ''' uses ' + intToStr(size) + ' bytes of memory, but ''');
  maN(p^.text);
  ma(''' has ' + intToStr(r.bytes));
  diagReportBuf(sevWarning, p^.loc, msg, asmRange(p), noRange);
end;

{ An error at p: what1, the text of p, what2 }
procedure asmBad(p: PAsmPiece; const what1, what2: string);
begin
  ms(what1);
  maN(p^.text);
  ma(what2);
  errR(p^.loc, asmRange(p));
end;

{ "+8", "-8" }
function asmSigned(v: int64): string;
begin
  if v < 0 then
    asmSigned := intToStr(v)
  else
    asmSigned := '+' + intToStr(v);
end;

{ The operands ps of an instruction (or directive) in AT&T syntax, as LLVM
  has them; false: reported. }
function attOperands(const ps: TPtrList; const mnemonic: string; directive: boolean;
                     var a: TAsmText; var line: string): boolean;
var
  constant_, afterWord, word_, start, whole: boolean;
  parens, k, j, next: longint;
  p: PAsmPiece;
  w, o, base: string;
  offset, v: int64;
  r: TAsmRef;
begin
  attOperands := false;
  line := '';
  constant_ := directive;
  afterWord := true;
  parens := 0;
  if ps.count > 1 then
    if (copy(asmText_(ps, 0), 1, 1) = '%') and asmIs(ps, ps.count - 1, ')') and
       (pos('mov', mnemonic) > 0) then
      asmNote(a.stored, x86WholeRegister(lowerStr(copy(asmText_(ps, 0), 2,
                                                       length(asmText_(ps, 0))))));
  k := 0;
  while k < ps.count do
  begin
    p := asmPiece(ps, k);
    w := nameStr(p^.text);
    next := k + 1;
    word_ := true;
    if w = '#' then
    begin
      ms('''#'' does not start a comment in an asm block: use ''//'' or ''{ }''');
      err(p^.loc);
      exit;
    end;
    if w = '{' then { an AVX-512 mask, broadcast or rounding }
    begin
      o := '';
      next := k;
      repeat
        w := lowerStr(asmText_(ps, next));
        o := o + w;
        if w[1] = '%' then
          asmRegister(copy(w, 2, length(w)), asmPiece(ps, next), mnemonic, a);
        next := next + 1;
      until (w = '}') or (next = ps.count);
      word_ := false;
      afterWord := false;
      if line = '' then
        line := ' ';
    end
    else if w = '$' then
    begin
      constant_ := true;
      o := '$$';
    end
    else if (w = ',') and (parens = 0) then
    begin
      constant_ := directive;
      o := ', ';
      word_ := false;
    end
    else if (w[1] = '%') and (length(w) > 1) then
    begin
      o := lowerStr(w);
      base := copy(o, 2, length(o));
      if a.x32 and (x86WholeRegister(base) <> '') and (asmWhole(a, base) = '') then
      begin
        asmBad(p, '''', ''' is not a register of 32-bit x86');
        exit;
      end;
      asmRegister(base, p, mnemonic, a);
      if ((k = 0) or asmIs(ps, k - 1, ',')) and
         ((k + 1 = ps.count) or asmIs(ps, k + 1, '{')) and
         x86ChangesRegister(mnemonic) then
        asmNote(a.changed, x86WholeRegister(copy(o, 2, length(o))));
    end
    else if w[1] = '''' then { 'c': its code }
    begin
      o := asmChar(p);
      if o = '' then
        exit;
    end
    else if w[1] = '"' then
    begin
      o := '';
      for j := 1 to length(w) do
        if w[j] = '$' then
          o := o + '$$'
        else
          o := o + w[j];
    end
    else if asmIsLabelName(w) then
    begin
      o := asmLabel(p, a);
      if o = '' then
        exit;
    end
    else if asmNameStart(w) then
    begin
      { N, N+8, N-8(%rip): a global as Free Pascal has it is N }
      offset := 0;
      start := (k = 0) or asmIs(ps, k - 1, ',') or asmIs(ps, k - 1, '*');
      if not start and (k > 1) and asmIs(ps, k - 1, '+') then
      begin
        o := asmText_(ps, k - 2);
        start := o[1] in ['0'..'9'];
      end;
      while not constant_ and (asmIs(ps, next, '+') or asmIs(ps, next, '-')) and
            (next + 1 < ps.count) do
      begin
        if not asmAttNumber(asmText_(ps, next + 1), v) then
          break;
        {$Q-}
        if asmIs(ps, next, '-') then
          offset := offset - v
        else
          offset := offset + v;
        {$Q+}
        next := next + 2;
      end;
      if asmIs(ps, next, '(') and asmIs(ps, next + 2, ')') then
        if lowerStr(asmText_(ps, next + 1)) = '%rip' then
          next := next + 3;
      whole := start and (parens = 0) and
               ((next = ps.count) or asmIs(ps, next, ',') or asmIs(ps, next, '{'));
      asmName(p, w, whole and (next = ps.count) and x86WritesLastOperand(mnemonic),
              false, a, r);
      base := intToStr(r.index);
      case r.kind of
        arNone:
          exit;
        arConstant:
          begin
            { (N(%rax): a constant is a displacement) }
            if not constant_ and not asmIs(ps, k + 1, '(') and
               not asmIs(ps, k + 1, '+') and not asmIs(ps, k + 1, '-') and
               not asmIs(ps, k - 1, '+') and not asmIs(ps, k - 1, '-') then
            begin
              asmBad(p, 'a constant needs ''$'' in an asm block: ''$', '''');
              exit;
            end;
            next := k + 1;
            o := intToStr(r.value);
          end;
        arRegister:
          begin
            if constant_ or (next <> k + 1) then
            begin
              asmBad(p, 'parameter ''', ''' is a register here');
              exit;
            end;
            o := '%' + asmParameter(r, x86OperandSize(mnemonic));
            if r.reg[1] <> 'x' then
              asmRegister(asmShown(a, r.reg), p, mnemonic, a);
          end;
        arRoutine:
          begin
            if constant_ or not whole or (next <> k + 1) then
            begin
              asmBad(p, 'a routine can only be called in an asm block: ''', '''');
              exit;
            end;
            o := '${' + base + ':c}';
          end;
      else
        if constant_ then
        begin
          asmBad(p, '''', ''' is a variable: only a constant can follow ''$'' in an ' +
                          'asm block');
          exit;
        end;
        if not whole then
        begin
          asmBad(p, 'variable ''', ''' must be a whole operand in an asm block');
          exit;
        end;
        if offset = 0 then
          asmCheckSize(p, mnemonic, x86OperandSize(mnemonic), r);
        {$Q-}
        offset := offset + r.value;
        {$Q+}
        if (r.kind = arSlot) and a.x32 then
          o := intToStr(offset) + '(%ebp)'
        else if r.kind = arSlot then
          o := intToStr(offset) + '(%rbp)'
        else if r.kind = arSymbol then
        begin
          o := '${' + base + ':c}';
          if offset <> 0 then
            o := o + asmSigned(offset);
          if not a.x32 then
            o := o + '(%rip)';
        end
        else
        begin
          o := '${' + base + '}';
          if offset <> 0 then
            o := intToStr(offset) + '+' + o;
        end;
      end;
    end
    else if w[1] in ['0'..'9'] then
      o := w
    else
    begin
      if w = '(' then
        parens := parens + 1
      else if w = ')' then
        parens := parens - 1;
      o := w;
      word_ := false;
    end;
    if afterWord and (word_ or (k = 0)) then
      line := line + ' ';
    line := line + o;
    afterWord := word_ and (w <> '$');
    k := next;
  end;
  attOperands := true;
end;

{ Is there a declaration of name (lower case) here? }
function asmIsDeclared(const name: string): boolean;
var
  w: PWithContext;
begin
  w := nil;
  asmIsDeclared := scopeLookup(cur, intern(name), w) <> nil;
end;

{ The operands ps of an instruction or directive of ARM64 }
function armOperands(const ps: TPtrList; const mnemonic: string; directive: boolean;
                     var a: TAsmText; var line: string): boolean;
var
  k, j, next, operand, changed, firstBytes, brackets: longint;
  p, q: PAsmPiece;
  w, l, n, o: string;
  offset: int64;
  word_, afterWord, address, low, page, last, wide, hex: boolean;
  r: TAsmRef;

  { Register reg (lower case) at p; address: inside brackets }
  procedure register_(const reg: string; p: PAsmPiece);
  begin
    asmRegister(reg, p, mnemonic, a);
    if address then
      exit;
    if operand < changed then
      asmNote(a.changed, asmWhole(a, reg));
    if copy(mnemonic, 1, 2) = 'st' then
      asmNote(a.stored, asmWhole(a, reg));
    if operand = 0 then
      firstBytes := armRegisterBytes(reg);
  end;

  { (v0.4s-v3.4s) has those between first and last too (after v31 comes v0) }
  procedure between(const first, last: string; p: PAsmPiece);
  var
    n, to_: int64;
  begin
    if (copy(first, 1, 1) <> 'v') or (copy(last, 1, 1) <> 'v') then
      exit;
    if not asmDigits(copy(first, 2, length(first)), 10, n) or
       not asmDigits(copy(last, 2, length(last)), 10, to_) or (n = to_) then
      exit;
    n := (n + 1) mod 32;
    while n <> to_ do
    begin
      register_('v' + intToStr(n), p);
      n := (n + 1) mod 32;
    end;
  end;

  { What follows a name: +8, @PAGE, @PAGEOFF }
  procedure suffix;
  var
    v: int64;
    more: boolean;
  begin
    more := true;
    while more do
    begin
      more := false;
      if (asmIs(ps, next, '+') or asmIs(ps, next, '-')) and (next + 1 < ps.count) then
        more := asmAttNumber(asmText_(ps, next + 1), v);
      if more then
      begin
        if asmIs(ps, next, '-') then
          offset := offset - v
        else
          offset := offset + v;
        next := next + 2;
      end
      else if asmIsWord(ps, next, '@page') or asmIsWord(ps, next, '@pageoff') then
      begin
        if asmIsWord(ps, next, '@page') then
          page := true
        else
          low := true;
        next := next + 1;
        more := true;
      end;
    end;
  end;

  { The address of symbol s, or the part of it that the text asks for }
  function symbol(const s: string): string;
  var
    t: string;
  begin
    t := s;
    if a.apple then
    begin
      if low then
        t := t + '@PAGEOFF'
      else if page then
        t := t + '@PAGE';
    end
    else if low then
      t := ':lo12:' + t;
    if offset <> 0 then
      t := t + asmSigned(offset);
    symbol := t;
  end;

begin
  armOperands := false;
  line := '';
  operand := 0;
  changed := armChangedRegisters(mnemonic);
  firstBytes := 0;
  brackets := 0;
  afterWord := false;
  address := false;
  k := 0;
  while k < ps.count do
  begin
    p := asmPiece(ps, k);
    w := nameStr(p^.text);
    l := lowerStr(w);
    o := '';
    word_ := true;
    { :lo12:Name, as ELF has what Mach-O calls Name@PAGEOFF }
    low := false;
    if (w = ':') and asmIsWord(ps, k + 1, 'lo12') and asmIs(ps, k + 2, ':') and
       (k + 3 < ps.count) then
      low := asmNameStart(asmText_(ps, k + 3)) or asmIsLabelName(asmText_(ps, k + 3));
    if low then
      k := k + 3;
    q := asmPiece(ps, k);
    n := nameStr(q^.text);
    page := false;
    next := k + 1;
    offset := 0;
    hex := (w = '$') and (k + 1 < ps.count);
    if hex then { $1F }
    begin
      o := lowerStr(asmText_(ps, k + 1));
      for j := 1 to length(o) do
        if not (o[j] in ['0'..'9', 'a'..'f']) then
          hex := false;
    end;
    if hex then
    begin
      o := '0x' + o;
      next := k + 2;
    end
    else if w[1] = '''' then { 'c': its code }
    begin
      o := asmChar(p);
      if o = '' then
        exit;
    end
    else if (w[1] = '"') and directive then
    begin
      o := '';
      for j := 1 to length(w) do
        if w[j] = '$' then
          o := o + '$$'
        else
          o := o + w[j];
    end
    else if asmIsLabelName(n) then
    begin
      o := asmLabel(q, a);
      if o = '' then
        exit;
      if not directive then
      begin
        suffix;
        if (mnemonic = 'adrp') and not low then
          page := true;
      end;
      o := symbol(o);
    end
    else if not low and (asmWhole(a, l) <> '') then
    begin
      o := l;
      asmHides(p, a);
      if (k > 1) and asmIs(ps, k - 1, '-') then
        between(asmWhole(a, lowerStr(asmText_(ps, k - 2))), asmWhole(a, l), p);
      register_(l, p);
    end
    else if not low and
            ((((operand > 1) or (brackets > 0)) and armIsShift(l)) or
             ((operand > 0) and (k + 1 = ps.count) and armIsCondition(l, mnemonic)) or
             (armHasOwnWords(mnemonic) and (brackets = 0) and asmNameStart(w)) or
             (asmIs(ps, k - 1, '/') and ((l = 'z') or (l = 'm')))) then
      o := l
    else if asmNameStart(n) then
    begin
      if x86WholeRegister(l) <> '' then
        if not asmIsDeclared(l) then
        begin
          asmBad(p, '''', ''' is a register of x86, and this program is built for ARM64');
          exit;
        end;
      if not directive then
        suffix;
      if (mnemonic = 'adrp') and not low then
        page := true;
      last := (brackets = 0) and asmIs(ps, k - 1, ',') and (next = ps.count);
      asmName(q, n, last and armWritesMemory(mnemonic), low or page, a, r);
      if directive and (r.kind <> arNone) and (r.kind <> arConstant) then
      begin
        asmBad(q, 'expected a constant in an asm block, not ''', '''');
        exit;
      end;
      case r.kind of
        arNone:
          exit;
        arConstant:
          begin
            next := k + 1;
            o := intToStr(r.value);
          end;
        arRegister:
          begin
            if next <> k + 1 then
            begin
              asmBad(q, 'parameter ''', ''' is a register here');
              exit;
            end;
            wide := (r.bytes = 8) or (address and asmIs(ps, k - 1, '['));
            if (r.reg[1] = 'v') and wide then
              o := 'd'
            else if r.reg[1] = 'v' then
              o := 's'
            else if wide then
              o := 'x'
            else
              o := 'w';
            o := o + copy(r.reg, 2, length(r.reg));
            register_(o, q);
          end;
        arRoutine:
          begin
            offset := offset + r.value;
            o := symbol('${' + intToStr(r.index) + '}');
          end;
        arSymbol:
          begin
            if not low and not page then
            begin
              ms('''' + n + ''' is a global variable: load its address first, with ' +
                 'adrp and ' + n + '@PAGE and with add and ' + n + '@PAGEOFF');
              errR(q^.loc, asmRange(q));
              exit;
            end;
            offset := offset + r.value;
            o := symbol('${' + intToStr(r.index) + '}');
          end;
      else
        if not last or not armHasMemory(mnemonic) then
        begin
          asmBad(q, '''', ''' is in memory: only a load or a store can have it, as ' +
                          'its last operand');
          exit;
        end;
        if (offset <> 0) and (r.kind = arOperand) then
        begin
          asmBad(q, 'nothing can be added to ''', ''' in an asm block for ARM64: ' +
                                                  'load its address from a pointer');
          exit;
        end;
        if offset = 0 then
          asmCheckSize(q, mnemonic, armMemoryBytes(mnemonic, firstBytes), r);
        offset := offset + r.value;
        { (#1: from the end of the frame, which armFrame knows) }
        if r.kind = arOperand then
          o := '${' + intToStr(r.index) + '}'
        else if r.caller then
          o := '[x29, #' + #1 + intToStr(offset) + #1 + ']'
        else
          o := '[x29, #' + intToStr(offset) + ']';
      end;
    end
    else if w[1] in ['0'..'9'] then
      o := l
    else if (w[1] = '%') and (length(w) > 1) then
    begin
      asmBad(p, '''', ''' is a register of x86, and this program is built for ARM64');
      exit;
    end
    else if (w[1] = '"') or (w = '$') then
    begin
      asmBad(p, 'unexpected ''', ''' in an operand of an asm block');
      exit;
    end
    else
    begin
      if (w = '[') or (w = '{') then
        brackets := brackets + 1
      else if (w = ']') or (w = '}') then
        brackets := brackets - 1;
      if w = '[' then
        address := true
      else if w = ']' then
        address := false;
      o := w;
      if w = ',' then
      begin
        o := ', ';
        if brackets = 0 then
          operand := operand + 1;
      end;
      word_ := false;
    end;
    if (afterWord and (word_ or (w = '#'))) or (line = '') then
      line := line + ' ';
    line := line + o;
    afterWord := word_;
    k := next;
  end;
  armOperands := true;
end;

{ The operands of a data directive (db, dw, ...): numbers, constants,
  characters and, of bytes, text. }
function intelData(const ps: TPtrList; bytes: boolean; var a: TAsmText;
                   var line: string): boolean;
var
  k, i: longint;
  p: PAsmPiece;
  w, o: string;
  hex: boolean;
  v: int64;
  r: TAsmRef;

  procedure notConstant;
  begin
    ms('expected a constant in an asm block, not ''' + w + '''');
    err(p^.loc);
  end;

begin
  intelData := false;
  line := ' ';
  k := 0;
  while k < ps.count do
  begin
    p := asmPiece(ps, k);
    w := nameStr(p^.text);
    hex := (w = '$') and (k + 1 < ps.count);
    if hex then
    begin
      k := k + 1;
      w := asmText_(ps, k);
    end;
    if w = ',' then
      line := line + ', '
    else if (w[1] = '''') and bytes and (length(w) > 3) then
    begin
      for i := 2 to length(w) - 1 do
      begin
        if i > 2 then
          line := line + ', ';
        line := line + intToStr(ord(w[i]));
      end;
    end
    else if w[1] = '''' then
    begin
      o := asmChar(p);
      if o = '' then
        exit;
      line := line + o;
    end
    else if asmIsLabelName(w) then
    begin
      o := asmLabel(p, a);
      if o = '' then
        exit;
      line := line + o;
    end
    else if asmIntelNumber(w, hex, v) then
      line := line + uintToStr(v)
    else if asmNameStart(w) and not hex then
    begin
      asmName(p, w, false, false, a, r);
      if r.kind = arNone then
        exit;
      if r.kind <> arConstant then
      begin
        notConstant;
        exit;
      end;
      line := line + intToStr(r.value);
    end
    else if (length(w) = 1) and (w[1] in ['+', '-', '*', '(', ')']) then
      line := line + w
    else
    begin
      notConstant;
      exit;
    end;
    k := k + 1;
  end;
  intelData := true;
end;

{ Is the - at piece k of an operand a sign, and not a subtraction? }
function asmIsSign(const ps: TPtrList; k: longint): boolean;
begin
  if k = 0 then
    exit(true);
  asmIsSign := asmHasWord(' ( [ + - * / shl shr and or xor not mod ',
                          lowerStr(asmText_(ps, k - 1)));
end;

{ One operand of an instruction in Intel's syntax, as LLVM has it (written:
  the instruction writes it; regBytes: the size of another operand that is a
  register, 16 for any vector register, or 0); false: reported.
  LLVM prints a memory operand of the block as its address in brackets, so
  what else the source adds to the variable goes in brackets before it:
  dword ptr [A + rcx*4 + 8] is dword ptr [rcx*4 + 8] and the operand. }
function intelOperand(all: TPtrList; written: boolean; regBytes: longint;
                      const mnemonic: string; var a: TAsmText;
                      var text: string): boolean;
var
  ps: TPtrList;
  size, mask, segment, terms, sign, term, before, w, l, o, n, offset, more: string;
  brackets, hasRegister, hex: boolean;
  parens, k, i, brace: longint;
  v, r: TAsmRef;
  varPiece, p: PAsmPiece;
  num: int64;

  { terms has each after its sign }
  procedure flush;
  begin
    if term <> '' then
      if sign <> '' then
        terms := terms + ' ' + sign + ' ' + term
      else if terms = '' then
        terms := term
      else
        terms := terms + ' + ' + term;
    term := '';
    sign := '';
  end;

  procedure add(const t: string);
  begin
    if term <> '' then
      term := term + ' ';
    term := term + t;
  end;

begin
  intelOperand := false;
  text := '';
  size := '';
  mask := '';
  segment := '';
  { an AVX-512 mask, broadcast or rounding, in braces }
  brace := 0;
  while (brace < all.count) and not asmIs(all, brace, '{') do
    brace := brace + 1;
  for i := brace to all.count - 1 do
  begin
    w := lowerStr(asmText_(all, i));
    if w[1] = '%' then
      w := copy(w, 2, length(w));
    mask := mask + w;
    if copy(w, 1, 1) = 'k' then
      asmRegister(w, asmPiece(all, i), mnemonic, a);
  end;
  ps := asmSlice(all, 0, brace);
  if ps.count = 0 then
  begin
    text := mask;
    exit(true);
  end;
  if ps.count > 2 then
    if lowerStr(asmText_(ps, 1)) = 'ptr' then
    begin
      o := x86SizeName(lowerStr(asmText_(ps, 0)));
      if o <> '' then
      begin
        size := o + ' ptr ';
        ps := asmSlice(ps, 2, ps.count - 2);
      end;
    end;
  if ps.count > 1 then
  begin
    o := lowerStr(asmText_(ps, 0));
    if (o = 'short') or (o = 'near') then
      ps := asmSlice(ps, 1, ps.count - 1);
  end;
  if (ps.count > 2) and asmIs(ps, 1, ':') then
  begin
    segment := lowerStr(asmText_(ps, 0)) + ':';
    ps := asmSlice(ps, 2, ps.count - 2);
  end;

  terms := '';
  sign := '';
  term := '';
  brackets := false;
  hasRegister := false;
  parens := 0;
  varPiece := nil;
  v.kind := arNone;
  v.value := 0;
  v.index := 0;
  v.bytes := 0;
  v.element := 0;
  v.global_ := false;
  k := 0;
  while k < ps.count do
  begin
    p := asmPiece(ps, k);
    w := nameStr(p^.text);
    l := lowerStr(w);
    if (w = '[') or (w = ']') then
    begin
      brackets := true;
      if term <> '' then
        flush;
    end
    else if ((w = '+') or (w = '-')) and (parens = 0) then
    begin
      if (term <> '') or (w = '-') or (sign = '') then
      begin
        before := '';
        if term = '' then
          before := sign;
        flush;
        if (w = '-') <> (before = '-') then
          sign := '-'
        else
          sign := '+';
      end;
    end
    else if (w = '(') or (w = ')') then
    begin
      if w = '(' then
        parens := parens + 1
      else
        parens := parens - 1;
      add(w);
    end
    else if (w = '*') or (w = '/') or (w = '+') or (w = '-') then
      add(w)
    else if w = '#' then
    begin
      ms('''#'' does not start a comment in an asm block: use ''//'' or ''{ }''');
      errR(p^.loc, asmRange(p));
      exit;
    end
    else if w[1] = '''' then
    begin
      o := asmChar(p);
      if o = '' then
        exit;
      add(o);
    end
    else if asmIsLabelName(w) then
    begin
      o := asmLabel(p, a);
      if o = '' then
        exit;
      add(o);
    end
    else if (l = 'sizeof') or (l = 'type') then
    begin
      if not asmSizeOf(ps, k, num) then
        exit;
      add(intToStr(num));
    end
    else if asmHasWord(' shl shr and or xor not mod ', l) then
    begin
      { LLVM's parser takes 3 + not not 5 as -10 and aborts at `not not 5` and
        at `- not 5`; it reads all of them well with parentheses }
      if (l = 'not') and (k > 0) then
        if (lowerStr(asmText_(ps, k - 1)) = 'not') or
           (asmIs(ps, k - 1, '-') and asmIsSign(ps, k - 1)) then
        begin
          asmBad(p, '''', ''' after ''' + asmText_(ps, k - 1) +
                 ''' needs parentheses in an asm block');
          exit;
        end;
      add(l);
    end
    else if asmWhole(a, l) <> '' then
    begin
      asmHides(p, a);
      asmRegister(l, p, mnemonic, a);
      if l <> 'rip' then
        hasRegister := true;
      add(l);
    end
    else if a.x32 and (x86WholeRegister(l) <> '') and not asmIsDeclared(l) then
    begin
      asmBad(p, '''', ''' is not a register of 32-bit x86');
      exit;
    end
    else if (w = '$') or (w[1] in ['0'..'9', '%']) then
    begin
      hex := (w = '$') and (k + 1 < ps.count);
      if hex then
      begin
        k := k + 1;
        o := asmText_(ps, k);
      end
      else
        o := w;
      if not asmIntelNumber(o, hex, num) then
      begin
        if hex then
          asmBad(p, '''', o + ''' is not a number in an asm block')
        else
          asmBad(p, '''', ''' is not a number in an asm block');
        exit;
      end;
      add(uintToStr(num));
    end
    else if asmNameStart(w) or
            ((w[1] = '.') and asmNameStart(copy(w, 2, length(w))) and
             asmIs(ps, k - 1, ']')) then
    begin
      if w[1] = '.' then { [rax].TPoint.Y }
        w := copy(w, 2, length(w));
      asmName(p, w, written, false, a, r);
      if r.kind = arNone then
        exit;
      if r.kind = arConstant then
      begin
        if r.value < 0 then
          add('(' + intToStr(r.value) + ')')
        else
          add(intToStr(r.value));
      end
      else if r.kind = arRegister then
      begin
        hasRegister := true;
        if x86SizeOfRegister(mnemonic) then
          add(asmParameter(r, regBytes))
        else
          add(asmParameter(r, 0));
        if r.reg[1] <> 'x' then
          asmRegister(asmShown(a, r.reg), p, mnemonic, a);
      end
      else
      begin
        if varPiece <> nil then
        begin
          ms('an operand can use one variable in an asm block, not ''');
          maN(varPiece^.text);
          ma(''' and ''' + w + '''');
          errR(p^.loc, asmRange(p));
          exit;
        end;
        if (term <> '') or (sign = '-') or (parens <> 0) or asmIs(ps, k + 1, '*') or
           asmIs(ps, k + 1, '/') then
        begin
          ms('''' + w + ''' can only be added to in an asm block');
          errR(p^.loc, asmRange(p));
          exit;
        end;
        v := r;
        varPiece := p;
        sign := '';
      end;
    end
    else
    begin
      asmBad(p, 'unexpected ''', ''' in an operand of an asm block');
      exit;
    end;
    k := k + 1;
  end;
  flush;
  { [rip + G] is G }
  if (varPiece <> nil) and (copy(terms, 1, 3) = 'rip') then
  begin
    terms := copy(terms, 4, length(terms));
    if copy(terms, 1, 3) = ' + ' then
      terms := copy(terms, 4, length(terms));
  end;

  n := '${' + intToStr(v.index);
  if v.kind = arRoutine then
  begin
    if brackets or (terms <> '') or
       not ((mnemonic = 'call') or (mnemonic[1] = 'j')) then
    begin
      asmBad(varPiece, 'a routine can only be called in an asm block: ''', '''');
      exit;
    end;
    text := n + ':c}';
    exit(true);
  end;
  if varPiece = nil then
  begin
    if not brackets then
    begin
      text := size + segment + terms + mask;
      exit(true);
    end;
    if (size = '') and (regBytes = 0) and (mnemonic <> 'lea') and
       x86SizeOfRegister(mnemonic) then
    begin
      ms('this operand needs a size in an asm block, such as ''dword ptr''');
      errR(asmPiece(ps, 0)^.loc, asmRange(asmPiece(ps, 0)));
      exit;
    end;
    text := size + segment + '[' + terms + ']' + mask;
    exit(true);
  end;
  if v.global_ and hasRegister and not a.x32 then
  begin
    asmBad(varPiece, 'a global variable cannot be indexed in an asm block: load the ' +
                     'address of ''', ''' into a register with ''lea''');
    exit;
  end;
  if (regBytes <> 0) and x86SizeOfRegister(mnemonic) and (size = '') then
  begin
    if terms = '' then
      asmCheckSize(varPiece, mnemonic, regBytes, v);
  end
  else if (size = '') and (mnemonic <> 'lea') and
          { (movups xmm0, V: an array is not used by the element there) }
          ((v.bytes <> 0) or (regBytes < 16) or (pos('cvtsi2', mnemonic) > 0) or
           (pos('cvtusi2', mnemonic) > 0)) then
    case v.element of
      1: size := 'byte ptr ';
      2: size := 'word ptr ';
      4: size := 'dword ptr ';
      8: size := 'qword ptr ';
    end;
  offset := '';
  if v.value < 0 then
    offset := ' - ' + intToStr(-v.value)
  else if v.value > 0 then
    offset := ' + ' + intToStr(v.value);
  more := terms;
  if more <> '' then
    if more[1] <> ' ' then
      more := ' + ' + more;
  if (v.kind = arSlot) and a.x32 then
    text := '[ebp' + offset + more + ']'
  else if v.kind = arSlot then
    text := '[rbp' + offset + more + ']'
  else if (v.kind = arSymbol) and a.x32 then
    text := '[' + n + ':c}' + offset + more + ']'
  else if v.kind = arSymbol then
    text := '[rip + ' + n + ':c}' + offset + more + ']'
  else if (offset = '') and (more = '') then
    text := n + '}'
  else
    text := '[' + intToStr(v.value) + more + ']' + n + '}';
  text := size + segment + text + mask;
  intelOperand := true;
end;

{ The operands ps of an instruction in Intel's syntax }
function intelOperands(const ps: TPtrList; const mnemonic: string; var a: TAsmText;
                       var line: string): boolean;
var
  ops: TPtrList; { of PPtrList }
  from, k, i, j, other: longint;
  o: string;
  first: PAsmPiece;

  function op(i: longint): PPtrList;
  begin
    op := PPtrList(listGet(ops, i));
  end;

  procedure addOp(from, count: longint);
  var
    l: PPtrList;
  begin
    l := PPtrList(arenaAlloc(sizeof(TPtrList)));
    l^ := asmSlice(ps, from, count);
    listAdd(ops, l);
  end;

  { the bytes of operand i, if it is a register }
  function regBytes(i: longint): longint;
  var
    l: string;
    b: longint;
    w: PWithContext;
    place: PAsmPlace;
    size: int64;
  begin
    regBytes := 0;
    if op(i)^.count <> 1 then
      exit;
    l := lowerStr(asmText_(op(i)^, 0));
    b := x86RegisterBytes(l);
    if b <> 0 then
      exit(b);
    if (copy(x86WholeRegister(l), 1, 3) = 'xmm') or
       (copy(x86WholeRegister(l), 1, 2) = 'mm') then
      exit(16);
    if not a.whole or not asmNameStart(l) then
      exit;
    w := nil;
    place := asmPlaceOf(a, scopeLookup(cur, intern(l), w));
    if place = nil then
      exit;
    if place^.reg = '' then
      exit;
    regBytes := asmPointerBytes(a);
    if (place^.decl^.varKind <> vkVarParam) and not place^.decl^.isConstRef and
       (place^.decl^.varType <> nil) then
      if constantSize(place^.decl^.varType, size) then
        regBytes := longint(size);
  end;

begin
  intelOperands := false;
  line := '';
  listInit(ops);
  from := 0;
  for k := 0 to ps.count do
    if (k = ps.count) or asmIs(ps, k, ',') then
    begin
      if from = k then
      begin
        if k < ps.count then
          first := asmPiece(ps, k)
        else
          first := asmPiece(ps, k - 1);
        ms('expected an operand in the asm block');
        err(first^.loc);
        exit;
      end;
      addOp(from, k - from);
      from := k + 1;
    end;
  if ops.count = 2 then
    if (op(1)^.count = 1) and asmIs(op(0)^, op(0)^.count - 1, ']') and
       (pos('mov', mnemonic) > 0) then
      asmNote(a.stored, x86WholeRegister(lowerStr(asmText_(op(1)^, 0))));
  if ((op(0)^.count = 1) or asmIs(ps, 1, '{')) and x86ChangesRegister(mnemonic) then
    asmNote(a.changed, x86WholeRegister(lowerStr(asmText_(ps, 0))));
  for i := 0 to ops.count - 1 do
  begin
    other := 0;
    for j := 0 to ops.count - 1 do
      if (j <> i) and (other = 0) then
        other := regBytes(j);
    if not intelOperand(op(i)^,
                        (i = 0) and x86WritesLastOperand(mnemonic), other, mnemonic,
                        a, o) then
      exit;
    if i > 0 then
      line := line + ', ' + o
    else
      line := line + ' ' + o;
  end;
  intelOperands := true;
end;

{ One instruction or directive of the block: the pieces of all from first
  on, without its labels. }
procedure asmInstruction(const all: TPtrList; first: longint; var a: TAsmText);
var
  ps: TPtrList;
  line, mnemonic, data, hidden, operands: string;
  i, k, count: longint;
  name: PAsmPiece;
  directive, ok: boolean;
begin
  line := '';
  i := first;
  mnemonic := lowerStr(asmText_(all, i));
  while not a.arm and x86IsPrefix(mnemonic) and (i + 1 < all.count) do
  begin
    line := line + mnemonic + ' ';
    i := i + 1;
    mnemonic := lowerStr(asmText_(all, i));
  end;
  name := asmPiece(all, i);
  ps := asmSlice(all, i + 1, all.count - i - 1);
  if (mnemonic = '.noframe') and a.whole and (a.template.len = 0) and (ps.count = 0) then
  begin
    a.noFrame := true; { Delphi's nostackframe }
    exit;
  end;
  data := '';
  if not a.arm then
    data := x86DataDirective(mnemonic);
  directive := mnemonic[1] = '.';
  if (data = '') and ((directive and not x86IsDirective(mnemonic) and
                       not (a.arm and (mnemonic = '.inst'))) or
                      (not directive and not asmNameStart(mnemonic))) then
  begin
    if directive then
      asmBad(name, 'directive ''', ''' cannot be used in an asm block')
    else
      asmBad(name, 'expected an instruction, found ''', '''');
    exit;
  end;
  operands := '';
  if a.arm then
  begin
    hidden := armHiddenRegister(mnemonic);
    if hidden <> '' then
    begin
      asmUse(a, hidden, name);
      asmNote(a.changed, hidden);
    end;
    ok := armOperands(ps, mnemonic, directive, a, operands);
  end
  else if (data <> '') or (directive and a.intel) then
  begin
    if data <> '' then
      mnemonic := data;
    if copy(mnemonic, 1, 5) = '.asci' then
      ok := attOperands(ps, mnemonic, true, a, operands)
    else
      ok := intelData(ps, mnemonic = '.byte', a, operands);
  end
  else
  begin
    count := 0;
    if ps.count > 0 then
      count := 1;
    for k := 0 to ps.count - 1 do
      if asmIs(ps, k, ',') then
        count := count + 1;
    hidden := x86HiddenRegisters(mnemonic, count);
    while hidden <> '' do
    begin
      k := pos(' ', hidden);
      if k = 0 then
        k := length(hidden) + 1;
      { (32-bit x86 has no r11, which syscall changes) }
      if not a.x32 or (asmWhole(a, asmShown(a, copy(hidden, 1, k - 1))) <> '') then
      begin
        asmUse(a, copy(hidden, 1, k - 1), name);
        asmNote(a.changed, copy(hidden, 1, k - 1));
      end;
      hidden := copy(hidden, k + 1, length(hidden));
    end;
    if ps.count = 0 then
      ok := true
    else if a.intel then
      ok := intelOperands(ps, mnemonic, a, operands)
    else
      ok := attOperands(ps, mnemonic, directive, a, operands);
  end;
  if ok then
    asmLine(a, line + mnemonic + operands, name);
end;

{ The registers the block changes, as LLVM constraints; listed: as the
  --verbose report names them. }
procedure asmRegisters(b: PAsmBlock; var a: TAsmText; var clobbers: TBuf;
                       var listed: string);
var
  done: string;
  i: longint;
  p: PAsmPiece;
  u: PAsmUsed;
  whole, name: string;
  named, calls: boolean;

  procedure add(const reg: string);
  var
    j: longint;
  begin
    if asmHasWord(done, reg) then
      exit;
    done := done + ' ' + reg + ' ';
    if a.whole then
      exit;
    bufAdd(clobbers, ',~{' + asmShown(a, reg) + '}');
    if reg = 'st' then
      for j := 1 to 7 do
        bufAdd(clobbers, ',~{st(' + intToStr(j) + ')}');
  end;

  procedure list(const reg: string);
  begin
    if listed <> '' then
      listed := listed + ',';
    listed := listed + asmUpper(reg);
  end;

  { rax to r11, those a call may change }
  procedure addCallChanged;
  const
    regs: array[1..9] of string[3] = ('rax', 'rcx', 'rdx', 'rsi', 'rdi', 'r8',
                                      'r9', 'r10', 'r11');
  var
    j, last: longint;
  begin
    if a.arm then
    begin
      for j := 0 to 30 do
        if (j <> 18) and armCallChanges('x' + intToStr(j)) then
          add('x' + intToStr(j));
      for j := 0 to 31 do
        add('v' + intToStr(j));
      exit;
    end;
    last := 31;
    if a.x32 then { eax, ecx, edx }
    begin
      for j := 1 to 3 do
        add(regs[j]);
      last := 7;
    end
    else
      for j := 1 to 9 do
        if x86CallChanges(regs[j], a.windows) then
          add(regs[j]);
    for j := 0 to last do
      add('xmm' + intToStr(j));
    for j := 0 to 7 do
      add('k' + intToStr(j));
  end;

begin
  done := '';
  listed := '';
  if a.whole then
  begin
    if b^.hasRegisters then
    begin
      ms('the list of registers means nothing here: a routine in asm keeps the ' +
         'registers it must keep itself');
      diagReportBuf(sevWarning, b^.registersLoc, msg, noRange, noRange);
    end;
  end
  else if b^.hasRegisters then
    for i := 0 to b^.registers.count - 1 do
    begin
      p := PAsmPiece(listGet(b^.registers, i));
      whole := asmWhole(a, lowerStr(nameStr(p^.text)));
      if (whole = '') or (whole = '-') then
      begin
        if whole = '' then
          ms('''')
        else
          ms('an asm block must keep register ''');
        maN(p^.text);
        if whole = '' then
          ma(''' is not a register of ' + asmProcessor(a))
        else
          ma('''');
        err(p^.loc);
        continue;
      end;
      add(whole);
      list(nameStr(p^.text));
    end;
  { (without a list, or in the routine that the block calls) }
  calls := false;
  for i := 0 to a.kinds.count - 1 do
    if PAsmOperand(listGet(a.kinds, i))^ = aoRoutine then
      calls := true;
  if not a.whole and (not b^.hasRegisters or calls) then
  begin
    list('volatile');
    addCallChanged;
  end;
  for i := 0 to a.used.count - 1 do
  begin
    u := PAsmUsed(listGet(a.used, i));
    whole := nameStr(u^.whole);
    if asmHasWord(done, whole) or
       (asmHasWord(a.pushed, whole) and asmHasWord(a.popped, whole)) then
      continue;
    name := nameStr(u^.piece^.text);
    if name[1] = '%' then
      name := copy(name, 2, length(name));
    { (as written; or a name of it that the instruction does not mention) }
    named := asmWhole(a, lowerStr(name)) = whole;
    if a.whole then
    begin
      if asmHasWord(a.changed, whole) and not asmHasWord(a.stored, whole) and
         not asmMayChange(a, whole) then
      begin
        ms('register ''' + asmUpper(asmShown(a, whole)) + ''' must have its old value when the ' +
           'routine ends: ');
        if a.arm then
          ma('save it first and load it last')
        else
          ma('push it first and pop it last');
        diagReportBuf(sevWarning, u^.piece^.loc, msg, noRange, noRange);
      end;
    end
    else if b^.hasRegisters then
    begin
      if named then
        ms('register ''' + asmUpper(name) + ''' is')
      else
        ms('''' + name + ''' changes register ''' + asmUpper(asmShown(a, whole)) +
           ''', which is');
      ma(' not in the asm block''s list of registers; it is taken as changed');
      diagReportBuf(sevWarning, u^.piece^.loc, msg, noRange, noRange);
    end;
    add(whole);
    if named then
      list(name)
    else
      list(asmShown(a, whole));
  end;
  if a.arm then
    bufAdd(clobbers, ',~{memory},~{cc}')
  else
    bufAdd(clobbers, ',~{memory},~{dirflag},~{fpsr},~{flags}');
end;

{ The whole body of a routine: where its parameters are when it starts, by
  the platform's calling convention, and the arguments of the call that
  gives them to it. }
procedure asmParameters(var a: TAsmText);
const
  sysV: array[0..5] of string[3] = ('rdi', 'rsi', 'rdx', 'rcx', 'r8', 'r9');
  win64: array[0..3] of string[3] = ('rcx', 'rdx', 'r8', 'r9');
  register32: array[0..2] of string[3] = ('rax', 'rdx', 'rcx');
var
  r, v: PDecl;
  t: PType;
  n: PNode;
  ints, reals, stack, i: longint;
  size, at: int64;
  plain, registers: boolean;
  stack32: TPtrList; { of PAsmPlace, whose offset is a size until all are met }
  place: PAsmPlace;

  { 32-bit x86: Delphi's convention register has eax, edx and ecx for what
    fits there, and the caller pushes the others from left to right; with
    cdecl and stdcall all are on the stack, the first one at the top. The
    routine takes them off the stack, but for cdecl. }
  procedure param32(p: PAsmPlace; kind: TAsmOperand; real_: boolean);
  var
    size: int64;
    t: PType;
  begin
    size := 4;
    t := p^.decl^.varType;
    if kind <> aoAddress then
      if not isStructured(t) and (t^.kind <> tyPointer) then
        if not constantSize(t, size) then
          size := 4;
    if not real_ and (size <= 4) and (ints < 3) and registers then
    begin
      p^.reg := register32[ints];
      ints := ints + 1;
    end
    else
    begin
      p^.offset := (size + 3) div 4 * 4;
      listAdd(stack32, p);
    end;
  end;

  procedure param(v: PDecl; kind: TAsmOperand);
  var
    real_, inReg: boolean;
    p: PAsmPlace;
    n: PNode;
    size: int64;
  begin
    real_ := false;
    if kind = aoCopy then
      real_ := v^.varType^.kind = tyReal;
    p := asmNewPlace(a, v);
    if a.arm and real_ then
      inReg := reals < 8
    else if a.arm then
      inReg := ints < 8
    else if a.windows then
      inReg := ints < 4
    else if real_ then
      inReg := reals < 8
    else
      inReg := ints < 6;
    if a.x32 then
      param32(p, kind, real_)
    else if a.arm and not inReg then { (macOS: each takes its own size there) }
    begin
      size := 8;
      if a.apple and (kind <> aoAddress) then
        if not constantSize(v^.varType, size) then
          size := 8;
      p^.offset := (stack + size - 1) div size * size;
      p^.caller := true;
      stack := longint(p^.offset + size);
    end
    else if a.arm and real_ then
    begin
      p^.reg := 'v' + intToStr(reals);
      reals := reals + 1;
    end
    else if a.arm then
    begin
      p^.reg := 'x' + intToStr(ints);
      ints := ints + 1;
    end
    else if not inReg then { (after the caller's rbp and the return address) }
    begin
      p^.offset := 16 + 8 * stack;
      if a.windows then
        p^.offset := p^.offset + 32;
      stack := stack + 1;
    end
    else if a.windows then
    begin
      if real_ then
        p^.reg := 'xmm' + intToStr(ints)
      else
        p^.reg := win64[ints];
      ints := ints + 1;
    end
    else if real_ then
    begin
      p^.reg := 'xmm' + intToStr(reals);
      reals := reals + 1;
    end
    else
    begin
      p^.reg := sysV[ints];
      ints := ints + 1;
    end;
    n := newNode(nkNameRef, v^.ident.loc, identRange(v^.ident).e);
    n^.ref := v^.ident;
    n^.refDecl := v;
    n^.typ := v^.varType;
    asmAddOperand(a, n, kind);
  end;

begin
  r := curRoutine;
  ints := 0;
  reals := 0;
  stack := 0;
  listInit(stack32);
  registers := usesRegisters(r);
  if (r^.asyncType <> nil) or (r^.iterType <> nil) or
     (r^.methodKind = mtConstructor) or (r^.methodKind = mtDestructor) or
     r^.isLambda then
  begin
    ms('only an ordinary routine or method can have an asm block as its body');
    errR(r^.ident.loc, identRange(r^.ident));
  end;
  if r^.selfVar <> nil then
    if r^.selfVar^.varKind = vkVarParam then
      param(r^.selfVar, aoAddress)
    else
      param(r^.selfVar, aoCopy);
  for i := 0 to r^.params.count - 1 do
  begin
    v := PDecl(listGet(r^.params, i));
    t := v^.varType;
    if t = nil then
      continue;
    if t^.kind = tyError then
      continue;
    plain := false;
    if (v^.varKind = vkConstParam) and isStructured(t) then
    begin
      plain := t^.kind <> tyRecord;
      if not plain then
        if constantSize(t, size) then
          plain := size > 16;
    end;
    if t^.kind = tyOpenArray then
    begin
      ms('a routine with an asm block as its body cannot have an open array ' +
         'parameter yet: ''');
      maN(v^.ident.spelling);
      ma('''');
      errR(v^.ident.loc, identRange(v^.ident));
    end
    else if (v^.varKind = vkVarParam) or v^.isConstRef or (t^.kind = tyUntyped) then
      param(v, aoAddress)
    else if isOrdinal(t) or (t^.kind in [tyReal, tyPointer, tyClass, tyClassRef,
                                         tyAnsiString, tyDynArray]) then
      param(v, aoCopy)
    else if plain then
      param(v, aoAddress)
    else
    begin
      ms('a routine with an asm block as its body cannot have parameter ''');
      maN(v^.ident.spelling);
      ma(''' of type ');
      maT(t);
      ma(' yet: make it a ''constref'' or ''var'' parameter');
      errR(v^.ident.loc, identRange(v^.ident));
    end;
  end;
  at := 8; { (after the caller's ebp and the return address) }
  for i := 0 to stack32.count - 1 do
  begin
    if registers then
      place := PAsmPlace(listGet(stack32, stack32.count - 1 - i))
    else
      place := PAsmPlace(listGet(stack32, i));
    size := place^.offset;
    place^.offset := at;
    at := at + size;
  end;
  if not isCDecl(r) then
    a.popBytes := at - 8;
  t := nil;
  if r^.isFunction then
    t := r^.resultType;
  if t <> nil then
    if t^.kind <> tyError then
    begin
      if not (isOrdinal(t) or (t^.kind in [tyReal, tyPointer, tyClass, tyClassRef])) then
      begin
        ms('a function with an asm block as its body cannot return ');
        maT(t);
        ma(' yet');
        errR(r^.ident.loc, identRange(r^.ident));
      end;
      v := r^.resultVar;
      n := newNode(nkNameRef, v^.ident.loc, identRange(v^.ident).e);
      n^.ref := v^.ident;
      n^.refDecl := v;
      n^.typ := t;
      asmAddOperand(a, n, aoResult);
      r^.resultAssigned := true;
    end;
  a.firstSymbol := a.args.count;
end;

{ asmFrame for ARM64: x29 and x30 at the start of the frame, the variables
  after them. }
procedure armFrame(first, last: PAsmPiece; var a: TAsmText);
var
  size, at, bytes: int64;
  parts: array[1..2] of string;
  i, count: longint;
  old: TBuf;
  lines: TPtrList;
  number: string;
  inside: boolean;
  c: char;
  v: PDecl;
begin
  if a.noFrame then
  begin
    asmLine(a, 'ret', last);
    exit;
  end;
  size := (16 + a.frameSize + 15) div 16 * 16;
  { (an instruction adds 12 bits, or 12 above those) }
  count := 0;
  if size div 4096 > 0 then
  begin
    count := 1;
    parts[1] := '#' + intToStr(size div 4096) + ', lsl #12';
  end;
  if size mod 4096 > 0 then
  begin
    count := count + 1;
    parts[count] := '#' + intToStr(size mod 4096);
  end;
  old := a.template;
  lines := a.lines;
  bufInit(a.template);
  listInit(a.lines);
  for i := 1 to count do
    asmLine(a, 'sub sp, sp, ' + parts[i], first);
  asmLine(a, 'stp x29, x30, [sp]', first);
  asmLine(a, 'mov x29, sp', first);
  if old.len > 0 then
  begin
    bufAddChar(a.template, #10);
    if old.data^[0] <> '$' then { (not a label) }
      bufAddChar(a.template, #9);
  end;
  { the places counted from the frame's end are between two #1 }
  inside := false;
  number := '';
  for i := 0 to longint(old.len) - 1 do
  begin
    c := old.data^[i];
    if c <> #1 then
    begin
      if inside then
        number := number + c
      else
        bufAddChar(a.template, c);
      continue;
    end;
    if inside then
      if asmDigits(number, 10, at) then
        bufAdd(a.template, intToStr(size + at));
    inside := not inside;
    number := '';
  end;
  bufFree(old);
  for i := 0 to lines.count - 1 do
    listAdd(a.lines, listGet(lines, i));
  if a.resultNamed then
  begin
    v := curRoutine^.resultVar;
    if not constantSize(v^.varType, bytes) then
      bytes := 8;
    if bytes = 1 then
      number := 'ldrb '
    else if bytes = 2 then
      number := 'ldrh '
    else
      number := 'ldr ';
    if v^.varType^.kind = tyReal then
    begin
      if bytes = 4 then
        number := number + 's0'
      else
        number := number + 'd0';
    end
    else if bytes = 8 then
      number := number + 'x0'
    else
      number := number + 'w0';
    asmLine(a, number + ', [x29, #' + intToStr(asmPlaceOf(a, v)^.offset) + ']', last);
  end;
  asmLine(a, 'mov sp, x29', last);
  asmLine(a, 'ldp x29, x30, [sp]', last);
  for i := 1 to count do
    asmLine(a, 'add sp, sp, ' + parts[i], last);
  asmLine(a, 'ret', last);
end;

{ The frame of an x86 routine: the lines first in the template, whose own
  follow them. }
procedure asmEnter(const push, move, sub_: string; first: PAsmPiece; var a: TAsmText);
var
  old: TBuf;
  lines: TPtrList;
  i: longint;
begin
  old := a.template;
  lines := a.lines;
  bufInit(a.template);
  listInit(a.lines);
  asmLine(a, push, first);
  asmLine(a, move, first);
  if a.frameSize > 0 then
    asmLine(a, sub_, first);
  if old.len > 0 then
  begin
    bufAddChar(a.template, #10);
    if old.data^[0] <> '$' then { (not a label) }
      bufAddChar(a.template, #9);
    bufAddChars(a.template, old.data, 0, old.len);
  end;
  bufFree(old);
  for i := 0 to lines.count - 1 do
    listAdd(a.lines, listGet(lines, i));
end;

{ asmFrame for 32-bit x86. A real's result is in st(0), an Int64's in edx and
  eax; the return takes the parameters off the stack. }
procedure asmFrame32(first, last: PAsmPiece; var a: TAsmText);
var
  size: string;
  bytes, at: int64;
  v: PDecl;

  procedure load(const intel, att: string; at: int64; const to_: string);
  begin
    if a.intel then
      asmLine(a, intel + ' ptr [ebp - ' + intToStr(-at) + ']', last)
    else
      asmLine(a, att + ' ' + intToStr(at) + '(%ebp)' + to_, last);
  end;

begin
  if not a.noFrame then
  begin
    size := intToStr((a.frameSize + 15) div 16 * 16);
    if a.intel then
      asmEnter('push ebp', 'mov ebp, esp', 'sub esp, ' + size, first, a)
    else
      asmEnter('pushl %ebp', 'movl %esp, %ebp', 'subl $$' + size + ', %esp', first, a);
    if a.resultNamed then
    begin
      v := curRoutine^.resultVar;
      at := asmPlaceOf(a, v)^.offset;
      if not constantSize(v^.varType, bytes) then
        bytes := 4;
      if (v^.varType^.kind = tyReal) and (bytes = 4) then
        load('fld dword', 'flds', at, '')
      else if v^.varType^.kind = tyReal then
        load('fld qword', 'fldl', at, '')
      else if bytes = 1 then
        load('movzx eax, byte', 'movzbl', at, ', %eax')
      else if bytes = 2 then
        load('movzx eax, word', 'movzwl', at, ', %eax')
      else
        load('mov eax, dword', 'movl', at, ', %eax');
      if (bytes = 8) and (v^.varType^.kind <> tyReal) then
        load('mov edx, dword', 'movl', at + 4, ', %edx');
    end;
    if a.intel then
    begin
      asmLine(a, 'mov esp, ebp', last);
      asmLine(a, 'pop ebp', last);
    end
    else
    begin
      asmLine(a, 'movl %ebp, %esp', last);
      asmLine(a, 'popl %ebp', last);
    end;
  end;
  if a.popBytes = 0 then
  begin
    if a.intel then
      asmLine(a, 'ret', last)
    else
      asmLine(a, 'retl', last);
  end
  else if a.intel then
    asmLine(a, 'ret ' + intToStr(a.popBytes), last)
  else
    asmLine(a, 'retl $$' + intToStr(a.popBytes), last);
end;

{ The code around the text of a routine's whole body: its frame, the result
  from its place there, and the return. }
procedure asmFrame(start: TLoc; var a: TAsmText);
var
  first, last: PAsmPiece;
  size, m, to_, name: string;
  at, bytes: int64;
  v: PDecl;
  real_: boolean;
begin
  first := PAsmPiece(arenaAlloc(sizeof(TAsmPiece)));
  first^.loc := start;
  last := first;
  if a.lines.count > 0 then
    last := PAsmPiece(listGet(a.lines, a.lines.count - 1));
  if a.arm then
  begin
    armFrame(first, last, a);
    exit;
  end;
  if a.x32 then
  begin
    asmFrame32(first, last, a);
    exit;
  end;
  if not a.noFrame then
  begin
    size := intToStr((a.frameSize + 15) div 16 * 16);
    if a.intel then
      asmEnter('push rbp', 'mov rbp, rsp', 'sub rsp, ' + size, first, a)
    else
      asmEnter('pushq %rbp', 'movq %rsp, %rbp', 'subq $$' + size + ', %rsp', first, a);
    if a.resultNamed then
    begin
      v := curRoutine^.resultVar;
      at := asmPlaceOf(a, v)^.offset;
      if not constantSize(v^.varType, bytes) then
        bytes := 8;
      real_ := v^.varType^.kind = tyReal;
      if real_ then
        to_ := 'xmm0'
      else if bytes = 8 then
        to_ := 'rax'
      else
        to_ := 'eax';
      if a.intel then
      begin
        if real_ and (bytes = 4) then
          m := 'movss'
        else if real_ then
          m := 'movsd'
        else if bytes < 4 then
          m := 'movzx'
        else
          m := 'mov';
        case bytes of
          1: name := 'byte';
          2: name := 'word';
          4: name := 'dword';
        else
          name := 'qword';
        end;
        asmLine(a, m + ' ' + to_ + ', ' + name + ' ptr [rbp - ' + intToStr(-at) + ']',
                last);
      end
      else
      begin
        if real_ and (bytes = 4) then
          m := 'movss'
        else if real_ then
          m := 'movsd'
        else if bytes = 1 then
          m := 'movzbl'
        else if bytes < 4 then
          m := 'movzwl'
        else if bytes = 8 then
          m := 'movq'
        else
          m := 'movl';
        asmLine(a, m + ' ' + intToStr(at) + '(%rbp), %' + to_, last);
      end;
    end;
    if a.intel then
    begin
      asmLine(a, 'mov rsp, rbp', last);
      asmLine(a, 'pop rbp', last);
    end
    else
    begin
      asmLine(a, 'movq %rbp, %rsp', last);
      asmLine(a, 'popq %rbp', last);
    end;
  end;
  if a.intel then
    asmLine(a, 'ret', last)
  else
    asmLine(a, 'retq', last);
end;

{ asm ... end: the statement gets its operands, as the var arguments of an
  external routine, and the block its LLVM text. }
procedure checkAsm(s: PNode);
var
  b: PAsmBlock;
  a: TAsmText;
  instructions: TPtrList; { of PPtrList }
  ps: ^TPtrList;
  p: PAsmPiece;
  i, first: longint;
  w, listed, where: string;
  clobbers: TBuf;
  r, q: PDecl;
  with_: PWithContext;

  { do the pieces from first on start with a label? }
  function isLabel: boolean;
  begin
    isLabel := (first + 1 < ps^.count) and
               (nameStr(PAsmPiece(listGet(ps^, first + 1))^.text) = ':');
  end;

  procedure newInstruction;
  begin
    ps := arenaAlloc(sizeof(TPtrList));
    listInit(ps^);
    listAdd(instructions, ps);
  end;

begin
  b := s^.asmBlock;
  where := layoutTriple;
  i := pos('-', where);
  if i > 0 then
    where := copy(where, 1, i - 1);
  a.arm := (where = 'aarch64') or (where = 'arm64') or (where = 'arm64e');
  a.x32 := isX86Triple(layoutTriple);
  if not a.arm and not a.x32 and (where <> '') and (where <> 'x86_64') and (where <> 'amd64') and
     (where <> 'x86_64h') then
  begin
    ms('asm blocks are for x86-64, ARM64 and 32-bit x86 only, and this program is ' +
       'built for ' + where + ': put it between {$ifdef CPUX86_64} (or ' +
       'CPUAARCH64, CPUX86) and {$endif}');
    errR(s^.b, identRange(s^.callee));
    if b^.whole and (curRoutine <> nil) then
      curRoutine^.resultAssigned := true;
    for i := 0 to b^.pieces.count - 1 do { the variables that it names are used }
    begin
      p := PAsmPiece(listGet(b^.pieces, i));
      if p^.text = nil then
        continue;
      w := lowerStr(nameStr(p^.text));
      if pos('.', w) > 0 then
        w := copy(w, 1, pos('.', w) - 1);
      q := scopeLookup(cur, intern(w), with_);
      if q <> nil then
        if q^.kind = dkVar then
          q^.isUsed := true;
    end;
    exit;
  end;
  if (safeLevel = slVerified) and not isUnsafe(s^.b) then
  begin
    if b^.whole then
      ms('with --safe=verified a routine''s body cannot be an asm block: put the ' +
         'block inside ''unsafe'' in its body')
    else
      ms('with --safe=verified an asm block must be inside ''unsafe''');
    errR(s^.b, identRange(s^.callee));
  end;
  warnUnsafe(s^.b, 'asm block outside ''unsafe''', identRange(s^.callee));

  { the instructions: a line, or a part of one between semicolons }
  listInit(instructions);
  newInstruction;
  for i := 0 to b^.pieces.count - 1 do
  begin
    p := PAsmPiece(listGet(b^.pieces, i));
    if (p^.text = nil) or nameEquals(p^.text, ';') then
      newInstruction
    else
      listAdd(ps^, p);
  end;
  a.apple := (pos('darwin', layoutTriple) > 0) or (pos('macos', layoutTriple) > 0);
  if a.arm then
    b^.intel := false;
  a.intel := b^.intel;
  a.whole := b^.whole;
  a.noFrame := b^.noFrame;
  if b^.whole and (b^.abi = aaPlatform) then
    b^.abi := curRoutine^.asmABI;
  if b^.abi = aaPlatform then
    a.windows := (pos('windows', layoutTriple) > 0) or (pos('mingw', layoutTriple) > 0)
  else
    a.windows := b^.abi = aaMicrosoft;
  bufInit(a.template);
  listInit(a.lines);
  listInit(a.args);
  listInit(a.refs);
  listInit(a.kinds);
  listInit(a.operands);
  listInit(a.labels);
  listInit(a.used);
  listInit(a.hidden);
  listInit(a.places);
  a.pushed := '';
  a.popped := '';
  a.stored := '';
  a.changed := '';
  a.frameSize := 0;
  a.popBytes := 0;
  a.resultNamed := false;
  a.firstSymbol := 0;
  if b^.whole then
    asmParameters(a);
  for i := 0 to instructions.count - 1 do
  begin
    ps := listGet(instructions, i);
    first := 0;
    while isLabel do
    begin
      p := PAsmPiece(listGet(ps^, first));
      w := nameStr(p^.text);
      if not asmIsLabelName(w) or (pos('.', copy(w, 2, length(w))) > 0) or
         ((w[1] = '.') and (length(w) < 3)) then
      begin
        if a.intel or a.arm then
          ms('a label in an asm block must start with ''@'' or ''.L'', such as ' +
             '''@loop''')
        else
          ms('a label in an asm block must start with ''.L'', such as ''.Lloop''');
        err(p^.loc);
      end
      else if containsPtr(a.labels, intern(asmLabelKey(w))) then
      begin
        ms('label ''');
        maN(p^.text);
        ma(''' is defined twice in this asm block');
        err(p^.loc);
      end
      else
        listAdd(a.labels, intern(asmLabelKey(w)));
      first := first + 2;
    end;
  end;
  for i := 0 to instructions.count - 1 do
  begin
    ps := listGet(instructions, i);
    first := 0;
    while isLabel do
    begin
      p := PAsmPiece(listGet(ps^, first));
      first := first + 2;
      w := nameStr(p^.text);
      if not containsPtr(a.labels, intern(asmLabelKey(w))) then { (a wrong one, reported) }
        continue;
      if a.template.len > 0 then
        bufAddChar(a.template, #10);
      bufAdd(a.template, asmLabelSymbol(w) + ':');
      listAdd(a.lines, p);
    end;
    if first < ps^.count then
      asmInstruction(ps^, first, a);
  end;
  bufInit(clobbers);
  asmRegisters(b, a, clobbers, listed);
  if b^.whole then
    asmFrame(s^.b, a);

  b^.template := internChars(a.template.data, 0, a.template.len);
  b^.clobbers := internChars(clobbers.data, 0, clobbers.len);
  bufFree(a.template);
  bufFree(clobbers);
  b^.operands := a.kinds;
  b^.lines := a.lines;
  b^.refs := a.refs;
  s^.args := a.args;

  { the routine it is to the analyses: external, nothing known of it }
  r := newDecl(dkRoutine, s^.callee, s^.b);
  r^.hasParamList := true;
  r^.isExternal := true;
  r^.externalName := intern('');
  r^.level := 1;
  r^.methodKind := mtNone;
  r^.methodClassName := noIdent;
  r^.vmtIndex := -1;
  listInit(r^.params);
  for i := 0 to a.kinds.count - 1 do
  begin
    q := newDecl(dkVar, predeclaredIdent('operand'), noLoc);
    if PAsmOperand(listGet(a.kinds, i))^ in [aoCopy, aoFixed, aoRoutine] then
      q^.varKind := vkConstParam
    else
      q^.varKind := vkVarParam;
    q^.varType := tyUntypedT;
    listAdd(r^.params, q);
  end;
  s^.callDecl := r;

  if not checkingInterfaceOnly then
  begin
    where := '';
    if curRoutine <> nil then
      where := nameStr(curRoutine^.ident.spelling);
    where := where + '|' + asmProcessor(a) + '|';
    if b^.intel then
      where := where + 'Intel'
    else if not a.arm then
      where := where + 'AT&T';
    where := where + '|' + listed;
    if b^.whole then
      where := where + '|whole';
    addSafetyMarkText(smkAsmBlock, s^.b, where);
  end;
end;
