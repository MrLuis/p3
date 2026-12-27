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
  { an asm block being translated }
  PAsmText = ^TAsmText;
  TAsmText = record
    template: TBuf;     { LLVM's: a dollar is doubled }
    lines: TPtrList;    { of PAsmPiece }
    args: TPtrList;     { of PNode (nkNameRef): each variable once }
    kinds: TPtrList;    { of PAsmOperand }
    labels: TPtrList;   { of PName: .Lname, as defined }
    used: TPtrList;     { of PAsmUsed, in the order they are met }
    pushed, popped: string; { the whole registers, a blank around each }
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

function asmNameStart(const w: string): boolean;
begin
  asmNameStart := (w <> '') and (w[1] in ['a'..'z', 'A'..'Z', '_']);
end;

{ The source of piece p }
function asmRange(p: PAsmPiece): TRange;
begin
  asmRange := makeRange(p^.loc, p^.loc + longint(p^.text^.len));
end;

{ Is p a label: .Lname (letters in any case)? }
function asmIsLabelName(const w: string): boolean;
begin
  asmIsLabelName := lowerStr(copy(w, 1, 2)) = '.l';
end;

{ Variable or constant p of an operand: an operand of the block, or the
  constant's value (wantConst). memory: p is the whole operand, a memory
  operand; written: the instruction writes it. '': reported. }
function asmName(p: PAsmPiece; wantConst, memory, written: boolean;
                 const mnemonic: string; var a: TAsmText): string;
var
  id: TIdent;
  w: PWithContext;
  d: PDecl;
  n, f: PNode;
  t: PType;
  c: TConstant;
  i, index, size: longint;
  bytes: int64;
  loop, scalar, plain, known: boolean;
  kind: TAsmOperand;
  k: PAsmOperand;

  procedure cannot(const what: string);
  begin
    ms(what);
    ma(' cannot be used in an asm block yet: ''');
    maN(p^.text);
    ma('''');
    errR(p^.loc, identRange(id));
  end;

begin
  asmName := '';
  id.name := intern(lowerStr(nameStr(p^.text)));
  id.spelling := p^.text;
  id.loc := p^.loc;
  if pos('.', nameStr(p^.text)) > 0 then
  begin
    cannot('a field or a unit''s name');
    exit;
  end;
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
  if d^.kind <> dkVar then
  begin
    if d^.kind <> dkConst then
    begin
      if (d^.kind = dkRoutine) or (d^.kind = dkBuiltin) then
        cannot('a routine')
      else
        cannot('this name');
      exit;
    end;
    if not wantConst then
    begin
      ms('a constant needs ''$'' in an asm block: ''$');
      maN(p^.text);
      ma('''');
      errR(p^.loc, identRange(id));
      exit;
    end;
    n := newNode(nkNameRef, p^.loc, asmRange(p).e);
    n^.ref := id;
    t := check(n);
    if isOrdinal(t) and fold(n, c) then
      exit(intToStr(c.value.intVal));
    if t^.kind <> tyError then
      cannot('a constant that is not an ordinal');
    exit;
  end;
  if wantConst then
  begin
    ms('''');
    maN(p^.text);
    ma(''' is a variable: only a constant can follow ''$'' in an asm block');
    errR(p^.loc, identRange(id));
    exit;
  end;
  if not memory then
  begin
    ms('variable ''');
    maN(p^.text);
    ma(''' must be a whole operand in an asm block');
    errR(p^.loc, identRange(id));
    exit;
  end;
  if (d^.owner <> nil) and (d^.owner <> curRoutine) then
  begin
    cannot('a variable of an enclosing routine');
    exit;
  end;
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
  n := newNode(nkNameRef, p^.loc, asmRange(p).e);
  n^.ref := id;
  t := checkAllowingUntyped(n);
  if t^.kind = tyError then
    exit;
  scalar := isOrdinal(t) or (t^.kind in [tyReal, tyPointer]);
  plain := (kind = aoAddress) and
           ((t^.kind = tyUntyped) or
            ((t^.kind in [tyRecord, tyArray]) and not isManaged(t) and
             not containsOwned(t)));
  if not scalar and not plain then
  begin
    ms('a variable of type ');
    maT(t);
    ma(' cannot be used in an asm block yet: ''');
    maN(p^.text);
    ma('''');
    errR(p^.loc, identRange(id));
    exit;
  end;
  if (kind <> aoVariable) and written then
  begin
    if kind = aoAddress then
    begin
      ms('''');
      maN(p^.text);
      ma(''' is a variable''s address here: load it into a register and write through that');
      errR(p^.loc, identRange(id));
    end
    else if loop then
      loop := checkNotForControlVar(n)
    else
      loop := checkModifiable(n);
    exit;
  end;
  if (kind = aoVariable) and not checkModifiable(n) then
    exit;
  size := x86OperandSize(mnemonic);
  bytes := 8;
  known := true;
  if kind <> aoAddress then
    known := constantSize(t, bytes);
  if known and (size > bytes) then
  begin
    ms('''' + mnemonic + ''' uses ' + intToStr(size) + ' bytes of memory, but ''');
    maN(p^.text);
    ma(''' has ' + intToStr(bytes));
    diagReportBuf(sevWarning, p^.loc, msg, identRange(id), noRange);
  end;
  index := -1;
  for i := 0 to a.args.count - 1 do
    if PNode(listGet(a.args, i))^.refDecl = d then
      index := i;
  if index < 0 then
  begin
    markAliasedBase(n);
    index := a.args.count;
    listAdd(a.args, n);
    k := PAsmOperand(arenaAlloc(sizeof(TAsmOperand)));
    k^ := kind;
    listAdd(a.kinds, k);
  end;
  asmName := '${' + intToStr(index) + '}';
end;

{ One instruction or directive of the block: the pieces of ps from first
  on, without its labels. }
procedure asmInstruction(const ps: TPtrList; first: longint; var a: TAsmText);
var
  line: TBuf;
  i, k, j, next: longint;
  mnemonic, w, o, whole, hidden: string;
  name, p: PAsmPiece;
  directive, constant_, afterWord, word_, rip, wholeOperand, displacement: boolean;
  d: PDecl;
  wc: PWithContext;

  { is piece x the text t? }
  function isText(x: longint; const t: string): boolean;
  begin
    isText := (x >= i) and (x < ps.count) and
              (nameStr(PAsmPiece(listGet(ps, x))^.text) = t);
  end;

begin
  i := first;
  bufInit(line);
  name := PAsmPiece(listGet(ps, i));
  mnemonic := lowerStr(nameStr(name^.text));
  while x86IsPrefix(mnemonic) and (i + 1 < ps.count) do
  begin
    bufAdd(line, mnemonic + ' ');
    i := i + 1;
    name := PAsmPiece(listGet(ps, i));
    mnemonic := lowerStr(nameStr(name^.text));
  end;
  directive := mnemonic[1] = '.';
  if (directive and not x86IsDirective(mnemonic)) or
     (not directive and not asmNameStart(mnemonic)) then
  begin
    if directive then
      ms('directive ''')
    else
      ms('expected an instruction, found ''');
    maN(name^.text);
    if directive then
      ma(''' cannot be used in an asm block')
    else
      ma('''');
    errR(name^.loc, asmRange(name));
    exit;
  end;
  bufAdd(line, mnemonic);
  hidden := x86HiddenRegisters(mnemonic);
  while hidden <> '' do
  begin
    k := pos(' ', hidden);
    if k = 0 then
      k := length(hidden) + 1;
    asmUse(a, copy(hidden, 1, k - 1), name);
    hidden := copy(hidden, k + 1, length(hidden));
  end;
  i := i + 1;
  constant_ := directive;
  afterWord := true;
  k := i;
  while k < ps.count do
  begin
    p := PAsmPiece(listGet(ps, k));
    w := nameStr(p^.text);
    next := k + 1;
    word_ := true;
    if w = '#' then
    begin
      ms('''#'' does not start a comment in an asm block: use ''//'' or ''{ }''');
      err(p^.loc);
      exit;
    end;
    if w = '$' then
    begin
      constant_ := true;
      o := '$$';
    end
    else if w = ',' then
    begin
      constant_ := directive;
      o := ', ';
      word_ := false;
    end
    else if (w[1] = '%') and (length(w) > 1) then
    begin
      o := lowerStr(w);
      whole := x86WholeRegister(copy(o, 2, length(o)));
      if (whole <> '') and (whole <> '-') then
      begin
        if copy(mnemonic, 1, 4) = 'push' then
          a.pushed := a.pushed + ' ' + whole + ' '
        else if (copy(mnemonic, 1, 3) = 'pop') and (copy(mnemonic, 1, 6) <> 'popcnt') then
          a.popped := a.popped + ' ' + whole + ' ';
        asmUse(a, whole, p);
      end;
    end
    else if w[1] = '''' then { 'c': its code }
    begin
      if length(w) <> 3 then
      begin
        ms('expected one character between the quotes in an asm block (text goes ' +
           'between double quotes)');
        err(p^.loc);
        exit;
      end;
      o := intToStr(ord(w[2]));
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
      if not containsPtr(a.labels, p^.text) then
      begin
        ms('label ''');
        maN(p^.text);
        ma(''' is not defined in this asm block');
        err(p^.loc);
        exit;
      end;
      o := '${:private}asm_' + copy(w, 3, length(w)) + '_${:uid}';
    end
    else if asmNameStart(w) then
    begin
      { G(%rip), a global as Free Pascal has it: G }
      rip := isText(k + 1, '(') and isText(k + 3, ')') and
             (lowerStr(nameStr(PAsmPiece(listGet(ps, k + 2))^.text)) = '%rip');
      if rip then
        next := k + 4;
      wholeOperand := ((k = i) or isText(k - 1, ',') or isText(k - 1, '*')) and
                      ((next = ps.count) or isText(next, ','));
      { (N(%rax): a constant is a displacement) }
      displacement := not rip and
                      (isText(k + 1, '(') or isText(k + 1, '+') or isText(k + 1, '-') or
                       isText(k - 1, '+') or isText(k - 1, '-'));
      if displacement then
      begin
        d := scopeLookup(cur, intern(lowerStr(w)), wc);
        displacement := (d <> nil) and (d^.kind = dkConst);
      end;
      o := asmName(p, constant_ or displacement, wholeOperand,
                   (next = ps.count) and x86WritesLastOperand(mnemonic), mnemonic, a);
      if o = '' then
        exit;
    end
    else if w[1] in ['0'..'9'] then
      o := w
    else
    begin
      o := w;
      word_ := false;
    end;
    if afterWord and (word_ or (k = i)) then
      bufAddChar(line, ' ');
    bufAdd(line, o);
    afterWord := word_ and (w <> '$');
    k := next;
  end;
  if a.template.len > 0 then
    bufAdd(a.template, #10#9);
  bufAddChars(a.template, line.data, 0, line.len);
  bufFree(line);
  listAdd(a.lines, name);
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
  named: boolean;

  procedure add(const reg: string);
  var
    j: longint;
  begin
    if asmHasWord(done, reg) then
      exit;
    done := done + ' ' + reg + ' ';
    bufAdd(clobbers, ',~{' + reg + '}');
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
    j: longint;
    windows: boolean;
  begin
    windows := (pos('windows', layoutTriple) > 0) or (pos('mingw', layoutTriple) > 0);
    for j := 1 to 9 do
      if x86CallChanges(regs[j], windows) then
        add(regs[j]);
    for j := 0 to 31 do
      add('xmm' + intToStr(j));
    for j := 0 to 7 do
      add('k' + intToStr(j));
  end;

begin
  done := '';
  listed := '';
  if b^.hasRegisters then
    for i := 0 to b^.registers.count - 1 do
    begin
      p := PAsmPiece(listGet(b^.registers, i));
      whole := x86WholeRegister(lowerStr(nameStr(p^.text)));
      if (whole = '') or (whole = '-') then
      begin
        if whole = '' then
          ms('''')
        else
          ms('an asm block must keep register ''');
        maN(p^.text);
        if whole = '' then
          ma(''' is not a register of x86-64')
        else
          ma('''');
        err(p^.loc);
        continue;
      end;
      add(whole);
      list(nameStr(p^.text));
    end
  else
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
    named := name[1] = '%';
    if named then
      name := copy(name, 2, length(name));
    if b^.hasRegisters then
    begin
      if named then
        ms('register ''' + asmUpper(name) + ''' is')
      else
        ms('''' + name + ''' changes register ''' + asmUpper(whole) +
           ''', which is');
      ma(' not in the asm block''s list of registers; it is taken as changed');
      diagReportBuf(sevWarning, u^.piece^.loc, msg, noRange, noRange);
    end;
    add(whole);
    if named then
      list(name)
    else
      list(whole);
  end;
  bufAdd(clobbers, ',~{memory},~{dirflag},~{fpsr},~{flags}');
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
  if (where <> '') and (where <> 'x86_64') and (where <> 'amd64') and
     (where <> 'x86_64h') then
  begin
    ms('asm blocks are for x86-64 only, and this program is built for ' + where +
       ': put it between {$ifdef CPUX86_64} and {$endif}');
    errR(s^.b, identRange(s^.callee));
    exit;
  end;
  if (safeLevel = slVerified) and not isUnsafe(s^.b) then
  begin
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
  bufInit(a.template);
  listInit(a.lines);
  listInit(a.args);
  listInit(a.kinds);
  listInit(a.labels);
  listInit(a.used);
  a.pushed := '';
  a.popped := '';
  for i := 0 to instructions.count - 1 do
  begin
    ps := listGet(instructions, i);
    first := 0;
    while isLabel do
    begin
      p := PAsmPiece(listGet(ps^, first));
      w := nameStr(p^.text);
      if not asmIsLabelName(w) or (length(w) < 3) or
         (pos('.', copy(w, 2, length(w))) > 0) then
      begin
        ms('a label in an asm block must start with ''.L'', such as ''.Lloop''');
        err(p^.loc);
      end
      else if containsPtr(a.labels, p^.text) then
      begin
        ms('label ''');
        maN(p^.text);
        ma(''' is defined twice in this asm block');
        err(p^.loc);
      end
      else
        listAdd(a.labels, p^.text);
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
      if not containsPtr(a.labels, p^.text) then { (a wrong one, reported) }
        continue;
      if a.template.len > 0 then
        bufAddChar(a.template, #10);
      w := nameStr(p^.text);
      bufAdd(a.template, '${:private}asm_' + copy(w, 3, length(w)) + '_${:uid}:');
      listAdd(a.lines, p);
    end;
    if first < ps^.count then
      asmInstruction(ps^, first, a);
  end;
  bufInit(clobbers);
  asmRegisters(b, a, clobbers, listed);

  b^.template := internChars(a.template.data, 0, a.template.len);
  b^.clobbers := internChars(clobbers.data, 0, clobbers.len);
  bufFree(a.template);
  bufFree(clobbers);
  b^.operands := a.kinds;
  b^.lines := a.lines;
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
    if PAsmOperand(listGet(a.kinds, i))^ = aoCopy then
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
    addSafetyMarkText(smkAsmBlock, s^.b, where + '|x86-64|AT&T|' + listed);
  end;
end;

