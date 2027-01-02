{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
program p3;
{$H+} { strings of any length (DIALECT.md section 2) }
{ The self-hosted Pascal compiler: command line and pipeline. It accepts
  the C++ p3's options (src/driver/main.cpp) and must behave the same.
  The dumps (--emit-tokens, --emit-parse-tree, --emit-ast) are written
  here; the IR from pcgen goes to pcdriver, which runs clang and the
  linker for -S, -c, -O and executables. }

uses pcsys, pcutil, pcdiag, pclex, pcast, pctypes, pcparse, pcprint, pcsema, pclayout, pcgen, pcproject,
     pcinit, pcfmt, pctest, pcbench, pcprofile, pcreport, pcdriver, pcllvm, pcsrcgen, pcctime, pcanalysis, pcir, pcverify, pcverifyrun;

type
  TAction = (actTokens, actParseTree, actAST, actModel, actSMT, actCheck, actLLVM, actAsm, actObj,
             actExe);

var
  inputFile, outputFile: string;
  action: TAction;
  mode: TLangMode;
  safeLevel: TSafeLevel;
  errorLimit: longint;
  werror, noUnusedVariable, noDeprecated, noOwnedBackref: boolean;
  { --Wunsafe / --Wno-unsafe (0: default, on for --safe=checked) }
  warnUnsafeOpt: longint;
  checksOnlyFlag, contractsFlag, assertionsOn, rangeChecksOn, overflowChecksOn, debugInfo, separateUnits, codeView: boolean;
  { --memtracking: -1 not given; else as optMemTracking }
  memTrackingOpt: longint;
  { -fincremental: compile the units whose object is out of date first }
  incremental: boolean;
  { --verbose[=text|json] (verboseOff, verboseText, verboseJson); the time it started }
  verboseMode: longint;
  { --report-unsafe[=text|json] (verboseOff, verboseText, verboseJson) }
  reportUnsafeMode: longint;
  givenReportUnsafe: boolean;
  { --write-deps=FILE (hidden): the files the compilation read }
  writeDepsPath: string;
  { --audit-proofs=FILE: see irAuditProofs }
  auditProofsPath: string;
  { -felide-proved-checks=FILE: see loadElision }
  elideProvedPath: string;
  { --fverify-strict (hidden): what must be proved to remove checks }
  verifyStrictFlag: boolean;
  listTestsFlag: boolean; { --list-tests (for p3 test): the unit's tests }
  listBenchesFlag: boolean; { --list-benches, the same for p3 bench }
  profileBuild: string; { --profile-build (for p3 profile): where the path goes }
  { --lsp-analyze (for the language server): check the file over the text
    given on standard input, with every error kept, and write the diagnostics
    as JSON; semantic analysis also runs on a tree with syntax errors }
  lspAnalyze: boolean;
  givenVerbose: boolean;
  startMillis: int64;
  { -ffast-math: set the fast-math flags on floating-point instructions }
  fastMath: boolean;
  { -mcpu / -mattr: the target CPU and features; "native" = the host CPU }
  targetCPU: string;
  targetFeatures: PName;
  givenCPU: boolean;
  { -Os (1) / -Oz (2): optimize for size }
  sizeLevel: longint;
  { -fkeep-unused: keep the routines and data nothing reachable refers to }
  keepUnused: boolean;
  optLevel: longint;
  { -fzero-init (1) / -fno-zero-init (-1), the last one given; 0: neither
    (local arrays, records and strings start zeroed at -O0 only) }
  zeroInitOpt: longint;
  outBuf: TBuf;
  { --generator, --generated-dir, --generator-timeout, --emit-model }
  generators: TPtrList; { of PName }
  generatedDir, emitModelAttr: string;
  generatorTimeout: longint;
  givenGeneratorTimeout: boolean;

{ Do local arrays, records and strings start zeroed? }
function zeroInit: boolean;
begin
  zeroInit := (zeroInitOpt > 0) or ((zeroInitOpt = 0) and (optLevel = 0));
end;

{ Ends the compilation with status; with --verbose, after its report. }
procedure leave(status: longint);
begin
  if lspAnalyze then
  begin
    analysisEnd;
    sysExit(0);
  end;
  if verboseMode <> verboseOff then
    printReport(verboseMode, status, sysClockMillis - startMillis);
  if reportUnsafeMode <> verboseOff then
    printUnsafeReport(reportUnsafeMode, ord(safeLevel), rangeChecksOn,
                      overflowChecksOn, optMemTracking);
  if (status = 0) and (writeDepsPath <> '') then
    writeDepsFile(writeDepsPath);
  sysExit(status);
end;

procedure usageError(const msg: string);
begin
  diagError(noLoc, msg);
  sysExit(1);
end;

{ The command-line parser's errors (llvm::cl): "<program>: <msg>". }
function programName: string;
var
  s: string;
  i: longint;
begin
  s := sysParamStr(0);
  for i := length(s) downto 1 do
    if sysIsPathSep(s[i]) then
    begin
      s := copy(s, i + 1, length(s));
      break;
    end;
  programName := s;
end;

procedure clError(const msg: string);
begin
  sysWrite(sysErr, programName + ': ' + msg + #10);
  sysExit(1);
end;

{ How llvm::cl prints an option name: -x for one letter, else --name. }
function dashed(const name: string): string;
begin
  if length(name) = 1 then
    dashed := '-' + name
  else
    dashed := '--' + name;
end;

procedure clOptionError(const name, msg: string);
begin
  clError('for the ' + dashed(name) + ' option: ' + msg);
end;

{ An unsigned number, as llvm::cl reads it for option name. }
function parseUInt(const name, s: string): longint;
var
  i: longint;
  v: int64;
  bad: boolean;
begin
  v := 0;
  bad := (s = '') or (length(s) > 10);
  for i := 1 to length(s) do
    if (s[i] < '0') or (s[i] > '9') then
      bad := true
    else if not bad then
      v := v * 10 + ord(s[i]) - ord('0');
  if bad or (v > 4294967295) then
    clOptionError(name, '''' + s + ''' value invalid for uint argument!');
  if v > 2147483647 then
    v := 2147483647;
  parseUInt := longint(v);
end;

procedure helpLine(const s: string);
begin
  sysWrite(sysOut, s + #10);
end;

procedure printHelp;
begin
  helpLine('OVERVIEW: p3 - Pascal compiler targeting LLVM');
  helpLine('');
  helpLine('USAGE: p3 [options] <input.pas>');
  helpLine('');
  helpLine('OPTIONS:');
  helpLine('');
  helpLine('Generic Options:');
  helpLine('');
  helpLine('  --help                       - Display available options (--help-hidden for more)');
  helpLine('  --help-list                  - Display list of available options (--help-list-hidden for more)');
  helpLine('  --version                    - Display the version of this program');
  helpLine('');
  helpLine('p3 options:');
  helpLine('');
  helpLine('  -I <dir>                     - Add a directory to search for units');
  helpLine('  -L <dir>                     - Add a directory to search for libraries (linking)');
  helpLine('  -O <level>                   - Optimization level (0-3)');
  helpLine('  Output kind (default: linked executable):');
  helpLine('      --emit-tokens               - Dump lexer tokens');
  helpLine('      --emit-ast                  - Dump the parsed AST');
  helpLine('      --emit-parse-tree           - Dump the parse tree (no semantic analysis; for testing)');
  helpLine('      --check                     - Check syntax and types only (no code generation)');
  helpLine('      --emit-llvm                 - Emit LLVM IR (.ll)');
  helpLine('      --emit-smt                  - Emit what a verifier must prove, as SMT-LIB');
  helpLine('      -S                         - Emit target assembly (.s)');
  helpLine('      -c                         - Emit an object file (.o)');
  helpLine('  --Werror                     - Treat warnings as errors');
  helpLine('  --Wno-deprecated             - Do not warn about uses of deprecated (experimental, platform, library, unimplemented) declarations');
  helpLine('  --Wno-owned-backref          - Do not warn about an owned field named like a back pointer (Parent, Owner, Prev ...)');
  helpLine('  --Wno-unsafe                 - Do not warn about unsafe constructs outside ''unsafe'' regions');
  helpLine('  --Wno-unused-variable        - Do not warn about unused variables');
  helpLine('  --Wunsafe                    - Warn about unsafe constructs outside ''unsafe'' regions');
  helpLine('  -d <name>                    - Define a symbol for conditional compilation ({$IFDEF}), with a value for {$IF}: NAME=value');
  helpLine('  --emit-model=<attr>          - Print the generator model of the types marked [attr] (for testing)');
  helpLine('  --fdiagnostics-color=<value> - Colorize diagnostics:');
  helpLine('    =auto                      -   If stderr is a tty');
  helpLine('    =always                    -   Always');
  helpLine('    =never                     -   Never');
  helpLine('  --ferror-limit=<N>           - Stop after N errors (0 = no limit)');
  helpLine('  --fkeep-unused               - Keep the routines and data that nothing reachable from the program refers to');
  helpLine('  --fno-omit-frame-pointer     - Keep the frame pointer in every routine, for profilers');
  helpLine('  --ffast-math                 - Set the fast-math flags on floating-point instructions (contraction, reassociation, no NaN/Inf assumptions)');
  helpLine('  -mcpu <cpu>                  - Target CPU (default: generic; ''native'': the host CPU)');
  helpLine('  -Os                          - Optimize for size (like -O2, SLP vectorization on)');
  helpLine('  -Oz                          - Optimize aggressively for size (like -Os)');
  helpLine('  --memtracking=<value>        - Record allocations for checked pointer arithmetic, where no {$memtracking} says: auto, on or off');
  helpLine('  -mattr <features>            - Target features, e.g. +avx2,-sse4.2');
  helpLine('  --fno-inline-runtime         - Do not inline the runtime''s functions (from -O1 they are, when compiling for the host)');
  helpLine('  --fno-internalize-runtime    - Keep the inlined runtime''s functions in the library (from -O1 the program gets its own copies, which the optimizer may specialize)');
  helpLine('  --fassertions                - Check Assert statements, where no {$C-} says otherwise');
  helpLine('  --fcontracts                 - Check requires and ensures, where no {$contracts off} says otherwise');
  helpLine('  --fno-overflow-checks        - Disable runtime integer overflow checks');
  helpLine('  --fno-range-checks           - Disable runtime range checks (subranges, array indices, ...)');
  helpLine('  --fno-zero-init              - Do not zero local arrays, records and strings (the default from -O1)');
  helpLine('  --fseparate-units            - Link separately compiled units (each compiled with -c to <unit>.o next to its source)');
  helpLine('  --fincremental               - With -fseparate-units: compile the units whose object is missing or out of date (the others are left alone), then link');
  helpLine('  --fwhole-program             - With -fseparate-units, from -O1: optimize the units'' code as part of the program instead of linking their objects');
  helpLine('  --fzero-init                 - Local arrays, records and strings start zeroed (the default at -O0)');
  helpLine('  -g                           - Generate debug information');
  helpLine('  --debug-format=<dwarf|codeview> - With -g: the debug information''s format; codeview (Windows targets) also writes <program>.pdb, for WinDbg, Visual Studio and the Windows profilers');
  helpLine('  --generated-dir=<dir>        - Where the generators'' code is written (default: gen next to the input)');
  helpLine('  --generator=<file>           - Build and run a source generator (a program that starts `generator Name for Attr;`) first');
  helpLine('  --generator-timeout=<seconds> - Seconds a generator may run (default 30)');
  helpLine('  -l <name>                    - Link with library <name>');
  helpLine('  --mode=<value>               - Language dialect:');
  helpLine('    =iso                       -   ISO 7185 Pascal');
  helpLine('    =tp                        -   Turbo/Free Pascal extensions');
  helpLine('    =objfpc                    -   Turbo/Free Pascal extensions and classes');
  helpLine('    =delphi                    -   objfpc, with a part of Delphi mode (as {$mode delphi})');
  helpLine('  --no-project                 - Do not read a project file (p3.json)');
  helpLine('  -o <file>                    - Write output to <file>');
  helpLine('  --project=<file>             - Read project settings from <file> (default: the first p3.json in the input file''s directory or its parents)');
  helpLine('  --audit-proofs=<file>        - Keep every check, and stop with "proof violated" when one that ''p3 verify --write-proofs=<file>'' proved fails at run time (implies --fcontracts and -fno-check-elision; for testing the verifier)');
  helpLine('  --felide-proved-checks=<file> - Leave out the checks of the routines that <file>, written by ''p3 verify --write-elision=<file>'', says are proved and that have not changed since; what the proofs take for granted is checked where other code calls them');
  helpLine('  --report-checks              - After optimization, list each range, overflow and division check the code still has, by file, line and column');
  helpLine('  --report-kept-locals         - List the local variables that a try statement keeps in memory, not in registers, and what reads them after an exception');
  helpLine('  --report-unsafe-exclude=<path> - Leave out of --report-unsafe the files whose path starts with <path>, or has it after a slash (repeatable)');
  helpLine('  --report-unsafe[=<text|json>] - Report what the build relied on: unsafe and unchecked regions, escape-hatch constructs outside unsafe, external declarations, {$R-} and {$Q-}');
  helpLine('  --safe=<value>               - Memory safety level:');
  helpLine('    =standard                  -   Standard language rules (default)');
  helpLine('    =checked                   -   Standard rules, plus the unsafe warning (--Wunsafe); no run-time checks');
  helpLine('    =verified                  -   Checked plus compile-time pointer checks (forces {$T+})');
  helpLine('  --target=<triple>            - Target triple (default: host)');
  helpLine('  --task=<name>                - Use the settings of the project file''s task <name> (also: p3 task <name>)');
  helpLine('  --verbose[=<text|json>]      - Report on the compilation: files, lines, warnings, and the unsafe/unchecked regions (--verbose=json: as JSON)');
end;

const
  numFlags = 46;
  flagNames: array[1..numFlags] of string = (
    'help', 'help-list', 'version', 'emit-tokens', 'emit-ast', 'emit-parse-tree',
    'check', 'fsyntax-only',
    'emit-llvm', 'emit-smt', 'S', 'c', 'Werror', 'Wno-unused-variable', 'Wno-deprecated', 'Wno-owned-backref',
    'Wunsafe', 'Wno-unsafe', 'fassertions', 'fcontracts', 'fverify-checks-only', 'fverify-strict', 'fno-overflow-checks',
    'fno-range-checks', 'fseparate-units', 'g', 'no-project', 'fzero-init',
    'fno-zero-init', 'fno-inline-runtime', 'fkeep-unused', 'ffast-math', 'Os', 'Oz',
    'fno-internalize-runtime', 'fwhole-program', 'verbose', 'report-unsafe', 'list-tests', 'list-benches', 'lsp-analyze',
    'fincremental', 'fno-check-elision', 'report-checks', 'report-kept-locals',
    'fno-omit-frame-pointer');
  numValueOpts = 28;
  valueOptNames: array[1..numValueOpts] of string = (
    'memtracking',
    'o', 'mode', 'safe', 'fdiagnostics-color', 'ferror-limit', 'target', 'I', 'O',
    'L', 'l', 'd', 'project', 'mcpu', 'mattr', 'generator', 'generated-dir',
    'generator-timeout', 'emit-model', 'task', 'default-mode', 'debug-format',
    'coverage-file', 'profile-build', 'report-unsafe-exclude', 'write-deps', 'audit-proofs',
    'felide-proved-checks');

function isFlag(const name: string): boolean;
var
  i: longint;
begin
  for i := 1 to numFlags do
    if flagNames[i] = name then
      exit(true);
  isFlag := false;
end;

function isValueOpt(const name: string): boolean;
var
  i: longint;
begin
  for i := 1 to numValueOpts do
    if valueOptNames[i] = name then
      exit(true);
  isValueOpt := false;
end;

{ The edit distance of a and b, replacements allowed
  (llvm::StringRef::edit_distance). }
function editDistance(const a, b: string): longint;
var
  row: array[0..255] of longint;
  i, j, prev, cur: longint;
begin
  for j := 0 to length(b) do
    row[j] := j;
  for i := 1 to length(a) do
  begin
    prev := row[0];
    row[0] := i;
    for j := 1 to length(b) do
    begin
      cur := row[j];
      if a[i] = b[j] then
        row[j] := prev
      else
      begin
        row[j] := prev + 1;
        if row[j - 1] + 1 < row[j] then
          row[j] := row[j - 1] + 1;
        if cur + 1 < row[j] then
          row[j] := cur + 1;
      end;
      prev := cur;
    end;
  end;
  editDistance := row[length(b)];
end;

{ "Unknown command line argument", with the nearest of p3's options (as
  llvm::cl suggests it). }
procedure unknownArgument(const arg, body: string);
var
  i, d, best: longint;
  lhs, rhs, nearest, name: string;
  hasEq: boolean;
begin
  sysWrite(sysErr, programName + ': Unknown command line argument ''' + arg +
                   '''.  Try: ''' + sysParamStr(0) + ' --help''' + #10);
  hasEq := pos('=', body) > 0;
  lhs := body;
  rhs := '';
  if hasEq then
  begin
    lhs := copy(body, 1, pos('=', body) - 1);
    rhs := copy(body, pos('=', body) + 1, length(body));
  end;
  best := -1;
  nearest := '';
  for i := 1 to numFlags + numValueOpts do
  begin
    if i <= numFlags then
    begin
      name := flagNames[i];
      d := editDistance(name, body);
    end
    else
    begin
      name := valueOptNames[i - numFlags];
      d := editDistance(name, lhs);
    end;
    if (best < 0) or (d < best) then
    begin
      best := d;
      if (i <= numFlags) or not hasEq then
        nearest := dashed(name)
      else
        nearest := dashed(name) + '=' + rhs;
    end;
  end;
  sysWrite(sysErr, programName + ': Did you mean ''' + nearest + '''?' + #10);
  sysExit(1);
end;

var
  targetTriple: string;
  targetLayout: string; { its data layout }
  { the project file (p3.json): --project, --no-project; options with a
    value given on the command line, which override its settings }
  projectFile, taskName: string;
  noProject: boolean;
  givenOutput, givenMode, givenSafe, givenOptLevel, givenTarget, givenErrorLimit, givenDebugFormat: boolean;

procedure parseArgs; forward;

{ --audit-proofs: reads what `p3 verify --write-proofs` proved (one "path:line:col
  kind" on each line) and turns on what the audit needs. }
procedure loadAuditProofs(const path: string);
var
  auditMark: longint;
  data: PCharArray;
  len, i, start: int64;
  line: string;
  c: char;
  sp: longint;
begin
  irAuditProofs := true;
  contractsFlag := true;
  irNoCheckElision := true;
  llKeepChecks := true;
  mapInit(irProvedChecks);
  if not readWhole(path, data, len) then
  begin
    diagError(noLoc, 'cannot read ''' + path + '''');
    exit;
  end;
  start := 0;
  for i := 0 to len do
    if (i = len) or (data^[i] = #10) then
    begin
      line := '';
      while start < i do
      begin
        c := data^[start];
        if c <> #13 then
          line := line + c;
        start := start + 1;
      end;
      start := i + 1;
      sp := length(line);
      while (sp > 0) and (line[sp] <> ' ') do
        sp := sp - 1;
      if sp > 0 then { "path:line:col kind" -> "path:line:col:kind" }
        mapPut(irProvedChecks,
               intern(copy(line, 1, sp - 1) + ':' + copy(line, sp + 1, length(line)))^.id,
               @auditMark);
    end;
end;

{ -felide-proved-checks: encodes the routines again, as strictly as `p3 verify
  --write-elision` did, and looks for each script in what that wrote: a routine
  that changed since (or whose options, types or callees did) is not in it, and
  keeps its checks. units: the program's, compiled with it. }
procedure loadElision(root: PDecl; const units: TPtrList);
var
  text: TBuf;
  encoded: TPtrList;
  proved: TIntMap;
  data: PCharArray;
  len, i, start: int64;
  line: string;
  k: longint;
  r: PEncoded;
  first: boolean;
begin
  reportElided := elideProvedPath <> '';
  irEliding := nil;
  listInit(irRemovedChecks);
  listInit(irKeptLocals);
  listInit(irKeptVars);
  bufInit(llRemovedReport);
  if not reportElided then
    exit;
  if irNoCheckElision then
  begin
    if auditProofsPath <> '' then
      line := '--audit-proofs'
    else
      line := '-fno-check-elision';
    diagError(noLoc, '-felide-proved-checks removes checks, and ' + line +
                     ' keeps them all: give one of them');
    exit;
  end;
  if not readWhole(elideProvedPath, data, len) then
  begin
    diagError(noLoc, 'cannot read ''' + elideProvedPath + '''');
    exit;
  end;
  mapInit(proved);
  first := true;
  start := 0;
  line := '';
  for i := 0 to len do
    if (i = len) or (data^[i] = #10) then
    begin
      line := '';
      while start < i do
      begin
        if data^[start] <> #13 then
          line := line + data^[start];
        start := start + 1;
      end;
      start := i + 1;
      if first then
      begin
        first := false;
        if line <> elisionHeader then
        begin
          diagWarning(noLoc, '''' + elideProvedPath + ''' was not written by ' +
                      'this version of ''p3 verify --write-elision'': every ' +
                      'check is kept');
          exit;
        end;
      end
      else if pos(' ', line) > 0 then
        mapPut(proved, intern(copy(line, 1, pos(' ', line) - 1))^.id, root);
    end;

  bufInit(text);
  listInit(encoded);
  for k := 0 to units.count - 1 do
    emitSmtLib(text, PDecl(listGet(units, k)), mode = lmISO, overflowChecksOn,
               rangeChecksOn, false, true, encoded);
  emitSmtLib(text, root, mode = lmISO, overflowChecksOn, rangeChecksOn, false,
             true, encoded);
  bufFree(text);
  findElidable(encoded, proved);
  for k := 0 to encoded.count - 1 do
  begin
    r := PEncoded(listGet(encoded, k));
    if r^.keeps <> '' then
      continue;
    r^.decl^.cgElide := r;
    if r^.checks.count > 0 then
      addSafetyMarkText(smkChecksProved, r^.decl^.loc, r^.name);
  end;
end;

{ --report-kept-locals: what the code generator noted, on standard error. }
procedure reportKeptLocals;
var
  b: TBuf;
  i: longint;
  r: PRemoved;
begin
  if not irReportKept then
    exit;
  bufInit(b);
  for i := 0 to irKeptLocals.count - 1 do
  begin
    r := PRemoved(listGet(irKeptLocals, i));
    bufAdd(b, r^.path + ':' + intToStr(r^.line) + ':' + intToStr(r^.col) +
              ': ' + r^.message + #10);
  end;
  bufAdd(b, 'p3: ' + intToStr(irKeptVars.count));
  if irKeptVars.count = 1 then
    bufAdd(b, ' local')
  else
    bufAdd(b, ' locals');
  bufAdd(b, ' kept in memory by a try' + #10);
  bufWrite(b, sysErr);
  sysFlush;
  bufFree(b);
end;

{ --report-checks: the checks left out as proved, for llRemovedReport. }
procedure reportRemoved;
var
  i: longint;
  r: PRemoved;
begin
  if not reportElided then
    exit;
  for i := 0 to irRemovedChecks.count - 1 do
  begin
    r := PRemoved(listGet(irRemovedChecks, i));
    bufAdd(llRemovedReport, r^.path + ':' + intToStr(r^.line) + ':' +
           intToStr(r^.col) + ': check removed: proved: ' + r^.message + #10);
  end;
  bufAdd(llRemovedReport, 'p3: ' + intToStr(irRemovedChecks.count));
  if irRemovedChecks.count = 1 then
    bufAdd(llRemovedReport, ' check')
  else
    bufAdd(llRemovedReport, ' checks');
  bufAdd(llRemovedReport, ' removed: proved' + #10);
end;

{ The project file's settings (p3.json, see pcproject.pas), under the
  command line's; its lists after the command line's. }
procedure applyProject;
var
  s: TProjectSettings;
  buildsMain: boolean;
  i, slash: longint;
  defines: TPtrList; { of PName }
begin
  if noProject then
  begin
    if taskName <> '' then
    begin
      diagError(noLoc, 'task ''' + taskName + ''' needs the project file, and ' +
                       '--no-project is given');
      sysExit(1);
    end;
    exit;
  end;
  if not loadProject(projectFile, inputFile, taskName, s) then
  begin
    if lspAnalyze then
      leave(1); { (the error is the report) }
    sysExit(1);
  end;
  if s.path = '' then
    exit;
  buildsMain := inputFile = '';
  if buildsMain and s.hasMain then
    inputFile := projectPath(s, s.main);
  if buildsMain and s.hasOutput and not givenOutput and (action = actExe) then
  begin
    outputFile := projectPath(s, s.output);
    slash := length(outputFile);
    while (slash > 0) and not sysIsPathSep(outputFile[slash]) do
      slash := slash - 1;
    if slash > 1 then
      sysMakeDirs(copy(outputFile, 1, slash - 1));
  end;
  if s.hasMode and not givenMode then
  begin
    mode := s.mode;
    delphiDefault := s.delphi;
  end;
  if s.hasSafe and not givenSafe then
    safeLevel := s.safe;
  if s.hasOptLevel and not givenOptLevel then
    optLevel := s.optLevel;
  if s.hasTarget and not givenTarget then
    targetTriple := s.target;
  if s.hasCPU and not givenCPU then
    targetCPU := s.cpu;
  if s.hasFeatures and (targetFeatures^.len = 0) then { -mattr wins }
    targetFeatures := intern(s.features);
  if s.hasErrorLimit and not givenErrorLimit then
    errorLimit := s.errorLimit;
  if s.hasDebugFormat and not givenDebugFormat then
    codeView := s.codeView;
  debugInfo := debugInfo or s.debug;
  if s.hasVerbose and not givenVerbose then
    verboseMode := s.verbose;
  if s.hasReportUnsafe and not givenReportUnsafe then
    reportUnsafeMode := s.reportUnsafe;
  separateUnits := separateUnits or s.separateUnits;
  incremental := incremental or s.incremental;
  if s.wholeProgram then
    enableWholeProgram;
  werror := werror or s.warningsAsErrors;
  noUnusedVariable := noUnusedVariable or not s.warnUnusedVariables;
  noDeprecated := noDeprecated or not s.warnDeprecated;
  if (warnUnsafeOpt = 0) and s.hasWarnUnsafe then
  begin
    if s.warnUnsafe then
      warnUnsafeOpt := 1
    else
      warnUnsafeOpt := -1;
  end;
  rangeChecksOn := rangeChecksOn and s.rangeChecks;
  overflowChecksOn := overflowChecksOn and s.overflowChecks;
  assertionsOn := assertionsOn or s.assertions;
  contractsFlag := contractsFlag or s.contracts;
  checksOnlyFlag := checksOnlyFlag or s.verifyChecksOnly;
  if (memTrackingOpt < 0) and (s.memTracking >= 0) then
  begin
    memTrackingOpt := s.memTracking;
    optMemTracking := s.memTracking;
  end;
  for i := 0 to s.unitPaths.count - 1 do
    listAdd(includeDirs, intern(projectPath(s, nameStr(PName(listGet(s.unitPaths, i))))));
  for i := 0 to s.libraryPaths.count - 1 do
    addLinkerArg('-L' + projectPath(s, nameStr(PName(listGet(s.libraryPaths, i)))));
  for i := 0 to s.generators.count - 1 do
    if isLibraryGenerator(nameStr(PName(listGet(s.generators, i)))) then
      listAdd(generators, listGet(s.generators, i)) { (a library one: its name) }
    else
      listAdd(generators, intern(projectPath(s, nameStr(PName(listGet(s.generators, i))))));
  if s.hasGeneratedDir and (generatedDir = '') then
    generatedDir := projectPath(s, s.generatedDir);
  if s.hasGeneratorTimeout and not givenGeneratorTimeout then
    generatorTimeout := s.generatorTimeout;
  { (first: a value on the command line replaces the project's) }
  listInit(defines);
  for i := 0 to s.defines.count - 1 do
    listAdd(defines, listGet(s.defines, i));
  for i := 0 to commandLineDefines.count - 1 do
    listAdd(defines, listGet(commandLineDefines, i));
  commandLineDefines := defines;
  for i := 0 to s.libraries.count - 1 do
    addLinkerArg('-l' + nameStr(PName(listGet(s.libraries, i))));
  { (the language mode and diagnostic settings, again) }
  diagSetErrorLimit(errorLimit);
  diagSetWarningsAsErrors(werror);
  if noUnusedVariable then
    diagDisableWarning('unused-variable');
  if noDeprecated then
    diagDisableWarning('deprecated');
  if noOwnedBackref then
    diagDisableWarning('owned-backref');
  if buildsMain and not s.hasMain then
  begin
    diagError(noLoc, 'no input file, and the project file ''' + s.path +
                     ''' has no "main" program');
    sysExit(1);
  end;
end;

procedure parseArgs;
var
  i: longint;
  arg, body, name, value, symbol, symbolValue: string;
  hasValue, positionalOnly, leadingEq, paramsAdded, symbolHasValue: boolean;
  extra: TPtrList; { of PName }
  insertAt: longint;

  { The arguments: the command line's, with the project's "params" (extra)
    at insertAt }
  function argTotal: longint;
  begin
    argTotal := paramcount + extra.count;
  end;

  function argAt(k: longint): string;
  begin
    if k < insertAt then
      argAt := sysParamStr(k)
    else if k < insertAt + extra.count then
      argAt := nameStr(PName(listGet(extra, k - insertAt)))
    else
      argAt := sysParamStr(k - extra.count);
  end;

  { Reads the project's "params", quietly (applyProject reads the file again,
    and reports), to be read as arguments from here on. }
  procedure addParams;
  var
    s: TProjectSettings;
    source: string;
  begin
    paramsAdded := true;
    if noProject or lspAnalyze then
      exit;
    source := inputFile;
    if (source = '') and (i < paramcount) then
      source := sysParamStr(i + 1); { (after a "--") }
    diagSetMuted(true);
    if loadProject(projectFile, source, taskName, s) then
    begin
      extra := s.params;
      insertAt := i;
      if extra.count > 0 then
        leadingEq := false;
    end;
    diagSetMuted(false);
  end;

  { The value of "-name=value" or of the next argument. }
  function takeValue: string;
  begin
    if hasValue then
      exit(value);
    if i >= argTotal then
      clOptionError(name, 'requires a value!');
    i := i + 1;
    takeValue := argAt(i);
  end;

  procedure positional;
  begin
    if inputFile <> '' then
    begin
      sysWrite(sysErr, programName + ': Too many positional arguments specified!' + #10);
      sysWrite(sysErr, 'Can specify at most 1 positional arguments: See: ' +
                       sysParamStr(0) + ' --help' + #10);
      sysExit(1);
    end;
    inputFile := arg;
  end;

begin
  inputFile := '';
  outputFile := '';
  generatedDir := '';
  emitModelAttr := '';
  generatorTimeout := 30;
  givenGeneratorTimeout := false;
  targetTriple := '';
  action := actExe;
  mode := lmISO;
  delphiDefault := false;
  safeLevel := slStandard;
  errorLimit := 20;
  werror := false;
  noUnusedVariable := false;
  noDeprecated := false;
  noOwnedBackref := false;
  optLevel := 0;
  zeroInitOpt := 0;
  rangeChecksOn := true;
  overflowChecksOn := true;
  assertionsOn := false;
  contractsFlag := false;
  checksOnlyFlag := false;
  fastMath := false;
  irFramePointers := false;
  llFramePointers := false;
  memTrackingOpt := -1;
  optMemTracking := 0;
  targetCPU := 'generic';
  targetFeatures := intern('');
  givenCPU := false;
  sizeLevel := 0;
  debugInfo := false;
  codeView := false;
  verboseMode := verboseOff;
  reportUnsafeMode := verboseOff;
  givenReportUnsafe := false;
  writeDepsPath := '';
  auditProofsPath := '';
  elideProvedPath := '';
  verifyStrictFlag := false;
  listTestsFlag := false;
  listBenchesFlag := false;
  profileBuild := '';
  lspAnalyze := false;
  givenVerbose := false;
  startMillis := sysClockMillis;
  keepUnused := false;
  separateUnits := false;
  incremental := false;
  projectFile := '';
  taskName := '';
  noProject := false;
  givenOutput := false;
  givenMode := false;
  givenSafe := false;
  givenOptLevel := false;
  givenTarget := false;
  givenErrorLimit := false;
  givenDebugFormat := false;
  positionalOnly := false;
  leadingEq := true;
  paramsAdded := false;
  listInit(extra);
  insertAt := paramcount + 1;
  i := 1;
  while true do
  begin
    if not paramsAdded then
      if i > paramcount then
        addParams
      else if not positionalOnly and (sysParamStr(i) = '--') then
        addParams;
    if i > argTotal then
      break;
    arg := argAt(i);
    { p3 init [<name>]: the scaffolder. p3 fmt: the formatter. p3 task <name> [options]:
      --task=<name> [options]. The word comes first,
      or after options of the --name=value form only (a wrapper's
      -fdiagnostics-color=never): any other option may take "task" as its value. }
    if leadingEq and not positionalOnly and (arg = 'init') then
      runInit(i + 1); { exits }
    if leadingEq and not positionalOnly and (arg = 'fmt') then
      runFormat(i + 1); { exits }
    if leadingEq and not positionalOnly and (arg = 'test') then
      runTest(i + 1); { exits }
    if leadingEq and not positionalOnly and (arg = 'verify') then
      runVerify(i + 1); { exits }
    if leadingEq and not positionalOnly and (arg = 'bench') then
      runBench(i + 1); { exits }
    if leadingEq and not positionalOnly and (arg = 'profile') then
      runProfile(i, llvmDefaultTriple); { exits }
    if leadingEq and not positionalOnly and (arg = 'task') then
    begin
      if (i >= argTotal) or (length(argAt(i + 1)) = 0) or
         (argAt(i + 1)[1] = '-') then
      begin
        sysWrite(sysErr, 'p3: error: ''task'' needs the name of a task of ' +
                         'the project file: p3 task <name>' + #10);
        sysExit(1);
      end;
      taskName := argAt(i + 1);
      i := i + 2;
      leadingEq := false;
      continue;
    end;
    if not ((length(arg) > 1) and (arg[1] = '-') and (pos('=', arg) > 0)) then
      leadingEq := false;
    if positionalOnly or (length(arg) < 2) or (arg[1] <> '-') then
    begin
      { '-' alone is standard input }
      positional;
      i := i + 1;
      continue;
    end;
    if arg = '--' then
    begin
      { only positional arguments follow }
      positionalOnly := true;
      i := i + 1;
      continue;
    end;
    { -name / --name, optionally =value }
    body := copy(arg, 2, length(arg));
    if body[1] = '-' then
      body := copy(body, 2, length(body));
    name := body;
    value := '';
    hasValue := pos('=', body) > 0;
    if hasValue then
    begin
      name := copy(body, 1, pos('=', body) - 1);
      value := copy(body, pos('=', body) + 1, length(body));
    end;
    { -Idir, -O2, -lname, -Ldir, -dNAME: prefix options }
    if not isFlag(name) and not isValueOpt(name) and (body <> '') and
       ((body[1] = 'I') or (body[1] = 'O') or (body[1] = 'l') or (body[1] = 'L') or
        (body[1] = 'd')) then
    begin
      name := body[1];
      value := copy(body, 2, length(body));
      hasValue := true;
    end;
    if (name = 'help') or (name = 'help-list') then
    begin
      printHelp;
      sysExit(0);
    end
    else if name = 'version' then
    begin
      printVersion;
      sysExit(0);
    end
    else if name = 'emit-tokens' then
      action := actTokens
    else if name = 'emit-parse-tree' then
      action := actParseTree
    else if (name = 'check') or (name = 'fsyntax-only') then
      action := actCheck
    else if name = 'emit-ast' then
      action := actAST
    else if name = 'emit-llvm' then
      action := actLLVM
    else if name = 'emit-smt' then
      action := actSMT
    else if name = 'S' then
      action := actAsm
    else if name = 'c' then
      action := actObj
    else if name = 'Werror' then
      werror := true
    else if name = 'Wno-unused-variable' then
      noUnusedVariable := true
    else if name = 'Wno-deprecated' then
      noDeprecated := true
    else if name = 'Wno-owned-backref' then
      noOwnedBackref := true
    else if name = 'Wunsafe' then
      warnUnsafeOpt := 1
    else if name = 'Wno-unsafe' then
      warnUnsafeOpt := -1
    else if name = 'fno-range-checks' then
      rangeChecksOn := false
    else if name = 'fassertions' then
      assertionsOn := true
    else if name = 'fcontracts' then
      contractsFlag := true
    else if name = 'fverify-checks-only' then
      checksOnlyFlag := true
    else if name = 'fverify-strict' then
      verifyStrictFlag := true
    else if name = 'fno-overflow-checks' then
      overflowChecksOn := false
    else if name = 'fno-omit-frame-pointer' then
    begin
      irFramePointers := true;
      llFramePointers := true;
    end
    else if name = 'ffast-math' then
      fastMath := true
    else if name = 'list-tests' then
      listTestsFlag := true
    else if name = 'list-benches' then
      listBenchesFlag := true
    else if name = 'lsp-analyze' then
    begin
      lspAnalyze := true;
      action := actCheck;
      errorLimit := 0;
    end
    else if name = 'fno-inline-runtime' then
      disableRuntimeInlining
    else if name = 'fno-internalize-runtime' then
      disableRuntimeInternalizing
    else if name = 'verbose' then
    begin
      if not hasValue or (value = 'text') then
        verboseMode := verboseText
      else if value = 'json' then
        verboseMode := verboseJson
      else
        usageError('--verbose takes ''text'' or ''json'', not ''' + value + '''');
      givenVerbose := true;
    end
    else if name = 'report-unsafe' then
    begin
      if not hasValue or (value = 'text') then
        reportUnsafeMode := verboseText
      else if value = 'json' then
        reportUnsafeMode := verboseJson
      else
        usageError('--report-unsafe takes ''text'' or ''json'', not ''' + value + '''');
      givenReportUnsafe := true;
    end
    else if name = 'write-deps' then
      writeDepsPath := takeValue
    else if name = 'audit-proofs' then
      auditProofsPath := takeValue
    else if name = 'felide-proved-checks' then
      elideProvedPath := takeValue
    else if name = 'report-unsafe-exclude' then
      addReportExclude(takeValue)
    else if name = 'fwhole-program' then
      enableWholeProgram
    else if name = 'fkeep-unused' then
      keepUnused := true
    else if name = 'fno-check-elision' then
    begin
      irNoCheckElision := true;
      llKeepChecks := true;
    end
    else if name = 'report-checks' then
      llReportChecks := true
    else if name = 'report-kept-locals' then
      irReportKept := true
    else if name = 'fzero-init' then
      zeroInitOpt := 1
    else if name = 'fno-zero-init' then
      zeroInitOpt := -1
    else if name = 'g' then
      debugInfo := true
    else if name = 'fseparate-units' then
      separateUnits := true
    else if name = 'fincremental' then
      incremental := true
    else if name = 'no-project' then
      noProject := true
    else if name = 'project' then
      projectFile := takeValue
    else if name = 'task' then
      taskName := takeValue
    else if name = 'o' then
    begin
      outputFile := takeValue;
      givenOutput := true;
    end
    else if name = 'mode' then
    begin
      givenMode := true;
      value := takeValue;
      delphiDefault := value = 'delphi';
      if value = 'tp' then
        mode := lmTP
      else if (value = 'objfpc') or delphiDefault then
        mode := lmObjFPC
      else if value = 'iso' then
        mode := lmISO
      else
        clOptionError(name, 'Cannot find option named ''' + value + '''!');
    end
    else if name = 'default-mode' then
    begin
      { (for --lsp-analyze) the mode when no project file gives one }
      value := takeValue;
      delphiDefault := value = 'delphi';
      if value = 'tp' then
        mode := lmTP
      else if (value = 'objfpc') or delphiDefault then
        mode := lmObjFPC
      else if value = 'iso' then
        mode := lmISO
      else
        clOptionError(name, 'Cannot find option named ''' + value + '''!');
    end
    else if name = 'safe' then
    begin
      givenSafe := true;
      value := takeValue;
      if value = 'standard' then
        safeLevel := slStandard
      else if value = 'checked' then
        safeLevel := slChecked
      else if value = 'verified' then
        safeLevel := slVerified
      else
        clOptionError(name, 'Cannot find option named ''' + value + '''!');
    end
    else if name = 'fdiagnostics-color' then
    begin
      value := takeValue;
      if (value <> 'auto') and (value <> 'always') and (value <> 'never') then
        clOptionError(name, 'Cannot find option named ''' + value + '''!');
      { colors are not supported yet }
    end
    else if name = 'ferror-limit' then
    begin
      errorLimit := parseUInt(name, takeValue);
      givenErrorLimit := true;
    end
    else if name = 'debug-format' then
    begin
      value := takeValue;
      if (value <> 'dwarf') and (value <> 'codeview') then
        usageError('--debug-format takes ''dwarf'' or ''codeview'', not ''' + value + '''');
      codeView := value = 'codeview';
      givenDebugFormat := true;
    end
    else if name = 'target' then
    begin
      targetTriple := takeValue;
      givenTarget := true;
    end
    else if name = 'memtracking' then
    begin
      value := takeValue;
      if value = 'auto' then
        memTrackingOpt := 0
      else if value = 'on' then
        memTrackingOpt := 1
      else if value = 'off' then
        memTrackingOpt := 2
      else
        clOptionError(name, 'Cannot find option named ''' + value + '''!');
      optMemTracking := memTrackingOpt;
    end
    else if name = 'mcpu' then
    begin
      targetCPU := takeValue;
      givenCPU := true;
    end
    else if name = 'mattr' then
      targetFeatures := intern(takeValue)
    else if name = 'generator' then
      listAdd(generators, intern(takeValue))
    else if name = 'generated-dir' then
      generatedDir := takeValue
    else if name = 'coverage-file' then { (for p3 test --coverage) }
      llCoverageFile := takeValue
    else if name = 'profile-build' then { (for p3 profile) }
      profileBuild := takeValue
    else if name = 'generator-timeout' then
    begin
      generatorTimeout := parseUInt(name, takeValue);
      givenGeneratorTimeout := true;
    end
    else if name = 'emit-model' then
    begin
      action := actModel;
      emitModelAttr := lowerStr(takeValue);
    end
    else if name = 'I' then
      listAdd(includeDirs, intern(takeValue))
    else if name = 'd' then
    begin
      value := takeValue;
      if not splitDefine(value, symbol, symbolValue, symbolHasValue) then
        usageError('-d takes NAME or NAME=value, not ''' + value + '''');
      listAdd(commandLineDefines, intern(value));
    end
    else if name = 'O' then
    begin
      optLevel := parseUInt(name, takeValue);
      sizeLevel := 0;
      givenOptLevel := true;
    end
    else if name = 'Os' then
    begin
      optLevel := 2;
      sizeLevel := 1;
      givenOptLevel := true;
    end
    else if name = 'Oz' then
    begin
      optLevel := 2;
      sizeLevel := 2;
      givenOptLevel := true;
    end
    else if name = 'l' then
      addLinkerArg('-l' + takeValue)
    else if name = 'L' then
      addLinkerArg('-L' + takeValue)
    else
      unknownArgument(arg, body);
    i := i + 1;
  end;
end;

procedure dumpTokens(fid: longint);
var
  lx: TLexer;
  t: TToken;
  f, line, col: longint;
begin
  lexInit(lx, fid, mode);
  if delphiDefault then
    lexStartInDelphiMode(lx);
  repeat
    lexNext(lx, t);
    smPresumed(t.loc, f, line, col);
    bufAddInt(outBuf, line);
    bufAddChar(outBuf, ':');
    bufAddInt(outBuf, col);
    bufAddChar(outBuf, ' ');
    bufAdd(outBuf, tokenNames[t.kind]);
    bufAdd(outBuf, ' ''');
    bufAddTokenText(outBuf, t);
    bufAddChar(outBuf, '''');
    case t.kind of
      tkIdentifier:
        begin
          bufAdd(outBuf, ' name=');
          bufAddName(outBuf, t.name);
        end;
      tkIntegerLiteral:
        bufAdd(outBuf, ' value=' + uintToStr(t.intValue));
      tkRealLiteral:
        bufAdd(outBuf, ' value=' + formatG(t.realValue, 6));
      tkStringLiteral, tkTemplateHead, tkTemplateMiddle, tkTemplateTail:
        begin
          bufAdd(outBuf, ' value="');
          bufAddEscaped(outBuf, t.strValue^.chars, 0, t.strValue^.len);
          bufAddChar(outBuf, '"');
        end;
    else
      ;
    end;
    bufAddChar(outBuf, #10);
  until (t.kind = tkEof) or diagShouldStop;
end;

{ --- Units (Driver::loadUnits) --- }

var
  units: TPtrList;      { of PDecl, in the order in which they are initialized }
  unitsDone: TIntMap;   { name id -> PDecl }
  inProgress: TIntMap;  { name id -> non-nil while being parsed }
  { uses that failed to load, by the location of the name: not tried again
    when the units are loaded once more, after an early load for
    declared(NAME) }
  failedUses: TIntMap;

{ optimization3 item 2: on AArch64 Linux, atomics use the library's
  __aarch64_* helpers, which run the LSE instructions where the CPU has
  them and an LL/SC loop elsewhere (clang's default there). Without the
  feature the generic CPU always gets the loop, in the program's code and in
  the inlined runtime (reference counts). A -mattr that says anything about
  LSE is left alone. Darwin is not changed: not measured. }
{ Does n hold s (lower case), letters in either case? }
function nameHasText(n: PName; const s: string): boolean;
var
  i: int64;
  k: longint;
begin
  nameHasText := false;
  for i := 0 to n^.len - length(s) do
  begin
    k := 0;
    {$R-}
    while (k < length(s)) and (lowerChar(n^.chars^[i + k]) = s[k + 1]) do
      k := k + 1;
    {$R+}
    if k = length(s) then
      exit(true);
  end;
end;

procedure addDefaultTargetFeatures(const triple: string; var features: PName);
var
  b: TBuf;
begin
  { 32-bit x86: reals are SSE2's, as elsewhere; the x87 rounds them otherwise }
  if isX86Triple(triple) and not nameHasText(features, 'sse2') then
  begin
    bufInit(b);
    bufAdd(b, '+sse2');
    if features^.len > 0 then
      bufAddChar(b, ',');
    bufAddName(b, features);
    features := internChars(b.data, 0, b.len);
    bufFree(b);
  end;
  if (pos('aarch64', triple) <> 1) or (pos('linux', triple) = 0) then
    exit;
  if nameHasText(features, 'lse') or nameHasText(features, 'outline-atomics') then
    exit;
  bufInit(b);
  bufAddName(b, features);
  if features^.len > 0 then
    bufAddChar(b, ',');
  bufAdd(b, '+outline-atomics');
  features := internChars(b.data, 0, b.len);
  bufFree(b);
end;

{ The symbols Free Pascal predefines for the targets p3's library supports
  (Linux, macOS and Windows; x86-64, AArch64 and 32-bit x86). }
procedure addTargetDefines(const triple: string);
var
  x86, arm, x32: boolean;

  procedure def(const name: string);
  begin
    listAdd(commandLineDefines, intern(name));
  end;

begin
  x86 := (pos('x86_64', triple) = 1) or (pos('amd64', triple) = 1);
  arm := (pos('aarch64', triple) = 1) or (pos('arm64', triple) = 1);
  x32 := isX86Triple(triple);
  if pos('linux', triple) > 0 then
  begin
    def('LINUX');
    def('UNIX');
  end
  else if (pos('darwin', triple) > 0) or (pos('macos', triple) > 0) then
  begin
    def('DARWIN');
    def('BSD');
    def('UNIX');
  end
  else if (pos('windows', triple) > 0) or (pos('mingw', triple) > 0) or
          (pos('win32', triple) > 0) then
  begin
    def('WINDOWS');
    def('MSWINDOWS');
    if x86 or arm then
      def('WIN64')
    else if x32 then
      def('WIN32');
  end;
  if x86 then
  begin
    def('CPUX86_64');
    def('CPUAMD64');
    def('CPU64');
  end
  else if arm then
  begin
    def('CPUAARCH64');
    def('CPU64');
  end
  else if x32 then
  begin
    def('CPU386');
    def('CPUI386');
    def('CPUX86');
    def('CPU32');
  end;
end;

function replaceExt(const path, ext: string): string;
var
  i: longint;
  r: string;
begin
  r := path;
  for i := length(r) downto 1 do
  begin
    if sysIsPathSep(r[i]) then
      break;
    if r[i] = '.' then
    begin
      r := copy(r, 1, i - 1);
      break;
    end;
  end;
  replaceExt := r + ext;
end;

{ The text of a source file: its bytes without a byte order mark, as
  smLoadFile has it. }
function readSourceText(const path: string; var data: PCharArray; var len: int64): boolean;
begin
  readSourceText := false;
  if not sysReadFile(path, data, len) then
    exit;
  skipBytes(data, len, byteOrderMark(data, len));
  readSourceText := true;
end;

{ FNV-1a of some bytes, as the interface files' stamp (item 22). }
function ifHash(p: PCharArray; len: int64): int64;
var
  i: int64;
  h: int64;
begin
  h := -3750763034362895579; { 0xcbf29ce484222325 }
  {$Q-}{$R-}
  for i := 0 to len - 1 do
  begin
    h := h xor int64(ord(p^[i]));
    h := h * 1099511628211;
  end;
  {$Q+}{$R+}
  ifHash := h;
end;

function ifHashHex(h: int64): string;
const
  digits = '0123456789abcdef';
var
  i: longint;
  s: string;
begin
  s := '';
  for i := 15 downto 0 do
    s := s + digits[((h shr (i * 4)) and 15) + 1];
  ifHashHex := s;
end;

function ifFindUnitSource(const name: string; const dirs: TPtrList;
                          var found: string): boolean;
var
  i, b, x: longint;
  base, ext, path: string;
begin
  found := '';
  for i := 0 to dirs.count - 1 do
    for b := 1 to 2 do
      for x := 1 to 2 do
      begin
        if b = 1 then
          base := name
        else
          base := name;
        if x = 1 then
          ext := '.pas'
        else
          ext := '.pp';
        path := pathJoin(nameStr(PName(listGet(dirs, i))), base + ext);
        if (found = '') and sysFileExists(path) then
          found := path;
      end;
  ifFindUnitSource := found <> '';
end;

function ifLower(c: char): char;
begin
  if (c >= 'A') and (c <= 'Z') then
    ifLower := chr(ord(c) + 32)
  else
    ifLower := c;
end;

function ifIdChar(c: char): boolean;
begin
  ifIdChar := ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or
              ((c >= '0') and (c <= '9')) or (c = '_');
end;

{ Does the source contain the word generic? (Conservative: such a unit's
  implementation has bodies a precompiled interface would lose.) }
{ Does u declare any generic types, routines, or methods whose
  implementation tokens a precompiled .p3i interface would lose? }
function ifDeclsHaveGenerics(const decls: TPtrList): boolean;
var
  i: longint;
  d: PDecl;
  ts: PTypeSpec;
begin
  ifDeclsHaveGenerics := true;
  for i := 0 to decls.count - 1 do
  begin
    d := PDecl(listGet(decls, i));
    if d^.kind = dkType then
    begin
      if d^.tgGeneric then
        exit;
      ts := d^.typeSpec;
      if ts <> nil then
      begin
        if (ts^.kind = tsRecord) and ifDeclsHaveGenerics(ts^.recMembers) then
          exit;
        if (ts^.kind = tsClass) and ifDeclsHaveGenerics(ts^.memberList) then
          exit;
        if (ts^.kind = tsHelper) and ifDeclsHaveGenerics(ts^.helperMembers) then
          exit;
      end;
    end
    else if (d^.kind = dkRoutine) and d^.isGeneric then
      exit;
  end;
  ifDeclsHaveGenerics := false;
end;

function ifUnitHasGenerics(u: PDecl): boolean;
begin
  ifUnitHasGenerics :=
    ((u^.iface <> nil) and ifDeclsHaveGenerics(u^.iface^.decls)) or
    ((u^.impl <> nil) and ifDeclsHaveGenerics(u^.impl^.decls));
end;

{ The offset of the implementation keyword, skipping comments and strings,
  or len. }
function ifImplementationOffset(p: PCharArray; len: int64): int64;
var
  i, j: int64;
  c: char;
  word: boolean;
begin
  i := 0;
  while i < len do
  begin
    c := p^[i];
    if c = '''' then
    begin
      i := i + 1;
      while i < len do
      begin
        if p^[i] = '''' then
        begin
          if (i + 1 < len) and (p^[i + 1] = '''') then
            i := i + 2
          else
          begin
            i := i + 1;
            break;
          end;
        end
        else
          i := i + 1;
      end;
      continue;
    end;
    if c = '{' then
    begin
      i := i + 1;
      while (i < len) and (p^[i] <> '}') do
        i := i + 1;
      i := i + 1;
      continue;
    end;
    if (c = '(') and (i + 1 < len) and (p^[i + 1] = '*') then
    begin
      i := i + 2;
      while (i + 1 < len) and not ((p^[i] = '*') and (p^[i + 1] = ')')) do
        i := i + 1;
      i := i + 2;
      continue;
    end;
    if (c = '/') and (i + 1 < len) and (p^[i + 1] = '/') then
    begin
      while (i < len) and (p^[i] <> #10) do
        i := i + 1;
      continue;
    end;
    if ifIdChar(c) and not ((c >= '0') and (c <= '9')) then
    begin
      j := i;
      while (j < len) and ifIdChar(p^[j]) do
        j := j + 1;
      word := j - i = 14;
      if word then
      begin
        word := (ifLower(p^[i]) = 'i') and (ifLower(p^[i + 1]) = 'm') and
                (ifLower(p^[i + 2]) = 'p') and (ifLower(p^[i + 3]) = 'l') and
                (ifLower(p^[i + 4]) = 'e') and (ifLower(p^[i + 5]) = 'm') and
                (ifLower(p^[i + 6]) = 'e') and (ifLower(p^[i + 7]) = 'n') and
                (ifLower(p^[i + 8]) = 't') and (ifLower(p^[i + 9]) = 'a') and
                (ifLower(p^[i + 10]) = 't') and (ifLower(p^[i + 11]) = 'i') and
                (ifLower(p^[i + 12]) = 'o') and (ifLower(p^[i + 13]) = 'n');
      end;
      if word then
        exit(i);
      i := j;
      continue;
    end;
    i := i + 1;
  end;
  ifImplementationOffset := len;
end;

{ Interface files (.p3i) and the stamps of incremental compilation; the
  header's lines are described in src/driver/Driver.cpp, which this follows
  byte for byte:  // p3 interface v2, // generics, // opaque, // delphi,
  // interface H, // dep UNIT FINGERPRINT, // eff KEY MASK, // object H. }

procedure ifPut(var o: TBuf; var space: boolean; c: char);
begin
  if space and (o.len > 0) then
    bufAddChar(o, ' ');
  space := false;
  bufAddChar(o, c);
end;

{ The text through the implementation keyword without comments (but not
  the directives, braces and a dollar sign) and with the blanks between
  tokens as one space. }
procedure ifNormalize(p: PCharArray; len: int64; var o: TBuf);
var
  i, n, e, openLen: int64;
  c: char;
  space, brace, atEnd: boolean;
begin
  n := ifImplementationOffset(p, len);
  space := false;
  i := 0;
  while i < n do
  begin
    c := p^[i];
    if (c = ' ') or (c = #9) or (c = #13) or (c = #10) then
    begin
      space := true;
      i := i + 1;
    end
    else if c = '''' then
    begin
      ifPut(o, space, c);
      i := i + 1;
      while i < n do
      begin
        bufAddChar(o, p^[i]);
        i := i + 1;
        if p^[i - 1] = '''' then
        begin
          if (i < n) and (p^[i] = '''') then
          begin
            bufAddChar(o, p^[i]);
            i := i + 1;
            continue;
          end;
          break;
        end;
      end;
    end
    else if (c = '{') or ((c = '(') and (i + 1 < n) and (p^[i + 1] = '*')) then
    begin
      brace := c = '{';
      if brace then
        openLen := 1
      else
        openLen := 2;
      e := i + openLen;
      atEnd := false;
      while (e < n) and not atEnd do
      begin
        if brace then
          atEnd := p^[e] = '}'
        else
          atEnd := (p^[e] = '*') and (e + 1 < n) and (p^[e + 1] = ')');
        if not atEnd then
          e := e + 1;
      end;
      if brace then
        e := e + 1
      else
        e := e + 2;
      if e > n then
        e := n;
      if (i + openLen < n) and (p^[i + openLen] = '$') then
      begin
        ifPut(o, space, p^[i]);
        bufAddChars(o, p, i + 1, e - i - 1);
      end
      else
        space := true;
      i := e;
    end
    else if (c = '/') and (i + 1 < n) and (p^[i + 1] = '/') then
    begin
      while (i < n) and (p^[i] <> #10) do
        i := i + 1;
      space := true;
    end
    else
    begin
      ifPut(o, space, c);
      i := i + 1;
    end;
  end;
end;

function ifInterfaceStamp(p: PCharArray; len: int64): string;
var
  b: TBuf;
begin
  bufInit(b);
  ifNormalize(p, len, b);
  ifInterfaceStamp := ifHashHex(ifHash(b.data, b.len));
  bufFree(b);
end;

function ifTrim(const s: string): string;
var
  a, b: longint;
begin
  a := 1;
  b := length(s);
  while (a <= b) and ((s[a] = ' ') or (s[a] = #9) or (s[a] = #13)) do
    a := a + 1;
  while (b >= a) and ((s[b] = ' ') or (s[b] = #9) or (s[b] = #13)) do
    b := b - 1;
  ifTrim := copy(s, a, b - a + 1);
end;

type
  TIfHeader = record
    valid, generics, opaque, delphi: boolean;
    iface, obj, effHash: string;
    deps: TPtrList; { of PName: a unit's name, its fingerprint, ... }
    effs: TPtrList; { of PName: a routine's key, its mask, ... }
    embeds: TPtrList; { of PName: an embedded file's hash, its path, ... }
  end;

procedure ifReadHeader(const path: string; var h: TIfHeader);
var
  data: PCharArray;
  len, p, start, i: int64;
  line, rest: string;
  found, stop: boolean;
  effText: TBuf;
begin
  h.valid := false;
  h.generics := false;
  h.opaque := false;
  h.delphi := false;
  h.iface := '';
  h.obj := '';
  h.effHash := '';
  listInit(h.deps);
  listInit(h.embeds);
  listInit(h.effs);
  bufInit(effText);
  if not sysReadFile(path, data, len) then
    exit;
  found := false;
  stop := false;
  p := 0;
  while (p < len) and not stop do
  begin
    start := p;
    while (p < len) and (data^[p] <> #10) do
      p := p + 1;
    line := '';
    for i := start to p - 1 do
      line := line + data^[i];
    if p < len then
      p := p + 1;
    if not found then
    begin
      found := line = '// p3 interface v2';
      continue;
    end;
    if copy(line, 1, 2) <> '//' then
      stop := true
    else if line = '// generics' then
      h.generics := true
    else if line = '// opaque' then
      h.opaque := true
    else if line = '// delphi' then
      h.delphi := true
    else if copy(line, 1, 13) = '// interface ' then
      h.iface := ifTrim(copy(line, 14, length(line)))
    else if copy(line, 1, 10) = '// object ' then
      h.obj := ifTrim(copy(line, 11, length(line)))
    else if copy(line, 1, 7) = '// eff ' then
    begin
      rest := copy(line, 8, length(line));
      i := length(rest);
      while (i > 0) and (rest[i] <> ' ') do
        i := i - 1;
      if (i > 0) and (ifTrim(copy(rest, i + 1, length(rest))) <> '') then
      begin
        listAdd(h.effs, intern(copy(rest, 1, i - 1)));
        listAdd(h.effs, intern(ifTrim(copy(rest, i + 1, length(rest)))));
        bufAdd(effText, line + #10);
      end;
    end
    else if copy(line, 1, 9) = '// embed ' then
    begin
      rest := copy(line, 10, length(line));
      i := pos(' ', rest);
      if i > 0 then
      begin
        listAdd(h.embeds, intern(copy(rest, 1, i - 1)));
        listAdd(h.embeds, intern(copy(rest, i + 1, length(rest))));
      end;
    end
    else if copy(line, 1, 7) = '// dep ' then
    begin
      rest := copy(line, 8, length(line));
      i := pos(' ', rest);
      if i > 0 then
      begin
        listAdd(h.deps, intern(copy(rest, 1, i - 1)));
        listAdd(h.deps, intern(ifTrim(copy(rest, i + 1, length(rest)))));
      end;
    end;
  end;
  h.valid := h.iface <> '';
  if effText.len > 0 then
    h.effHash := ifHashHex(ifHash(effText.data, effText.len));
  bufFree(effText);
end;

function ifLowerStr(const s: string): string;
var
  i: longint;
  r: string;
begin
  r := '';
  for i := 1 to length(s) do
    r := r + ifLower(s[i]);
  ifLowerStr := r;
end;

{ A unit's source by its name, as loadUnit looks for it. }
function ifFindUnitSourceNamed(const name: string; const dirs: TPtrList;
                               var found: string): boolean;
begin
  ifFindUnitSourceNamed := ifFindUnitSource(name, dirs, found) or
                           ifFindUnitSource(ifLowerStr(name), dirs, found);
end;

{ The fingerprint of the unit whose source is path: i: (d: if it is in Delphi
  mode, where the same text has other types) and its interface's
  stamp, so that a change of its implementation changes nothing that depends
  on it, or f: and the stamp of its whole source if it is opaque or has no
  current .p3i. }
function ifUnitFingerprint(const path: string): string;
var
  data: PCharArray;
  len: int64;
  iface, fp: string;
  h: TIfHeader;
begin
  ifUnitFingerprint := '';
  if not readSourceText(path, data, len) then
    exit;
  iface := ifInterfaceStamp(data, len);
  ifReadHeader(replaceExt(path, '.p3i'), h);
  if h.valid and (h.iface = iface) and not h.opaque then
  begin
    if h.delphi then { (the same text has other types) }
      fp := 'd:' + iface
    else
      fp := 'i:' + iface;
    if h.effHash <> '' then
      fp := fp + ':' + h.effHash;
    ifUnitFingerprint := fp;
  end
  else
    ifUnitFingerprint := 'f:' + ifHashHex(ifHash(data, len));
  listFree(h.deps);
  listFree(h.embeds);
  listFree(h.effs);
end;

{ Is the .p3i a valid stand-in for the source: its interface the source's
  current one? (Not if it is generic: the bodies are needed too.) }
function ifInterfaceValid(const p3iPath, sourcePath: string): boolean;
var
  data: PCharArray;
  len: int64;
  h: TIfHeader;
begin
  ifInterfaceValid := false;
  ifReadHeader(p3iPath, h);
  { (an embedded file's name is searched next to the source) }
  if h.valid and not h.generics and (h.embeds.count = 0) and
     readSourceText(sourcePath, data, len) then
    ifInterfaceValid := h.iface = ifInterfaceStamp(data, len);
  listFree(h.deps);
  listFree(h.embeds);
  listFree(h.effs);
end;

{ The stamp of an object built from the source with the flags. }
function ifObjectStamp(p: PCharArray; len: int64; const flags: string): string;
begin
  ifObjectStamp := ifHashHex(fnvString(#0 + flags, ifHash(p, len)));
end;

{ Is the object built from the source with the flags, and the units it was
  built against, what the .p3i says it is? }
function ifObjectCurrent(const p3i: string; p: PCharArray; len: int64;
                         const flags: string; const dirs: TPtrList): boolean;
var
  h: TIfHeader;
  i: longint;
  depPath: string;
  data: PCharArray;
  dataLen: int64;
  current: boolean;
begin
  ifObjectCurrent := false;
  ifReadHeader(p3i, h);
  if h.valid and (h.obj <> '') and (h.obj = ifObjectStamp(p, len, flags)) then
  begin
    current := true;
    i := 0;
    while i < h.embeds.count do
    begin
      if not sysReadFile(nameStr(PName(listGet(h.embeds, i + 1))), data, dataLen) or
         (ifHashHex(ifHash(data, dataLen)) <> nameStr(PName(listGet(h.embeds, i)))) then
      begin
        current := false;
        break;
      end;
      i := i + 2;
    end;
    i := 0;
    while current and (i < h.deps.count) do
    begin
      if not ifFindUnitSourceNamed(nameStr(PName(listGet(h.deps, i))), dirs, depPath) or
         (ifUnitFingerprint(depPath) <> nameStr(PName(listGet(h.deps, i + 1)))) then
      begin
        current := false;
        break;
      end;
      i := i + 2;
    end;
    ifObjectCurrent := current;
  end;
  listFree(h.deps);
  listFree(h.embeds);
  listFree(h.effs);
end;

{ Can the source be stamped: no included files, whose changes the stamps
  would not see? }
function ifStampable(p: PCharArray; len: int64): boolean;
var
  s, d: string;
  i: int64;
  k: longint;
begin
  s := '';
  for i := 0 to len - 1 do
    s := s + ifLower(p^[i]);
  ifStampable := true;
  for k := 1 to 4 do
  begin
    case k of
      1: d := '{$i ';
      2: d := '{$include';
      3: d := '(*$i ';
    else
      d := '(*$include';
    end;
    if pos(d, s) > 0 then
      ifStampable := false;
  end;
end;

function ifHasCompiletime(const decls: TPtrList): boolean;
var
  i: longint;
  d: PDecl;
begin
  ifHasCompiletime := true;
  for i := 0 to decls.count - 1 do
  begin
    d := PDecl(listGet(decls, i));
    if (d^.kind = dkRoutine) and d^.isCompiletime then
      exit;
  end;
  ifHasCompiletime := false;
end;

function ifBoolDigit(b: boolean): string;
begin
  if b then
    ifBoolDigit := '1'
  else
    ifBoolDigit := '0';
end;

{$I version.inc}

var
  runtimeIRHashText, compilerHashText: string;

{ A hash of the runtime's IR, which an optimized unit gets inlined from (read
  once): the compiler's version string does not change with it. }
function runtimeIRHash: string;
var
  data: PCharArray;
  len: int64;
begin
  if runtimeIRHashText = '' then
  begin
    if readWhole(findRuntimeIR, data, len) then
      runtimeIRHashText := hex16(fnvBytes(data, len, fnvSeed))
    else
      runtimeIRHashText := 'none';
  end;
  runtimeIRHash := runtimeIRHashText;
end;

{ A hash of this compiler's bytes (read once): the version string does not
  change with the code generation of a rebuilt compiler. }
function compilerHash: string;
var
  data: PCharArray;
  len: int64;
  id: string;
begin
  if compilerHashText = '' then
  begin
    if sysGetEnv('P3_COMPILER_ID', id) and (id <> '') then
      compilerHashText := hex16(fnvString(id, fnvSeed))
    else if readWhole(sysExecutablePath, data, len) then
      compilerHashText := hex16(fnvBytes(data, len, fnvSeed))
    else
      compilerHashText := 'unreadable';
  end;
  compilerHash := compilerHashText;
end;

{ Everything but the sources that decides what an object is: the compiler,
  the language, the target and the code generation options. }
function ifObjectFlags: string;
var
  r, triple, define: string;
  i, j: longint;
  data: PCharArray;
  len: int64;
begin
  r := 'p3 ' + p3Version;
  r := r + ';compiler=' + compilerHash;
  case mode of
    lmISO: r := r + ';mode=iso';
    lmTP: r := r + ';mode=tp';
  else
    if delphiDefault then
      r := r + ';mode=delphi'
    else
      r := r + ';mode=objfpc';
  end;
  case safeLevel of
    slStandard: r := r + ';safe=standard';
    slChecked: r := r + ';safe=checked';
  else
    r := r + ';safe=verified';
  end;
  r := r + ';O=' + intToStr(optLevel) + ',' + intToStr(sizeLevel);
  r := r + ';g=' + ifBoolDigit(debugInfo) + ifBoolDigit(codeView);
  triple := targetTriple;
  if triple = '' then
    triple := llvmDefaultTriple;
  r := r + ';triple=' + triple + ';cpu=' + targetCPU + ';features=' +
       nameStr(targetFeatures);
  r := r + ';range=' + ifBoolDigit(rangeChecksOn) + ';overflow=' +
       ifBoolDigit(overflowChecksOn) + ';assert=' + ifBoolDigit(assertionsOn) +
       ';contracts=' + ifBoolDigit(contractsFlag) +
       ';fast=' + ifBoolDigit(fastMath) +
       ';zero=' + ifBoolDigit(zeroInit) + ';keep=' + ifBoolDigit(keepUnused) +
       ';noelide=' + ifBoolDigit(irNoCheckElision);
  if elideProvedPath <> '' then { (what it says, not where it is) }
  begin
    r := r + ';proved=';
    if readWhole(elideProvedPath, data, len) then
      r := r + ifHashHex(ifHash(data, len));
  end;
  r := r + ';memtracking=' + IntToStr(optMemTracking);
  r := r + ';inlinert=' + ifBoolDigit(not runtimeInliningOff) + ';internalize=' +
       ifBoolDigit(not runtimeInternalizingOff);
  if (optLevel > 0) and not runtimeInliningOff then { (only an optimized unit is inlined) }
    r := r + ';rt=' + runtimeIRHash;
  if irFramePointers then
    r := r + ';fp';
  r := r + ';profile=,;defines=';
  for i := 0 to commandLineDefines.count - 1 do
  begin { (a comma in a value: two) }
    define := nameStr(PName(listGet(commandLineDefines, i)));
    for j := 1 to length(define) do
    begin
      if define[j] = ',' then
        r := r + ',';
      r := r + define[j];
    end;
    r := r + ',';
  end;
  ifObjectFlags := r;
end;

{ The routines of a unit's interface that an eff line can be about, in the
  order of the text, with their keys (Driver.cpp's summarizableRoutines): not
  the generic ones, nor anything nested in a routine. bases: the key without
  its #n, to count. }
procedure ifSummarizable(const decls: TPtrList; const prefix: string;
                         var keys, routines, bases: TPtrList);
var
  i, j, n: longint;
  d: PDecl;
  ts: PTypeSpec;
  key: string;
begin
  for i := 0 to decls.count - 1 do
  begin
    d := PDecl(listGet(decls, i));
    if d^.kind = dkRoutine then
    begin
      if d^.isGeneric then
        continue;
      key := prefix + nameStr(d^.ident.name);
      n := 0;
      for j := 0 to bases.count - 1 do
        if PName(listGet(bases, j)) = intern(key) then
          n := n + 1;
      listAdd(bases, intern(key));
      listAdd(keys, intern(key + '#' + intToStr(n)));
      listAdd(routines, d);
    end
    else if d^.kind = dkType then
    begin
      if d^.tgGeneric then
        continue;
      ts := d^.typeSpec;
      if ts = nil then
        continue;
      key := prefix + nameStr(d^.ident.name) + '.';
      if ts^.kind = tsRecord then
        ifSummarizable(ts^.recMembers, key, keys, routines, bases)
      else if ts^.kind = tsClass then
        ifSummarizable(ts^.memberList, key, keys, routines, bases)
      else if ts^.kind = tsHelper then
        ifSummarizable(ts^.helperMembers, key, keys, routines, bases);
    end;
  end;
end;

{ The eff lines of the unit u (after Sema): what each routine with a body may
  change of the owners a hold is for; the unknown is not written. }
function ifEffectLines(u: PDecl): string;
var
  keys, routines, bases: TPtrList;
  i: longint;
  r, def: PDecl;
  m: longint;
  text: string;
begin
  text := '';
  listInit(keys);
  listInit(routines);
  listInit(bases);
  if u^.iface <> nil then
    ifSummarizable(u^.iface^.decls, '', keys, routines, bases);
  for i := 0 to routines.count - 1 do
  begin
    r := PDecl(listGet(routines, i));
    def := r;
    if r^.implDecl <> nil then
      def := r^.implDecl;
    if (def^.body = nil) or (def^.body^.body = nil) or def^.isExternal then
      continue;
    m := unitOwnerEffects(def);
    if m < 7 then
      text := text + '// eff ' + nameStr(PName(listGet(keys, i))) + ' ' +
              intToStr(m) + #10;
  end;
  listFree(keys);
  listFree(routines);
  listFree(bases);
  ifEffectLines := text;
end;

{ A unit read from its .p3i: its eff lines go to its routines. }
procedure ifApplyEffects(u: PDecl; const p3i: string);
var
  h: TIfHeader;
  keys, routines, bases: TPtrList;
  i, j: longint;
begin
  ifReadHeader(p3i, h);
  if h.effs.count > 0 then
  begin
    listInit(keys);
    listInit(routines);
    listInit(bases);
    if u^.iface <> nil then
      ifSummarizable(u^.iface^.decls, '', keys, routines, bases);
    for i := 0 to keys.count - 1 do
    begin
      j := 0;
      while j < h.effs.count do
      begin
        if PName(listGet(h.effs, j)) = PName(listGet(keys, i)) then
          PDecl(listGet(routines, i))^.effectsHint1 :=
            ord(nameStr(PName(listGet(h.effs, j + 1)))[1]) - 47; { (a digit 0..6) }
        j := j + 2;
      end;
    end;
    listFree(keys);
    listFree(routines);
    listFree(bases);
  end;
  listFree(h.deps);
  listFree(h.embeds);
  listFree(h.effs);
end;

function p3ProcessId: longint; cdecl; external name 'p3_process_id';
function p3ReplaceFile(from_, to_: pchar): longint; cdecl; external name 'p3_replace_file';

{ Writes the unit u's precompiled interface to path (item 22); object_: the
  stamp of the object that was built, or empty. }
procedure ifWriteInterface(u: PDecl; const deps: TPtrList;
                           srcData: PCharArray; srcLen: int64;
                           const dirs: TPtrList; const path, object_: string);
var
  temp, cTemp, cPath: string;
  written: boolean;
  off, i: int64;
  text: TBuf;
  depPath: string;
  generics, opaque: boolean;
  data: PCharArray;
  dataLen: int64;
begin
  off := ifImplementationOffset(srcData, srcLen);
  if off >= srcLen then
    exit;
  generics := ifUnitHasGenerics(u);
  opaque := generics or ((u^.iface <> nil) and ifHasCompiletime(u^.iface^.decls)) or
            ((u^.impl <> nil) and ifHasCompiletime(u^.impl^.decls));
  bufInit(text);
  bufAddChars(text, srcData, 0, off);
  bufAdd(text, #10 + '// p3 interface v2' + #10);
  if generics then
    bufAdd(text, '// generics' + #10);
  if opaque then
    bufAdd(text, '// opaque' + #10);
  if delphiDefault then
    bufAdd(text, '// delphi' + #10);
  bufAdd(text, '// interface ' + ifInterfaceStamp(srcData, srcLen) + #10);
  for i := 0 to deps.count - 1 do
  begin
    if not ifFindUnitSourceNamed(nameStr(PDecl(listGet(deps, i))^.ident.spelling),
                                 dirs, depPath) then
    begin
      bufFree(text);
      exit; { not a stamp that could be checked }
    end;
    bufAdd(text, '// dep ' + nameStr(PDecl(listGet(deps, i))^.ident.spelling) + ' ' +
                 ifUnitFingerprint(depPath) + #10);
  end;
  for i := 0 to embeddedFiles.count - 1 do
  begin
    if not sysReadFile(nameStr(PName(listGet(embeddedFiles, i))), data, dataLen) then
    begin
      bufFree(text);
      exit;
    end;
    bufAdd(text, '// embed ' + ifHashHex(ifHash(data, dataLen)) + ' ' +
                 nameStr(PName(listGet(embeddedFiles, i))) + #10);
  end;
  bufAdd(text, ifEffectLines(u));
  if object_ <> '' then
    bufAdd(text, '// object ' + object_ + #10);
  bufAdd(text, 'implementation' + #10 + 'end.' + #10);
  { whole or not at all: another unit's build may be reading it }
  temp := path + '.tmp' + intToStr(p3ProcessId);
  written := sysWriteFile(temp, text.data, text.len);
  if written then
  begin
    cTemp := temp + #0;
    cPath := path + #0;
    written := p3ReplaceFile(@cTemp[1], @cPath[1]) <> 0;
  end;
  if not written then
  begin
    sysRemoveFile(temp);
    diagWarning(noLoc, 'cannot write interface file ''' + path + '''');
  end;
  bufFree(text);
end;

{ Loads a source file: with the code the source generators wrote for it
  included, if they wrote any. }
function loadSource(const path: string; var fid: longint): boolean;
var
  data: PCharArray;
  len: int64;
begin
  if spliceFor(path, data, len) then
  begin
    fid := smAddBuffer(path, data, len);
    loadSource := true;
  end
  else
    loadSource := smLoadFile(path, fid);
end;

{ Finds and parses unit u and those its interface uses, once each: early for
  declared(NAME) in $IF, or for loadUnits. }
procedure loadUnit(const u: TIdent; interfacesOnly: boolean);
var
  dirs: TPtrList;
  found, path, base, ext, e, source: string;
  i, b, x, fid: longint;
  loaded, delphi: boolean;
  header: TIfHeader;
  unitDecl: PDecl;
begin
  if mapHas(unitsDone, u.name^.id) or (mapGet(failedUses, u.loc) <> nil) or
     (mapGet(inProgress, u.name^.id) <> nil) or diagShouldStop then
    exit;
  mapPut(inProgress, u.name^.id, u.name);
  { the input's directory, -I directories, then the unit library }
  listInit(dirs);
  listAdd(dirs, intern(pathDirName(inputFile)));
  for i := 0 to includeDirs.count - 1 do
    listAdd(dirs, listGet(includeDirs, i));
  listAdd(dirs, intern(findUnitLibrary));
  found := '';
  for i := 0 to dirs.count - 1 do
    for b := 1 to 2 do
      for x := 1 to 2 do
      begin
        if b = 1 then
          base := nameStr(u.name)
        else
          base := nameStr(u.spelling);
        if x = 1 then
          ext := '.pas'
        else
          ext := '.pp';
        path := pathJoin(nameStr(PName(listGet(dirs, i))), base + ext);
        if (found = '') and (sysFileExists(path) or smHasOverlay(path)) then { (or only in the editor) }
          found := path;
      end;
  if found = '' then
  begin
    mapPut(inProgress, u.name^.id, nil);
    mapPut(failedUses, u.loc, u.name);
    { objfpc: Exception and its kin are predeclared, so uses sysutils works
      without the library }
    if (mode = lmObjFPC) and nameEquals(u.name, 'sysutils') then
      exit;
    diagErrorR(u.loc, 'cannot find unit ''' + nameStr(u.spelling) +
               ''' (looked for ' + nameStr(u.name) +
               '.pas next to the program, in -I directories ' +
               'and in p3''s unit library)', identRange(u));
    exit;
  end;
  source := found;
  if interfacesOnly then
  begin
    e := replaceExt(found, '.p3i');
    if sysFileExists(e) and ifInterfaceValid(e, found) then
      found := e;
  end;
  loaded := loadSource(found, fid);
  if not loaded and (found <> source) then
  begin
    { The unit's own build, running at the same time, is replacing the .p3i
      (on Windows it cannot be opened meanwhile): the source says the same. }
    found := source;
    loaded := loadSource(found, fid);
  end;
  if not loaded then
  begin
    mapPut(inProgress, u.name^.id, nil);
    mapPut(failedUses, u.loc, u.name);
    diagError(u.loc, 'cannot open unit file ''' + found + '''');
    exit;
  end;
  { --mode=delphi is not for p3's library; a .p3i says what it was built in }
  if found <> source then
  begin
    ifReadHeader(found, header);
    delphi := header.delphi;
    listFree(header.deps);
    listFree(header.embeds);
    listFree(header.effs);
  end
  else
    delphi := delphiDefault and (pathDirName(found) <> findUnitLibrary);
  unitDecl := parseUnit(fid, mode, delphi);
  if unitDecl = nil then
  begin
    mapPut(inProgress, u.name^.id, nil);
    mapPut(failedUses, u.loc, u.name);
    exit;
  end;
  if replaceExt(found, '.p3i') = found then
    ifApplyEffects(unitDecl, found);
  if unitDecl^.ident.name <> u.name then
    diagError(unitDecl^.ident.loc, 'file ''' + found + ''' declares unit ''' +
              nameStr(unitDecl^.ident.spelling) + ''', expected ''' +
              nameStr(u.spelling) + '''');
  mapPut(inProgress, u.name^.id, nil);
  mapPut(unitsDone, u.name^.id, unitDecl);
  for i := 0 to unitDecl^.ifaceUses.count - 1 do
    loadUnit(PIdent(listGet(unitDecl^.ifaceUses, i))^, interfacesOnly);
end;

function unitsAllowed(const usesList: TPtrList): boolean;
begin
  unitsAllowed := true;
  if (usesList.count > 0) and (mode = lmISO) then
  begin
    diagError(PIdent(listGet(usesList, 0))^.loc,
              'units are a Turbo/Free Pascal extension; use --mode=tp');
    unitsAllowed := false;
  end;
end;

{ The units that usesList names and those they use, in the order in which they
  are initialized (dependencies first), in units. Interfaces may not use each
  other in a circle; an implementation may use a unit whose interface uses
  this one. selfUnit: the unit being compiled, if any (not in units).
  interfacesOnly: not the units that only implementations use. }
procedure loadUnits(const usesList: TPtrList; selfUnit: PDecl; interfacesOnly: boolean);
var
  seen, open, visited: TIntMap; { name id -> the unit }
  i: longint;

  procedure circular(u: PIdent);
  begin
    diagErrorR(u^.loc, 'circular unit reference to ''' + nameStr(u^.spelling) + '''',
               identRange(u^));
  end;

  { open: the units whose interface's uses are being looked at }
  procedure checkInterface(u: PDecl);
  var
    k: longint;
    dep: PIdent;
    d: PDecl;
  begin
    mapPut(seen, u^.ident.name^.id, u);
    mapPut(open, u^.ident.name^.id, u);
    for k := 0 to u^.ifaceUses.count - 1 do
    begin
      dep := PIdent(listGet(u^.ifaceUses, k));
      d := PDecl(mapGet(unitsDone, dep^.name^.id));
      if d = nil then
        continue;
      if mapGet(seen, d^.ident.name^.id) = nil then
        checkInterface(d)
      else if mapGet(open, d^.ident.name^.id) <> nil then
        circular(dep);
    end;
    mapPut(open, u^.ident.name^.id, nil);
  end;

  procedure visitUses(u: PDecl); forward;

  procedure visit(const name: TIdent);
  var
    u: PDecl;
  begin
    loadUnit(name, interfacesOnly);
    u := PDecl(mapGet(unitsDone, name.name^.id));
    if u = nil then
      exit;
    if mapGet(visited, u^.ident.name^.id) <> nil then
      exit;
    visitUses(u);
    listAdd(units, u);
  end;

  procedure visitUses(u: PDecl);
  var
    k: longint;
    dep: PIdent;
  begin
    mapPut(visited, u^.ident.name^.id, u);
    if mapGet(seen, u^.ident.name^.id) = nil then
      checkInterface(u);
    for k := 0 to u^.ifaceUses.count - 1 do
      visit(PIdent(listGet(u^.ifaceUses, k))^);
    if interfacesOnly and (u <> selfUnit) then
      exit;
    for k := 0 to u^.implUses.count - 1 do
    begin
      dep := PIdent(listGet(u^.implUses, k));
      if dep^.name = u^.ident.name then
        circular(dep)
      else
        visit(dep^);
    end;
  end;

begin
  if not unitsAllowed(usesList) then
    exit;
  listInit(units);
  mapInit(seen);
  mapInit(open);
  mapInit(visited);
  if selfUnit <> nil then
  begin
    mapPut(unitsDone, selfUnit^.ident.name^.id, selfUnit);
    for i := 0 to selfUnit^.ifaceUses.count - 1 do
      loadUnit(PIdent(listGet(selfUnit^.ifaceUses, i))^, interfacesOnly);
    visitUses(selfUnit);
  end
  else
    for i := 0 to usesList.count - 1 do
      visit(PIdent(listGet(usesList, i))^);
end;

{ declared(NAME) after a uses clause: the units' names and those of their
  interfaces (an enumeration's values too). }
procedure declaredUnitNames(const usesList: TPtrList; selfName: PName;
                            var names: TPtrList);
var
  i, j, k: longint;
  u: PIdent;
  unitDecl, d: PDecl;
begin
  if selfName <> nil then { (being parsed; a unit it uses may use it) }
    if not mapHas(unitsDone, selfName^.id) then
      mapPut(inProgress, selfName^.id, selfName);
  if unitsAllowed(usesList) then
    for i := 0 to usesList.count - 1 do
      loadUnit(PIdent(listGet(usesList, i))^, separateUnits);
  for i := 0 to usesList.count - 1 do
  begin
    u := PIdent(listGet(usesList, i));
    listAdd(names, u^.name);
    unitDecl := PDecl(mapGet(unitsDone, u^.name^.id));
    if unitDecl = nil then
      continue;
    for j := 0 to unitDecl^.iface^.decls.count - 1 do
    begin
      d := PDecl(listGet(unitDecl^.iface^.decls, j));
      listAdd(names, d^.ident.name);
      if (d^.kind = dkType) and (d^.typeSpec <> nil) and (d^.typeSpec^.kind = tsEnum) then
        for k := 0 to d^.typeSpec^.enumNames.count - 1 do
          listAdd(names, PIdent(listGet(d^.typeSpec^.enumNames, k))^.name);
    end;
  end;
end;

{ llvm::sys::path::replace_extension(path, 'o') }
function objectPath(const path: string): string;
var
  i: longint;
  r: string;
begin
  r := path;
  for i := length(r) downto 1 do
  begin
    if sysIsPathSep(r[i]) then
      break;
    if r[i] = '.' then
    begin
      r := copy(r, 1, i - 1);
      break;
    end;
  end;
  objectPath := r + '.o';
end;

{ path with its extension replaced by .ll (the IR next to a unit's object) }
function unitIRPath(const path: string): string;
var
  i: longint;
  r: string;
begin
  r := path;
  for i := length(r) downto 1 do
  begin
    if sysIsPathSep(r[i]) then
      break;
    if r[i] = '.' then
    begin
      r := copy(r, 1, i - 1);
      break;
    end;
  end;
  unitIRPath := r + '.ll';
end;

{ The objects of separately compiled units, next to their sources; false
  (and an error) if one is missing. }
{ The libraries named by the external routines of block b (external 'z'),
  linked after the -l ones: -lz, or -l:name for a file name
  ('libz.so.1'). }
procedure collectExternalLibraries(b: PBlock; var seen: TPtrList);
var
  lib: PName;
  i, k: longint;
  d: PDecl;
  l: PName;
  s: string;
  dup: boolean;
begin
  if b = nil then
    exit;
  for i := 0 to b^.decls.count - 1 do
  begin
    d := PDecl(listGet(b^.decls, i));
    lib := nil;
    if (d^.kind = dkRoutine) and d^.isExternal then
      lib := d^.libraryName
    else if (d^.kind = dkVar) and d^.varExternal then
      lib := d^.varLibName;
    { StdCLib (classic Mac OS's C library, named by Free Pascal's sources):
      the C library, linked anyway }
    if (lib = nil) or (lib^.len = 0) or (lowerStr(nameStr(lib)) = 'stdclib') then
      continue;
    s := nameStr(lib);
    if (pos('.', s) > 0) or (sysLastPathSep(s) > 0) then
      s := ':' + s;
    l := intern('-l' + s);
    dup := false;
    for k := 0 to seen.count - 1 do
      if PName(listGet(seen, k)) = l then
        dup := true;
    if dup then
      continue;
    listAdd(seen, l);
    addLinkerArg(nameStr(l));
  end;
end;

{ The options that compile one unit as the program is compiled: every one
  that changes what an object is (Driver.cpp's unitCompileOptions). }
procedure unitCompileOptions(var args: TPtrList);
var
  i: longint;
begin
  listAdd(args, intern('--no-project'));
  case mode of
    lmISO: listAdd(args, intern('--mode=iso'));
    lmTP: listAdd(args, intern('--mode=tp'));
  else
    if delphiDefault then
      listAdd(args, intern('--mode=delphi'))
    else
      listAdd(args, intern('--mode=objfpc'));
  end;
  case safeLevel of
    slStandard: listAdd(args, intern('--safe=standard'));
    slChecked: listAdd(args, intern('--safe=checked'));
  else
    listAdd(args, intern('--safe=verified'));
  end;
  if sizeLevel = 1 then
    listAdd(args, intern('-Os'))
  else if sizeLevel = 2 then
    listAdd(args, intern('-Oz'))
  else
    listAdd(args, intern('-O' + intToStr(optLevel)));
  if debugInfo then
    listAdd(args, intern('-g'));
  if codeView then
    listAdd(args, intern('--debug-format=codeview'));
  if targetTriple <> '' then
    listAdd(args, intern('--target=' + targetTriple));
  if targetCPU <> 'generic' then
    listAdd(args, intern('-mcpu=' + targetCPU));
  if targetFeatures^.len > 0 then
    listAdd(args, intern('-mattr=' + nameStr(targetFeatures)));
  for i := 0 to includeDirs.count - 1 do
    listAdd(args, intern('-I' + nameStr(PName(listGet(includeDirs, i)))));
  for i := 0 to commandLineDefines.count - 1 do
    listAdd(args, intern('-d' + nameStr(PName(listGet(commandLineDefines, i)))));
  if not rangeChecksOn then
    listAdd(args, intern('-fno-range-checks'));
  if not overflowChecksOn then
    listAdd(args, intern('-fno-overflow-checks'));
  if assertionsOn then
    listAdd(args, intern('--fassertions'));
  if contractsFlag then
    listAdd(args, intern('--fcontracts'));
  if optMemTracking = 1 then
    listAdd(args, intern('--memtracking=on'))
  else if optMemTracking = 2 then
    listAdd(args, intern('--memtracking=off'));
  if fastMath then
    listAdd(args, intern('-ffast-math'));
  if irFramePointers then
    listAdd(args, intern('-fno-omit-frame-pointer'));
  if zeroInitOpt > 0 then
    listAdd(args, intern('-fzero-init'))
  else if zeroInitOpt < 0 then
    listAdd(args, intern('-fno-zero-init'));
  if keepUnused then
    listAdd(args, intern('-fkeep-unused'));
  if irNoCheckElision then
    listAdd(args, intern('-fno-check-elision'));
  if elideProvedPath <> '' then
    listAdd(args, intern('-felide-proved-checks=' + elideProvedPath));
  if runtimeInliningOff then
    listAdd(args, intern('-fno-inline-runtime'));
  if runtimeInternalizingOff then
    listAdd(args, intern('-fno-internalize-runtime'));
  if llReportChecks then
    listAdd(args, intern('--report-checks'));
  if irReportKept then
    listAdd(args, intern('--report-kept-locals'));
  if werror then
    listAdd(args, intern('--Werror'));
  if noUnusedVariable then
    listAdd(args, intern('-Wno-unused-variable'));
  if noDeprecated then
    listAdd(args, intern('-Wno-deprecated'));
  if noOwnedBackref then
    listAdd(args, intern('-Wno-owned-backref'));
  if warnUnsafeOpt > 0 then
    listAdd(args, intern('--Wunsafe'))
  else if warnUnsafeOpt < 0 then
    listAdd(args, intern('--Wno-unsafe'));
  { the generators, and the program's directory for their code (a unit's own
    build would otherwise write it next to the unit) }
  for i := 0 to generators.count - 1 do
    listAdd(args, intern('--generator=' + nameStr(PName(listGet(generators, i)))));
  if (generators.count > 0) or (generatedDir <> '') then
  begin
    if generatedDir <> '' then
      listAdd(args, intern('--generated-dir=' + generatedDir))
    else
      listAdd(args, intern('--generated-dir=' + pathDirName(inputFile) + '/gen'));
    listAdd(args, intern('--generator-timeout=' + intToStr(generatorTimeout)));
  end;
end;

function ifQueued(const queue: TPtrList; const path: string): boolean;
var
  i: longint;
begin
  ifQueued := true;
  for i := 0 to queue.count - 1 do
    if nameStr(PName(listGet(queue, i))) = path then
      exit;
  ifQueued := false;
end;

{ The source of unit u, which may have been read from its .p3i. }
function unitSourcePath(u: PDecl): string;
var
  src: string;
  f, line, col: longint;
begin
  smPresumed(u^.loc, f, line, col);
  src := smFileName(f);
  if copy(src, length(src) - 3, 4) = '.p3i' then
  begin
    src := replaceExt(src, '.pas');
    if not sysFileExists(src) then
      src := replaceExt(src, '.pp');
  end;
  unitSourcePath := src;
end;

{ The directories of the program's units: its own, -I, the unit library. }
procedure unitSearchDirs(var dirs: TPtrList);
var
  i: longint;
begin
  listInit(dirs);
  listAdd(dirs, intern(pathDirName(inputFile)));
  for i := 0 to includeDirs.count - 1 do
    listAdd(dirs, listGet(includeDirs, i));
  listAdd(dirs, intern(findUnitLibrary));
end;

{ The units that the unit whose source is src was compiled against (its .p3i
  says so): a name, a source, a name... }
procedure unitDependencies(const src: string; const dirs: TPtrList; var out_: TPtrList);
var
  h: TIfHeader;
  j: longint;
  path: string;
begin
  listInit(out_);
  ifReadHeader(replaceExt(src, '.p3i'), h);
  j := 0;
  while j < h.deps.count do
  begin
    if ifFindUnitSourceNamed(nameStr(PName(listGet(h.deps, j))), dirs, path) then
    begin
      listAdd(out_, listGet(h.deps, j));
      listAdd(out_, intern(path));
    end;
    j := j + 2;
  end;
  listFree(h.deps);
  listFree(h.embeds);
  listFree(h.effs);
end;

{ -fincremental: compiles the units of the program, and those that their
  implementations use, with p3 -c, which leaves an object that is up to date
  alone (Driver.cpp's buildUnits). }
{ (include/p3/Support/RunJobs.h, in the library p3LatePasses) }
function p3RunJobs(args: pointer; count: longint): longint; cdecl;
  external name 'p3_run_jobs';

function buildUnits: boolean;
var
  queue, dirs, args, flat, deps, before: TPtrList;
  { the units to build, and how deep each is: those of one depth do not use
    each other's interfaces, and are built at the same time. levelOf: queue's;
    depthNames, depths: the program's units' }
  levelOf, depthNames, depths, batch: TPtrList;
  lib, src: string;
  i, j, k, d, pass, levels, level, from, count, together,
    bad, at: longint;
  u: PDecl;
  argv: PPCharArray;
  again, same: boolean;

  procedure add(const path: string; depth: longint);
  begin
    listAdd(queue, intern(path));
    listAdd(levelOf, intern(intToStr(depth)));
    if depth + 1 > levels then
      levels := depth + 1;
  end;

  function numberAt(const l: TPtrList; n: longint): longint;
  var
    v, c: longint;
    t: string;
  begin
    t := nameStr(PName(listGet(l, n)));
    v := 0;
    for c := 1 to length(t) do
      v := v * 10 + ord(t[c]) - ord('0');
    numberAt := v;
  end;

begin
  buildUnits := false;
  listInit(queue);
  listInit(levelOf);
  listInit(depthNames);
  listInit(depths);
  levels := 0;
  unitSearchDirs(dirs);
  lib := findUnitLibrary;
  for i := 0 to units.count - 1 do { (dependencies first) }
  begin
    u := PDecl(listGet(units, i));
    src := unitSourcePath(u);
    d := 0;
    for j := 0 to u^.ifaceUses.count - 1 do
      for k := 0 to depthNames.count - 1 do
        if PName(listGet(depthNames, k)) = PIdent(listGet(u^.ifaceUses, j))^.name then
          if numberAt(depths, k) + 1 > d then
            d := numberAt(depths, k) + 1;
    listAdd(depthNames, u^.ident.name);
    listAdd(depths, intern(intToStr(d)));
    if (pathDirName(src) <> lib) and not ifQueued(queue, src) then
      add(src, d);
  end;
  { (generators write the same files for every unit: one at a time) }
  if generators.count > 0 then
    together := 1
  else
    together := $7FFFFFFF;
  pass := 0;
  repeat
    listInit(before);
    for i := 0 to queue.count - 1 do
      listAdd(before, intern(ifUnitFingerprint(nameStr(PName(listGet(queue, i))))));
    level := 0;
    while level < levels do
    begin
      listInit(batch);
      for i := 0 to queue.count - 1 do
        if numberAt(levelOf, i) = level then
          listAdd(batch, listGet(queue, i));
      from := 0;
      while from < batch.count do
      begin
        count := batch.count - from;
        if count > together then
          count := together;
        listInit(flat); { the argument lists, each ended by nil }
        for i := from to from + count - 1 do
        begin
          src := nameStr(PName(listGet(batch, i)));
          listInit(args);
          listAdd(args, intern(sysExecutablePath));
          listAdd(args, intern('-c'));
          listAdd(args, intern(src));
          listAdd(args, intern('-o'));
          listAdd(args, intern(replaceExt(src, '.o')));
          unitCompileOptions(args);
          for j := 0 to args.count - 1 do
            listAdd(flat, listGet(args, j));
          listAdd(flat, nil);
          listFree(args);
        end;
        getmem(argv, int64(flat.count) * sizeof(pointer));
        {$R-}
        for at := 0 to flat.count - 1 do
          if listGet(flat, at) = nil then
            argv^[at] := nil
          else
            argv^[at] := pchar(PName(listGet(flat, at))^.chars);
        {$R+}
        bad := p3RunJobs(argv, count);
        freemem(argv);
        listFree(flat);
        if bad >= 0 then
        begin
          diagError(noLoc, 'unit ''' + stem(nameStr(PName(listGet(batch, from + bad)))) +
                           ''' failed to compile');
          exit;
        end;
        from := from + count;
      end;
      { units that only implementations use, each built after those found
        before it }
      if pass = 0 then
        for i := 0 to batch.count - 1 do
        begin
          unitDependencies(nameStr(PName(listGet(batch, i))), dirs, deps);
          j := 1;
          while j < deps.count do
          begin
            src := nameStr(PName(listGet(deps, j)));
            if (pathDirName(src) <> lib) and not ifQueued(queue, src) then
              add(src, levels);
            j := j + 2;
          end;
          listFree(deps);
        end;
      listFree(batch);
      level := level + 1;
    end;
    { a unit that an implementation uses may be compiled after the unit that
      uses it: again, until what was stamped before them is current }
    again := false;
    for i := 0 to queue.count - 1 do
      if not again then
      begin
        unitDependencies(nameStr(PName(listGet(queue, i))), dirs, deps);
        j := 1;
        while j < deps.count do
        begin
          for k := 0 to queue.count - 1 do
            if (listGet(queue, k) = listGet(deps, j)) and
               (numberAt(levelOf, k) >= numberAt(levelOf, i)) then
              again := true;
          j := j + 2;
        end;
        listFree(deps);
      end;
    same := before.count = queue.count;
    if same then
      for i := 0 to queue.count - 1 do
        if intern(ifUnitFingerprint(nameStr(PName(listGet(queue, i))))) <>
           PName(listGet(before, i)) then
          same := false;
    listFree(before);
    pass := pass + 1;
  until not again or same or (pass > queue.count + 2);
  buildUnits := true;
end;

{ The program's units, and those that only implementations use (their
  initialization is called too). }
function findUnitObjects(var objects: TPtrList; required: boolean): boolean;
var
  i, j: longint;
  u: PDecl;
  obj, name: string;
  sources, seen, dirs, deps: TPtrList;
begin
  findUnitObjects := false;
  listInit(sources); { a name, a source, a name... }
  listInit(seen);
  for i := 0 to units.count - 1 do
  begin
    u := PDecl(listGet(units, i));
    listAdd(sources, u^.ident.spelling);
    listAdd(sources, intern(unitSourcePath(u)));
    listAdd(seen, u^.ident.name);
  end;
  unitSearchDirs(dirs);
  i := 0;
  while i < sources.count do
  begin
    unitDependencies(nameStr(PName(listGet(sources, i + 1))), dirs, deps);
    j := 0;
    while j < deps.count do
    begin
      name := lowerStr(nameStr(PName(listGet(deps, j))));
      if not ifQueued(seen, name) then
      begin
        listAdd(seen, intern(name));
        listAdd(sources, listGet(deps, j));
        listAdd(sources, listGet(deps, j + 1));
      end;
      j := j + 2;
    end;
    listFree(deps);
    i := i + 2;
  end;
  i := 0;
  while i < sources.count do
  begin
    name := nameStr(PName(listGet(sources, i)));
    obj := objectPath(nameStr(PName(listGet(sources, i + 1))));
    i := i + 2;
    { the library's units are compiled for the host only }
    if not isHostTriple(targetTriple) and (pathDirName(obj) = findUnitLibrary) then
    begin
      if required then
      begin
        diagError(noLoc, 'unit ''' + name +
                         ''' of p3''s library is compiled for the host only; build for ''' +
                         targetTriple + ''' without -fseparate-units');
        exit;
      end;
      continue;
    end;
    if not sysFileExists(obj) then
    begin
      if required then
      begin
        diagError(noLoc, 'cannot find ''' + obj + ''', the object file of unit ''' +
                         name + '''; compile the unit with -c');
        exit;
      end;
      continue;
    end;
    listAdd(objects, intern(obj));
  end;
  findUnitObjects := true;
end;

{ A unit file as the input: its own module (S11). }
{ Compiles the unit u parsed from file fid. }
{ Forgets the units loaded (to load them again). }
procedure resetUnits;
begin
  listInit(units);
  mapInit(unitsDone);
  mapInit(inProgress);
  mapInit(failedUses);
end;

{ Compiletime constants (pcctime): computed after parsing; the sources get
  their values, and root (with fid) is parsed again from the new text.
  False after errors. }
function computeCompiletime(var root: PDecl; var fid: longint;
                            parseBody: boolean): boolean;
var
  restart, isU: boolean;
begin
  computeCompiletime := false;
  if not evaluateCompiletime(root, units, mode, inputFile, generatedDir,
                             includeDirs, commandLineDefines, generators,
                             generatorTimeout, restart) then
    exit;
  computeCompiletime := true;
  if not restart then
    exit;
  clearSafetyMarks;
  resetUnits;
  diagSetSkipRepeatedWarnings(true);
  if not loadSource(inputFile, fid) then
  begin
    diagError(noLoc, 'cannot open input file ''' + inputFile + '''');
    exit(false);
  end;
  root := parseInput(fid, mode, parseBody, isU);
  computeCompiletime := root <> nil;
end;

{ --list-tests: the procedures of unit u marked [Test], without parameters,
  in its interface: unit, procedure and line, with tabs (as p3 --list-tests
  of the C++ compiler writes). }
procedure printUnitTests(u: PDecl);
var
  i: longint;
  d: PDecl;
  fid, line, col: longint;
  testName: PName;

  procedure write1(const size: string);
  var
    tail: string;
  begin
    tail := '';
    if size <> '' then
      tail := #9 + size;
    sysWrite(sysOut, nameStr(u^.ident.spelling) + #9 + nameStr(d^.ident.spelling) +
                     #9 + intToStr(line) + tail + #10);
  end;

  { the sizes of [Bench(n, ...)] on a procedure with one parameter }
  procedure sizes;
  var
    j, k: longint;
    a: PAttribute;
    e: PNode;
  begin
    for j := 0 to d^.attrs.count - 1 do
    begin
      a := PAttribute(listGet(d^.attrs, j));
      if a^.name.name <> testName then
        continue;
      for k := 0 to a^.args.count - 1 do
      begin
        e := PNode(listGet(a^.args, k));
        if e^.kind = nkIntegerLit then
          write1(intToStr(e^.intValue))
        else
          write1('?');
      end;
    end;
  end;

begin
  if listBenchesFlag then
    testName := intern('bench')
  else
    testName := intern('test');
  for i := 0 to u^.iface^.decls.count - 1 do
  begin
    d := PDecl(listGet(u^.iface^.decls, i));
    if (d^.kind <> dkRoutine) or d^.isFunction or (d^.methodKind <> mtNone) or
       (d^.ownerClass <> nil) or not hasAttribute(d, testName) then
      continue;
    smPresumed(d^.ident.loc, fid, line, col);
    if d^.params.count = 0 then
      write1('')
    else if (d^.params.count = 1) and listBenchesFlag then
      sizes;
  end;
end;

function writeOutput: boolean; forward;

function compileUnit(fid: longint; u: PDecl): boolean;
var
  uses_: TPtrList;
  i: longint;
  layout: string;
  kind: TOutputKind;
  noObjects, dirs: TPtrList;
  p3i, srcP3i, flags, objectStamp: string;
  encoded: TPtrList;
  semaOK, stampable, whole: boolean;
  ok: boolean;
begin
  compileUnit := false;
  if (u = nil) or (diagHasErrors and not lspAnalyze) then
    exit;
  { An object that is what this compile would write is left as it is: the
    unit, the flags and the interfaces it was built against are the same, so
    what links it need not be redone either (Driver.cpp's compileUnit).
    (--report-checks and --report-kept-locals need the compile, for what they
    list.) }
  stampable := (action = actObj) and (outputFile <> '-') and not lspAnalyze and
               (generators.count = 0) and not hasSplices and
               ifStampable(smFileData(fid), smFileLen(fid));
  flags := ifObjectFlags;
  objectStamp := ifObjectStamp(smFileData(fid), smFileLen(fid), flags);
  listInit(dirs);
  listAdd(dirs, intern(pathDirName(inputFile)));
  for i := 0 to includeDirs.count - 1 do
    listAdd(dirs, listGet(includeDirs, i));
  listAdd(dirs, intern(findUnitLibrary));
  if stampable and not llReportChecks and not irReportKept and
     sysFileExists(outputFile) and
     ifObjectCurrent(replaceExt(outputFile, '.p3i'), smFileData(fid), smFileLen(fid),
                     flags, dirs) then
    exit(true);
  listInit(uses_);
  for i := 0 to u^.ifaceUses.count - 1 do
    listAdd(uses_, listGet(u^.ifaceUses, i));
  for i := 0 to u^.implUses.count - 1 do
    listAdd(uses_, listGet(u^.implUses, i));
  { an analysis reads the sources, which the unsaved text stands in for; a
    proof needs the contracts, which are written in the implementations }
  whole := action = actSMT;
  loadUnits(uses_, u, not lspAnalyze and not whole);
  if not diagHasErrors and not lspAnalyze then
  begin
    if not computeCompiletime(u, fid, true) then
      exit;
    listInit(uses_);
    for i := 0 to u^.ifaceUses.count - 1 do
      listAdd(uses_, listGet(u^.ifaceUses, i));
    for i := 0 to u^.implUses.count - 1 do
      listAdd(uses_, listGet(u^.implUses, i));
    if units.count = 0 then
      loadUnits(uses_, u, not lspAnalyze and not whole);
  end;
  if lspAnalyze then
  begin
    { the syntax errors are the report; Sema only annotates }
    if diagHasErrors then
    begin
      diagSetMuted(true);
      semaOK := semaCheckUnit(u, units, mode, safeLevel, whole);
      diagSetMuted(false);
    end
    else
      semaOK := semaCheckUnit(u, units, mode, safeLevel, whole);
    analysisIndex(u, units, dirs);
    if generators.count = 0 then { (what they wrote is not among the files) }
      analysisInputs(inputFile, dirs);
    exit(semaOK);
  end;
  if diagHasErrors or not semaCheckUnit(u, units, mode, safeLevel, whole) then
    exit;
  if listTestsFlag or listBenchesFlag then
    printUnitTests(u);
  if action = actCheck then
    exit(true);
  if action = actSMT then
  begin
    listInit(encoded);
    emitSmtLib(outBuf, u, mode = lmISO, overflowChecksOn, rangeChecksOn,
               checksOnlyFlag, verifyStrictFlag, encoded);
    exit(writeOutput);
  end;
  p3i := replaceExt(outputFile, '.p3i');
  srcP3i := replaceExt(smFileName(fid), '.p3i');
  if (action = actObj) and (outputFile <> '-') then
  begin
    ifWriteInterface(u, units, smFileData(fid), smFileLen(fid), dirs, p3i, '');
    if srcP3i <> p3i then
      ifWriteInterface(u, units, smFileData(fid), smFileLen(fid), dirs, srcP3i, '');
  end;
  if action = actExe then
  begin
    diagError(noLoc, '''' + inputFile + ''' is a unit: compile it with -c, -S or ' +
                     '--emit-llvm and link it into a program built with -fseparate-units');
    exit;
  end;
  if not moduleLayout(targetTriple, layout) then
    exit;
  genAssertions := assertionsOn;
  genContracts := contractsFlag;
  listInit(encoded);
  loadElision(u, encoded);
  if diagHasErrors then
    exit;
  generateUnitModule(u, units, mode, rangeChecksOn, overflowChecksOn, smFileName(fid),
                     targetTriple, layout, debugInfo, optLevel > 0, zeroInit, keepUnused,
                     outBuf);
  reportKeptLocals;
  reportRemoved;
  case action of
    actLLVM: kind := okLLVM;
    actAsm: kind := okAsm;
  else
    kind := okObj;
  end;
  listInit(noObjects);
  { an IR file present is always the object's (Driver.cpp's compileUnit):
    at -O0 an earlier one is removed }
  if (kind = okObj) and (optLevel > 0) and (outputFile <> '-') then
    writeModuleText(outBuf, unitIRPath(outputFile))
  else if (kind = okObj) and (outputFile <> '-') then
    sysRemoveFile(unitIRPath(outputFile));
  ok := emitOutput(outBuf, smFileName(fid), kind, optLevel, sizeLevel,
                   targetTriple, targetCPU, targetFeatures, outputFile,
                   noObjects, debugInfo);
  if ok and stampable then
  begin
    ifWriteInterface(u, units, smFileData(fid), smFileLen(fid), dirs, p3i, objectStamp);
    if srcP3i <> p3i then
      ifWriteInterface(u, units, smFileData(fid), smFileLen(fid), dirs, srcP3i, objectStamp);
  end;
  compileUnit := ok;
end;

{ The input file's name without directory and extension ('a' for standard
  input), like llvm::sys::path::stem. }
function inputStem: string;
var
  s: string;
  i: longint;
begin
  s := inputFile;
  for i := length(s) downto 1 do
    if sysIsPathSep(s[i]) then
    begin
      s := copy(s, i + 1, length(s));
      break;
    end;
  if (s = '.') or (s = '..') then
    exit(s);
  for i := length(s) downto 2 do
    if s[i] = '.' then
    begin
      s := copy(s, 1, i - 1);
      break;
    end;
  if (s = '') or (inputFile = '-') then
    s := 'a';
  inputStem := s;
end;

{ Writes outBuf to the output file ('-': standard output). }
function writeOutput: boolean;
begin
  writeOutput := true;
  if outputFile = '-' then
    bufWrite(outBuf, sysOut)
  else if not sysWriteFile(outputFile, outBuf.data, outBuf.len) then
  begin
    diagError(noLoc, 'cannot open output file ''' + outputFile + '''');
    writeOutput := false;
  end;
end;

var
  fid: longint;
  cvTriple: string;
  ok, semaOK: boolean;
  prog: PDecl;
  kind: TOutputKind;
  modLayout: string;
  isUnit: boolean;
  unitObjects, extLibs, encoded: TPtrList;
  analysisDirs: TPtrList;
  i: longint;

{ not LLVM's: C++ shared with the C++ p3 (include/p3/Support/LargeStack.h,
  in the library p3LatePasses) }
type
  TLargeStackProc = procedure(arg: pointer); cdecl;

procedure p3RunOnLargeStack(fn: TLargeStackProc; arg: pointer); cdecl;
  external name 'p3_run_on_large_stack';

{ The compiler, run on a large stack: it walks programs recursively, and
  takes trees maxTreeDepth levels deep. }
procedure compilerMain(arg: pointer); cdecl;
begin
  sysInit;
  diagInit;
  listInit(includeDirs);
  listInit(commandLineDefines);
  bufInit(outBuf);
  parseArgs;
  if lspAnalyze and not analysisBegin then
    sysExit(1);
  semaCompiletimeDeferred := lspAnalyze;
  diagSetErrorLimit(errorLimit);
  diagSetWarningsAsErrors(werror);
  if noUnusedVariable then
    diagDisableWarning('unused-variable');
  if noDeprecated then
    diagDisableWarning('deprecated');
  if noOwnedBackref then
    diagDisableWarning('owned-backref');
  if profileBuild <> '' then
  begin { defaults the project's settings go over }
    if not givenOptLevel then
      optLevel := 2;
    if not givenDebugFormat and isWindowsTriple(llvmDefaultTriple) then
      codeView := true; { what Windows profilers read }
    debugInfo := true;
    irFramePointers := true;
    llFramePointers := true;
  end;
  applyProject;
  if auditProofsPath <> '' then
    loadAuditProofs(auditProofsPath);
  if llCoverageFile <> '' then
  begin { every line of every routine, in one module with its line numbers }
    optLevel := 0;
    sizeLevel := 0;
    debugInfo := true;
    keepUnused := true;
    separateUnits := false;
    disableWholeProgram;
    incremental := false;
  end;
  if codeView then
  begin
    if targetTriple = '' then
      cvTriple := llvmDefaultTriple
    else
      cvTriple := targetTriple;
    if not isWindowsTriple(cvTriple) then
      usageError('--debug-format=codeview is for Windows targets (this one is ' + cvTriple + ')');
    debugInfo := true; { as -g }
    cgSetCodeView(true);
    setLinkCodeView(true);
  end;
  defaultSwitches := [];
  if rangeChecksOn then
    defaultSwitches := defaultSwitches + ['R'];
  if overflowChecksOn then
    defaultSwitches := defaultSwitches + ['Q'];
  if assertionsOn then
    defaultSwitches := defaultSwitches + ['C'];
  if debugInfo then
    defaultSwitches := defaultSwitches + ['D', 'L'];
  if optLevel > 0 then
    defaultSwitches := defaultSwitches + ['O'];
  if safeLevel = slVerified then
    defaultSwitches := defaultSwitches + ['T'];
  if not ((warnUnsafeOpt = 1) or
          ((warnUnsafeOpt = 0) and (safeLevel = slChecked))) then
    diagDisableWarning('unsafe');
  if targetCPU = 'native' then
  begin
    targetCPU := hostCPUName;
    if targetFeatures^.len = 0 then
      targetFeatures := hostCPUFeatures;
  end;
  cgSetSizeLevel(sizeLevel);
  cgSetFastMath(fastMath);
  if inputFile = '' then
    usageError('no input file');
  if optLevel > 3 then
    usageError('invalid optimization level ''-O' + intToStr(optLevel) +
               ''' (expected 0-3)');
  if not validateTarget(targetTriple) then
    leave(1);
  addDefaultTargetFeatures(targetTriple, targetFeatures);
  cgSetTarget(targetCPU, targetFeatures);
  irHostedTarget := (pos('linux', targetTriple) > 0) or (pos('darwin', targetTriple) > 0) or
    (pos('apple-macos', targetTriple) > 0) or isWindowsTriple(targetTriple) or
    (pos('freebsd', targetTriple) > 0);
  addTargetDefines(targetTriple);
  if moduleLayout(targetTriple, targetLayout) then { for SizeOf constants }
  begin
    layoutSetTarget(targetTriple, targetLayout);
    smallPointers := pos('-p:32:', targetLayout) > 0;
  end;
  if outputFile = '' then
    case action of
      actLLVM: outputFile := inputStem + '.ll';
      actAsm: outputFile := inputStem + '.s';
      actObj: outputFile := inputStem + '.o';
      actExe:
        if isWindowsTriple(targetTriple) then
          outputFile := inputStem + '.exe'
        else if inputFile = '-' then
          outputFile := 'a.out'
        else
          outputFile := inputStem;
    else
      outputFile := '-';
    end;

  if profileBuild <> '' then
  begin
    if action <> actExe then
      usageError('p3 profile runs a program, so it takes no -c, -S, --check or --emit option');
    if not givenOutput then { never over the usual build }
    begin
      if lowerStr(copy(outputFile, length(outputFile) - 3, 4)) = '.exe' then
        outputFile := copy(outputFile, 1, length(outputFile) - 4) + '.profile.exe'
      else
        outputFile := outputFile + '.profile';
    end;
    if not sysWriteFile(profileBuild, PCharArray(@outputFile[1]), length(outputFile)) then
      usageError('cannot write ''' + profileBuild + '''');
  end;

  if not smLoadFile(inputFile, fid) then
    usageError('cannot open input file ''' + inputFile + ''': ' +
               sysOpenError(inputFile));

  ok := false;
  listInit(units);
  mapInit(unitsDone);
  mapInit(inProgress);
  mapInit(failedUses);
  initTypes;
  isUnit := false;
  if action <> actTokens then
  begin
    lexSetPredeclared(standardNames(mode));
    if action = actModel then
    begin
      if not modelOfFile(inputFile, mode, emitModelAttr, outBuf) then
      begin
        diagError(noLoc, 'cannot read ''' + inputFile +
                  ''': it has syntax errors');
        leave(1);
      end;
      if writeOutput then
        leave(0);
      leave(1);
    end;
    if generators.count > 0 then
    begin
      if not runGenerators(inputFile, generators, generatedDir, includeDirs,
                           mode, generatorTimeout, lspAnalyze) then
        leave(1);
      if not loadSource(inputFile, fid) then
        usageError('cannot open input file ''' + inputFile + ''': ' +
                   sysOpenError(inputFile));
    end;
    usedUnitNames := @declaredUnitNames;
    { a program or (Turbo/FPC) a unit, parsed once (a unit's body only
      when it is to be compiled) }
    prog := parseInput(fid, mode, (action <> actParseTree) and (action <> actAST),
                       isUnit);
    if isUnit and ((action = actParseTree) or (action = actAST)) then
    begin
      diagError(noLoc, '''' + inputFile + ''' is a unit; --emit-parse-tree and ' +
                       '--emit-ast need a program');
      leave(1);
    end;
    if isUnit then
    begin
      if compileUnit(fid, prog) and not diagHasErrors then
        leave(0);
      leave(1);
    end;
  end;
  case action of
    actParseTree:
      begin
        if not diagHasErrors then
          loadUnits(prog^.progUses, nil, separateUnits)
        else
          { the parser may have loaded the units already (declared(NAME), or a
            word such as 'iterator'): after errors the dump has none, as the
            C++ p3's, which takes its units from this load alone }
          listClear(units);
        printParseTree(outBuf, prog, units);
        ok := writeOutput;
      end;
    actTokens:
      begin
        dumpTokens(fid);
        ok := writeOutput;
      end;
  else
    begin
      { --emit-ast and the code-generating actions: parse, load units and
        check (Sema is skipped after syntax errors) }
      if lspAnalyze or not diagHasErrors then
        loadUnits(prog^.progUses, nil, separateUnits);
      { (not for a dump: --emit-ast leaves them as calls) }
      semaCompiletimeDeferred := (action = actAST) or lspAnalyze;
      if not diagHasErrors and (action <> actAST) and not lspAnalyze then
      begin
        if not computeCompiletime(prog, fid, action <> actParseTree) then
          leave(1);
        if (units.count = 0) and not diagHasErrors then
          loadUnits(prog^.progUses, nil, separateUnits);
      end;
      semaOK := false;
      if not diagHasErrors then
        semaOK := semaCheck(prog, units, mode, safeLevel, separateUnits)
      else if lspAnalyze then
      begin
        { the syntax errors are the report; Sema only annotates }
        diagSetMuted(true);
        semaOK := semaCheck(prog, units, mode, safeLevel, separateUnits);
        diagSetMuted(false);
      end;
      if lspAnalyze then
      begin
        listInit(analysisDirs);
        listAdd(analysisDirs, intern(pathDirName(inputFile)));
        for i := 0 to includeDirs.count - 1 do
          listAdd(analysisDirs, listGet(includeDirs, i));
        listAdd(analysisDirs, intern(findUnitLibrary));
        analysisIndex(prog, units, analysisDirs);
        if generators.count = 0 then
          analysisInputs(inputFile, analysisDirs);
      end;
      if action = actAST then
      begin
        { the dump is written even after errors; types appear if Sema ran }
        printAST(outBuf, prog);
        ok := writeOutput;
      end
      else if action = actCheck then
        ok := semaOK
      else if (action = actSMT) and semaOK then
      begin
        listInit(encoded);
        emitSmtLib(outBuf, prog, mode = lmISO, overflowChecksOn, rangeChecksOn,
                   checksOnlyFlag, verifyStrictFlag, encoded);
        ok := writeOutput;
      end
      else if semaOK then
      begin
        if not moduleLayout(targetTriple, modLayout) then
          leave(1);
        listInit(unitObjects);
        if incremental and separateUnits and not buildUnits then
          leave(1);
        if separateUnits and not findUnitObjects(unitObjects, action = actExe) then
          leave(1);
        listInit(extLibs);
        for i := 0 to units.count - 1 do
        begin
          collectExternalLibraries(PDecl(listGet(units, i))^.iface, extLibs);
          collectExternalLibraries(PDecl(listGet(units, i))^.impl, extLibs);
        end;
        collectExternalLibraries(prog^.progBlock, extLibs);
        genAssertions := assertionsOn;
        genContracts := contractsFlag;
        loadElision(prog, units);
        if diagHasErrors then
          leave(1);
        generateModule(prog, units, mode, rangeChecksOn, overflowChecksOn,
                       smFileName(fid), targetTriple, modLayout, debugInfo, optLevel > 0,
                       separateUnits, zeroInit, keepUnused, outBuf);
        reportKeptLocals;
        reportRemoved;
        case action of
          actLLVM: kind := okLLVM;
          actAsm: kind := okAsm;
          actObj: kind := okObj;
        else
          kind := okExe;
        end;
        ok := emitOutput(outBuf, smFileName(fid), kind, optLevel, sizeLevel,
                         targetTriple, targetCPU, targetFeatures, outputFile,
                         unitObjects, debugInfo);
      end;
    end;
  end;
  if ok and not diagHasErrors then
    leave(0);
  leave(1);
end;

begin
  p3RunOnLargeStack(@compilerMain, nil);
end.
