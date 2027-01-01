{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
program ircheck;
{$H+}
{ The second opinion on pcir.pas, with LLVM itself as the reference (SH3):
  pcir re-implements the data layout rules, IRBuilder's constant folding
  and LLVM's printer, and this program compares each with the linked
  libLLVM. The C++ p3 takes no part.

    ircheck                   every section: the same IR built with pcir and
                              with LLVM's IRBuilder (the C API) must print
                              the same; sizes, alignments and field offsets
                              must be those of LLVM's TargetData
    ircheck --reprint F...    LLVM reads each module and prints it again:
                              the text must not change. For modules pcir
                              wrote, metadata and attributes included

  utils/selfhost-ircheck.py coverage keeps it complete: every routine in
  pcir's interface must be used here, or listed below with the reason.

  Only by --reprint (debug information and attributes, which the C API
  cannot build as IRBuilder does):
    irCheckOnlyReprint: irSetTarget irSetSizeLevel irSetArgAttrs
    irAddFuncFeature irSetRetAttrs irSetTBAA irSetInlineFree irMeta irMetaPlaceholder irMetaFill irMetaRef
    irNamedMeta irSetGlobalDbg irSetFuncDbg irSetDebugLoc irDebugLoc
    irInsertDeclare
  Only by --reprint (the C API's builder always folds; tests/run/ptrarith.pas
  makes the compiler write it with constant operands):
    irCheckOnlyReprint: irPtrToIntInst
  Not visible in the printed IR:
    irCheckNotPrinted: irNoRaise irMayRaise irSetNoRaise
    irSetNextCallNoRaise irIsConst irIsConstInt irIsNullValue irSameType }

uses pcsys, pcutil, pcir, pcllvm;

{ ===================================================================== }
{ The LLVM-C API                                                        }
{ ===================================================================== }

type
  TRefs = array[0..63] of pointer;
  TWords = array[0..3] of int64;

function LLVMContextCreate: pointer; cdecl; external name 'LLVMContextCreate';
procedure LLVMContextDispose(c: pointer); cdecl; external name 'LLVMContextDispose';
function LLVMModuleCreateWithNameInContext(name: pchar; c: pointer): pointer; cdecl;
  external name 'LLVMModuleCreateWithNameInContext';
procedure LLVMDisposeModule(m: pointer); cdecl; external name 'LLVMDisposeModule';
procedure LLVMSetDataLayout(m: pointer; s: pchar); cdecl; external name 'LLVMSetDataLayout';
procedure LLVMSetTarget(m: pointer; s: pchar); cdecl; external name 'LLVMSetTarget';
function LLVMPrintModuleToString(m: pointer): pchar; cdecl;
  external name 'LLVMPrintModuleToString';
procedure LLVMDisposeMessage(p: pchar); cdecl; external name 'LLVMDisposeMessage';
function LLVMCreateMemoryBufferWithContentsOfFile(path: pchar; var buf: pointer;
  var msg: pchar): longint; cdecl; external name 'LLVMCreateMemoryBufferWithContentsOfFile';
function LLVMParseIRInContext(ctx, buf: pointer; var m: pointer; var msg: pchar): longint;
  cdecl; external name 'LLVMParseIRInContext';

function LLVMCreateTargetData(s: pchar): pointer; cdecl; external name 'LLVMCreateTargetData';
procedure LLVMDisposeTargetData(d: pointer); cdecl; external name 'LLVMDisposeTargetData';
function LLVMABISizeOfType(d, t: pointer): int64; cdecl; external name 'LLVMABISizeOfType';
function LLVMABIAlignmentOfType(d, t: pointer): longint; cdecl;
  external name 'LLVMABIAlignmentOfType';
function LLVMPreferredAlignmentOfType(d, t: pointer): longint; cdecl;
  external name 'LLVMPreferredAlignmentOfType';
function LLVMOffsetOfElement(d, t: pointer; i: longint): int64; cdecl;
  external name 'LLVMOffsetOfElement';

function LLVMVoidTypeInContext(c: pointer): pointer; cdecl;
  external name 'LLVMVoidTypeInContext';
function LLVMIntTypeInContext(c: pointer; bits: longint): pointer; cdecl;
  external name 'LLVMIntTypeInContext';
function LLVMDoubleTypeInContext(c: pointer): pointer; cdecl;
  external name 'LLVMDoubleTypeInContext';
function LLVMFloatTypeInContext(c: pointer): pointer; cdecl;
  external name 'LLVMFloatTypeInContext';
function LLVMConstReal(t: pointer; v: double): pointer; cdecl;
  external name 'LLVMConstReal';
function LLVMPointerTypeInContext(c: pointer; space: longint): pointer; cdecl;
  external name 'LLVMPointerTypeInContext';
function LLVMArrayType2(elem: pointer; n: int64): pointer; cdecl;
  external name 'LLVMArrayType2';
function LLVMVectorType(elem: pointer; n: longint): pointer; cdecl;
  external name 'LLVMVectorType';
function LLVMScalableVectorType(elem: pointer; n: longint): pointer; cdecl;
  external name 'LLVMScalableVectorType';
function LLVMBuildNUWMul(b, l, r: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildNUWMul';
function LLVMStructTypeInContext(c: pointer; var elems: pointer; n, isPacked: longint): pointer;
  cdecl; external name 'LLVMStructTypeInContext';
function LLVMStructCreateNamed(c: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMStructCreateNamed';
procedure LLVMStructSetBody(t: pointer; var elems: pointer; n, isPacked: longint); cdecl;
  external name 'LLVMStructSetBody';
function LLVMFunctionType(ret: pointer; var params: pointer; n, isVarArg: longint): pointer;
  cdecl; external name 'LLVMFunctionType';

function LLVMConstIntOfArbitraryPrecision(t: pointer; n: longint; var words: int64): pointer;
  cdecl; external name 'LLVMConstIntOfArbitraryPrecision';
function LLVMConstInt(t: pointer; v: int64; signExtend: longint): pointer; cdecl;
  external name 'LLVMConstInt';
function LLVMConstBitCast(v, t: pointer): pointer; cdecl; external name 'LLVMConstBitCast';
function LLVMConstIntToPtr(v, t: pointer): pointer; cdecl;
  external name 'LLVMConstIntToPtr';
function LLVMConstNull(t: pointer): pointer; cdecl; external name 'LLVMConstNull';
function LLVMGetUndef(t: pointer): pointer; cdecl; external name 'LLVMGetUndef';
function LLVMGetPoison(t: pointer): pointer; cdecl; external name 'LLVMGetPoison';
function LLVMTypeOf(v: pointer): pointer; cdecl; external name 'LLVMTypeOf';
function LLVMConstVector(vals: pointer; count: longword): pointer; cdecl;
  external name 'LLVMConstVector';
function LLVMConstArray2(elem: pointer; var vals: pointer; n: int64): pointer; cdecl;
  external name 'LLVMConstArray2';
function LLVMConstStructInContext(c: pointer; var vals: pointer; n, isPacked: longint): pointer;
  cdecl; external name 'LLVMConstStructInContext';
function LLVMConstNamedStruct(t: pointer; var vals: pointer; n: longint): pointer; cdecl;
  external name 'LLVMConstNamedStruct';

function LLVMAddGlobal(m, t: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMAddGlobal';
procedure LLVMSetInitializer(g, v: pointer); cdecl; external name 'LLVMSetInitializer';
procedure LLVMSetLinkage(g: pointer; linkage: longint); cdecl; external name 'LLVMSetLinkage';
procedure LLVMSetVisibility(g: pointer; visibility: longint); cdecl;
  external name 'LLVMSetVisibility';
procedure LLVMSetFunctionCallConv(f: pointer; cc: longint); cdecl;
  external name 'LLVMSetFunctionCallConv';
procedure LLVMSetInstructionCallConv(call: pointer; cc: longint); cdecl;
  external name 'LLVMSetInstructionCallConv';
procedure LLVMSetUnnamedAddress(g: pointer; kind: longint); cdecl;
  external name 'LLVMSetUnnamedAddress';
procedure LLVMSetGlobalConstant(g: pointer; isConstant: longint); cdecl;
  external name 'LLVMSetGlobalConstant';
procedure LLVMSetAlignment(v: pointer; bytes: longint); cdecl;
  external name 'LLVMSetAlignment';
procedure LLVMSetVolatile(v: pointer; isVolatile: longint); cdecl;
  external name 'LLVMSetVolatile';

function LLVMAddFunction(m: pointer; name: pchar; t: pointer): pointer; cdecl;
  external name 'LLVMAddFunction';
function LLVMGetParam(f: pointer; i: longint): pointer; cdecl; external name 'LLVMGetParam';
procedure LLVMSetValueName2(v: pointer; name: pchar; len: int64); cdecl;
  external name 'LLVMSetValueName2';
function LLVMGetEnumAttributeKindForName(name: pchar; len: int64): longint; cdecl;
  external name 'LLVMGetEnumAttributeKindForName';
function LLVMCreateEnumAttribute(c: pointer; kind: longint; v: int64): pointer; cdecl;
  external name 'LLVMCreateEnumAttribute';
procedure LLVMAddAttributeAtIndex(f: pointer; index: longint; attr: pointer); cdecl;
  external name 'LLVMAddAttributeAtIndex';
function LLVMAppendBasicBlockInContext(c, f: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMAppendBasicBlockInContext';
function LLVMCreateBuilderInContext(c: pointer): pointer; cdecl;
  external name 'LLVMCreateBuilderInContext';
procedure LLVMDisposeBuilder(b: pointer); cdecl; external name 'LLVMDisposeBuilder';
procedure LLVMPositionBuilderAtEnd(b, bb: pointer); cdecl;
  external name 'LLVMPositionBuilderAtEnd';
procedure LLVMPositionBuilderBefore(b, inst: pointer); cdecl;
  external name 'LLVMPositionBuilderBefore';
function LLVMGetFirstInstruction(bb: pointer): pointer; cdecl;
  external name 'LLVMGetFirstInstruction';

function LLVMBuildBinOp(b: pointer; op: longint; l, r: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildBinOp';
function LLVMBuildNSWAdd(b, l, r: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildNSWAdd';
function LLVMBuildNSWSub(b, l, r: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildNSWSub';
function LLVMBuildNSWMul(b, l, r: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildNSWMul';
function LLVMBuildICmp(b: pointer; pred: longint; l, r: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildICmp';
function LLVMBuildFCmp(b: pointer; pred: longint; l, r: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildFCmp';
function LLVMBuildFNeg(b, v: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildFNeg';
function LLVMBuildCast(b: pointer; op: longint; v, t: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildCast';
function LLVMBuildSelect(b, c, x, y: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildSelect';
function LLVMBuildLoad2(b, t, p: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildLoad2';
function LLVMBuildStore(b, v, p: pointer): pointer; cdecl; external name 'LLVMBuildStore';
function LLVMBuildAlloca(b, t: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildAlloca';
function LLVMBuildArrayAlloca(b, t, n: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildArrayAlloca';
function LLVMBuildGEPWithNoWrapFlags(b, t, p: pointer; var idx: pointer; n: longint;
  name: pchar; flags: longint): pointer; cdecl; external name 'LLVMBuildGEPWithNoWrapFlags';
function LLVMBuildStructGEP2(b, t, p: pointer; i: longint; name: pchar): pointer; cdecl;
  external name 'LLVMBuildStructGEP2';
function LLVMBuildExtractValue(b, agg: pointer; i: longint; name: pchar): pointer; cdecl;
  external name 'LLVMBuildExtractValue';
function LLVMBuildInsertValue(b, agg, v: pointer; i: longint; name: pchar): pointer; cdecl;
  external name 'LLVMBuildInsertValue';
function LLVMBuildInsertElement(b, vec, v, i: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildInsertElement';
function LLVMBuildShuffleVector(b, x, y, mask: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildShuffleVector';
function LLVMBuildBr(b, dest: pointer): pointer; cdecl; external name 'LLVMBuildBr';
function LLVMBuildCondBr(b, c, t, f: pointer): pointer; cdecl;
  external name 'LLVMBuildCondBr';
function LLVMBuildSwitch(b, v, other: pointer; n: longint): pointer; cdecl;
  external name 'LLVMBuildSwitch';
procedure LLVMAddCase(sw, v, dest: pointer); cdecl; external name 'LLVMAddCase';
function LLVMBuildPhi(b, t: pointer; name: pchar): pointer; cdecl;
  external name 'LLVMBuildPhi';
procedure LLVMAddIncoming(phi: pointer; var vals, blocks: pointer; n: longint); cdecl;
  external name 'LLVMAddIncoming';
function LLVMBuildRet(b, v: pointer): pointer; cdecl; external name 'LLVMBuildRet';
function LLVMBuildRetVoid(b: pointer): pointer; cdecl; external name 'LLVMBuildRetVoid';
function LLVMBuildUnreachable(b: pointer): pointer; cdecl;
  external name 'LLVMBuildUnreachable';
function LLVMBuildCall2(b, t, f: pointer; var args: pointer; n: longint; name: pchar): pointer;
  cdecl; external name 'LLVMBuildCall2';
procedure LLVMAddCallSiteAttribute(call: pointer; index: longint; attr: pointer); cdecl;
  external name 'LLVMAddCallSiteAttribute';
function LLVMGetInlineAsm(ty: pointer; text: pchar; textLen: int64; constraints: pchar;
  constraintsLen: int64; hasSideEffects, isAlignStack, dialect, canThrow: longint): pointer;
  cdecl; external name 'LLVMGetInlineAsm';
function LLVMCreateTypeAttribute(c: pointer; kind: longint; t: pointer): pointer; cdecl;
  external name 'LLVMCreateTypeAttribute';
procedure LLVMAddTargetDependentFunctionAttr(f: pointer; name, value: pchar); cdecl;
  external name 'LLVMAddTargetDependentFunctionAttr';
function LLVMCreateMemoryBufferWithMemoryRangeCopy(data: pointer; len: int64;
  name: pchar): pointer; cdecl; external name 'LLVMCreateMemoryBufferWithMemoryRangeCopy';
procedure LLVMSetFastMathFlags(v: pointer; flags: longint); cdecl;
  external name 'LLVMSetFastMathFlags';

function LLVMPrintTypeToString(t: pointer): pchar; cdecl;
  external name 'LLVMPrintTypeToString';
function LLVMGetMDKindIDInContext(c: pointer; name: pchar; len: longint): longint; cdecl;
  external name 'LLVMGetMDKindIDInContext';
function LLVMMDStringInContext2(c: pointer; s: pchar; len: int64): pointer; cdecl;
  external name 'LLVMMDStringInContext2';
function LLVMMDNodeInContext2(c: pointer; var mds: pointer; n: int64): pointer; cdecl;
  external name 'LLVMMDNodeInContext2';
function LLVMValueAsMetadata(v: pointer): pointer; cdecl;
  external name 'LLVMValueAsMetadata';
function LLVMMetadataAsValue(c, md: pointer): pointer; cdecl;
  external name 'LLVMMetadataAsValue';
procedure LLVMSetMetadata(v: pointer; kind: longint; node: pointer); cdecl;
  external name 'LLVMSetMetadata';

const
  llvmPrivate = 9;      { LLVMPrivateLinkage }
  llvmInternal = 8;     { LLVMInternalLinkage }
  unnamedAddrGlobal = 2;
  fastMathAll = 127;
  gepInBounds = 1;
  gepNUW = 4;

{ ===================================================================== }
{ A pair of modules                                                     }
{ ===================================================================== }

type
  { a type, and a value, on both sides }
  TT = record
    l: pointer;
    p: PIRType;
  end;
  TVal = record
    l: pointer;
    p: TV;
  end;

var
  ctx, lm, bld: pointer;
  lfn, lblock: pointer;     { the LLVM side's current function and block }
  pfn: PIRFunc;
  empty, nul: string;       { C strings are s + #0 }
  section: string;
  layoutText, tripleText: string;
  failures, sections: longint;
  caseCount: int64;
  noName: array[0..1] of char;

function cs(var buf: string; const s: string): pchar;
begin
  buf := s + #0;
  cs := @buf[1];
end;

function cn: pchar;
begin
  cn := @noName[0];
end;

procedure say(const s: string);
begin
  sysWrite(sysOut, s + #10);
end;

procedure die(const s: string);
begin
  say('ircheck: ' + s);
  sysExit(2);
end;

procedure startModule(const name: string);
var
  b: string;
  none: TPtrList;
begin
  section := name;
  ctx := LLVMContextCreate;
  lm := LLVMModuleCreateWithNameInContext(cs(b, 'ircheck'), ctx);
  LLVMSetDataLayout(lm, cs(b, layoutText));
  LLVMSetTarget(lm, cs(b, tripleText));
  bld := LLVMCreateBuilderInContext(ctx);
  irInit('ircheck', tripleText, layoutText);
  irSetFastMath(false);
  irSetSizeLevel(0);
  listInit(none);
  irSetTarget('', intern(''));
end;

{ line number n (from 0) of s, or false }
function nextLine(const s: string; var at: longint; var line: string): boolean;
var
  i: longint;
begin
  if at > length(s) then
    exit(false);
  i := at;
  while (i <= length(s)) and (s[i] <> #10) do
    i := i + 1;
  line := copy(s, at, i - at);
  at := i + 1;
  nextLine := true;
end;

{ with IRCHECK_DUMP=<directory>, both texts of a difference are kept there
  (not for --reprint, whose texts are files already) }
procedure dump(const what, side, text: string);
var
  dir: string;
begin
  dir := '';
  if sysGetEnv('IRCHECK_DUMP', dir) and (pos('.ll', what) = 0) and (text <> '') then
    if not sysWriteFile(dir + '/' + what + '.' + side, PCharArray(@text[1]),
                        length(text)) then
      say('cannot write to ' + dir);
end;

procedure compareTexts(const what, llvmSide, pcirSide: string);
var
  a, b, la, lb, prev1, prev2: string;
  ia, ib, n: longint;
  ha, hb: boolean;
begin
  if llvmSide = pcirSide then
    exit;
  dump(what, 'llvm', llvmSide);
  dump(what, 'pcir', pcirSide);
  failures := failures + 1;
  say('DIFF in ' + what);
  ia := 1;
  ib := 1;
  n := 0;
  prev1 := '';
  prev2 := '';
  repeat
    la := '';
    lb := '';
    ha := nextLine(llvmSide, ia, la);
    hb := nextLine(pcirSide, ib, lb);
    n := n + 1;
    if (ha <> hb) or (la <> lb) then
    begin
      say('    after:  ' + prev2);
      say('            ' + prev1);
      say('    line ' + intToStr(n) + ':');
      if ha then a := la else a := '(end)';
      if hb then b := lb else b := '(end)';
      say('      LLVM: ' + a);
      say('      pcir: ' + b);
      exit;
    end;
    prev2 := prev1;
    prev1 := la;
  until not ha and not hb;
end;

function cstring(p: pchar): string;
var
  a: PCharArray;
  n: int64;
  b: TBuf;
  s: string;
  i: int64;
begin
  a := PCharArray(p);
  n := 0;
  {$R-}
  while a^[n] <> #0 do
    n := n + 1;
  {$R+}
  setlength(s, n);
  {$R-}
  for i := 0 to n - 1 do
    s[i + 1] := a^[i];
  {$R+}
  cstring := s;
end;

function bufText(const b: TBuf): string;
var
  s: string;
  i: int64;
begin
  setlength(s, b.len);
  {$R-}
  for i := 0 to b.len - 1 do
    s[i + 1] := b.data^[i];
  {$R+}
  bufText := s;
end;

procedure endModule;
var
  p: pchar;
  outText: TBuf;
begin
  p := LLVMPrintModuleToString(lm);
  bufInit(outText);
  irWriteModule(outText);
  compareTexts(section, cstring(p), bufText(outText));
  sections := sections + 1;
  LLVMDisposeMessage(p);
  bufFree(outText);
  LLVMDisposeBuilder(bld);
  LLVMDisposeModule(lm);
  LLVMContextDispose(ctx);
end;

{ --- types --- }

function tInt(bits: longint): TT;
var r: TT;
begin
  r.l := LLVMIntTypeInContext(ctx, bits);
  r.p := irInt(bits);
  tInt := r;
end;

function tDouble: TT;
var r: TT;
begin
  r.l := LLVMDoubleTypeInContext(ctx);
  r.p := irDoubleT;
  tDouble := r;
end;

function tFloat: TT;
var r: TT;
begin
  r.l := LLVMFloatTypeInContext(ctx);
  r.p := irFloatT;
  tFloat := r;
end;

function tPtr: TT;
var r: TT;
begin
  r.l := LLVMPointerTypeInContext(ctx, 0);
  r.p := irPtrT;
  tPtr := r;
end;

function tVoid: TT;
var r: TT;
begin
  r.l := LLVMVoidTypeInContext(ctx);
  r.p := irVoidT;
  tVoid := r;
end;

function tArray(n: int64; const e: TT): TT;
var r: TT;
begin
  r.l := LLVMArrayType2(e.l, n);
  r.p := irArray(n, e.p);
  tArray := r;
end;

var
  scalableVectors: boolean; { tVector makes <vscale x n x e> }

function tVector(n: longint; const e: TT): TT;
var r: TT;
begin
  if scalableVectors then
  begin
    r.l := LLVMScalableVectorType(e.l, n);
    r.p := irScalableVector(n, e.p);
  end
  else
  begin
    r.l := LLVMVectorType(e.l, n);
    r.p := irVector(n, e.p);
  end;
  tVector := r;
end;

{ the type of the i32 lanes of the shuffle masks of vt's lanes }
function maskLanes(const vt: TT): pointer;
begin
  if scalableVectors then
    maskLanes := LLVMScalableVectorType(LLVMIntTypeInContext(ctx, 32), longint(vt.p^.count))
  else
    maskLanes := LLVMVectorType(LLVMIntTypeInContext(ctx, 32), longint(vt.p^.count));
end;

type
  TTList = record
    n: longint;
    t: array[0..7] of TT;
  end;

procedure fieldRefs(const f: TTList; var refs: TRefs; var list: TPtrList);
var i: longint;
begin
  listInit(list);
  for i := 0 to f.n - 1 do
  begin
    refs[i] := f.t[i].l;
    listAdd(list, f.t[i].p);
  end;
end;

procedure one(var f: TTList; const a: TT);
begin
  f.n := 1;
  f.t[0] := a;
end;

procedure two(var f: TTList; const a, b: TT);
begin
  f.n := 2;
  f.t[0] := a;
  f.t[1] := b;
end;

procedure three(var f: TTList; const a, b, c: TT);
begin
  f.n := 3;
  f.t[0] := a;
  f.t[1] := b;
  f.t[2] := c;
end;

procedure four(var f: TTList; const a, b, c, d: TT);
begin
  three(f, a, b, c);
  f.n := 4;
  f.t[3] := d;
end;

function tStruct(const f: TTList): TT;
var
  r: TT;
  refs: TRefs;
  list: TPtrList;
begin
  fieldRefs(f, refs, list);
  r.l := LLVMStructTypeInContext(ctx, refs[0], f.n, 0);
  r.p := irStructLit(list);
  listFree(list);
  tStruct := r;
end;

function tNamed(const name: string; const f: TTList): TT;
var
  r: TT;
  refs: TRefs;
  list: TPtrList;
  b: string;
begin
  fieldRefs(f, refs, list);
  r.l := LLVMStructCreateNamed(ctx, cs(b, name));
  LLVMStructSetBody(r.l, refs[0], f.n, 0);
  r.p := irStructNamed(name, list);
  listFree(list);
  tNamed := r;
end;

{ --- constants --- }

function vLimbs(const t: TT; const limbs: TLimbs): TVal;
var
  r: TVal;
  words: TWords;
  i: longint;
begin
  r.p := irConstLimbs(t.p, limbs);
  for i := 0 to 3 do
  begin
    {$Q-}{$R-}
    words[i] := (r.p.limbs[2 * i + 1] shl 32) or r.p.limbs[2 * i];
    {$Q+}{$R+}
  end;
  r.l := LLVMConstIntOfArbitraryPrecision(t.l, (t.p^.bits + 63) div 64, words[0]);
  vLimbs := r;
end;

function vInt(const t: TT; v: int64): TVal;
var r: TVal;
begin
  r.l := LLVMConstInt(t.l, v, 1);
  r.p := irConstInt(t.p, v);
  vInt := r;
end;

function vBool(b: boolean): TVal;
var r: TVal;
begin
  r := vInt(tInt(1), ord(b));
  r.p := irConstBool(b);
  vBool := r;
end;

{ the double with these bits, exactly (NaN payloads included) }
function vBits(bits: int64): TVal;
var
  r: TVal;
  x: double;
  px: ^double;
begin
  r.l := LLVMConstBitCast(LLVMConstInt(LLVMIntTypeInContext(ctx, 64), bits, 0),
                          LLVMDoubleTypeInContext(ctx));
  px := pointer(@bits);
  x := px^;
  r.p := irConstDouble(x);
  vBits := r;
end;

{ the float nearest to x }
function vFloat(x: double): TVal;
var r: TVal;
begin
  r.l := LLVMConstReal(LLVMFloatTypeInContext(ctx), x);
  r.p := irConstFloat(x);
  vFloat := r;
end;

{ the double x, made as irConstFP makes it for a type }
function vDoubleFP(x: double): TVal;
var r: TVal;
begin
  r.l := LLVMConstReal(LLVMDoubleTypeInContext(ctx), x);
  r.p := irConstFP(irDoubleT, x);
  vDoubleFP := r;
end;

function vNull: TVal;
var r: TVal;
begin
  r.l := LLVMConstNull(tPtr.l);
  r.p := irNull;
  vNull := r;
end;

function vIntToPtr(n: int64): TVal;
var r: TVal;
begin
  r.l := LLVMConstIntToPtr(LLVMConstInt(tInt(64).l, n, 1), tPtr.l);
  r.p := irConstIntToPtr(n);
  vIntToPtr := r;
end;

function vZero(const t: TT): TVal;
var r: TVal;
begin
  r.l := LLVMConstNull(t.l);
  r.p := irZero(t.p);
  vZero := r;
end;

function vUndef(const t: TT): TVal;
var r: TVal;
begin
  r.l := LLVMGetUndef(t.l);
  r.p := irUndef(t.p);
  vUndef := r;
end;

{ poison comes only from folding: a shift by the width }
function vPoison(const t: TT): TVal;
var
  r, a, w: TVal;
  b: string;
begin
  if t.p^.kind <> ikInt then
    die('poison of a type that is not an integer');
  a := vInt(t, 0);
  w := vInt(t, -1);
  r.p := irBin('shl', a.p, w.p, '');
  r.l := LLVMGetPoison(t.l);
  vPoison := r;
end;

type
  TVList = record
    n: longint;
    v: array[0..63] of TVal;
  end;

procedure vAdd(var l: TVList; const v: TVal);
begin
  l.v[l.n] := v;
  l.n := l.n + 1;
end;

procedure elemRefs(const e: TVList; var refs: TRefs; var list: TPtrList);
var i: longint;
begin
  listInit(list);
  for i := 0 to e.n - 1 do
  begin
    refs[i] := e.v[i].l;
    listAdd(list, irBox(e.v[i].p));
  end;
end;

function vArray(const t, elem: TT; const e: TVList): TVal;
var
  r: TVal;
  refs: TRefs;
  list: TPtrList;
begin
  elemRefs(e, refs, list);
  r.l := LLVMConstArray2(elem.l, refs[0], e.n);
  r.p := irConstArray(t.p, list);
  listFree(list);
  vArray := r;
end;

function vStruct(const t: TT; const e: TVList): TVal;
var
  r: TVal;
  refs: TRefs;
  list: TPtrList;
begin
  elemRefs(e, refs, list);
  if t.p^.named then
    r.l := LLVMConstNamedStruct(t.l, refs[0], e.n)
  else
    r.l := LLVMConstStructInContext(ctx, refs[0], e.n, 0);
  r.p := irConstStruct(t.p, list);
  listFree(list);
  vStruct := r;
end;

{ the bytes of s, as p3 makes a string constant }
function vBytes(const s: string): TVal;
var
  r: TVal;
  refs: array[0..1023] of pointer;
  i: longint;
  i8: TT;
begin
  i8 := tInt(8);
  for i := 1 to length(s) do
    refs[i - 1] := LLVMConstInt(i8.l, ord(s[i]), 0);
  r.l := LLVMConstArray2(i8.l, refs[0], length(s));
  r.p := irConstBytes(PCharArray(@s[1]), 0, length(s));
  vBytes := r;
end;

{ --- globals and functions --- }

const
  lkExternal = 0;
  lkInternal = 1;
  lkPrivate = 2;

function newGlobal(const name: string; linkage: longint; const t: TT; const init: TVal;
                   isConstant, unnamedAddr, isDecl: boolean; align: longint): TVal;
var
  r: TVal;
  b, link: string;
begin
  r.l := LLVMAddGlobal(lm, t.l, cs(b, name));
  if not isDecl then
    LLVMSetInitializer(r.l, init.l);
  link := '';
  if linkage = lkInternal then
  begin
    LLVMSetLinkage(r.l, llvmInternal);
    link := 'internal';
  end;
  if linkage = lkPrivate then
  begin
    LLVMSetLinkage(r.l, llvmPrivate);
    link := 'private';
  end;
  if isDecl and (linkage = lkExternal) then
    link := 'external';
  if isConstant then
    LLVMSetGlobalConstant(r.l, 1);
  if unnamedAddr then
    LLVMSetUnnamedAddress(r.l, unnamedAddrGlobal);
  if align > 0 then
    LLVMSetAlignment(r.l, align);
  r.p := irGlobal(name, link, t.p, init.p, isConstant, unnamedAddr, isDecl, align);
  newGlobal := r;
end;

function fnType(const ret: TT; const params: TTList; varArg: boolean): pointer;
var
  refs: TRefs;
  list: TPtrList;
begin
  fieldRefs(params, refs, list);
  listFree(list);
  fnType := LLVMFunctionType(ret.l, refs[0], params.n, ord(varArg));
end;

{ A definition with the parameters named names[i] (all "p" plus a number
  when names is ''), its entry block current. p3's definitions are
  nounwind. }
procedure beginFunction(const name: string; internal: boolean; const ret: TT;
                        const params: TTList);
var
  b, link, an: string;
  list: TPtrList;
  refs: TRefs;
  i, kind: longint;
begin
  lfn := LLVMAddFunction(lm, cs(b, name), fnType(ret, params, false));
  if internal then
    LLVMSetLinkage(lfn, llvmInternal);
  kind := LLVMGetEnumAttributeKindForName(cs(b, 'nounwind'), 8);
  LLVMAddAttributeAtIndex(lfn, -1, LLVMCreateEnumAttribute(ctx, kind, 0));
  fieldRefs(params, refs, list);
  link := '';
  if internal then
    link := 'internal';
  pfn := irCreateFunction(name, link, ret.p, list);
  listFree(list);
  for i := 0 to params.n - 1 do
  begin
    an := 'p' + intToStr(i);
    LLVMSetValueName2(LLVMGetParam(lfn, i), cs(b, an), length(an));
    irSetArgName(pfn, i, an);
  end;
  irBeginBody(pfn);
  lblock := LLVMAppendBasicBlockInContext(ctx, lfn, cs(b, 'entry'));
  LLVMPositionBuilderAtEnd(bld, lblock);
  irSetInsertPoint(irNewBlock('entry'));
end;

function arg(i: longint): TVal;
var r: TVal;
begin
  r.l := LLVMGetParam(lfn, i);
  r.p := irArg(pfn, i);
  arg := r;
end;

procedure endFunction;
begin
  LLVMBuildRetVoid(bld);
  irRetVoid;
end;

{ Writes v to p: every result is used, so that a folded constant shows. }
procedure keep(const v, p: TVal);
begin
  LLVMBuildStore(bld, v.l, p.l);
  irStore(v.p, p.p);
end;

{ In front of each case: its number, so that a difference names it. }
procedure mark(const p: TVal);
begin
  caseCount := caseCount + 1;
  keep(vInt(tInt(64), caseCount), p);
end;

{ ===================================================================== }
{ Operations                                                            }
{ ===================================================================== }

function binOpcode(const op: string): longint;
begin
  if op = 'add' then binOpcode := 8
  else if op = 'fadd' then binOpcode := 9
  else if op = 'sub' then binOpcode := 10
  else if op = 'fsub' then binOpcode := 11
  else if op = 'mul' then binOpcode := 12
  else if op = 'fmul' then binOpcode := 13
  else if op = 'udiv' then binOpcode := 14
  else if op = 'sdiv' then binOpcode := 15
  else if op = 'fdiv' then binOpcode := 16
  else if op = 'urem' then binOpcode := 17
  else if op = 'srem' then binOpcode := 18
  else if op = 'frem' then binOpcode := 19
  else if op = 'shl' then binOpcode := 20
  else if op = 'lshr' then binOpcode := 21
  else if op = 'ashr' then binOpcode := 22
  else if op = 'and' then binOpcode := 23
  else if op = 'or' then binOpcode := 24
  else if op = 'xor' then binOpcode := 25
  else
  begin
    die('no LLVM opcode for the binary operation ' + op);
    binOpcode := 0;
  end;
end;

function castOpcode(const op: string): longint;
begin
  if op = 'trunc' then castOpcode := 30
  else if op = 'zext' then castOpcode := 31
  else if op = 'sext' then castOpcode := 32
  else if op = 'fptoui' then castOpcode := 33
  else if op = 'fptosi' then castOpcode := 34
  else if op = 'uitofp' then castOpcode := 35
  else if op = 'sitofp' then castOpcode := 36
  else if op = 'fptrunc' then castOpcode := 37
  else if op = 'fpext' then castOpcode := 38
  else if op = 'ptrtoint' then castOpcode := 39
  else if op = 'inttoptr' then castOpcode := 40
  else if op = 'bitcast' then castOpcode := 41
  else
  begin
    die('no LLVM opcode for the cast ' + op);
    castOpcode := 0;
  end;
end;

function icmpCode(const pred: string): longint;
begin
  if pred = 'eq' then icmpCode := 32
  else if pred = 'ne' then icmpCode := 33
  else if pred = 'ugt' then icmpCode := 34
  else if pred = 'uge' then icmpCode := 35
  else if pred = 'ult' then icmpCode := 36
  else if pred = 'ule' then icmpCode := 37
  else if pred = 'sgt' then icmpCode := 38
  else if pred = 'sge' then icmpCode := 39
  else if pred = 'slt' then icmpCode := 40
  else if pred = 'sle' then icmpCode := 41
  else
  begin
    die('no LLVM predicate for icmp ' + pred);
    icmpCode := 0;
  end;
end;

function fcmpCode(const pred: string): longint;
begin
  if pred = 'oeq' then fcmpCode := 1
  else if pred = 'ogt' then fcmpCode := 2
  else if pred = 'oge' then fcmpCode := 3
  else if pred = 'olt' then fcmpCode := 4
  else if pred = 'ole' then fcmpCode := 5
  else if pred = 'one' then fcmpCode := 6
  else if pred = 'ueq' then fcmpCode := 9
  else if pred = 'ugt' then fcmpCode := 10
  else if pred = 'uge' then fcmpCode := 11
  else if pred = 'ult' then fcmpCode := 12
  else if pred = 'ule' then fcmpCode := 13
  else if pred = 'une' then fcmpCode := 14
  else
  begin
    die('no LLVM predicate for fcmp ' + pred);
    fcmpCode := 0;
  end;
end;

procedure setFast(l: pointer; const isInstruction: boolean; fast: boolean);
begin
  if fast and isInstruction then
    LLVMSetFastMathFlags(l, fastMathAll);
end;

function bin(const op: string; const a, b: TVal): TVal;
var r: TVal;
begin
  r.l := LLVMBuildBinOp(bld, binOpcode(op), a.l, b.l, cn);
  r.p := irBin(op, a.p, b.p, '');
  bin := r;
end;

function binNsw(const op: string; const a, b: TVal): TVal;
var r: TVal;
begin
  if op = 'add' then
    r.l := LLVMBuildNSWAdd(bld, a.l, b.l, cn)
  else if op = 'sub' then
    r.l := LLVMBuildNSWSub(bld, a.l, b.l, cn)
  else if op = 'mul' then
    r.l := LLVMBuildNSWMul(bld, a.l, b.l, cn)
  else
    die('no nsw operation ' + op);
  r.p := irBinNsw(op, a.p, b.p, '');
  binNsw := r;
end;

function icmp(const pred: string; const a, b: TVal): TVal;
var r: TVal;
begin
  r.l := LLVMBuildICmp(bld, icmpCode(pred), a.l, b.l, cn);
  r.p := irICmp(pred, a.p, b.p, '');
  icmp := r;
end;

function cast(const op: string; const v: TVal; const t: TT): TVal;
var r: TVal;
begin
  r.l := LLVMBuildCast(bld, castOpcode(op), v.l, t.l, cn);
  r.p := irCast(op, v.p, t.p, '');
  cast := r;
end;

{ ===================================================================== }
{ Integer operations                                                    }
{ ===================================================================== }

const
  numWidths = 7;

function width(i: longint): longint;
begin
  case i of
    0: width := 1;
    1: width := 8;
    2: width := 16;
    3: width := 32;
    4: width := 64;
    5: width := 128;
  else
    width := 256;
  end;
end;

{ the bit patterns at the edges of a width }
procedure edgeInts(const t: TT; var l: TVList);
var
  w, i, k: longint;
  m: TLimbs;

  procedure signBit(var x: TLimbs; flip: boolean);
  var j: longint;
  begin
    { the minimum signed value, or with flip the maximum }
    for j := 0 to 7 do
      x[j] := 0;
    x[(w - 1) div 32] := int64(1) shl ((w - 1) mod 32);
    if flip then
      for j := 0 to 7 do
        x[j] := 4294967295 - x[j];
  end;

  procedure small(v: int64);
  var x: TLimbs;
  begin
    limbsOfInt(v, x);
    vAdd(l, vLimbs(t, x));
  end;

  procedure repeated(lo, hi: int64);
  var
    x: TLimbs;
    j: longint;
  begin
    for j := 0 to 3 do
    begin
      x[2 * j] := lo;
      x[2 * j + 1] := hi;
    end;
    vAdd(l, vLimbs(t, x));
  end;

begin
  w := t.p^.bits;
  l.n := 0;
  small(0);
  small(1);
  small(-1);
  if w = 1 then
    exit;
  small(2);
  small(-2);
  small(3);
  small(7);
  small(10);
  small(-100);
  small(w - 1);
  small(w);
  small(w + 1);
  signBit(m, false);
  vAdd(l, vLimbs(t, m));
  m[0] := m[0] + 1;
  vAdd(l, vLimbs(t, m));
  signBit(m, true);
  { the limbs above the width are dropped: this is 2^(w-1)-1 }
  vAdd(l, vLimbs(t, m));
  repeated(1431655765, 1431655765);
  repeated(2863311530, 2863311530);
  repeated(2309737967, 19088743);
  repeated(4294967295, 0);
  repeated(0, 1);
  repeated(0, 2147483648);
end;

function hasNsw(const op: string): boolean;
var i: longint;
begin
  hasNsw := false;
  for i := 0 to high(irNswOps) do
    if op = irNswOps[i] then
      hasNsw := true;
end;

{ irLowBits: masks, made here from their bits }
procedure lowBitCases(const t: TT; const p: TVal);
var
  w, i: longint;
  l: TLimbs;
  m: TVal;
begin
  for w := 0 to t.p^.bits do
  begin
    for i := 0 to 7 do
      l[i] := 0;
    for i := 0 to w - 1 do
      l[i div 32] := l[i div 32] or (int64(1) shl (i mod 32));
    m := vLimbs(t, l);
    m.p := irLowBits(t.p, w);
    keep(m, p);
  end;
end;

procedure checkIntBinary;
var
  wi, k, i, j: longint;
  t: TT;
  vals: TVList;
  params: TTList;
  op: string;
  p, x, y, poison: TVal;
begin
  for wi := 0 to numWidths - 1 do
    for k := 0 to high(irIntOps) do
    begin
      op := irIntOps[k];
      startModule('integer ' + op + ' i' + intToStr(width(wi)));
      t := tInt(width(wi));
      three(params, tPtr, t, t);
      beginFunction('f', false, tVoid, params);
      p := arg(0);
      x := arg(1);
      y := arg(2);
      edgeInts(t, vals);
      for i := 0 to vals.n - 1 do
        for j := 0 to vals.n - 1 do
        begin
          mark(p);
          keep(bin(op, vals.v[i], vals.v[j]), p);
          if hasNsw(op) then
            keep(binNsw(op, vals.v[i], vals.v[j]), p);
        end;
      { one side or both not constant: no folding }
      for i := 0 to vals.n - 1 do
      begin
        mark(p);
        keep(bin(op, x, vals.v[i]), p);
        keep(bin(op, vals.v[i], y), p);
      end;
      keep(bin(op, x, y), p);
      if (k = 0) then
        lowBitCases(t, p);
      if hasNsw(op) then
        keep(binNsw(op, x, y), p);
      poison := vPoison(t);
      mark(p);
      keep(bin(op, poison, vals.v[1]), p);
      keep(bin(op, vals.v[1], poison), p);
      endFunction;
      endModule;
    end;
end;

procedure checkIntCompare;
var
  wi, k, i, j: longint;
  t: TT;
  vals: TVList;
  params: TTList;
  p, x, y, poison, g, h: TVal;
  pred: string;
begin
  for wi := 0 to numWidths - 1 do
  begin
    startModule('icmp i' + intToStr(width(wi)));
    t := tInt(width(wi));
    three(params, tPtr, t, t);
    beginFunction('f', false, tVoid, params);
    p := arg(0);
    x := arg(1);
    y := arg(2);
    edgeInts(t, vals);
    poison := vPoison(t);
    for k := 0 to high(irICmpPreds) do
    begin
      pred := irICmpPreds[k];
      for i := 0 to vals.n - 1 do
      begin
        mark(p);
        for j := 0 to vals.n - 1 do
          keep(icmp(pred, vals.v[i], vals.v[j]), p);
        keep(icmp(pred, x, vals.v[i]), p);
        keep(icmp(pred, vals.v[i], y), p);
      end;
      keep(icmp(pred, x, y), p);
      keep(icmp(pred, poison, vals.v[0]), p);
    end;
    endFunction;
    endModule;
  end;
  { pointers: p3 compares them for equality }
  startModule('icmp ptr');
  g := newGlobal('g', lkExternal, tInt(32), vInt(tInt(32), 1), false, false, false, 4);
  h := newGlobal('h', lkExternal, tInt(32), vInt(tInt(32), 2), false, false, false, 4);
  two(params, tPtr, tPtr);
  beginFunction('f', false, tVoid, params);
  p := arg(0);
  x := arg(1);
  for k := 0 to 1 do
  begin
    pred := irICmpPreds[k];       { eq, ne }
    mark(p);
    keep(icmp(pred, vNull, vNull), p);
    keep(icmp(pred, vNull, g), p);
    keep(icmp(pred, g, vNull), p);
    keep(icmp(pred, g, g), p);
    keep(icmp(pred, x, vNull), p);
    keep(icmp(pred, x, g), p);
    keep(icmp(pred, x, p), p);
  end;
  endFunction;
  endModule;
end;

{ ===================================================================== }
{ Doubles                                                               }
{ ===================================================================== }

const
  numSpecials = 22;

function special(i: longint): int64;
var negative: int64;
begin
  negative := -9223372036854775807 - 1;
  case i of
    0: special := 0;
    1: special := negative;                         { -0.0 }
    2: special := 4607182418800017408;              { 1.0 }
    3: special := -4616189618054758400;             { -1.0 }
    4: special := 4611686018427387904;              { 2.0 }
    5: special := 4602678819172646912;              { 0.5 }
    6: special := 4591870180066957722;              { 0.1 }
    7: special := 4614253070214989087;              { 3.14 }
    8: special := 9218868437227405312;              { +inf }
    9: special := -4503599627370496;                { -inf }
    10: special := 9221120237041090560;             { +qnan }
    11: special := -2251799813685248;               { -qnan }
    12: special := 9221120237041090565;             { a quiet NaN with a payload }
    13: special := 9218868437227405317;             { a signaling NaN }
    14: special := 1;                               { the smallest denormal }
    15: special := 4503599627370495;                { the largest denormal }
    16: special := 4503599627370496;                { the smallest normal }
    17: special := 9218868437227405311;             { the largest double }
    18: special := 4841369599423283200;             { 2^53 }
    19: special := 4890909195324358656;             { 2^63 }
    20: special := -4332462841530417152;            { -2^63 }
  else
    special := 4895412794951729152;                 { 2^64 }
  end;
end;

procedure fcmpCase(const pred: string; const a, b, p: TVal; fast: boolean);
var r: TVal;
begin
  r.l := LLVMBuildFCmp(bld, fcmpCode(pred), a.l, b.l, cn);
  r.p := irFCmp(pred, a.p, b.p, '');
  setFast(r.l, not irIsConst(r.p), fast);
  keep(r, p);
end;

procedure binCase(const op: string; const a, b, p: TVal; fast: boolean);
var r: TVal;
begin
  r := bin(op, a, b);
  setFast(r.l, not irIsConst(r.p), fast);
  keep(r, p);
end;

procedure fnegCase(const a, p: TVal; fast: boolean);
var r: TVal;
begin
  r.l := LLVMBuildFNeg(bld, a.l, cn);
  r.p := irFNeg(a.p, '');
  setFast(r.l, not irIsConst(r.p), fast);
  keep(r, p);
end;

procedure checkFloat;
var
  k, i, j, f: longint;
  params: TTList;
  p, x, y: TVal;
  fast: boolean;
begin
  for f := 0 to 1 do
  begin
    fast := f = 1;
    startModule('floating point, fast-math ' + intToStr(f));
    irSetFastMath(fast);
    three(params, tPtr, tDouble, tDouble);
    beginFunction('f', false, tVoid, params);
    p := arg(0);
    x := arg(1);
    y := arg(2);
    for i := 0 to numSpecials - 1 do
    begin
      mark(p);
      fnegCase(vBits(special(i)), p, fast);
      for j := 0 to numSpecials - 1 do
      begin
        mark(p);
        for k := 0 to high(irFPOps) do
          binCase(irFPOps[k], vBits(special(i)), vBits(special(j)), p, fast);
        for k := 0 to high(irFCmpPreds) do
          fcmpCase(irFCmpPreds[k], vBits(special(i)), vBits(special(j)), p, fast);
      end;
      for k := 0 to high(irFPOps) do
      begin
        binCase(irFPOps[k], x, vBits(special(i)), p, fast);
        binCase(irFPOps[k], vBits(special(i)), y, p, fast);
      end;
      fcmpCase('olt', x, vBits(special(i)), p, fast);
    end;
    for k := 0 to high(irFPOps) do
      binCase(irFPOps[k], x, y, p, fast);
    for k := 0 to high(irFCmpPreds) do
      fcmpCase(irFCmpPreds[k], x, y, p, fast);
    fnegCase(x, p, fast);
    endFunction;
    endModule;
    irSetFastMath(false);
  end;
end;

var
  seed: int64;

function random64: int64;
var
  i: longint;
  r: int64;
begin
  r := 0;
  for i := 1 to 4 do
  begin
    seed := (seed * 1103515245 + 12345) mod 2147483648;
    r := (r shl 16) or ((seed shr 12) and 65535);
  end;
  random64 := r;
end;

{ floats: their text (exact decimals, else the bits), arithmetic, and the
  casts between float and double }
procedure checkSingle;
var
  i, k, j, f: longint;
  params: TTList;
  p, x, y, a, b: TVal;
  fast: boolean;
  v, scale: double;
  bits: int64;
  px: ^int64;
begin
  for f := 0 to 1 do
  begin
    fast := f = 1;
    startModule('single, fast-math ' + intToStr(f));
    irSetFastMath(fast);
    three(params, tPtr, tDouble, tFloat);
    beginFunction('f', false, tVoid, params);
    p := arg(0);
    x := arg(1);
    y := arg(2);
    scale := 1.0;
    for k := 0 to 8 do
    begin
      for i := -3 to 40 do
      begin
        v := i / scale;
        a := vFloat(v);
        mark(p);
        keep(a, p);
        keep(vDoubleFP(v), p);
        keep(cast('fpext', a, tDouble), p);
        px := pointer(@v);
        keep(cast('fptrunc', vBits(px^), tFloat), p);
        fnegCase(a, p, fast);
        b := vFloat(i * scale);
        for j := 0 to high(irFPOps) do
          binCase(irFPOps[j], a, b, p, fast);
        for j := 0 to high(irFCmpPreds) do
          fcmpCase(irFCmpPreds[j], a, b, p, fast);
        keep(cast('sitofp', vInt(tInt(32), i), tFloat), p);
        keep(cast('uitofp', vInt(tInt(16), i + 3), tFloat), p);
      end;
      scale := scale * 10.0;
    end;
    seed := 20261203;
    for i := 1 to 400 do
    begin
      bits := random64;
      { exponents a float can hold }
      bits := (bits and 4503599627370495) or (int64(900 + i mod 200) shl 52);
      if i mod 2 = 0 then
        bits := bits or (-9223372036854775807 - 1);
      a := vBits(bits);
      mark(p);
      keep(cast('fptrunc', a, tFloat), p);
      keep(cast('fpext', cast('fptrunc', a, tFloat), tDouble), p);
    end;
    for j := 0 to high(irFPOps) do
    begin
      binCase(irFPOps[j], y, y, p, fast);
      binCase(irFPOps[j], y, vFloat(2.5), p, fast);
      binCase(irFPOps[j], vFloat(0.1), y, p, fast);
    end;
    for j := 0 to high(irFCmpPreds) do
      fcmpCase(irFCmpPreds[j], y, vFloat(1.5), p, fast);
    fnegCase(y, p, fast);
    keep(cast('fptrunc', x, tFloat), p);
    keep(cast('fpext', y, tDouble), p);
    keep(cast('fptosi', y, tInt(32)), p);
    endFunction;
    endModule;
    irSetFastMath(false);
  end;
end;

{ how LLVM writes a double constant, and how it computes with others than
  the edges: decimal fractions and random bit patterns }
procedure checkDoubleText;
var
  i, k, group: longint;
  params: TTList;
  p, a, b: TVal;
  x, scale: double;
  bits: int64;
  px: ^int64;
begin
  startModule('double constants: decimals');
  one(params, tPtr);
  beginFunction('f', false, tVoid, params);
  p := arg(0);
  scale := 1.0;
  for k := 0 to 24 do
  begin
    for i := -3 to 120 do
    begin
      x := i / scale;
      px := pointer(@x);
      keep(vBits(px^), p);
      x := i * scale;
      px := pointer(@x);
      keep(vBits(px^), p);
    end;
    scale := scale * 10.0;
  end;
  endFunction;
  endModule;
  seed := 20261201;
  for group := 0 to 7 do
  begin
    startModule('double constants: random bits ' + intToStr(group));
    one(params, tPtr);
    beginFunction('f', false, tVoid, params);
    p := arg(0);
    for i := 1 to 2000 do
    begin
      bits := random64;
      { every fourth one a small exponent, where results stay finite }
      if i mod 4 = 0 then
        bits := (bits and 4503599627370495) or (int64(1000 + i mod 48) shl 52);
      a := vBits(bits);
      keep(a, p);
      if i mod 4 = 0 then
      begin
        b := vBits((random64 and 4503599627370495) or (int64(1020 + i mod 7) shl 52));
        mark(p);
        for k := 0 to high(irFPOps) do
          keep(bin(irFPOps[k], a, b), p);
      end;
    end;
    endFunction;
    endModule;
  end;
end;

{ ===================================================================== }
{ Casts                                                                 }
{ ===================================================================== }

{ one cast of the table, from every kind of operand it takes }
procedure castCases(const op: string; const p: TVal; const ints: TVList;
                    const x: TVal; from: longint);
var
  i, wj, w: longint;
  s, d: TT;
begin
  w := width(from);
  s := tInt(w);
  if (op = 'trunc') or (op = 'zext') or (op = 'sext') then
  begin
    for wj := 0 to numWidths - 1 do
      if ((op = 'trunc') and (width(wj) < w)) or
         ((op <> 'trunc') and (width(wj) > w)) then
      begin
        d := tInt(width(wj));
        for i := 0 to ints.n - 1 do
        begin
          mark(p);
          keep(cast(op, ints.v[i], d), p);
        end;
        keep(cast(op, x, d), p);
        keep(cast(op, vPoison(s), d), p);
      end;
    { a cast to the type it has is none }
    if op <> 'trunc' then
      keep(cast(op, x, s), p);
  end
  else if (op = 'sitofp') or (op = 'uitofp') then
  begin
    { p3 converts ordinals of at most 64 bits to real }
    if w > 64 then
      exit;
    for i := 0 to ints.n - 1 do
    begin
      mark(p);
      keep(cast(op, ints.v[i], tDouble), p);
    end;
    keep(cast(op, x, tDouble), p);
    keep(cast(op, vPoison(s), tDouble), p);
  end
  else if op = 'bitcast' then
  begin
    { between reals and their bits }
    if w <> 64 then
      exit;
    for i := 0 to numSpecials - 1 do
    begin
      mark(p);
      keep(cast(op, vInt(s, special(i)), tDouble), p);
      keep(cast(op, vBits(special(i)), s), p);
      keep(cast(op, vBits(special(i)), tDouble), p);
    end;
    keep(cast(op, x, tDouble), p);
  end
  else if (op <> 'fptosi') and (op <> 'ptrtoint') and (op <> 'fpext') and
          (op <> 'fptrunc') then
    die('no cases for the cast ' + op);
end;

procedure checkIntCasts;
var
  wi, k: longint;
  s: TT;
  vals: TVList;
  params: TTList;
  p, x: TVal;
begin
  for wi := 0 to numWidths - 1 do
  begin
    startModule('integer casts from i' + intToStr(width(wi)));
    s := tInt(width(wi));
    two(params, tPtr, s);
    beginFunction('f', false, tVoid, params);
    p := arg(0);
    x := arg(1);
    edgeInts(s, vals);
    for k := 0 to high(irCastOps) do
      castCases(irCastOps[k], p, vals, x, wi);
    endFunction;
    endModule;
  end;
end;

{ the address of element k of an array at a constant base }
function constGep(const arr: TT; const base: TVal; k: longint): TVal;
var
  r, zero, index: TVal;
  idx: TRefs;
begin
  zero := vInt(tInt(64), 0);
  index := vInt(tInt(64), k);
  idx[0] := zero.l;
  idx[1] := index.l;
  r.l := LLVMBuildGEPWithNoWrapFlags(bld, arr.l, base.l, idx[0], 2, cn, gepInBounds);
  r.p := irGEP2(arr.p, base.p, zero.p, index.p, '');
  constGep := r;
end;

{ fptosi and ptrtoint, whose operands are not integers }
procedure checkFloatAndPointerCasts;
var
  i, wj, k: longint;
  params: TTList;
  p, x, q, g, h, a, fnValue: TVal;
  d, arr: TT;
  bases: TVList;
  r: double;
  px: ^int64;
begin
  startModule('casts from double and ptr');
  g := newGlobal('g', lkExternal, tInt(32), vInt(tInt(32), 1), false, false, false, 4);
  h := newGlobal('with space', lkExternal, tInt(32), vInt(tInt(32), 1), false, false,
                 false, 4);
  three(params, tPtr, tDouble, tPtr);
  beginFunction('f', false, tVoid, params);
  p := arg(0);
  x := arg(1);
  q := arg(2);
  for wj := 1 to 4 do
  begin
    d := tInt(width(wj));
    for i := 0 to numSpecials - 1 do
    begin
      mark(p);
      keep(cast('fptosi', vBits(special(i)), d), p);
    end;
    { around the ends of the type, where the result becomes poison }
    r := 1.0;
    for k := 2 to width(wj) do
      r := r * 2.0;
    for i := -3 to 3 do
    begin
      mark(p);
      px := pointer(@r);
      keep(cast('fptosi', vBits(px^ + i), d), p);
      keep(cast('fptosi', vBits((px^ + i) or (-9223372036854775807 - 1)), d), p);
    end;
    for i := -20 to 20 do
    begin
      r := i * 0.25;
      px := pointer(@r);
      keep(cast('fptosi', vBits(px^), d), p);
    end;
    keep(cast('fptosi', x, d), p);
  end;
  d := tInt(64);
  mark(p);
  keep(cast('ptrtoint', vNull, d), p);
  keep(cast('ptrtoint', g, d), p);
  keep(cast('ptrtoint', h, d), p);
  keep(cast('ptrtoint', q, d), p);
  keep(cast('ptrtoint', vIntToPtr(5), d), p);
  keep(cast('ptrtoint', vIntToPtr(-1), d), p);
  { of constant addresses within an array: from a global, null and an
    integer, at offsets zero and not }
  arr := tArray(10, tInt(32));
  a := newGlobal('a', lkExternal, arr, vZero(arr), false, false, false, 16);
  bases.n := 0;
  vAdd(bases, a);
  vAdd(bases, vNull);
  vAdd(bases, vIntToPtr(64));
  for i := 0 to bases.n - 1 do
    for k := 0 to 2 do
    begin
      mark(p);
      keep(cast('ptrtoint', constGep(arr, bases.v[i], k * k), d), p);
      keep(cast('ptrtoint', constGep(arr, bases.v[i], k * k), tInt(32)), p);
    end;
  { and of a function's }
  mark(p);
  fnValue.l := lfn;
  fnValue.p := irFuncRef(pfn);
  keep(cast('ptrtoint', fnValue, d), p);
  keep(vIntToPtr(0), p);
  keep(vIntToPtr(-1), p);
  endFunction;
  endModule;
end;

{ ===================================================================== }
{ Select, aggregates, addresses                                         }
{ ===================================================================== }

procedure selectCase(const c, a, b, p: TVal);
var r: TVal;
begin
  r.l := LLVMBuildSelect(bld, c.l, a.l, b.l, cn);
  r.p := irSelect(c.p, a.p, b.p, '');
  keep(r, p);
end;

procedure checkSelect;
var
  i, j, k: longint;
  params: TTList;
  p, c, x, poison: TVal;
  i32: TT;
  conds, vals: TVList;
begin
  startModule('select');
  i32 := tInt(32);
  three(params, tPtr, tInt(1), i32);
  beginFunction('f', false, tVoid, params);
  p := arg(0);
  c := arg(1);
  x := arg(2);
  conds.n := 0;
  vAdd(conds, vBool(false));
  vAdd(conds, vBool(true));
  vAdd(conds, vPoison(tInt(1)));
  vAdd(conds, c);
  vals.n := 0;
  vAdd(vals, vInt(i32, 4));
  vAdd(vals, vInt(i32, 9));
  vAdd(vals, vPoison(i32));
  vAdd(vals, x);
  for i := 0 to conds.n - 1 do
    for j := 0 to vals.n - 1 do
      for k := 0 to vals.n - 1 do
      begin
        mark(p);
        selectCase(conds.v[i], vals.v[j], vals.v[k], p);
      end;
  endFunction;
  endModule;
end;

procedure extractCase(const agg: TVal; idx: longint; const t: TT; const p: TVal);
var r: TVal;
begin
  mark(p);
  r.l := LLVMBuildExtractValue(bld, agg.l, idx, cn);
  r.p := irExtract(agg.p, idx, t.p, '');
  keep(r, p);
end;

function insertCase(const agg, v: TVal; idx: longint; const p: TVal): TVal;
var r: TVal;
begin
  mark(p);
  r.l := LLVMBuildInsertValue(bld, agg.l, v.l, idx, cn);
  r.p := irInsert(agg.p, v.p, idx, '');
  keep(r, p);
  insertCase := r;
end;

procedure checkAggregates;
var
  params, f, nf: TTList;
  i8, i32, arr, st, named, other, nested, strArr: TT;
  e, es, en: TVList;
  p, x, v, a, s, n, chain: TVal;
  i, j: longint;
  all, name: string;

  procedure global(const base: string; const t: TT; const init: TVal);
  var g: TVal;
  begin
    g := newGlobal(base, lkPrivate, t, init, true, true, false, 1);
  end;

begin
  startModule('constant aggregates');
  i8 := tInt(8);
  i32 := tInt(32);
  arr := tArray(3, i32);
  two(f, i32, tDouble);
  st := tStruct(f);
  three(nf, i8, arr, tPtr);
  named := tNamed('rec', nf);
  { the same name again: rec.0 }
  one(nf, i32);
  other := tNamed('rec', nf);
  two(nf, other, named);
  nested := tNamed('outer', nf);
  strArr := tArray(2, st);

  { arrays: plain, all zero, all undef, mixed, empty }
  e.n := 0;
  vAdd(e, vInt(i32, 1));
  vAdd(e, vInt(i32, -2));
  vAdd(e, vInt(i32, 3));
  a := vArray(arr, i32, e);
  global('a', arr, a);
  e.n := 0;
  for i := 0 to 2 do
    vAdd(e, vInt(i32, 0));
  global('a', arr, vArray(arr, i32, e));
  e.n := 0;
  for i := 0 to 2 do
    vAdd(e, vUndef(i32));
  global('a', arr, vArray(arr, i32, e));
  e.n := 0;
  for i := 0 to 2 do
    vAdd(e, vPoison(i32));
  global('a', arr, vArray(arr, i32, e));
  e.n := 0;
  vAdd(e, vUndef(i32));
  vAdd(e, vInt(i32, 0));
  vAdd(e, vPoison(i32));
  global('a', arr, vArray(arr, i32, e));
  e.n := 0;
  global('a', tArray(0, i32), vArray(tArray(0, i32), i32, e));

  { structs, named ones too }
  es.n := 0;
  vAdd(es, vInt(i32, 7));
  vAdd(es, vBits(special(6)));
  s := vStruct(st, es);
  global('s', st, s);
  es.n := 0;
  vAdd(es, vInt(i32, 0));
  vAdd(es, vBits(0));
  global('s', st, vStruct(st, es));
  es.n := 0;
  vAdd(es, vInt(i32, 0));
  vAdd(es, vBits(special(1)));       { -0.0 is not zero }
  global('s', st, vStruct(st, es));
  es.n := 0;
  vAdd(es, vInt(i8, 65));
  vAdd(es, a);
  vAdd(es, vNull);
  n := vStruct(named, es);
  global('n', named, n);
  en.n := 0;
  e.n := 0;
  vAdd(e, vInt(i32, 5));
  vAdd(en, vStruct(other, e));
  vAdd(en, n);
  global('o', nested, vStruct(nested, en));
  e.n := 0;
  vAdd(e, s);
  vAdd(e, vZero(st));
  global('sa', strArr, vArray(strArr, st, e));
  global('z', nested, vZero(nested));
  global('u', st, vUndef(st));

  { i8 arrays print as strings; every byte, and long ones }
  all := '';
  for i := 0 to 255 do
    all := all + chr(i);
  global('.str', tArray(256, i8), vBytes(all));
  all := '';
  for i := 1 to 700 do
    all := all + chr(32 + i mod 96);
  global('.str', tArray(700, i8), vBytes(all));
  global('.str', tArray(3, i8), vBytes(#0#0#0));
  global('.str', tArray(1, i8), vBytes('@'));
  { a long aggregate that is not a string }
  e.n := 0;
  for i := 0 to 59 do
    vAdd(e, vInt(i32, 1000000 + i));
  global('long', tArray(60, i32), vArray(tArray(60, i32), i32, e));
  { an array of strings, each too long to be kept inline }
  e.n := 0;
  vAdd(e, vBytes(all));
  vAdd(e, vBytes(all));
  global('strs', tArray(2, tArray(700, i8)),
         vArray(tArray(2, tArray(700, i8)), tArray(700, i8), e));

  { names that need quoting, collide, or are empty }
  for i := 0 to 2 do
    global('pas.unit$name', i32, vInt(i32, i));
  global('with space', i32, vInt(i32, 1));
  global('1digit', i32, vInt(i32, 1));
  global('quo"te\back', i32, vInt(i32, 1));
  global('', i32, vInt(i32, 1));
  global('', i32, vInt(i32, 2));
  a := newGlobal('decl', lkExternal, i32, vInt(i32, 0), false, false, true, 4);
  a := newGlobal('var', lkInternal, i32, vInt(i32, 0), false, false, false, 8);
  endModule;

  startModule('extractvalue and insertvalue');
  i8 := tInt(8);
  i32 := tInt(32);
  arr := tArray(3, i32);
  two(f, i32, arr);
  st := tStruct(f);
  two(params, tPtr, st);
  beginFunction('f', false, tVoid, params);
  p := arg(0);
  x := arg(1);
  e.n := 0;
  vAdd(e, vInt(i32, 1));
  vAdd(e, vInt(i32, 2));
  vAdd(e, vInt(i32, 3));
  a := vArray(arr, i32, e);
  es.n := 0;
  vAdd(es, vInt(i32, 9));
  vAdd(es, a);
  s := vStruct(st, es);
  extractCase(s, 0, i32, p);
  extractCase(s, 1, arr, p);
  extractCase(vZero(st), 1, arr, p);
  extractCase(vUndef(st), 0, i32, p);
  extractCase(vUndef(st), 1, arr, p);
  extractCase(a, 2, i32, p);
  extractCase(vZero(arr), 0, i32, p);
  extractCase(x, 0, i32, p);
  extractCase(x, 1, arr, p);
  v := insertCase(s, vInt(i32, 0), 0, p);
  v := insertCase(v, vZero(arr), 1, p);          { all zero again }
  v := insertCase(vUndef(st), a, 1, p);
  v := insertCase(v, vInt(i32, 3), 0, p);
  chain := insertCase(vZero(arr), vInt(i32, 5), 2, p);
  chain := insertCase(chain, vInt(i32, 4), 1, p);
  chain := insertCase(vUndef(arr), vUndef(i32), 0, p);
  v := insertCase(x, vInt(i32, 1), 0, p);
  v := insertCase(v, a, 1, p);
  v := insertCase(s, v, 0, p);
  endFunction;
  endModule;
end;

procedure gepCase(const src: TT; const base, i0: TVal; const i1: TVal; two_: boolean;
                  inbounds, nuw: boolean; const p: TVal);
var
  r: TVal;
  idx: TRefs;
  flags: longint;
begin
  mark(p);
  idx[0] := i0.l;
  idx[1] := i1.l;
  flags := 0;
  if inbounds then
    flags := flags or gepInBounds;
  if nuw then
    flags := flags or gepNUW;
  if two_ then
  begin
    r.l := LLVMBuildGEPWithNoWrapFlags(bld, src.l, base.l, idx[0], 2, cn, flags);
    r.p := irGEP2(src.p, base.p, i0.p, i1.p, '', nuw);
  end
  else
  begin
    r.l := LLVMBuildGEPWithNoWrapFlags(bld, src.l, base.l, idx[0], 1, cn, flags);
    r.p := irGEP1(src.p, base.p, i0.p, inbounds, '', nuw);
  end;
  keep(r, p);
end;

procedure structGepCase(const st: TT; const base: TVal; field: longint; const p: TVal);
var r: TVal;
begin
  mark(p);
  r.l := LLVMBuildStructGEP2(bld, st.l, base.l, field, cn);
  r.p := irStructGEP(st.p, base.p, field, '');
  keep(r, p);
end;

procedure checkAddresses;
var
  params, f: TTList;
  i8, i32, i64, arr, st: TT;
  g, p, q, n: TVal;
  bases, idx: TVList;
  i, j, k, fl: longint;
begin
  startModule('getelementptr');
  i8 := tInt(8);
  i32 := tInt(32);
  i64 := tInt(64);
  arr := tArray(10, i32);
  three(f, i32, arr, i64);
  st := tNamed('rec', f);
  g := newGlobal('g', lkExternal, st, vZero(st), false, false, false, 8);
  three(params, tPtr, tPtr, i64);
  beginFunction('f', false, tVoid, params);
  p := arg(0);
  q := arg(1);
  n := arg(2);
  bases.n := 0;
  vAdd(bases, g);
  vAdd(bases, vNull);
  vAdd(bases, vIntToPtr(64));
  vAdd(bases, q);
  idx.n := 0;
  vAdd(idx, vInt(i64, 0));
  vAdd(idx, vInt(i64, 1));
  vAdd(idx, vInt(i64, -1));
  vAdd(idx, vInt(i64, 100));
  vAdd(idx, n);
  for i := 0 to bases.n - 1 do
  begin
    for j := 0 to idx.n - 1 do
      for fl := 0 to 3 do
      begin
        { p3 sets nuw only with inbounds }
        if fl <> 2 then
        begin
          gepCase(i8, bases.v[i], idx.v[j], idx.v[j], false, (fl and 1) <> 0,
                  (fl and 2) <> 0, p);
          gepCase(st, bases.v[i], idx.v[j], idx.v[j], false, (fl and 1) <> 0,
                  (fl and 2) <> 0, p);
        end;
        if (fl and 1) <> 0 then
          for k := 0 to idx.n - 1 do
            gepCase(arr, bases.v[i], idx.v[j], idx.v[k], true, true, (fl and 2) <> 0, p);
      end;
    for k := 0 to 2 do
      structGepCase(st, bases.v[i], k, p);
  end;
  { a constant address as an operand of another }
  gepCase(i8, vIntToPtr(0), vInt(i64, 8), vInt(i64, 0), false, true, false, p);
  endFunction;
  endModule;
end;

{ ===================================================================== }
{ Data layout                                                           }
{ ===================================================================== }

const
  maxTypes = 400;

var
  corpus: array[0..maxTypes - 1] of TT;
  numTypes: longint;

procedure addType(const t: TT);
begin
  if numTypes = maxTypes then
    die('the type corpus is full');
  corpus[numTypes] := t;
  numTypes := numTypes + 1;
end;

{ every kind of type, alone and inside others }
procedure buildTypes;
const
  numBase = 14;
var
  base: array[0..numBase - 1] of TT;
  i, j, n, k: longint;
  f: TTList;

  function lanes(k: longint): longint;
  begin
    case k of
      0: lanes := 1;
      1: lanes := 2;
      2: lanes := 3;
      3: lanes := 4;
      4: lanes := 5;
      5: lanes := 7;
      6: lanes := 8;
      7: lanes := 9;
      8: lanes := 16;
      9: lanes := 17;
      10: lanes := 32;
      11: lanes := 33;
    else
      lanes := 64;
    end;
  end;

begin
  numTypes := 0;
  base[0] := tInt(1);
  base[1] := tInt(8);
  base[2] := tInt(16);
  base[3] := tInt(32);
  base[4] := tInt(64);
  base[5] := tInt(128);
  base[6] := tInt(256);
  base[7] := tDouble;
  base[8] := tPtr;
  base[9] := tArray(3, tInt(8));
  base[10] := tArray(5, tInt(1));
  base[11] := tInt(24);
  base[12] := tInt(40);
  base[13] := tArray(0, tInt(32));
  for i := 0 to numBase - 1 do
    addType(base[i]);
  for i := 0 to numBase - 1 do
  begin
    addType(tArray(7, base[i]));
    one(f, base[i]);
    addType(tStruct(f));
  end;
  { each against a byte on either side: where padding goes }
  for i := 0 to numBase - 1 do
  begin
    three(f, tInt(8), base[i], tInt(8));
    addType(tStruct(f));
    j := (i * 5 + 3) mod numBase;
    two(f, base[i], base[j]);
    addType(tNamed('t', f));
    n := numTypes - 1;
    three(f, tInt(1), corpus[n], base[(i + 1) mod numBase]);
    addType(tStruct(f));
    addType(tArray(3, corpus[n]));
  end;
  f.n := 0;
  addType(tStruct(f));
  { the vectors p3 makes: of its lane types, 1 to 64 lanes (and i1, the
    result of comparing them) }
  for k := 0 to 12 do
  begin
    n := lanes(k);
    addType(tVector(n, tInt(1)));
    addType(tVector(n, tInt(8)));
    addType(tVector(n, tInt(16)));
    addType(tVector(n, tInt(32)));
    addType(tVector(n, tInt(64)));
    addType(tVector(n, tDouble));
    if k mod 3 = 0 then
    begin
      two(f, tInt(8), corpus[numTypes - 1]);
      addType(tStruct(f));
    end;
  end;
end;

function cstring_(p: pchar): string;
begin
  cstring_ := cstring(p);
  LLVMDisposeMessage(p);
end;

function typeText(const t: TT): string;
begin
  typeText := cstring_(LLVMPrintTypeToString(t.l));
end;

procedure number(const what: string; const t: TT; llvmValue, pcirValue: int64;
                 var bad: longint);
begin
  if llvmValue = pcirValue then
    exit;
  bad := bad + 1;
  failures := failures + 1;
  if bad <= 12 then
    say('DIFF ' + section + ': ' + what + ' of ' + typeText(t) +
        ': LLVM ' + intToStr(llvmValue) + ', pcir ' + intToStr(pcirValue));
end;

procedure checkLayoutNumbers;
var
  td: pointer;
  i, k, bad: longint;
  t: TT;
  b: string;
begin
  startModule('layout ' + tripleText);
  td := LLVMCreateTargetData(cs(b, layoutText));
  buildTypes;
  bad := 0;
  for i := 0 to numTypes - 1 do
  begin
    t := corpus[i];
    number('size', t, LLVMABISizeOfType(td, t.l), t.p^.size, bad);
    number('alignment', t, LLVMABIAlignmentOfType(td, t.l), t.p^.align, bad);
    number('preferred alignment', t, LLVMPreferredAlignmentOfType(td, t.l),
           t.p^.prefAlign, bad);
    if t.p^.kind = ikStruct then
      for k := 0 to t.p^.fields.count - 1 do
        number('offset of field ' + intToStr(k), t,
               LLVMOffsetOfElement(td, t.l, k), irFieldOffset(t.p, k), bad);
    caseCount := caseCount + 1;
  end;
  if bad > 12 then
    say('    ... ' + intToStr(bad) + ' differences in all');
  LLVMDisposeTargetData(td);
  sections := sections + 1;
  LLVMDisposeBuilder(bld);
  LLVMDisposeModule(lm);
  LLVMContextDispose(ctx);
end;

{ The memory instructions of every type: the alignments IRBuilder gives
  them from the module's layout, and the temporaries p3 puts at the start
  of the entry block. }
procedure checkMemory;
var
  i, n: longint;
  t: TT;
  params: TTList;
  p, q, count, v, w, slot: TVal;
  first, tb: pointer;
  nm: string;

  { an instruction at the start of the entry block, as pcir's
    irCreateTemp: a builder of its own there }
  function temp(const ty: TT; const name: string): TVal;
  var
    r: TVal;
    b: string;
  begin
    first := LLVMGetFirstInstruction(lblock);
    LLVMPositionBuilderBefore(tb, first);
    r.l := LLVMBuildAlloca(tb, ty.l, cs(b, name));
    r.p := irCreateTemp(ty.p, name);
    temp := r;
  end;

  function tempInit(const ty: TT; const name: string; const init: TVal): TVal;
  var
    r: TVal;
    b: string;
    s: pointer;
  begin
    first := LLVMGetFirstInstruction(lblock);
    LLVMPositionBuilderBefore(tb, first);
    r.l := LLVMBuildAlloca(tb, ty.l, cs(b, name));
    s := LLVMBuildStore(tb, init.l, r.l);
    r.p := irCreateTempInit(ty.p, name, init.p);
    tempInit := r;
  end;

begin
  startModule('memory ' + tripleText);
  tb := LLVMCreateBuilderInContext(ctx);
  buildTypes;
  three(params, tPtr, tPtr, tInt(64));
  beginFunction('f', false, tVoid, params);
  p := arg(0);
  q := arg(1);
  count := arg(2);
  { something for the temporaries to go in front of }
  mark(p);
  for i := 0 to numTypes - 1 do
  begin
    t := corpus[i];
    v.l := LLVMBuildLoad2(bld, t.l, q.l, cn);
    v.p := irLoad(t.p, q.p, '');
    keep(v, p);
    w.l := LLVMBuildAlloca(bld, t.l, cn);
    w.p := irAlloca(t.p, '');
    keep(w, p);
    w.l := LLVMBuildAlloca(bld, t.l, cn);
    LLVMSetAlignment(w.l, 32);
    w.p := irAllocaAlign(t.p, 32, '');
    keep(w, p);
    w.l := LLVMBuildArrayAlloca(bld, t.l, count.l, cn);
    w.p := irDynAlloca(t.p, count.p, '');
    keep(w, p);
    slot := temp(t, 'tmp');
    keep(v, slot);
    first := LLVMBuildStore(bld, v.l, q.l);
    LLVMSetVolatile(first, 1);
    irStoreVolatile(v.p, q.p);
    n := 1 shl (i mod 5);
    w.l := LLVMBuildLoad2(bld, t.l, q.l, cn);
    LLVMSetAlignment(w.l, n);
    w.p := irLoadAlign(t.p, q.p, n, '');
    first := LLVMBuildStore(bld, w.l, q.l);
    LLVMSetAlignment(first, n);
    irStoreAlign(w.p, q.p, n);
  end;
  slot := tempInit(tInt(8), 'char.tmp', vInt(tInt(8), 0));
  keep(slot, p);
  slot := tempInit(tInt(1), 'flag.tmp', vBool(true));
  keep(slot, p);
  endFunction;
  LLVMDisposeBuilder(tb);
  endModule;

  { two temporaries from one builder: the first stays first
    (irSinkTempInit) }
  startModule('temporaries ' + tripleText);
  tb := LLVMCreateBuilderInContext(ctx);
  one(params, tPtr);
  beginFunction('f', false, tVoid, params);
  p := arg(0);
  mark(p);
  slot := tempInit(tInt(64), 'older', vInt(tInt(64), 1));
  first := LLVMGetFirstInstruction(lblock);
  LLVMPositionBuilderBefore(tb, first);
  v.l := LLVMBuildAlloca(tb, tInt(32).l, cs(nm, 'one'));
  first := LLVMBuildStore(tb, vInt(tInt(32), 2).l, v.l);
  w.l := LLVMBuildAlloca(tb, tInt(16).l, cs(nm, 'two'));
  first := LLVMBuildStore(tb, vInt(tInt(16), 3).l, w.l);
  v.p := irCreateTempInit(tInt(32).p, 'one', vInt(tInt(32), 2).p);
  w.p := irCreateTempInit(tInt(16).p, 'two', vInt(tInt(16), 3).p);
  irSinkTempInit;
  keep(slot, p);
  keep(v, p);
  keep(w, p);
  endFunction;
  LLVMDisposeBuilder(tb);
  endModule;
end;

{ ===================================================================== }
{ Names, calls and control flow                                         }
{ ===================================================================== }

type
  TBlock = record
    l: pointer;
    p: PIRBlock;
  end;

function newBlock(const name: string): TBlock;
var
  r: TBlock;
  b: string;
begin
  r.l := LLVMAppendBasicBlockInContext(ctx, lfn, cs(b, name));
  r.p := irNewBlock(name);
  newBlock := r;
end;

procedure setBlock(const b: TBlock);
begin
  LLVMPositionBuilderAtEnd(bld, b.l);
  irSetInsertPoint(b.p);
  lblock := b.l;
  if irInsertBlock <> b.p then
    die('irInsertBlock is not the block that was set');
end;

procedure br(const dest: TBlock);
begin
  LLVMBuildBr(bld, dest.l);
  irBr(dest.p);
end;

{ attaches the metadata !name, a tuple of ops, on the LLVM side }
procedure attach(inst: pointer; const name: string; var ops: pointer; n: longint);
var
  b: string;
  kind: longint;
begin
  kind := LLVMGetMDKindIDInContext(ctx, cs(b, name), length(name));
  LLVMSetMetadata(inst, kind,
                  LLVMMetadataAsValue(ctx, LLVMMDNodeInContext2(ctx, ops, n)));
end;

{ unlikely: with the weights CodeGen.cpp gives a failing check's branch }
procedure condBr(const c: TVal; const t, f: TBlock; unlikely: boolean);
var
  inst: pointer;
  ops: TRefs;
  b: string;
begin
  inst := LLVMBuildCondBr(bld, c.l, t.l, f.l);
  if unlikely then
  begin
    ops[0] := LLVMMDStringInContext2(ctx, cs(b, 'branch_weights'), 14);
    ops[1] := LLVMValueAsMetadata(LLVMConstInt(LLVMIntTypeInContext(ctx, 32), 1, 0));
    ops[2] := LLVMValueAsMetadata(LLVMConstInt(LLVMIntTypeInContext(ctx, 32), 1048575, 0));
    attach(inst, 'prof', ops[0], 3);
  end;
  irCondBr(c.p, t.p, f.p, unlikely);
end;

procedure checkControlFlow;
var
  params, none: TTList;
  i32, i64: TT;
  entry, a, b, c, d, e, loop, done, dead: TBlock;
  p, flag, n, sum, v, x: TVal;
  lsw, lphi: pointer;
  psw, pphi: PIRInst;
  vals, blocks: TRefs;
  i: longint;
  name: string;
begin
  startModule('control flow');
  i32 := tInt(32);
  i64 := tInt(64);
  three(params, tPtr, tInt(1), i32);
  beginFunction('f', true, tVoid, params);
  p := arg(0);
  flag := arg(1);
  n := arg(2);
  entry.l := lblock;
  entry.p := irInsertBlock;
  a := newBlock('if.then');
  b := newBlock('if.else');
  c := newBlock('if.then');
  loop := newBlock('loop');
  d := newBlock('case');
  done := newBlock('exit');
  dead := newBlock('dead');
  e := newBlock('a name');
  condBr(flag, a, b, true);
  setBlock(a);
  br(loop);
  setBlock(b);
  condBr(flag, c, c, false);
  setBlock(c);
  br(loop);
  setBlock(loop);
  lphi := LLVMBuildPhi(bld, i32.l, cs(name, 'i'));
  sum.l := lphi;
  sum.p := irPhi(i32.p, 'i', pphi);
  v := binNsw('add', sum, n);
  vals[0] := vInt(i32, 0).l;
  vals[1] := vInt(i32, 1).l;
  vals[2] := v.l;
  blocks[0] := a.l;
  blocks[1] := c.l;
  blocks[2] := loop.l;
  LLVMAddIncoming(lphi, vals[0], blocks[0], 3);
  irAddIncoming(pphi, vInt(i32, 0).p, a.p);
  irAddIncoming(pphi, vInt(i32, 1).p, c.p);
  irAddIncoming(pphi, v.p, loop.p);
  x := icmp('slt', v, n);
  condBr(x, loop, d, true);
  setBlock(d);
  lsw := LLVMBuildSwitch(bld, n.l, done.l, 4);
  psw := irSwitch(n.p, done.p);
  { several cases to one block, and a later branch to it }
  for i := 0 to 3 do
  begin
    if i = 2 then
    begin
      LLVMAddCase(lsw, vInt(i32, i).l, e.l);
      irAddCase(psw, vInt(i32, i).p, e.p);
    end
    else
    begin
      LLVMAddCase(lsw, vInt(i32, i).l, done.l);
      irAddCase(psw, vInt(i32, i).p, done.p);
    end;
  end;
  setBlock(e);
  br(done);
  setBlock(done);
  LLVMBuildRetVoid(bld);
  irRetVoid;
  setBlock(dead);
  LLVMBuildUnreachable(bld);
  irUnreachable;

  { value names that collide with each other, with blocks and with the
    arguments, and ones that need quotes }
  two(params, tPtr, i32);
  beginFunction('f', true, i32, params);
  p := arg(0);
  n := arg(1);
  b := newBlock('x');
  br(b);
  setBlock(b);
  for i := 0 to 11 do
  begin
    case i mod 4 of
      0: name := 'x';
      1: name := 'x1';
      2: name := 'p0';
    else
      name := 'two words';
    end;
    nul := name + #0;
    v.l := LLVMBuildBinOp(bld, binOpcode('add'), n.l, n.l, @nul[1]);
    v.p := irBin('add', n.p, n.p, name);
    keep(v, p);
    v.l := LLVMBuildBinOp(bld, binOpcode('mul'), n.l, n.l, cn);
    v.p := irBin('mul', n.p, n.p, '');
    keep(v, p);
  end;
  LLVMBuildRet(bld, v.l);
  irRet(v.p);
  endModule;
end;

procedure checkCalls;
var
  params, none, f: TTList;
  i32, i64, pair: TT;
  ft, vt, callee, vdecl, voidDecl, mydecl: pointer;
  pdecl, pvar, pvoid: PIRFunc;
  p, q, n, v, r: TVal;
  args: TRefs;
  pargs: TBuf;
  list: TPtrList;
  b, vparams: string;
  kind: longint;
begin
  startModule('calls');
  i32 := tInt(32);
  i64 := tInt(64);
  two(f, i32, tPtr);
  pair := tStruct(f);
  two(params, i32, tPtr);
  ft := fnType(pair, params, false);
  mydecl := LLVMAddFunction(lm, cs(b, 'ext'), ft);
  listInit(list);
  listAdd(list, i32.p);
  listAdd(list, irPtrT);
  pdecl := irDeclareFunction('ext', pair.p, list, '', '');
  { attributes taken away again: LLVM's 'ext' never had any }
  irSetArgAttrs(pdecl, 1, 'align 8');
  if (irArgAttrs(pdecl, 0) <> '') or (irArgAttrs(pdecl, 1) <> 'align 8') then
    die('irArgAttrs');
  irClearArgAttrs(pdecl, 1);
  if irArgAttrs(pdecl, 1) <> '' then
    die('irClearArgAttrs');
  one(params, tPtr);
  vt := fnType(i32, params, true);
  vdecl := LLVMAddFunction(lm, cs(b, 'printf'), vt);
  listClear(list);
  listAdd(list, irPtrT);
  vparams := irVarArgParams(list);
  pvar := irDeclareFunction('printf', i32.p, list, '', vparams);
  none.n := 0;
  voidDecl := LLVMAddFunction(lm, cs(b, 'with space'), fnType(tVoid, none, false));
  kind := LLVMGetEnumAttributeKindForName(cs(b, 'nounwind'), 8);
  LLVMAddAttributeAtIndex(voidDecl, -1, LLVMCreateEnumAttribute(ctx, kind, 0));
  listClear(list);
  pvoid := irDeclareFunction('with space', irVoidT, list, 'nounwind', '');
  if (irFindFunction('ext') <> pdecl) or (irFindFunction('nothing') <> nil) then
    die('irFindFunction');

  two(params, tPtr, i32);
  beginFunction('f', false, tVoid, params);
  p := arg(0);
  n := arg(1);
  { direct }
  args[0] := n.l;
  args[1] := p.l;
  bufInit(pargs);
  irArgsAdd(pargs, n.p);
  irArgsAdd(pargs, p.p);
  r.l := LLVMBuildCall2(bld, ft, mydecl, args[0], 2, cs(b, 'call'));
  r.p := irCall(pdecl, pargs, 'call');
  keep(r, p);
  r.l := LLVMBuildCall2(bld, ft, mydecl, args[0], 2, cn);
  r.p := irCall(pdecl, pargs, '');
  keep(r, p);
  { through a pointer, which may be one called already }
  r.l := LLVMBuildCall2(bld, ft, p.l, args[0], 2, cn);
  r.p := irCallPtr(pair.p, p.p, pargs, '');
  keep(r, p);
  { variadic }
  args[0] := p.l;
  args[1] := n.l;
  bufClear(pargs);
  irArgsAdd(pargs, p.p);
  irArgsAdd(pargs, n.p);
  r.l := LLVMBuildCall2(bld, vt, vdecl, args[0], 2, cn);
  r.p := irCallVarArg(i32.p, vparams, irFuncRef(pvar), pargs, '');
  keep(r, p);
  { with another type than the function's (a C name declared twice) }
  r.l := LLVMBuildCall2(bld, vt, mydecl, args[0], 2, cn);
  r.p := irCallVarArg(i32.p, vparams, irFuncRef(pdecl), pargs, '');
  keep(r, p);
  { arguments with attributes }
  args[0] := n.l;
  args[1] := p.l;
  bufClear(pargs);
  irArgsAdd(pargs, n.p);
  irArgsAddAttr(pargs, p.p, 'align 8');
  r.l := LLVMBuildCall2(bld, ft, mydecl, args[0], 2, cn);
  kind := LLVMGetEnumAttributeKindForName(cs(b, 'align'), 5);
  LLVMAddCallSiteAttribute(r.l, 2, LLVMCreateEnumAttribute(ctx, kind, 8));
  r.p := irCall(pdecl, pargs, '');
  keep(r, p);
  { no result }
  bufClear(pargs);
  LLVMBuildCall2(bld, fnType(tVoid, none, false), voidDecl, args[0], 0, cn);
  r.p := irCall(pvoid, pargs, 'ignored');
  { a function as a value }
  r.l := vdecl;
  r.p := irFuncRef(pvar);
  keep(r, p);
  endFunction;
  bufFree(pargs);
  listFree(list);
  endModule;
end;

{ dso_local: what hidden visibility means, and it stays (the C API has no
  other way to set it) }
procedure llvmDSOLocal(g: pointer);
begin
  LLVMSetVisibility(g, 1);
  LLVMSetVisibility(g, 0);
end;

procedure addFnAttr(f: pointer; const name: string);
var
  kind: longint;
  b: string;
begin
  kind := LLVMGetEnumAttributeKindForName(cs(b, name), length(name));
  LLVMAddAttributeAtIndex(f, -1, LLVMCreateEnumAttribute(ctx, kind, 0));
end;

{ asm blocks: the call, what it does to its function, and the module with one
  block that the driver gives to LLVM's assembler. }
procedure checkAsmBlocks;
const
  numTexts = 4;
var
  i32, dbl: TT;
  params: TTList;
  x, slot, sym: TVal;
  a: PIRAsm;
  blocks: array[0..numTexts - 1] of PIRAsm;
  box: PTVBox;
  ptrs, types: TPtrList;
  refs, elems: TRefs;
  i: longint;
  b, b2, feature: string;

  { text k: every kind of character, no operand (and in Intel's syntax), a
    second time (with an aligned stack), and with a symbol for x }
  function text(k: longint): string;
  begin
    if k = 1 then
      exit('nop');
    text := 'movl ${0}, %eax' + #10#9 + '.ascii "a\n$$~\""' + #10 + '${:private}L_${:uid}:' +
            #10#9 + 'movsd ${1}, %xmm0' + #1;
  end;

  { a call of text k, with the operands of refs and elems, on LLVM's side }
  procedure llvmCall(builder: pointer; k, n: longint);
  var
    ft, fn, call: pointer;
    t, c: string;
    tys: TRefs;
    j, kind: longint;
  begin
    c := '';
    for j := 0 to n - 1 do
    begin
      tys[j] := tPtr.l;
      if elems[j] = nil then
        c := c + 'i,'
      else
        c := c + '*m,';
    end;
    c := c + '~{rax},~{st(1)}';
    ft := LLVMFunctionType(LLVMVoidTypeInContext(ctx), tys[0], n, 0);
    t := text(k);
    fn := LLVMGetInlineAsm(ft, @t[1], length(t), @c[1], length(c), 1, ord(k = 2),
                            ord(k = 1), 0);
    call := LLVMBuildCall2(builder, ft, fn, refs[0], n, cn);
    kind := LLVMGetEnumAttributeKindForName(cs(b, 'elementtype'), 11);
    for j := 0 to n - 1 do
      if elems[j] <> nil then
        LLVMAddCallSiteAttribute(call, j + 1, LLVMCreateTypeAttribute(ctx, kind, elems[j]));
  end;

  procedure addAttr(const name: string);
  var
    kind: longint;
  begin
    kind := LLVMGetEnumAttributeKindForName(cs(b, name), length(name));
    LLVMAddAttributeAtIndex(lfn, -1, LLVMCreateEnumAttribute(ctx, kind, 0));
  end;

  { the module of block k, against LLVM's of the same }
  procedure checkModule(k, n: longint);
  var
    m, fn, bb, buf, read: pointer;
    ir: TBuf;
    msg, p1, p2: pchar;
    c, d: string;
    none: TRefs;
    j: longint;
  begin
    m := LLVMModuleCreateWithNameInContext(cs(c, 'asm'), ctx);
    LLVMSetDataLayout(m, cs(c, layoutText));
    LLVMSetTarget(m, cs(c, tripleText));
    fn := LLVMAddFunction(m, cs(c, 'asm'),
                          LLVMFunctionType(LLVMVoidTypeInContext(ctx), none[0], 0, 0));
    LLVMAddTargetDependentFunctionAttr(fn, cs(c, 'target-features'), cs(d, '+' + feature));
    bb := LLVMAppendBasicBlockInContext(ctx, fn, cn);
    LLVMPositionBuilderAtEnd(bld, bb);
    for j := 0 to n - 1 do
      if elems[j] <> nil then
        refs[j] := LLVMBuildAlloca(bld, elems[j], cs(c, 'a' + intToStr(j)))
      else
      begin
        refs[j] := LLVMAddGlobal(m, tInt(8).l, cs(c, 'asm_symbol' + intToStr(j)));
        llvmDSOLocal(refs[j]);
      end;
    llvmCall(bld, k, n);
    LLVMBuildRetVoid(bld);
    p1 := LLVMPrintModuleToString(m);
    bufInit(ir);
    irAsmModule(blocks[k], ir);
    buf := LLVMCreateMemoryBufferWithMemoryRangeCopy(ir.data, ir.len, cs(c, 'asm'));
    read := nil;
    msg := nil;
    if LLVMParseIRInContext(ctx, buf, read, msg) <> 0 then
    begin
      failures := failures + 1;
      say('DIFF in the module of asm block ' + intToStr(k) + ': LLVM cannot read it: ' +
          cstring(msg));
      exit;
    end;
    p2 := LLVMPrintModuleToString(read);
    compareTexts('asm module ' + intToStr(k), cstring(p1), cstring(p2));
    sections := sections + 1;
    LLVMDisposeMessage(p1);
    LLVMDisposeMessage(p2);
    LLVMDisposeModule(m);
    LLVMDisposeModule(read);
    bufFree(ir);
  end;

begin
  startModule('asm blocks');
  feature := 'sve'; { ([Target] of the host's family is kept) }
  if pos('x86_64', tripleText) = 1 then
    feature := 'avx2';
  i32 := tInt(32);
  dbl := tDouble;
  elems[0] := i32.l;
  elems[1] := dbl.l;
  sym.l := LLVMAddGlobal(lm, i32.l, cs(b, 'sym'));
  llvmDSOLocal(sym.l);
  sym.p := irGlobal('sym', 'external', i32.p, vInt(i32, 0).p, false, false, true, 0);
  irSetDSOLocal(sym.p);
  two(params, tPtr, dbl);
  beginFunction('f', false, tVoid, params);
  x := arg(0);
  slot.l := LLVMBuildAlloca(bld, dbl.l, cs(b, 'slot'));
  slot.p := irAlloca(dbl.p, 'slot');
  keep(arg(1), slot);
  irAddFuncFeature(pfn, feature);
  LLVMAddTargetDependentFunctionAttr(lfn, cs(b, 'target-features'), cs(b2, '+' + feature));
  for i := 0 to numTexts - 1 do
  begin
    listInit(ptrs);
    listInit(types);
    if i <> 1 then
    begin
      box := PTVBox(arenaAlloc(sizeof(TV)));
      if i = 3 then
        box^ := sym.p
      else
        box^ := x.p;
      listAdd(ptrs, box);
      box := PTVBox(arenaAlloc(sizeof(TV)));
      box^ := slot.p;
      listAdd(ptrs, box);
      if i = 3 then
        listAdd(types, nil)
      else
        listAdd(types, i32.p);
      listAdd(types, dbl.p);
    end;
    refs[0] := x.l;
    elems[0] := i32.l;
    if i = 3 then
    begin
      refs[0] := sym.l;
      elems[0] := nil;
    end;
    refs[1] := slot.l;
    llvmCall(bld, i, ptrs.count);
    a := irAsm(intern(text(i)), intern(',~{rax},~{st(1)}'), ptrs, types,
               i = 1, i = 2);
    if listGet(irAsmBlocks, i) <> pointer(a) then
      die('irAsmBlocks');
    blocks[i] := a;
  end;
  { (each once, however many blocks there are) }
  addAttr('noinline');
  addAttr('noredzone');
  LLVMAddTargetDependentFunctionAttr(lfn, cs(b, 'frame-pointer'), cs(b2, 'all'));
  endFunction;
  for i := 0 to numTexts - 1 do
  begin
    elems[0] := i32.l;
    if i = 3 then
      elems[0] := nil;
    checkModule(i, blocks[i]^.types.count);
  end;
  endModule;
end;

{ What a routine in asm is made of: a function that has the text alone, by a
  calling convention; one that calls another by a different convention; and
  the symbols that asm names. }
procedure checkAsmRoutines;
const
  ccWin64 = 79; { llvm::CallingConv::Win64 }
var
  i32, i64, big: TT;
  params: TTList;
  x, y, r_, g, small: TVal;
  a: PIRAsm;
  box: PTVBox;
  list, symbols: TPtrList;
  refs, sym: TRefs;
  args: TBuf;
  asmL, entryL, voidL, voidEntryL, block, call: pointer;
  entryP, voidP: PIRFunc;
  b: string;
  k: longint;

  procedure enter(f: pointer);
  begin
    LLVMPositionBuilderAtEnd(bld, LLVMAppendBasicBlockInContext(ctx, f, cs(b, 'entry')));
  end;

  { asm.f, which has the text with the symbols of sym }
  procedure llvmText(intel: boolean);
  var
    ft: pointer;
    t, c: string;
    tys: TRefs;
  begin
    enter(asmL);
    tys[0] := tPtr.l;
    tys[1] := tPtr.l;
    t := 'lea ${0:c}, ${1:c}';
    c := 'i,i,~{memory}';
    ft := LLVMFunctionType(LLVMVoidTypeInContext(ctx), tys[0], 2, 0);
    call := LLVMBuildCall2(bld, ft, LLVMGetInlineAsm(ft, @t[1], length(t), @c[1], length(c), 1,
                           0, ord(intel), 0), sym[0], 2, cn);
    call := LLVMBuildUnreachable(bld);
  end;

begin
  startModule('asm routines');
  i32 := tInt(32);
  i64 := tInt(64);
  big := tArray(4, i32);
  { one of 16 bytes gets an alignment, once; a smaller one and one that is
    not defined here do not }
  g.l := LLVMAddGlobal(lm, big.l, cs(b, 'g'));
  LLVMSetInitializer(g.l, LLVMConstNull(big.l));
  LLVMSetAlignment(g.l, 16);
  llvmDSOLocal(g.l);
  r_.p := vInt(i32, 0).p;
  r_.p.v := 'zeroinitializer';
  g.p := irGlobal('g', '', big.p, r_.p, false, false, false, 0);
  small.l := LLVMAddGlobal(lm, i32.l, cs(b, 'small'));
  LLVMSetInitializer(small.l, vInt(i32, 1).l);
  LLVMSetLinkage(small.l, llvmInternal);
  small.p := irGlobal('small', 'internal', i32.p, vInt(i32, 1).p, false, false, false, 0);
  for k := 0 to 1 do
  begin
    irAlignGlobal(g.p);
    irAlignGlobal(small.p);
    irSetDSOLocal(g.p);
    irSetDSOLocal(small.p);
  end;
  two(params, i32, i64);
  fieldRefs(params, refs, list);
  { a function that is dso_local, declared }
  voidL := LLVMAddFunction(lm, cs(b, 'other'), fnType(tVoid, params, false));
  addFnAttr(voidL, 'nounwind');
  llvmDSOLocal(voidL);
  voidP := irDeclareFunction('other', irVoidT, list, 'nounwind', '');
  beginFunction('f', false, tVoid, params);
  x := arg(0);
  y := arg(1);
  block := lblock;
  { asm.f and the call of it }
  asmL := LLVMAddFunction(lm, cs(b, 'asm.f'), fnType(i64, params, false));
  LLVMSetLinkage(asmL, llvmInternal);
  LLVMSetFunctionCallConv(asmL, ccWin64);
  addFnAttr(asmL, 'naked');
  addFnAttr(asmL, 'noinline');
  addFnAttr(asmL, 'nounwind');
  for k := 0 to 1 do
    LLVMSetValueName2(LLVMGetParam(asmL, k), cs(b, 'a'), 1);
  sym[0] := g.l;
  sym[1] := voidL;
  llvmText(true);
  LLVMPositionBuilderAtEnd(bld, block);
  listInit(symbols);
  box := PTVBox(arenaAlloc(sizeof(TV)));
  box^ := g.p;
  listAdd(symbols, box);
  box := PTVBox(arenaAlloc(sizeof(TV)));
  box^ := irFuncRef(voidP);
  irSetDSOLocal(box^);
  listAdd(symbols, box);
  a := irAsmFunction(i64.p, list, intern('lea ${0:c}, ${1:c}'), intern(',~{memory}'), symbols,
                     true, 'win64cc');
  refs[0] := x.l;
  refs[1] := y.l;
  call := LLVMBuildCall2(bld, fnType(i64, params, false), asmL, refs[0], 2, cn);
  LLVMSetInstructionCallConv(call, ccWin64);
  bufInit(args);
  irArgsAdd(args, x.p);
  irArgsAdd(args, y.p);
  r_.p := irCall(a^.fn, args, '');
  { functions by another convention that call asm.f and other; made once }
  entryL := LLVMAddFunction(lm, cs(b, 'abi.asm.f'), fnType(i64, params, false));
  voidEntryL := LLVMAddFunction(lm, cs(b, 'abi.other'), fnType(tVoid, params, false));
  LLVMSetFunctionCallConv(entryL, ccWin64);
  LLVMSetFunctionCallConv(voidEntryL, ccWin64);
  for k := 0 to 1 do
  begin
    if k = 1 then
      entryL := voidEntryL;
    LLVMSetLinkage(entryL, llvmInternal);
    addFnAttr(entryL, 'nounwind');
    LLVMSetValueName2(LLVMGetParam(entryL, 0), cs(b, 'a'), 1);
    LLVMSetValueName2(LLVMGetParam(entryL, 1), cs(b, 'a'), 1);
    enter(entryL);
    refs[0] := LLVMGetParam(entryL, 0);
    refs[1] := LLVMGetParam(entryL, 1);
    if k = 0 then
    begin
      call := LLVMBuildCall2(bld, fnType(i64, params, false), asmL, refs[0], 2, cn);
      LLVMSetInstructionCallConv(call, ccWin64);
      call := LLVMBuildRet(bld, call);
    end
    else
    begin
      call := LLVMBuildCall2(bld, fnType(tVoid, params, false), voidL, refs[0], 2, cn);
      call := LLVMBuildRetVoid(bld);
    end;
  end;
  LLVMPositionBuilderAtEnd(bld, block);
  for k := 0 to 1 do
  begin
    entryP := irConventionEntry(a^.fn, 'win64cc', false);
    if entryP <> irConventionEntry(a^.fn, 'win64cc', false) then
      die('irConventionEntry');
    entryP := irConventionEntry(voidP, 'win64cc', false);
  end;
  if irAsmBlocks.count <> 1 then
    die('irAsmBlocks');
  endFunction;
  bufFree(args);
  listFree(list);
  listFree(symbols);
  endModule;
end;

{ The convention register of 32-bit x86: the three parameters that fit in eax,
  edx and ecx, then the others from the last to the first. }
procedure checkRegisterConvention;
const
  ccX86StdCall = 64; { llvm::CallingConv::X86_StdCall }
  order: array[0..4] of longint = (0, 2, 3, 4, 1);
var
  i32, ptr: TT;
  params, ordered: TTList;
  list: TPtrList;
  refs: TRefs;
  fL, entryL, block, call: pointer;
  fP, entryP: PIRFunc;
  b: string;
  k, inRegs, kind: longint;
begin
  startModule('register convention');
  i32 := tInt(32);
  ptr := tPtr;
  params.n := 5;
  ordered.n := 5;
  for k := 0 to 4 do
    params.t[k] := i32;
  params.t[1] := tInt(64);
  params.t[2] := ptr;
  for k := 0 to 4 do
    ordered.t[k] := params.t[order[k]];
  fieldRefs(params, refs, list);
  for k := 0 to 4 do
    if irRegisterParam(list, k, inRegs) <> order[k] then
      die('irRegisterParam');
  if inRegs <> 3 then
    die('irRegisterParam: inRegs');
  fL := LLVMAddFunction(lm, cs(b, 'args'), fnType(i32, params, false));
  addFnAttr(fL, 'nounwind');
  fP := irDeclareFunction('args', i32.p, list, 'nounwind', '');
  listFree(list);
  params.n := 0;
  beginFunction('f', false, tVoid, params);
  params.n := 5;
  block := lblock;
  entryL := LLVMAddFunction(lm, cs(b, 'abi.args'), fnType(i32, ordered, false));
  LLVMSetFunctionCallConv(entryL, ccX86StdCall);
  LLVMSetLinkage(entryL, llvmInternal);
  addFnAttr(entryL, 'nounwind');
  b := 'inreg';
  kind := LLVMGetEnumAttributeKindForName(@b[1], length(b));
  for k := 0 to 4 do
  begin
    if k < 3 then
      LLVMAddAttributeAtIndex(entryL, k + 1, LLVMCreateEnumAttribute(ctx, kind, 0));
    LLVMSetValueName2(LLVMGetParam(entryL, k), cs(b, 'a'), 1);
    refs[order[k]] := LLVMGetParam(entryL, k);
  end;
  LLVMPositionBuilderAtEnd(bld, LLVMAppendBasicBlockInContext(ctx, entryL,
                                                              cs(b, 'entry')));
  call := LLVMBuildCall2(bld, fnType(i32, params, false), fL, refs[0], 5, cn);
  call := LLVMBuildRet(bld, call);
  LLVMPositionBuilderAtEnd(bld, block);
  entryP := irConventionEntry(fP, 'x86_stdcallcc', true);
  if entryP <> irConventionEntry(fP, 'x86_stdcallcc', true) then
    die('irConventionEntry: registers');
  endFunction;
  endModule;
end;

{ Globals that are referred to before they have a value, and the removal
  of what nothing uses (done by CodeGen.cpp, not by LLVM: here LLVM's side
  never makes what pcir removes). }
procedure checkModuleParts;
var
  i32: TT;
  params: TTList;
  g, p, found, used, v: TVal;
  dead: TV;
  deadFn: PIRFunc;
  list: TPtrList;
  ops: TRefs;
  k: longint;
  b: string;
begin
  startModule('module parts');
  i32 := tInt(32);
  { declared, then given its value }
  g.l := LLVMAddGlobal(lm, i32.l, cs(b, 'later'));
  LLVMSetInitializer(g.l, vInt(i32, 3).l);
  LLVMSetLinkage(g.l, llvmInternal);
  g.p := irGlobal('later', 'internal', i32.p, vInt(i32, 0).p, false, false, true, 0);
  irSetGlobalInit(g.p, vInt(i32, 3).p);
  if not irFindGlobal('later', found.p) or (found.p.v <> g.p.v) then
    die('irFindGlobal');
  { used only by what is removed }
  dead := irGlobal('dead.var', 'internal', i32.p, vInt(i32, 1).p, false, false, false, 4);
  listInit(list);
  deadFn := irCreateFunction('dead.fn', 'internal', irVoidT, list);
  irBeginBody(deadFn);
  irSetInsertPoint(irNewBlock('entry'));
  irStore(vInt(i32, 1).p, dead);
  irRetVoid;
  one(params, tPtr);
  beginFunction('main', false, tVoid, params);
  p := arg(0);
  keep(g, p);
  for k := 0 to 1 do
  begin
    v.l := LLVMBuildLoad2(bld, i32.l, g.l, cn);
    ops[0] := nil;
    attach(v.l, 'invariant.load', ops[0], 0);
    v.p := irLoadInv(i32.p, g.p, '');
    keep(v, p);
  end;
  endFunction;
  listFree(list);
  irRemoveUnreachable;
  endModule;
end;

{ vectors, and the broadcast of a scalar }
procedure checkVectors;
var
  params: TTList;
  vi, vd, i32, vb: TT;
  p, a, d, arg32, mulv: TVal;
  k, k2, sc: longint;

  procedure vecCmp(const op, pred: string; const l, r_: TVal; fast: boolean);
  var c: TVal;
  begin
    if op = 'icmp' then
      c.l := LLVMBuildICmp(bld, icmpCode(pred), l.l, r_.l, cn)
    else
      c.l := LLVMBuildFCmp(bld, fcmpCode(pred), l.l, r_.l, cn);
    c.p := irVecCmp(op, pred, l.p, r_.p, '');
    setFast(c.l, op = 'fcmp', fast);
    keep(c, p);
  end;

  procedure splat(const vt: TT; const scalar: TVal);
  var
    n1, n2: string;
    mask: pointer;
    i_, r_: TVal;
  begin
    n1 := 'splat.splatinsert' + #0;
    n2 := 'splat.splat' + #0;
    i_.l := LLVMBuildInsertElement(bld, LLVMGetPoison(vt.l), scalar.l,
                                   LLVMConstInt(tInt(64).l, 0, 0), @n1[1]);
    i_.p := irSplatInsert(vt.p, scalar.p, 'splat.splatinsert');
    mask := LLVMConstNull(maskLanes(vt));
    r_.l := LLVMBuildShuffleVector(bld, i_.l, LLVMGetPoison(vt.l), mask, @n2[1]);
    r_.p := irSplatShuffle(vt.p, i_.p, 'splat.splat');
    keep(r_, p);
  end;

  { VectorShuffle: one source (the second operand poison) or two, with a
    mask of indices, which is zeroinitializer when all are 0 }
  procedure shuffle(const x, y: TVal; const idx: array of longint; two: boolean);
  var
    vals: array[0..7] of pointer;
    n, j: longint;
    allZero: boolean;
    mask: pointer;
    maskText: string;
    r_: TVal;
  begin
    n := length(idx);
    allZero := true;
    maskText := '<';
    for j := 0 to n - 1 do
    begin
      vals[j] := LLVMConstInt(tInt(32).l, idx[j], 0);
      if idx[j] <> 0 then allZero := false;
      if j > 0 then maskText := maskText + ', ';
      maskText := maskText + 'i32 ' + intToStr(idx[j]);
    end;
    maskText := maskText + '>';
    if allZero then maskText := 'zeroinitializer';
    mask := LLVMConstVector(@vals[0], n);
    if two then
      r_.l := LLVMBuildShuffleVector(bld, x.l, y.l, mask, cn)
    else
      r_.l := LLVMBuildShuffleVector(bld, x.l, LLVMGetPoison(LLVMTypeOf(x.l)), mask, cn);
    r_.p := irShuffle(x.p, y.p, not two, maskText, '');
    keep(r_, p);
  end;

  { CreateVectorSplat of a constant, which folds }
  procedure constSplat(const vt: TT; const scalar: TVal);
  var
    ins, mask: pointer;
    r_: TVal;
  begin
    ins := LLVMBuildInsertElement(bld, LLVMGetPoison(vt.l), scalar.l,
                                  LLVMConstInt(tInt(64).l, 0, 0), cn);
    mask := LLVMConstNull(maskLanes(vt));
    r_.l := LLVMBuildShuffleVector(bld, ins, LLVMGetPoison(vt.l), mask, cn);
    r_.p := irConstSplat(vt.p, scalar.p);
    keep(r_, p);
  end;

begin
  for sc := 0 to 1 do
  for k := 0 to 1 do
  begin
    scalableVectors := sc = 1;
    if sc = 1 then
      startModule('scalable vectors, fast-math ' + intToStr(k))
    else
      startModule('vectors, fast-math ' + intToStr(k));
    irSetFastMath(k = 1);
    i32 := tInt(32);
    vi := tVector(4, i32);
    vd := tVector(4, tDouble);
    vb := tVector(4, tInt(1));
    vb.p := irVectorLike(vi.p, irI1); { the same lanes, of i1 }
    four(params, tPtr, vi, vd, i32);
    beginFunction('f', false, tVoid, params);
    p := arg(0);
    a := arg(1);
    d := arg(2);
    arg32 := arg(3);
    keep(bin('add', a, a), p);
    keep(bin('sub', a, a), p);
    keep(bin('mul', a, a), p);
    binCase('fadd', d, d, p, k = 1);
    binCase('fsub', d, d, p, k = 1);
    binCase('fmul', d, d, p, k = 1);
    binCase('fdiv', d, d, p, k = 1);
    vecCmp('icmp', 'ne', a, a, k = 1);
    vecCmp('icmp', 'eq', a, vZero(vi), k = 1);
    vecCmp('fcmp', 'olt', d, d, k = 1);
    vecCmp('fcmp', 'une', d, vZero(vd), k = 1);
    keep(cast('sitofp', a, vd), p);
    keep(cast('uitofp', a, vd), p);
    keep(cast('fptosi', d, vi), p);
    keep(cast('trunc', a, tVector(4, tInt(8))), p);
    keep(cast('sext', a, tVector(4, tInt(64))), p);
    keep(cast('zext', a, tVector(4, tInt(64))), p);
    keep(cast('trunc', a, vb), p);
    splat(vi, arg32);
    if sc = 0 then
    begin
      shuffle(a, a, [3, 2, 1, 0], false);
      shuffle(a, a, [0, 0, 0, 0], false);
      shuffle(a, a, [0, 1, 2, 3], false);
      shuffle(a, vZero(vi), [0, 4, 1, 5], true);
      shuffle(d, d, [2, 3, 0, 1], false);
    end
    else
    begin { vscale * the least lanes: mul nuw of a value that is no constant }
      mulv.l := LLVMBuildNUWMul(bld, arg32.l, LLVMConstInt(i32.l, 4, 0), cn);
      mulv.p := irMulNuw(arg32.p, vInt(i32, 4).p, '');
      keep(mulv, p);
    end;
    { constant scalars: zeros (and -0.0, which is not one), others }
    constSplat(vi, vInt(i32, 5));
    constSplat(vi, vInt(i32, 0));
    constSplat(vi, vInt(i32, -1));
    constSplat(vi, vPoison(i32));
    constSplat(tVector(3, tInt(8)), vInt(tInt(8), 200));
    constSplat(tVector(8, tInt(1)), vBool(true));
    constSplat(tVector(2, tInt(64)), vInt(tInt(64), -9223372036854775807));
    for k2 := 0 to numSpecials - 1 do
      constSplat(vd, vBits(special(k2)));
    endFunction;
    endModule;
    irSetFastMath(false);
  end;
end;

{ ===================================================================== }
{ Reading pcir's modules back                                           }
{ ===================================================================== }

{ The module's text without its first line (the ModuleID: a read module's
  is the file's name), and with each block's predecessors in one order:
  LLVM lists them as the values' uses are ordered, which reading changes.
  The sections above check that order. }
function normalized(const s: string): string;
var
  at, i, j, n, k: longint;
  line, rest, x: string;
  names: array[0..4095] of string;
  outText: TBuf;
  first: boolean;
begin
  bufInit(outText);
  at := 1;
  first := true;
  line := '';
  while nextLine(s, at, line) do
  begin
    if first then
    begin
      first := false;
      continue;
    end;
    i := pos('; preds = ', line);
    if i > 0 then
    begin
      rest := copy(line, i + 10, length(line));
      line := copy(line, 1, i + 9);
      n := 0;
      repeat
        j := pos(', ', rest);
        if j = 0 then
          x := rest
        else
          x := copy(rest, 1, j - 1);
        if j > 0 then
          rest := copy(rest, j + 2, length(rest));
        if n > 4095 then
          die('a block with more than 4096 predecessors');
        { insertion sort }
        k := n;
        while (k > 0) and (names[k - 1] > x) do
        begin
          names[k] := names[k - 1];
          k := k - 1;
        end;
        names[k] := x;
        n := n + 1;
      until j = 0;
      for k := 0 to n - 1 do
      begin
        if k > 0 then
          line := line + ', ';
        line := line + names[k];
      end;
    end;
    bufAdd(outText, line);
    bufAddChar(outText, #10);
  end;
  normalized := bufText(outText);
  bufFree(outText);
end;

function readText(const path: string): string;
var
  data: PCharArray;
  size: int64;
  s: string;
  i: int64;
begin
  if not sysReadFile(path, data, size) then
    die('cannot read ' + path);
  setlength(s, size);
  {$R-}
  for i := 0 to size - 1 do
    s[i + 1] := data^[i];
  {$R+}
  readText := s;
end;

procedure reprint(const path: string);
var
  c, buf, m: pointer;
  msg, p: pchar;
  b: string;
begin
  c := LLVMContextCreate;
  buf := nil;
  msg := nil;
  m := nil;
  if LLVMCreateMemoryBufferWithContentsOfFile(cs(b, path), buf, msg) <> 0 then
    die(path + ': ' + cstring(msg));
  if LLVMParseIRInContext(c, buf, m, msg) <> 0 then
  begin
    failures := failures + 1;
    say('DIFF in ' + path + ': LLVM cannot read it: ' + cstring(msg));
  end
  else
  begin
    p := LLVMPrintModuleToString(m);
    compareTexts(path, normalized(cstring_(p)), normalized(readText(path)));
    LLVMDisposeModule(m);
  end;
  sections := sections + 1;
  LLVMContextDispose(c);
end;

{ ===================================================================== }
{ The run                                                               }
{ ===================================================================== }

{ the targets p3 supports first, then others it compiles for }
const
  numTriples = 11;
  numSupported = 7;

function triple(i: longint): string;
begin
  case i of
    0: triple := llvmDefaultTriple;
    1: triple := 'x86_64-pc-linux-gnu';
    2: triple := 'aarch64-unknown-linux-gnu';
    3: triple := 'arm64-apple-macosx14.0.0';
    4: triple := 'x86_64-apple-macosx14.0.0';
    5: triple := 'x86_64-w64-windows-gnu';
    6: triple := 'aarch64-w64-windows-gnu';
    7: triple := 'i686-pc-linux-gnu';
    8: triple := 'armv7-unknown-linux-gnueabihf';
    9: triple := 'riscv64-unknown-linux-gnu';
  else
    triple := 'wasm32-unknown-unknown';
  end;
end;

{ makes t the target of the modules from now on }
function useTarget(const t: string): boolean;
var
  target, tm: pointer;
  err: string;
begin
  err := '';
  target := llvmLookupTarget(t, err);
  if target = nil then
    exit(false);
  tm := llvmTargetMachine(target, t, 0, '', intern(''));
  tripleText := t;
  layoutText := llvmDataLayout(tm);
  useTarget := true;
end;

procedure runSections;
var i: longint;
begin
  for i := 0 to numTriples - 1 do
    if useTarget(triple(i)) then
    begin
      checkLayoutNumbers;
      checkMemory;
    end
    else if i < numSupported then
    begin
      failures := failures + 1;
      say('DIFF this LLVM has no target for ' + triple(i));
    end
    else
      say('skipped ' + triple(i) + ' (not in this LLVM)');
  if not useTarget(llvmDefaultTriple) then
    die('no target for the host');
  checkIntBinary;
  checkIntCompare;
  checkIntCasts;
  checkFloatAndPointerCasts;
  checkFloat;
  checkSingle;
  checkDoubleText;
  checkSelect;
  checkAggregates;
  checkAddresses;
  checkControlFlow;
  checkCalls;
  checkAsmBlocks;
  checkAsmRoutines;
  checkRegisterConvention;
  checkModuleParts;
  checkVectors;
end;

var
  i: longint;

begin
  sysInit;
  noName[0] := #0;
  noName[1] := #0;
  failures := 0;
  sections := 0;
  caseCount := 0;
  llvmInit;
  if (paramcount >= 1) and (sysParamStr(1) = '--reprint') then
  begin
    for i := 2 to paramcount do
      reprint(sysParamStr(i));
    say(intToStr(sections) + ' modules read back, ' + intToStr(failures) + ' differ');
  end
  else
  begin
    runSections;
    say('LLVM ' + llvmVersion + ': ' + intToStr(sections) + ' sections, ' +
        intToStr(failures) + ' differences');
  end;
  if failures > 0 then
    sysExit(1);
  sysExit(0);
end.
