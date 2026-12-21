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

uses pcutil, pcast, pctypes, pclex, pcdiag;

{ Appends the scripts of the routines of the program or unit root, in source
  order. overflowDefault: what holds where no directive says otherwise. }
procedure emitSmtLib(var outText: TBuf; root: PDecl; isoMode,
                     overflowDefault, checksOnly: boolean);

implementation

type
  { the values of an ordinal type; sort 0 for a type not encoded }
  TValues = record
    sort: longint;          { 0, sortInt or sortBool }
    minValue, maxValue: int64;
    maxUnsigned: boolean;   { the maximum is that of QWord }
    bits: longint;          { a whole machine integer type: it wraps }
    isSigned: boolean;
  end;
  PVerVar = ^TVerVar;
  TVerVar = record
    decl: PDecl;
    values: TValues;
    initial: string;        { its constant at the start }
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

const
  sortInt = 1;
  sortBool = 2;

var
  isoModulo, overflowOn, noEnsures: boolean;
  cur: PDecl;               { the routine being encoded }
  path: string;
  vars: TPtrList;           { of PVerVar, in the order first met }
  state: TPtrList;          { of PStr: where not the initial constant }
  counters: TPtrList;       { of PCounter: the names declared }
  script: TBuf;             { the commands }
  unknownWhy: string;       { why the routine is unknown ('': encoded) }
  obligations: longint;
  usesNonLocals, hasVarParams: boolean;

function expr(e: PNode): string; forward;
procedure stmt(s: PNode); forward;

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
  unknownWhy := what + ' (line ' + intToStr(locLine(loc)) + ')';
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
    tyChar: valuesOf := range(0, 255);
    tyWideChar: valuesOf := range(0, 65535);
    tyEnum: valuesOf := range(0, t^.enumValues.count - 1);
  else
  end;
end;

