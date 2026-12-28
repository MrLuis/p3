{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcverifybits;
{$H+} { strings of any length (DIALECT.md section 2) }
{ A script in bit vectors only: a port of src/verify/BitVectors.cpp, which
  writes the same text, byte for byte.

  Solvers are bad at terms that mix numbers and bit vectors, which is how
  pcverify writes `and`, `or`, `xor` and shifts. Here the numbers of a script
  become bit vectors too. Each term gets as many bits as it can need, from the
  ranges that the script asserts of its constants, so that nothing wraps: a
  term stands for exactly the number it had. What cannot be written that way
  (a number without a range, a quantifier, an array) is left out, and then the
  script says less than the first: "unsat" is still right, "sat" is not. }

interface

uses pcutil;

type
  PBitText = ^TBitText;
  TBitText = record
    text: string;
  end;
  { Checks of a script, written so. }
  TBitScript = record
    text: string;
    { Those it asks, by their place in the script: yes[i] is not nil. }
    checks: TPtrList;
    { Of each of them, not nil: all that is known was written, so that "sat"
      counts. An "unsat" always does. }
    exact: TPtrList;
    asked: TPtrList; { of PBitText: the terms whose values it asks for }
  end;

{ The lines of a script (of PBitText, or any record that starts with a string)
  have operations on bits. }
function hasBits(const lines: TPtrList): boolean;

{ Those of the wanted checks (not nil in the list) that can be written so;
  after each, the values of asks (of PBitText). }
procedure bitVectors(const lines, wanted, asks: TPtrList; var b: TBitScript);

{ The value in the solver's reply for one of asked, as the first script would
  have it: a number, "(- 5)", "true" or "false". '': none was understood. }
function bitValue(const reply: string): string;

{ The words of a text that are terms: "a (and b c)" has two (of PBitText). }
procedure splitTerms(const s: string; var terms: TPtrList);

implementation

const
  { More bits than a term of a routine needs, and than a solver is good at. }
  maxBits = 200;

type
  PNode = ^TNode;
  TNode = record
    atom: string;   { '': a list }
    kids: TPtrList; { of PNode }
  end;
  TTermKind = (tkNone,   { it cannot be written }
               tkBool,
               tkNumber, { two's complement, width bits }
               tkBits);  { a bit vector of the first script }
  TTerm = record
    kind: TTermKind;
    width: longint;
    text: string;
  end;
  TTerms = array[0..63] of TTerm;
  { What is known of a constant, or of an element by its text. }
  PConst = ^TConst;
  TConst = record
    declared, said: boolean; { said: something was said of it }
    pending: boolean;        { a number declared }
    known: TTerm;
  end;
  PLet = ^TLet;
  TLet = record
    name: string;
    term: TTerm;
    next: PLet;
  end;

var
  consts: TPtrList; { of PConst, by the id of its name; nil: none }
  knownCount: longint;
  lets: PLet;
  exact: boolean;   { nothing has been left out }
  script: TBuf;

procedure term(n: PNode; var t: TTerm); forward;

function starts(const s, prefix: string): boolean;
begin
  starts := copy(s, 1, length(prefix)) = prefix;
end;

function kid(n: PNode; i: longint): PNode;
begin
  kid := PNode(listGet(n^.kids, i));
end;

{ A list of count things, the first the word head. }
function isList(n: PNode; const head: string; count: longint): boolean;
begin
  isList := false;
  if n^.kids.count = count then
    isList := kid(n, 0)^.atom = head;
end;

function isNumeral(const s: string): boolean;
var
  i: longint;
begin
  isNumeral := false;
  for i := 1 to length(s) do
    if (s[i] < '0') or (s[i] > '9') then
      exit;
  isNumeral := s <> '';
end;

procedure addNode(n: PNode; var b: TBuf);
var
  i: longint;
begin
  if n^.kids.count = 0 then
  begin
    if n^.atom = '' then
      bufAdd(b, '()')
    else
      bufAdd(b, n^.atom);
    exit;
  end;
  bufAdd(b, '(');
  for i := 0 to n^.kids.count - 1 do
  begin
    if i > 0 then
      bufAdd(b, ' ');
    addNode(kid(n, i), b);
  end;
  bufAdd(b, ')');
end;

function textOf(const b: TBuf): string;
var
  s: string;
  i: longint;
begin
  setLength(s, b.len);
  for i := 1 to length(s) do
    s[i] := bufCharAt(b, i - 1);
  textOf := s;
end;

function nodeText(n: PNode): string;
var
  b: TBuf;
begin
  if n^.kids.count = 0 then
  begin
    if n^.atom = '' then
      exit('()');
    exit(n^.atom);
  end;
  bufInit(b);
  addNode(n, b);
  nodeText := textOf(b);
  bufFree(b);
end;

function parse(const s: string; var at: longint): PNode;
var
  n: PNode;
  from: longint;
begin
  new(n);
  n^.atom := '';
  listInit(n^.kids);
  parse := n;
  while (at <= length(s)) and (s[at] = ' ') do
    at := at + 1;
  if (at <= length(s)) and (s[at] = '(') then
  begin
    at := at + 1;
    while (at <= length(s)) and (s[at] <> ')') do
    begin
      listAdd(n^.kids, parse(s, at));
      while (at <= length(s)) and (s[at] = ' ') do
        at := at + 1;
    end;
    at := at + 1;
    exit;
  end;
  from := at;
  while (at <= length(s)) and (s[at] <> ' ') and (s[at] <> '(') and
        (s[at] <> ')') do
    at := at + 1;
  n^.atom := copy(s, from, at - from);
end;

procedure freeNode(n: PNode);
var
  i: longint;
begin
  for i := 0 to n^.kids.count - 1 do
    freeNode(kid(n, i));
  listFree(n^.kids);
  n^.atom := '';
  dispose(n);
end;

{ How many bits the decimal number has; power: it is a power of two. }
function bitCount(n: string; var power: boolean): longint;
var
  bits, ones, rest, d, i: longint;
  half: string;
begin
  bits := 0;
  ones := 0;
  while n <> '0' do
  begin
    half := '';
    rest := 0;
    for i := 1 to length(n) do
    begin
      d := rest * 10 + ord(n[i]) - ord('0');
      if (d div 2 > 0) or (half <> '') then
        half := half + chr(ord('0') + d div 2);
      rest := d mod 2;
    end;
    ones := ones + rest;
    bits := bits + 1;
    if half = '' then
      n := '0'
    else
      n := half;
  end;
  power := ones = 1;
  bitCount := bits;
end;

function maxOf(a, b: longint): longint;
begin
  if a > b then
    maxOf := a
  else
    maxOf := b;
end;

procedure none(var t: TTerm);
begin
  t.kind := tkNone;
  t.width := 0;
  t.text := '';
end;

procedure setBool(var t: TTerm; const text: string);
begin
  t.kind := tkBool;
  t.width := 0;
  t.text := text;
end;

procedure setNumber(var t: TTerm; width: longint; const text: string);
begin
  none(t);
  if width > maxBits then
    exit;
  t.kind := tkNumber;
  t.width := width;
  t.text := text;
end;

function sortOf(const t: TTerm): string;
begin
  if t.kind = tkBool then
    sortOf := 'Bool'
  else
    sortOf := '(_ BitVec ' + intToStr(t.width) + ')';
end;

{ The number t in width bits, which are not fewer than it has. }
function wide(const t: TTerm; width: longint): string;
begin
  if t.width = width then
    wide := t.text
  else
    wide := '((_ sign_extend ' + intToStr(width - t.width) + ') ' + t.text +
            ')';
end;

{ The low width bits of the number t. }
function low_(const t: TTerm; width: longint): string;
begin
  if t.width <= width then
    low_ := wide(t, width)
  else
    low_ := '((_ extract ' + intToStr(width - 1) + ' 0) ' + t.text + ')';
end;

{ The constant (or the element) called name; nil if there is none, or a new
  one. }
function constOf(const name: string; make: boolean): PConst;
var
  id: longint;
  c: PConst;
begin
  id := intern(name)^.id;
  while consts.count <= id do
    listAdd(consts, nil);
  c := PConst(listGet(consts, id));
  if (c = nil) and make then
  begin
    new(c);
    c^.declared := false;
    c^.said := false;
    c^.pending := false;
    none(c^.known);
    listSet(consts, id, c);
  end;
  constOf := c;
end;

procedure know(const name: string; const t: TTerm; const text: string);
var
  c: PConst;
begin
  c := constOf(name, true);
  if c^.known.kind = tkNone then
    knownCount := knownCount + 1;
  c^.known := t;
  c^.known.text := text;
end;

function isKnown(const name: string): boolean;
var
  c: PConst;
begin
  c := constOf(name, false);
  isKnown := false;
  if c <> nil then
    isKnown := c^.known.kind <> tkNone;
end;

procedure lookUp(const name: string; var t: TTerm);
var
  c: PConst;
begin
  none(t);
  c := constOf(name, false);
  if c <> nil then
    t := c^.known;
end;

{ n is `mod`, `div`, `pas_mod` or `pas_div` of the number x and something: only a
  numeral above 0 is followed (what a division by 0 gives is not defined). }
procedure divided(n: PNode; const x: TTerm; var t: TTerm);
var
  op, by, l, r: string;
  power: boolean;
  b, k, w: longint;
  whole: TTerm;
begin
  none(t);
  op := kid(n, 0)^.atom;
  by := kid(n, 2)^.atom;
  if not isNumeral(by) or (by = '0') then
    exit;
  b := bitCount(by, power);
  if power and (op = 'mod') then { the low bits }
  begin
    if b = 1 then
      setNumber(t, 1, '(_ bv0 1)')
    else
      setNumber(t, b, '((_ zero_extend 1) ' + low_(x, b - 1) + ')');
    exit;
  end;
  if power and (op = 'div') then { rounds down, as a shift does }
  begin
    k := b - 1;
    if k > x.width - 1 then
      k := x.width - 1;
    setNumber(t, x.width - k, '((_ extract ' + intToStr(x.width - 1) + ' ' +
              intToStr(k) + ') ' + x.text + ')');
    exit;
  end;
  w := maxOf(x.width, b + 1) + 1;
  if w > maxBits then
    exit;
  l := wide(x, w);
  r := '(_ bv' + by + ' ' + intToStr(w) + ')';
  whole.kind := tkNumber;
  whole.width := w;
  if op = 'mod' then
    whole.text := '(bvsmod ' + l + ' ' + r + ')'
  else if op = 'pas_mod' then
    whole.text := '(bvsrem ' + l + ' ' + r + ')'
  else
  begin
    if op = 'div' then
      l := '(bvsub ' + l + ' (bvsmod ' + l + ' ' + r + '))';
    whole.text := '(bvsdiv ' + l + ' ' + r + ')';
    setNumber(t, x.width, low_(whole, x.width));
    exit;
  end;
  setNumber(t, b + 1, low_(whole, b + 1));
end;

{ An operation or a comparison of numbers: of the count terms in a. }
procedure numbers(const op: string; const a: TTerms; count: longint;
                  var t: TTerm);
var
  f: string;
  i, w: longint;
  sum: TTerm;
begin
  none(t);
  f := '';
  if op = '+' then
    f := 'bvadd'
  else if op = '-' then
    f := 'bvsub'
  else if op = '*' then
    f := 'bvmul'
  else if op = '<' then
    f := 'bvslt'
  else if op = '<=' then
    f := 'bvsle'
  else if op = '>' then
    f := 'bvsgt'
  else if op = '>=' then
    f := 'bvsge';
  if f = '' then
    exit;
  if (op = '-') and (count = 1) then
  begin
    setNumber(t, a[0].width + 1, '(bvneg ' + wide(a[0], a[0].width + 1) + ')');
    exit;
  end;
  if count < 2 then
    exit;
  if (op = '+') or (op = '-') or (op = '*') then
  begin
    sum := a[0];
    for i := 1 to count - 1 do
    begin
      if op = '*' then
        w := sum.width + a[i].width
      else
        w := maxOf(sum.width, a[i].width) + 1;
      setNumber(t, w, '(' + f + ' ' + wide(sum, w) + ' ' + wide(a[i], w) + ')');
      if t.kind = tkNone then
        exit;
      sum := t;
    end;
    exit;
  end;
  if count <> 2 then
    exit;
  w := maxOf(a[0].width, a[1].width);
  setBool(t, '(' + f + ' ' + wide(a[0], w) + ' ' + wide(a[1], w) + ')');
end;

procedure letTerm(n: PNode; var t: TTerm);
var
  i: longint;
  b: PNode;
  l, before, new_: PLet;
  s: string;
begin
  none(t);
  before := lets;
  new_ := lets;
  s := '(let (';
  for i := 0 to kid(n, 1)^.kids.count - 1 do
  begin
    b := kid(kid(n, 1), i);
    none(t);
    if b^.kids.count = 2 then
      term(kid(b, 1), t);
    if t.kind = tkNone then
      exit;
    if i > 0 then
      s := s + ' ';
    s := s + '(' + kid(b, 0)^.atom + ' ' + t.text + ')';
    new(l);
    l^.name := kid(b, 0)^.atom;
    l^.term := t;
    l^.term.text := l^.name;
    l^.next := new_;
    new_ := l;
  end;
  lets := new_;
  term(kid(n, 2), t);
  lets := before;
  if t.kind <> tkNone then
    t.text := s + ') ' + t.text + ')';
end;

{ (- (mod (+ X H) S) H), where S is twice H, a power of two: the low bits of
  X, with their sign. False: n is something else. }
function wrapped(n: PNode; var t: TTerm): boolean;
var
  m, sum: PNode;
  h: string;
  halfPower, sizePower: boolean;
  bits, size: longint;
  x: TTerm;
begin
  wrapped := false;
  if not isList(n, '-', 3) then
    exit;
  h := kid(n, 2)^.atom;
  m := kid(n, 1);
  if not isNumeral(h) or not isList(m, 'mod', 3) then
    exit;
  sum := kid(m, 1);
  if not isList(sum, '+', 3) or not isNumeral(kid(m, 2)^.atom) then
    exit;
  if kid(sum, 2)^.atom <> h then
    exit;
  bits := bitCount(h, halfPower);
  size := bitCount(kid(m, 2)^.atom, sizePower);
  if not halfPower or not sizePower or (size <> bits + 1) then
    exit;
  wrapped := true;
  term(kid(sum, 1), x);
  if x.kind <> tkNumber then
    none(t)
  else if x.width <= bits then
    t := x
  else
    setNumber(t, bits, low_(x, bits));
end;

{ ((_ int2bv W) X). False: n is something else. }
function toBits(n: PNode; var t: TTerm): boolean;
var
  x: TTerm;
  w, i: longint;
  s: string;
begin
  toBits := false;
  if n^.kids.count <> 2 then
    exit;
  if not isList(kid(n, 0), '_', 3) then
    exit;
  if kid(kid(n, 0), 1)^.atom <> 'int2bv' then
    exit;
  toBits := true;
  none(t);
  term(kid(n, 1), x);
  s := kid(kid(n, 0), 2)^.atom;
  w := 0;
  if isNumeral(s) and (length(s) <= 3) then
    for i := 1 to length(s) do
      w := w * 10 + ord(s[i]) - ord('0');
  if (x.kind <> tkNumber) or (w = 0) or (w > maxBits) then
    exit;
  t.kind := tkBits;
  t.width := w;
  t.text := low_(x, w);
end;

function sameSort(const x, y: TTerm): boolean;
begin
  sameSort := (x.kind = y.kind) and
              ((x.kind <> tkBits) or (x.width = y.width));
end;

function allOf(const a: TTerms; count: longint; kind: TTermKind): boolean;
var
  i: longint;
begin
  allOf := false;
  for i := 0 to count - 1 do
    if a[i].kind <> kind then
      exit;
  allOf := true;
end;

{ The term of n, whose first word is op and the others are terms. }
procedure operation(n: PNode; const op: string; var t: TTerm);
var
  a: TTerms;
  i, count, w: longint;
  s: string;
begin
  none(t);
  count := n^.kids.count - 1;
  if count > 64 then
    exit;
  for i := 1 to count do
  begin
    term(kid(n, i), a[i - 1]);
    if a[i - 1].kind = tkNone then
      exit;
  end;
  if op = 'bv2nat' then
  begin
    if count = 1 then
      if a[0].kind = tkBits then
        setNumber(t, a[0].width + 1, '((_ zero_extend 1) ' + a[0].text + ')');
    exit;
  end;
  if (op = 'bvand') or (op = 'bvor') or (op = 'bvxor') or (op = 'bvshl') then
  begin
    if count = 2 then
      if (a[0].kind = tkBits) and sameSort(a[0], a[1]) then
      begin
        t.kind := tkBits;
        t.width := a[0].width;
        t.text := '(' + op + ' ' + a[0].text + ' ' + a[1].text + ')';
      end;
    exit;
  end;
  if (op = '=') and (count = 2) then
    if sameSort(a[0], a[1]) then
    begin
      w := maxOf(a[0].width, a[1].width);
      setBool(t, '(= ' + wide(a[0], w) + ' ' + wide(a[1], w) + ')');
      exit;
    end;
  if (op = 'ite') and (count = 3) then
    if (a[0].kind = tkBool) and sameSort(a[1], a[2]) then
    begin
      w := maxOf(a[1].width, a[2].width);
      t.kind := a[1].kind;
      t.width := w;
      t.text := '(ite ' + a[0].text + ' ' + wide(a[1], w) + ' ' +
                wide(a[2], w) + ')';
      exit;
    end;
  if (op = 'and') or (op = 'or') or (op = 'not') or (op = '=>') then
  begin
    if not allOf(a, count, tkBool) then
      exit;
    s := '(' + op;
    for i := 0 to count - 1 do
      s := s + ' ' + a[i].text;
    setBool(t, s + ')');
    exit;
  end;
  if not allOf(a, count, tkNumber) then
    exit;
  if ((op = 'mod') or (op = 'div') or (op = 'pas_mod') or
      (op = 'pas_div')) and (count = 2) then
    divided(n, a[0], t)
  else
    numbers(op, a, count, t);
end;

procedure term(n: PNode; var t: TTerm);
var
  power: boolean;
  w: longint;
  l: PLet;
  op: string;
begin
  none(t);
  if n^.kids.count = 0 then
  begin
    if isNumeral(n^.atom) then
    begin
      w := bitCount(n^.atom, power) + 1;
      setNumber(t, w, '(_ bv' + n^.atom + ' ' + intToStr(w) + ')');
      exit;
    end;
    if (n^.atom = 'true') or (n^.atom = 'false') then
    begin
      setBool(t, n^.atom);
      exit;
    end;
    l := lets;
    while l <> nil do
    begin
      if l^.name = n^.atom then
      begin
        t := l^.term;
        exit;
      end;
      l := l^.next;
    end;
    lookUp(n^.atom, t);
    exit;
  end;
  op := kid(n, 0)^.atom;
  if op = 'select' then { (known if the script gave its range) }
  begin
    if lets = nil then
      lookUp(nodeText(n), t);
    exit;
  end;
  if isList(n, 'let', 3) then
  begin
    letTerm(n, t);
    exit;
  end;
  if isList(n, '-', 2) then
    if isNumeral(kid(n, 1)^.atom) then
    begin
      w := bitCount(kid(n, 1)^.atom, power);
      if not power then
        w := w + 1;
      setNumber(t, w, '(bvneg (_ bv' + kid(n, 1)^.atom + ' ' + intToStr(w) +
                '))');
      exit;
    end;
  if wrapped(n, t) then
    exit;
  if toBits(n, t) then
    exit;
  if op <> '' then
    operation(n, op, t);
end;

{ Something is said of the constants in n. }
procedure mention(n: PNode);
var
  c: PConst;
  i: longint;
begin
  if n^.kids.count = 0 then
  begin
    c := constOf(n^.atom, false);
    if c <> nil then
      c^.said := true;
  end;
  for i := 0 to n^.kids.count - 1 do
    mention(kid(n, i));
end;

{ Reads the range that an assertion, (and (<= numeral X) (<= X numeral)), says of a
  constant or of an element that is not known yet, and declares it. }
procedure range(n: PNode);
var
  x, b: PNode;
  name, as_: string;
  c: PConst;
  i, w: longint;
  t: TTerm;
begin
  if not isList(n, 'and', 3) then
    exit;
  if not isList(kid(n, 1), '<=', 3) or not isList(kid(n, 2), '<=', 3) then
    exit;
  x := kid(kid(n, 1), 2);
  name := nodeText(x);
  if (nodeText(kid(kid(n, 2), 1)) <> name) or isKnown(name) then
    exit;
  if x^.kids.count = 0 then
  begin
    c := constOf(name, false);
    if c = nil then
      exit;
    if not c^.pending then
      exit;
  end
  else if kid(x, 0)^.atom <> 'select' then
    exit;
  w := 0;
  for i := 1 to 2 do
  begin
    if i = 1 then
      b := kid(kid(n, 1), 1)
    else
      b := kid(kid(n, 2), 2);
    if not isNumeral(b^.atom) then
    begin
      if not isList(b, '-', 2) then
        exit;
      if not isNumeral(kid(b, 1)^.atom) then
        exit;
    end;
    term(b, t);
    w := maxOf(w, t.width);
  end;
  if w = 0 then
    exit;
  { (an element gets a constant: what is stored in the array is not followed) }
  as_ := name;
  if x^.kids.count > 0 then
  begin
    as_ := 'elem!' + intToStr(knownCount);
    exact := false;
  end;
  t.kind := tkNumber;
  t.width := w;
  know(name, t, as_);
  bufAdd(script, '(declare-const ' + as_ + ' (_ BitVec ' + intToStr(w) + '))' +
         #10);
end;

procedure assertion(n: PNode);
var
  i: longint;
  c: PConst;
  t: TTerm;
  defines, conj: boolean;
  name: string;
begin
  conj := false;
  if n^.kids.count > 1 then
    conj := kid(n, 0)^.atom = 'and';
  if conj then
    range(n);
  { The value of a constant that nothing was said of yet: there always is one,
    so that no solution is lost or won if this is left out. }
  defines := false;
  c := nil;
  if isList(n, '=', 3) then
  begin
    name := kid(n, 1)^.atom;
    c := constOf(name, false);
    if c <> nil then
      if not c^.declared then
        c := nil;
    if c <> nil then
      if not c^.said then
      begin
        mention(kid(n, 2));
        defines := not c^.said;
      end;
  end;
  if not conj then
    mention(n);
  { A constant that is given its value. }
  if c <> nil then
    if c^.pending and (c^.known.kind = tkNone) then
    begin
      term(kid(n, 2), t);
      if t.kind <> tkNumber then
      begin
        exact := exact and defines;
        exit;
      end;
      bufAdd(script, '(define-fun ' + name + ' () ' + sortOf(t) + ' ' + t.text +
             ')' + #10);
      know(name, t, name);
      exit;
    end;
  if conj then
  begin
    for i := 1 to n^.kids.count - 1 do
      assertion(kid(n, i));
    exit;
  end;
  term(n, t);
  if t.kind <> tkBool then
    exact := exact and defines
  else
    bufAdd(script, '(assert ' + t.text + ')' + #10);
end;

{ A line that is not of a check. }
procedure line(const l: string);
var
  n: PNode;
  at: longint;
  name: string;
  c: PConst;
  t: TTerm;
begin
  at := 1;
  if starts(l, '(declare-const ') then
  begin
    n := parse(l, at);
    if n^.kids.count = 3 then
    begin
      name := kid(n, 1)^.atom;
      c := constOf(name, true);
      c^.declared := true;
      c^.said := false;
      if kid(n, 2)^.atom = 'Int' then
        c^.pending := true
      else if kid(n, 2)^.atom = 'Bool' then
      begin
        setBool(t, name);
        know(name, t, name);
        bufAdd(script, l + #10);
      end;
    end;
    freeNode(n);
  end
  else if starts(l, '(define-fun ') and not starts(l, '(define-fun pas_') then
  begin
    n := parse(l, at);
    if n^.kids.count = 5 then
    begin
      name := kid(n, 1)^.atom;
      mention(kid(n, 4));
      term(kid(n, 4), t);
      if (t.kind = tkNumber) or (t.kind = tkBool) then
      begin
        bufAdd(script, '(define-fun ' + name + ' () ' + sortOf(t) + ' ' +
               t.text + ')' + #10);
        know(name, t, name);
      end;
    end;
    freeNode(n);
  end
  else if starts(l, '(assert ') then
  begin
    n := parse(l, at);
    if n^.kids.count = 2 then
      assertion(kid(n, 1));
    freeNode(n);
  end;
end;

function lineAt(const lines: TPtrList; i: longint): string;
begin
  lineAt := PBitText(listGet(lines, i))^.text;
end;

function hasBits(const lines: TPtrList): boolean;
var
  i: longint;
begin
  hasBits := true;
  for i := 0 to lines.count - 1 do
    if not starts(lineAt(lines, i), ';') then
      if pos('((_ int2bv ', lineAt(lines, i)) > 0 then
        exit;
  hasBits := false;
end;

procedure addText(var l: TPtrList; const s: string);
var
  p: PBitText;
begin
  new(p);
  p^.text := s;
  listAdd(l, p);
end;

procedure bitVectors(const lines, wanted, asks: TPtrList; var b: TBitScript);
var
  i, k, next, at: longint;
  n, a: PNode;
  goal, value: TTerm;
  name, values: string;
begin
  listInit(b.checks);
  listInit(b.exact);
  listInit(b.asked);
  listInit(consts);
  knownCount := 0;
  lets := nil;
  exact := true;
  bufInit(script);
  bufAdd(script, '(reset)' + #10);
  if asks.count > 0 then
    bufAdd(script, '(set-option :produce-models true)' + #10);
  bufAdd(script, '(set-logic QF_BV)' + #10);
  next := 0;
  i := 0;
  while i < lines.count do
  begin
    if (lineAt(lines, i) <> '(push 1)') or (i + 4 >= lines.count) then
    begin
      line(lineAt(lines, i));
      i := i + 1;
      continue;
    end;
    none(goal);
    if listGet(wanted, next) <> nil then
    begin
      at := 1;
      n := parse(lineAt(lines, i + 2), at);
      if n^.kids.count = 2 then
        term(kid(n, 1), goal);
      freeNode(n);
    end;
    if goal.kind = tkBool then
    begin
      bufAdd(script, '(push 1)' + #10 + '(assert ' + goal.text + ')' + #10);
      values := '';
      for k := 0 to asks.count - 1 do
      begin
        at := 1;
        a := parse(lineAt(asks, k), at);
        term(a, value);
        freeNode(a);
        if value.kind = tkNone then
          continue;
        { (a name, so that the reply is one line) }
        name := 'ask!' + intToStr(b.asked.count);
        bufAdd(script, '(define-fun ' + name + ' () ' + sortOf(value) + ' ' +
               value.text + ')' + #10);
        values := values + '(get-value (' + name + '))' + #10;
        addText(b.asked, lineAt(asks, k));
      end;
      bufAdd(script, '(check-sat)' + #10 + values + '(pop 1)' + #10);
    end;
    while b.checks.count <= next do
    begin
      listAdd(b.checks, nil);
      listAdd(b.exact, nil);
    end;
    if goal.kind = tkBool then
    begin
      listSet(b.checks, next, listGet(lines, i));
      if exact then
        listSet(b.exact, next, listGet(lines, i));
    end;
    next := next + 1;
    i := i + 5;
  end;
  b.text := textOf(script);
  bufFree(script);
  for i := 0 to consts.count - 1 do
    if listGet(consts, i) <> nil then
    begin
      PConst(listGet(consts, i))^.known.text := '';
      dispose(PConst(listGet(consts, i)));
    end;
  listFree(consts);
end;

{ The number of the bits, in two's complement. }
function numberOf(const bits: string): string;
var
  negative: boolean;
  n: string;
  i, k, d, carry: longint;
begin
  negative := bits[1] = '1';
  n := '0'; { twice the number so far, and the next bit }
  for k := 1 to length(bits) do
  begin
    carry := 0;
    if (bits[k] = '1') <> negative then
      carry := 1;
    for i := length(n) downto 1 do
    begin
      d := (ord(n[i]) - ord('0')) * 2 + carry;
      n[i] := chr(ord('0') + d mod 10);
      carry := d div 10;
    end;
    if carry > 0 then
      n := '1' + n;
  end;
  if not negative then
    exit(n);
  { (the bits were turned round: -1 - n) }
  i := length(n);
  while i > 0 do
  begin
    if n[i] <> '9' then
      break;
    n[i] := '0';
    i := i - 1;
  end;
  if i > 0 then
    n[i] := chr(ord(n[i]) + 1)
  else
    n := '1' + n;
  numberOf := '(- ' + n + ')';
end;

function bitValue(const reply: string): string;
var
  last, first, i, k, d: longint;
  v, bits: string;
begin
  { ((term value)): the value is the last word. }
  last := length(reply);
  while last > 0 do
  begin
    if (reply[last] <> ')') and (reply[last] <> ' ') then
      break;
    last := last - 1;
  end;
  first := last;
  while first > 0 do
  begin
    if (reply[first] = '(') or (reply[first] = ' ') then
      break;
    first := first - 1;
  end;
  v := copy(reply, first + 1, last - first);
  if (v = 'true') or (v = 'false') then
    exit(v);
  bits := '';
  if starts(v, '#b') then
    bits := copy(v, 3, length(v))
  else if starts(v, '#x') then
    for i := 3 to length(v) do
    begin
      d := ord(v[i]);
      if d <= ord('9') then
        d := d - ord('0')
      else
        d := (d or 32) - ord('a') + 10;
      for k := 3 downto 0 do
        bits := bits + chr(ord('0') + ((d shr k) and 1));
    end;
  if bits = '' then
    exit('');
  bitValue := numberOf(bits);
end;

procedure splitTerms(const s: string; var terms: TPtrList);
var
  i, from, depth: longint;
begin
  listInit(terms);
  from := 0;
  depth := 0;
  for i := 1 to length(s) do
  begin
    if s[i] = '(' then
      depth := depth + 1
    else if s[i] = ')' then
      depth := depth - 1;
    if (s[i] = ' ') and (depth = 0) then
    begin
      if from > 0 then
        addText(terms, copy(s, from, i - from));
      from := 0;
    end
    else if from = 0 then
      from := i;
  end;
  if from > 0 then
    addText(terms, copy(s, from, length(s) - from + 1));
end;

end.
