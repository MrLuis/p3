{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcverifyrun;
{$H+} { strings of any length (DIALECT.md section 2) }
{ p3 verify [--solver=PATH] [--timeout=SECONDS] [--mode=MODE] [-I dir]...
  <file|directory>...: what a verifier must prove of each routine, given to an
  SMT solver, and the answers as a report. A port of src/driver/Verify.cpp,
  with the same output. The scripts come from this compiler's --emit-smt,
  whose comments say what else the report needs. }

interface

uses pcsys, pcutil, pcproject, pcreport, pcdriver, pcrunner;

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
    name, line, unknown, ends: string;
    lines: TPtrList;       { of PStr: its part of the script }
    obligations: TPtrList; { of PObligation }
    assumptions: TPtrList; { of PStr }
  end;

var
  solver: string;
  cvc5: boolean;
  seconds: longint;
  optSolver: string;
  optSeconds: longint;
  optChecksOnly, optJson: boolean;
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

function scriptOf(r: PRoutine): string;
var
  i: longint;
  s: string;
begin
  s := '';
  for i := 0 to r^.lines.count - 1 do
    s := s + strAt(r^.lines, i) + #10;
  scriptOf := s;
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
        valueIn := '-' + strAt(tokens, i + 4);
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

{ The unknowns of a counterexample to obligation index: as 'a = 1, b = 2',
  and in json, the object. }
function counterexample(r: PRoutine; index: longint;
                        var json: string): string;
var
  lines, names, vals: TPtrList;
  reply, name, constant, v, s: string;
  i, k: longint;
  seen: boolean;
  o: PObligation;
begin
  counterexample := '';
  json := '';
  if not runSolver(modelScript(r, index), lines) then
    exit;
  reply := '';
  seen := false;
  for i := 0 to lines.count - 1 do
  begin
    if seen then
      reply := reply + strAt(lines, i) + ' ';
    if isAnswer(strAt(lines, i)) then
      seen := true;
  end;
  o := PObligation(listGet(r^.obligations, index));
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

procedure note(const text: string);
var
  i, k: longint;
begin
  i := 0;
  while (i < assumed.count) and (strAt(assumed, i) < text) do
    i := i + 1;
  if (i < assumed.count) and (strAt(assumed, i) = text) then
    exit;
  listAdd(assumed, nil);
  for k := assumed.count - 1 downto i + 1 do
    assumed.items^[k] := assumed.items^[k - 1];
  assumed.items^[i] := newStr(text);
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
  s := s + '"file":' + jsonString(fileName) + ',"line":' + r^.line +
       ',"name":' + jsonString(r^.name);
  if r^.unknown <> '' then
    s := s + ',"reason":' + jsonString(r^.unknown);
  s := s + ',"status":"' + status + '"}';
  if jsonRoutines <> '' then
    jsonRoutines := jsonRoutines + ',';
  jsonRoutines := jsonRoutines + s;
end;

{ Proves the routines of one file and reports them. False if the solver could
  not be used. }
function report(const routines: TPtrList; const fileName: string): boolean;
var
  n, i, wrong, open_, count, colon: longint;
  r: PRoutine;
  o: PObligation;
  lines, answers: TPtrList;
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
    listInit(lines);
    if count > 0 then
    begin
      if not runSolver(scriptOf(r), lines) then
      begin
        verifyError('cannot run ''' + solver + '''');
        exit;
      end;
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
          listAdd(answers, newStr(l));
      end;
    end;
    if answers.count <> count then
    begin
      l := '';
      if lines.count > 0 then
        l := ': ' + strAt(lines, 0);
      verifyError('the solver answered ' + intToStr(answers.count) + ' of ' +
                  intToStr(count) + ' checks of ' + r^.name + l);
      exit;
    end;
    wrong := 0;
    open_ := 0;
    failures := '';
    for i := 0 to count - 1 do
    begin
      if strAt(answers, i) = 'unsat' then
        continue;
      o := PObligation(listGet(r^.obligations, i));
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
        if o^.values <> '' then
        begin
          when_ := counterexample(r, i, values);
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
      say(where + 'proved   ' + r^.name + checks);
    end;
    addEntry(r, fileName, status, failures, count);
    for i := 0 to r^.assumptions.count - 1 do
      note(strAt(r^.assumptions, i));
  end;
  report := true;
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
  if ok and (bad = 0) then
    stop(0);
  stop(1);
end;

end.
