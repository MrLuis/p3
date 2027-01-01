{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcir;
{$H+} { strings of any length (DIALECT.md section 2) }
{$modeswitch defaultparameters}
{ A builder for textual LLVM IR that writes exactly what LLVM 23 prints for
  the module the C++ p3 builds with IRBuilder (SELFHOST.md S10: the two
  compilers' --emit-llvm output must be identical). It models what shows
  in the text:

  - the target's data layout (sizes, ABI and preferred alignments);
  - IRBuilder's constant folding (ConstantFolder): an operation on
    constants gives a constant, not an instruction;
  - names: a value or block gets its requested name, made unique per
    function with a suffix from one counter (x1, p2), globals and
    functions per module (.str.1); unnamed values are numbered %0, %1, ...
    in layout order when printed;
  - blocks in creation order, with '; preds = ...' comments; temporaries
    allocated at the start of the entry block;
  - functions and globals in creation order; named struct types in the
    order llvm::TypeFinder finds them (unused ones are not printed);
    attribute groups and branch-weight metadata.

  Texts are short strings where possible; markers stand for longer or not
  yet known parts and are expanded when the module is printed:
    #1 id #1   an unnamed instruction result (%N)
    #2 id #2   a long constant (an atom)
    #3 id #3   an unnamed global (@N)
    #4 id #4   a named struct type (%name)
    #5 id #5   a metadata node (!N)

  Metadata (debug information, branch weights) is numbered as LLVM's
  SlotTracker does: global variables' attachments, named metadata, then
  each function's attachment and, per instruction, its debug records and
  attachments, in a pre-order walk of each node's operands (in LLVM's
  internal operand order, given by the creator of the node). }

interface

uses pcsys, pcutil;

type
  TIRKind = (ikVoid, ikInt, ikDouble, ikFloat, ikPtr, ikArray, ikStruct,
             { <n x elem>, p3's own vector[N] of T (llvm-23.md LB-6) }
             ikVector);

  TInt64Array = array[0..$FFFFFF] of int64;
  PInt64Array = ^TInt64Array;

  PIRType = ^TIRType;
  TIRType = record
    kind: TIRKind;
    bits: longint;        { ikInt }
    count: int64;         { ikArray and ikVector's lanes (least, if scalable) }
    scalable: boolean;    { ikVector: <vscale x count x elem> (SVE) }
    elem: PIRType;        { ikArray and ikVector's element }
    fields: TPtrList;     { ikStruct: of PIRType }
    offsets: PInt64Array; { ikStruct: byte offset of each field }
    text: string;         { 'i32', '[4 x i8]', a literal struct, or a marker }
    size, align, prefAlign: int64; { alloc size, ABI and preferred alignment }
    named: boolean;
    id: longint;
    name: string;         { a named struct's (unique) name }
  end;

  { integers of up to 256 bits: 8 limbs of 32 bits, least significant
    first, two's complement, sign-extended from the type's width }
  TLimbs = array[0..7] of int64;

  TValueKind = (vkInst, vkInt, vkFP, vkNull, vkZero, vkUndef, vkPoison,
                vkGlobal, vkConstExpr, vkAgg);

  TV = record
    t: PIRType;
    v: string;       { the operand text }
    kind: TValueKind;
    limbs: TLimbs;   { vkInt }
    fp: double;      { vkFP }
    agg: pointer;    { vkAgg: a PPtrList of PTVBox, the elements }
    { a record temporary holding records with a Finalize operator: a
      PTVBox of its i1, set while it holds a value; else nil }
    live: pointer;
    fn: pointer;     { a reference to a function: the PIRFunc, else nil }
    { vkConstExpr: an inbounds getelementptr of a global itself, which
      LLVM's constant folder knows is not null }
    inGlobal: boolean;
    { optimization2 item 1: a conservative integer range, when known }
    rKnown: boolean;
    rLo, rHi: int64;
    { IEEE-sound floating-point domain bounds }
    fpNonNeg, fpNonZero: boolean;
    fpMinPos: double;
    { optimization2 item 10: the exact class of a new object pointer }
    knownClass: pointer;
  end;
  PTVBox = ^TV;

const
  { The operations pcir writes. Its constant folding is a copy of
    IRBuilder's, operation by operation, so each is listed here: irBin and
    the rest stop on any other, and selfhost/tests/ircheck.pas compares
    every one listed with LLVM's own folding (SH3). To add one, list it
    here, teach the folding about it, and run that check. }
  irIntOps: array[0..11] of string[4] =
    ('add', 'sub', 'mul', 'and', 'or', 'xor', 'shl', 'lshr', 'udiv', 'sdiv',
     'urem', 'srem');
  irFPOps: array[0..3] of string[4] = ('fadd', 'fsub', 'fmul', 'fdiv');
  irNswOps: array[0..2] of string[3] = ('add', 'sub', 'mul');
  irCastOps: array[0..9] of string[8] =
    ('trunc', 'zext', 'sext', 'sitofp', 'uitofp', 'fptosi', 'ptrtoint',
     'bitcast', 'fpext', 'fptrunc');
  irICmpPreds: array[0..9] of string[3] =
    ('eq', 'ne', 'ugt', 'uge', 'ult', 'ule', 'sgt', 'sge', 'slt', 'sle');
  irFCmpPreds: array[0..11] of string[3] =
    ('oeq', 'ogt', 'oge', 'olt', 'ole', 'one', 'ueq', 'ugt', 'uge', 'ult',
     'ule', 'une');

type
  PIRBlock = ^TIRBlock;
  PIRFunc = ^TIRFunc;
  PIRInst = ^TIRInst;

  { a metadata node }
  PMeta = ^TMeta;
  TMeta = record
    text: TBuf;          { as printed, references as markers }
    ops: TPtrList;       { of PMeta: its node operands, in operand order }
    id: longint;
    num: longint;        { the printed number (-1 until numbered) }
  end;

  TIRBlock = record
    name: string;
    insts: TPtrList;     { of PIRInst }
    preds: TPtrList;     { of PIRBlock: the branches here, in use order }
    pending: TPtrList;   { of PDbgRecord: debug records for the next instruction }
  end;

  PDbgRecord = ^TDbgRecord;
  TDbgRecord = record
    text: string;        { "ptr %frame, <var>, !DIExpression(...), <loc>" }
    variable, loc: PMeta;
  end;

  TIRInst = record
    text: TBuf;
    defId: longint;      { an unnamed result: its marker id, else 0 }
    isSwitch, isPhi: boolean;
    phiCount: longint;
    block: PIRBlock;     { the block it is in }
    dbgLoc: PMeta;       { !dbg, or nil }
    tbaa: PMeta;         { !tbaa, or nil }
    unlikely: boolean;   { !prof branch weights }
    invariantLoad: boolean; { !invariant.load }
    inlineFree: boolean; { a call: "call-inline-cost"="0" }
    records: TPtrList;   { of PDbgRecord, printed before the instruction }
  end;

  TIRFunc = record
    name: string;        { as printed, with @ }
    symbol: string;      { its name itself }
    callConv: string;    { LLVM's calling convention if not C's: win64cc }
    dsoLocal: boolean;
    entry: PIRFunc;      { irConventionEntry's }
    ret: PIRType;
    retAttrs: string;    { return attributes, printed before the type }
    params: TPtrList;    { of PIRType }
    argNames: TPtrList;  { of PName (nil: unnamed) }
    paramAttrs: TPtrList; { of PName: per-parameter attributes (nil: none) }
    isDecl: boolean;
    isExternalC: boolean; { declared for an external routine (declareExternal) }
    linkage: string;
    attrs: string;
    targetAttrs: string;  { target-cpu/target-features: in the group, not the comment }
    extraFeatures: string; { [Target('...')]: '+avx2,+fma', after the program's }
    paramText: string;
    blocks: TPtrList;    { of PIRBlock, in creation order }
    entryTemps: TPtrList; { of PIRInst: allocas at the entry's start, oldest first }
    names: TIntMap;      { name id -> non-nil: used in this function }
    lastUnique: longint;
    nextDef: longint;
    dbg: PMeta;          { the function's !dbg (a DISubprogram), or nil }
    { exceptions: a call of the function cannot raise one (irSetNoRaise);
      its code so far has a call that may (irMayRaise) }
    noRaise, raises: boolean;
    live: boolean;       { irRemoveUnreachable: reachable }
  end;

var
  irVoidT, irI1, irI8, irI16, irI32, irI64, irI256, irDoubleT, irFloatT, irPtrT: PIRType;
  irUnwindTables: boolean; { every definition gets uwtable (heapstats debug) }
  irFramePointers: boolean; { -fno-omit-frame-pointer }
  irThreadLocal: boolean; { the next global (irGlobal) is thread_local }
  { a hosted target: every definition gets uwtable (as p3::addUnwindTables,
    which the module gets later; this is for the IR printed at -O0) }
  irHostedTarget: boolean;

type
  { An asm block in the module: its text and constraints, what each operand
    points to (its LLVM type; nil: it is a symbol), the function it is in;
    in Intel's syntax; it needs an aligned stack (it calls a routine) }
  PIRAsm = ^TIRAsm;
  TIRAsm = record
    template, constraints: PName;
    types: TPtrList;     { of PIRType }
    fn: PIRFunc;
    intel, alignStack: boolean;
    source: pointer;     { the creator's }
  end;

var
  irAsmBlocks: TPtrList; { of PIRAsm: those of the module }

{ Starts a module for a target (data layout string as LLVM prints it). }
procedure irInit(const sourceName, triple, dataLayout: string);

{ --- Types --- }
function irInt(bits: longint): PIRType;
function irArray(n: int64; elem: PIRType): PIRType;
function irVector(count: int64; elem: PIRType): PIRType;
{ <vscale x count x elem>: count is the least lanes }
function irScalableVector(count: int64; elem: PIRType): PIRType;
{ the same lanes of another element type (fixed or scalable) }
function irVectorLike(v: PIRType; elem: PIRType): PIRType;
{ A vector with the constant in every lane: what IRBuilder's
  CreateVectorSplat folds to. }
function irConstSplat(vec: PIRType; const scalar: TV): TV;
{ The two instructions of LLVM's CreateVectorSplat with the name
  splat (LB-6), for a scalar that is not constant: its insertelement
  into a poison vector, then the broadcast shuffle. }
function irSplatInsert(vec: PIRType; const scalar: TV; const name: string): TV;
function irSplatShuffle(vec: PIRType; const inserted: TV; const name: string): TV;
{ shufflevector a, b with a constant mask text ('<i32 3, i32 2>' or
  'zeroinitializer'); b is poison for one source }
function irShuffle(const a, b: TV; oneSource: boolean; const maskText, name: string): TV;
function irStructLit(const fields: TPtrList): PIRType;
{ A named struct; the name is made unique as LLVM does (name.0, ...). }
function irStructNamed(const name: string; const fields: TPtrList): PIRType;
function irFieldOffset(t: PIRType; i: longint): int64;
function irSameType(a, b: PIRType): boolean;

{ --- Values ---
  Made by these functions and the instructions only: text of a caller's own
  would pass by the folding, and by the check of it. }
function irConstInt(t: PIRType; v: int64): TV;
function irConstLimbs(t: PIRType; const l: TLimbs): TV;
function irConstBool(b: boolean): TV;
function irConstDouble(x: double): TV;
{ a float constant (x rounded to single) }
function irConstFloat(x: double): TV;
{ a double or a float constant, by the type t }
function irConstFP(t: PIRType; x: double): TV;
function irNull: TV;
{ the constant expression inttoptr (i64 n to ptr) }
function irConstIntToPtr(n: int64): TV;
function irZero(t: PIRType): TV;
function irUndef(t: PIRType): TV;
{ -fno-check-elision (hidden): no value carries a range, so nothing is
  proven, hoisted or marked nsw }
var
  irNoCheckElision: boolean;
  { --audit-proofs: the checks `p3 verify` proved, as "path:line:col:kind"
    (their interned ids); one that fails at run time reports "proof
    violated: ..." }
  irAuditProofs: boolean;
  irProvedChecks: TIntMap;
  { -felide-proved-checks: the routine (PDecl) whose proved body is being emitted,
    or nil; the places of the checks left out, "file:line:col: ...: message" }
  irEliding: pointer;
  irRemovedChecks: TPtrList; { of PRemoved }
  { --report-kept-locals: the locals that a try keeps in memory (of PRemoved,
    sorted, each once), and the places of the locals (of PName) }
  irReportKept: boolean;
  irKeptLocals, irKeptVars: TPtrList;

type
  PRemoved = ^TRemoved;
  TRemoved = record
    path, message: string;
    line, col: longint;
  end;


function irIsConst(const v: TV): boolean;
{ An integer constant of at most 64 bits, and its (signed) value. }
function irIsConstInt(const v: TV; var value: int64): boolean;
function irIsNullValue(const v: TV): boolean;
{ Aggregate constants, with ConstantArray / ConstantStruct's rules (all
  zero: zeroinitializer; i8 arrays print as c"..."). elems: PTVBox list. }
function irConstArray(t: PIRType; const elems: TPtrList): TV;
function irConstStruct(t: PIRType; const elems: TPtrList): TV;
{ An i8 array of the bytes (ConstantDataArray::getString). }
function irConstBytes(p: PCharArray; start, count: int64): TV;
function irBox(const v: TV): PTVBox;
procedure limbsOfInt(v: int64; var l: TLimbs);

{ --- Module --- }
{ A global variable: name made unique ('' for an unnamed one); init: its
  initializer, unless isDecl. Returns the global as a value. }
function irGlobal(const name, linkage: string; t: PIRType; const init: TV;
                  isConstant, unnamedAddr, isDecl: boolean; align: longint): TV;
{ The global named name (M.getNamedGlobal). }
function irFindGlobal(const name: string; var g: TV): boolean;
{ Gives global g, created as a declaration without an alignment, its
  initializer (GlobalVariable::setInitializer). }
procedure irSetGlobalInit(const g: TV; const init: TV);

{ A declaration. params: of PIRType; attrs: the function attributes as
  LLVM prints them ('' for none); paramText: the parameter list if it has
  parameter attributes, else ''. }
function irDeclareFunction(const name: string; ret: PIRType; const params: TPtrList;
                           const attrs, paramText: string): PIRFunc;
function irFindFunction(const name: string): PIRFunc;
{ A definition; linkage '' or 'internal'. }
function irCreateFunction(const name, linkage: string; ret: PIRType;
                          const params: TPtrList): PIRFunc;
procedure irSetArgName(f: PIRFunc; i: longint; const name: string);
{ Return and parameter attributes, as LLVM prints them ('noalias',
  'nonnull dereferenceable(8)'); '' for none. }
procedure irSetRetAttrs(f: PIRFunc; const attrs: string);
procedure irSetArgAttrs(f: PIRFunc; i: longint; const attrs: string);
procedure irClearArgAttrs(f: PIRFunc; i: longint);
function irArgAttrs(f: PIRFunc; i: longint): string;
{ A feature of [Target('...')] for f (lower case, as -mattr names it): added
  after the program's own, unless it belongs to another processor family
  than the module's target (it is ignored there). }
procedure irAddFuncFeature(f: PIRFunc; const feature: string);
function irArg(f: PIRFunc; i: longint): TV;
function irFuncRef(f: PIRFunc): TV;
{ -ffast-math: set the fast-math flags on the floating-point instructions
  created from now on. }
procedure irSetFastMath(b: boolean);
{ -mcpu / -mattr: the target attributes of the function definitions. }
procedure irSetTarget(const cpu: string; features: PName);
{ -Os (1) / -Oz (2): the definitions' optsize/minsize attributes. }
procedure irSetSizeLevel(n: longint);
{ Exceptions (CodeGen.cpp's mayRaise). A call of f cannot raise one: a
  runtime function that neither raises nor runs Pascal code, or a routine
  whose code was found not to. }
procedure irSetNoRaise(f: PIRFunc);
function irNoRaise(f: PIRFunc): boolean;
procedure irSetNextCallNoRaise;
{ Does the code of the current function so far have a call that may raise
  an exception? Any call does, except of an LLVM intrinsic, of a function
  that cannot (irSetNoRaise) and of the function itself. }
function irMayRaise: boolean;

{ --- Function bodies --- }
procedure irBeginBody(f: PIRFunc);
function irNewBlock(const name: string): PIRBlock;
procedure irSetInsertPoint(b: PIRBlock);
function irInsertBlock: PIRBlock;

{ Instructions; name '' for an unnamed result. Constant operands fold as
  with IRBuilder's ConstantFolder. }
function irBin(const op: string; const a, b: TV; const name: string): TV;
{ add/sub/mul nsw (an operation proven not to overflow) }
function irBinNsw(const op: string; const a, b: TV; const name: string): TV;
{ mul nuw of a value that is not a constant (vscale * lanes) }
function irMulNuw(const a, b: TV; const name: string): TV;
function irICmp(const pred: string; const a, b: TV; const name: string): TV;
function irFCmp(const pred: string; const a, b: TV; const name: string): TV;
{ a comparison of vectors (op: icmp or fcmp): a vector of i1 }
function irVecCmp(const op, pred: string; const a, b: TV; const name: string): TV;
function irFNeg(const a: TV; const name: string): TV;
function irCast(const op: string; const v: TV; dst: PIRType; const name: string): TV;
{ ptrtoint to i64 as an instruction even of a constant address, as LLVM's
  CastInst::Create inserted as it is (CodeGen.cpp's pointer difference) }
function irPtrToIntInst(const v: TV): TV;
function irSelect(const c, a, b: TV; const name: string): TV;
function irLoad(t: PIRType; const p: TV; const name: string): TV;
{ a load with !invariant.load (the loaded memory never changes) }
function irLoadInv(t: PIRType; const p: TV; const name: string): TV;
{ attaches a !tbaa tag node to the last emitted instruction }
procedure irSetTBAA(m: PMeta);
{ the last emitted instruction, a call, does not make its routine larger for
  LLVM's inliner }
procedure irSetInlineFree;
procedure irStore(const v, p: TV);
{ load / store with the given alignment (not the type's) }
function irLoadAlign(t: PIRType; const p: TV; align: longint; const name: string): TV;
procedure irStoreAlign(const v, p: TV; align: longint);
{ the n-bit integer whose low w bits are set }
function irLowBits(t: PIRType; w: longint): TV;
procedure irStoreVolatile(const v, p: TV);
{ getelementptr [inbounds] src, p, idx (one or two i64/i32 indices) }
function irGEP1(src: PIRType; const p, i0: TV; inbounds: boolean; const name: string; nuw: boolean = false): TV;
function irGEP2(src: PIRType; const p, i0, i1: TV; const name: string; nuw: boolean = false): TV;
function irStructGEP(st: PIRType; const p: TV; field: longint; const name: string): TV;
function irExtract(const agg: TV; idx: longint; t: PIRType; const name: string): TV;
function irInsert(const agg, v: TV; idx: longint; const name: string): TV;
{ alloca at the insertion point, or at the start of the entry block }
function irAlloca(t: PIRType; const name: string): TV;
function irAllocaAlign(t: PIRType; align: longint; const name: string): TV;
{ alloca of n elements (an i64 known at run time), at the insertion point }
function irDynAlloca(t: PIRType; const n: TV; const name: string): TV;
function irCreateTemp(t: PIRType; const name: string): TV;
{ A temporary at the start of the entry block followed by a store of init
  into it (an IRBuilder there creating both). }
function irCreateTempInit(t: PIRType; const name: string; const init: TV): TV;
{ Moves the last irCreateTempInit's temporary after the one before it, as
  when one IRBuilder creates both: the first one first, though it was
  also named first. }
procedure irSinkTempInit;
{ Calls; args: "i32 %x, ptr align 1 %p" (irArgsAdd / irArgsAddAttr). }
procedure irArgsAdd(var args: TBuf; const v: TV);
procedure irArgsAddAttr(var args: TBuf; const v: TV; const attr: string);
function irCall(f: PIRFunc; const args: TBuf; const name: string): TV;
function irCallPtr(ret: PIRType; const callee: TV; const args: TBuf; const name: string): TV;
{ Inline assembly, with one operand in memory for each of ptrs (of PTVBox), of
  the type in types (of PIRType); clobbers starts with a comma. Its function
  is not expanded in others and keeps its frame pointer. }
function irAsm(template, clobbers: PName; const ptrs, types: TPtrList;
               intel, alignStack: boolean): PIRAsm;
{ A function that has the text of asm block template (see irAsm) and nothing
  else (naked), for the current one to call: asm.NAME, with the parameters
  params (of PIRType), result ret and the calling convention callConv ('':
  C's). symbols: its operands (of PTVBox), functions and globals. }
function irAsmFunction(ret: PIRType; const params: TPtrList;
                       template, clobbers: PName; const symbols: TPtrList;
                       intel: boolean; const callConv: string): PIRAsm;
{ 32-bit x86: which of the parameters of types (of PIRType) is number k for
  LLVM in a function with Delphi's and Free Pascal's convention register:
  first the inRegs ones that are in eax, edx and ecx, then those that the
  caller pushes from left to right, which is C's order the other way round }
function irRegisterParam(const types: TPtrList; k: longint; var inRegs: longint): longint;
{ A function with calling convention callConv that calls f, made once;
  registers: with the parameters as irRegisterParam has them }
function irConventionEntry(f: PIRFunc; const callConv: string; registers: boolean): PIRFunc;
{ The function or global g is in the file that the module is linked into. }
procedure irSetDSOLocal(const g: TV);
{ A global of 16 bytes or more, defined here without an alignment, gets 16. }
procedure irAlignGlobal(const g: TV);
{ A module, as text, with asm block a alone }
procedure irAsmModule(a: PIRAsm; var b: TBuf);
procedure irBr(b: PIRBlock);
{ unlikely: with !prof branch weights 1 : 1048575 }
procedure irCondBr(const c: TV; t, f: PIRBlock; unlikely: boolean);
function irSwitch(const v: TV; default: PIRBlock): PIRInst;
procedure irAddCase(sw: PIRInst; const c: TV; b: PIRBlock);
function irPhi(t: PIRType; const name: string; var phi: PIRInst): TV;
procedure irAddIncoming(phi: PIRInst; const v: TV; b: PIRBlock);
procedure irRet(const v: TV);
procedure irRetVoid;
function irVarArgParams(const params: TPtrList): string;
function irCallVarArg(ret: PIRType; const paramText: string; const callee: TV; const args: TBuf;
                      const name: string): TV;
procedure irUnreachable;

{ --- Metadata --- }
{ A node with the given text (references from irMetaRef) and node operands
  (PMeta, in LLVM's operand order). Nodes that are not distinct are
  uniqued by their text. }
function irMeta(distinct: boolean; const text: TBuf; const ops: TPtrList): PMeta;
{ A node to be filled later (a node that is referred to before it exists). }
function irMetaPlaceholder: PMeta;
procedure irMetaFill(m: PMeta; const text: TBuf; const ops: TPtrList);
function irMetaRef(m: PMeta): string;
{ named metadata: !name = a tuple of the nodes }
procedure irNamedMeta(const name: string; const ops: TPtrList);
procedure irSetGlobalDbg(const g: TV; m: PMeta);
procedure irSetFuncDbg(f: PIRFunc; m: PMeta);
{ the !dbg location of the instructions created from now on (nil: none) }
procedure irSetDebugLoc(m: PMeta);
function irDebugLoc: PMeta;
{ #dbg_declare(value, variable, expression, location) before the next
  instruction of the current block }
procedure irInsertDeclare(const v: TV; variable: PMeta; const expr: string; loc: PMeta);

{ Removes the definitions with internal linkage (functions, constants,
  variables) that nothing reachable refers to; reachable: the definitions
  with external linkage, and what the code of a reachable function or the
  initializer of a reachable variable refers to. Before irWriteModule. }
procedure irRemoveUnreachable;

{ The finished module. }
procedure irWriteModule(var outText: TBuf);

implementation

function irMetaText(const s: string): PMeta; forward;
{ a value of type t with this operand text (an instruction's result, until
  its kind is set) }
function irV(t: PIRType; const v: string): TV; forward;
function irPoison(t: PIRType): TV; forward;

type
  { the current function while another is made (beginInner) }
  TInner = record
    fn: PIRFunc;
    block: PIRBlock;
    loc: PMeta;
    noRaise: boolean;
  end;

  PGlobal = ^TGlobal;
  TGlobal = record
    name: string;        { '' for an unnamed global }
    text: TBuf;          { the line after '@name = ' }
    id: longint;
    dbg: PMeta;
    { irRemoveUnreachable: internal or private linkage; without an
      initializer; reachable }
    isLocal, isDecl, live: boolean;
    { irSetDSOLocal; the length of the linkage in text; its type; irGlobal
      or irAlignGlobal gave it an alignment }
    dsoLocal, aligned: boolean;
    linkageLen: longint;
    typ: PIRType;
  end;
  PBufBox = ^TBuf;
  PIntBox = ^longint;
  PPtrList = ^TPtrList;
  TSpecFields = array[0..3] of string;

  TBigNum = record
    n: longint;
    d: array[0..127] of int64;
  end;

  TDoubleOverlay = record
    case boolean of
      true: (d: double);
      false: (bits: int64);
  end;

const
  limbMask = 4294967295;
  limbBase = 4294967296;

var
  { data layout }
  dlIntBits: array[0..15] of longint;
  dlIntAbi, dlIntPref: array[0..15] of int64;
  dlNumInts: 0..16;
  { the vector widths the layout gives an alignment, in bits }
  dlVecBits: array[0..15] of longint;
  dlVecAbi, dlVecPref: array[0..15] of int64;
  dlNumVecs: 0..16;
  dlPtrSize, dlPtrAbi, dlPtrPref, dlF64Abi, dlF64Pref, dlAggPref: int64;
  modSource, modTriple, modLayout: string;

  intTypes: TIntMap;     { bits -> PIRType }
  typeById: TIntMap;     { id -> PIRType }
  structNames: TIntMap;  { name id -> non-nil }
  structUniqueId: longint;
  typeCount: longint;

  globals: TPtrList;     { of PGlobal }
  globalByName: TIntMap; { name id -> PGlobal }
  funcs: TPtrList;       { of PIRFunc }
  funcByName: TIntMap;   { name id -> PIRFunc }
  moduleNames: TIntMap;  { name id -> non-nil }
  moduleLastUnique: longint;
  atoms: TPtrList;       { of PBufBox }
  metas: TPtrList;       { of PMeta, by id }
  metaByText: TIntMap;   { name id of a uniqued node's text -> PMeta }
  namedMetas: TPtrList;  { of PName (name), PPtrList (operands), in pairs }
  curLoc: PMeta;
  branchWeights, invariantLoadMeta: PMeta;
  fastMath: boolean;
  targetCPU: string;
  targetFeatures: PName; { set by irSetTarget }
  sizeLevel: longint;

  cur: PIRFunc;
  curBlock: PIRBlock;
  nextCallNoRaise: boolean;

{ ===================================================================== }
{ Data layout                                                           }
{ ===================================================================== }

procedure setIntAlign(bits: longint; abi, pref: int64);
  requires dlNumInts <= 15;
var
  i: longint;
begin
  for i := 0 to dlNumInts - 1 do
    if dlIntBits[i] = bits then
    begin
      dlIntAbi[i] := abi;
      dlIntPref[i] := pref;
      exit;
    end;
  { the table stays sorted by width }
  i := dlNumInts;
  while (i > 0) and (dlIntBits[i - 1] > bits) do
  begin
    invariant (i >= 0) and (i <= dlNumInts);
    decreases i;
    dlIntBits[i] := dlIntBits[i - 1];
    dlIntAbi[i] := dlIntAbi[i - 1];
    dlIntPref[i] := dlIntPref[i - 1];
    i := i - 1;
  end;
  dlIntBits[i] := bits;
  dlIntAbi[i] := abi;
  dlIntPref[i] := pref;
  dlNumInts := dlNumInts + 1;
end;

procedure setVecAlign(bits: longint; abi, pref: int64);
var
  i: longint;
begin
  i := 0;
  while (i < dlNumVecs) and (dlVecBits[i] <> bits) do
  begin
    invariant (i >= 0) and (i <= dlNumVecs);
    decreases dlNumVecs - i;
    i := i + 1;
  end;
  if i > 15 then
    exit;
  dlVecBits[i] := bits;
  dlVecAbi[i] := abi;
  dlVecPref[i] := pref;
  if i = dlNumVecs then
    dlNumVecs := dlNumVecs + 1;
end;

function parseNum(const s: string): int64;
var
  i: longint;
  v: int64;
begin
  v := 0;
  for i := 1 to length(s) do
    if (s[i] >= '0') and (s[i] <= '9') then
      v := v * 10 + ord(s[i]) - ord('0');
  parseNum := v;
end;

{ A layout spec "i8:8:32": letter 'i', number '8', fields '8', '32'. }
procedure parseSpec(const spec: string; var num: string; var f: TSpecFields;
                    var nf: longint);
var
  i: longint;
  part: string;
  first: boolean;
begin
  num := '';
  nf := 0;
  part := '';
  first := true;
  for i := 2 to length(spec) + 1 do
    if (i > length(spec)) or (spec[i] = ':') then
    begin
      if first then
        num := part
      else if nf <= 3 then
      begin
        f[nf] := part;
        nf := nf + 1;
      end;
      first := false;
      part := '';
    end
    else
      part := part + spec[i];
end;

procedure parseDataLayout(const dl: string);
var
  i, start, nf: longint;
  spec, num: string;
  f: TSpecFields;
  abi, pref: int64;
begin
  { LLVM's defaults (none for i1: it takes i8's) }
  dlNumInts := 0;
  setIntAlign(8, 1, 1);
  setIntAlign(16, 2, 2);
  setIntAlign(32, 4, 4);
  setIntAlign(64, 4, 8);
  dlNumVecs := 0;
  setVecAlign(64, 8, 8);
  setVecAlign(128, 16, 16);
  dlPtrSize := 8;
  dlPtrAbi := 8;
  dlPtrPref := 8;
  dlF64Abi := 8;
  dlF64Pref := 8;
  dlAggPref := 8;
  start := 1;
  for i := 1 to length(dl) + 1 do
    if (i > length(dl)) or (dl[i] = '-') then
    begin
      spec := copy(dl, start, i - start);
      start := i + 1;
      if spec = '' then
        continue;
      parseSpec(spec, num, f, nf);
      if nf = 0 then
        continue;
      abi := parseNum(f[0]) div 8;
      pref := abi;
      case spec[1] of
        'i':
          begin
            if nf > 1 then
              pref := parseNum(f[1]) div 8;
            setIntAlign(longint(parseNum(num)), abi, pref);
          end;
        'p':
          if (num = '') or (num = '0') then
          begin
            { p:size:abi[:pref] }
            dlPtrSize := parseNum(f[0]) div 8;
            if nf > 1 then
              dlPtrAbi := parseNum(f[1]) div 8;
            dlPtrPref := dlPtrAbi;
            if nf > 2 then
              dlPtrPref := parseNum(f[2]) div 8;
          end;
        'f':
          if num = '64' then
          begin
            if nf > 1 then
              pref := parseNum(f[1]) div 8;
            dlF64Abi := abi;
            dlF64Pref := pref;
          end;
        'v':
          begin
            if nf > 1 then
              pref := parseNum(f[1]) div 8;
            setVecAlign(longint(parseNum(num)), abi, pref);
          end;
        'a':
          begin
            if nf > 1 then
              pref := parseNum(f[1]) div 8;
            if pref > 0 then
              dlAggPref := pref;
          end;
      else
        ;
      end;
    end;
end;

function intAlign(bits: longint; pref: boolean): int64;
  requires dlNumInts >= 1;
var
  i: longint;
begin
  { the first entry at least as wide, else the widest }
  for i := 0 to dlNumInts - 1 do
    if dlIntBits[i] >= bits then
    begin
      if pref then
        exit(dlIntPref[i]);
      exit(dlIntAbi[i]);
    end;
  if pref then
    intAlign := dlIntPref[dlNumInts - 1]
  else
    intAlign := dlIntAbi[dlNumInts - 1];
end;

function alignTo(n, a: int64): int64;
  requires (n >= 0) and (a >= 1) and (n <= 9223372036854775807 - a);
  ensures (result >= n) and (result < n + a);
begin
  alignTo := (n + a - 1) div a * a;
end;

{ ===================================================================== }
{ Types                                                                 }
{ ===================================================================== }

function newIRType(kind: TIRKind): PIRType;
var
  t: PIRType;
begin
  t := PIRType(arenaAlloc(sizeof(TIRType)));
  t^.kind := kind;
  listInit(t^.fields);
  typeCount := typeCount + 1;
  t^.id := typeCount;
  mapPut(typeById, t^.id, t);
  newIRType := t;
end;

function irInt(bits: longint): PIRType;
var
  t: PIRType;
begin
  t := PIRType(mapGet(intTypes, bits));
  if t <> nil then
    exit(t);
  t := newIRType(ikInt);
  t^.bits := bits;
  t^.text := 'i' + intToStr(bits);
  t^.align := intAlign(bits, false);
  t^.prefAlign := intAlign(bits, true);
  t^.size := alignTo((bits + 7) div 8, t^.align);
  mapPut(intTypes, bits, t);
  irInt := t;
end;

function irArray(n: int64; elem: PIRType): PIRType;
var
  t: PIRType;
begin
  t := newIRType(ikArray);
  t^.count := n;
  t^.elem := elem;
  t^.text := '[' + intToStr(n) + ' x ' + elem^.text + ']';
  t^.align := elem^.align;
  t^.prefAlign := elem^.prefAlign;
  { (bounds that no memory holds: wraps, as the C++ p3's does) }
  {$Q-}
  t^.size := n * elem^.size;
  {$Q+}
  irArray := t;
end;

{ <count x elem>. Its lanes are packed (<8 x i1> is one byte); its
  alignment is the layout's for a vector of that many bits, else the bytes
  it takes rounded up to a power of two (no cap); its size is those bytes
  rounded up to the alignment (<3 x i32> takes 16). }
function irVector(count: int64; elem: PIRType): PIRType;
var
  t: PIRType;
  bits, bytes, align, pref: int64;
  i: longint;
begin
  t := newIRType(ikVector);
  t^.count := count;
  t^.elem := elem;
  t^.text := '<' + intToStr(count) + ' x ' + elem^.text + '>';
  if elem^.kind = ikInt then
    bits := count * elem^.bits
  else
    bits := count * elem^.size * 8;
  bytes := (bits + 7) div 8;
  align := 1;
  while align < bytes do
    align := align * 2;
  pref := align;
  for i := 0 to dlNumVecs - 1 do
    if dlVecBits[i] = bits then
    begin
      align := dlVecAbi[i];
      pref := dlVecPref[i];
    end;
  t^.align := align;
  t^.prefAlign := pref;
  t^.size := alignTo(bytes, align);
  irVector := t;
end;

function irScalableVector(count: int64; elem: PIRType): PIRType;
var
  t: PIRType;
begin
  t := irVector(count, elem);
  t^.scalable := true;
  t^.text := '<vscale x ' + intToStr(count) + ' x ' + elem^.text + '>';
  irScalableVector := t;
end;

function irVectorLike(v: PIRType; elem: PIRType): PIRType;
begin
  if v^.scalable then
    irVectorLike := irScalableVector(v^.count, elem)
  else
    irVectorLike := irVector(v^.count, elem);
end;

{ the lane count as an <n x i32> mask type prints it }
function laneCountText(v: PIRType): string;
begin
  if v^.scalable then
    laneCountText := 'vscale x ' + intToStr(v^.count)
  else
    laneCountText := intToStr(v^.count);
end;


procedure layoutStruct(t: PIRType);
var
  i: longint;
  f: PIRType;
  off, al: int64;
begin
  getmem(t^.offsets, int64(t^.fields.count + 1) * sizeof(int64));
  off := 0;
  al := 1;
  for i := 0 to t^.fields.count - 1 do
  begin
    f := PIRType(listGet(t^.fields, i));
    off := alignTo(off, f^.align);
    {$R-}
    t^.offsets^[i] := off;
    {$R+}
    off := off + f^.size;
    if f^.align > al then
      al := f^.align;
  end;
  t^.align := al;
  t^.size := alignTo(off, al);
  t^.prefAlign := al;
  if dlAggPref > al then
    t^.prefAlign := dlAggPref;
end;

function fieldsText(const fields: TPtrList): string;
var
  s: string;
  i: longint;
begin
  if fields.count = 0 then
    exit('{}');
  s := '{ ';
  for i := 0 to fields.count - 1 do
  begin
    if i > 0 then
      s := s + ', ';
    s := s + PIRType(listGet(fields, i))^.text;
  end;
  fieldsText := s + ' }';
end;

function irStructLit(const fields: TPtrList): PIRType;
var
  t: PIRType;
  i: longint;
begin
  t := newIRType(ikStruct);
  for i := 0 to fields.count - 1 do
    listAdd(t^.fields, listGet(fields, i));
  t^.text := fieldsText(t^.fields);
  layoutStruct(t);
  irStructLit := t;
end;

function irStructNamed(const name: string; const fields: TPtrList): PIRType;
var
  t: PIRType;
  i: longint;
  n: string;
begin
  t := newIRType(ikStruct);
  for i := 0 to fields.count - 1 do
    listAdd(t^.fields, listGet(fields, i));
  { StructType::setName: name, else name.<context-wide counter> }
  n := name;
  while mapHas(structNames, intern(n)^.id) do
  begin
    n := name + '.' + intToStr(structUniqueId);
    structUniqueId := structUniqueId + 1;
  end;
  mapPut(structNames, intern(n)^.id, t);
  t^.name := n;
  t^.named := true;
  t^.text := #4 + intToStr(t^.id) + #4;
  layoutStruct(t);
  irStructNamed := t;
end;

function irFieldOffset(t: PIRType; i: longint): int64;
begin
  {$R-}
  irFieldOffset := t^.offsets^[i];
  {$R+}
end;

function irSameType(a, b: PIRType): boolean;
begin
  irSameType := (a = b) or (a^.text = b^.text);
end;

{ ===================================================================== }
{ Integers of up to 256 bits                                            }
{ ===================================================================== }

{ Is every limb of l one of 32 bits? }
function limbsOk(const l: TLimbs): boolean;
begin
  limbsOk := forall k in 0..7: (l[k] >= 0) and (l[k] <= limbMask);
end;

procedure limbsOfInt(v: int64; var l: TLimbs);
  modifies nothing;
  ensures limbsOk(l);
var
  i: longint;
  fill: int64;
begin
  l[0] := v and limbMask;
  l[1] := (v shr 32) and limbMask;
  fill := 0;
  if v < 0 then
    fill := limbMask;
  for i := 2 to 7 do
  begin
    invariant forall k in 0..i - 1: (l[k] >= 0) and (l[k] <= limbMask);
    l[i] := fill;
  end;
end;

{ the low 64 bits as an int64 }
function limbsToInt(const l: TLimbs): int64;
begin
  { the shift sets the sign bit for large unsigned values; the compiler's
    own overflow checks must not fire here }
  {$Q-}{$R-}
  limbsToInt := (l[1] shl 32) or l[0];
  {$Q+}{$R+}
end;

function limbBit(const l: TLimbs; i: longint): boolean;
  modifies nothing;
  requires (i >= 0) and (i <= 255);
begin
  limbBit := ((l[i div 32] shr (i mod 32)) and 1) <> 0;
end;

{ x or y, and x with the bits not in mask set: a limb again (apart, so that
  p3 verify looks at the bits of one operation at a time) }
function limbOr(x, y: int64): int64;
  modifies nothing;
  requires (x >= 0) and (x <= limbMask) and (y >= 0) and (y <= limbMask);
  ensures (result >= 0) and (result <= limbMask);
begin
  limbOr := (x or y) and limbMask; { (the mask changes nothing: it is a bound to prove) }
end;

function limbFill(x, mask: int64): int64;
  modifies nothing;
  requires (x >= 0) and (x <= limbMask) and (mask >= 0) and (mask <= limbMask);
  ensures (result >= 0) and (result <= limbMask);
begin
  limbFill := (x and mask) or (limbMask - mask);
end;

{ sign-extends from bit bits-1 }
procedure normalize(var l: TLimbs; bits: longint);
  modifies nothing;
  requires limbsOk(l) and (bits >= 1);
  ensures limbsOk(l);
var
  i, limb, off: longint;
  neg: boolean;
  mask: int64;
begin
  if bits >= 256 then
    exit;
  neg := limbBit(l, bits - 1);
  limb := bits div 32;
  off := bits mod 32;
  if off > 0 then
  begin
    mask := (int64(1) shl off) - 1;
    if neg then
      l[limb] := limbFill(l[limb], mask)
    else
      l[limb] := l[limb] and mask;
    limb := limb + 1;
  end;
  for i := limb to 7 do
  begin
    invariant limbsOk(l);
    if neg then
      l[i] := limbMask
    else
      l[i] := 0;
  end;
end;

procedure zeroExtend(var l: TLimbs; bits: longint);
  modifies nothing;
  requires limbsOk(l) and (bits >= 0);
  ensures limbsOk(l);
var
  i, limb, off: longint;
begin
  if bits >= 256 then
    exit;
  limb := bits div 32;
  off := bits mod 32;
  if off > 0 then
  begin
    l[limb] := l[limb] and ((int64(1) shl off) - 1);
    limb := limb + 1;
  end;
  for i := limb to 7 do
  begin
    invariant limbsOk(l);
    l[i] := 0;
  end;
end;

procedure limbsAdd(const a, b: TLimbs; var r: TLimbs);
  modifies nothing;
  requires limbsOk(a) and limbsOk(b);
  ensures limbsOk(r);
var
  i: longint;
  s, carry: int64;
begin
  carry := 0;
  for i := 0 to 7 do
  begin
    invariant (carry >= 0) and (carry <= 1);
    invariant forall k in 0..i - 1: (r[k] >= 0) and (r[k] <= limbMask);
    s := a[i] + b[i] + carry;
    r[i] := s and limbMask;
    carry := s shr 32;
  end;
end;

procedure limbsNot(const a: TLimbs; var r: TLimbs);
  modifies nothing;
  requires limbsOk(a);
  ensures limbsOk(r);
var
  i: longint;
begin
  for i := 0 to 7 do
  begin
    invariant forall k in 0..i - 1: (r[k] >= 0) and (r[k] <= limbMask);
    r[i] := limbMask - a[i];
  end;
end;

procedure limbsNeg(const a: TLimbs; var r: TLimbs);
  modifies nothing;
  requires limbsOk(a);
  ensures limbsOk(r);
var
  one, t: TLimbs;
begin
  limbsNot(a, t);
  limbsOfInt(1, one);
  limbsAdd(t, one, r);
end;

procedure limbsSub(const a, b: TLimbs; var r: TLimbs);
  modifies nothing;
  requires limbsOk(a) and limbsOk(b);
  ensures limbsOk(r);
var
  nb: TLimbs;
begin
  limbsNeg(b, nb);
  limbsAdd(a, nb, r);
end;

procedure limbsMul(const a, b: TLimbs; var r: TLimbs);
  modifies nothing;
  requires limbsOk(a) and limbsOk(b);
  ensures limbsOk(r);
var
  acc, da, db: array[0..15] of int64; { 16-bit digits }
  i, j: longint;
  carry: int64;
begin
  for i := 0 to 7 do
  begin
    invariant forall k in 0..2 * i - 1: (da[k] >= 0) and (da[k] <= 65535) and (db[k] >= 0) and (db[k] <= 65535);
    da[2 * i] := a[i] and 65535;
    da[2 * i + 1] := a[i] shr 16;
    db[2 * i] := b[i] and 65535;
    db[2 * i + 1] := b[i] shr 16;
  end;
  for i := 0 to 15 do
  begin
    invariant forall k in 0..i - 1: acc[k] = 0;
    acc[i] := 0;
  end;
  for i := 0 to 15 do
  begin
    invariant forall k in 0..15: (acc[k] >= 0) and (acc[k] <= 65535);
    carry := 0;
    for j := 0 to 15 - i do
    begin
      invariant (carry >= 0) and (carry <= 65535);
      invariant forall k in 0..15: (acc[k] >= 0) and (acc[k] <= 65535);
      carry := carry + acc[i + j] + da[i] * db[j];
      acc[i + j] := carry and 65535;
      carry := carry shr 16;
    end;
  end;
  for i := 0 to 7 do
  begin
    invariant forall k in 0..i - 1: (r[k] >= 0) and (r[k] <= limbMask);
    r[i] := acc[2 * i] or (acc[2 * i + 1] shl 16);
  end;
end;

procedure limbsShl1(var t: TLimbs);
  modifies nothing;
  requires limbsOk(t);
  ensures limbsOk(t);
var
  j: longint;
begin
  for j := 7 downto 1 do
  begin
    invariant limbsOk(t);
    t[j] := limbOr((t[j] shl 1) and limbMask, t[j - 1] shr 31);
  end;
  t[0] := (t[0] shl 1) and limbMask;
end;

procedure limbsShl(const a: TLimbs; n: longint; var r: TLimbs);
  modifies nothing;
  requires limbsOk(a);
  ensures limbsOk(r);
var
  i: longint;
  t: TLimbs;
begin
  t := a;
  for i := 1 to n do
  begin
    invariant limbsOk(t);
    limbsShl1(t);
  end;
  r := t;
end;

procedure limbsLshr(const a: TLimbs; n: longint; var r: TLimbs);
  modifies nothing;
  requires limbsOk(a);
  ensures limbsOk(r);
var
  i, j: longint;
  t: TLimbs;
begin
  t := a;
  for i := 1 to n do
  begin
    invariant limbsOk(t);
    for j := 0 to 6 do
    begin
      invariant limbsOk(t);
      t[j] := limbOr(t[j] shr 1, (t[j + 1] and 1) shl 31);
    end;
    t[7] := t[7] shr 1;
  end;
  r := t;
end;

function limbsIsZero(const a: TLimbs): boolean;
var
  i: longint;
begin
  for i := 0 to 7 do
    if a[i] <> 0 then
      exit(false);
  limbsIsZero := true;
end;

function limbsUCmp(const a, b: TLimbs): longint;
  modifies nothing;
var
  i: longint;
begin
  for i := 7 downto 0 do
  begin
    if a[i] < b[i] then
      exit(-1);
    if a[i] > b[i] then
      exit(1);
  end;
  limbsUCmp := 0;
end;

function limbsNegative(const a: TLimbs): boolean;
begin
  limbsNegative := a[7] >= 2147483648;
end;

function limbsSCmp(const a, b: TLimbs): longint;
var
  na, nb: boolean;
begin
  na := limbsNegative(a);
  nb := limbsNegative(b);
  if na and not nb then
    exit(-1);
  if nb and not na then
    exit(1);
  limbsSCmp := limbsUCmp(a, b);
end;

{ unsigned division of 256-bit values; b <> 0 }
procedure limbsUDivRem(const a, b: TLimbs; var q, r: TLimbs);
  modifies nothing;
  requires limbsOk(a) and limbsOk(b);
  ensures limbsOk(q) and limbsOk(r);
var
  i: longint;
  t: TLimbs;
begin
  limbsOfInt(0, q);
  limbsOfInt(0, r);
  for i := 255 downto 0 do
  begin
    invariant limbsOk(q) and limbsOk(r);
    limbsShl1(r);
    if limbBit(a, i) then
      r[0] := limbOr(r[0], 1);
    if limbsUCmp(r, b) >= 0 then
    begin
      limbsSub(r, b, t);
      r := t;
      q[i div 32] := limbOr(q[i div 32], int64(1) shl (i mod 32));
    end;
  end;
end;

function limbsToDecimal(const a: TLimbs): string;
var
  t: TLimbs;
  s: string;
  i: longint;
  rem, x: int64;
  neg: boolean;
begin
  t := a;
  neg := limbsNegative(t);
  if neg then
    limbsNeg(t, t);
  s := '';
  repeat
    rem := 0;
    for i := 7 downto 0 do
    begin
      x := rem * limbBase + t[i];
      t[i] := x div 10;
      rem := x mod 10;
    end;
    s := chr(ord('0') + rem) + s;
  until limbsIsZero(t);
  if neg then
    s := '-' + s;
  limbsToDecimal := s;
end;

{ ===================================================================== }
{ Doubles as LLVM prints them                                           }
{ ===================================================================== }

{ Is b a number in base 2^32 with room for one more digit? }
function bigNumOk(const b: TBigNum): boolean;
begin
  bigNumOk := (b.n >= 0) and (b.n <= 127) and
              (forall k in 0..b.n - 1: (b.d[k] >= 0) and (b.d[k] <= limbMask));
end;

procedure bigSet(var b: TBigNum; v: int64);
  ensures bigNumOk(b) and (b.n <= 2);
begin
  b.d[0] := v and limbMask;
  b.d[1] := (v shr 32) and limbMask;
  b.n := 2;
  while (b.n > 0) and (b.d[b.n - 1] = 0) do
  begin
    invariant bigNumOk(b) and (b.n <= 2);
    decreases b.n;
    b.n := b.n - 1;
  end;
end;

procedure bigMulSmall(var b: TBigNum; m: int64);
  requires bigNumOk(b) and (m >= 1) and (m <= 65535);
  ensures (b.n >= 0) and (b.n <= 128);
  ensures forall k in 0..b.n - 1: (b.d[k] >= 0) and (b.d[k] <= limbMask);
var
  i: longint;
  carry: int64;
begin
  carry := 0;
  for i := 0 to b.n - 1 do
  begin
    invariant (carry >= 0) and (carry < m);
    invariant forall k in 0..b.n - 1: (b.d[k] >= 0) and (b.d[k] <= limbMask);
    carry := carry + b.d[i] * m;
    b.d[i] := carry and limbMask;
    carry := carry shr 32;
  end;
  while carry > 0 do
  begin
    invariant (carry >= 0) and (carry <= limbMask) and (b.n >= 0) and (b.n <= 128);
    invariant (carry > 0) implies (b.n <= 127);
    invariant forall k in 0..b.n - 1: (b.d[k] >= 0) and (b.d[k] <= limbMask);
    decreases carry;
    b.d[b.n] := carry and limbMask;
    b.n := b.n + 1;
    carry := carry shr 32;
  end;
end;

function bigDivSmall(var b: TBigNum; m: int64): int64;
  requires (b.n >= 0) and (b.n <= 128) and (m >= 1) and (m <= 65535);
  requires forall k in 0..b.n - 1: (b.d[k] >= 0) and (b.d[k] <= limbMask);
  ensures (result >= 0) and (result < m);
  ensures (b.n >= 0) and (b.n <= 128);
  ensures forall k in 0..b.n - 1: (b.d[k] >= 0) and (b.d[k] <= limbMask);
var
  i: longint;
  rem, x: int64;
begin
  rem := 0;
  for i := b.n - 1 downto 0 do
  begin
    invariant (rem >= 0) and (rem < m);
    invariant forall k in 0..b.n - 1: (b.d[k] >= 0) and (b.d[k] <= limbMask);
    x := rem * limbBase + b.d[i];
    b.d[i] := x div m;
    rem := x mod m;
  end;
  while (b.n > 0) and (b.d[b.n - 1] = 0) do
  begin
    invariant (b.n >= 0) and (b.n <= 128);
    invariant forall k in 0..b.n - 1: (b.d[k] >= 0) and (b.d[k] <= limbMask);
    decreases b.n;
    b.n := b.n - 1;
  end;
  bigDivSmall := rem;
end;

function bigActiveBits(const b: TBigNum): longint;
  requires (b.n >= 0) and (b.n <= 128);
  ensures (result >= 0) and (result <= 4096);
var
  top: int64;
  bits: longint;
begin
  if b.n = 0 then
    exit(0);
  top := b.d[b.n - 1];
  bits := 0;
  while (top > 0) and (bits < 32) do
  begin
    invariant (bits >= 0) and (bits <= 32);
    decreases 32 - bits;
    bits := bits + 1;
    top := top shr 1;
  end;
  bigActiveBits := (b.n - 1) * 32 + bits;
end;

{ APFloat's AdjustToPrecision on the digits (least significant first) }
procedure adjustDigits(var buf: string; var exp: longint; prec: longint);
  requires (prec >= 1) and (length(buf) <= 100000);
  requires (exp >= -100000) and (exp <= 100000);
  requires forall k in 1..length(buf): (buf[k] >= '0') and (buf[k] <= '9');
var
  n, first, i: longint;
begin
  n := length(buf);
  if n <= prec then
    exit;
  first := n - prec + 1; { the first significant digit (1-based) }
  if buf[first - 1] < '5' then
  begin
    while (first <= n) and (buf[first] = '0') do
    begin
      invariant (first >= 1) and (first <= n + 1);
      decreases n - first;
      first := first + 1;
    end;
    exp := exp + first - 1;
    buf := copy(buf, first, length(buf));
    exit;
  end;
  i := first;
  while i <= n do
  begin
    invariant (i = first) and (i >= 1) and (i <= n + 1) and (length(buf) = n);
    invariant forall k in 1..n: (buf[k] >= '0') and (buf[k] <= '9');
    decreases n - i;
    if buf[i] = '9' then
      first := first + 1
    else
    begin
      buf[i] := chr(ord(buf[i]) + 1);
      break;
    end;
    i := i + 1;
  end;
  if first > n then
  begin
    exp := exp + first - 1;
    buf := '1';
    exit;
  end;
  exp := exp + first - 1;
  buf := copy(buf, first, length(buf));
end;

{ APFloat::toString(Str, 6, 0, false) of mant * 2^exp (mant > 0) }
function apfloatString(mant: int64; exp: longint): string;
var
  sig: TBigNum;
  i, bits, tens, nd, req: longint;
  buf, s, ebuf: string;
  d: int64;
  inTrail: boolean;
begin
  { drop trailing binary zeros }
  while (mant and 1) = 0 do
  begin
    mant := mant shr 1;
    exp := exp + 1;
  end;
  bigSet(sig, mant);
  if exp > 0 then
  begin
    for i := 1 to exp do
      bigMulSmall(sig, 2);
    exp := 0;
  end
  else if exp < 0 then
    { N * 2^-e = N * 5^e * 10^-e }
    for i := 1 to -exp do
      bigMulSmall(sig, 5);
  { AdjustToPrecision on the significand }
  bits := bigActiveBits(sig);
  req := (6 * 196 + 58) div 59;
  if bits > req then
  begin
    tens := (bits - req) * 59 div 196;
    if tens > 0 then
    begin
      exp := exp + tens;
      for i := 1 to tens do
        d := bigDivSmall(sig, 10);
    end;
  end;
  { the digits, least significant first, trailing zeros dropped }
  buf := '';
  inTrail := true;
  while sig.n > 0 do
  begin
    d := bigDivSmall(sig, 10);
    if inTrail and (d = 0) then
      exp := exp + 1
    else
    begin
      buf := buf + chr(ord('0') + d);
      inTrail := false;
    end;
  end;
  adjustDigits(buf, exp, 6);
  nd := length(buf);
  exp := exp + nd - 1;
  s := buf[nd] + '.';
  for i := nd - 1 downto 1 do
    s := s + buf[i];
  for i := 1 to 6 - nd + 1 do
    s := s + '0';
  s := s + 'e';
  if exp >= 0 then
    s := s + '+'
  else
  begin
    s := s + '-';
    exp := -exp;
  end;
  ebuf := intToStr(exp);
  if length(ebuf) < 2 then
    ebuf := '0' + ebuf;
  apfloatString := s + ebuf;
end;

function hexDigit(v: longint): char;
  requires (v >= 0) and (v <= 15);
begin
  if v < 10 then
    hexDigit := chr(ord('0') + v)
  else
    hexDigit := chr(ord('A') + v - 10);
end;

function hexValue(c: char): longint;
begin
  if c <= '9' then
    hexValue := ord(c) - ord('0')
  else
    hexValue := ord(c) - ord('A') + 10;
end;

function fpBits(x: double): int64;
var
  o: TDoubleOverlay;
begin
  o.d := x;
  fpBits := o.bits;
end;

function fpOfBits(b: int64): double;
var
  o: TDoubleOverlay;
begin
  o.bits := b;
  fpOfBits := o.d;
end;

function isNaNBits(b: int64): boolean;
begin
  isNaNBits := (((b shr 52) and 2047) = 2047) and ((b and 4503599627370495) <> 0);
end;

{ an infinity or a NaN, as LLVM 23 writes it: +inf, +qnan, or the payload
  (without the quiet bit) of another quiet or signaling NaN }
function nonFiniteText(b: int64): string;
const
  quietBit = 2251799813685248; { bit 51 }
var
  payload: int64;
  quiet: boolean;
  sign, digits: string;
begin
  if b < 0 then
    sign := '-'
  else
    sign := '+';
  if (b and 4503599627370495) = 0 then
    exit(sign + 'inf');
  quiet := (b and quietBit) <> 0;
  payload := b and (quietBit - 1);
  if quiet and (payload = 0) then
    exit(sign + 'qnan');
  digits := '';
  repeat
    digits := hexDigit(longint(payload and 15)) + digits;
    payload := payload shr 4;
  until payload = 0;
  if quiet then
    nonFiniteText := sign + 'nan(0x' + digits + ')'
  else
    nonFiniteText := sign + 'snan(0x' + digits + ')';
end;

{ the text of a double constant: exponential if it reads back exactly,
  else hexadecimal }
function doubleText(x: double): string; forward;

function fpText(x: double; isFloat: boolean): string;
var
  sg: single;
  sgBits: cardinal absolute sg;
  b, mant: int64;
  e: longint;
  s: string;
  back: double;
  ok: boolean;
begin
  b := fpBits(x);
  e := longint((b shr 52) and 2047);
  mant := b and 4503599627370495;
  if e = 2047 then
    exit(nonFiniteText(b));
  begin
    if (e = 0) and (mant = 0) then
      s := '0.000000e+00'
    else if e = 0 then
      s := apfloatString(mant, -1074)
    else
      s := apfloatString(mant or 4503599627370496, e - 1075);
    if b < 0 then
      s := '-' + s;
    back := sysStrToReal(s, ok);
    if isFloat and ok then
      back := double(single(back)); { read back as a float }
    if ok and ((fpBits(back) = b) or ((e = 0) and (mant = 0))) then
      exit(s);
  end;
  { all the digits: LLVM rejects a shorter f0x literal (8 for a float) }
  if isFloat then
  begin
    sg := x;
    b := sgBits;
    s := '';
    for e := 1 to 8 do
    begin
      s := hexDigit(longint(b and 15)) + s;
      b := b shr 4;
    end;
    fpText := 'f0x' + s;
    exit;
  end;
  s := '';
  for e := 1 to 16 do
  begin
    s := hexDigit(longint(b and 15)) + s;
    b := b shr 4;
  end;
  fpText := 'f0x' + s;
end;

function doubleText(x: double): string;
begin
  doubleText := fpText(x, false);
end;

{ ===================================================================== }
{ Constants                                                             }
{ ===================================================================== }

function irV(t: PIRType; const v: string): TV;
var
  r: TV;
begin
  r.t := t;
  r.v := v;
  r.kind := vkInst;
  r.agg := nil;
  r.live := nil;
  r.fn := nil;
  r.inGlobal := false;
  r.fp := 0.0;
  r.rKnown := false;
  r.rLo := 0;
  r.rHi := 0;
  r.fpNonNeg := false;
  r.fpNonZero := false;
  r.fpMinPos := 0.0;
  r.knownClass := nil;
  limbsOfInt(0, r.limbs);
  irV := r;
end;

function intText(t: PIRType; const l: TLimbs): string;
begin
  if t^.bits = 1 then
  begin
    if (l[0] and 1) <> 0 then
      intText := 'true'
    else
      intText := 'false';
  end
  else if t^.bits <= 64 then
    intText := intToStr(limbsToInt(l))
  else
    intText := limbsToDecimal(l);
end;

function irConstLimbs(t: PIRType; const l: TLimbs): TV;
var
  r: TV;
begin
  r := irV(t, '');
  r.kind := vkInt;
  r.limbs := l;
  normalize(r.limbs, t^.bits);
  r.v := intText(t, r.limbs);
  if (t^.bits <= 64) and not irNoCheckElision then
  begin
    r.rKnown := true;
    r.rLo := limbsToInt(r.limbs);
    r.rHi := r.rLo;
  end;
  irConstLimbs := r;
end;

function irConstInt(t: PIRType; v: int64): TV;
var
  l: TLimbs;
  r: TV;
begin
  limbsOfInt(v, l);
  r := irConstLimbs(t, l);
  if not irNoCheckElision then
  begin
    r.rKnown := true;
    r.rLo := v;
    r.rHi := v;
  end;
  irConstInt := r;
end;

function irConstBool(b: boolean): TV;
begin
  if b then
    irConstBool := irConstInt(irI1, 1)
  else
    irConstBool := irConstInt(irI1, 0);
end;

function irConstFP(t: PIRType; x: double): TV;
var
  r: TV;
begin
  if t = irFloatT then
  begin
    x := double(single(x));
    r := irV(irFloatT, fpText(x, true));
  end
  else
    r := irV(irDoubleT, doubleText(x));
  r.kind := vkFP;
  r.fp := x;
  if x = x then
  begin
    r.fpNonNeg := x >= 0.0;
    r.fpNonZero := x <> 0.0;
    if x > 0.0 then
      r.fpMinPos := x;
  end;
  irConstFP := r;
end;

function irConstDouble(x: double): TV;
begin
  irConstDouble := irConstFP(irDoubleT, x);
end;

function irConstFloat(x: double): TV;
begin
  irConstFloat := irConstFP(irFloatT, x);
end;

function irNull: TV;
var
  r: TV;
begin
  r := irV(irPtrT, 'null');
  r.kind := vkNull;
  irNull := r;
end;

function irConstIntToPtr(n: int64): TV;
var
  r: TV;
begin
  if n = 0 then { the constant folder gives null }
    exit(irNull);
  r := irV(irPtrT, 'inttoptr (i64 ' + intToStr(n) + ' to ptr)');
  r.kind := vkConstExpr;
  irConstIntToPtr := r;
end;

function irZero(t: PIRType): TV;
var
  r: TV;
begin
  case t^.kind of
    ikInt: exit(irConstInt(t, 0));
    ikDouble: exit(irConstDouble(0.0));
    ikFloat: exit(irConstFloat(0.0));
    ikPtr: exit(irNull);
  else
    ;
  end;
  r := irV(t, 'zeroinitializer');
  r.kind := vkZero;
  irZero := r;
end;

function irUndef(t: PIRType): TV;
var
  r: TV;
begin
  r := irV(t, 'undef');
  r.kind := vkUndef;
  irUndef := r;
end;

function irPoison(t: PIRType): TV;
var
  r: TV;
begin
  r := irV(t, 'poison');
  r.kind := vkPoison;
  irPoison := r;
end;

function irIsConst(const v: TV): boolean;
begin
  irIsConst := v.kind <> vkInst;
end;

function irIsConstInt(const v: TV; var value: int64): boolean;
begin
  irIsConstInt := false;
  if (v.kind <> vkInt) or (v.t^.bits > 64) then
    exit;
  value := limbsToInt(v.limbs);
  irIsConstInt := true;
end;

function irIsNullValue(const v: TV): boolean;
begin
  case v.kind of
    vkInt: irIsNullValue := limbsIsZero(v.limbs);
    vkFP: irIsNullValue := fpBits(v.fp) = 0;
    vkNull, vkZero: irIsNullValue := true;
  else
    irIsNullValue := false;
  end;
end;

function irBox(const v: TV): PTVBox;
var
  b: PTVBox;
begin
  b := PTVBox(arenaAlloc(sizeof(TV)));
  b^ := v;
  irBox := b;
end;

{ A text of any length: itself if short, else an atom marker. }
function atomText(const b: TBuf): string;
var
  box: PBufBox;
  s: string;
  i: longint;
begin
  if b.len <= 200 then
  begin
    s := '';
    for i := 0 to longint(b.len) - 1 do
      s := s + bufCharAt(b, i);
    exit(s);
  end;
  box := PBufBox(arenaAlloc(sizeof(TBuf)));
  bufInit(box^);
  bufAddChars(box^, b.data, 0, b.len);
  listAdd(atoms, box);
  atomText := #2 + intToStr(atoms.count) + #2;
end;

procedure addCString(var b: TBuf; p: PCharArray; start, count: int64);
var
  i: int64;
  c: char;
begin
  bufAdd(b, 'c"');
  {$R-}
  for i := start to start + count - 1 do
  begin
    c := p^[i];
    if c = '\' then
      bufAdd(b, '\\')
    else if (c >= ' ') and (c <= '~') and (c <> '"') then
      bufAddChar(b, c)
    else
    begin
      bufAddChar(b, '\');
      bufAddChar(b, hexDigit(ord(c) shr 4));
      bufAddChar(b, hexDigit(ord(c) and 15));
    end;
  end;
  {$R+}
  bufAddChar(b, '"');
end;

function allKind(const elems: TPtrList; kind: TValueKind): boolean;
var
  i: longint;
begin
  for i := 0 to elems.count - 1 do
    if PTVBox(listGet(elems, i))^.kind <> kind then
      exit(false);
  allKind := true;
end;

function allNull(const elems: TPtrList): boolean;
var
  i: longint;
begin
  for i := 0 to elems.count - 1 do
    if not irIsNullValue(PTVBox(listGet(elems, i))^) then
      exit(false);
  allNull := true;
end;

function makeAgg(t: PIRType; const elems: TPtrList; const text: TBuf): TV;
var
  r: TV;
  l: PPtrList;
  i: longint;
begin
  r := irV(t, atomText(text));
  r.kind := vkAgg;
  l := PPtrList(arenaAlloc(sizeof(TPtrList)));
  listInit(l^);
  for i := 0 to elems.count - 1 do
    listAdd(l^, listGet(elems, i));
  r.agg := l;
  makeAgg := r;
end;

{ the canonical form of an aggregate with these elements, or false }
function simpleAgg(t: PIRType; const elems: TPtrList; var r: TV): boolean;
begin
  simpleAgg := true;
  if elems.count = 0 then
    r := irZero(t)
  else if allKind(elems, vkUndef) then
    r := irUndef(t)
  else if allKind(elems, vkPoison) then
    r := irPoison(t)
  else if allNull(elems) then
    r := irZero(t)
  else
    simpleAgg := false;
end;

function irConstArray(t: PIRType; const elems: TPtrList): TV;
var
  b, bytes: TBuf;
  i: longint;
  e: PTVBox;
  r: TV;
begin
  if simpleAgg(t, elems, r) then
    exit(r);
  bufInit(b);
  if (t^.elem^.kind = ikInt) and (t^.elem^.bits = 8) and allKind(elems, vkInt) then
  begin
    { a ConstantDataArray of i8 prints as a string }
    bufInit(bytes);
    for i := 0 to elems.count - 1 do
      bufAddChar(bytes, chr(PTVBox(listGet(elems, i))^.limbs[0] and 255));
    addCString(b, bytes.data, 0, bytes.len);
    bufFree(bytes);
  end
  else
  begin
    bufAddChar(b, '[');
    for i := 0 to elems.count - 1 do
    begin
      e := PTVBox(listGet(elems, i));
      if i > 0 then
        bufAdd(b, ', ');
      bufAdd(b, t^.elem^.text + ' ');
      bufAdd(b, e^.v);
    end;
    bufAddChar(b, ']');
  end;
  irConstArray := makeAgg(t, elems, b);
  bufFree(b);
end;

function irConstStruct(t: PIRType; const elems: TPtrList): TV;
var
  b: TBuf;
  i: longint;
  r: TV;
begin
  if simpleAgg(t, elems, r) then
    exit(r);
  bufInit(b);
  bufAdd(b, '{ ');
  for i := 0 to elems.count - 1 do
  begin
    if i > 0 then
      bufAdd(b, ', ');
    bufAdd(b, PIRType(listGet(t^.fields, i))^.text + ' ');
    bufAdd(b, PTVBox(listGet(elems, i))^.v);
  end;
  bufAdd(b, ' }');
  irConstStruct := makeAgg(t, elems, b);
  bufFree(b);
end;

function irConstBytes(p: PCharArray; start, count: int64): TV;
var
  elems: TPtrList;
  i: int64;
  b: TBuf;
  zero: boolean;
begin
  listInit(elems);
  { a large one is kept as its text only, not as an element for each byte:
    it is only ever a global's initializer }
  if count > 4096 then
  begin
    zero := true;
    {$R-}
    for i := start to start + count - 1 do
      if p^[i] <> #0 then
      begin
        zero := false;
        break;
      end;
    {$R+}
    if zero then
      irConstBytes := irZero(irArray(count, irI8))
    else
    begin
      bufInit(b);
      addCString(b, p, start, count);
      irConstBytes := makeAgg(irArray(count, irI8), elems, b);
      bufFree(b);
    end;
    exit;
  end;
  {$R-}
  for i := start to start + count - 1 do
    listAdd(elems, irBox(irConstInt(irI8, ord(p^[i]))));
  {$R+}
  irConstBytes := irConstArray(irArray(count, irI8), elems);
  listFree(elems);
end;

{ The elements of a constant aggregate: a new list of PTVBox. }
procedure aggElements(const v: TV; var elems: TPtrList);
var
  i, n: longint;
  ft: PIRType;
begin
  listInit(elems);
  if v.t^.kind = ikStruct then
    n := v.t^.fields.count
  else
    n := longint(v.t^.count);
  for i := 0 to n - 1 do
  begin
    if v.t^.kind = ikStruct then
      ft := PIRType(listGet(v.t^.fields, i))
    else
      ft := v.t^.elem;
    case v.kind of
      vkAgg: listAdd(elems, listGet(PPtrList(v.agg)^, i));
      vkUndef: listAdd(elems, irBox(irUndef(ft)));
      vkPoison: listAdd(elems, irBox(irPoison(ft)));
    else
      listAdd(elems, irBox(irZero(ft)));
    end;
  end;
end;

function aggOf(t: PIRType; const elems: TPtrList): TV;
begin
  if t^.kind = ikStruct then
    aggOf := irConstStruct(t, elems)
  else
    aggOf := irConstArray(t, elems);
end;

{ ===================================================================== }
{ Names                                                                 }
{ ===================================================================== }

{ as LLVM prints a name: plain if it is a valid identifier, else quoted }
function quotedName(const name: string): string;
var
  i: longint;
  c: char;
  plain: boolean;
  s: string;
begin
  plain := (name <> '') and not ((name[1] >= '0') and (name[1] <= '9'));
  for i := 1 to length(name) do
  begin
    c := name[i];
    if not (((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or
            ((c >= '0') and (c <= '9')) or (c = '.') or (c = '_') or
            (c = '-')) then
      plain := false;
  end;
  if plain then
    exit(name);
  s := '"';
  for i := 1 to length(name) do
  begin
    c := name[i];
    if c = '\' then
      s := s + '\\'
    else if (c >= ' ') and (c <= '~') and (c <> '"') then
      s := s + c
    else
      s := s + '\' + hexDigit(ord(c) shr 4) + hexDigit(ord(c) and 15);
  end;
  quotedName := s + '"';
end;

{ a module-level name made unique: name, name.1, name.2 ... }
function uniqueGlobalName(const name: string): string;
var
  n: string;
begin
  n := name;
  while mapHas(moduleNames, intern(n)^.id) do
  begin
    moduleLastUnique := moduleLastUnique + 1;
    n := name + '.' + intToStr(moduleLastUnique);
  end;
  mapPut(moduleNames, intern(n)^.id, intern(n));
  uniqueGlobalName := n;
end;

{ a function-level name made unique: name, name1, name2 ... ('' stays '') }
function uniqueLocal(f: PIRFunc; const name: string): string;
var
  n: string;
begin
  if name = '' then
    exit('');
  n := name;
  while mapHas(f^.names, intern(n)^.id) do
  begin
    f^.lastUnique := f^.lastUnique + 1;
    n := name + intToStr(f^.lastUnique);
  end;
  mapPut(f^.names, intern(n)^.id, intern(n));
  uniqueLocal := n;
end;

{ ===================================================================== }
{ Module                                                                }
{ ===================================================================== }

procedure irInit(const sourceName, triple, dataLayout: string);
var
  fields: TPtrList;
begin
  mapInit(intTypes);
  mapInit(typeById);
  mapInit(structNames);
  mapInit(globalByName);
  mapInit(funcByName);
  mapInit(moduleNames);
  listInit(irAsmBlocks);
  listInit(globals);
  listInit(funcs);
  listInit(atoms);
  structUniqueId := 0;
  typeCount := 0;
  moduleLastUnique := 0;
  listInit(metas);
  mapInit(metaByText);
  listInit(namedMetas);
  curLoc := nil;
  branchWeights := nil;
  invariantLoadMeta := nil;
  modSource := sourceName;
  modTriple := triple;
  modLayout := dataLayout;
  parseDataLayout(dataLayout);
  irVoidT := newIRType(ikVoid);
  irVoidT^.text := 'void';
  irI1 := irInt(1);
  irI8 := irInt(8);
  irI16 := irInt(16);
  irI32 := irInt(32);
  irI64 := irInt(64);
  irI256 := irInt(256);
  irDoubleT := newIRType(ikDouble);
  irDoubleT^.text := 'double';
  irDoubleT^.size := 8;
  irDoubleT^.align := dlF64Abi;
  irDoubleT^.prefAlign := dlF64Pref;
  irFloatT := newIRType(ikFloat);
  irFloatT^.text := 'float';
  irFloatT^.size := 4;
  irFloatT^.align := 4;
  irFloatT^.prefAlign := 4;
  irPtrT := newIRType(ikPtr);
  irPtrT^.text := 'ptr';
  irPtrT^.size := dlPtrSize;
  irPtrT^.align := dlPtrAbi;
  irPtrT^.prefAlign := dlPtrPref;
  listInit(fields);
  cur := nil;
  curBlock := nil;
end;

function globalValue(g: PGlobal): TV;
var
  r: TV;
begin
  if g^.name = '' then
    r := irV(irPtrT, '@' + #3 + intToStr(g^.id) + #3)
  else
    r := irV(irPtrT, '@' + quotedName(g^.name));
  r.kind := vkGlobal;
  globalValue := r;
end;

function irGlobal(const name, linkage: string; t: PIRType; const init: TV;
                  isConstant, unnamedAddr, isDecl: boolean; align: longint): TV;
var
  g: PGlobal;
begin
  g := PGlobal(arenaAlloc(sizeof(TGlobal)));
  if name = '' then
    g^.name := ''
  else
    g^.name := uniqueGlobalName(name);
  g^.id := globals.count + 1;
  g^.dbg := nil;
  g^.isLocal := (linkage = 'internal') or (linkage = 'private');
  g^.isDecl := isDecl;
  g^.live := false;
  bufInit(g^.text);
  if linkage <> '' then
    bufAdd(g^.text, linkage + ' ');
  g^.linkageLen := longint(g^.text.len);
  g^.dsoLocal := false;
  g^.aligned := align > 0;
  g^.typ := t;
  if irThreadLocal then
    bufAdd(g^.text, 'thread_local ');
  irThreadLocal := false;
  if unnamedAddr then
    bufAdd(g^.text, 'unnamed_addr ');
  if isConstant then
    bufAdd(g^.text, 'constant ')
  else
    bufAdd(g^.text, 'global ');
  bufAdd(g^.text, t^.text);
  if not isDecl then
  begin
    bufAddChar(g^.text, ' ');
    bufAdd(g^.text, init.v);
  end;
  if align > 0 then
    bufAdd(g^.text, ', align ' + intToStr(align));
  listAdd(globals, g);
  if g^.name <> '' then
    mapPut(globalByName, intern(g^.name)^.id, g);
  irGlobal := globalValue(g);
end;

function irFindGlobal(const name: string; var g: TV): boolean;
var
  p: PGlobal;
begin
  p := PGlobal(mapGet(globalByName, intern(name)^.id));
  if p = nil then
    exit(false);
  g := globalValue(p);
  irFindGlobal := true;
end;

procedure irSetGlobalInit(const g: TV; const init: TV);
var
  i: longint;
  p: PGlobal;
begin
  for i := 0 to globals.count - 1 do
  begin
    p := PGlobal(listGet(globals, i));
    if globalValue(p).v = g.v then
    begin
      p^.isDecl := false;
      bufAddChar(p^.text, ' ');
      bufAdd(p^.text, init.v);
      exit;
    end;
  end;
end;

{ The global that g is, or nil }
function globalOf(const g: TV): PGlobal;
var
  i: longint;
begin
  if (g.kind = vkGlobal) and (g.fn = nil) then
    for i := 0 to globals.count - 1 do
      if globalValue(PGlobal(listGet(globals, i))).v = g.v then
        exit(PGlobal(listGet(globals, i)));
  globalOf := nil;
end;

procedure irSetDSOLocal(const g: TV);
var
  p: PGlobal;
  old: TBuf;
begin
  if g.fn <> nil then
  begin
    PIRFunc(g.fn)^.dsoLocal := true;
    exit;
  end;
  p := globalOf(g);
  if p = nil then
    exit;
  if p^.isLocal or p^.dsoLocal then { (LLVM does not print it for a local one) }
    exit;
  p^.dsoLocal := true;
  old := p^.text;
  bufInit(p^.text);
  bufAddChars(p^.text, old.data, 0, p^.linkageLen);
  bufAdd(p^.text, 'dso_local ');
  bufAddChars(p^.text, old.data, p^.linkageLen, old.len - p^.linkageLen);
  bufFree(old);
end;

procedure irAlignGlobal(const g: TV);
var
  p: PGlobal;
begin
  p := globalOf(g);
  if p = nil then
    exit;
  if p^.isDecl or p^.aligned or (p^.typ^.size < 16) then
    exit;
  p^.aligned := true;
  bufAdd(p^.text, ', align 16');
end;

function newFunc(const name: string; ret: PIRType; const params: TPtrList): PIRFunc;
var
  f: PIRFunc;
  i: longint;
  n: string;
begin
  f := PIRFunc(arenaAlloc(sizeof(TIRFunc)));
  n := uniqueGlobalName(name);
  f^.name := '@' + quotedName(n);
  f^.symbol := n;
  f^.callConv := '';
  f^.dsoLocal := false;
  f^.isExternalC := false;
  f^.entry := nil;
  f^.ret := ret;
  f^.retAttrs := '';
  listInit(f^.params);
  listInit(f^.argNames);
  listInit(f^.paramAttrs);
  for i := 0 to params.count - 1 do
  begin
    listAdd(f^.params, listGet(params, i));
    listAdd(f^.argNames, nil);
    listAdd(f^.paramAttrs, nil);
  end;
  listInit(f^.blocks);
  listInit(f^.entryTemps);
  mapInit(f^.names);
  f^.lastUnique := 0;
  f^.nextDef := 0;
  f^.dbg := nil;
  f^.noRaise := false;
  f^.raises := false;
  f^.live := false;
  f^.attrs := '';
  f^.targetAttrs := '';
  f^.extraFeatures := '';
  f^.paramText := '';
  f^.linkage := '';
  listAdd(funcs, f);
  mapPut(funcByName, intern(n)^.id, f);
  newFunc := f;
end;

function irDeclareFunction(const name: string; ret: PIRType; const params: TPtrList;
                           const attrs, paramText: string): PIRFunc;
var
  f: PIRFunc;
begin
  f := newFunc(name, ret, params);
  f^.isDecl := true;
  f^.attrs := attrs;
  f^.paramText := paramText;
  irDeclareFunction := f;
end;

function irFindFunction(const name: string): PIRFunc;
begin
  irFindFunction := PIRFunc(mapGet(funcByName, intern(name)^.id));
end;

function irCreateFunction(const name, linkage: string; ret: PIRType;
                          const params: TPtrList): PIRFunc;
var
  f: PIRFunc;
begin
  f := newFunc(name, ret, params);
  f^.isDecl := false;
  f^.linkage := linkage;
  { nothing unwinds through p3's frames (item 10) }
  f^.attrs := 'nounwind';
  irCreateFunction := f;
end;

procedure irSetArgName(f: PIRFunc; i: longint; const name: string);
begin
  listSet(f^.argNames, i, intern(uniqueLocal(f, name)));
end;

procedure irSetRetAttrs(f: PIRFunc; const attrs: string);
begin
  f^.retAttrs := attrs;
end;

procedure irSetArgAttrs(f: PIRFunc; i: longint; const attrs: string);
begin
  if attrs <> '' then
    listSet(f^.paramAttrs, i, intern(attrs));
end;

procedure irClearArgAttrs(f: PIRFunc; i: longint);
begin
  listSet(f^.paramAttrs, i, nil);
end;

function irArgAttrs(f: PIRFunc; i: longint): string;
begin
  irArgAttrs := '';
  if listGet(f^.paramAttrs, i) <> nil then
    irArgAttrs := nameStr(PName(listGet(f^.paramAttrs, i)));
end;

procedure irAddFuncFeature(f: PIRFunc; const feature: string);
var
  family: longint;
  x86, arm: boolean;
begin
  family := targetFeatureFamily(feature);
  if pos(',+' + feature + ',', ',' + f^.extraFeatures + ',') > 0 then
    exit; { (each once) }
  x86 := (pos('x86_64', modTriple) = 1) or (pos('amd64', modTriple) = 1) or
         isX86Triple(modTriple);
  arm := (pos('aarch64', modTriple) = 1) or (pos('arm64', modTriple) = 1);
  if ((family = 1) and x86) or ((family = 2) and arm) then
  begin
    if f^.extraFeatures <> '' then
      f^.extraFeatures := f^.extraFeatures + ',';
    f^.extraFeatures := f^.extraFeatures + '+' + feature;
  end;
end;

function irArg(f: PIRFunc; i: longint): TV;
begin
  irArg := irV(PIRType(listGet(f^.params, i)),
               '%' + quotedName(nameStr(PName(listGet(f^.argNames, i)))));
end;

function irFuncRef(f: PIRFunc): TV;
var
  r: TV;
begin
  r := irV(irPtrT, f^.name);
  r.kind := vkGlobal;
  r.fn := f;
  irFuncRef := r;
end;

procedure irSetNoRaise(f: PIRFunc);
begin
  f^.noRaise := true;
end;

function irNoRaise(f: PIRFunc): boolean;
begin
  irNoRaise := f^.noRaise;
end;

function irMayRaise: boolean;
begin
  irMayRaise := cur^.raises;
end;

procedure irSetNextCallNoRaise;
begin
  nextCallNoRaise := true;
end;

{ a call of callee is being added to the current function }
procedure noteCall(const callee: TV);
var
  f: PIRFunc;
begin
  if nextCallNoRaise then
  begin
    nextCallNoRaise := false;
    exit;
  end;
  f := PIRFunc(callee.fn);
  if f = nil then
    cur^.raises := true { through a pointer }
  else if (f <> cur) and not f^.noRaise and (copy(f^.name, 1, 6) <> '@llvm.') then
    cur^.raises := true;
end;

{ ===================================================================== }
{ Function bodies                                                       }
{ ===================================================================== }

procedure irBeginBody(f: PIRFunc);
begin
  cur := f;
  curBlock := nil;
  nextCallNoRaise := false;
end;

function irNewBlock(const name: string): PIRBlock;
var
  b: PIRBlock;
begin
  b := PIRBlock(arenaAlloc(sizeof(TIRBlock)));
  b^.name := uniqueLocal(cur, name);
  listInit(b^.insts);
  listInit(b^.preds);
  listInit(b^.pending);
  listAdd(cur^.blocks, b);
  irNewBlock := b;
end;

procedure irSetInsertPoint(b: PIRBlock);
begin
  curBlock := b;
end;

function irInsertBlock: PIRBlock;
begin
  irInsertBlock := curBlock;
end;

function newInst(var res: string; const name: string; hasResult: boolean): PIRInst;
var
  i: PIRInst;
  n: string;
begin
  i := PIRInst(arenaAlloc(sizeof(TIRInst)));
  bufInit(i^.text);
  i^.defId := 0;
  i^.dbgLoc := curLoc;
  i^.tbaa := nil;
  i^.unlikely := false;
  i^.invariantLoad := false;
  i^.inlineFree := false;
  listInit(i^.records);
  res := '';
  if hasResult then
  begin
    n := uniqueLocal(cur, name);
    if n = '' then
    begin
      cur^.nextDef := cur^.nextDef + 1;
      i^.defId := cur^.nextDef;
      res := '%' + #1 + intToStr(i^.defId) + #1;
    end
    else
      res := '%' + quotedName(n);
    bufAdd(i^.text, res + ' = ');
  end;
  newInst := i;
end;

procedure append(i: PIRInst);
var
  k: longint;
begin
  i^.block := curBlock;
  { debug records inserted at the end of the block go before it }
  for k := 0 to curBlock^.pending.count - 1 do
    listAdd(i^.records, listGet(curBlock^.pending, k));
  listClear(curBlock^.pending);
  listAdd(curBlock^.insts, i);
end;

function irConstSplat(vec: PIRType; const scalar: TV): TV;
var
  r: TV;
begin
  if irIsNullValue(scalar) then { not -0.0 }
    exit(irZero(vec));
  if scalar.kind = vkPoison then
    exit(irPoison(vec));
  r := irV(vec, 'splat (' + scalar.t^.text + ' ' + scalar.v + ')');
  r.kind := vkConstExpr;
  irConstSplat := r;
end;

function irSplatInsert(vec: PIRType; const scalar: TV; const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, name, true);
  bufAdd(i^.text, 'insertelement ' + vec^.text + ' poison, ' +
                  scalar.t^.text + ' ' + scalar.v + ', i64 0');
  append(i);
  irSplatInsert := irV(vec, res);
end;

function irSplatShuffle(vec: PIRType; const inserted: TV; const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, name, true);
  bufAdd(i^.text, 'shufflevector ' + vec^.text + ' ' + inserted.v + ', ' +
                  vec^.text + ' poison, <' + laneCountText(vec) +
                  ' x i32> zeroinitializer');
  append(i);
  irSplatShuffle := irV(vec, res);
end;

function irShuffle(const a, b: TV; oneSource: boolean; const maskText, name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, name, true);
  if oneSource then
    bufAdd(i^.text, 'shufflevector ' + a.t^.text + ' ' + a.v + ', ' + a.t^.text +
                    ' poison, <' + intToStr(a.t^.count) + ' x i32> ' + maskText)
  else
    bufAdd(i^.text, 'shufflevector ' + a.t^.text + ' ' + a.v + ', ' + b.t^.text + ' ' +
                    b.v + ', <' + intToStr(a.t^.count) + ' x i32> ' + maskText);
  append(i);
  irShuffle := irV(a.t, res);
end;


{ --- Folding (ConstantFolder) --- }

{ an operation that is in none of the tables: its folding is not modelled }
procedure unknownOp(const what, op: string);
begin
  sysWrite(sysErr, 'p3: internal compiler error: pcir does not know the ' +
           what + ' ''' + op + '''' + #10);
  sysExit(1);
end;

procedure needBinOp(const op: string);
var i: longint;
begin
  for i := 0 to high(irIntOps) do
    if op = irIntOps[i] then
      exit;
  for i := 0 to high(irFPOps) do
    if op = irFPOps[i] then
      exit;
  unknownOp('operation', op);
end;

procedure needNswOp(const op: string);
var i: longint;
begin
  for i := 0 to high(irNswOps) do
    if op = irNswOps[i] then
      exit;
  unknownOp('nsw operation', op);
end;

procedure needCastOp(const op: string);
var i: longint;
begin
  for i := 0 to high(irCastOps) do
    if op = irCastOps[i] then
      exit;
  unknownOp('cast', op);
end;

procedure needICmpPred(const pred: string);
var i: longint;
begin
  for i := 0 to high(irICmpPreds) do
    if pred = irICmpPreds[i] then
      exit;
  unknownOp('icmp predicate', pred);
end;

procedure needFCmpPred(const pred: string);
var i: longint;
begin
  for i := 0 to high(irFCmpPreds) do
    if pred = irFCmpPreds[i] then
      exit;
  unknownOp('fcmp predicate', pred);
end;

function isIntConst(const v: TV): boolean;
begin
  isIntConst := v.kind = vkInt;
end;

function foldIntBin(const op: string; const a, b: TV; var r: TV): boolean;
var
  x, y, z, q, rem, minv: TLimbs;
  bits, n: longint;
  negA, negB: boolean;
begin
  foldIntBin := true;
  bits := a.t^.bits;
  x := a.limbs;
  y := b.limbs;
  if op = 'add' then
    limbsAdd(x, y, z)
  else if op = 'sub' then
    limbsSub(x, y, z)
  else if op = 'mul' then
    limbsMul(x, y, z)
  else if op = 'and' then
  begin
    for n := 0 to 7 do
      z[n] := x[n] and y[n];
  end
  else if op = 'or' then
  begin
    for n := 0 to 7 do
      z[n] := x[n] or y[n];
  end
  else if op = 'xor' then
  begin
    for n := 0 to 7 do
      z[n] := x[n] xor y[n];
  end
  else if (op = 'shl') or (op = 'lshr') then
  begin
    zeroExtend(y, bits);
    if (y[1] <> 0) or (y[2] <> 0) or (y[3] <> 0) or (y[4] <> 0) or
       (y[5] <> 0) or (y[6] <> 0) or (y[7] <> 0) or (y[0] >= bits) then
    begin
      r := irPoison(a.t);
      exit;
    end;
    if op = 'shl' then
      limbsShl(x, longint(y[0]), z)
    else
    begin
      zeroExtend(x, bits);
      limbsLshr(x, longint(y[0]), z);
    end;
  end
  else if (op = 'udiv') or (op = 'urem') or (op = 'sdiv') or (op = 'srem') then
  begin
    if limbsIsZero(y) then
    begin
      r := irPoison(a.t);
      exit;
    end;
    { i1: the divisor is true, as it is not zero: the quotient is the
      dividend and the remainder false, with no overflow }
    if bits = 1 then
    begin
      if (op = 'udiv') or (op = 'sdiv') then
        r := a
      else
        r := irConstInt(a.t, 0);
      exit;
    end;
    if (op = 'udiv') or (op = 'urem') then
    begin
      zeroExtend(x, bits);
      zeroExtend(y, bits);
      limbsUDivRem(x, y, q, rem);
    end
    else
    begin
      { the minimum divided by -1 overflows }
      limbsOfInt(0, minv);
      minv[(bits - 1) div 32] := int64(1) shl ((bits - 1) mod 32);
      normalize(minv, bits);
      if (limbsUCmp(x, minv) = 0) and (limbsToInt(y) = -1) and limbsNegative(y) then
      begin
        r := irPoison(a.t);
        exit;
      end;
      negA := limbsNegative(x);
      negB := limbsNegative(y);
      if negA then
        limbsNeg(x, x);
      if negB then
        limbsNeg(y, y);
      limbsUDivRem(x, y, q, rem);
      if negA <> negB then
        limbsNeg(q, q);
      if negA then
        limbsNeg(rem, rem);
    end;
    if (op = 'udiv') or (op = 'sdiv') then
      z := q
    else
      z := rem;
  end
  else
  begin
    foldIntBin := false;
    exit;
  end;
  r := irConstLimbs(a.t, z);
end;

{ IEEE arithmetic as APFloat does it; NaN results are the default NaN.
  First, as LLVM's ConstantFoldBinaryInstruction: an operation with its
  identity (x + -0.0, x - 0.0, x * 1.0, x / 1.0) gives the other operand
  as it is, a signaling NaN included. }
function foldFPBin(const op: string; x, y: double): double;
var
  bx, by, negZeroBits, oneBits: int64;
  negZero: boolean;
  r: double;
begin
  bx := fpBits(x);
  by := fpBits(y);
  negZeroBits := -9223372036854775807 - 1;
  oneBits := 4607182418800017408;
  if ((op = 'fadd') and (by = negZeroBits)) or ((op = 'fsub') and (by = 0)) or
     (((op = 'fmul') or (op = 'fdiv')) and (by = oneBits)) then
    exit(x);
  if ((op = 'fadd') and (bx = negZeroBits)) or ((op = 'fmul') and (bx = oneBits)) then
    exit(y);
  if isNaNBits(bx) then
    exit(fpOfBits(bx or 2251799813685248)); { quieted }
  if isNaNBits(by) then
    exit(fpOfBits(by or 2251799813685248));
  if op = 'fadd' then
    r := realAdd(x, y)
  else if op = 'fsub' then
    r := realSub(x, y)
  else if op = 'fmul' then
    r := realMul(x, y)
  else
  begin
    { fdiv }
    if y = 0 then { (or -0.0; neither is a NaN here) }
    begin
      if x = 0 then
        exit(fpOfBits(9221120237041090560)); { 0/0: NaN }
      negZero := (bx < 0) <> (by < 0);
      exit(realInfinity(negZero));
    end;
    r := realDiv(x, y);
  end;
  if isNaNBits(fpBits(r)) then
    r := fpOfBits(9221120237041090560);
  foldFPBin := r;
end;

function irBin(const op: string; const a, b: TV; const name: string): TV;
var
  i: PIRInst;
  res: string;
  r: TV;
begin
  needBinOp(op);
  if (a.kind = vkPoison) or (b.kind = vkPoison) then
    if irIsConst(a) and irIsConst(b) then
      exit(irPoison(a.t));
  if isIntConst(a) and isIntConst(b) and foldIntBin(op, a, b, r) then
    exit(r);
  if (a.kind = vkFP) and (b.kind = vkFP) then
    exit(irConstFP(a.t, foldFPBin(op, a.fp, b.fp)));
  i := newInst(res, name, true);
  if fastMath and ((op = 'fadd') or (op = 'fsub') or (op = 'fmul') or
                   (op = 'fdiv') or (op = 'frem')) then
    bufAdd(i^.text, op + ' fast ' + a.t^.text + ' ' + a.v + ', ' + b.v)
  else
    bufAdd(i^.text, op + ' ' + a.t^.text + ' ' + a.v + ', ' + b.v);
  append(i);
  irBin := irV(a.t, res);
end;

function irBinNsw(const op: string; const a, b: TV; const name: string): TV;
var
  i: PIRInst;
  res: string;
  r: TV;
begin
  needNswOp(op);
  if (a.kind = vkPoison) or (b.kind = vkPoison) then
    if irIsConst(a) and irIsConst(b) then
      exit(irPoison(a.t));
  if isIntConst(a) and isIntConst(b) and foldIntBin(op, a, b, r) then
    exit(r);
  i := newInst(res, name, true);
  bufAdd(i^.text, op + ' nsw ' + a.t^.text + ' ' + a.v + ', ' + b.v);
  append(i);
  irBinNsw := irV(a.t, res);
end;

function irMulNuw(const a, b: TV; const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, name, true);
  bufAdd(i^.text, 'mul nuw ' + a.t^.text + ' ' + a.v + ', ' + b.v);
  append(i);
  irMulNuw := irV(a.t, res);
end;

function icmpHolds(const pred: string; const a, b: TV): boolean;
var
  x, y: TLimbs;
  bits: longint;
  s, u: longint;
begin
  bits := a.t^.bits;
  x := a.limbs;
  y := b.limbs;
  s := limbsSCmp(x, y);
  zeroExtend(x, bits);
  zeroExtend(y, bits);
  u := limbsUCmp(x, y);
  if pred = 'eq' then icmpHolds := u = 0
  else if pred = 'ne' then icmpHolds := u <> 0
  else if pred = 'slt' then icmpHolds := s < 0
  else if pred = 'sle' then icmpHolds := s <= 0
  else if pred = 'sgt' then icmpHolds := s > 0
  else if pred = 'sge' then icmpHolds := s >= 0
  else if pred = 'ult' then icmpHolds := u < 0
  else if pred = 'ule' then icmpHolds := u <= 0
  else if pred = 'ugt' then icmpHolds := u > 0
  else icmpHolds := u >= 0;
end;

function irICmp(const pred: string; const a, b: TV; const name: string): TV;
var
  i: PIRInst;
  res: string;
  known, eq: boolean;
begin
  needICmpPred(pred);
  if irIsConst(a) and irIsConst(b) and ((a.kind = vkPoison) or (b.kind = vkPoison)) then
    exit(irPoison(irI1));
  if isIntConst(a) and isIntConst(b) then
    exit(irConstBool(icmpHolds(pred, a, b)));
  { pointers: null against null, a global or an address in one }
  if (a.t^.kind = ikPtr) and irIsConst(a) and irIsConst(b) and
     ((pred = 'eq') or (pred = 'ne')) then
  begin
    known := false;
    eq := false;
    if (a.kind = vkNull) and (b.kind = vkNull) then
    begin
      known := true;
      eq := true;
    end
    else if ((a.kind = vkNull) and ((b.kind = vkGlobal) or b.inGlobal)) or
            (((a.kind = vkGlobal) or a.inGlobal) and (b.kind = vkNull)) then
      known := true
    else if (a.kind = vkGlobal) and (b.kind = vkGlobal) and (a.v = b.v) then
    begin
      known := true;
      eq := true;
    end;
    if known then
      exit(irConstBool(eq = (pred = 'eq')));
  end;
  i := newInst(res, name, true);
  bufAdd(i^.text, 'icmp ' + pred + ' ' + a.t^.text + ' ' + a.v + ', ' + b.v);
  append(i);
  irICmp := irV(irI1, res);
end;

function fcmpHolds(const pred: string; x, y: double): boolean;
var
  unordered, lt, eq, gt: boolean;
begin
  unordered := isNaNBits(fpBits(x)) or isNaNBits(fpBits(y));
  lt := false;
  eq := false;
  gt := false;
  if not unordered then
  begin
    lt := x < y;
    eq := x = y;
    gt := x > y;
  end;
  if pred = 'oeq' then fcmpHolds := eq
  else if pred = 'one' then fcmpHolds := lt or gt
  else if pred = 'olt' then fcmpHolds := lt
  else if pred = 'ole' then fcmpHolds := lt or eq
  else if pred = 'ogt' then fcmpHolds := gt
  else if pred = 'oge' then fcmpHolds := gt or eq
  else if pred = 'ueq' then fcmpHolds := unordered or eq
  else if pred = 'une' then fcmpHolds := unordered or lt or gt
  else if pred = 'ult' then fcmpHolds := unordered or lt
  else if pred = 'ule' then fcmpHolds := unordered or lt or eq
  else if pred = 'ugt' then fcmpHolds := unordered or gt
  else fcmpHolds := unordered or gt or eq; { uge }
end;

function irFCmp(const pred: string; const a, b: TV; const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  needFCmpPred(pred);
  if (a.kind = vkFP) and (b.kind = vkFP) then
    exit(irConstBool(fcmpHolds(pred, a.fp, b.fp)));
  i := newInst(res, name, true);
  if fastMath then
    bufAdd(i^.text, 'fcmp fast ' + pred + ' ' + a.t^.text + ' ' + a.v + ', ' + b.v)
  else
    bufAdd(i^.text, 'fcmp ' + pred + ' ' + a.t^.text + ' ' + a.v + ', ' + b.v);
  append(i);
  irFCmp := irV(irI1, res);
end;

function irVecCmp(const op, pred: string; const a, b: TV; const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  if op = 'fcmp' then
    needFCmpPred(pred)
  else
    needICmpPred(pred);
  i := newInst(res, name, true);
  if (op = 'fcmp') and fastMath then
    bufAdd(i^.text, 'fcmp fast ' + pred + ' ' + a.t^.text + ' ' + a.v + ', ' + b.v)
  else
    bufAdd(i^.text, op + ' ' + pred + ' ' + a.t^.text + ' ' + a.v + ', ' + b.v);
  append(i);
  irVecCmp := irV(irVectorLike(a.t, irI1), res);
end;

function irFNeg(const a: TV; const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  if a.kind = vkFP then
    exit(irConstFP(a.t, fpOfBits(fpBits(a.fp) xor (-9223372036854775807 - 1))));
  i := newInst(res, name, true);
  if fastMath then
    bufAdd(i^.text, 'fneg fast ' + a.t^.text + ' ' + a.v)
  else
    bufAdd(i^.text, 'fneg ' + a.t^.text + ' ' + a.v);
  append(i);
  irFNeg := irV(a.t, res);
end;

function foldCast(const op: string; const v: TV; dst: PIRType; var r: TV): boolean;
var
  b: TBuf;
  l: TLimbs;
  x, lo, hi: double;
  bits: longint;
  n: int64;
begin
  foldCast := true;
  if v.kind = vkPoison then
  begin
    r := irPoison(dst);
    exit;
  end;
  if (op = 'ptrtoint') and (v.t^.kind = ikPtr) then
  begin
    if v.kind = vkNull then
      r := irConstInt(dst, 0)
    else if (v.kind = vkGlobal) or (v.kind = vkConstExpr) then
    begin
      bufInit(b);
      bufAdd(b, 'ptrtoint (ptr ');
      bufAdd(b, v.v);
      bufAdd(b, ' to ' + dst^.text + ')');
      r := irV(dst, atomText(b));
      r.kind := vkConstExpr;
      bufFree(b);
    end
    else
      foldCast := false;
    exit;
  end;
  if v.kind = vkInt then
  begin
    l := v.limbs;
    if op = 'zext' then
    begin
      zeroExtend(l, v.t^.bits);
      r := irConstLimbs(dst, l);
    end
    else if (op = 'sext') or (op = 'trunc') then
      r := irConstLimbs(dst, l)
    else if op = 'sitofp' then
      r := irConstFP(dst, limbsToInt(l))
    else if op = 'uitofp' then
    begin
      zeroExtend(l, v.t^.bits);
      if v.t^.bits < 64 then
        r := irConstFP(dst, limbsToInt(l))
      else if v.t^.bits > 64 then
        foldCast := false
      else
      begin
        n := limbsToInt(l);
        if n >= 0 then
          r := irConstFP(dst, n)
        else
        begin
          { 2^63 and above: half of it, the lost bit kept so that it
            rounds the same way, then doubled }
          x := (n shr 1) or (n and 1);
          r := irConstFP(dst, 2.0 * x);
        end;
      end;
    end
    else if (op = 'bitcast') and (dst = irDoubleT) and (v.t^.bits = 64) then
      r := irConstDouble(fpOfBits(limbsToInt(l)))
    else
      foldCast := false;
    exit;
  end;
  if (v.kind = vkFP) and ((op = 'fpext') or (op = 'fptrunc')) then
  begin
    r := irConstFP(dst, v.fp);
    exit;
  end;
  if (v.kind = vkFP) and (op = 'bitcast') and (dst = irI64) then
  begin
    r := irConstInt(dst, fpBits(v.fp));
    exit;
  end;
  if (v.kind = vkFP) and (op = 'fptosi') then
  begin
    x := v.fp;
    bits := dst^.bits;
    if isNaNBits(fpBits(x)) then
    begin
      r := irPoison(dst);
      exit;
    end;
    if bits >= 64 then
    begin
      lo := -9223372036854775808.0;
      hi := 9223372036854775808.0;
    end
    else
    begin
      lo := -1.0 * (int64(1) shl (bits - 1));
      hi := 1.0 * (int64(1) shl (bits - 1));
    end;
    { truncation toward zero must give a value in [lo, hi). Below 54 bits
      lo - 1.0 is exact; from there on every double near lo is a whole
      number, and lo - 1.0 would be lo itself }
    if (x >= hi) or ((bits < 54) and (x <= lo - 1.0)) or
       ((bits >= 54) and (x < lo)) then
    begin
      r := irPoison(dst);
      exit;
    end;
    r := irConstInt(dst, trunc(x));
    exit;
  end;
  foldCast := false;
end;

function castInst(const op: string; const v: TV; dst: PIRType;
                  const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, name, true);
  bufAdd(i^.text, op + ' ' + v.t^.text + ' ' + v.v + ' to ' + dst^.text);
  append(i);
  castInst := irV(dst, res);
end;

function irPtrToIntInst(const v: TV): TV;
begin
  irPtrToIntInst := castInst('ptrtoint', v, irI64, '');
end;

function irCast(const op: string; const v: TV; dst: PIRType; const name: string): TV;
var
  r: TV;
begin
  needCastOp(op);
  if irSameType(v.t, dst) then
    exit(v);
  if irIsConst(v) and foldCast(op, v, dst, r) then
    exit(r);
  irCast := castInst(op, v, dst, name);
end;

function irSelect(const c, a, b: TV; const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  if irIsConst(c) and irIsConst(a) and irIsConst(b) then
  begin
    if c.kind = vkInt then
    begin
      if (c.limbs[0] and 1) <> 0 then
        exit(a);
      exit(b);
    end;
    if c.kind = vkPoison then
      exit(irPoison(a.t));
  end;
  i := newInst(res, name, true);
  { a select of floating point values carries the fast-math flags, as
    IRBuilder's CreateSelect gives it }
  if fastMath and ((a.t = irFloatT) or (a.t = irDoubleT) or
                   ((a.t^.kind = ikVector) and ((a.t^.elem = irFloatT) or (a.t^.elem = irDoubleT)))) then
    bufAdd(i^.text, 'select fast ' + c.t^.text + ' ' + c.v + ', ' + a.t^.text + ' ' + a.v + ', ' +
           b.t^.text + ' ' + b.v)
  else
    bufAdd(i^.text, 'select ' + c.t^.text + ' ' + c.v + ', ' + a.t^.text + ' ' + a.v + ', ' +
           b.t^.text + ' ' + b.v);
  append(i);
  irSelect := irV(a.t, res);
end;

function irLoad(t: PIRType; const p: TV; const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, name, true);
  bufAdd(i^.text, 'load ' + t^.text + ', ptr ' + p.v + ', align ' + intToStr(t^.align));
  append(i);
  irLoad := irV(t, res);
end;

procedure irSetFastMath(b: boolean);
begin
  fastMath := b;
end;

procedure irSetTarget(const cpu: string; features: PName);
begin
  targetCPU := cpu;
  targetFeatures := features;
end;

procedure irSetSizeLevel(n: longint);
begin
  sizeLevel := n;
end;

function irLoadInv(t: PIRType; const p: TV; const name: string): TV;
begin
  irLoadInv := irLoad(t, p, name);
  if invariantLoadMeta = nil then
    invariantLoadMeta := irMetaText('!{}');
  PIRInst(listGet(curBlock^.insts, curBlock^.insts.count - 1))^.invariantLoad := true;
end;

procedure irSetTBAA(m: PMeta);
begin
  if (m <> nil) and (curBlock <> nil) and (curBlock^.insts.count > 0) then
    PIRInst(listGet(curBlock^.insts, curBlock^.insts.count - 1))^.tbaa := m;
end;

procedure irSetInlineFree;
begin
  if (curBlock <> nil) and (curBlock^.insts.count > 0) then
    PIRInst(listGet(curBlock^.insts, curBlock^.insts.count - 1))^.inlineFree := true;
end;

procedure irStore(const v, p: TV);
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, '', false);
  bufAdd(i^.text, 'store ' + v.t^.text + ' ' + v.v + ', ptr ' + p.v + ', align ' +
         intToStr(v.t^.align));
  append(i);
end;

function irLoadAlign(t: PIRType; const p: TV; align: longint; const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, name, true);
  bufAdd(i^.text, 'load ' + t^.text + ', ptr ' + p.v + ', align ' + intToStr(align));
  append(i);
  irLoadAlign := irV(t, res);
end;

procedure irStoreAlign(const v, p: TV; align: longint);
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, '', false);
  bufAdd(i^.text, 'store ' + v.t^.text + ' ' + v.v + ', ptr ' + p.v + ', align ' +
         intToStr(align));
  append(i);
end;

function irLowBits(t: PIRType; w: longint): TV;
var
  l: TLimbs;
  j: longint;
begin
  for j := 0 to 7 do
    if w >= 32 * (j + 1) then
      l[j] := limbMask
    else if w > 32 * j then
      l[j] := (int64(1) shl (w - 32 * j)) - 1
    else
      l[j] := 0;
  irLowBits := irConstLimbs(t, l);
end;

procedure irStoreVolatile(const v, p: TV);
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, '', false);
  bufAdd(i^.text, 'store volatile ' + v.t^.text + ' ' + v.v + ', ptr ' + p.v +
         ', align ' + intToStr(v.t^.align));
  append(i);
end;

{ a GEP with indices given as text ("i64 0, i64 3"); folds when the
  pointer and all indices are constants }
function gep(src: PIRType; const p: TV; const idxText: string; allConst, allZero,
             inbounds, nuw: boolean; const name: string): TV;
var
  i: PIRInst;
  res, kw: string;
  b: TBuf;
  r: TV;
begin
  kw := 'getelementptr ';
  if inbounds then
    kw := kw + 'inbounds ';
  if nuw then
    kw := kw + 'nuw ';
  if allConst and (p.kind in [vkGlobal, vkConstExpr, vkNull]) then
  begin
    if allZero then
      exit(p);
    bufInit(b);
    bufAdd(b, kw + '(' + src^.text + ', ptr ');
    bufAdd(b, p.v);
    bufAdd(b, ', ' + idxText + ')');
    r := irV(irPtrT, atomText(b));
    r.kind := vkConstExpr;
    r.inGlobal := inbounds and (p.kind = vkGlobal);
    bufFree(b);
    exit(r);
  end;
  i := newInst(res, name, true);
  bufAdd(i^.text, kw + src^.text + ', ptr ');
  bufAdd(i^.text, p.v);
  bufAdd(i^.text, ', ' + idxText);
  append(i);
  gep := irV(irPtrT, res);
end;

function irGEP1(src: PIRType; const p, i0: TV; inbounds: boolean;
                const name: string; nuw: boolean = false): TV;
begin
  irGEP1 := gep(src, p, i0.t^.text + ' ' + i0.v, irIsConst(i0),
                irIsConst(i0) and irIsNullValue(i0), inbounds, nuw, name);
end;

function irGEP2(src: PIRType; const p, i0, i1: TV; const name: string;
                nuw: boolean = false): TV;
begin
  irGEP2 := gep(src, p, i0.t^.text + ' ' + i0.v + ', ' + i1.t^.text + ' ' + i1.v,
                irIsConst(i0) and irIsConst(i1),
                irIsConst(i0) and irIsConst(i1) and irIsNullValue(i0) and
                irIsNullValue(i1), true, nuw, name);
end;

function irStructGEP(st: PIRType; const p: TV; field: longint; const name: string): TV;
begin
  irStructGEP := gep(st, p, 'i32 0, i32 ' + intToStr(field), true, field = 0,
                     true, true, name);
end;

function irExtract(const agg: TV; idx: longint; t: PIRType; const name: string): TV;
var
  i: PIRInst;
  res: string;
  elems: TPtrList;
  r: TV;
begin
  if irIsConst(agg) then
  begin
    aggElements(agg, elems);
    r := PTVBox(listGet(elems, idx))^;
    listFree(elems);
    exit(r);
  end;
  i := newInst(res, name, true);
  bufAdd(i^.text, 'extractvalue ' + agg.t^.text + ' ' + agg.v + ', ' + intToStr(idx));
  append(i);
  irExtract := irV(t, res);
end;

function irInsert(const agg, v: TV; idx: longint; const name: string): TV;
var
  i: PIRInst;
  res: string;
  elems: TPtrList;
  r: TV;
begin
  if irIsConst(agg) and irIsConst(v) then
  begin
    aggElements(agg, elems);
    listSet(elems, idx, irBox(v));
    r := aggOf(agg.t, elems);
    listFree(elems);
    exit(r);
  end;
  i := newInst(res, name, true);
  bufAdd(i^.text, 'insertvalue ' + agg.t^.text + ' ' + agg.v + ', ' + v.t^.text + ' ' +
         v.v + ', ' + intToStr(idx));
  append(i);
  irInsert := irV(agg.t, res);
end;

function irDynAlloca(t: PIRType; const n: TV; const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, name, true);
  bufAdd(i^.text, 'alloca ' + t^.text + ', i64 ' + n.v + ', align ' + intToStr(t^.prefAlign));
  append(i);
  irDynAlloca := irV(irPtrT, res);
end;

function irAllocaAlign(t: PIRType; align: longint; const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, name, true);
  bufAdd(i^.text, 'alloca ' + t^.text + ', align ' + intToStr(align));
  append(i);
  irAllocaAlign := irV(irPtrT, res);
end;

function irAlloca(t: PIRType; const name: string): TV;
begin
  irAlloca := irAllocaAlign(t, t^.prefAlign, name);
end;

function irCreateTemp(t: PIRType; const name: string): TV;
var
  i: PIRInst;
  entryB: PIRBlock;
  res: string;
begin
  i := newInst(res, name, true);
  bufAdd(i^.text, 'alloca ' + t^.text + ', align ' + intToStr(t^.prefAlign));
  { an IRBuilder positioned at the start of the entry block takes the
    location of the instruction there }
  entryB := PIRBlock(listGet(cur^.blocks, 0));
  if cur^.entryTemps.count > 0 then
    i^.dbgLoc := PIRInst(listGet(cur^.entryTemps, cur^.entryTemps.count - 1))^.dbgLoc
  else if entryB^.insts.count > 0 then
    i^.dbgLoc := PIRInst(listGet(entryB^.insts, 0))^.dbgLoc
  else
    i^.dbgLoc := nil;
  listAdd(cur^.entryTemps, i);
  irCreateTemp := irV(irPtrT, res);
end;

function irCreateTempInit(t: PIRType; const name: string; const init: TV): TV;
var
  slot: TV;
  i, alloca: PIRInst;
  res: string;
begin
  slot := irCreateTemp(t, name);
  { entryTemps print newest first: the store goes in before its alloca }
  alloca := PIRInst(listPop(cur^.entryTemps));
  i := newInst(res, '', false);
  bufAdd(i^.text, 'store ' + init.t^.text + ' ' + init.v + ', ptr ' + slot.v +
         ', align ' + intToStr(init.t^.align));
  i^.dbgLoc := alloca^.dbgLoc;
  listAdd(cur^.entryTemps, i);
  listAdd(cur^.entryTemps, alloca);
  irCreateTempInit := slot;
end;

procedure irSinkTempInit;
var
  i: longint;
  newest: array[0..3] of pointer;
begin
  for i := 0 to 3 do
    newest[i] := listPop(cur^.entryTemps);
  { (newest first: each pair is its alloca, then its store) }
  listAdd(cur^.entryTemps, newest[1]);
  listAdd(cur^.entryTemps, newest[0]);
  listAdd(cur^.entryTemps, newest[3]);
  listAdd(cur^.entryTemps, newest[2]);
end;

procedure irArgsAdd(var args: TBuf; const v: TV);
begin
  if args.len > 0 then
    bufAdd(args, ', ');
  bufAdd(args, v.t^.text + ' ' + v.v);
end;

procedure irArgsAddAttr(var args: TBuf; const v: TV; const attr: string);
begin
  if args.len > 0 then
    bufAdd(args, ', ');
  bufAdd(args, v.t^.text + ' ' + attr + ' ' + v.v);
end;

{ The parameter list of a variadic function's type: 'ptr, i32, ...'. }
function irVarArgParams(const params: TPtrList): string;
var
  s: string;
  i: longint;
begin
  s := '';
  for i := 0 to params.count - 1 do
    s := s + PIRType(listGet(params, i))^.text + ', ';
  irVarArgParams := s + '...';
end;

{ A call of a variadic function (paramText: irVarArgParams), which LLVM
  prints with the function's type: call i32 (ptr, ...) @printf(...). }
function irCallVarArg(ret: PIRType; const paramText: string; const callee: TV; const args: TBuf;
                      const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  noteCall(callee);
  i := newInst(res, name, ret^.kind <> ikVoid);
  bufAdd(i^.text, 'call ' + ret^.text + ' (' + paramText + ') ' + callee.v + '(');
  bufAddChars(i^.text, args.data, 0, args.len);
  bufAddChar(i^.text, ')');
  append(i);
  irCallVarArg := irV(ret, res);
end;

function irCallPtr(ret: PIRType; const callee: TV; const args: TBuf; const name: string): TV;
var
  i: PIRInst;
  res: string;
begin
  noteCall(callee);
  i := newInst(res, name, ret^.kind <> ikVoid);
  bufAdd(i^.text, 'call ');
  if callee.fn <> nil then
    if PIRFunc(callee.fn)^.callConv <> '' then
      bufAdd(i^.text, PIRFunc(callee.fn)^.callConv + ' ');
  bufAdd(i^.text, ret^.text + ' ' + callee.v + '(');
  bufAddChars(i^.text, args.data, 0, args.len);
  bufAddChar(i^.text, ')');
  append(i);
  irCallPtr := irV(ret, res);
end;

function irCall(f: PIRFunc; const args: TBuf; const name: string): TV;
begin
  irCall := irCallPtr(f^.ret, irFuncRef(f), args, name);
end;

procedure escaped(var ob: TBuf; const s: string); forward;

{ call void asm sideeffect "...", "..."(ptr elementtype(T) %x, ...) }
procedure addAsmCall(a: PIRAsm; var b: TBuf);

  { (escaped, for a text of any length) }
  procedure escapedName(var ob: TBuf; n: PName);
  begin
    escaped(ob, nameStr(n));
  end;

begin
  bufAdd(b, 'call void asm sideeffect ');
  if a^.alignStack then
    bufAdd(b, 'alignstack ');
  if a^.intel then
    bufAdd(b, 'inteldialect ');
  bufAddChar(b, '"');
  escapedName(b, a^.template);
  bufAdd(b, '", "');
  escapedName(b, a^.constraints);
  bufAdd(b, '"(');
end;

{ A new asm block in the current function, and its call there }
function addAsm(template, clobbers: PName; const ptrs, types: TPtrList;
                intel, alignStack: boolean): PIRAsm;
var
  a: PIRAsm;
  i: PIRInst;
  res: string;
  k: longint;
  c: TBuf;
begin
  a := PIRAsm(arenaAlloc(sizeof(TIRAsm)));
  bufInit(c);
  for k := 0 to types.count - 1 do
    if listGet(types, k) = nil then
      bufAdd(c, 'i,')
    else
      bufAdd(c, '*m,');
  bufAddChars(c, clobbers^.chars, 1, clobbers^.len - 1);
  a^.template := template;
  a^.constraints := internChars(c.data, 0, c.len);
  bufFree(c);
  a^.types := types;
  a^.fn := cur;
  a^.intel := intel;
  a^.alignStack := alignStack;
  a^.source := nil;
  listAdd(irAsmBlocks, a);
  i := newInst(res, '', false);
  addAsmCall(a, i^.text);
  for k := 0 to ptrs.count - 1 do
  begin
    if k > 0 then
      bufAdd(i^.text, ', ');
    bufAdd(i^.text, 'ptr ');
    if listGet(types, k) <> nil then
      bufAdd(i^.text, 'elementtype(' + PIRType(listGet(types, k))^.text + ') ');
    bufAdd(i^.text, PTVBox(listGet(ptrs, k))^.v);
  end;
  bufAddChar(i^.text, ')');
  append(i);
  addAsm := a;
end;

function irAsm(template, clobbers: PName; const ptrs, types: TPtrList;
               intel, alignStack: boolean): PIRAsm;
begin
  irAsm := addAsm(template, clobbers, ptrs, types, intel, alignStack);
  { The operands are found from the frame pointer, not the stack pointer,
    which a push in the block moves; and a push must not write over the
    variables of a routine that has them below the stack pointer. LLVM
    would not carry this over to a caller it expands the routine in. }
  if pos('noredzone', cur^.attrs) = 0 then
  begin
    if pos('inlinehint', cur^.attrs) > 0 then
      cur^.attrs := 'inlinehint noinline noredzone nounwind'
    else
      cur^.attrs := 'noinline noredzone nounwind';
    if pos('"frame-pointer"', cur^.targetAttrs) = 0 then
    begin
      if cur^.targetAttrs <> '' then
        cur^.targetAttrs := cur^.targetAttrs + ' ';
      cur^.targetAttrs := cur^.targetAttrs + '"frame-pointer"="all"';
    end;
  end;
end;

{ A new function f of this module, for the current one to call: its entry
  block is where instructions go until endInner. }
procedure beginInner(f: PIRFunc; var outer: TInner);
var
  i: longint;
begin
  outer.fn := cur;
  outer.block := curBlock;
  outer.loc := curLoc;
  outer.noRaise := nextCallNoRaise;
  for i := 0 to f^.params.count - 1 do
    irSetArgName(f, i, 'a');
  irBeginBody(f);
  curLoc := nil;
  irSetInsertPoint(irNewBlock('entry'));
end;

procedure endInner(const outer: TInner);
begin
  cur := outer.fn;
  curBlock := outer.block;
  curLoc := outer.loc;
  nextCallNoRaise := outer.noRaise;
end;

function irAsmFunction(ret: PIRType; const params: TPtrList;
                       template, clobbers: PName; const symbols: TPtrList;
                       intel: boolean; const callConv: string): PIRAsm;
var
  f: PIRFunc;
  outer: TInner;
  types: TPtrList;
  i: longint;
begin
  f := irCreateFunction('asm.' + cur^.symbol, 'internal', ret, params);
  f^.attrs := 'naked noinline nounwind';
  f^.callConv := callConv;
  f^.extraFeatures := cur^.extraFeatures;
  beginInner(f, outer);
  listInit(types);
  for i := 1 to symbols.count do
    listAdd(types, nil);
  irAsmFunction := addAsm(template, clobbers, symbols, types, intel, false);
  irUnreachable;
  endInner(outer);
end;

{ Can parameter i of types be in a register of 32-bit x86? }
function fitsRegister(const types: TPtrList; i: longint): boolean;
var
  t: PIRType;
begin
  t := PIRType(listGet(types, i));
  fitsRegister := (t = irPtrT) or (t = irI1) or (t = irI8) or (t = irI16) or
                  (t = irI32);
end;

function irRegisterParam(const types: TPtrList; k: longint; var inRegs: longint): longint;
  requires (k >= 0) and (k < types.count);
var
  i, n, used, left, found: longint;
begin
  n := types.count;
  found := k;
  used := 0;
  for i := 0 to n - 1 do
  begin
    invariant (used >= 0) and (used <= 3);
    if (used < 3) and fitsRegister(types, i) then
    begin
      if used = k then
        found := i;
      used := used + 1;
    end;
  end;
  if k >= used then
  begin
    { the last on the stack is the first }
    left := n - 1 - k;
    used := 0;
    for i := 0 to n - 1 do
    begin
      invariant (used >= 0) and (used <= 3) and (left >= -i);
      if (used < 3) and fitsRegister(types, i) then
        used := used + 1
      else
      begin
        if left = 0 then
          found := i;
        left := left - 1;
      end;
    end;
  end;
  inRegs := used;
  irRegisterParam := found;
end;

function irConventionEntry(f: PIRFunc; const callConv: string; registers: boolean): PIRFunc;
var
  t: PIRFunc;
  outer: TInner;
  args: TBuf;
  params: TPtrList;
  i, k, inRegs: longint;
  res: TV;
begin
  if f^.entry = nil then
  begin
    params := f^.params;
    if registers then
    begin
      listInit(params);
      for i := 0 to f^.params.count - 1 do
        listAdd(params, listGet(f^.params, irRegisterParam(f^.params, i, inRegs)));
    end;
    t := irCreateFunction('abi.' + f^.symbol, 'internal', f^.ret, params);
    if registers and (params.count > 0) then
      for i := 0 to inRegs - 1 do
        irSetArgAttrs(t, i, 'inreg');
    f^.entry := t;
    t^.callConv := callConv;
    beginInner(t, outer);
    bufInit(args);
    for i := 0 to t^.params.count - 1 do
    begin
      k := i;
      if registers then
      begin
        k := 0;
        while irRegisterParam(f^.params, k, inRegs) <> i do
          k := k + 1;
      end;
      irArgsAdd(args, irArg(t, k));
    end;
    res := irCall(f, args, '');
    bufFree(args);
    if f^.ret^.kind = ikVoid then
      irRetVoid
    else
      irRet(res);
    endInner(outer);
  end;
  irConventionEntry := f^.entry;
end;

procedure irAsmModule(a: PIRAsm; var b: TBuf);
var
  k: longint;

  { The type of operand k; the module does not define the named ones, and to
    the assembler they are bytes. }
  function typeText(k: longint): string;
  var
    t: PIRType;
  begin
    t := PIRType(listGet(a^.types, k));
    if t^.kind in [ikStruct, ikArray] then
      typeText := '[' + intToStr(t^.size) + ' x i8]'
    else
      typeText := t^.text;
  end;

begin
  bufAdd(b, 'target datalayout = "' + modLayout + '"' + #10 +
            'target triple = "' + modTriple + '"' + #10);
  for k := 0 to a^.types.count - 1 do
    if listGet(a^.types, k) = nil then
      bufAdd(b, '@asm_symbol' + intToStr(k) + ' = external dso_local global i8' + #10);
  bufAdd(b, 'define void @asm()');
  if a^.fn^.extraFeatures <> '' then { [Target('...')] on the routine }
  begin
    bufAdd(b, ' "target-features"="');
    if targetFeatures^.len > 0 then
    begin
      bufAddName(b, targetFeatures);
      bufAddChar(b, ',');
    end;
    bufAdd(b, a^.fn^.extraFeatures + '"');
  end;
  bufAdd(b, ' {' + #10);
  for k := 0 to a^.types.count - 1 do
    if listGet(a^.types, k) <> nil then
      bufAdd(b, '  %a' + intToStr(k) + ' = alloca ' +
                typeText(k) + #10);
  bufAdd(b, '  ');
  addAsmCall(a, b);
  for k := 0 to a^.types.count - 1 do
  begin
    if k > 0 then
      bufAdd(b, ', ');
    if listGet(a^.types, k) = nil then
      bufAdd(b, 'ptr @asm_symbol' + intToStr(k))
    else
      bufAdd(b, 'ptr elementtype(' + typeText(k) + ') %a' +
                intToStr(k));
  end;
  bufAdd(b, ')' + #10 + '  ret void' + #10 + '}' + #10);
end;

procedure addPred(target: PIRBlock);
begin
  listAdd(target^.preds, curBlock);
end;

procedure irBr(b: PIRBlock);
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, '', false);
  bufAdd(i^.text, 'br label %' + quotedName(b^.name));
  append(i);
  addPred(b);
end;

procedure irCondBr(const c: TV; t, f: PIRBlock; unlikely: boolean);
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, '', false);
  bufAdd(i^.text, 'br i1 ' + c.v + ', label %' + quotedName(t^.name) + ', label %' +
         quotedName(f^.name));
  if unlikely then
  begin
    i^.unlikely := true;
    if branchWeights = nil then
      branchWeights := irMetaText('!{!"branch_weights", i32 1, i32 1048575}');
  end;
  append(i);
  { BranchInst's operands: the false destination is used first }
  addPred(f);
  addPred(t);
end;

function irSwitch(const v: TV; default: PIRBlock): PIRInst;
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, '', false);
  i^.isSwitch := true;
  bufAdd(i^.text, 'switch ' + v.t^.text + ' ' + v.v + ', label %' +
         quotedName(default^.name) + ' [');
  append(i);
  addPred(default);
  irSwitch := i;
end;

procedure irAddCase(sw: PIRInst; const c: TV; b: PIRBlock);
begin
  bufAdd(sw^.text, #10 + '    ' + c.t^.text + ' ' + c.v + ', label %' + quotedName(b^.name));
  { the switch's block is the predecessor }
  listAdd(b^.preds, sw^.block);
end;

function irPhi(t: PIRType; const name: string; var phi: PIRInst): TV;
var
  res: string;
begin
  phi := newInst(res, name, true);
  phi^.isPhi := true;
  phi^.phiCount := 0;
  bufAdd(phi^.text, 'phi ' + t^.text + ' ');
  append(phi);
  irPhi := irV(t, res);
end;

procedure irAddIncoming(phi: PIRInst; const v: TV; b: PIRBlock);
begin
  if phi^.phiCount > 0 then
    bufAdd(phi^.text, ', ');
  bufAdd(phi^.text, '[ ' + v.v + ', %' + quotedName(b^.name) + ' ]');
  phi^.phiCount := phi^.phiCount + 1;
end;

procedure irRet(const v: TV);
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, '', false);
  bufAdd(i^.text, 'ret ' + v.t^.text + ' ' + v.v);
  append(i);
end;

procedure irRetVoid;
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, '', false);
  bufAdd(i^.text, 'ret void');
  append(i);
end;

procedure irUnreachable;
var
  i: PIRInst;
  res: string;
begin
  i := newInst(res, '', false);
  bufAdd(i^.text, 'unreachable');
  append(i);
end;

{ ===================================================================== }
{ Metadata                                                              }
{ ===================================================================== }

function newMeta: PMeta;
var
  m: PMeta;
begin
  m := PMeta(arenaAlloc(sizeof(TMeta)));
  bufInit(m^.text);
  listInit(m^.ops);
  listAdd(metas, m);
  m^.id := metas.count;
  m^.num := -1;
  newMeta := m;
end;

function irMetaPlaceholder: PMeta;
begin
  irMetaPlaceholder := newMeta;
end;

procedure irMetaFill(m: PMeta; const text: TBuf; const ops: TPtrList);
var
  i: longint;
begin
  bufClear(m^.text);
  bufAddChars(m^.text, text.data, 0, text.len);
  listClear(m^.ops);
  for i := 0 to ops.count - 1 do
    listAdd(m^.ops, listGet(ops, i));
end;

function irMeta(distinct: boolean; const text: TBuf; const ops: TPtrList): PMeta;
var
  key: PName;
  m: PMeta;
begin
  if not distinct then
  begin
    key := internChars(text.data, 0, text.len);
    m := PMeta(mapGet(metaByText, key^.id));
    if m <> nil then
      exit(m);
  end;
  m := newMeta;
  irMetaFill(m, text, ops);
  if distinct then
  begin
    bufClear(m^.text);
    bufAdd(m^.text, 'distinct ');
    bufAddChars(m^.text, text.data, 0, text.len);
  end
  else
    mapPut(metaByText, key^.id, m);
  irMeta := m;
end;

{ a uniqued node without node operands }
function irMetaText(const s: string): PMeta;
var
  b: TBuf;
  ops: TPtrList;
begin
  bufInit(b);
  bufAdd(b, s);
  listInit(ops);
  irMetaText := irMeta(false, b, ops);
  bufFree(b);
end;

function irMetaRef(m: PMeta): string;
begin
  irMetaRef := #5 + intToStr(m^.id) + #5;
end;

procedure irNamedMeta(const name: string; const ops: TPtrList);
var
  l: PPtrList;
  i: longint;
begin
  l := PPtrList(arenaAlloc(sizeof(TPtrList)));
  listInit(l^);
  for i := 0 to ops.count - 1 do
    listAdd(l^, listGet(ops, i));
  listAdd(namedMetas, intern(name));
  listAdd(namedMetas, l);
end;

procedure irSetGlobalDbg(const g: TV; m: PMeta);
var
  name: string;
  p: PGlobal;
begin
  name := copy(g.v, 2, length(g.v));
  { a quoted name (@"pas.u$x") }
  if (length(name) >= 2) and (name[1] = '"') then
    name := copy(name, 2, length(name) - 2);
  p := PGlobal(mapGet(globalByName, intern(name)^.id));
  if p <> nil then
    p^.dbg := m;
end;

procedure irSetFuncDbg(f: PIRFunc; m: PMeta);
begin
  f^.dbg := m;
end;

procedure irSetDebugLoc(m: PMeta);
begin
  curLoc := m;
end;

function irDebugLoc: PMeta;
begin
  irDebugLoc := curLoc;
end;

procedure irInsertDeclare(const v: TV; variable: PMeta; const expr: string; loc: PMeta);
var
  r: PDbgRecord;
begin
  r := PDbgRecord(arenaAlloc(sizeof(TDbgRecord)));
  r^.text := v.t^.text + ' ' + v.v + ', ' + irMetaRef(variable) + ', ' + expr + ', ' +
             irMetaRef(loc);
  r^.variable := variable;
  r^.loc := loc;
  listAdd(curBlock^.pending, r);
end;

{ ===================================================================== }
{ Printing                                                              }
{ ===================================================================== }

var
  typeOrder: TPtrList;   { of PIRType: named structs as TypeFinder finds them }
  typeSeen: TIntMap;     { type id -> non-nil }
  defNumbers: TIntMap;   { def id -> number + 1 (in the function being printed) }
  globalNumbers: TIntMap; { global id -> number + 1 }
  scanning: boolean;     { pass 1: find types; pass 2: print }

function boxInt(n: longint): pointer;
var
  p: PIntBox;
begin
  p := PIntBox(arenaAlloc(sizeof(longint)));
  p^ := n;
  boxInt := p;
end;

function unboxInt(p: pointer): longint;
begin
  if p = nil then
    exit(-1);
  unboxInt := PIntBox(p)^;
end;

procedure visitType(t: PIRType);
var
  i: longint;
begin
  if t = nil then
    exit;
  case t^.kind of
    ikArray, ikVector: visitType(t^.elem);
    ikStruct:
      begin
        if t^.named then
        begin
          if mapHas(typeSeen, t^.id) then
            exit;
          mapPut(typeSeen, t^.id, t);
          listAdd(typeOrder, t);
        end;
        for i := 0 to t^.fields.count - 1 do
          visitType(PIRType(listGet(t^.fields, i)));
      end;
  else
    ;
  end;
end;

{ Writes p[0..len) to out, expanding markers (in pass 1 only the types
  are noted). }
procedure emitText(var ob: TBuf; p: PCharArray; len: int64);
var
  i, j: int64;
  c: char;
  id: longint;
  t: PIRType;
  box: PBufBox;
begin
  i := 0;
  {$R-}
  while i < len do
  begin
    c := p^[i];
    if (c >= #1) and (c <= #5) then
    begin
      j := i + 1;
      id := 0;
      while p^[j] <> c do
      begin
        id := id * 10 + ord(p^[j]) - ord('0');
        j := j + 1;
      end;
      i := j + 1;
      case c of
        #1:
          if not scanning then
            bufAddInt(ob, unboxInt(mapGet(defNumbers, id)));
        #2:
          begin
            box := PBufBox(listGet(atoms, id - 1));
            emitText(ob, box^.data, box^.len);
          end;
        #3:
          if not scanning then
            bufAddInt(ob, unboxInt(mapGet(globalNumbers, id)));
        #5:
          if not scanning then
          begin
            bufAddChar(ob, '!');
            bufAddInt(ob, PMeta(listGet(metas, id - 1))^.num);
          end;
      else
        begin
          t := PIRType(mapGet(typeById, id));
          if scanning then
            visitType(t)
          else
          begin
            bufAddChar(ob, '%');
            bufAdd(ob, quotedName(t^.name));
          end;
        end;
      end;
      continue;
    end;
    if not scanning then
      bufAddChar(ob, c);
    i := i + 1;
  end;
  {$R+}
end;

procedure emitStr(var ob: TBuf; const s: string);
begin
  if length(s) > 0 then
    emitText(ob, PCharArray(@s[1]), length(s));
end;

procedure emitBuf(var ob: TBuf; const b: TBuf);
begin
  emitText(ob, b.data, b.len);
end;

{ The parameter list, appended to ob: long enough to need a TBuf in tp
  mode, where string is a short string. }
procedure appendParamList(var ob: TBuf; f: PIRFunc; withNames: boolean);
var
  i: longint;
begin
  if f^.isDecl and (f^.paramText <> '') then
  begin
    emitStr(ob, f^.paramText);
    exit;
  end;
  for i := 0 to f^.params.count - 1 do
  begin
    if i > 0 then
      emitStr(ob, ', ');
    emitStr(ob, PIRType(listGet(f^.params, i))^.text);
    if listGet(f^.paramAttrs, i) <> nil then
      emitStr(ob, ' ' + nameStr(PName(listGet(f^.paramAttrs, i))));
    if withNames and (listGet(f^.argNames, i) <> nil) then
      emitStr(ob, ' %' + quotedName(nameStr(PName(listGet(f^.argNames, i)))));
  end;
end;

procedure numberDefs(f: PIRFunc);
var
  n, k, j: longint;
  b: PIRBlock;
  i: PIRInst;
begin
  mapInit(defNumbers);
  n := 0;
  for k := 0 to f^.blocks.count - 1 do
  begin
    b := PIRBlock(listGet(f^.blocks, k));
    if k = 0 then
      for j := f^.entryTemps.count - 1 downto 0 do
      begin
        i := PIRInst(listGet(f^.entryTemps, j));
        if i^.defId > 0 then
        begin
          mapPut(defNumbers, i^.defId, boxInt(n));
          n := n + 1;
        end;
      end;
    for j := 0 to b^.insts.count - 1 do
    begin
      i := PIRInst(listGet(b^.insts, j));
      if i^.defId > 0 then
      begin
        mapPut(defNumbers, i^.defId, boxInt(n));
        n := n + 1;
      end;
    end;
  end;
end;

{ The attribute group of calls with inlineFree: its number, after those of the
  functions, and whether one was written. }
var
  inlineFreeGroup: longint;
  inlineFreeUsed: boolean;

procedure emitInst(var ob: TBuf; i: PIRInst);
var
  k: longint;
begin
  for k := 0 to i^.records.count - 1 do
    emitStr(ob, '    #dbg_declare(' + PDbgRecord(listGet(i^.records, k))^.text + ')' + #10);
  emitStr(ob, '  ');
  emitBuf(ob, i^.text);
  if i^.isSwitch then
    emitStr(ob, #10 + '  ]');
  if i^.inlineFree then
  begin
    emitStr(ob, ' #' + intToStr(inlineFreeGroup));
    inlineFreeUsed := true;
  end;
  if i^.dbgLoc <> nil then
    emitStr(ob, ', !dbg ' + irMetaRef(i^.dbgLoc));
  if i^.tbaa <> nil then
    emitStr(ob, ', !tbaa ' + irMetaRef(i^.tbaa));
  if i^.unlikely then
    emitStr(ob, ', !prof ' + irMetaRef(branchWeights));
  if i^.invariantLoad then
    emitStr(ob, ', !invariant.load ' + irMetaRef(invariantLoadMeta));
  emitStr(ob, #10);
end;

{ SlotTracker::CreateMetadataSlot: a pre-order walk of the operands }
var
  metaNext: longint;

procedure numberMeta(m: PMeta);
var
  i: longint;
begin
  if (m = nil) or (m^.num >= 0) then
    exit;
  m^.num := metaNext;
  metaNext := metaNext + 1;
  for i := 0 to m^.ops.count - 1 do
    numberMeta(PMeta(listGet(m^.ops, i)));
end;

procedure numberInstMeta(i: PIRInst);
var
  k: longint;
  r: PDbgRecord;
begin
  for k := 0 to i^.records.count - 1 do
  begin
    r := PDbgRecord(listGet(i^.records, k));
    numberMeta(r^.variable);
    numberMeta(r^.loc);
  end;
  numberMeta(i^.dbgLoc);
  numberMeta(i^.tbaa);
  if i^.invariantLoad then
    numberMeta(invariantLoadMeta);
  if i^.unlikely then
    numberMeta(branchWeights);
end;

procedure numberAllMeta;
var
  i, k, j: longint;
  f: PIRFunc;
  b: PIRBlock;
  l: PPtrList;
begin
  metaNext := 0;
  for i := 0 to globals.count - 1 do
    numberMeta(PGlobal(listGet(globals, i))^.dbg);
  i := 0;
  while i < namedMetas.count do
  begin
    l := PPtrList(listGet(namedMetas, i + 1));
    for k := 0 to l^.count - 1 do
      numberMeta(PMeta(listGet(l^, k)));
    i := i + 2;
  end;
  for i := 0 to funcs.count - 1 do
  begin
    f := PIRFunc(listGet(funcs, i));
    numberMeta(f^.dbg);
    for k := 0 to f^.blocks.count - 1 do
    begin
      b := PIRBlock(listGet(f^.blocks, k));
      if k = 0 then
        for j := f^.entryTemps.count - 1 downto 0 do
          numberInstMeta(PIRInst(listGet(f^.entryTemps, j)));
      for j := 0 to b^.insts.count - 1 do
        numberInstMeta(PIRInst(listGet(b^.insts, j)));
    end;
  end;
end;

{ the number of characters on the last line of out }
function column(const ob: TBuf): longint;
  requires ob.len >= 0;
var
  i, n: int64;
begin
  n := ob.len;
  i := n;
  while (i > 0) and (bufCharAt(ob, i - 1) <> #10) do
  begin
    invariant (i >= 0) and (i <= n);
    decreases i;
    i := i - 1;
  end;
  column := longint(n - i);
end;

procedure emitFunction(var ob: TBuf; f: PIRFunc; attrNum: longint);
var
  k, j, col: longint;
  b: PIRBlock;
begin
  if f^.attrs <> '' then
    emitStr(ob, '; Function Attrs: ' + f^.attrs + #10);
  if f^.isDecl then
  begin
    emitStr(ob, 'declare ');
    if f^.dsoLocal then
      emitStr(ob, 'dso_local ');
    if f^.callConv <> '' then
      emitStr(ob, f^.callConv + ' ');
    if f^.retAttrs <> '' then
      emitStr(ob, f^.retAttrs + ' ');
    emitStr(ob, f^.ret^.text + ' ' + f^.name + '(');
    appendParamList(ob, f, false);
    emitStr(ob, ')');
    if attrNum >= 0 then
      emitStr(ob, ' #' + intToStr(attrNum));
    emitStr(ob, #10);
    exit;
  end;
  numberDefs(f);
  emitStr(ob, 'define ');
  if f^.linkage <> '' then
    emitStr(ob, f^.linkage + ' ');
  if f^.dsoLocal and (f^.linkage <> 'internal') and (f^.linkage <> 'private') then
    emitStr(ob, 'dso_local ');
  if f^.callConv <> '' then
    emitStr(ob, f^.callConv + ' ');
  if f^.retAttrs <> '' then
    emitStr(ob, f^.retAttrs + ' ');
  emitStr(ob, f^.ret^.text + ' ' + f^.name + '(');
  appendParamList(ob, f, true);
  emitStr(ob, ')');
  if attrNum >= 0 then
    emitStr(ob, ' #' + intToStr(attrNum));
  if f^.dbg <> nil then
    emitStr(ob, ' !dbg ' + irMetaRef(f^.dbg));
  emitStr(ob, ' {');
  for k := 0 to f^.blocks.count - 1 do
  begin
    b := PIRBlock(listGet(f^.blocks, k));
    emitStr(ob, #10 + quotedName(b^.name) + ':');
    if k > 0 then
    begin
      if not scanning then
      begin
        col := column(ob);
        if col < 50 then
          emitStr(ob, copy('                                                  ', 1, 50 - col))
        else
          emitStr(ob, ' ');
      end;
      emitStr(ob, ';');
      if b^.preds.count = 0 then
        emitStr(ob, ' No predecessors!')
      else
      begin
        emitStr(ob, ' preds = ');
        for j := b^.preds.count - 1 downto 0 do
        begin
          emitStr(ob, '%' + quotedName(PIRBlock(listGet(b^.preds, j))^.name));
          if j > 0 then
            emitStr(ob, ', ');
        end;
      end;
    end;
    emitStr(ob, #10);
    if k = 0 then
      for j := f^.entryTemps.count - 1 downto 0 do
        emitInst(ob, PIRInst(listGet(f^.entryTemps, j)));
    for j := 0 to b^.insts.count - 1 do
      emitInst(ob, PIRInst(listGet(b^.insts, j)));
  end;
  emitStr(ob, '}' + #10);
end;

procedure escaped(var ob: TBuf; const s: string);
var
  i: longint;
  c: char;
begin
  for i := 1 to length(s) do
  begin
    c := s[i];
    if c = '\' then
      bufAdd(ob, '\\')
    else if (c >= ' ') and (c <= '~') and (c <> '"') then
      bufAddChar(ob, c)
    else
    begin
      bufAddChar(ob, '\');
      bufAddChar(ob, hexDigit(ord(c) shr 4));
      bufAddChar(ob, hexDigit(ord(c) and 15));
    end;
  end;
end;

{ --- Unreachable definitions (CodeGen.cpp's removeUnreachable) --- }

var
  liveFuncs, liveGlobals: TPtrList; { reachable, their references not seen yet }
  atomsSeen: TIntMap;               { atom number -> non-nil: scanned }

function removableFunc(f: PIRFunc): boolean;
begin
  removableFunc := not f^.isDecl and
                   ((f^.linkage = 'internal') or (f^.linkage = 'private'));
end;

function removableGlobal(g: PGlobal): boolean;
begin
  removableGlobal := not g^.isDecl and g^.isLocal;
end;

procedure referGlobal(g: PGlobal);
begin
  if not g^.live then
  begin
    g^.live := true;
    listAdd(liveGlobals, g);
  end;
end;

{ A reference to the function or variable named n. }
procedure referName(n: PName);
var
  f: PIRFunc;
  g: PGlobal;
begin
  f := PIRFunc(mapGet(funcByName, n^.id));
  if f <> nil then
  begin
    if not f^.live then
    begin
      f^.live := true;
      listAdd(liveFuncs, f);
    end;
    exit;
  end;
  g := PGlobal(mapGet(globalByName, n^.id));
  if g <> nil then
    referGlobal(g);
end;

{ Notes the functions and variables that the IR text p[0..len) refers to:
  @name, @"quoted name" and the marker of an unnamed variable, also in the
  atoms it includes. Other quoted text (strings, local names) is skipped. }
procedure scanRefs(p: PCharArray; len: int64);
var
  i, j, start: int64;
  c: char;
  id: longint;
  box: PBufBox;
  s: string;
begin
  i := 0;
  {$R-}
  while i < len do
  begin
    c := p^[i];
    if (c >= #1) and (c <= #5) then
    begin
      j := i + 1;
      id := 0;
      while p^[j] <> c do
      begin
        id := id * 10 + ord(p^[j]) - ord('0');
        j := j + 1;
      end;
      i := j + 1;
      if (c = #2) and not mapHas(atomsSeen, id) then
      begin
        mapPut(atomsSeen, id, p);
        box := PBufBox(listGet(atoms, id - 1));
        scanRefs(box^.data, box^.len);
      end;
      continue;
    end;
    if c = '"' then
    begin
      i := i + 1;
      while (i < len) and (p^[i] <> '"') do
        i := i + 1;
      i := i + 1;
      continue;
    end;
    if c <> '@' then
    begin
      i := i + 1;
      continue;
    end;
    i := i + 1;
    if i >= len then
      break;
    c := p^[i];
    if c = #3 then
    begin
      j := i + 1;
      id := 0;
      while p^[j] <> #3 do
      begin
        id := id * 10 + ord(p^[j]) - ord('0');
        j := j + 1;
      end;
      i := j + 1;
      referGlobal(PGlobal(listGet(globals, id - 1)));
    end
    else if c = '"' then
    begin
      { quotedName's escapes: \\ and \XX }
      s := '';
      i := i + 1;
      while (i < len) and (p^[i] <> '"') do
      begin
        c := p^[i];
        if c <> '\' then
          s := s + c
        else if p^[i + 1] = '\' then
        begin
          s := s + '\';
          i := i + 1;
        end
        else
        begin
          s := s + chr(hexValue(p^[i + 1]) * 16 + hexValue(p^[i + 2]));
          i := i + 2;
        end;
        i := i + 1;
      end;
      i := i + 1;
      referName(intern(s));
    end
    else
    begin
      start := i;
      while (i < len) and
            (((p^[i] >= 'a') and (p^[i] <= 'z')) or ((p^[i] >= 'A') and (p^[i] <= 'Z')) or
             ((p^[i] >= '0') and (p^[i] <= '9')) or (p^[i] = '.') or (p^[i] = '_') or
             (p^[i] = '-')) do
        i := i + 1;
      if i > start then
        referName(internChars(p, start, i - start));
    end;
  end;
  {$R+}
end;

procedure scanInst(i: PIRInst);
begin
  scanRefs(i^.text.data, i^.text.len);
end;

procedure irRemoveUnreachable;
var
  i, k, j: longint;
  f: PIRFunc;
  g: PGlobal;
  b: PIRBlock;
  kept: TPtrList;
begin
  listInit(liveFuncs);
  listInit(liveGlobals);
  mapInit(atomsSeen);
  { the roots: the definitions with external linkage }
  for i := 0 to funcs.count - 1 do
  begin
    f := PIRFunc(listGet(funcs, i));
    if not f^.isDecl and not removableFunc(f) then
    begin
      f^.live := true;
      listAdd(liveFuncs, f);
    end;
  end;
  for i := 0 to globals.count - 1 do
  begin
    g := PGlobal(listGet(globals, i));
    if not g^.isDecl and not removableGlobal(g) then
      referGlobal(g);
  end;
  while (liveFuncs.count > 0) or (liveGlobals.count > 0) do
    if liveFuncs.count > 0 then
    begin
      f := PIRFunc(listPop(liveFuncs));
      for k := 0 to f^.blocks.count - 1 do
      begin
        b := PIRBlock(listGet(f^.blocks, k));
        if k = 0 then
          for j := 0 to f^.entryTemps.count - 1 do
            scanInst(PIRInst(listGet(f^.entryTemps, j)));
        for j := 0 to b^.insts.count - 1 do
          scanInst(PIRInst(listGet(b^.insts, j)));
      end;
    end
    else
    begin
      g := PGlobal(listPop(liveGlobals));
      scanRefs(g^.text.data, g^.text.len);
    end;
  listInit(kept);
  for i := 0 to funcs.count - 1 do
  begin
    f := PIRFunc(listGet(funcs, i));
    if f^.live or not removableFunc(f) then
      listAdd(kept, f);
  end;
  listFree(funcs);
  funcs := kept;
  listInit(kept);
  for i := 0 to globals.count - 1 do
  begin
    g := PGlobal(listGet(globals, i));
    if g^.live or not removableGlobal(g) then
      listAdd(kept, g);
  end;
  { (not freed: an unnamed variable's marker is its index in the full list) }
  globals := kept;
  listFree(liveFuncs);
  listFree(liveGlobals);
end;

{ In an attribute group's text, where "target-features" goes: always last. }
const
  featuresMark = #1;

{ Writes an attribute group's text, the features in place of the mark (the
  routine's own [Target] features follow the mark in the group). }
procedure emitAttrGroup(var ob: TBuf; group: PName);
var
  at, i: longint;
begin
  at := -1;
  {$R-}
  for i := 0 to group^.len - 1 do
    if group^.chars^[i] = featuresMark then
      at := i;
  {$R+}
  if at < 0 then
    bufAddName(ob, group)
  else
  begin
    bufAddChars(ob, group^.chars, 0, at);
    bufAdd(ob, '"target-features"="');
    bufAddName(ob, targetFeatures);
    if (targetFeatures^.len > 0) and (at < group^.len - 1) then
      bufAddChar(ob, ',');
    bufAddChars(ob, group^.chars, at + 1, group^.len - at - 1);
    bufAddChar(ob, '"');
  end;
end;

procedure irWriteModule(var outText: TBuf);
var
  attrNames: TPtrList;   { of PName: the attribute groups, numbered }
  scratch: TBuf;
  i, k, n, pass: longint;
  g: PGlobal;
  f: PIRFunc;
  t: PIRType;
  found: boolean;
  groupAttrs: string;
  fnAttr: TIntMap;       { function index -> group number + 1 }
  l: PPtrList;
  m: PMeta;
  byNum: TPtrList;
begin
  listInit(typeOrder);
  mapInit(typeSeen);
  mapInit(globalNumbers);
  mapInit(fnAttr);
  listInit(attrNames);
  { unnamed globals are numbered in order }
  n := 0;
  for i := 0 to globals.count - 1 do
  begin
    g := PGlobal(listGet(globals, i));
    if g^.name = '' then
    begin
      mapPut(globalNumbers, g^.id, boxInt(n));
      n := n + 1;
    end;
  end;
  { the target attributes of the definitions (item 15) }
  for i := 0 to funcs.count - 1 do
  begin
    f := PIRFunc(listGet(funcs, i));
    if f^.isDecl then
      continue;
    if sizeLevel = 1 then
    begin
      if f^.attrs <> '' then
        f^.attrs := f^.attrs + ' ';
      f^.attrs := f^.attrs + 'optsize';
    end
    else if sizeLevel = 2 then
    begin
      if f^.attrs <> '' then
        f^.attrs := f^.attrs + ' ';
      f^.attrs := f^.attrs + 'minsize';
    end;
    if irUnwindTables or irHostedTarget then
    begin
      if f^.attrs <> '' then
        f^.attrs := f^.attrs + ' ';
      f^.attrs := f^.attrs + 'uwtable';
    end;
    if (irUnwindTables or irFramePointers) and
       (pos('"frame-pointer"', f^.targetAttrs) = 0) then { ([NewZA] has it) }
    begin
      if f^.targetAttrs <> '' then
        f^.targetAttrs := f^.targetAttrs + ' ';
      f^.targetAttrs := f^.targetAttrs + '"frame-pointer"="all"';
    end;
    if (targetCPU <> '') and
       ((targetCPU <> 'generic') or (targetFeatures^.len > 0)) then
    begin
      if f^.targetAttrs <> '' then { (the SME modes of the routine, first) }
        f^.targetAttrs := f^.targetAttrs + ' ';
      f^.targetAttrs := f^.targetAttrs + '"target-cpu"="' + targetCPU + '"';
    end;
    { the features can be longer than a string: a mark stands for them (last
      in the group) until the group is written }
    if (targetFeatures^.len > 0) or (f^.extraFeatures <> '') then
    begin
      if f^.targetAttrs <> '' then
        f^.targetAttrs := f^.targetAttrs + ' ';
      f^.targetAttrs := f^.targetAttrs + featuresMark + f^.extraFeatures;
    end;
  end;
  { attribute groups, in function order }
  for i := 0 to funcs.count - 1 do
  begin
    f := PIRFunc(listGet(funcs, i));
    if (f^.attrs = '') and (f^.targetAttrs = '') then
      continue;
    groupAttrs := f^.attrs;
    if f^.targetAttrs <> '' then
    begin
      if groupAttrs <> '' then
        groupAttrs := groupAttrs + ' ';
      groupAttrs := groupAttrs + f^.targetAttrs;
    end;
    found := false;
    for k := 0 to attrNames.count - 1 do
      if nameStr(PName(listGet(attrNames, k))) = groupAttrs then
      begin
        mapPut(fnAttr, i, boxInt(k));
        found := true;
      end;
    if not found then
    begin
      listAdd(attrNames, intern(groupAttrs));
      mapPut(fnAttr, i, boxInt(attrNames.count - 1));
    end;
  end;
  inlineFreeGroup := attrNames.count;
  inlineFreeUsed := false;
  numberAllMeta;
  { pass 1 finds the named types in TypeFinder's order; pass 2 prints }
  bufInit(scratch);
  for pass := 1 to 2 do
  begin
    scanning := pass = 1;
    if not scanning then
    begin
      bufAdd(outText, '; ModuleID = ''' + modSource + '''' + #10);
      bufAdd(outText, 'source_filename = "');
      escaped(outText, modSource);
      bufAdd(outText, '"' + #10);
      if modLayout <> '' then
        bufAdd(outText, 'target datalayout = "' + modLayout + '"' + #10);
      if modTriple <> '' then
        bufAdd(outText, 'target triple = "' + modTriple + '"' + #10);
      if typeOrder.count > 0 then
      begin
        bufAddChar(outText, #10);
        for i := 0 to typeOrder.count - 1 do
        begin
          t := PIRType(listGet(typeOrder, i));
          bufAdd(outText, '%' + quotedName(t^.name) + ' = type ');
          emitStr(outText, fieldsText(t^.fields));
          bufAddChar(outText, #10);
        end;
      end;
    end;
    if globals.count > 0 then
      emitStr(outText, #10);
    for i := 0 to globals.count - 1 do
    begin
      g := PGlobal(listGet(globals, i));
      if g^.name = '' then
        emitStr(outText, '@' + #3 + intToStr(g^.id) + #3 + ' = ')
      else
        emitStr(outText, '@' + quotedName(g^.name) + ' = ');
      emitBuf(outText, g^.text);
      if g^.dbg <> nil then
        emitStr(outText, ', !dbg ' + irMetaRef(g^.dbg));
      emitStr(outText, #10);
    end;
    for i := 0 to funcs.count - 1 do
    begin
      f := PIRFunc(listGet(funcs, i));
      emitStr(outText, #10);
      emitFunction(outText, f, unboxInt(mapGet(fnAttr, i)));
    end;
  end;
  if inlineFreeUsed then
    listAdd(attrNames, intern('"call-inline-cost"="0"'));
  if attrNames.count > 0 then
  begin
    bufAddChar(outText, #10);
    for i := 0 to attrNames.count - 1 do
    begin
      bufAdd(outText, 'attributes #' + intToStr(i) + ' = { ');
      emitAttrGroup(outText, PName(listGet(attrNames, i)));
      bufAdd(outText, ' }' + #10);
    end;
  end;
  { named metadata, then the nodes by number }
  scanning := false;
  if namedMetas.count > 0 then
  begin
    bufAddChar(outText, #10);
    i := 0;
    while i < namedMetas.count do
    begin
      bufAdd(outText, '!' + nameStr(PName(listGet(namedMetas, i))) + ' = !{');
      l := PPtrList(listGet(namedMetas, i + 1));
      for k := 0 to l^.count - 1 do
      begin
        if k > 0 then
          bufAdd(outText, ', ');
        emitStr(outText, irMetaRef(PMeta(listGet(l^, k))));
      end;
      bufAdd(outText, '}' + #10);
      i := i + 2;
    end;
  end;
  if metaNext > 0 then
  begin
    bufAddChar(outText, #10);
    listInit(byNum);
    for n := 0 to metaNext - 1 do
      listAdd(byNum, nil);
    for i := 0 to metas.count - 1 do
    begin
      m := PMeta(listGet(metas, i));
      if m^.num >= 0 then
        listSet(byNum, m^.num, m);
    end;
    for n := 0 to metaNext - 1 do
    begin
      m := PMeta(listGet(byNum, n));
      bufAdd(outText, '!' + intToStr(n) + ' = ');
      emitBuf(outText, m^.text);
      bufAddChar(outText, #10);
    end;
  end;
  bufFree(scratch);
end;

end.
