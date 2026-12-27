{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcdriver;
{$H+} { strings of any length (DIALECT.md section 2) }
{ The back end of the driver: src/codegen/Backend.cpp and
  src/driver/Linker.cpp. The IR text pcgen writes is compiled in process
  by libLLVM (pcllvm): parsed, verified, optimized with the same pass
  pipeline as the C++ p3 and emitted by a target machine set up like its
  own (SELFHOST.md S11). Executables are linked with the Pascal runtime by
  a C compiler: $P3_CC, else clang-23, clang, cc or gcc. The runtime
  library is $P3_RUNTIME_LIB, else ../lib/libpascalrt.a next to the
  executable. }

interface

uses pcsys, pcutil, pcdiag, pcast, pcir, pcllvm;

type
  TOutputKind = (okLLVM, okAsm, okObj, okExe);

{ Checks --target and normalizes it into triple; empty: the default
  target. }
function validateTarget(var triple: string): boolean;
{ The data layout of triple's target. }
function moduleLayout(const triple: string; var layout: string): boolean;
{ Writes the IR module ir (named name) as kind to path ('-': standard
  output) at optimization level opt for triple. }
function emitOutput(const ir: TBuf; const name: string; kind: TOutputKind; opt: longint;
                    sizeLevel: longint;
                    const triple, cpu: string; features: PName;
                    const path: string;
                    const unitObjects: TPtrList;
                    debugInfo: boolean): boolean;
{ The directory of p3's unit library, searched after -I directories:
  $P3_UNIT_DIR, else ../lib/pascal next to the executable. }
function findUnitLibrary: string;
{ Is triple a Windows one (MSVC or MinGW)? }
function isWindowsTriple(const triple: string): boolean;
{ Is triple the host's ('' or LLVM's default triple)? }
function isHostTriple(const triple: string): boolean;
{ Is there a runtime for triple: findRuntimeLibrary's, or for MinGW its
  msvcrt or ucrt variant next to it? }
function haveRuntimeLibrary(const triple: string): boolean;
{ -l and -L options, passed to the linker. }
procedure addLinkerArg(const arg: string);
{ --debug-format=codeview: linking a Windows program also writes its .pdb. }
procedure setLinkCodeView(b: boolean);
{ -fno-inline-runtime: from -O1 the runtime's small functions are inlined
  when compiling for the host (the runtime's LLVM IR, libpascalrt.ll, is
  linked into the module before it is optimized) unless this is called. }
procedure disableRuntimeInlining;
{ -fno-internalize-runtime: from -O1 the inlined runtime's functions
  become the module's own internal copies (Backend.cpp's
  internalizeFunctions) unless this is called. }
procedure disableRuntimeInternalizing;
{ The runtime's LLVM IR: $P3_RUNTIME_IR, else pascal/libpascalrt.ll next to
  the runtime library. It need not exist. }
function findRuntimeIR: string;
{ Were they called? (the options that make an object, for its stamp) }
function runtimeInliningOff: boolean;
function runtimeInternalizingOff: boolean;
{ -fwhole-program: with separately compiled units, from -O1, link their IR
  as the program's own code instead of their objects (Driver.cpp's
  wholeProgramIRs, Backend.cpp's linkUnitIRWhole). }
procedure enableWholeProgram;
procedure disableWholeProgram;
{ Writes the module's textual IR to path (the .ll next to a unit's object).
  If it cannot, that is only a warning: the object does not need it. }
procedure writeModuleText(const ir: TBuf; const path: string);
{ The host CPU and its features (-mcpu=native). }
function hostCPUName: string;
function hostCPUFeatures: PName;
{ --version }
procedure printVersion;

implementation

function writeText(const ir: TBuf; const path: string): boolean; forward;