{ x's two's complement wrap into v's type. }
function wrap(const x: string; const v: TValues): string;
var
  size, half: string;
begin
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

function sortName(sort: longint): string;
begin
  if sort = sortInt then
    sortName := 'Int'
  else
    sortName := 'Bool';
end;

function declare(const base: string; sort: longint): string;
var
  i: longint;
  c: PCounter;
  name: string;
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
  name := base + '.' + intToStr(c^.count);
  c^.count := c^.count + 1;
  bufAdd(script, '(declare-const ' + name + ' ' + sortName(sort) + ')' + #10);
  declare := name;
end;

procedure assume(const term: string);
begin
  bufAdd(script, '(assert ' + term + ')' + #10);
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

function isParamDecl(d: PDecl): boolean;
begin
  isParamDecl := d^.varKind in [vkValueParam, vkVarParam, vkConstParam];
end;

procedure check(const goal, message: string; loc: TLoc);
var
  fid, line, col, i: longint;
  term, inputs: string;
  v: PVerVar;
begin
  if failed or (path = 'false') then
    exit;
  smPresumed(loc, fid, line, col);
  term := implies(path, goal);
  inputs := '';
  for i := 0 to vars.count - 1 do
  begin
    v := varAt(i);
    if isParamDecl(v^.decl) or (v^.decl^.owner <> cur) then
      inputs := inputs + ' ' + nameStr(v^.decl^.ident.spelling) + '=' +
                v^.initial;
  end;
  if inputs <> '' then { (what a counterexample gives values to) }
    bufAdd(script, '; values:' + inputs + #10);
  bufAdd(script, '(push 1)' + #10 + '(echo "' + intToStr(line) + ':' +
         intToStr(col) + ' ' + message + '")' + #10 + '(assert (not ' + term +
         '))' + #10 + '(check-sat)' + #10 + '(pop 1)' + #10);
  obligations := obligations + 1;
  assume(term);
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

function variable(d: PDecl; loc: TLoc): longint;
var
  i: longint;
  v, start: TValues;
  c: string;
  w: PVerVar;
begin
  for i := 0 to vars.count - 1 do
    if varAt(i)^.decl = d then
      exit(i);
  variable := -1;
  v := valuesOf(d^.varType);
  if v.sort = 0 then
  begin
    unsupported('a variable of this type: ''' + nameStr(d^.ident.spelling) +
                '''', loc);
    exit;
  end;
  if (d^.absTarget <> nil) or d^.varExternal then
  begin
    unsupported('an absolute or external variable: ''' +
                nameStr(d^.ident.spelling) + '''', loc);
    exit;
  end;
  c := declare(nameStr(d^.ident.name), v.sort);
  if v.sort = sortInt then
  begin
    { a parameter or a global holds a value of its type; a local starts with
      whatever bits it has }
    start := v;
    { (a typed constant keeps its value between calls: like a global) }
    if (((d^.owner = cur) and not isParamDecl(d) and
         ((d^.init = nil) or d^.isInitVar)) or d^.isOut) and
       (v.bits = 0) then
      start := integerValues(64, true);
    assume(within(c, start));
  end;
  if d^.owner <> cur then
    usesNonLocals := true;
  new(w);
  w^.decl := d;
  w^.values := v;
  w^.initial := c;
  listAdd(vars, w);
  variable := vars.count - 1;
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

procedure copyState(const src: TPtrList; var dst: TPtrList);
var
  i: longint;
begin
  listInit(dst);
  for i := 0 to src.count - 1 do
    listAdd(dst, listGet(src, i));
end;

{ A new constant for the variable, equal to term. }
procedure assign(i: longint; const term: string);
var
  c: string;
begin
  if path = 'false' then
    exit;
  c := declare(nameStr(varAt(i)^.decl^.ident.name), varAt(i)^.values.sort);
  assume(app('=', c, term));
  setCurrent(i, c);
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

{ Stores term, a value of type from, in the variable. }
procedure store(i: longint; term: string; const from: TValues; loc: TLoc);
var
  target: TValues;
begin
  target := varAt(i)^.values;
  if (target.sort = sortInt) and exceeds(from, target) then
  begin
    if wraps(loc) and (target.bits <> 0) then
      term := wrap(term, target)
    else
      check(within(term, target), 'value out of range', loc);
  end;
  assign(i, term);
end;

{ An arithmetic result in v's type: checked, or wrapped. }
function result_(const term: string; const v: TValues; const message: string;
                 loc: TLoc): string;
begin
  if not overflowChecks(loc) then
    result_ := wrap(term, v)
  else
  begin
    check(within(term, v), message, loc);
    result_ := term;
  end;
end;

function unary(e: PNode): string;
var
  v: string;
  t: TValues;
  saved: TPtrList;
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
    listInit(state);
    v := expr(e^.operand);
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
      if (t.sort <> sortInt) or (t.bits = 0) then
        unsupported('this negation', e^.b)
      else
        unary := result_(app1('-', v), t, 'overflow in ''-''', e^.b);
  else
    if t.sort = sortBool then
      unary := app1('not', v)
    else
      unsupported('a bitwise ''not''', e^.b);
  end;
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

function binary(e: PNode): string;
var
  op: TBinaryOp;
  lv, rv, t: TValues;
  l, r, saved, right_: string;
  isBool: boolean;
  at: TLoc;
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
  lv := valuesOf(e^.lhs^.typ);
  rv := valuesOf(e^.rhs^.typ);
  if (lv.sort = 0) or (rv.sort = 0) then
  begin
    unsupported('''' + opSpelling(op) + ''' on these types', e^.opLoc);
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
    right_ := expr(e^.rhs);
    path := saved;
    if op = boAnd then
      exit(app('and', l, right_));
    exit(app('or', l, right_));
  end;
  r := expr(e^.rhs);
  if failed then
    exit;
  if unsignedWithSigned(lv, l, rv, r) then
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
    else
    end;
  unsupported('''' + opSpelling(op) + '''', at);
end;

function callFunction(e: PNode): string;
var
  d: PDecl;
  a, t: TValues;
  v, n, name: string;
  arg: PNode;
  up: boolean;
  at: TLoc;
begin
  callFunction := '0';
  d := e^.callDecl;
  name := nameStr(e^.callee.spelling);
  if (d = nil) or (d^.kind <> dkBuiltin) or (e^.args.count <> 1) then
  begin
    unsupported('a call of ''' + name + '''', e^.b);
    exit;
  end;
  arg := PNode(listGet(e^.args, 0));
  a := valuesOf(arg^.typ);
  if a.sort = 0 then
  begin
    unsupported('''' + name + ''' of this type', e^.b);
    exit;
  end;
  v := expr(arg);
  if failed then
    exit;
  t := valuesOf(e^.typ);
  at := e^.b;
  case d^.builtin of
    bkOrd:
      if a.sort = sortBool then
        exit('(ite ' + v + ' 1 0)')
      else
        exit(v);
    bkOdd: exit(app('=', app('mod', v, '2'), '1'));
    bkAbs:
      if (t.sort = sortInt) and (t.bits <> 0) then
        exit(result_('(ite (>= ' + v + ' 0) ' + v + ' (- ' + v + '))', t,
                     'overflow in Abs', at));
    bkSqr:
      if (t.sort = sortInt) and (t.bits <> 0) then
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
  i: longint;
  t: PType;
begin
  expr := '0';
  if failed then
    exit;
  if ((e^.convOp <> nil) and not e^.convSuspended) or (e^.lowCode <> nil) then
  begin
    unsupported('a user-defined conversion', e^.b);
    exit;
  end;
  case e^.kind of
    nkParen: expr := expr(e^.inner);
    nkIntegerLit: expr := uintToStr(e^.intValue);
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
        if (d <> nil) and (d^.kind = dkVar) and (e^.refWith = nil) then
        begin
          i := variable(d, e^.b);
          if i >= 0 then
            expr := current(i);
          exit;
        end;
        unsupported('''' + nameStr(e^.ref.spelling) + '''', e^.b);
      end;
    nkBinary: expr := binary(e);
    nkUnary: expr := unary(e);
    nkCall: expr := callFunction(e);
  else
    unsupported('this expression', e^.b);
  end;
end;

{ The variable an assignment or Inc writes, or -1. }
function target(e: PNode): longint;
begin
  if (e^.kind = nkNameRef) and (e^.refDecl <> nil) and
     (e^.refDecl^.kind = dkVar) and (e^.refWith = nil) then
    exit(variable(e^.refDecl, e^.b));
  unsupported('assigning to this', e^.b);
  target := -1;
end;

procedure ensures(loc: TLoc);
var
  i: longint;
  c: PContract;
  goal: string;
begin
  if noEnsures then
    exit;
  for i := 0 to cur^.contracts.count - 1 do
  begin
    c := PContract(listGet(cur^.contracts, i));
    if not c^.isEnsures then
      continue;
    goal := expr(c^.cond);
    check(goal, 'ensures (line ' + intToStr(locLine(c^.loc)) + ')', loc);
  end;
end;

procedure callProcedure(s: PNode);
var
  d: PDecl;
  name, v, by, n: string;
  at: TLoc;
  i, k: longint;
  arg: PNode;
  up: boolean;
  dest: TValues;
begin
  d := s^.callDecl;
  name := nameStr(s^.callee.spelling);
  if (d = nil) or (d^.kind <> dkBuiltin) then
  begin
    unsupported('a call of ''' + name + '''', s^.b);
    exit;
  end;
  at := s^.b;
  arg := nil;
  if s^.args.count > 0 then
    arg := PNode(listGet(s^.args, 0));
  case d^.builtin of
    bkExit:
      begin
        if arg <> nil then
        begin
          i := -1;
          if cur^.resultVar <> nil then
            i := variable(cur^.resultVar, at);
          if i < 0 then
          begin
            unsupported('this Exit', at);
            exit;
          end;
          v := expr(arg);
          if failed then
            exit;
          store(i, v, valuesOf(arg^.typ), arg^.b);
        end;
        ensures(at);
        path := 'false';
      end;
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
        by := '1';
        if s^.args.count > 1 then
          by := expr(PNode(listGet(s^.args, 1)));
        if failed then
          exit;
        dest := varAt(i)^.values;
        if dest.sort <> sortInt then
        begin
          unsupported('''' + name + ''' of this type', at);
          exit;
        end;
        if s^.args.count > 1 then
          if unsignedWithSigned(dest, current(i),
                                valuesOf(PNode(listGet(s^.args, 1))^.typ), by) then
          begin
            unsupported('''' + name + ''' of a QWord and a signed number', at);
            exit;
          end;
        if up then
          n := app('+', current(i), by)
        else
          n := app('-', current(i), by);
        { (Q- alone leaves the range check of a narrower type) }
        if not overflowChecks(at) and (dest.bits = 64) then
          n := wrap(n, dest)
        else if up then
          check(within(n, dest), 'overflow in Inc', at)
        else
          check(within(n, dest), 'overflow in Dec', at);
        assign(i, n);
      end;
  else
    unsupported('a call of ''' + name + '''', at);
  end;
end;

procedure ifStatement(s: PNode);
var
  cond, before, c, thenEnd, elseEnd, t, f, n, p: string;
  start, thenState, elseState: TPtrList;
  i: longint;
begin
  cond := expr(s^.cond);
  if failed then
    exit;
  before := path;
  c := declare('cond', sortBool);
  assume(app('=', c, cond));
  copyState(state, start);
  path := both(before, c);
  stmt(s^.thenStmt);
  copyState(state, thenState);
  thenEnd := path;
  copyState(start, state);
  path := both(before, app1('not', c));
  stmt(s^.elseStmt);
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
    t := stateAt(thenState, i);
    f := stateAt(elseState, i);
    if t = f then
      continue;
    n := declare(nameStr(varAt(i)^.decl^.ident.name), varAt(i)^.values.sort);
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

procedure stmt(s: PNode);
var
  i: longint;
  v, what: string;
begin
  if failed or (s = nil) then
    exit;
  case s^.kind of
    nkEmpty: ;
    nkCompound:
      for i := 0 to s^.stmts.count - 1 do
        stmt(PNode(listGet(s^.stmts, i)));
    nkAssign:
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
    nkProcCall: callProcedure(s);
  else
    begin
      case s^.kind of
        nkWhile: what := 'a ''while'' loop';
        nkRepeat: what := 'a ''repeat'' loop';
        nkFor: what := 'a ''for'' loop';
        nkCase: what := 'a ''case'' statement';
        nkWith: what := 'a ''with'' statement';
        nkTry: what := 'a ''try'' statement';
      else
        what := 'this statement';
      end;
      unsupported(what, s^.b);
    end;
  end;
end;

procedure encodeRoutine;
var
  body: PBlock;
  i, k: longint;
  d: PDecl;
  c: PContract;
  cond: string;
begin
  body := cur^.body;
  if (cur^.asyncType <> nil) or (cur^.iterType <> nil) then
  begin
    unsupported('an async routine or iterator', cur^.loc);
    exit;
  end;
  for i := 0 to cur^.params.count - 1 do
  begin
    d := PDecl(listGet(cur^.params, i));
    if d^.varKind = vkVarParam then
      hasVarParams := true;
    { (those of other types are reported where they are used) }
    if valuesOf(d^.varType).sort <> 0 then
      k := variable(d, cur^.loc);
  end;
  { locals with an initial value }
  for i := 0 to body^.decls.count - 1 do
  begin
    d := PDecl(listGet(body^.decls, i));
    if (d^.kind <> dkVar) or (d^.init = nil) or not d^.isInitVar then
      continue;
    k := variable(d, d^.loc);
    if k < 0 then
      exit;
    if d^.initValue.kind <> ckOrdinal then
    begin
      unsupported('this initial value', d^.loc);
      exit;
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
    if c^.isEnsures then
      continue;
    cond := expr(c^.cond);
    if failed then
      exit;
    assume(implies(path, cond));
  end;
  stmt(body^.body);
  if path <> 'false' then
    ensures(body^.body^.e - 3);
end;

procedure addRoutine(var outText: TBuf; written, f: PDecl);
var
  name: string;
begin
  name := nameStr(written^.ident.spelling);
  if identValid(written^.methodClassName) then
    name := nameStr(written^.methodClassName.spelling) + '.' + name;
  cur := f;
  path := 'true';
  listInit(vars);
  listInit(state);
  listInit(counters);
  bufInit(script);
  unknownWhy := '';
  obligations := 0;
  usesNonLocals := false;
  hasVarParams := false;
  encodeRoutine;
  bufAdd(outText, '; routine ' + name + ' (line ' +
         intToStr(locLine(written^.loc)) + ')' + #10);
  if failed then
  begin
    bufAdd(outText, '; unknown: ' + unknownWhy + #10);
    bufFree(script);
    exit;
  end;
  bufAdd(outText, '; assumes: parameters and globals start with values of ' +
                  'their types' + #10);
  if hasVarParams then
    bufAdd(outText, '; assumes: var parameters are different variables' + #10);
  if usesNonLocals then
    bufAdd(outText, '; assumes: no other thread changes globals' + #10);
  bufAdd(outText, '(reset)' + #10 +
    '(set-option :produce-models true)' + #10 +
    '(set-logic ALL)' + #10 +
    '(define-fun pas_div ((a Int) (b Int)) Int' + #10 +
    '  (ite (>= a 0) (div a b) (- (div (- a) b))))' + #10 +
    '(define-fun pas_mod ((a Int) (b Int)) Int (- a (* b (pas_div a b))))' +
    #10);
  bufAddChars(outText, script.data, 0, script.len);
  bufFree(script);
end;

procedure routines(var outText: TBuf; const decls: TPtrList;
                   var seen: TPtrList);
var
  i, k: longint;
  written, f: PDecl;
  done: boolean;
begin
  for i := 0 to decls.count - 1 do
  begin
    written := PDecl(listGet(decls, i));
    if written^.kind <> dkRoutine then
      continue;
    f := written;
    if written^.canonical <> nil then
      f := written^.canonical;
    if f^.isExternal or (f^.body = nil) then
      continue;
    done := false;
    for k := 0 to seen.count - 1 do
      if listGet(seen, k) = pointer(f) then
        done := true;
    if done then
      continue;
    listAdd(seen, f);
    addRoutine(outText, written, f);
    routines(outText, f^.body^.decls, seen);
  end;
end;

{ The statements of the program or of a unit's initialization. }
procedure statements(var outText: TBuf; const name: string; body: PNode);
var
  i: longint;
  any: boolean;
begin
  if body = nil then
    exit;
  any := false;
  for i := 0 to body^.stmts.count - 1 do
    if PNode(listGet(body^.stmts, i))^.kind <> nkEmpty then
      any := true;
  if any then
    bufAdd(outText, '; routine ' + name + ' (line ' +
           intToStr(locLine(body^.b)) + ')' + #10 +
           '; unknown: the statements of a program or unit are not verified ' +
           'yet' + #10);
end;

procedure emitSmtLib(var outText: TBuf; root: PDecl; isoMode,
                     overflowDefault, checksOnly: boolean);
var
  seen: TPtrList;
begin
  isoModulo := isoMode;
  overflowOn := overflowDefault;
  noEnsures := checksOnly;
  listInit(seen);
  if root^.kind = dkProgram then
  begin
    routines(outText, root^.progBlock^.decls, seen);
    statements(outText, '(main program)', root^.progBlock^.body);
  end
  else
  begin
    if root^.iface <> nil then
      routines(outText, root^.iface^.decls, seen);
    if root^.impl <> nil then
    begin
      routines(outText, root^.impl^.decls, seen);
      statements(outText, '(unit initialization)', root^.impl^.body);
    end;
  end;
end;

end.
