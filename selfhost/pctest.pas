{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pctest;
{$H+} { strings of any length (DIALECT.md section 2) }
{ p3 test [--list] [--filter=TEXT] [--json] [-I dir]... <file|directory>...:
  the unit test runner. A port of src/driver/Test.cpp, with the same output.
  A test is a procedure without parameters, in the interface of a unit,
  marked [Test]; rtl/testing.pas has what it calls. For each unit with tests
  a runner program is written (to a temporary file), compiled and run; this
  compiler does both by running itself (p3 --list-tests <file> lists the
  tests of a unit, one per line: unit, procedure and line, with tabs). }

interface

uses pcsys, pcutil, pcdiag, pcproject, pcreport;

{ Runs p3 test with the arguments from the first-th on (the ones after the
  word "test"), and exits: 0, or 1 after an error or if a test failed. }
procedure runTest(first: longint);

implementation

type
  PTestCase = ^TTestCase;
  TTestCase = record
    unitName, name, fileName: string; { as written }
    line: longint;
    status, message: string;          { status: 'ok', 'fail' or '' }
  end;

var
  optList, optJson: boolean;
  optFilter: string;
  optIncludes: TPtrList; { of PName }

function hasSourceExtension(const f: string): boolean;
var
  i: longint;
  e: string;
begin
  hasSourceExtension := false;
  i := length(f);
  while (i > 0) and (f[i] <> '.') and not sysIsPathSep(f[i]) do
    i := i - 1;
  if (i = 0) or (f[i] <> '.') then
    exit;
  e := lowerStr(copy(f, i, length(f)));
  hasSourceExtension := (e = '.pas') or (e = '.pp') or (e = '.p') or
                        (e = '.lpr') or (e = '.dpr');
end;

procedure testUsage(f: pointer);
begin
  sysWrite(f, 'usage: p3 test [--list] [--filter=TEXT] [--json] [-I dir]... ' +
    '<file|directory>...' + #10 +
    '  Runs the tests (procedures marked [Test], without parameters, in the' + #10 +
    '  interface of a unit) of the units in the files; a directory: its' + #10 +
    '  .pas, .pp, .p, .lpr and .dpr files.' + #10 +
    '  --list         list the tests, run none' + #10 +
    '  --filter=TEXT  run the tests whose name (Unit.Procedure) has TEXT' + #10 +
    '  --json         write the result as JSON (with each test''s file and line)' + #10 +
    '  -I dir         where to look for units, besides the project''s' + #10);
end;

procedure testError(const msg: string);
begin
  sysWrite(sysErr, 'p3: error: ' + msg + #10);
end;

{ The text of the file at path ('' if it cannot be read). }
function readText(const path: string): string;
var
  data: PCharArray;
  len: int64;
  s: string;
  i: int64;
begin
  readText := '';
  if not sysReadFile(path, data, len) then
    exit;
  s := '';
  for i := 0 to len - 1 do
    s := s + data^[i];
  readText := s;
end;

function containsText(const s, sub: string): boolean;
begin
  containsText := (sub = '') or (pos(sub, s) > 0);
end;

{ This compiler's own executable. }
function selfExecutable: string;
begin
  selfExecutable := sysHostExecutable(sysParamStr(0));
end;

function dirOf(const path: string): string;
var
  i: longint;
begin
  i := sysLastPathSep(path);
  if i = 0 then
    dirOf := '.'
  else
    dirOf := copy(path, 1, i - 1);
end;

{ Runs args, with stdout (and, if both, stderr) to outPath. }
function runChild(const args: TPtrList; const outPath: string;
                  mergeErr: boolean): longint;
var
  timedOut: boolean;
begin
  if mergeErr then
    runChild := execArgs(args, '', outPath, outPath, 0, timedOut)
  else
    runChild := execArgs(args, '', outPath, '', 0, timedOut);
end;

{ The tests of the unit in file, in the order declared: false after a compile
  error (reported by the child). }
function findTests(const fileName: string; var tests: TPtrList): boolean;
var
  args: TPtrList;
  outPath, text, line, f1, f2, f3: string;
  s: TProjectSettings;
  i, p, status: longint;
  t: PTestCase;
begin
  findTests := false;
  listInit(tests);
  listInit(args);
  argAdd(args, selfExecutable);
  argAdd(args, '--check');
  argAdd(args, '--list-tests');
  if not loadProject('', fileName, '', s) then
    exit;
  if not (s.hasMode and (s.path <> '')) then
    argAdd(args, '--mode=objfpc');
  for i := 0 to optIncludes.count - 1 do
  begin
    argAdd(args, '-I');
    argAdd(args, nameStr(PName(listGet(optIncludes, i))));
  end;
  argAdd(args, fileName);
  outPath := sysTempFile('.txt');
  status := runChild(args, outPath, false);
  text := readText(outPath);
  sysRemoveFile(outPath);
  if status <> 0 then
    exit;
  line := '';
  for i := 1 to length(text) do
  begin
    if text[i] = #10 then
    begin
      p := pos(#9, line);
      f1 := copy(line, 1, p - 1);
      line := copy(line, p + 1, length(line));
      p := pos(#9, line);
      f2 := copy(line, 1, p - 1);
      f3 := copy(line, p + 1, length(line));
      t := PTestCase(arenaAlloc(sizeof(TTestCase)));
      t^.unitName := f1;
      t^.name := f2;
      t^.fileName := fileName;
      t^.line := 0;
      for p := 1 to length(f3) do
        t^.line := t^.line * 10 + ord(f3[p]) - ord('0');
      t^.status := '';
      t^.message := '';
      listAdd(tests, t);
      line := '';
    end
    else
      line := line + text[i];
  end;
  findTests := true;
end;

{ Writes the runner for the tests of one unit, builds it and runs it, and
  fills in the results; false if it could not be built. }
function runUnit(const fileName: string; var tests: TPtrList): boolean;
var
  unitName, source, srcPath, exePath, outPath, text, line, rest, nm, msg: string;
  args: TPtrList;
  s: TProjectSettings;
  i, k, p, status: longint;
  t: PTestCase;
  isOk, isFail: boolean;
begin
  runUnit := false;
  unitName := PTestCase(listGet(tests, 0))^.unitName;
  source := 'program p3test_runner;' + #10 + '{$H+}' + #10 + 'uses testing, ' +
            unitName + ';' + #10 + 'begin' + #10;
  for i := 0 to tests.count - 1 do
  begin
    t := PTestCase(listGet(tests, i));
    source := source + '  RunTest(''' + unitName + '.' + t^.name + ''', @' +
              t^.name + ');' + #10;
  end;
  source := source + '  halt(Finish);' + #10 + 'end.' + #10;

  srcPath := sysTempFile('.pas');
  exePath := sysTempFile('');
  outPath := sysTempFile('.txt');
  if not sysWriteFile(srcPath, PCharArray(@source[1]), length(source)) then
  begin
    testError('cannot write ''' + srcPath + '''');
    exit;
  end;
  if not loadProject('', fileName, '', s) then
    exit;
  listInit(args);
  argAdd(args, selfExecutable);
  if s.path = '' then
    argAdd(args, '--no-project')
  else
    argAdd(args, '--project=' + s.path);
  if not (s.hasMode and (s.path <> '')) then
    argAdd(args, '--mode=objfpc');
  argAdd(args, '-I');
  argAdd(args, dirOf(fileName));
  for i := 0 to optIncludes.count - 1 do
  begin
    argAdd(args, '-I');
    argAdd(args, nameStr(PName(listGet(optIncludes, i))));
  end;
  argAdd(args, srcPath);
  argAdd(args, '-o');
  argAdd(args, exePath);
  status := runChild(args, outPath, false);
  sysRemoveFile(srcPath);
  if status <> 0 then
  begin
    sysRemoveFile(exePath);
    sysRemoveFile(outPath);
    exit;
  end;

  listInit(args);
  argAdd(args, exePath);
  if optList then
    argAdd(args, '--list');
  if optFilter <> '' then
    argAdd(args, '--filter=' + optFilter);
  status := runChild(args, outPath, true);
  text := readText(outPath);
  sysRemoveFile(outPath);
  sysRemoveFile(exePath);

  { the lines the testing unit writes (anything else a test printed is
    ignored) }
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
    if copy(line, 1, 8) = 'p3test: ' then
    begin
      rest := copy(line, 9, length(line));
      isOk := copy(rest, 1, 3) = 'ok ';
      isFail := (not isOk) and (copy(rest, 1, 5) = 'fail ');
      if isOk or isFail then
      begin
        if isOk then
          rest := copy(rest, 4, length(rest))
        else
          rest := copy(rest, 6, length(rest));
        nm := rest;
        msg := '';
        if isFail then
        begin
          p := pos(': ', rest);
          if p > 0 then
          begin
            nm := copy(rest, 1, p - 1);
            msg := copy(rest, p + 2, length(rest));
          end;
        end;
        for i := 0 to tests.count - 1 do
        begin
          t := PTestCase(listGet(tests, i));
          if unitName + '.' + t^.name = nm then
          begin
            if isOk then
              t^.status := 'ok'
            else
              t^.status := 'fail';
            t^.message := msg;
          end;
        end;
      end;
    end;
    line := '';
  end;
  if not optList then
    { a test crashed or halted the runner: the ones (that the filter lets
      through) that did not report }
    for i := 0 to tests.count - 1 do
    begin
      t := PTestCase(listGet(tests, i));
      if (t^.status = '') and containsText(unitName + '.' + t^.name, optFilter) then
      begin
        t^.status := 'fail';
        t^.message := 'the test program stopped (exit status ' + intToStr(status) + ')';
      end;
    end;
  runUnit := true;
end;

procedure runTest(first: longint);
var
  i, j, passed, failed: longint;
  a, one, listText, outText: string;
  inputs, files, all, tests: TPtrList;
  ok, firstItem: boolean;
  t: PTestCase;
  s: TProjectSettings;
begin
  optList := false;
  optJson := false;
  optFilter := '';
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
    else if (a = '-I') and (i < paramcount) then
    begin
      i := i + 1;
      listAdd(optIncludes, intern(sysParamStr(i)));
    end
    else if (copy(a, 1, 2) = '-I') and (length(a) > 2) then
      listAdd(optIncludes, intern(copy(a, 3, length(a))))
    else if (a = '-h') or (a = '--help') then
    begin
      testUsage(sysOut);
      sysFlush;
      sysExit(0);
    end
    else if (length(a) > 0) and (a[1] = '-') and (a <> '-') then
    begin
      testError('unknown option ''' + a + ''' of ''p3 test''');
      testUsage(sysErr);
      sysFlush;
      sysExit(1);
    end
    else
      listAdd(inputs, intern(a));
    i := i + 1;
  end;
  if inputs.count = 0 then { the project's "tests" }
  begin
    if not loadProject('', 'p3test_runner.pas', '', s) then
      sysExit(1);
    for i := 0 to s.tests.count - 1 do
      listAdd(inputs, intern(projectPath(s, nameStr(PName(listGet(s.tests, i))))));
    if inputs.count = 0 then
    begin
      testError('''p3 test'' needs a file or directory with tests (or "tests" ' +
                'in the project file)');
      testUsage(sysErr);
      sysFlush;
      sysExit(1);
    end;
  end;

  ok := true;
  listInit(files);
  for i := 0 to inputs.count - 1 do
  begin
    a := nameStr(PName(listGet(inputs, i)));
    if sysIsDirectory(a) then
    begin
      listText := sysListSources(a);
      one := '';
      for j := 1 to length(listText) do
      begin
        if listText[j] = #10 then
        begin
          listAdd(files, intern(one));
          one := '';
        end
        else
          one := one + listText[j];
      end;
    end
    else if sysIsRegularFile(a) then
      listAdd(files, intern(a))
    else
    begin
      testError('cannot read ''' + a + '''');
      ok := false;
    end;
  end;

  listInit(all);
  for i := 0 to files.count - 1 do
  begin
    a := nameStr(PName(listGet(files, i)));
    if not findTests(a, tests) then
    begin
      ok := false;
      continue;
    end;
    if tests.count = 0 then
      continue;
    if not runUnit(a, tests) then
    begin
      ok := false;
      continue;
    end;
    for j := 0 to tests.count - 1 do
      listAdd(all, listGet(tests, j));
  end;

  passed := 0;
  failed := 0;
  for i := 0 to all.count - 1 do
  begin
    t := PTestCase(listGet(all, i));
    if t^.status = 'ok' then
      passed := passed + 1
    else if t^.status = 'fail' then
      failed := failed + 1;
  end;

  outText := '';
  if optJson then
  begin
    outText := '{"failed":' + intToStr(failed) + ',"p3Test":1,"passed":' +
               intToStr(passed) + ',"tests":[';
    firstItem := true;
    for i := 0 to all.count - 1 do
    begin
      t := PTestCase(listGet(all, i));
      if (not optList) and (t^.status = '') then
        continue; { (filtered out) }
      if not firstItem then
        outText := outText + ',';
      firstItem := false;
      outText := outText + '{"file":' + jsonString(t^.fileName) + ',"line":' +
                 intToStr(t^.line);
      if t^.message <> '' then
        outText := outText + ',"message":' + jsonString(t^.message);
      outText := outText + ',"name":' + jsonString(t^.unitName + '.' + t^.name);
      if t^.status <> '' then
        outText := outText + ',"status":' + jsonString(t^.status);
      outText := outText + '}';
    end;
    outText := outText + ']}' + #10;
  end
  else if optList then
  begin
    for i := 0 to all.count - 1 do
    begin
      t := PTestCase(listGet(all, i));
      outText := outText + t^.unitName + '.' + t^.name + ' (' + t^.fileName + ':' +
                 intToStr(t^.line) + ')' + #10;
    end;
  end
  else
  begin
    for i := 0 to all.count - 1 do
    begin
      t := PTestCase(listGet(all, i));
      if t^.status = 'ok' then
        outText := outText + 'ok    ' + t^.unitName + '.' + t^.name + #10
      else if t^.status = 'fail' then
        outText := outText + 'FAIL  ' + t^.unitName + '.' + t^.name + ': ' +
                   t^.message + #10;
    end;
    outText := outText + 'p3 test: ' + intToStr(passed) + ' passed, ' +
               intToStr(failed) + ' failed' + #10;
  end;
  sysWrite(sysOut, outText);
  sysFlush;
  if ok and (failed = 0) then
    sysExit(0)
  else
    sysExit(1);
end;

end.