procedure writeModuleText(const ir: TBuf; const path: string);
begin
  if not sysWriteFile(path, ir.data, ir.len) then
    diagWarning(noLoc, 'cannot open ''' + path + ''': ' + sysCreateError(path));
end;

function hostCPUName: string;
begin
  hostCPUName := llvmHostCPU;
end;

function hostCPUFeatures: PName;
begin
  hostCPUFeatures := llvmHostCPUFeatures;
end;

{$I version.inc}

var
  libraryDirs, libraries: TPtrList; { of PName: -L, -l arguments }
  noInlineRuntime, noInternalizeRuntime, wholeProgram: boolean;

procedure disableRuntimeInlining;
begin
  noInlineRuntime := true;
end;

procedure disableRuntimeInternalizing;
begin
  noInternalizeRuntime := true;
end;

function runtimeInliningOff: boolean;
begin
  runtimeInliningOff := noInlineRuntime;
end;

function runtimeInternalizingOff: boolean;
begin
  runtimeInternalizingOff := noInternalizeRuntime;
end;

var
  linkCodeView: boolean;

procedure setLinkCodeView(b: boolean);
begin
  linkCodeView := b;
end;

procedure enableWholeProgram;
begin
  wholeProgram := true;
end;

procedure disableWholeProgram;
begin
  wholeProgram := false;
end;

procedure addLinkerArg(const arg: string);
begin
  if copy(arg, 1, 2) = '-L' then
    listAdd(libraryDirs, intern(arg))
  else
    listAdd(libraries, intern(arg));
end;

{ The tool named by the environment variable env (a path, or a name to
  look up in $PATH), else the first of names (separated by spaces) found
  in $PATH; '' if none. }
function findTool(const env, names: string; var fromEnv: boolean): string;
var
  value, name, found: string;
  i: longint;
begin
  fromEnv := false;
  if sysGetEnv(env, value) and (value <> '') then
  begin
    fromEnv := true;
    if sysLastPathSep(value) > 0 then
      exit(value);
    findTool := sysFindProgram(value);
    exit;
  end;
  name := '';
  for i := 1 to length(names) + 1 do
    if (i > length(names)) or (names[i] = ' ') then
    begin
      if name <> '' then
      begin
        found := sysFindProgram(name);
        if found <> '' then
          exit(found);
      end;
      name := '';
    end
    else
      name := name + names[i];
  findTool := '';
end;

function isWindowsTriple(const triple: string): boolean;
begin
  isWindowsTriple := (pos('windows', triple) > 0) or (pos('mingw', triple) > 0) or
                     (pos('win32', triple) > 0);
end;

{ A MinGW triple (x86_64-w64-mingw32, x86_64-w64-windows-gnu)? }
function isMinGWTriple(const triple: string): boolean;
begin
  isMinGWTriple := isWindowsTriple(triple) and
                   ((pos('mingw', triple) > 0) or (pos('-gnu', triple) > 0));
end;

function isHostTriple(const triple: string): boolean;
begin
  isHostTriple := (triple = '') or (triple = llvmDefaultTriple);
end;

{ The name of triple's runtime directory and C toolchain prefix: MinGW
  triples as MinGW-w64 spells them (x86_64-w64-mingw32), others as they
  are. }
function runtimeTargetName(const triple: string): string;
begin
  if isMinGWTriple(triple) then
    exit(copy(triple, 1, pos('-', triple) - 1) + '-w64-mingw32');
  runtimeTargetName := triple;
end;

function findLinkerDriver(const triple: string): string;
var
  fromEnv: boolean;
  value, name: string;
  cc: string;
begin
  { another target: its own C toolchain (MinGW-w64's for Windows), which
    knows where the target's C library and system libraries are }
  if not isHostTriple(triple) then
  begin
    name := runtimeTargetName(triple);
    cc := findTool('P3_CROSS_CC', name + '-gcc ' + name + '-clang', fromEnv);
    if cc = '' then
    begin
      if fromEnv and sysGetEnv('P3_CROSS_CC', value) then
        diagError(noLoc, 'cannot find linker driver ''' + value +
                         ''' (from P3_CROSS_CC)')
      else
        diagError(noLoc, 'cannot find a C compiler to link for ''' + triple +
                         ''' (tried ' + name + '-gcc, ' + name +
                         '-clang); set P3_CROSS_CC');
    end;
    exit(cc);
  end;
  cc := findTool('P3_CC', 'clang-23 clang cc gcc', fromEnv);
  if cc = '' then
  begin
    if fromEnv and sysGetEnv('P3_CC', value) then
      diagError(noLoc, 'cannot find linker driver ''' + value + ''' (from P3_CC)')
    else
      diagError(noLoc, 'cannot find a C compiler to link with (tried clang-23, ' +
                       'clang, cc, gcc); set P3_CC');
  end;
  findLinkerDriver := cc;
end;

{ path with '.' and '..' components removed (an absolute path) }
function removeDots(const path: string): string;
var
  parts: TPtrList;
  i, start: longint;
  part, r: string;
  dummy: pointer;
begin
  listInit(parts);
  start := 1;
  for i := 1 to length(path) + 1 do
    if (i > length(path)) or sysIsPathSep(path[i]) then
    begin
      part := copy(path, start, i - start);
      start := i + 1;
      if (part = '') or (part = '.') then
        continue;
      if part = '..' then
      begin
        if parts.count > 0 then
          dummy := listPop(parts);
        continue;
      end;
      listAdd(parts, intern(part));
    end;
  r := '';
  for i := 0 to parts.count - 1 do
    r := r + '/' + nameStr(PName(listGet(parts, i)));
  listFree(parts);
  if r = '' then
    r := '/';
  removeDots := sysRootedPath(r);
end;

{ The runtime library for triple ('': the host). For the host:
  $P3_RUNTIME_LIB, else ../lib/libpascalrt.a next to p3; for another
  target, ../lib/<runtimeTargetName>/libpascalrt.a. }
function findRuntimeLibrary(const triple: string): string;
var
  value, exe: string;
begin
  exe := sysExecutablePath;
  if not isHostTriple(triple) then
    exit(removeDots(pathJoin(pathDirName(exe), '../lib/' +
                             runtimeTargetName(triple) + '/libpascalrt.a')));
  if sysGetEnv('P3_RUNTIME_LIB', value) then
    exit(value);
  findRuntimeLibrary := removeDots(pathJoin(pathDirName(exe), '../lib/libpascalrt.a'));
end;

function haveRuntimeLibrary(const triple: string): boolean;
var
  flat: string;
begin
  flat := findRuntimeLibrary(triple);
  if sysFileExists(flat) then
    exit(true);
  if isHostTriple(triple) or not isMinGWTriple(triple) then
    exit(false);
  haveRuntimeLibrary :=
    sysFileExists(pathJoin(pathDirName(flat), 'msvcrt/libpascalrt.a')) or
    sysFileExists(pathJoin(pathDirName(flat), 'ucrt/libpascalrt.a'));
end;

{ The C library MinGW-w64's compiler cc links by default, as its headers
  say (_UCRT): 'ucrt' or 'msvcrt'; '' if cc cannot tell. }
function mingwCRT(const cc: string): string;
var
  args: TPtrList;
  inputText: string;
  capBuf: TBuf;
  rc: longint;
begin
  listInit(args);
  argAdd(args, cc);
  argAdd(args, '-E');
  argAdd(args, '-P');
  argAdd(args, '-x');
  argAdd(args, 'c');
  argAdd(args, '-');
  inputText := '#include <_mingw.h>' + #10 + '#ifdef _UCRT' + #10 +
               'P3_CRT_UCRT' + #10 + '#else' + #10 + 'P3_CRT_MSVCRT' + #10 +
               '#endif' + #10;
  bufInit(capBuf);
  rc := execCapture(args, inputText, capBuf);
  listFree(args);
  if (rc = 0) and bufContains(capBuf, 'P3_CRT_UCRT') then
  begin
    bufFree(capBuf);
    exit('ucrt');
  end;
  if (rc = 0) and bufContains(capBuf, 'P3_CRT_MSVCRT') then
  begin
    bufFree(capBuf);
    exit('msvcrt');
  end;
  bufFree(capBuf);
  mingwCRT := '';
end;

{ The runtime for a MinGW program: of the two in <flat's dir>/msvcrt and
  /ucrt, the one for the C library cc links ($P3_WINDOWS_CRT names it);
  flat itself when there are no such variants. '' (with an error) when the
  C library cannot be told. }
function mingwRuntimeLibrary(const flat, cc: string): string;
var
  dir, crt: string;
begin
  mingwRuntimeLibrary := '';
  dir := pathDirName(flat);
  if not sysFileExists(pathJoin(dir, 'msvcrt/libpascalrt.a')) and
     not sysFileExists(pathJoin(dir, 'ucrt/libpascalrt.a')) then
    exit(flat);
  if sysGetEnv('P3_WINDOWS_CRT', crt) then
  begin
    if (crt <> 'msvcrt') and (crt <> 'ucrt') then
    begin
      diagError(noLoc, 'P3_WINDOWS_CRT is ''' + crt + ''': it must be msvcrt or ucrt');
      exit;
    end;
  end
  else
    crt := mingwCRT(cc);
  if crt = '' then
  begin
    diagError(noLoc, 'cannot tell whether ''' + cc +
                     ''' links msvcrt or UCRT; set P3_WINDOWS_CRT to msvcrt or ucrt');
    exit;
  end;
  mingwRuntimeLibrary := pathJoin(dir, crt + '/libpascalrt.a');
end;

{ The runtime as LLVM IR, linked into optimized programs for inlining:
  $P3_RUNTIME_IR, else pascal/libpascalrt.ll next to the runtime library
  (lib/pascal: not lib, where Homebrew allows only libraries). It
  need not exist. }
function findRuntimeIR: string;
var
  value: string;
begin
  if sysGetEnv('P3_RUNTIME_IR', value) then
    exit(value);
  findRuntimeIR := pathJoin(pathDirName(findRuntimeLibrary('')), 'pascal/libpascalrt.ll');
end;

function findUnitLibrary: string;
var
  value, exe: string;
begin
  if sysGetEnv('P3_UNIT_DIR', value) then
    exit(value);
  exe := sysExecutablePath;
  findUnitLibrary := removeDots(pathJoin(pathDirName(exe), '../lib/pascal'));
end;

function validateTarget(var triple: string): boolean;
var
  err: string;
begin
  if triple = '' then
    triple := llvmDefaultTriple
  else
    triple := llvmNormalizeTriple(triple);
  if llvmLookupTarget(triple, err) = nil then
  begin
    diagError(noLoc, 'unsupported target ''' + triple + ''': ' + err);
    exit(false);
  end;
  validateTarget := true;
end;

function moduleLayout(const triple: string; var layout: string): boolean;
var
  err: string;
  target, tm: pointer;
begin
  moduleLayout := false;
  target := llvmLookupTarget(triple, err);
  if target = nil then
    exit;
  tm := llvmTargetMachine(target, triple, 0, '', intern(''));
  if tm = nil then
  begin
    diagError(noLoc, 'could not create target machine for ''' + triple + '''');
    exit;
  end;
  layout := llvmDataLayout(tm);
  moduleLayout := true;
end;

{ -mmacosx-version-min for a Mach-O target: the object's target triple
  records the deployment target, while clang's default may be older (which
  makes ld warn). Darwin >= 25 maps to macOS N+1 (25 -> 26),
  Darwin 20..24 maps to macOS N-9 (24 -> 15). }
function macDeploymentMin(const triple: string): string;
var
  p, i, major: longint;
  majorStr, minorStr: string;
begin
  macDeploymentMin := '';
  p := pos('darwin', triple);
  if p > 0 then
  begin
    i := p + 6;
    majorStr := '';
    while (i <= length(triple)) and (triple[i] >= '0') and (triple[i] <= '9') do
    begin
      majorStr := majorStr + triple[i];
      i := i + 1;
    end;
    if majorStr = '' then
      exit;
    major := 0;
    for i := 1 to length(majorStr) do
      major := major * 10 + (ord(majorStr[i]) - ord('0'));
    if major >= 25 then
      major := major + 1
    else if major >= 20 then
      major := major - 9
    else
      major := 10;
    { the object's target version: the Darwin major, minor 0 }
    macDeploymentMin := intToStr(major) + '.0';
    exit;
  end;
  p := pos('macosx', triple);
  if p = 0 then
    p := pos('macos', triple);
  if p > 0 then
  begin
    if pos('macosx', triple) > 0 then
      i := p + 6
    else
      i := p + 5;
    majorStr := '';
    minorStr := '';
    while (i <= length(triple)) and (triple[i] >= '0') and (triple[i] <= '9') do
    begin
      majorStr := majorStr + triple[i];
      i := i + 1;
    end;
    if (i <= length(triple)) and (triple[i] = '.') then
    begin
      i := i + 1;
      while (i <= length(triple)) and (triple[i] >= '0') and (triple[i] <= '9') do
      begin
        minorStr := minorStr + triple[i];
        i := i + 1;
      end;
    end;
    if majorStr <> '' then
    begin
      if minorStr = '' then
        minorStr := '0';
      macDeploymentMin := majorStr + '.' + minorStr;
    end;
  end;
end;

function isMachOTriple(const triple: string): boolean;
begin
  isMachOTriple := (pos('darwin', triple) > 0) or (pos('macos', triple) > 0) or
                   (pos('apple', triple) > 0);
end;

{ Finds a library named as a file in the -L directories. }
function findLibraryFile(const fname: string; const dirs: TPtrList): string;
var
  i: longint;
  d, path: string;
begin
  findLibraryFile := '';
  if sysLastPathSep(fname) > 0 then
    exit(fname);
  for i := 0 to dirs.count - 1 do
  begin
    d := nameStr(PName(listGet(dirs, i)));
    if copy(d, 1, 2) = '-L' then
      d := copy(d, 3, length(d));
    path := pathJoin(d, fname);
    if sysFileExists(path) then
      exit(path);
  end;
end;

{ Binutils' ld before 2.43 or so lists each use of a thread variable among
  the places that Windows must correct when it loads the program somewhere
  else than its preferred address (always, with ASLR), though it is an
  offset in the thread's own block: the program then uses other memory.
  In a 64-bit program these are the 32-bit entries, which nothing there can
  need. In a 32-bit one all are; there it is those of a value that is inside
  the block (.tls) as an offset, which as an address is far below the program.
  They become the kind that Windows skips. }
function dropWrongRelocations(const path: string): boolean;
var
  data: PCharArray;
  len, pe, opt, tables, left, sections, count, at, size, e, s, use, block: int64;
  i: longint;
  is32, wrong, changed: boolean;

  function read16(p: int64): int64;
  begin
    if p + 2 > len then
      exit(0);
    read16 := ord(data^[p]) + ord(data^[p + 1]) * 256;
  end;

  function read32(p: int64): int64;
  begin
    if p + 4 > len then
      exit(0);
    read32 := read16(p) + read16(p + 2) * 65536;
  end;

  { where the file has what is at address in memory (from the base), or 0 }
  function fileOffset(address: int64): int64;
  var
    k, s: int64;
  begin
    for k := 0 to count - 1 do
    begin
      s := sections + 40 * k;
      if (address >= read32(s + 12)) and
         (address < read32(s + 12) + read32(s + 16)) then
        exit(address - read32(s + 12) + read32(s + 20));
    end;
    fileOffset := 0;
  end;

begin
  dropWrongRelocations := true;
  if not sysReadFile(path, data, len) then
    exit; { (/dev/null, or a linker that wrote nothing) }
  pe := read32($3c);
  opt := pe + 24;
  is32 := read16(opt) = $10b; { PE32, or PE32+ }
  if is32 then
    tables := opt + 96
  else
    tables := opt + 112;
  if (read16(0) <> $5a4d) or (read32(pe) <> $4550) or
     (not is32 and (read16(opt) <> $20b)) or (read32(tables - 4) < 6) then
    exit; { (no table of relocations) }
  sections := opt + read16(pe + 20);
  count := read16(pe + 6);
  left := read32(tables + 44);
  at := fileOffset(read32(tables + 40));
  block := 0; { the size of .tls }
  for i := 0 to longint(count) - 1 do
  begin
    s := sections + 40 * i;
    if (read32(s) = $736c742e) and (read32(s + 4) = 0) then
      block := read32(s + 8);
  end;
  if (at = 0) or (at + left > len) then
    exit;
  changed := false;
  while left >= 8 do { blocks: a page, the block's size, its entries }
  begin
    size := read32(at + 4);
    if (size < 8) or (size > left) then
      break;
    e := at + 8;
    while e + 2 <= at + size do
    begin
      if read16(e) div 4096 = 3 then { IMAGE_REL_BASED_HIGHLOW: _ABSOLUTE }
      begin
        wrong := not is32;
        if is32 then
        begin
          use := fileOffset(read32(at) + read16(e) mod 4096);
          wrong := (use <> 0) and (read32(use) < block);
        end;
        if wrong then
        begin
          data^[e] := chr(0);
          data^[e + 1] := chr(0);
          changed := true;
        end;
      end;
      e := e + 2;
    end;
    at := at + size;
    left := left - size;
  end;
  if not changed then
    exit;
  for i := 0 to 3 do { no checksum }
    data^[opt + 64 + i] := chr(0);
  dropWrongRelocations := sysWriteFile(path, data, len);
end;

function linkExecutable(const obj: string; const unitObjects: TPtrList;
                        const path, triple: string;
                        debugInfo: boolean): boolean;
var
  runtime, cc, dsymutil, e, l, f, found, lldLibs, unused, envVal, pdb, clang: string;
  args, extra: TPtrList;
  timedOut, fromEnv: boolean;
  status, i: longint;
begin
  linkExecutable := false;
  { A Windows host with lld inside this compiler and MinGW-w64's libraries
    next to it needs no C toolchain (P3_CC still names one). }
  lldLibs := '';
  if isHostTriple(triple) and isMinGWTriple(triple) and
     not sysGetEnv('P3_CC', unused) then
    lldLibs := sysMinGWLibraries(sysExecutablePath);
  cc := '';
  if lldLibs = '' then
  begin
    cc := findLinkerDriver(triple);
    if cc = '' then
      exit;
  end;
  runtime := findRuntimeLibrary(triple);
  if not isHostTriple(triple) and isMinGWTriple(triple) then
  begin
    runtime := mingwRuntimeLibrary(runtime, cc);
    if runtime = '' then
      exit;
  end;
  if not sysFileExists(runtime) then
  begin
    diagError(noLoc, 'cannot find the Pascal runtime library ''' + runtime +
                     '''; set P3_RUNTIME_LIB');
    exit;
  end;
  { CodeView: lld writes the program's .pdb next to it (<name>.pdb) }
  pdb := '';
  if linkCodeView and isWindowsTriple(triple) and (path <> '/dev/null') then
  begin
    if (length(path) > 4) and (lowerStr(copy(path, length(path) - 3, 4)) = '.exe') then
      pdb := copy(path, 1, length(path) - 4) + '.pdb'
    else
      pdb := path + '.pdb';
  end;
  if lldLibs <> '' then
  begin
    { the -L directories, then the libraries, as Linker.cpp passes them }
    listInit(extra);
    if pdb <> '' then
      argAdd(extra, '--pdb=' + pdb);
    for i := 0 to libraryDirs.count - 1 do
      listAdd(extra, listGet(libraryDirs, i));
    for i := 0 to libraries.count - 1 do
    begin
      l := nameStr(PName(listGet(libraries, i)));
      if l = '-lc' then
        continue;
      if pos('/', l) > 0 then
      begin { a path (the profile runtime, ':<file>'): as it is }
        f := copy(l, 3, length(l));
        if (f <> '') and (f[1] = ':') then
          f := copy(f, 2, length(f));
        argAdd(extra, f);
      end
      else if l = '-lodbc' then { external 'odbc': odbc32 on Windows }
        argAdd(extra, '-lodbc32')
      else
        listAdd(extra, listGet(libraries, i));
    end;
    status := linkMinGW(obj, unitObjects, runtime, extra, path, lldLibs);
    listFree(extra);
    if status <> 0 then
    begin
      diagError(noLoc, 'linker command failed with exit code ' + intToStr(status));
      exit;
    end;
    exit(true);
  end;
  if pdb <> '' then
  begin
    { GNU ld cannot write a .pdb (binutils' is incomplete): lld, through a
      clang driver }
    if pos('clang', copy(cc, sysLastPathSep(cc) + 1, length(cc))) = 0 then
    begin
      clang := sysFindProgram('clang-23');
      if clang = '' then
        clang := sysFindProgram('clang');
      if clang = '' then
      begin
        diagError(noLoc, '--debug-format=codeview needs lld (through clang) to write ' +
                         'the .pdb, and ''' + cc + ''' does not; install clang, or ' +
                         'set P3_CROSS_CC / P3_CC to it');
        exit;
      end;
      cc := clang;
    end;
  end;
  listInit(args);
  argAdd(args, cc);
  argAdd(args, obj);
  for i := 0 to unitObjects.count - 1 do
    argAdd(args, nameStr(PName(listGet(unitObjects, i))));
  argAdd(args, runtime);
  { -L directories, then -l libraries (each in command-line order). A
    library named as a file ("-l:name") is a GNU ld extension; on Mach-O
    resolve the file in the -L directories and pass its path. }
  for i := 0 to libraryDirs.count - 1 do
    argAdd(args, nameStr(PName(listGet(libraryDirs, i))));
  for i := 0 to libraries.count - 1 do
  begin
    l := nameStr(PName(listGet(libraries, i)));
    { external 'c': on Windows the C library (msvcrt or UCRT) is always
      linked, and there is no libc to name }
    if isWindowsTriple(triple) and (l = '-lc') then
      continue;
    { external 'odbc' (the odbc unit): the ODBC driver manager is odbc32 on
      Windows }
    if isWindowsTriple(triple) and (l = '-lodbc') then
      l := '-lodbc32';
    if isMachOTriple(triple) and (copy(l, 1, 3) = '-l:') then
    begin
      f := copy(l, 4, length(l));
      found := findLibraryFile(f, libraryDirs);
      if found <> '' then
        argAdd(args, found)
      else
        argAdd(args, f);
    end
    else
      argAdd(args, l);
  end;
  e := macDeploymentMin(triple);
  if e <> '' then
    argAdd(args, '-mmacosx-version-min=' + e);
  { dead-code stripping of the unused sections (item 18) }
  if (pos('darwin', triple) > 0) or (pos('macos', triple) > 0) or
     (pos('apple', triple) > 0) then
    argAdd(args, '-Wl,-dead_strip')
  else if isWindowsTriple(triple) and not isMinGWTriple(triple) then
    argAdd(args, '-Wl,/OPT:REF')
  else
    argAdd(args, '-Wl,--gc-sections');
  { MinGW: a self-contained executable, without MinGW's own DLLs. The
    runtime's tasks use winpthreads, which a toolchain of the posix thread
    model links by itself and one of the win32 model (Debian's and Ubuntu's
    default) does not. }
  if isMinGWTriple(triple) then
  begin
    argAdd(args, '-static');
    argAdd(args, '-lpthread');
  end;
  { Windows: the runtime's socket waits (and unit netasync) use Winsock }
  if isWindowsTriple(triple) then
    argAdd(args, '-lws2_32');
  argAdd(args, '-lm');
  argAdd(args, '-o');
  argAdd(args, path);
  if pdb <> '' then
  begin
    argAdd(args, '--target=' + triple);
    argAdd(args, '-fuse-ld=lld');
    argAdd(args, '-Wl,--pdb=' + pdb);
  end;
  timedOut := false;
  status := execArgs(args, '', '', '', 0, timedOut);
  listFree(args);
  if status < 0 then
  begin
    diagError(noLoc, 'failed to run linker ''' + cc + '''');
    exit;
  end;
  if status <> 0 then
  begin
    diagError(noLoc, 'linker command failed with exit code ' + intToStr(status));
    exit;
  end;
  if isMinGWTriple(triple) and not dropWrongRelocations(path) then
  begin
    diagError(noLoc, 'cannot write ''' + path + '''');
    exit;
  end;
  { Mach-O leaves DWARF in the .o files (deleted right after linking);
    dsymutil collects it into path.dSYM so debuggers find source lines }
  if debugInfo and isMachOTriple(triple) and (path <> '/dev/null') then
  begin
    dsymutil := findTool('P3_DSYMUTIL', 'dsymutil llvm-dsymutil', fromEnv);
    if (dsymutil = '') and fromEnv and sysGetEnv('P3_DSYMUTIL', envVal) then
    begin
      diagError(noLoc, 'cannot find linker driver ''' + envVal + ''' (from P3_DSYMUTIL)');
      exit;
    end;
    if dsymutil <> '' then
    begin
      listInit(args);
      argAdd(args, dsymutil);
      argAdd(args, path);
      timedOut := false;
      status := execArgs(args, '', '', '', 0, timedOut);
      listFree(args);
      if status < 0 then
      begin
        diagError(noLoc, 'failed to run dsymutil ''' + dsymutil + '''');
        exit;
      end;
      if status <> 0 then
      begin
        diagError(noLoc, 'dsymutil command failed with exit code ' + intToStr(status));
        exit;
      end;
    end;
  end;
  linkExecutable := true;
end;

function writeText(const ir: TBuf; const path: string): boolean;
begin
  writeText := true;
  if path = '-' then
    bufWrite(ir, sysOut)
  else if not sysWriteFile(path, ir.data, ir.len) then
  begin
    diagError(noLoc, 'cannot open output file ''' + path + ''': ' +
               sysCreateError(path));
    writeText := false;
  end;
end;

procedure reportLLVMError(sev: TSeverity; const prefix: string; const err: TBuf);
var
  b: TBuf;
begin
  bufInit(b);
  bufAdd(b, prefix);
  bufAddChars(b, err.data, 0, err.len);
  diagReportBuf(sev, noLoc, b, noRange, noRange);
  bufFree(b);
end;

{ The unit's IR next to its object: path.o -> path.ll. }
function objectIRPath(const obj: string): string;
var
  i: longint;
  r: string;
begin
  r := obj;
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
  objectIRPath := r + '.ll';
end;

{ Has LLVM's assembler read each asm block of the module on its own, for
  tm's target, and reports its errors at the instructions' places in the
  source. (In the program itself LLVM ends the compilation at the first one,
  without a place.) False if there was one. }
function checkAsmBlocks(tm: pointer): boolean;
var
  i, j, k, no: longint;
  a: PIRAsm;
  s: PNode;
  text: TBuf;
  errors, seen: TPtrList; { of PName }
  e, digits: string;
  loc: TLoc;
  key: PName;
  dup: boolean;
begin
  checkAsmBlocks := true;
  listInit(seen);
  for i := 0 to irAsmBlocks.count - 1 do
  begin
    a := PIRAsm(listGet(irAsmBlocks, i));
    s := PNode(a^.source);
    bufInit(text);
    irAsmModule(a, text);
    llvmCheckAsm(text, tm, errors);
    bufFree(text);
    { <inline asm>:LINE:COLUMN: MESSAGE, then the line and a caret }
    for j := 0 to errors.count - 1 do
    begin
      checkAsmBlocks := false;
      e := nameStr(PName(listGet(errors, j)));
      k := pos(#10, e);
      if k > 0 then
        e := copy(e, 1, k - 1);
      loc := s^.b;
      if copy(e, 1, 13) = '<inline asm>:' then
      begin
        e := copy(e, 14, length(e));
        digits := copy(e, 1, pos(':', e) - 1);
        no := 0;
        for k := 1 to length(digits) do
          if (digits[k] >= '0') and (digits[k] <= '9') and (no < 1000000) then
            no := no * 10 + ord(digits[k]) - ord('0');
        if a^.intel then
          no := no - 1; { (LLVM's .intel_syntax) }
        if (no >= 1) and (no <= s^.asmBlock^.lines.count) then
          loc := PAsmPiece(listGet(s^.asmBlock^.lines, no - 1))^.loc;
        e := copy(e, pos(': ', e) + 2, length(e));
      end;
      key := intern(intToStr(loc) + ':' + e); { (a generic's copies) }
      dup := false;
      for k := 0 to seen.count - 1 do
        if listGet(seen, k) = pointer(key) then
          dup := true;
      if dup then
        continue;
      listAdd(seen, key);
      diagError(loc, 'in the asm block: ' + e);
    end;
  end;
  listFree(seen);
end;

function emitOutput(const ir: TBuf; const name: string; kind: TOutputKind; opt: longint;
                    sizeLevel: longint;
                    const triple, cpu: string; features: PName;
                    const path: string;
                    const unitObjects: TPtrList;
                    debugInfo: boolean): boolean;
var
  target, tm, m: pointer;
  err: TBuf;
  e, obj, runtimeIR, rtProblem, unitProblem: string;
  ok, whole: boolean;
  i: longint;
  unitIRs, noObjects: TPtrList;
  code: TBuf;
begin
  emitOutput := false;
  { at -O0 the IR is printed as generated, like the C++ p3 does }
  if (kind = okLLVM) and (opt = 0) and (irAsmBlocks.count = 0) then
    exit(writeText(ir, path));
  { linking for another target needs the runtime built for it }
  if (kind = okExe) and not isHostTriple(triple) and
     not haveRuntimeLibrary(triple) then
  begin
    diagError(noLoc, 'no Pascal runtime for target ''' + triple +
                     ''' (configure p3 with -DP3_CROSS_TARGETS=' +
                     runtimeTargetName(triple) +
                     '); -c, -S and --emit-llvm work without it');
    exit;
  end;
  target := llvmLookupTarget(triple, e);
  tm := nil;
  if target <> nil then
    tm := llvmTargetMachine(target, triple, opt, cpu, features);
  if tm = nil then
  begin
    diagError(noLoc, 'could not create target machine for ''' + triple + '''');
    exit;
  end;
  if not checkAsmBlocks(tm) then
    exit;
  if (kind = okLLVM) and (opt = 0) then
    exit(writeText(ir, path));
  bufInit(err);
  { the units' IR, for cross-unit inlining at -O1+ (item 17) }
  listInit(unitIRs);
  for i := 0 to unitObjects.count - 1 do
  begin
    e := objectIRPath(nameStr(PName(listGet(unitObjects, i))));
    if sysFileExists(e) then
      listAdd(unitIRs, intern(e));
  end;
  { -fwhole-program: every unit's IR in place of its object, or none (an
    object left in the link would refer to symbols made internal) }
  whole := (opt > 0) and wholeProgram and (unitObjects.count > 0);
  if whole then
    for i := 0 to unitObjects.count - 1 do
    begin
      e := objectIRPath(nameStr(PName(listGet(unitObjects, i))));
      if not sysFileExists(e) then
      begin
        diagWarning(noLoc, '-fwhole-program: ''' + e + ''' is missing (compile the ' +
                           'unit with -c at -O1 or higher); the units are linked as objects');
        whole := false;
        break;
      end;
    end;
  { the runtime's IR is built for the host }
  runtimeIR := '';
  if (opt > 0) and not noInlineRuntime and (triple = llvmDefaultTriple) then
  begin
    runtimeIR := findRuntimeIR;
    if not sysFileExists(runtimeIR) then
      runtimeIR := '';
  end;
  m := llvmParseAndOptimize(ir, name, tm, opt, sizeLevel, unitIRs, runtimeIR,
                            cpu, features, not noInternalizeRuntime, whole, rtProblem,
                            unitProblem, err);
  listFree(unitIRs);
  if rtProblem <> '' then
    diagWarning(noLoc, 'cannot read the runtime''s LLVM IR ''' + runtimeIR + ''' (' +
                       rtProblem + '); runtime functions are not inlined');
  if unitProblem <> '' then
  begin
    diagError(noLoc, unitProblem);
    exit;
  end;
  if m = nil then
  begin
    reportLLVMError(sevFatal, 'internal compiler error: generated invalid LLVM IR:' + #10,
                    err);
    exit;
  end;
  if kind = okLLVM then
  begin
    ok := llvmPrintModule(m, path, err);
    if not ok then
      reportLLVMError(sevError, 'cannot open output file ''' + path + ''': ', err);
    bufFree(err);
    exit(ok);
  end;
  bufInit(code);
  if not llvmEmit(tm, m, kind <> okAsm, code, err) then
  begin
    reportLLVMError(sevError, 'target ''' + triple + ''' cannot emit this kind of file: ',
                    err);
    exit;
  end;
  bufFree(err);
  if kind = okExe then
  begin
    obj := sysTempFile('.o');
    if obj = '' then
    begin
      diagError(noLoc, 'cannot create temporary file');
      exit;
    end;
    listInit(noObjects);
    if whole then
      ok := writeText(code, obj) and linkExecutable(obj, noObjects, path, triple, debugInfo)
    else
      ok := writeText(code, obj) and linkExecutable(obj, unitObjects, path, triple, debugInfo);
    sysRemoveFile(obj);
    exit(ok);
  end;
  ok := writeText(code, path);
  { an object file needs a seekable stream (as LLVM's writer does) }
  if ok and (kind = okObj) and (path = '-') and not sysIsSeekable(1) then
  begin
    diagError(noLoc, 'error writing ''-'': Illegal seek');
    ok := false;
  end;
  emitOutput := ok;
end;

procedure printVersion;
begin
  sysWrite(sysOut, 'p3 version ' + p3Version + ' (LLVM ' + llvmVersion + ')' + #10);
  sysWrite(sysOut, '  Default target: ' + llvmDefaultTriple + #10);
  sysWrite(sysOut, '  Host CPU: ' + llvmHostCPU + #10);
end;

begin
  listInit(libraryDirs);
  listInit(libraries);
end.
