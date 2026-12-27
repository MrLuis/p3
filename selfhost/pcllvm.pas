{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcllvm;
{$H+} { strings of any length (DIALECT.md section 2) }
{ The self-hosted compiler's back end in process (SELFHOST.md S11): the
  LLVM-C API of libLLVM, used as src/codegen/Backend.cpp uses LLVM. The
  IR text pcgen writes is parsed into a module, verified, optimized with
  the same pass pipeline and compiled by a target machine set up like the
  C++ p3's (CPU "generic", PIC).

  The functions are declared without a library: the compiler is linked
  with libLLVM (LLVM-23 on Linux, LLVM on macOS; see selfhost/README.md).
  The target initialization functions depend on the LLVM build and are
  generated into llvmtargets.inc by cmake/GenLlvmTargets.cmake
  (utils/gen-llvm-targets.py writes the same). }

interface

uses pcsys, pcutil;

{ Initializes the targets, once. }
procedure llvmInit;

var
  { --coverage-file: llvmParseAndOptimize has the program record which source
    lines run (p3 test --coverage); '' if not given }
  llCoverageFile: string;
  { --report-checks: list the checks the optimized code still has }
  llReportChecks: boolean;
  { -fno-check-elision: checks of neighbouring indexes are not merged }
  llKeepChecks: boolean;
  { what it says first: the checks left out as proved }
  llRemovedReport: TBuf;
  llFramePointers: boolean; { -fno-omit-frame-pointer }
{ llvm::sys::getDefaultTargetTriple, Triple::normalize, the host CPU and
  LLVM's version }
function llvmDefaultTriple: string;
function llvmNormalizeTriple(const t: string): string;
function llvmHostCPU: string;
function llvmHostCPUFeatures: PName; { any length }
function llvmVersion: string;
{ The target for triple, or nil and the error message. }
function llvmLookupTarget(const triple: string; var err: string): pointer;
{ A target machine for triple at an optimization level (0-3), with the
  given CPU and features ('' = the target's default). }
function llvmTargetMachine(target: pointer; const triple: string; opt: longint;
                           const cpu: string; features: PName): pointer;
{ The data layout string of a target machine. }
function llvmDataLayout(tm: pointer): string;
{ Parses IR text into a module (named name), verifies it and, at opt > 0,
  optimizes it. Returns the module, or nil and the error.
  unitIRs: the separately compiled units' IR files to link before the
  optimization (their definitions stay available_externally), or empty.
  runtimeIR: the runtime's LLVM IR (libpascalrt.ll) to link into the
  module before it is optimized, so that the runtime's functions can be
  inlined, or ''; if that file cannot be used, rtProblem says why (else
  it is ''). With internalize (the default; not with
  -fno-internalize-runtime) the runtime's functions become the module's
  own internal copies. With wholeUnits
  (-fwhole-program) the units' IR is linked as full definitions and their
  Pascal symbols made internal; if that fails, unitProblem says why and
  the result is nil. }
function llvmParseAndOptimize(const ir: TBuf; const name: string; tm: pointer; opt: longint;
                              sizeLevel: longint; const unitIRs: TPtrList;
                              const runtimeIR, cpu: string; features: PName;
                              internalize, wholeUnits: boolean;
                              var rtProblem, unitProblem: string;
                              var err: TBuf): pointer;
{ Has LLVM's assembler read a module with one asm block (irAsmModule) and
  appends its errors to errors (of PName), one for each. }
procedure llvmCheckAsm(const ir: TBuf; tm: pointer; var errors: TPtrList);
{ Writes the module as IR text, assembly or an object file. }
function llvmPrintModule(m: pointer; const path: string; var err: TBuf): boolean;
{ Appends the assembly or object code for the module to ob. }
function llvmEmit(tm, m: pointer; obj: boolean; var ob, err: TBuf): boolean;

implementation

{$I llvmtargets.inc}

function LLVMContextCreate: pointer; cdecl; external name 'LLVMContextCreate';
procedure LLVMContextDispose(ctx: pointer); cdecl; external name 'LLVMContextDispose';
procedure LLVMDisposeModule(m: pointer); cdecl; external name 'LLVMDisposeModule';
type
  TDiagHandler = procedure(info, data: pointer); cdecl;
procedure LLVMContextSetDiagnosticHandler(ctx: pointer; handler: TDiagHandler;
  data: pointer); cdecl;
  external name 'LLVMContextSetDiagnosticHandler';
function LLVMGetDiagInfoDescription(info: pointer): pchar; cdecl;
  external name 'LLVMGetDiagInfoDescription';
function LLVMGetDiagInfoSeverity(info: pointer): longint; cdecl;
  external name 'LLVMGetDiagInfoSeverity';
function LLVMCreateMemoryBufferWithMemoryRangeCopy(data: pointer; len: int64;
  name: pchar): pointer; cdecl; external name 'LLVMCreateMemoryBufferWithMemoryRangeCopy';
function LLVMParseIRInContext(ctx, buf: pointer; var m: pointer; var msg: pchar): longint;
  cdecl; external name 'LLVMParseIRInContext';
function LLVMVerifyModule(m: pointer; action: longint; var msg: pchar): longint;
  cdecl; external name 'LLVMVerifyModule';
function LLVMCreateMemoryBufferWithContentsOfFile(path: pchar; var buf: pointer;
  var msg: pchar): longint; cdecl; external name 'LLVMCreateMemoryBufferWithContentsOfFile';
function LLVMGetTarget(m: pointer): pchar; cdecl; external name 'LLVMGetTarget';
procedure LLVMSetTarget(m: pointer; triple: pchar); cdecl; external name 'LLVMSetTarget';
function LLVMGetDataLayoutStr(m: pointer): pchar; cdecl; external name 'LLVMGetDataLayoutStr';
procedure LLVMSetDataLayout(m: pointer; layout: pchar); cdecl;
  external name 'LLVMSetDataLayout';
function LLVMLinkModules2(dest, src: pointer): longint; cdecl;
  external name 'LLVMLinkModules2';
function LLVMGetFirstFunction(m: pointer): pointer; cdecl;
  external name 'LLVMGetFirstFunction';
function LLVMGetNextFunction(f: pointer): pointer; cdecl;
  external name 'LLVMGetNextFunction';
function LLVMGetFirstGlobal(m: pointer): pointer; cdecl;
  external name 'LLVMGetFirstGlobal';
function LLVMGetNextGlobal(g: pointer): pointer; cdecl;
  external name 'LLVMGetNextGlobal';
function LLVMIsDeclaration(v: pointer): longint; cdecl;
  external name 'LLVMIsDeclaration';
function LLVMGetLinkage(v: pointer): longint; cdecl;
  external name 'LLVMGetLinkage';
function LLVMGetFirstUse(v: pointer): pointer; cdecl;
  external name 'LLVMGetFirstUse';
function LLVMIsGlobalConstant(v: pointer): longint; cdecl;
  external name 'LLVMIsGlobalConstant';
procedure LLVMSetLinkage(v: pointer; linkage: longint); cdecl;
  external name 'LLVMSetLinkage';
function LLVMGetValueName2(v: pointer; var len: int64): pchar; cdecl;
  external name 'LLVMGetValueName2';
function LLVMGetNamedFunction(m: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMGetNamedFunction';
procedure LLVMDisposeMessage(msg: pchar); cdecl; external name 'LLVMDisposeMessage';
function LLVMGetDefaultTargetTriple: pchar; cdecl; external name 'LLVMGetDefaultTargetTriple';
function LLVMNormalizeTargetTriple(t: pchar): pchar; cdecl;
  external name 'LLVMNormalizeTargetTriple';
function LLVMGetHostCPUName: pchar; cdecl; external name 'LLVMGetHostCPUName';
function LLVMGetHostCPUFeatures: pchar; cdecl; external name 'LLVMGetHostCPUFeatures';
procedure LLVMAddTargetDependentFunctionAttr(fn: pointer; a, v: pchar); cdecl;
  external name 'LLVMAddTargetDependentFunctionAttr';
procedure LLVMGetVersion(var major, minor, patch: longint); cdecl;
  external name 'LLVMGetVersion';
function LLVMGetTargetFromTriple(t: pchar; var target: pointer; var msg: pchar): longint;
  cdecl; external name 'LLVMGetTargetFromTriple';
function LLVMCreateTargetMachine(target: pointer; triple, cpu, features: pchar;
  level, reloc, model: longint): pointer; cdecl; external name 'LLVMCreateTargetMachine';
function LLVMCreateTargetDataLayout(tm: pointer): pointer; cdecl;
  external name 'LLVMCreateTargetDataLayout';
function LLVMCopyStringRepOfTargetData(td: pointer): pchar; cdecl;
  external name 'LLVMCopyStringRepOfTargetData';
{ not LLVM's: the optimizer, C++ shared with the C++ p3
  (src/codegen/LatePasses.cpp, the library p3LatePasses) }
procedure p3LowerTargetBuiltins(m, tm: pointer); cdecl;
  external name 'p3_lower_target_builtins';
procedure p3ShareDSOLocal(m, u: pointer); cdecl;
  external name 'p3_share_dso_local';
procedure p3KeepFramePointers(m: pointer); cdecl;
  external name 'p3_keep_frame_pointers';
procedure p3FixAsmFrames(m: pointer); cdecl;
  external name 'p3_fix_asm_frames';
procedure p3AddUnwindTables(m: pointer); cdecl;
  external name 'p3_add_unwind_tables';
procedure p3InstrumentCoverage(m: pointer; path: pchar); cdecl;
  external name 'p3_instrument_coverage';
procedure p3OptimizeModule(m, tm: pointer; optLevel, sizeLevel, mergeChecks: longint);
  cdecl;
  external name 'p3_optimize_module';
procedure p3ReportChecks(m: pointer); cdecl;
  external name 'p3_report_checks';
function LLVMPrintModuleToFile(m: pointer; path: pchar; var msg: pchar): longint; cdecl;
  external name 'LLVMPrintModuleToFile';
function LLVMTargetMachineEmitToMemoryBuffer(tm, m: pointer; kind: longint;
  var msg: pchar; var buf: pointer): longint; cdecl;
  external name 'LLVMTargetMachineEmitToMemoryBuffer';
function LLVMGetBufferStart(buf: pointer): pointer; cdecl; external name 'LLVMGetBufferStart';
function LLVMGetBufferSize(buf: pointer): int64; cdecl; external name 'LLVMGetBufferSize';
procedure LLVMDisposeMemoryBuffer(buf: pointer); cdecl;
  external name 'LLVMDisposeMemoryBuffer';

const
  verifierReturnStatus = 2; { LLVMReturnStatusAction }
  relocPIC = 2;             { LLVMRelocPIC }
  codeModelDefault = 0;     { LLVMCodeModelDefault }
  assemblyFile = 0;         { LLVMAssemblyFile }
  objectFile = 1;           { LLVMObjectFile }

var
  initialized: boolean;

procedure llvmInit;
begin
  if initialized then
    exit;
  llvmInitializeTargets;
  initialized := true;
end;

{ a C string }
function str(p: pchar): string;
var
  s: string;
  i: longint;
  a: PCharArray;
begin
  s := '';
  if p = nil then
    exit(s);
  a := PCharArray(p);
  i := 0;
  {$R-}
  while a^[i] <> #0 do
  begin
    s := s + a^[i];
    i := i + 1;
  end;
  {$R+}
  str := s;
end;

{ appends a C string of any length and disposes of it }
procedure takeMessage(var b: TBuf; p: pchar);
var
  a: PCharArray;
  i: int64;
begin
  if p = nil then
    exit;
  a := PCharArray(p);
  i := 0;
  {$R-}
  while a^[i] <> #0 do
  begin
    bufAddChar(b, a^[i]);
    i := i + 1;
  end;
  {$R+}
  LLVMDisposeMessage(p);
end;

{ s as a C string in buf }
function cstr(const s: string; var buf: string): pchar;
begin
  buf := s + #0;
  cstr := @buf[1];
end;

function llvmDefaultTriple: string;
var
  p: pchar;
begin
  p := LLVMGetDefaultTargetTriple;
  llvmDefaultTriple := str(p);
  LLVMDisposeMessage(p);
end;

function llvmNormalizeTriple(const t: string): string;
var
  p: pchar;
  b: string;
begin
  p := LLVMNormalizeTargetTriple(cstr(t, b));
  llvmNormalizeTriple := str(p);
  LLVMDisposeMessage(p);
end;

function llvmHostCPU: string;
var
  p: pchar;
begin
  p := LLVMGetHostCPUName;
  llvmHostCPU := str(p);
  LLVMDisposeMessage(p);
end;

function llvmHostCPUFeatures: PName;
var
  p: pchar;
  a: PCharArray;
  n: int64;
begin
  p := LLVMGetHostCPUFeatures;
  if p = nil then
    exit(intern(''));
  a := PCharArray(p);
  n := 0;
  {$R-}
  while a^[n] <> #0 do
    n := n + 1;
  {$R+}
  llvmHostCPUFeatures := internChars(a, 0, n);
  LLVMDisposeMessage(p);
end;

function llvmVersion: string;
var
  major, minor, patch: longint;
begin
  LLVMGetVersion(major, minor, patch);
  llvmVersion := intToStr(major) + '.' + intToStr(minor) + '.' + intToStr(patch);
end;

function llvmLookupTarget(const triple: string; var err: string): pointer;
var
  target: pointer;
  msg: pchar;
  b: string;
begin
  llvmInit;
  target := nil;
  msg := nil;
  err := '';
  if LLVMGetTargetFromTriple(cstr(triple, b), target, msg) <> 0 then
  begin
    err := str(msg);
    LLVMDisposeMessage(msg);
    exit(nil);
  end;
  llvmLookupTarget := target;
end;

function llvmTargetMachine(target: pointer; const triple: string; opt: longint;
                           const cpu: string; features: PName): pointer;
var
  b, c: string;
  cpu_: string;
begin
  if cpu = '' then
    cpu_ := 'generic'
  else
    cpu_ := cpu;
  llvmTargetMachine := LLVMCreateTargetMachine(target, cstr(triple, b),
                                               cstr(cpu_, c),
                                               pchar(features^.chars), opt,
                                               relocPIC, codeModelDefault);
end;

function llvmDataLayout(tm: pointer): string;
var
  p: pchar;
begin
  p := LLVMCopyStringRepOfTargetData(LLVMCreateTargetDataLayout(tm));
  llvmDataLayout := str(p);
  LLVMDisposeMessage(p);
end;

{ The available_externally functions of m named in names become internal
  definitions (Backend.cpp's internalizeFunctions). }
procedure internalizeFunctions(m: pointer; const names: TPtrList);
var
  i: longint;
  f: pointer;
  nb: string;
begin
  for i := 0 to names.count - 1 do
  begin
    f := LLVMGetNamedFunction(m, cstr(nameStr(PName(listGet(names, i))), nb));
    if (f <> nil) and (LLVMGetLinkage(f) = 1) then
      LLVMSetLinkage(f, 8);
  end;
end;

{ Links the runtime's LLVM IR at path into m (Backend.cpp's linkRuntimeIR):
  its functions stay available_externally, and calls that are not inlined
  go to the library; with internalize they become m's own internal copies.
  Returns '' or why the file cannot be used. }
function linkRuntimeIR(ctx, m: pointer; const path, cpu: string;
                       features: PName; internalize: boolean): string;
var
  buf, rt: pointer;
  msg: pchar;
  pb, a, b, c: string;
  f: pointer;
  names: TPtrList;
  len: int64;
begin
  linkRuntimeIR := '';
  listInit(names);
  buf := nil;
  msg := nil;
  if LLVMCreateMemoryBufferWithContentsOfFile(cstr(path, pb), buf, msg) <> 0 then
  begin
    linkRuntimeIR := str(msg);
    LLVMDisposeMessage(msg);
    exit;
  end;
  rt := nil;
  msg := nil;
  if LLVMParseIRInContext(ctx, buf, rt, msg) <> 0 then
  begin
    linkRuntimeIR := str(msg);
    LLVMDisposeMessage(msg);
    exit;
  end;
  { the file has no target of its own (utils/gen-runtime-ir.py) }
  LLVMSetTarget(rt, LLVMGetTarget(m));
  LLVMSetDataLayout(rt, LLVMGetDataLayoutStr(m));
  { the runtime IR is generic: give its functions the program's target }
  f := LLVMGetFirstFunction(rt);
  while f <> nil do
  begin
    if LLVMIsDeclaration(f) = 0 then
    begin
      if cpu <> '' then
        LLVMAddTargetDependentFunctionAttr(f, cstr('target-cpu', a), cstr(cpu, b));
      if features^.len > 0 then
        LLVMAddTargetDependentFunctionAttr(f, cstr('target-features', c),
                                           pchar(features^.chars));
      if internalize and (LLVMGetLinkage(f) = 1) then
        listAdd(names, intern(str(LLVMGetValueName2(f, len))));
    end;
    f := LLVMGetNextFunction(f);
  end;
  if LLVMLinkModules2(m, rt) <> 0 then
    linkRuntimeIR := 'it cannot be linked'
  else
    internalizeFunctions(m, names);
  listFree(names);
end;

{ A module's definitions with external linkage become available_externally:
  the body is available to inline, while the object still provides it. }
{ Does the unit have a mutable internal (or private) global? Then importing
  its IR would give the inlined code and the object different copies. }
function hasMutableInternalGlobal(u: pointer): boolean;
var
  g: pointer;
  l: longint;
begin
  hasMutableInternalGlobal := false;
  g := LLVMGetFirstGlobal(u);
  while g <> nil do
  begin
    l := LLVMGetLinkage(g);
    if ((l = 8) or (l = 9)) and (LLVMIsGlobalConstant(g) = 0) and
       (LLVMGetFirstUse(g) <> nil) then
      exit(true);
    g := LLVMGetNextGlobal(g);
  end;
end;

procedure markAvailableExternally(u: pointer);
var
  v: pointer;
begin
  v := LLVMGetFirstFunction(u);
  while v <> nil do
  begin
    if (LLVMIsDeclaration(v) = 0) and (LLVMGetLinkage(v) = 0) then
      LLVMSetLinkage(v, 1);
    v := LLVMGetNextFunction(v);
  end;
  v := LLVMGetFirstGlobal(u);
  while v <> nil do
  begin
    if (LLVMIsDeclaration(v) = 0) and (LLVMGetLinkage(v) = 0) then
      LLVMSetLinkage(v, 1);
    v := LLVMGetNextGlobal(v);
  end;
end;

{ Links the units' IR files (item 17) into m; unreadable or missing files
  are ignored. }
function linkUnitIRs(ctx, m: pointer; const paths: TPtrList): string;
var
  i: longint;
  u, buf: pointer;
  msg: pchar;
  pb: string;
begin
  linkUnitIRs := '';
  for i := 0 to paths.count - 1 do
  begin
    buf := nil;
    msg := nil;
    if LLVMCreateMemoryBufferWithContentsOfFile(
         cstr(nameStr(PName(listGet(paths, i))), pb), buf, msg) <> 0 then
    begin
      LLVMDisposeMessage(msg);
      continue;
    end;
    u := nil;
    msg := nil;
    if LLVMParseIRInContext(ctx, buf, u, msg) <> 0 then
    begin
      LLVMDisposeMessage(msg);
      continue;
    end;
    LLVMSetTarget(u, LLVMGetTarget(m));
    LLVMSetDataLayout(u, LLVMGetDataLayoutStr(m));
    { importing mutable internal state would duplicate it }
    if hasMutableInternalGlobal(u) then
      continue;
    markAvailableExternally(u);
    p3ShareDSOLocal(m, u);
    if LLVMLinkModules2(m, u) <> 0 then
      linkUnitIRs := 'a unit cannot be linked';
  end;
end;

{ -fwhole-program: links each unit's IR into m as full definitions
  (Backend.cpp's linkUnitIRWhole), then makes the units' Pascal symbols
  (named pas.<name>) internal; C names and main stay external. Returns ''
  or why a unit's IR cannot be used. }
function linkUnitIRsWhole(ctx, m: pointer; const paths: TPtrList): string;
var
  i, pass: longint;
  u, buf, v: pointer;
  msg: pchar;
  pb, path: string;
  len: int64;
  p: pchar;
begin
  linkUnitIRsWhole := '';
  for i := 0 to paths.count - 1 do
  begin
    path := nameStr(PName(listGet(paths, i)));
    buf := nil;
    msg := nil;
    if LLVMCreateMemoryBufferWithContentsOfFile(cstr(path, pb), buf, msg) <> 0 then
    begin
      linkUnitIRsWhole := 'cannot read the unit''s LLVM IR ''' + path + ''' (' +
                          str(msg) + ')';
      LLVMDisposeMessage(msg);
      exit;
    end;
    u := nil;
    msg := nil;
    if LLVMParseIRInContext(ctx, buf, u, msg) <> 0 then
    begin
      linkUnitIRsWhole := 'cannot read the unit''s LLVM IR ''' + path + ''' (' +
                          str(msg) + ')';
      LLVMDisposeMessage(msg);
      exit;
    end;
    LLVMSetTarget(u, LLVMGetTarget(m));
    LLVMSetDataLayout(u, LLVMGetDataLayoutStr(m));
    p3ShareDSOLocal(m, u);
    if LLVMLinkModules2(m, u) <> 0 then
      exit('cannot link the unit''s LLVM IR ''' + path + '''');
  end;
  { functions, then variables }
  for pass := 0 to 1 do
  begin
    if pass = 0 then
      v := LLVMGetFirstFunction(m)
    else
      v := LLVMGetFirstGlobal(m);
    while v <> nil do
    begin
      if (LLVMIsDeclaration(v) = 0) and (LLVMGetLinkage(v) = 0) then
      begin
        p := LLVMGetValueName2(v, len);
        if (len > 4) and (p[0] = 'p') and (p[1] = 'a') and (p[2] = 's') and
           (p[3] = '.') then
          LLVMSetLinkage(v, 8);
      end;
      if pass = 0 then
        v := LLVMGetNextFunction(v)
      else
        v := LLVMGetNextGlobal(v);
    end;
  end;
end;

function LLVMGetFirstBasicBlock(f: pointer): pointer; cdecl;
  external name 'LLVMGetFirstBasicBlock';
function LLVMGetNextBasicBlock(b: pointer): pointer; cdecl;
  external name 'LLVMGetNextBasicBlock';
function LLVMGetFirstInstruction(b: pointer): pointer; cdecl;
  external name 'LLVMGetFirstInstruction';
function LLVMGetNextInstruction(i: pointer): pointer; cdecl;
  external name 'LLVMGetNextInstruction';
function LLVMTypeOf(v: pointer): pointer; cdecl; external name 'LLVMTypeOf';
function LLVMGetTypeKind(t: pointer): longint; cdecl; external name 'LLVMGetTypeKind';
function LLVMIsAAllocaInst(v: pointer): pointer; cdecl; external name 'LLVMIsAAllocaInst';
function LLVMGetAllocatedType(v: pointer): pointer; cdecl;
  external name 'LLVMGetAllocatedType';
function LLVMCountParams(f: pointer): longword; cdecl; external name 'LLVMCountParams';
function LLVMGetParam(f: pointer; index: longword): pointer; cdecl;
  external name 'LLVMGetParam';
function LLVMGetStringAttributeAtIndex(f: pointer; idx: longword; k: pchar;
  klen: longword): pointer; cdecl; external name 'LLVMGetStringAttributeAtIndex';
function LLVMGetStringAttributeValue(a: pointer; var len: longword): pchar; cdecl;
  external name 'LLVMGetStringAttributeValue';

{ Does the text of ir hold key? (memmem is not on every C library.) }
function bufHasText(const ir: TBuf; const key: string): boolean;
var
  i, j, last: longint;
begin
  bufHasText := false;
  last := ir.len - length(key);
  {$R-}
  for i := 0 to last do
    if ir.data^[i] = key[1] then
    begin
      j := 1;
      while (j < length(key)) and (ir.data^[i + j] = key[j + 1]) do
        j := j + 1;
      if j >= length(key) then
      begin
        bufHasText := true;
        exit;
      end;
    end;
  {$R+}
end;

function LLVMIsACallInst(v: pointer): pointer; cdecl; external name 'LLVMIsACallInst';
function LLVMIsAFunction(v: pointer): pointer; cdecl; external name 'LLVMIsAFunction';
function LLVMGetCalledValue(v: pointer): pointer; cdecl; external name 'LLVMGetCalledValue';

{ The problem of a routine that uses scalable vectors (vector[*] of T) where
  the target has no SVE (or SME, in streaming mode), or the matrix
  extension where it has no SME: LLVM cannot select such code and stops
  with an internal error. '' if none. Only a module whose text holds
  'vscale' or 'aarch64.sme.' is looked at. }
function scalableWithoutSVE(m: pointer; const ir: TBuf): string;
var
  f, bb, ins, a, callee: pointer;
  p: pchar;
  vlen, i, np: longword;
  nlen: int64;
  scalable, sme, aarch64, streaming, hasSve: boolean;
  feat, triple, nm, cn, who: string;

  function scalableType(t: pointer): boolean;
  begin
    scalableType := (t <> nil) and (LLVMGetTypeKind(t) = 17);
  end;

  function hasAttr(const k: string): boolean;
  begin
    hasAttr := LLVMGetStringAttributeAtIndex(f, $FFFFFFFF, @k[1], length(k)) <> nil;
  end;

  function nameOf(v: pointer): string;
  var
    s: string;
  begin
    p := LLVMGetValueName2(v, nlen);
    setlength(s, nlen);
    for i := 0 to longint(nlen) - 1 do
      s[i + 1] := p[i];
    nameOf := s;
  end;

begin
  scalableWithoutSVE := '';
  if not bufHasText(ir, 'vscale') and not bufHasText(ir, 'aarch64.sme.') then
    exit;
  triple := str(LLVMGetTarget(m));
  aarch64 := (pos('aarch64', triple) = 1) or (pos('arm64', triple) = 1);
  f := LLVMGetFirstFunction(m);
  while f <> nil do
  begin
    if LLVMIsDeclaration(f) = 0 then
    begin
      scalable := false;
      sme := false;
      np := LLVMCountParams(f);
      for i := 0 to longint(np) - 1 do
        if scalableType(LLVMTypeOf(LLVMGetParam(f, i))) then
          scalable := true;
      bb := LLVMGetFirstBasicBlock(f);
      while bb <> nil do
      begin
        ins := LLVMGetFirstInstruction(bb);
        while ins <> nil do
        begin
          if scalableType(LLVMTypeOf(ins)) or
             ((LLVMIsAAllocaInst(ins) <> nil) and
              scalableType(LLVMGetAllocatedType(ins))) then
            scalable := true;
          if LLVMIsACallInst(ins) <> nil then
          begin
            callee := LLVMGetCalledValue(ins);
            if (callee <> nil) and (LLVMIsAFunction(callee) <> nil) then
            begin
              cn := nameOf(callee);
              if copy(cn, 1, 17) = 'llvm.aarch64.sme.' then
                sme := true;
            end;
          end;
          ins := LLVMGetNextInstruction(ins);
        end;
        bb := LLVMGetNextBasicBlock(bb);
      end;
      if scalable or sme then
      begin
        feat := '';
        a := LLVMGetStringAttributeAtIndex(f, $FFFFFFFF, 'target-features', 15);
        if a <> nil then
        begin
          vlen := 0;
          p := LLVMGetStringAttributeValue(a, vlen);
          setlength(feat, vlen);
          for i := 0 to longint(vlen) - 1 do
            feat[i + 1] := p[i];
        end;
        streaming := hasAttr('aarch64_pstate_sm_enabled') or
                     hasAttr('aarch64_pstate_sm_body');
        hasSve := (pos('+sve', feat) > 0) or (streaming and (pos('+sme', feat) > 0));
        nm := nameOf(f);
        if copy(nm, 1, 4) = 'pas.' then
          nm := copy(nm, 5, length(nm));
        if nm = 'main' then
          nm := 'the program';
        who := chr(39) + nm + chr(39);
        if not aarch64 or (scalable and not hasSve) then
          exit(who + ' uses scalable vectors (vector[*] of T), which need an ' +
               'AArch64 target with SVE: build with -mattr=+sve (or -mcpu), or ' +
               'mark the routine [Target(''sve'')]');
        if sme and (pos('+sme', feat) = 0) then
          exit(who + ' uses the matrix extension (SME), which needs an AArch64 ' +
               'target with it: build with -mattr=+sme (or -mcpu), or mark the ' +
               'routine [Target(''sme'')]');
      end;
    end;
    f := LLVMGetNextFunction(f);
  end;
end;

function llvmParseAndOptimize(const ir: TBuf; const name: string; tm: pointer; opt: longint;
                              sizeLevel: longint; const unitIRs: TPtrList;
                              const runtimeIR, cpu: string; features: PName;
                              internalize, wholeUnits: boolean;
                              var rtProblem, unitProblem: string;
                              var err: TBuf): pointer;
var
  covPath: string;
  ctx, buf, m: pointer;
  msg: pchar;
  nb, hb: string;
  heapDebug: boolean;
begin
  llvmParseAndOptimize := nil;
  rtProblem := '';
  unitProblem := '';
  ctx := LLVMContextCreate;
  { the buffer's name becomes the module identifier }
  buf := LLVMCreateMemoryBufferWithMemoryRangeCopy(ir.data, ir.len, cstr(name, nb));
  m := nil;
  msg := nil;
  if LLVMParseIRInContext(ctx, buf, m, msg) <> 0 then
  begin
    takeMessage(err, msg);
    exit;
  end;
  msg := nil;
  if LLVMVerifyModule(m, verifierReturnStatus, msg) <> 0 then
  begin
    takeMessage(err, msg);
    exit;
  end;
  if msg <> nil then
    LLVMDisposeMessage(msg);
  unitProblem := scalableWithoutSVE(m, ir);
  if unitProblem <> '' then
    exit;
  { heapstats debug (asked before the optimizer, which inlines the call
    away): the program gets unwind tables, for the backtrace of each block }
  heapDebug := LLVMGetNamedFunction(m, cstr('__pas_heap_stats_debug', hb)) <> nil;
  if llCoverageFile <> '' then
    p3InstrumentCoverage(m, cstr(llCoverageFile, covPath));
  if opt = 0 then
    p3LowerTargetBuiltins(m, tm);
  if opt > 0 then
  begin
    if wholeUnits then
    begin
      unitProblem := linkUnitIRsWhole(ctx, m, unitIRs);
      if unitProblem <> '' then
        exit;
    end
    else if unitIRs.count > 0 then
      linkUnitIRs(ctx, m, unitIRs);
    if runtimeIR <> '' then
      rtProblem := linkRuntimeIR(ctx, m, runtimeIR, cpu, features, internalize);
    { LLVM's pipeline and p3's own passes: the C++ p3's code, not the C
      API's LLVMRunPasses, which builds another pipeline at O1 }
    p3LowerTargetBuiltins(m, tm);
    p3OptimizeModule(m, tm, opt, sizeLevel, ord(not llKeepChecks));
  end;
  if llReportChecks then
  begin
    if llRemovedReport.len > 0 then
    begin
      bufWrite(llRemovedReport, sysErr);
      sysFlush;
    end;
    p3ReportChecks(m);
  end;
  p3AddUnwindTables(m);
  p3FixAsmFrames(m);
  if heapDebug or llFramePointers then
    p3KeepFramePointers(m);
  llvmParseAndOptimize := m;
end;

function llvmPrintModule(m: pointer; const path: string; var err: TBuf): boolean;
var
  msg: pchar;
  b: string;
begin
  msg := nil;
  llvmPrintModule := LLVMPrintModuleToFile(m, cstr(path, b), msg) = 0;
  takeMessage(err, msg);
end;

function llvmEmit(tm, m: pointer; obj: boolean; var ob, err: TBuf): boolean;
var
  msg: pchar;
  kind: longint;
  buf: pointer;
begin
  msg := nil;
  buf := nil;
  kind := assemblyFile;
  if obj then
    kind := objectFile;
  llvmEmit := false;
  if LLVMTargetMachineEmitToMemoryBuffer(tm, m, kind, msg, buf) <> 0 then
  begin
    takeMessage(err, msg);
    exit;
  end;
  bufAddChars(ob, PCharArray(LLVMGetBufferStart(buf)), 0, LLVMGetBufferSize(buf));
  LLVMDisposeMemoryBuffer(buf);
  llvmEmit := true;
end;

var
  asmErrors: TPtrList; { of PName: llvmCheckAsm's }

{ LLVM's diagnostic handler while llvmCheckAsm runs }
procedure noteAsmError(info, data: pointer); cdecl;
var
  b: TBuf;
begin
  if LLVMGetDiagInfoSeverity(info) <> 0 then { (0: an error) }
    exit;
  bufInit(b);
  takeMessage(b, LLVMGetDiagInfoDescription(info));
  listAdd(asmErrors, internChars(b.data, 0, b.len));
  bufFree(b);
end;

procedure llvmCheckAsm(const ir: TBuf; tm: pointer; var errors: TPtrList);
var
  ctx, buf, m: pointer;
  msg: pchar;
  nb: string;
  code, err: TBuf;
  ok: boolean;
begin
  listInit(asmErrors);
  bufInit(code);
  bufInit(err);
  ctx := LLVMContextCreate;
  LLVMContextSetDiagnosticHandler(ctx, @noteAsmError, nil);
  buf := LLVMCreateMemoryBufferWithMemoryRangeCopy(ir.data, ir.len, cstr('asm', nb));
  m := nil;
  msg := nil;
  if LLVMParseIRInContext(ctx, buf, m, msg) <> 0 then
  begin
    takeMessage(err, msg);
    listAdd(asmErrors, internChars(err.data, 0, err.len));
  end
  else
  begin
    ok := llvmEmit(tm, m, true, code, err);
    if not ok and (asmErrors.count = 0) then
      listAdd(asmErrors, internChars(err.data, 0, err.len));
    LLVMDisposeModule(m);
  end;
  LLVMContextDispose(ctx);
  bufFree(code);
  bufFree(err);
  errors := asmErrors;
end;

begin
  initialized := false;
end.
