{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcbench;
{$H+} { strings of any length (DIALECT.md section 2) }
{ p3 bench [--list] [--filter=TEXT] [--json] [--time=SECONDS] [--count=N]
  [-O level] [-I dir]... <file|directory>...: the benchmark runner. A port of
  src/driver/Bench.cpp, with the same output. A benchmark is a procedure
  without parameters, in the interface of a unit, marked [Bench];
  rtl/benchmarking.pas measures. Times are kept in picoseconds, as integers,
  so that both compilers round them the same way. }

interface

uses pcsys, pcutil, pcproject, pcreport, pcdriver, pcrunner, pcjson;

{ Runs p3 bench with the arguments from the first-th on (the ones after the
  word "bench"), and exits: 0, or 1 after an error or if one failed. }
procedure runBench(first: longint);

implementation

type
  PBench = ^TBench;
  TBench = record
    base: PTestCase;                   { the unit, name, place and status }
    ps, spread: int64;                 { time per call; spread in 1/1000 % }
    ns, mad, iters, samples: string;   { as the runner wrote them }
    allocs, bytes: string;             { per call, the same }
    beforeAllocs: int64; { --compare: the baseline's, 1/1000 (-1: none) }
    before: int64;       { --compare: the baseline's time (0: none) }
    change: int64;       { from before, in 1/10 percent }
    verdict: string;     { 'slower', 'faster' or 'same' ('': none) }
  end;
  { what --compare knows of a benchmark }
  PBaseline = ^TBaseline;
  TBaseline = record
    name: string;
    ps, spread: int64;
    samples: TPtrList; { of PSample }
    allocs: int64;     { 1/1000 per call (-1: not saved) }
  end;
  PSample = ^int64;
  PBenchUnit = ^TBenchUnit;
  TBenchUnit = record
    benches: TPtrList; { of PBench }
  end;

var
  optList, optJson: boolean;
  optFilter, optTime, optCount, optSave, optCompare, optFailAbove: string;
  optProfileBuild: string; { p3 profile --bench: where the path goes }
  optLevel: char;
  optIncludes: TPtrList; { of PName }

procedure benchUsage(f: pointer);
begin
  sysWrite(f, 'usage: p3 bench [--list] [--filter=TEXT] [--json] [--time=SECONDS] ' +
    '[--count=N]' + #10 +
    '                [--save=FILE] [--compare=FILE] [--fail-above=PERCENT]' + #10 +
    '                [-O level] [-I dir]... <file|directory>...' + #10 +
    '  Times the benchmarks (procedures marked [Bench], without parameters,' + #10 +
    '  in the interface of a unit) of the units in the files; a directory:' + #10 +
    '  its .pas, .pp, .p, .lpr and .dpr files.' + #10 +
    '  --list          list the benchmarks, run none' + #10 +
    '  --filter=TEXT   run those whose name (Unit.Procedure) has TEXT' + #10 +
    '  --json          write the result as JSON' + #10 +
    '  --time=SECONDS  measuring time per benchmark (1)' + #10 +
    '  --count=N       samples per benchmark (10)' + #10 +
    '  --save=FILE     also write the result, as --json does, to FILE' + #10 +
    '  --compare=FILE  compare with a result saved before' + #10 +
    '  --fail-above=P  with --compare: exit 1 if one is more than P percent' + #10 +
    '                  slower, beyond the noise' + #10 +
    '  -O level        optimization of the build (2)' + #10 +
    '  -I dir          where to look for units, besides the project''s' + #10);
end;

procedure benchError(const msg: string);
begin
  sysWrite(sysErr, 'p3: error: ' + msg + #10);
end;

procedure stop(code: longint);
begin
  sysFlush;
  sysExit(code);
end;

{ '123.456' as 123456 (three decimals). }
function thousandths(const s: string): int64;
var
  i, decimals: longint;
  v: int64;
  point: boolean;
begin
  v := 0;
  decimals := 0;
  point := false;
  for i := 1 to length(s) do
    if s[i] = '.' then
      point := true
    else if decimals < 3 then
    begin
      v := v * 10 + ord(s[i]) - ord('0');
      if point then
        decimals := decimals + 1;
    end;
  while decimals < 3 do
  begin
    v := v * 10;
    decimals := decimals + 1;
  end;
  thousandths := v;
end;

{ v with decimals digits after the point; v is in units of 10^-decimals. }
function fixed(v: int64; decimals: longint): string;
var
  s: string;
begin
  s := intToStr(v);
  if decimals > 0 then
  begin
    while length(s) <= decimals do
      s := '0' + s;
    s := copy(s, 1, length(s) - decimals) + '.' +
         copy(s, length(s) - decimals + 1, decimals);
  end;
  fixed := s;
end;

{ Allocations per call (in 1/1000): a whole number, or two decimals. }
function shownCount(milli: int64): string;
begin
  if milli mod 1000 = 0 then
    shownCount := intToStr(milli div 1000)
  else
    shownCount := fixed((milli + 5) div 10, 2);
end;

{ A time per call with three digits, in the unit that suits it. }
function shownTime(ps: int64): string;
var
  scale, pow: int64;
  decimals: longint;
  u: string;
begin
  scale := 1000;
  u := ' ns';
  if ps >= 999500000000 then
  begin
    scale := 1000000000000;
    u := ' s';
  end
  else if ps >= 999500000 then
  begin
    scale := 1000000000;
    u := ' ms';
  end
  else if ps >= 999500 then
  begin
    scale := 1000000;
    u := ' us';
  end;
  if ps * 1000 < 9995 * scale then
  begin
    decimals := 2;
    pow := 100;
  end
  else if ps * 100 < 9995 * scale then
  begin
    decimals := 1;
    pow := 10;
  end
  else
  begin
    decimals := 0;
    pow := 1;
  end;
  shownTime := fixed((ps * pow + scale div 2) div scale, decimals) + u;
end;

function padRight(const s: string; w: longint): string;
var
  r: string;
begin
  r := s;
  while length(r) < w do
    r := r + ' ';
  padRight := r;
end;

function padLeft(const s: string; w: longint): string;
var
  r: string;
begin
  r := s;
  while length(r) < w do
    r := ' ' + r;
  padLeft := r;
end;

function fullName(b: PBench): string;
var
  r: string;
begin
  r := b^.base^.unitName + '.' + b^.base^.name;
  if b^.base^.size <> '' then
    r := r + '/' + b^.base^.size;
  fullName := r;
end;

{ The text before the first sep in s, which keeps the rest. }
function cutAt(var s: string; const sep: string): string;
var
  p: longint;
begin
  p := pos(sep, s);
  if p = 0 then
  begin
    cutAt := s;
    s := '';
  end
  else
  begin
    cutAt := copy(s, 1, p - 1);
    s := copy(s, p + length(sep), length(s));
  end;
end;

{ The value of key=value, if field is that. }
function field(const s, key: string; var value: string): boolean;
var
  matches: boolean;
begin
  matches := copy(s, 1, length(key)) = key;
  if matches then
    value := copy(s, length(key) + 1, length(s));
  field := matches;
end;

procedure addSample(var list: TPtrList; v: int64);
var
  p: PSample;
begin
  p := PSample(arenaAlloc(sizeof(int64)));
  p^ := v;
  listAdd(list, p);
end;

function sampleAt(const list: TPtrList; i: longint): int64;
begin
  sampleAt := PSample(listGet(list, i))^;
end;

{ The samples of a benchmark, as picoseconds. }
procedure samplesOf(const list: string; var out_: TPtrList);
var
  rest: string;
begin
  listInit(out_);
  rest := list;
  while rest <> '' do
    addSample(out_, thousandths(cutAt(rest, ',')));
end;

procedure sortSamples(var a: array of int64);
var
  i, j: longint;
  v: int64;
begin
  for i := 1 to high(a) do
  begin
    v := a[i];
    j := i - 1;
    while j >= 0 do
    begin
      if a[j] <= v then
        break;
      a[j + 1] := a[j];
      j := j - 1;
    end;
    a[j + 1] := v;
  end;
end;

{ Of a sorted array that is not empty. }
function median(const a: array of int64): int64;
var
  n: longint;
begin
  n := length(a);
  median := (a[(n - 1) div 2] + a[n div 2] + 1) div 2;
end;

{ The time and spread of a benchmark from the samples of all its launches. }
procedure summarize(b: PBench);
var
  list: TPtrList;
  v: array of int64;
  i: longint;
begin
  samplesOf(b^.samples, list);
  setlength(v, list.count);
  for i := 0 to list.count - 1 do
    v[i] := sampleAt(list, i);
  sortSamples(v);
  b^.ps := median(v);
  for i := 0 to list.count - 1 do
  begin
    v[i] := v[i] - b^.ps;
    if v[i] < 0 then
      v[i] := -v[i];
  end;
  sortSamples(v);
  b^.spread := 0;
  if b^.ps > 0 then
    b^.spread := (median(v) * 100000 + b^.ps div 2) div b^.ps;
  b^.ns := fixed(b^.ps, 3);
  b^.mad := fixed(b^.spread, 3);
end;

{ One line of the runner. }
procedure readLine(line: string; const benches: TPtrList);
var
  name, f1, f2, f3, f4, f5, f6: string;
  i: longint;
  b: PBench;
  isOk: boolean;
  ns, mad, iters, allocs, bytes, samples: string;
begin
  if copy(line, 1, 9) <> 'p3bench: ' then
    exit;
  line := copy(line, 10, length(line));
  isOk := copy(line, 1, 3) = 'ok ';
  if isOk then
  begin
    line := copy(line, 4, length(line));
    name := cutAt(line, ' ');
    f1 := cutAt(line, ' ');
    f2 := cutAt(line, ' ');
    f3 := cutAt(line, ' ');
    f4 := cutAt(line, ' ');
    f5 := cutAt(line, ' ');
    f6 := line;
    if not (field(f1, 'ns=', ns) and field(f2, 'mad=', mad) and
            field(f3, 'iters=', iters) and field(f4, 'allocs=', allocs) and
            field(f5, 'bytes=', bytes) and field(f6, 'samples=', samples)) then
      exit;
  end
  else if copy(line, 1, 5) = 'fail ' then
  begin
    line := copy(line, 6, length(line));
    name := cutAt(line, ': ');
  end
  else
    exit;
  for i := 0 to benches.count - 1 do
  begin
    b := PBench(listGet(benches, i));
    if fullName(b) <> name then
      continue;
    if isOk then
    begin
      if b^.base^.status <> 'fail' then { (a launch before failed) }
        b^.base^.status := 'ok';
      b^.iters := iters;
      b^.allocs := allocs;
      b^.bytes := bytes;
      if b^.samples <> '' then
        b^.samples := b^.samples + ',';
      b^.samples := b^.samples + samples;
    end
    else
    begin
      b^.base^.status := 'fail';
      b^.base^.message := line;
    end;
  end;
end;

{ A number of a saved result as thousandths; false if v is none, or below 0
  or not below max. }
function saved(v: PJVal; max: double; var n: int64): boolean;
var
  d: double;
begin
  saved := false;
  if v = nil then
    exit;
  if v^.kind = jkInt then
    d := v^.i
  else if v^.kind = jkFloat then
    d := v^.f
  else
    exit;
  if not ((d >= 0) and (d < max)) then
    exit;
  n := round(d * 1000);
  saved := true;
end;

{ Reads a file written by --save (or --json). }
function readBaseline(const fileName: string; var old: TPtrList): boolean;
var
  data: PCharArray;
  len, ps, spread: int64;
  root, arr, e, all: PJVal;
  err, name: string;
  i, j: longint;
  t: int64;
  p: PBaseline;
begin
  readBaseline := false;
  if not sysReadFile(fileName, data, len) then
  begin
    benchError('cannot read ''' + fileName + '''');
    exit;
  end;
  arr := nil;
  if jParse(data, len, root, err) then
    if jAsInt(jGet(root, 'p3Bench'), 0) = 1 then
      arr := jGet(root, 'benchmarks');
  if not jIsKind(arr, jkArray) then
  begin
    benchError('''' + fileName + ''' is not a result of ''p3 bench''');
    exit;
  end;
  for i := 0 to jCount(arr) - 1 do
  begin
    e := PJVal(listGet(arr^.items, i));
    name := jAsString(jGet(e, 'name'), '');
    if (name <> '') and saved(jGet(e, 'ns'), 1e13, ps) and (ps > 0) and
       saved(jGet(e, 'spread'), 1e9, spread) then
    begin
      p := PBaseline(arenaAlloc(sizeof(TBaseline)));
      p^.name := name;
      p^.ps := ps;
      p^.spread := spread;
      if not saved(jGet(e, 'allocs'), 1e13, p^.allocs) then
        p^.allocs := -1;
      listInit(p^.samples);
      all := jGet(e, 'samples');
      if jIsKind(all, jkArray) then
        for j := 0 to jCount(all) - 1 do
          if saved(PJVal(listGet(all^.items, j)), 1e13, t) and
             (p^.samples.count < 1000) then
            addSample(p^.samples, t);
      listAdd(old, p);
    end;
  end;
  readBaseline := true;
end;

{ The Mann-Whitney U test: whether the two sets of samples differ more than
  chance would have them, at the 5 percent level (two-sided; the normal
  approximation, corrected for ties and continuity). }
function significant(const a, b: TPtrList): boolean;
var
  i, j, k, count: longint;
  twice, x, y, v: int64;
  all: array of int64;
  ties, t, n, m, total, variance, distance: double;
begin
  { U is how many pairs have a's sample above b's; a tie counts half }
  twice := 0;
  for i := 0 to a.count - 1 do
  begin
    x := sampleAt(a, i);
    for j := 0 to b.count - 1 do
    begin
      y := sampleAt(b, j);
      if x > y then
        twice := twice + 2
      else if x = y then
        twice := twice + 1;
    end;
  end;
  count := a.count + b.count;
  setlength(all, count);
  for i := 0 to count - 1 do
  begin
    if i < a.count then
      v := sampleAt(a, i)
    else
      v := sampleAt(b, i - a.count);
    j := i - 1;
    while (j >= 0) do
    begin
      if all[j] <= v then
        break;
      all[j + 1] := all[j];
      j := j - 1;
    end;
    all[j + 1] := v;
  end;
  ties := 0;
  i := 0;
  while i < count do
  begin
    k := i;
    while k < count do
    begin
      if all[k] <> all[i] then
        break;
      k := k + 1;
    end;
    t := k - i;
    ties := ties + (t * t * t - t);
    i := k;
  end;
  n := a.count;
  m := b.count;
  total := n + m;
  variance := n * m / 12 * (total + 1 - ties / (total * (total - 1)));
  distance := twice;
  distance := distance / 2 - n * m / 2;
  if distance < 0 then
    distance := -distance;
  distance := distance - 0.5;
  significant := (distance > 0) and
                 (distance * distance > 3.841458820694124 * variance);
end;

{ Compares b with its baseline. With four samples or more on both sides, the
  difference is real if the test says so and it is at least 2 percent; with
  fewer (too few for the test ever to say so), if it is beyond three times the
  larger spread, and 2 percent. }
procedure compare(b: PBench; const old: TPtrList);
var
  i: longint;
  p, found: PBaseline;
  diff, a, noise, other: int64;
  now: TPtrList;
  tested, same: boolean;
begin
  found := nil;
  for i := 0 to old.count - 1 do
  begin
    p := PBaseline(listGet(old, i));
    if p^.name = fullName(b) then
      found := p;
  end;
  if (found = nil) or (b^.base^.status <> 'ok') then
    exit;
  b^.before := found^.ps;
  b^.beforeAllocs := found^.allocs;
  diff := b^.ps - b^.before;
  a := diff;
  if a < 0 then
    a := -a;
  other := b^.spread;
  if found^.spread > other then
    other := found^.spread;
  samplesOf(b^.samples, now);
  tested := (now.count >= 4) and (found^.samples.count >= 4);
  noise := 20; { (in 1/10 percent) }
  if not tested then
  begin
    noise := (3 * other + 50) div 100;
    if noise < 20 then
      noise := 20;
  end;
  b^.change := (a * 1000 + b^.before div 2) div b^.before;
  if diff < 0 then
    b^.change := -b^.change;
  same := a * 1000 <= noise * b^.before;
  if tested and not same then
    same := not significant(now, found^.samples);
  if same then
    b^.verdict := 'same'
  else if diff > 0 then
    b^.verdict := 'slower'
  else
    b^.verdict := 'faster';
end;

{ v (in 1/10) with its sign, if negative or plus says so. }
function signed(v: int64; const plus: string): string;
begin
  if v < 0 then
    signed := '-' + fixed(-v, 1)
  else
    signed := plus + fixed(v, 1);
end;

{ Builds and runs the runner for the benchmarks of one unit. }
function runUnit(u: PBenchUnit): boolean;
var
  unitName, source, wrappers, calls, proc, outputAs, runner, text, line: string;
  n: longint;
  buildArgs, args: TPtrList;
  i, status, number: longint;
  count, micros, share, one, k: int64;
  got: TPtrList;
  b: PBench;
  built: boolean;
begin
  unitName := PBench(listGet(u^.benches, 0))^.base^.unitName;
  wrappers := '';
  calls := '';
  n := 0;
  for i := 0 to u^.benches.count - 1 do
  begin
    b := PBench(listGet(u^.benches, i));
    proc := b^.base^.name;
    if b^.base^.size <> '' then { a procedure that passes the size }
    begin
      n := n + 1;
      proc := 'p3bench_' + intToStr(n);
      wrappers := wrappers + 'procedure ' + proc + ';' + #10 + 'begin' + #10 +
                  '  ' + b^.base^.name + '(Opaque(Int64(' + b^.base^.size + ')));' +
                  #10 + 'end;' + #10;
    end;
    calls := calls + '  RunBench(''' + fullName(b) + ''', @' + proc + ');' + #10;
  end;
  source := 'program p3bench_runner;' + #10 + '{$H+}' + #10 +
            'uses benchmarking, ' + unitName + ';' + #10 + wrappers + 'begin' +
            #10 + calls + '  halt(Finish);' + #10 + 'end.' + #10;

  listInit(buildArgs);
  argAdd(buildArgs, '-O' + optLevel);
  { The samples are spread over several launches of the program: those of one
    launch agree better with each other than two launches do, and a comparison
    has to see how much launches differ. }
  count := 10;
  if optCount <> '' then
    count := thousandths(optCount) div 1000;
  if optTime <> '' then
    micros := thousandths(optTime) * 1000
  else
    micros := 1000000;
  number := 10;
  if count < number then
    number := count;
  listInit(args);
  for i := 0 to number - 1 do
  begin
    one := count div number;
    if i < count mod number then
      one := one + 1;
    share := micros * one div count;
    if share < 1 then
      share := 1;
    if i > 0 then
      argAdd(args, ';');
    argAdd(args, '--time=' + fixed(share, 6));
    argAdd(args, '--count=' + intToStr(one));
  end;
  outputAs := '';
  if optProfileBuild <> '' then
  begin
    b := PBench(listGet(u^.benches, 0));
    outputAs := unitName + '.' + b^.base^.name;
    if b^.base^.size <> '' then
      outputAs := outputAs + '-' + b^.base^.size;
    outputAs := outputAs + '.profile';
{$IFDEF MSWINDOWS}
    outputAs := outputAs + '.exe';
{$ENDIF}
    argAdd(buildArgs, '--profile-build=' + optProfileBuild);
  end;
  built := buildAndRun(PBench(listGet(u^.benches, 0))^.base^.fileName, source,
                       optIncludes, buildArgs, args, outputAs, runner,
                       text, status);
  runUnit := built;
  if not built or (outputAs <> '') then
    exit;
  line := '';
  for k := 1 to length(text) + 1 do
  begin
    if (k <= length(text)) and (text[k] <> #10) then
    begin
      line := line + text[k];
      continue;
    end;
    if (length(line) > 0) and (line[length(line)] = #13) then
      line := copy(line, 1, length(line) - 1); { (a Windows line end) }
    readLine(line, u^.benches);
    line := '';
  end;
  for i := 0 to u^.benches.count - 1 do
  begin
    b := PBench(listGet(u^.benches, i));
    samplesOf(b^.samples, got);
    if (b^.base^.status = 'ok') and (got.count = count) then
      summarize(b)
    else
    begin
      if (b^.base^.status <> 'fail') or (b^.base^.message = '') then
      begin
        b^.base^.status := 'fail';
        b^.base^.message := 'the benchmark program stopped (exit status ' +
                            intToStr(status) + ')';
      end;
      b^.samples := '';
      b^.iters := '';
      b^.allocs := '';
      b^.bytes := '';
    end;
  end;
end;

function jsonOf(const all: TPtrList; passed, failed: longint): string;
var
  r: string;
  i: longint;
  b: PBench;
begin
  r := '{"benchmarks":[';
  for i := 0 to all.count - 1 do
  begin
    b := PBench(listGet(all, i));
    if i > 0 then
      r := r + ',';
    r := r + '{';
    if b^.allocs <> '' then
      r := r + '"allocs":' + b^.allocs + ',';
    if b^.verdict <> '' then
      r := r + '"before":' + fixed(b^.before, 3) + ',';
    if b^.bytes <> '' then
      r := r + '"bytes":' + b^.bytes + ',';
    if b^.verdict <> '' then
      r := r + '"change":' + signed(b^.change, '') + ',';
    r := r + '"file":' + jsonString(b^.base^.fileName);
    if b^.iters <> '' then
      r := r + ',"iterations":' + b^.iters;
    r := r + ',"line":' + intToStr(b^.base^.line);
    if b^.base^.message <> '' then
      r := r + ',"message":' + jsonString(b^.base^.message);
    r := r + ',"name":' + jsonString(fullName(b));
    if b^.ns <> '' then
      r := r + ',"ns":' + b^.ns + ',"samples":[' + b^.samples + '],"spread":' + b^.mad;
    if b^.base^.status <> '' then
      r := r + ',"status":' + jsonString(b^.base^.status);
    if b^.verdict <> '' then
      r := r + ',"verdict":' + jsonString(b^.verdict);
    r := r + '}';
  end;
  jsonOf := r + '],"failed":' + intToStr(failed) + ',"p3Bench":1,"passed":' +
            intToStr(passed) + '}' + #10;
end;

{ A decimal number above 0 and at most max, with a point if point allows. }
function isNumber(const s: string; point: boolean; max: int64): boolean;
var
  i, points: longint;
begin
  isNumber := false;
  if (s = '') or (length(s) > 12) then
    exit;
  points := 0;
  for i := 1 to length(s) do
    if (s[i] = '.') and point then
      points := points + 1
    else if not (s[i] in ['0'..'9']) then
      exit;
  if (points > 1) or (s[1] = '.') or (s[length(s)] = '.') then
    exit;
  { (in thousandths: a smaller fraction than that counts as above 0) }
  for i := 1 to length(s) do
    if s[i] in ['1'..'9'] then
      isNumber := thousandths(s) <= max * 1000;
end;

procedure runBench(first: longint);
var
  i, j, passed, failed, slower, width: longint;
  a, what, was, count, report: string;
  old, matches, exact: TPtrList;
  several: string;
  inputs, files, units, found, all: TPtrList;
  ok, table: boolean;
  b: PBench;
  u: PBenchUnit;
  s: TProjectSettings;
begin
  optList := false;
  optJson := false;
  optFilter := '';
  optTime := '';
  optCount := '';
  optSave := '';
  optCompare := '';
  optFailAbove := '';
  optProfileBuild := '';
  optLevel := '2';
  listInit(optIncludes);
  listInit(inputs);
  i := first;
  while i <= paramcount do
  begin
    a := sysParamStr(i);
    if a = '--list' then
      optList := true
    else if a = '--json' then
      optJson := true
    else if copy(a, 1, 9) = '--filter=' then
      optFilter := copy(a, 10, length(a))
    else if copy(a, 1, 7) = '--time=' then
    begin
      optTime := copy(a, 8, length(a));
      if not isNumber(optTime, true, 3600) then
      begin
        benchError('--time needs a number of seconds, up to 3600');
        stop(1);
      end;
    end
    else if copy(a, 1, 8) = '--count=' then
    begin
      optCount := copy(a, 9, length(a));
      if not isNumber(optCount, false, 1000) then
      begin
        benchError('--count needs a number of samples, 1 to 1000');
        stop(1);
      end;
    end
    else if copy(a, 1, 16) = '--profile-build=' then
      optProfileBuild := copy(a, 17, length(a))
    else if copy(a, 1, 7) = '--save=' then
      optSave := copy(a, 8, length(a))
    else if copy(a, 1, 10) = '--compare=' then
      optCompare := copy(a, 11, length(a))
    else if copy(a, 1, 13) = '--fail-above=' then
    begin
      optFailAbove := copy(a, 14, length(a));
      if not isNumber(optFailAbove, true, 1000000) then
      begin
        benchError('--fail-above needs a percentage above 0');
        stop(1);
      end;
    end
    else if (length(a) = 3) and (copy(a, 1, 2) = '-O') and (a[3] in ['0'..'3']) then
      optLevel := a[3]
    else if (a = '-I') and (i < paramcount) then
    begin
      i := i + 1;
      listAdd(optIncludes, intern(sysParamStr(i)));
    end
    else if (copy(a, 1, 2) = '-I') and (length(a) > 2) then
      listAdd(optIncludes, intern(copy(a, 3, length(a))))
    else if (a = '-h') or (a = '--help') then
    begin
      benchUsage(sysOut);
      stop(0);
    end
    else if (length(a) > 0) and (a[1] = '-') and (a <> '-') then
    begin
      benchError('unknown option ''' + a + ''' of ''p3 bench''');
      benchUsage(sysErr);
      stop(1);
    end
    else
      listAdd(inputs, intern(a));
    i := i + 1;
  end;
  if (optFailAbove <> '') and (optCompare = '') then
  begin
    benchError('--fail-above needs --compare=FILE');
    stop(1);
  end;
  if optList then { (nothing runs: nothing to save or compare) }
  begin
    optSave := '';
    optCompare := '';
  end;
  listInit(old);
  if (optCompare <> '') and not readBaseline(optCompare, old) then
    stop(1);
  if inputs.count = 0 then { the project's "benches" }
  begin
    if not loadProject('', 'p3bench_runner.pas', '', s) then
      stop(1);
    for i := 0 to s.benches.count - 1 do
      listAdd(inputs, intern(projectPath(s, nameStr(PName(listGet(s.benches, i))))));
    if inputs.count = 0 then
    begin
      benchError('''p3 bench'' needs a file or directory with benchmarks (or ' +
                 '"benches" in the project file)');
      benchUsage(sysErr);
      stop(1);
    end;
  end;
  ok := expandInputs(inputs, files);

  { every benchmark first: the table's width, and a compile error early }
  listInit(units);
  width := 5;
  for i := 0 to files.count - 1 do
  begin
    if not findMarked(nameStr(PName(listGet(files, i))), '--list-benches',
                      optIncludes, found) then
    begin
      ok := false;
      continue;
    end;
    u := PBenchUnit(arenaAlloc(sizeof(TBenchUnit)));
    listInit(u^.benches);
    for j := 0 to found.count - 1 do
    begin
      b := PBench(arenaAlloc(sizeof(TBench)));
      b^.base := PTestCase(listGet(found, j));
      b^.ps := 0;
      b^.spread := 0;
      b^.ns := '';
      b^.mad := '';
      b^.iters := '';
      b^.samples := '';
      b^.allocs := '';
      b^.bytes := '';
      b^.beforeAllocs := -1;
      b^.before := 0;
      b^.change := 0;
      b^.verdict := '';
      if b^.base^.size = '?' then
      begin
        benchError(b^.base^.fileName + ':' + intToStr(b^.base^.line) +
                   ': the sizes of [Bench] must be integer literals');
        ok := false;
        continue;
      end;
      if not containsText(fullName(b), optFilter) then
        continue;
      if length(fullName(b)) > width then
        width := length(fullName(b));
      listAdd(u^.benches, b);
    end;
    if u^.benches.count > 0 then
      listAdd(units, u);
  end;

  if optProfileBuild <> '' then { one benchmark, built and not run }
  begin
    listInit(matches);
    listInit(exact);
    for i := 0 to units.count - 1 do
    begin
      u := PBenchUnit(listGet(units, i));
      for j := 0 to u^.benches.count - 1 do
      begin
        b := PBench(listGet(u^.benches, j));
        listAdd(matches, b);
        if fullName(b) = optFilter then
          listAdd(exact, b);
      end;
    end;
    if exact.count = 1 then
      matches := exact;
    if matches.count <> 1 then
    begin
      if matches.count = 0 then
        benchError('no benchmark matches ''' + optFilter + '''')
      else
      begin
        several := '''' + optFilter + ''' matches several benchmarks:';
        for i := 0 to matches.count - 1 do
          several := several + ' ' + fullName(PBench(listGet(matches, i)));
        benchError(several);
      end;
      stop(1);
    end;
    u := PBenchUnit(arenaAlloc(sizeof(TBenchUnit)));
    listInit(u^.benches);
    listAdd(u^.benches, listGet(matches, 0));
    if ok and runUnit(u) then
      stop(0);
    stop(1);
  end;

  table := not optList and not optJson;
  if table and (units.count > 0) then
  begin
    if optCompare = '' then
      sysWrite(sysOut, padRight('bench', width) + padLeft('time/op', 11) +
                       padLeft('spread', 11) + padLeft('allocs/op', 11) +
                       padLeft('B/op', 11) + #10)
    else
      sysWrite(sysOut, padRight('bench', width) + padLeft('before', 11) +
                       padLeft('now', 11) + padLeft('allocs/op', 13) + '  change' + #10);
  end;
  listInit(all);
  passed := 0;
  failed := 0;
  slower := 0;
  for i := 0 to units.count - 1 do
  begin
    u := PBenchUnit(listGet(units, i));
    if not optList then
    begin
      sysFlush;
      if not runUnit(u) then
      begin
        ok := false;
        continue;
      end;
    end;
    for j := 0 to u^.benches.count - 1 do
    begin
      b := PBench(listGet(u^.benches, j));
      if b^.base^.status = 'ok' then
        passed := passed + 1
      else if b^.base^.status = 'fail' then
        failed := failed + 1;
      if optCompare <> '' then
        compare(b, old);
      if (optFailAbove <> '') and (b^.verdict = 'slower') and
         (b^.change * 100 > thousandths(optFailAbove)) then
        slower := slower + 1;
      if table then
      begin
        if (b^.base^.status = 'ok') and (optCompare <> '') then
        begin
          was := '-';
          what := 'new';
          if b^.verdict <> '' then
          begin
            was := shownTime(b^.before);
            if b^.verdict = 'same' then
              what := '~ (within noise)'
            else
              what := signed(b^.change, '+') + '%';
          end;
          count := shownCount(thousandths(b^.allocs));
          if (b^.beforeAllocs >= 0) and
             (b^.beforeAllocs <> thousandths(b^.allocs)) then
            count := shownCount(b^.beforeAllocs) + ' -> ' + count;
          sysWrite(sysOut, padRight(fullName(b), width) + padLeft(was, 11) +
                   padLeft(shownTime(b^.ps), 11) + padLeft(count, 13) + '  ' +
                   what + #10);
        end
        else if b^.base^.status = 'ok' then
          sysWrite(sysOut, padRight(fullName(b), width) +
                   padLeft(shownTime(b^.ps), 11) +
                   padLeft('+/-' + fixed((b^.spread + 50) div 100, 1) + '%', 11) +
                   padLeft(shownCount(thousandths(b^.allocs)), 11) +
                   padLeft(intToStr((thousandths(b^.bytes) + 500) div 1000), 11) + #10)
        else
          sysWrite(sysOut, 'FAIL  ' + fullName(b) + ': ' + b^.base^.message + #10);
      end;
      listAdd(all, b);
    end;
  end;

  if optSave <> '' then
  begin
    report := jsonOf(all, passed, failed);
    if not sysWriteFile(optSave, PCharArray(@report[1]), length(report)) then
    begin
      benchError('cannot write ''' + optSave + '''');
      ok := false;
    end;
  end;

  if optJson then
    sysWrite(sysOut, jsonOf(all, passed, failed))
  else if optList then
  begin
    for i := 0 to all.count - 1 do
    begin
      b := PBench(listGet(all, i));
      sysWrite(sysOut, fullName(b) + ' (' + b^.base^.fileName + ':' +
                       intToStr(b^.base^.line) + ')' + #10);
    end;
  end
  else if (all.count = 0) and ok then
    sysWrite(sysOut, 'p3 bench: no benchmarks' + #10)
  else if failed > 0 then
    sysWrite(sysOut, 'p3 bench: ' + intToStr(failed) + ' failed' + #10);
  if (slower > 0) and table then
    sysWrite(sysOut, 'p3 bench: ' + intToStr(slower) + ' slower by more than ' +
                     optFailAbove + '%' + #10);
  if ok and (failed = 0) and (slower = 0) then
    stop(0)
  else
    stop(1);
end;

end.
