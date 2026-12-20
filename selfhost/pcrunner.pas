{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcrunner;
{$H+} { strings of any length (DIALECT.md section 2) }
{ What p3 test and p3 bench share (a port of src/driver/Runner.cpp): finding
  the procedures of units marked with an attribute, and building and running
  the runner program written for a unit. This compiler does both by running
  itself (p3 --list-tests or --list-benches <file> lists them, one per line:
  unit, procedure and line, with tabs). }

interface

uses pcsys, pcutil, pcproject, pcdriver;

type
  PTestCase = ^TTestCase;
  TTestCase = record
    unitName, name, fileName: string; { as written }
    line: longint;
    size: string;                     { [Bench(n, ...)]: this one's, or '?' }
    status, message: string;          { status: 'ok', 'fail' or '' }
  end;

{ The text of the file at path ('' if it cannot be read). }
function readText(const path: string): string;
function containsText(const s, sub: string): boolean;
{ The directory of path ('.' if it names none). }
function dirOf(const path: string): string;
{ The source files named by inputs (of PName): a file itself, a directory's
  below it. False (reported) if one cannot be read. }
function expandInputs(const inputs: TPtrList; var files: TPtrList): boolean;
{ The marked procedures of the unit in file (of PTestCase), in the order
  declared: false after a compile error (reported by the child). }
function findMarked(const fileName, listOption: string;
                    const includes: TPtrList; var tests: TPtrList): boolean;
{ Writes source as a program, builds it for the unit in fileName and runs it
  with runArgs (an argument ';' starts another launch): what it wrote, all
  launches together, and the last exit status that was not 0. With outputAs, it is built
  there and not run. runnerPath is the source's path. False if it could not be
  built. }
function buildAndRun(const fileName, source: string; const includes,
                     buildArgs, runArgs: TPtrList; const outputAs: string;
                     var runnerPath, output: string; var status: longint): boolean;

implementation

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

function findMarked(const fileName, listOption: string;
                    const includes: TPtrList; var tests: TPtrList): boolean;
var
  args: TPtrList;
  outPath, text, line, f1, f2, f3: string;
  s: TProjectSettings;
  i, p, status: longint;
  t: PTestCase;
begin
  findMarked := false;
  listInit(tests);
  listInit(args);
  argAdd(args, selfExecutable);
  argAdd(args, '--check');
  argAdd(args, listOption);
  if not loadProject('', fileName, '', s) then
    exit;
  if not (s.hasMode and (s.path <> '')) then
    argAdd(args, '--mode=objfpc');
  for i := 0 to includes.count - 1 do
  begin
    argAdd(args, '-I');
    argAdd(args, nameStr(PName(listGet(includes, i))));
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
      t^.size := '';
      p := pos(#9, f3);
      if p > 0 then
      begin
        t^.size := copy(f3, p + 1, length(f3));
        f3 := copy(f3, 1, p - 1);
      end;
      t^.line := 0;
      for p := 1 to length(f3) do
        t^.line := t^.line * 10 + ord(f3[p]) - ord('0');
      t^.status := '';
      t^.message := '';
      listAdd(tests, t);
      line := '';
    end
    else if text[i] <> #13 then { (a Windows line end) }
      line := line + text[i];
  end;
  findMarked := true;
end;

function expandInputs(const inputs: TPtrList; var files: TPtrList): boolean;
var
  i, j: longint;
  a, one, listText: string;
  ok: boolean;
begin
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
      sysWrite(sysErr, 'p3: error: cannot read ''' + a + '''' + #10);
      ok := false;
    end;
  end;

  expandInputs := ok;
end;

function buildAndRun(const fileName, source: string; const includes,
                     buildArgs, runArgs: TPtrList; const outputAs: string;
                     var runnerPath, output: string; var status: longint): boolean;
var
  srcPath, exePath, outPath: string;
  args: TPtrList;
  s: TProjectSettings;
  i, one: longint;
  a: string;
begin
  buildAndRun := false;
  output := '';
  status := 0;
  srcPath := sysTempFile('.pas');
  runnerPath := absolutePath(srcPath);
  if outputAs = '' then
    exePath := sysTempFile('')
  else
    exePath := outputAs;
  outPath := sysTempFile('.txt');
  if not sysWriteFile(srcPath, PCharArray(@source[1]), length(source)) then
  begin
    sysWrite(sysErr, 'p3: error: cannot write ''' + srcPath + '''' + #10);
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
  for i := 0 to includes.count - 1 do
  begin
    argAdd(args, '-I');
    argAdd(args, nameStr(PName(listGet(includes, i))));
  end;
  for i := 0 to buildArgs.count - 1 do
    argAdd(args, nameStr(PName(listGet(buildArgs, i))));
  argAdd(args, srcPath);
  argAdd(args, '-o');
  argAdd(args, exePath);
  status := runChild(args, outPath, false);
  sysRemoveFile(srcPath);
  if status <> 0 then
  begin
    if outputAs = '' then
      sysRemoveFile(exePath);
    sysRemoveFile(outPath);
    exit;
  end;
  if outputAs <> '' then
  begin
    sysRemoveFile(outPath);
    buildAndRun := true;
    exit;
  end;

  listInit(args);
  argAdd(args, exePath);
  status := 0;
  for i := 0 to runArgs.count do
  begin
    a := ';';
    if i < runArgs.count then
      a := nameStr(PName(listGet(runArgs, i)));
    if a <> ';' then
      argAdd(args, a)
    else
    begin
      one := runChild(args, outPath, true);
      if one <> 0 then
        status := one;
      output := output + readText(outPath) + #10;
      listInit(args);
      argAdd(args, exePath);
    end;
  end;
  sysRemoveFile(outPath);
  sysRemoveFile(exePath);
  buildAndRun := true;
end;

end.
