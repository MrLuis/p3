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
     pcverify;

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
  PRoutine = ^TRoutine;
  TRoutine = record
    name, line, unknown, ends, keeps: string;
    lines: TPtrList;       { of PStr: its part of the script }
    obligations: TPtrList; { of PObligation }
    assumptions: TPtrList; { of PStr }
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
  optChecksOnly, optJson, optNoCache: boolean;
  cacheDir: string;          { '': no cache }
  jsonRoutines: string;
  optMode: string;
  includes: TPtrList; { of PName }
  assumed: TPtrList;  { of PStr, sorted }
  proved, bad, unknown: longint;

procedure verifyUsage(f: pointer);
begin
  sysWrite(f, 'usage: p3 verify [--checks-only] [--json] [--solver=PATH] ' +
    '[--timeout=SECONDS]' + #10 +
    '                 [--mode=MODE] [-I dir]... <file|directory>...' + #10 +
    '  Proves, with an SMT solver, that the routines cannot fail a check' + #10 +
    '  (overflow, division by zero, ranges, Assert) and that their ensures' + #10 +
    '  hold where their requires do.' + #10 +
    '  --checks-only      what can fail, without the ensures' + #10 +
    '  --json             write the result as JSON' + #10 +
    '  --solver=PATH      z3 or cvc5 (the one found on the PATH)' + #10 +
    '  --timeout=SECONDS  for each check (5)' + #10 +
    '  --no-cache         ask the solver again, keeping no answers' + #10 +
    '  --write-proofs=FILE  write the checks proved, for p3 --audit-proofs' + #10 +
    '  --write-elision=FILE  prove more strictly, and write the routines' + #10 +
    '                     proved, for p3 --felide-proved-checks' + #10 +
    '  --mode=MODE        iso, tp or objfpc (objfpc, or the project''s)' + #10 +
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
      listAdd(routines, r);
    end
    else if r <> nil then
    begin
      if startsWith(l, '; unknown: ') then
        r^.unknown := after(l, '; unknown: ')
      else if startsWith(l, '; ends: ') then
        r^.ends := after(l, '; ends: ')
      else if startsWith(l, '; keeps its checks: ') then
        r^.keeps := after(l, '; keeps its checks: ')
      else if startsWith(l, '; assumes: ') then
        listAdd(r^.assumptions, newStr(after(l, '; assumes: ')))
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

{ The lines the solver wrote for script; false if it could not run. }
function runSolver(const script: string; var lines: TPtrList): boolean;
var
  args: TPtrList;
  inPath, outPath: string;
  status: longint;
  timedOut: boolean;
  b: TBuf;
  written: boolean;
begin
  listInit(lines);
  runSolver := false;
  if not sysIsExecutable(solver) then
    exit;
  inPath := sysTempFile('.smt2');
  outPath := sysTempFile('.out');
  bufInit(b);
  bufAdd(b, script);
  written := sysWriteFile(inPath, b.data, b.len);
  bufFree(b);
  if not written then
    exit;
  listInit(args);
  argAdd(args, solver);
  if cvc5 then
  begin
    argAdd(args, '--incremental');
    argAdd(args, '--lang=smt2');
    argAdd(args, '--tlimit-per=' + intToStr(seconds * 1000));
  end
  else
  begin
    argAdd(args, '-smt2');
    argAdd(args, '-t:' + intToStr(seconds * 1000));
  end;
  argAdd(args, inPath);
  status := execArgs(args, '', outPath, outPath, 0, timedOut);
  splitLines(readText(outPath), lines);
  sysRemoveFile(inPath);
  sysRemoveFile(outPath);
  runSolver := true;
end;

function isAnswer(const l: string): boolean;
begin
  isAnswer := (l = 'sat') or (l = 'unsat') or (l = 'unknown');
end;

{ r's script with only the check of obligation index, asking for its values. }
function modelScript(r: PRoutine; index: longint): string;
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
  ask := ask + '))';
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

{ (fp sign exponent mantissa) of a Double, as its bits: "0x3FF8000000000000"
  (a decimal text could differ between the two compilers; the zeros, the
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
     (ew <> 11) or (mw <> 52) then
    exit('?');
  if ev = 2047 then
  begin
    if mv <> 0 then
      exit('NaN');
    if sv <> 0 then
      exit('-Infinity');
    exit('Infinity');
  end;
  bits := (sv shl 63) or (ev shl 52) or mv;
  if (bits shl 1) = 0 then
  begin
    if sv <> 0 then
      exit('-0.0');
    exit('0.0');
  end;
  text := '0x';
  for i := 15 downto 0 do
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
      if strAt(tokens, i + 2) <> '(' then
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

{ What the solver said the values are, asked about obligation index alone;
  false if it could not run. }
function modelReply(r: PRoutine; index: longint; var reply: string): boolean;
var
  lines: TPtrList;
  i: longint;
  seen: boolean;
begin
  reply := '';
  modelReply := false;
  if not runSolver(modelScript(r, index), lines) then
    exit;
  seen := false;
  for i := 0 to lines.count - 1 do
  begin
    if seen then
      reply := reply + strAt(lines, i) + ' ';
    if isAnswer(strAt(lines, i)) then
      seen := true;
  end;
  modelReply := true;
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

{ The answers of earlier runs, one file for each check, named after a hash of
  all the solver is told up to it: an 'unsat' or a 'sat' (with the values it
  gave) holds for the same text whatever the source around it says now.
  ('unknown' depends on the time given, so it is asked again.) }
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
  p, q, n: longint;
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
  if (pos(#10, reply) > 0) or ((answer <> 'sat') and (answer <> 'unsat')) then
    exit;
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
  s: string;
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
  if (elisionPath <> '') and (status = 'proved') and (r^.keeps <> '') then
    s := s + ',"keepsChecks":' + jsonString(r^.keeps);
  s := s + ',"line":' + r^.line +
       ',"name":' + jsonString(r^.name);
  if r^.unknown <> '' then
    s := s + ',"reason":' + jsonString(r^.unknown);
  s := s + ',"status":"' + status + '"}';
  if jsonRoutines <> '' then
    jsonRoutines := jsonRoutines + ',';
  jsonRoutines := jsonRoutines + s;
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

{ Proves the routines of one file and reports them. False if the solver could
  not be used. }
function report(const routines: TPtrList; const fileName: string): boolean;
var
  n, i, wrong, open_, count, colon: longint;
  r: PRoutine;
  o: PObligation;
  lines, answers, replies, keys, cached, said: TPtrList;
  k, missing: longint;
  have, weak: boolean;
  answer, reply: string;
  l, where, at, when_, checks, failures, entry, values, status: string;
begin
  report := false;
  for n := 0 to routines.count - 1 do
  begin
    r := PRoutine(listGet(routines, n));
    where := fileName + ':' + r^.line + ': ';
    if r^.unknown <> '' then
    begin
      say(where + 'unknown  ' + r^.name + ': ' + r^.unknown);
      unknown := unknown + 1;
      addEntry(r, fileName, 'unknown', '', -1);
      continue;
    end;
    count := r^.obligations.count;
    listInit(answers);
    listInit(replies);
    listInit(lines);
    listInit(keys);
    listInit(cached);
    missing := 0;
    if count > 0 then
      cacheKeys(r, keys);
    for i := 0 to count - 1 do
    begin
      answer := '';
      reply := '';
      if cacheLoad(strAt(keys, i), answer, reply) then
        listAdd(cached, newStr('yes'))
      else
      begin
        answer := '';
        reply := '';
        listAdd(cached, newStr(''));
        missing := missing + 1;
      end;
      listAdd(answers, newStr(answer));
      listAdd(replies, newStr(reply));
    end;
    { First without the exact meaning of operations on bits, which can keep a
      solver from what does not need it. Only "unsat" counts then: it knows
      less than is true, so it proves nothing false, but a "sat" may be. }
    for weak := true downto false do
    begin
      if (missing = 0) or (weak and not hasWeaker(r)) then
        continue;
      if not runSolver(scriptWithout(r, answers, weak), lines) then
      begin
        verifyError('cannot run ''' + solver + '''');
        exit;
      end;
      listInit(said);
      for i := 0 to lines.count - 1 do
      begin
        l := strAt(lines, i);
        if startsWith(l, '(error') then
        begin
          verifyError('the solver rejected what p3 wrote for ' + r^.name +
                      ': ' + l);
          exit;
        end;
        if isAnswer(l) then
          listAdd(said, newStr(l));
      end;
      if said.count <> missing then
      begin
        l := '';
        if lines.count > 0 then
          l := ': ' + strAt(lines, 0);
        verifyError('the solver answered ' + intToStr(said.count) + ' of ' +
                    intToStr(missing) + ' checks of ' + r^.name + l);
        exit;
      end;
      k := 0;
      for i := 0 to count - 1 do
        if strAt(answers, i) = '' then
        begin
          answer := strAt(said, k);
          k := k + 1;
          if weak and (answer <> 'unsat') then
            continue;
          PStr(listGet(answers, i))^.text := answer;
          missing := missing - 1;
          if answer = 'unsat' then
            cacheStore(strAt(keys, i), 'unsat', '');
        end;
    end;
    wrong := 0;
    open_ := 0;
    failures := '';
    for i := 0 to count - 1 do
    begin
      o := PObligation(listGet(r^.obligations, i));
      if strAt(answers, i) = 'unsat' then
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
      if strAt(answers, i) = 'unknown' then
      begin
        open_ := open_ + 1;
        say(at + 'unknown  ' + r^.name + ': ' + o^.message +
            ' (the solver gave up)');
        status := 'unknown';
      end
      else
      begin
        wrong := wrong + 1;
        say(at + 'failed   ' + r^.name + ': ' + o^.message);
        status := 'failed';
        reply := strAt(replies, i);
        have := strAt(cached, i) <> '';
        if not have and (o^.values <> '') then
          have := modelReply(r, i, reply);
        if (strAt(cached, i) = '') and (have or (o^.values = '')) then
          cacheStore(strAt(keys, i), 'sat', reply);
        if (o^.values <> '') and have then
        begin
          when_ := counterexample(o, reply, values);
          if when_ <> '' then
            say('    when ' + when_);
        end;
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
    end
    else if open_ > 0 then
    begin
      unknown := unknown + 1;
      status := 'unknown';
    end
    else
    begin
      proved := proved + 1;
      status := 'proved';
      checks := ' checks';
      if count = 1 then
        checks := ' check';
      checks := ' (' + intToStr(count) + checks + ')';
      { (whether it ends is another matter than whether a check can fail) }
      if r^.ends = 'yes' then
        checks := checks + '; ends'
      else if r^.ends <> '' then
        checks := checks + '; may not end: ' + r^.ends;
      if elisionPath <> '' then
        if r^.keeps = '' then
        begin
          checks := checks + '; its checks can be removed';
          noteIn(elidable, routineHash(r) + ' ' + r^.name);
        end
        else
          checks := checks + '; keeps its checks: ' + r^.keeps;
      say(where + 'proved   ' + r^.name + checks);
    end;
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
  optChecksOnly := false;
  optJson := false;
  optNoCache := false;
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
    else if startsWith(a, '--write-proofs=') then
      proofsPath := after(a, '--write-proofs=')
    else if startsWith(a, '--write-elision=') then
      elisionPath := after(a, '--write-elision=')
    else if startsWith(a, '--solver=') then
      optSolver := after(a, '--solver=')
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
      if (optMode <> 'iso') and (optMode <> 'tp') and (optMode <> 'objfpc') then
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
    for i := 0 to assumed.count - 1 do
      say('assumed: ' + strAt(assumed, i));
    say('p3 verify: ' + intToStr(proved) + ' proved, ' + intToStr(bad) +
        ' failed, ' + intToStr(unknown) + ' unknown');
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
  if ok and (bad = 0) then
    stop(0);
  stop(1);
end;

end.
