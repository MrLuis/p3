{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcinit;
{$H+} { strings of any length (DIALECT.md section 2) }
{ p3 init [<name>] [--mode=iso|tp|objfpc]: writes a new project: p3.json
  (with dev and release tasks), src/<name>.pas, src/lib/ and .gitignore. With
  a name it is made in the directory <name>; without one (or with ".") in the
  current directory, named after it. Nothing is overwritten: it stops if any
  of the files exists. A port of src/driver/Init.cpp, with the same files. }

interface

uses pcsys, pcutil;

{ Runs p3 init with the arguments from the first-th on (the ones after the
  word "init"), and exits: 0, or 1 after reporting an error. }
procedure runInit(first: longint);

implementation

const
  maxFiles = 4;
  numReserved = 59;
  reserved: array[1..numReserved] of string = (
    'and', 'array', 'begin', 'case', 'const', 'div',
    'do', 'downto', 'else', 'end', 'file', 'for',
    'function', 'goto', 'if', 'in', 'label', 'mod',
    'nil', 'not', 'of', 'or', 'packed', 'procedure',
    'program', 'record', 'repeat', 'set', 'then', 'to',
    'type', 'until', 'var', 'while', 'with', 'unit',
    'interface', 'implementation', 'uses', 'initialization', 'finalization', 'string',
    'shl', 'shr', 'xor', 'inline', 'asm', 'object',
    'constructor', 'destructor', 'class', 'inherited', 'is', 'as',
    'property', 'try', 'except', 'finally', 'raise');

var
  fileNames: array[1..maxFiles] of string;
  fileTexts: array[1..maxFiles] of string;

procedure fail(const msg: string);
begin
  sysWrite(sysErr, 'p3: error: ' + msg + #10);
  sysExit(1);
end;

function isLetterOrDigit(c: char): boolean;
begin
  isLetterOrDigit := ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or
                     ((c >= '0') and (c <= '9'));
end;

{ A Pascal identifier: letters, digits and '_', not starting with a digit. }
function validName(const n: string): boolean;
var
  i: longint;
begin
  validName := false;
  if (length(n) = 0) or ((n[1] >= '0') and (n[1] <= '9')) then
    exit;
  for i := 1 to length(n) do
    if not isLetterOrDigit(n[i]) and (n[i] <> '_') then
      exit;
  validName := true;
end;

{ The reserved words of the three modes together (TokenKinds.def): a program
  cannot be named one, in whichever mode. n is in lowercase. }
function reservedWord(const n: string): boolean;
var
  i: longint;
begin
  reservedWord := false;
  for i := 1 to numReserved do
    if n = reserved[i] then
      exit(true);
end;

function lowerCase(const s: string): string;
var
  i: longint;
  c: char;
  r: string;
begin
  r := s;
  for i := 1 to length(r) do
  begin
    c := r[i];
    if (c >= 'A') and (c <= 'Z') then
      r[i] := chr(ord(c) - ord('A') + ord('a'));
  end;
  lowerCase := r;
end;

{ A project name from a directory's: lowercase letters, digits and '_',
  anything else becoming '_'. Empty if there is nothing to make it of. }
function nameFromDirectory(const dir: string): string;
var
  i: longint;
  c: char;
  any: boolean;
  n: string;
begin
  n := '';
  any := false;
  for i := 1 to length(dir) do
  begin
    c := dir[i];
    if isLetterOrDigit(c) then
    begin
      if (c >= 'A') and (c <= 'Z') then
        c := chr(ord(c) - ord('A') + ord('a'));
      n := n + c;
      any := true;
    end
    else
      n := n + '_';
  end;
  if not any then
    exit('');
  if (n[1] >= '0') and (n[1] <= '9') then
    n := 'app_' + n;
  nameFromDirectory := n;
end;

function projectJson(const name, mode: string): string;
begin
  projectJson :=
    '{' + #10 +
    '  "formatVersion": 1,' + #10 +
    '  "name": "' + name + '",' + #10 +
    '  "version": "0.1.0",' + #10 +
    '  "main": "src/' + name + '.pas",' + #10 +
    '  "output": "bin/' + name + '",' + #10 +
    '  "mode": "' + mode + '",' + #10 +
    '  "unitPaths": ["src/lib"],' + #10 +
    '  "optimize": 0,' + #10 +
    '  "debug": true,' + #10 +
    '  "tasks": [' + #10 +
    '    { "name": "dev", "optimize": 0, "debug": true },' + #10 +
    '    { "name": "release", "optimize": 2, "debug": false }' + #10 +
    '  ]' + #10 +
    '}' + #10;
end;

function programText(const name, mode: string): string;
begin
  if mode = 'iso' then
    programText :=
      'program ' + name + '(output);' + #10 +
      'begin' + #10 +
      '  writeln(''Hello from ' + name + ''')' + #10 +
      'end.' + #10
  else
    programText :=
      'program ' + name + ';' + #10 +
      'begin' + #10 +
      '  writeln(''Hello from ' + name + ''');' + #10 +
      'end.' + #10;
end;

{ The directory part of path ('' if none), without its last separator. }
function parentOf(const path: string): string;
var
  k: longint;
begin
  k := sysLastPathSep(path);
  if k > 1 then
    parentOf := copy(path, 1, k - 1)
  else
    parentOf := '';
end;

procedure runInit(first: longint);
var
  i, k: longint;
  arg, name, mode, dir, cwd, full, parent: string;
  haveName, here: boolean;
  text: TBuf;
begin
  name := '';
  mode := 'objfpc';
  haveName := false;
  for i := first to paramcount do
  begin
    arg := sysParamStr(i);
    if copy(arg, 1, 7) = '--mode=' then
      mode := copy(arg, 8, length(arg))
    else if copy(arg, 1, 6) = '-mode=' then
      mode := copy(arg, 7, length(arg))
    else if (length(arg) > 1) and (arg[1] = '-') then
      fail('init: unknown option ''' + arg +
           ''' (usage: p3 init [<name>] [--mode=iso|tp|objfpc])')
    else if haveName then
      fail('init: too many arguments (usage: p3 init [<name>] ' +
           '[--mode=iso|tp|objfpc])')
    else
    begin
      name := arg;
      haveName := true;
    end;
  end;
  if (mode <> 'iso') and (mode <> 'tp') and (mode <> 'objfpc') then
    fail('init: unknown mode ''' + mode + ''' (iso, tp or objfpc)');

  { where: <name>/, or here }
  dir := '';
  here := (not haveName) or (name = '.');
  if here then
  begin
    cwd := sysGetCwd;
    k := sysLastPathSep(cwd);
    name := nameFromDirectory(copy(cwd, k + 1, length(cwd)));
    if (name = '') or reservedWord(name) then
      fail('init: cannot make a project name from this directory; give one: ' +
           'p3 init <name>');
  end
  else
  begin
    if not validName(name) then
      fail('init: ''' + name + ''' is not a valid project name (letters, ' +
           'digits and _, not starting with a digit)');
    if reservedWord(lowerCase(name)) then
      fail('init: ''' + name + ''' is a reserved word of Pascal, so it cannot ' +
           'name a program');
    dir := name + '/';
  end;

  fileNames[1] := 'p3.json';
  fileTexts[1] := projectJson(name, mode);
  fileNames[2] := 'src/' + name + '.pas';
  fileTexts[2] := programText(name, mode);
  fileNames[3] := 'src/lib/.gitkeep';
  fileTexts[3] := '';
  fileNames[4] := '.gitignore';
  fileTexts[4] := 'bin/' + #10 + 'gen/' + #10 + '*.o' + #10 + '*.p3i' + #10 +
                  '*.dSYM/' + #10;
  for i := 1 to maxFiles do
    if sysFileExists(dir + fileNames[i]) then
      fail('init: ''' + dir + fileNames[i] + ''' already exists; nothing was written');
  for i := 1 to maxFiles do
  begin
    full := dir + fileNames[i];
    parent := parentOf(full);
    if parent <> '' then
      sysMakeDirs(parent);
    bufInit(text);
    bufAdd(text, fileTexts[i]);
    if not sysWriteFile(full, text.data, text.len) then
      fail('init: cannot write ''' + full + ''': ' + sysCreateError(full));
    bufFree(text);
  end;

  if here then
    sysWrite(sysOut, 'Created project ''' + name + ''' in the current directory:' + #10)
  else
    sysWrite(sysOut, 'Created project ''' + name + ''' in directory ' + name + ':' + #10);
  for i := 1 to maxFiles do
    sysWrite(sysOut, '  ' + dir + fileNames[i] + #10);
  if here then
    sysWrite(sysOut, 'Build it')
  else
    sysWrite(sysOut, 'cd ' + name + ', then build it');
  sysWrite(sysOut, ' with ''p3'' (or ''p3 task release'') and run bin/' + name +
                   ' (bin\' + name + '.exe on Windows).' + #10);
  sysFlush;
  sysExit(0);
end;

end.
