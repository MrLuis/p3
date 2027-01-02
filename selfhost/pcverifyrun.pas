{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcverifyrun;
{$H+} { strings of any length (DIALECT.md section 2) }
{ p3 verify [--solver=PATH] [--timeout=SECONDS] [--mode=MODE] [-I dir]...
  <file|directory>...: what a verifier must prove of each routine, given to an
  SMT solver, and the answers as a report. A port of src/driver/Verify.cpp,
  with the same output. The scripts come from this compiler's --emit-smt,
  whose comments say what else the report needs. }

interface

uses pcsys, pcutil, pcproject, pcreport, pcdriver, pcrunner,
     pcverify, pcverifybits;

{ Runs p3 verify with the arguments from the first-th on (the ones after the
  word "verify"), and exits: 0, or 1 if a check failed, or after an error. }
procedure runVerify(first: longint);

implementation

type
  PStr = ^TStr;
  TStr = record
    text: string;
  end;
  PObligation = ^TObligation;
  TObligation = record
    at: string;       { line:column }
    message: string;
    values: string;   { ' Name=constant' for each unknown it is about }
  end;
  { How each solver exited. }
  PStatuses = ^TStatuses;
  TStatuses = array[0..16777215] of longint;
  PRoutine = ^TRoutine;
  TRoutine = record
    name, line, unknown, ends, keeps: string;
    lines: TPtrList;       { of PStr: its part of the script }
    obligations: TPtrList; { of PObligation }
    assumptions: TPtrList; { of PStr }
    reasons: TPtrList;     { of PStr: unknown, and the others }
    restsOn: TPtrList;     { of PStr: 'Name (line N)' }
    status: string;        { what became of it }
    reached: TPtrList;     { of PReached }
    rests, warned: string; { for --json }
    must: boolean;         { it has [Verified] }
    but: string;           { what keeps it from being what that asks }
    { What is known of its checks: of each, a PStr }
    answers, replies, cached, keys: TPtrList;
    inBits: TPtrList;  { not nil: the answer is that of a script in bit vectors }
    missing: longint;
    hasBits: boolean;  { it is worth asking in bit vectors }
    guesses: TPtrList; { of PGuess }
    found: TPtrList;   { of them, those (not nil) that lines has as invariants }
  end;
  { A guess comment of pcverify: what may be an invariant of the loop at line. }
  PGuess = ^TGuess;
  TGuess = record
    text, line: string;
    exact: boolean;    { it can stand in the source as it is }
  end;
  PNumber = ^TNumber;
  TNumber = record
    value: longint;
  end;
  PPtrList = ^TPtrList;
  { The search for the invariants of the loops of one routine. }
  PSearch = ^TSearch;
  TSearch = record
    r, tried: PRoutine;  { tried: with what is left of the guesses }
    key: string;         { of what was found, in the cache }
    set_: TPtrList;      { the guesses that are left: not nil }
    must: TPtrList;      { the checks that they have to prove: not nil }
    order: TPtrList;     { of PNumber: which to try without, the next one last }
    isCached, settled: boolean;
  end;
  { A reach comment of pcverify: what is asked there, and the answer. }
  PReached = ^TReached;
  TReached = record
    at: string;       { line:column }
    what: string;     { 'requires', 'before F' or 'after F' }
    script, key, answer: string;
  end;
  { A chosen comment of pcverify: what a loop or a call before a check gave any
    value that is known of it, as far as the check depends on it. }
  PChoice = ^TChoice;
  TChoice = record
    line, what, when_: string;
    free_: string;           { ' A B ': nothing is known of these }
    names, constants: TPtrList; { of PStr }
    hasLength: boolean; { a call's result has one (a static array has none) }
  end;
  { A kind of reason (--why-unknown): how many routines have it, and how many
    have no other. }
  PKind = ^TKind;
  TKind = record
    text: string;
    all, only: longint;
  end;
  { A check that failed, whose values are asked for. }
  PFailed = ^TFailed;
  TFailed = record
    r: PRoutine;
    index: longint;
    asked: TPtrList; { (in bit vectors: the terms) }
  end;
  { What a solver is asked of a routine. }
  TForm = (foWeak, foBits, foWhole);
  PAsked = ^TAsked;
  TAsked = record
    r: PRoutine;
    { its checks that are asked, and those of them whose 'sat' counts: not nil }
    checks, counts: TPtrList;
    want: longint;     { how many are asked }
  end;

var
  solver: string;
  proofsPath: string;        { --write-proofs=FILE }
  proofsSeen: TIntMap;
  proofsText: TBuf;
  elisionPath: string;       { --write-elision=FILE: strict }
  elidable: TPtrList;        { of PStr, sorted: the script's hash and the name }
  solverId: string;          { what an answer was given by, for the cache's keys }
  cvc5: boolean;
  seconds: longint;
  optSolver: string;
  optSeconds: longint;
  optJobs: longint;          { solvers at once; 0: the processors, up to 16 }
  optChecksOnly, optJson, optNoCache, optWhyUnknown: boolean;
  whyKinds: TPtrList; { of PKind, sorted by text }
  cacheDir: string;          { '': no cache }
  jsonRoutines: string;
  optMode: string;
  includes: TPtrList; { of PName }
  assumed: TPtrList;  { of PStr, sorted }
  proved, bad, unknown: longint;
  notAsked: longint;  { checks that an earlier run gave up on }
  unmet: longint;     { routines with [Verified] that are not proved }

procedure verifyUsage(f: pointer);
begin
  sysWrite(f, 'usage: p3 verify [--checks-only] [--json] [--solver=PATH] ' +
    '[--timeout=SECONDS]' + #10 +
    '                 [--why-unknown] [--mode=MODE] [-I dir]... ' +
    '<file|directory>...' + #10 +
    '  Proves, with an SMT solver, that the routines cannot fail a check' + #10 +
    '  (overflow, division by zero, ranges, Assert) and that their ensures' + #10 +
    '  hold where their requires do.' + #10 +
    '  --checks-only      what can fail, without the ensures' + #10 +
    '  --json             write the result as JSON' + #10 +
    '  --why-unknown      all that is not understood in each routine, and how' + #10 +
    '                     many routines each kind of it keeps unknown' + #10 +
    '  --solver=PATH      z3 or cvc5 (the one found on the PATH)' + #10 +
    '  --timeout=SECONDS  for each check (5)' + #10 +
    '  --jobs=N           solvers at once (the processors, up to 16)' + #10 +
    '  --no-cache         ask the solver again, keeping no answers' + #10 +
    '  --write-proofs=FILE  write the checks proved, for p3 --audit-proofs' + #10 +
    '  --write-elision=FILE  prove more strictly, and write the routines' + #10 +
    '                     proved, for p3 --felide-proved-checks' + #10 +
    '  --mode=MODE        iso, tp, objfpc or delphi (objfpc, or the project''s)' + #10 +
    '  -I dir             where to look for units, besides the project''s' + #10 +
    '  The project file''s "verify" gives solver, timeout and checksOnly.' + #10);
end;

procedure verifyError(const msg: string);
begin
  sysFlush;
  sysWrite(sysErr, 'p3: error: ' + msg + #10);
end;

procedure stop(code: longint);
begin
  sysFlush;
  sysExit(code);
end;

procedure say(const s: string);
begin
  if optJson then
    exit;
  sysWrite(sysOut, s + #10);
end;

function newStr(const s: string): PStr;
var
  p: PStr;
begin
  new(p);
  p^.text := s;
  newStr := p;
end;

function newNumber(value: longint): PNumber;
var
  n: PNumber;
begin
  new(n);
  n^.value := value;
  newNumber := n;
end;

function strAt(const l: TPtrList; i: longint): string;
begin
  strAt := PStr(listGet(l, i))^.text;
end;

function startsWith(const s, prefix: string): boolean;
begin
  startsWith := copy(s, 1, length(prefix)) = prefix;
end;

function after(const s, prefix: string): string;
begin
  after := copy(s, length(prefix) + 1, length(s));
end;

{ The lines of text, without the empty ones. }
procedure splitLines(const text: string; var lines: TPtrList);
var
  i: longint;
  line: string;
begin
  listInit(lines);
  line := '';
  for i := 1 to length(text) do
    if text[i] = #10 then
    begin
      if line <> '' then
        listAdd(lines, newStr(line));
      line := '';
    end
    else if text[i] <> #13 then
      line := line + text[i];
  if line <> '' then
    listAdd(lines, newStr(line));
end;

{ l is "; guess N is LINE: TEXT" or "; guess N says LINE: TEXT": adds it. }
procedure parseGuess(const l: string; var guesses: TPtrList);
var
  g: PGuess;
  rest: string;
  p: longint;
begin
  rest := after(l, '; guess ');
  rest := copy(rest, pos(' ', rest) + 1, length(rest));
  if not startsWith(rest, 'is ') and not startsWith(rest, 'says ') then
    exit;
  new(g);
  g^.exact := startsWith(rest, 'is ');
  rest := copy(rest, pos(' ', rest) + 1, length(rest));
  p := pos(': ', rest);
  g^.line := copy(rest, 1, p - 1);
  g^.text := copy(rest, p + 2, length(rest));
  listAdd(guesses, g);
end;

{ The routines of what --emit-smt wrote. }
procedure parseScripts(const text: string; var routines: TPtrList);
var
  lines: TPtrList;
  i, p, q: longint;
  l, rest, values: string;
  r: PRoutine;
  o: PObligation;
begin
  listInit(routines);
  splitLines(text, lines);
  r := nil;
  values := '';
  for i := 0 to lines.count - 1 do
  begin
    l := strAt(lines, i);
    if startsWith(l, '; routine ') then
    begin
      rest := after(l, '; routine ');
      p := 0;
      for q := 1 to length(rest) - 6 do
        if copy(rest, q, 7) = ' (line ' then
          p := q;
      new(r);
      r^.name := copy(rest, 1, p - 1);
      r^.line := copy(rest, p + 7, length(rest) - p - 7);
      r^.unknown := '';
      r^.ends := '';
      r^.keeps := '';
      listInit(r^.lines);
      listInit(r^.obligations);
      listInit(r^.assumptions);
      listInit(r^.reasons);
      listInit(r^.restsOn);
      listInit(r^.reached);
      listInit(r^.guesses);
      listInit(r^.found);
      r^.rests := '';
      r^.warned := '';
      r^.must := false;
      r^.but := '';
      listAdd(routines, r);
    end
    else if r <> nil then
    begin
      if startsWith(l, '; unknown: ') then
      begin
        r^.unknown := after(l, '; unknown: ');
        listAdd(r^.reasons, newStr(r^.unknown));
      end
      else if startsWith(l, '; also: ') then
        listAdd(r^.reasons, newStr(after(l, '; also: ')))
      else if l = '; must be proved' then
        r^.must := true
      else if startsWith(l, '; rests on: ') then
        listAdd(r^.restsOn, newStr(after(l, '; rests on: ')))
      else if startsWith(l, '; ends: ') then
        r^.ends := after(l, '; ends: ')
      else if startsWith(l, '; keeps its checks: ') then
        r^.keeps := after(l, '; keeps its checks: ')
      else if startsWith(l, '; assumes: ') then
        listAdd(r^.assumptions, newStr(after(l, '; assumes: ')))
      else if startsWith(l, '; guess ') then
        parseGuess(l, r^.guesses)
      else if startsWith(l, '; values:') then
        values := after(l, '; values:')
      else if startsWith(l, '(echo "') then
      begin
        rest := copy(l, 8, length(l) - 9);
        p := pos(' ', rest);
        new(o);
        o^.at := copy(rest, 1, p - 1);
        o^.message := copy(rest, p + 1, length(rest));
        o^.values := values;
        values := '';
        listAdd(r^.obligations, o);
      end;
      listAdd(r^.lines, newStr(l));
    end;
  end;
end;

{ The i-th of the names and constants of an obligation; false past them. }
function valueAt(const values: string; i: longint;
                 var name, constant: string): boolean;
var
  k, n, eq: longint;
  word: string;
begin
  valueAt := false;
  n := -1;
  word := '';
  for k := 1 to length(values) + 1 do
    if (k > length(values)) or (values[k] = ' ') then
    begin
      if word <> '' then
      begin
        n := n + 1;
        if n = i then
        begin
          eq := pos('=', word);
          name := copy(word, 1, eq - 1);
          constant := copy(word, eq + 1, length(word));
          exit(true);
        end;
      end;
      word := '';
    end
    else
      word := word + values[k];
end;

const
  { What z3 may use (in megabytes), and how it exits when it needs more: what
    it was not asked by then has no answer. }
  solverMemory = '-memory:4096';
  outOfMemory = 101;

{ (include/p3/Support/RunJobs.h, in the library p3LatePasses) }
function p3RunToFiles(args: pointer; count, jobs: longint;
                      status: PStatuses): longint; cdecl;
  external name 'p3_run_to_files';

{ What the solver wrote for each of scripts (of PStr, as replies), and whether
  it ran out of memory (ranOut: 'yes' or ''); false if it could not run. }
function runSolvers(const scripts: TPtrList;
                    var replies, ranOut: TPtrList): boolean;
var
  flat, ins, outs: TPtrList;
  argv: PPCharArray;
  status: PStatuses;
  i: longint;
  b: TBuf;
  ok: boolean;
begin
  listInit(replies);
  listInit(ranOut);
  runSolvers := false;
  if not sysIsExecutable(solver) then
    exit;
  listInit(flat);
  listInit(ins);
  listInit(outs);
  ok := true;
  for i := 0 to scripts.count - 1 do
  begin
    listAdd(ins, newStr(sysTempFile('.smt2')));
    listAdd(outs, newStr(sysTempFile('.out')));
    bufInit(b);
    bufAdd(b, strAt(scripts, i));
    if not sysWriteFile(strAt(ins, i), b.data, b.len) then
      ok := false;
    bufFree(b);
    argAdd(flat, strAt(outs, i));
    argAdd(flat, solver);
    if cvc5 then
    begin
      argAdd(flat, '--incremental');
      argAdd(flat, '--lang=smt2');
      argAdd(flat, '--tlimit-per=' + intToStr(seconds * 1000));
    end
    else
    begin
      argAdd(flat, '-smt2');
      argAdd(flat, solverMemory);
      argAdd(flat, '-t:' + intToStr(seconds * 1000));
    end;
    argAdd(flat, strAt(ins, i));
    listAdd(flat, nil);
  end;
  if ok then
  begin
    getmem(argv, int64(flat.count) * sizeof(pointer));
    {$R-}
    for i := 0 to flat.count - 1 do
      if listGet(flat, i) = nil then
        argv^[i] := nil
      else
        argv^[i] := pchar(PName(listGet(flat, i))^.chars);
    {$R+}
    getmem(status, int64(scripts.count) * sizeof(longint));
    ok := p3RunToFiles(argv, scripts.count, optJobs, status) < 0;
    freemem(argv);
    for i := 0 to scripts.count - 1 do
      if not cvc5 and (status^[i] = outOfMemory) then
        listAdd(ranOut, newStr('yes'))
      else
        listAdd(ranOut, newStr(''));
    freemem(status);
  end;
  for i := 0 to scripts.count - 1 do
  begin
    if ok then
      listAdd(replies, newStr(readText(strAt(outs, i))));
    sysRemoveFile(strAt(ins, i));
    sysRemoveFile(strAt(outs, i));
  end;
  listFree(flat);
  runSolvers := ok;
end;

function isAnswer(const l: string): boolean;
begin
  isAnswer := (l = 'sat') or (l = 'unsat') or (l = 'unknown');
end;

{ The words of l, between spaces and parentheses. }
procedure wordsOf(const l: string; var words: TPtrList);
var
  i, j, n: longint;
begin
  listInit(words);
  n := length(l);
  i := 1;
  while i <= n do
    if (l[i] = ' ') or (l[i] = '(') or (l[i] = ')') then
      i := i + 1
    else
    begin
      j := i;
      while (j <= n) and (l[j] <> ' ') and (l[j] <> '(') and (l[j] <> ')') do
        j := j + 1;
      listAdd(words, newStr(copy(l, i, j - i)));
      i := j;
    end;
end;

function hasText(const l: TPtrList; const s: string): boolean;
var
  i: longint;
begin
  hasText := false;
  for i := 0 to l.count - 1 do
    if PStr(listGet(l, i))^.text = s then
      exit(true);
end;

function readChoice(const l: string): PChoice;
var
  c: PChoice;
  p, q, r, eq, i: longint;
  words: TPtrList;
  head, w: string;
begin
  new(c);
  p := pos('; when: ', l);
  c^.when_ := copy(l, p + 8, length(l));
  head := copy(l, 1, p - 1);
  q := pos('; free:', head);
  c^.free_ := copy(head, q + 7, length(head)) + ' ';
  head := copy(head, 1, q - 1);
  r := pos(':', head);
  p := pos(' ', head);
  c^.line := copy(head, 1, p - 1);
  c^.what := copy(head, p + 1, r - p - 1);
  c^.hasLength := false;
  listInit(c^.names);
  listInit(c^.constants);
  head := copy(head, r + 1, length(head)) + ' ';
  listInit(words);
  p := 1;
  for i := 1 to length(head) do
    if head[i] = ' ' then
    begin
      if i > p then
        listAdd(words, newStr(copy(head, p, i - p)));
      p := i + 1;
    end;
  for i := 0 to words.count - 1 do
  begin
    w := strAt(words, i);
    eq := pos('=', w);
    listAdd(c^.names, newStr(copy(w, 1, eq - 1)));
    if copy(w, 1, eq - 1) = 'Length(' + after(c^.what, 'call ') + ')' then
      c^.hasLength := true;
    listAdd(c^.constants, newStr(copy(w, eq + 1, length(w))));
  end;
  readChoice := c;
end;

{ The constant that an assertion says the value of: '(= C ...)', or
  '(=> path (= C ...))'. }
function definedBy(const l: string): string;
var
  i, j, depth: longint;
begin
  definedBy := '';
  i := 1;
  if startsWith(l, '(=> ') then
  begin
    i := 5;
    depth := 0;
    while (i <= length(l)) and ((depth > 0) or (l[i] <> ' ')) do
    begin
      if l[i] = '(' then
        depth := depth + 1
      else if l[i] = ')' then
        depth := depth - 1;
      i := i + 1;
    end;
    i := i + 1;
  end;
  if copy(l, i, 3) <> '(= ' then
    exit;
  i := i + 3;
  j := i;
  while (j <= length(l)) and (l[j] <> ' ') and (l[j] <> ')') do
    j := j + 1;
  definedBy := copy(l, i, j - i);
end;

{ The choices the check of the obligation index depends on. }
procedure choicesOf(r: PRoutine; index: longint; var choices: TPtrList);
var
  i, k, n, first: longint;
  need, words, all, names, constants: TPtrList;
  l: string;
  c: PChoice;

  procedure addWords;
  var
    j: longint;
  begin
    for j := 0 to words.count - 1 do
      if pos('.', strAt(words, j)) > 0 then
        if not hasText(need, strAt(words, j)) then
          listAdd(need, listGet(words, j));
  end;

begin
  listInit(choices);
  first := 0;
  n := -1;
  i := 0;
  while i < r^.lines.count do
  begin
    if strAt(r^.lines, i) = '(push 1)' then
    begin
      n := n + 1;
      if n = index then
      begin
        first := i;
        break;
      end;
      i := i + 4;
    end;
    i := i + 1;
  end;
  if n <> index then
    exit;
  { the constants the check depends on: those in it, and in what is said of the
    value of one of them }
  listInit(need);
  wordsOf(strAt(r^.lines, first + 2), words);
  addWords;
  listInit(all);
  i := first - 1;
  while i >= 0 do
  begin
    l := strAt(r^.lines, i);
    if l = '(pop 1)' then { (another check) }
      i := i - 4
    else if startsWith(l, '; chosen ') then
      listAdd(all, readChoice(after(l, '; chosen ')))
    else if startsWith(l, '(assert ') then
      if hasText(need, definedBy(after(l, '(assert '))) then
      begin
        wordsOf(l, words);
        addWords;
      end;
    i := i - 1;
  end;
  for i := all.count - 1 downto 0 do
  begin
    c := PChoice(listGet(all, i));
    listInit(names);
    listInit(constants);
    for k := 0 to c^.names.count - 1 do
      if hasText(need, strAt(c^.constants, k)) then
      begin
        listAdd(names, listGet(c^.names, k));
        listAdd(constants, listGet(c^.constants, k));
      end;
    c^.names := names;
    c^.constants := constants;
    if names.count > 0 then
      listAdd(choices, c);
  end;
end;

{ The terms whose values tell what the choices were, each after a space. }
function asksOf(const choices: TPtrList): string;
var
  i, k: longint;
  c: PChoice;
  s: string;
begin
  s := '';
  for i := 0 to choices.count - 1 do
  begin
    c := PChoice(listGet(choices, i));
    for k := 0 to c^.names.count - 1 do
      if pos('[]', strAt(c^.names, k)) = 0 then
        s := s + ' ' + strAt(c^.constants, k);
    if c^.when_ <> 'true' then
      s := s + ' ' + c^.when_;
  end;
  asksOf := s;
end;

{ text with one space after each parenthesis and word. }
function spaced(const text: string): string;
var
  i: longint;
  s: string;
  open_: boolean; { in a word }
begin
  s := '';
  open_ := false;
  for i := 1 to length(text) do
    if (text[i] = '(') or (text[i] = ')') then
    begin
      if open_ then
        s := s + ' ';
      open_ := false;
      s := s + text[i] + ' ';
    end
    else if text[i] = ' ' then
    begin
      if open_ then
        s := s + ' ';
      open_ := false;
    end
    else
    begin
      open_ := true;
      s := s + text[i];
    end;
  if open_ then
    s := s + ' ';
  spaced := s;
end;

{ r's script with only the check of the obligation index, asking for its values
  and those of asks. }
function modelScript(r: PRoutine; index: longint; const asks: string): string;
var
  i, k, n: longint;
  s, l, ask, name, constant: string;
  o: PObligation;
begin
  o := PObligation(listGet(r^.obligations, index));
  ask := '(get-value (';
  k := 0;
  while valueAt(o^.values, k, name, constant) do
  begin
    if k > 0 then
      ask := ask + ' ';
    ask := ask + constant;
    k := k + 1;
  end;
  if k = 0 then
    ask := ask + copy(asks, 2, length(asks)) + '))'
  else
    ask := ask + asks + '))';
  s := '';
  n := 0;
  i := 0;
  while i < r^.lines.count do
  begin
    l := strAt(r^.lines, i);
    if l <> '(push 1)' then
    begin
      s := s + l + #10;
      i := i + 1;
      continue;
    end;
    { a check: push, echo, assert, check-sat, pop }
    if n = index then
    begin
      for k := 0 to 3 do
        s := s + strAt(r^.lines, i + k) + #10;
      exit(s + ask + #10 + strAt(r^.lines, i + 4) + #10);
    end;
    n := n + 1;
    i := i + 5;
  end;
  modelScript := s;
end;

{ The bits of a number as a literal of the reply: "#b0101", "#x1f". }
function bitsOf(const lit: string; var v: int64; var width: longint): boolean;
var
  i, c: longint;
begin
  v := 0;
  width := 0;
  bitsOf := false;
  if (length(lit) <= 2) or (lit[1] <> '#') then
    exit;
  if lit[2] = 'b' then
  begin
    width := length(lit) - 2;
    for i := 3 to length(lit) do
      v := (v shl 1) or (ord(lit[i]) - ord('0'));
    bitsOf := width <= 64;
  end
  else if lit[2] = 'x' then
  begin
    width := 4 * (length(lit) - 2);
    for i := 3 to length(lit) do
    begin
      c := ord(lit[i]);
      if c <= ord('9') then
        c := c - ord('0')
      else
        c := (c or 32) - ord('a') + 10;
      v := (v shl 4) or c;
    end;
    bitsOf := width <= 64;
  end;
end;

{ (fp sign exponent mantissa) of a Double, as its bits: "0x3FF8000000000000",
  or of a Single, "0x3FC00000" (a decimal text could differ between the two compilers; the zeros, the
  infinities and NaNs are named). }
function doubleText(const sign, exp, mant: string): string;
const
  digits = '0123456789ABCDEF';
var
  sv, ev, mv, bits: int64;
  sw, ew, mw, i: longint;
  text: string;
begin
  if not (bitsOf(sign, sv, sw) and bitsOf(exp, ev, ew) and bitsOf(mant, mv, mw)) or
     not (((ew = 11) and (mw = 52)) or ((ew = 8) and (mw = 23))) then
    exit('?');
  if ((ew = 11) and (ev = 2047)) or ((ew = 8) and (ev = 255)) then
  begin
    if mv <> 0 then
      exit('NaN');
    if sv <> 0 then
      exit('-Infinity');
    exit('Infinity');
  end;
  bits := (ev shl mw) or mv;
  if bits = 0 then
  begin
    if sv <> 0 then
      exit('-0.0');
    exit('0.0');
  end;
  bits := bits or (sv shl (ew + mw));
  text := '0x';
  for i := (ew + mw + 1) div 4 - 1 downto 0 do
    text := text + digits[((bits shr (4 * i)) and 15) + 1];
  doubleText := text;
end;

{ The value of constant in the reply to (get-value ...): "((a 1) (b (- 2)))";
  '' if it is not there. }
function valueIn(const reply, constant: string): string;
var
  tokens: TPtrList;
  i, j: longint;
  c: char;
begin
  valueIn := '';
  listInit(tokens);
  i := 1;
  while i <= length(reply) do
  begin
    c := reply[i];
    if (c = '(') or (c = ')') then
    begin
      listAdd(tokens, newStr(c));
      i := i + 1;
    end
    else if c = ' ' then
      i := i + 1
    else
    begin
      j := i;
      while (j <= length(reply)) and (reply[j] <> ' ') and (reply[j] <> '(') and
            (reply[j] <> ')') do
        j := j + 1;
      listAdd(tokens, newStr(copy(reply, i, j - i)));
      i := j;
    end;
  end;
  for i := 0 to tokens.count - 3 do
    if (strAt(tokens, i) = '(') and (strAt(tokens, i + 1) = constant) then
    begin
      if pos('^', constant) > 0 then { (a pointer: only nil is a known one) }
      begin
        if strAt(tokens, i + 2) = '0' then
          valueIn := 'nil'
        else
          valueIn := 'not nil';
      end
      else if strAt(tokens, i + 2) <> '(' then
        valueIn := strAt(tokens, i + 2)
      else if (i + 4 < tokens.count) and (strAt(tokens, i + 3) = '-') then
        valueIn := '-' + strAt(tokens, i + 4)
      else if (i + 7 < tokens.count) and (strAt(tokens, i + 3) = 'fp') then
        valueIn := doubleText(strAt(tokens, i + 4), strAt(tokens, i + 5),
                              strAt(tokens, i + 6))
      else if (i + 4 < tokens.count) and (strAt(tokens, i + 3) = '_') then
      begin
        if strAt(tokens, i + 4) = '+zero' then
          valueIn := '0.0'
        else if strAt(tokens, i + 4) = '-zero' then
          valueIn := '-0.0'
        else if strAt(tokens, i + 4) = '+oo' then
          valueIn := 'Infinity'
        else if strAt(tokens, i + 4) = '-oo' then
          valueIn := '-Infinity'
        else
          valueIn := 'NaN';
      end;
    end;
end;

{ Sorts the names and values of an object, and writes it. }
function jsonValues(var names, values: TPtrList): string;
var
  i, k: longint;
  s: string;
  p: pointer;
begin
  for i := 1 to names.count - 1 do
  begin
    k := i;
    while (k > 0) and (strAt(names, k) < strAt(names, k - 1)) do
    begin
      p := names.items^[k];
      names.items^[k] := names.items^[k - 1];
      names.items^[k - 1] := p;
      p := values.items^[k];
      values.items^[k] := values.items^[k - 1];
      values.items^[k - 1] := p;
      k := k - 1;
    end;
  end;
  s := '';
  for i := 0 to names.count - 1 do
  begin
    { (of names twice, the last value counts) }
    if (i + 1 < names.count) and (strAt(names, i) = strAt(names, i + 1)) then
      continue;
    if s <> '' then
      s := s + ',';
    s := s + jsonString(strAt(names, i)) + ':' + jsonString(strAt(values, i));
  end;
  jsonValues := '{' + s + '}';
end;

{ What the solver said the values are, in what it wrote about one check: ''
  if it gave up this time, and has none. }
function modelReply(const text: string): string;
var
  lines: TPtrList;
  i: longint;
  reply: string;
  seen: boolean;
begin
  reply := '';
  splitLines(text, lines);
  seen := false;
  for i := 0 to lines.count - 1 do
  begin
    if seen then
      reply := reply + strAt(lines, i) + ' ';
    if strAt(lines, i) = 'sat' then
      seen := true;
  end;
  modelReply := reply;
end;

{ The unknowns of a counterexample, from the reply: as 'a = 1, b = 2', and in
  json, the object. }
function counterexample(o: PObligation; const reply: string;
                        var json: string): string;
var
  names, vals: TPtrList;
  name, constant, v, s: string;
  k: longint;
begin
  json := '';
  s := '';
  k := 0;
  listInit(names);
  listInit(vals);
  while valueAt(o^.values, k, name, constant) do
  begin
    v := valueIn(reply, constant);
    if v <> '' then
    begin
      if s <> '' then
        s := s + ', ';
      s := s + name + ' = ' + v;
      listAdd(names, newStr(name));
      listAdd(vals, newStr(v));
    end;
    k := k + 1;
  end;
  counterexample := s;
  if s <> '' then
    json := jsonValues(names, vals);
end;

{ The number that s is, if it is one and at most max. }
function numberIn(const s: string; max: longint; var n: longint): boolean;
var
  i: longint;
begin
  n := 0;
  numberIn := false;
  for i := 1 to length(s) do
  begin
    if (s[i] < '0') or (s[i] > '9') then
      exit;
    n := n * 10 + ord(s[i]) - ord('0');
    if n > max then
      exit;
  end;
  numberIn := s <> '';
end;

{ The answers of earlier runs, one file for each check, named after a hash of
  all the solver is told up to it: an 'unsat' or a 'sat' (with the values it
  gave) holds for the same text whatever the source around it says now. An
  'unknown' is kept with the seconds that were given: it answers a run that
  gives no more. }
function cacheDirectory: string;
var
  v: string;
begin
  cacheDirectory := '';
  if sysGetEnv('P3_CACHE_DIR', v) and (v <> '') then
    exit(v + '/verify');
  if sysGetEnv('XDG_CACHE_HOME', v) and (v <> '') then
    exit(v + '/p3/verify');
  if sysGetEnv('HOME', v) and (v <> '') then
    exit(v + '/.cache/p3/verify');
  if sysGetEnv('LOCALAPPDATA', v) and (v <> '') then
    exit(v + '/p3/verify');
end;

function cacheLoad(const key: string; var answer, reply: string): boolean;
var
  text: string;
  p, q, n, given: longint;
begin
  cacheLoad := false;
  if (cacheDir = '') or not sysIsRegularFile(cacheDir + '/' + key) then
    exit;
  text := readText(cacheDir + '/' + key);
  n := length(text);
  p := pos(#10, text);
  if (p = 0) or (n < p + 3) then
    exit;
  { (a file that is not whole ends without the dot) }
  if copy(text, n - 2, 3) <> #10 + '.' + #10 then
    exit;
  q := n - 2;
  answer := copy(text, 1, p - 1);
  reply := copy(text, p + 1, q - p - 1);
  if (pos(#10, reply) > 0) or not isAnswer(answer) then
    exit;
  if answer = 'unknown' then
  begin
    if not numberIn(reply, 3600, given) or (given < seconds) then
      exit;
  end;
  cacheLoad := true;
end;

procedure cacheStore(const key, answer, reply: string);
var
  b: TBuf;
begin
  if cacheDir = '' then
    exit;
  sysMakeDirs(cacheDir);
  bufInit(b);
  bufAdd(b, answer + #10 + reply + #10 + '.' + #10);
  sysWriteFile(cacheDir + '/' + key, b.data, b.len);
  bufFree(b);
end;

{ The name of each check's answer, in order. }
procedure cacheKeys(r: PRoutine; var keys: TPtrList);
var
  h1, h2: int64;
  i: longint;
  l, values: string;
begin
  listInit(keys);
  { two hashes of different seeds, of what is said so far }
  h1 := feed(firstSeed, solverId);
  h2 := feed(secondSeed, solverId);
  if r^.hasBits then
  begin
    { (an 'unknown' of a p3 that did not ask in bit vectors) }
    h1 := feed(h1, 'bits');
    h2 := feed(h2, 'bits');
  end;
  values := '';
  i := 0;
  while i < r^.lines.count do
  begin
    l := strAt(r^.lines, i);
    if startsWith(l, '; values:') then
      values := l
    else if (l = '(push 1)') and (i + 4 < r^.lines.count) then
    begin
      { (not the echo: the line numbers may move) }
      l := strAt(r^.lines, i + 2);
      listAdd(keys, newStr(hex16(feed(feed(h1, values), l)) +
                           hex16(feed(feed(h2, values), l))));
      values := '';
      i := i + 4;
    end
    else if startsWith(l, '; chosen ') then
    begin
      { (the answer to a check that fails has the values; not the line) }
      l := after(l, '; chosen ');
      l := copy(l, pos(' ', l) + 1, length(l));
      h1 := feed(h1, l);
      h2 := feed(h2, l);
    end
    else if not startsWith(l, ';') then
    begin
      h1 := feed(h1, l);
      h2 := feed(h2, l);
    end;
    i := i + 1;
  end;
end;

{ Has r's script a weaker form (lines that start with "; weaker: ")? }
function hasWeaker(r: PRoutine): boolean;
var
  i: longint;
begin
  hasWeaker := false;
  for i := 0 to r^.lines.count - 1 do
    if startsWith(strAt(r^.lines, i), '; weaker: ') then
      exit(true);
end;

{ r's script without the checks that need no answer; if weak, its weaker form. }
function scriptWithout(r: PRoutine; const answers: TPtrList;
                       weak: boolean): string;
var
  i, n: longint;
  s, l: string;
begin
  s := '';
  n := 0;
  i := 0;
  while i < r^.lines.count do
  begin
    l := strAt(r^.lines, i);
    if l = '(push 1)' then
    begin
      n := n + 1;
      if strAt(answers, n - 1) <> '' then
      begin
        i := i + 5;
        continue;
      end;
    end;
    if weak and startsWith(l, '; weaker: ') then
    begin
      s := s + after(l, '; weaker: ') + #10;
      i := i + 1;
      if not startsWith(strAt(r^.lines, i), '; weaker: ') then
        i := i + 1; { (the definition they stand for) }
      continue;
    end;
    s := s + l + #10;
    i := i + 1;
  end;
  scriptWithout := s;
end;

{ Adds text to the sorted list, once. }
procedure noteIn(var list: TPtrList; const text: string);
var
  i, k: longint;
begin
  i := 0;
  while (i < list.count) and (strAt(list, i) < text) do
    i := i + 1;
  if (i < list.count) and (strAt(list, i) = text) then
    exit;
  listAdd(list, nil);
  for k := list.count - 1 downto i + 1 do
    list.items^[k] := list.items^[k - 1];
  list.items^[i] := newStr(text);
end;

procedure note(const text: string);
begin
  noteIn(assumed, text);
end;

{ The name of all that the solver is told and asked about r, as scriptHash of
  pcverify gives it. }
function routineHash(r: PRoutine): string;
var
  h1, h2: int64;
  i: longint;
begin
  h1 := firstSeed;
  h2 := secondSeed;
  for i := 0 to r^.lines.count - 1 do
    if isTold(strAt(r^.lines, i)) then
    begin
      h1 := feed(h1, strAt(r^.lines, i));
      h2 := feed(h2, strAt(r^.lines, i));
    end;
  routineHash := hex16(h1) + hex16(h2);
end;

{ The --json entry of a routine; the keys sorted, as the C++ p3 writes. }
procedure addEntry(r: PRoutine; const fileName, status, failures: string;
                   checks: longint);
var
  s, sep: string;
  i: longint;
  g: PGuess;
begin
  s := '{';
  if checks >= 0 then
    s := s + '"checks":' + intToStr(checks) + ',';
  if (status = 'proved') and (r^.ends = 'yes') then
    s := s + '"ends":true,'
  else if (status = 'proved') and (r^.ends <> '') then
    s := s + '"ends":false,"endsReason":' + jsonString(r^.ends) + ',';
  if failures <> '' then
    s := s + '"failures":[' + failures + '],';
  s := s + '"file":' + jsonString(fileName);
  sep := ',"found":[';
  for i := 0 to r^.found.count - 1 do
    if listGet(r^.found, i) <> nil then
    begin
      g := PGuess(listGet(r^.guesses, i));
      s := s + sep;
      if g^.exact then
        s := s + '{"exact":true,"line":'
      else
        s := s + '{"exact":false,"line":';
      s := s + g^.line + ',"text":' + jsonString(g^.text) + '}';
      sep := ',';
    end;
  if sep = ',' then
    s := s + ']';
  if (elisionPath <> '') and (status = 'proved') and (r^.keeps <> '') then
    s := s + ',"keepsChecks":' + jsonString(r^.keeps);
  s := s + ',"line":' + r^.line +
       ',"name":' + jsonString(r^.name);
  if r^.unknown <> '' then
  begin
    s := s + ',"reason":' + jsonString(r^.unknown) + ',"reasons":[';
    for i := 0 to r^.reasons.count - 1 do
    begin
      if i > 0 then
        s := s + ',';
      s := s + jsonString(strAt(r^.reasons, i));
    end;
    s := s + ']';
  end;
  if r^.rests <> '' then
    s := s + ',"restsOn":[' + r^.rests + ']';
  s := s + ',"status":"' + status + '"';
  if r^.must then
    if r^.but = '' then
      s := s + ',"verified":true'
    else
      s := s + ',"verified":false';
  if r^.warned <> '' then
    s := s + ',"warnings":[' + r^.warned + ']';
  s := s + '}';
  if jsonRoutines <> '' then
    jsonRoutines := jsonRoutines + ',';
  jsonRoutines := jsonRoutines + s;
end;

{ A reason why a routine is unknown, without what is only true of that routine:
  the line and the names of its variables, fields and routines (those of what
  the language has, as in "a call of 'spancopy'", stay). }
function kindOfReason(const why: string): string;
var
  i, last: longint;
  s, kind: string;
  quoted: boolean;
  lowered: string;
begin
  last := 0;
  for i := 1 to length(why) - 6 do
    if copy(why, i, 7) = ' (line ' then
      last := i;
  s := why;
  if last > 0 then
    s := copy(why, 1, last - 1);
  if (pos(''', which', s) = 0) and (pos(''': ', s) = 0) and
     (pos(': ''', s) = 0) and (pos(''' in a contract', s) = 0) and
     (pos('type: ''', s) = 0) and not startsWith(s, 'the field ''') and
     not startsWith(s, 'passing ') then
  begin
    lowered := ''; { (SetLength and setlength are one) }
    for i := 1 to length(s) do
      if (s[i] >= 'A') and (s[i] <= 'Z') then
        lowered := lowered + chr(ord(s[i]) + 32)
      else
        lowered := lowered + s[i];
    exit(lowered);
  end;
  kind := '';
  quoted := false;
  for i := 1 to length(s) do
    if s[i] = '''' then
    begin
      quoted := not quoted;
      if quoted then
        kind := kind + '''...''';
    end
    else if not quoted then
      kind := kind + s[i];
  kindOfReason := kind;
end;

{ Counts the reasons of r. }
procedure countReasons(r: PRoutine);
var
  i, at, n: longint;
  kinds: TPtrList; { of PStr, sorted }
  k: PKind;
  text: string;
begin
  listInit(kinds);
  for i := 0 to r^.reasons.count - 1 do
    noteIn(kinds, kindOfReason(strAt(r^.reasons, i)));
  for i := 0 to kinds.count - 1 do
  begin
    text := strAt(kinds, i);
    at := 0;
    while at < whyKinds.count do
    begin
      if PKind(listGet(whyKinds, at))^.text >= text then
        break;
      at := at + 1;
    end;
    k := nil;
    if at < whyKinds.count then
      k := PKind(listGet(whyKinds, at));
    if k <> nil then
      if k^.text <> text then
        k := nil;
    if k = nil then
    begin
      new(k);
      k^.text := text;
      k^.all := 0;
      k^.only := 0;
      listAdd(whyKinds, k);
      for n := whyKinds.count - 1 downto at + 1 do
        whyKinds.items^[n] := whyKinds.items^[n - 1];
      whyKinds.items^[at] := k;
    end;
    k^.all := k^.all + 1;
    if kinds.count = 1 then
      k^.only := k^.only + 1;
  end;
end;

{ The table of --why-unknown: the kinds that a change would win first, then
  those that most routines have, then by text. }
procedure sayKinds;
var
  i, n: longint;
  k, other: PKind;

  function column(v: longint): string;
  var
    s: string;
  begin
    s := intToStr(v);
    while length(s) < 6 do
      s := ' ' + s;
    column := s;
  end;

begin
  { (an insertion sort, which keeps the order of equal ones) }
  for i := 1 to whyKinds.count - 1 do
  begin
    k := PKind(listGet(whyKinds, i));
    n := i;
    while n > 0 do
    begin
      other := PKind(listGet(whyKinds, n - 1));
      if (other^.only > k^.only) or
         ((other^.only = k^.only) and (other^.all >= k^.all)) then
        break;
      whyKinds.items^[n] := other;
      n := n - 1;
    end;
    whyKinds.items^[n] := k;
  end;
  say('why unknown: the routines that have only this reason, and all that ' +
      'have it');
  for i := 0 to whyKinds.count - 1 do
  begin
    k := PKind(listGet(whyKinds, i));
    say(column(k^.only) + ' ' + column(k^.all) + '  ' + k^.text);
  end;
end;

function hasRoutine(const list: TPtrList; r: PRoutine): boolean;
var
  i: longint;
begin
  hasRoutine := false;
  for i := 0 to list.count - 1 do
    if listGet(list, i) = pointer(r) then
      exit(true);
end;

{ --write-proofs: o of the file fname was proved. }
procedure noteProof(const fname: string; o: PObligation);
var
  kind, abs, line: string;
  id: int64;
begin
  kind := checkKind(o^.message);
  if (proofsPath = '') or (kind = '') then
    exit;
  abs := fname;
  if not sysIsAbsolutePath(abs) then
    abs := pathJoin(sysGetCwd, abs);
  line := abs + ':' + o^.at + ' ' + kind;
  id := intern(line)^.id;
  if mapHas(proofsSeen, id) then
    exit;
  mapPut(proofsSeen, id, @proofsSeen);
  bufAdd(proofsText, line + #10);
end;

{ What earlier runs know of r's checks. }
procedure recall(r: PRoutine);
var
  i: longint;
  answer, reply: string;
begin
  listInit(r^.answers);
  listInit(r^.replies);
  listInit(r^.cached);
  listInit(r^.keys);
  listInit(r^.inBits);
  r^.missing := 0;
  r^.hasBits := false;
  if (r^.unknown <> '') or (r^.obligations.count = 0) then
    exit;
  r^.hasBits := hasBits(r^.lines);
  cacheKeys(r, r^.keys);
  for i := 0 to r^.obligations.count - 1 do
  begin
    answer := '';
    reply := '';
    if cacheLoad(strAt(r^.keys, i), answer, reply) then
      listAdd(r^.cached, newStr('yes'))
    else
    begin
      answer := '';
      reply := '';
      listAdd(r^.cached, newStr(''));
      r^.missing := r^.missing + 1;
    end;
    listAdd(r^.answers, newStr(answer));
    listAdd(r^.replies, newStr(reply));
    listAdd(r^.inBits, nil);
  end;
end;

{ Takes what the solver wrote about the checks asked in a; if it ran out of
  memory (short), it gave up on the rest. False (reported) if it is not an
  answer to each. }
function take(a: PAsked; const text: string; form: TForm;
              short: boolean): boolean;
var
  r: PRoutine;
  lines, said: TPtrList;
  i, k, answered: longint;
  l, answer: string;
begin
  take := false;
  r := a^.r;
  splitLines(text, lines);
  listInit(said);
  for i := 0 to lines.count - 1 do
  begin
    l := strAt(lines, i);
    { z3's time can end in another command than a check, even in the (push)
      before one: what it says after that is about something else. }
    if not cvc5 and startsWith(l, '(error') and
       (copy(l, length(l) - 11, 12) = ': canceled")') then
    begin
      short := true;
      break;
    end;
    if startsWith(l, '(error') then
    begin
      verifyError('the solver rejected what p3 wrote for ' + r^.name + ': ' +
                  l);
      exit;
    end;
    if isAnswer(l) then
      listAdd(said, newStr(l));
  end;
  answered := said.count;
  if short then
    while said.count < a^.want do
      listAdd(said, newStr('unknown'));
  if said.count <> a^.want then
  begin
    l := '';
    if lines.count > 0 then
      l := ': ' + strAt(lines, 0);
    verifyError('the solver answered ' + intToStr(said.count) + ' of ' +
                intToStr(a^.want) + ' checks of ' + r^.name + l);
    exit;
  end;
  k := 0;
  for i := 0 to r^.answers.count - 1 do
    if listGet(a^.checks, i) <> nil then
    begin
      answer := strAt(said, k);
      k := k + 1;
      if (form <> foWhole) and (answer <> 'unsat') and
         ((answer <> 'sat') or (listGet(a^.counts, i) = nil)) then
        continue;
      PStr(listGet(r^.answers, i))^.text := answer;
      if form = foBits then
        listSet(r^.inBits, i, r);
      r^.missing := r^.missing - 1;
      if answer = 'unsat' then
        cacheStore(strAt(r^.keys, i), answer, '')
      else if (answer = 'unknown') and (k <= answered) then
        cacheStore(strAt(r^.keys, i), answer, intToStr(seconds));
    end;
  take := true;
end;

{ The checks of r that have no answer yet, for the form: which, and the
  script. False: there are none. }
function asking(r: PRoutine; form: TForm; var a: PAsked;
                var script: string): boolean;
var
  i: longint;
  none: TPtrList;
  b: TBitScript;
begin
  asking := false;
  if (r^.missing = 0) or ((form = foWeak) and not hasWeaker(r)) or
     ((form = foBits) and not r^.hasBits) then
    exit;
  new(a);
  a^.r := r;
  a^.want := 0;
  listInit(a^.checks);
  listInit(a^.counts);
  for i := 0 to r^.answers.count - 1 do
  begin
    if strAt(r^.answers, i) = '' then
      listAdd(a^.checks, r)
    else
      listAdd(a^.checks, nil);
    if form = foWhole then
      listAdd(a^.counts, r)
    else
      listAdd(a^.counts, nil);
  end;
  if form = foBits then
  begin
    listInit(none);
    bitVectors(r^.lines, a^.checks, none, b);
    a^.checks := b.checks;
    a^.counts := b.exact;
    script := b.text;
  end
  else
    script := scriptWithout(r, r^.answers, form = foWeak);
  for i := 0 to a^.checks.count - 1 do
    if listGet(a^.checks, i) <> nil then
      a^.want := a^.want + 1;
  asking := a^.want > 0;
end;

{ modelScript in bit vectors only; asked: the terms whose values it asks for. }
function bitModel(r: PRoutine; index: longint; const asks: string;
                  var asked: TPtrList): string;
var
  i: longint;
  wanted, terms: TPtrList;
  name, constant, all: string;
  b: TBitScript;
begin
  listInit(wanted);
  for i := 0 to r^.obligations.count - 1 do
    if i = index then
      listAdd(wanted, r)
    else
      listAdd(wanted, nil);
  all := '';
  i := 0;
  while valueAt(PObligation(listGet(r^.obligations, index))^.values, i, name,
                constant) do
  begin
    all := all + ' ' + constant;
    i := i + 1;
  end;
  splitTerms(all + asks, terms);
  bitVectors(r^.lines, wanted, terms, b);
  asked := b.asked;
  bitModel := b.text;
end;

{ The reply to a bitModel, as if it had been asked for numbers. }
function bitReply(const text: string; const asked: TPtrList): string;
var
  lines: TPtrList;
  i, next: longint;
  s, value: string;
  seen: boolean;
begin
  s := '';
  splitLines(text, lines);
  seen := false;
  next := 0;
  for i := 0 to lines.count - 1 do
  begin
    if seen and (next < asked.count) then
    begin
      value := bitValue(strAt(lines, i));
      if value <> '' then
        s := s + '(' + strAt(asked, next) + ' ' + value + ') ';
      next := next + 1;
    end;
    if strAt(lines, i) = 'sat' then
      seen := true;
  end;
  bitReply := s;
end;

{ Asks the solver for the answers that are missing, of all the routines at
  once. False (reported) if it could not be used. }
function ask(const routines: TPtrList): boolean;
var
  asked, scripts, replies, ranOut, choices: TPtrList;
  n, i: longint;
  r: PRoutine;
  f: PFailed;
  form: TForm;
  a: PAsked;
  asks, script, reply: string;
begin
  ask := false;
  { First without the exact meaning of operations on bits, which can keep a
    solver from what does not need it. Only "unsat" counts then: it knows
    less than is true, so it proves nothing false, but a "sat" may be. Then
    those of a routine with such operations in bit vectors only, which solvers
    are good at, and last as they are. }
  for form := foWeak to foWhole do
  begin
    listInit(asked);
    listInit(scripts);
    for n := 0 to routines.count - 1 do
    begin
      r := PRoutine(listGet(routines, n));
      if asking(r, form, a, script) then
      begin
        listAdd(asked, a);
        listAdd(scripts, newStr(script));
      end;
    end;
    if asked.count = 0 then
      continue;
    if not runSolvers(scripts, replies, ranOut) then
    begin
      verifyError('cannot run ''' + solver + '''');
      exit;
    end;
    for n := 0 to asked.count - 1 do
      if not take(PAsked(listGet(asked, n)), strAt(replies, n), form,
                  strAt(ranOut, n) <> '') then
        exit;
  end;
  { The values of each check that fails. }
  listInit(asked);
  listInit(scripts);
  for n := 0 to routines.count - 1 do
  begin
    r := PRoutine(listGet(routines, n));
    for i := 0 to r^.answers.count - 1 do
      if (strAt(r^.answers, i) = 'sat') and (strAt(r^.cached, i) = '') then
      begin
        choicesOf(r, i, choices);
        asks := asksOf(choices);
        if (PObligation(listGet(r^.obligations, i))^.values = '') and
           (asks = '') then
        begin
          cacheStore(strAt(r^.keys, i), 'sat', '');
          continue;
        end;
        new(f);
        f^.r := r;
        f^.index := i;
        listAdd(asked, f);
        if listGet(r^.inBits, i) <> nil then
          script := bitModel(r, i, asks, f^.asked)
        else
          script := modelScript(r, i, asks);
        listAdd(scripts, newStr(script));
      end;
  end;
  ask := true;
  if (asked.count = 0) or not runSolvers(scripts, replies, ranOut) then
    exit; { (without the values) }
  for n := 0 to asked.count - 1 do
  begin
    f := PFailed(listGet(asked, n));
    if listGet(f^.r^.inBits, f^.index) <> nil then
      reply := bitReply(strAt(replies, n), f^.asked)
    else
      reply := modelReply(strAt(replies, n));
    PStr(listGet(f^.r^.replies, f^.index))^.text := reply;
    if reply <> '' then
      cacheStore(strAt(f^.r^.keys, f^.index), 'sat',
                 strAt(f^.r^.replies, f^.index));
  end;
end;

{ Is l a line "; guess N asked: T" or "; guess N given: T" of a script? }
function readGuess(const l: string; var index: longint; var asked: boolean;
                   var claim: string): boolean;
var
  p: longint;
  rest: string;
begin
  readGuess := false;
  if not startsWith(l, '; guess ') then
    exit;
  rest := after(l, '; guess ');
  p := pos(' ', rest);
  if p < 2 then
    exit;
  if not numberIn(copy(rest, 1, p - 1), 1000000, index) then
    exit;
  rest := copy(rest, p + 1, length(rest));
  asked := startsWith(rest, 'asked: ');
  if not asked and not startsWith(rest, 'given: ') then
    exit;
  claim := copy(rest, 8, length(rest));
  readGuess := true;
end;

const
  maxSearch = 1; { seconds for each question of a search: there are many, most easy }

{ How many of flags (not nil) there are. }
function countIn(const flags: TPtrList): longint;
var
  i, n: longint;
begin
  n := 0;
  for i := 0 to flags.count - 1 do
    if listGet(flags, i) <> nil then
      n := n + 1;
  countIn := n;
end;

function provedOf(r: PRoutine): longint;
var
  i, n: longint;
begin
  n := 0;
  for i := 0 to r^.answers.count - 1 do
    if strAt(r^.answers, i) = 'unsat' then
      n := n + 1;
  provedOf := n;
end;

{ r with the guesses in found as invariants (what was asked of them was
  proved), and the answers that are known: what was proved without them is. }
function withFound(r: PRoutine; const found: TPtrList): PRoutine;
var
  t: PRoutine;
  i, index: longint;
  asked, is_: boolean;
  claim: string;
begin
  new(t);
  t^ := r^;
  listInit(t^.lines);
  for i := 0 to r^.lines.count - 1 do
  begin
    is_ := readGuess(strAt(r^.lines, i), index, asked, claim);
    if is_ then
      is_ := listGet(found, index) <> nil;
    if is_ then
      listAdd(t^.lines, newStr('(assert ' + claim + ')'))
    else
      listAdd(t^.lines, listGet(r^.lines, i));
  end;
  listInit(t^.found);
  for i := 0 to found.count - 1 do
    listAdd(t^.found, listGet(found, i));
  recall(t);
  for i := 0 to t^.answers.count - 1 do
    if (strAt(r^.answers, i) = 'unsat') and (strAt(t^.answers, i) <> 'unsat') then
    begin
      if strAt(t^.answers, i) = '' then
        t^.missing := t^.missing - 1;
      PStr(listGet(t^.answers, i))^.text := 'unsat';
      cacheStore(strAt(t^.keys, i), 'unsat', '');
    end;
  withFound := t;
end;

{ What asks whether each guess of f but without (-1: none) holds where it has
  to, if all of them do elsewhere, and the checks that they have to prove.
  about: the guess that each question is about (of PNumber, -1: a check). }
function searchScript(f: PSearch; without: longint;
                      var about: TPtrList): string;
var
  r: PRoutine;
  i, k, n, index: longint;
  asked: boolean;
  s, l, claim: string;
begin
  listInit(about);
  r := f^.r;
  s := '';
  n := 0;
  i := 0;
  while i < r^.lines.count do
  begin
    l := strAt(r^.lines, i);
    if l = '(push 1)' then
    begin
      if n < f^.must.count then
        if listGet(f^.must, n) <> nil then
        begin
          for k := i to i + 4 do
            s := s + strAt(r^.lines, k) + #10;
          listAdd(about, newNumber(-1));
        end;
      n := n + 1;
      i := i + 4;
    end
    else if readGuess(l, index, asked, claim) then
    begin
      if (listGet(f^.set_, index) <> nil) and (index <> without) then
      begin
        if asked then
        begin
          s := s + '(push 1)' + #10 + '(assert (not ' + claim + '))' + #10 +
               '(check-sat)' + #10 + '(pop 1)' + #10;
          listAdd(about, newNumber(index));
        end;
        s := s + '(assert ' + claim + ')' + #10;
      end;
    end
    else if startsWith(l, '; weaker: ') then
    begin
      s := s + after(l, '; weaker: ') + #10;
      if not startsWith(strAt(r^.lines, i + 1), '; weaker: ') then
        i := i + 1; { (as in scriptWithout) }
    end
    else if not startsWith(l, ';') then
      s := s + l + #10;
    i := i + 1;
  end;
  searchScript := s;
end;

{ The answers in what a solver wrote, count of them (what has none is
  'unknown'). }
procedure answersIn(const text: string; count: longint; var said: TPtrList);
var
  lines: TPtrList;
  i: longint;
begin
  listInit(said);
  splitLines(text, lines);
  for i := 0 to lines.count - 1 do
  begin
    if startsWith(strAt(lines, i), '(error') then { (see take) }
      break;
    if isAnswer(strAt(lines, i)) and (said.count < count) then
      listAdd(said, listGet(lines, i));
  end;
  while said.count < count do
    listAdd(said, newStr('unknown'));
end;

{ Asks a question about each routine of all that is not done (settling: which
  guesses are kept; else which are not needed). False: there is none. }
function searchStep(const all: TPtrList; settling: boolean): boolean;
var
  who, scripts, abouts, replies, ranOut, said, about: TPtrList;
  i, k, without, given: longint;
  f: PSearch;
  ok, wanted: boolean;
  p: PPtrList;
begin
  listInit(who);
  listInit(scripts);
  listInit(abouts);
  for i := 0 to all.count - 1 do
  begin
    f := PSearch(listGet(all, i));
    if f^.isCached or (countIn(f^.set_) = 0) then
      continue;
    without := -1;
    if settling then
      wanted := not f^.settled
    else
    begin
      wanted := f^.order.count > 0;
      if wanted then
        without := PNumber(listGet(f^.order, f^.order.count - 1))^.value;
    end;
    if not wanted then
      continue;
    listAdd(who, f);
    listAdd(scripts, newStr(searchScript(f, without, about)));
    new(p);
    p^ := about;
    listAdd(abouts, p);
  end;
  searchStep := who.count > 0;
  if who.count = 0 then
    exit;
  given := seconds;
  if seconds > maxSearch then
    seconds := maxSearch;
  ok := runSolvers(scripts, replies, ranOut);
  seconds := given;
  for i := 0 to who.count - 1 do
  begin
    f := PSearch(listGet(who, i));
    about := PPtrList(listGet(abouts, i))^;
    if ok then
      answersIn(strAt(replies, i), about.count, said)
    else
      answersIn('', about.count, said);
    if settling then
    begin
      f^.settled := true;
      for k := 0 to about.count - 1 do
        if strAt(said, k) <> 'unsat' then
        begin
          listSet(f^.set_, PNumber(listGet(about, k))^.value, nil);
          f^.settled := false;
        end;
    end
    else
    begin
      wanted := false;
      for k := 0 to about.count - 1 do
        if strAt(said, k) <> 'unsat' then
          wanted := true;
      if not wanted then
        listSet(f^.set_, PNumber(listGet(f^.order,
                                         f^.order.count - 1))^.value, nil);
      f^.order.count := f^.order.count - 1;
    end;
  end;
end;

{ Proves the routines again, with what is left of their guesses (known: with
  those that an earlier run found, whose answers it kept too). False: the solver
  could not be used. }
function searchAgain(const all: TPtrList; known: boolean): boolean;
var
  tried: TPtrList;
  i, given: longint;
  f: PSearch;
begin
  listInit(tried);
  for i := 0 to all.count - 1 do
  begin
    f := PSearch(listGet(all, i));
    if (countIn(f^.set_) = 0) or (f^.isCached <> known) then
      continue;
    f^.tried := withFound(f^.r, f^.set_);
    listAdd(tried, f^.tried);
  end;
  given := seconds;
  if not known and (seconds > maxSearch) then
    seconds := maxSearch;
  searchAgain := ask(tried);
  seconds := given;
end;

{ The search for the invariants of r: what an earlier run found, or all its
  guesses. }
function newSearch(r: PRoutine): PSearch;
var
  f: PSearch;
  i, index, n: longint;
  h1, h2: int64;
  asked: boolean;
  l, claim, answer, reply, word: string;
begin
  new(f);
  f^.r := r;
  listInit(f^.set_);
  listInit(f^.must);
  listInit(f^.order);
  f^.tried := nil;
  f^.settled := false;
  h1 := feed(feed(firstSeed, solverId), 'guesses');
  h2 := feed(feed(secondSeed, solverId), 'guesses');
  for i := 0 to r^.lines.count - 1 do
  begin
    l := strAt(r^.lines, i);
    { (not the lines, which may move) }
    if startsWith(l, ';') then
      asked := readGuess(l, index, asked, claim)
    else
      asked := not startsWith(l, '(echo ');
    if asked then
    begin
      h1 := feed(h1, l);
      h2 := feed(h2, l);
    end;
  end;
  f^.key := hex16(h1) + hex16(h2);
  answer := '';
  reply := '';
  f^.isCached := cacheLoad(f^.key, answer, reply);
  for i := 0 to r^.guesses.count - 1 do
    if f^.isCached then
      listAdd(f^.set_, nil)
    else
      listAdd(f^.set_, r);
  if f^.isCached and (answer = 'sat') then
  begin
    word := '';
    for i := 1 to length(reply) + 1 do
      if i > length(reply) then
      begin
        if numberIn(word, r^.guesses.count - 1, n) then
          listSet(f^.set_, n, r);
      end
      else if reply[i] = ' ' then
      begin
        if numberIn(word, r^.guesses.count - 1, n) then
          listSet(f^.set_, n, r);
        word := '';
      end
      else
        word := word + reply[i];
  end;
  newSearch := f;
end;

{ Routines that are not proved may lack an invariant: looks for some among the
  guesses of the encoder. First those that every loop keeps, if they are all
  taken to hold when an iteration starts: without those that are not kept the
  others are asked again, until all are. So a routine with them is as good as
  one where they are written. Then, if more is proved with them, which of them
  are not needed. False: the solver could not be used. }
function findInvariants(const routines: TPtrList): boolean;
var
  all: TPtrList;
  i, k, pass: longint;
  r, t: PRoutine;
  f: PSearch;
  numbers: string;
begin
  findInvariants := false;
  listInit(all);
  for i := 0 to routines.count - 1 do
  begin
    r := PRoutine(listGet(routines, i));
    if (r^.answers.count > 0) and (r^.guesses.count > 0) and
       (provedOf(r) < r^.answers.count) then
      listAdd(all, newSearch(r));
  end;
  while searchStep(all, true) do
    ;
  if not searchAgain(all, true) then
    exit;
  if not searchAgain(all, false) then
    exit;
  for i := 0 to all.count - 1 do
  begin
    f := PSearch(listGet(all, i));
    if f^.isCached or (countIn(f^.set_) = 0) then
      continue;
    r := f^.r;
    for k := 0 to r^.answers.count - 1 do
      if (strAt(r^.answers, k) <> 'unsat') and
         (strAt(f^.tried^.answers, k) = 'unsat') then
        listAdd(f^.must, r)
      else
        listAdd(f^.must, nil);
    if countIn(f^.must) = 0 then
    begin
      for k := 0 to f^.set_.count - 1 do
        listSet(f^.set_, k, nil);
      continue;
    end;
    { (those in words go before the others, and the later first) }
    for pass := 0 to 1 do
      for k := 0 to f^.set_.count - 1 do
        if listGet(f^.set_, k) <> nil then
          if PGuess(listGet(r^.guesses, k))^.exact = (pass = 0) then
            listAdd(f^.order, newNumber(k));
  end;
  while searchStep(all, false) do
    ;
  for i := 0 to all.count - 1 do
  begin
    f := PSearch(listGet(all, i));
    r := f^.r;
    if not f^.isCached then
    begin
      numbers := '';
      for k := 0 to f^.set_.count - 1 do
        if listGet(f^.set_, k) <> nil then
        begin
          if numbers <> '' then
            numbers := numbers + ' ';
          numbers := numbers + intToStr(k);
        end;
      { (nothing: the solver may have given up, and may not with more time) }
      if numbers = '' then
        cacheStore(f^.key, 'unknown', intToStr(seconds))
      else
        cacheStore(f^.key, 'sat', numbers);
      { Without those that were not needed the answers are the same: the values
        that make a check fail do so when less is known. (One that the solver
        gave up on had all its time without them.) }
      if numbers <> '' then
      begin
        t := withFound(r, f^.set_);
        t^.answers := f^.tried^.answers;
        t^.replies := f^.tried^.replies;
        t^.inBits := f^.tried^.inBits;
        for k := 0 to t^.answers.count - 1 do
        begin
          PStr(listGet(t^.cached, k))^.text := '';
          numbers := '';
          if strAt(t^.answers, k) = 'sat' then
            numbers := strAt(t^.replies, k)
          else if strAt(t^.answers, k) = 'unknown' then
            numbers := intToStr(seconds);
          cacheStore(strAt(t^.keys, k), strAt(t^.answers, k), numbers);
        end;
        f^.tried := t;
      end;
    end;
    if countIn(f^.set_) = 0 then
      continue;
    t := f^.tried;
    if provedOf(t) > provedOf(r) then
      r^ := t^;
  end;
  findInvariants := true;
end;

{ What the solver chose, from its reply, in words (chose, why) and for --json. }
procedure tellChoices(const choices: TPtrList; const reply: string;
                      var chose, why, json: string);
var
  i, k: longint;
  c: PChoice;
  all, name, w, v, vars_, unknown_, free_, one, routine: string;
  isCall, isReal, isCounter, isArray: boolean;
  keep, seen, names, vals, whys: TPtrList;
  kept: TPtrList; { of PStr: the names of each choice that count, ' 0 2 ' }
begin
  chose := '';
  why := '';
  json := '';
  all := spaced(reply);
  { one on a way that was not taken says nothing, and of the same loop or call
    met twice, the last counts }
  listInit(seen);
  listInit(keep);
  listInit(kept);
  for i := choices.count - 1 downto 0 do
  begin
    c := PChoice(listGet(choices, i));
    if c^.when_ <> 'true' then
      if pos('( ' + spaced(c^.when_) + 'true )', all) = 0 then
        continue;
    w := ' ';
    for k := 0 to c^.names.count - 1 do
    begin
      v := c^.line + ' ' + c^.what + ' ' + strAt(c^.names, k);
      if not hasText(seen, v) then
      begin
        listAdd(seen, newStr(v));
        w := w + intToStr(k) + ' ';
      end;
    end;
    if w <> ' ' then
    begin
      listAdd(keep, c);
      listAdd(kept, newStr(w));
    end;
  end;
  listInit(whys);
  for i := keep.count - 1 downto 0 do
  begin
    c := PChoice(listGet(keep, i));
    if startsWith(c^.what, 'raise ') then { (an exception that a try saw) }
    begin
      routine := after(c^.what, 'raise ');
      if chose <> '' then
        chose := chose + ', and ';
      chose := chose + 'an exception from ' + routine + ' at line ' + c^.line;
      if json <> '' then
        json := json + ',';
      json := json + '{"at":"raise","line":' + c^.line + ',"name":' +
              jsonString(routine) + '}';
      continue;
    end;
    isCall := startsWith(c^.what, 'call ');
    routine := after(c^.what, 'call ');
    vars_ := '';
    free_ := '';
    unknown_ := '';
    isReal := true; { (every value of a for's counter occurs) }
    listInit(names);
    listInit(vals);
    for k := 0 to c^.names.count - 1 do
    begin
      if pos(' ' + intToStr(k) + ' ', strAt(kept, i)) = 0 then
        continue;
      name := strAt(c^.names, k);
      isCounter := name[length(name)] = ':';
      isArray := name[length(name)] = ']';
      if isCounter then
        name := copy(name, 1, length(name) - 1)
      else if isArray then
        name := copy(name, 1, length(name) - 2);
      isReal := isReal and isCounter;
      if pos(' ' + name + ' ', c^.free_) > 0 then
      begin
        if free_ <> '' then
        begin
          free_ := free_ + ', ';
          unknown_ := unknown_ + ',';
        end;
        if not isCall or (name <> routine) then
          free_ := free_ + name
        else if isArray and c^.hasLength then
          free_ := free_ + 'the text of its result'
        else if isArray then
          free_ := free_ + 'the elements of its result'
        else
          free_ := free_ + 'its result';
        unknown_ := unknown_ + jsonString(name);
      end;
      if isArray then
        continue;
      v := valueIn(reply, strAt(c^.constants, k));
      if v = '' then
        continue;
      if vars_ <> '' then
        vars_ := vars_ + ', ';
      vars_ := vars_ + name + ' = ' + v;
      listAdd(names, newStr(name));
      listAdd(vals, newStr(v));
    end;
    if isCall then
      one := '{"at":"call","line":' + c^.line + ',"name":' + jsonString(routine)
    else
      one := '{"at":"loop","line":' + c^.line;
    if vars_ <> '' then
    begin
      if chose <> '' then
        chose := chose + ', and ';
      if isCall then
        chose := chose + 'after ' + routine + ' at line '
      else
        chose := chose + 'in the loop at line ';
      chose := chose + c^.line + ' ' + vars_;
    end;
    if unknown_ <> '' then
      one := one + ',"unknown":[' + unknown_ + ']';
    one := one + ',"values":' + jsonValues(names, vals) + '}';
    if json <> '' then
      json := json + ',';
    json := json + one;
    if isReal then
      continue;
    if isCall then
      if free_ = '' then
        w := 'of ' + routine + ' only what it ensures is known'
      else
        w := routine + ' ensures nothing about ' + free_
    else if free_ = '' then
      w := 'the loop at line ' + c^.line + ' allows it by its invariants'
    else
      w := 'the loop at line ' + c^.line + ' has no invariant about ' + free_;
    if not hasText(whys, w) then
      listAdd(whys, newStr(w));
  end;
  for i := 0 to whys.count - 1 do
  begin
    if i > 0 then
      why := why + '; ';
    why := why + strAt(whys, i);
  end;
end;

{ The reach comments of r. }
procedure findReached(r: PRoutine);
var
  i, p: longint;
  h1, h2: int64;
  text, l, asks: string;
  q: PReached;
begin
  text := '';
  h1 := feed(firstSeed, solverId);
  h2 := feed(secondSeed, solverId);
  i := 0;
  while i < r^.lines.count do
  begin
    l := strAt(r^.lines, i);
    if l = '(push 1)' then
      { (a check: what it shows is said again after it) }
      i := i + 4
    else if startsWith(l, '; reach ') then
    begin
      l := after(l, '; reach ');
      p := pos(' ', l);
      new(q);
      q^.at := copy(l, 1, p - 1);
      l := copy(l, p + 1, length(l));
      p := pos(': ', l);
      q^.what := copy(l, 1, p - 1);
      asks := '(assert ' + copy(l, p + 2, length(l)) + ')' + #10 + '(check-sat)';
      q^.script := text + asks + #10;
      q^.key := hex16(feed(h1, asks)) + hex16(feed(h2, asks));
      q^.answer := '';
      listAdd(r^.reached, q);
    end
    else if not startsWith(l, ';') then
    begin
      text := text + l + #10;
      h1 := feed(h1, l);
      h2 := feed(h2, l);
    end;
    i := i + 1;
  end;
end;

{ What is proved is of little use where nothing satisfies the requires, or what
  a routine that is not verified here promises: asks for it, of the routines
  that are proved. }
procedure askReached(const routines: TPtrList);
var
  n, i: longint;
  r: PRoutine;
  q: PReached;
  asked, scripts, replies, ranOut, lines: TPtrList;
  reply: string;
begin
  listInit(asked);
  listInit(scripts);
  for n := 0 to routines.count - 1 do
  begin
    r := PRoutine(listGet(routines, n));
    if (r^.status <> 'proved') or (r^.obligations.count = 0) then
      continue;
    findReached(r);
    for i := 0 to r^.reached.count - 1 do
    begin
      q := PReached(listGet(r^.reached, i));
      if cacheLoad(q^.key, q^.answer, reply) then
        continue;
      q^.answer := '';
      listAdd(asked, q);
      listAdd(scripts, newStr(q^.script));
    end;
  end;
  if asked.count = 0 then
    exit;
  if not runSolvers(scripts, replies, ranOut) then
    exit;
  for n := 0 to asked.count - 1 do
  begin
    splitLines(strAt(replies, n), lines);
    if lines.count <> 1 then
      continue;
    if not isAnswer(strAt(lines, 0)) then
      continue;
    q := PReached(listGet(asked, n));
    q^.answer := strAt(lines, 0);
    if q^.answer = 'unknown' then
      cacheStore(q^.key, q^.answer, intToStr(seconds))
    else
      cacheStore(q^.key, q^.answer, '');
  end;
end;

{ Says what the answers warn of. }
procedure sayReached(r: PRoutine; const fileName: string);
var
  i, colon: longint;
  q: PReached;
  before, what: string;
begin
  before := '';
  for i := 0 to r^.reached.count - 1 do
  begin
    q := PReached(listGet(r^.reached, i));
    if startsWith(q^.what, 'before ') then
    begin
      before := q^.answer;
      continue;
    end;
    if q^.answer <> 'unsat' then
      continue;
    if q^.what = 'requires' then
      what := 'no value satisfies the requires of ' + r^.name
    else if before = 'sat' then
      what := 'nothing satisfies what ' + after(q^.what, 'after ') +
              ' ensures here'
    else
      continue;
    say(fileName + ':' + q^.at + ': warning  ' + r^.name + ': ' + what);
    if r^.but = '' then
      r^.but := what;
    if r^.warned <> '' then
      r^.warned := r^.warned + ',';
    colon := pos(':', q^.at);
    r^.warned := r^.warned + '{"column":' +
                 copy(q^.at, colon + 1, length(q^.at)) + ',"line":' +
                 copy(q^.at, 1, colon - 1) + ',"message":' + jsonString(what) +
                 '}';
  end;
end;

{ The routines that are not proved among those that r's proofs rest on, for the
  report: which, and what became of them. One that is proved may rest on others
  in turn. }
function restsOnText(const routines: TPtrList; r: PRoutine): string;
var
  seen: TPtrList;
  text, what: string;

  procedure visit(from: PRoutine);
  var
    i, k: longint;
    other: PRoutine;
  begin
    for i := 0 to from^.restsOn.count - 1 do
      for k := 0 to routines.count - 1 do
      begin
        other := PRoutine(listGet(routines, k));
        if other^.name + ' (line ' + other^.line + ')' <>
           strAt(from^.restsOn, i) then
          continue;
        if not hasRoutine(seen, other) then
        begin
          listAdd(seen, other);
          if other^.status = 'proved' then
            visit(other)
          else
          begin
            if other^.status = 'failed' then
              what := 'failed'
            else
              what := 'is unknown';
            text := text + ', if ' + other^.name + ' is right (it ' + what + ')';
            if r^.but = '' then
              r^.but := 'it relies on ' + other^.name + ', which ' + what;
            if r^.rests <> '' then
              r^.rests := r^.rests + ',';
            r^.rests := r^.rests + '{"name":' + jsonString(other^.name) +
                        ',"status":"' + other^.status + '"}';
          end;
        end;
        break;
      end;
  end;

begin
  text := '';
  listInit(seen);
  listAdd(seen, r);
  visit(r);
  restsOnText := text;
end;

{ Says what keeps r from being what its [Verified] asks, if anything does. }
procedure sayUnmet(r: PRoutine; const where: string);
begin
  if not r^.must or (r^.but = '') then
    exit;
  unmet := unmet + 1;
  say(where + 'required ' + r^.name + ': it is [Verified], but ' + r^.but);
end;

procedure sayFound(g: PGuess);
begin
  if g^.exact then
    say('    found: invariant ' + g^.text + ' (line ' + g^.line + ')')
  else
    say('    found: ' + g^.text + ' (line ' + g^.line + ')');
end;

{ Proves the routines of one file and reports them. False if the solver could
  not be used. }
function report(const routines: TPtrList; const fileName: string): boolean;
var
  n, i, wrong, open_, count, colon: longint;
  r: PRoutine;
  o: PObligation;
  where, at, when_, checks, failures, entry, values, status: string;
  chose, why, chosen: string;
  choices: TPtrList;
begin
  report := false;
  for n := 0 to routines.count - 1 do
    recall(PRoutine(listGet(routines, n)));
  if not ask(routines) then
    exit;
  if not findInvariants(routines) then
    exit;
  for n := 0 to routines.count - 1 do
  begin
    r := PRoutine(listGet(routines, n));
    r^.status := 'proved';
    if r^.unknown <> '' then
      r^.status := 'unknown';
    for i := 0 to r^.answers.count - 1 do
      if strAt(r^.answers, i) = 'sat' then
        r^.status := 'failed'
      else if (strAt(r^.answers, i) = 'unknown') and (r^.status = 'proved') then
        r^.status := 'unknown';
  end;
  askReached(routines);
  for n := 0 to routines.count - 1 do
  begin
    r := PRoutine(listGet(routines, n));
    where := fileName + ':' + r^.line + ': ';
    if r^.unknown <> '' then
    begin
      say(where + 'unknown  ' + r^.name + ': ' + r^.unknown);
      if optWhyUnknown then
        for i := 1 to r^.reasons.count - 1 do
          say('    and: ' + strAt(r^.reasons, i));
      countReasons(r);
      unknown := unknown + 1;
      r^.but := 'it is unknown';
      sayUnmet(r, where);
      addEntry(r, fileName, 'unknown', '', -1);
      continue;
    end;
    count := r^.obligations.count;
    wrong := 0;
    open_ := 0;
    failures := '';
    for i := 0 to count - 1 do
    begin
      o := PObligation(listGet(r^.obligations, i));
      if strAt(r^.answers, i) = 'unsat' then
      begin
        noteProof(fileName, o);
        continue;
      end;
      at := fileName + ':' + o^.at + ': ';
      colon := pos(':', o^.at);
      entry := '{"column":' + copy(o^.at, colon + 1, length(o^.at)) +
               ',"line":' + copy(o^.at, 1, colon - 1) +
               ',"message":' + jsonString(o^.message);
      values := '';
      if strAt(r^.answers, i) = 'unknown' then
      begin
        open_ := open_ + 1;
        say(at + 'unknown  ' + r^.name + ': ' + o^.message +
            ' (the solver gave up)');
        if strAt(r^.cached, i) <> '' then
          notAsked := notAsked + 1;
        status := 'unknown';
      end
      else
      begin
        wrong := wrong + 1;
        say(at + 'failed   ' + r^.name + ': ' + o^.message);
        status := 'failed';
        when_ := counterexample(o, strAt(r^.replies, i), values);
        { (also without values: a string has none to show) }
        choicesOf(r, i, choices);
        tellChoices(choices, strAt(r^.replies, i), chose, why, chosen);
        if chose <> '' then
        begin
          if when_ <> '' then
            when_ := when_ + ', and ';
          when_ := when_ + chose;
        end;
        if when_ <> '' then
          say('    when ' + when_);
        if why <> '' then
          say('    this may never occur: ' + why);
        if chosen <> '' then
          entry := '{"chosen":[' + chosen + '],' +
                   copy(entry, 2, length(entry));
      end;
      entry := entry + ',"status":"' + status + '"';
      if values <> '' then
        entry := entry + ',"values":' + values;
      if failures <> '' then
        failures := failures + ',';
      failures := failures + entry + '}';
    end;
    if wrong > 0 then
    begin
      bad := bad + 1;
      status := 'failed';
      r^.but := 'it failed';
    end
    else if open_ > 0 then
    begin
      unknown := unknown + 1;
      status := 'unknown';
      r^.but := 'it is unknown';
    end
    else
    begin
      proved := proved + 1;
      status := 'proved';
      checks := ' checks';
      if count = 1 then
        checks := ' check';
      checks := ' (' + intToStr(count) + checks + ')' + restsOnText(routines, r);
      { (whether it ends is another matter than whether a check can fail) }
      if r^.ends = 'yes' then
        checks := checks + '; ends'
      else if r^.ends <> '' then
        checks := checks + '; may not end: ' + r^.ends;
      if elisionPath <> '' then
        if countIn(r^.found) > 0 then
        begin
          { (the compiler does not know of them) }
          r^.keeps := 'its proof needs an invariant that is not written';
          checks := checks + '; keeps its checks: ' + r^.keeps;
        end
        else if r^.keeps = '' then
        begin
          checks := checks + '; its checks can be removed';
          noteIn(elidable, routineHash(r) + ' ' + r^.name);
        end
        else
          checks := checks + '; keeps its checks: ' + r^.keeps;
      say(where + 'proved   ' + r^.name + checks);
      sayReached(r, fileName);
    end;
    sayUnmet(r, where);
    for i := 0 to r^.found.count - 1 do
      if listGet(r^.found, i) <> nil then
        sayFound(PGuess(listGet(r^.guesses, i)));
    addEntry(r, fileName, status, failures, count);
    for i := 0 to r^.assumptions.count - 1 do
      note(strAt(r^.assumptions, i));
  end;
  report := true;
end;

{ The first line that the solver writes for --version ('' if it cannot run). }
function solverVersion: string;
var
  args, lines: TPtrList;
  outPath: string;
  status: longint;
  timedOut: boolean;
begin
  solverVersion := '';
  if not sysIsExecutable(solver) then
    exit;
  outPath := sysTempFile('.ver');
  listInit(args);
  argAdd(args, solver);
  argAdd(args, '--version');
  status := execArgs(args, '', outPath, outPath, 20, timedOut);
  if (status = 0) and not timedOut then
  begin
    listInit(lines);
    splitLines(readText(outPath), lines);
    if lines.count > 0 then
      solverVersion := strAt(lines, 0);
  end;
  sysRemoveFile(outPath);
end;

{ The solver the command line or the project's settings name, or the one
  found. False (reported) without one. }
function findSolver(const s: TProjectSettings): boolean;
var
  v: string;
begin
  findSolver := false;
  seconds := optSeconds;
  if (seconds = 0) and s.hasVerifySeconds then
    seconds := s.verifySeconds;
  if seconds = 0 then
    seconds := 5;
  solver := optSolver;
  if (solver = '') and s.hasVerifySolver then
  begin
    solver := s.verifySolver;
    if pos('/', solver) > 0 then
      solver := projectPath(s, solver);
  end;
  if (solver <> '') and (sysLastPathSep(solver) = 0) then
  begin
    v := sysFindProgram(solver);
    if v <> '' then
      solver := v;
  end;
  if solver = '' then
    solver := sysFindProgram('z3');
  if solver = '' then
    solver := sysFindProgram('cvc5');
  if solver = '' then
  begin
    verifyError('no SMT solver found: install z3 or cvc5, or give ' +
                '--solver=PATH');
    exit;
  end;
  cvc5 := pos('cvc5', copy(solver, sysLastPathSep(solver) + 1,
                           length(solver))) > 0;
  { a new solver at the same path may answer otherwise: the key has what it
    says it is ('cache 1' is the version of the cache's files) }
  solverId := '';
  v := solverVersion;
  if v <> '' then
    solverId := solver + #10 + v + #10 + 'cache 1'
  else
    cacheDir := ''; { (the solver's version is not known: no answer is kept) }
  findSolver := true;
end;

procedure runVerify(first: longint);
var
  i, k, status: longint;
  a, v, outPath, fileName: string;
  inputs, files, args, routines: TPtrList;
  ok, timedOut: boolean;
  s: TProjectSettings;
begin
  optSolver := '';
  optSeconds := 0;
  optJobs := 0;
  optChecksOnly := false;
  optJson := false;
  optNoCache := false;
  optWhyUnknown := false;
  listInit(whyKinds);
  proofsPath := '';
  mapInit(proofsSeen);
  bufInit(proofsText);
  elisionPath := '';
  listInit(elidable);
  jsonRoutines := '';
  optMode := '';
  listInit(includes);
  listInit(assumed);
  listInit(inputs);
  proved := 0;
  bad := 0;
  unknown := 0;
  notAsked := 0;
  unmet := 0;
  i := first;
  while i <= paramcount do
  begin
    a := sysParamStr(i);
    if a = '--checks-only' then
      optChecksOnly := true
    else if a = '--json' then
      optJson := true
    else if a = '--no-cache' then
      optNoCache := true
    else if a = '--why-unknown' then
      optWhyUnknown := true
    else if startsWith(a, '--write-proofs=') then
      proofsPath := after(a, '--write-proofs=')
    else if startsWith(a, '--write-elision=') then
      elisionPath := after(a, '--write-elision=')
    else if startsWith(a, '--solver=') then
      optSolver := after(a, '--solver=')
    else if startsWith(a, '--jobs=') then
    begin
      if not numberIn(after(a, '--jobs='), 256, optJobs) or (optJobs < 1) then
      begin
        verifyError('--jobs takes a number from 1 to 256');
        stop(1);
      end;
    end
    else if startsWith(a, '--timeout=') then
    begin
      v := after(a, '--timeout=');
      optSeconds := 0;
      for k := 1 to length(v) do
        if (v[k] >= '0') and (v[k] <= '9') and (optSeconds <= 3600) then
          optSeconds := optSeconds * 10 + ord(v[k]) - ord('0')
        else
          optSeconds := 100000;
      if (optSeconds < 1) or (optSeconds > 3600) then
      begin
        verifyError('--timeout takes seconds, from 1 to 3600');
        stop(1);
      end;
    end
    else if startsWith(a, '--mode=') then
    begin
      optMode := after(a, '--mode=');
      if (optMode <> 'iso') and (optMode <> 'tp') and (optMode <> 'objfpc') and
         (optMode <> 'delphi') then
      begin
        verifyError('unknown mode ''' + optMode + '''');
        stop(1);
      end;
    end
    else if (a = '-I') and (i < paramcount) then
    begin
      i := i + 1;
      argAdd(includes, sysParamStr(i));
    end
    else if startsWith(a, '-I') and (length(a) > 2) then
      argAdd(includes, after(a, '-I'))
    else if (a = '-h') or (a = '--help') then
    begin
      verifyUsage(sysOut);
      stop(0);
    end
    else if startsWith(a, '-') then
    begin
      verifyError('unknown option ''' + a + ''' for p3 verify');
      stop(1);
    end
    else
      argAdd(inputs, a);
    i := i + 1;
  end;
  if inputs.count = 0 then
  begin
    verifyUsage(sysErr);
    stop(1);
  end;
  if optChecksOnly and (elisionPath <> '') then
  begin
    verifyError('--write-elision needs the ensures: it cannot be used with ' +
                '--checks-only');
    stop(1);
  end;
  if (optJobs = 0) and sysGetEnv('P3_VERIFY_JOBS', v) then
    if not numberIn(v, 256, optJobs) then
      optJobs := 0;
  cacheDir := '';
  if not optNoCache then
    cacheDir := cacheDirectory;
  ok := expandInputs(inputs, files);
  for i := 0 to files.count - 1 do
  begin
    fileName := nameStr(PName(listGet(files, i)));
    listInit(args);
    argAdd(args, sysHostExecutable(sysParamStr(0)));
    argAdd(args, '--emit-smt');
    argAdd(args, '-fdiagnostics-color=never');
    if not loadProject('', fileName, '', s) then
    begin
      ok := false;
      continue;
    end;
    if optMode <> '' then
      argAdd(args, '--mode=' + optMode)
    else if not (s.hasMode and (s.path <> '')) then
      argAdd(args, '--mode=objfpc');
    if optChecksOnly then
      argAdd(args, '--fverify-checks-only');
    if elisionPath <> '' then
      argAdd(args, '--fverify-strict');
    for k := 0 to includes.count - 1 do
    begin
      argAdd(args, '-I');
      argAdd(args, nameStr(PName(listGet(includes, k))));
    end;
    argAdd(args, fileName);
    argAdd(args, '-o');
    outPath := sysTempFile('.smt2');
    argAdd(args, outPath);
    sysFlush;
    status := execArgs(args, '', '', '', 0, timedOut);
    if status <> 0 then
    begin
      sysRemoveFile(outPath);
      ok := false;
      continue;
    end;
    parseScripts(readText(outPath), routines);
    sysRemoveFile(outPath);
    if not findSolver(s) or not report(routines, fileName) then
      stop(1);
  end;
  if optJson then
  begin
    a := '';
    for i := 0 to assumed.count - 1 do
    begin
      if i > 0 then
        a := a + ',';
      a := a + jsonString(strAt(assumed, i));
    end;
    sysWrite(sysOut, '{"assumed":[' + a + '],"failed":' + intToStr(bad) +
             ',"p3Verify":1,"proved":' + intToStr(proved) + ',"routines":[' +
             jsonRoutines + '],"unknown":' + intToStr(unknown) + '}' + #10);
  end
  else
  begin
    if optWhyUnknown and (whyKinds.count > 0) then
      sayKinds;
    for i := 0 to assumed.count - 1 do
      say('assumed: ' + strAt(assumed, i));
    a := '';
    if unmet > 0 then
      a := '; ' + intToStr(unmet) + ' [Verified] not proved';
    say('p3 verify: ' + intToStr(proved) + ' proved, ' + intToStr(bad) +
        ' failed, ' + intToStr(unknown) + ' unknown' + a);
  end;
  if notAsked > 0 then { (not in the report: it is the same as the first time) }
  begin
    a := ' checks that the solver gave up on earlier were';
    if notAsked = 1 then
      a := ' check that the solver gave up on earlier was';
    sysFlush;
    sysWrite(sysErr, 'p3: note: ' + intToStr(notAsked) + a +
             ' not asked again (--no-cache or a longer --timeout does)' + #10);
  end;
  if proofsPath <> '' then
    if not sysWriteFile(proofsPath, proofsText.data, proofsText.len) then
    begin
      verifyError('cannot write ''' + proofsPath + '''');
      stop(1);
    end;
  if elisionPath <> '' then
  begin
    bufInit(proofsText);
    bufAdd(proofsText, elisionHeader + #10);
    for i := 0 to elidable.count - 1 do
      bufAdd(proofsText, strAt(elidable, i) + #10);
    if not sysWriteFile(elisionPath, proofsText.data, proofsText.len) then
    begin
      verifyError('cannot write ''' + elisionPath + '''');
      stop(1);
    end;
  end;
  if ok and (bad = 0) and (unmet = 0) then
    stop(0);
  stop(1);
end;

end.
